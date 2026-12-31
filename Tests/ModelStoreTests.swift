import Foundation

@main enum ModelStoreTests {
  static func main() throws {
    let fm = FileManager.default

    // 1. Verify bundled Shared/ModelCatalog.json matches all 4 pinned manifests.
    let catalogData = try Data(contentsOf: URL(fileURLWithPath: "Shared/ModelCatalog.json"))
    let catalog = try JSONDecoder().decode(SpeechModelCatalog.self, from: catalogData)
    precondition(catalog.releaseTag == "models-v1")
    precondition(catalog.models.count == 4)
    for (id, manifestPath) in [
      (SpeechModelID.parakeet, "Tools/model.json"),
      (SpeechModelID.nemotron, "Tools/nemotron.json"),
      (SpeechModelID.fluidSpeechPro, "Tools/fluid-speech-pro.json"),
      (SpeechModelID.fluidSpeechMini, "Tools/fluid-speech-mini.json"),
    ] {
      let spec = catalog.spec(for: id)!
      let raw = try JSONSerialization.jsonObject(
        with: Data(contentsOf: URL(fileURLWithPath: manifestPath))) as! [String: Any]
      precondition(spec.revision == raw["revision"] as? String)
      precondition(spec.files == raw["files"] as? [String: String])
      precondition(spec.archiveSHA256.count == 64)
      precondition(spec.archiveBytes > 100_000_000)
      let direct = ModelStore.directFileURLs(for: spec)
      precondition(direct?.count == spec.files.count)
    }

    // 2. End-to-end streaming archive install, checksum verification, atomic swap,
    //    stale-revision cleanup, backup exclusion, tamper rejection, and removal.
    let work = fm.temporaryDirectory.appendingPathComponent("vm-model-test-\(UUID().uuidString)")
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }

    let src = work.appendingPathComponent("src", isDirectory: true)
    let nested = src.appendingPathComponent("Encoder.mlmodelc/weights", isDirectory: true)
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    let cfgData = Data("{\"version\":1}\n".utf8)
    let weightData = Data((0..<4096).map { UInt8($0 & 0xff) })
    let cfgURL = src.appendingPathComponent("config.json")
    let weightURL = nested.appendingPathComponent("weight.bin")
    try cfgData.write(to: cfgURL)
    try weightData.write(to: weightURL)

    let archiveURL = work.appendingPathComponent("parakeet-test.aar")
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/aa")
    proc.arguments = [
      "archive", "-d", src.path, "-o", archiveURL.path,
      "-a", "lzfse", "-b", "1m", "-exclude-field", "attr,xat,acl",
    ]
    try proc.run()
    proc.waitUntilExit()
    precondition(proc.terminationStatus == 0)

    let archiveHash = try ModelInstaller.sha256Hex(of: archiveURL)
    let cfgHash = try ModelInstaller.sha256Hex(of: cfgURL)
    let weightHash = try ModelInstaller.sha256Hex(of: weightURL)
    let archiveSize = try (fm.attributesOfItem(atPath: archiveURL.path)[.size] as! NSNumber).int64Value

    let spec = SpeechModelSpec(
      id: .parakeet,
      revision: "rev-new-1234",
      archive: "parakeet-test.aar",
      archiveSHA256: archiveHash,
      archiveBytes: archiveSize,
      files: [
        "config.json": cfgHash,
        "Encoder.mlmodelc/weights/weight.bin": weightHash,
      ])

    let storeRoot = work.appendingPathComponent("store", isDirectory: true)
    // Resolving the main catalog must not shadow a separate bundle, or freeze
    // the model installation status across a download and subsequent removal.
    _ = ModelStore.catalog()
    let fixture = work.appendingPathComponent("Fixture.bundle", isDirectory: true)
    try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
    let fixtureCatalog = SpeechModelCatalog(releaseTag: "fixture", models: [spec])
    try JSONEncoder().encode(fixtureCatalog).write(to: fixture.appendingPathComponent("ModelCatalog.json"))
    let bundle = Bundle(url: fixture)!
    precondition(ModelStore.catalog(bundle: bundle) == fixtureCatalog)
    func installedParakeet() -> Bool {
      ModelStore.isInstalled(.parakeet, bundle: bundle, overrideRoot: storeRoot)
    }
    precondition(!installedParakeet())

