import Foundation

enum LetterCase { case off, sentences, words, all }
enum Conventions {
  // A closing quote completes the word just like punctuation. Apostrophes
  // can still be inside contractions, so leave those alone.
  static func commitsWord(_ key: Character) -> Bool {
    " \n.,?!;:)]}\"”»".contains(key)
  }

  static func isApostrophe(_ key: Character) -> Bool {
    key == "'" || key == "’"
  }

  static func upper(_ text: String, mode: LetterCase) -> Bool {
    if mode == .off { return false }
    if mode == .all { return true }
    let open = "([{\"“‘'«¿¡"
    var s = text.suffix(128)
    while let last = s.last, open.contains(last) { s.removeLast() }
    guard let last = s.last else { return true }
    if mode == .words { return last.isWhitespace || last == "-" }
    guard last.isWhitespace else { return false }
    while let ch = s.last, ch.isWhitespace {
      if ch.isNewline { return true }
      s.removeLast()
    }
    if s.isEmpty { return true }
    while let ch = s.last, ")]}»\"'”’".contains(ch) { s.removeLast() }
    return s.last.map { ".!?…。！？".contains($0) } ?? false
  }

  static func canEnd(_ before: String, after: String) -> Bool {
    guard let ch = before.last,
      ch.isNumber || ch.isLetter || ")]}»\"'”’".contains(ch)
        || ch.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }),
      after.first.map({ $0.isWhitespace }) ?? true
    else { return false }
    let token = before.split(whereSeparator: \.isWhitespace).last ?? ""
    return !token.contains("@") && !token.contains("://") && !token.hasPrefix("www.")
  }

  static func quote(_ key: String, before: String) -> String {
    guard key == "'" || key == "\"" else { return key }
    let opening = before.last.map { $0.isWhitespace || "([{—–“".contains($0) } ?? true
    return key == "'" ? (opening ? "‘" : "’") : (opening ? "“" : "”")
  }
}

// Only a second press by this keyboard, in the same field and at the same
// cursor, can consume the first. Never infer a shortcut from pasted spaces.
struct PeriodShortcut {
  enum Action: Equatable { case normal, period, undo }
  private var pressed: (Boundary, TimeInterval)?
  private var inserted: Boundary?
  mutating func clear() {
    pressed = nil
    inserted = nil
  }
  mutating func action(
    _ key: String, at cursor: Boundary?, before: String, after: String, now: TimeInterval
  ) -> Action {
    defer { clear() }
    guard let cursor else { return .normal }
    if key == "delete", inserted == cursor, before.hasSuffix(". ") { return .undo }
    guard key == " ", let (previous, time) = pressed, previous == cursor,
      (0...0.45).contains(now - time),
      before.hasSuffix(" "), Conventions.canEnd(String(before.dropLast()), after: after)
    else { return .normal }
    return .period
  }
  mutating func rememberSpace(_ cursor: Boundary?, at time: TimeInterval) {
    if let cursor { pressed = (cursor, time) }
  }
  mutating func rememberPeriod(_ cursor: Boundary?) { inserted = cursor }
}
