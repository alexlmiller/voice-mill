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
  case unknown, parakeet, cpu, apple, appleDictation, nemotron, fluidSpeechMini, fluidSpeechPro
  init(_ route: String?) {
    switch route?.components(separatedBy: " · ").first {
    case "Nemotron": self = .nemotron
    case "CPU": self = .cpu
    case "Parakeet", "retry": self = .parakeet
    case "Fluid Speech Mini", "Fluid Speech": self = .fluidSpeechMini
    case "Fluid Speech Pro": self = .fluidSpeechPro
    case "Apple": self = .apple
    case "Apple Dictation": self = .appleDictation
    default: self = .unknown
    }
  }
}
enum TypingCorrectionKind: String, Codable, CaseIterable, Equatable, Sendable {
  case none
  case spelling
  case realWord
  case contraction
  case split
  case merge
  case lookahead
}
struct AutocorrectCounts: Codable, Equatable, Sendable {
  var spelling = 0
  var realWord = 0
  var contraction = 0
  var split = 0
  var merge = 0
  var lookahead = 0

  var total: Int {
    spelling + realWord + contraction + split + merge + lookahead
  }

  init(
    spelling: Int = 0, realWord: Int = 0, contraction: Int = 0,
    split: Int = 0, merge: Int = 0, lookahead: Int = 0
  ) {
    self.spelling = spelling
    self.realWord = realWord
    self.contraction = contraction
    self.split = split
    self.merge = merge
    self.lookahead = lookahead
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    spelling = try c.decodeIfPresent(Int.self, forKey: .spelling) ?? 0
    realWord = try c.decodeIfPresent(Int.self, forKey: .realWord) ?? 0
    contraction = try c.decodeIfPresent(Int.self, forKey: .contraction) ?? 0
    split = try c.decodeIfPresent(Int.self, forKey: .split) ?? 0
    merge = try c.decodeIfPresent(Int.self, forKey: .merge) ?? 0
    lookahead = try c.decodeIfPresent(Int.self, forKey: .lookahead) ?? 0
  }

  mutating func add(_ kind: TypingCorrectionKind, count: Int = 1) {
    switch kind {
    case .none: break
    case .spelling: spelling += count
    case .realWord: realWord += count
    case .contraction: contraction += count
    case .split: split += count
    case .merge: merge += count
    case .lookahead: lookahead += count
    }
  }

  mutating func merge(_ other: AutocorrectCounts) {
    spelling += other.spelling
    realWord += other.realWord
    contraction += other.contraction
    split += other.split
    merge += other.merge
    lookahead += other.lookahead
  }
}
struct TypingStats: Codable, Equatable, Sendable {
  var wordsCommitted = 0
  var autocorrects = AutocorrectCounts()
  var undosBackspace = 0
  var undosChip = 0
  var postSpaceRetypes = 0
  var midWordDeletes = 0
  var barChipPicks = 0
  var swipeAltPicks = 0

  var totalAutocorrects: Int { autocorrects.total }
  var totalUndos: Int { undosBackspace + undosChip }
  var undoRate: Double {
    totalAutocorrects > 0 ? Double(totalUndos) / Double(totalAutocorrects) : 0
  }
  var retypeRate: Double {
    wordsCommitted > 0 ? Double(postSpaceRetypes) / Double(wordsCommitted) : 0
  }

  init(
    wordsCommitted: Int = 0,
    autocorrects: AutocorrectCounts = AutocorrectCounts(),
    undosBackspace: Int = 0,
    undosChip: Int = 0,
    postSpaceRetypes: Int = 0,
    midWordDeletes: Int = 0,
    barChipPicks: Int = 0,
    swipeAltPicks: Int = 0
  ) {
    self.wordsCommitted = wordsCommitted
    self.autocorrects = autocorrects
    self.undosBackspace = undosBackspace
    self.undosChip = undosChip
    self.postSpaceRetypes = postSpaceRetypes
    self.midWordDeletes = midWordDeletes
    self.barChipPicks = barChipPicks
    self.swipeAltPicks = swipeAltPicks
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    wordsCommitted = try c.decodeIfPresent(Int.self, forKey: .wordsCommitted) ?? 0
    autocorrects =
      try c.decodeIfPresent(AutocorrectCounts.self, forKey: .autocorrects) ?? AutocorrectCounts()
    undosBackspace = try c.decodeIfPresent(Int.self, forKey: .undosBackspace) ?? 0
    undosChip = try c.decodeIfPresent(Int.self, forKey: .undosChip) ?? 0
    postSpaceRetypes = try c.decodeIfPresent(Int.self, forKey: .postSpaceRetypes) ?? 0
    midWordDeletes = try c.decodeIfPresent(Int.self, forKey: .midWordDeletes) ?? 0
    barChipPicks = try c.decodeIfPresent(Int.self, forKey: .barChipPicks) ?? 0
    swipeAltPicks = try c.decodeIfPresent(Int.self, forKey: .swipeAltPicks) ?? 0
  }

  mutating func recordCommit(correction: TypingCorrectionKind = .none) {
    wordsCommitted += 1
    autocorrects.add(correction)
  }

  mutating func recordUndo(viaChip: Bool) {
    if viaChip { undosChip += 1 } else { undosBackspace += 1 }
  }

