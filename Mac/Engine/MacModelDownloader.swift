import Foundation
import Observation

enum MacModelDownloadState: Equatable, Sendable {
  case notInstalled
  case downloading(fraction: Double, completedFiles: Int, totalFiles: Int, label: String)
  case verifying
  case installed
  case failed(String)

  var isBusy: Bool {
    switch self {
    case .downloading, .verifying: return true
    default: return false
    }
  }
}

/// On-demand speech model downloader for Voice Mill for Mac.
/// Uses an R2 / release `.aar` mirror when `VoiceMillModelBaseURL` is configured,
/// and otherwise pulls pinned files directly from Hugging Face with full per-file SHA-256 verification.
@MainActor
@Observable
final class MacModelDownloader {
  var states: [SpeechModelID: MacModelDownloadState] = [:]
  var onModelInstalled: ((SpeechModelID) -> Void)?

  private var activeTasks: [SpeechModelID: Task<Void, Never>] = [:]
  private var suppressedAuto: Set<SpeechModelID> = []

  init() {
    refresh()
  }

  func state(for id: SpeechModelID) -> MacModelDownloadState {
    states[id] ?? (isInstalled(id) ? .installed : .notInstalled)
  }

  func isInstalled(_ id: SpeechModelID) -> Bool {
    switch id {
    case .fluidSpeechPro:
      return ModelStore.isInstalled(.fluidSpeechPro)
        || MacSpeechEngine.modelDirectory(named: "fluid-speech-pro") != nil
    case .nemotron:
      return ModelStore.isInstalled(.nemotron)
        || MacSpeechEngine.modelDirectory(named: "nemotron") != nil
    case .parakeet:
      return ModelStore.isInstalled(.parakeet)
        || MacSpeechEngine.modelDirectory(named: "parakeet") != nil
    }
  }

  func refresh() {
    for id in [SpeechModelID.fluidSpeechPro, .nemotron] {
      if let current = states[id], current.isBusy { continue }
      if isInstalled(id) {
        states[id] = .installed
      } else if case .failed = states[id] {
        continue
      } else {
        states[id] = .notInstalled
      }
    }
  }

  func ensureDefaultModelIfNeeded() {
    refresh()
    guard !suppressedAuto.contains(.fluidSpeechPro) else { return }
    if MacSpeechEngine.primaryModelDirectory() == nil,
      case .notInstalled = state(for: .fluidSpeechPro)
    {
      start(.fluidSpeechPro)
    }
  }

  func start(_ id: SpeechModelID) {
    if isInstalled(id) {
      states[id] = .installed
      return
    }
    if let current = states[id], current.isBusy { return }
    guard let spec = ModelStore.spec(for: id) else {
      states[id] = .failed("Model catalog unavailable.")
      return
    }
    suppressedAuto.remove(id)
    activeTasks[id]?.cancel()

    let archiveURL = ModelStore.downloadURL(for: spec)
    let directFiles = ModelStore.directFileURLs(for: spec)
    guard archiveURL != nil || directFiles != nil else {
      states[id] = .failed("No download source configured for \(id.displayName).")
      return
    }

    let totalFiles = directFiles?.count ?? 1
    let sizeLabel = Self.formatBytes(spec.archiveBytes)
    states[id] = .downloading(
      fraction: 0,
      completedFiles: 0,
      totalFiles: totalFiles,
      label: archiveURL != nil ? "Downloading archive (\(sizeLabel))…" : "Connecting to Hugging Face…"
    )

    activeTasks[id] = Task { [weak self] in
      do {
        if let archiveURL {
          try await self?.downloadAndInstallArchive(from: archiveURL, spec: spec)
        } else if let directFiles {
          try await self?.downloadAndInstallFromHuggingFace(files: directFiles, spec: spec)
        }
        guard !Task.isCancelled else { return }
        await MainActor.run {
          guard let self else { return }
          self.activeTasks.removeValue(forKey: id)
          self.states[id] = .installed
          self.onModelInstalled?(id)
        }
      } catch is CancellationError {
        await MainActor.run {
          guard let self else { return }
          self.activeTasks.removeValue(forKey: id)
          self.states[id] = self.isInstalled(id) ? .installed : .notInstalled
        }
      } catch {
        let message = error.localizedDescription
        await MainActor.run {
          guard let self else { return }
          self.activeTasks.removeValue(forKey: id)
          self.states[id] = .failed(message)
        }
      }
    }
  }

