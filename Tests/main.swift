import Foundation

func check(_ passed: Bool, _ message: String) {
  if !passed { fatalError(message) }
}
do {
  var settings = Preferences()
  let original = "Call Élodie at 5.\nNASA!"
  check(settings.dictationOutput(original) == original, "original casing by default")
  settings.lowercaseDictation = true
  check(settings.dictationOutput(original) == "call élodie at 5.\nnasa!", "lowercase drafts")
  let cleaned = Cleanup.apply("voice mill", rules: settings.rules)
  check(settings.dictationOutput(cleaned) == cleaned.lowercased(), "lowercase after replacements")
  settings.lowercaseDictation = false
  check(settings.dictationOutput(original) == original, "restore original casing")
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
for mode: PreviewMode? in [.parakeet, .apple, nil] {
  var choice = oldSettings
  choice.livePreview = mode
  let encoded = try! JSONEncoder().encode(choice)
  let saved = try! JSONDecoder().decode(Preferences.self, from: encoded)
  check(saved == choice && saved.rules == oldSettings.rules, "preview mode persistence")
}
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
