import Foundation

/// Runs once on the assembled transcript, before cursor-specific edits.
enum SmartClean {
  // Only discard a false start when the speaker explicitly rejects it and
  // repeats the same frame. Keep the speaker's second wording verbatim.
  private static let appointment = try! NSRegularExpression(pattern:
    #"(?i)^((?:(?:okay|alright|so)[, ]+){0,2})I want to (?:head|go) to (the [a-z]+) at (?:[1-9]|1[0-2]) o['’]clock (today|tomorrow)[.,] (?:and then )?actually,? no,? (I want to (?:head|go) to \2 at (?:[1-9]|1[0-2]) o['’]clock \3\b)"#)
  private static let restart = try! NSRegularExpression(pattern:
    #"((?:I was|We were) (?:talking|speaking) to [A-Z][a-z]+ and )([A-Z][a-z]+) about[.,]? [Ss]orry,? not \2[, ]+([A-Z][a-z]+)\. \1\3 about\b"#)
  private static let period = try! NSRegularExpression(pattern:
    #"(?i)\b((?:over|you|back|again|it|this|that|them) (?:earlier|yesterday|tomorrow|soon|later|now)) period\. (?=next\b|then\b|please\b|thanks\b)"#)

  static func hasRestart(_ text: String) -> Bool {
    let range = NSRange(text.startIndex..., in: text)
    return appointment.firstMatch(in: text, range: range) != nil || restart.firstMatch(in: text, range: range) != nil
  }

  static func apply(_ text: String, lists: Bool = true, paragraphs: Bool = true) -> String {
    guard !text.contains(/["“”‘`@_\/\\]|(?:^|\s)['’](?!cause\b)|['’](?:\s|$)/) else { return text }
    // A long pause can separate a completed list from a closing thought.
    // Preserve explicit line breaks within each paragraph.
    return text.components(separatedBy: "\n\n").map { part in
      guard !part.contains(where: \.isNewline), !part.contains(/^\s*(?:[-*•]|\d+[.)])\s/) else { return part }
      return formatParagraph(part, lists: lists, paragraphs: paragraphs)
    }.joined(separator: "\n\n")
  }

  private static func formatParagraph(_ text: String, lists: Bool, paragraphs: Bool) -> String {
    var result = text
    for (pattern, replacement) in [(appointment, "$1$4"), (restart, "$1$3 about"), (period, "$1. ")] {
      result = pattern.stringByReplacingMatches(
        in: result, range: NSRange(result.startIndex..., in: result), withTemplate: replacement)
    }
    result = SmartProse.apply(result, paragraphs: false)
    if lists { result = SmartLists.apply(result) }
    return paragraphs ? SmartProse.apply(result, paragraphs: true) : result
  }
}
