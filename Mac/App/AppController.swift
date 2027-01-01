import AppKit
import AVFoundation
import Foundation
import Observation
import ServiceManagement
import SwiftUI

enum PillState: Equatable {
  case idle
  case recordingHold
  case recordingHandsFree
  case preparingModel
  case transcribing
  case formatting
  case toast(PillToast)
}

struct PillToast: Equatable, Identifiable {
  let id = UUID()
  var message: String
  var symbol: String
  var actionTitle: String?
  var actionKind: ActionKind?

  enum ActionKind: Equatable {
    case recoverCancelled
    case copyLast
    case openSettings
  }
}

private final class LockedSegmenter: @unchecked Sendable {
  private let lock = NSLock()
  private var segmenter = IncrementalSegmenter()

  func reset(maxDurationSeconds: Int) {
    lock.withLock {
      segmenter = IncrementalSegmenter(maxDurationSeconds: maxDurationSeconds)
    }
  }

  func append(_ samples: [Float]) -> IncrementalSegmenter.AppendResult {
    lock.withLock {
      segmenter.append(samples)
    }
  }

  func finish() -> (hasSpeech: Bool, tail: IncrementalSegmenter.SealedChunk?) {
    lock.withLock {
      (segmenter.hasDetectedSpeech, segmenter.finish())
    }
  }
}

@MainActor
@Observable
final class AppController {
  var prefs: MacPreferences {
    didSet {
      guard isLoaded, prefs != oldValue else { return }
      MacPreferencesStore.save(prefs)
      applyPreferencesChange(from: oldValue)
    }
  }

  var history: [TranscriptEntry] = []
  var stats: LocalUsageStats = LocalUsageStats()
  private(set) var editCounts = FeedbackMeter.Totals()
  private(set) var editStorageWarning: String?
  @ObservationIgnored private var editGeneration = UUID()
  @ObservationIgnored private var pendingEdit: DictationObservation?
  @ObservationIgnored private var editTimer: Task<Void, Never>?
  @ObservationIgnored private var verifiedInsertion = false
  private static var editCountsURL: URL {
    MacStoragePaths.supportDirectory.appendingPathComponent("dictation_edits.json")
  }

  // Live dictation & floating pill UI state
  var pillState: PillState = .idle
  var audioLevels: [Float] = Array(repeating: 0.06, count: 16)
  var recordingElapsed: TimeInterval = 0
  var liveTranscriptPreview: String = ""
  var lastTranscript: String?
  var lastStatusMessage: String = "Ready"
  var pillHiddenUntil: Date?

  // System & permission state
  var microphoneAuthorized = false
  var accessibilityTrusted = false
  var fnKeyUsage: FnKeyUsage?
  var availableMics: [AudioInputDevice] = []
  var foundationModelAvailable = false
  var appleSpeechInstalled = false
  var parakeetAvailable = false
  var nemotronAvailable = false
  var isSpeechModelWarming = false
  var isSpeechModelReady = false
  var launchAtLoginEnabled = false

  // Recovery buffer for >3 s cancelled runs
  private var cancelledRecoveryText: String?

  // Core subsystems
  @ObservationIgnored weak var meetings: MeetingSession?
  let hotkeyMonitor = HotkeyMonitor()
  let modelDownloader = MacModelDownloader()
  private let audioCapture = MacAudioCapture()
  private let speechEngine = MacSpeechEngine()
  private let textInserter = TextInserter()
  private let formatterPipeline = FormatterPipeline()
  private var pillPanel: FloatingPillPanel?

  private struct AudioPacket: Sendable {
    let samples: [Float]
    let sealed: [IncrementalSegmenter.SealedChunk]
    let reachedMaxDuration: Bool
  }

  // Active recording session state
  private var isLoaded = false
  nonisolated private let segmentBox = LockedSegmenter()
  nonisolated private let audioDispatcher = OrderedAudioDispatcher<AudioPacket>()
  private var audioConsumerTask: Task<Void, Never>?
  private var incrementalFormatter: IncrementalFormatter?
  private var activeCursorContext = CursorContext()
  private var activeStyle: StyleProfile = .formalDefault
  private var activeCategory: AppCategory = .other
  private var recordingStartTime: Date?
  private var elapsedTimer: Task<Void, Never>?
  private var toastDismissTask: Task<Void, Never>?
  private var permissionPollTask: Task<Void, Never>?
  private var accessibilityWatchTask: Task<Void, Never>?
  private var audioDeviceWatcher: AudioDeviceWatcher?
  private var lifecycleObservers: [NSObjectProtocol] = []
  private var sessionToken = UUID()
  private var processingTask: Task<Void, Never>?

  var activeMicDevice: AudioInputDevice? {
    if let uid = prefs.preferredMicUID,
      let matched = availableMics.first(where: { $0.uid == uid })
    {
      return matched
    }
    return AudioDeviceManager.defaultInputDevice()
  }

