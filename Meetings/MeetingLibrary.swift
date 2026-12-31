import Combine
import Foundation

struct SavedMeeting: Codable, Identifiable, Sendable {
  let id: UUID
  let date: Date
  let transcript: String
  let title: String?
}

// Transcripts are immutable. A separate deletion marker takes precedence over
// any delayed upload from an offline device. Absence alone never means delete.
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
  }

  func save(id: UUID, date: Date, transcript: String, title: String) throws {
    try local.prepare(local: true)
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let item = SavedMeeting(
      id: id, date: date, transcript: transcript, title: name.isEmpty ? nil : name)
    guard !FileManager.default.fileExists(atPath: local.file(id, deleted: true).path) else {
      throw CocoaError(.fileWriteFileExists)
    }
    if FileManager.default.fileExists(atPath: local.file(id).path) {
      guard try local.read(id).transcript == transcript else {
        throw CocoaError(.fileWriteFileExists)
      }
    } else {
      try JSONEncoder().encode(item).write(to: local.file(id), options: .atomic)
    }
    refresh()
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
          self.status =
            changes.downloading
            ? "Downloading from iCloud. Refresh to check again." : "iCloud enabled"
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
    for id in deleted.union(markers) {
      if !markers.contains(id) {
        try write(folder.file(id, deleted: true), data: Data())
      }
      if remote.contains(id) { try write(folder.file(id), data: nil) }
    }
    for item in items where !remote.contains(item.id) && !markers.contains(item.id) {
      try write(folder.file(item.id), data: JSONEncoder().encode(item))
    }
    for id in remote.subtracting(local).subtracting(deleted).subtracting(markers) {
      try Task.checkCancellation()
      let path = folder.file(id)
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
