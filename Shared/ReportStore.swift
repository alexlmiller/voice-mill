import Foundation

// The only items with after-first-unlock access are the opt-in marker and
// opaque ciphertext. All editable counters, words and preferences stay locked.
enum ReportStore {
  static var available: Bool { !ReviewRecipient.base64.isEmpty }
  private struct Control: Codable, Equatable {
    var session: UUID?
    var since: Date?
  }
  private struct Page: Codable {
    var session: UUID?
    var day = 0
    var bytes = Data()
  }
  private struct Current: Codable {
    var session: UUID?
    var day: ReviewDay?
  }
  private static let marker = "sealed.v1.control"
  private static let current = "today.v1"
  private static func slot(_ day: Int) -> String {
    "sealed.v1." + String(day % ReviewCalendar.retention)
  }
  static var recipient: ReportBox.PublicKey {
    get throws {
      guard let bytes = Data(base64Encoded: ReviewRecipient.base64) else {
        throw ReportError.invalid
      }
      return try ReportBox.PublicKey(rawRepresentation: bytes)
    }
  }
  static func configure(enabled: Bool, reset: Bool = false) throws {
    guard available else { throw ReportError.disabled }
    guard let existing = Vault.read(marker, initial: Control()) else {
      throw ReportError.unavailable
    }
    guard reset || enabled != (existing.session != nil) else { return }
    guard Vault.save(marker, Control()), Vault.save(current, Current()) else {
      throw ReportError.unavailable
    }
    for i in 0..<ReviewCalendar.retention {
      guard Vault.save(slot(i), Page()) else { throw ReportError.unavailable }
    }
    if enabled {
      _ = try recipient
      guard Vault.save(marker, Control(session: UUID(), since: Date())) else {
        throw ReportError.unavailable
      }
    }
  }
  // Keyboard is the sole recorder. Group attempts by their start day, including
  // corrections and retries crossing midnight. No editable text is accepted.
  static func record(day: Int, build: Int, _ change: (inout BuildStats) -> Void) throws {
    guard available else { throw ReportError.disabled }
    guard let control = Vault.read(marker, initial: Control()), let session = control.session,
      let saved = Vault.read(current, initial: Current())
    else { throw ReportError.unavailable }
    var next = ReviewDay(day: day)
    if saved.session == session, let existing = saved.day, existing.day == day { next = existing }
    next.update(build: build, change)
    let page = Page(
      session: session, day: day, bytes: try ReportBox.seal(next, to: recipient, day: day))
    guard Vault.read(marker, initial: Control()) == control,
      Vault.save(current, Current(session: session, day: next)),
      Vault.save(slot(day), page)
    else { throw ReportError.unavailable }
  }
  // Zero-text typing metrics recorded into BuildStats keyed by TypingLayout rawValue.
  static func recordTyping(
    day: Int = ReviewCalendar.day(), build: Int, layout: String?,
    _ change: (inout TypingStats) -> Void
  ) throws {
    try record(day: day, build: build) { row in
      row.withTyping(layout: layout, change: change)
    }
  }
  static func recordTypingBatch(
    day: Int = ReviewCalendar.day(), build: Int, deltas: [String: TypingStats]
  ) throws {
    let nonEmpty = deltas.filter { $0.value != TypingStats() }
    guard !nonEmpty.isEmpty else { return }
    try record(day: day, build: build) { row in
      for (layout, delta) in nonEmpty {
        row.withTyping(layout: layout) { $0.merge(delta) }
      }
    }
  }
  static func recordTypingCommit(
    day: Int = ReviewCalendar.day(), build: Int, layout: String?,
    correction: TypingCorrectionKind = .none
  ) throws {
    try recordTyping(day: day, build: build, layout: layout) {
      $0.recordCommit(correction: correction)
    }
  }
  static func recordTypingUndo(
    day: Int = ReviewCalendar.day(), build: Int, layout: String?, viaChip: Bool
  ) throws {
    try recordTyping(day: day, build: build, layout: layout) {
      $0.recordUndo(viaChip: viaChip)
    }
  }
  static func recordTypingPostSpaceRetype(
    day: Int = ReviewCalendar.day(), build: Int, layout: String?
  ) throws {
    try recordTyping(day: day, build: build, layout: layout) {
      $0.recordPostSpaceRetype()
    }
  }
  static func recordTypingMidWordDelete(
    day: Int = ReviewCalendar.day(), build: Int, layout: String?
  ) throws {
    try recordTyping(day: day, build: build, layout: layout) {
      $0.recordMidWordDelete()
    }
  }
  static func recordTypingBarChipPick(
    day: Int = ReviewCalendar.day(), build: Int, layout: String?
  ) throws {
    try recordTyping(day: day, build: build, layout: layout) {
      $0.recordBarChipPick()
    }
  }
  static func recordTypingSwipeAltPick(
    day: Int = ReviewCalendar.day(), build: Int, layout: String?
  ) throws {
    try recordTyping(day: day, build: build, layout: layout) {
      $0.recordSwipeAltPick()
    }
  }
  // Can run without reading the unlocked-only settings, keyboard state or day.
  static func export(now: Date = Date()) throws -> Data {
    guard available else { throw ReportError.disabled }
    guard let control = Vault.read(marker, initial: Control()) else {
      throw ReportError.unavailable
    }
    guard let session = control.session, let since = control.since else {
      throw ReportError.disabled
    }
    let today = ReviewCalendar.day(now)
    var pages = [Data]()
    for offset in 0..<ReviewCalendar.retention {
      let day = today - offset
      guard let page = Vault.read(slot(day), initial: Page()) else { throw ReportError.unavailable }
      pages.append(page.day == day && page.session == session ? page.bytes : Data())
    }
    guard Vault.read(marker, initial: Control()) == control else { throw ReportError.disabled }
    return try ReportBox.seal(
      ReviewPacket(created: now, since: since, lastUpdate: nil, pages: pages), to: recipient)
  }
}

struct ReportAttempt {
  let day: Int
  let first: Bool
  var retried = false
  var engine = Engine.unknown

  func inserted(_ stats: inout BuildStats, timing: SpeechTiming, start: Int?) {
    if let start { stats.start.add(start) }
    if retried {
      stats.recovered += 1
      stats.retry.add(timing.total)
    } else {
      if first { stats.first.add(timing.total) } else { stats.repeatUse.add(timing.total) }
      stats.capture.add(timing.capture)
      stats.recognition.add(timing.recognition)
      stats.insert.add(timing.insertion)
    }
    if timing.early { stats.early += 1 }
    if timing.route.hasPrefix("retry ·") { stats.reconnects += 1 }
    stats.withEngine(engine) {
      $0.result.inserts += 1
      if !retried { $0.finish.add(timing.total) }
    }
  }
  func score(_ stats: inout BuildStats, totals: FeedbackMeter.Totals) {
    func result(_ key: FeedbackMeter.Result) -> Int { totals.results[key.rawValue] ?? 0 }
    stats.failures += result(.failed)
    stats.discarded += result(.discarded)
    for (i, review) in FeedbackMeter.Review.allCases.enumerated() {
      stats.ratings[i] += totals.reviews[review.rawValue] ?? 0
    }
    stats.withEngine(engine) {
      $0.result.unchanged += result(.unchanged)
      $0.result.surface += result(.surfaceEdit)
      $0.result.wordChanges += result(.wordEdit)
      $0.result.words += totals.observableWords
      $0.result.edits += totals.wordEdits
    }
  }
}
