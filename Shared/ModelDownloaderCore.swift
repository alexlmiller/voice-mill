import Foundation

enum ModelDownloadState: Equatable, Sendable {
  case notInstalled
  case downloading(fraction: Double, writtenBytes: Int64, totalBytes: Int64)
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

/// Shared `URLSessionDownloadDelegate`-based speech model downloader used by both iOS and macOS.
///
/// Download strategy:
/// 1. Primary: Downloads a single compressed `.aar` archive from the configured mirror
///    (`ModelStore.downloadURL`, e.g. R2) with intra-file byte progress and resume data.
/// 2. Fallback: On ANY mirror failure (DNS, TLS, timeout, connection error, HTTP 4xx/5xx,
///    or corrupt archive), automatically falls back to pinned per-file Hugging Face downloads
///    with intra-file byte progress and per-file + staging-directory resume support.
@MainActor
final class ModelDownloaderCore: NSObject {
  typealias DirectFileEntry = (relativePath: String, url: URL)

  private enum ActiveTaskKind {
    case archive(id: SpeechModelID, spec: SpeechModelSpec, usedResumeData: Bool)
    case huggingFaceFile(
      id: SpeechModelID,
      spec: SpeechModelSpec,
      fileIndex: Int,
      relativePath: String,
      usedResumeData: Bool
    )
  }

  private struct HuggingFaceContext {
    let spec: SpeechModelSpec
    let files: [DirectFileEntry]
    let stagingDir: URL
    var currentIndex: Int
    var completedBytes: Int64
    var completedSizes: [String: Int64]
    var currentFileResumeData: Data?
    var retriedCurrentFileFresh: Bool
  }

  private(set) var states: [SpeechModelID: ModelDownloadState] = [:]
  private(set) var statusLabels: [SpeechModelID: String] = [:]

  var onStateChange: ((SpeechModelID, ModelDownloadState, String?) -> Void)?
  var onBusyChange: ((Bool) -> Void)?
  var onModelInstalled: ((SpeechModelID) -> Void)?

  private let specProvider: (SpeechModelID) -> SpeechModelSpec?
  private let archiveURLProvider: (SpeechModelSpec) -> URL?
  private let directFileURLsProvider: (SpeechModelSpec) -> [DirectFileEntry]?
  private let isInstalledCheck: (SpeechModelID) -> Bool
  private let removeInstalled: (SpeechModelID) throws -> Void
  private let installArchive: @Sendable (URL, SpeechModelSpec) throws -> URL
  private let installDirectory: @Sendable (URL, SpeechModelSpec) throws -> URL
  private let customSessionConfiguration: URLSessionConfiguration?

  private var activeTasks: [SpeechModelID: URLSessionDownloadTask] = [:]
  private var taskKinds: [Int: ActiveTaskKind] = [:]
  private var archiveResumeBlobs: [SpeechModelID: Data] = [:]
  private var retriedArchiveFresh: Set<SpeechModelID> = []
  private var hfContexts: [SpeechModelID: HuggingFaceContext] = [:]
  private var suppressedAuto: Set<SpeechModelID> = []
  private var lastProgressUpdate: [SpeechModelID: TimeInterval] = [:]
  private var lastBusy = false
  private var sessionCreated = false

  private let progressLock = NSLock()
  nonisolated(unsafe) private var lastDelegateProgress: [Int: TimeInterval] = [:]

  private lazy var session: URLSession = {
    sessionCreated = true
    let config = customSessionConfiguration ?? Self.defaultSessionConfiguration()
    return URLSession(configuration: config, delegate: self, delegateQueue: nil)
  }()

