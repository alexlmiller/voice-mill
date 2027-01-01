import Combine
import Foundation

struct SavedMeeting: Codable, Identifiable, Sendable {
  let id: UUID
  let date: Date
  let transcript: String
  let title: String?
  private(set) var structuredReview: MeetingReview? = nil

  var review: MeetingReview? {
    structuredReview ?? MeetingReview(transcript: transcript)
  }
}

// Each edit writes a new immutable file and retires only its predecessor.
// Concurrent edits keep both copies. Absence alone never means delete.
private struct TranscriptFolder: Sendable {
  let url: URL

  func prepare(local: Bool) throws {
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    if local {
      var directory = url
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try directory.setResourceValues(values)
    }
  }

  func file(_ id: UUID, deleted: Bool = false) -> URL {
    url.appendingPathComponent(id.uuidString + (deleted ? ".deleted" : ".json"))
  }

  func ids(deleted: Bool) throws -> Set<UUID> {
    let files = try FileManager.default.contentsOfDirectory(
      at: url, includingPropertiesForKeys: nil)
    return Set(
      files.compactMap { file in
        // Ubiquitous items may be visible only as .name.ext.icloud placeholders.
        let name =
          file.pathExtension == "icloud"
          ? String(file.deletingPathExtension().lastPathComponent.dropFirst())
          : file.lastPathComponent
        guard name.hasSuffix(deleted ? ".deleted" : ".json") else { return nil }
        return UUID(uuidString: (name as NSString).deletingPathExtension)
      })
  }

  // The logical URL may be missing until iCloud materializes the hidden placeholder.
  func isEvicted(_ id: UUID) -> Bool {
    let path = file(id)
    let placeholder = url.appendingPathComponent("." + path.lastPathComponent + ".icloud")
    return !FileManager.default.fileExists(atPath: path.path)
      && FileManager.default.fileExists(atPath: placeholder.path)
  }

  func read(_ id: UUID) throws -> SavedMeeting {
    let value = try JSONDecoder().decode(SavedMeeting.self, from: Data(contentsOf: file(id)))
    guard value.id == id else { throw CocoaError(.fileReadCorruptFile) }
    return value
  }

  func remove(_ id: UUID) throws {
    try Data().write(to: file(id, deleted: true), options: .atomic)
    let path = file(id)
    if FileManager.default.fileExists(atPath: path.path) {
      try FileManager.default.removeItem(at: path)
    }
  }
}

@MainActor final class MeetingLibrary: ObservableObject {
  @Published private(set) var items: [SavedMeeting] = []
  private(set) var recoveryWarning: String?
  @Published private(set) var draft: SavedMeeting?
  @Published private(set) var status = ""
  @Published private(set) var syncing = false
  private let local: TranscriptFolder
  private let sample = MeetingSession.isSample
  private let preference = "MeetingSyncAccount"
  private let cloud = TranscriptSync()
  private var pending: Task<Void, Never>?

  init() {
    let directory =
      sample
      ? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      : URL.applicationSupportDirectory.appendingPathComponent("VoiceMill/MeetingTranscripts")
    local = TranscriptFolder(url: directory)
    syncing = !sample && UserDefaults.standard.data(forKey: preference) != nil
    refresh()
    do {
      if FileManager.default.fileExists(atPath: draftFile.path) {
        let restored = try JSONDecoder().decode(
          SavedMeeting.self, from: Data(contentsOf: draftFile))
        guard restored.review != nil else { throw CocoaError(.fileReadCorruptFile) }
        // A quit between saving and cleanup must not re-open a finished or deleted meeting.
        if items.contains(where: { $0.id == restored.id })
          || FileManager.default.fileExists(atPath: local.file(restored.id, deleted: true).path)
        {
          try clearDraft()
        } else {
          draft = restored
        }
      }
    } catch {
      // Preserve unreadable text locally without blocking every future recovery save.
      let backup = local.url.appendingPathComponent(UUID().uuidString + ".unreadable-draft")
      do {
        try FileManager.default.moveItem(at: draftFile, to: backup)
        recoveryWarning = "An unfinished transcript couldn’t be opened. A local copy was kept."
      } catch {
        recoveryWarning = "Couldn’t open the last draft. Finish review before closing Voice Mill."
      }
    }
  }

