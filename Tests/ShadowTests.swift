import Foundation

@main enum ShadowTests {
  static let grid: [Character: CGRect] = {
    var boxes = [Character: CGRect]()
    for (row, keys) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
      for (column, key) in keys.enumerated() {
        let x = Double(column) + [0, 0.5, 1.5][row]
        boxes[key] = CGRect(x: x - 0.5, y: Double(row) - 0.5, width: 1, height: 1)
      }
    }
    boxes[" "] = CGRect(x: 2, y: 2.5, width: 5, height: 1)
    return boxes
  }()

  static func taps(_ text: String, x: Double = 0, y: Double = 0) -> PracticeTaps {
    let points = text.lowercased().map { c in
      grid[c].map { CGPoint(x: $0.midX + x, y: $0.midY + y) }
    }
    return PracticeTaps(text: text, points: points, boxes: grid)
  }

  // Cross-check generated vectors against the separate Python reference.
  struct Trial: Decodable {
    let raw, control, supplement, gated: String
    let x, y: Double
  }
  static func parity(_ words: Words) throws {
    let samples = try JSONDecoder().decode([Trial].self, from: FileHandle.standardInput.readDataToEndOfFile())
    precondition(!samples.isEmpty)
    var extra = 0, strict = 0
    for sample in samples {
      let input = taps(sample.raw, x: sample.x, y: sample.y)
      let control = words.practiceReplay(sample.raw)
      precondition(control.text == sample.control, "Release changed for \(sample.raw)")
      let result = ShadowDecoder.decode(input, control: control, words: words, budget: 2)
      precondition(result?.supplement == sample.supplement && result?.gated == sample.gated,
        "Mismatch for \(sample) got \(String(describing: result))")
      extra += result!.supplementChanges
      strict += result!.gatedChanges
    }
    precondition(extra > strict && strict > 0)
    print("\(samples.count) build 33 controls and both overlays match Python, \(extra)/\(strict) additional edits")
  }

  static func practice(_ words: Words) throws {
    let run = UUID()
    func trace(_ round: PracticeRound, _ text: String, dropFirst: Bool = false) -> PracticeTrace {
      let result = PracticeTrace(round)
      result.observeLayout(.outerPortrait, patterns: nil)
      result.signals.autocorrectEnabled = true
      result.signals.reviewNextEnabled = true
      for (i, c) in text.enumerated() {
        let key = Character(c.lowercased())
        if let box = grid[key], i != 0 || !dropFirst {
          result.land(key, at: CGPoint(x: box.midX, y: box.midY), grid: grid)
        }
        result.key(String(c), time: Double(i))
        if c == " " { result.periodShortcut() }
      }
      return result
    }
    var first = PracticeRound(.type, 0, runID: run)
    first.checking = true
    let raw = "Robin is on her way hime "
    let control = "Robin is on her way hime "
    let wrong = "Robin is on her way hame "
    let live = trace(first, raw)
    let reply = live.finish(neighbor: Words.neighbor, correct: { PracticeReplay(text: $0) }) { input, base in
      precondition(input.text == raw && base.text == control && input.points.count == raw.count)
      return ShadowReadings(supplement: "Robin is on her wrong home ", gated: "Robin is on her way home ",
        supplementChanges: 2, gatedChanges: 1, evaluatedWords: 5, protectedSplits: 0)
    }
    let bytes = try JSONEncoder().encode(reply)
    let restored = try JSONDecoder().decode(PracticeReply.self, from: bytes)
    func score(_ text: String, _ round: PracticeRound, _ reply: PracticeReply) -> PracticeScore {
      PracticeScore(round, response: text, elapsed: 12, build: "34", reply: reply)
    }
    let scored = score(control, first, restored)
    let pair = scored.signals!.decoderComparison!
    precondition(pair.evaluatedWords == 5 && pair.protectedSplits == 0 && scored.signals?.decoderSkipped == nil)
    precondition(pair.baselineErrors == 1 && pair.units == scored.typing?.units)
    precondition(pair.supplement.gainedWords == 1 && pair.supplement.lostWords == 1)
    precondition(pair.gated.errors == 0 && pair.gated.gainedWords == 1 && pair.gated.lostWords == 0)
    precondition(scored.comparison?.finalText == control && scored.comparison?.rawTaps == raw)
    let exported = PracticeBook(scores: [scored]).report
    precondition(exported.contains("decoderComparison") && exported.contains("lostWords"))
    for secret in ["controlDigest", "wrong", "points", "boxes", "CGPoint", "CGRect"] {
      precondition(!exported.contains(secret) && !String(decoding: bytes, as: UTF8.self).contains("wrong"))
    }
    var oldPair = try JSONSerialization.jsonObject(with: JSONEncoder().encode(pair)) as! [String: Any]
    oldPair["protectedSplits"] = nil
    oldPair["evaluatedWords"] = nil
    let old = try JSONDecoder().decode(DecoderComparison.self, from: JSONSerialization.data(withJSONObject: oldPair))
    precondition(old.evaluatedWords == nil && old.protectedSplits == nil && old.baselineErrors == 1)
    let mismatch = score(wrong, first, restored)
    precondition(mismatch.typing?.errors == scored.typing?.errors)
    precondition(mismatch.signals?.decoderSkipped == .controlMismatch)
    precondition(mismatch.signals?.decoderComparison == nil && mismatch.signals?.decoderControlMismatch == true)
    precondition(score(control, PracticeRound(.type, 0, runID: run), restored).signals == nil)
    var legacy = restored
    legacy.controlDigest = nil
    precondition(score(control, first, legacy).signals?.decoderComparison == nil)
    var unchecked = first
    unchecked.checking = false
    precondition(score(control, unchecked, restored).signals?.decoderComparison == nil)

    for i in [0, 5, 9] {
      var round = PracticeRound(.type, i, runID: run)
      round.checking = true
      let text = "we can go now  We are ready "
      let reply = trace(round, text).finish(neighbor: Words.neighbor, correct: { words.practiceReplay($0) }) {
        input, base in
        precondition(input.text == "we can go now. We are ready " && input.points.count == text.count)
        return ShadowDecoder.decode(input, control: base, words: words)
      }
      let checked = score(words.replay("we can go now. We are ready "), round, reply)
      precondition(checked.signals?.decoderComparison != nil && checked.comparison?.rawTaps == text)
    }
    @discardableResult func excluded(_ test: PracticeTrace, checking: Bool = true) -> DecoderSkip? {
      let reply = test.finish(neighbor: Words.neighbor, checking: checking, correct: { PracticeReplay(text: $0) }) { _, _ in
        preconditionFailure("Unexpected shadow replay")
      }
      precondition(reply.signals.decoderComparison == nil && reply.controlDigest == nil)
      return reply.signals.decoderSkipped
    }
    precondition(excluded(trace(first, raw), checking: false) == nil)
    excluded(trace(PracticeRound(.type, 0), raw))
    excluded(trace(PracticeRound(.speak, 0, runID: run), raw))
    excluded(trace(PracticeRound(.type, 0, now: Date(timeIntervalSince1970: 0), runID: run), raw))
    precondition(excluded(trace(first, raw, dropFirst: true)) == .traceMismatch)
    precondition(excluded(trace(first, "word42 ")) == .unsupported)
    let edited = trace(first, raw)
    edited.key("delete", time: 50)
    precondition(excluded(edited) == .edited)
    let noReplay = trace(first, raw).finish(neighbor: Words.neighbor, shadow: { _, _ in
      preconditionFailure("Missing release")
    })
    precondition(noReplay.signals.decoderSkipped == .replayUnavailable)
    let noDecoder = trace(first, raw).finish(neighbor: Words.neighbor, correct: { words.practiceReplay($0) }) {
      _, _ in nil
    }
    precondition(noDecoder.signals.decoderSkipped == .decoderUnavailable)
    let slow = trace(first, raw).finish(neighbor: Words.neighbor, correct: { words.practiceReplay($0) }) {
      _, _ in
      Thread.sleep(forTimeInterval: ShadowReadings.budget + 0.01)
      return nil
    }
    precondition(slow.signals.decoderSkipped == .overBudget && slow.controlDigest == nil)
    let long = "He gotit for us  Do you knkw hkw mich we owe hime foe the parts and the trip"
    let longReply = trace(first, long).finish(neighbor: Words.neighbor, correct: { words.practiceReplay($0) }) {
      ShadowDecoder.decode($0, control: $1, words: words, budget: 2)
    }
    let longControl = words.replay(long.replacingOccurrences(of: "  ", with: ". "))
    let longScore = score(longControl, first, longReply)
    precondition((longScore.signals?.decoderComparison?.supplement.changes ?? 0) > 0)
    precondition(longScore.comparison?.rawTaps == long && longScore.comparison?.finalText == longControl)
    let repaired = "Are you free at half past five? I could swimg by on my way tonthe fame and gice you a lift"
    let baseline = words.replay(repaired)
    let submitted = trace(first, repaired).finish(neighbor: Words.neighbor, correct: { words.practiceReplay($0) }) {
      ShadowDecoder.decode($0, control: $1, words: words, budget: 2)
    }
    let retained = score(baseline, first, submitted)
    precondition(retained.signals?.decoderComparison?.protectedSplits == 1)
    precondition((retained.signals?.decoderComparison?.evaluatedWords ?? 0) >= 12)
    precondition(retained.comparison?.finalText == baseline && retained.comparison?.rawTaps == repaired)
    precondition(score(baseline + " ", first, submitted).signals?.decoderSkipped == .controlMismatch)
    let report = PracticeBook(scores: [retained]).report
    precondition(report.contains("evaluatedWords") && report.contains("protectedSplits"))
    for key in ["points", "boxes", "controlDigest", "splits"] { precondition(!report.contains(key)) }
    let cases: [(PracticeTrace) -> Void] = [
      { $0.signals.autocorrectEnabled = false }, { $0.signals.reviewNextEnabled = false },
      { $0.interrupted() }, { $0.signals.cancelled += 1 }, { $0.signals.choices += 1 },
      { $0.signals.swipes += 1 }, { $0.signals.usedMic = true }, { $0.key("delete", time: 50) },
      { $0.key("N", time: 50, startingOver: true) }, { $0.observeLayout(.innerPortrait, patterns: nil) },
      { $0.observeLayout(.outerPortrait, patterns: nil, wideKeyGaps: false) },
    ]
    for change in cases {
      let test = trace(first, raw)
      change(test)
      excluded(test)
    }

    // Edited-phrase segmented evaluation recovers tap evidence for both
    // unedited words and backspaced/suggestion-chosen words without leaking text/points.
    var editedRound = PracticeRound(.type, 0, runID: run)
    editedRound.checking = true
    let editedTrace = PracticeTrace(editedRound)
    editedTrace.observeLayout(.outerPortrait, patterns: nil)
    editedTrace.signals.autocorrectEnabled = true
    editedTrace.signals.reviewNextEnabled = true
    func tapWord(_ text: String, shifts: [Int: (Double, Double)] = [:], time: inout Double) {
      for (i, c) in text.enumerated() {
        let key = Character(c.lowercased())
        if let box = grid[key] {
          let shift = shifts[i] ?? (0, 0)
          editedTrace.land(key, at: CGPoint(x: box.midX + shift.0, y: box.midY + shift.1), grid: grid)
        }
        editedTrace.key(String(c), time: time)
        time += 0.1
      }
    }
    var t = 1.0
    tapWord("Robin is on her ", time: &t)
    // User mistypes "way" as "wsu" (s near a, u near y), hits Space, backspaces & retypes "way home"
    let typoShifts: [Int: (Double, Double)] = [1: (-0.44, 0), 2: (-0.44, 0)]
    tapWord("wsu ", shifts: typoShifts, time: &t)
    for _ in 0..<4 { editedTrace.key("delete", time: t); t += 0.1 }
    tapWord("way ", time: &t)
    tapWord("home", time: &t)
    let editedReply = editedTrace.finish(
      neighbor: Words.neighbor, includeEdited: true,
      correct: { words.practiceReplay($0) },
      shadow: { ShadowDecoder.decode($0, control: $1, words: words, budget: 2) })
    precondition(editedReply.signals.decoderComparison == nil && editedReply.signals.decoderSkipped == .edited)
    precondition(editedReply.rawTaps == nil && editedReply.controlDigest == nil)
    let ed = editedReply.signals.editedComparison!
    precondition(ed.targetWords == 6 && ed.capturedWords == 6 && ed.editedWords == 1, "\(ed)")
    precondition(ed.controlMatched == 5 && ed.editedControlMatched == 0, "\(ed)")
    precondition(ed.supplementMatched == 6 && ed.editedSupplementMatched == 1, "\(ed)")
    precondition(ed.gatedMatched == 6 && ed.editedGatedMatched == 1, "\(ed)")
    let editedScore = score(editedRound.target, editedRound, editedReply)
    let editedExport = PracticeBook(scores: [editedScore]).report
    precondition(editedExport.contains("editedComparison") && editedExport.contains("editedSupplementMatched"))
    for secret in ["wsu", "points", "boxes", "CGPoint", "CGRect", "controlDigest"] {
      precondition(!editedExport.contains(secret), secret)
    }

    // Choice tap captures first attempt before the user tapped the suggestion bar.
    let choiceTrace = PracticeTrace(editedRound)
    choiceTrace.observeLayout(.outerPortrait, patterns: nil)
    choiceTrace.signals.autocorrectEnabled = true
    choiceTrace.signals.reviewNextEnabled = true
    var t2 = 1.0
    for c in "Robin is on her " {
      let key = Character(c.lowercased())
      if let box = grid[key] { choiceTrace.land(key, at: CGPoint(x: box.midX, y: box.midY), grid: grid) }
      choiceTrace.key(String(c), time: t2); t2 += 0.1
    }
    for (i, c) in "wsu".enumerated() {
      let key = Character(c.lowercased())
      let shift = typoShifts[i] ?? (0, 0)
      if let box = grid[key] { choiceTrace.land(key, at: CGPoint(x: box.midX + shift.0, y: box.midY + shift.1), grid: grid) }
      choiceTrace.key(String(c), time: t2); t2 += 0.1
    }
    choiceTrace.choice()
    for c in " home" {
      let key = Character(c.lowercased())
      if let box = grid[key] { choiceTrace.land(key, at: CGPoint(x: box.midX, y: box.midY), grid: grid) }
      choiceTrace.key(String(c), time: t2); t2 += 0.1
    }
    let choiceReply = choiceTrace.finish(
      neighbor: Words.neighbor, includeEdited: true,
      correct: { words.practiceReplay($0) },
      shadow: { ShadowDecoder.decode($0, control: $1, words: words, budget: 2) })
    let choiceEd = choiceReply.signals.editedComparison!
    precondition(choiceReply.signals.choices == 1 && choiceEd.capturedWords == 6 && choiceEd.editedWords == 1, "\(choiceEd)")
    precondition(choiceEd.editedControlMatched == 0 && choiceEd.editedSupplementMatched == 1 && choiceEd.editedGatedMatched == 1, "\(choiceEd)")
    print("Shadow submission, score alignment, control mismatch, opt-outs, edited-phrase capture and export isolation passed")
  }

  static func geometry() {
    let dimensions: [(TypingLayout, CGFloat, CGFloat)] = [
      (.outerPortrait, 466, 452), (.outerLandscape, 678, 528),
      (.innerPortrait, 669, 655), (.innerLandscape, 951, 801),
    ]
    for (layout, width, available) in dimensions {
      for span in [available, 310] {
        let grid = KeyGrid(layout: layout, displayWidth: width, available: span, toolbar: true)
        var boxes = [Character: CGRect]()
        for (row, keys) in ["qwertyuiop", "asdfghjkl", "-zxcvbnm-"].enumerated() {
          let units: [CGFloat] = keys.map { $0 == "-" ? 1.5 : 1 }
          for (key, frame) in zip(keys, grid.frames(row: row, units: units)) where key != "-" {
            boxes[key] = frame.slot
          }
        }
        boxes[" "] = grid.frames(row: 3, units: [1, 1, 1, 0, 1, 1.5], space: 3)[3].slot
        let measured = ShadowDecoder.Grid(boxes)!
        precondition(abs(measured.dx - grid.pitch) < 0.001 && abs(measured.dy - grid.rowPitch) < 0.001)
        let w = boxes["w"]!
        let costs = measured.costs(119, at: CGPoint(x: w.midX, y: w.midY))!
        precondition(abs(costs[113]! - costs[101]!) < 0.001) // Q and E are equidistant.
        if layout == .outerPortrait && span == available { precondition(measured.dx == 43.5) }
        boxes["e"] = boxes["w"]
        precondition(ShadowDecoder.Grid(boxes) == nil)
      }
    }
    print("Decoder pitch and edge costs passed on all Duo layouts and narrow grids")
  }

  static func main() throws {
    var words = try Words(directory: URL(fileURLWithPath: "Keyboard/English"))
    guard CommandLine.arguments.count == 1 else { return try parity(words) }
    geometry()
    try practice(words)
    func decode(_ text: String, _ control: String? = nil, x: Double = 0) -> ShadowReadings? {
      ShadowDecoder.decode(taps(text, x: x), control: PracticeReplay(text: control ?? text), words: words)
    }
    precondition(decode("i was uo by three", x: 0.44)?.supplement == "i was up by three")
    precondition(decode("i was uo by three", "i was up by three", x: 0.44)?.supplementChanges == 0)
    // Never guess a correspondence from the text when split provenance is missing.
    precondition(decode("andthe uo", "and the uo", x: 0.44) == nil)
    precondition(decode("i was uo", "i, was uo") == nil)
    let split = "i was uo by three. try tosign in tosign in. i was uo by three"
    let release = words.practiceReplay(split)
    precondition(release.splits == [6: 2, 8: 2])
    let result = ShadowDecoder.decode(taps(split, x: 0.44), control: release, words: words, budget: 2)!
    precondition(result.protectedSplits == 2 && result.evaluatedWords > 0)
    precondition(result.supplement == release.text.replacingOccurrences(of: "uo", with: "up"), result.supplement)
    precondition(result.gated.contains("to sign in to sign in"))
    let multi = PracticeReplay(text: "one two three, i was uo by three", splits: [0: 3])
    let after = ShadowDecoder.decode(taps("onetwothree, i was uo by three", x: 0.44), control: multi, words: words)
    precondition(after?.supplement == "one two three, i was up by three")
    precondition(decode("Theyre uo", "They're up")?.gated == "They're up")
    for text in ["a fir tree", "it was too easy", "i took a cab home", "UO", "iPhone"] {
      precondition(decode(text)?.supplement == text)
    }
    for text in ["test@example.org", "key.name", "abc22", "we're", "foo_bar", "a/b", ""] {
      precondition(decode(text) == nil)
    }
    precondition(ShadowDecoder.decode(taps("test"), control: PracticeReplay(text: "test"), words: words, budget: 0) == nil)
    let broken = PracticeTaps(text: "test", points: [nil, nil, nil, nil], boxes: grid)
    precondition(ShadowDecoder.decode(broken, control: PracticeReplay(text: "test"), words: words) == nil)
    precondition(ShadowDecoder.decode(PracticeTaps(text: "up", points: [nil], boxes: grid),
      control: PracticeReplay(text: "up"), words: words) == nil)
    let raw = "i was uo by three"
    let before = words.replay(raw)
    _ = decode(raw, before, x: 0.44)
    precondition(words.replay(raw) == before)

    var times = [Double](), extra = 0
    for id in 0..<2000 where !(1200..<1600).contains(id) {
      guard let text = PracticeDeck.cue(id, mode: .type)?.target else { continue }
      let input = taps(text.replacingOccurrences(of: "'", with: ""))
      let control = words.practiceReplay(input.text)
      let start = ProcessInfo.processInfo.systemUptime
      let result = ShadowDecoder.decode(input, control: control, words: words, budget: 2)
      times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
      guard let result else { preconditionFailure("No reading for \(input.text)") }
      precondition(result.gatedChanges <= result.supplementChanges)
      extra += result.supplementChanges
    }
    times.sort()
    precondition(times.count >= 200 && extra == 0)
    print("Centered practice taps, \(times.count) phrases, \(extra) extra edits, decoder ms median/p95/max",
      [times[times.count/2], times[times.count*95/100], times.last!].map { String(format: "%.2f", $0) })
    words.personalize(["uo"])
    precondition(decode("i was uo by three", x: 0.44)?.supplement == "i was uo by three")
  }
}
