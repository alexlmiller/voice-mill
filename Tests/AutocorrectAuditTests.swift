import CoreGraphics
import Foundation

@main enum AutocorrectAuditTests {
  static var failures = 0
  static func expect(_ cond: Bool, _ msg: String, line: UInt = #line) {
    if !cond {
      fputs("FAIL (line \(line)): \(msg)\n", stderr)
      failures += 1
    }
  }

  static func defaultBoxes() -> [Character: CGRect] {
    var boxes = [Character: CGRect]()
    for g in LetterKeyLayout().defaultGeometry {
      boxes[g.character] = g.frame
    }
    if let b = boxes["b"], let v = boxes["v"], let n = boxes["n"] {
      let rowH = boxes["a"]!.midY - boxes["q"]!.midY
      boxes[" "] = CGRect(
        x: v.minX,
        y: b.midY + rowH - b.height / 2,
        width: (n.maxX - v.minX) * 1.4,
        height: b.height)
    }
    return boxes
  }

  static func center(_ ch: Character, in boxes: [Character: CGRect]) -> CGPoint {
    let f = boxes[ch]!
    return CGPoint(x: f.midX, y: f.midY)
  }

  static func toward(
    _ a: Character, _ b: Character, fraction: CGFloat, in boxes: [Character: CGRect]
  ) -> CGPoint {
    let pa = center(a, in: boxes)
    let pb = center(b, in: boxes)
    return CGPoint(x: pa.x + (pb.x - pa.x) * fraction, y: pa.y + (pb.y - pa.y) * fraction)
  }

  static func centeredPoints(for text: String, in boxes: [Character: CGRect]) -> [CGPoint?] {
    text.lowercased().map { ch in
      boxes[ch].map { CGPoint(x: $0.midX, y: $0.midY) }
    }
  }

