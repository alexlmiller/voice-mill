import Foundation

// The caller supplies only the dictated span, never the entire field.
// A missing anchor, a keyboard switch, or an uncertain ending must use .lost, not an empty string.
struct FeedbackMeter {
  enum Observation {
    case failedBeforeInsertion
    case lost
    case discardedOrRetried
    case bounded(inserted: String, revised: String)
  }
  enum Review: String, Codable, CaseIterable {
    case usable, recognition, name, clippedStart, cleanup, rephrased, uncertain
  }
  enum Result: String, Codable {
    case failed, unknown, discarded, unchanged, surfaceEdit, wordEdit
  }
  // The serialized report contains counts only. No example text, app, identifier or timestamp.
  struct Totals: Codable {
    var attempts = 0
    var results: [String: Int] = [:]
    var reviews: [String: Int] = [:]
    var observableWords = 0
    var wordEdits = 0
    // Older snapshots only classified surface edits as a group.
    fileprivate var casing: Int?
    fileprivate var punctuation: Int?
    var caseOnly: Int { casing ?? 0 }
    var punctuationOnly: Int { punctuation ?? 0 }
    var otherSurface: Int { result(.surfaceEdit) - caseOnly - punctuationOnly }
    func result(_ key: Result) -> Int { results[key.rawValue] ?? 0 }
    var observed: Int { result(.unchanged) + result(.surfaceEdit) + result(.wordEdit) }
    var rateLabel: String {
      guard observableWords > 0 else { return "—" }
      return String(format: "%.1f", 100 * Double(wordEdits) / Double(observableWords))
    }

    @discardableResult
    mutating func record(_ observation: Observation, review: Review? = nil) -> Totals {
      var meter = FeedbackMeter()
      meter.finish(observation, review: review)
      let item = meter.totals
      attempts += 1
      wordEdits += item.wordEdits
      observableWords += item.observableWords
      casing = caseOnly + item.caseOnly
      punctuation = punctuationOnly + item.punctuationOnly
      results.merge(item.results, uniquingKeysWith: +)
      reviews.merge(item.reviews, uniquingKeysWith: +)
      return item
    }
  }
  private(set) var totals = Totals()

  static func tokens(_ text: String) -> [String] {
    // English trial. Keep contractions, numbers and diacritics. Exact-string
    // comparison captures punctuation, whitespace, emoji and casing changes.
    let s = text.lowercased().replacingOccurrences(of: "’", with: "'")
    return s.matches(of: /[\p{L}\p{M}\p{N}]+(?:'[\p{L}\p{M}\p{N}]+)*/).map { String(s[$0.range]) }
  }

  static func distance(_ a: [String], _ b: [String]) -> Int {
    var row = Array(0...b.count)
    for (i, x) in a.enumerated() {
      var next = [i + 1]
      for (j, y) in b.enumerated() {
        next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (x == y ? 0 : 1)))
      }
      row = next
    }
    return row[b.count]
  }

  // Call once per completed attempt, after grouping a sequence of edits.
  // An unchanged observation says nothing about edits made later or the speaker's intent.
  @discardableResult
  mutating func finish(_ observation: Observation, review: Review? = nil) -> Result {
    var result: Result
    switch observation {
    case .failedBeforeInsertion: result = .failed
    case .lost: result = .unknown
    case .discardedOrRetried: result = .discarded
    case .bounded(let inserted, let revised):
      guard !inserted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !revised.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        inserted.utf8.count <= 4096, revised.utf8.count <= 4096
      else {
        return finish(.lost, review: review)
      }
      let a = Self.tokens(inserted)
      let b = Self.tokens(revised)
      guard max(a.count, b.count) <= 256 else { return finish(.lost, review: review) }
      result = inserted == revised ? .unchanged : (a == b ? .surfaceEdit : .wordEdit)
      if result == .surfaceEdit {
        if inserted.lowercased() == revised.lowercased() {
          totals.casing = totals.caseOnly + 1
        } else if inserted.filter({ !$0.isPunctuation }) == revised.filter({ !$0.isPunctuation }) {
          totals.punctuation = totals.punctuationOnly + 1
        }
      }
      totals.observableWords += a.count
      totals.wordEdits += Self.distance(a, b)
    }
    totals.attempts += 1
    totals.results[result.rawValue, default: 0] += 1
    if let review { totals.reviews[review.rawValue, default: 0] += 1 }
    return result
  }
}

extension FeedbackMeter.Review {
  var label: String {
    switch self {
    case .usable: return "Good"
    case .recognition: return "Misheard"
    case .name: return "Name"
    case .clippedStart: return "Missed start"
    case .cleanup: return "Cleanup"
    case .rephrased: return "I rephrased"
    case .uncertain: return "Unsure"
    }
  }
}
