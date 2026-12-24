import AppleArchive
import CryptoKit
import Foundation
import System

enum ModelInstallError: Error, LocalizedError, Equatable {
  case storageUnavailable
  case archiveDigestMismatch
  case extractionFailed
  case fileDigestMismatch(String)

  var errorDescription: String? {
    switch self {
    case .storageUnavailable: return "Shared model storage is unavailable."
    case .archiveDigestMismatch: return "Downloaded archive failed checksum verification."
    case .extractionFailed: return "Could not unpack the speech model archive."
    case .fileDigestMismatch(let name): return "Model file failed checksum verification: \(name)."
    }
  }
}

enum ModelInstaller {
  static func sha256Hex(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = try autoreleasepool { try handle.read(upToCount: 1024 * 1024) }
      guard let chunk, !chunk.isEmpty else { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  // Stream-verify archive SHA-256, unpack Apple Archive into a staging folder,
  // verify every file digest in the pinned manifest, and atomically publish into
  // the App Group Models directory (excluded from iCloud backup).
  @discardableResult
  static func install(
    archiveURL: URL, spec: SpeechModelSpec, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) throws -> URL {
    guard let root = ModelStore.modelsRoot(bundle: bundle, overrideRoot: overrideRoot) else {
      throw ModelInstallError.storageUnavailable
    }
    let archiveDigest = try sha256Hex(of: archiveURL)
    guard archiveDigest == spec.archiveSHA256 else {
      throw ModelInstallError.archiveDigestMismatch
    }

    let fm = FileManager.default
    let modelParent = root.appendingPathComponent(spec.id.rawValue, isDirectory: true)
    try fm.createDirectory(at: modelParent, withIntermediateDirectories: true)
    excludeFromBackup(root)
    excludeFromBackup(modelParent)

    let staging = modelParent.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: staging) }

    try extractAppleArchive(from: archiveURL, to: staging)
    return try verifyAndPublish(staging: staging, modelParent: modelParent, spec: spec)
  }

  /// Verify every file in a pre-staged directory (e.g. downloaded directly from Hugging Face)
  /// against `spec.files` SHA-256 digests and atomically publish into the shared Models store.
  @discardableResult
  static func install(
    directory stagedDirectory: URL, spec: SpeechModelSpec, bundle: Bundle = .main, overrideRoot: URL? = nil
  ) throws -> URL {
    guard let root = ModelStore.modelsRoot(bundle: bundle, overrideRoot: overrideRoot) else {
      throw ModelInstallError.storageUnavailable
    }
    let fm = FileManager.default
    let modelParent = root.appendingPathComponent(spec.id.rawValue, isDirectory: true)
    try fm.createDirectory(at: modelParent, withIntermediateDirectories: true)
    excludeFromBackup(root)
    excludeFromBackup(modelParent)

    let staging = modelParent.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: staging) }
    try fm.copyItem(at: stagedDirectory, to: staging)
    return try verifyAndPublish(staging: staging, modelParent: modelParent, spec: spec)
  }

  private static func verifyAndPublish(
    staging: URL, modelParent: URL, spec: SpeechModelSpec
  ) throws -> URL {
    let fm = FileManager.default
    for (relPath, expectedDigest) in spec.files {
      let fileURL = staging.appendingPathComponent(relPath)
      guard fm.fileExists(atPath: fileURL.path) else {
        throw ModelInstallError.fileDigestMismatch(relPath)
      }
      let actualDigest = try sha256Hex(of: fileURL)
      guard actualDigest == expectedDigest else {
        throw ModelInstallError.fileDigestMismatch(relPath)
      }
    }

    let marker = staging.appendingPathComponent(ModelStore.verifiedMarkerName)
    try (spec.revision + "\n").write(to: marker, atomically: true, encoding: .utf8)

    let target = modelParent.appendingPathComponent(spec.revision, isDirectory: true)
    if fm.fileExists(atPath: target.path) {
      try fm.removeItem(at: target)
    }
    try fm.moveItem(at: staging, to: target)
    excludeFromBackup(target)

    // Remove older model revisions to avoid wasting device storage.
    if let siblings = try? fm.contentsOfDirectory(at: modelParent, includingPropertiesForKeys: nil) {
      for item in siblings where item.lastPathComponent != spec.revision {
        try? fm.removeItem(at: item)
      }
    }
    return target
  }

  private static func extractAppleArchive(from archiveURL: URL, to destinationDir: URL) throws {
    guard let readStream = ArchiveByteStream.fileStream(
      path: FilePath(archiveURL.path),
      mode: .readOnly,
      options: [],
      permissions: FilePermissions(rawValue: 0o644)
    ) else {
      throw ModelInstallError.extractionFailed
    }
    defer { try? readStream.close() }

    guard let decompressStream = ArchiveByteStream.decompressionStream(readingFrom: readStream) else {
      throw ModelInstallError.extractionFailed
    }
    defer { try? decompressStream.close() }

    guard let decodeStream = ArchiveStream.decodeStream(readingFrom: decompressStream) else {
      throw ModelInstallError.extractionFailed
    }
    defer { try? decodeStream.close() }

    guard let extractStream = ArchiveStream.extractStream(
      extractingTo: FilePath(destinationDir.path),
      flags: [.ignoreOperationNotPermitted]
    ) else {
      throw ModelInstallError.extractionFailed
    }
    defer { try? extractStream.close() }

    do {
      _ = try ArchiveStream.process(readingFrom: decodeStream, writingTo: extractStream)
    } catch {
      throw ModelInstallError.extractionFailed
    }
  }

  private static func excludeFromBackup(_ url: URL) {
    var mutableURL = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? mutableURL.setResourceValues(values)
  }
}
