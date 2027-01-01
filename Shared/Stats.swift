import Foundation
import Security

enum PreviewMode: String, Codable, CaseIterable {
  case parakeet, nemotron, apple
  var title: String {
    switch self {
    case .parakeet: return "Fluid Speech"
    case .nemotron: return "Nemotron"
    case .apple: return "Apple"
    }
  }
}

struct Preferences: Codable, Equatable {
  var tracking = false
  var reporting: Bool?
  // Optional for existing build 1 records.
  var autoCap: Bool?
  var period: Bool?
  var suggestions: Bool?
  var smart: Bool?
  var smartClean: Bool?
  var replacements: Bool?
  var hand: Int?
  // Optional so existing settings survive the upgrade.
  var wideKeyGaps: Bool?
  var usesWideKeyGaps: Bool {
    get { wideKeyGaps ?? true }
    set { wideKeyGaps = newValue }
  }
  var autoFix: Bool?
  var spatialDecoder: Bool?
  var reviewNext: Bool?
  var keyBias: [String]?
  var layoutBias: [String: [String]]?
  var layoutBiasDisabled: [String: Bool]?
  var haptics: Bool?
  var appleOnly: Bool?
  var useNemotron: Bool?
  var showNemotronDraft: Bool?
  var speechEngine: PreviewMode {
    get { useNemotron == true ? .nemotron : appleOnly == true ? .apple : .parakeet }
    set {
      useNemotron = newValue == .nemotron
      appleOnly = newValue == .apple
    }
  }
  var activePreview: PreviewMode? {
    if speechEngine == .nemotron { return showNemotronDraft == true ? .nemotron : nil }
    return livePreview == .nemotron ? nil : livePreview
  }
  // nil preserves Stop-only behavior on upgrade.
  var livePreview: PreviewMode?
  var compareFormatting: Bool?
  var learning: Bool?
  var interruptPlayback = true
  var rules = [
    Rule(heard: "voice mill", intended: "Voice Mill"),
  ]
}

struct SpeechTiming: Codable {
  var capture: Int
  var recognition: Int
  var insertion: Int
  var inference: Int?
  var early: Bool
  var route: String
  var total: Int
  var preview: PreviewMode?
  var firstDraftMS: Int?
}
struct FormatCounts: Codable {
  var comparisons = 0
  var skippedInputs: Int?
  var edgeSkipped = 0
  var joins = 0
  var stops = 0
  var paragraphs = 0
  var paragraphChecks = 0
  var rejected = 0
  var unavailable = 0
  var times = [Int]()
}

struct Metrics: Codable {
  var formatting: FormatCounts?
  var timing: SpeechTiming?
  var lastSpeech: String?
  var attempts = 0
  var inserts = 0
  var counts = FeedbackMeter.Totals()
  var start = [Int]()
  var finish = [Int]()
  var unknown: Int { max(0, attempts - counts.attempts) + result(.unknown) }
  func result(_ r: FeedbackMeter.Result) -> Int { counts.results[r.rawValue] ?? 0 }
  var observed: Int { result(.unchanged) + result(.surfaceEdit) + result(.wordEdit) }
  @discardableResult mutating func score(
    _ observation: FeedbackMeter.Observation, _ review: FeedbackMeter.Review? = nil
  ) -> FeedbackMeter.Totals {
    var meter = FeedbackMeter()
    meter.finish(observation, review: review)
    let item = meter.totals
    counts.attempts += 1
    counts.wordEdits += item.wordEdits
    counts.observableWords += item.observableWords
    counts.results.merge(item.results, uniquingKeysWith: +)
    counts.reviews.merge(item.reviews, uniquingKeysWith: +)
    return item
  }
  static func latency(_ samples: [Int]) -> String {
    guard !samples.isEmpty else { return "—" }
    let values = samples.sorted()
    return "\(values[(values.count-1)/2]) / \(values[Int(ceil(Double(values.count)*0.95))-1]) ms"
  }
  var report: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? ""
  }
}

enum AppIdentity {
  static let base: String = {
    if let id = Bundle.main.object(forInfoDictionaryKey: "VoiceMillBaseID") as? String,
      !id.isEmpty, !id.hasPrefix("$(")
    {
      return id
    }
    if let env = ProcessInfo.processInfo.environment["VOICEMILL_BASE_ID"], !env.isEmpty {
      return env
    }
    return "org.example.voicemill"
  }()
}

// Keep learned spellings separate from exportable counters.
#if !REPORT_TESTS
  enum Vault {
    static let settings = "settings.v1"
    static let learned = "personal.v1"
    static let spatial = "spatial.v1"
    static let stats = "counts.v1"
    private static func query(_ name: String) -> [String: Any] {
      var q: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrSynchronizable as String: false,
        kSecAttrService as String: AppIdentity.base, kSecAttrAccount as String: name,
      ]
      #if DEBUG && targetEnvironment(simulator)
        if CommandLine.arguments.contains("--report-probe") {
          q[kSecAttrService as String] = AppIdentity.base + ".test-report"
        }
      #endif
      if let group = Bundle.main.object(forInfoDictionaryKey: "VoiceMillAccessGroup") as? String,
        !group.isEmpty {
        q[kSecAttrAccessGroup as String] = group
      }
      return q
    }

    static func read<T: Decodable>(_ key: String, initial: T) -> T? {
      var q = query(key)
      q[kSecReturnData as String] = true
      var value: CFTypeRef?
      let status = SecItemCopyMatching(q as CFDictionary, &value)
      if status == errSecItemNotFound { return initial }
      guard status == errSecSuccess, let data = value as? Data else { return nil }
      return try? JSONDecoder().decode(T.self, from: data)
    }

    @discardableResult
    static func save<T: Encodable>(_ key: String, _ value: T) -> Bool {
      guard let data = try? JSONEncoder().encode(value) else { return false }
      let q = query(key)
      // Keep profiles local even on updates to an older Keychain item.
      var update: [String: Any] = [kSecValueData as String: data]
      update[kSecAttrAccessible as String] =
        key.hasPrefix("sealed.v1.")
        ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      let status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
      guard status == errSecItemNotFound else { return status == errSecSuccess }
      let add = q.merging(update) { _, value in value }
      return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
  }

#endif