  init(
    specProvider: @escaping (SpeechModelID) -> SpeechModelSpec? = { ModelStore.spec(for: $0) },
    archiveURLProvider: @escaping (SpeechModelSpec) -> URL? = { ModelStore.downloadURL(for: $0) },
    directFileURLsProvider: @escaping (SpeechModelSpec) -> [DirectFileEntry]? = {
      ModelStore.directFileURLs(for: $0)
    },
    isInstalledCheck: @escaping (SpeechModelID) -> Bool = { ModelStore.isInstalled($0) },
    removeInstalled: @escaping (SpeechModelID) throws -> Void = { try ModelStore.remove($0) },
    installArchive: @escaping @Sendable (URL, SpeechModelSpec) throws -> URL,
    installDirectory: @escaping @Sendable (URL, SpeechModelSpec) throws -> URL,
    sessionConfiguration: URLSessionConfiguration? = nil
  ) {
    self.specProvider = specProvider
    self.archiveURLProvider = archiveURLProvider
    self.directFileURLsProvider = directFileURLsProvider
    self.isInstalledCheck = isInstalledCheck
    self.removeInstalled = removeInstalled
    self.installArchive = installArchive
    self.installDirectory = installDirectory
    self.customSessionConfiguration = sessionConfiguration
    super.init()
    refresh()
  }

  static func defaultSessionConfiguration() -> URLSessionConfiguration {
    let config = URLSessionConfiguration.default
    config.waitsForConnectivity = true
    config.timeoutIntervalForRequest = 60
    config.timeoutIntervalForResource = 3600
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return config
  }

  static func formatBytes(_ bytes: Int64) -> String {
    let mb = Double(bytes) / (1024.0 * 1024.0)
    if mb >= 100 { return "\(Int(mb.rounded())) MB" }
    return String(format: "%.0f MB", mb)
  }

  /// Returns `true` when an error represents an explicit cancellation rather than a network/mirror failure.
  nonisolated static func isUserCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    let nsError = error as NSError
    return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
  }

  /// Any non-2xx HTTP status from the primary `.aar` mirror triggers Hugging Face fallback when available.
  nonisolated static func shouldFallbackToDirectFiles(afterArchiveStatusCode statusCode: Int) -> Bool {
    !(200...299).contains(statusCode)
  }

  /// Any non-cancellation error (DNS, TLS, timeout, connection reset, etc.) triggers Hugging Face fallback.
  nonisolated static func shouldFallbackToDirectFiles(afterArchiveError error: Error) -> Bool {
    !isUserCancellation(error)
  }

  func state(for id: SpeechModelID) -> ModelDownloadState {
    states[id] ?? (isInstalledCheck(id) ? .installed : .notInstalled)
  }

  func statusLabel(for id: SpeechModelID) -> String? {
    statusLabels[id]
  }

  func spec(for id: SpeechModelID) -> SpeechModelSpec? {
    specProvider(id)
  }

  func isAutoSuppressed(_ id: SpeechModelID) -> Bool {
    suppressedAuto.contains(id)
  }

  func refresh() {
    for id in SpeechModelID.allCases {
      if let current = states[id], current.isBusy { continue }
      if isInstalledCheck(id) {
        updateState(id, to: .installed, label: nil)
      } else if case .failed = states[id] {
        continue
      } else {
        updateState(id, to: .notInstalled, label: nil)
      }
    }
  }

  func start(_ id: SpeechModelID) {
    start(id, freshArchiveRetry: false)
  }

  func cancel(_ id: SpeechModelID) {
    suppressedAuto.insert(id)
    retriedArchiveFresh.remove(id)
    if let task = activeTasks.removeValue(forKey: id) {
      let kind = taskKinds.removeValue(forKey: task.taskIdentifier)
      clearDelegateProgress(task.taskIdentifier)
      task.cancel(byProducingResumeData: { [weak self] data in
        Task { @MainActor [weak self] in
          guard let self, let data else { return }
          switch kind {
          case .archive:
            self.archiveResumeBlobs[id] = data
          case .huggingFaceFile:
            self.hfContexts[id]?.currentFileResumeData = data
          case nil:
            break
          }
        }
      })
    }
    updateState(id, to: isInstalledCheck(id) ? .installed : .notInstalled, label: nil)
  }

