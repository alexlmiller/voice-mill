import Foundation

// Learn only a chosen spelling, never the typo or the surrounding words.
struct PersonalWords: Codable, Equatable {
  struct Entry: Codable, Equatable, Identifiable {
    var word: String
    var uses: Int
    var id: String { word.lowercased() }
  }
  var entries = [Entry]()
  mutating func accept(_ word: String, isDictionaryWord: ((String) -> Bool)? = nil) {
    guard (2...26).contains(word.count), word.allSatisfy(\.isLetter) else { return }
    if let isDictionaryWord, isDictionaryWord(word) { return }
    let key = word.lowercased()
    let old = entries.first { $0.id == key }
    entries.removeAll { $0.id == key }
    entries.insert(.init(word: word, uses: min(100, (old?.uses ?? 0) + 1)), at: 0)
    entries.sort { $0.uses > $1.uses }
    if entries.count > 64 { entries.removeLast() }
  }
  @discardableResult
  mutating func sanitize(isDictionaryWord: (String) -> Bool) -> Bool {
    let before = entries.count
    entries.removeAll { isDictionaryWord($0.word) }
    return entries.count != before
  }
  static func correction(_ observation: FeedbackMeter.Observation) -> String? {
    guard case .bounded(let original, let revised) = observation,
      !revised.contains(where: { "@/:_#".contains($0) })
    else { return nil }
    let a = original.split(whereSeparator: \.isWhitespace)
    let b = revised.split(whereSeparator: \.isWhitespace)
    guard a.count == b.count else { return nil }
    let changes = zip(a, b).filter { $0 != $1 }
    guard changes.count == 1, let pair = changes.first else { return nil }
    let trim = CharacterSet(charactersIn: "“”‘’.,!?()\"")
    let word = pair.1.trimmingCharacters(in: trim)
    guard word.allSatisfy(\.isLetter), pair.0.trimmingCharacters(in: trim).allSatisfy(\.isLetter),
      pair.0.trimmingCharacters(in: trim) != word
    else { return nil }
    return word
  }
}

// Produce exactly the visible suffix. Never cross a line or cut a token
// just to fit the cap. A second read of the field is required at release.
enum EraseRange {
  static func suffix(_ before: String, count: Int) -> String {
    guard count > 0 else { return "" }
    var cursor = before.endIndex
    var limit = 0
    func retreat(_ spaces: Bool) -> Bool {
      while cursor > before.startIndex {
        let next = before.index(before: cursor)
        let c = before[next]
        if c.isNewline || c.isWhitespace != spaces { break }
        if limit >= 72 { return false }
        cursor = next
        limit += 1
      }
      return true
    }
    var result = ""
    for _ in 0..<min(count, 8) {
      guard retreat(true) else { break }
      let end = cursor
      guard retreat(false), cursor != end else { break }
      result = String(before[cursor...])
    }
    return result
  }
}
