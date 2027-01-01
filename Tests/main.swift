import Foundation

func check(_ passed: Bool, _ message: String) {
  if !passed { fatalError(message) }
}
let id = UUID()
let other = UUID()
func testSpan() {
  var w = Correction(field: id, before: "To: ", after: " 👋", inserted: "Call Julian on Friday.")
  func at(_ before: String, _ selected: String, _ tail: String) -> Range<Int>? {
    w.position(field: id, before: before, selected: selected, after: tail)
  }
  check(at("To: Call Julian on Friday.", "", " 👋") == 22..<22, "confirmed")
  check(at("To: Call ", "Julian", " on Friday. 👋") == 5..<11, "selected name")
  check(w.change(5..<11, to: "Julia") == .tracked, "owned replacement")
  var m = FeedbackMeter()
  check(m.finish(w.observation) == .unknown, "must verify after change")
  check(at("To: Call Julia", "", " on Friday. 👋") == 10..<10, "verified correction")
  check(m.finish(w.observation, review: .name) == .wordEdit && m.totals.wordEdits == 1, "one edit")
  check(m.totals.reviews["name"] == 1, "review")
  check(at("Call Julia", "", " on Friday. 👋") == nil, "missing anchor")
  check(at("To: Call Julia", "", " on Friday.") == nil, "truncated")
  check(
    w.position(field: other, before: "To: Call Julia on Friday.", selected: "", after: " 👋") == nil,
    "field switched")
  check(at("To: Call Julia on Friday.", "", " 👋") != nil, "end")
  check(w.change(21..<21, to: " ") == .continuation, "appended prose")
  check(w.change(20..<21, to: "") == .tracked, "remove period")
  check(at("To: Call Julia on Friday", "", " 👋") != nil, "end of repair")
  check(w.change(20..<20, to: "!") == .tracked, "append punctuation")
  check(at("To: Call Julia on Friday!", "", " 👋") != nil, "confirm repair")
  check(w.change(0..<21, to: "") == .discarded, "discard")
  let bytes = try! JSONEncoder().encode(m.totals)
  check(!String(decoding: bytes, as: UTF8.self).contains("Juli"), "no text")
  check(m.finish(.bounded(inserted: "Okay.", revised: "okay!")) == .surfaceEdit, "case")
  check(m.finish(.bounded(inserted: "Good.", revised: "Good.")) == .unchanged, "no edit")
  check(m.finish(.bounded(inserted: "Good.", revised: "")) == .unknown, "cleared")
  check(m.finish(.failedBeforeInsertion) == .failed, "failure")
  check(m.finish(.discardedOrRetried) == .discarded, "discarded")
  check(
    m.finish(.bounded(inserted: "I’m going", revised: "I'm going")) == .surfaceEdit, "contractions")
}
testSpan()
let rules = [
  Rule(heard: "julia", intended: "Julia"), Rule(heard: "key locks", intended: "KeyVox"),
  Rule(heard: "key", intended: "KEY"), Rule(heard: "KeyVox", intended: "Other"),
]
func clean(_ s: String) -> String { Cleanup.apply(s, rules: rules) }
check(
  clean("Um, call julia on Friday at 3.30.") == "Call Julia on Friday at 3:30.", "filler and time")
check(clean("I like Julian on this team.") == "I like Julian on this team.", "intentional phrases")
check(clean("I like, uh, tea.") == "I like tea.", "conservative cleanup")
check(clean("I paid 3.30.") == "I paid 3.30.", "number")
check(clean("I said “um, yeah”.") == "I said “um, yeah”.", "quotes")
check(clean("I use Key Locks.") == "I use KeyVox.", "longest, non-cascading")
check(
  clean("I'm about 15 minutes away. Can you grab coffee on the way?")
    == "I'm about 15 minutes away. Can you grab coffee on the way?", "preserve phrasing")
print("Span ownership, edit burden, privacy, cleanup and dictionary passed")

