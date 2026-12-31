import Foundation

enum SpeechModelID: String, CaseIterable, Codable, Sendable, Identifiable {
  case parakeet
  case nemotron
  case fluidSpeechPro = "fluid-speech-pro"
  case fluidSpeechMini = "fluid-speech-mini"

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .parakeet: return "Parakeet"
    case .nemotron: return "Nemotron"
    case .fluidSpeechPro: return "Fluid Speech Pro"
    case .fluidSpeechMini: return "Fluid Speech Mini"
    }
  }

  var summary: String {
    switch self {
    case .parakeet: return "Legacy · Multilingual offline model"
    case .nemotron: return "Optional · Streams live drafts while speaking"
    case .fluidSpeechPro: return "Optional · Highest accuracy (25 languages)"
    case .fluidSpeechMini: return "Default · Fast, accurate English (244 MB)"
    }
  }
}

struct SpeechModelSpec: Codable, Equatable, Sendable {
  let id: SpeechModelID
  let revision: String
  let archive: String
  let archiveSHA256: String
  let archiveBytes: Int64
  let sourceBaseURL: String?
  let files: [String: String]

  init(
    id: SpeechModelID,
    revision: String,
    archive: String,
    archiveSHA256: String,
    archiveBytes: Int64,
    sourceBaseURL: String? = nil,
    files: [String: String]
  ) {
    self.id = id
    self.revision = revision
    self.archive = archive
    self.archiveSHA256 = archiveSHA256
    self.archiveBytes = archiveBytes
    self.sourceBaseURL = sourceBaseURL
    self.files = files
  }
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

  // The signed catalog is immutable for the process lifetime. Keep user choices
  // and install markers live, and retry reads if the initial load failed.
  private static let mainCatalog = readCatalog(.main)

  static func catalog(bundle: Bundle = .main) -> SpeechModelCatalog? {
    if bundle === Bundle.main, let mainCatalog { return mainCatalog }
    return readCatalog(bundle)
  }

  private static func readCatalog(_ bundle: Bundle) -> SpeechModelCatalog? {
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
      if let env = ProcessInfo.processInfo.environment["VOICEMILL_MODEL_BASE_URL"]?
        .trimmingCharacters(in: .whitespacesAndNewlines),
        let url = resolvedArchiveURL(base: env, archive: spec.archive)
      {
        return url
      }
    #endif
    guard let configured = (bundle.object(forInfoDictionaryKey: "VoiceMillModelBaseURL") as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    else { return nil }
    return resolvedArchiveURL(base: configured, archive: spec.archive)
  }

  private static func resolvedArchiveURL(base: String, archive: String) -> URL? {
    guard !base.isEmpty, !base.contains("$(") else { return nil }
    let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
    guard let url = URL(string: trimmed + "/" + archive),
      let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
      let host = url.host, !host.isEmpty
    else { return nil }
    return url
  }

  /// Direct per-file download URLs (e.g. pinned Hugging Face commit URLs) used when no
  /// custom `.aar` mirror (`VoiceMillModelBaseURL` / R2) is configured.
  static func directFileURLs(for spec: SpeechModelSpec) -> [(relativePath: String, url: URL)]? {
    guard let raw = spec.sourceBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty
    else { return nil }
    let base = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
    var result: [(relativePath: String, url: URL)] = []
    result.reserveCapacity(spec.files.count)
    for relPath in spec.files.keys.sorted() {
      guard let url = URL(string: "\(base)/\(relPath)?download=true") else { return nil }
      result.append((relPath, url))
    }
    return result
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
    let sentinel = spec.id == .nemotron ? "vocab.json" : "config.json"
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

  static let preferredOfflineModelFileName = ".preferred-offline-model"
  static let offlineModelIDs: [SpeechModelID] = [.fluidSpeechPro, .fluidSpeechMini, .parakeet]

  static var offlineEngineNames: Set<String> {
    Set(offlineModelIDs.map(\.displayName) + ["Fluid Speech"])
  }

  static func preferredOfflineModelChoice(
    bundle: Bundle = .main, overrideRoot: URL? = nil
  ) -> SpeechModelID? {
    guard let root = modelsRoot(bundle: bundle, overrideRoot: overrideRoot) else { return nil }
    let file = root.appendingPathComponent(preferredOfflineModelFileName)
    guard let raw = try? String(contentsOf: file, encoding: .utf8) else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let id = SpeechModelID(rawValue: trimmed), offlineModelIDs.contains(id) else {
      return nil
    }
    return id
  }

  static func setPreferredOfflineModel(
    _ id: SpeechModelID?, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) {
    guard let root = modelsRoot(bundle: bundle, overrideRoot: overrideRoot) else { return }
    let file = root.appendingPathComponent(preferredOfflineModelFileName)
    let fm = FileManager.default
    guard let id, offlineModelIDs.contains(id) else {
      try? fm.removeItem(at: file)
      return
    }
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    try? Data(id.rawValue.utf8).write(to: file, options: .atomic)
  }

  /// Resolves the highest-priority installed offline FastConformer-TDT model:
  /// user preference (if installed) → Fluid Speech Pro → Fluid Speech Mini (default) → legacy Parakeet.
  static func preferredOfflineModel(
    bundle: Bundle = .main, overrideRoot: URL? = nil
  ) -> (id: SpeechModelID, url: URL)? {
    var order = offlineModelIDs
    if let preferred = preferredOfflineModelChoice(bundle: bundle, overrideRoot: overrideRoot) {
      order.removeAll { $0 == preferred }
      order.insert(preferred, at: 0)
    }
    for id in order {
      if let url = modelDirectory(for: id, bundle: bundle, overrideRoot: overrideRoot) {
        return (id, url)
      }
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

  static func onDiskBytes(
    for id: SpeechModelID, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) -> Int64? {
    guard let root = modelsRoot(bundle: bundle, overrideRoot: overrideRoot) else { return nil }
    let dir = root.appendingPathComponent(id.rawValue, isDirectory: true)
    let fm = FileManager.default
    guard fm.fileExists(atPath: dir.path),
      let enumerator = fm.enumerator(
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
    return total > 0 ? total : nil
  }

  static func remove(
    _ id: SpeechModelID, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) throws {
    guard let root = modelsRoot(bundle: bundle, overrideRoot: overrideRoot) else { return }
    let modelRoot = root.appendingPathComponent(id.rawValue, isDirectory: true)
    if FileManager.default.fileExists(atPath: modelRoot.path) {
      try FileManager.default.removeItem(at: modelRoot)
    }
    if preferredOfflineModelChoice(bundle: bundle, overrideRoot: overrideRoot) == id {
      setPreferredOfflineModel(nil, bundle: bundle, overrideRoot: overrideRoot)
    }
  }
}
