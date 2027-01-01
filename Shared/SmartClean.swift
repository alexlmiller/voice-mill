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

/// Sentence-initial capitals can also be names. Only relax the casing of
/// common words, using the same offline English counts on both platforms.
enum DictationCase {
  private static let alwaysKeep: Set<String> = [
    "i", "i'm", "i've", "i'll", "i'd",
    "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    "january", "february", "march", "april", "may", "june", "july", "august",
    "september", "october", "november", "december",
  ]

  static func mayLower(_ word: String, next: String?, context: EnglishContext?) -> Bool {
    guard word.first?.isUppercase == true, !word.dropFirst().contains(where: \.isUppercase) else { return false }
    let key = word.lowercased().replacingOccurrences(of: "’", with: "'")
    guard !alwaysKeep.contains(key) else { return false }
    // A common modifier can also start a name such as "New Zealand".
    if let next, next.first?.isUppercase == true,
      ["new", "north", "south", "east", "west", "great", "little", "old", "long", "big"].contains(key) {
      return false
    }
    guard let context else {
      return ["a", "an", "the", "and", "or", "but", "if", "because", "so", "we", "you",
              "they", "this", "that", "new", "hi", "hey", "hello", "thanks", "please"].contains(key)
    }
    // Roughly 50 occurrences per million in the bundled corpus. Less
    // frequent nouns can have a well-attested plural ("hotel", "hotels").
    guard let count = context.unigramLogCount(key) else { return false }
    return count >= log(1_500)
      || (!key.hasSuffix("s") && (context.unigramLogCount(key + "s") ?? 0) >= log(100))
  }
}
