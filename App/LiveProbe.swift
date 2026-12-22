#if DEBUG && targetEnvironment(simulator)
  import AVFoundation
  import Speech

  // Use only the synthetic clip provided explicitly by the simulator test.
  @MainActor enum LiveProbe {
    static func run(_ client: SpeechClient) async throws {
      let compare = CommandLine.arguments.contains("--compare-engines")
      let folder = compare ? URL.documentsDirectory.appendingPathComponent("engine-comparison")
        : URL.documentsDirectory
      let file = try AVAudioFile(forReading: folder.appendingPathComponent("live.wav"))
      let rate = file.processingFormat.sampleRate
      let pcm = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length))!
      try file.read(into: pcm)
      let audio = Data(bytes: pcm.floatChannelData![0], count: Int(pcm.frameLength) * 4)
      let results = folder.appendingPathComponent("live.txt")
      var report = ""
      func log(_ entry: String) {
        report += entry + "\n"
        try? report.write(to: results, atomically: true, encoding: .utf8)
      }
      let nemotronOnly = CommandLine.arguments.contains("--nemotron")
      client.prepare(nemotron: nemotronOnly)
      #if compiler(>=6.2)
      if #available(iOS 26, *) {
      let model = SpeechTranscriber(
        locale: Locale(identifier: "en-US"), preset: .progressiveTranscription)
      let dictation = DictationTranscriber(
        locale: Locale(identifier: "en-US"), preset: .progressiveLongDictation)
      log(
        "Apple Speech available \(SpeechTranscriber.isAvailable) status \(await AssetInventory.status(forModules: [model]))"
      )
      log("Apple Dictation status \(await AssetInventory.status(forModules: [dictation]))")
      log("Dictation formats \(await dictation.availableCompatibleAudioFormats)")
      if CommandLine.arguments.contains("--prepare-live-assets") {
        do {
          if let asset = try await AssetInventory.assetInstallationRequest(supporting: [dictation])
          {
            log("Preparing simulator dictation model")
            try await asset.downloadAndInstall()
          }
          log(
            "Dictation asset after request \(await AssetInventory.status(forModules:[dictation]))")
        } catch {
          log("Simulator model unavailable \((error as NSError).domain) \((error as NSError).code)")
        }
        log("After request formats \(await dictation.availableCompatibleAudioFormats)")
      }
      }
      #endif
      let modes: [LivePreview.Mode?] = compare ? [nil, .parakeet, .nemotron, .nemotron]
        : nemotronOnly ? [.nemotron, .nemotron] : [nil, .parakeet, .apple, .apple, .parakeet, nil]
      for mode in modes {
        if compare { client.prepare(nemotron: mode == .nemotron) }
        let name = mode?.rawValue ?? "baseline"
        let start = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
        var stop = 0
        var drafts = 0
        log("begin \(name)")
        let result: SpeechResult = await withCheckedContinuation { completion in
          client.begin { result in completion.resume(returning: result) }
          if let mode {
            client.preview(mode) { text, engine in
              if !text.isEmpty { drafts += 1 }
              log("\(name) +\(elapsed()) \(engine) \(text)")
            }
          }
          Task { @MainActor in
            let size = Int(rate * 0.04) * 4
            for i in stride(from: 0, to: audio.count, by: size) {
              let end = min(audio.count, i + size)
              let wait = start + Double(end / 4) / rate - ProcessInfo.processInfo.systemUptime
              if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
              client.append(audio.subdata(in: i..<end), rate)
            }
            stop = elapsed()
            client.finish()
          }
        }
        log(
          "\(name) final +\(elapsed()-stop) ms drafts=\(drafts) \(result.route) \(result.text ?? "-")"
        )
        try await Task.sleep(for: .milliseconds(200))
      }
      log("done")
    }
  }
#endif