  // Only UUID.json and UUID.deleted files participate in sync.
  private var draftFile: URL { local.url.appendingPathComponent("recovery.draft") }

  func saveDraft(id: UUID, date: Date, review: MeetingReview, title: String) throws {
    try local.prepare(local: true)
    if FileManager.default.fileExists(atPath: draftFile.path), draft?.id != id {
      throw CocoaError(.fileWriteFileExists)
    }
    let item = SavedMeeting(
      id: id, date: date, transcript: review.transcript, title: title,
      structuredReview: review)
    try JSONEncoder().encode(item).write(to: draftFile, options: .atomic)
    draft = item
  }

  func clearDraft() throws {
    if FileManager.default.fileExists(atPath: draftFile.path) {
      try FileManager.default.removeItem(at: draftFile)
    }
    draft = nil
  }

  func save(
    id: UUID, date: Date, transcript: String, title: String,
    review: MeetingReview? = nil
  ) throws {
    try store(id: id, date: date, transcript: transcript, title: title, review: review)
    refresh()
  }

  @discardableResult
  func update(_ item: SavedMeeting, review: MeetingReview, title: String) throws -> SavedMeeting {
    let transcript = review.transcript
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !FileManager.default.fileExists(atPath: local.file(item.id, deleted: true).path),
      FileManager.default.fileExists(atPath: local.file(item.id).path)
    else { throw CocoaError(.fileReadNoSuchFile) }
    if item.transcript == transcript && (item.title ?? "") == trimmed,
      item.structuredReview == nil || item.structuredReview == review
    {
      return item
    }
    let replacement = try store(
      id: UUID(), date: item.date, transcript: transcript,
      title: trimmed, review: review)
    defer { refresh() }
    try local.remove(item.id)
    return replacement
  }

  @discardableResult
  private func store(
    id: UUID, date: Date, transcript: String, title: String,
    review: MeetingReview?
  ) throws -> SavedMeeting {
    try local.prepare(local: true)
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let item = SavedMeeting(
      id: id, date: date, transcript: transcript, title: name.isEmpty ? nil : name,
      structuredReview: review)
    guard !FileManager.default.fileExists(atPath: local.file(id, deleted: true).path) else {
      throw CocoaError(.fileWriteFileExists)
    }
    if FileManager.default.fileExists(atPath: local.file(id).path) {
      let existing = try local.read(id)
      guard existing.transcript == transcript, existing.title == item.title else {
        throw CocoaError(.fileWriteFileExists)
      }
      return existing
    }
    try JSONEncoder().encode(item).write(to: local.file(id), options: .atomic)
    return item
  }

  func delete(_ item: SavedMeeting) {
    do {
      try local.remove(item.id)
      refresh()
    } catch { status = "Couldn’t delete the local transcript." }
  }

  func setSync(_ enabled: Bool) {
    pending?.cancel()
    syncing = false
    guard !sample else {
      status = "Sample meetings stay local."
      return
    }
    UserDefaults.standard.removeObject(forKey: preference)
    if enabled {
      guard let account = TranscriptSync.account() else {
        status = "iCloud is unavailable. Meetings stay on this device."
        return
      }
      UserDefaults.standard.set(account, forKey: preference)
      syncing = true
    }
    refresh()
  }

  func refreshIfIdle() {
    if pending == nil { refresh() }
  }

  func refresh() {
    pending?.cancel()
    pending = nil
    do {
      try local.prepare(local: true)
      let deleted = try local.ids(deleted: true)
      let ids = try local.ids(deleted: false).subtracting(deleted)
      items = ids.compactMap { try? local.read($0) }.sorted { $0.date > $1.date }
      guard items.count == ids.count else {
        status = "Some local transcripts couldn’t be read."
        return
      }
      guard syncing, !sample, let account = UserDefaults.standard.data(forKey: preference) else {
        status = "On this device"
        return
      }
      status = "Checking iCloud…"
      pending = Task { [weak self, cloud, local, items] in
        defer { if !Task.isCancelled { self?.pending = nil } }
        do {
          let changes = try await cloud.exchange(items, deleted: deleted, account: account)
          try Task.checkCancellation()
          guard let self else { return }
          for id in changes.removed { try local.remove(id) }
          for item in changes.added {
            try JSONEncoder().encode(item).write(to: local.file(item.id), options: .atomic)
          }
          self.items = (items.filter { !changes.removed.contains($0.id) } + changes.added)
            .sorted { $0.date > $1.date }
          if changes.downloadFailed {
            self.status = "Some transcripts couldn’t download. Check iCloud and refresh."
          } else {
            self.status =
              changes.downloading
              ? "Downloading from iCloud. Refresh to check again." : "iCloud enabled"
          }
        } catch {
          if !Task.isCancelled {
            self?.status = "iCloud sync paused. Local transcripts remain available."
          }
        }
      }
    } catch { status = "Couldn’t open the local transcript library." }
  }
}