  var activeMicIsBluetooth: Bool {
    activeMicDevice?.isBluetooth == true
  }

  var isPillCurrentlyHidden: Bool {
    if let until = pillHiddenUntil, until > Date() {
      return pillState == .idle
    }
    if prefs.pillVisibility == .whileRecordingOnly {
      return pillState == .idle
    }
    return false
  }

  init() {
    if MeetingSession.isSample {
      self.prefs = MacPreferences()
      return
    }
    let loaded = MacPreferencesStore.load()
    self.prefs = loaded
    self.history = TranscriptHistoryStore.load(
      retention: loaded.historyRetention,
      privacyMode: loaded.privacyMode
    )
    self.stats = TranscriptHistoryStore.loadStats()
    if let data = try? Data(contentsOf: Self.editCountsURL),
      let counts = try? JSONDecoder().decode(FeedbackMeter.Totals.self, from: data)
    {
      self.editCounts = counts
    }
    self.lastTranscript = history.first?.formattedText
    self.isLoaded = true
    configureSubsystems()
    refreshSystemStatus()
  }

  func start() {
    hotkeyMonitor.updateConfig(prefs.hotkey)
    hotkeyMonitor.start()
    ensurePillPanel()
    updatePillVisibility()
    startAccessibilityTrustWatchIfNeeded()
    startAudioDeviceWatcher()
    installLifecycleObservers()

    modelDownloader.onModelInstalled = { [weak self] id in
      guard let self else { return }
      self.refreshSystemStatus()
      let matchesActive =
        ((id == .fluidSpeechPro || id == .fluidSpeechMini || id == .parakeet) && self.prefs.speechEngine == .parakeet)
        || (id == .nemotron && self.prefs.speechEngine == .nemotron)
      if matchesActive {
        let engine = self.prefs.speechEngine
        let unloadMins = self.prefs.idleUnloadMinutes
        self.isSpeechModelWarming = true
        self.isSpeechModelReady = false
        Task.detached(priority: .userInitiated) { [speechEngine = self.speechEngine] in
          await speechEngine.warm(engine: engine, idleUnloadMinutes: unloadMins)
          let ready = await (engine == .parakeet ? speechEngine.isParakeetLoaded : speechEngine.isNemotronLoaded)
          await MainActor.run { [weak self] in
            self?.isSpeechModelWarming = false
            self?.isSpeechModelReady = ready
          }
        }
      }
    }
    modelDownloader.ensureDefaultModelIfNeeded()

    // Warm speech model, Edge ONNX, EnglishContext, FoundationModels, and Apple backup
    // CONCURRENTLY at launch so nothing serializes behind Core ML initialization.
    let engine = prefs.speechEngine
    let unloadMins = prefs.idleUnloadMinutes
    let defaultStyle = AppStyleRouter.resolve(bundleID: nil, config: prefs.styles).profile

    isSpeechModelWarming = (engine != .apple)
    isSpeechModelReady = (engine == .apple)

    Task.detached(priority: .userInitiated) { [speechEngine] in
      await speechEngine.warm(engine: engine, idleUnloadMinutes: unloadMins)
      let ready = await (engine == .parakeet ? speechEngine.isParakeetLoaded : speechEngine.isNemotronLoaded)
      await MainActor.run { [weak self] in
        self?.isSpeechModelWarming = false
        self?.isSpeechModelReady = ready || engine == .apple
      }
    }

    Task.detached(priority: .userInitiated) { [formatterPipeline] in
      await formatterPipeline.prewarm(for: defaultStyle)
    }

    Task { [weak self] in
      let installed = await LocalSpeech.installed()
      self?.appleSpeechInstalled = installed
    }
  }

