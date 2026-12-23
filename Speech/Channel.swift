import AVFoundation
import AudioToolbox

private actor Recognizer {
  let resources: Bundle?
  init(resources: Bundle?) { self.resources = resources }

  private var model: Parakeet?
  private var nemo: NemotronSession?
  func prepareNemotron() throws {
    if nemo == nil {
      model?.unload()
      model = nil
      guard let url = ModelStore.modelDirectory(for: .nemotron, bundle: resources ?? .main)
      else { throw ParakeetError.modelNotFound }
      nemo = try NemotronSession(directory: url)
    }
  }
  func stream(_ data: Data, id: String, offset: Int, final: Bool) throws -> [String: String] {
    try Task.checkCancellation()
    try prepareNemotron()
    try Task.checkCancellation()
    guard let nemo else { throw ParakeetError.modelNotFound }
    let text = try nemo.process(data, id: id, offset: offset, final: final)
    return ["status": "done", "text": text, "engine": "Nemotron"]
  }
  func discard(_ id: String) { nemo?.discard(id) }
  private var cpu = false
  func prepare() throws -> Parakeet {
    nemo = nil
    if let model { return model }
    guard
      let url = ModelStore.modelDirectory(for: .parakeet, bundle: resources ?? .main)
    else { throw ParakeetError.modelNotFound }
    let useCPU = cpu
    let loaded = try Parakeet(
      fromModelURL: url,
      backendFactory: { try ParakeetCoreMLBackend(modelDirectoryURL: $0, cpuOnly: useCPU) })
    model = loaded
    return loaded
  }

  func decode(_ data: Data, rate: Double) async throws -> [String: String] {
    guard rate == 16000, data.count % 4 == 0 else { throw ParakeetError.invalidFrames }
    var samples = [Float](repeating: 0, count: data.count / 4)
    _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
    guard samples.allSatisfy(\.isFinite), samples.contains(where: { abs($0) > 0.002 }) else {
      return ["status": "done", "text": ""]
    }
    do { return try await run(samples) } catch {
      try Task.checkCancellation()
      guard !cpu else { throw error }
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
    return ["status": "done", "text": text, "cpu": cpu ? "yes" : "no"]
  }
}

final class TranscriptionAUMessageChannel: NSObject, AUMessageChannel {
  var callHostBlock: CallHostBlock?
  private let lock = NSLock()
  private let engine: Recognizer
  init(resources: Bundle?) {
    engine = Recognizer(resources: resources)
    super.init()
  }

  private var token = ""
  private var audio = Data()
  private var rate = 0.0
  private var job: Task<Void, Never>?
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
    if command == "warmNemotron" {
      Task(priority: .userInitiated) { [engine] in try? await engine.prepareNemotron() }
      return ok
    }
    if command == "warm" {
      Task(priority: .userInitiated) { [engine] in _ = try? await engine.prepare() }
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