  func cancel(_ id: SpeechModelID) {
    suppressedAuto.insert(id)
    activeTasks.removeValue(forKey: id)?.cancel()
    states[id] = isInstalled(id) ? .installed : .notInstalled
  }

  func remove(_ id: SpeechModelID) {
    suppressedAuto.insert(id)
    activeTasks.removeValue(forKey: id)?.cancel()
    try? ModelStore.remove(id)
    states[id] = isInstalled(id) ? .installed : .notInstalled
  }

  static func formatBytes(_ bytes: Int64) -> String {
    let mb = Double(bytes) / (1024.0 * 1024.0)
    return "\(Int(mb.rounded())) MB"
  }

  // MARK: - Download Implementations

  nonisolated private static func makeSession() -> URLSession {
    let config = URLSessionConfiguration.default
    config.waitsForConnectivity = true
    config.timeoutIntervalForRequest = 60
    config.timeoutIntervalForResource = 3600
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
  }

  private func downloadAndInstallArchive(from url: URL, spec: SpeechModelSpec) async throws {
    let session = Self.makeSession()
    defer { session.finishTasksAndInvalidate() }
    let (tempFile, response) = try await session.download(from: url)
    defer { try? FileManager.default.removeItem(at: tempFile) }
    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
      throw NSError(
        domain: "VoiceMillModelDownload",
        code: http.statusCode,
        userInfo: [NSLocalizedDescriptionKey: "Download failed (HTTP \(http.statusCode))."]
      )
    }
    try Task.checkCancellation()
    await MainActor.run {
      self.states[spec.id] = .verifying
    }
    _ = try await Task.detached(priority: .userInitiated) {
      try ModelInstaller.install(archiveURL: tempFile, spec: spec)
    }.value
  }

  private func downloadAndInstallFromHuggingFace(
    files: [(relativePath: String, url: URL)],
    spec: SpeechModelSpec
  ) async throws {
    let fm = FileManager.default
    let staging = fm.temporaryDirectory
      .appendingPathComponent("voicemill-hf-\(spec.id.rawValue)-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: staging) }

    let session = Self.makeSession()
    defer { session.finishTasksAndInvalidate() }

    let total = files.count
    var completed = 0
    var bytesDownloaded: Int64 = 0

    for entry in files {
      try Task.checkCancellation()
      let fileName = (entry.relativePath as NSString).lastPathComponent
      let progressLabel = "\(completed + 1)/\(total) · \(fileName)"
      let currentFraction = Double(completed) / Double(max(total, 1))
      await MainActor.run {
        self.states[spec.id] = .downloading(
          fraction: currentFraction,
          completedFiles: completed,
          totalFiles: total,
          label: progressLabel
        )
      }

      let (tempFile, response) = try await session.download(from: entry.url)
      if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
        try? fm.removeItem(at: tempFile)
        throw NSError(
          domain: "VoiceMillModelDownload",
          code: http.statusCode,
          userInfo: [NSLocalizedDescriptionKey: "Hugging Face returned HTTP \(http.statusCode) for \(entry.relativePath)."]
        )
      }

      let dest = staging.appendingPathComponent(entry.relativePath, isDirectory: false)
      try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
      try fm.moveItem(at: tempFile, to: dest)

      if let size = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value {
        bytesDownloaded += size
      }
      completed += 1
      let doneFraction = Double(completed) / Double(max(total, 1))
      let mbLabel = Self.formatBytes(bytesDownloaded)
      await MainActor.run {
        self.states[spec.id] = .downloading(
          fraction: doneFraction,
          completedFiles: completed,
          totalFiles: total,
          label: "\(completed)/\(total) files (\(mbLabel))"
        )
      }
    }

    try Task.checkCancellation()
    await MainActor.run {
      self.states[spec.id] = .verifying
    }
    _ = try await Task.detached(priority: .userInitiated) {
      try ModelInstaller.install(directory: staging, spec: spec)
    }.value
  }
}
