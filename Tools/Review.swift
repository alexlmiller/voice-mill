import CryptoKit
import Foundation
import Security

// The installed executable keeps the recipient private key in the Mac's
// login Keychain. No command exports it or prints the decrypted packet.
enum ReviewKey {
  static let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: AppIdentity.base + ".feedback",
    kSecAttrAccount as String: "recipient.v1",
  ]
  static func load(create: Bool = false) throws -> ReportBox.PrivateKey {
    var q = query
    q[kSecReturnData as String] = true
    var value: CFTypeRef?
    let result = SecItemCopyMatching(q as CFDictionary, &value)
    if result == errSecItemNotFound && create {
      let key = ReportBox.PrivateKey()
      var item = query
      item[kSecValueData as String] = key.rawRepresentation
      guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
        throw ReportError.unavailable
      }
      return key
    }
    guard result == errSecSuccess, let data = value as? Data else { throw ReportError.unavailable }
    return try ReportBox.PrivateKey(rawRepresentation: data)
  }
}

extension Latency {
  mutating func include(_ x: Latency) throws {
    guard x.count >= 0, x.count <= 100000, x.values.count == min(100, x.count),
      (0...300000).contains(x.worst), x.values.allSatisfy({ (0...x.worst).contains($0) })
    else { throw ReportError.invalid }
    values += x.values
    count += x.count
    worst = max(worst, x.worst)
  }
  var summary: [String: Int] {
    guard !values.isEmpty else { return ["n": 0] }
    let sorted = values.sorted()
    return [
      "n": count, "samples": sorted.count,
      "median": (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2,
      "p95": sorted[(95 * sorted.count - 1) / 100], "max": worst,
    ]
  }
}
struct Analysis {
  var counts = [String: Int]()
  var timings = [String: Latency]()
  var typingTotal = TypingStats()
  var typingByLayout = [String: TypingStats]()
  mutating func count(_ name: String, _ number: Int) throws {
    guard (0...10_000_000).contains(number) else { throw ReportError.invalid }
    counts[name, default: 0] += number
  }
  private func validate(_ number: Int) throws {
    guard (0...10_000_000).contains(number) else { throw ReportError.invalid }
  }
  mutating func add(_ row: BuildStats) throws {
    guard row.build > 0, row.build < 1_000_000, row.ratings.count == 7,
      row.engines.count <= Engine.allCases.count,
      row.typing.count <= BuildStats.allowedTypingLayouts.count
    else { throw ReportError.invalid }
    for (key, v) in [
      "attempts": row.attempts, "failed": row.failures, "discarded": row.discarded,
      "retryTaps": row.retries,
      "retryOffers": row.retryOffers, "recovered": row.recovered, "overlapped": row.early,
      "reconnects": row.reconnects,
    ] {
      try count(key, v)
    }
    for (key, v) in zip(
      ["good", "misheard", "name", "clipped", "cleanup", "rephrased", "unsure"], row.ratings)
    {
      try count("rated." + key, v)
    }
    for (name, t) in [
      "micStart": row.start, "firstStop": row.first, "repeatStop": row.repeatUse,
      "retry": row.retry,
      "capture": row.capture, "recognition": row.recognition, "insert": row.insert,
    ] {
      try timings[name, default: Latency()].include(t)
    }
    for item in row.engines {
      let key = String(describing: item.engine)
      let r = item.result
      for (field, n) in [
        "inserts": r.inserts, "unchanged": r.unchanged, "surface": r.surface,
        "wordChanges": r.wordChanges,
        "words": r.words, "wordEdits": r.edits,
      ] {
        try count(key + "." + field, n)
        try count(field, n)
      }
      try timings[key + ".stop", default: Latency()].include(item.finish)
      try timings["stop", default: Latency()].include(item.finish)
    }
    for (layout, stats) in row.typing {
      guard BuildStats.allowedTypingLayouts.contains(layout) else { throw ReportError.invalid }
      for n in [
        stats.wordsCommitted, stats.autocorrects.spelling, stats.autocorrects.realWord,
        stats.autocorrects.contraction, stats.autocorrects.split, stats.autocorrects.merge,
        stats.autocorrects.lookahead, stats.undosBackspace, stats.undosChip,
        stats.postSpaceRetypes, stats.midWordDeletes, stats.barChipPicks, stats.swipeAltPicks,
      ] {
        try validate(n)
      }
      typingTotal.merge(stats)
      typingByLayout[layout, default: TypingStats()].merge(stats)
    }
  }
  private func typingSummary(_ stats: TypingStats) -> [String: Any] {
    let undoRate = (stats.undoRate * 10000).rounded() / 10000
    let retypeRate = (stats.retypeRate * 10000).rounded() / 10000
    return [
      "wordsCommitted": stats.wordsCommitted,
      "totalAutocorrects": stats.totalAutocorrects,
      "autocorrects": [
        "spelling": stats.autocorrects.spelling,
        "realWord": stats.autocorrects.realWord,
        "contraction": stats.autocorrects.contraction,
        "split": stats.autocorrects.split,
        "merge": stats.autocorrects.merge,
        "lookahead": stats.autocorrects.lookahead,
      ],
      "undosBackspace": stats.undosBackspace,
      "undosChip": stats.undosChip,
      "totalUndos": stats.totalUndos,
      "postSpaceRetypes": stats.postSpaceRetypes,
      "midWordDeletes": stats.midWordDeletes,
      "barChipPicks": stats.barChipPicks,
      "swipeAltPicks": stats.swipeAltPicks,
      "undoRate": undoRate,
      "retypeRate": retypeRate,
    ]
  }
  var summary: [String: Any] {
    var c = counts.filter { $0.value > 0 }
    let observed =
      (counts["unchanged"] ?? 0) + (counts["surface"] ?? 0) + (counts["wordChanges"] ?? 0)
    c["verified"] = observed
    c["unverifiedOrPending"] = max(
      0, (counts["attempts"] ?? 0) - observed - (counts["failed"] ?? 0) - (counts["discarded"] ?? 0)
    )
    var out: [String: Any] = [
      "counts": c,
      "ms": timings.filter { $0.value.count > 0 }.mapValues(\.summary),
    ]
    if typingTotal != TypingStats() {
      var typing = typingSummary(typingTotal)
      var layouts = [String: Any]()
      for (layout, stats) in typingByLayout where stats != TypingStats() {
        layouts[layout] = typingSummary(stats)
      }
      typing["layouts"] = layouts
      out["typing"] = typing
    }
    return out
  }
}
enum Reader {
  static func analyze(_ bytes: Data, key: ReportBox.PrivateKey, weekly: Bool, now: Date = Date())
    throws -> [String: Any]
  {
    let packet = try ReportBox.open(ReviewPacket.self, bytes, using: key)
    guard packet.pages.count == ReviewCalendar.retention,
      packet.created.timeIntervalSince1970.isFinite, packet.since.timeIntervalSince1970.isFinite,
      packet.created <= now.addingTimeInterval(600), packet.created >= packet.since,
      packet.since.timeIntervalSince1970 >= 1_700_000_000
    else { throw ReportError.invalid }
    let calendar = ReviewCalendar.calendar
    let today = ReviewCalendar.day(now)
    let exportDay = ReviewCalendar.day(packet.created)
    let first = ReviewCalendar.day(packet.since)
    var days = [ReviewDay]()
    for (offset, page) in packet.pages.enumerated() where !page.isEmpty {
      let day = exportDay - offset
      let value = try ReportBox.open(ReviewDay.self, page, using: key, day: day)
      guard value.day == day, day >= first, value.builds.count <= 16 else {
        throw ReportError.invalid
      }
      days.append(value)
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "yyyy-MM-dd"
    func label(_ day: Int) -> String {
      formatter.string(from: calendar.date(byAdding: .day, value: day - today, to: now)!)
    }
    func period(_ start: Int, _ end: Int) throws -> [String: Any] {
      var total = Analysis()
      var versions = [Int: Analysis]()
      let rows = days.filter { $0.day >= start && $0.day < end }
      for day in rows {
        for row in day.builds {
          try total.add(row)
          try versions[row.build, default: Analysis()].add(row)
        }
      }
      var result = total.summary
      result["builds"] = Dictionary(
        uniqueKeysWithValues: versions.map { (String($0.key), $0.value.summary) })
      result["from"] = label(start)
      result["through"] = label(end - 1)
      result["daysWithRecords"] = rows.count
      result["partial"] =
        start <= first || end > exportDay || start <= exportDay - packet.pages.count
      return result
    }
    return [
      "status": exportDay < today ? "stale" : "current", "zone": calendar.timeZone.identifier,
      "exportDate": label(exportDay), "enrolled": label(first),
      "current": try period(today - (weekly ? 7 : 1), today),
      "comparison": try period(today - (weekly ? 14 : 8), today - (weekly ? 7 : 1)),
    ]
  }
}
struct TraceImportSummary: Codable, Equatable {
  let totalInBundle: Int
  let added: Int
  let duplicates: Int
  let byFailureKind: [String: Int]
  let byLayout: [String: Int]
}

enum TraceReader {
  static let magic = Data("VMTR0001".utf8)
  static let maxBundleBytes = 32 * 1024 * 1024
  static let maxEnvelopeBytes = 65_536
  static var info: Data { Data((AppIdentity.base + ".typing-traces.v1").utf8) }

