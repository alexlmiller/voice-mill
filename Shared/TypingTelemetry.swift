import CoreGraphics
import CryptoKit
import Foundation

#if canImport(UIKit)
  import UIKit
#endif

enum TypingFailureKind: String, Codable, CaseIterable, Equatable, Sendable {
  case undoBackspace
  case undoChip
  case retypeAfterSpace
  case barOverride
  case lookaheadRetype
}

enum TypingFieldKind: String, Codable, Equatable, Sendable {
  case prose
  case email
  case url
  case number
  case phone
  case webSearch
  case other
}

#if canImport(UIKit)
  extension TypingFieldKind {
    init(_ keyboardType: UIKeyboardType) {
      switch keyboardType {
      case .default, .asciiCapable, .twitter: self = .prose
      case .emailAddress: self = .email
      case .URL: self = .url
      case .numberPad, .decimalPad, .numbersAndPunctuation, .asciiCapableNumberPad: self = .number
      case .phonePad, .namePhonePad: self = .phone
      case .webSearch: self = .webSearch
      default: self = .other
      }
    }
  }
#endif

struct TouchSample: Codable, Equatable, Sendable {
  let x: Double
  let y: Double

  init(x: Double, y: Double) {
    self.x = (x * 100).rounded() / 100
    self.y = (y * 100).rounded() / 100
  }

  init(_ point: CGPoint) {
    self.init(x: Double(point.x), y: Double(point.y))
  }

  var cgPoint: CGPoint { CGPoint(x: x, y: y) }
  var isFinite: Bool { x.isFinite && y.isFinite }
}

struct KeyBox: Codable, Equatable, Sendable {
  let x: Double
  let y: Double
  let w: Double
  let h: Double

  init(x: Double, y: Double, w: Double, h: Double) {
    self.x = (x * 100).rounded() / 100
    self.y = (y * 100).rounded() / 100
    self.w = (w * 100).rounded() / 100
    self.h = (h * 100).rounded() / 100
  }

  init(_ rect: CGRect) {
    self.init(
      x: Double(rect.origin.x), y: Double(rect.origin.y),
      w: Double(rect.size.width), h: Double(rect.size.height))
  }

  var cgRect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
  var isValid: Bool { x.isFinite && y.isFinite && w.isFinite && h.isFinite && w > 0 && h > 0 }

  static func encode(_ boxes: [Character: CGRect]) -> [String: KeyBox] {
    var out = [String: KeyBox]()
    out.reserveCapacity(boxes.count)
    for (ch, rect) in boxes {
      let box = KeyBox(rect)
      if box.isValid { out[String(ch)] = box }
    }
    return out
  }
}

struct SpatialRegionOffset: Codable, Equatable, Sendable {
  let n: Int
  let dx: Int
  let dy: Int
}

struct TypingFailureTrace: Codable, Equatable, Sendable {
  let id: UUID
  let build: Int
  let timestampBucket: String
  let layout: String
  let failureKind: TypingFailureKind
  let correctionKind: TypingCorrectionKind
  let rawWord: String
  let emittedWord: String
  let intendedWord: String?
  let rawPoints: [TouchSample?]
  let spacePoint: TouchSample?
  let left2Tokens: [String]
  let boxes: [String: KeyBox]
  let profileSnapshot: [String: SpatialRegionOffset]?

  var characterBoxes: [Character: CGRect] {
    var out = [Character: CGRect]()
    out.reserveCapacity(boxes.count)
    for (key, box) in boxes where key.count == 1 && box.isValid {
      out[key.first!] = box.cgRect
    }
    return out
  }

  static func bucket(for date: Date = Date()) -> String {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    let c = cal.dateComponents([.year, .month, .day, .hour], from: date)
    return String(
      format: "%04d-%02d-%02dT%02dZ",
      c.year ?? 1970, c.month ?? 1, c.day ?? 1, c.hour ?? 0)
  }
}

enum TypingTraceSanitizer {
  static let maxTokenLength = 24
  static let maxPoints = 32

