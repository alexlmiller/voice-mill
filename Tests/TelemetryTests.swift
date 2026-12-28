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

  static func testT1PostSpaceRetypeGuards() {
    let field = UUID()
    var ring = RecentCommitRing(ttl: 5.0)

    // T1a: Reject false retype when left2Tokens.last matches emittedWord (previous word was never deleted).
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "hello", emittedWord: "hello", correctionKind: .none,
      timestamp: 10.0, left2Tokens: ["say"]))
    ring.noteBackspaceAfterCommit(fieldID: field, now: 10.5)
    let falseRetype = ring.recordPostSpaceRetype(
      fieldID: field, intendedWord: "world", left2Tokens: ["say", "hello"], now: 11.0)
    expect(falseRetype == nil, "T1: left2Tokens.last == emittedWord must reject false retype")

    // Case-insensitive match must also reject.
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "Hello", emittedWord: "Hello", correctionKind: .none,
      timestamp: 20.0, left2Tokens: []))
    ring.noteBackspaceAfterCommit(fieldID: field, now: 20.5)
    let caseFalseRetype = ring.recordPostSpaceRetype(
      fieldID: field, intendedWord: "there", left2Tokens: ["hello"], now: 21.0)
    expect(caseFalseRetype == nil, "T1: case-insensitive left2Tokens.last == emittedWord rejected")

    // T1b: clearPendingRetype() (called on punctuation/newline/cursor jump) disarms pending retype.
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "worm", emittedWord: "worm", correctionKind: .none,
      timestamp: 30.0, left2Tokens: ["the"]))
    ring.noteBackspaceAfterCommit(fieldID: field, now: 30.5)
    ring.clearPendingRetype()
    // Next word after punctuation has "worm" in left2Tokens; even without pendingRetype it is rejected.
    let afterPunct = ring.recordPostSpaceRetype(
      fieldID: field, intendedWord: "next", left2Tokens: ["the", "worm"], now: 31.0)
    expect(afterPunct == nil, "T1: post-punctuation next word does not fire false retype")

    // T1c: Valid retype where previous word was actually deleted (left2Tokens no longer ends with emittedWord).
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "worm", emittedWord: "worm", correctionKind: .none,
      timestamp: 40.0, left2Tokens: ["the", "big"]))
    ring.noteBackspaceAfterCommit(fieldID: field, now: 40.5)
    let validRetype = ring.recordPostSpaceRetype(
      fieldID: field, intendedWord: "work", left2Tokens: ["the", "big"], now: 41.0)
    expect(
      validRetype?.failureKind == .retypeAfterSpace && validRetype?.rawWord == "worm"
        && validRetype?.intendedWord == "work",
      "T1/T2: genuine retype with intact left2Tokens succeeds")
  }

  static func testT2PartialInPlaceEdit() {
    let field = UUID()
    var ring = RecentCommitRing(ttl: 5.0)

    // Partial in-place edit: "worm" -> backspace 'm' -> type 'k' + space => repaired word "work".
    // Once resolved, a subsequent word "tomorrow" must NOT trigger a second retype on "worm".
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "worm", emittedWord: "worm", correctionKind: .none,
      timestamp: 10.0, left2Tokens: ["at"]))
    ring.noteBackspaceAfterCommit(fieldID: field, now: 10.5)
    let repaired = ring.recordPostSpaceRetype(
      fieldID: field, intendedWord: "work", left2Tokens: ["at"], now: 11.2)
    expect(
      repaired?.rawWord == "worm" && repaired?.emittedWord == "worm"
        && repaired?.intendedWord == "work",
      "T2: partial in-place edit captures repaired word 'work'")

    // Subsequent word in sentence must not steal or double-fire on "worm".
    let stolen = ring.recordPostSpaceRetype(
      fieldID: field, intendedWord: "tomorrow", left2Tokens: ["at", "work"], now: 12.0)
    expect(stolen == nil, "T2: already-traced word cannot steal next word")
  }

  static func testT3DeferredUndoBackspace() {
    let field = UUID()
    var ring = RecentCommitRing(ttl: 5.0)

    // 1. User re-commits original word ("truenas") with space -> intendedWord == "truenas".
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "truenas", emittedWord: "trueness", correctionKind: .spelling,
      timestamp: 10.0, left2Tokens: ["my"]))
    expect(ring.beginDeferredUndo(fieldID: field, original: "truenas", now: 10.5), "T3: beginDeferredUndo succeeds")
    expect(ring.hasPendingUndo && ring.pendingUndoOriginal == "truenas", "T3: pending undo armed")
    let keptOrig = ring.resolvePendingUndo(
      fieldID: field, finalWord: "truenas", delimiter: " ", now: 11.0)
    expect(
      keptOrig?.failureKind == .undoBackspace && keptOrig?.rawWord == "truenas"
        && keptOrig?.emittedWord == "trueness" && keptOrig?.intendedWord == "truenas",
      "T3: re-committing original captures intendedWord = original")
    expect(!ring.hasPendingUndo, "T3: pending undo cleared after resolve")

    // 2. User edits restored typo into true intended word ("dknt" -> "don't").
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "dknt", emittedWord: "dint", correctionKind: .spelling,
      timestamp: 20.0, left2Tokens: ["i"]))
    expect(ring.beginDeferredUndo(fieldID: field, original: "dknt", now: 20.4), "T3: beginDeferredUndo for dknt")
    ring.notePendingUndoEdited(fieldID: field, now: 20.8)
    let editedUndo = ring.resolvePendingUndo(
      fieldID: field, finalWord: "don't", delimiter: " ", now: 21.5)
    expect(
      editedUndo?.failureKind == .undoBackspace && editedUndo?.rawWord == "dknt"
        && editedUndo?.emittedWord == "dint" && editedUndo?.intendedWord == "don't",
      "T3: edited undo captures finalWord 'don't' instead of gibberish 'dknt'")

    // 3. User edits restored word and ends with punctuation ("Thse" -> "These" + ".").
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "Thse", emittedWord: "The", correctionKind: .spelling,
      timestamp: 30.0, left2Tokens: []))
    expect(ring.beginDeferredUndo(fieldID: field, original: "Thse", now: 30.3), "T3: beginDeferredUndo for Thse")
    ring.notePendingUndoEdited(fieldID: field, now: 30.6)
    let editedPunct = ring.resolvePendingUndo(
      fieldID: field, finalWord: "These", delimiter: ".", now: 31.2)
    expect(
      editedPunct?.failureKind == .undoBackspace && editedPunct?.intendedWord == "These",
      "T3: edited undo ending in punctuation captures finalWord 'These'")

    // 4. User only deleted trailing space to type punctuation (unmodified original + ",") -> dropped!
    for punct in [",", ".", "?", "!", ":", ";", "\n"] {
      ring.recordCommit(makeSnapshot(
        fieldID: field, rawWord: "im", emittedWord: "I’m", correctionKind: .contraction,
        timestamp: 40.0, left2Tokens: []))
      expect(ring.beginDeferredUndo(fieldID: field, original: "im", now: 40.3), "T3: beginDeferredUndo for punct '\(punct)'")
      let dropped = ring.resolvePendingUndo(
        fieldID: field, finalWord: "im", delimiter: punct, now: 40.6)
      expect(dropped == nil, "T3: space-delete-for-punctuation '\(punct)' must drop trace")
    }

    // 5. User re-accepted exact same emittedWord (including curly vs straight apostrophe) -> dropped!
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "dont", emittedWord: "don’t", correctionKind: .contraction,
      timestamp: 50.0, left2Tokens: ["i"]))
    expect(ring.beginDeferredUndo(fieldID: field, original: "dont", now: 50.3), "T3: beginDeferredUndo for same-word")
    ring.notePendingUndoEdited(fieldID: field, now: 50.6)
    let sameWord = ring.resolvePendingUndo(
      fieldID: field, finalWord: "don't", delimiter: " ", now: 51.0)
    expect(sameWord == nil, "T3: re-committing emittedWord (apostrophe-normalized) must drop trace")

    // 6. Field switch / TTL expiry: finalize with original ONLY if kept intact (not edited/deleted).
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "truenas", emittedWord: "trueness", correctionKind: .spelling,
      timestamp: 60.0, left2Tokens: ["on"]))
    expect(ring.beginDeferredUndo(fieldID: field, original: "truenas", now: 60.3), "T3: beginDeferredUndo for kept exit")
    let keptOnExit = ring.finalizePendingUndoIfKept(keptInField: true)
    expect(
      keptOnExit?.failureKind == .undoBackspace && keptOnExit?.intendedWord == "truenas",
      "T3: unedited original kept in field finalizes on exit/TTL")

    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "deoendencjes", emittedWord: "dependencies", correctionKind: .spelling,
      timestamp: 70.0, left2Tokens: []))
    expect(ring.beginDeferredUndo(fieldID: field, original: "deoendencjes", now: 70.3), "T3: beginDeferredUndo for deleted exit")
    ring.notePendingUndoEdited(fieldID: field, now: 70.5)
    let deletedOnExit = ring.finalizePendingUndoIfKept(keptInField: true)
    expect(deletedOnExit == nil, "T3: edited/deleted undo without re-commit drops on exit/TTL")

    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "truenas", emittedWord: "trueness", correctionKind: .spelling,
      timestamp: 80.0, left2Tokens: []))
    expect(ring.beginDeferredUndo(fieldID: field, original: "truenas", now: 80.3), "T3: beginDeferredUndo for missing text")
    let missingOnTTL = ring.finalizePendingUndoIfKept(keptInField: false)
    expect(missingOnTTL == nil, "T3: original no longer in field drops on TTL")
  }

  static func testT4T5LookaheadPointsAndSupersede() {
    let field = UUID()
    var ring = RecentCommitRing(ttl: 5.0)

    // T4/T5: Word 1 committed, then word 2 triggers lookahead with full two-word rawPoints + spacePoint.
    let w1Points: [TouchSample?] = [
      TouchSample(x: 50, y: 20), TouchSample(x: 30, y: 70), TouchSample(x: 110, y: 70),
    ]
    let spPoint = TouchSample(x: 180, y: 165)
    let w2Points: [TouchSample?] = (0..<9).map { i in TouchSample(x: Double(20 + i * 20), y: 20) }
    let fullPoints = w1Points + [spPoint] + w2Points

    let word1 = TypingCommitSnapshot(
      fieldID: field, build: 58, layout: "outerPortrait", timestamp: 10.0,
      date: Date(timeIntervalSince1970: 1_760_000_000),
      rawWord: "wad", emittedWord: "wad", correctionKind: .none, delimiter: " ",
      rawPoints: w1Points, spacePoint: spPoint, left2Tokens: ["i"],
      boxes: sampleBoxes(), profileSnapshot: nil,
      isSecureTextEntry: false, fieldKind: .prose, calibrationActive: false
    )
    ring.recordCommit(word1)

    let lookahead = TypingCommitSnapshot(
      fieldID: field, build: 58, layout: "outerPortrait", timestamp: 10.6,
      date: Date(timeIntervalSince1970: 1_760_000_000),
      rawWord: "wad wondering", emittedWord: "was wondering", correctionKind: .lookahead, delimiter: " ",
      rawPoints: fullPoints, spacePoint: spPoint, left2Tokens: ["i"],
      boxes: sampleBoxes(), profileSnapshot: nil,
      isSecureTextEntry: false, fieldKind: .prose, calibrationActive: false
    )
    ring.recordCommit(lookahead)

    expect(ring.hasPendingLookaheadRetype(fieldID: field, now: 11.0), "T5: detects pending lookahead commit")
    ring.noteBackspaceAfterCommit(fieldID: field, now: 11.0)

    // T1 guard on multi-word lookahead: if "wondering" still precedes next word, reject!
    let falseLA = ring.recordLookaheadRetype(
      fieldID: field, intendedWord: "about", left2Tokens: ["was", "wondering"], now: 11.2)
    expect(falseLA == nil, "T1/T5: multi-word lookahead rejects when last emitted token still precedes")

    // Genuine retype hits lookahead commit, preserves full 13 rawPoints + spacePoint!
    let laTrace = ring.recordLookaheadRetype(
      fieldID: field, intendedWord: "wad wondering", left2Tokens: ["i"], now: 11.5)
    expect(laTrace?.failureKind == .lookaheadRetype, "T5: lookaheadRetype emitted")
    expect(laTrace?.rawWord == "wad wondering", "T4: full rawWord preserved")
    expect(laTrace?.rawPoints.count == "wad wondering".count, "T4: rawPoints.count == rawWord.count (13)")
    expect(laTrace?.spacePoint == spPoint, "T4: inter-word spacePoint preserved")

    // T5: Word 1 ("wad") was superseded and marked traced, so another retype CANNOT double-fire on word 1!
    let doubleFire = ring.recordPostSpaceRetype(
      fieldID: field, intendedWord: "was", left2Tokens: ["i"], now: 12.0)
    expect(doubleFire == nil, "T5: superseded word 1 must not double-fire retypeAfterSpace")

    // Also verify merge supersedes word 1 in the ring.
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "tomor", emittedWord: "tomor", correctionKind: .none,
      timestamp: 20.0, left2Tokens: ["see", "you"]))
    ring.recordCommit(makeSnapshot(
      fieldID: field, rawWord: "tomor row", emittedWord: "tomorrow", correctionKind: .merge,
      timestamp: 20.5, left2Tokens: ["see", "you"]))
    expect(ring.hasPendingLookaheadRetype(fieldID: field, now: 21.0), "T5: detects pending merge commit")
    let mergeUndo = ring.recordUndo(viaChip: true, fieldID: field, intendedWord: "tomor row", now: 21.0)
    expect(mergeUndo?.correctionKind == .merge, "T5: merge undo traces merge snapshot")
    let word1Ghost = ring.recordPostSpaceRetype(
      fieldID: field, intendedWord: "tumor", left2Tokens: ["see", "you"], now: 21.5)
    expect(word1Ghost == nil, "T5: word 1 superseded by merge must not double-fire")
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

      // exportToTemporaryFile() writes VoiceMill.vmtraces and clear() wipes the store.
      let tmpExportURL = try PersonalTypingTraceStore.exportToTemporaryFile(
        clear: false, overrideDirectory: tmpDir, overrideDefaults: defaults)
      defer { try? FileManager.default.removeItem(at: tmpExportURL) }
      expect(
        tmpExportURL.lastPathComponent == PersonalTypingTraceStore.exportFilename,
        "Temp export uses exportFilename (VoiceMill.vmtraces)")
      let exportedBytes = try Data(contentsOf: tmpExportURL)
      expect(
        try PersonalTypingTraceStore.parseFrames(exportedBytes).count == 500,
        "Temp export file contains all 500 framed records")
      expect(
        PersonalTypingTraceStore.recordCount(overrideDirectory: tmpDir) == 500,
        "Non-clearing temp export preserves recordCount")

      try PersonalTypingTraceStore.clear(overrideDirectory: tmpDir)
      expect(
        PersonalTypingTraceStore.recordCount(overrideDirectory: tmpDir) == 0,
        "clear() resets recordCount to 0")
    }
  #endif

  static func main() throws {
    testFluidSpeechEngines()
    try testBuildStatsAndTypingMetrics()
    testRecentCommitRing()
    testT1PostSpaceRetypeGuards()
    testT2PartialInPlaceEdit()
    testT3DeferredUndoBackspace()
    testT4T5LookaheadPointsAndSupersede()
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
