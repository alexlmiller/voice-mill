import Foundation

/// Desktop spoken commands, snippet expansion, and deterministic enumeration list formatting.
/// Always preserves Voice Mill's literal-context protection so discussing punctuation or commands
/// in prose never mutates spoken words.
enum SpokenCommands {
  struct Stage1Output: Sendable {
    var text: String
    /// Ranges of snippet expansions or dictionary targets that downstream passes should protect.
    var expandedSnippets: [String]
  }

  /// Apply Stage 1 deterministic cleanup:
  /// 1. Base Voice Mill cleanup (`um`/`uh`, `new paragraph`/`new line`, Dictionary rules, SpokenNumbers)
  /// 2. Optional `scratch that` self-cancel command
  /// 3. Desktop spoken commands (`bullet point`, `question mark`, `exclamation point`, `semicolon`, `em dash`, etc.)
  /// 4. Snippet voice shortcuts (longest trigger first)
  static func apply(
    _ raw: String,
    rules: [Rule],
    snippets: [VoiceSnippet] = [],
    enableScratchThat: Bool = true
  ) -> Stage1Output {
    var text = Cleanup.apply(raw, rules: rules)
    text = collapseAccidentalRepeats(text)
    if enableScratchThat {
      text = applyScratchThat(text)
    }
    text = applyBulletCommands(text)
    text = applyPunctuationCommands(text)
    let (expanded, matchedSnippets) = applySnippets(text, snippets: snippets)
    return Stage1Output(text: expanded.trimmingCharacters(in: .whitespaces), expandedSnippets: matchedSnippets)
  }