  static func shouldCapture(
    isSecureTextEntry: Bool,
    fieldKind: TypingFieldKind,
    calibrationActive: Bool
  ) -> Bool {
    guard !isSecureTextEntry, fieldKind == .prose, !calibrationActive else {
      return false
    }
    return true
  }

  static func isSafeToken(_ token: String, allowSpaces: Bool = false) -> Bool {
    let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, token == trimmed, token.count <= maxTokenLength else { return false }
    if token.contains("://") || token.contains("@") || token.contains("/") || token.contains("_") {
      return false
    }
    for ch in token {
      if ch.isNumber { return false }
      if ch == "\n" || ch == "\r" || ch == "\t" { return false }
      if !allowSpaces && ch.isWhitespace { return false }
    }
    let parts = token.split(separator: " ", omittingEmptySubsequences: false)
    if !allowSpaces && parts.count != 1 { return false }
    if allowSpaces && parts.count > 2 { return false }
    for part in parts {
      guard !part.isEmpty else { return false }
      let letters = part.filter(\.isLetter)
      if letters.count > 1 && letters.allSatisfy(\.isUppercase) {
        return false
      }
    }
    return true
  }

  static func sanitize(
    _ trace: TypingFailureTrace,
    isSecureTextEntry: Bool = false,
    fieldKind: TypingFieldKind = .prose,
    calibrationActive: Bool = false
  ) -> TypingFailureTrace? {
    guard shouldCapture(
      isSecureTextEntry: isSecureTextEntry,
      fieldKind: fieldKind,
      calibrationActive: calibrationActive)
    else { return nil }
    guard isSafeToken(trace.rawWord, allowSpaces: true),
      isSafeToken(trace.emittedWord, allowSpaces: true)
    else { return nil }
    if let intended = trace.intendedWord, !isSafeToken(intended, allowSpaces: true) {
      return nil
    }
    for tok in trace.left2Tokens {
      guard isSafeToken(tok, allowSpaces: false) else { return nil }
    }
    guard trace.rawPoints.count <= maxPoints else { return nil }
    for pt in trace.rawPoints {
      if let pt, !pt.isFinite { return nil }
    }
    if let sp = trace.spacePoint, !sp.isFinite { return nil }
    let cleanBoxes = trace.boxes.filter { $0.key.count == 1 && $0.value.isValid }
    let cleanLeft = Array(trace.left2Tokens.suffix(2))
    let normalizedLayout = BuildStats.normalizedTypingLayout(trace.layout)
    return TypingFailureTrace(
      id: trace.id,
      build: trace.build,
      timestampBucket: trace.timestampBucket,
      layout: normalizedLayout,
      failureKind: trace.failureKind,
      correctionKind: trace.correctionKind,
      rawWord: trace.rawWord,
      emittedWord: trace.emittedWord,
      intendedWord: trace.intendedWord,
      rawPoints: trace.rawPoints,
      spacePoint: trace.spacePoint,
      left2Tokens: cleanLeft,
      boxes: cleanBoxes,
      profileSnapshot: trace.profileSnapshot
    )
  }
}

struct TypingCommitSnapshot: Sendable {
  let fieldID: UUID
  let build: Int
  let layout: String
  let timestamp: TimeInterval
  let date: Date
  let rawWord: String
  let emittedWord: String
  let correctionKind: TypingCorrectionKind
  let delimiter: String
  let rawPoints: [TouchSample?]
  let spacePoint: TouchSample?
  let left2Tokens: [String]
  let boxes: [String: KeyBox]
  let profileSnapshot: [String: SpatialRegionOffset]?
  let isSecureTextEntry: Bool
  let fieldKind: TypingFieldKind
  let calibrationActive: Bool
}

// 2-word in-memory ring (TTL ~5s) that survives Typing.resetEdit() so failure
// episodes (undo, post-space retype, bar override, lookahead retype) can be
// detected without ever persisting successful commits.
struct RecentCommitRing {
  static let defaultTTL: TimeInterval = 5.0
  static let capacity = 2

