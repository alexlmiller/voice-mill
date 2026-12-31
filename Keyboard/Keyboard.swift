import AVFoundation
import UIKit

// Ask iOS to interrupt spoken audio only during the mic interval. Never send
// remote play/pause commands, which could start a previously paused player.
private final class Playback: @unchecked Sendable {
  private let queue = DispatchQueue(label: "VoiceMill.playback", qos: .userInitiated)
  private var active = false
  func pause() {
    queue.async { [self] in
      let session = AVAudioSession.sharedInstance()
      do {
        try session.setCategory(
          .playback, mode: .spokenAudio,
          options: [.mixWithOthers, .interruptSpokenAudioAndMixWithOthers])
        try session.setActive(true)
        active = true
      } catch { active = false }
    }
  }
  func release() {
    queue.async { [self] in
      guard active else { return }
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      active = false
    }
  }
}

final class KeyboardViewController: UIInputViewController {
  private let board = Board()
  private let typing = Typing()
  private var height: NSLayoutConstraint?
  private let engine = SpeechClient()
  private let playback = Playback()
  private lazy var capture = KeyboardMicrophoneCapture(mount: { [weak self] page in
    self?.view.insertSubview(page, at: 0)
  })
  private var prefs = Preferences()
  private var fullAccess = false
  private var pendingSync = false
  private struct SyncKey: Equatable {
    let field: UUID?
    let beforeTail: String
    let afterHead: String
    let selectedEmpty: Bool
    let isSecure: Bool
    let kind: UIKeyboardType
    let action: UIReturnKeyType
    let autoCap: UITextAutocapitalizationType
    let hasText: Bool
    let enablesReturn: Bool
    let suggest: Bool
  }
  private var lastSyncKey: SyncKey?
  private var shortcut = PeriodShortcut()
  private var focused: UUID?
  private var counted = false
  private var reportAttempt: ReportAttempt?
  private var notedStart = false
  private var hasStarted = false
  private var storeReady = false
  private var pendingRetry = false
  private var request: UUID?
  private var target: Boundary?
  private let draft = InlineDraft()
  private var previewMode: PreviewMode?
  private var firstDraftMS: Int?
  private var previewUnavailable = false
  private var listeningTitle: String {
    let status = holding ? "Release to insert" : "Listening"
    guard let mode = previewMode else { return status }
    return status + " · " + (previewUnavailable ? "No preview" : mode.title)
  }
  private func beginPreview(_ mode: PreviewMode?, session: UUID) {
    firstDraftMS = nil
    previewUnavailable = false
    previewMode = mode
    guard let mode else { return }
    guard ordinary, textDocumentProxy.selectedText?.isEmpty != false else {
      previewUnavailable = true
      return
    }
    engine.preview(mode) { [weak self] text, _ in
      guard let self, self.request == session, self.stopped == nil, let target = self.target,
        self.view.window != nil
      else { return }
      if text.isEmpty {
        self.previewUnavailable = true
        self.board.status.text = self.listeningTitle
        return
      }
      self.showDraft(text, target: target)
    }
  }
  private func showDraft(_ text: String, target: Boundary) {
    // Keep live drafts inside the text field; never move text into the keyboard bar.
    // Once Parakeet rolls past its 14-second snapshot window, leave the inline draft
    // intact until Stop inserts the full recording.
    if !matchesTarget(target) {
      failForChangedField()
      return
    }
    guard !engine.rollingPreview else { return }
    draft.show(text, proxy: textDocumentProxy, target: target)
    if draft.active && firstDraftMS == nil { firstDraftMS = Self.ms(Date(), down) }
  }
  private func failForChangedField() {
    let sameField = target.map { field == $0.field } ?? false
    let emptyBox =
      (textDocumentProxy.documentContextBeforeInput ?? "").isEmpty
      && (textDocumentProxy.documentContextAfterInput ?? "").isEmpty
      && !textDocumentProxy.hasText
    let cleared = emptyBox && (draft.active || sameField)
    fail(cleared ? "" : "Field changed · Retry", discard: cleared)
  }
  private func updateTryHandshake() {
    guard let marker, marker.hasPrefix(PracticeRound.tryPrefix) else { return }
    if fullAccess {
      Vault.save(PracticeRound.tryConnectedKey, marker)
    }
  }
  private func clearTryHandshake() {
    guard fullAccess, let marker, marker.hasPrefix(PracticeRound.tryPrefix),
      (Vault.read(PracticeRound.tryConnectedKey, initial: String?.none) ?? nil) == marker
    else { return }
    Vault.save(PracticeRound.tryConnectedKey, String?.none)
  }
  private func matchesTarget(_ anchor: Boundary) -> Bool {
    if draft.writing { return true }
    if draft.active { return draft.base(textDocumentProxy, target: anchor) != nil }
    return boundary() == anchor
  }
  private var down = Date()
  private var first: Date?
  private var stopped: Date?
  private var delivered: Date?
  private var holding = false
  private var limit: Timer?
  private var watchdog: Timer?
  private var expiry: Timer?
  private var window: Correction?
  private var observedID: UUID?
  private var appleBackupAvailable = false
  private static var cachedAppleBackup: (value: Bool, checkedAt: TimeInterval)?
  private static let appleBackupTTL: TimeInterval = 300

  // Only a warm-up hint. Revalidate the model and user settings at commit.
  private var warmEngine: PreviewMode?
  private func prepareSpeechPlan(for settings: Preferences) {
    let plan = resolvedSpeechPlan(for: settings)
    warmEngine = plan.hasLocalModel && plan.engine != .apple ? plan.engine : nil
    let needsAppleCheck = plan.engine == .apple || settings.activePreview == .apple
    guard needsAppleCheck else { return }
    let now = ProcessInfo.processInfo.systemUptime
    if let cached = Self.cachedAppleBackup, now - cached.checkedAt < Self.appleBackupTTL {
      appleBackupAvailable = cached.value
      return
    }
    Task { [weak self] in
      let installed = await LocalSpeech.installed()
      let checkedAt = ProcessInfo.processInfo.systemUptime
      await MainActor.run {
        Self.cachedAppleBackup = (installed, checkedAt)
        self?.appleBackupAvailable = installed
      }
    }
  }

