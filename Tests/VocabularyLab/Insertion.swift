import Foundation

/// Test cursor polish independently of recognition. The proposed protection
/// only applies to a correctly cased complete phrase at the start of this input.
@main
struct InsertionProbe {
  static func protected(_ text: String, terms: [String]) -> Set<String> {
    let first = String(text.prefix(while: \.isLetter))
    guard !first.isEmpty, terms.contains(where: { term in
      guard text.hasPrefix(term) else { return false }
      let suffix = text.dropFirst(term.count)
      guard let next = suffix.first else { return true }
      return next.isWhitespace || (".,!?;:".contains(next) && (suffix.count == 1 || suffix.dropFirst().first?.isWhitespace == true))
    }) else { return [] }
    return [first.lowercased()]
  }

  static func main() throws {
    let names = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
      .split(separator: "\n").map(String.init)
    precondition(!names.isEmpty)
    for (input, expected) in [
      ("New York", true), ("New York today", true), ("New York.", true),
      ("New Yorktown", false), ("New project", false), ("New York-based", false),
      ("Because we left", false), ("New York's", false), ("New York.zip", false),
    ] {
      precondition(!protected(input, terms: ["New York"]).isEmpty == expected, input)
    }
    for (style, cursor) in [
      (StyleProfile.formalDefault, CursorContext(beforeCursor: "Meet in ")),
      (.veryCasualDefault, CursorContext()),
    ] {
      var changed = 0
      for name in names {
        let input = name + " tomorrow."
        let baseline = FormatterPipeline.applyStage4Polish(input, style: style, cursor: cursor)
        if !baseline.hasPrefix(name) { changed += 1 }
        let candidate = FormatterPipeline.applyStage4Polish(
          input, style: style, cursor: cursor, protectedTerms: protected(input, terms: names))
        precondition(candidate.hasPrefix(name), candidate)
      }
      let ordinary = "New plans for today."
      let result = FormatterPipeline.applyStage4Polish(
        ordinary, style: style, cursor: cursor, protectedTerms: protected(ordinary, terms: names))
      precondition(result.hasPrefix("new plans"))
      print(style.tone, "changed", changed, "of", names.count, "protected pass changed 0")
    }
  }
}