  /// Collapse accidental spoken word stutters ("we we should" -> "we should", "I, I think" -> "I think")
  /// while preserving legitimate English doubles ("that that", "had had", "is is", "do do").
  private static func collapseAccidentalRepeats(_ input: String) -> String {
    let validDoubles: Set<String> = ["that", "had", "is", "do", "can", "will", "her", "in", "very", "really", "so", "ha", "no", "never", "yes", "please", "more"]
    guard
      let rx = try? NSRegularExpression(
        pattern: #"(?i)\b([A-Za-z]+)(?:,\s+|\s+)\1\b"#)
    else { return input }
    var output = input
    for match in rx.matches(in: input, range: NSRange(input.startIndex..., in: input)).reversed() {
      guard let fullRange = Range(match.range, in: output),
        let wordRange = Range(match.range(at: 1), in: output)
      else { continue }
      let word = String(output[wordRange])
      guard !validDoubles.contains(word.lowercased()) else { continue }
      let left = String(output[..<fullRange.lowerBound])
      guard !isLiteralContext(left) else { continue }
      output.replaceSubrange(fullRange, with: word)
    }
    return output
  }

  private static func isLiteralContext(_ left: String) -> Bool {
    let tail = left.suffix(120).lowercased()
    let lead = tail.split(whereSeparator: { $0.isWhitespace || ",:".contains($0) }).last
    if let lead,
      [
        "say", "says", "said", "saying", "spell", "spelling", "type", "typed", "means", "word",
        "words", "letter", "called", "phrase", "wrote", "command", "literal", "include", "remove",
        "write", "a", "an", "the", "that", "this", "my", "your", "each", "every", "with", "without",
      ].contains(String(lead))
    {
      return true
    }
    return left.filter({ "“”\"\u{60}".contains($0) }).count % 2 == 1
  }

  private static func applyScratchThat(_ input: String) -> String {
    guard
      let rx = try? NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\p{N}_'’/-])scratch[ \t]+that[.,!?]?"#)
    else { return input }
    var text = input
    while let match = rx.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      let range = Range(match.range, in: text)
    {
      let left = String(text[..<range.lowerBound])
      if isLiteralContext(left) { break }
      let right = String(text[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
      // Drop back to the previous sentence terminal or newline in `left`.
      var trimmedLeft = left.trimmingCharacters(in: CharacterSet(charactersIn: " \t,"))
      if let lastTerminal = trimmedLeft.lastIndex(where: { ".!?\n".contains($0) }) {
        // If trimmedLeft ended with a terminal immediately before "scratch that", remove that sentence too.
        if lastTerminal == trimmedLeft.index(before: trimmedLeft.endIndex) {
          let beforeEnd = trimmedLeft[..<lastTerminal]
          if let priorTerminal = beforeEnd.lastIndex(where: { ".!?\n".contains($0) }) {
            trimmedLeft = String(beforeEnd[...priorTerminal])
          } else {
            trimmedLeft = ""
          }
        } else {
          trimmedLeft = String(trimmedLeft[...lastTerminal])
        }
      } else {
        trimmedLeft = ""
      }
      let joiner: String
      if trimmedLeft.isEmpty || right.isEmpty || trimmedLeft.hasSuffix("\n") {
        joiner = ""
      } else {
        joiner = " "
      }
      var nextRight = right
      if !nextRight.isEmpty && (trimmedLeft.isEmpty || trimmedLeft.last.map({ ".!?\n".contains($0) }) == true) {
        nextRight = nextRight.prefix(1).uppercased() + nextRight.dropFirst()
      }
      text = trimmedLeft + joiner + nextRight
    }
    return text
  }

  static func applyBulletCommands(_ input: String) -> String {
    guard
      let rx = try? NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\p{N}_'’/-])(?:(?:new|next)[ \t]+bullet(?:[ \t]+point)?|bullet[ \t]+point)\b[.,!?:]?"#)
    else { return input }
    var output = input
    for match in rx.matches(in: input, range: NSRange(input.startIndex..., in: input)).reversed() {
      guard let range = Range(match.range, in: output) else { continue }
      var left = String(output[..<range.lowerBound])
      var right = String(output[range.upperBound...])
      guard !isLiteralContext(left) else { continue }
      while left.last == " " || left.last == "\t" { left.removeLast() }
      if left.last == "," { left.removeLast() }
      while right.first == " " || right.first == "\t" { right.removeFirst() }
      if !right.isEmpty {
        right = right.prefix(1).uppercased() + right.dropFirst()
      }
      let prefix = left.isEmpty ? "- " : (left.hasSuffix("\n") ? "- " : "\n- ")
      output = left + prefix + right
    }
    return output
  }

  private static func applyPunctuationCommands(_ input: String) -> String {
    let specs: [(pattern: String, replacement: String, capitalizeNext: Bool, spaceBefore: Bool, spaceAfter: Bool)] = [
      (#"(?i)(?<![\p{L}\p{N}_'’/-])question[ \t]+mark[.,!?]?"#, "?", true, false, true),
      (#"(?i)(?<![\p{L}\p{N}_'’/-])exclamation[ \t]+(?:point|mark)[.,!?]?"#, "!", true, false, true),
      (#"(?i)(?<![\p{L}\p{N}_'’/-])semicolon[.,!?]?"#, ";", false, false, true),
      (#"(?i)(?<![\p{L}\p{N}_'’/-])em[ \t]+dash[.,!?]?"#, " — ", false, false, false),
      (#"(?i)(?<![\p{L}\p{N}_'’/-])en[ \t]+dash[.,!?]?"#, " – ", false, false, false),
    ]
    var output = input
    for spec in specs {
      guard let rx = try? NSRegularExpression(pattern: spec.pattern) else { continue }
      let matches = rx.matches(in: output, range: NSRange(output.startIndex..., in: output))
      for match in matches.reversed() {
        guard let range = Range(match.range, in: output) else { continue }
        var left = String(output[..<range.lowerBound])
        var right = String(output[range.upperBound...])
        guard !isLiteralContext(left) else { continue }
        while left.last == " " || left.last == "\t" { left.removeLast() }
        if !spec.spaceBefore, let last = left.last, ".,".contains(last) {
          left.removeLast()
        }
        while right.first == " " || right.first == "\t" { right.removeFirst() }
        if spec.capitalizeNext, !right.isEmpty {
          right = right.prefix(1).uppercased() + right.dropFirst()
        }
        let trailingSpace = (spec.spaceAfter && !right.isEmpty && !right.hasPrefix("\n")) ? " " : ""
        output = left + spec.replacement + trailingSpace + right
      }
    }
    return output
  }

  private static func applySnippets(
    _ input: String,
    snippets: [VoiceSnippet]
  ) -> (String, [String]) {
    let active = snippets
      .map { VoiceSnippet(id: $0.id, trigger: $0.trigger.trimmingCharacters(in: .whitespacesAndNewlines), expansion: $0.expansion) }
      .filter { !$0.trigger.isEmpty && !$0.expansion.isEmpty }
      .sorted { $0.trigger.count > $1.trigger.count }
    guard !active.isEmpty else { return (input, []) }
    let pattern = active.map { NSRegularExpression.escapedPattern(for: $0.trigger) }.joined(separator: "|")
    guard
      let rx = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_])(?:"# + pattern + #")(?![\p{L}\p{N}_])"#,
        options: .caseInsensitive)
    else { return (input, []) }

    let source = input as NSString
    let matches = rx.matches(in: input, range: NSRange(location: 0, length: source.length))
    guard !matches.isEmpty else { return (input, []) }
    let mutable = NSMutableString(string: input)
    var expansions = [String]()
    for match in matches.reversed() {
      let phrase = source.substring(with: match.range)
      guard let snippet = active.first(where: { $0.trigger.caseInsensitiveCompare(phrase) == .orderedSame }) else {
        continue
      }
      mutable.replaceCharacters(in: match.range, with: snippet.expansion)
      expansions.append(snippet.expansion)
    }
    return (mutable as String, expansions)
  }

  /// Deterministic fallback list structuring for explicit spoken enumerations
  /// ("First, ... Second, ... Third, ..." or "Number one, ... Number two, ...").
  /// Used when Stage 3 is skipped or unavailable and `style.autoLists == true`.
  static func formatSpokenEnumerations(_ text: String) -> String {
    guard !text.contains("\n- "), !text.contains("\n1. ") else { return text }
    let ordinals = [
      ("first", 1), ("second", 2), ("third", 3), ("fourth", 4), ("fifth", 5),
    ]
    let numbers = [
      ("number one", 1), ("number two", 2), ("number three", 3), ("number four", 4), ("number five", 5),
    ]
    for sequence in [numbers, ordinals] {
      if let formatted = splitEnumeration(text, markers: sequence) {
        return formatted
      }
    }
    return text
  }

  private static func splitEnumeration(_ text: String, markers: [(String, Int)]) -> String? {
    var positions = [(index: Int, range: Range<String.Index>)]()
    var searchStart = text.startIndex
    for (marker, number) in markers {
      let pattern = #"(?i)(?:^|(?<=[.!?:]\s))"# + NSRegularExpression.escapedPattern(for: marker) + #"(?:,|[:])?\s+"#
      guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
      let nsRange = NSRange(searchStart..<text.endIndex, in: text)
      guard let match = rx.firstMatch(in: text, range: nsRange),
        let range = Range(match.range, in: text)
      else {
        break
      }
      positions.append((number, range))
      searchStart = range.upperBound
    }
    // Require at least 3 markers for "first/second/third" (avoids false positives on casual "First... Second...")
    // or at least 2 markers for explicit "number one/number two".
    let minRequired = markers.first?.0.hasPrefix("number") == true ? 2 : 3
    guard positions.count >= minRequired else { return nil }

    let intro = String(text[..<positions[0].range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    var items = [String]()
    for i in positions.indices {
      let start = positions[i].range.upperBound
      let end = i + 1 < positions.count ? positions[i + 1].range.lowerBound : text.endIndex
      let body = String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !body.isEmpty else { return nil }
      let cap = body.prefix(1).uppercased() + body.dropFirst()
      items.append("\(positions[i].index). \(cap)")
    }
    let listBlock = items.joined(separator: "\n")
    return intro.isEmpty ? listBlock : intro + "\n\n" + listBlock
  }
}
