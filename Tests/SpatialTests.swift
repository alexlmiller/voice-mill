import CoreGraphics
import Foundation

@main enum SpatialTests {
  static var failures = 0
  static func expect(_ cond: Bool, _ msg: String, file: StaticString = #file, line: UInt = #line) {
    if !cond {
      fputs("FAIL (\(line)): \(msg)\n", stderr)
      failures += 1
    }
  }
  static func defaultBoxes() -> [Character: CGRect] {
    var boxes = [Character: CGRect]()
    for g in LetterKeyLayout().defaultGeometry {
      boxes[g.character] = g.frame
    }
    if let b = boxes["b"], let v = boxes["v"], let n = boxes["n"] {
      let rowH = (boxes["a"]!.midY - boxes["q"]!.midY)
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
    let words = try Words(directory: URL(fileURLWithPath: "Keyboard/English"))
    let lmData = try Data(
      contentsOf: URL(fileURLWithPath: "Keyboard/English/context_model.bin"),
      options: .alwaysMapped)
    let context = EnglishContext(data: lmData)!
    let boxes = defaultBoxes()
    let grid = SpatialDecoder.Grid(boxes)!

    // 1. SpatialProfile shrinkage, clamping, decay, layout isolation, and zero-text JSON.
    var profile = SpatialProfile()
    profile.observe(key: "a", normalizedX: 0.25, normalizedY: 0.10)
    profile.observe(key: "a", normalizedX: 0.25, normalizedY: 0.10)
    expect(profile.offset(for: "a") == (0, 0), "Below min observations must shrink to zero")
    for _ in 0..<80 {
      profile.observe(key: "a", normalizedX: 0.45, normalizedY: -0.45)
    }
    let off = profile.offset(for: "a")
    expect(off.dx > 0.25 && off.dx <= 0.35, "Expected clamped positive dx, got \(off.dx)")
    expect(off.dy < -0.25 && off.dy >= -0.35, "Expected clamped negative dy, got \(off.dy)")
    // Outliers > 0.65 key-widths are rejected.
    let beforeOutlier = profile.regions["asdfg"]!.n
    profile.observe(key: "s", normalizedX: 0.85, normalizedY: 0.0)
    expect(profile.regions["asdfg"]!.n == beforeOutlier, "Outliers must be ignored")
    // Cap decay keeps weights bounded.
    for _ in 0..<500 { profile.observe(key: "d", normalizedX: 0.10, normalizedY: 0.0) }
    expect(profile.regions["asdfg"]!.n <= 400, "Profile count must stay capped")
    // Layout isolation & zero-text serialization.
    var profiles = SpatialProfiles()
    profiles.merge(["asdfg": TapOffset(n: 40, dx: 800, dy: 0)], for: .outerPortrait)
    expect(profiles.profile(for: .outerPortrait)?.offset(for: "a").dx ?? 0 > 0.05, "outerPortrait dx")
    expect(profiles.profile(for: .innerLandscape) == nil, "Layouts must stay isolated")
    let json = String(decoding: try JSONEncoder().encode(profiles), as: UTF8.self)
    expect(!json.contains("hello") && !json.contains("word") && json.contains("outerPortrait"), "zero-text json")

    // 2. TapOrder preserves exact landing CGPoint per touch under overlapping rollover.
    var order = TapOrder<Int>()
    let p1 = CGPoint(x: 11, y: 22)
    let p2 = CGPoint(x: 88, y: 99)
    order.land(1, letter: "t", at: p1)
    let settled = order.settleWithPoints(except: [])
    expect(settled.count == 1 && settled[0].1 == "t" && settled[0].2 == p1, "settled point mismatch")
    order.land(2, letter: "h", at: p2)
    let finished = order.finishWithPoint(2)
    expect(finished?.letter == "h" && finished?.point == p2, "finished point mismatch")

    // 3. SpatialDecoder core accuracy & safety gates.
    func decode(
      _ raw: String, points: [CGPoint?]? = nil, profile: SpatialProfile? = nil, online: Bool = true
    ) -> String {
      words.withPracticeLexicon { table, names in
        let g = SpatialDecoder.Grid(boxes, profile: profile)!
        let dec = SpatialDecoder(
          table: table, context: context, names: names, config: .jointMerge,
          deadline: ProcessInfo.processInfo.systemUptime + 2)
        return online
          ? dec.decodeOnline(raw, points: points, grid: g)
          : dec.decodePhrase(raw, points: points, grid: g)
      }
    }

    // Real-word boundary vs centered distinction: "cab" centered stays "cab";
    // "cab" with b tapped toward n in "maybe we cab visit" becomes "can".
    let cabPhrase = "maybe we cab visit"
    let cabCentered = centeredPoints(for: cabPhrase, in: boxes)
    expect(
      decode(cabPhrase, points: cabCentered) == "maybe we cab visit",
      "Centered real word 'cab' must not be rewritten, got: \(decode(cabPhrase, points: cabCentered))")
    var cabBoundary = cabCentered
    cabBoundary[11] = toward("b", "n", fraction: 0.48, in: boxes)
    expect(
      decode(cabPhrase, points: cabBoundary) == "maybe we can visit",
      "Boundary-shifted 'cab' in context should become 'can', got: \(decode(cabPhrase, points: cabBoundary))")

    // Contractions (unambiguous + contextual ambiguous), single-letter I, curated misspellings.
    let c1 = decode("i dont think hes ready", points: centeredPoints(for: "i dont think hes ready", in: boxes))
    expect(c1 == "I don't think he's ready", "contractions 1: \(c1)")
    let c2 = decode("it couldve been better", points: centeredPoints(for: "it couldve been better", in: boxes))
    expect(c2 == "it could've been better", "contractions 2: \(c2)")
    for (raw, expected) in [
      ("im ready", "I'm ready"), ("Im here.\nIm back!", "I'm here.\nI'm back!"),
      ("when Im ready", "when I'm ready"), ("say Theyre here", "say They're here"),
      ("IM iM image important", "IM iM image important"),
      ("im@example.com /im im_user", "im@example.com /im im_user"),
    ] {
      for online in [true, false] {
        let out = decode(raw, online: online)
        expect(out == expected, "Contraction (online=\(online)): \(raw) -> \(out)")
      }
    }
    let edgeIM: [CGPoint?] = [
      toward("i", "o", fraction: 0.48, in: boxes), toward("m", "n", fraction: 0.48, in: boxes),
    ]
    let edgePhrase = "but im"
    let edgePoints = centeredPoints(for: "but ", in: boxes) + edgeIM
    expect(decode(edgePhrase, points: edgePoints) == "but I'm", "Near-edge taps lost im on commit")
    var personalized = words
    for saved in [[], ["im"], ["Im"], ["IM"], ["Contact Im"]] {
      personalized.personalize(["im"], dictionary: saved)
      personalized.withPracticeLexicon { table, names in
        let dec = SpatialDecoder(
          table: table, context: context, names: names, config: .jointMerge, deadline: .infinity)
        for raw in ["im", "Im", "IM"] {
          let expected = raw == "IM" ? raw : "I'm"
          expect(dec.decodeOnline(raw, points: edgeIM, grid: grid, autoCap: false) == expected,
            "Saved name \(saved) interfered with \(raw)")
        }
      }
    }
    let c3 = decode("this is definately right", points: centeredPoints(for: "this is definately right", in: boxes))
    expect(c3 == "this is definitely right", "curated usual: \(c3)")
    let c4 = decode("add the file and ill send it", points: centeredPoints(for: "add the file and ill send it", in: boxes))
    expect(c4 == "add the file and I'll send it", "ambiguous ill->I'll: \(c4)")
    let c5 = decode("he was feeling ill today", points: centeredPoints(for: "he was feeling ill today", in: boxes))
    expect(c5 == "he was feeling ill today", "ambiguous ill control: \(c5)")
    let c6 = decode("lets go to lunch", points: centeredPoints(for: "lets go to lunch", in: boxes))
    expect(c6 == "let's go to lunch", "ambiguous lets->let's: \(c6)")
    let c7 = decode("he lets the dog out", points: centeredPoints(for: "he lets the dog out", in: boxes))
    expect(c7 == "he lets the dog out", "ambiguous lets control: \(c7)")
    let c8 = decode("its going to rain", points: centeredPoints(for: "its going to rain", in: boxes))
    expect(c8 == "it's going to rain", "ambiguous its->it's: \(c8)")
    let c9 = decode("the dog wagged its tail", points: centeredPoints(for: "the dog wagged its tail", in: boxes))
    expect(c9 == "the dog wagged its tail", "ambiguous its control: \(c9)")

    // Duo Practice regressions: 2-letter 2-slip (kd->of), 4-letter OOV in context (aoup->soup),
    // and space-for-bottom-row-letter merge (si day -> Sunday, mor ing -> morning).
    let p9 = "a can of aoup and the rest kd what"
    var p9Pts = centeredPoints(for: p9, in: boxes)
    p9Pts[9] = toward("a", "s", fraction: 0.10, in: boxes)
    p9Pts[27] = toward("k", "o", fraction: 0.25, in: boxes)
    p9Pts[28] = toward("d", "f", fraction: 0.25, in: boxes)
    let p9Out = decode(p9, points: p9Pts, online: true)
    expect(p9Out == "a can of soup and the rest of what", "Duo aoup/kd regression: '\(p9Out)'")

    let siPhrase = "the store closws early on si day"
    var siPts = centeredPoints(for: siPhrase, in: boxes)
    siPts[28] = CGPoint(x: boxes["n"]!.midX, y: boxes[" "]!.minY + boxes[" "]!.height * 0.15)
    let siOut = words.withPracticeLexicon { table, names in
      let dec = SpatialDecoder(
        table: table, context: context, names: names, config: .jointMerge,
        deadline: ProcessInfo.processInfo.systemUptime + 2)
      return dec.decodeOnline(siPhrase, points: siPts, grid: grid, capitalizeDays: true)
    }
    expect(siOut == "the store closes early on Sunday", "Duo si day -> Sunday regression: '\(siOut)'")

    // Short acronyms and texting shorthand protected.
    for safe in ["send me tbd today", "we can gtg now", "call api here", "are u ready"] {
      let out = decode(safe, points: centeredPoints(for: safe, in: boxes))
      expect(out == safe, "Acronym/shorthand broke: '\(safe)' -> '\(out)'")
    }

    // Tiered lexicon: rare typo-words ("ans", "ont", "tye", "ane") and bottom-bucket lexicon
    // noise ("tuis", "soms", "ghat", "wae") fix in context while real/rare words stay protected.
    let ansPhrase = "use one side for the sauce ans save the rest"
    let ansCentered = centeredPoints(for: ansPhrase, in: boxes)
    let ansOut = decode(ansPhrase, points: ansCentered, online: true)
    expect(ansOut == "use one side for the sauce and save the rest", "Elle ans->and centered failed: '\(ansOut)'")
    var ansLeftBiased = ansCentered
    let sBox = boxes["s"]!
    ansLeftBiased[29] = CGPoint(x: sBox.midX - 0.07 * sBox.width, y: sBox.midY)
    let ansLeftOut = decode(ansPhrase, points: ansLeftBiased, online: true)
    expect(ansLeftOut == "use one side for the sauce and save the rest", "Elle ans->and (-7% dx) failed: '\(ansLeftOut)'")

    for (raw, want) in [
      ("did you see tuis note", "did you see this note"),
      ("bring soms water with you", "bring some water with you"),
      ("i know ghat you mean", "I know that you mean"),
      ("it wae a good day", "it was a good day"),
      ("she knows tye right way", "she knows the right way"),
      ("milk ane cookies for snack", "milk and cookies for snack"),
      ("it is ont going to work", "it is not going to work"),
    ] {
      let out = decode(raw, points: centeredPoints(for: raw, in: boxes), online: true)
      expect(out == want, "Tiered lexicon fix failed: '\(raw)' -> '\(out)' (want '\(want)')")
    }

    for protected in [
      "my cab arrived on time",
      "an ant crawled across the desk",
      "ifs, ans, or buts",
      "what is the ans",
      "revenue yoy grew fast",
      "a wad of cash",
      "eat quinoa for lunch",
      "see the fjord today",
      "request reimbursement soon",
    ] {
      let out = decode(protected, points: centeredPoints(for: protected, in: boxes), online: true)
      expect(out == protected, "Protected word broke: '\(protected)' -> '\(out)'")
    }

    // Live suggestion bar spatial preview matches Space autocorrect without hijacking prefixes.
    func barPick(_ word: String, before: String, points: [CGPoint?]? = nil) -> String? {
      words.withPracticeLexicon { table, names in
        var cfg = SpatialDecoder.Config.jointMerge
        cfg.lookahead = false
        cfg.merge = false
        let dec = SpatialDecoder(
          table: table, context: context, names: names, config: cfg,
          deadline: ProcessInfo.processInfo.systemUptime + 1)
        let pts = points ?? centeredPoints(for: word, in: boxes)
        return dec.barSuggestion(
          word, points: pts, before: before[...], grid: grid,
          automaticInitial: false, capitalizeDays: true)
      }
    }
    var thjbfsPts = centeredPoints(for: "thjbfs", in: boxes)
    thjbfsPts[2] = toward("j", "i", fraction: 0.40, in: boxes)
    thjbfsPts[3] = toward("b", "n", fraction: 0.40, in: boxes)
    thjbfsPts[4] = toward("f", "g", fraction: 0.40, in: boxes)
    expect(barPick("thjbfs", before: "these ", points: thjbfsPts) == "things", "barSuggestion thjbfs->things")
    expect(barPick("alrwdy", before: "I ") == "already", "barSuggestion alrwdy->already")
    expect(barPick("dont", before: "I ") == "don't", "barSuggestion dont->don't")
    expect(barPick("im", before: "but ", points: edgeIM) == "I'm", "Near-edge im preview")
    expect(barPick("Im", before: "when ") == "I'm", "Shifted Im preview")
    expect(barPick("IM", before: "send an ") == nil, "Keep all-caps IM")
    expect(barPick("ill", before: "i think ") == "I'll", "barSuggestion ill->I'll in context")
    expect(barPick("ill", before: "he was feeling ") == nil, "barSuggestion ill literal control")
    expect(barPick("ab", before: "your note ") == nil, "barSuggestion must not hijack prefix 'ab'")

    // 1-word lookahead on sentence-initial real-word boundary slip ("wad wondering").
    let wadPhrase = "wad wondering if you saw it"
    var wadPts = centeredPoints(for: wadPhrase, in: boxes)
    wadPts[2] = toward("d", "s", fraction: 0.48, in: boxes)
    let wadOut = decode(wadPhrase, points: wadPts, online: true)
    expect(wadOut == "was wondering if you saw it", "Lookahead failed: '\(wadOut)'")

    // Extra-space merge ("tomor row" -> "tomorrow", "to gether" -> "together").
    let mergePhrase = "call me tomor row morning"
    let mergeOut = decode(mergePhrase, points: centeredPoints(for: mergePhrase, in: boxes), online: true)
    expect(mergeOut == "call me tomorrow morning", "Extra-space merge failed: '\(mergeOut)'")
    let merge2 = decode("let us work to gether", points: centeredPoints(for: "let us work to gether", in: boxes), online: true)
    expect(merge2 == "let us work together", "Extra-space merge 2 failed: '\(merge2)'")
    for (raw, want) in [
      ("do it with out me", "do it without me"),
      ("see you to day", "see you today"),
      ("i got every thing ready", "I got everything ready"),
      ("we left early be cause it rained", "we left early because it rained"),
      ("she walked in to the room", "she walked into the room"),
      ("i can not believe it", "I cannot believe it"),
    ] {
      let out = decode(raw, points: centeredPoints(for: raw, in: boxes), online: true)
      expect(out == want, "Real-word extra-space merge failed: '\(raw)' -> '\(out)'")
    }
    for keep in ["from day to day", "it may be late", "she works every day", "log in to the app"] {
      let out = decode(keep, points: centeredPoints(for: keep, in: boxes), online: true)
      expect(out == keep, "Real-word merge false positive: '\(keep)' -> '\(out)'")
    }
    // Ambiguous contractions without double penalty + literal controls.
    for (raw, want) in [
      ("were going to be late", "we're going to be late"),
      ("well see you tomorrow", "we'll see you tomorrow"),
      ("shed love to come", "she'd love to come"),
      ("shell be here soon", "she'll be here soon"),
    ] {
      let out = decode(raw, points: centeredPoints(for: raw, in: boxes), online: true)
      expect(out == want, "Ambiguous contraction failed: '\(raw)' -> '\(out)'")
    }
    for ctrl in ["she was ill", "they were here", "well done", "its own"] {
      let out = decode(ctrl, points: centeredPoints(for: ctrl, in: boxes), online: true)
      expect(out == ctrl, "Ambiguous contraction control broke: '\(ctrl)' -> '\(out)'")
    }
    // Known-word edit-distance-1 structural edits + manual Shift non-word fixes.
    for (raw, want) in [
      ("i came form work today", "I came from work today"),
      ("please open he door", "please open the door"),
      ("it is to late now", "it is too late now"),
      ("let me now when you arrive", "let me know when you arrive"),
      ("i'm ready and i’ll be there", "I'm ready and I’ll be there"),
    ] {
      let out = decode(raw, points: centeredPoints(for: raw, in: boxes), online: true)
      expect(out == want, "Structural/apostrophe fix failed: '\(raw)' -> '\(out)'")
    }
    // Expired 50 ms deadline degrades gracefully inside live methods.
    words.withPracticeLexicon { table, names in
      let expired = SpatialDecoder(
        table: table, context: context, names: names, config: .jointMerge,
        deadline: ProcessInfo.processInfo.systemUptime - 0.001)
      let taps = expired.tapCosts(for: "teh", points: centeredPoints(for: "teh", in: boxes), grid: grid)
      let opts = expired.shortlist("teh", taps: taps, left: ["in"])
      expect(opts.count == 1 && opts[0].isLiteral, "Expired shortlist must return literal only")
    }

    // Space-graze split ("the greenbshirt", "i hatebbaking pies", "rapidlybrunning short").
    for (raw, want) in [
      ("the greenbshirt", "the green shirt"),
      ("i hatebbaking pies", "I hate baking pies"),
      ("rapidlybrunning short", "rapidly running short"),
    ] {
      let outNoPts = decode(raw, points: nil, online: true)
      expect(outNoPts == want, "Space-graze split (no points) failed: '\(raw)' -> '\(outNoPts)'")
      let outPts = decode(raw, points: centeredPoints(for: raw, in: boxes), online: true)
      expect(outPts == want, "Space-graze split (with points) failed: '\(raw)' -> '\(outPts)'")
    }

    // Build 58 decoder fixes:
    // (1) Spatial calibration scales learned offsets by each key's box.width/box.height, not pitch.
    do {
      var gapped = boxes
      for (ch, f) in boxes {
        gapped[ch] = CGRect(x: f.minX + 4, y: f.minY + 6, width: f.width - 8, height: f.height - 12)
      }
      var cal = SpatialProfile()
      for _ in 0..<80 { cal.observe(key: "t", normalizedX: 0.25, normalizedY: 0.25) }
      let baseG = SpatialDecoder.Grid(gapped)!
      let calG = SpatialDecoder.Grid(gapped, profile: cal)!
      let off = cal.offset(for: "t")
      let tIdx = Int(UInt8(ascii: "t") - 97)
      let tBox = gapped["t"]!
      expect(
        abs((calG.midX[tIdx] - baseG.midX[tIdx]) - off.dx * Double(tBox.width)) < 0.001,
        "Calibration X must scale by box.width, not pitch")
      expect(
        abs((calG.midY[tIdx] - baseG.midY[tIdx]) - off.dy * Double(tBox.height)) < 0.001,
        "Calibration Y must scale by box.height, not row pitch")
    }

    // (2) Words.usual .contraction kind is preserved even when calibrated substitution cost < 0.
    do {
      var leftBiased = SpatialProfile()
      for _ in 0..<80 { leftBiased.observe(key: "d", normalizedX: -0.25, normalizedY: 0.0) }
      var pts = centeredPoints(for: "od", in: boxes)
      pts[1] = toward("d", "f", fraction: 0.45, in: boxes)
      let out = decode("od", points: pts, profile: leftBiased, online: true)
      expect(out == "of", "Calibrated od -> of must preserve .contraction kind, got: '\(out)'")
    }

    // (3) Touch-aware contractions (len 3-10) + ban non-a/i 1-letter split tokens.
    do {
      var dkntPts = centeredPoints(for: "i dknt know", in: boxes)
      dkntPts[3] = toward("k", "o", fraction: 0.45, in: boxes)
      let dkntOut = decode("i dknt know", points: dkntPts, online: true)
      expect(dkntOut == "I don't know", "dknt -> don't failed: '\(dkntOut)'")

      var tbataPts = centeredPoints(for: "maybe tbata right", in: boxes)
      tbataPts[7] = toward("b", "h", fraction: 0.48, in: boxes)
      tbataPts[10] = toward("a", "s", fraction: 0.48, in: boxes)
      let tbataOut = decode("maybe tbata right", points: tbataPts, online: true)
      expect(tbataOut == "maybe that's right", "tbata -> that's failed: '\(tbataOut)'")

      let whesOut = decode("when whes out", points: centeredPoints(for: "when whes out", in: boxes), online: true)
      expect(whesOut == "when she's out", "whes -> she's failed: '\(whesOut)'")
    }

    // (4) Tier/lead/context gates: kn->on, dk->do, worm->work, anyold->any old, thr->the.
    do {
      var downBiased = SpatialProfile()
      for ch in "yuiop" { for _ in 0..<80 { downBiased.observe(key: ch, normalizedX: 0.0, normalizedY: 0.25) } }
      for ch in "hjkl" { for _ in 0..<80 { downBiased.observe(key: ch, normalizedX: 0.0, normalizedY: 0.25) } }

      var knPts = centeredPoints(for: "the tv kn", in: boxes)
      knPts[7] = toward("k", "o", fraction: 0.48, in: boxes)
      let knOut = decode("the tv kn", points: knPts, profile: downBiased, online: true)
      expect(knOut == "the tv on", "kn -> on failed: '\(knOut)'")

      var dkPts = centeredPoints(for: "lets dk", in: boxes)
      dkPts[6] = toward("k", "o", fraction: 0.48, in: boxes)
      let dkOut = decode("lets dk", points: dkPts, profile: downBiased, online: true)
      expect(dkOut == "let's do" || dkOut == "lets do", "dk -> do failed: '\(dkOut)'")

      var wormPts = centeredPoints(for: "for getting worm", in: boxes)
      wormPts[15] = toward("m", "k", fraction: 0.48, in: boxes)
      let wormOut = decode("for getting worm", points: wormPts, online: true)
      expect(wormOut == "for getting work", "worm -> work failed: '\(wormOut)'")

      let anyoldOut = decode("runs in anyold", points: centeredPoints(for: "runs in anyold", in: boxes), online: true)
      expect(anyoldOut == "runs in any old", "anyold -> any old failed: '\(anyoldOut)'")

      let thrOut = decode("thr tv works", points: centeredPoints(for: "thr tv works", in: boxes), online: true)
      expect(thrOut == "the tv works", "thr -> the failed: '\(thrOut)'")

      let wantYoOut = decode("i want yo go", points: centeredPoints(for: "i want yo go", in: boxes), online: true)
      expect(wantYoOut == "I want to go", "want yo -> to failed: '\(wantYoOut)'")
      let heyYoOut = decode("hey yo", points: centeredPoints(for: "hey yo", in: boxes), online: true)
      expect(heyYoOut == "hey yo", "Intentional 'hey yo' broke: '\(heyYoOut)'")
    }

    // (5) Space-graze split penalty keeps OOV tech/brand names intact.
    do {
      for tech in ["proxmox and truenas", "use tailscale daily", "install Tailscale now", "configure kanidm today"] {
        var pts = centeredPoints(for: tech, in: boxes)
        // Shift bottom-row 'n' slightly downward toward spacebar (inside key face, not on spacebar).
        for (idx, ch) in tech.enumerated() where ch == "n" {
          if let b = boxes["n"] {
            pts[idx] = CGPoint(x: b.midX, y: b.midY + 0.30 * b.height)
          }
        }
        let out = decode(tech, points: pts, online: true)
        expect(out == tech, "OOV tech name split false positive: '\(tech)' -> '\(out)'")
      }
    }

    // (6) Multi-edit & short-token fixes: strucutee, gourr, thga, ont+he, mec, rh.
    do {
      var strPts = centeredPoints(for: "of sidebar strucutee", in: boxes)
      strPts[18] = toward("e", "r", fraction: 0.35, in: boxes)
      let strOut = decode("of sidebar strucutee", points: strPts, online: true)
      expect(strOut == "of sidebar structure", "strucutee -> structure failed: '\(strOut)'")

      var gourrPts = centeredPoints(for: "over this gourr", in: boxes)
      gourrPts[10] = toward("g", "h", fraction: 0.48, in: boxes)
      let gourrOut = decode("over this gourr", points: gourrPts, online: true)
      expect(
        gourrOut == "over this hour" || gourrOut == "over this your",
        "gourr -> hour/your failed: '\(gourrOut)'")

      var thgaPts = centeredPoints(for: "capture from thga", in: boxes)
      thgaPts[15] = toward("g", "t", fraction: 0.42, in: boxes)
      let thgaOut = decode("capture from thga", points: thgaPts, online: true)
      expect(thgaOut == "capture from that", "thga -> that failed: '\(thgaOut)'")

      let ontHeOut = decode(
        "then start ont he", points: centeredPoints(for: "then start ont he", in: boxes), online: true)
      expect(ontHeOut == "then start on the", "ont he -> on the failed: '\(ontHeOut)'")

      let mecOut = decode("worked for mec", points: centeredPoints(for: "worked for mec", in: boxes), online: true)
      expect(mecOut == "worked for me", "mec -> me failed: '\(mecOut)'")

      var rhPts = centeredPoints(for: "pulling against rh", in: boxes)
      rhPts[16] = toward("r", "t", fraction: 0.35, in: boxes)
      let rhOut = decode("pulling against rh", points: rhPts, online: true)
      expect(rhOut == "pulling against the", "rh -> the failed: '\(rhOut)'")
    }

    // (7) Manual-Shift rare-word rescue (Nog -> Not) & trailing-cap typo (craY -> crazy).
    do {
      var upShift = SpatialProfile()
      for ch in "qwert" { for _ in 0..<80 { upShift.observe(key: ch, normalizedX: 0.0, normalizedY: 0.25) } }
      var nogPts = centeredPoints(for: "say Nog now", in: boxes)
      nogPts[6] = toward("g", "t", fraction: 0.48, in: boxes)
      let nogOut = words.withPracticeLexicon { table, names in
        let g = SpatialDecoder.Grid(boxes, profile: upShift)!
        let dec = SpatialDecoder(
          table: table, context: context, names: names, config: .jointMerge, deadline: .infinity)
        return dec.decodeOnline("say Nog now", points: nogPts, grid: g, autoCap: false)
      }
      expect(nogOut == "say Not now", "Calibrated manual-Shift Nog -> Not failed: '\(nogOut)'")
      // Centered manual-Shift Nog stays protected.
      let nogCentered = words.withPracticeLexicon { table, names in
        let dec = SpatialDecoder(
          table: table, context: context, names: names, config: .jointMerge, deadline: .infinity)
        return dec.decodeOnline(
          "say Nog now", points: centeredPoints(for: "say Nog now", in: boxes), grid: grid, autoCap: false)
      }
      expect(nogCentered == "say Nog now", "Centered manual-Shift Nog must stay protected: '\(nogCentered)'")

      let crayOut = decode("prices went craY", points: centeredPoints(for: "prices went craY", in: boxes), online: true)
      expect(crayOut == "prices went crazy", "craY -> crazy failed: '\(crayOut)'")
    }

    // Personal spatial profile shifts systematic offset back onto intended keys.
    var rightBiased = SpatialProfile()
    for ch in "abcdefghijklmnopqrstuvwxyz" {
      for _ in 0..<80 { rightBiased.observe(key: ch, normalizedX: 0.30, normalizedY: 0.0) }
    }
    let personalPhrase = "in yhe house"
    var personalPts = centeredPoints(for: personalPhrase, in: boxes)
    personalPts[3] = toward("t", "y", fraction: 0.56, in: boxes)
    let personalOut = decode(personalPhrase, points: personalPts, profile: rightBiased, online: true)
    expect(personalOut == "in the house", "Personalized decode failed: '\(personalOut)'")

    // Practice activeLive verification: SpatialDecoder.shadowReadings matches PracticeScore without controlMismatch.
    var round = PracticeRound(.type, 0, runID: UUID())
    round.checking = true
    let trace = PracticeTrace(round)
    trace.signals.autocorrectEnabled = true
    trace.signals.reviewNextEnabled = true
    trace.observeLayout(.outerPortrait, patterns: nil, wideKeyGaps: false, hand: 0)
    let rawPractice = "Robin is on her way hime."
    for (idx, ch) in rawPractice.enumerated() {
      let lowerCh = ch.lowercased().first!
      if let box = boxes[lowerCh] {
        trace.land(lowerCh, at: CGPoint(x: box.midX, y: box.midY), grid: boxes)
      }
      trace.key(String(ch), time: Double(idx) * 0.1)
    }
    let reply = trace.finish(
      neighbor: Words.neighbor, checking: true, includeEdited: true, activeLive: true,
      correct: { words.practiceReplay($0) },
      shadow: { taps, ctrl in
        SpatialDecoder.shadowReadings(taps, control: ctrl, words: words, profile: nil)
      })
    expect(reply.signals.decoderComparison != nil, "Expected decoderComparison, skipped=\(String(describing: reply.signals.decoderSkipped))")
    expect(reply.activeDigest != nil, "Expected activeDigest when activeLive=true")
    let score = PracticeScore(
      round, response: "Robin is on her way home.", elapsed: 2000, build: "45", reply: reply)
    expect(score.signals?.decoderComparison != nil, "activeLive PracticeScore must verify cleanly, skipped=\(String(describing: score.signals?.decoderSkipped))")
    expect(score.signals?.decoderControlMismatch != true, "activeLive must not flag controlMismatch")

    // Silence unused variable warning
    _ = grid
    if failures > 0 { exit(1) }
    print("SpatialTests passed")
  }
}
