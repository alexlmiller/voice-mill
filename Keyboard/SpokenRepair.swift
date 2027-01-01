import Foundation

/// Resolve a single explicit revision at the end of a dictation. Both values
/// must fill the same slot. Never guess how much free-form speech to erase.
enum SpokenRepair {
  private static let cue = #"(?:actually,? make (?:it|that)|make (?:it|that)|wait,? no|sorry|I mean)"#
  private static let pivot = #",? \#(cue),? "#
  private static let day = #"(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)"#
  private static let amount = #"(?:[1-9]|1[0-2]|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)"#
  private static let time = #"(?:\#(amount)|(?:[1-9]|1[0-2]):[0-5][0-9])"#
  private static let unit = #"(?:boxes|bags|tickets|seats|chairs|copies|people|guests|tables|rooms)"#
  private static let plural = #"(?!one\b|1\b)\#(amount)"#

  private static let markers = expression(#"\b\#(cue)\b"#)
  // Leave literals, negations, ranges, and lists alone. "Wait, no" is
  // the one form of "no" that acts as an explicit correction cue.
  private static let unsafe = expression(
    #"[“”"‘`/@_#=\n\r]|(?:^| )['’]|['’](?:[ ,.!?]|$)"#
      + #"|\b(?:if|unless|otherwise|not|cannot|never|without|minus|negative|from|between|or)\b|n['’]t\b"#
      + #"|\b(?:say|says|said|type|write|literal|quote|code|address|version)\b"#
      + #"|(?<!wait )(?<!wait, )\bno\b|\b\#(day),? (?:and )?\#(day)\b"#)
  private static let rules: [(NSRegularExpression, String)] = [
    (expression(#"\b((?:at|by|for) )\#(time)\#(pivot)(\#(time))(?=(?: (?:am|pm|tomorrow|today))?[.!?]?$)"#),
      "$1$2"),
    (expression(#"(?:^|(?<= ))\#(day)\#(pivot)(\#(day))(?=[.!?]?$)"#), "$1"),
    // Keep the noun for an elliptical correction ("three boxes, make that
    // five"). Only plural quantities fit this template.
    (expression(
      #"\b((?:need|bring|buy|order|reserve|book|send) )\#(plural) (\#(unit))"#
        + #"\#(pivot)(\#(plural))(?: \2)?(?:,?( and \#(plural) \#(unit)))?(?=[.!?]?$)"#),
      "$1$3 $2$4"),
  ]

  private static func expression(_ pattern: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
  }

  static func apply(_ text: String) -> String {
    let range = NSRange(text.startIndex..., in: text)
    guard markers.numberOfMatches(in: text, range: range) == 1,
          unsafe.firstMatch(in: text, range: range) == nil else { return text }
    for (pattern, replacement) in rules {
      if let hit = pattern.firstMatch(in: text, range: range) {
        let value = pattern.replacementString(for: hit, in: text, offset: 0, template: replacement)
        return (text as NSString).replacingCharacters(in: hit.range, with: value)
      }
    }
    return text
  }
}