  func remove(_ id: SpeechModelID) {
    suppressedAuto.insert(id)
    retriedArchiveFresh.remove(id)
    archiveResumeBlobs.removeValue(forKey: id)
    cleanupHuggingFaceContext(for: id)
    if let task = activeTasks.removeValue(forKey: id) {
      taskKinds.removeValue(forKey: task.taskIdentifier)
      clearDelegateProgress(task.taskIdentifier)
      task.cancel()
    }
    try? removeInstalled(id)
    updateState(id, to: isInstalledCheck(id) ? .installed : .notInstalled, label: nil)
  }

  func invalidate() {
    for id in Array(hfContexts.keys) {
      cleanupHuggingFaceContext(for: id)
    }
    activeTasks.removeAll()
    taskKinds.removeAll()
    if sessionCreated {
      session.invalidateAndCancel()
    }
  }

  // MARK: - Internal Download Orchestration

  private func start(_ id: SpeechModelID, freshArchiveRetry: Bool) {
    if isInstalledCheck(id) {
      updateState(id, to: .installed, label: nil)
      return
    }
    if let existing = states[id], existing.isBusy { return }
    guard let spec = specProvider(id) else {
      updateState(id, to: .failed("Model catalog unavailable."), label: nil)
      return
    }
    suppressedAuto.remove(id)

    // If a Hugging Face fallback download already made partial progress for this revision,
    // resume it instead of discarding downloaded files and restarting from the archive mirror.
    if let existingHF = hfContexts[id],
      existingHF.spec.revision == spec.revision,
      FileManager.default.fileExists(atPath: existingHF.stagingDir.path),
      (!existingHF.completedSizes.isEmpty || existingHF.currentFileResumeData != nil)
    {
      resumeHuggingFaceDownload(id: id)
      return
    }

    if let archiveURL = archiveURLProvider(spec) {
      startArchiveDownload(id: id, spec: spec, url: archiveURL, freshRetry: freshArchiveRetry)
      return
    }

    if let directFiles = directFileURLsProvider(spec), !directFiles.isEmpty {
      startHuggingFaceDownload(id: id, spec: spec, files: directFiles, reasonLabel: nil)
      return
    }

    updateState(id, to: .failed("No download source configured for \(id.displayName)."), label: nil)
  }

  private func startArchiveDownload(
    id: SpeechModelID,
    spec: SpeechModelSpec,
    url: URL,
    freshRetry: Bool
  ) {
    if !freshRetry { retriedArchiveFresh.remove(id) }
    let task: URLSessionDownloadTask
    let usedResume: Bool
    if !freshRetry, let resume = archiveResumeBlobs.removeValue(forKey: id) {
      task = session.downloadTask(withResumeData: resume)
      usedResume = true
    } else {
      archiveResumeBlobs.removeValue(forKey: id)
      task = session.downloadTask(with: url)
      usedResume = false
    }
    activeTasks[id] = task
    taskKinds[task.taskIdentifier] = .archive(id: id, spec: spec, usedResumeData: usedResume)
    lastProgressUpdate[id] = 0
    let total = max(spec.archiveBytes, 0)
    updateState(
      id,
      to: .downloading(fraction: 0, writtenBytes: 0, totalBytes: total),
      label: "Downloading archive (\(Self.formatBytes(total)))…"
    )
    task.resume()
  }

