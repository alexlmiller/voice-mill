import Foundation

// Feed the real keyboard bridge synthetic WebKit messages without opening a microphone.
@main struct CapturePressTests {
  @MainActor static func main() async throws {
    let capture = KeyboardMicrophoneCapture { _ in fatalError("Unexpected web view") }
    capture.handleMessage(["type": "ready"])
    var received = [Data]()
    var first = 0
    var failures = 0
    capture.onAudio = { data, rate in
      precondition(rate == 48000)
      received.append(data)
    }
    capture.onFirstAudio = { first += 1 }
    capture.onFailure = { failures += 1 }
    func send(_ id: String, _ index: Int) {
      let data = Data(repeating: UInt8(index), count: 4096)
      capture.handleMessage(["type": "audio", "id": id, "sampleRate": 48000.0,
                             "samples": data.base64EncodedString()])
    }
    capture.primePress()
    let old = capture.captureID!
    send(old, 0)
    capture.cancelPress()
    capture.primePress()
    let id = capture.captureID!
    send(old, 1)
    capture.handleMessage(["type": "started", "id": id, "frames": 1024])
    for index in 2...20 { send(id, index) }
    precondition(received.isEmpty && first == 2)
    capture.commitPress()
    send(id, 21)
    precondition(received == (2...21).map { Data(repeating: UInt8($0), count: 4096) })
    precondition(first == 2 && failures == 0)
    capture.cancel()
    capture.primePress()
    let overflow = capture.captureID!
    for index in 0...100 { send(overflow, index) }
    capture.commitPress()
    precondition(capture.captureID == nil && failures == 1 && received.count == 20)
    capture.primePress()
    try await Task.sleep(for: .milliseconds(1200))
    capture.commitPress()
    precondition(capture.captureID == nil && failures == 2 && received.count == 20)
    print("First packet, ordered replay, canceled press, stale audio, overflow and timeout passed")
  }
}