  func shutdown() {
    finishEditObservation(lost: true)
    hotkeyMonitor.stop()
    audioCapture.stop()
    audioDispatcher.finish()
    audioConsumerTask?.cancel()
    audioConsumerTask = nil
    audioDeviceWatcher?.stop()
    audioDeviceWatcher = nil
    for observer in lifecycleObservers {
      NotificationCenter.default.removeObserver(observer)
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    lifecycleObservers.removeAll()
    elapsedTimer?.cancel()
    toastDismissTask?.cancel()
    permissionPollTask?.cancel()
    accessibilityWatchTask?.cancel()
    accessibilityWatchTask = nil
    pillPanel?.close()
  }

  // MARK: - Subsystems & Wiring

  private func configureSubsystems() {
    hotkeyMonitor.onEffect = { [weak self] effect in
      self?.handleHotkeyEffect(effect)
    }
    hotkeyMonitor.onPasteLastShortcut = { [weak self] in
      self?.pasteLastTranscript()
    }

    audioCapture.onLevel = { [weak self] level in
      Task { @MainActor [weak self] in
        self?.pushAudioLevel(level)
      }
    }

    audioCapture.onDeviceChange = { [weak self] in
      Task { @MainActor [weak self] in
        self?.availableMics = AudioDeviceManager.inputDevices()
      }
    }

    let box = segmentBox
    let dispatcher = audioDispatcher
    audioCapture.onSamples = { samples in
      let appendResult = box.append(samples)
      dispatcher.yield(
        AudioPacket(
          samples: samples,
          sealed: appendResult.sealed,
          reachedMaxDuration: appendResult.reachedMaxDuration
        )
      )
    }
  }

  private func ensurePillPanel() {
    guard pillPanel == nil else { return }
    let panel = FloatingPillPanel(controller: self)
    panel.anchor = prefs.pillAnchor
    pillPanel = panel
  }

  private func applyPreferencesChange(from previous: MacPreferences) {
    if !prefs.measuringEdits { cancelEditObservation() }
    if prefs.hotkey != previous.hotkey {
      hotkeyMonitor.updateConfig(prefs.hotkey)
    }
    if prefs.pillAnchor != previous.pillAnchor {
      pillPanel?.anchor = prefs.pillAnchor
      pillPanel?.reposition(animated: true)
    }
    if prefs.pillVisibility != previous.pillVisibility {
      updatePillVisibility()
    }
    if prefs.speechEngine != previous.speechEngine {
      let engine = prefs.speechEngine
      let unload = prefs.idleUnloadMinutes
      isSpeechModelWarming = (engine != .apple)
      isSpeechModelReady = (engine == .apple)
      Task.detached(priority: .userInitiated) { [speechEngine] in
        await speechEngine.warm(engine: engine, idleUnloadMinutes: unload)
        let ready = await (engine == .parakeet ? speechEngine.isParakeetLoaded : speechEngine.isNemotronLoaded)
        await MainActor.run { [weak self] in
          self?.isSpeechModelWarming = false
          self?.isSpeechModelReady = ready || engine == .apple
        }
      }
    }
    if prefs.privacyMode != previous.privacyMode || prefs.historyRetention != previous.historyRetention {
      if prefs.privacyMode || prefs.historyRetention == .off {
        history.removeAll()
        TranscriptHistoryStore.clearDisk()
      } else {
        history = TranscriptHistoryStore.prune(history, retention: prefs.historyRetention)
        TranscriptHistoryStore.save(history, retention: prefs.historyRetention, privacyMode: prefs.privacyMode)
      }
    }
  }

  // MARK: - Hotkey Effects

  private func handleHotkeyEffect(_ effect: HotkeyStateMachine.Effect) {
    switch effect {
    case .startCapture(let handsFree):
      startRecording(handsFree: handsFree)
    case .promoteToHolding:
      if recordingStartTime != nil {
        pillState = .recordingHold
        playCue(start: true)
        updatePillVisibility()
      }
    case .promoteToHandsFree:
      if recordingStartTime != nil {
        pillState = .recordingHandsFree
        playCue(start: true)
        updatePillVisibility()
      }
    case .discardSilent:
      discardRecording(showRecoverToast: false)
    case .stopAndTranscribe:
      stopAndTranscribe()
    case .cancelRecording:
      discardRecording(showRecoverToast: true)
    case .scheduleHoldTimer, .scheduleDoubleTapTimer, .cancelTimers:
      break
    }
  }

  // MARK: - Dictation Lifecycle

  func toggleHandsFreeManually() {
    if hotkeyMonitor.machine.isRecording {
      hotkeyMonitor.triggerExternal(.externalStop)
    } else {
      hotkeyMonitor.triggerExternal(.externalStartHandsFree)
    }
  }

  func stopManually() {
    hotkeyMonitor.triggerExternal(.externalStop)
  }

  func cancelManually() {
    hotkeyMonitor.triggerExternal(.externalCancel)
  }

  private func startRecording(handsFree: Bool) {
    if meetings?.busyRecording == true {
      hotkeyMonitor.triggerExternal(.externalCancel)
      return
    }
    guard microphoneAuthorized else {
      requestMicrophonePermission()
      showToast(PillToast(
        message: "Microphone access required",
        symbol: "mic.slash",
        actionTitle: "Settings",
        actionKind: .openSettings
      ))
      hotkeyMonitor.triggerExternal(.externalCancel)
      return
    }

    toastDismissTask?.cancel()
    processingTask?.cancel()
    audioDispatcher.finish()
    audioConsumerTask?.cancel()
    audioConsumerTask = nil
    sessionToken = UUID()
    let currentToken = sessionToken

    liveTranscriptPreview = ""
    cancelledRecoveryText = nil
    recordingElapsed = 0
    recordingStartTime = Date()
    audioLevels = Array(repeating: 0.06, count: 16)

    // Arm the segmenter and FIFO stream and start audio capture FIRST so zero onset audio
    // is clipped while Accessibility IPC or actor session setup runs.
    segmentBox.reset(maxDurationSeconds: max(60, prefs.maxHandsFreeMinutes * 60))
    let audioStream = audioDispatcher.beginStream()

    do {
      try audioCapture.start(preferredDeviceUID: prefs.preferredMicUID)
    } catch {
      audioDispatcher.finish()
      recordingStartTime = nil
      finishEditObservation(lost: true)
      showToast(PillToast(message: "Microphone unavailable", symbol: "exclamationmark.triangle"))
      hotkeyMonitor.triggerExternal(.externalCancel)
      return
    }

    // Snapshot target app & cursor context while onset audio safely buffers in `audioStream`.
    finishEditObservation()
    activeCursorContext = ContextInspector.capture()
    let resolved = AppStyleRouter.resolve(bundleID: activeCursorContext.appBundleID, config: prefs.styles)
    activeCategory = resolved.category
    activeStyle = resolved.profile

    let incFormatter = IncrementalFormatter(
      pipeline: formatterPipeline,
      style: activeStyle,
      category: activeCategory,
      rules: prefs.rules,
      snippets: prefs.snippets,
      enableScratchThat: prefs.enableScratchThat,
      fastPathCleanBlocks: prefs.usesFastPathCleanBlocks
    )
    self.incrementalFormatter = incFormatter

    // Prewarm Edge + FoundationModels in the background while the user speaks so cold-start
    // latency overlaps completely with recording.
    let styleForPrewarm = activeStyle
    Task(priority: .utility) { [formatterPipeline] in
      await formatterPipeline.prewarm(for: styleForPrewarm)
    }

    let engine = prefs.speechEngine
    let unload = prefs.idleUnloadMinutes
    let speechEngine = self.speechEngine
    audioConsumerTask = Task { [weak self] in
      await speechEngine.beginSession(engine: engine, idleUnloadMinutes: unload) { [weak self] segmentText, pauseMS in
        guard let self else { return }
        await incFormatter.appendSegment(segmentText, trailingPauseMS: pauseMS)
        await MainActor.run {
          guard self.sessionToken == currentToken else { return }
          if !self.liveTranscriptPreview.isEmpty { self.liveTranscriptPreview += " " }
          self.liveTranscriptPreview += segmentText
        }
      }

      // If models were unloaded during a long idle stretch, re-warm immediately while the user speaks (~116 ms).
      if engine != .apple {
        let ready = await (engine == .parakeet ? speechEngine.isParakeetLoaded : speechEngine.isNemotronLoaded)
        if !ready {
          Task.detached(priority: .userInitiated) {
            await speechEngine.warm(engine: engine, idleUnloadMinutes: unload)
          }
        }
      }

      // Drain every audio packet in strict FIFO order (including onset samples buffered before beginSession).
      for await packet in audioStream {
        guard !Task.isCancelled else { break }
        for chunk in packet.sealed {
          await speechEngine.enqueueParakeetChunk(chunk)
        }
        await speechEngine.appendLiveSamples(packet.samples)
        if packet.reachedMaxDuration {
          await MainActor.run { [weak self] in
            guard let self, self.sessionToken == currentToken else { return }
            self.hotkeyMonitor.triggerExternal(.externalStop)
          }
        }
      }
    }

    if handsFree {
      pillState = .recordingHandsFree
      playCue(start: true)
    }
    startElapsedTimer()
    updatePillVisibility()
  }

  private func discardRecording(showRecoverToast: Bool) {
    let elapsed = recordingStartTime.map { Date().timeIntervalSince($0) } ?? 0
    let draft = liveTranscriptPreview.trimmingCharacters(in: .whitespacesAndNewlines)

    audioCapture.stop()
    audioDispatcher.finish()
    let consumer = audioConsumerTask
    audioConsumerTask = nil
    consumer?.cancel()
    elapsedTimer?.cancel()
    elapsedTimer = nil
    recordingStartTime = nil
    recordingElapsed = 0

    let inc = incrementalFormatter
    incrementalFormatter = nil
    Task {
      await consumer?.value
      await inc?.cancel()
      await speechEngine.cancelSession()
    }

    if showRecoverToast && elapsed >= 3.0 && !draft.isEmpty {
      cancelledRecoveryText = draft
      showToast(
        PillToast(
          message: "Recording cancelled",
          symbol: "arrow.uturn.backward.circle",
          actionTitle: "Recover",
          actionKind: .recoverCancelled
        ),
        durationSeconds: 5.0
      )
    } else {
      pillState = .idle
      updatePillVisibility()
    }
  }

  private func stopAndTranscribe() {
    guard let startedAt = recordingStartTime else {
      pillState = .idle
      updatePillVisibility()
      return
    }

    let duration = Date().timeIntervalSince(startedAt)
    audioCapture.stop()
    audioDispatcher.finish()
    let consumer = audioConsumerTask
    audioConsumerTask = nil
    elapsedTimer?.cancel()
    elapsedTimer = nil
    recordingStartTime = nil
    playCue(start: false)

    let (hasSpeech, tailChunk) = segmentBox.finish()

    guard hasSpeech || !liveTranscriptPreview.isEmpty else {
      let inc = incrementalFormatter
      incrementalFormatter = nil
      consumer?.cancel()
      Task {
        await consumer?.value
        await inc?.cancel()
        await speechEngine.cancelSession()
      }
      pillState = .idle
      updatePillVisibility()
      return
    }

    if isSpeechModelWarming && !appleSpeechInstalled {
      pillState = .preparingModel
    } else {
      pillState = .transcribing
    }
    updatePillVisibility()

    // Re-capture cursor context right at Stop so if user clicked into a box during Hands-Free,
    // we honor the final focused target app and caret context!
    let finalCursor = ContextInspector.capture()
    let resolved = AppStyleRouter.resolve(bundleID: finalCursor.appBundleID, config: prefs.styles)
    let style = resolved.profile
    let category = resolved.category
    let rules = prefs.rules
    let snippets = prefs.snippets
    let scratchThat = prefs.enableScratchThat
    let fastPath = prefs.usesFastPathCleanBlocks
    let unload = prefs.idleUnloadMinutes
    let hints = rules.map(\.intended).filter { !$0.isEmpty }
    let incFormatter = incrementalFormatter
    incrementalFormatter = nil
    let token = sessionToken

    processingTask = Task { [weak self] in
      guard let self else { return }
      do {
        // Ensure all buffered audio packets have drained into `speechEngine` in strict FIFO order.
        await consumer?.value
        guard !Task.isCancelled, self.sessionToken == token else { return }

        let speechResult = try await self.speechEngine.finishSession(
          finalTailChunk: tailChunk,
          hints: hints,
          idleUnloadMinutes: unload
        )
        guard !Task.isCancelled, self.sessionToken == token else { return }

        self.pillState = .formatting
        let formatted: FormattedResult
        if speechResult.preservesIncrementalOutput, let incFormatter, style == self.activeStyle {
          // Every background segment (Parakeet or Nemotron) was already awaited into `incFormatter`
          // in strict order; append only the unstreamed final tail segment.
          formatted = await incFormatter.finish(finalTail: speechResult.unstreamedTailText, cursor: finalCursor)
        } else {
          await incFormatter?.cancel()
          var pauseMap = [Int: Int]()
          var runningWords = 0
          for seg in speechResult.segments {
            let count = seg.text.split(whereSeparator: \.isWhitespace).count
            runningWords += count
            if seg.trailingPauseMS > 0 && runningWords > 0 {
              pauseMap[runningWords - 1] = seg.trailingPauseMS
            }
          }
          formatted = await self.formatterPipeline.format(
            speechResult.text,
            style: style,
            category: category,
            rules: rules,
            snippets: snippets,
            cursor: finalCursor,
            pauseMSAfterWord: pauseMap,
            enableScratchThat: scratchThat,
            fastPathCleanBlocks: fastPath,
            liveBudget: fastPath ? LiveFormattingBudget() : nil
          )
        }

        guard !Task.isCancelled, self.sessionToken == token else { return }
        let finalText = formatted.finalText
        guard !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          self.pillState = .idle
          self.updatePillVisibility()
          return
        }

        let editToken = self.prefs.measuringEdits ? self.editGeneration : nil
        if editToken != nil {
          self.pendingEdit = DictationObservation.capture(finalText)
        }
        let insertOutcome = await self.textInserter.insert(finalText, context: finalCursor)
        if !Task.isCancelled, self.sessionToken == token, editToken == self.editGeneration {
          self.verifyInsertion(insertOutcome)
        }
        self.recordCompletion(
          formatted: formatted,
          duration: duration,
          engineName: speechResult.engineName,
          asrMS: speechResult.totalInferenceMS,
          cursor: finalCursor,
          outcome: insertOutcome
        )
      } catch let engineError as MacSpeechEngine.EngineError {
        guard !Task.isCancelled, self.sessionToken == token else { return }
        let detail = engineError.localizedDescription
        self.lastStatusMessage = detail
        switch engineError {
        case .noSpeechDetected:
          self.showToast(PillToast(message: "No speech recognized", symbol: "waveform.slash"), durationSeconds: 2.0)
        case .modelDirectoryMissing:
          self.showToast(PillToast(message: detail, symbol: "arrow.down.circle"), durationSeconds: 3.5)
        case .recognitionFailed:
          self.showToast(PillToast(message: detail, symbol: "exclamationmark.triangle"), durationSeconds: 3.5)
        }
      } catch {
        guard !Task.isCancelled, self.sessionToken == token else { return }
        let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = detail.isEmpty ? "Speech recognition failed" : detail
        self.lastStatusMessage = message
        self.showToast(PillToast(message: message, symbol: "exclamationmark.triangle"), durationSeconds: 3.5)
      }
    }
  }