func checkSpokenNumbers() {
  let examples = [
    ("Version five point six is fifteen to twenty percent better than Version five point five.",
     "Version 5.6 is 15–20% better than Version 5.5."),
    ("Um, version two point oh five point zero.", "Version 2.05.0."),
    ("Try 5 point six and five point 5.", "Try 5.6 and 5.5."),
    ("Ten point zero five, five point six zero and one point twenty five.", "10.05, 5.60 and 1.25."),
    ("Up zero point three percent?", "Up 0.3%?"),
    ("From five to twenty-one per cent.", "From 5% to 21%."),
    ("Between five and ten percent.", "Between 5% and 10%."),
    ("Between one hundred and two hundred percent.", "Between 100% and 200%."),
    ("Between one thousand and two thousand dollars.", "Between 1000 and 2000 dollars."),
    ("Between one million two hundred thousand and two million.", "Between 1200000 and 2000000."),
    ("One thousand and two million.", "1000 and 2000000."),
    ("One million and two hundred thousand.", "1200000."),
    ("One hundred and twenty thousand.", "120000."),
    ("A gain of one point five to 2.75 percent.", "A gain of 1.5–2.75%."),
    ("Fifteen to 20% and 25 percent.", "15–20% and 25%."),
    ("One hundred and five percent!", "105%!"),
    ("A drop of five percentage points.", "A drop of 5 percentage points."),
    ("We need twenty three boxes in five minutes.", "We need 23 boxes in 5 minutes."),
    ("Twenty-five.org offers twenty-five percent off.", "Twenty-five.org offers 25% off."),
    ("Um. Visit uh.org and um.ai. Twenty more.", "Visit uh.org and um.ai. 20 more."),
    ("Chapter four covers one thousand two hundred and nine entries.", "Chapter 4 covers 1209 entries."),
    ("It was in two thousand and six.", "It was in 2006."),
    ("One million two hundred thousand users.", "1200000 users."),
    ("Nine hundred thousand to one million percent.", "900000–1000000%."),
    ("We have one more and two other choices.", "We have one more and two other choices."),
    ("⭐ Version three period new paragraph twenty percent.", "⭐ Version 3.\n\n20%."),
    ("Try “five point six” or twenty percent.", "Try “five point six” or 20%."),
  ]
  for (raw, expected) in examples {
    let output = Cleanup.apply(raw, rules: [])
    check(output == expected, "\(raw) produced \(output), wanted \(expected)")
    check(Cleanup.apply(output, rules: []) == expected, "second cleanup changed \(expected)")
  }
  for text in [
    "We won by one point. One of the two things we need is time.",
    "It was 5.60, 15–20%, or 1.2.3.", "One point of contact.", "Five point\nsix.",
    "Keep \"fifteen percent\" and “five point five” literal.",
    "Look at https://example.org/twenty, twenty@example.org and item_twenty.",
    "Visit twenty.com/twenty or fifty.co.uk and UM.NET.",
    "Go to new line.com or new paragraph.ai.",
    "What is twenty - five?", "Twenty- five.", "Twenty -five.", "Twenty\t-\tfive.",
    "Meet at twelve thirty.", "In twenty twenty five.", "The twenty-first day.",
    "The twenty first day.", "We are two to one.", "five. Point six.",
  ] {
    check(Cleanup.apply(text, rules: []) == text, "protected text changed: \(text)")
  }
  let exact = [Rule(heard: "five point six", intended: "Five Point Six"),
               Rule(heard: "my rate", intended: "ten percent")]
  check(Cleanup.apply("Five point six and my rate at twenty percent.", rules: exact)
    == "Five Point Six and ten percent at 20%.", "dictionary takes priority and never cascades")
  let names = [Rule(heard: "julia", intended: "Other", pronunciation: "Rubi"),
               Rule(heard: "key", intended: "KEY"),
               Rule(heard: "other.org", intended: "example.org")]
  check(Cleanup.apply("See julia.com, roobie.ai, key-locks.org and other.org. Call roobie.", rules: names)
    == "See julia.com, roobie.ai, key-locks.org and example.org. Call Other.",
    "keep individual domain labels intact while honoring explicit domain rules")
  print("Spoken decimals, versions, percentages, ranges, counts, literal text and dictionary priority passed")
}
checkSpokenNumbers()