  private struct Entry {
    let snapshot: TypingCommitSnapshot
    var traced = false
  }

  private struct PendingUndo {
    let snapshot: TypingCommitSnapshot
    let original: String
    let startedAt: TimeInterval
    var edited = false
  }

  let ttl: TimeInterval
  private var entries = [Entry]()
  private var pendingRetype: Entry?
  private var pendingUndo: PendingUndo?

  init(ttl: TimeInterval = RecentCommitRing.defaultTTL) {
    self.ttl = ttl
  }

  var count: Int { entries.count }
  var hasPendingUndo: Bool { pendingUndo != nil }
  var pendingUndoOriginal: String? { pendingUndo?.original }

  mutating func clear() {
    entries.removeAll(keepingCapacity: true)
    pendingRetype = nil
    pendingUndo = nil
  }

  mutating func clearPendingRetype() {
    pendingRetype = nil
  }

  mutating func dropPendingUndo() {
    pendingUndo = nil
  }

  private static func normalizeApostrophe(_ text: String) -> String {
    text.replacingOccurrences(of: "’", with: "'")
  }

  private static func emittedWordStillPrecedes(
    _ emittedWord: String,
    left2Tokens: [String]
  ) -> Bool {
    guard let lastLeft = left2Tokens.last?.lowercased(), !lastLeft.isEmpty else { return false }
    let emittedLower = normalizeApostrophe(emittedWord).lowercased()
    let leftLower = normalizeApostrophe(lastLeft)
    if leftLower == emittedLower { return true }
    if let lastEmitted = emittedLower.split(separator: " ").last, leftLower == String(lastEmitted) {
      return true
    }
    return false
  }

  private mutating func prune(fieldID: UUID, now: TimeInterval) {
    let maxAge = ttl
    entries.removeAll { $0.snapshot.fieldID != fieldID || now - $0.snapshot.timestamp > maxAge }
    if let pending = pendingRetype,
      pending.snapshot.fieldID != fieldID || now - pending.snapshot.timestamp > maxAge
    {
      pendingRetype = nil
    }
    if let undo = pendingUndo,
      undo.snapshot.fieldID != fieldID || now - undo.startedAt > maxAge
    {
      pendingUndo = nil
    }
  }

  mutating func recordCommit(_ snapshot: TypingCommitSnapshot) {
    prune(fieldID: snapshot.fieldID, now: snapshot.timestamp)
    // T5: Lookahead and merge supersede word 1 so it can never double-fire a bogus retypeAfterSpace.
    if snapshot.correctionKind == .lookahead || snapshot.correctionKind == .merge {
      if let lastIdx = entries.indices.last {
        let superseded = entries[lastIdx].snapshot
        entries[lastIdx].traced = true
        if let pending = pendingRetype,
          pending.snapshot.timestamp == superseded.timestamp
            && pending.snapshot.rawWord == superseded.rawWord
        {
          pendingRetype = nil
        }
      }
    }
    entries.append(Entry(snapshot: snapshot))
    if entries.count > Self.capacity {
      entries.removeFirst(entries.count - Self.capacity)
    }
  }

  mutating func noteBackspaceAfterCommit(fieldID: UUID, now: TimeInterval) {
    prune(fieldID: fieldID, now: now)
    if let last = entries.last, !last.traced {
      pendingRetype = last
    }
  }

  mutating func hasPendingLookaheadRetype(fieldID: UUID, now: TimeInterval) -> Bool {
    prune(fieldID: fieldID, now: now)
    if let pending = pendingRetype, !pending.traced {
      return pending.snapshot.correctionKind == .lookahead
        || pending.snapshot.correctionKind == .merge
    }
    if let last = entries.last, !last.traced {
      return last.snapshot.correctionKind == .lookahead || last.snapshot.correctionKind == .merge
    }
    return false
  }