  private func startHuggingFaceDownload(
    id: SpeechModelID,
    spec: SpeechModelSpec,
    files: [DirectFileEntry],
    reasonLabel: String?
  ) {
    guard !files.isEmpty else {
      updateState(id, to: .failed("Model download source unavailable."), label: nil)
      return
    }
    archiveResumeBlobs.removeValue(forKey: id)

    // Reuse existing staging directory for the same revision if present.
    if let existing = hfContexts[id],
      existing.spec.revision == spec.revision,
      FileManager.default.fileExists(atPath: existing.stagingDir.path)
    {
      resumeHuggingFaceDownload(id: id)
      return
    }

    cleanupHuggingFaceContext(for: id)
    let fm = FileManager.default
    let staging = fm.temporaryDirectory
      .appendingPathComponent("voicemill-hf-\(id.rawValue)-\(UUID().uuidString)", isDirectory: true)
    do {
      try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    } catch {
      updateState(id, to: .failed(error.localizedDescription), label: nil)
      return
    }

    hfContexts[id] = HuggingFaceContext(
      spec: spec,
      files: files,
      stagingDir: staging,
      currentIndex: 0,
      completedBytes: 0,
      completedSizes: [:],
      currentFileResumeData: nil,
      retriedCurrentFileFresh: false
    )
    let total = max(spec.archiveBytes, 1)
    updateState(
      id,
      to: .downloading(fraction: 0, writtenBytes: 0, totalBytes: total),
      label: reasonLabel ?? "Connecting to Hugging Face…"
    )
    launchNextHuggingFaceFile(id: id)
  }

  private func resumeHuggingFaceDownload(id: SpeechModelID) {
    guard var ctx = hfContexts[id] else { return }
    let fm = FileManager.default
    // Reconcile completed files against disk in case temp storage was purged.
    var verifiedSizes: [String: Int64] = [:]
    var verifiedBytes: Int64 = 0
    for (relPath, size) in ctx.completedSizes {
      let path = ctx.stagingDir.appendingPathComponent(relPath, isDirectory: false).path
      if fm.fileExists(atPath: path) {
        verifiedSizes[relPath] = size
        verifiedBytes += size
      }
    }
    ctx.completedSizes = verifiedSizes
    ctx.completedBytes = verifiedBytes
    if let firstMissing = ctx.files.firstIndex(where: { verifiedSizes[$0.relativePath] == nil }) {
      if firstMissing != ctx.currentIndex {
        ctx.currentIndex = firstMissing
        ctx.currentFileResumeData = nil
      }
    } else {
      ctx.currentIndex = ctx.files.count
    }
    hfContexts[id] = ctx

    let total = max(ctx.spec.archiveBytes, ctx.completedBytes, 1)
    let fraction = min(0.99, Double(ctx.completedBytes) / Double(total))
    updateState(
      id,
      to: .downloading(fraction: fraction, writtenBytes: ctx.completedBytes, totalBytes: total),
      label: "Resuming Hugging Face download…"
    )
    launchNextHuggingFaceFile(id: id)
  }

  private func launchNextHuggingFaceFile(id: SpeechModelID) {
    guard var ctx = hfContexts[id] else { return }
    let fm = FileManager.default

    // Skip any files already staged on disk.
    while ctx.currentIndex < ctx.files.count {
      let entry = ctx.files[ctx.currentIndex]
      let staged = ctx.stagingDir.appendingPathComponent(entry.relativePath, isDirectory: false)
      if ctx.completedSizes[entry.relativePath] != nil && fm.fileExists(atPath: staged.path) {
        ctx.currentIndex += 1
        ctx.currentFileResumeData = nil
        ctx.retriedCurrentFileFresh = false
      } else {
        break
      }
    }
    hfContexts[id] = ctx

    guard ctx.currentIndex < ctx.files.count else {
      finalizeHuggingFaceDownload(id: id, context: ctx)
      return
    }

    let index = ctx.currentIndex
    let entry = ctx.files[index]
    let task: URLSessionDownloadTask
    let usedResume: Bool
    if let resumeData = ctx.currentFileResumeData {
      ctx.currentFileResumeData = nil
      hfContexts[id] = ctx
      task = session.downloadTask(withResumeData: resumeData)
      usedResume = true
    } else {
      task = session.downloadTask(with: entry.url)
      usedResume = false
    }

    activeTasks[id] = task
    taskKinds[task.taskIdentifier] = .huggingFaceFile(
      id: id,
      spec: ctx.spec,
      fileIndex: index,
      relativePath: entry.relativePath,
      usedResumeData: usedResume
    )
    lastProgressUpdate[id] = 0

    let total = max(ctx.spec.archiveBytes, ctx.completedBytes, 1)
    let fraction = min(0.99, Double(ctx.completedBytes) / Double(total))
    let fileName = (entry.relativePath as NSString).lastPathComponent
    updateState(
      id,
      to: .downloading(fraction: fraction, writtenBytes: ctx.completedBytes, totalBytes: total),
      label: "\(index + 1)/\(ctx.files.count) · \(fileName)"
    )
    task.resume()
  }