  static func parseFrames(_ data: Data) throws -> [Data] {
    guard data.count <= maxBundleBytes else { throw ReportError.invalid }
    guard !data.isEmpty else { return [] }
    guard data.count >= magic.count, data.prefix(magic.count) == magic else {
      throw ReportError.invalid
    }
    var envelopes = [Data]()
    var offset = magic.count
    while offset < data.count {
      guard offset + 4 <= data.count else { throw ReportError.invalid }
      let len =
        (Int(data[offset]) << 24)
        | (Int(data[offset + 1]) << 16)
        | (Int(data[offset + 2]) << 8)
        | Int(data[offset + 3])
      offset += 4
      guard (48...maxEnvelopeBytes).contains(len), offset + len <= data.count else {
        throw ReportError.invalid
      }
      envelopes.append(Data(data[offset..<(offset + len)]))
      offset += len
    }
    return envelopes
  }

  static func importBundle(
    _ bundleData: Data, key: ReportBox.PrivateKey, outputURL: URL
  ) throws -> TraceImportSummary {
    let envelopes = try parseFrames(bundleData)
    let fm = FileManager.default
    var seenIDs = Set<String>()
    var needsLeadingNewline = false
    if fm.fileExists(atPath: outputURL.path) {
      let existingData = try Data(contentsOf: outputURL)
      if let lastByte = existingData.last, lastByte != 0x0A {
        needsLeadingNewline = true
      }
      let existingText = String(decoding: existingData, as: UTF8.self)
      for line in existingText.split(separator: "\n", omittingEmptySubsequences: true) {
        if let raw = line.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
          let id = obj["id"] as? String
        {
          seenIDs.insert(id)
        }
      }
    }

    var added = 0
    var duplicates = 0
    var byFailureKind = [String: Int]()
    var byLayout = [String: Int]()
    var appended = Data()

    for envelope in envelopes {
      let clear = try ReportBox.openData(envelope, using: key, info: info)
      guard let obj = try JSONSerialization.jsonObject(with: clear) as? [String: Any],
        let id = obj["id"] as? String, !id.isEmpty,
        let failureKind = obj["failureKind"] as? String, !failureKind.isEmpty
      else { throw ReportError.invalid }
      if seenIDs.contains(id) {
        duplicates += 1
        continue
      }
      seenIDs.insert(id)
      added += 1
      byFailureKind[failureKind, default: 0] += 1
      if let layout = obj["layout"] as? String, !layout.isEmpty {
        byLayout[layout, default: 0] += 1
      }
      let compact = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
      if needsLeadingNewline && appended.isEmpty {
        appended.append(0x0A)
      }
      appended.append(compact)
      appended.append(0x0A)
    }

    if !appended.isEmpty {
      try fm.createDirectory(
        at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      if fm.fileExists(atPath: outputURL.path) {
        let handle = try FileHandle(forWritingTo: outputURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: appended)
      } else {
        try appended.write(to: outputURL, options: .atomic)
      }
    }

    return TraceImportSummary(
      totalInBundle: envelopes.count,
      added: added,
      duplicates: duplicates,
      byFailureKind: byFailureKind,
      byLayout: byLayout
    )
  }
}

#if !REPORT_TESTS
@main struct VoiceMillReview {
  static func main() {
    do {
      let args = Array(CommandLine.arguments.dropFirst())
      let mode = args.first
      guard ["provision", "verify", "daily", "weekly", "traces"].contains(mode) else {
        throw ReportError.invalid
      }
      let key = try ReviewKey.load(create: mode == "provision")
      if mode == "provision" {
        print(key.publicKey.rawRepresentation.base64EncodedString())
        return
      }
      if mode == "verify" {
        let sample = ReviewDay(day: 1)
        let bytes = try ReportBox.seal(sample, to: key.publicKey, day: 1)
        let result = try ReportBox.open(ReviewDay.self, bytes, using: key, day: 1)
        guard result.day == 1 else { throw ReportError.invalid }
        print(
          "Mac Keychain recipient verified", key.publicKey.rawRepresentation.base64EncodedString())
        return
      }
      if mode == "traces" {
        let rest = Array(args.dropFirst())
        var inputPath: String?
        var outPath = ".local/typing-corpus/traces.jsonl"
        var i = 0
        while i < rest.count {
          if rest[i] == "--out" {
            guard i + 1 < rest.count else { throw ReportError.invalid }
            outPath = rest[i + 1]
            i += 2
          } else if inputPath == nil {
            inputPath = rest[i]
            i += 1
          } else {
            throw ReportError.invalid
          }
        }
        guard let inputPath else { throw ReportError.invalid }
        let inputURL = URL(fileURLWithPath: inputPath)
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
          throw ReportError.unavailable
        }
        let info = try inputURL.resourceValues(forKeys: [
          .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
        ])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
          let n = info.fileSize, n > 0, n <= TraceReader.maxBundleBytes
        else { throw ReportError.invalid }
        let summary = try TraceReader.importBundle(
          Data(contentsOf: inputURL), key: key, outputURL: URL(fileURLWithPath: outPath))
        print(
          "Imported \(summary.added) new trace(s) (\(summary.duplicates) duplicate(s), \(summary.totalInBundle) in bundle) -> \(outPath)"
        )
        if !summary.byFailureKind.isEmpty {
          let kinds = summary.byFailureKind.keys.sorted().map {
            "\($0)=\(summary.byFailureKind[$0] ?? 0)"
          }.joined(separator: ", ")
          print("Failure kinds: \(kinds)")
        }
        if !summary.byLayout.isEmpty {
          let layouts = summary.byLayout.keys.sorted().map {
            "\($0)=\(summary.byLayout[$0] ?? 0)"
          }.joined(separator: ", ")
          print("Layouts: \(layouts)")
        }
        return
      }
      let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(
          "Library/Mobile Documents/iCloud~is~workflow~my~workflows/Documents", isDirectory: true)
      let file = dir.appendingPathComponent(ReportBox.file)
      guard FileManager.default.fileExists(atPath: file.path) else {
        print(#"{"status":"awaiting_sync_or_missing"}"#)
        return
      }
      let info = try file.resourceValues(forKeys: [
        .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey,
      ])
      guard info.isRegularFile == true, info.isSymbolicLink != true, let n = info.fileSize, n > 0,
        n <= 1_048_576
      else { throw ReportError.invalid }
      if let status = info.ubiquitousItemDownloadingStatus, status != .current {
        try FileManager.default.startDownloadingUbiquitousItem(at: file)
        print(#"{"status":"downloading"}"#)
        return
      }
      let summary = try Reader.analyze(Data(contentsOf: file), key: key, weekly: mode == "weekly")
      let data = try JSONSerialization.data(withJSONObject: summary, options: .sortedKeys)
      print(String(decoding: data, as: UTF8.self))
    } catch {
      print(#"{"status":"unreadable_or_invalid"}"#)
      exit(1)
    }
  }
}

#endif