  private func resolvedSpeechPlan(for settings: Preferences) -> (
    engine: PreviewMode, preview: PreviewMode?, hasLocalModel: Bool
  ) {
    switch settings.speechEngine {
    case .nemotron:
      if ModelStore.isInstalled(.nemotron) {
        return (.nemotron, settings.activePreview, true)
      }
      if ModelStore.preferredOfflineModel() != nil {
        let preview: PreviewMode? =
          settings.activePreview == .nemotron ? .parakeet : settings.activePreview
        return (.parakeet, preview, true)
      }
      return (.apple, appleBackupAvailable ? .apple : nil, false)
    case .parakeet:
      if ModelStore.preferredOfflineModel() != nil {
        return (.parakeet, settings.activePreview, true)
      }
      return (.apple, appleBackupAvailable ? .apple : nil, false)
    case .apple:
      return (.apple, settings.activePreview, true)
    }
  }
  private var primedField: UUID?
  private var lastVerifiedEdit: FeedbackMeter.Observation?
  private var practice: PracticeTrace?
  private var typingLayout: TypingLayout?
  private var pendingTypingDeltas = [String: TypingStats]()
  private var pendingTypingEventCount = 0
  private var typingMetricsFlushTimer: Timer?
  #if VOICE_MILL_PERSONAL
    private static let traceQueue = DispatchQueue(label: "VoiceMill.typingTraces", qos: .utility)
    private var commitRing = RecentCommitRing()
    private var pendingPostSpaceRetypeField: UUID?
    private var pendingPostSpaceRetypeAt: TimeInterval = 0
    private var pendingUndoTimer: Timer?
    private var pendingUndoContext: (
      fieldID: UUID, isSecure: Bool, fieldKind: TypingFieldKind, calibrationActive: Bool
    )?
  #endif
  private var currentBuildNumber: Int? {
    (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init)
  }
  private var calibrationActive: Bool {
    practice != nil || marker?.hasPrefix(PracticeRound.prefix) == true
  }
  private func scheduleTypingMetricsFlush() {
    typingMetricsFlushTimer?.invalidate()
    typingMetricsFlushTimer = after(3.0) { $0.flushTypingMetrics() }
  }
  private func flushTypingMetrics() {
    typingMetricsFlushTimer?.invalidate()
    typingMetricsFlushTimer = nil
    guard !pendingTypingDeltas.isEmpty else { return }
    let deltas = pendingTypingDeltas
    pendingTypingDeltas.removeAll(keepingCapacity: true)
    pendingTypingEventCount = 0
    guard storeReady, prefs.tracking, ReportStore.available, prefs.reporting == true,
      let build = currentBuildNumber
    else { return }
    do {
      try ReportStore.recordTypingBatch(day: ReviewCalendar.day(), build: build, deltas: deltas)
    } catch {
      Vault.save("reportError.v1", true)
    }
  }
  #if VOICE_MILL_PERSONAL
    private func clearPendingPostSpaceRetype() {
      pendingPostSpaceRetypeField = nil
      pendingPostSpaceRetypeAt = 0
      commitRing.clearPendingRetype()
    }
    private func clearPendingUndoTimer() {
      pendingUndoTimer?.invalidate()
      pendingUndoTimer = nil
      pendingUndoContext = nil
    }
    private func dropPendingUndo() {
      clearPendingUndoTimer()
      commitRing.dropPendingUndo()
    }
    private func finalizePendingUndoIfKept(sameFieldCheck: Bool) {
      pendingUndoTimer?.invalidate()
      pendingUndoTimer = nil
      guard let ctx = pendingUndoContext else {
        commitRing.dropPendingUndo()
        return
      }
      pendingUndoContext = nil
      let keptInField: Bool
      if sameFieldCheck {
        if field == ctx.fieldID, let expected = commitRing.pendingUndoOriginal {
          let before = textDocumentProxy.documentContextBeforeInput ?? ""
          keptInField = before.hasSuffix(expected)
        } else {
          keptInField = false
        }
      } else {
        if field == ctx.fieldID, let expected = commitRing.pendingUndoOriginal {
          let before = textDocumentProxy.documentContextBeforeInput ?? ""
          keptInField = before.isEmpty || before.hasSuffix(expected)
        } else {
          keptInField = true
        }
      }
      if let trace = commitRing.finalizePendingUndoIfKept(keptInField: keptInField) {
        enqueuePersonalTrace(
          trace, isSecure: ctx.isSecure, fieldKind: ctx.fieldKind,
          calibrationActive: ctx.calibrationActive)
      }
    }
    private func clearCommitRing() {
      finalizePendingUndoIfKept(sameFieldCheck: false)
      commitRing.clear()
      pendingPostSpaceRetypeField = nil
      pendingPostSpaceRetypeAt = 0
    }
    private func resolvePostSpaceRetype(
      fieldID: UUID,
      intendedWord: String,
      left2Tokens: [String],
      now: TimeInterval,
      isSecure: Bool,
      fieldKind: TypingFieldKind,
      calibrationActive: Bool
    ) {
      guard pendingPostSpaceRetypeField == fieldID && now - pendingPostSpaceRetypeAt <= commitRing.ttl
      else { return }
      pendingPostSpaceRetypeField = nil
      pendingPostSpaceRetypeAt = 0
      let trace: TypingFailureTrace?
      if commitRing.hasPendingLookaheadRetype(fieldID: fieldID, now: now) {
        trace = commitRing.recordLookaheadRetype(
          fieldID: fieldID, intendedWord: intendedWord, left2Tokens: left2Tokens, now: now)
      } else {
        trace = commitRing.recordPostSpaceRetype(
          fieldID: fieldID, intendedWord: intendedWord, left2Tokens: left2Tokens, now: now)
      }
      if let trace {
        enqueuePersonalTrace(
          trace, isSecure: isSecure, fieldKind: fieldKind, calibrationActive: calibrationActive)
      }
    }
    private func enqueuePersonalTrace(
      _ trace: TypingFailureTrace,
      isSecure: Bool,
      fieldKind: TypingFieldKind,
      calibrationActive: Bool
    ) {
      Self.traceQueue.async {
        _ = try? PersonalTypingTraceStore.append(
          trace,
          isSecureTextEntry: isSecure,
          fieldKind: fieldKind,
          calibrationActive: calibrationActive
        )
      }
    }
  #endif
  private func handleTypingEvent(_ event: Typing.TypingEvent) {
    let calActive = calibrationActive
    // Phase 1: Zero-text aggregate metrics (all builds when encrypted reporting is enabled).
    if !calActive && storeReady && prefs.tracking && ReportStore.available && prefs.reporting == true {
      let layoutKey: String
      switch event {
      case .wordCommit(let commit):
        layoutKey = BuildStats.normalizedTypingLayout((commit.layout ?? typingLayout)?.rawValue)
        var row = pendingTypingDeltas[layoutKey] ?? TypingStats()
        row.recordCommit(correction: commit.correctionKind.telemetryKind)
        pendingTypingDeltas[layoutKey] = row
      case .autocorrectUndo(_, _, let source, _, let layout):
        layoutKey = BuildStats.normalizedTypingLayout((layout ?? typingLayout)?.rawValue)
        var row = pendingTypingDeltas[layoutKey] ?? TypingStats()
        row.recordUndo(viaChip: source == .barChip)
        pendingTypingDeltas[layoutKey] = row
      case .postSpaceRetype(_, _, let layout):
        layoutKey = BuildStats.normalizedTypingLayout((layout ?? typingLayout)?.rawValue)
        var row = pendingTypingDeltas[layoutKey] ?? TypingStats()
        row.recordPostSpaceRetype()
        pendingTypingDeltas[layoutKey] = row
      case .midWordDelete(_, let layout):
        layoutKey = BuildStats.normalizedTypingLayout((layout ?? typingLayout)?.rawValue)
        var row = pendingTypingDeltas[layoutKey] ?? TypingStats()
        row.recordMidWordDelete()
        pendingTypingDeltas[layoutKey] = row
      case .barChipOverride(_, _, _, _, let layout, _, _, _):
        layoutKey = BuildStats.normalizedTypingLayout((layout ?? typingLayout)?.rawValue)
        var row = pendingTypingDeltas[layoutKey] ?? TypingStats()
        row.recordBarChipPick()
        pendingTypingDeltas[layoutKey] = row
      case .swipeAltPick(_, _, _, let layout):
        layoutKey = BuildStats.normalizedTypingLayout((layout ?? typingLayout)?.rawValue)
        var row = pendingTypingDeltas[layoutKey] ?? TypingStats()
        row.recordSwipeAltPick()
        pendingTypingDeltas[layoutKey] = row
      case .inPlaceCommit, .revertedEdit, .contextReset:
        layoutKey = ""
      }
      if !layoutKey.isEmpty {
        pendingTypingEventCount += 1
        if pendingTypingEventCount >= 20 {
          flushTypingMetrics()
        } else {
          scheduleTypingMetricsFlush()
        }
      }
    }
    // Phase 2: Failure-only encrypted typing traces (personal builds only).
    #if VOICE_MILL_PERSONAL
      let isSecure = textDocumentProxy.isSecureTextEntry == true
      let fieldKind = TypingFieldKind(textDocumentProxy.keyboardType ?? .default)
      guard PersonalTypingTraceStore.available,
        PersonalTypingTraceStore.isEnabled(),
        TypingTraceSanitizer.shouldCapture(
          isSecureTextEntry: isSecure, fieldKind: fieldKind, calibrationActive: calActive),
        let docID = field,
        let build = currentBuildNumber
      else { return }
      let now = ProcessInfo.processInfo.systemUptime
      switch event {
      case .wordCommit(let commit):
        if commitRing.hasPendingUndo {
          clearPendingUndoTimer()
          if let trace = commitRing.resolvePendingUndo(
            fieldID: docID, finalWord: commit.emittedWord, delimiter: commit.delimiter, now: now)
          {
            enqueuePersonalTrace(
              trace, isSecure: isSecure, fieldKind: fieldKind, calibrationActive: calActive)
          }
        } else {
          resolvePostSpaceRetype(
            fieldID: docID, intendedWord: commit.emittedWord, left2Tokens: commit.left2Tokens,
            now: now, isSecure: isSecure, fieldKind: fieldKind, calibrationActive: calActive)
        }
        let resolvedLayout = commit.layout ?? typingLayout
        let snapshot = TypingCommitSnapshot(
          fieldID: docID,
          build: build,
          layout: BuildStats.normalizedTypingLayout(resolvedLayout?.rawValue),
          timestamp: now,
          date: Date(),
          rawWord: commit.rawWord,
          emittedWord: commit.emittedWord,
          correctionKind: commit.correctionKind.telemetryKind,
          delimiter: commit.delimiter,
          rawPoints: commit.rawPoints.map { $0.map(TouchSample.init) },
          spacePoint: commit.spacePoint.map(TouchSample.init),
          left2Tokens: commit.left2Tokens,
          boxes: KeyBox.encode(commit.boxes),
          profileSnapshot: typing.spatialProfileSnapshot(for: resolvedLayout),
          isSecureTextEntry: isSecure,
          fieldKind: fieldKind,
          calibrationActive: calActive
        )
        commitRing.recordCommit(snapshot)
      case .inPlaceCommit(let word, let delimiter, let left2Tokens, _):
        if commitRing.hasPendingUndo {
          clearPendingUndoTimer()
          if let trace = commitRing.resolvePendingUndo(
            fieldID: docID, finalWord: word, delimiter: delimiter, now: now)
          {
            enqueuePersonalTrace(
              trace, isSecure: isSecure, fieldKind: fieldKind, calibrationActive: calActive)
          }
        } else {
          resolvePostSpaceRetype(
            fieldID: docID, intendedWord: word, left2Tokens: left2Tokens,
            now: now, isSecure: isSecure, fieldKind: fieldKind, calibrationActive: calActive)
        }
      case .revertedEdit:
        commitRing.notePendingUndoEdited(fieldID: docID, now: now)
      case .contextReset:
        clearPendingPostSpaceRetype()
        finalizePendingUndoIfKept(sameFieldCheck: false)
      case .autocorrectUndo(let original, _, let source, _, _):
        clearPendingPostSpaceRetype()
        if source == .barChip {
          clearPendingUndoTimer()
          if let trace = commitRing.recordUndo(
            viaChip: true, fieldID: docID, intendedWord: original, now: now)
          {
            enqueuePersonalTrace(
              trace, isSecure: isSecure, fieldKind: fieldKind, calibrationActive: calActive)
          }
        } else if commitRing.beginDeferredUndo(fieldID: docID, original: original, now: now) {
          pendingUndoContext = (docID, isSecure, fieldKind, calActive)
          pendingUndoTimer?.invalidate()
          pendingUndoTimer = after(commitRing.ttl) { $0.finalizePendingUndoIfKept(sameFieldCheck: true) }
        }
      case .postSpaceRetype(_, _, _):
        dropPendingUndo()
        commitRing.noteBackspaceAfterCommit(fieldID: docID, now: now)
        pendingPostSpaceRetypeField = docID
        pendingPostSpaceRetypeAt = now
      case .barChipOverride(
        let typed, let chosen, let defaultSuggestion, _, let layout,
        let rawPoints, let left2Tokens, let boxes):
        clearPendingPostSpaceRetype()
        dropPendingUndo()
        let resolvedLayout = layout ?? typingLayout
        if let trace = commitRing.recordBarOverride(
          fieldID: docID,
          build: build,
          layout: BuildStats.normalizedTypingLayout(resolvedLayout?.rawValue),
          rawWord: typed,
          defaultSuggestion: defaultSuggestion,
          chosenWord: chosen,
          correctionKind: .none,
          rawPoints: rawPoints.map { $0.map(TouchSample.init) },
          left2Tokens: left2Tokens,
          boxes: KeyBox.encode(boxes),
          profileSnapshot: typing.spatialProfileSnapshot(for: resolvedLayout),
          isSecureTextEntry: isSecure,
          fieldKind: fieldKind,
          calibrationActive: calActive,
          now: now
        ) {
          enqueuePersonalTrace(
            trace, isSecure: isSecure, fieldKind: fieldKind, calibrationActive: calActive)
        }
      case .midWordDelete, .swipeAltPick:
        break
      }
    #endif
  }
  private func updateTypingLayout(force: Bool = false) {
    let current = TypingLayout.current(in: view)
    guard force || current != typingLayout else { return }
    typingLayout = current
    typing.applyLayout(current, patterns: prefs.patterns(for: current))
  }
  private var practiceField: UUID?
  private var marker: String? {
    let type: UITextContentType? = textDocumentProxy.textContentType ?? nil
    return type?.rawValue
  }
  private var currentPractice: PracticeTrace? {
    guard let practice, let field, field == practiceField, practice.round.accepts(marker),
      textDocumentProxy.isSecureTextEntry != true
    else { return nil }
    return practice
  }
  // Bind the profile at input time, not when the field opens. Rotating
  // before the first key should still produce an eligible sample.
  private func practiceInput() -> PracticeTrace? {
    guard let test = currentPractice else { return nil }
    test.observeLayout(
      typingLayout, patterns: prefs.patterns(for: typingLayout),
      wideKeyGaps: false, hand: board.hand)
    return test
  }
  private func beginPractice() {
    if currentPractice != nil { return }
    guard fullAccess, let marker, marker.hasPrefix(PracticeRound.prefix), let field,
      textDocumentProxy.isSecureTextEntry != true,
      let round = Vault.read(PracticeRound.requestKey, initial: PracticeRound?.none) ?? nil,
      round.accepts(marker)
    else { return }
    practiceField = field
    let trace = PracticeTrace(round)
    if round.mode == .type {
      trace.signals.autocorrectEnabled =
        prefs.autoFix != false && textDocumentProxy.autocorrectionType != .no
      trace.signals.reviewNextEnabled = trace.signals.autocorrectEnabled == true
        && prefs.reviewNext != false && (textDocumentProxy.keyboardType ?? .default) == .default
    } else if round.mode == .speak {
      #if !VOICE_MILL_FIXTURE
        let plan = resolvedSpeechPlan(for: prefs)
        if plan.hasLocalModel && plan.engine != .apple {
          engine.prepare(nemotron: plan.engine == .nemotron)
        }
        capture.prepare()
      #endif
    }
    let previous = Vault.read(PracticeRound.replyKey, initial: PracticeReply?.none) ?? nil
    if previous?.id == round.id || textDocumentProxy.hasText { trace.interrupted() }
    practice = trace
    Vault.save(PracticeRound.connectedKey, round.id)
    board.typingTest = round.mode == .type
    typing.practicing = true
    typing.refreshSpatialProfile()
    board.onPracticeTouch = { [weak self] point, button in
      guard let self, let test = self.practiceInput(), test.round.mode == .type else { return }
      if self.board.page != 0 {
        // Keep a space typed on the punctuation layer in sequence. Its
        // geometry must never contribute to the letter-key measurements.
        if (button as? GestureKey)?.key == "space" { test.symbolSpace() }
        return
      }
      let letter = (button as? Letter)?.letter.lowercased().first
      test.land(letter ?? " ", at: point, grid: self.board.practiceSlots)
      guard letter != nil else { return }
      let face = button.referenceFrame
      test.touch(
        x: (point.x - face.midX) / max(1, face.width),
        y: (point.y - face.midY) / max(1, face.height))
    }
    board.onPracticeCancel = { [weak self] in self?.currentPractice?.signals.cancelled += 1 }
    typing.onCorrection = { [weak self] in self?.currentPractice?.correction($0) }
  }
  private func finishPractice() {
    guard let practice else { return }
    self.practice = nil
    board.typingTest = false
    practiceField = nil
    board.onPracticeTouch = nil
    board.onPracticeCancel = nil
    typing.onCorrection = nil
    typing.practicing = false
    if let round = Vault.read(PracticeRound.requestKey, initial: PracticeRound?.none) ?? nil,
      round.id == practice.round.id, round.expires > Date()
    {
      if round.checking != true { Vault.save(PracticeRound.connectedKey, UUID?.none) }
      guard round.checking == true || !practice.untouched else { return }
      let reply = practice.finish(
        neighbor: Words.neighbor, checking: round.checking == true, includeEdited: true,
        activeLive: prefs.spatialDecoder ?? true,
        correct: typing.replayPractice, shadow: typing.shadowPractice)
      Vault.save(PracticeRound.replyKey, reply)
    }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    board.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(board)
    let h = view.heightAnchor.constraint(equalToConstant: board.preferredHeight(width: view.bounds.width))
    h.priority = .init(999)
    height = h
    board.onResize = { [weak self] in self?.resizeKeyboard() }
    NSLayoutConstraint.activate([
      h, board.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      board.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      board.topAnchor.constraint(equalTo: view.topAnchor),
      board.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    board.onKey = { [weak self] in self?.key($0) }
    typing.onTypingEvent = { [weak self] event in self?.handleTypingEvent(event) }
    board.onLayoutGridChanged = { [weak self] boxes in
      self?.typing.updateSpatialBoxes(boxes)
    }
    board.onPress = { [weak self] time in self?.press(at: time) }
    board.onHold = { [weak self] in
      guard let self, self.primedField != nil, self.request == nil else { return }
      self.holding = true
      self.key("mic")
      if self.request == nil { self.holding = false }
    }
    board.onRelease = { [weak self] commit in
      guard let self, self.holding else { return }
      self.holding = false
      if commit { self.stop() } else { self.fail("Canceled", discard: true) }
    }
    board.eraseContext = { [weak self] in
      guard let self, self.request == nil, let anchor = self.boundary(),
        self.textDocumentProxy.selectedText?.isEmpty != false,
        let before = self.textDocumentProxy.documentContextBeforeInput
      else { return nil }
      return (anchor, before)
    }
    board.eraseWords = { [weak self] suffix in self?.erase(suffix) }
    board.onMove = { [weak self] by in
      guard let self, self.request == nil else { return }
      #if VOICE_MILL_PERSONAL
        self.clearPendingPostSpaceRetype()
        self.finalizePendingUndoIfKept(sameFieldCheck: false)
      #endif
      self.typing.clear()
      self.shortcut.clear()
      self.currentPractice?.invalidateSequence()
      self.textDocumentProxy.adjustTextPosition(byCharacterOffset: by)
      self.syncKeyboard(consumed: true)
    }
    board.onChoice = { [weak self] index in
      guard let self else { return }
      if self.pendingRetry {
        if index == 0 { self.retry() } else { self.fail("Discarded", discard: true) }
        return
      }
      guard self.request == nil, self.window == nil else { return }
      self.shortcut.clear()
      self.practiceInput()?.choice()
      self.typing.select(index, proxy: self.textDocumentProxy)
      self.syncKeyboard(consumed: true)
    }
    board.onSwipe = { [weak self] path, centers, shifted, caps in
      guard let self, self.request == nil else { return false }
      self.shortcut.clear()
      let handled = self.typing.swipe(
        path: path, centers: centers, shifted: shifted, caps: caps, proxy: self.textDocumentProxy
      ) { self.edit($0, literal: true) }
      if handled {
        self.practiceInput()?.signals.swipes += 1
        self.syncKeyboard(consumed: true)
      }
      return handled
    }
    board.onCancelPress = { [weak self] in self?.unprime() }
    board.onGlobe = { [weak self] button, event in
      self?.currentPractice?.interrupted()
      self?.handleInputModeList(from: button, with: event)
    }
    board.onReview = { [weak self] in self?.close(review: $0) }
    capture.useShortPackets = { [weak self] in
      guard let test = self?.currentPractice else { return true }
      guard test.signals.interrupted != true else { return false }
      return test.round.shortSpeechPackets
    }
    capture.onStarted = { [weak self] open, setup, frames, rate in
      guard let test = self?.currentPractice, test.round.mode == .speak else { return }
      test.signals.micOpenMS = open
      test.signals.audioSetupMS = setup
      test.signals.packetFrames = frames
      test.signals.sampleRateHz = rate
    }
    capture.onFirstAudio = { [weak self] in self?.first = Date() }
    capture.onAudio = { [weak self] data, hz in self?.receiveAudio(data, hz) }
    capture.onStopped = { [weak self] in self?.finishedAudio() }
    capture.onFailure = { [weak self] in self?.fail("Check mic in Voice Mill") }
    capture.onBusy = { [weak self] in self?.fail("Microphone busy") }
    capture.onInterrupted = { [weak self] in self?.fail("Interrupted · Try again") }
    NotificationCenter.default.addObserver(
      self, selector: #selector(hostDidEnterBackground),
      name: .NSExtensionHostDidEnterBackground, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(hostDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(hostDidBecomeActive),
      name: .NSExtensionHostDidBecomeActive, object: nil)
  }
  deinit {
    NotificationCenter.default.removeObserver(self)
    limit?.invalidate()
    watchdog?.invalidate()
    expiry?.invalidate()
    typingMetricsFlushTimer?.invalidate()
    #if VOICE_MILL_PERSONAL
      pendingUndoTimer?.invalidate()
    #endif
  }
  private func receiveAudio(_ data: Data, _ hz: Double) {
    guard request != nil else { return }
    engine.append(data, hz)
    if watchdog != nil {
      watchdog?.invalidate()
      watchdog = nil
      if stopped == nil { board.show(listeningTitle, recording: true) }
    }
    // Drain any in-flight packets and the converter tail before discarding.
    if !holding, stopped == nil, engine.silentStartExpired { stop() }
  }
  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // Declare our mic on each presentation. UIKit ignores this in viewDidLoad.
    hasDictationKey = true
    lastSyncKey = nil
    pendingSync = false
    fullAccess = hasFullAccess
    board.restoreMode()
    board.nextKeyboard = needsInputModeSwitchKey
    let settings = fullAccess ? Vault.read(Vault.settings, initial: Preferences()) : nil
    prefs = settings ?? Preferences()
    typing.setup(board, prefs, storage: settings != nil)
    board.prepareHaptics()
    prepareSpeechPlan(for: prefs)
    updateTypingLayout(force: true)
    board.hand = prefs.hand ?? 0
    focused = field
    beginPractice()
    updateTryHandshake()
    board.resetPage()
    syncKeyboard(consumed: true, suggest: false)
    if prefs.replacements != false {
      requestSupplementaryLexicon { [weak self] lexicon in
        self?.typing.setShortcuts(lexicon.entries)
      }
    }
    #if DEBUG && targetEnvironment(simulator) && VOICE_MILL_FIXTURE
      board.onPress = nil
      #if VOICE_MILL_LIVE
        board.onKey = { [weak self] key in
          guard let self else { return }
          if key == "mic" {
            if self.request == nil { self.liveMenu() } else { self.stop() }
          } else {
            self.key(key)
          }
        }
        engine.prepare()
        liveMenu()
        return
      #elseif VOICE_MILL_KEYS
        // Name correction requires a saved single name. Keep this simulator
        // fixture independent of the user's dictionary and learning history.
        var fixture = Preferences()
        fixture.rules = [Rule(heard: "julia", intended: "Julia")]
        typing.setup(board, fixture, storage: false)
        board.show("Run typing checks")
        board.onKey = { [weak self] key in
          if key == "mic" { self?.exerciseTyping() } else { self?.key(key) }
        }
        return
      #else
        if Bundle.main.url(forResource: "audio-test", withExtension: "wav") != nil {
          board.show("Test keyboard audio")
          board.onKey = { [weak self] key in
            if key == "mic" { self?.sampleAudio() } else { self?.key(key) }
          }
          engine.prepare()
          return
        }
        board.show("Simulate name correction")
        board.onKey = { [weak self] key in
          if key == "mic" { self?.exerciseCorrection() } else { self?.key(key) }
        }
      #endif
    #else
      guard fullAccess else {
        let calibrating = marker?.hasPrefix(PracticeRound.prefix) == true
        let trying = marker?.hasPrefix(PracticeRound.tryPrefix) == true
        board.show(
          calibrating
            ? "Allow Full Access in Settings to calibrate"
            : trying ? "Allow Full Access in Settings" : "")
        typing.refresh(textDocumentProxy)
        return
      }
      storeReady = settings != nil
      board.show(storeReady ? "" : "Tracking unavailable")
      typing.refresh(textDocumentProxy)
    #endif
  }
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    hostDidBecomeActive()
  }

  // A system overlay can resign and restore the host without presenting the keyboard again.
  @objc private func hostDidBecomeActive() {
    guard viewIfLoaded?.window != nil else { return }
    let needsSwitch = needsInputModeSwitchKey
    if board.nextKeyboard != needsSwitch {
      board.nextKeyboard = needsSwitch
      board.rebuild()
    }
    updateTypingLayout(force: true)
    resizeKeyboard()
    view.setNeedsLayout()
    board.setNeedsLayout()
    #if !VOICE_MILL_FIXTURE
      // Only load the local page. No media request until touch-down.
      if fullAccess, !board.typingTest, textDocumentProxy.isSecureTextEntry != true {
        capture.prepare()
      }
    #endif
  }
  #if DEBUG && targetEnvironment(simulator) && VOICE_MILL_FIXTURE
    #if VOICE_MILL_LIVE
      private func liveMenu() {
        board.show("")
        typing.clear()
        let replay = Bundle.main.url(forResource: "apple-trace", withExtension: "txt") != nil
        board.offer(["Parakeet", replay ? "Apple replay" : "Apple", "Rapid taps"])
        board.onChoice = { [weak self] index in
          guard let self, self.request == nil else { return }
          if index == 2 {
            self.rapidTaps()
          } else {
            self.streamFixture(index == 0 ? .parakeet : .apple)
          }
        }
      }
      private func streamFixture(_ mode: LivePreview.Mode) {
        guard let url = Bundle.main.url(forResource: "audio-test", withExtension: "wav"),
          let file = try? AVAudioFile(forReading: url),
          let pcm = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)),
          (try? file.read(into: pcm)) != nil, let anchor = boundary()
        else { return }
        let audio = Data(bytes: pcm.floatChannelData![0], count: Int(pcm.frameLength) * 4)
        let id = UUID()
        request = id
        target = anchor
        counted = false
        stopped = nil
        down = Date()
        board.show(mode == .apple ? "Live Apple" : "Live Parakeet", recording: true)
        engine.begin { [weak self] result in
          guard let self, self.request == id else { return }
          self.completed(result)
          if self.request == nil, result.text != nil,
            self.board.status.text == "Tracking unavailable"
          {
            self.board.show("Final · " + result.route)
          }
        }
        var trace = [(Int, String)]()
        if mode == .apple,
          let url = Bundle.main.url(forResource: "apple-trace", withExtension: "txt"),
          let events = try? String(contentsOf: url, encoding: .utf8)
        {
          trace = events.split(separator: "\n").compactMap {
            let pair = $0.split(separator: "\t", maxSplits: 1)
            guard pair.count == 2, let time = Int(pair[0]) else { return nil }
            return (time, String(pair[1]))
          }
          board.show("Apple replay", recording: true)
        } else {
          beginPreview(mode, session: id)
        }
        let rate = file.processingFormat.sampleRate
        Task { @MainActor [weak self] in
          let start = ProcessInfo.processInfo.systemUptime
          let size = Int(rate * 0.04) * 4
          for offset in stride(from: 0, to: audio.count, by: size) {
            let end = min(offset + size, audio.count)
            let wait = start + Double(end / 4) / rate - ProcessInfo.processInfo.systemUptime
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self, self.request == id, self.stopped == nil else { return }
            self.receiveAudio(audio.subdata(in: offset..<end), rate)
            guard self.request == id else { return }
            while let event = trace.first, event.0 <= Int(Double(end / 4) * 1000 / rate) {
              self.showDraft(event.1, target: anchor)
              trace.removeFirst()
            }
          }
          guard let self, self.request == id, self.stopped == nil else { return }
          self.stop()
        }
      }

      // Exercise the actual board/controller/proxy. Alternate thumb pairs,
      // releasing the second one first. No generated or recorded touch events.
      private func rapidTaps() {
        let p = textDocumentProxy
        guard let owner = field, p.documentContextBeforeInput?.isEmpty != false,
          p.documentContextAfterInput?.isEmpty != false
        else {
          board.show("Empty field required")
          return
        }
        let phrase = "audio queue coffee bookkeeper beautiful vowels"
        board.show("Rapid taps")
        Task { @MainActor [weak self] in
          let characters = Array(phrase)
          for i in stride(from: 0, to: characters.count, by: 2) {
            guard let self, self.field == owner, self.view.window != nil else { return }
            let fingers = [NSObject(), NSObject()]
            for j in 0..<min(2, characters.count - i) {
              let key = String(characters[i + j])
              self.board.settleTaps(at: ProcessInfo.processInfo.systemUptime)
              if key == " " {
                self.board.type("space")
              } else {
                self.board.tapOrder.land(ObjectIdentifier(fingers[j]), letter: key)
              }
              try? await Task.sleep(for: .milliseconds(18))
              guard self.field == owner, self.view.window != nil else { return }
            }
            for finger in fingers.reversed() {
              if let key = self.board.tapOrder.finish(ObjectIdentifier(finger)) {
                self.board.accessLetter(key)
              }
            }
          }
          guard let self, self.field == owner else { return }
          self.typing.clear()
          self.board.show(
            p.documentContextBeforeInput?.lowercased() == phrase
              ? "Rapid taps passed" : "Check taps")
        }
      }
    #endif
    private func scanTypingGrid() -> Bool {
      board.layoutIfNeeded()
      let width = board.bounds.width - board.safeAreaInsets.left - board.safeAreaInsets.right
      let grid = board.grid(width: width, height: board.bounds.height)
      guard hasDictationKey, board.hand == 0, board.page == 0, width > 0, grid.rowPitch > 0,
        board.letters.count == 26,
        let space = board.currentRows.first(where: { ($0 as? GestureKey)?.key == "space" }),
        let mic = board.currentRows.first(where: { $0.accessibilityLabel == "Dictate" }),
        abs(space.frame.maxX - mic.frame.minX) < 0.5,
        abs(mic.frame.width - grid.control) < 0.5,
        board.hitTest(CGPoint(x: mic.frame.minX - 1, y: mic.frame.midY), with: nil) === space,
        board.hitTest(CGPoint(x: mic.frame.midX, y: mic.frame.midY), with: nil) === mic
      else { return false }
      for (r, row) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
        let keys = Array(row)
        let offset = grid.margin + CGFloat(10 - keys.count) * grid.pitch / 2
        for i in 0..<Int(width) {
          let x = CGFloat(i) + 0.5
          if r == 2 && (x < offset || x >= width - offset) { continue }
          let k = min(keys.count - 1, max(0, Int((x - offset) / grid.pitch)))
          for j in 0..<Int(grid.rowPitch) {
            let p = CGPoint(x: x + board.safeAreaInsets.left,
                            y: grid.bar + CGFloat(r) * grid.rowPitch + CGFloat(j) + 0.5)
            guard let key = board.hitTest(p, with: nil) as? Letter,
              key.letter == String(keys[k]) else { return false }
          }
        }
      }
      return true
    }
    private func exerciseTyping() {
      guard (textDocumentProxy.documentContextBeforeInput ?? "").isEmpty,
        (textDocumentProxy.documentContextAfterInput ?? "").isEmpty, let field
      else { return }
      Task { [weak self] in
        let steps = [
          "h", "i", "space", "space", "delete", "delete", "space", "space", "t", "e", "h", "space",
          "space", "n", "e", "x", "t", "return", "j", "u", "l", "i", "a", "space", "space",
          "a", "u", "t", "o", "c", "o", "r", "e", "c", "t", "space", "delete", "space",
          "k", "e", "y", "b", "o", "r", "d", ",",
        ]
        var issues = [String]()
        if self?.scanTypingGrid() != true { issues.append("grid") }
        for (i, key) in steps.enumerated() {
          guard let self, self.field == field, self.view.window != nil else { return }
          self.board.type(key)
          try? await Task.sleep(for: .milliseconds(85))
          let expected = [
            3: "Hi. ", 4: "Hi ", 5: "Hi", 7: "Hi. ", 11: "Hi. The ", 12: "Hi. The. ",
            16: "Hi. The. Next", 22: "Julia", 24: "Julia. ", 34: "Autocorect",
            35: "Autocorrect ", 36: "Autocorect", 37: "Autocorect ", 45: "Autocorect keyboard,",
          ]
          if let suffix = expected[i],
            self.textDocumentProxy.documentContextBeforeInput?.hasSuffix(suffix) != true
          {
            issues.append("step\(i)")
          }
        }
        guard let self, self.field == field, self.view.window != nil else { return }
        let checks = [
          (
            "autocorrect is still intermittenrtx. for isntwnce its nit working rightbnkw ",
            "For instance it’s not working right now "
          ),
          (
            "itlooks like the top od thekeybjard ia working butthe autocoreevt ",
            "It looks like the top of the keyboard is working but the autocorrect "
          ),
          ("forinstance ornany ", "For instance or any "),
          ("its own ", "Its own "),
          ("im ready ", "I’m ready "),
          ("i think im here ", "I think I’m here "),
          ("ready. im!", "I’m!"),
          ("theyre ready ", "They’re ready "),
          ("milk ans bread ", "Milk and bread "),
          ("ifs, ans, or buts ", "Ifs, ands, or buts "),
          ("check quotws ", "Check quotes "),
          ("check “quotws”", "Check “quotes”"),
          ("we know theyre ready ", "We know they’re ready "),
          ("ready. theyre here ", "They’re here "),
          ("youre next ", "You’re next "),
          ("chrkc this ", "Check this "),
          ("we ran outif ", "We ran out of "),
          ("we need tk ", "We need to "),
          ("savw this ", "Save this "),
          ("again andit ", "Again and it "),
          ("trybto call ", "Try to call "),
          ("thw note adn thst reply ", "The note and that reply "),
          ("we coudl jsut go becuase we shoudl ", "We could just go because we should "),
          ("woudl you check teh mail ", "Would you check the mail "),
          ("it is very hitor miss ", "It is very hit or miss "),
          ("it just diesnt seem right ", "It just doesn’t seem right "),
          ("even on obviously erojg words ", "Even on obviously wrong words "),
          ("thjbfs happen ", "Things happen "),
          ("some thjbfs ", "Some things "),
          ("on your watbback ", "On your way back "),
          ("before yky leave ", "Before you leave "),
          ("a few minutes wbjke ", "A few minutes while "),
          ("and meet uo ", "And meet up "),
          ("thank you brb ", "Thank you brb "),
          ("do yoy know ", "Do you know "),
          ("wrap it uo ", "Wrap it up "),
          ("revenue yoy ", "Revenue yoy "),
          ("we are giung home ", "We are going home "),
          ("jukia will be here ", "Julia will be here "),
          ("we are meetingup ", "We are meeting up "),
          ("on driday and tbursdat ", "On Friday and Thursday "),
          ("my oackagw and pgone ", "My package and phone "),
          ("i can xrice ", "I can drive "),
          ("one hour ", "One hour "),
          ("when youger ", "When you get "), ("we can gofkr ", "We can go for "),
          ("please chrkc ", "Please check "), ("when younger ", "When younger "),
        ]
        for (index, check) in checks.enumerated() {
          let (input, expected) = check
          self.board.type("return")
          for letter in input {
            guard self.field == field, self.view.window != nil else { return }
            self.board.type(letter == " " ? "space" : String(letter))
            try? await Task.sleep(for: .milliseconds(28))
          }
          if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix(expected) != true {
            issues.append("case\(index)")
          }
        }
        // A context correction must use the same reversible edit as spelling.
        self.board.type("return")
        for letter in "a gkkd " {
          guard self.field == field, self.view.window != nil else { return }
          self.board.type(letter == " " ? "space" : String(letter))
          try? await Task.sleep(for: .milliseconds(45))
        }
        if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix("A good ") != true {
          issues.append("context")
        }
        self.board.type("delete")
        try? await Task.sleep(for: .milliseconds(45))
        if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix("A gkkd") != true {
          issues.append("undo")
        }
        // An unresolved miss is eligible only through a verified space.
        // Confirm Backspace and a deliberate choice on a possible initialism.
        for (input, expected) in [("you are vrrg smart ", "You are very smart "),
          ("i had jt on ", "I had jt on ")] {
          self.board.type("return")
          for letter in input {
            guard self.field == field, self.view.window != nil else { return }
            self.board.type(letter == " " ? "space" : String(letter))
            try? await Task.sleep(for: .milliseconds(55))
          }
          if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix(expected) != true {
            issues.append("pair")
          }
          if input.contains("jt") {
            self.typing.select(0, proxy: self.textDocumentProxy)
            try? await Task.sleep(for: .milliseconds(65))
            if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix("I had it on ") != true {
              issues.append("choice")
            }
          }
          self.board.type("delete")
          try? await Task.sleep(for: .milliseconds(65))
          let restored = input.prefix(1).uppercased() + String(input.dropFirst().dropLast())
          if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix(restored) != true {
            issues.append("pairUndo")
          }
        }
        // Re-discovering a host prefix must not grant permission to edit it.
        self.board.type("return")
        for letter in "you are vrrg smart " {
          guard self.field == field, self.view.window != nil else { return }
          if letter == "s" {
            self.typing.clear()
            self.typing.refresh(self.textDocumentProxy)
          }
          self.board.type(letter == " " ? "space" : String(letter))
          try? await Task.sleep(for: .milliseconds(55))
        }
        if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix("You are vrrg smart ") != true {
          issues.append("refresh")
        }
        // A layout update after Shift must not lose a verified word.
        for manual in [false, true] {
          self.board.type("return")
          var keys = manual ? ["a", "space", "shift"] : []
          keys += ["t", "h", "e", "y", "r", "e", "space"]
          for key in keys {
            guard self.field == field, self.view.window != nil else { return }
            self.board.type(key)
            if key == "h" {
              self.typing.applyPatterns(["lk"])
              self.updateTypingLayout(force: true)
            }
            try? await Task.sleep(for: .milliseconds(45))
          }
          let prefix = manual ? "A " : ""
          if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix(prefix + "They’re ") != true {
            issues.append("shift")
          }
          self.board.type("delete")
          try? await Task.sleep(for: .milliseconds(45))
          if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix(prefix + "Theyre") != true {
            issues.append("shiftUndo")
          }
        }
        let sample = PracticeTrace(PracticeRound(.type, 0))
        let previous = self.typing.onCorrection
        self.typing.onCorrection = { sample.correction($0) }
        defer { self.typing.onCorrection = previous }
        for button in [false, true] {
          guard self.field == field, self.view.window != nil else { return }
          self.board.type("return")
          for letter in "the greenbshirt " {
            guard self.field == field, self.view.window != nil else { return }
            self.board.type(letter == " " ? "space" : String(letter))
            try? await Task.sleep(for: .milliseconds(45))
          }
          guard self.field == field, self.view.window != nil else { return }
          if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix("The green shirt ") != true {
            issues.append("split")
          }
          if button {
            self.typing.select(0, proxy: self.textDocumentProxy)
          } else {
            self.board.type("delete")
          }
          try? await Task.sleep(for: .milliseconds(90))
          let expected = button ? "The greenbshirt " : "The greenbshirt"
          if self.textDocumentProxy.documentContextBeforeInput?.hasSuffix(expected) != true {
            issues.append("splitUndo")
          }
        }
        if sample.signals.spaceRepairs != 2 || sample.signals.correctionUndos != 2
          || sample.signals.spaceRepairUndos != 2
        {
          issues.append("counts")
        }
        self.typing.clear()
        self.board.show(issues.isEmpty ? "Typing checks passed" : issues.joined(separator: " "))
      }
    }
    private func sampleAudio() {
      guard let url = Bundle.main.url(forResource: "audio-test", withExtension: "wav"),
        let file = try? AVAudioFile(forReading: url),
        let pcm = AVAudioPCMBuffer(
          pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)),
        (try? file.read(into: pcm)) != nil, let anchor = boundary()
      else {
        board.show("No sample or field")
        return
      }
      let audio = Data(bytes: pcm.floatChannelData![0], count: Int(pcm.frameLength) * 4)
      board.show("Testing keyboard audio", busy: true)
      currentPractice?.signals.usedMic = true
      request = UUID()
      target = anchor
      stopped = Date()
      engine.begin { [weak self] result in
        guard let self, self.boundary() == anchor else { return }
        self.completed(result)
      }
      for start in stride(from: 0, to: audio.count, by: 8192) {
        engine.append(
          audio.subdata(in: start..<min(audio.count, start + 8192)), pcm.format.sampleRate)
      }
      engine.finish()
    }

    // Built only by make fixture. Start in the app's empty scratch field.
    private func exerciseCorrection() {
      guard let anchor = boundary(), textDocumentProxy.documentContextBeforeInput?.isEmpty != false,
        textDocumentProxy.documentContextAfterInput?.isEmpty != false
      else {
        board.show("Empty field required")
        return
      }
      target = anchor
      counted = true
      storeReady = true
      stopped = Date()
      let initial = Vault.read(Vault.stats, initial: Metrics()) ?? Metrics()
      update { $0.attempts += 1 }
      insert("Call Julian")
      Task { [weak self] in
        for key in ["delete", "delete", "delete", "i", "e"] {
          try? await Task.sleep(for: .milliseconds(270))
          guard let self, self.window != nil, self.field == anchor.field, self.position() != nil
          else {
            self?.board.show("Unverified span")
            return
          }
          self.edit(key)
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard let self, self.field == anchor.field else { return }
        self.close(review: .name)
        guard let now = Vault.read(Vault.stats, initial: Metrics()),
          now.result(.wordEdit) == initial.result(.wordEdit) + 1,
          now.counts.wordEdits == initial.counts.wordEdits + 1,
          now.counts.reviews["name"] == (initial.counts.reviews["name"] ?? 0) + 1
        else {
          self.board.show("Counter failure")
          return
        }
        self.board.show("Verified · 1 word · Name")
      }
    }
  #endif
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    updateTypingLayout()
    resizeKeyboard()
  }
  private func resizeKeyboard() {
    let preferred = board.preferredHeight(width: board.bounds.width)
    if height?.constant != preferred { height?.constant = preferred }
  }
  override func viewWillDisappear(_ animated: Bool) {
    pendingSync = false
    lastSyncKey = nil
    shortcut.clear()
    flushTypingMetrics()
    #if VOICE_MILL_PERSONAL
      finalizePendingUndoIfKept(sameFieldCheck: false)
    #endif
    typing.flushSpatial()
    typing.clear()
    board.clearTouches()
    board.stopErase()
    board.endPress()
    unprime()
    if request != nil { fail("Canceled", discard: true) }
    close(lost: true)
    capture.cancel()
    playback.release()
    finishPractice()
    clearTryHandshake()
    super.viewWillDisappear(animated)
  }
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    releaseHeavyResources(dropWords: false, unloadModel: false)
  }
  override func didReceiveMemoryWarning() {
    super.didReceiveMemoryWarning()
    if request == nil {
      releaseHeavyResources(dropWords: view.window == nil, unloadModel: true)
    } else {
      board.releaseCachedViews(keepActivePage: true)
    }
  }
  @objc private func hostDidEnterBackground() {
    releaseHeavyResources(dropWords: false, unloadModel: true)
  }
  private func releaseHeavyResources(dropWords: Bool, unloadModel: Bool) {
    unprime()
    if request != nil { fail("Canceled", discard: true) }
    close(lost: true)
    capture.teardown()
    engine.releaseResources(unload: unloadModel)
    playback.release()
    flushTypingMetrics()
    #if VOICE_MILL_PERSONAL
      clearCommitRing()
    #endif
    typing.flushSpatial()
    typing.releaseTransientState(dropWords: dropWords)
    board.releaseCachedViews(keepActivePage: !dropWords)
  }

  private var field: UUID? { KeyboardDocumentIdentifier.read(from: textDocumentProxy) }
  private func boundary() -> Boundary? {
    guard let id = field, textDocumentProxy.isSecureTextEntry != true else { return nil }
    return Boundary(
      field: id, before: textDocumentProxy.documentContextBeforeInput ?? "",
      after: textDocumentProxy.documentContextAfterInput ?? "",
      selected: textDocumentProxy.selectedText ?? "")
  }
  private func press(at time: TimeInterval) {
    guard !board.typingTest, request == nil, fullAccess, let field,
      textDocumentProxy.isSecureTextEntry != true else { return }
    down = Date(timeIntervalSinceNow: time - ProcessInfo.processInfo.systemUptime)
    first = nil
    primedField = field
    // Start buffering before any catalog reads, model warm-up or tap/hold decision.
    capture.primePress()
    #if !VOICE_MILL_FIXTURE
      if let warmEngine { engine.prepare(nemotron: warmEngine == .nemotron) }
    #endif
  }
  private func unprime() {
    if primedField != nil {
      primedField = nil
      capture.cancelPress()
    }
  }
  private func key(_ text: String) {
    switch text {
    case "mic":
      guard !board.typingTest || request != nil else { return }
      #if VOICE_MILL_PERSONAL
        clearPendingPostSpaceRetype()
        finalizePendingUndoIfKept(sameFieldCheck: false)
      #endif
      shortcut.clear()
      typing.clear()
      if request != nil { stop() } else { start() }
    case "cancel": fail("Canceled", discard: true)
    default:
      guard request == nil else { return }
      typeKey(text)
    }
  }
  private var ordinary: Bool {
    if textDocumentProxy.isSecureTextEntry == true { return false }
    switch textDocumentProxy.keyboardType ?? .default {
    case .default, .asciiCapable, .twitter: return true
    default: return false
    }
  }
  private func scheduleSync() {
    guard !pendingSync else { return }
    pendingSync = true
    DispatchQueue.main.async { [weak self] in
      guard let self, self.pendingSync else { return }
      self.pendingSync = false
      self.syncKeyboard()
    }
  }
  private func syncKeyboard(consumed: Bool = false, suggest: Bool = true) {
    pendingSync = false
    let p = textDocumentProxy
    let document = field
    let changed = focused != document
    let isSecure = p.isSecureTextEntry == true
    let kind = p.keyboardType ?? .default
    let autoCap = p.autocapitalizationType ?? .sentences
    let before = p.documentContextBeforeInput ?? ""
    let after = p.documentContextAfterInput ?? ""
    let selectedEmpty = p.selectedText?.isEmpty != false
    var action = p.returnKeyType ?? .default
    let hasText = p.hasText
    let enablesReturn = p.enablesReturnKeyAutomatically == true
    if changed {
      flushTypingMetrics()
      #if VOICE_MILL_PERSONAL
        clearCommitRing()
      #endif
      finishPractice()
      focused = document
      beginPractice()
      updateTryHandshake()
      typing.clear()
      shortcut.clear()
      board.resetPage()
      if !fullAccess {
        let calibrating = marker?.hasPrefix(PracticeRound.prefix) == true
        let trying = marker?.hasPrefix(PracticeRound.tryPrefix) == true
        board.show(
          calibrating
            ? "Allow Full Access in Settings to calibrate"
            : trying ? "Allow Full Access in Settings" : "")
      }
    }
    if let test = currentPractice, test.round.mode == .type, test.round.runID != nil {
      action = test.round.isLast ? .done : .next
    }
    let key = SyncKey(
      field: document,
      beforeTail: String(before.suffix(16)),
      afterHead: String(after.prefix(8)),
      selectedEmpty: selectedEmpty,
      isSecure: isSecure,
      kind: kind,
      action: action,
      autoCap: autoCap,
      hasText: hasText,
      enablesReturn: enablesReturn,
      suggest: suggest)
    if !consumed && !changed && key == lastSyncKey { return }
    lastSyncKey = key
    let mode: LetterCase
    switch autoCap {
    case .none: mode = .off
    case .words: mode = .words
    case .allCharacters: mode = .all
    default: mode = .sentences
    }
    let isOrdinary = !isSecure && (kind == .default || kind == .asciiCapable || kind == .twitter)
    let automatic = isOrdinary && prefs.autoCap != false && Conventions.upper(before, mode: mode)
    board.context(
      automatic: automatic, consumed: consumed || changed, kind: kind,
      action: action, hasText: hasText,
      enablesReturnAutomatically: enablesReturn)
    #if !(DEBUG && targetEnvironment(simulator) && VOICE_MILL_FIXTURE && VOICE_MILL_LIVE)
      if suggest && request == nil && window == nil {
        typing.refresh(p, field: document, before: before, after: after, selectedEmpty: selectedEmpty, isSecure: isSecure, kind: kind)
      }
    #endif
  }
  private func typeKey(_ key: String) {
    let p = textDocumentProxy
    let now = ProcessInfo.processInfo.systemUptime
    let isSecure = p.isSecureTextEntry == true
    let kind = p.keyboardType ?? .default
    let selected = p.selectedText ?? ""
    let selectedEmpty = selected.isEmpty
    let isOrdinary = !isSecure && (kind == .default || kind == .asciiCapable || kind == .twitter)
    let prose = isOrdinary && selectedEmpty
    let before = p.documentContextBeforeInput ?? ""
    let after = p.documentContextAfterInput ?? ""
    let docID = field
    if let test = key == "\n" ? currentPractice : practiceInput(), test.round.mode == .type {
      let replacing = !selectedEmpty
      if replacing { test.invalidateSequence() }
      let empty = before.isEmpty && after.isEmpty && (replacing || !p.hasText)
      test.key(key, time: now, startingOver: empty)
    }
    let period = prose && prefs.period != false
    defer { syncKeyboard(consumed: true) }
    let currentBoundary: Boundary? =
      period && (key == " " || key == "delete") && !isSecure
      ? docID.map { Boundary(field: $0, before: before, after: after, selected: selected) } : nil
    let step = shortcut.action(
      key, at: currentBoundary, before: before, after: after, now: now)
    if step == .period {
      currentPractice?.periodShortcut()
      #if VOICE_MILL_PERSONAL
        clearPendingPostSpaceRetype()
        dropPendingUndo()
      #endif
      typing.clear()
      edit("delete")
      edit(". ")
      shortcut.rememberPeriod(boundary())
      return
    }
    if step == .undo {
      #if VOICE_MILL_PERSONAL
        clearPendingPostSpaceRetype()
        dropPendingUndo()
      #endif
      typing.clear()
      edit("delete")
      edit("delete")
      edit(" ")
      return
    }
    var value = key
    if prose && prefs.smart != false && p.autocorrectionType != .no {
      if p.smartQuotesType != .no { value = Conventions.quote(key, before: before) }
      if p.smartDashesType != .no && key == "-" && before.hasSuffix("-") && !before.hasSuffix("--")
      {
        #if VOICE_MILL_PERSONAL
          clearPendingPostSpaceRetype()
          dropPendingUndo()
        #endif
        typing.clear()
        edit("delete")
        edit("—")
        return
      }
    }
    let tapPoint = board.lastTapPoint
    if !typing.handle(
      value, at: tapPoint, proxy: p, tracking: window != nil,
      field: docID, before: before, after: after, selectedEmpty: selectedEmpty,
      isSecure: isSecure, kind: kind)
    {
      edit(value)
    }
    #if VOICE_MILL_PERSONAL
      if value.count == 1, let ch = value.first, ch != " ", Conventions.commitsWord(ch) {
        clearPendingPostSpaceRetype()
        dropPendingUndo()
      }
    #endif
    if period && key == " " && Conventions.canEnd(before, after: after) {
      shortcut.rememberSpace(boundary(), at: now)
    }
  }
  private func start() {
    guard fullAccess else {
      unprime()
      board.show("Enable Full Access")
      return
    }
    guard let anchor = boundary() else {
      unprime()
      board.show("Field unavailable")
      return
    }
    guard primedField == anchor.field else {
      unprime()
      board.show("Field changed · Try again")
      return
    }
    close()
    // Freeze the recognizer and draft policy together on each mic press.
    let settings = Vault.read(Vault.settings, initial: Preferences()) ?? prefs
    let plan = resolvedSpeechPlan(for: settings)
    #if !VOICE_MILL_FIXTURE
      if !plan.hasLocalModel && !appleBackupAvailable {
        unprime()
        board.show("Download speech model in Voice Mill")
        return
      }
    #endif
    primedField = nil
    target = anchor
    stopped = nil
    delivered = nil
    let id = UUID()
    request = id
    if let test = currentPractice {
      test.invalidateSequence()
      test.signals.usedMic = true
    }
    counted = practice == nil && storeReady && prefs.tracking
    reportAttempt =
      counted && ReportStore.available && prefs.reporting == true
      ? ReportAttempt(day: ReviewCalendar.day(), first: !hasStarted) : nil
    hasStarted = true
    notedStart = false
    board.show("Starting…", recording: true)
    if prefs.interruptPlayback { playback.pause() }
    engine.begin(
      preferApple: plan.engine == .apple, hints: Array(prefs.rules.prefix(80).map(\.intended))
    ) { [weak self] result in
      guard let self, self.request == id else { return }
      self.completed(result)
    }
    beginPreview(plan.preview, session: id)
    if plan.engine == .nemotron && (plan.preview == nil || previewUnavailable) {
      engine.preview(.nemotron) { _, _ in }
    }
    watchdog = after(7) { $0.fail("No audio · Try again") }
    limit = after(59) { $0.stop() }
    // Replaying buffered events can synchronously finish a failed attempt.
    update { $0.attempts += 1 }
    capture.commitPress()
    guard request == id else { return }
    record { _, _ in }
  }
  private func record(_ change: (inout BuildStats, ReportAttempt) -> Void) {
    guard let attempt = reportAttempt,
      let raw = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
      let build = Int(raw)
    else { return }
    do {
      try ReportStore.record(day: attempt.day, build: build) { row in
        if !notedStart { row.attempts += 1 }
        change(&row, attempt)
      }
      notedStart = true
    } catch {
      // A storage failure must never interrupt a live recording.
      reportAttempt = nil
      Vault.save("reportError.v1", true)
    }
  }
  private func completed(_ result: SpeechResult) {
    guard let text = result.text else {
      update { $0.lastSpeech = result.route }
      if result.route.contains("missingModel") {
        fail("Download speech model in Voice Mill", discard: true)
        return
      }
      if engine.canRetry { offerRetry() } else { fail(result.route) }
      return
    }
    if text.isEmpty {
      if result.route == "no audio", first == nil {
        fail("No audio · Try again")
        return
      }
      fail("", discard: true)
      typing.refresh(textDocumentProxy)
      return
    }
    insert(text, speech: result)
  }
  private func offerRetry() {
    draft.end(textDocumentProxy)
    guard request != nil, boundary() == target else {
      fail("Field changed · Retry")
      return
    }
    limit?.invalidate()
    pendingRetry = true
    if let test = currentPractice { test.signals.retries = (test.signals.retries ?? 0) + 1 }
    record { stats, _ in stats.retryOffers += 1 }
    board.show("Speech unavailable", busy: true)
    board.offer(["Retry recording", "Discard"], retry: true)
    limit = after(120) { $0.fail("Recording expired") }
  }
  private func retry() {
    guard let id = request, engine.canRetry, target == boundary() else {
      fail("Field changed · Retry")
      return
    }
    pendingRetry = false
    stopped = Date()
    delivered = stopped
    board.show("Retrying…", busy: true)
    limit?.invalidate()
    limit = after(70) { $0.recognitionTimeout() }
    reportAttempt?.retried = true
    record { stats, _ in stats.retries += 1 }
    engine.retry { [weak self] result in
      guard let self, self.request == id else { return }
      self.completed(result)
    }
  }
  private func recognitionTimeout() {
    if engine.canRetry {
      engine.suspendForRetry()
      update { $0.lastSpeech = "timeout" }
      offerRetry()
    } else {
      fail("Timed out · Try again")
    }
  }
  private func stop() {
    guard request != nil, stopped == nil else { return }
    if let anchor = target, !matchesTarget(anchor) {
      failForChangedField()
      return
    }
    holding = false
    let end = Date()
    stopped = end
    if let test = currentPractice, test.round.mode == .speak {
      test.signals.micToStopMS = Self.ms(end, down)
    }
    board.show(engine.hasAudio ? "Transcribing…" : "", busy: true)
    limit?.invalidate()
    limit = after(5) { $0.fail("Mic timeout") }
    #if DEBUG && targetEnvironment(simulator) && VOICE_MILL_FIXTURE && VOICE_MILL_LIVE
      finishedAudio()
    #else
      capture.stop()
    #endif
  }
  private func finishedAudio() {
    playback.release()
    guard request != nil else { return }
    limit?.invalidate()
    watchdog?.invalidate()
    watchdog = nil
    limit = after(70) { $0.recognitionTimeout() }
    delivered = Date()
    if let test = currentPractice, test.round.mode == .speak {
      engine.finish { margins in
        test.signals.audioMS = margins.durationMS
        test.signals.leadingQuietMS = margins.leadingMS
        test.signals.trailingQuietMS = margins.trailingMS
      }
    } else {
      engine.finish()
    }
  }
  private func after(
    _ seconds: Double, _ block: @escaping @MainActor (KeyboardViewController) -> Void
  ) -> Timer {
    Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { if let self { block(self) } }
    }
  }
  private func reset() {
    holding = false
    pendingRetry = false
    request = nil
    target = nil
    limit?.invalidate()
    limit = nil
    watchdog?.invalidate()
    watchdog = nil
    playback.release()
  }
  private func fail(_ message: String, discard: Bool = false) {
    guard request != nil else { return }
    reset()
    draft.end(textDocumentProxy)
    capture.cancel()
    engine.cancel()
    if !discard { currentPractice?.signals.failures += 1 }
    score(discard ? .discardedOrRetried : .failedBeforeInsertion)
    counted = false
    board.show(message, transient: message == "Canceled" || message == "Discarded")
  }
  private func insert(_ words: String, speech: SpeechResult? = nil) {
    let ready = Date()
    guard let stop = stopped, let anchor = target, matchesTarget(anchor), view.window != nil else {
      failForChangedField()
      return
    }
    let text = Cleanup.apply(words, rules: prefs.rules)
    guard !text.isEmpty else {
      fail("Nothing heard")
      return
    }
    var before = textDocumentProxy.documentContextBeforeInput ?? ""
    if draft.active {
      guard let original = draft.base(textDocumentProxy, target: anchor) else {
        failForChangedField()
        return
      }
      before = original
    }
    let after = textDocumentProxy.documentContextAfterInput ?? ""
    let prefix = before.last.map { $0.isWhitespace || "([{“".contains($0) ? "" : " " } ?? ""
    let result = text.hasPrefix("\n") ? text : prefix + text
    // Some hosts ignore marked text. Clear only our verified mark, then
    // insert via the normal path even when the host displayed no draft.
    if draft.active {
      draft.end(textDocumentProxy)
      guard request != nil, boundary() == anchor else {
        fail("Field changed · Retry")
        return
      }
    }
    reset()
    textDocumentProxy.insertText(result)
    let end = Date()
    syncKeyboard(consumed: true)
    let start = first.map { Self.ms($0, down) }
    var measurement: SpeechTiming?
    if let speech, let delivered {
      measurement = SpeechTiming(
        capture: Self.ms(delivered, stop), recognition: Self.ms(ready, delivered),
        insertion: Self.ms(end, ready), inference: speech.inferenceMS, early: speech.overlapped,
        route: speech.route, total: Self.ms(end, stop), preview: previewMode,
        firstDraftMS: firstDraftMS)
    }
    if let test = currentPractice, test.round.mode == .speak {
      test.spoken(
        text, recognized: words, start: start, draft: firstDraftMS, finish: Self.ms(end, stop),
        route: speech?.route)
      test.signals.captureMS = measurement?.capture
      test.signals.recognitionMS = measurement?.recognition
      test.signals.insertionMS = measurement?.insertion
      // Only a completed insertion can advance a Speak round. A live draft
      // can appear (and even match the target) long before Stop.
      if test.round.runID != nil, test.signals.interrupted != true {
        Vault.save(PracticeRound.speechReadyKey, test.round.id)
      }
    }
    update { stats in
      if let measurement {
        stats.lastSpeech = measurement.route
        stats.timing = measurement
      }
      stats.inserts += 1
      if let start { stats.start = Array((stats.start + [start]).suffix(100)) }
      stats.finish = Array((stats.finish + [Self.ms(end, stop)]).suffix(100))
    }
    if let measurement {
      reportAttempt?.engine = Engine(measurement.route)
      record { row, attempt in attempt.inserted(&row, timing: measurement, start: start) }
    }
    guard counted else {
      reportAttempt = nil
      board.show(storeReady ? "" : "Tracking unavailable")
      return
    }
    window = Correction(field: anchor.field, before: before, after: after, inserted: result)
    observedID = UUID()
    board.show("Feedback", feedback: true)
    expiry = self.after(30) { $0.close() }
    verifySoon()
  }
  private static func ms(_ end: Date, _ start: Date) -> Int {
    max(0, Int(end.timeIntervalSince(start) * 1000))
  }

  private func score(
    _ observation: FeedbackMeter.Observation, _ review: FeedbackMeter.Review? = nil
  ) {
    var totals: FeedbackMeter.Totals?
    update { totals = $0.score(observation, review) }
    if let totals { record { row, attempt in attempt.score(&row, totals: totals) } }
    reportAttempt = nil
  }

  private func update(_ change: (inout Metrics) -> Void) {
    guard counted else { return }
    guard var stats = Vault.read(Vault.stats, initial: Metrics()) else {
      counted = false
      storeReady = false
      return
    }
    change(&stats)
    if !Vault.save(Vault.stats, stats) {
      counted = false
      storeReady = false
    }
  }
  private func position() -> Range<Int>? {
    guard window != nil else { return nil }
    let proxy = textDocumentProxy
    let id = field
    return window?.position(
      field: id, before: proxy.documentContextBeforeInput ?? "",
      selected: proxy.selectedText ?? "", after: proxy.documentContextAfterInput ?? "")
  }
  // A key can cause both selection and text callbacks. Verify the latest
  // state once per interval, even during a continuous burst of edits.
  private var pendingVerification: UUID?
  private func verifySoon() {
    guard let id = observedID, pendingVerification != id else { return }
    pendingVerification = id
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
      guard let self, self.observedID == id else { return }
      self.pendingVerification = nil
      guard self.position() != nil else {
        self.close(lost: true)
        return
      }
      if let w = self.window {
        self.lastVerifiedEdit = w.revised == w.original ? nil : w.observation
      }
    }
  }
  override func textDidChange(_ textInput: (any UITextInput)?) {
    super.textDidChange(textInput)
    if let target, !matchesTarget(target) { failForChangedField() }
    scheduleSync()
    verifySoon()
  }
  override func selectionDidChange(_ textInput: (any UITextInput)?) {
    super.selectionDidChange(textInput)
    if draft.active, let target, !matchesTarget(target) { failForChangedField() }
    if pendingRetry && boundary() != target { fail("Field changed", discard: true) }
    scheduleSync()
    verifySoon()
  }
  private func erase(_ suffix: String) {
    guard !suffix.isEmpty, request == nil else { return }
    currentPractice?.key("delete", time: ProcessInfo.processInfo.systemUptime)
    #if VOICE_MILL_PERSONAL
      clearPendingPostSpaceRetype()
      dropPendingUndo()
    #endif
    typing.clear()
    shortcut.clear()
    if window != nil {
      if let range = position(), range.isEmpty {
        let span = (range.lowerBound - suffix.count)..<range.lowerBound
        switch window?.change(span, to: "") {
        case .tracked: break
        case .discarded: close(forced: .discardedOrRetried)
        default: close(lost: true)
        }
      } else {
        close(lost: true)
      }
    }
    for _ in suffix { textDocumentProxy.deleteBackward() }
    syncKeyboard(consumed: true)
    verifySoon()
  }
  private func edit(_ text: String, literal: Bool = false) {
    let deleting = !literal && text == "delete"
    if let range = position() {
      let actual = deleting && range.isEmpty ? (range.lowerBound - 1)..<range.lowerBound : range
      let saved = window?.observation
      switch window?.change(actual, to: deleting ? "" : text) {
      case .continuation: close(forced: saved)
      case .discarded: close(forced: .discardedOrRetried)
      case .lost, nil: close(lost: true)
      case .tracked: break
      }
    } else if window != nil {
      close(lost: true)
    }
    if deleting { textDocumentProxy.deleteBackward() } else { textDocumentProxy.insertText(text) }
    verifySoon()
  }
  private func close(
    review: FeedbackMeter.Review? = nil, lost: Bool = false,
    forced: FeedbackMeter.Observation? = nil
  ) {
    guard window != nil else { return }
    let verified = !lost && position() != nil
    let observation = forced ?? (verified ? window?.observation : lastVerifiedEdit) ?? .lost
    if verified, ordinary, review == .name || review == .usable,
      let word = PersonalWords.correction(observation)
    {
      typing.learn(word)
    }
    score(observation, review)
    expiry?.invalidate()
    expiry = nil
    window = nil
    observedID = nil
    pendingVerification = nil
    lastVerifiedEdit = nil
    counted = false
    board.show(review == nil ? "" : "Saved", transient: review != nil)
  }
}
