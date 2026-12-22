import Foundation

@main enum PracticeTests {
  static func main() throws {
    KeyGridTests.run()
    let measured = PracticeDeck.cue(700, mode: .speak)!
    precondition(measured.prompt == "Can you meet me in twenty minutes?")
    precondition(measured.target == "Can you meet me in 20 minutes?")
    precondition(PracticeDeck.cue(700, mode: .type)?.target == measured.prompt)
    precondition(PracticeRound(.speak, 7).target == "Can you call me in 15 minutes?")
    precondition(PracticeRound(.type, 7).target == "Can you call me in fifteen minutes?")
    let fresh = Preferences()
    precondition(fresh.rules.map(\.intended) == ["Voice Mill"])
    precondition(fresh.reporting != true)
    precondition(TypingLayout.allCases.allSatisfy { fresh.patterns(for: $0) == nil })
    func adjacent(_ a: UInt8, _ b: UInt8) -> Bool { [a, b] == Array("as".utf8) }
    let now = Date()
    let round = PracticeRound(.type, 0, now: now)
    precondition(round.accepts(round.marker, now: now))
    precondition(!round.accepts(nil))
    precondition(!round.accepts(PracticeRound(.type, 0).marker))
    precondition(!round.accepts(round.marker, now: now.addingTimeInterval(305)))
    precondition(!PracticeRound(.type, 100).accepts(round.marker))
    let missing = PracticeDiff("but the", "butthe", mode: .type)
    precondition(missing.missed == 1 && missing.errors == 1 && missing.pairs[" -"] == 1)
    let extra = PracticeDiff("abc", "abxc", mode: .type)
    precondition(extra.errors == 1 && extra.extra == 1)
    precondition(PracticeDiff("abc", "ABc", mode: .type).errors == 0)
    precondition(PracticeDiff("a", "👩🏽‍🔬", mode: .type).pairs.isEmpty)
    precondition(PracticeDiff("Robin is here.", "robin IS here", mode: .speak).errors == 0)
    precondition(PracticeDiff("Robin is here.", "Julian is here", mode: .speak).errors == 1)
    precondition(PracticeDiff(round.prompt, "private phrase", mode: .type).pairs.isEmpty)
    let untrusted = PracticeTrace(round)
    for c in round.prompt.replacingOccurrences(of: "way", with: "wpy") {
      untrusted.key(String(c), time: 0)
    }
    precondition(untrusted.finish(neighbor: adjacent).signals.raw?.pairs.isEmpty == true)
    let cleanup = PracticeRound(.speak, 2)
    let cleaned = Cleanup.apply(cleanup.prompt, rules: [])
    precondition(cleaned == cleanup.target, cleaned)
    precondition(
      PracticeScore(cleanup, response: cleaned, elapsed: 100, build: "10", reply: nil).exact)
    let cleanedTrace = PracticeTrace(cleanup)
    cleanedTrace.spoken(cleaned, start: 212, draft: nil, finish: 107)
    precondition(
      cleanedTrace.signals.firstWordMatched == true && cleanedTrace.signals.paragraphMatched == true
        && cleanedTrace.signals.fillersRemoved == true)
    cleanedTrace.spoken(
      "Um, please bring coffee. Thanks.", start: 230, draft: nil, finish: 153,
      route: "unrecognized private code")
    precondition(
      cleanedTrace.signals.engine == nil && cleanedTrace.signals.paragraphMatched == false
        && cleanedTrace.signals.fillersRemoved == false)
    var book = PracticeBook()
    for i in 0..<3 {
      let ticket = PracticeRound(.type, 0)
      let trace = PracticeTrace(ticket)
      let input = ticket.prompt.replacingOccurrences(of: "way", with: "wsy")
      for (index, c) in input.enumerated() {
        trace.key(String(c), time: Double(index) * 0.1)
      }
      trace.touch(x: 0.45, y: 0.1)
      trace.signals.corrections = 1
      let reply = trace.finish(neighbor: adjacent)
      precondition(reply.signals.raw?.errors == 1 && reply.signals.edges == 1)
      precondition(reply.signals.raw?.pairs["as"] == 1)
      let score = PracticeScore(
        ticket, response: ticket.prompt, elapsed: 100, build: "10", reply: reply)
      precondition(score.exact && score.accuracy == 100)
      let other = PracticeScore(
        round, response: "private phrase", elapsed: 10, build: "10", reply: reply)
      precondition(other.signals == nil)
      book.add(score)
      book.add(score)
      precondition(book.scores.count == i + 1)
      precondition(book.patterns(for: .outerPortrait).boosts == (i == 2 ? ["as"] : []))
    }
    let encoded = String(decoding: try JSONEncoder().encode(book), as: UTF8.self)
    precondition(
      !encoded.contains("Robin") && !encoded.contains("wsy") && !encoded.contains("way home"))
    let restored = try JSONDecoder().decode(PracticeBook.self, from: Data(encoded.utf8))
    precondition(
      restored.patterns(for: .outerPortrait).boosts == book.patterns(for: .outerPortrait).boosts)
    try layoutProfiles()
    try spacingTrials()
    precondition(restored.scores.allSatisfy { $0.comparison == nil })
    try checkedComparisons()
    try passageCapture()
    try shortWordRotation()
    try continuousRuns()
    try tapStudy()
    for edit in ["delete", "swipe", "choice"] {
      let trace = PracticeTrace(round)
      trace.key("s", time: 0)
      if edit == "swipe" { trace.signals.swipes = 1 }
      if edit == "choice" { trace.signals.choices = 1 }
      if edit == "delete" { trace.key("delete", time: 1) }
      precondition(trace.finish(neighbor: adjacent).signals.raw == nil)
    }
    // Repeated slips of one kind in a single session must never enable
    // a boost by themselves. Slips of the same intended key may support it.
    func patternScore(
      _ substitutions: [String: Int], elapsed: Int = 950, build: String = "11",
      interrupted: Bool = false
    ) -> PracticeScore {
      let r = PracticeRound(.type, 0)
      var raw = PracticeDiff(r.target, r.target, mode: .type)
      raw.pairs = substitutions
      raw.errors = substitutions.values.reduce(0, +)
      var s = PracticeSignals()
      s.intervalMS = 940
      s.raw = raw
      s.interrupted = interrupted
      return PracticeScore(
        r, response: r.target, elapsed: elapsed, build: build,
        reply: PracticeReply(id: r.id, signals: s))
    }
    var patterns = PracticeBook()
    patterns.add(patternScore(["oi": 2]))
    patterns.add(patternScore(["oi": 1]))
    patterns.add(patternScore(["ok": 2], interrupted: true))
    patterns.add(patternScore(["ok": 1], elapsed: 9500, build: "10"))
    patterns.add(patternScore(["o-": 1]))
    patterns.add(patternScore(["o ": 1]))
    precondition(
      patterns.patterns(for: .outerPortrait).recurring.first?.hits == 3
        && patterns.patterns(for: .outerPortrait).boosts.isEmpty)
    patterns.add(patternScore(["ok": 2]))
    precondition(patterns.patterns(for: .outerPortrait).boosts == ["oi"])
    for _ in 0..<2 { patterns.add(patternScore([" n": 2, " b": 1, " -": 1])) }
    patterns.add(patternScore([" n": 1], interrupted: true))
    precondition(patterns.patterns(for: .outerPortrait).boosts == ["oi"])
    patterns.add(patternScore([" n": 1, " i": 1, " -": 1]))
    var prefs = Preferences()
    patterns.refreshEnabledPatterns(in: &prefs)
    precondition(prefs.layoutBias == nil)
    prefs.setPatterns(["oi"], for: .outerPortrait)
    patterns.refreshEnabledPatterns(in: &prefs)
    precondition(prefs.patterns(for: .outerPortrait) == [" n", "oi"])
    precondition(prefs.patterns(for: .innerPortrait) == nil)
    patterns.add(patternScore([" b": 1, " i": 1]))
    patterns.add(patternScore([" i": 1]))
    precondition(Set(patterns.patterns(for: .outerPortrait).boosts) == [" n", " b", "oi"])
    let review = PracticeTrace(round)
    review.correction(.applied(split: false, previousWord: true))
    review.correction(.applied(split: false))
    precondition(review.signals.corrections == 2 && review.signals.previousWordRepairs == 1)
    precondition(review.signals.spaceRepairs == nil)
    let profile = PracticeTrace(round)
    profile.observeLayout(.outerPortrait, patterns: prefs.patterns(for: .outerPortrait))
    precondition(profile.signals.activeKeyPatterns == [" n", "oi"])
    profile.observeLayout(.innerPortrait, patterns: nil)
    precondition(profile.signals.mixedLayout == true && profile.signals.activeKeyPatterns == nil)
    let short = PracticeTrace(round)
    short.key("J", time: 1)
    let unfinished = short.finish(neighbor: adjacent, checking: false)
    precondition(unfinished.signals.interrupted == true && unfinished.signals.raw == nil)
    let switched = PracticeTrace(round)
    switched.key("J", time: 1)
    switched.interrupted()
    switched.key("a", time: 2)
    precondition(switched.finish(neighbor: adjacent).signals.raw == nil)
    let incomplete = PracticeScore(
      round, response: round.target, elapsed: 100, build: "11", reply: unfinished)
    precondition(incomplete.interrupted && incomplete.accuracy == 100)
    let noPeriod = PracticeScore(
      round, response: String(round.target.dropLast()), elapsed: 100, build: "11", reply: nil)
    precondition(
      noPeriod.accuracy == 100 && !noPeriod.exact && noPeriod.diff.errors == 1
        && noPeriod.punctuationMatches == false)
    let typo = PracticeScore(
      round, response: round.target.replacingOccurrences(of: "is on", with: "ison"), elapsed: 100,
      build: "11", reply: nil)
    precondition(typo.typing?.missed == 1 && typo.punctuationMatches == true)
    let typed = PracticeTrace(round)
    for c in round.target.dropLast() { typed.key(String(c), time: 1) }
    let reply = typed.finish(neighbor: adjacent)
    precondition(reply.signals.rawTyping?.errors == 0 && reply.signals.raw?.errors == 1)
    let speech = PracticeRound(.speak, 0)
    let stream = PracticeTrace(speech)
    stream.spoken("Synthetic.", start: 400, draft: 800, finish: 110, route: "Nemotron · internal")
    precondition(stream.finish(neighbor: adjacent).signals.engine == "Nemotron")
    let trace = PracticeTrace(speech)
    trace.spoken(
      "Julian is on her way home.", start: 811, draft: 920, finish: 158,
      route: "Parakeet · internal")
    let sample = PracticeScore(
      speech, response: speech.prompt, elapsed: 1300, build: "10",
      reply: trace.finish(neighbor: adjacent))
    precondition(
      sample.signals?.speechEdits == 1 && sample.signals?.firstAudioMS == 811
        && sample.signals?.finishMS == 158)
    precondition(sample.signals?.engine == "Parakeet")
    precondition(sample.signals?.firstWordMatched == false && sample.signals?.nameMatched == false)
    precondition(sample.signals?.firstDraftMS == 920 && sample.diff.errors == 0)
    checkSpeakTiming()
    for i in 0..<36 {
      book.add(
        PracticeScore(
          PracticeRound(.speak, i % 10), response: "test", elapsed: 100, build: "11", reply: nil))
    }
    precondition(book.scores.count == 32 && book.patterns(for: .outerPortrait).boosts == ["as"])
    print(
      "Calibration passed for scoped rounds, text comparisons, speech timing, retention, privacy, repeated mistakes and edit exclusion"
    )
  }