let phrase = Rule(heard: "Julian on", intended: "Julia on", pronunciation: "Jew lee on")
check(
  Cleanup.apply("Call Julian on Friday.", rules: [phrase]) == "Call Julia on Friday.",
  "exact context")
check(Cleanup.apply("Julian is here.", rules: [phrase]) == "Julian is here.", "unrelated person")
check(
  Cleanup.apply("Call Joo lie on Friday.", rules: [phrase]) == "Call Julia on Friday.",
  "split spelling")
check(
  Cleanup.apply(
    "Call Jew lee on Friday.",
    rules: [phrase, Rule(heard: "Z", intended: "Zed", pronunciation: "Joo lee on")])
    == "Call Jew lee on Friday.", "ambiguous sounds")
check(
  Cleanup.apply(
    "Call Jew lee on Friday.", rules: [phrase, Rule(heard: "Jew lee on", intended: "literal")])
    == "Call literal Friday.", "exact before sound")
check(
  Cleanup.apply("Jew lee, on Friday.", rules: [phrase]) == "Jew lee, on Friday.",
  "punctuation boundary")
check(EraseRange.suffix("Hello there!  ", count: 1) == "there!  ", "one word and trailing spaces")
check(EraseRange.suffix("Hello\nwe’re 👩‍💻", count: 4) == "we’re 👩‍💻", "no crossing newline")
check(EraseRange.suffix("Hi", count: 0) == "", "drag cancellation")
check(EraseRange.suffix(String(repeating: "z", count: 73), count: 1) == "", "no partial long token")
var learning = PersonalWords()
learning.accept("Julia")
learning.accept("Julia")
for word in ["13", "https://example.com", "a@b", "with words", "e", "cats3", "🐕"] {
  learning.accept(word)
}
check(
  learning.entries.count == 1 && learning.entries.first?.uses == 2, "only accepted single words")
check(
  PersonalWords.correction(.bounded(inserted: "Call Julian now", revised: "Call Julia now"))
    == "Julia", "changed name")
check(
  PersonalWords.correction(.bounded(inserted: "Call Julian now", revised: "Call Julia later"))
    == nil, "multiple edits")
check(
  PersonalWords.correction(.bounded(inserted: "Call Julian now", revised: "Call a@b now")) == nil,
  "email")
for c in 65...90 {
  for d in 65...70 { learning.accept(String(UnicodeScalar(c)!) + String(UnicodeScalar(d)!)) }
}
check(learning.entries.count == 64 && learning.entries.first?.word == "Julia", "bounded ranking")
let oldSettings = try! JSONDecoder().decode(
  Preferences.self,
  from: Data(
    #"{"tracking":true,"interruptPlayback":true,"rules":[{"id":"11111111-2222-4333-8444-555555555555","heard":"abc","intended":"Julia"}]}"#
      .utf8))
check(
  oldSettings.learning == nil && oldSettings.rules.first?.pronunciation == nil, "previous settings")
check(oldSettings.livePreview == nil && Preferences().livePreview == nil, "preview defaults off")
check(Preferences().tracking == false, "local tracking defaults off")
for mode: PreviewMode? in [.parakeet, .apple, nil] {
  var choice = oldSettings
  choice.livePreview = mode
  let encoded = try! JSONEncoder().encode(choice)
  let saved = try! JSONDecoder().decode(Preferences.self, from: encoded)
  check(saved == choice && saved.rules == oldSettings.rules, "preview mode persistence")
}
check(oldSettings.speechEngine == .parakeet && oldSettings.activePreview == nil, "default recognizer")
var engines = oldSettings
engines.appleOnly = true
engines.livePreview = .apple
check(engines.speechEngine == .apple, "existing Apple preference")
engines.speechEngine = .nemotron
check(engines.activePreview == nil && engines.appleOnly == false, "stream without host drafts")
engines.showNemotronDraft = true
let savedEngines = try! JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(engines))
check(savedEngines.activePreview == .nemotron && savedEngines.speechEngine == .nemotron,
      "streaming settings persistence")