private actor TranscriptSync {
  struct Changes: Sendable {
    var added = [SavedMeeting]()
    var removed = Set<UUID>()
    var downloading = false
    var downloadFailed = false
  }

  nonisolated static func account() -> Data? {
    guard Bundle.main.object(forInfoDictionaryKey: "VoiceMillMeetingCloud") as? Bool == true,
      let token = FileManager.default.ubiquityIdentityToken
    else { return nil }
    return try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
  }

  func exchange(_ items: [SavedMeeting], deleted: Set<UUID>, account: Data) throws -> Changes {
    try Task.checkCancellation()
    guard Self.account() == account,
      let container = FileManager.default.url(forUbiquityContainerIdentifier: nil),
      Self.account() == account
    else { throw CocoaError(.fileNoSuchFile) }
    let folder = TranscriptFolder(url: container.appendingPathComponent("MeetingTranscripts"))
    try folder.prepare(local: false)
    return try reconcile(items, deleted: deleted, folder: folder)
  }

  func reconcile(_ items: [SavedMeeting], deleted: Set<UUID>, folder: TranscriptFolder) throws
    -> Changes
  {
    var result = Changes()
    let local = Set(items.map(\.id))
    let remote = try folder.ids(deleted: false)
    let markers = try folder.ids(deleted: true)
    result.removed = local.intersection(markers)
    // Stage replacements before retiring any previous version.
    for item in items where !remote.contains(item.id) && !markers.contains(item.id) {
      try write(folder.file(item.id), data: JSONEncoder().encode(item))
    }
    for id in deleted.union(markers) {
      if !markers.contains(id) {
        try write(folder.file(id, deleted: true), data: Data())
      }
      if remote.contains(id) {
        if folder.isEvicted(id) {
          // The marker already prevents import. Coordinate removal once the file is available.
          try? FileManager.default.startDownloadingUbiquitousItem(at: folder.file(id))
        } else {
          try write(folder.file(id), data: nil)
        }
      }
    }
    for id in remote.subtracting(local).subtracting(deleted).subtracting(markers) {
      try Task.checkCancellation()
      let path = folder.file(id)
      if folder.isEvicted(id) {
        do {
          try FileManager.default.startDownloadingUbiquitousItem(at: path)
          result.downloading = true
        } catch {
          result.downloadFailed = true
        }
        continue
      }
      if try path.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        .ubiquitousItemDownloadingStatus == .notDownloaded
      {
        try FileManager.default.startDownloadingUbiquitousItem(at: path)
        result.downloading = true
        continue
      }
      var error: NSError?
      var read: Result<SavedMeeting, Error>?
      NSFileCoordinator().coordinate(readingItemAt: path, options: [], error: &error) { url in
        read = Result { try JSONDecoder().decode(SavedMeeting.self, from: Data(contentsOf: url)) }
      }
      if let error { throw error }
      guard let item = try read?.get(), item.id == id else {
        throw CocoaError(.fileReadCorruptFile)
      }
      result.added.append(item)
    }
    return result
  }

  private func write(_ path: URL, data: Data?) throws {
    try Task.checkCancellation()
    var error: NSError?
    var failure: Error?
    NSFileCoordinator().coordinate(
      writingItemAt: path, options: data == nil ? .forDeleting : [],
      error: &error
    ) { url in
      do {
        try Task.checkCancellation()
        if let data {
          if !FileManager.default.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
          }
        } else {
          try FileManager.default.removeItem(at: url)
        }
      } catch { failure = error }
    }
    if let error { throw error }
    if let failure { throw failure }
  }
}
