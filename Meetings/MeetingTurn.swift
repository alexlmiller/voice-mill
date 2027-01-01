import Foundation

struct MeetingTurn: Identifiable, Codable, Sendable, Equatable {
  fileprivate(set) var id = UUID()
  var speaker: String
  let start: Double
  let end: Double
  var text: String
  let track: Int

  var timestamp: String {
    String(format: "%02d:%02d", Int(start) / 60, Int(start) % 60)
  }
}

struct MeetingReview: Codable, Sendable, Equatable {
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

  // Older saved transcripts only contain the displayed names and whole seconds.
  // Only offer editing when the entire original text survives a round trip.
  init?(transcript: String) {
    var lines = [MeetingTurn]()
    for line in transcript.components(separatedBy: "\n") {
      guard line.hasPrefix("["), let stamp = line.range(of: "] "),
        let colon = line.range(of: ": ", range: stamp.upperBound..<line.endIndex)
      else { return nil }
      let fields = line[line.index(after: line.startIndex)..<stamp.lowerBound].split(separator: ":")
      guard fields.count == 2, let minutes = Int(fields[0]), (0..<1_000_000).contains(minutes),
        let seconds = Int(fields[1]), (0..<60).contains(seconds)
      else { return nil }
      let start = Double(minutes * 60 + seconds)
      let speaker = String(line[stamp.upperBound..<colon.lowerBound])
      guard !speaker.isEmpty else { return nil }
      lines.append(
        MeetingTurn(
          speaker: speaker, start: start, end: start,
          text: String(line[colon.upperBound...]), track: 0))
      // An immutable legacy record has stable line positions across library refreshes.
      let ordinal = String(format: "%012llX", UInt64(lines.count))
      guard let id = UUID(uuidString: "00000000-0000-4000-8000-" + ordinal) else { return nil }
      lines[lines.count - 1].id = id
    }
    self.init(lines)
    guard self.transcript == transcript else { return nil }
  }

  mutating func merge(_ source: String, into target: String) {
    guard source != target, speakers.contains(source), speakers.contains(target) else { return }
    for index in turns.indices where turns[index].speaker == source {
      turns[index].speaker = target
    }
    speakers.removeAll { $0 == source }
    names.removeValue(forKey: source)
  }

  mutating func removeUnusedSpeakers() {
    let used = Set(turns.map(\.speaker))
    speakers.removeAll { !used.contains($0) }
    names = names.filter { used.contains($0.key) }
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