engines.speechEngine = .parakeet
check(engines.activePreview == .apple && engines.speechEngine == .parakeet, "restore prior draft mode")
var timing = Metrics()
timing.timing = SpeechTiming(
  capture: 2, recognition: 9, insertion: 4, inference: 123, early: true, route: "Parakeet",
  total: 15)
check(
  !timing.report.contains("Julia") && timing.report.contains("123"),
  "no learned vocabulary in timing")
print("Personal spelling, sound-alikes, drag deletion and feedback privacy passed")

let spoken =
  "And yeah, um see how it does uh with that. Period, new paragraph, new paragraph, and how it does with that like double line break setup kind of thing where I said new paragraph."
check(
  clean(spoken)
    == "And yeah, see how it does with that.\n\nAnd how it does with that like double line break setup kind of thing where I said new paragraph.",
  "literal mention after paragraph command")
check(
  clean("Ummm, can you uh bring coffee period new paragraph thanks.")
    == "Can you bring coffee.\n\nThanks.", "inline pause and period")
check(clean("hi new line there") == "hi\nthere", "line")
check(
  clean("She said new paragraph. I said um.") == "She said new paragraph. I said um.", "mentions")
check(
  clean("A new paragraph takes time. The period ends.")
    == "A new paragraph takes time. The period ends.", "literal nouns")
check(clean("I like it, uh, a lot. Uh-huh.") == "I like it a lot. Uh-huh.", "leave phrasing")
check(clean("New paragraph.") == "\n\n", "standalone break")
check(
  clean("First. New paragraph. New paragraph. second.") == "First.\n\nSecond.",
  "no duplicate periods")
print("Fillers and spoken paragraph commands passed")

func testDailyEdits() {
  let old = #"{"attempts":1,"results":{"surfaceEdit":1},"reviews":{},"observableWords":2,"wordEdits":0}"#
  var stats = Metrics()
  check(stats.counts.rateLabel == "—", "no verified words")
  stats.counts = try! JSONDecoder().decode(FeedbackMeter.Totals.self, from: Data(old.utf8))
  check(stats.counts.otherSurface == 1 && stats.counts.caseOnly == 0, "old totals stay unclassified")
  for (before, after) in [
    ("Visit Boston", "visit Boston"), ("Visit Boston", "Visit Boston!"),
    ("Visit Boston", "visit Boston!"), ("Visit Boston", "Visit  Boston"),
    ("Visit Boston", "Visit Denver"), ("Visit Boston", "Visit Boston"),
  ] {
    stats.score(.bounded(inserted: before, revised: after))
  }
  stats.score(.lost)
  stats.score(.discardedOrRetried)
  let counts = stats.counts
  check(counts.caseOnly == 1 && counts.punctuationOnly == 1 && counts.otherSurface == 3, "surface breakdown")
  check(counts.wordEdits == 1 && counts.observableWords == 14 && counts.rateLabel == "7.1", "word edit rate")
  check(counts.observed == 7 && counts.attempts == 9, "coverage")
  let bytes = try! JSONEncoder().encode(counts)
  let saved = try! JSONDecoder().decode(FeedbackMeter.Totals.self, from: bytes)
  check(saved.punctuationOnly == 1 && saved.caseOnly == 1, "persisted")
  check(!String(decoding: bytes, as: UTF8.self).contains("Boston"), "no text retained")
}
testDailyEdits()
