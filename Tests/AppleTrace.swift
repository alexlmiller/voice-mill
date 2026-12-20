// Use only a synthetic, mono 16 kHz clip. Save unstable revisions for
// simulator-only replay when Apple's local speech assets are unavailable.
import AVFoundation
import Speech

@main enum CheckAppleLive {
  @MainActor static func main() async throws {
    let urls = URL(fileURLWithPath: ".build/audio-test.wav")
    let file = try AVAudioFile(forReading: urls)
    let audio = AVAudioPCMBuffer(
      pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length))!
    try file.read(into: audio)
    let pcm = Data(bytes: audio.floatChannelData![0], count: Int(audio.frameLength) * 4)
    precondition(
      file.processingFormat.sampleRate == 16000 && file.processingFormat.channelCount == 1)
    var trace = [String]()
    let start = ProcessInfo.processInfo.systemUptime
    let preview = ApplePreview(hints: ["Julia"]) { text, engine in
      let ms = Int(1000 * (ProcessInfo.processInfo.systemUptime - start))
      print(ms, engine, text)
      if !text.isEmpty { trace.append("\(ms)\t" + text.replacingOccurrences(of: "\n", with: " ")) }
    }
    for i in stride(from: 0, to: pcm.count, by: 2560) {
      let wait = start + Double(i + 2560) / 64000 - ProcessInfo.processInfo.systemUptime
      if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
      preview.push(pcm.subdata(in: i..<min(pcm.count, i + 2560)))
    }

    preview.cancel()
    guard !trace.isEmpty else { throw LocalSpeech.Failure.unavailable }
    try trace.joined(separator: "\n").write(
      to: URL(fileURLWithPath: ".build/apple-trace.txt"), atomically: true, encoding: .utf8)
  }
}