  static func main() throws {
    let englishDir: URL = {
      let cwd = URL(fileURLWithPath: "Keyboard/English")
      if FileManager.default.fileExists(atPath: cwd.path) { return cwd }
      return Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Keyboard/English")
    }()
    let words = try Words(directory: englishDir)
    let lmData = try Data(
      contentsOf: englishDir.appendingPathComponent("context_model.bin"),
      options: .alwaysMapped)
    let context = EnglishContext(data: lmData)!
    let boxes = defaultBoxes()
    let grid = SpatialDecoder.Grid(boxes)!

    func decode(
      _ raw: String, words customWords: Words? = nil, points: [CGPoint?]? = nil,
      profile: SpatialProfile? = nil, autoCap: Bool = true, online: Bool = true
    ) -> String {
      let w = customWords ?? words
      return w.withPracticeLexicon { table, names in
        let g = SpatialDecoder.Grid(boxes, profile: profile)!
        let dec = SpatialDecoder(
          table: table, context: context, names: names, config: .jointMerge,
          deadline: ProcessInfo.processInfo.systemUptime + 2)
        return online
          ? dec.decodeOnline(raw, points: points, grid: g, autoCap: autoCap)
          : dec.decodePhrase(raw, points: points, grid: g, autoCap: autoCap)
      }
    }

    // 1. P0-3 PersonalWords self-poisoning prevention & one-time sanitizer.
    do {
      var personal = PersonalWords()
      for dictWord in ["the", "and", "from", "were", "well", "its", "ill", "without", "because", "dont", "im", "monday"] {
        personal.accept(dictWord, isDictionaryWord: words.isDictionaryWord)
      }
      expect(personal.entries.isEmpty, "Dictionary words must never be learned: \(personal.entries.map(\.word))")

      for oov in ["KeyVox", "Tadeusz", "Headscale", "ZFS", "JMAP"] {
        personal.accept(oov, isDictionaryWord: words.isDictionaryWord)
      }
      expect(personal.entries.count == 5, "Genuine OOV words must be learned, got \(personal.entries.map(\.word))")

      // Simulate legacy Vault.learned already poisoned with standard English words.
      var legacy = PersonalWords()
      for w in ["the", "were", "well", "its", "ill", "with", "out", "today", "without", "dont", "KeyVox", "Tadeusz", "ZFS"] {
        legacy.accept(w)
      }
      expect(legacy.entries.count == 13, "Legacy pre-sanitize count")
      let changed1 = legacy.sanitize(isDictionaryWord: words.isDictionaryWord)
      expect(changed1, "Sanitizer should report removal of dictionary words")
      expect(Set(legacy.entries.map(\.word)) == Set(["KeyVox", "Tadeusz", "ZFS"]),
             "Sanitizer must keep only genuine OOV words, got \(legacy.entries.map(\.word))")
      let changed2 = legacy.sanitize(isDictionaryWord: words.isDictionaryWord)
      expect(!changed2, "Sanitizer must be idempotent on second run")

      var recovered = words
      recovered.personalize(legacy.entries.map(\.word))
      expect(
        decode("add the file and ill send it", words: recovered, points: centeredPoints(for: "add the file and ill send it", in: boxes))
          == "add the file and I'll send it",
        "Recovered lexicon must expand ill -> I'll")
      expect(
        decode("do it with out me", words: recovered, points: centeredPoints(for: "do it with out me", in: boxes))
          == "do it without me",
        "Recovered lexicon must merge with out -> without")
    }

    // 2. Bezel-shifted slot bias: KeyGrid.spatialFaces uses visible faces, eliminating bezel drift.
    do {
      let configs: [(TypingLayout, CGFloat, CGFloat)] = [
        (.outerPortrait, 393, 393),
        (.outerPortrait, 466, 452),
        (.outerLandscape, 678, 528),
        (.innerPortrait, 669, 655),
        (.innerLandscape, 951, 801),
      ]
      for (layout, display, avail) in configs {
        let kg = KeyGrid(layout: layout, displayWidth: display, available: avail, toolbar: true)
        let faces = kg.spatialFaces()
        expect(faces.count == 27, "spatialFaces count for \(layout)")
        let homeSlots = kg.frames(row: 1, units: [CGFloat](repeating: 1, count: 9))
        // Confirm home-row end slots ARE wider than faces (bezel-shifted), while faces stay centered.
        expect(homeSlots[0].slot.midX < faces["a"]!.midX, "Slot 'a' is bezel-shifted left on \(layout)")
        expect(homeSlots[8].slot.midX > faces["l"]!.midX, "Slot 'l' is bezel-shifted right on \(layout)")
        // Adjacent keys on every row must be spaced by exact pitch in spatialFaces.
        for rowStr in ["qwertyuiop", "asdfghjkl", "zxcvbnm"] {
          let chars = Array(rowStr)
          for i in 0..<(chars.count - 1) {
            let delta = faces[chars[i + 1]]!.midX - faces[chars[i]]!.midX
            expect(abs(delta - kg.pitch) < 0.01, "Pitch drift on \(layout) \(chars[i])->\(chars[i + 1]): \(delta) vs \(kg.pitch)")
          }
        }
        // Row vertical pitch must stay exact down to spacebar.
        let dy1 = faces["a"]!.midY - faces["q"]!.midY
        let dy2 = faces["z"]!.midY - faces["a"]!.midY
        let dy3 = faces[" "]!.midY - faces["b"]!.midY
        expect(abs(dy1 - kg.rowPitch) < 0.01 && abs(dy2 - kg.rowPitch) < 0.01 && abs(dy3 - kg.rowPitch) < 0.01,
               "Row pitch drift on \(layout): \(dy1), \(dy2), \(dy3) vs \(kg.rowPitch)")
        let faceGrid = SpatialDecoder.Grid(faces)!
        for i in 0..<26 {
          expect(faceGrid.halfFlatX[i] == 0, "Letter key \(i) should have zero flat zone on \(layout)")
        }
        expect(faceGrid.halfFlatX[26] > 0, "Spacebar should keep positive flat zone on \(layout)")
      }
    }

    // 3. Spacebar spatial profile observations adjust Y only (dx == 0).
    do {
      var spProf = SpatialProfile()
      for _ in 0..<40 {
        spProf.observe(key: " ", normalizedX: 0.40, normalizedY: -0.25)
      }
      let off = spProf.offset(for: " ")
      expect(off.dx == 0.0 && off.dy < -0.10, "Spacebar offset must shift Y only, got \(off)")
      let baseG = SpatialDecoder.Grid(boxes)!
      let shiftedG = SpatialDecoder.Grid(boxes, profile: spProf)!
      expect(abs(shiftedG.midX[26] - baseG.midX[26]) < 0.001, "Spacebar midX must stay unshifted")
      expect(shiftedG.midY[26] < baseG.midY[26] - 2.0, "Spacebar midY must shift upward with negative dy")
    }

    // 4. Known-word edit-distance-1 transpositions, insertions, and deletions.
    do {
      let structuralFixes: [(String, String)] = [
        ("i came form work today", "I came from work today"),
        ("i have on idea what happened", "I have no idea what happened"),
        ("please open he door", "please open the door"),
        ("take you time with it", "take your time with it"),
        ("it is to late now", "it is too late now"),
        ("turn it of right now", "turn it off right now"),
        ("let me now when you arrive", "let me know when you arrive"),
        ("i think hat is right", "I think that is right"),
        ("that is a god idea", "that is a good idea"),
        ("i thin so too", "I think so too"),
        ("thank your so much", "thank you so much"),
        ("go too sleep early", "go to sleep early"),
        ("a cup off tea please", "a cup of tea please"),
      ]
      for (raw, want) in structuralFixes {
        let out = decode(raw, points: centeredPoints(for: raw, in: boxes), online: true)
        expect(out == want, "Known-word structural fix failed: '\(raw)' -> '\(out)' (want '\(want)')")
      }

      let structuralControls: [String] = [
        "please fill out the form",
        "turn it on right now",
        "he said yes yesterday",
        "can you help me today",
        "go to sleep early",
        "a cup of tea please",
        "right now is fine",
        "put his hat on the desk",
        "oh my god that was loud",
        "walking on thin ice",
        "put it in the box",
        "i saw him at lunch",
        "do we really need two",
        "get the red cup off",
        "on the low shelf",
        "sort them",
      ]
      for ctrl in structuralControls {
        let out = decode(ctrl, points: centeredPoints(for: ctrl, in: boxes), online: true)
        let expected = ctrl.hasPrefix("i ") ? "I" + ctrl.dropFirst() : ctrl
        expect(out == expected, "Known-word structural false positive: '\(ctrl)' -> '\(out)'")
      }
    }

    // 5. Tuned realWordMaxTap: near-neighbor-center thumb slips (fraction=0.15) fix in strong context
    // while centered real words and clean controls remain protected.
    do {
      func slipCase(_ phrase: String, index: Int, hit: Character, intended: Character, fraction: CGFloat) -> String {
        var pts = centeredPoints(for: phrase, in: boxes)
        pts[index] = toward(hit, intended, fraction: fraction, in: boxes)
        return decode(phrase, points: pts, online: true)
      }
      expect(
        slipCase("are you back on town yet", index: 13, hit: "o", intended: "i", fraction: 0.15)
          == "are you back in town yet",
        "Near-center slip on->in failed")
      expect(
        slipCase("a cup if tea please", index: 6, hit: "i", intended: "o", fraction: 0.15)
          == "a cup of tea please",
        "Near-center slip if->of failed")
      expect(
        slipCase("we did it on out own", index: 15, hit: "t", intended: "r", fraction: 0.15)
          == "we did it on our own",
        "Near-center slip out->our failed")
      expect(
        slipCase("i has a great time", index: 4, hit: "s", intended: "d", fraction: 0.15)
          == "I had a great time",
        "Near-center slip has->had failed")
      // Centered real word 'cab' MUST stay protected.
      expect(
        decode("maybe we cab visit", points: centeredPoints(for: "maybe we cab visit", in: boxes), online: true)
          == "maybe we cab visit",
        "Centered 'cab' must remain protected")
      // Clean words with slight 0.15 drift toward neighbor MUST stay protected.
      expect(
        slipCase("a cup of tea please", index: 6, hit: "o", intended: "i", fraction: 0.15)
          == "a cup of tea please",
        "Clean 'of' with slight drift broke")
      expect(
        slipCase("check if it works", index: 6, hit: "i", intended: "o", fraction: 0.15)
          == "check if it works",
        "Clean 'if' with slight drift broke")
      expect(
        slipCase("she has a cat", index: 6, hit: "s", intended: "d", fraction: 0.15)
          == "she has a cat",
        "Clean 'has' with slight drift broke")
    }

    // 6. Ambiguous contractions (no double penalty) + literal controls.
    do {
      let contractionCases: [(String, String)] = [
        ("add the file and ill send it", "add the file and I'll send it"),
        ("i think ill stay home", "I think I'll stay home"),
        ("were going to be late", "we're going to be late"),
        ("i know were ready", "I know we're ready"),
        ("well see you tomorrow", "we'll see you tomorrow"),
        ("its going to rain", "it's going to rain"),
        ("i think its working", "I think it's working"),
        ("lets go to lunch", "let's go to lunch"),
        ("shed love to come", "she'd love to come"),
        ("shell be here soon", "she'll be here soon"),
      ]
      for (raw, want) in contractionCases {
        let out = decode(raw, points: centeredPoints(for: raw, in: boxes), online: true)
        expect(out == want, "Ambiguous contraction failed: '\(raw)' -> '\(out)' (want '\(want)')")
      }

      let literalControls: [String] = [
        "she was ill",
        "he was feeling ill today",
        "they were here",
        "you were right",
        "well done",
        "it works well",
        "its own",
        "the dog wagged its tail",
        "he lets the dog out",
        "back in the shed",
        "found a sea shell",
      ]
      for ctrl in literalControls {
        let out = decode(ctrl, points: centeredPoints(for: ctrl, in: boxes), online: true)
        expect(out == ctrl, "Ambiguous contraction false positive: '\(ctrl)' -> '\(out)'")
      }
    }

    // 7. Apostrophe tracking & history normalization.
    do {
      expect(!Conventions.commitsWord("'") && !Conventions.commitsWord("’"), "Apostrophe must not commit word")
      expect(Conventions.isApostrophe("'") && Conventions.isApostrophe("’"), "isApostrophe helper")
      expect(SpatialDecoder.capitalizeApostrophePronoun("i'm") == "I'm", "i'm cap")
      expect(SpatialDecoder.capitalizeApostrophePronoun("i’ll") == "I’ll", "i’ll cap")
      expect(SpatialDecoder.capitalizeApostrophePronoun("i've") == "I've", "i've cap")
      expect(SpatialDecoder.capitalizeApostrophePronoun("i'd") == "I'd", "i'd cap")
      expect(SpatialDecoder.capitalizeApostrophePronoun("don't") == nil, "don't untouched")
      expect(SpatialDecoder.historyTokens(from: "i don’t "[...]) == ["i", "don't"],
             "Curly apostrophe in historyTokens must normalize")
      expect(
        decode("i'm ready and i’ll be there", points: nil, online: true) == "I'm ready and I’ll be there",
        "Online apostrophe pronoun capitalization")
    }

    // 8. Manual Shift non-word corrections while protecting proper nouns and acronyms.
    do {
      let manualFixes: [(String, String)] = [
        ("say Teh word", "say The word"),
        ("wait Becuase it rained", "wait Because it rained"),
        ("think Hes ready", "think He's ready"),
        ("we Woudl go", "we Would go"),
        ("call Tomorow morning", "call Tomorrow morning"),
        ("use Autocorect here", "use Autocorrect here"),
      ]
      for (raw, want) in manualFixes {
        let out = decode(raw, points: centeredPoints(for: raw, in: boxes), autoCap: false, online: true)
        expect(out == want, "Manual-Shift fix failed: '\(raw)' -> '\(out)' (want '\(want)')")
      }

      let protectedNames: [String] = [
        "I met Robin today",
        "call Julia tomorrow",
        "ask Elena about it",
        "meet Maren later",
        "ask Soren today",
        "use Velo now",
        "ask Tadeusz tomorrow",
        "send API key",
        "check VPN and SQL",
        "use ZFS and JMAP",
        "check IM now",
      ]
      for safe in protectedNames {
        let out = decode(safe, points: centeredPoints(for: safe, in: boxes), autoCap: false, online: true)
        expect(out == safe, "Protected proper noun/acronym broke: '\(safe)' -> '\(out)'")
      }
    }

    // 9. Real-word extra-space merges + valid 2-word controls.
    do {
      let merges: [(String, String)] = [
        ("do it with out me", "do it without me"),
        ("see you to day", "see you today"),
        ("i got every thing ready", "I got everything ready"),
        ("we left early be cause it rained", "we left early because it rained"),
        ("she walked in to the room", "she walked into the room"),
        ("i can not believe it", "I cannot believe it"),
      ]
      for (raw, want) in merges {
        let out = decode(raw, points: centeredPoints(for: raw, in: boxes), online: true)
        expect(out == want, "Real-word extra-space merge failed: '\(raw)' -> '\(out)' (want '\(want)')")
      }

      let mergeControls: [String] = [
        "from day to day",
        "it may be late",
        "she works every day",
        "wait for some time",
        "not in any way",
        "log in to the app",
      ]
      for ctrl in mergeControls {
        let out = decode(ctrl, points: centeredPoints(for: ctrl, in: boxes), online: true)
        expect(out == ctrl, "Real-word merge false positive: '\(ctrl)' -> '\(out)'")
      }
    }

    // 10. 50 ms deadline enforcement inside live shortlist, choose, and evaluateMerge.
    do {
      words.withPracticeLexicon { table, names in
        let expired = SpatialDecoder(
          table: table, context: context, names: names, config: .jointMerge,
          deadline: ProcessInfo.processInfo.systemUptime - 0.001)
        let taps = expired.tapCosts(for: "teh", points: centeredPoints(for: "teh", in: boxes), grid: grid)
        let opts = expired.shortlist("teh", taps: taps, left: ["in"])
        expect(opts.count == 1 && opts[0].isLiteral, "Expired shortlist must return literal-only")

        let fresh = SpatialDecoder(
          table: table, context: context, names: names, config: .jointMerge, deadline: .infinity)
        let freshOpts = fresh.shortlist("teh", taps: taps, left: ["in"])
        let (chosen, _) = expired.choose(lower: "teh", options: freshOpts, after: ["in"], next: [])
        expect(chosen.isLiteral, "Expired choose must return literal")

        let pending = SpatialDecoder.PendingWord(
          rawWord: "tomor", emittedWord: "tomor", lower: "tomor", automaticInitial: false,
          rawPoints: centeredPoints(for: "tomor", in: boxes), spacePoint: center(" ", in: boxes),
          historyBefore: ["call", "me"], options: freshOpts, didAutoCorrect: false)
        let mergeRes = expired.evaluateMerge(
          pending: pending, nextWord: "row", nextOptions: [],
          chosenFirst: freshOpts[0], pairScore: -10, grid: grid)
        expect(mergeRes.merged == nil && !mergeRes.suppressFirst, "Expired evaluateMerge must return nil")
      }
    }

    // 11. Build 58 safety & calibration invariants: box-scaled offsets, no 1-letter non-a/i splits,
    // OOV tech-name preservation, and trailing-cap / manual-Shift rare-word guards.
    do {
      // Calibration scales by visible key face dimensions (box.width/height), not row/column pitch.
      let kg = KeyGrid(layout: .innerLandscape, displayWidth: 951, available: 801, toolbar: true)
      let faces = kg.spatialFaces()
      var prof = SpatialProfile()
      for _ in 0..<80 { prof.observe(key: "e", normalizedX: 0.20, normalizedY: 0.20) }
      let baseG = SpatialDecoder.Grid(faces)!
      let calG = SpatialDecoder.Grid(faces, profile: prof)!
      let off = prof.offset(for: "e")
      let eIdx = Int(UInt8(ascii: "e") - 97)
      let eFace = faces["e"]!
      expect(
        abs((calG.midY[eIdx] - baseG.midY[eIdx]) - off.dy * Double(eFace.height)) < 0.001,
        "innerLandscape calibration Y must scale by face height (\(eFace.height)), not rowPitch (\(kg.rowPitch))")

      // OOV tech names must not be chopped by space-graze deletion.
      for tech in ["proxmox and truenas", "use tailscale daily", "host kanidm here"] {
        let out = decode(tech, points: centeredPoints(for: tech, in: boxes), online: true)
        expect(out == tech, "OOV tech name must stay intact: '\(tech)' -> '\(out)'")
      }

      // Trailing-cap typo rescues crazy while preserving short mixed-case & all-caps tokens.
      expect(
        decode("prices went craY", points: centeredPoints(for: "prices went craY", in: boxes), online: true)
          == "prices went crazy",
        "Trailing-cap craY -> crazy failed")
      for keepCase in ["IM iM", "check API and ZFS", "ask Maren and Soren"] {
        let out = decode(keepCase, points: centeredPoints(for: keepCase, in: boxes), autoCap: false, online: true)
        expect(out == keepCase, "Protected mixed/proper token broke: '\(keepCase)' -> '\(out)'")
      }

      // Ambiguous rare-word disambiguation: "ont" -> "not" vs "on" depends on context.
      expect(
        decode("it is ont going to work", points: centeredPoints(for: "it is ont going to work", in: boxes), online: true)
          == "it is not going to work",
        "ont -> not in negation context regressed")
      expect(
        decode("then start ont he", points: centeredPoints(for: "then start ont he", in: boxes), online: true)
          == "then start on the",
        "ont he -> on the failed")
    }

    if failures > 0 { exit(1) }
    print("AutocorrectAuditTests passed (all 11 sections)")
  }
}
