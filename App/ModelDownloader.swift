import Foundation
import UIKit

enum ModelDownloadState: Equatable {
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

@MainActor
final class ModelDownloader: NSObject, ObservableObject {
  static let shared = ModelDownloader()

  @Published private(set) var states: [SpeechModelID: ModelDownloadState] = [:]

  private var tasks: [SpeechModelID: URLSessionDownloadTask] = [:]
  private var directTasks: [SpeechModelID: Task<Void, Never>] = [:]
  private var taskIDs: [Int: SpeechModelID] = [:]
  private var retriedFresh: Set<SpeechModelID> = []
  private var resumeBlobs: [SpeechModelID: Data] = [:]
  private var lastProgressUpdate: [SpeechModelID: TimeInterval] = [:]
  private let progressLock = NSLock()
  nonisolated(unsafe) private var lastDelegateProgress: [Int: TimeInterval] = [:]
  private var suppressedAuto: Set<SpeechModelID> = []
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
  private lazy var session: URLSession = {
    let config = URLSessionConfiguration.default
    config.waitsForConnectivity = true
    config.timeoutIntervalForRequest = 60
    config.timeoutIntervalForResource = 3600
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config, delegate: self, delegateQueue: nil)
  }()

  override init() {
    super.init()
    refresh()
  }

  func state(for id: SpeechModelID) -> ModelDownloadState {
    states[id] ?? (ModelStore.isInstalled(id) ? .installed : .notInstalled)
  }

  func spec(for id: SpeechModelID) -> SpeechModelSpec? {
    ModelStore.spec(for: id)
  }

  func refresh() {
    for id in SpeechModelID.allCases {
      if let current = states[id], current.isBusy { continue }
      if ModelStore.isInstalled(id) {
        states[id] = .installed
      } else if case .failed = states[id] {
        continue
      } else {
        states[id] = .notInstalled
      }
    }
  }

  // Kick off the default Fluid Speech Mini download automatically on first app open
  // unless Fluid Speech Mini or Pro is already installed or explicitly cancelled/removed.
  func ensureDefaultModelIfNeeded() {
    refresh()
    guard !suppressedAuto.contains(.fluidSpeechMini) else { return }
    if state(for: .fluidSpeechMini) == .installed || state(for: .fluidSpeechPro) == .installed {
      return
    }
    if case .notInstalled = state(for: .fluidSpeechMini) {
      start(.fluidSpeechMini)
    }
  }

  func start(_ id: SpeechModelID) {
    start(id, freshRetry: false)
  }

  private func start(_ id: SpeechModelID, freshRetry: Bool) {
    if ModelStore.isInstalled(id) {
      states[id] = .installed
      return
    }
    if let existing = states[id], existing.isBusy { return }
    guard let spec = ModelStore.spec(for: id) else {
      states[id] = .failed("Model catalog unavailable.")
      return
    }
    guard let url = ModelStore.downloadURL(for: spec) else {
      if ModelStore.directFileURLs(for: spec) != nil {
        startDirectHuggingFaceDownload(id: id, spec: spec)
      } else {
        states[id] = .failed("Model catalog unavailable.")
      }
      return
    }
    suppressedAuto.remove(id)
    if !freshRetry { retriedFresh.remove(id) }
    beginBackgroundProtectionIfNeeded()
    let task: URLSessionDownloadTask
    if !freshRetry, let resume = resumeBlobs.removeValue(forKey: id) {
      task = session.downloadTask(withResumeData: resume)
    } else {
      resumeBlobs.removeValue(forKey: id)
      task = session.downloadTask(with: url)
    }
    tasks[id] = task
    taskIDs[task.taskIdentifier] = id
    lastProgressUpdate[id] = 0
    states[id] = .downloading(fraction: 0, writtenBytes: 0, totalBytes: spec.archiveBytes)
    task.resume()
  }

  func cancel(_ id: SpeechModelID) {
    suppressedAuto.insert(id)
    retriedFresh.remove(id)
    directTasks.removeValue(forKey: id)?.cancel()
    if let task = tasks.removeValue(forKey: id) {
      taskIDs.removeValue(forKey: task.taskIdentifier)
      clearDelegateProgress(task.taskIdentifier)
      task.cancel(byProducingResumeData: { [weak self] data in
        Task { @MainActor [weak self] in
          if let data { self?.resumeBlobs[id] = data }
        }
      })
    }
    states[id] = ModelStore.isInstalled(id) ? .installed : .notInstalled
    endBackgroundProtectionIfIdle()
  }

