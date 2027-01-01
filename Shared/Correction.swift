import Foundation

struct Rule: Codable, Equatable, Identifiable, Sendable {
  var id = UUID()
  var heard: String
  var intended: String
  var pronunciation: String?

  init(id: UUID = UUID(), heard: String, intended: String, pronunciation: String? = nil) {
    self.id = id
    self.heard = heard
    self.intended = intended
    self.pronunciation = pronunciation
  }

  private enum CodingKeys: String, CodingKey {
    case id, heard, intended, pronunciation
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
    heard = try container.decode(String.self, forKey: .heard)
    intended = try container.decode(String.self, forKey: .intended)
    pronunciation = try container.decodeIfPresent(String.self, forKey: .pronunciation)
  }

  /// Normalized case-insensitive key used for rule deduplication across devices.
  var normalizedHeardKey: String {
    heard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  /// Returns a whitespace-trimmed copy, or `nil` if either `heard` or `intended` is empty.
  func normalized() -> Rule? {
    let trimmedHeard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedIntended = intended.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedHeard.isEmpty, !trimmedIntended.isEmpty else { return nil }
    let trimmedPron = pronunciation?.trimmingCharacters(in: .whitespacesAndNewlines)
    return Rule(
      id: id,
      heard: trimmedHeard,
      intended: trimmedIntended,
      pronunciation: (trimmedPron?.isEmpty == false) ? trimmedPron : nil
    )
  }

  /// Deduplicates rules case-insensitively by normalized `heard` phrase.
  /// Preserves order of first appearance; when duplicates occur, the later entry wins.
  static func deduplicated(_ rules: [Rule]) -> [Rule] {
    var result: [Rule] = []
    var indexByKey: [String: Int] = [:]
    for rule in rules {
      guard let clean = rule.normalized() else { continue }
      let key = clean.normalizedHeardKey
      if let existingIndex = indexByKey[key] {
        result[existingIndex] = clean
      } else {
        indexByKey[key] = result.count
        result.append(clean)
      }
    }
    return result
  }

  /// Merges `incoming` rules into `existing` with case-insensitive deduplication.
  /// Matching keys update in place (preserving existing ID); new keys are appended.
  static func merged(existing: [Rule], incoming: [Rule]) -> (rules: [Rule], added: Int, updated: Int) {
    var result = deduplicated(existing)
    var indexByKey: [String: Int] = [:]
    for (idx, rule) in result.enumerated() {
      indexByKey[rule.normalizedHeardKey] = idx
    }
    var added = 0
    var updated = 0
    for rule in deduplicated(incoming) {
      let key = rule.normalizedHeardKey
      if let existingIndex = indexByKey[key] {
        var replacement = rule
        replacement.id = result[existingIndex].id
        if result[existingIndex] != replacement {
          result[existingIndex] = replacement
          updated += 1
        }
      } else {
        indexByKey[key] = result.count
        result.append(rule)
        added += 1
      }
    }
    return (result, added, updated)
  }

  private struct TransferEnvelope: Codable {
    var version: Int
    var rules: [Rule]
  }

  /// Encodes deduplicated rules as portable UTF-8 JSON for cross-device backup/import.
  static func encodeJSON(_ rules: [Rule]) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(TransferEnvelope(version: 1, rules: deduplicated(rules)))
  }

  /// Decodes rules from either the versioned `{ "version": 1, "rules": [...] }` envelope
  /// or a bare JSON array `[Rule]`, normalizing and deduplicating entries.
  static func decodeJSON(_ data: Data) throws -> [Rule] {
    let decoder = JSONDecoder()
    if let envelope = try? decoder.decode(TransferEnvelope.self, from: data) {
      return deduplicated(envelope.rules)
    }
    let bare = try decoder.decode([Rule].self, from: data)
    return deduplicated(bare)
  }
}

enum Cleanup {
  /// Leave identifiers and mixed-case words such as iPad intact.
  static func capitalizingStart(_ text: String) -> String {
    let token = text.prefix(while: { !$0.isWhitespace })
    guard token.first?.isLowercase == true, !token.dropFirst().contains(where: \.isUppercase),
          !token.contains(where: { "_/@".contains($0) }) else { return text }
    return text.prefix(1).uppercased() + text.dropFirst()
  }

  private static let domain = try! NSRegularExpression(pattern: SpokenNumbers.domainPattern)

  // Never replace just part of a domain. A dictionary rule naming the whole
  // domain still applies. Check offsets in the current pass's source text.
  private static func editableMatches(_ expression: NSRegularExpression, in text: String)
    -> [NSTextCheckingResult]
  {
    let full = NSRange(text.startIndex..., in: text)
    let matches = expression.matches(in: text, range: full)
    guard !matches.isEmpty, text.utf8.contains(46) else { return matches }
    let domains = domain.matches(in: text, range: full)
    guard !domains.isEmpty else { return matches }
    return matches.filter { hit in
      !domains.contains { address in
        let overlap = NSIntersectionRange(hit.range, address.range).length
        return overlap > 0 && overlap < address.range.length
      }
    }
  }