  private func recordCompletion(
    formatted: FormattedResult,
    duration: Double,
    engineName: String,
    asrMS: Int,
    cursor: CursorContext,
    outcome: TextInserter.Outcome
  ) {
    lastTranscript = formatted.finalText
    let formatKind: String
    if formatted.stats.reachedDeadline { formatKind = "AI timeout · local cleanup" }
    else if formatted.stats.blocksLLMFormatted > 0 { formatKind = "AI format" }
    else if formatted.stats.blocksFallback > 0 { formatKind = "Local fallback" }
    else { formatKind = "Fast format" }
    lastStatusMessage = "\(engineName) \(asrMS) ms · \(formatKind) \(formatted.stats.elapsedMS) ms · \(formatted.stats.wordCount) words"

    stats.record(words: formatted.stats.wordCount, durationSeconds: duration)
    TranscriptHistoryStore.saveStats(stats)

    if !prefs.privacyMode && prefs.historyRetention != .off {
      let entry = TranscriptEntry(
        durationSeconds: duration,
        wordCount: formatted.stats.wordCount,
        rawText: formatted.rawText,
        formattedText: formatted.finalText,
        appBundleID: cursor.appBundleID,
        appName: cursor.appName,
        category: formatted.category,
        style: formatted.style,
        engineName: engineName,
        formattingMS: formatted.stats.elapsedMS
      )
      history.insert(entry, at: 0)
      history = TranscriptHistoryStore.prune(history, retention: prefs.historyRetention)
      TranscriptHistoryStore.save(history, retention: prefs.historyRetention, privacyMode: prefs.privacyMode)
    }

    switch outcome {
    case .pasted:
      pillState = .idle
      updatePillVisibility()
    case .copiedToClipboard:
      showToast(
        PillToast(message: "Copied to clipboard · ⌘V to paste", symbol: "doc.on.clipboard"),
        durationSeconds: 3.0
      )
    case .failed:
      showToast(
        PillToast(
          message: "Couldn't paste",
          symbol: "exclamationmark.triangle",
          actionTitle: "Copy",
          actionKind: .copyLast
        ),
        durationSeconds: 4.0
      )
    }
  }

