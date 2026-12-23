import AVFoundation

// Each attempt owns a complete immutable snapshot and a fresh session ID.
final class SpeechLink: @unchecked Sendable {
  private let queue = DispatchQueue(label: "VoiceMill.recognition", qos: .userInitiated)
  // The comparison screen runs this same message channel in the app
  // process. Only the keyboard hosts an out-of-process audio unit.
  private let local: (() -> any AUMessageChannel)?
  init(local: (() -> any AUMessageChannel)? = nil) { self.local = local }
  private var unit: AVAudioUnit?
  private var channel: (any AUMessageChannel)?
  private var session = UUID().uuidString
  private var ticket = UUID()
  private var busy = false
  private var failure = "engine"
  private var callback: SpeechClient.Completion?
  private var recording: Data?
  private var streamInfo: [AnyHashable: Any] = [:]
  func discard(_ id: String) {
    queue.async { [self] in
      _ = channel?.callAudioUnit?(["cmd": "discard", "id": id])
    }
  }
  private var attempt = 0

  private func dropConnection() {
    channel = nil
    unit = nil
  }

  /// Releases the Audio Unit connection so the speech extension can unload
  /// its Core ML models and suspend when the keyboard is offscreen or idle.
  func disconnect(unload: Bool = true) {
    queue.async { [self] in
      ticket = UUID()
      if busy { _ = send("cancel") }
      if unload, channel != nil { _ = send("unload") }
      clear()
      dropConnection()
    }
  }
  private func connect() -> Bool {
    if channel != nil { return true }
    if let local {
      channel = local()
      return true
    }
    let component = TranscriptionAUContract.componentDescription
    var found = false
    for _ in 0..<40 {
      if !AVAudioUnitComponentManager.shared().components(matching: component).isEmpty {
        found = true
        break
      }
      Thread.sleep(forTimeInterval: 0.025)
    }
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: AVAudioUnit?
    AVAudioUnit.instantiate(with: component, options: [.loadOutOfProcess]) { audioUnit, _ in
      result = audioUnit
      semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + 6) == .success, let result else {
      failure = found ? "launch" : "discovery"
      return false
    }
    unit = result
    channel = result.auAudioUnit.messageChannel(for: TranscriptionAUContract.messageChannelName)
    return true
  }
  private func send(_ command: String, _ payload: [AnyHashable: Any] = [:]) -> [AnyHashable: Any]? {
    var request = payload
    request["cmd"] = command
    request["id"] = session
    guard let reply = channel?.callAudioUnit?(request), let status = reply["status"] as? String
    else {
      failure = "link " + command
      return nil
    }
    guard status != "failed" else {
      let reason = reply["reason"] as? String
      failure = (reason == "model" || reason == "missingModel") ? reason! : "rejected " + command
      return nil
    }
    return reply
  }
  func warm(nemotron: Bool = false) {
    queue.async { [self] in
      if !busy, connect(), send(nemotron ? "warmNemotron" : "warm") == nil { dropConnection() }
    }
  }
  func abandon() {
    queue.async { [self] in
      ticket = UUID()
      if busy { _ = send("cancel") }
      clear()
    }
  }
  private func clear() {
    busy = false
    recording = nil
    callback = nil
  }
  func decode(_ pcm: Data, stream: String? = nil, offset: Int = 0, final: Bool = false, callback: @escaping SpeechClient.Completion) {
    queue.async { [self] in
      ticket = UUID()
      busy = true
      self.callback = callback
      streamInfo = stream.map { ["stream": $0, "offset": offset, "final": final] } ?? [:]
      recording = pcm
      attempt = 0
      start()
    }
  }
  private func start() {
    guard let audio = recording else { return }
    session = UUID().uuidString
    attempt += 1
    guard connect(), send("begin") != nil else {
      retry()
      return
    }
    for offset in stride(from: 0, to: audio.count, by: 32768) {
      #if DEBUG && targetEnvironment(simulator) && VOICE_MILL_DROP
        if attempt == 1 && offset > 0 { dropConnection() }
      #endif
      let data = audio.subdata(in: offset..<min(offset + 32768, audio.count))
      guard send("append", ["audio": data, "hz": 16000.0]) != nil else {
        retry()
        return
      }
    }
    guard send("finish", streamInfo) != nil else {
      retry()
      return
    }
    poll(ticket, 1500)
  }
  private func retry() {
    let active = ticket
    dropConnection()
    guard streamInfo.isEmpty, attempt == 1, failure != "model", failure != "missingModel" else {
      complete(nil, failure)
      return
    }
    queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
      guard let self, self.ticket == active else { return }
      self.start()
    }
  }
  private func poll(_ token: UUID, _ remaining: Int) {
    guard token == ticket, busy else { return }
    guard remaining > 0 else {
      // The channel is still answering polls. Keep its loading model
      // alive for Retry instead of forcing a second compilation.
      if send("cancel") == nil { dropConnection() }
      complete(nil, "timeout")
      return
    }
    guard let response = send("poll") else {
      retry()
      return
    }
    if response["status"] as? String == "waiting" {
      queue.asyncAfter(deadline: .now() + (remaining > 1300 ? 0.010 : 0.030)) { [weak self] in
        self?.poll(token, remaining - 1)
      }
    } else if let text = response["text"] as? String {
      let cpu = response["cpu"] as? String == "yes"
      complete(
        text, response["engine"] as? String ?? (cpu ? "CPU" : attempt > 1 ? "retry · " + failure : "Parakeet"),
        ms: (response["ms"] as? String).flatMap(Int.init))
    } else {
      failure = "reply"
      retry()
    }
  }
  private func complete(_ text: String?, _ route: String, ms: Int? = nil) {
    let block = callback
    clear()
    DispatchQueue.main.async { block?(SpeechResult(text: text, route: route, inferenceMS: ms)) }
  }
}