  private static func checkSpeakTiming() {
    let run = UUID()
    let sizes = (0..<10).map { PracticeRound(.speak, $0, runID: run).shortSpeechPackets }
    precondition(sizes.filter { $0 }.count == 5)
    precondition(zip(sizes, sizes.dropFirst()).allSatisfy { $0 != $1 })
    let index = sizes.firstIndex(of: true)!
    var round = PracticeRound(.speak, index, runID: run)
    precondition(round.renewed().shortSpeechPackets)
    precondition(!PracticeRound(.type, index, runID: run).shortSpeechPackets)
    precondition(!PracticeRound(.speak, index).shortSpeechPackets)
    precondition(!PracticeRound(.speak, index, now: .distantPast, runID: run).shortSpeechPackets)
    let trace = PracticeTrace(round)
    trace.signals.usedMic = true
    trace.signals.micToStopMS = 1850
    trace.spoken(round.target + " later.", start: 505, draft: nil, finish: 97)
    precondition(trace.signals.lastWordMatched == false)
    let reply = trace.finish(neighbor: { _, _ in false })
    round.checking = true
    precondition(!round.shortSpeechPackets)
    func elapsed(_ input: PracticeReply) -> Int {
      PracticeScore(round, response: round.target, elapsed: 0, build: "19", reply: input).elapsedMS
    }
    precondition(elapsed(reply) == 1947)
    var signals = reply.signals
    signals.retries = 1
    precondition(elapsed(PracticeReply(id: reply.id, signals: signals)) == 0)
    signals.retries = nil
    signals.dictations = 2
    precondition(elapsed(PracticeReply(id: reply.id, signals: signals)) == 0)
    print("Speak packet assignment, resume and mic-to-insert elapsed time passed")
  }

