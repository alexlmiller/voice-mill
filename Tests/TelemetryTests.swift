import CoreGraphics
import CryptoKit
import Foundation

// In-memory shims matching ReportTests.swift (compiled with -D REPORT_TESTS).
enum ReviewRecipient {
  static let key = ReportBox.PrivateKey()
  static var base64 = key.publicKey.rawRepresentation.base64EncodedString()
}

enum Vault {
  static var stored = [String: Data]()
  static var locked = false
  static func read<T: Decodable>(_ key: String, initial: T) -> T? {
    precondition(!locked || key.hasPrefix("sealed.v1."), "export read private records")
    guard let raw = stored[key] else { return initial }
    return try? JSONDecoder().decode(T.self, from: raw)
  }
  static func save<T: Encodable>(_ key: String, _ value: T) -> Bool {
    precondition(!locked)
    stored[key] = try! JSONEncoder().encode(value)
    return true
  }
}

@main enum TelemetryTests {
  static var failures = 0
  static func expect(_ cond: Bool, _ msg: String, line: UInt = #line) {
    if !cond {
      fputs("FAIL (line \(line)): \(msg)\n", stderr)
      failures += 1
    }
  }

  static func sampleBoxes() -> [String: KeyBox] {
    let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    var boxes = [Character: CGRect]()
    for (r, row) in rows.enumerated() {
      let xOff = r == 1 ? 18.0 : (r == 2 ? 54.0 : 0.0)
      for (c, ch) in row.enumerated() {
        boxes[ch] = CGRect(x: xOff + Double(c) * 36.0, y: Double(r) * 48.0, width: 34.0, height: 42.0)
      }
    }
    boxes[" "] = CGRect(x: 90.0, y: 144.0, width: 180.0, height: 42.0)
    return KeyBox.encode(boxes)
  }

  static func makeSnapshot(
    fieldID: UUID,
    rawWord: String,
    emittedWord: String,
    correctionKind: TypingCorrectionKind,
    timestamp: TimeInterval,
    left2Tokens: [String] = ["maybe", "we"],
    isSecure: Bool = false,
    fieldKind: TypingFieldKind = .prose,
    calibrationActive: Bool = false
  ) -> TypingCommitSnapshot {
    let pts = rawWord.map { _ in TouchSample(x: 100.5, y: 50.25) as TouchSample? }
    return TypingCommitSnapshot(
      fieldID: fieldID,
      build: 56,
      layout: "outerPortrait",
      timestamp: timestamp,
      date: Date(timeIntervalSince1970: 1_760_000_000),
      rawWord: rawWord,
      emittedWord: emittedWord,
      correctionKind: correctionKind,
      delimiter: " ",
      rawPoints: pts,
      spacePoint: TouchSample(x: 180.0, y: 165.0),
      left2Tokens: left2Tokens,
      boxes: sampleBoxes(),
      profileSnapshot: ["asdfg": SpatialRegionOffset(n: 40, dx: 200, dy: -50)],
      isSecureTextEntry: isSecure,
      fieldKind: fieldKind,
      calibrationActive: calibrationActive
    )
  }

  static func testFluidSpeechEngines() {
    expect(Engine("Fluid Speech Mini") == .fluidSpeechMini, "Fluid Speech Mini engine")
    expect(Engine("Fluid Speech Pro") == .fluidSpeechPro, "Fluid Speech Pro engine")
    expect(Engine("Fluid Speech Mini · fallback") == .fluidSpeechMini, "Fluid Speech Mini route prefix")
    expect(Engine("Fluid Speech Pro · fast") == .fluidSpeechPro, "Fluid Speech Pro route prefix")
    expect(Engine("Fluid Speech") == .fluidSpeechMini, "Fluid Speech fallback")
    expect(Engine("Parakeet") == .parakeet, "Legacy Parakeet preserved")
    expect(Engine("Nemotron") == .nemotron, "Nemotron preserved")
    expect(Engine("Apple Dictation") == .appleDictation, "Apple Dictation preserved")
    expect(Engine("Some Random Engine") == .unknown, "Unknown still unknown")
    // Raw value stability for stored reports
    expect(Engine.unknown.rawValue == 0, "unknown rawValue")
    expect(Engine.parakeet.rawValue == 1, "parakeet rawValue")
    expect(Engine.nemotron.rawValue == 5, "nemotron rawValue")
    expect(Engine.fluidSpeechMini.rawValue == 6, "fluidSpeechMini rawValue")
    expect(Engine.fluidSpeechPro.rawValue == 7, "fluidSpeechPro rawValue")
  }

