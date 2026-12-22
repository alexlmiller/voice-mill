import Foundation

enum EnglishData {
  static func lines(_ file: String) -> [Substring] {
    guard
      let url = Bundle.main.url(forResource: file, withExtension: "txt", subdirectory: "English"),
      let text = try? String(contentsOf: url, encoding: .utf8)
    else { return [] }
    return text.split(separator: "\n")
  }
  static func pairs(_ file: String) -> [String: String] {
    var data = [String: String]()
    for line in lines(file) {
      let parts = line.split(separator: "\t", maxSplits: 1)
      if parts.count == 2 { data[String(parts[0])] = String(parts[1]) }
    }
    return data
  }
  private static let following: [String: [String]] = {
    var out = [String: [String]]()
    for (k, line) in pairs("word_followers") {
      out[k] = line.split(separator: " ").compactMap {
        $0.split(separator: ":", maxSplits: 1).first.map(String.init)
      }
    }
    return out
  }()
  // A consonant cluster alone can be ordinary English. Use the same
  // common vocabulary as the next-word bar to check its letter pairs.
  private static let commonPairs: Set<UInt16> = {
    var pairs = Set<UInt16>()
    for word in following.keys {
      for (a, b) in zip(word.utf8, word.utf8.dropFirst()) {
        pairs.insert(UInt16(a) << 8 | UInt16(b))
      }
    }
    return pairs
  }()
  static func hasUnusualPair(_ bytes: [UInt8]) -> Bool {
    !commonPairs.isEmpty && zip(bytes, bytes.dropFirst()).contains {
      !commonPairs.contains(UInt16($0) << 8 | UInt16($1))
    }
  }
  private static let frequent: [String: Set<String>] = {
    var out = [String: Set<String>]()
    for (k, line) in pairs("frequent_pairs") {
      out[k] = Set(line.split(separator: " ").map(String.init))
    }
    return out
  }()
  static func favors(_ word: String, over other: String, after previous: String) -> Bool {
    frequent[word + "/" + other]?.contains(previous) == true
  }
  static let phraseStarts = Set(lines("phrase_starts").map(String.init))
  private static let endings = pairs("strong_endings")
  static func strongEnding(_ previous: String, _ head: String) -> String? {
    endings[previous + " " + head]
  }
  // Use the corpus order for spelling. The display list also contains
  // hand-picked suggestions, which aren't evidence for an automatic edit.
  static func continuations(_ word: String) -> [String] {
    following[word] ?? []
  }
  private static let emoji: [String: String] = {
    var out = [String: String]()
    for (k, line) in pairs("emoji_predictions") {
      if let first = line.split(separator: " ").first { out[k] = String(first) }
    }
    return out
  }()
  static func picture(_ typed: String) -> String? {
    guard typed.count >= 3 else { return nil }
    return emoji[typed.lowercased()]
  }
  // The corpus includes formal prose. Prefer conversational continuations
  // for a small set of common message openings, then use the ranked file.
  private static let conversational = [
    "can": ["you", "I", "we"], "how": ["are", "do", "much"],
    "hello": ["there", "everyone", "again"], "good": ["morning", "night", "luck"],
    "see": ["you", "if", "what"], "thank": ["you", "them", "everyone"],
    "hey": ["there", "I", "how"], "let": ["me", "us", "you"],
  ]
  static func followers(_ word: String) -> [String] {
    var choices = (conversational[word] ?? []).map { $0.lowercased() }
    if let items = following[word] {
      choices.append(contentsOf: items.prefix(8))
    }
    return choices
  }
  static func next(_ before: String, prefix: String = "") -> [String] {
    let tail = before.suffix(64)
    let key =
      tail.split(whereSeparator: { $0.isWhitespace }).last?.lowercased()
      .replacingOccurrences(of: "’", with: "'") ?? ""
    let lower = prefix.lowercased()
    var result = [String]()
    func add(_ word: String) {
      guard word.lowercased().hasPrefix(lower), word.count > lower.count,
        !result.contains(word), result.count < 3
      else { return }
      result.append(word)
    }
    if key.isEmpty || tail.last?.isNewline == true || key.last.map({ ".!?".contains($0) }) == true {
      for word in ["I", "The", "I'm", "Hey", "How", "Thanks", "Can", "We", "Hello"] { add(word) }
    } else {
      for word in conversational[key] ?? [] { add(word) }
      if let items = following[key], result.count < 3 {
        for word in items {
          add(word == "i" || word.hasPrefix("i'") ? "I" + word.dropFirst() : word)
          if result.count == 3 { break }
        }
      }
      if lower.isEmpty {
        for word in ["and", "is", "to", "the"] where word != key { add(word) }
      }
    }
    return result
  }
}