  mutating func recordPostSpaceRetype() { postSpaceRetypes += 1 }
  mutating func recordMidWordDelete() { midWordDeletes += 1 }
  mutating func recordBarChipPick() { barChipPicks += 1 }
  mutating func recordSwipeAltPick() { swipeAltPicks += 1 }

  mutating func merge(_ other: TypingStats) {
    wordsCommitted += other.wordsCommitted
    autocorrects.merge(other.autocorrects)
    undosBackspace += other.undosBackspace
    undosChip += other.undosChip
    postSpaceRetypes += other.postSpaceRetypes
    midWordDeletes += other.midWordDeletes
    barChipPicks += other.barChipPicks
    swipeAltPicks += other.swipeAltPicks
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
  static let allowedTypingLayouts: Set<String> = [
    "outerPortrait", "outerLandscape", "innerPortrait", "innerLandscape", "unknown",
  ]
  static func normalizedTypingLayout(_ raw: String?) -> String {
    guard let raw, allowedTypingLayouts.contains(raw) else { return "unknown" }
    return raw
  }

  let build: Int
  var attempts = 0, failures = 0, discarded = 0, retries = 0, retryOffers = 0, recovered = 0
  var early = 0, reconnects = 0
  var start = Latency(), first = Latency(), repeatUse = Latency(), retry = Latency()
  var capture = Latency(), recognition = Latency(), insert = Latency()
  var engines = [EngineStats]()
  // Fixed order follows FeedbackMeter.Review. No dictionary keys from a report.
  var ratings = Array(repeating: 0, count: 7)
  // Keyed only by allowedTypingLayouts (TypingLayout rawValues + "unknown").
  var typing = [String: TypingStats]()

  init(build: Int) {
    self.build = build
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    build = try c.decode(Int.self, forKey: .build)
    attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
    failures = try c.decodeIfPresent(Int.self, forKey: .failures) ?? 0
    discarded = try c.decodeIfPresent(Int.self, forKey: .discarded) ?? 0
    retries = try c.decodeIfPresent(Int.self, forKey: .retries) ?? 0
    retryOffers = try c.decodeIfPresent(Int.self, forKey: .retryOffers) ?? 0
    recovered = try c.decodeIfPresent(Int.self, forKey: .recovered) ?? 0
    early = try c.decodeIfPresent(Int.self, forKey: .early) ?? 0
    reconnects = try c.decodeIfPresent(Int.self, forKey: .reconnects) ?? 0
    start = try c.decodeIfPresent(Latency.self, forKey: .start) ?? Latency()
    first = try c.decodeIfPresent(Latency.self, forKey: .first) ?? Latency()
    repeatUse = try c.decodeIfPresent(Latency.self, forKey: .repeatUse) ?? Latency()
    retry = try c.decodeIfPresent(Latency.self, forKey: .retry) ?? Latency()
    capture = try c.decodeIfPresent(Latency.self, forKey: .capture) ?? Latency()
    recognition = try c.decodeIfPresent(Latency.self, forKey: .recognition) ?? Latency()
    insert = try c.decodeIfPresent(Latency.self, forKey: .insert) ?? Latency()
    engines = try c.decodeIfPresent([EngineStats].self, forKey: .engines) ?? []
    ratings = try c.decodeIfPresent([Int].self, forKey: .ratings) ?? Array(repeating: 0, count: 7)
    typing = try c.decodeIfPresent([String: TypingStats].self, forKey: .typing) ?? [:]
  }

  mutating func withEngine(_ engine: Engine, change: (inout EngineStats) -> Void) {
    if let i = engines.firstIndex(where: { $0.engine == engine }) {
      change(&engines[i])
    } else {
      var row = EngineStats(engine: engine)
      change(&row)
      engines.append(row)
    }
  }

  mutating func withTyping(layout: String?, change: (inout TypingStats) -> Void) {
    let key = Self.normalizedTypingLayout(layout)
    var row = typing[key] ?? TypingStats()
    change(&row)
    typing[key] = row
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
  static func seal<T: Encodable>(_ value: T, to recipient: PublicKey, info: Data) throws -> Data {
    var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: suite, info: info)
    let ciphertext = try sender.seal(JSONEncoder().encode(value))
    return sender.encapsulatedKey + ciphertext
  }
  static func seal<T: Encodable>(_ value: T, to recipient: PublicKey, day: Int? = nil) throws
    -> Data
  {
    try seal(value, to: recipient, info: context(day))
  }
  #if os(macOS)
    static func openData(_ bytes: Data, using key: PrivateKey, info: Data) throws -> Data {
      guard (48...1_048_576).contains(bytes.count) else { throw ReportError.invalid }
      var recipient = try HPKE.Recipient(
        privateKey: key, ciphersuite: suite, info: info, encapsulatedKey: bytes.prefix(32))
      return try recipient.open(bytes.dropFirst(32))
    }
    static func open<T: Decodable>(
      _ type: T.Type, _ bytes: Data, using key: PrivateKey, info: Data
    ) throws -> T {
      let clear = try openData(bytes, using: key, info: info)
      return try JSONDecoder().decode(type, from: clear)
    }
    static func open<T: Decodable>(
      _ type: T.Type, _ bytes: Data, using key: PrivateKey, day: Int? = nil
    ) throws -> T {
      try open(type, bytes, using: key, info: context(day))
    }
  #endif
}
