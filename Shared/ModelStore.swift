import Foundation

enum SpeechModelID: String, CaseIterable, Codable, Sendable, Identifiable {
  case parakeet
  case nemotron

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .parakeet: return "Parakeet"
    case .nemotron: return "Nemotron"
    }
  }

  var summary: String {
    switch self {
    case .parakeet: return "Default · Highest accuracy (transcribes on stop)"
    case .nemotron: return "Optional · Streams live drafts while speaking"
    }
  }
}

struct SpeechModelSpec: Codable, Equatable, Sendable {
  let id: SpeechModelID
  let revision: String
  let archive: String
  let archiveSHA256: String
  let archiveBytes: Int64
  let files: [String: String]
}

struct SpeechModelCatalog: Codable, Equatable, Sendable {
  let releaseTag: String
  let models: [SpeechModelSpec]

  func spec(for id: SpeechModelID) -> SpeechModelSpec? {
    models.first { $0.id == id }
  }
}

enum ModelStore {
  static let verifiedMarkerName = ".verified"

  static func catalog(bundle: Bundle = .main) -> SpeechModelCatalog? {
    guard let url = bundle.url(forResource: "ModelCatalog", withExtension: "json"),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return try? JSONDecoder().decode(SpeechModelCatalog.self, from: data)
  }

  static func spec(for id: SpeechModelID, bundle: Bundle = .main) -> SpeechModelSpec? {
    catalog(bundle: bundle)?.spec(for: id)
  }

  static func downloadURL(for spec: SpeechModelSpec, bundle: Bundle = .main) -> URL? {
    #if DEBUG && targetEnvironment(simulator)
      if let env = ProcessInfo.processInfo.environment["VOICEMILL_MODEL_BASE_URL"],
        !env.isEmpty
      {
        let trimmed = env.hasSuffix("/") ? String(env.dropLast()) : env
        return URL(string: trimmed + "/" + spec.archive)
      }
    #endif
    guard let configured = (bundle.object(forInfoDictionaryKey: "VoiceMillModelBaseURL") as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !configured.isEmpty
    else { return nil }
    let trimmed = configured.hasSuffix("/") ? String(configured.dropLast()) : configured
    return URL(string: trimmed + "/" + spec.archive)
  }

  // Resolve the App Group shared container used by App, Keyboard, and Speech.
  // Falls back to Application Support if App Group container isn't provisioned
  // (e.g. ad-hoc Simulator runs or unit tests).
  static func modelsRoot(bundle: Bundle = .main, overrideRoot: URL? = nil) -> URL? {
    if let overrideRoot { return overrideRoot }
    if let groupID = bundle.object(forInfoDictionaryKey: "VoiceMillAppGroup") as? String,
      !groupID.isEmpty,
      let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: groupID)
    {
      return container
        .appendingPathComponent("Library", isDirectory: true)
        .appendingPathComponent("Application Support", isDirectory: true)
        .appendingPathComponent("Models", isDirectory: true)
    }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("VoiceMillModels", isDirectory: true)
  }

  static func installedDirectory(
    for spec: SpeechModelSpec, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) -> URL? {
    guard let root = modelsRoot(bundle: bundle, overrideRoot: overrideRoot) else { return nil }
    let dir = root
      .appendingPathComponent(spec.id.rawValue, isDirectory: true)
      .appendingPathComponent(spec.revision, isDirectory: true)
    let marker = dir.appendingPathComponent(verifiedMarkerName)
    guard let stamp = try? String(contentsOf: marker, encoding: .utf8),
      stamp.trimmingCharacters(in: .whitespacesAndNewlines) == spec.revision
    else { return nil }
    let sentinel = spec.id == .parakeet ? "config.json" : "vocab.json"
    guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(sentinel).path)
    else { return nil }
    return dir
  }

  static func installedDirectory(
    for id: SpeechModelID, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) -> URL? {
    guard let spec = spec(for: id, bundle: bundle) else { return nil }
    return installedDirectory(for: spec, bundle: bundle, overrideRoot: overrideRoot)
  }

  // Locate a model in the App Group shared store first, falling back to any
  // local bundle copy (e.g. developer override or legacy fixture).
  static func modelDirectory(
    for id: SpeechModelID, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) -> URL? {
    if let downloaded = installedDirectory(for: id, bundle: bundle, overrideRoot: overrideRoot) {
      return downloaded
    }
    if let bundled = bundle.url(forResource: id.rawValue, withExtension: nil),
      FileManager.default.fileExists(atPath: bundled.path)
    {
      return bundled
    }
    return nil
  }

  static func isInstalled(
    _ id: SpeechModelID, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) -> Bool {
    modelDirectory(for: id, bundle: bundle, overrideRoot: overrideRoot) != nil
  }

  static func isDownloaded(
    _ id: SpeechModelID, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) -> Bool {
    installedDirectory(for: id, bundle: bundle, overrideRoot: overrideRoot) != nil
  }

  static func installedBytes(
    for id: SpeechModelID, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) -> Int64? {
    guard let dir = installedDirectory(for: id, bundle: bundle, overrideRoot: overrideRoot)
    else { return nil }
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(
      at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
    else { return nil }
    var total: Int64 = 0
    for case let url as URL in enumerator {
      if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
        values.isRegularFile == true, let size = values.fileSize
      {
        total += Int64(size)
      }
    }
    return total
  }

  static func remove(
    _ id: SpeechModelID, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) throws {
    guard let root = modelsRoot(bundle: bundle, overrideRoot: overrideRoot) else { return }
    let modelRoot = root.appendingPathComponent(id.rawValue, isDirectory: true)
    if FileManager.default.fileExists(atPath: modelRoot.path) {
      try FileManager.default.removeItem(at: modelRoot)
    }
  }
}
