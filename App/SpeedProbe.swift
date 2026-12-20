#if DEBUG && targetEnvironment(simulator)
  import AVFoundation
  import Foundation

  // Exercise the same audio unit in real time with a generated, known phrase.
  // This target runs only when the simulator app is launched with --timed-probe.
  @MainActor enum SpeedProbe {
    static func run(_ client: SpeechClient) async throws {
      let folder = URL.documentsDirectory
      let file = try AVAudioFile(forReading: folder.appendingPathComponent("six.wav"))
      let rate = file.processingFormat.sampleRate
      let pcm = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length))!
      try file.read(into: pcm)
      var audio = Data(bytes: pcm.floatChannelData![0], count: Int(pcm.frameLength) * 4)
      audio.append(Data(count: Int(0.24 * rate) * 4))
      var output = ""
      client.prepare()
      for pass in 0..<4 {
        let start = ProcessInfo.processInfo.systemUptime
        var stop = start
        let result: SpeechResult = await withCheckedContinuation { continuation in
          client.begin { result in continuation.resume(returning: result) }
          Task { @MainActor in
            let size = Int(rate * 0.04) * 4
            for i in stride(from: 0, to: audio.count, by: size) {
              let end = min(audio.count, i + size)
              let delay = start + Double(end / 4) / rate - ProcessInfo.processInfo.systemUptime
              if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
              client.append(audio.subdata(in: i..<end), rate)
            }
            stop = ProcessInfo.processInfo.systemUptime
            client.finish()
          }
        }
        let elapsed = Int(1000 * (ProcessInfo.processInfo.systemUptime - stop))
        output +=
          "\(pass) \(elapsed) ms engine=\(result.inferenceMS ?? -1) early=\(result.overlapped) \(result.route) \(result.text ?? "-")\n"
        try output.write(
          to: folder.appendingPathComponent("timing.txt"), atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(250))
      }
    }
  }
#endif
