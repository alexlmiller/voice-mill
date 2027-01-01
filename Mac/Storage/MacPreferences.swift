import Foundation

enum PillVisibility: String, Codable, CaseIterable, Identifiable, Sendable {
  case alwaysSubtle
  case whileRecordingOnly

  var id: String { rawValue }
  var title: String {
    switch self {
    case .alwaysSubtle: "Always show subtle pill"
    case .whileRecordingOnly: "Show only while recording"
    }
  }
}

enum PillAnchor: String, Codable, CaseIterable, Identifiable, Sendable {
  case bottomCenter
  case topCenter

  var id: String { rawValue }
  var title: String {
    switch self {
    case .bottomCenter: "Bottom center"
    case .topCenter: "Top center"
    }
  }
}

enum HistoryRetention: String, Codable, CaseIterable, Identifiable, Sendable {
  case sevenDays
  case twentyFourHours
  case thirtyDays
  case sessionOnly
  case off

  var id: String { rawValue }

  var title: String {
    switch self {
    case .sevenDays: "7 days (last 100)"
    case .twentyFourHours: "24 hours"
    case .thirtyDays: "30 days (last 100)"
    case .sessionOnly: "Session only (RAM)"
    case .off: "Off"
    }
  }

  var maxAgeSeconds: TimeInterval? {
    switch self {
    case .twentyFourHours: 24 * 3600
    case .sevenDays: 7 * 24 * 3600
    case .thirtyDays: 30 * 24 * 3600
    case .sessionOnly, .off: nil
    }
  }

  var persistsToDisk: Bool {
    switch self {
    case .twentyFourHours, .sevenDays, .thirtyDays: true
    case .sessionOnly, .off: false
    }
  }
}

struct MacPreferences: Codable, Equatable, Sendable {
  var hotkey = HotkeyConfig()
  var speechEngine: PreviewMode = .parakeet
  var styles = StyleConfiguration()
  var rules: [Rule] = [
    Rule(heard: "voice mill", intended: "Voice Mill"),
  ]
  var snippets: [VoiceSnippet] = []
  var pillVisibility: PillVisibility = .alwaysSubtle
  var pillAnchor: PillAnchor = .bottomCenter
  /// Locked default: minimal waveform + timer by default; transcript drawer is opt-in.
  var showLiveTranscriptDrawer: Bool = false
  var soundFeedback: Bool = true
  var enableScratchThat: Bool = true
  /// Optional for upgrade compatibility with existing preferences.json.
  var fastPathCleanBlocks: Bool?
  var usesFastPathCleanBlocks: Bool {
    get { fastPathCleanBlocks ?? true }
    set { fastPathCleanBlocks = newValue }
  }
  var preferredMicUID: String?
  var maxHandsFreeMinutes: Int = 20
  var idleUnloadMinutes: Int = 15
  /// Locked default: 7 days / 100 items on disk, with one-click Zero-Retention Privacy Mode.
  var historyRetention: HistoryRetention = .sevenDays
  var privacyMode: Bool = false
  // Missing from older preferences. Collection is off until explicitly enabled.
  var measureEdits: Bool?
  var measuringEdits: Bool { measureEdits == true && !privacyMode }
  var completedOnboarding: Bool = false
}

enum MacStoragePaths {
  static var supportDirectory: URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    let dir = base.appendingPathComponent("VoiceMillMac", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  static var preferencesFile: URL {
    supportDirectory.appendingPathComponent("preferences.json")
  }

  static var historyFile: URL {
    supportDirectory.appendingPathComponent("history.json")
  }

  static var statsFile: URL {
    supportDirectory.appendingPathComponent("usage_stats.json")
  }
}

enum MacPreferencesStore {
  static func load() -> MacPreferences {
    guard let data = try? Data(contentsOf: MacStoragePaths.preferencesFile),
      let decoded = try? JSONDecoder().decode(MacPreferences.self, from: data)
    else { return MacPreferences() }
    return decoded
  }

  static func save(_ prefs: MacPreferences) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(prefs) else { return }
    try? data.write(to: MacStoragePaths.preferencesFile, options: .atomic)
  }
}
