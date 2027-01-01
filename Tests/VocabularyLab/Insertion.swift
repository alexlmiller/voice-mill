import Foundation

/// Use the production English counts. The benchmark terms are inputs and
/// expectations only, never supplied to the formatter as dictionary hints.
@main
struct InsertionProbe {
  static func main() throws {
    let names = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
      .split(separator: "\n").map(String.init)
    precondition(!names.isEmpty)
    let data = try Data(contentsOf: URL(fileURLWithPath: "Keyboard/English/context_model.bin"))
    let context = EnglishContext(data: data)!
    for depth in [FormattingDepth.faithful, .smartClean] {
      for (source, proposal) in [
        ("Because I can.", "BECAUSE I can."),
        ("Because I can.", "BeCause I can."),
        ("Meet in Boston.", "Meet in boston."),
        ("We use iPhone.", "We use Iphone."),
        ("We visited New Zealand.", "We visited new Zealand."),
      ] {
        if case .accepted = FormattingGuard.validate(
          input: source, proposal: proposal, depth: depth, rules: [], expandedSnippets: [], context: context
        ) { preconditionFailure("Changed protected casing") }
      }
      let rule = Rule(heard: "the project", intended: "New plans")
      for (rules, snippets) in [([rule], [String]()), ([Rule](), ["New plans"])] {
        if case .accepted = FormattingGuard.validate(
          input: "New plans today.", proposal: "new plans today.", depth: depth, rules: rules,
          expandedSnippets: snippets, context: context
        ) { preconditionFailure("Changed protected phrase") }
      }
      precondition(FormattingGuard.validate(
        input: "We went. Because I asked.", proposal: "We went because I asked.", depth: depth,
        rules: [], expandedSnippets: [], context: context
      ) == .accepted("We went because I asked."))
    }
    precondition(DictationCase.mayLower("Because", next: "I", context: nil))
    precondition(!DictationCase.mayLower("Newbridge", next: nil, context: nil))
    for (style, cursor) in [
      (StyleProfile.formalDefault, CursorContext(beforeCursor: "Meet in ")),
      (.veryCasualDefault, CursorContext()),
    ] {
      func polish(_ input: String, phrases: [String] = []) -> String {
        FormatterPipeline.applyStage4Polish(input, style: style, cursor: cursor,
                                            protectedPhrases: phrases, context: context)
      }
      let changed = names.filter { !polish($0 + " tomorrow.").hasPrefix($0) }
      print(style.tone, "changed", changed.count, "of", names.count)
      for opening in ["New plans", "Because I", "Thanks for", "Please send", "Sounds good", "Hey there"] {
        precondition(polish(opening + " today.").hasPrefix(opening.prefix(1).lowercased() + opening.dropFirst()))
      }
      precondition(polish("New plans today.", phrases: ["New plans"]).hasPrefix("New plans"))
      precondition(polish("New plans today.", phrases: ["New plan"]).hasPrefix("new plans"))
      precondition(polish("New plan.zip", phrases: ["New plan"]).hasPrefix("new plan.zip"))
      precondition(polish("Check.org").hasPrefix("Check.org"))
      precondition(polish("Newbridge tomorrow.").hasPrefix("Newbridge"))
    }
  }
}