  mutating func beginDeferredUndo(
    fieldID: UUID,
    original: String? = nil,
    now: TimeInterval
  ) -> Bool {
    prune(fieldID: fieldID, now: now)
    guard let idx = entries.lastIndex(where: {
      !$0.traced && $0.snapshot.correctionKind != .none
    }) else { return false }
    entries[idx].traced = true
    pendingRetype = nil
    let snap = entries[idx].snapshot
    pendingUndo = PendingUndo(
      snapshot: snap,
      original: original ?? snap.rawWord,
      startedAt: now,
      edited: false
    )
    return true
  }

  mutating func notePendingUndoEdited(fieldID: UUID, now: TimeInterval) {
    guard var undo = pendingUndo else { return }
    guard undo.snapshot.fieldID == fieldID, now - undo.startedAt <= ttl else {
      pendingUndo = nil
      return
    }
    undo.edited = true
    pendingUndo = undo
  }

  mutating func resolvePendingUndo(
    fieldID: UUID,
    finalWord: String,
    delimiter: String = " ",
    now: TimeInterval
  ) -> TypingFailureTrace? {
    guard let undo = pendingUndo else { return nil }
    pendingUndo = nil
    guard undo.snapshot.fieldID == fieldID, now - undo.startedAt <= ttl else { return nil }
    let normFinal = Self.normalizeApostrophe(finalWord)
    let normEmitted = Self.normalizeApostrophe(undo.snapshot.emittedWord)
    let normOriginal = Self.normalizeApostrophe(undo.original)
    guard !normFinal.isEmpty, normFinal != normEmitted else { return nil }
    // If the user only deleted the trailing space to type punctuation or newline without
    // editing the restored word, drop the trace (not a rejected autocorrection).
    let isPunctuationOrNewline = !delimiter.isEmpty && delimiter != " "
    if !undo.edited && isPunctuationOrNewline && normFinal == normOriginal {
      return nil
    }
    return emit(from: undo.snapshot, failureKind: .undoBackspace, intendedWord: finalWord)
  }

  mutating func finalizePendingUndoIfKept(keptInField: Bool) -> TypingFailureTrace? {
    guard let undo = pendingUndo else { return nil }
    pendingUndo = nil
    guard keptInField, !undo.edited else { return nil }
    let normOrig = Self.normalizeApostrophe(undo.original)
    let normEmitted = Self.normalizeApostrophe(undo.snapshot.emittedWord)
    guard !normOrig.isEmpty, normOrig != normEmitted else { return nil }
    return emit(from: undo.snapshot, failureKind: .undoBackspace, intendedWord: undo.original)
  }

  mutating func recordUndo(
    viaChip: Bool,
    fieldID: UUID,
    intendedWord: String? = nil,
    now: TimeInterval
  ) -> TypingFailureTrace? {
    prune(fieldID: fieldID, now: now)
    guard let idx = entries.lastIndex(where: {
      !$0.traced && $0.snapshot.correctionKind != .none
    }) else { return nil }
    entries[idx].traced = true
    pendingRetype = nil
    pendingUndo = nil
    let snap = entries[idx].snapshot
    let intended = intendedWord ?? snap.rawWord
    let kind: TypingFailureKind = viaChip ? .undoChip : .undoBackspace
    return emit(from: snap, failureKind: kind, intendedWord: intended)
  }