  static func apply(_ raw: String, rules: [Rule]) -> String {
    var draft = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    draft = commands(removingFillers(draft))
    if draft.range(of: #"[“”"\x60]|://"#, options: .regularExpression) == nil {
      draft = draft.replacing(
        /(?i)\b((?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday) at )([1-9]|1[0-2])\.([0-5]\d)(?=[.!?,]?(?:$| +[ap]\.?m\.?(?: |$)))/
      ) {
        String($0.1) + $0.2 + ":" + $0.3
      }
    }
    // Longest literal phrase first. Never run a new rule over a previous replacement.
    let entries = rules.filter { !$0.heard.isEmpty && !$0.intended.isEmpty }
      .sorted { $0.heard.count > $1.heard.count }
    guard !entries.isEmpty else { return SpokenNumbers.apply(draft) }
    let pattern = entries.map { NSRegularExpression.escapedPattern(for: $0.heard) }.joined(
      separator: "|")
    guard
      let rx = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_])(?:"# + pattern + #")(?![\p{L}\p{N}_])"#,
        options: .caseInsensitive)
    else { return SpokenNumbers.apply(draft) }
    let source = draft as NSString
    var edits = [(NSRange, String)]()
    for hit in editableMatches(rx, in: draft) {
      let phrase = source.substring(with: hit.range)
      if let rule = entries.first(where: { $0.heard.caseInsensitiveCompare(phrase) == .orderedSame }
      ) {
        edits.append((hit.range, rule.intended))
      }
    }
    // An explicit pronunciation opts in to conservative English spelling
    // variants and split syllables. Exact matches always take precedence.
    var aliases = [String: Set<String>]()
    for rule in entries {
      if let alias = rule.pronunciation, let key = sound(alias) {
        aliases[key, default: []].insert(rule.intended)
      }
    }
    if !aliases.isEmpty,
      let token = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_'’@/-])[A-Za-z]+(?![\p{L}\p{N}_'’@/-])"#)
    {
      let words = editableMatches(token, in: draft).map(\.range)
      var i = 0
      while i < words.count {
        var winner: (NSRange, String, Int)?
        for j in i..<min(i + 4, words.count) {
          if j > i
            && (words[j].location != NSMaxRange(words[j - 1]) + 1
              || source.character(at: words[j].location - 1) != 32)
          {
            break
          }
          let range = NSUnionRange(words[i], words[j])
          if edits.contains(where: { NSIntersectionRange($0.0, range).length > 0 }) { break }
          let spelling = source.substring(with: range)
          if let key = sound(spelling), let choices = aliases[key], choices.count == 1,
            let target = choices.first,
            !entries.contains(where: {
              $0.intended.caseInsensitiveCompare(spelling) == .orderedSame
            })
          {
            winner = (range, target, j)
          }
        }
        if let (range, target, j) = winner {
          edits.append((range, target))
          i = j
        }
        i += 1
      }
    }
    return SpokenNumbers.apply(draft, preserving: edits)
  }
  // Handle only unquoted tokens. Describing a command or a filler stays literal.
  private static func literal(_ left: String) -> Bool {
    let last = left.suffix(120).lowercased()
    let lead = last.split(whereSeparator: { $0.isWhitespace || ",:".contains($0) }).last
    if let lead,
      [
        "say", "says", "said", "saying", "spell", "spelling", "type", "typed", "means", "word",
        "words", "letter", "called", "phrase", "wrote", "command", "literal", "include", "remove",
        "write",
      ].contains(String(lead))
    {
      return true
    }
    return left.filter({ "“”\"\u{60}".contains($0) }).count % 2 == 1
  }
  private static let fillerPattern = try? NSRegularExpression(
    pattern: #"(?i)(?<![\p{L}\p{N}_’'/@.-])(?:um+|uh+)(?![\p{L}\p{N}_’'/@-])"#)
  private static func removingFillers(_ input: String) -> String {
    guard let rx = fillerPattern else { return input }
    var result = input
    for hit in editableMatches(rx, in: input).reversed() {
      guard let range = Range(hit.range, in: result) else { continue }
      var left = String(result[..<range.lowerBound])
      var right = String(result[range.upperBound...])
      guard !literal(left) else { continue }
      while left.last == " " { left.removeLast() }
      let comma = right.first == ","
      if comma { right.removeFirst() }
      while right.first == " " { right.removeFirst() }
      if left.hasSuffix(","), comma || right.first.map({ ".!?".contains($0) }) == true {
        left.removeLast()
      }
      if left.isEmpty || left.last.map({ ".!?\n".contains($0) }) == true {
        if right.first.map({ ".!?".contains($0) }) == true {
          right.removeFirst()
          while right.first == " " { right.removeFirst() }
        }
        right = capitalizingStart(right)
      }
      let gap =
        !left.isEmpty && !left.hasSuffix("\n")
        && right.first.map({ !".!?,;:\n".contains($0) }) == true
      result = left + (gap ? " " : "") + right
    }
    return result
  }
  private static let breakPattern = try? NSRegularExpression(
    pattern:
      #"(?i)(?<![\p{L}\p{N}_'’/-])(?:period[.,!?]?[ \t]+)?new[ \t]+(?:paragraph|line)\b(?:[.,!?]?[ \t]+new[ \t]+(?:paragraph|line)\b)*[.,]?"#
  )
  private static func commands(_ input: String) -> String {
    guard let rx = breakPattern else { return input }
    var output = input
    for hit in editableMatches(rx, in: input).reversed() {
      guard let range = Range(hit.range, in: output) else { continue }
      var left = String(output[..<range.lowerBound])
      var right = String(output[range.upperBound...])
      guard !literal(left) else { continue }
      let command = output[range].lowercased()
      let period = command.hasPrefix("period")
      let breaks =
        command.contains("paragraph") || command.components(separatedBy: "new").count > 2
        ? "\n\n" : "\n"
      while left.last == " " { left.removeLast() }
      let prior = left.lowercased().split(whereSeparator: \.isWhitespace).last
      if !period, let prior,
        [
          "a", "the", "this", "each", "my", "your", "another", "that", "of", "our", "every", "in",
          "his", "her", "their", "one", "insert", "start", "add", "use",
        ].contains(prior)
      {
        continue
      }
      if left.last == "," { left.removeLast() }
      if period && left.last.map({ !".!?".contains($0) }) == true { left += "." }
      while right.first == " " { right.removeFirst() }
      if breaks == "\n\n" || left.last.map({ ".!?".contains($0) }) == true {
        right = capitalizingStart(right)
      }
      output = left + breaks + right
    }
    return output
  }
  private static func sound(_ phrase: String) -> String? {
    guard (4...48).contains(phrase.count),
      phrase.allSatisfy({ $0 == " " || ($0.isASCII && $0.isLetter) })
    else { return nil }
    var key = phrase.lowercased().replacingOccurrences(of: " ", with: "")
    guard key.count >= 4 else { return nil }
    for (from, to) in [
      ("ph", "f"), ("ck", "k"), ("ew", "u"), ("oo", "u"), ("ee", "i"), ("ie", "i"),
    ] {
      key = key.replacingOccurrences(of: from, with: to)
    }
    return key
  }
}

