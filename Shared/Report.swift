import CryptoKit
import Foundation

// Fixed, versioned data contract shared by the keyboard, app, and Mac reader.
// There is deliberately no free-text field (including for speech errors).
enum ReportError: Error { case invalid, disabled, unavailable }
enum ReviewCalendar {
  static let retention = 16
  static var calendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    let zoneName =
      (Bundle.main.object(forInfoDictionaryKey: "VoiceMillTimeZone") as? String)
      ?? ProcessInfo.processInfo.environment["VOICEMILL_TIME_ZONE"]
    if let zoneName, !zoneName.isEmpty, !zoneName.hasPrefix("$("), let tz = TimeZone(identifier: zoneName) {
      c.timeZone = tz
    } else {
      c.timeZone = TimeZone(secondsFromGMT: 0)!
    }
    return c
  }
  static func day(_ date: Date = Date()) -> Int {
    calendar.ordinality(of: .day, in: .era, for: date)!
  }
}
struct Latency: Codable {
  var values = [Int]()
  var count = 0
  var worst = 0
  mutating func add(_ ms: Int) {
    let value = max(0, min(300000, ms))
    count += 1
    worst = max(worst, value)
    values = Array((values + [value]).suffix(100))
  }
}
enum Engine: Int, Codable, CaseIterable {
  case unknown, parakeet, cpu, apple, appleDictation, nemotron
  init(_ route: String?) {
    switch route?.components(separatedBy: " · ").first {
    case "Nemotron": self = .nemotron
    case "CPU": self = .cpu
    case "Parakeet", "retry": self = .parakeet
    case "Apple": self = .apple
    case "Apple Dictation": self = .appleDictation
    default: self = .unknown
    }
  }
}
struct Outcomes: Codable {
  var inserts = 0, unchanged = 0, surface = 0, wordChanges = 0, words = 0, edits = 0
  var observed: Int { unchanged + surface + wordChanges }
}
struct EngineStats: Codable {
  var engine: Engine
  var result = Outcomes()
  var finish = Latency()
}
struct BuildStats: Codable {
  let build: Int
  var attempts = 0, failures = 0, discarded = 0, retries = 0, retryOffers = 0, recovered = 0
  var early = 0, reconnects = 0
  var start = Latency(), first = Latency(), repeatUse = Latency(), retry = Latency()
  var capture = Latency(), recognition = Latency(), insert = Latency()
  var engines = [EngineStats]()
  // Fixed order follows FeedbackMeter.Review. No dictionary keys from a report.
  var ratings = Array(repeating: 0, count: 7)
  mutating func withEngine(_ engine: Engine, change: (inout EngineStats) -> Void) {
    if let i = engines.firstIndex(where: { $0.engine == engine }) {
      change(&engines[i])
    } else {
      var row = EngineStats(engine: engine)
      change(&row)
      engines.append(row)
    }
  }
}
struct ReviewDay: Codable {
  let day: Int
  var builds = [BuildStats]()
  mutating func update(build: Int, _ change: (inout BuildStats) -> Void) {
    if let index = builds.firstIndex(where: { $0.build == build }) {
      change(&builds[index])
    } else {
      var row = BuildStats(build: build)
      change(&row)
      builds.append(row)
    }
  }
}
struct ReviewPacket: Codable {
  let created: Date
  let since: Date
  let lastUpdate: Date?
  let pages: [Data]
}

// CryptoKit HPKE base mode. Only a recipient public key ships in Voice Mill.
// Separate context strings bind encrypted daily pages to their slot and the
// final export to its format. An envelope never contains a plaintext fallback.
enum ReportBox {
  typealias PublicKey = Curve25519.KeyAgreement.PublicKey
  typealias PrivateKey = Curve25519.KeyAgreement.PrivateKey
  static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
  static let file = "VoiceMill.vmreport"
  static func context(_ day: Int?) -> Data {
    Data((AppIdentity.base + ".reports.v1/" + (day.map { String($0) } ?? "packet")).utf8)
  }
  static func seal<T: Encodable>(_ value: T, to recipient: PublicKey, day: Int? = nil) throws
    -> Data
  {
    var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: suite, info: context(day))
    let ciphertext = try sender.seal(JSONEncoder().encode(value))
    return sender.encapsulatedKey + ciphertext
  }
  #if os(macOS)
    static func open<T: Decodable>(
      _ type: T.Type, _ bytes: Data, using key: PrivateKey, day: Int? = nil
    ) throws -> T {
      guard (48...1_048_576).contains(bytes.count) else { throw ReportError.invalid }
      var recipient = try HPKE.Recipient(
        privateKey: key, ciphersuite: suite, info: context(day), encapsulatedKey: bytes.prefix(32))
      let clear = try recipient.open(bytes.dropFirst(32))
      return try JSONDecoder().decode(type, from: clear)
    }
  #endif
}