  mutating func recordPostSpaceRetype(
    fieldID: UUID,
    intendedWord: String,
    left2Tokens: [String] = [],
    now: TimeInterval
  ) -> TypingFailureTrace? {
    prune(fieldID: fieldID, now: now)
    let snap: TypingCommitSnapshot
    var entryIndex: Int?
    if let pending = pendingRetype, !pending.traced {
      snap = pending.snapshot
      pendingRetype = nil
      entryIndex = entries.lastIndex(where: {
        $0.snapshot.timestamp == snap.timestamp && $0.snapshot.rawWord == snap.rawWord
      })
    } else if let idx = entries.lastIndex(where: { !$0.traced }) {
      entryIndex = idx
      snap = entries[idx].snapshot
    } else {
      return nil
    }
    // T1 guard: if the previously emitted word still immediately precedes the new word,
    // it was never deleted — reject the false retype.
    guard !Self.emittedWordStillPrecedes(snap.emittedWord, left2Tokens: left2Tokens) else {
      return nil
    }
    if let idx = entryIndex {
      entries[idx].traced = true
    }
    guard Self.normalizeApostrophe(intendedWord) != Self.normalizeApostrophe(snap.emittedWord) else {
      return nil
    }
    let kind: TypingFailureKind =
      (snap.correctionKind == .lookahead || snap.correctionKind == .merge)
      ? .lookaheadRetype : .retypeAfterSpace
    return emit(from: snap, failureKind: kind, intendedWord: intendedWord)
  }

  mutating func recordLookaheadRetype(
    fieldID: UUID,
    intendedWord: String,
    left2Tokens: [String] = [],
    now: TimeInterval
  ) -> TypingFailureTrace? {
    prune(fieldID: fieldID, now: now)
    let idx =
      entries.lastIndex(where: {
        !$0.traced && ($0.snapshot.correctionKind == .lookahead || $0.snapshot.correctionKind == .merge)
      })
      ?? entries.lastIndex(where: { !$0.traced })
    guard let idx else { return nil }
    let snap = entries[idx].snapshot
    pendingRetype = nil
    guard !Self.emittedWordStillPrecedes(snap.emittedWord, left2Tokens: left2Tokens) else {
      return nil
    }
    entries[idx].traced = true
    guard Self.normalizeApostrophe(intendedWord) != Self.normalizeApostrophe(snap.emittedWord) else {
      return nil
    }
    return emit(from: snap, failureKind: .lookaheadRetype, intendedWord: intendedWord)
  }

  mutating func recordBarOverride(
    fieldID: UUID,
    build: Int,
    layout: String,
    rawWord: String,
    defaultSuggestion: String?,
    chosenWord: String,
    correctionKind: TypingCorrectionKind = .none,
    rawPoints: [TouchSample?],
    left2Tokens: [String],
    boxes: [String: KeyBox],
    profileSnapshot: [String: SpatialRegionOffset]? = nil,
    isSecureTextEntry: Bool,
    fieldKind: TypingFieldKind,
    calibrationActive: Bool,
    now: TimeInterval,
    date: Date = Date()
  ) -> TypingFailureTrace? {
    prune(fieldID: fieldID, now: now)
    let emitted = defaultSuggestion ?? rawWord
    guard chosenWord != emitted else { return nil }
    let trace = TypingFailureTrace(
      id: UUID(),
      build: build,
      timestampBucket: TypingFailureTrace.bucket(for: date),
      layout: layout,
      failureKind: .barOverride,
      correctionKind: correctionKind,
      rawWord: rawWord,
      emittedWord: emitted,
      intendedWord: chosenWord,
      rawPoints: rawPoints,
      spacePoint: nil,
      left2Tokens: left2Tokens,
      boxes: boxes,
      profileSnapshot: profileSnapshot
    )
    return TypingTraceSanitizer.sanitize(
      trace,
      isSecureTextEntry: isSecureTextEntry,
      fieldKind: fieldKind,
      calibrationActive: calibrationActive
    )
  }

  private func emit(
    from snap: TypingCommitSnapshot,
    failureKind: TypingFailureKind,
    intendedWord: String
  ) -> TypingFailureTrace? {
    let trace = TypingFailureTrace(
      id: UUID(),
      build: snap.build,
      timestampBucket: TypingFailureTrace.bucket(for: snap.date),
      layout: snap.layout,
      failureKind: failureKind,
      correctionKind: snap.correctionKind,
      rawWord: snap.rawWord,
      emittedWord: snap.emittedWord,
      intendedWord: intendedWord,
      rawPoints: snap.rawPoints,
      spacePoint: snap.spacePoint,
      left2Tokens: snap.left2Tokens,
      boxes: snap.boxes,
      profileSnapshot: snap.profileSnapshot
    )
    return TypingTraceSanitizer.sanitize(
      trace,
      isSecureTextEntry: snap.isSecureTextEntry,
      fieldKind: snap.fieldKind,
      calibrationActive: snap.calibrationActive
    )
  }
}