  static func testBuildStatsAndTypingMetrics() throws {
    // 1. Backward-compatible decoding of legacy BuildStats JSON (missing `typing` field).
    let legacyJSON = """
    {
      "build": 55,
      "attempts": 4,
      "failures": 1,
      "discarded": 0,
      "retries": 1,
      "retryOffers": 1,
      "recovered": 1,
      "early": 0,
      "reconnects": 0,
      "start": {"values": [50], "count": 1, "worst": 50},
      "first": {"values": [300], "count": 1, "worst": 300},
      "repeatUse": {"values": [], "count": 0, "worst": 0},
      "retry": {"values": [], "count": 0, "worst": 0},
      "capture": {"values": [], "count": 0, "worst": 0},
      "recognition": {"values": [], "count": 0, "worst": 0},
      "insert": {"values": [], "count": 0, "worst": 0},
      "engines": [],
      "ratings": [1, 0, 0, 0, 0, 0, 0]
    }
    """
    let decodedLegacy = try JSONDecoder().decode(BuildStats.self, from: Data(legacyJSON.utf8))
    expect(decodedLegacy.build == 55, "Legacy build decoded")
    expect(decodedLegacy.attempts == 4, "Legacy attempts decoded")
    expect(decodedLegacy.typing.isEmpty, "Legacy typing defaults to empty")

    // 2. Partial TypingStats JSON backward compatibility.
    let partialTyping = try JSONDecoder().decode(TypingStats.self, from: Data(#"{"wordsCommitted":12}"#.utf8))
    expect(partialTyping.wordsCommitted == 12 && partialTyping.totalAutocorrects == 0 && partialTyping.undosBackspace == 0, "Partial TypingStats defaults")

    // 3. ReportStore recording + Review Reader aggregation + undoRate & retypeRate.
    Vault.stored.removeAll()
    Vault.locked = false
    try ReportStore.configure(enabled: true, reset: true)
    let now = Date()
    let today = ReviewCalendar.day(now)

    try ReportStore.recordTypingCommit(day: today, build: 56, layout: "outerPortrait", correction: .none)
    try ReportStore.recordTypingCommit(day: today, build: 56, layout: "outerPortrait", correction: .spelling)
    try ReportStore.recordTypingCommit(day: today, build: 56, layout: "outerPortrait", correction: .realWord)
    try ReportStore.recordTypingCommit(day: today, build: 56, layout: "outerPortrait", correction: .contraction)
    try ReportStore.recordTypingCommit(day: today, build: 56, layout: "outerPortrait", correction: .split)
    try ReportStore.recordTypingCommit(day: today, build: 56, layout: "outerPortrait", correction: .merge)
    try ReportStore.recordTypingCommit(day: today, build: 56, layout: "outerPortrait", correction: .lookahead)
    try ReportStore.recordTypingUndo(day: today, build: 56, layout: "outerPortrait", viaChip: false)
    try ReportStore.recordTypingUndo(day: today, build: 56, layout: "outerPortrait", viaChip: true)
    try ReportStore.recordTypingPostSpaceRetype(day: today, build: 56, layout: "outerPortrait")
    try ReportStore.recordTypingMidWordDelete(day: today, build: 56, layout: "outerPortrait")
    try ReportStore.recordTypingBarChipPick(day: today, build: 56, layout: "outerPortrait")
    try ReportStore.recordTypingSwipeAltPick(day: today, build: 56, layout: "outerPortrait")

    // Batch merge into a second layout + Fluid Speech Mini engine stats.
    var innerDelta = TypingStats()
    innerDelta.recordCommit(correction: .spelling)
    innerDelta.recordCommit(correction: .realWord)
    innerDelta.recordCommit(correction: .none)
    innerDelta.recordPostSpaceRetype()
    try ReportStore.recordTypingBatch(day: today, build: 56, deltas: ["innerLandscape": innerDelta])
    try ReportStore.record(day: today, build: 56) { row in
      row.attempts += 1
      let attempt = ReportAttempt(day: today, first: true, retried: false, engine: Engine("Fluid Speech Mini"))
      let timing = SpeechTiming(capture: 10, recognition: 200, insertion: 5, inference: 200, early: false, route: "Fluid Speech Mini", total: 215)
      attempt.inserted(&row, timing: timing, start: 40)
    }

    let tomorrow = ReviewCalendar.calendar.date(byAdding: .day, value: 1, to: now)!
    Vault.locked = true
    let exported = try ReportStore.export(now: tomorrow)
    Vault.locked = false

    let review = try Reader.analyze(exported, key: ReviewRecipient.key, weekly: false, now: tomorrow)
    let current = review["current"] as! [String: Any]
    let counts = current["counts"] as! [String: Int]
    expect(counts["fluidSpeechMini.inserts"] == 1, "Fluid Speech Mini counted in Review")

    let typing = current["typing"] as! [String: Any]
    // 7 outerPortrait + 3 innerLandscape = 10 wordsCommitted
    // 6 outerPortrait + 2 innerLandscape = 8 totalAutocorrects
    // 2 undos / 8 autocorrects = 0.25 undoRate
    // 2 postSpaceRetypes / 10 wordsCommitted = 0.20 retypeRate
    expect(typing["wordsCommitted"] as? Int == 10, "wordsCommitted == 10")
    expect(typing["totalAutocorrects"] as? Int == 8, "totalAutocorrects == 8")
    expect(typing["undosBackspace"] as? Int == 1, "undosBackspace == 1")
    expect(typing["undosChip"] as? Int == 1, "undosChip == 1")
    expect(typing["totalUndos"] as? Int == 2, "totalUndos == 2")
    expect(typing["postSpaceRetypes"] as? Int == 2, "postSpaceRetypes == 2")
    expect(typing["midWordDeletes"] as? Int == 1, "midWordDeletes == 1")
    expect(typing["barChipPicks"] as? Int == 1, "barChipPicks == 1")
    expect(typing["swipeAltPicks"] as? Int == 1, "swipeAltPicks == 1")
    expect(abs((typing["undoRate"] as? Double ?? -1) - 0.25) < 0.0001, "undoRate == 0.25")
    expect(abs((typing["retypeRate"] as? Double ?? -1) - 0.20) < 0.0001, "retypeRate == 0.20")

    let ac = typing["autocorrects"] as! [String: Int]
    expect(ac["spelling"] == 2 && ac["realWord"] == 2 && ac["contraction"] == 1 && ac["split"] == 1 && ac["merge"] == 1 && ac["lookahead"] == 1, "autocorrect kind breakdown")

    let layouts = typing["layouts"] as! [String: Any]
    let outer = layouts["outerPortrait"] as! [String: Any]
    let inner = layouts["innerLandscape"] as! [String: Any]
    expect(outer["wordsCommitted"] as? Int == 7, "outerPortrait words == 7")
    expect(inner["wordsCommitted"] as? Int == 3, "innerLandscape words == 3")

    // Verify per-build summary also contains typing stats.
    let builds = current["builds"] as! [String: Any]
    let b56 = builds["56"] as! [String: Any]
    let b56Typing = b56["typing"] as! [String: Any]
    expect(b56Typing["wordsCommitted"] as? Int == 10, "per-build typing wordsCommitted")

    // Verify zero text / no "values" key leaked.
    let json = try JSONSerialization.data(withJSONObject: review)
    expect(json.range(of: Data("values".utf8)) == nil, "No raw values array in Review JSON")
  }

  static func testRecentCommitRing() {
    let field = UUID()
    let otherField = UUID()
    var ring = RecentCommitRing(ttl: 5.0)

    // 1. Clean commit produces no trace; ring caps at 2 entries.
    ring.recordCommit(makeSnapshot(fieldID: field, rawWord: "one", emittedWord: "one", correctionKind: .none, timestamp: 10.0))
    ring.recordCommit(makeSnapshot(fieldID: field, rawWord: "two", emittedWord: "two", correctionKind: .none, timestamp: 11.0))
    ring.recordCommit(makeSnapshot(fieldID: field, rawWord: "teh", emittedWord: "the", correctionKind: .spelling, timestamp: 12.0))
    expect(ring.count == 2, "Ring capacity capped at 2")

    // 2. Undo via backspace emits .undoBackspace trace; second undo does not duplicate.
    let undo1 = ring.recordUndo(viaChip: false, fieldID: field, now: 13.0)
    expect(undo1 != nil, "undoBackspace emitted")
    expect(undo1?.failureKind == .undoBackspace, "failureKind == undoBackspace")
    expect(undo1?.correctionKind == .spelling, "correctionKind == spelling")
    expect(undo1?.rawWord == "teh" && undo1?.emittedWord == "the" && undo1?.intendedWord == "teh", "undo fields match")
    expect(ring.recordUndo(viaChip: false, fieldID: field, now: 13.5) == nil, "No duplicate undo trace")

    // 3. Undo via chip emits .undoChip trace.
    ring.recordCommit(makeSnapshot(fieldID: field, rawWord: "cab", emittedWord: "can", correctionKind: .realWord, timestamp: 20.0))
    let undoChip = ring.recordUndo(viaChip: true, fieldID: field, now: 21.0)
    expect(undoChip?.failureKind == .undoChip && undoChip?.intendedWord == "cab", "undoChip emitted")

    // 4. Post-space retype (simulating resetEdit between commit and retype via noteBackspaceAfterCommit).
    ring.recordCommit(makeSnapshot(fieldID: field, rawWord: "hime", emittedWord: "hime", correctionKind: .none, timestamp: 30.0))
    ring.noteBackspaceAfterCommit(fieldID: field, now: 31.0)
    // Retyping identical word must NOT emit a trace.
    ring.recordCommit(makeSnapshot(fieldID: field, rawWord: "hime", emittedWord: "hime", correctionKind: .none, timestamp: 31.5))
    expect(ring.recordPostSpaceRetype(fieldID: field, intendedWord: "hime", now: 32.0) == nil, "Identical retype ignored")
    ring.recordCommit(makeSnapshot(fieldID: field, rawWord: "hime", emittedWord: "hime", correctionKind: .none, timestamp: 33.0))
    ring.noteBackspaceAfterCommit(fieldID: field, now: 33.5)
    let retype = ring.recordPostSpaceRetype(fieldID: field, intendedWord: "home", now: 34.0)
    expect(retype?.failureKind == .retypeAfterSpace && retype?.rawWord == "hime" && retype?.intendedWord == "home", "retypeAfterSpace emitted")

    // 5. Lookahead retype emits .lookaheadRetype.
    ring.recordCommit(makeSnapshot(fieldID: field, rawWord: "wad wondering", emittedWord: "was wondering", correctionKind: .lookahead, timestamp: 40.0))
    let laRetype = ring.recordLookaheadRetype(fieldID: field, intendedWord: "wad wondering", now: 42.0)
    expect(laRetype?.failureKind == .lookaheadRetype && laRetype?.correctionKind == .lookahead, "lookaheadRetype emitted")

    // 6. Bar override emits .barOverride only when chosen != defaultSuggestion/rawWord.
    let barNoop = ring.recordBarOverride(
      fieldID: field, build: 56, layout: "outerPortrait",
      rawWord: "alrwdy", defaultSuggestion: "already", chosenWord: "already",
      correctionKind: .spelling, rawPoints: [], left2Tokens: ["i"], boxes: sampleBoxes(),
      isSecureTextEntry: false, fieldKind: .prose, calibrationActive: false, now: 50.0)
    expect(barNoop == nil, "Bar pick matching default suggestion is not a failure")

    let barOverride = ring.recordBarOverride(
      fieldID: field, build: 56, layout: "outerPortrait",
      rawWord: "alrwdy", defaultSuggestion: "alredy", chosenWord: "already",
      correctionKind: .spelling, rawPoints: [], left2Tokens: ["i"], boxes: sampleBoxes(),
      isSecureTextEntry: false, fieldKind: .prose, calibrationActive: false, now: 50.5)
    expect(barOverride?.failureKind == .barOverride && barOverride?.intendedWord == "already", "barOverride emitted")

    // 7. TTL expiry (> 5s) suppresses trace emission.
    ring.recordCommit(makeSnapshot(fieldID: field, rawWord: "teh", emittedWord: "the", correctionKind: .spelling, timestamp: 100.0))
    expect(ring.recordUndo(viaChip: false, fieldID: field, now: 105.5) == nil, "Expired commit (>5s) dropped")

    // 8. Different fieldID drops previous field snapshots.
    ring.recordCommit(makeSnapshot(fieldID: field, rawWord: "teh", emittedWord: "the", correctionKind: .spelling, timestamp: 200.0))
    expect(ring.recordUndo(viaChip: false, fieldID: otherField, now: 201.0) == nil, "Field isolation enforced")
  }

  static func testSanitizer() {
    // Field context gating.
    expect(TypingTraceSanitizer.shouldCapture(isSecureTextEntry: false, fieldKind: .prose, calibrationActive: false), "Normal prose allowed")
    expect(!TypingTraceSanitizer.shouldCapture(isSecureTextEntry: true, fieldKind: .prose, calibrationActive: false), "Secure field rejected")
    expect(!TypingTraceSanitizer.shouldCapture(isSecureTextEntry: false, fieldKind: .prose, calibrationActive: true), "Calibration rejected")
    for nonProse in [TypingFieldKind.email, .url, .number, .phone, .webSearch, .other] {
      expect(!TypingTraceSanitizer.shouldCapture(isSecureTextEntry: false, fieldKind: nonProse, calibrationActive: false), "Non-prose \(nonProse) rejected")
    }

    // Token PII filters.
    expect(TypingTraceSanitizer.isSafeToken("hello"), "Plain word safe")
    expect(TypingTraceSanitizer.isSafeToken("I"), "Single-letter I safe")
    expect(TypingTraceSanitizer.isSafeToken("I'm"), "Contraction I'm safe")
    expect(TypingTraceSanitizer.isSafeToken("Sunday"), "Capitalized word safe")
    expect(TypingTraceSanitizer.isSafeToken("tomor row", allowSpaces: true), "2-word split/merge safe when spaces allowed")

    let rejectedTokens = [
      "pass123",              // digits
      "2026",                 // digits only
      "user@example.com",     // @
      "https://example.com",  // :// and /
      "foo/bar",              // /
      "my_secret",            // _
      "abcdefghijklmnopqrstuvwxy", // 25 chars > 24
      "NASA",                 // ALL-CAPS >1 letter
      "IM",                   // 2-letter ALL-CAPS
      "API",                  // 3-letter ALL-CAPS
      "O'CONNOR",             // ALL-CAPS with apostrophe
      "",                     // empty
    ]
    for bad in rejectedTokens {
      expect(!TypingTraceSanitizer.isSafeToken(bad, allowSpaces: true), "Token '\(bad)' must be rejected")
    }

    // Sanitize rejects bad left2Tokens, intendedWord, emittedWord, rawWord.
    let base = TypingFailureTrace(
      id: UUID(), build: 56, timestampBucket: "2026-12-27T15Z", layout: "outerPortrait",
      failureKind: .undoBackspace, correctionKind: .spelling,
      rawWord: "teh", emittedWord: "the", intendedWord: "teh",
      rawPoints: [TouchSample(x: 10, y: 20)], spacePoint: nil,
      left2Tokens: ["in", "the"], boxes: sampleBoxes(), profileSnapshot: nil
    )
    expect(TypingTraceSanitizer.sanitize(base) != nil, "Clean trace passes sanitizer")

    let badLeft = TypingFailureTrace(
      id: UUID(), build: 56, timestampBucket: "2026-12-27T15Z", layout: "outerPortrait",
      failureKind: .undoBackspace, correctionKind: .spelling,
      rawWord: "teh", emittedWord: "the", intendedWord: "teh",
      rawPoints: [], spacePoint: nil,
      left2Tokens: ["code", "42"], boxes: sampleBoxes(), profileSnapshot: nil
    )
    expect(TypingTraceSanitizer.sanitize(badLeft) == nil, "Digit in left2Tokens rejected")

    let badIntended = TypingFailureTrace(
      id: UUID(), build: 56, timestampBucket: "2026-12-27T15Z", layout: "outerPortrait",
      failureKind: .barOverride, correctionKind: .none,
      rawWord: "test", emittedWord: "test", intendedWord: "user@example.com",
      rawPoints: [], spacePoint: nil,
      left2Tokens: ["email"], boxes: sampleBoxes(), profileSnapshot: nil
    )
    expect(TypingTraceSanitizer.sanitize(badIntended) == nil, "Email in intendedWord rejected")

    let capsMulti = TypingFailureTrace(
      id: UUID(), build: 56, timestampBucket: "2026-12-27T15Z", layout: "outerPortrait",
      failureKind: .retypeAfterSpace, correctionKind: .none,
      rawWord: "the API", emittedWord: "the API", intendedWord: "the api",
      rawPoints: [], spacePoint: nil,
      left2Tokens: [], boxes: sampleBoxes(), profileSnapshot: nil
    )
    expect(TypingTraceSanitizer.sanitize(capsMulti) == nil, "ALL-CAPS subtoken rejected")

    // Timestamp bucket is hour-rounded UTC ISO day+hour.
    let bucket = TypingFailureTrace.bucket(for: Date(timeIntervalSince1970: 1_760_000_123))
    expect(bucket.hasSuffix("Z") && bucket.count == 14, "Hour-rounded UTC bucket format: \(bucket)")
  }

  #if VOICE_MILL_PERSONAL
    static func testPersonalTraceStoreHPKEAndEviction() throws {
      let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("vm-telemetry-test-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tmpDir) }

      let suiteName = "org.example.voicemill.test.\(UUID().uuidString)"
      let defaults = UserDefaults(suiteName: suiteName)!
      defer { defaults.removePersistentDomain(forName: suiteName) }

      // Default enabled is true in personal builds.
      expect(PersonalTypingTraceStore.isEnabled(defaults: defaults), "Default toggle true in personal builds")

      let privKey = ReportBox.PrivateKey()
      let pubKey = privKey.publicKey

      let trace1 = TypingFailureTrace(
        id: UUID(), build: 56, timestampBucket: "2026-12-27T15Z", layout: "outerPortrait",
        failureKind: .undoBackspace, correctionKind: .realWord,
        rawWord: "cab", emittedWord: "can", intendedWord: "cab",
        rawPoints: [TouchSample(x: 100, y: 120), TouchSample(x: 30, y: 60), TouchSample(x: 200, y: 120)],
        spacePoint: TouchSample(x: 180, y: 165),
        left2Tokens: ["my", "yellow"], boxes: sampleBoxes(),
        profileSnapshot: ["asdfg": SpatialRegionOffset(n: 20, dx: 100, dy: 0)]
      )

      // Toggle off blocks writes & export.
      PersonalTypingTraceStore.setEnabled(false, defaults: defaults)
      expect(!PersonalTypingTraceStore.isEnabled(defaults: defaults), "Toggle off respected")
      let skipped = try PersonalTypingTraceStore.append(
        trace1, overrideDirectory: tmpDir, overrideDefaults: defaults, overrideRecipient: pubKey)
      expect(!skipped, "Append skipped when disabled")
      expect(PersonalTypingTraceStore.recordCount(overrideDirectory: tmpDir) == 0, "Zero records when disabled")
      do {
        _ = try PersonalTypingTraceStore.export(overrideDirectory: tmpDir, overrideDefaults: defaults)
        expect(false, "Export must throw when disabled")
      } catch ReportError.disabled {}

      // Toggle on, seal, verify ciphertext has NO plaintext words.
      PersonalTypingTraceStore.setEnabled(true, defaults: defaults)
      let wrote = try PersonalTypingTraceStore.append(
        trace1, overrideDirectory: tmpDir, overrideDefaults: defaults, overrideRecipient: pubKey)
      expect(wrote, "Append succeeded")
      let bundle = try PersonalTypingTraceStore.export(overrideDirectory: tmpDir, overrideDefaults: defaults)
      expect(bundle.range(of: Data("yellow".utf8)) == nil, "Ciphertext must not contain plaintext left2Tokens")
      expect(bundle.range(of: Data("cab".utf8)) == nil, "Ciphertext must not contain plaintext rawWord")

      // Decrypt with TraceReader.importBundle, verify round-trip and deduplication.
      let jsonlURL = tmpDir.appendingPathComponent("traces.jsonl")
      let summary1 = try TraceReader.importBundle(bundle, key: privKey, outputURL: jsonlURL)
      expect(summary1.totalInBundle == 1 && summary1.added == 1 && summary1.duplicates == 0, "First import summary")
      expect(summary1.byFailureKind["undoBackspace"] == 1, "Failure kind counted")

      // Re-importing same bundle deduplicates cleanly.
      let summary2 = try TraceReader.importBundle(bundle, key: privKey, outputURL: jsonlURL)
      expect(summary2.totalInBundle == 1 && summary2.added == 0 && summary2.duplicates == 1, "Duplicate skipped")

      let lines = try String(contentsOf: jsonlURL, encoding: .utf8).split(separator: "\n")
      expect(lines.count == 1, "JSONL has 1 deduplicated line")
      let roundTrip = try JSONDecoder().decode(TypingFailureTrace.self, from: Data(lines[0].utf8))
      expect(roundTrip == trace1, "Exact TypingFailureTrace HPKE round-trip")

      // Wrong key must fail decryption.
      do {
        _ = try TraceReader.importBundle(bundle, key: ReportBox.PrivateKey(), outputURL: jsonlURL)
        expect(false, "Wrong key must fail decryption")
      } catch {}

      // Export with clear: true drains the store.
      let drained = try PersonalTypingTraceStore.export(
        clear: true, overrideDirectory: tmpDir, overrideDefaults: defaults)
      expect(try PersonalTypingTraceStore.parseFrames(drained).count == 1, "Drain returned existing record")
      expect(PersonalTypingTraceStore.recordCount(overrideDirectory: tmpDir) == 0, "Store cleared after drain")

      // 500-record FIFO eviction ring test (append 505 traces -> oldest 5 evicted, newest 500 kept).
      var allIDs = [UUID]()
      for idx in 0..<505 {
        let id = UUID()
        allIDs.append(id)
        let t = TypingFailureTrace(
          id: id, build: 56, timestampBucket: "2026-12-27T15Z", layout: "outerPortrait",
          failureKind: idx.isMultiple(of: 2) ? .undoBackspace : .retypeAfterSpace,
          correctionKind: .spelling,
          rawWord: "teh", emittedWord: "the", intendedWord: "teh",
          rawPoints: [], spacePoint: nil, left2Tokens: [], boxes: [:], profileSnapshot: nil
        )
        let ok = try PersonalTypingTraceStore.append(
          t, overrideDirectory: tmpDir, overrideDefaults: defaults, overrideRecipient: pubKey)
        expect(ok, "Append #\(idx)")
      }
      expect(PersonalTypingTraceStore.recordCount(overrideDirectory: tmpDir) == 500, "Ring capped at 500 records")
      let bigBundle = try PersonalTypingTraceStore.export(overrideDirectory: tmpDir, overrideDefaults: defaults)
      let bigJSONL = tmpDir.appendingPathComponent("ring500.jsonl")
      let bigSummary = try TraceReader.importBundle(bigBundle, key: privKey, outputURL: bigJSONL)
      expect(bigSummary.totalInBundle == 500 && bigSummary.added == 500, "500 decrypted records")
      let ringLines = try String(contentsOf: bigJSONL, encoding: .utf8).split(separator: "\n")
      let firstDecoded = try JSONDecoder().decode(TypingFailureTrace.self, from: Data(ringLines.first!.utf8))
      let lastDecoded = try JSONDecoder().decode(TypingFailureTrace.self, from: Data(ringLines.last!.utf8))
      expect(firstDecoded.id == allIDs[5], "FIFO evicted oldest 5 records (first kept is index 5)")
      expect(lastDecoded.id == allIDs[504], "Newest record preserved (index 504)")
    }
  #endif

  static func main() throws {
    testFluidSpeechEngines()
    try testBuildStatsAndTypingMetrics()
    testRecentCommitRing()
    testSanitizer()
    #if VOICE_MILL_PERSONAL
      try testPersonalTraceStoreHPKEAndEviction()
      let mode = "VOICE_MILL_PERSONAL"
    #else
      let mode = "PUBLIC/TESTFLIGHT"
    #endif
    if failures > 0 { exit(1) }
    print("TelemetryTests passed (\(mode))")
  }
}
