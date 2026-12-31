import Foundation

struct MeetingTurn: Identifiable, Sendable {
  let id = UUID()
  var speaker: String
  let start: Double
  let end: Double
  let text: String
  let track: Int

  var timestamp: String {
    String(format: "%02d:%02d", Int(start) / 60, Int(start) % 60)
  }
}

struct MeetingReview {
  var turns: [MeetingTurn]
  var names = [String: String]()
  private(set) var speakers: [String]

  init(_ turns: [MeetingTurn]) {
    self.turns = turns.sorted { $0.start < $1.start }
    speakers = []
    for turn in self.turns where !speakers.contains(turn.speaker) {
      speakers.append(turn.speaker)
    }
  }

  mutating func split(_ id: UUID) {
    guard let index = turns.firstIndex(where: { $0.id == id }) else { return }
    var number = 1
    while speakers.contains("Speaker \(number)") { number += 1 }
    let key = "Speaker \(number)"
    speakers.append(key)
    turns[index].speaker = key
  }

  func name(_ key: String) -> String {
    let value = names[key, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? key : value
  }

  var transcript: String {
    turns.map { "[\($0.timestamp)] \(name($0.speaker)): \($0.text)" }.joined(separator: "\n")
  }
}