#if VOICE_MILL_PERSONAL
  // Write-only bounded HPKE trace ring stored in the App Group container.
  // Never compiled into TestFlight or public builds.
  enum PersonalTypingTraceStore {
    static let maxRecords = 500
    static let storageFilename = "personal-typing-traces.bin"
    static let exportFilename = "VoiceMill.vmtraces"
    static let enabledKey = "personalTypingTracesEnabled"
    static let magic = Data("VMTR0001".utf8)
    static let maxEnvelopeBytes = 65_536

    static var info: Data {
      Data((AppIdentity.base + ".typing-traces.v1").utf8)
    }

    static var available: Bool { ReportStore.available }

    private static let lock = NSLock()

    private static func appGroupID(bundle: Bundle = .main) -> String? {
      guard let groupID = bundle.object(forInfoDictionaryKey: "VoiceMillAppGroup") as? String,
        !groupID.isEmpty, !groupID.hasPrefix("$(")
      else { return nil }
      return groupID
    }

    static func defaultUserDefaults(bundle: Bundle = .main) -> UserDefaults {
      if let groupID = appGroupID(bundle: bundle), let suite = UserDefaults(suiteName: groupID) {
        return suite
      }
      return .standard
    }

    static func isEnabled(defaults: UserDefaults? = nil, bundle: Bundle = .main) -> Bool {
      let store = defaults ?? defaultUserDefaults(bundle: bundle)
      if store.object(forKey: enabledKey) == nil { return true }
      return store.bool(forKey: enabledKey)
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults? = nil, bundle: Bundle = .main) {
      let store = defaults ?? defaultUserDefaults(bundle: bundle)
      store.set(enabled, forKey: enabledKey)
    }

    static func storageURL(overrideDirectory: URL? = nil, bundle: Bundle = .main) -> URL? {
      if let overrideDirectory {
        return overrideDirectory.appendingPathComponent(storageFilename)
      }
      if let groupID = appGroupID(bundle: bundle),
        let container = FileManager.default.containerURL(
          forSecurityApplicationGroupIdentifier: groupID)
      {
        return container
          .appendingPathComponent("Library", isDirectory: true)
          .appendingPathComponent("Application Support", isDirectory: true)
          .appendingPathComponent(storageFilename)
      }
      return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first?
        .appendingPathComponent(storageFilename)
    }

    static func parseFrames(_ data: Data) throws -> [Data] {
      guard !data.isEmpty else { return [] }
      guard data.count >= magic.count, data.prefix(magic.count) == magic else {
        throw ReportError.invalid
      }
      var envelopes = [Data]()
      var offset = magic.count
      while offset < data.count {
        guard offset + 4 <= data.count else { throw ReportError.invalid }
        let len =
          (Int(data[offset]) << 24)
          | (Int(data[offset + 1]) << 16)
          | (Int(data[offset + 2]) << 8)
          | Int(data[offset + 3])
        offset += 4
        guard (48...maxEnvelopeBytes).contains(len), offset + len <= data.count else {
          throw ReportError.invalid
        }
        envelopes.append(Data(data[offset..<(offset + len)]))
        offset += len
      }
      return envelopes
    }

    static func encodeFrames(_ envelopes: [Data]) -> Data {
      var out = Data()
      out.reserveCapacity(magic.count + envelopes.reduce(0) { $0 + 4 + $1.count })
      out.append(magic)
      for env in envelopes {
        var len = UInt32(env.count).bigEndian
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(env)
      }
      return out
    }

    @discardableResult
    static func append(
      _ trace: TypingFailureTrace,
      isSecureTextEntry: Bool = false,
      fieldKind: TypingFieldKind = .prose,
      calibrationActive: Bool = false,
      overrideDirectory: URL? = nil,
      overrideDefaults: UserDefaults? = nil,
      overrideRecipient: ReportBox.PublicKey? = nil,
      bundle: Bundle = .main
    ) throws -> Bool {
      guard isEnabled(defaults: overrideDefaults, bundle: bundle) else { return false }
      guard let sanitized = TypingTraceSanitizer.sanitize(
        trace,
        isSecureTextEntry: isSecureTextEntry,
        fieldKind: fieldKind,
        calibrationActive: calibrationActive)
      else { return false }
      let recipientKey: ReportBox.PublicKey
      if let overrideRecipient {
        recipientKey = overrideRecipient
      } else {
        guard available else { throw ReportError.disabled }
        recipientKey = try ReportStore.recipient
      }
      guard let url = storageURL(overrideDirectory: overrideDirectory, bundle: bundle) else {
        throw ReportError.unavailable
      }
      let sealed = try ReportBox.seal(sanitized, to: recipientKey, info: info)
      guard sealed.count <= maxEnvelopeBytes else { throw ReportError.invalid }

      lock.lock()
      defer { lock.unlock() }

      let fm = FileManager.default
      try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      var frames: [Data]
      if fm.fileExists(atPath: url.path), let existing = try? Data(contentsOf: url) {
        frames = (try? parseFrames(existing)) ?? []
      } else {
        frames = []
      }
      frames.append(sealed)
      if frames.count > maxRecords {
        frames = Array(frames.suffix(maxRecords))
      }
      let payload = encodeFrames(frames)
      #if os(iOS)
        try payload.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      #else
        try payload.write(to: url, options: [.atomic])
      #endif
      return true
    }

    static func recordCount(overrideDirectory: URL? = nil, bundle: Bundle = .main) -> Int {
      guard let url = storageURL(overrideDirectory: overrideDirectory, bundle: bundle) else {
        return 0
      }
      lock.lock()
      defer { lock.unlock() }
      guard let data = try? Data(contentsOf: url), let frames = try? parseFrames(data) else {
        return 0
      }
      return frames.count
    }

    static func export(
      clear: Bool = false,
      overrideDirectory: URL? = nil,
      overrideDefaults: UserDefaults? = nil,
      bundle: Bundle = .main
    ) throws -> Data {
      if overrideDirectory == nil {
        guard available else { throw ReportError.disabled }
      }
      guard isEnabled(defaults: overrideDefaults, bundle: bundle) else {
        throw ReportError.disabled
      }
      guard let url = storageURL(overrideDirectory: overrideDirectory, bundle: bundle) else {
        throw ReportError.unavailable
      }

      lock.lock()
      defer { lock.unlock() }

      let fm = FileManager.default
      let data: Data
      if fm.fileExists(atPath: url.path) {
        let raw = try Data(contentsOf: url)
        let frames = try parseFrames(raw)
        data = encodeFrames(frames)
      } else {
        data = magic
      }
      if clear && fm.fileExists(atPath: url.path) {
        #if os(iOS)
          try magic.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
          try magic.write(to: url, options: [.atomic])
        #endif
      }
      return data
    }

    static func exportToTemporaryFile(
      clear: Bool = false,
      overrideDirectory: URL? = nil,
      overrideDefaults: UserDefaults? = nil,
      bundle: Bundle = .main
    ) throws -> URL {
      let data = try export(
        clear: clear,
        overrideDirectory: overrideDirectory,
        overrideDefaults: overrideDefaults,
        bundle: bundle
      )
      let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent(exportFilename)
      try data.write(to: tmpURL, options: [.atomic])
      return tmpURL
    }

    static func clear(overrideDirectory: URL? = nil, bundle: Bundle = .main) throws {
      guard let url = storageURL(overrideDirectory: overrideDirectory, bundle: bundle) else {
        throw ReportError.unavailable
      }
      lock.lock()
      defer { lock.unlock() }
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
    }
  }
#endif
