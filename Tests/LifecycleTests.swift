import AVFoundation
import Foundation

struct SpeechResult: Sendable {
  let text: String?
  let route: String
  var inferenceMS: Int?
  var overlapped = false
}

enum SpeechClient {
  typealias Completion = @MainActor (SpeechResult) -> Void
}

private final class CommandLog: @unchecked Sendable {
  private let lock = NSLock()
  private var entries = [String]()

  func append(_ command: String) {
    lock.lock()
    entries.append(command)
    lock.unlock()
  }

  var commands: [String] {
    lock.lock()
    defer { lock.unlock() }
    return entries
  }
}

private final class SpyChannel: NSObject, AUMessageChannel {
  var callHostBlock: CallHostBlock?
  let log: CommandLog
  var holdPoll = false

  init(log: CommandLog = CommandLog()) {
    self.log = log
  }

  func callAudioUnit(_ message: [AnyHashable: Any]) -> [AnyHashable: Any] {
    let cmd = (message["cmd"] as? String) ?? ""
    log.append(cmd)
    if holdPoll && cmd == "poll" { return ["status": "waiting"] }
    if cmd == "poll" { return ["status": "done", "text": "hello", "engine": "Parakeet"] }
    return ["status": "ok"]
  }
}

@main enum LifecycleTests {
  static func main() async throws {
    // 1. SpeechLink.disconnect(unload: true) sends "unload", releases its channel,
    //    and cleanly reconnects on subsequent warm().
    var created = 0
    let log1 = CommandLog()
    weak var firstChannel: SpyChannel?
    var spy1: SpyChannel? = SpyChannel(log: log1)
    firstChannel = spy1
    let link = SpeechLink {
      created += 1
      if created == 1, let ch = spy1 {
        spy1 = nil
        return ch
      }
      return SpyChannel()
    }
    link.warm()
    try await Task.sleep(for: .milliseconds(40))
    precondition(created == 1, "Expected initial SpeechLink connection")
    precondition(log1.commands == ["warm"], "Expected warm command")

    link.disconnect(unload: true)
    try await Task.sleep(for: .milliseconds(60))
    precondition(log1.commands == ["warm", "unload"], "Expected unload command on disconnect")
    precondition(firstChannel == nil, "Expected SpeechLink.disconnect to release channel reference")

    link.warm()
    try await Task.sleep(for: .milliseconds(40))
    precondition(created == 2, "Expected clean reconnect after disconnect")
    link.disconnect(unload: false)
    try await Task.sleep(for: .milliseconds(40))

    // 2. Disconnecting during an active decode sends cancel + unload and drops channel.
    let activeLog = CommandLog()
    weak var weakActive: SpyChannel?
    var activeBox: SpyChannel? = {
      let spy = SpyChannel(log: activeLog)
      spy.holdPoll = true
      weakActive = spy
      return spy
    }()
    let activeLink = SpeechLink {
      let ch = activeBox!
      activeBox = nil
      return ch
    }
    let pcm = Data(repeating: 0, count: 4096)
    activeLink.decode(pcm) { _ in }
    try await Task.sleep(for: .milliseconds(40))
    activeLink.disconnect(unload: true)
    try await Task.sleep(for: .milliseconds(60))
    precondition(activeLog.commands.contains("cancel"), "Expected cancel during active decode disconnect")
    precondition(activeLog.commands.contains("unload"), "Expected unload during disconnect")
    precondition(weakActive == nil, "Expected active decode channel to deallocate on disconnect")

    // 3. Shared TranscriptionRecognizer across multiple AU channels handles unload cleanly.
    let sharedEngine = TranscriptionRecognizer(resources: nil, idleTimeout: .milliseconds(50))
    let chA = TranscriptionAUMessageChannel(engine: sharedEngine)
    let chB = TranscriptionAUMessageChannel(engine: sharedEngine)
    let rA = chA.callAudioUnit(["cmd": "unload", "id": "u1"])
    let rB = chB.callAudioUnit(["cmd": "unload", "id": "u2"])
    precondition(rA["status"] as? String == "ok" && rB["status"] as? String == "ok")
    let loaded = await sharedEngine.hasLoadedModel
    precondition(!loaded, "Expected no loaded model after unload")

    // 4. Multiple Words instances share one immutable SwipeWordDecoder (no per-VC duplication).
    let englishDir = URL(fileURLWithPath: "Keyboard/English")
    let words1 = try Words(directory: englishDir)
    let words2 = try Words(directory: englishDir)
    precondition(
      words1.decoderIdentity == words2.decoderIdentity,
      "Expected Words instances to share one SwipeWordDecoder")

    print("SpeechLink disconnect/unload, shared Recognizer, and shared SwipeWordDecoder passed")
  }
}
