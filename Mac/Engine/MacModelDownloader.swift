import Foundation
import Observation

/// On-demand speech model downloader for Voice Mill for Mac.
/// Delegates to `ModelDownloaderCore` so macOS shares R2 `.aar` downloads, intra-file byte progress,
/// resume data, and automatic Hugging Face fallback on any mirror failure.
@MainActor
@Observable
final class MacModelDownloader {
  var states: [SpeechModelID: ModelDownloadState] = [:]
  var statusLabels: [SpeechModelID: String] = [:]
  var onModelInstalled: ((SpeechModelID) -> Void)?

  private let core: ModelDownloaderCore

  init() {
    let installedCheck: (SpeechModelID) -> Bool = { id in
      Self.isModelInstalled(id)
    }
    self.core = ModelDownloaderCore(
      isInstalledCheck: installedCheck,
      installArchive: { archiveURL, spec in
        try ModelInstaller.install(archiveURL: archiveURL, spec: spec)
      },
      installDirectory: { stagedDirectory, spec in
        try ModelInstaller.install(directory: stagedDirectory, spec: spec)
      }
    )
    self.states = core.states
    self.statusLabels = core.statusLabels
    self.core.onStateChange = { [weak self] id, state, label in
      guard let self else { return }
      self.states[id] = state
      self.statusLabels[id] = label
    }
    self.core.onModelInstalled = { [weak self] id in
      self?.onModelInstalled?(id)
    }
  }

  func state(for id: SpeechModelID) -> ModelDownloadState {
    states[id] ?? (isInstalled(id) ? .installed : .notInstalled)
  }

  func statusLabel(for id: SpeechModelID) -> String? {
    statusLabels[id]
  }

  func isInstalled(_ id: SpeechModelID) -> Bool {
    Self.isModelInstalled(id)
  }

  private static func isModelInstalled(_ id: SpeechModelID) -> Bool {
    switch id {
    case .fluidSpeechPro:
      return ModelStore.isInstalled(.fluidSpeechPro)
        || MacSpeechEngine.modelDirectory(named: "fluid-speech-pro") != nil
    case .fluidSpeechMini:
      return ModelStore.isInstalled(.fluidSpeechMini)
        || MacSpeechEngine.modelDirectory(named: "fluid-speech-mini") != nil
    case .nemotron:
      return ModelStore.isInstalled(.nemotron)
        || MacSpeechEngine.modelDirectory(named: "nemotron") != nil
    case .parakeet:
      return ModelStore.isInstalled(.parakeet)
        || MacSpeechEngine.modelDirectory(named: "parakeet") != nil
    }
  }

  func refresh() {
    core.refresh()
    states = core.states
    statusLabels = core.statusLabels
  }

  /// Auto-downloads the default offline model if no offline FastConformer model
  /// (Fluid Speech Pro, Fluid Speech Mini, or legacy Parakeet) is installed yet.
  func ensureDefaultModelIfNeeded() {
    refresh()
    guard !core.isAutoSuppressed(.fluidSpeechPro), !core.isAutoSuppressed(.fluidSpeechMini) else {
      return
    }
    if ModelStore.preferredOfflineModel() == nil && MacSpeechEngine.primaryModelDirectory() == nil,
      case .notInstalled = state(for: .fluidSpeechPro)
    {
      start(.fluidSpeechPro)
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
}
