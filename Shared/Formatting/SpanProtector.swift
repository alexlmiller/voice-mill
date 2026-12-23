import Foundation

/// Masks protected inline spans (URLs, emails, paths, numbers, code identifiers, acronyms,
/// dictionary targets, and quoted strings) during Stage 2 boundary scoring so Edge-Punct-Casing
/// can operate cleanly on real desktop prose without ever aborting or mangling non-plain tokens.
struct SpanProtector {
  struct MaskedToken: Sendable {
    var originalWord: String
    var leading: String
    var mark: String
    var trailing: String = ""
    /// Plain lowercase alphabetic word fed to Edge-Punct-Casing.
    var modelWord: String
    var isProtected: Bool

    var endsSentence: Bool { [".", "?", "!"].contains(mark) }
    var rendered: String { originalWord + mark }
  }

  /// Parse a single newline-free prose block into tokens with protected placeholders.
  static func maskBlock(_ block: String, protectedTerms: Set<String> = []) -> [MaskedToken] {
    let pieces = block.split(whereSeparator: \.isWhitespace)
    guard !pieces.isEmpty else { return [] }
    var tokens = [MaskedToken]()
    tokens.reserveCapacity(pieces.count)
    var cursor = block.startIndex
    for part in pieces {
      let leading = String(block[cursor..<part.startIndex])
      let raw = String(part)
      let (word, mark) = splitTrailingPunct(raw)
      let protected = shouldProtect(word: word, protectedTerms: protectedTerms)
      let modelWord: String
      if protected || !isPlainAlphaWord(word) {
        modelWord = neutralPlaceholder(for: word)
      } else {
        modelWord = word.lowercased()
      }
      tokens.append(
        MaskedToken(
          originalWord: word,
          leading: leading,
          mark: mark,
          modelWord: modelWord,
          isProtected: protected
        )
      )
      cursor = part.endIndex
    }
    tokens[tokens.count - 1].trailing = String(block[cursor...])
    return tokens
  }

  static func render(_ tokens: [MaskedToken], paragraphBreaks: Set<Int> = []) -> String {
    var result = ""
    for (index, token) in tokens.enumerated() {
      if index > 0 && paragraphBreaks.contains(index - 1) && tokens[index - 1].endsSentence {
        result += "\n\n"
      } else {
        result += token.leading
      }
      result += token.rendered + token.trailing
    }
    return result
  }

  /// Extract critical literal entities (URLs, emails, paths, numeric tokens, mixed-case/code terms,
  /// dictionary outputs, and snippets) that Stage 3 LLM formatting must preserve.
  static func extractCriticalEntities(
    from text: String,
    rules: [Rule],
    expandedSnippets: [String]
  ) -> [String] {
    var entities = [String]()
    let lower = text.lowercased()

    // 1. Expanded snippets (keep first non-empty line or full short snippet).
    for snippet in expandedSnippets {
      let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { entities.append(trimmed) }
    }

    // 2. Active dictionary intended terms that actually appear in this chunk.
    for rule in rules where !rule.intended.isEmpty {
      if lower.contains(rule.intended.lowercased()) {
        entities.append(rule.intended)
      }
    }

    // 3. URLs, emails, file paths, inline backticks, camelCase/snake_case code tokens.
    let patterns = [
      #"(?:https?://|www\.)[^\s,;)]+"#,
      #"[\p{L}\p{N}_.+-]+@[\w.-]+\.[A-Za-z]{2,}"#,
      #"`[^`\n]+`"#,
      #"(?<!\w)(?:~?/[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)+)"#,
      #"\b[a-z]+[A-Z][A-Za-z0-9]*\b"#,
      #"\b[A-Za-z][A-Za-z0-9]*_[A-Za-z0-9_]+\b"#,
      #"--[a-z][a-z0-9-]+\b"#,
    ]
    let full = NSRange(text.startIndex..., in: text)
    for pattern in patterns {
      guard let rx = try? NSRegularExpression(pattern: pattern) else { continue }
      for match in rx.matches(in: text, range: full) {
        if let range = Range(match.range, in: text) {
          entities.append(String(text[range]))
        }
      }
    }
    return Array(Set(entities))
  }

  /// Extract numeric literals (`42`, `3.14`, `20%`, `$100`) for preservation checks.
  static func extractNumbers(from text: String) -> [String] {
    guard
      let rx = try? NSRegularExpression(
        pattern: #"(?:[$€£])?\d+(?:[.,:]\d+)*%?"#)
    else { return [] }
    let full = NSRange(text.startIndex..., in: text)
    return rx.matches(in: text, range: full).compactMap {
      Range($0.range, in: text).map { String(text[$0]) }
    }
  }

  private static func splitTrailingPunct(_ token: String) -> (String, String) {
    // Do not split dots inside URLs, paths, versions, decimals, or abbreviations like e.g.
    if token.contains("://") || token.contains("@") || token.hasPrefix("/") {
      if let last = token.last, ",?!".contains(last) {
        return (String(token.dropLast()), String(last))
      }
      return (token, "")
    }
    guard token.count > 1, let last = token.last, ".?!,".contains(last) else {
      return (token, "")
    }
    // Keep decimal or ellipsis intact.
    if last == "." {
      let body = token.dropLast()
      if body.last == "." { return (token, "") }
      if body.contains(".") && body.allSatisfy({ $0.isNumber || $0 == "." }) {
        return (token, "")
      }
    }
    return (String(token.dropLast()), String(last))
  }

  private static func isPlainAlphaWord(_ word: String) -> Bool {
    guard !word.isEmpty, word.utf8.count <= 45 else { return false }
    return word.range(of: #"^[A-Za-z]+(['’][A-Za-z]+)*$"#, options: .regularExpression) != nil
  }

  private static func shouldProtect(word: String, protectedTerms: Set<String>) -> Bool {
    if protectedTerms.contains(word.lowercased()) { return true }
    if word.contains(where: \.isNumber) { return true }
    if word.contains("://") || word.contains("@") || word.contains("/") || word.contains("_")
      || word.contains("`") || word.contains("\"") || word.contains("“") || word.contains("”")
      || word.hasPrefix("--")
    {
      return true
    }
    // Mixed case or acronym (e.g., macOS, CoreML, GitHub, API, JSON)
    if word.dropFirst().contains(where: \.isUppercase) { return true }
    return false
  }

  private static func neutralPlaceholder(for word: String) -> String {
    if word.first?.isUppercase == true {
      return "person"
    }
    return "item"
  }
}