  private func finalizeHuggingFaceDownload(id: SpeechModelID, context: HuggingFaceContext) {
    updateState(id, to: .verifying, label: "Verifying SHA-256…")
    let staging = context.stagingDir
    let spec = context.spec
    let installDirectory = self.installDirectory
    Task.detached(priority: .userInitiated) { [weak self] in
      do {
        _ = try installDirectory(staging, spec)
        try? FileManager.default.removeItem(at: staging)
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.hfContexts.removeValue(forKey: id)
          self.retriedArchiveFresh.remove(id)
          self.updateState(id, to: .installed, label: nil)
          self.onModelInstalled?(id)
        }
      } catch {
        let message = error.localizedDescription
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.cleanupHuggingFaceContext(for: id)
          self.updateState(id, to: .failed(message), label: nil)
        }
      }
    }
  }

  private func cleanupHuggingFaceContext(for id: SpeechModelID) {
    if let ctx = hfContexts.removeValue(forKey: id) {
      try? FileManager.default.removeItem(at: ctx.stagingDir)
    }
  }

  private func fallbackOrFailArchive(
    id: SpeechModelID,
    spec: SpeechModelSpec,
    failureMessage: String,
    resumeData: Data?
  ) {
    if let directFiles = directFileURLsProvider(spec), !directFiles.isEmpty {
      archiveResumeBlobs.removeValue(forKey: id)
      startHuggingFaceDownload(
        id: id,
        spec: spec,
        files: directFiles,
        reasonLabel: "Mirror unavailable · Switching to Hugging Face…"
      )
      return
    }
    if let resumeData {
      archiveResumeBlobs[id] = resumeData
    }
    updateState(id, to: .failed(failureMessage), label: nil)
  }

  // MARK: - Delegate Event Handlers

  private func handleProgress(taskID: Int, written: Int64, expected: Int64) {
    guard let kind = taskKinds[taskID] else { return }
    let now = ProcessInfo.processInfo.systemUptime

    switch kind {
    case .archive(let id, let spec, _):
      let total = expected > 0 ? expected : max(spec.archiveBytes, written)
      let fraction = total > 0 ? min(1, max(0, Double(written) / Double(total))) : 0
      if now - (lastProgressUpdate[id] ?? 0) < 0.12 && fraction < 1 { return }
      lastProgressUpdate[id] = now
      let label = "\(Self.formatBytes(written)) / \(Self.formatBytes(total))"
      updateState(id, to: .downloading(fraction: fraction, writtenBytes: written, totalBytes: total), label: label)

    case .huggingFaceFile(let id, let spec, let fileIndex, let relativePath, _):
      guard let ctx = hfContexts[id] else { return }
      let totalWritten = ctx.completedBytes + max(0, written)
      let fileExpected = expected > 0 ? expected : max(0, written)
      let totalExpected = max(spec.archiveBytes, ctx.completedBytes + fileExpected, totalWritten, 1)
      let fraction = min(0.99, max(0, Double(totalWritten) / Double(totalExpected)))
      if now - (lastProgressUpdate[id] ?? 0) < 0.12 && fraction < 0.99 { return }
      lastProgressUpdate[id] = now
      let fileName = (relativePath as NSString).lastPathComponent
      let label = "\(fileIndex + 1)/\(ctx.files.count) · \(fileName) (\(Self.formatBytes(totalWritten)) / \(Self.formatBytes(totalExpected)))"
      updateState(
        id,
        to: .downloading(fraction: fraction, writtenBytes: totalWritten, totalBytes: totalExpected),
        label: label
      )
    }
  }

  private func handleDownloaded(taskID: Int, tempFile: URL, statusCode: Int?) {
    clearDelegateProgress(taskID)
    guard let kind = taskKinds.removeValue(forKey: taskID) else {
      try? FileManager.default.removeItem(at: tempFile)
      return
    }

    switch kind {
    case .archive(let id, let spec, let usedResume):
      activeTasks.removeValue(forKey: id)
      if let statusCode, Self.shouldFallbackToDirectFiles(afterArchiveStatusCode: statusCode) {
        try? FileManager.default.removeItem(at: tempFile)
        // If stale resumeData produced 416/401/403/410, try a fresh request once when no HF fallback exists
        // or when range became invalid on a live mirror.
        if usedResume && !retriedArchiveFresh.contains(id) && [401, 403, 410, 416].contains(statusCode) {
          retriedArchiveFresh.insert(id)
          archiveResumeBlobs.removeValue(forKey: id)
          if let url = archiveURLProvider(spec) {
            startArchiveDownload(id: id, spec: spec, url: url, freshRetry: true)
            return
          }
        }
        fallbackOrFailArchive(
          id: id,
          spec: spec,
          failureMessage: "Download unavailable (HTTP \(statusCode)).",
          resumeData: nil
        )
        return
      }

      updateState(id, to: .verifying, label: "Verifying SHA-256…")
      let installArchive = self.installArchive
      Task.detached(priority: .userInitiated) { [weak self] in
        defer { try? FileManager.default.removeItem(at: tempFile) }
        do {
          _ = try installArchive(tempFile, spec)
          await MainActor.run { [weak self] in
            guard let self else { return }
            self.retriedArchiveFresh.remove(id)
            self.cleanupHuggingFaceContext(for: id)
            self.updateState(id, to: .installed, label: nil)
            self.onModelInstalled?(id)
          }
        } catch {
          let message = error.localizedDescription
          await MainActor.run { [weak self] in
            guard let self else { return }
            self.fallbackOrFailArchive(id: id, spec: spec, failureMessage: message, resumeData: nil)
          }
        }
      }

    case .huggingFaceFile(let id, let spec, let fileIndex, let relativePath, let usedResume):
      activeTasks.removeValue(forKey: id)
      guard var ctx = hfContexts[id] else {
        try? FileManager.default.removeItem(at: tempFile)
        return
      }
      if let statusCode, !(200...299).contains(statusCode) {
        try? FileManager.default.removeItem(at: tempFile)
        if usedResume && !ctx.retriedCurrentFileFresh && [401, 403, 410, 416].contains(statusCode) {
          ctx.retriedCurrentFileFresh = true
          ctx.currentFileResumeData = nil
          hfContexts[id] = ctx
          launchNextHuggingFaceFile(id: id)
          return
        }
        updateState(
          id,
          to: .failed("Hugging Face returned HTTP \(statusCode) for \(relativePath)."),
          label: nil
        )
        return
      }

      let fm = FileManager.default
      let dest = ctx.stagingDir.appendingPathComponent(relativePath, isDirectory: false)
      do {
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.moveItem(at: tempFile, to: dest)
        let size = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? 0
        ctx.completedSizes[relativePath] = size
        ctx.completedBytes += size
        ctx.currentIndex = fileIndex + 1
        ctx.currentFileResumeData = nil
        ctx.retriedCurrentFileFresh = false
        hfContexts[id] = ctx

        let total = max(spec.archiveBytes, ctx.completedBytes, 1)
        let fraction = min(0.99, Double(ctx.completedBytes) / Double(total))
        updateState(
          id,
          to: .downloading(fraction: fraction, writtenBytes: ctx.completedBytes, totalBytes: total),
          label: "\(ctx.currentIndex)/\(ctx.files.count) files (\(Self.formatBytes(ctx.completedBytes)))"
        )
        launchNextHuggingFaceFile(id: id)
      } catch {
        try? fm.removeItem(at: tempFile)
        updateState(id, to: .failed(error.localizedDescription), label: nil)
      }
    }
  }

  private func handleFailure(taskID: Int, error: Error) {
    clearDelegateProgress(taskID)
    guard let kind = taskKinds.removeValue(forKey: taskID) else { return }

    let nsError = error as NSError
    let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data

    switch kind {
    case .archive(let id, let spec, _):
      activeTasks.removeValue(forKey: id)
      if Self.isUserCancellation(error) {
        if case .downloading = states[id] {
          updateState(id, to: isInstalledCheck(id) ? .installed : .notInstalled, label: nil)
        }
        return
      }
      if Self.shouldFallbackToDirectFiles(afterArchiveError: error) {
        fallbackOrFailArchive(
          id: id,
          spec: spec,
          failureMessage: error.localizedDescription,
          resumeData: resumeData
        )
      } else {
        if let resumeData { archiveResumeBlobs[id] = resumeData }
        updateState(id, to: .failed(error.localizedDescription), label: nil)
      }

    case .huggingFaceFile(let id, _, _, _, _):
      activeTasks.removeValue(forKey: id)
      if Self.isUserCancellation(error) {
        if let resumeData { hfContexts[id]?.currentFileResumeData = resumeData }
        if case .downloading = states[id] {
          updateState(id, to: isInstalledCheck(id) ? .installed : .notInstalled, label: nil)
        }
        return
      }
      if let resumeData {
        hfContexts[id]?.currentFileResumeData = resumeData
      }
      updateState(id, to: .failed(error.localizedDescription), label: nil)
    }
  }

  private func updateState(_ id: SpeechModelID, to newState: ModelDownloadState, label: String?) {
    states[id] = newState
    statusLabels[id] = label
    onStateChange?(id, newState, label)
    let anyBusy = states.values.contains(where: \.isBusy)
    if anyBusy != lastBusy {
      lastBusy = anyBusy
      onBusyChange?(anyBusy)
    }
  }

  nonisolated private func shouldEmitDelegateProgress(taskID: Int, written: Int64, expected: Int64) -> Bool {
    if expected > 0 && written >= expected { return true }
    let now = ProcessInfo.processInfo.systemUptime
    progressLock.lock()
    defer { progressLock.unlock() }
    let last = lastDelegateProgress[taskID] ?? 0
    if now - last < 0.12 { return false }
    lastDelegateProgress[taskID] = now
    return true
  }

  nonisolated private func clearDelegateProgress(_ taskID: Int) {
    progressLock.lock()
    lastDelegateProgress.removeValue(forKey: taskID)
    progressLock.unlock()
  }
}

