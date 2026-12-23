import Foundation

struct TranscriptEntry: Codable, Equatable, Identifiable, Sendable {
  var id = UUID()
  var createdAt: Date = Date()
  var durationSeconds: Double
  var wordCount: Int
  var rawText: String
  var formattedText: String
  var appBundleID: String?
  var appName: String?
  var category: AppCategory
  var style: StyleProfile
  var engineName: String
  var formattingMS: Int
}

struct LocalUsageStats: Codable, Equatable, Sendable {
  var totalWords: Int = 0
  var totalSessions: Int = 0
  var totalSpeakingSeconds: Double = 0
  var todayDateKey: String = ""
  var todayWords: Int = 0

  var averageWPM: Int {
    guard totalSpeakingSeconds >= 3 else { return 0 }
    return Int((Double(totalWords) / (totalSpeakingSeconds / 60.0)).rounded())
  }

  /// Estimated minutes saved vs. average 45 WPM typing speed.
  var estimatedMinutesSaved: Int {
    let typingMinutes = Double(totalWords) / 45.0
    let speakingMinutes = totalSpeakingSeconds / 60.0
    return max(0, Int((typingMinutes - speakingMinutes).rounded()))
  }

  mutating func record(words: Int, durationSeconds: Double, now: Date = Date()) {
    let key = Self.dayKey(for: now)
    if todayDateKey != key {
      todayDateKey = key
      todayWords = 0
    }
    totalWords += words
    todayWords += words
    totalSessions += 1
    totalSpeakingSeconds += max(0.5, durationSeconds)
  }

  static func dayKey(for date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
  }
}

/// Manages auto-pruned local transcript history (default: 7 days / 100 items) and Privacy Mode.
struct TranscriptHistoryStore {
  static let maxItems = 100

  static func load(retention: HistoryRetention, privacyMode: Bool, now: Date = Date()) -> [TranscriptEntry] {
    guard !privacyMode, retention.persistsToDisk,
      let data = try? Data(contentsOf: MacStoragePaths.historyFile)
    else { return [] }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let decoded = try? decoder.decode([TranscriptEntry].self, from: data) else { return [] }
    return prune(decoded, retention: retention, now: now)
  }

  static func save(_ entries: [TranscriptEntry], retention: HistoryRetention, privacyMode: Bool, now: Date = Date()) {
    if privacyMode || !retention.persistsToDisk {
      clearDisk()
      return
    }
    let pruned = prune(entries, retention: retention, now: now)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(pruned) else { return }
    try? data.write(to: MacStoragePaths.historyFile, options: .atomic)
  }

  static func clearDisk() {
    try? FileManager.default.removeItem(at: MacStoragePaths.historyFile)
  }

  static func prune(_ entries: [TranscriptEntry], retention: HistoryRetention, now: Date = Date()) -> [TranscriptEntry] {
    guard retention != .off else { return [] }
    let filtered: [TranscriptEntry]
    if let maxAge = retention.maxAgeSeconds {
      let cutoff = now.addingTimeInterval(-maxAge)
      filtered = entries.filter { $0.createdAt >= cutoff }
    } else {
      filtered = entries
    }
    return Array(filtered.prefix(maxItems))
  }

  static func loadStats() -> LocalUsageStats {
    guard let data = try? Data(contentsOf: MacStoragePaths.statsFile),
      var decoded = try? JSONDecoder().decode(LocalUsageStats.self, from: data)
    else { return LocalUsageStats() }
    let today = LocalUsageStats.dayKey(for: Date())
    if decoded.todayDateKey != today {
      decoded.todayDateKey = today
      decoded.todayWords = 0
    }
    return decoded
  }

  static func saveStats(_ stats: LocalUsageStats) {
    guard let data = try? JSONEncoder().encode(stats) else { return }
    try? data.write(to: MacStoragePaths.statsFile, options: .atomic)
  }

  static func clearStats() {
    try? FileManager.default.removeItem(at: MacStoragePaths.statsFile)
  }
}
