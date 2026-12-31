import AVFoundation
import AudioToolbox

actor TranscriptionRecognizer {
  let resources: Bundle?
  private let idleTimeout: Duration
  init(resources: Bundle?, idleTimeout: Duration = .seconds(90)) {
    self.resources = resources
    self.idleTimeout = idleTimeout
  }

  private var model: Parakeet?
  private var nemo: NemotronSession?
  private var idleTask: Task<Void, Never>?
  private var generation: UInt64 = 0
  private var activeOperations = 0
  var hasLoadedModel: Bool { model != nil || nemo != nil }

  func unload() {
    generation &+= 1
    idleTask?.cancel()
    idleTask = nil
    model?.unload()
    model = nil
    loadedModelID = nil
    nemo = nil
  }

  private func scheduleIdleUnload() {
    idleTask?.cancel()
    guard activeOperations == 0, hasLoadedModel else {
      idleTask = nil
      return
    }
    let expectedGeneration = generation
    let timeout = idleTimeout
    idleTask = Task { [weak self] in
      do { try await Task.sleep(for: timeout) } catch { return }
      guard !Task.isCancelled else { return }
      await self?.unloadIfIdle(generation: expectedGeneration)
    }
  }

  private func unloadIfIdle(generation expectedGeneration: UInt64) {
    guard activeOperations == 0, generation == expectedGeneration else { return }
    unload()
  }

  func prepareNemotron() throws {
    idleTask?.cancel()
    if nemo == nil {
      model?.unload()
      model = nil
      guard let url = ModelStore.modelDirectory(for: .nemotron, bundle: resources ?? .main)
      else { throw ParakeetError.modelNotFound }
      let loaded = try NemotronSession(directory: url)
      if Task.isCancelled { return }
      nemo = loaded
    }
    scheduleIdleUnload()
  }
  func stream(_ data: Data, id: String, offset: Int, final: Bool) throws -> [String: String] {
    idleTask?.cancel()
    activeOperations += 1
    defer {
      activeOperations -= 1
      scheduleIdleUnload()
    }
    try Task.checkCancellation()
    try prepareNemotron()
    try Task.checkCancellation()
    guard let nemo else { throw ParakeetError.modelNotFound }
    let text = try nemo.process(data, id: id, offset: offset, final: final)
    return ["status": "done", "text": text, "engine": "Nemotron"]
  }
  func discard(_ id: String) { nemo?.discard(id) }
  private var cpu = false
  private var loadedModelID: SpeechModelID?
  func prepare() throws -> Parakeet {
    idleTask?.cancel()
    nemo = nil
    guard
      let resolved = ModelStore.preferredOfflineModel(bundle: resources ?? .main)
    else { throw ParakeetError.modelNotFound }
    if let model, loadedModelID == resolved.id {
      scheduleIdleUnload()
      return model
    }
    model?.unload()
    model = nil
    loadedModelID = nil
    let useCPU = cpu
    let loaded = try Parakeet(
      fromModelURL: resolved.url,
      backendFactory: { try ParakeetCoreMLBackend(modelDirectoryURL: $0, cpuOnly: useCPU) })
    if Task.isCancelled {
      loaded.unload()
      throw CancellationError()
    }
    model = loaded
    loadedModelID = resolved.id
    scheduleIdleUnload()
    return loaded
  }

  func decode(_ data: Data, rate: Double) async throws -> [String: String] {
    idleTask?.cancel()
    activeOperations += 1
    defer {
      activeOperations -= 1
      scheduleIdleUnload()
    }
    guard rate == 16000, data.count % 4 == 0 else { throw ParakeetError.invalidFrames }
    var samples = [Float](repeating: 0, count: data.count / 4)
    _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
    guard samples.allSatisfy(\.isFinite), samples.contains(where: { abs($0) > 0.002 }) else {
      return ["status": "done", "text": ""]
    }
    let started = generation
    do { return try await run(samples) } catch {
      try Task.checkCancellation()
      guard started == generation, !cpu, ParakeetError.allowsCPUFallback(error) else { throw error }
      model?.unload()
      model = nil
      cpu = true
      return try await run(samples)
    }
  }
  private func run(_ samples: [Float]) async throws -> [String: String] {
    try Task.checkCancellation()
    let engine = try prepare()
    try Task.checkCancellation()
    var parts = [String]()
    for range in QuietWindows.ranges(samples) {
      try Task.checkCancellation()
      var segment = Array(samples[range])
      segment.append(contentsOf: repeatElement(0, count: 3200))
      let words = try await engine.transcribe(audioFrames: segment).map(\.text)
        .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
      if !words.isEmpty { parts.append(words) }
    }
    let text = parts.joined(separator: " ")
    let engineName = loadedModelID?.displayName ?? "Fluid Speech"
    return ["status": "done", "text": text, "engine": engineName, "cpu": cpu ? "yes" : "no"]
  }
}