  private static func spacingTrials() throws {
    let data = try JSONEncoder().encode(Preferences())
    var legacy = try JSONDecoder().decode(Preferences.self, from: data)
    precondition(legacy.wideKeyGaps == nil && legacy.usesWideKeyGaps && legacy.reviewNext == nil)
    legacy.usesWideKeyGaps = false
    legacy.reviewNext = false
    let prefs = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(legacy))
    precondition(!prefs.usesWideKeyGaps && prefs.reviewNext == false)
    func score(_ wide: Bool, _ target: String, _ input: String, hand: Int = 0,
      build: String = "33", interrupted: Bool = false) -> PracticeScore
    {
      let round = PracticeRound(.type, 0)
      let trace = PracticeTrace(round)
      trace.observeLayout(.innerPortrait, patterns: nil, wideKeyGaps: wide, hand: hand)
      trace.signals.rawTyping = .typing(target, input)
      trace.signals.interrupted = interrupted
      return PracticeScore(round, response: round.target, elapsed: 100, build: build,
        reply: PracticeReply(id: round.id, signals: trace.signals))
    }
    var missing = score(true, "test", "toot")
    missing.signals?.rawTyping = nil
    var old = score(true, "test", "toot")
    old.signals?.wideKeyGaps = nil
    let book = PracticeBook(scores: [
      score(true, "test", "tost"), score(true, "it", "it"), score(false, "test", "toot"),
      score(true, "warm", "cold", hand: 1), score(true, "warm", "cold", build: "32"),
      score(true, "warm", "cold", interrupted: true), old, missing,
    ])
    let saved = try JSONDecoder().decode(PracticeBook.self, from: JSONEncoder().encode(book))
    precondition(saved.tapErrors(build: "33", layout: .innerPortrait, hand: 0, wide: true) == (1, 6))
    precondition(saved.tapErrors(build: "33", layout: .innerPortrait, hand: 0, wide: false) == (2, 4))
    precondition(saved.tapErrors(build: "33", layout: .outerPortrait, hand: 0, wide: true) == (0, 0))
    for hand in [0, 1] {
      let trace = PracticeTrace(PracticeRound(.type, 0))
      trace.observeLayout(.outerPortrait, patterns: nil)
      trace.observeLayout(.outerPortrait, patterns: nil, wideKeyGaps: hand != 0, hand: hand)
      precondition(trace.signals.mixedLayout == true && trace.signals.wideKeyGaps == nil)
    }
    print("Spacing settings, raw tap counts and mixed-layout exclusion passed")
  }

  private static func layoutProfiles() throws {
    let blank = PracticeTrace(PracticeRound(.type, 1))
    precondition(blank.untouched)
    blank.interrupted()
    precondition(!blank.untouched)
    let tapped = PracticeTrace(PracticeRound(.type, 1))
    tapped.key("I", time: 0)
    precondition(!tapped.untouched)
    let recording = PracticeTrace(PracticeRound(.speak, 1))
    recording.signals.usedMic = true
    precondition(!recording.untouched)
    for (width, height, expected) in [
      (466, 678, TypingLayout.outerPortrait), (678, 466, .outerLandscape),
      (669, 951, .innerPortrait), (951, 669, .innerLandscape),
    ] {
      precondition(
        TypingLayout.detect(
          screen: CGSize(width: Double(width), height: Double(height)),
          landscape: width > height) == expected)
    }
    precondition(TypingLayout.detect(screen: CGSize(width: 0, height: 0), landscape: false) == nil)
    var prefs = Preferences()
    prefs.keyBias = ["oi"]
    precondition(prefs.patterns(for: .outerPortrait) == ["oi"])
    precondition(prefs.patterns(for: nil) == nil && prefs.patterns(for: .innerPortrait) == nil)
    prefs.setPatterns(["tr"], for: .innerLandscape)
    precondition(prefs.keyBias == nil && prefs.patterns(for: .outerPortrait) == ["oi"])
    prefs.setPatterns(nil, for: .outerPortrait)
    precondition(prefs.patterns(for: .outerPortrait) == nil)
    let copy = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
    precondition(copy.patterns(for: .innerLandscape) == ["tr"])
    precondition(copy.patterns(for: .outerLandscape) == nil)
    func score(_ layouts: [TypingLayout?], build: String = "14") -> PracticeScore {
      var ticket = PracticeRound(.type, 0)
      let test = PracticeTrace(ticket)
      for layout in layouts { test.observeLayout(layout, patterns: nil) }
      let text = ticket.target.replacingOccurrences(of: "home", with: "hime")
      for c in text { test.key(String(c), time: 1) }
      let reply = test.finish(neighbor: { _, _ in true }, checking: true)
      ticket.checking = true
      return PracticeScore(ticket, response: text, elapsed: 1000, build: build, reply: reply)
    }
    var book = PracticeBook(scores: ["10", "11", "12", "13"].map { score([], build: $0) })
    book.prepareProfiles()
    book.prepareProfiles()
    precondition(book.patterns(for: .outerPortrait).count == 4)
    precondition(book.patterns(for: .outerPortrait).boosts == ["oi"])
    for layout in [TypingLayout.innerPortrait, .outerLandscape, .innerLandscape] {
      book.add(score([layout]))
      book.add(score([layout]))
      precondition(book.patterns(for: layout).boosts.isEmpty)
    }
    let mixed = score([.innerPortrait, .innerLandscape, .innerPortrait])
    precondition(mixed.signals?.mixedLayout == true && mixed.signals?.layout == nil)
    book.add(mixed)
    book.add(score([nil]))
    book.add(score([]))
    precondition(book.patterns(for: .innerPortrait).count == 2)
    precondition(book.patterns(for: .outerPortrait).count == 4)
    for _ in 0..<34 { book.add(score([.innerLandscape])) }
    precondition(book.patterns(for: .innerLandscape).count == 32)
    precondition(book.patterns(for: .innerLandscape).boosts == ["oi"])
    precondition(book.patterns(for: .innerPortrait).boosts.isEmpty)
    precondition(book.patterns(for: .outerPortrait).count == 4)
    let restored = try JSONDecoder().decode(PracticeBook.self, from: JSONEncoder().encode(book))
    precondition(restored.patterns(for: .outerPortrait).boosts == ["oi"])
    precondition(!book.report.contains("profiles") && book.report.contains("innerLandscape"))
    precondition(PracticeBook().patterns(for: .outerPortrait).count == 0)
    print(
      "Four independent typing profiles, layout changes, legacy data, opt-in and retention passed")
  }

  private static func tapStudy() throws {
    let run = UUID()
    var grid: [Character: CGRect] = [:]
    for (i, key) in "qwertyuiopasdfghjklzxcvbnm ".enumerated() {
      grid[key] = CGRect(x: i * 50, y: 0, width: 50, height: 50)
    }
    func replay(
      _ ticket: PracticeRound, _ layout: TypingLayout, damage: Bool = false,
      interrupt: Bool = false, missingSpace: Bool = false
    ) -> PracticeReply {
      let trace = PracticeTrace(ticket)
      trace.observeLayout(layout, patterns: nil)
      var shifted = false
      var symbolPage = false
      var skip = missingSpace
      for (i, c) in ticket.target.lowercased().enumerated() {
        if skip && c == " " { skip = false; continue }
        if c.isPunctuation {
          trace.key(String(c), time: Double(i))
          symbolPage = true
          continue
        }
        var key = c
        var x = grid[c]!.midX + (ticket.index < 5 ? 12 : 0)
        if ticket.index >= 5, c == (damage ? "p" : "o"), !shifted {
          key = "p"
          x = grid["p"]!.minX + 0.5
          shifted = true
        }
        if symbolPage && c == " " {
          trace.symbolSpace()
          symbolPage = false
        } else {
          trace.land(key, at: CGPoint(x: x, y: 25), grid: grid)
        }
        trace.key(String(key), time: Double(i))
      }
      if interrupt { trace.interrupted() }
      return trace.finish(neighbor: { _,_ in true }, correct: {
        PracticeReplay(text: $0.replacingOccurrences(of: "brpwn", with: "brown"))
      })
    }
    let first = PracticeRound(.type, 0, runID: run)
    let reply = replay(first, .outerPortrait)
    precondition(reply.signals.tapGroups?["yuiop"]?.n == 6)
    precondition(reply.signals.tapGroups!.values.allSatisfy { $0.n >= 3 })
    precondition(reply.signals.tapComparison == nil)
    let gap = replay(first, .outerPortrait, missingSpace: true)
    precondition(gap.signals.tapGroups?["yuiop"] == reply.signals.tapGroups?["yuiop"])
    precondition(gap.signals.tapGroups?[" "] == nil)
    precondition(replay(first, .outerPortrait, interrupt: true).signals.tapGroups == nil)
    var book = PracticeBook()
    book.add(PracticeScore(first, response: first.target, elapsed: 1, build: "17", reply: reply))
    precondition(book.training(for: first) == nil)
    precondition(book.training(for: PracticeRound(.type, 5, runID: UUID())) == nil)
    precondition(book.training(for: PracticeRound(.speak, 5, runID: run)) == nil)
    var held = PracticeRound(.type, 5, runID: run)
    held.tapTraining = book.training(for: held)
    held = try JSONDecoder().decode(PracticeRound.self, from: JSONEncoder().encode(held))
    precondition(replay(held, .innerPortrait).signals.tapComparison == nil)
    let result = replay(held, .outerPortrait)
    let comparison = result.signals.tapComparison!
    precondition(comparison.rawErrors == 1 && comparison.adjustedErrors == 0)
    precondition(comparison.correctedErrors == 0 && comparison.adjustedCorrectedErrors == 0)
    let mismatch = PracticeScore(held, response: "changed", elapsed: 1, build: "18", reply: result)
    precondition(mismatch.signals?.tapComparison?.adjustedCorrectedErrors == nil)
    precondition(mismatch.signals?.tapComparison?.rawErrors == 1)
    var punctuated = PracticeRound(.type, 6, runID: run)
    punctuated.tapTraining = book.training(for: punctuated)
    let sentence = replay(punctuated, .outerPortrait)
    precondition(sentence.rawTaps?.contains(", ") == true)
    precondition(sentence.signals.tapComparison?.adjustedErrors == 0)
    precondition(sentence.signals.tapComparison?.correctedErrors == 1)
    precondition(comparison.changedKeys == 1 && result.signals.tapGroups == nil)
    precondition(result.rawTaps!.contains("brpwn"))
    var passage = PracticeRound(.type, 5, runID: run, deck: PracticeDeck(ids: Array(repeating: 1906, count: 10)))
    passage.tapTraining = held.tapTraining
    let raw = passage.target.lowercased().replacingOccurrences(of: ". ", with: "  ")
    for used in [true, false] {
      let trace = PracticeTrace(passage)
      trace.observeLayout(.outerPortrait, patterns: nil)
      var previous: Character?
      for (i, c) in raw.enumerated() {
        if let box = grid[c] { trace.land(c, at: CGPoint(x: box.midX, y: box.midY), grid: grid) }
        trace.key(String(c), time: Double(i) * 0.15)
        if used && previous == " " && c == " " { trace.periodShortcut() }
        previous = c
      }
      let reply = trace.finish(neighbor: { _, _ in true }, correct: { PracticeReplay(text: $0) })
      precondition(reply.rawTaps == raw && reply.signals.rawTyping?.errors == 1)
      let comparison = reply.signals.tapComparison!
      precondition(comparison.rawErrors == 1 && comparison.adjustedErrors == 1)
      precondition(comparison.correctedErrors == (used ? 0 : 1))
      precondition(comparison.adjustedCorrectedErrors == comparison.correctedErrors)
    }
    let bad = replay(held, .outerPortrait, damage: true).signals.tapComparison!
    precondition(bad.rawErrors == 0 && bad.adjustedErrors == 1)
    precondition(bad.correctedErrors == 0 && bad.adjustedCorrectedErrors == 1)
    precondition(!book.report.contains("tapTraining") && !book.report.contains("CGPoint"))

    // Edited training phrases (deletes > 0) still learn tapGroups from unedited aligned words,
    // while edited held-out phrases (index >= 5) and interrupted phrases remain nil.
    func editedReplay(_ ticket: PracticeRound, interrupt: Bool = false) -> PracticeReply {
      let trace = PracticeTrace(ticket)
      trace.observeLayout(.outerPortrait, patterns: nil)
      var deletedOnce = false
      for (i, c) in ticket.target.lowercased().enumerated() {
        if c.isPunctuation {
          trace.key(String(c), time: Double(i))
          continue
        }
        if !deletedOnce && c == " " {
          deletedOnce = true
          trace.land("x", at: CGPoint(x: grid["x"]!.midX, y: 25), grid: grid)
          trace.key("x", time: Double(i) - 0.2)
          trace.key("delete", time: Double(i) - 0.1)
        }
        let x = grid[c]!.midX + 12
        trace.land(c, at: CGPoint(x: x, y: 25), grid: grid)
        trace.key(String(c), time: Double(i))
      }
      if interrupt { trace.interrupted() }
      return trace.finish(neighbor: { _, _ in true })
    }
    let editedTrain = editedReplay(first)
    precondition(editedTrain.signals.deletes == 1 && editedTrain.rawTaps == nil)
    precondition(editedTrain.signals.tapGroups != nil && !editedTrain.signals.tapGroups!.isEmpty)
    precondition(editedTrain.signals.tapGroups!.values.allSatisfy { $0.n >= 3 })
    precondition(editedReplay(first, interrupt: true).signals.tapGroups == nil)
    precondition(editedReplay(held).signals.tapGroups == nil)
    print("Practice-only touch comparison, held-out benefits, harms and layout isolation passed")
  }

  private static func passageCapture() throws {
    let legacy = PracticeRound(.type, 0, deck: PracticeDeck(ids: [1220]))
    precondition(legacy.target == "They had it in stock.")
    let prior = [1220, 1329, 1420, 1526]
    let fresh = PracticeDeck.draw(.type, avoiding: prior)
    precondition(Set(fresh.ids).isDisjoint(with: prior.map { $0 + 400 }))

    let deck = PracticeDeck(ids: [1620])
    var round = PracticeRound(.type, 0, deck: deck)
    precondition(round.target.hasPrefix(legacy.target + " ") && round.target.hasSuffix("noon."))
    let input = String(round.target.dropLast(2)) + "m."
    let trace = PracticeTrace(round)
    for c in input { trace.key(String(c), time: 1) }
    round.checking = true
    let reply = trace.finish(neighbor: { _, _ in true }, checking: true)
    let score = PracticeScore(round, response: input, elapsed: 100, build: "23", reply: reply)
    precondition(score.typing?.errors == 1 && score.signals?.rawTyping?.errors == 1)
    let saved = PracticeBook(scores: [score]).report
    let read = try JSONDecoder().decode(PracticeBook.self, from: Data(saved.utf8)).scores[0]
    precondition(read.prompt == round.target && read.comparison?.target == round.target)
    precondition(read.comparison?.rawTaps == input && read.comparison?.finalText == input)
  }

  private static func shortWordRotation() throws {
    var vocabulary = Set<String>()
    for mode in PracticeMode.allCases {
      var prompts = Set(PracticeRound.prompts)
      for group in 0...19 {
        let count = group < 10 ? 6 : (group < 12 ? 12 : 32)
        for version in 0..<count {
          let cue = PracticeDeck.cue(group * 100 + version, mode: mode)!
          precondition(prompts.insert(cue.prompt).inserted, cue.prompt)
          if mode == .type {
            precondition(cue.prompt == cue.target)
          } else {
            precondition(Cleanup.apply(cue.prompt, rules: []) == cue.target, cue.prompt)
          }
          guard group >= 12 else { continue }
          let words = FeedbackMeter.tokens(cue.target)
          let short = words.filter { $0.count <= 4 }
          precondition(short.count >= 4 && words.allSatisfy { $0.count < 10 }, cue.target)
          if group >= 16 {
            let first = PracticeDeck.cue((group - 4) * 100 + version, mode: mode)!.target
            precondition(cue.target.hasPrefix(first + " ") && (65...110).contains(cue.target.count))
            precondition(words.count >= 12, cue.target)
            vocabulary.formUnion(short)
          }
        }
        precondition(PracticeDeck.cue(group * 100 + count, mode: mode) == nil)
      }

      var book = try JSONDecoder().decode(PracticeBook.self, from: Data(#"{"scores":[]}"#.utf8))
      var seen = Set<Int>()
      var characters = 0, previous = 0
      for run in 0..<32 {
        var round = book.start(mode, build: "23")
        let ids = round.deck!.ids
        let groups = Set(ids.map { $0 / 100 })
        precondition(ids.count == 10 && groups.count == 10)
        precondition(groups.isSuperset(of: [6, 10, 11, 16, 17, 18, 19]))
        precondition(groups.isSuperset(of: mode == .speak ? [1, 2] : [0]))
        let long = ids.indices.filter { (1000..<1200).contains(ids[$0]) }
        precondition(long.count == 2 && long[0] < 5 && long[1] >= 5)
        precondition(long[0] % 2 != long[1] % 2)
        for half in [0..<5, 5..<10] {
          let short = half.filter { ids[$0] >= 1600 }
          precondition(short.count == 2 && short[0] % 2 != short[1] % 2)
        }
        for id in ids where run < 6 || (run < 12 && id >= 1000) || id >= 1600 {
          precondition(seen.insert(id).inserted)
        }
        for index in ids.indices {
          precondition(round.index == index)
          let oldID = ids[index] >= 1600 ? ids[index] - 400 : ids[index]
          previous += PracticeDeck.cue(oldID, mode: mode)!.target.count
          characters += round.target.count
          book.add(PracticeScore(round, response: round.target, elapsed: 100, build: "23", reply: nil))
          if let next = round.next() { round = next }
        }
        book = try JSONDecoder().decode(PracticeBook.self, from: JSONEncoder().encode(book))
      }
      precondition(characters >= previous * 18 / 10)
      print("\(mode.rawValue) characters per run over 32 runs, matching openings: \(previous / 32) -> \(characters / 32)")
      precondition(seen.filter { $0 >= 1600 }.count == 128)
      precondition(book.scores.count == 32 && !book.report.contains("recentPromptIDs"))
    }
    precondition(vocabulary.count >= 250)
    precondition(vocabulary.isSuperset(of: ["it", "in", "on", "of", "off", "our", "out", "was", "saw"]))
    print("Type and Speak rotated all 128 passages with \(vocabulary.count) distinct short words")
  }

  private static func continuousRuns() throws {
    precondition(PracticeDeck.cue(-1, mode: .speak) == nil)
    precondition(PracticeDeck.cue(2000, mode: .type) == nil)
    precondition(PracticeDeck.cue(905, mode: .type)?.target == "Remind me to bring it tomorrow.")
    var vocabulary = Set<String>()
    for group in 10...11 {
      for version in 0..<12 {
        let id = group * 100 + version
        let deck = PracticeDeck(ids: [id])
        let target = PracticeDeck.cue(id, mode: .type)!.target
        let words = FeedbackMeter.tokens(target).filter { $0.count >= 10 }
        precondition(target.count <= 40 && words.count == 1, target)
        let length = group == 10 ? 10...12 : 13...16
        precondition(length.contains(words[0].count) && vocabulary.insert(words[0]).inserted)
        for mode in PracticeMode.allCases {
          let round = PracticeRound(mode, 0, deck: deck)
          precondition(round.target == target && Cleanup.apply(round.prompt, rules: []) == target)
          func matched(_ response: String) -> Bool? {
            PracticeScore(round, response: response, elapsed: 10, build: "20", reply: nil)
              .longWordMatched
          }
          precondition(matched(target.uppercased()) == true)
          precondition(matched("x" + words[0]) == false)
          precondition(matched("") == false)
        }
      }
    }
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    var history = PracticeBook()
    let legacy = PracticeRound(.type, 1)
    history.add(PracticeScore(legacy, response: "before", elapsed: 10, build: "12", reply: nil))
    precondition(history.latestRun(.type, build: "12") == nil)
    for mode in [PracticeMode.type, .speak] {
      var round = history.start(mode, build: "13")
      let original = round.deck!
      let runID = round.runID
      precondition(runID != nil && round.index == 0)
      var seen = Set<UUID>()
      for i in PracticeRound.prompts.indices {
        precondition(round.mode == mode && round.runID == runID && round.index == i)
        precondition(round.deck == original && round.renewed().prompt == round.prompt)
        precondition(round.promptID == original.ids[i])
        precondition(seen.insert(round.id).inserted)
        precondition(round.action == (i == 9 ? "Finish" : "Next"))
        precondition(!round.canAutoSubmit(nil) && !round.canAutoSubmit(UUID()))
        precondition(round.canAutoSubmit(round.id) == (mode == .speak))
        precondition(round.submission(" \n") == nil)
        let test = PracticeTrace(round)
        if mode == .type {
          for c in round.target { test.key(String(c), time: 1) }
          test.key("\n", time: 2)
          precondition(round.submission(round.target + " \n") == round.target + " ")
        } else {
          test.signals.usedMic = true
          test.spoken(round.target, recognized: round.prompt, start: 709, draft: 800, finish: 113)
        }
        let delivered = test.finish(neighbor: { _, _ in false }, checking: true)
        round.checking = true
        precondition(!round.canAutoSubmit(round.id))
        let score = PracticeScore(
          round, response: round.submission(round.target)!, elapsed: 100,
          build: "13", reply: delivered)
        precondition(score.exact && score.comparison?.finalText == round.target)
        precondition(score.longWordMatched == ((1000..<1200).contains(original.ids[i]) ? true : nil))
        if mode == .type {
          precondition(score.comparison?.rawTaps == round.target)
        } else {
          precondition(score.comparison?.speech?.recognized == round.prompt)
        }
        history.add(score)
        let duplicate = PracticeRound(mode, i, runID: runID)
        history.add(
          PracticeScore(duplicate, response: "duplicate", elapsed: 1, build: "13", reply: nil))
        history = try decoder.decode(PracticeBook.self, from: encoder.encode(history))
        precondition(history.latestRun(mode, build: "13")?.scores.count == i + 1)
        let resume = history.start(mode, build: "13")
        if let next = round.next() {
          precondition(
            resume.runID == runID && resume.index == i + 1 && resume.prompt == next.prompt)
          precondition(resume.deck == original)
          precondition(next.id != round.id && !next.accepts(round.marker))
          round = i == 4 ? resume : next
        } else {
          precondition(i == 9 && resume.runID != runID && resume.index == 0)
          precondition(Set(resume.deck!.ids).isDisjoint(with: original.ids))
        }
      }
      let summary = history.latestRun(mode, build: "13")!.report
      let run = try decoder.decode(PracticeBook.self, from: Data(summary.utf8))
      precondition(run.scores.map(\.index) == Array(0..<10))
      precondition(run.scores.compactMap(\.promptID) == original.ids)
      precondition(run.scores.compactMap(\.longWordMatched) == [true, true])
      precondition(
        run.scores.allSatisfy {
          $0.prompt == ($0.comparison?.spokenPrompt ?? $0.comparison?.target)
        })
      precondition(
        run.scores.allSatisfy { $0.mode == mode && $0.comparison != nil && $0.runID == runID })
      precondition(history.start(mode, build: "14").index == 0)
    }
    precondition(history.scores.count == 21)
    print("Continuous Type and Speak passed for ten prompts each, resume, isolation and export")
  }

  private static func checkedComparisons() throws {
    func score(_ ticket: PracticeRound, _ text: String, _ reply: PracticeReply?) -> PracticeScore {
      PracticeScore(ticket, response: text, elapsed: 20, build: "12", reply: reply)
    }
    func typed(_ ticket: PracticeRound, _ text: String) -> PracticeTrace {
      let trace = PracticeTrace(ticket)
      for c in text { trace.key(String(c), time: 1) }
      return trace
    }
    func finish(_ trace: PracticeTrace, checking: Bool = true) -> PracticeReply {
      trace.finish(neighbor: { _, _ in true }, checking: checking)
    }
    var ticket = PracticeRound(.type, 0)
    let raw = "Robin ia on her way home  "
    let field = "Robin is on her way home. "
    let trace = typed(ticket, raw)
    trace.signals.corrections = 1
    let reply = finish(trace)
    precondition(reply.rawTaps == raw)
    precondition(score(ticket, field, reply).comparison == nil)
    precondition(reply.signals.correctionUndos == nil && reply.signals.spaceRepairs == nil)
    ticket.checking = true
    let edited = typed(ticket, "greenbshirt ")
    edited.correction(.applied(split: true))
    edited.key("delete", time: 2)
    edited.correction(.undone(split: true))
    edited.key("delete", time: 3)
    edited.correction(.applied(split: false))
    edited.signals.choices += 1
    edited.correction(.undone(split: false))
    let encoded = try JSONEncoder().encode(finish(edited))
    let decoded = try JSONDecoder().decode(PracticeReply.self, from: encoded)
    precondition(decoded.signals.corrections == 2 && decoded.signals.correctionUndos == 2)
    precondition(decoded.signals.spaceRepairs == 1 && decoded.signals.spaceRepairUndos == 1)
    precondition(decoded.signals.deletes == 2 && decoded.rawTaps == nil && decoded.signals.raw == nil)
    precondition(!String(decoding: encoded, as: UTF8.self).contains("greenbshirt"))
    let speech = PracticeTrace(PracticeRound(.speak, 0))
    speech.correction(.applied(split: true))
    precondition(speech.signals.corrections == 0 && speech.signals.spaceRepairs == nil)
    let restart = PracticeTrace(ticket)
    restart.observeLayout(.outerPortrait, patterns: [])
    restart.key("A", time: 0, startingOver: true)
    precondition(restart.signals.fieldRestarted == nil)
    for (i, c) in field.enumerated() {
      restart.key(String(c), time: Double(i + 1), startingOver: i == 0)
    }
    let restarted = finish(restart)
    let final = score(ticket, field, restarted)
    precondition(restarted.signals.fieldRestarted == true && restarted.signals.intervals == field.count)
    precondition(restarted.rawTaps == nil && restarted.signals.raw == nil)
    precondition(restarted.signals.rawTyping == nil && final.comparison?.finalText == field)
    precondition(final.comparison?.rawTaps == nil && final.typing?.errors == 0)
    var history = PracticeBook()
    history.add(final)
    precondition(history.patterns(for: .outerPortrait).count == 0)
    precondition(score(ticket, field, nil).comparison == nil)
    precondition(score(ticket, String(repeating: "a", count: 257), reply).comparison == nil)
    precondition(
      score(ticket, field, finish(typed(PracticeRound(.type, 0), raw))).comparison == nil)
    let cancelled = finish(typed(ticket, raw), checking: false)
    precondition(cancelled.rawTaps == nil && score(ticket, field, cancelled).comparison == nil)
    let mixed = typed(ticket, raw)
    mixed.interrupted()
    mixed.correction(.applied(split: true))
    precondition(mixed.signals.spaceRepairs == nil)
    let switched = finish(mixed)
    precondition(switched.rawTaps == nil && score(ticket, field, switched).comparison == nil)
    let mic = typed(ticket, raw)
    mic.signals.usedMic = true
    let wrongMode = finish(mic)
    precondition(wrongMode.rawTaps == nil && score(ticket, field, wrongMode).comparison == nil)
    var expired = PracticeRound(.type, 0, now: Date().addingTimeInterval(-301))
    expired.checking = true
    let stale = finish(typed(expired, field))
    precondition(stale.rawTaps == nil && score(expired, field, stale).comparison == nil)
    for edit in ["delete", "choice", "swipe", "move"] {
      let edited = typed(ticket, raw)
      switch edit {
      case "delete": edited.key("delete", time: 2)
      case "choice": edited.signals.choices = 1
      case "swipe": edited.signals.swipes = 1
      default: edited.invalidateSequence()
      }
      let payload = finish(edited)
      let comparison = score(ticket, field, payload).comparison
      precondition(
        payload.rawTaps == nil && comparison?.rawTaps == nil && comparison?.finalText == field)
    }
    var voice = PracticeRound(.speak, 2)
    let recognition = "Um please bring coffee period new paragraph new paragraph thanks"
    func record(_ trace: PracticeTrace) {
      trace.signals.usedMic = true
      trace.spoken(voice.target, recognized: recognition, start: 715, draft: nil, finish: 95)
    }
    let spoken = PracticeTrace(voice)
    record(spoken)
    let spokenReply = finish(spoken)
    voice.checking = true
    let cancelledVoice = PracticeTrace(voice)
    record(cancelledVoice)
    precondition(finish(cancelledVoice, checking: false).speech == nil)
    let multiple = PracticeTrace(voice)
    record(multiple)
    record(multiple)
    let combined = score(voice, "Combined field", finish(multiple)).comparison
    precondition(combined?.speech == nil && combined?.finalText == "Combined field")
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    var book = PracticeBook()
    book.add(
      score(ticket, field, try decoder.decode(PracticeReply.self, from: encoder.encode(reply))))
    let spokenField = "Please bring coffee.\n\nThanks!"
    book.add(
      score(
        voice, spokenField,
        try decoder.decode(PracticeReply.self, from: encoder.encode(spokenReply))))
    let data = try encoder.encode(book)
    let loaded = try decoder.decode(PracticeBook.self, from: data)
    let first = loaded.scores[0].comparison
    let second = loaded.scores[1].comparison
    precondition(first?.spokenPrompt == voice.prompt && first?.target == voice.target)
    precondition(first?.speech?.recognized == recognition && first?.speech?.cleaned == voice.target)
    precondition(first?.finalText == spokenField && first?.rawTaps == nil)
    precondition(
      second?.rawTaps == raw && second?.finalText == field && second?.target == ticket.target)
    precondition(second?.speech == nil)
    for _ in 0..<32 { book.add(score(PracticeRound(.type, 0), "discard", nil)) }
    let evicted = String(decoding: try encoder.encode(book), as: UTF8.self)
    precondition(
      !evicted.contains("Robin") && !evicted.contains("coffee") && !evicted.contains("discard"))
  }
}
