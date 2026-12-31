import Foundation

// Final English dictation only. Keep decimal parts as strings so versions,
// leading zeroes and trailing precision survive without floating-point rounding.
enum SpokenNumbers {
  private static let small = Dictionary(uniqueKeysWithValues:
    "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen"
      .split(separator: " ").enumerated().map { (String($0.element), $0.offset) })
  private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
                             "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
  private static let scales = [
    "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000, "trillion": 1_000_000_000_000,
  ]
  private static let units: Set<String> = [
    "seconds", "minutes", "hours", "days", "weeks", "months", "years", "dollars", "cents",
    "miles", "feet", "inches", "pounds", "grams", "kilograms", "meters", "kilometers",
    "megabytes", "gigabytes", "terabytes", "percentage",
  ]

  // Keep quotes, addresses, identifiers and existing numeric tokens intact.
  // Punctuation and newlines are tokens too, so a phrase cannot cross them.
  static let domainPattern = #"(?<![\p{L}\p{N}_-])(?:[\p{L}\p{N}-]+\.)+\p{L}{2,}(?![\p{L}\p{N}_-])"#
  private static let lexer = try! NSRegularExpression(
    pattern: #"(?i)“[^”]*”?|"[^"]*"?|\x60[^\x60]*\x60?|(?:https?://|www\.)\S+|[\p{L}\p{N}_.'’+-]+@[\w.-]+|\#(domainPattern)(?:[/?#]\S*)?|[0-9]+(?:\.[0-9]+)+|[\p{L}\p{N}_'’]+|[^ \t]"#)

  private struct Value {
    var digits: String
    var end: Int
  }

  private struct Phrase {
    let words: [String]
    let ranges: [NSRange]

    subscript(_ i: Int) -> String { words.indices.contains(i) ? words[i] : "" }

    func pair(_ i: Int) -> (amount: Int, end: Int)? {
      if let n = small[self[i]] { return (n, i + 1) }
      guard let base = tens[self[i]] else { return nil }
      var next = i + 1
      if self[next] == "-" {
        // Only "twenty-five" is a compound. Preserve "twenty - five".
        guard ranges.indices.contains(i + 2), NSMaxRange(ranges[i]) == ranges[next].location,
          NSMaxRange(ranges[next]) == ranges[i + 2].location else { return (base, next) }
        next += 1
      }
      if let unit = small[self[next]], (1...9).contains(unit) {
        return (base + unit, next + 1)
      }
      return (base, i + 1)
    }

    func group(_ i: Int) -> (amount: Int, end: Int)? {
      guard let first = pair(i) else { return nil }
      guard self[first.end] == "hundred", (1...9).contains(first.amount) else { return first }
      let end = first.end + 1
      // In "one hundred and two hundred", the two starts a new number.
      if let rest = pair(self[end] == "and" ? end + 1 : end), rest.amount > 0,
        self[rest.end] != "hundred" {
        return (100 * first.amount + rest.amount, rest.end)
      }
      return (100 * first.amount, end)
    }

    func integer(_ i: Int) -> Value? {
      if isDigits(self[i]) { return Value(digits: self[i], end: i + 1) }
      guard var part = group(i) else { return nil }
      // Only descending scales belong to the same number.
      var total = 0
      while part.amount > 0, let scale = scales[self[part.end]] {
        total += part.amount * scale
        let end = part.end + 1
        // Check the next scale before consuming its coefficient. Otherwise
        // "one thousand and two thousand" would become "1002 thousand".
        guard let rest = group(self[end] == "and" ? end + 1 : end), rest.amount > 0,
          (scales[self[rest.end]] ?? 1) < scale else {
          return Value(digits: String(total), end: end)
        }
        part = rest
      }
      return Value(digits: String(total + part.amount), end: part.end)
    }

    func number(_ i: Int) -> Value? {
      guard var value = integer(i) else { return nil }
      while self[value.end] == "point" {
        var next = value.end + 1
        var fraction = ""
        while true {
          let token = self[next]
          if token == "oh" { fraction += "0" }
          else if let digit = small[token], digit < 10 { fraction += String(digit) }
          else if isDigits(token), !token.contains(".") { fraction += token }
          else { break }
          next += 1
        }
        if fraction.isEmpty, let part = pair(next) {
          fraction = String(part.amount)
          next = part.end
        }
        guard !fraction.isEmpty else { break }
        value.digits += "." + fraction
        value.end = next
      }
      return value
    }

    func percentEnd(_ i: Int) -> Int? {
      if self[i] == "%" || self[i] == "percent" { return i + 1 }
      if self[i] == "per", self[i + 1] == "cent" { return i + 2 }
      return nil
    }

    func replacement(_ i: Int, _ n: Value) -> Value? {
      let prior = self[i - 1]
      let percent = percentEnd(n.end)
      let connector = percent ?? n.end
      let join = self[connector]
      if join == "to" || (prior == "between" && join == "and"),
        let upper = number(connector + 1), let end = percentEnd(upper.end)
      {
        let separator = prior == "from" || prior == "between" ? "% " + join + " " : "–"
        return Value(digits: n.digits + separator + upper.digits + "%", end: end)
      }
      if let percent { return Value(digits: n.digits + "%", end: percent) }
      // A number next to another group may be a year, time or identifier.
      // Avoid producing partial conversions such as "20 25" or "20 first".
      if pair(n.end) != nil || pair(i - 1) != nil || prior == "-" || self[n.end] == "-"
        || ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth"]
          .contains(self[n.end]) {
        return nil
      }
      // Leave ordinary small counts and idioms ("one of", "two things") in prose.
      guard n.digits.count > 1 || units.contains(self[n.end])
        || ["version", "chapter", "page", "number"].contains(prior)
      else { return nil }
      return n
    }
  }

  private static func isDigits(_ word: String) -> Bool {
    word.utf8.first.map { (48...57).contains($0) } == true
      && word.utf8.allSatisfy { (48...57).contains($0) || $0 == 46 }
  }

  // Dictionary edits use the same source offsets and take precedence. Never
  // parse a replacement again, even if the user chose to spell out a number.
  static func apply(_ text: String, preserving dictionary: [(NSRange, String)] = []) -> String {
    let source = text as NSString
    let ranges = lexer.matches(in: text, range: NSRange(location: 0, length: source.length)).map(\.range)
    let phrase = Phrase(words: ranges.map { source.substring(with: $0).lowercased() }, ranges: ranges)
    var edits = dictionary
    var i = 0
    while i < ranges.count {
      guard let n = phrase.number(i) else { i += 1; continue }
      let start = i
      i = n.end
      guard let result = phrase.replacement(start, n) else { continue }
      i = result.end
      let range = NSUnionRange(ranges[start], ranges[i - 1])
      if source.substring(with: range) != result.digits,
        !dictionary.contains(where: { NSIntersectionRange($0.0, range).length > 0 }) {
        edits.append((range, result.digits))
      }
    }
    guard !edits.isEmpty else { return text }
    let output = NSMutableString(string: text)
    for (range, target) in edits.sorted(by: { $0.0.location > $1.0.location }) {
      output.replaceCharacters(in: range, with: target)
    }
    return output as String
  }
}