  func remove(_ id: SpeechModelID) {
    suppressedAuto.insert(id)
    retriedFresh.remove(id)
    resumeBlobs.removeValue(forKey: id)
    directTasks.removeValue(forKey: id)?.cancel()
    if let task = tasks.removeValue(forKey: id) {
      taskIDs.removeValue(forKey: task.taskIdentifier)
      clearDelegateProgress(task.taskIdentifier)
      task.cancel()
    }
    try? ModelStore.remove(id)
    states[id] = ModelStore.isInstalled(id) ? .installed : .notInstalled
    endBackgroundProtectionIfIdle()
  }

  static func formatBytes(_ bytes: Int64) -> String {
    let mb = Double(bytes) / (1024.0 * 1024.0)
    if mb >= 100 { return "\(Int(mb.rounded())) MB" }
    return String(format: "%.0f MB", mb)
  }

  private func beginBackgroundProtectionIfNeeded() {
    guard backgroundTask == .invalid else { return }
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "VoiceMillModelDownload") {
      [weak self] in
      MainActor.assumeIsolated {
        self?.endBackgroundProtection()
      }
    }
  }

  private func endBackgroundProtectionIfIdle() {
    let anyBusy = states.values.contains(where: \.isBusy)
    if !anyBusy { endBackgroundProtection() }
  }

  private func endBackgroundProtection() {
    guard backgroundTask != .invalid else { return }
    let id = backgroundTask
    backgroundTask = .invalid
    UIApplication.shared.endBackgroundTask(id)
  }

  private func handleProgress(taskID: Int, written: Int64, expected: Int64) {
    guard let id = taskIDs[taskID] else { return }
    let now = ProcessInfo.processInfo.systemUptime
    let total = expected > 0 ? expected : (ModelStore.spec(for: id)?.archiveBytes ?? 0)
    let fraction = total > 0 ? min(1, max(0, Double(written) / Double(total))) : 0
    if now - (lastProgressUpdate[id] ?? 0) < 0.12 && fraction < 1 { return }
    lastProgressUpdate[id] = now
    states[id] = .downloading(fraction: fraction, writtenBytes: written, totalBytes: total)
  }

  private func handleDownloaded(taskID: Int, tempFile: URL, statusCode: Int?) {
    clearDelegateProgress(taskID)
    guard let id = taskIDs.removeValue(forKey: taskID) else {
      try? FileManager.default.removeItem(at: tempFile)
      return
    }
    tasks.removeValue(forKey: id)
    if let statusCode, !(200...299).contains(statusCode) {
      try? FileManager.default.removeItem(at: tempFile)
      // Hosts like GitHub Releases redirect to short-lived signed storage URLs that
      // URLSession embeds inside resumeData or reuses across reconnects. If a
      // download fails with 401/403/410/416, discard any resume blob and restart
      // once from the canonical catalog URL.
      if let spec = ModelStore.spec(for: id),
        [403, 404, 410].contains(statusCode),
        ModelStore.directFileURLs(for: spec) != nil
      {
        resumeBlobs.removeValue(forKey: id)
        startDirectHuggingFaceDownload(id: id, spec: spec)
        return
      }
      if !retriedFresh.contains(id) && [401, 403, 410, 416].contains(statusCode) {
        retriedFresh.insert(id)
        resumeBlobs.removeValue(forKey: id)
        states[id] = .notInstalled
        start(id, freshRetry: true)
        return
      }
      states[id] = .failed("Download unavailable (HTTP \(statusCode)).")
      endBackgroundProtectionIfIdle()
      return
    }
    guard let spec = ModelStore.spec(for: id) else {
      try? FileManager.default.removeItem(at: tempFile)
      states[id] = .failed("Model catalog unavailable.")
      endBackgroundProtectionIfIdle()
      return
    }
    states[id] = .verifying
    Task.detached(priority: .userInitiated) { [weak self] in
      defer { try? FileManager.default.removeItem(at: tempFile) }
      do {
        _ = try ModelInstaller.install(archiveURL: tempFile, spec: spec)
        await MainActor.run { [weak self] in
          self?.retriedFresh.remove(id)
          self?.states[id] = .installed
          self?.endBackgroundProtectionIfIdle()
        }
      } catch {
        let message = error.localizedDescription
        await MainActor.run { [weak self] in
          self?.states[id] = .failed(message)
          self?.endBackgroundProtectionIfIdle()
        }
      }
    }
  }

  private func startDirectHuggingFaceDownload(id: SpeechModelID, spec: SpeechModelSpec) {
    guard let files = ModelStore.directFileURLs(for: spec), !files.isEmpty else {
      states[id] = .failed("Model download source unavailable.")
      endBackgroundProtectionIfIdle()
      return
    }
    suppressedAuto.remove(id)
    beginBackgroundProtectionIfNeeded()
    directTasks[id]?.cancel()
    let estimatedTotal = max(spec.archiveBytes, 1)
    states[id] = .downloading(fraction: 0, writtenBytes: 0, totalBytes: estimatedTotal)

    directTasks[id] = Task { [weak self] in
      let fm = FileManager.default
      let staging = fm.temporaryDirectory
        .appendingPathComponent("voicemill-hf-\(id.rawValue)-\(UUID().uuidString)", isDirectory: true)
      defer { try? fm.removeItem(at: staging) }
      do {
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let directSession = URLSession(configuration: config)
        defer { directSession.finishTasksAndInvalidate() }

        var written: Int64 = 0
        for (index, entry) in files.enumerated() {
          try Task.checkCancellation()
          let (tempFile, response) = try await directSession.download(from: entry.url)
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
            written += size
          }
          let total = max(estimatedTotal, written)
          let byteFraction = Double(written) / Double(total)
          let countFraction = Double(index + 1) / Double(files.count)
          let fraction = min(0.99, max(byteFraction, countFraction * 0.15))
          await MainActor.run { [weak self] in
            self?.states[id] = .downloading(fraction: fraction, writtenBytes: written, totalBytes: total)
          }
        }
        try Task.checkCancellation()
        await MainActor.run { [weak self] in
          self?.states[id] = .verifying
        }
        _ = try await Task.detached(priority: .userInitiated) {
          try ModelInstaller.install(directory: staging, spec: spec)
        }.value
        await MainActor.run { [weak self] in
          self?.directTasks.removeValue(forKey: id)
          self?.retriedFresh.remove(id)
          self?.states[id] = .installed
          self?.endBackgroundProtectionIfIdle()
        }
      } catch is CancellationError {
        await MainActor.run { [weak self] in
          self?.directTasks.removeValue(forKey: id)
          self?.states[id] = ModelStore.isInstalled(id) ? .installed : .notInstalled
          self?.endBackgroundProtectionIfIdle()
        }
      } catch {
        let message = error.localizedDescription
        await MainActor.run { [weak self] in
          self?.directTasks.removeValue(forKey: id)
          self?.states[id] = .failed(message)
          self?.endBackgroundProtectionIfIdle()
        }
      }
    }
  }

  private func handleFailure(taskID: Int, error: Error) {
    clearDelegateProgress(taskID)
    guard let id = taskIDs.removeValue(forKey: taskID) else { return }
    tasks.removeValue(forKey: id)
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
      if case .downloading = states[id] { states[id] = .notInstalled }
      endBackgroundProtectionIfIdle()
      return
    }
    if let resume = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
      resumeBlobs[id] = resume
    }
    states[id] = .failed(error.localizedDescription)
    endBackgroundProtectionIfIdle()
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

extension ModelDownloader: URLSessionDownloadDelegate {
  nonisolated func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    let taskID = downloadTask.taskIdentifier
    guard shouldEmitDelegateProgress(
      taskID: taskID, written: totalBytesWritten, expected: totalBytesExpectedToWrite)
    else { return }
    Task { @MainActor [weak self] in
      self?.handleProgress(
        taskID: taskID, written: totalBytesWritten, expected: totalBytesExpectedToWrite)
    }
  }

  nonisolated func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    let taskID = downloadTask.taskIdentifier
    let statusCode = (downloadTask.response as? HTTPURLResponse)?.statusCode
    let moved = FileManager.default.temporaryDirectory
      .appendingPathComponent("voicemill-\(UUID().uuidString).aar")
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
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
  ) {
    guard let error else { return }
    let taskID = task.taskIdentifier
    Task { @MainActor [weak self] in
      self?.handleFailure(taskID: taskID, error: error)
    }
  }
}