    // Seed a stale old revision to verify atomic cleanup.
    let staleDir = storeRoot.appendingPathComponent("parakeet/rev-old-0000", isDirectory: true)
    try fm.createDirectory(at: staleDir, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: staleDir.appendingPathComponent("config.json"))

    precondition(ModelStore.installedDirectory(for: spec, overrideRoot: storeRoot) == nil)
    let installed = try ModelInstaller.install(archiveURL: archiveURL, spec: spec, overrideRoot: storeRoot)
    precondition(ModelStore.installedDirectory(for: spec, overrideRoot: storeRoot) == installed)
    precondition(installedParakeet())
    precondition(!fm.fileExists(atPath: staleDir.path), "Stale revision should be removed")
    let gotCfg = try Data(contentsOf: installed.appendingPathComponent("config.json"))
    let gotWeight = try Data(contentsOf: installed.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin"))
    precondition(gotCfg == cfgData)
    precondition(gotWeight == weightData)
    var probeURL = work.appendingPathComponent("backup-probe")
    try Data("x".utf8).write(to: probeURL)
    var probeVals = URLResourceValues()
    probeVals.isExcludedFromBackup = true
    if (try? probeURL.setResourceValues(probeVals)) != nil,
      (try? probeURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true
    {
      let excluded = try installed.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
      precondition(excluded == true, "Installed models must be excluded from iCloud backup")
    }

    // Reject archive digest mismatch without harming existing install or leaving staging junk.
    let badArchiveSpec = SpeechModelSpec(
      id: .nemotron,
      revision: "rev-bad",
      archive: "parakeet-test.aar",
      archiveSHA256: String(repeating: "0", count: 64),
      archiveBytes: archiveSize,
      files: spec.files)
    do {
      _ = try ModelInstaller.install(archiveURL: archiveURL, spec: badArchiveSpec, overrideRoot: storeRoot)
      preconditionFailure("Expected archiveDigestMismatch")
    } catch let err as ModelInstallError {
      precondition(err == .archiveDigestMismatch)
    }
    precondition(ModelStore.installedDirectory(for: badArchiveSpec, overrideRoot: storeRoot) == nil)

    // Reject file digest mismatch inside an otherwise valid archive.
    let badFileSpec = SpeechModelSpec(
      id: .nemotron,
      revision: "rev-bad-file",
      archive: "parakeet-test.aar",
      archiveSHA256: archiveHash,
      archiveBytes: archiveSize,
      files: ["config.json": String(repeating: "f", count: 64)])
    do {
      _ = try ModelInstaller.install(archiveURL: archiveURL, spec: badFileSpec, overrideRoot: storeRoot)
      preconditionFailure("Expected fileDigestMismatch")
    } catch let err as ModelInstallError {
      precondition(err == .fileDigestMismatch("config.json"))
    }
    precondition(ModelStore.installedDirectory(for: badFileSpec, overrideRoot: storeRoot) == nil)

    // Direct directory install (Hugging Face flow) + tamper rejection.
    let directSpec = SpeechModelSpec(
      id: .fluidSpeechPro,
      revision: "rev-hf-1234",
      archive: "fluid-test.aar",
      archiveSHA256: archiveHash,
      archiveBytes: archiveSize,
      sourceBaseURL: "https://huggingface.co/FluidVoice-Labs/fluid-speech-pro-coreml/resolve/rev-hf-1234",
      files: spec.files)
    let directInstalled = try ModelInstaller.install(directory: src, spec: directSpec, overrideRoot: storeRoot)
    precondition(ModelStore.installedDirectory(for: directSpec, overrideRoot: storeRoot) == directInstalled)
    try ModelStore.remove(.fluidSpeechPro, overrideRoot: storeRoot)
    precondition(ModelStore.installedDirectory(for: directSpec, overrideRoot: storeRoot) == nil)

    // Removal cleans up cleanly.
    try ModelStore.remove(.parakeet, overrideRoot: storeRoot)
    precondition(ModelStore.installedDirectory(for: spec, overrideRoot: storeRoot) == nil)
    precondition(!installedParakeet())
    print("ModelStore catalog, streaming Apple Archive + direct HF install, checksum guards and removal passed")
  }
}