  // MARK: - Local edit counts

  private func verifyInsertion(_ outcome: TextInserter.Outcome) {
    guard outcome == .pasted, pendingEdit != nil else {
      cancelEditObservation()
      recordEdit(outcome == .pasted ? .lost : .failedBeforeInsertion)
      return
    }
    // Synthetic paste is asynchronous. Require exact delivery before measuring.
    editTimer = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      guard self?.pendingEdit?.confirmed() == true else {
        self?.finishEditObservation(lost: true)
        return
      }
      self?.verifiedInsertion = true
      try? await Task.sleep(for: .milliseconds(29_750))
      guard !Task.isCancelled else { return }
      self?.finishEditObservation()
    }
  }

  private func finishEditObservation(lost: Bool = false) {
    guard let pendingEdit else { return }
    defer { cancelEditObservation() }
    guard prefs.measuringEdits else { return }
    recordEdit(!lost && verifiedInsertion ? pendingEdit.finish() : .lost)
  }

  private func cancelEditObservation() {
    editGeneration = UUID()
    editTimer?.cancel()
    editTimer = nil
    pendingEdit = nil
    verifiedInsertion = false
  }

  private func recordEdit(_ observation: FeedbackMeter.Observation) {
    editCounts.record(observation)
    do {
      try JSONEncoder().encode(editCounts).write(to: Self.editCountsURL, options: .atomic)
      editStorageWarning = nil
    } catch {
      editStorageWarning = "Couldn’t save the latest counts on this Mac."
    }
  }

  func clearEditCounts() {
    cancelEditObservation()
    do {
      try FileManager.default.removeItem(at: Self.editCountsURL)
    } catch CocoaError.fileNoSuchFile {
      // There may be only an in-memory observation.
    } catch {
      editStorageWarning = "Couldn’t clear the saved counts. Try again."
      return
    }
    editStorageWarning = nil
    editCounts = FeedbackMeter.Totals()
  }

  // MARK: - Actions & Recovery

  func pasteLastTranscript() {
    guard let text = lastTranscript, !text.isEmpty else { return }
    let ctx = ContextInspector.capture()
    Task {
      let outcome = await textInserter.insert(text, context: ctx)
      if outcome == .copiedToClipboard {
        showToast(PillToast(message: "Copied last transcript", symbol: "doc.on.clipboard"), durationSeconds: 2.0)
      }
    }
  }

  func copyText(_ text: String) {
    textInserter.copyToClipboard(text, transient: false)
  }

  func handleToastAction(_ action: PillToast.ActionKind) {
    toastDismissTask?.cancel()
    switch action {
    case .recoverCancelled:
      if let draft = cancelledRecoveryText, !draft.isEmpty {
        cancelledRecoveryText = nil
        pillState = .formatting
        let ctx = ContextInspector.capture()
        let resolved = AppStyleRouter.resolve(bundleID: ctx.appBundleID, config: prefs.styles)
        Task {
          let formatted = await formatterPipeline.format(
            draft,
            style: resolved.profile,
            category: resolved.category,
            rules: prefs.rules,
            snippets: prefs.snippets,
            cursor: ctx,
            enableScratchThat: prefs.enableScratchThat,
            fastPathCleanBlocks: prefs.usesFastPathCleanBlocks,
            liveBudget: prefs.usesFastPathCleanBlocks ? LiveFormattingBudget() : nil
          )
          let text = formatted.finalText.isEmpty ? draft : formatted.finalText
          lastTranscript = text
          let outcome = await textInserter.insert(text, context: ctx)
          if outcome == .copiedToClipboard {
            showToast(PillToast(message: "Recovered to clipboard", symbol: "doc.on.clipboard"), durationSeconds: 2.5)
          } else {
            pillState = .idle
            updatePillVisibility()
          }
        }
      }
    case .copyLast:
      if let text = lastTranscript { copyText(text) }
      pillState = .idle
      updatePillVisibility()
    case .openSettings:
      openMicrophoneSystemSettings()
      pillState = .idle
      updatePillVisibility()
    }
  }

  func reformat(_ entry: TranscriptEntry, with style: StyleProfile) async -> String {
    let result = await formatterPipeline.format(
      entry.rawText,
      style: style,
      category: entry.category,
      rules: prefs.rules,
      snippets: prefs.snippets,
      cursor: CursorContext(),
      enableScratchThat: prefs.enableScratchThat
    )
    if let index = history.firstIndex(where: { $0.id == entry.id }) {
      history[index].formattedText = result.finalText
      history[index].style = style
      history[index].formattingMS = result.stats.elapsedMS
      TranscriptHistoryStore.save(history, retention: prefs.historyRetention, privacyMode: prefs.privacyMode)
    }
    return result.finalText
  }

  func compareFormattingModes(on text: String) async -> [(title: String, output: String, ms: Int)] {
    let modes: [(String, StyleProfile)] = [
      ("Literal", .literalDefault),
      ("Faithful (Zero word changes)", StyleProfile(
        depth: .faithful, tone: .formal, paragraphBreaks: true, autoLists: false,
        dropTrailingPeriodOnSingleSentence: false, straightQuotesOnly: false)),
      ("Smart Clean · Formal", .formalDefault),
      ("Smart Clean · Casual", .casualDefault),
      ("Smart Clean · Technical", .technicalDefault),
    ]
    var results = [(String, String, Int)]()
    for (title, style) in modes {
      let formatted = await formatterPipeline.format(
        text,
        style: style,
        rules: prefs.rules,
        snippets: prefs.snippets,
        enableScratchThat: prefs.enableScratchThat
      )
      results.append((title, formatted.finalText, formatted.stats.elapsedMS))
    }
    return results
  }

  func deleteHistoryEntry(_ entry: TranscriptEntry) {
    history.removeAll { $0.id == entry.id }
    TranscriptHistoryStore.save(history, retention: prefs.historyRetention, privacyMode: prefs.privacyMode)
  }

  func clearAllHistory() {
    history.removeAll()
    lastTranscript = nil
    TranscriptHistoryStore.clearDisk()
  }

  func clearUsageStats() {
    stats = LocalUsageStats()
    TranscriptHistoryStore.clearStats()
  }

  func hidePillForOneHour() {
    pillHiddenUntil = Date().addingTimeInterval(3600)
    updatePillVisibility()
  }

  func showPillNow() {
    pillHiddenUntil = nil
    if prefs.pillVisibility == .whileRecordingOnly {
      prefs.pillVisibility = .alwaysSubtle
    }
    updatePillVisibility()
  }

  // MARK: - Permissions & System Status

  func refreshSystemStatus() {
    microphoneAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    let wasTrusted = accessibilityTrusted
    accessibilityTrusted = ContextInspector.isAccessibilityTrusted
    if accessibilityTrusted && (!wasTrusted || !hotkeyMonitor.hasActiveEventTap) {
      hotkeyMonitor.start()
    }
    if !accessibilityTrusted || !hotkeyMonitor.hasActiveEventTap {
      startAccessibilityTrustWatchIfNeeded()
    } else {
      accessibilityWatchTask?.cancel()
      accessibilityWatchTask = nil
    }
    fnKeyUsage = FnKeyUsage.currentSystemSetting()
    availableMics = AudioDeviceManager.inputDevices()
    foundationModelAvailable = AppleFoundationModelBackend().isAvailable
    parakeetAvailable = MacSpeechEngine.primaryModelDirectory() != nil
    nemotronAvailable = MacSpeechEngine.modelDirectory(named: "nemotron") != nil
    modelDownloader.refresh()
    launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
  }

  /// Keeps watching Accessibility trust in the background even when the main window is closed,
  /// upgrading to the active `CGEventTap` automatically once trust is granted in System Settings.
  private func startAccessibilityTrustWatchIfNeeded() {
    guard !accessibilityTrusted || !hotkeyMonitor.hasActiveEventTap else { return }
    guard accessibilityWatchTask == nil else { return }
    accessibilityWatchTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled, let self else { break }
        let trusted = ContextInspector.isAccessibilityTrusted
        if trusted != self.accessibilityTrusted {
          self.accessibilityTrusted = trusted
        }
        if trusted && !self.hotkeyMonitor.hasActiveEventTap {
          self.hotkeyMonitor.start()
        }
        if self.accessibilityTrusted && self.hotkeyMonitor.hasActiveEventTap {
          self.accessibilityWatchTask = nil
          break
        }
      }
    }
  }

  private func startAudioDeviceWatcher() {
    guard audioDeviceWatcher == nil else { return }
    let watcher = AudioDeviceWatcher { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.availableMics = AudioDeviceManager.inputDevices()
      }
    }
    audioDeviceWatcher = watcher
    watcher.start()
  }

  private func installLifecycleObservers() {
    guard lifecycleObservers.isEmpty else { return }
    let activeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.refreshSystemStatus()
      }
    }
    let wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.refreshSystemStatus()
      }
    }
    lifecycleObservers = [activeObserver, wakeObserver]
    for event in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.willSleepNotification] {
      let observer = NSWorkspace.shared.notificationCenter.addObserver(
        forName: event, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in self?.finishEditObservation(lost: true) }
      }
      lifecycleObservers.append(observer)
    }
  }

  func startPermissionPolling() {
    permissionPollTask?.cancel()
    permissionPollTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, let self else { break }
        self.refreshSystemStatus()
      }
    }
  }

  func stopPermissionPolling() {
    permissionPollTask?.cancel()
    permissionPollTask = nil
  }

  func requestMicrophonePermission() {
    AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
      Task { @MainActor in
        self?.microphoneAuthorized = granted
        if !granted {
          self?.openMicrophoneSystemSettings()
        }
      }
    }
  }

  func requestAccessibilityPermission() {
    _ = ContextInspector.promptAccessibilityIfNeeded()
    openAccessibilitySystemSettings()
  }

  func openMicrophoneSystemSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
      NSWorkspace.shared.open(url)
    }
  }

  func openAccessibilitySystemSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
      NSWorkspace.shared.open(url)
    }
  }

  func openKeyboardSystemSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
      NSWorkspace.shared.open(url)
    }
  }

  func setLaunchAtLogin(_ enabled: Bool) {
    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      // Ignore registration error when running unsigned ad-hoc from DerivedData.
    }
    launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
  }

  // MARK: - Helpers

  private func showToast(_ toast: PillToast, durationSeconds: Double = 2.5) {
    toastDismissTask?.cancel()
    pillState = .toast(toast)
    updatePillVisibility()
    toastDismissTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(durationSeconds))
      guard !Task.isCancelled, let self else { return }
      if case .toast(let current) = self.pillState, current.id == toast.id {
        self.pillState = .idle
        self.updatePillVisibility()
      }
    }
  }

  func updatePillVisibility() {
    guard let pillPanel else { return }
    if isPillCurrentlyHidden {
      pillPanel.orderOut(nil)
    } else {
      let expanded = prefs.showLiveTranscriptDrawer && pillState == .recordingHandsFree
      pillPanel.reposition(animated: false, expanded: expanded)
      pillPanel.orderFrontRegardless()
    }
  }

  private func pushAudioLevel(_ level: Float) {
    let smoothed = max(0.06, min(1.0, level))
    audioLevels.removeFirst()
    audioLevels.append(smoothed)
  }

  private func startElapsedTimer() {
    elapsedTimer?.cancel()
    elapsedTimer = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(100))
        guard !Task.isCancelled, let self, let start = self.recordingStartTime else { break }
        self.recordingElapsed = Date().timeIntervalSince(start)
      }
    }
  }

  private func playCue(start: Bool) {
    guard prefs.soundFeedback else { return }
    let name = NSSound.Name(start ? "Tink" : "Pop")
    if let sound = NSSound(named: name) {
      sound.volume = 0.22
      sound.play()
    }
  }
}
