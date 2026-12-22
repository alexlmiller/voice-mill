import Foundation

@main
struct FormatTrialTests {
  static func main() async throws {
    typealias Trial = FormatTrial
    let data = try Data(contentsOf: URL(fileURLWithPath: "Keyboard/English/context_model.bin"))
    guard let context = EnglishContext(data: data) else { fatalError("Missing context") }
    for text in ["", "Come back now.", "That costs 5 dollars.", "Use iOS on your phone.",
                 "Call on Monday.\n\nThank you.", "This is Voice Mill.", "This is Voice  Mill.",
                 "Visit https://example.org right now.", "Do not change the number 12.30.",
                 "Can you\nread this.", "We have a plan...", String(repeating: "word ", count: 180) + "end"] {
      precondition((try? Trial.parse(text)) == nil, text)
    }
    precondition((try? Trial.parse("A word is " + String(repeating: "x", count: 46))) == nil)
    precondition((try? Trial.parse("We have it now."))?.count == 4)
    let raw = "They had the other. Things we needed on the shelf."
    let original = try Trial.parse(raw)
    let fixed = "They had the other things we needed on the shelf."
    let votes = Trial.project(fixed, source: original)!
    let repaired = Trial.apply(original, votes: votes.marks, gaps: [], context: context)
    precondition(repaired.joins == 1 && repaired.text == fixed)
    precondition(Trial.apply(original, votes: votes.marks, gaps: [], context: nil).text == raw)
    precondition(Trial.apply(original, votes: votes.marks, gaps: [3], context: context).joins == 0)
    let protected = "The lid is on the pan. Tilt it a bit."
    let lid = try Trial.parse(protected)
    precondition(Trial.apply(lid, votes: lid.map { _ in "" }, gaps: [], context: context).text == protected)
    let source = try Trial.parse("Are you ready? We can leave now So let us go.")
    for proposal in ["Are you ready? We can leave now. So let us leave.",
                     "Are you ready? We can go now. So let us go.",
                     "Are you ready? We can leave now.\n\nSo let us go.",
                     "Are you ready? We can leave now. So let us go again.",
                     "Are you ready? We can leave now. So let us.",
                     "Are you ready? We can leave now. Let us go so."] {
      precondition(Trial.project(proposal, source: source) == nil)
    }
    let projected = Trial.project("ARE YOU READY.\n\nWe can leave now. So let us go!", source: source)!
    let result = Trial.apply(source, votes: projected.marks, gaps: projected.gaps, context: context)
    precondition(result.text == "Are you ready?\n\nWe can leave now. So let us go.")
    precondition(result.stops == 1 && result.paragraphs == 1)
    // The paragraph-only rendering keeps the original lack of a stop
    // after "now". The combined result adds both edits.
    var variants = Trial.Breakdown(
      sentences: Trial.apply(source, votes: projected.marks, gaps: [], context: context), ms: 14)
    variants.combined.edgeAccepted = true
    variants.applyParagraphs("Are you ready?\n\nWe can leave now. So let us go.", source: source,
                             marks: projected.marks, context: context)
    precondition(variants.sentenceText == "Are you ready? We can leave now. So let us go.")
    precondition(variants.paragraphText == "Are you ready?\n\nWe can leave now So let us go.")
    precondition(variants.combined.text == result.text && variants.combined.edgeAccepted)
    precondition(variants.combined.apple == .complete && variants.combined.paragraphs == 1)
    var veto = Trial.Breakdown(sentences: repaired, ms: 2)
    veto.applyParagraphs("They had the other.\n\nThings we needed on the shelf.", source: original,
                         marks: votes.marks, context: context)
    precondition(veto.sentenceJoins == 1 && veto.combined.joins == 0)
    precondition(veto.combined.text == veto.paragraphText && veto.sentenceText == fixed)
    var rejected = Trial.Breakdown(sentences: repaired, ms: 5)
    rejected.applyParagraphs("Changed the words.", source: original, marks: votes.marks, context: context)
    precondition(rejected.paragraphText == nil && rejected.combined.text == fixed && rejected.combined.apple == .rejected)
    let always = "Please bring it Friday when I leave!"
    let keep = try Trial.parse(always)
    let marks = Trial.project("Please bring it. Friday when. I leave.", source: keep)!
    precondition(Trial.apply(keep, votes: marks.marks, gaps: [], context: context).text == always)
    let old = try JSONDecoder().decode(Preferences.self, from: Data(
      #"{"tracking":true,"interruptPlayback":true,"rules":[]}"#.utf8))
    precondition(old.compareFormatting == nil)
    var stats = Metrics()
    stats.formatting = FormatCounts(comparisons: 1, joins: 1, times: [10])
    let previous = try JSONDecoder().decode(Metrics.self, from: JSONEncoder().encode(stats))
    precondition(previous.formatting?.comparisons == 1 && previous.formatting?.skippedInputs == nil)
    precondition(!stats.report.contains("shelf") && stats.report.contains("comparisons"))
    let short = try await Trial.compare(raw)
    precondition(short.apple == .short && short.text == raw && short.edgeAccepted == false)
    for (input, reason) in [
      ("We will meet at 3 tomorrow.", Trial.InputIssue.numbers),
      ("Hello there   ", .short), ("They have it.\nSo we left.", .lines),
      ("We use iOS today.", .casing), ("Go to example.org now.", .formatting),
      (String(repeating: "apple ", count: 181), .long)
    ] {
      do {
        _ = try await Trial.compare(input)
        fatalError("Accepted protected input")
      } catch let issue as Trial.InputIssue {
        precondition(issue == reason)
      }
    }
    for gap in [" ", "  ", "\t", "\u{a0}"] {
      let pasted = "\n " + raw.replacingOccurrences(of: " ", with: gap) + "  \r\n"
      let parsed = try Trial.parse(pasted)
      precondition(Trial.render(parsed, breaks: []) == pasted)
      let joined = Trial.apply(parsed, votes: votes.marks, gaps: [], context: context)
      precondition(joined.text == "\n " + fixed.replacingOccurrences(of: " ", with: gap) + "  \r\n")
    }
    let cancel = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await Trial.compare(raw)
    }
    do {
      _ = try await cancel.value
      fatalError("Cancelled work completed")
    } catch is CancellationError {}
    print("Formatting guards, context, projection, upgrade and counts passed")
    if CommandLine.arguments.contains("--local-model") {
      let demo = "We went to the shop. " + raw + " We brought them home and put them on the table. Would you like to meet tomorrow for lunch? There is a new cafe nearby that I would like to try."
      let proposal = try await Trial.compare(demo)
      let parsed = try Trial.parse(demo)
      print("Local check", proposal.apple, proposal.joins, proposal.stops, proposal.paragraphs)
      precondition(Trial.project(proposal.text.replacingOccurrences(of: "\n\n", with: " "),
                                 source: parsed) != nil)
    }
  }
}
