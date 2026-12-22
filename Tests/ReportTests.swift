import CryptoKit
import Foundation

enum ReviewRecipient {
  static let key = ReportBox.PrivateKey()
  static var base64 = key.publicKey.rawRepresentation.base64EncodedString()
}
enum Vault {
  static var stored = [String: Data]()
  static var locked = false
  static func read<T: Decodable>(_ key: String, initial: T) -> T? {
    precondition(!locked || key.hasPrefix("sealed.v1."), "export read private records")
    guard let raw = stored[key] else { return initial }
    return try? JSONDecoder().decode(T.self, from: raw)
  }
  static func save<T: Encodable>(_ key: String, _ value: T) -> Bool {
    precondition(!locked)
    stored[key] = try! JSONEncoder().encode(value)
    return true
  }
}
@main enum ReportTests {
  static func main() throws {
    let key = ReviewRecipient.key
    let marker = "Julian Confidential"
    precondition((try? ReportStore.export()) == nil)
    try ReportStore.configure(enabled: true)
    // An upgrade to a shared build must neither export nor erase a private session.
    let initial = Vault.stored
    let configured = ReviewRecipient.base64
    ReviewRecipient.base64 = ""
    precondition(!ReportStore.available)
    do { try ReportStore.configure(enabled: true, reset: true); preconditionFailure() }
    catch ReportError.disabled {}
    do { try ReportStore.record(day: 1, build: 37) { _ in }; preconditionFailure() }
    catch ReportError.disabled {}
    do { _ = try ReportStore.export(); preconditionFailure() } catch ReportError.disabled {}
    precondition(Vault.stored == initial)
    ReviewRecipient.base64 = configured
    let now = Date()
    let today = ReviewCalendar.day(now)
    precondition(Engine("Nemotron") == .nemotron && Engine("unknown route") == .unknown)
    let first = ReportAttempt(day: today, first: true, retried: false, engine: Engine("Parakeet"))
    let later = ReportAttempt(
      day: today, first: false, retried: false, engine: Engine("Apple Dictation"))
    var stats = Metrics()
    let observation = stats.score(.bounded(inserted: marker, revised: "Julia Confidential"), .name)
    let t = SpeechTiming(
      capture: 8, recognition: 342, insertion: 12, inference: 512, early: true, route: marker,
      total: 362)
    try ReportStore.record(day: today, build: 5) { row in
      row.attempts += 1
      first.inserted(&row, timing: t, start: 110)
      first.score(&row, totals: observation)
    }
    try ReportStore.record(day: today, build: 5) { row in
      row.attempts += 1
      later.inserted(&row, timing: t, start: 90)
    }
    let tomorrow = ReviewCalendar.calendar.date(byAdding: .day, value: 1, to: now)!
    Vault.locked = true
    let file = try ReportStore.export(now: tomorrow)
    precondition(file.range(of: Data(marker.utf8)) == nil)
    let packet = try ReportBox.open(ReviewPacket.self, file, using: key)
    precondition(packet.pages[0].isEmpty && packet.pages[1].count > 48)
    let day = try ReportBox.open(ReviewDay.self, packet.pages[1], using: key, day: today)
    let plain = try JSONEncoder().encode(day)
    precondition(
      plain.range(of: Data(marker.utf8)) == nil && plain.range(of: Data("Julia".utf8)) == nil)
    precondition(day.builds.count == 1 && day.builds[0].attempts == 2)
    precondition(day.builds[0].first.values == [362] && day.builds[0].repeatUse.values == [362])
    let review = try Reader.analyze(file, key: key, weekly: false, now: tomorrow)
    let counts = (review["current"] as! [String: Any])["counts"] as! [String: Int]
    precondition(
      counts["attempts"] == 2 && counts["inserts"] == 2 && counts["verified"] == 1
        && counts["wordEdits"] == 1 && counts["rated.name"] == 1
        && counts["unverifiedOrPending"] == 1)
    let summary = try JSONSerialization.data(withJSONObject: review)
    precondition(
      summary.range(of: Data(marker.utf8)) == nil && summary.range(of: Data("values".utf8)) == nil)
    var modified = file
    modified[60] ^= 1
    precondition((try? Reader.analyze(modified, key: key, weekly: false, now: tomorrow)) == nil)
    precondition(
      (try? Reader.analyze(file, key: ReportBox.PrivateKey(), weekly: true, now: tomorrow)) == nil)
    let nextWeek = ReviewCalendar.calendar.date(byAdding: .day, value: 9, to: now)!
    let week = try Reader.analyze(
      ReportStore.export(now: nextWeek), key: key, weekly: true, now: nextWeek)
    precondition((week["comparison"] as! [String: Any])["daysWithRecords"] as? Int == 1)
    let late = ReviewCalendar.calendar.date(byAdding: .day, value: 16, to: now)!
    let expired = try ReportBox.open(ReviewPacket.self, ReportStore.export(now: late), using: key)
    precondition(expired.pages.allSatisfy(\.isEmpty))
    let stale = try Reader.analyze(file, key: key, weekly: false, now: late)
    precondition(stale["status"] as? String == "stale")
    Vault.locked = false
    try ReportStore.configure(enabled: true, reset: true)
    let reset = try ReportBox.open(ReviewPacket.self, ReportStore.export(), using: key)
    precondition(reset.pages.allSatisfy(\.isEmpty))
    try ReportStore.configure(enabled: false)
    precondition((try? ReportStore.export()) == nil)
    var lat = Latency()
    lat.add(1900)
    for _ in 0..<120 { lat.add(90) }
    precondition(
      lat.count == 121 && lat.worst == 1900 && lat.summary["median"] == 90
        && lat.values.count == 100)
    print(
      "Encrypted export, locked-record isolation, correction counts, aggregation, retention, reset and integrity passed"
    )
  }
}