// The surrounding context is never kept. Hash a small boundary on each side using
// Swift's process-local random seed. An uncertain or partial match ends observation.
struct Boundary: Equatable {
  let field: UUID
  let left: Int
  let right: Int
  let selection: Int
  init(field: UUID, before: String, after: String, selected: String = "") {
    self.field = field
    left = String(before.suffix(16)).hashValue
    right = String(after.prefix(16)).hashValue
    selection = selected.hashValue
  }
}

struct Correction {
  let field: UUID
  let original: String
  private let edge: Boundary
  private(set) var revised: String
  private(set) var confirmed = false
  private var repairingEnd = false
  private var needsCheck = false

  init(field: UUID, before: String, after: String, inserted: String) {
    self.field = field
    original = inserted
    revised = inserted
    edge = Boundary(field: field, before: before, after: after)
  }

  // Match the entire expected span across both sides of the cursor, including
  // selected text. Do not infer replacements from arbitrary host updates.
  mutating func position(field: UUID?, before: String, selected: String, after: String) -> Range<
    Int
  >? {
    guard self.field == field, !revised.isEmpty, revised.count <= 1024,
      selected.count <= revised.count
    else { return nil }
    let context = String(before.suffix(revised.count + 16))
    let tail = String(after.prefix(revised.count + 16))
    let text = context + selected + tail
    let cursor = context.count
    guard text.count >= revised.count, text.count == cursor + selected.count + tail.count else {
      return nil
    }
    var match: Range<Int>?
    var from = text.startIndex
    while from < text.endIndex,
      let range = text.range(of: revised, options: .literal, range: from..<text.endIndex)
    {
      let offset = cursor - text.distance(from: text.startIndex, to: range.lowerBound)
      if offset >= 0, offset + selected.count <= revised.count,
        edge
          == Boundary(
            field: self.field, before: String(text[..<range.lowerBound]),
            after: String(text[range.upperBound...]))
      {
        if match != nil { return nil }
        match = offset..<(offset + selected.count)
      }
      from = text.index(after: range.lowerBound)
    }
    if match != nil {
      confirmed = true
      needsCheck = false
    }
    return match
  }

  enum Edit { case tracked, continuation, discarded, lost }
  mutating func change(_ range: Range<Int>, to replacement: String) -> Edit {
    guard confirmed, !needsCheck, range.lowerBound >= 0, range.upperBound <= revised.count else {
      return .lost
    }
    if range.isEmpty && range.lowerBound == revised.count && !repairingEnd { return .continuation }
    if range.isEmpty && range.lowerBound == 0 { return .lost }
    if range.upperBound == revised.count { repairingEnd = true }
    let start = revised.index(revised.startIndex, offsetBy: range.lowerBound)
    let end = revised.index(start, offsetBy: range.count)
    revised.replaceSubrange(start..<end, with: replacement)
    needsCheck = true
    return revised.isEmpty ? .discarded : .tracked
  }

  var observation: FeedbackMeter.Observation {
    guard confirmed, !needsCheck else { return .lost }
    return .bounded(inserted: original, revised: revised)
  }
}
