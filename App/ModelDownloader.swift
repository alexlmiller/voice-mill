import Foundation
import UIKit

@MainActor
final class ModelDownloader: ObservableObject {
  static let shared = ModelDownloader()

  @Published private(set) var states: [SpeechModelID: ModelDownloadState] = [:]

  private let core: ModelDownloaderCore
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

  init() {
    self.core = ModelDownloaderCore(
      installArchive: { archiveURL, spec in
        try ModelInstaller.install(archiveURL: archiveURL, spec: spec)
      },
      installDirectory: { stagedDirectory, spec in
        try ModelInstaller.install(directory: stagedDirectory, spec: spec)
      }
    )
    self.states = core.states
    self.core.onStateChange = { [weak self] id, state, _ in
      self?.states[id] = state
    }
    self.core.onBusyChange = { [weak self] isBusy in
      if isBusy {
        self?.beginBackgroundProtectionIfNeeded()
      } else {
        self?.endBackgroundProtection()
      }
    }
  }

  func state(for id: SpeechModelID) -> ModelDownloadState {
    states[id] ?? core.state(for: id)
  }

  func spec(for id: SpeechModelID) -> SpeechModelSpec? {
    core.spec(for: id)
  }

  func refresh() {
    core.refresh()
    states = core.states
  }

  // Kick off the default Fluid Speech Mini download automatically on first app open
  // unless Fluid Speech Mini or Pro is already installed or explicitly cancelled/removed.
  func ensureDefaultModelIfNeeded() {
    refresh()
    guard !core.isAutoSuppressed(.fluidSpeechMini) else { return }
    if state(for: .fluidSpeechMini) == .installed || state(for: .fluidSpeechPro) == .installed {
      return
    }
    if case .notInstalled = state(for: .fluidSpeechMini) {
      start(.fluidSpeechMini)
    }
  }

  func start(_ id: SpeechModelID) {
    core.start(id)
  }

  func cancel(_ id: SpeechModelID) {
    core.cancel(id)
  }

  func remove(_ id: SpeechModelID) {
    core.remove(id)
  }

  static func formatBytes(_ bytes: Int64) -> String {
    ModelDownloaderCore.formatBytes(bytes)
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

  private func endBackgroundProtection() {
    guard backgroundTask != .invalid else { return }
    let id = backgroundTask
    backgroundTask = .invalid
    UIApplication.shared.endBackgroundTask(id)
  }
}