extension ModelDownloaderCore: URLSessionDownloadDelegate {
  nonisolated func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    let taskID = downloadTask.taskIdentifier
    guard shouldEmitDelegateProgress(
      taskID: taskID,
      written: totalBytesWritten,
      expected: totalBytesExpectedToWrite
    ) else { return }
    Task { @MainActor [weak self] in
      self?.handleProgress(
        taskID: taskID,
        written: totalBytesWritten,
        expected: totalBytesExpectedToWrite
      )
    }
  }

  nonisolated func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    let taskID = downloadTask.taskIdentifier
    let statusCode = (downloadTask.response as? HTTPURLResponse)?.statusCode
    let moved = FileManager.default.temporaryDirectory
      .appendingPathComponent("voicemill-dl-\(UUID().uuidString).tmp")
    do {
      try FileManager.default.moveItem(at: location, to: moved)
    } catch {
      Task { @MainActor [weak self] in
        self?.handleFailure(taskID: taskID, error: error)
      }
      return
    }
    Task { @MainActor [weak self] in
      self?.handleDownloaded(taskID: taskID, tempFile: moved, statusCode: statusCode)
    }
  }

  nonisolated func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: Error?
  ) {
    guard let error else { return }
    let taskID = task.taskIdentifier
    Task { @MainActor [weak self] in
      self?.handleFailure(taskID: taskID, error: error)
    }
  }
}