final class TranscriptionAUMessageChannel: NSObject, AUMessageChannel {
  var callHostBlock: CallHostBlock?
  private let lock = NSLock()
  private let engine: TranscriptionRecognizer
  init(resources: Bundle?) {
    engine = TranscriptionRecognizer(resources: resources)
    super.init()
  }
  init(engine: TranscriptionRecognizer) {
    self.engine = engine
    super.init()
  }

  private var token = ""
  private var audio = Data()
  private var rate = 0.0
  private var job: Task<Void, Never>?
  private var warming: (command: String, task: Task<Void, Never>)?
  private var reply = ["status": "waiting"]

  private func complete(_ answer: [String: String], for id: String) {
    lock.withLock { if token == id { reply = answer } }
  }
  private func reset() {
    job?.cancel()
    job = nil
    token = ""
    rate = 0
    audio = Data()
    reply = ["status": "waiting"]
  }

  func callAudioUnit(_ message: [AnyHashable: Any]) -> [AnyHashable: Any] {
    lock.lock()
    defer { lock.unlock() }
    let failed = ["status": "failed"]
    let ok = ["status": "ok"]
    guard let command = message["cmd"] as? String, let id = message["id"] as? String, !id.isEmpty
    else { return failed }
    if command == "discard" {
      Task { [engine] in await engine.discard(id) }
      return ok
    }
    if command == "unload" {
      warming?.task.cancel()
      warming = nil
      reset()
      Task { [engine] in await engine.unload() }
      return ok
    }
    if command == "warmNemotron" || command == "warm" {
      // A press can arrive while presentation is still loading the model.
      // Join that load even on a slow first launch.
      if warming?.command == command { return ok }
      warming?.task.cancel()
      let task = Task(priority: .userInitiated) { [weak self, engine] in
        guard !Task.isCancelled else { return }
        if command == "warmNemotron" {
          try? await engine.prepareNemotron()
        } else {
          _ = try? await engine.prepare()
        }
        self?.lock.withLock {
          if !Task.isCancelled { self?.warming = nil }
        }
      }
      warming = (command, task)
      return ok
    }
    if command == "begin" {
      reset()
      token = id
      return ok
    }
    guard id == token else { return failed }
    switch command {
    case "append":
      guard job == nil, let bytes = message["audio"] as? Data, bytes.count % 4 == 0,
        let hz = message["hz"] as? Double, (8000...96000).contains(hz),
        rate == 0 || hz == rate, audio.count + bytes.count <= Int(hz) * 4 * 61
      else {
        reset()
        return failed
      }
      rate = hz
      audio.append(bytes)
      return ok
    case "finish":
      let stream = message["stream"] as? String
      let offset = message["offset"] as? Int ?? -1
      let final = message["final"] as? Bool ?? false
      guard job == nil, !audio.isEmpty || (stream != nil && final) else {
        reset()
        return failed
      }
      let start = ProcessInfo.processInfo.systemUptime
      job = Task(priority: .userInitiated) { [weak self, engine, audio, rate] in
        do {
          var response: [String: String]
          if let stream {
            response = try await engine.stream(audio, id: stream, offset: offset, final: final)
          } else {
            response = try await engine.decode(audio, rate: rate)
          }
          response["ms"] = String(Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
          self?.complete(response, for: id)
        } catch {
          let reason = (error as? ParakeetError) == .modelNotFound ? "missingModel" : "model"
          self?.complete(["status": "failed", "reason": reason], for: id)
        }
      }
      audio = Data()
      return ok
    case "poll":
      let answer = reply
      if reply["status"] != "waiting" { reset() }
      return answer
    case "cancel":
      reset()
      return ok
    default: return failed
    }
  }
}
