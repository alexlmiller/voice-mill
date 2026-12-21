import AVFoundation
import Speech

#if compiler(>=6.2)
@available(iOS 26, *)

enum ModernLocalSpeech {
  enum Failure: Error { case notInstalled, conversion, unavailable }
  static func module() -> SpeechTranscriber {
    SpeechTranscriber(locale: Locale(identifier: "en-US"), preset: .transcription)
  }
  static func installed() async -> Bool {
    guard SpeechTranscriber.isAvailable else { return false }
    if await AssetInventory.status(forModules: [module()]) == .installed { return true }
    return await SpeechTranscriber.installedLocales.contains {
      $0.identifier.replacingOccurrences(of: "_", with: "-") == "en-US"
    }
  }
  static func install() async throws {
    guard SpeechTranscriber.isAvailable else { throw Failure.unavailable }
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [module()]) {
      try await request.downloadAndInstall()
    }
  }
  static func transcribe(_ pcm: Data, hints: [String] = []) async throws -> (String, String) {
    var failure: Error = Failure.notInstalled
    if await installed() {
      let speech = module()
      do {
        let text = try await analyze(pcm, hints: hints, speech: speech) {
          try await transcript(speech)
        }
        if !text.isEmpty { return (text, "Apple") }
        failure = Failure.unavailable
      } catch { failure = error }
    }
    try Task.checkCancellation()
    // System dictation and SpeechTranscriber have separate local assets.
    // Never request an asset download or network recognition in the keyboard.
    if await DictationTranscriber.installedLocales.contains(where: {
      $0.identifier.replacingOccurrences(of: "_", with: "-") == "en-US"
    }) {
      let dictation = DictationTranscriber(
        locale: Locale(identifier: "en-US"), preset: .longDictation)
      let text = try await analyze(pcm, hints: hints, speech: dictation) {
        var text = ""
        for try await result in dictation.results where result.isFinal {
          text += String(result.text.characters)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      return (text, "Apple Dictation")
    }
    throw failure
  }

  private static func analyze(
    _ pcm: Data, hints: [String], speech: any SpeechModule,
    readResults: @escaping @Sendable () async throws -> String
  ) async throws -> String {
    guard
      let target = await SpeechAnalyzer.bestAvailableAudioFormat(
        compatibleWith: [speech], considering: VoiceBuffer.format),
      let input = AVAudioPCMBuffer(
        pcmFormat: VoiceBuffer.format, frameCapacity: UInt32(pcm.count / 4)),
      let output = AVAudioPCMBuffer(
        pcmFormat: target,
        frameCapacity: UInt32(Double(pcm.count / 4) * target.sampleRate / 16000) + 1024),
      let converter = AVAudioConverter(from: VoiceBuffer.format, to: target)
    else { throw Failure.conversion }
    input.frameLength = input.frameCapacity
    pcm.copyBytes(
      to: UnsafeMutableRawBufferPointer(start: input.floatChannelData![0], count: pcm.count))
    nonisolated(unsafe) var sent = false
    var error: NSError?
    let status = converter.convert(to: output, error: &error) { _, flag in
      if sent {
        flag.pointee = .endOfStream
        return nil
      }
      sent = true
      flag.pointee = .haveData
      return input
    }
    guard status != .error, output.frameLength > 0 else { throw Failure.conversion }
    try Task.checkCancellation()
    let analyzer = SpeechAnalyzer(modules: [speech])
    if !hints.isEmpty {
      let context = AnalysisContext()
      context.contextualStrings[.general] = hints
      try? await analyzer.setContext(context)
      try Task.checkCancellation()
    }
    let stream = AsyncStream<AnalyzerInput>.makeStream()
    stream.continuation.yield(AnalyzerInput(buffer: output))
    stream.continuation.finish()
    return try await withTaskCancellationHandler {
      async let read = readResults()
      do {
        if let end = try await analyzer.analyzeSequence(stream.stream) {
          try await analyzer.finalizeAndFinish(through: end)
        } else {
          await analyzer.cancelAndFinishNow()
        }
        return try await read
      } catch {
        await analyzer.cancelAndFinishNow()
        throw error
      }
    } onCancel: {
      Task { await analyzer.cancelAndFinishNow() }
    }
  }
  private static func transcript(_ speech: SpeechTranscriber) async throws -> String {
    var text = ""
    for try await result in speech.results where result.isFinal {
      text += String(result.text.characters)
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

#endif

enum LocalSpeech {
  enum Failure: Error { case notInstalled }
  static var supported: Bool {
    #if compiler(>=6.2)
    if #available(iOS 26, *) { return true }
    #endif
    return false
  }
  static func installed() async -> Bool {
    #if compiler(>=6.2)
    if #available(iOS 26, *) { return await ModernLocalSpeech.installed() }
    #endif
    return false
  }
  static func install() async throws {
    #if compiler(>=6.2)
    if #available(iOS 26, *) { return try await ModernLocalSpeech.install() }
    #endif
    throw Failure.notInstalled
  }
  static func transcribe(_ pcm: Data, hints: [String]) async throws -> (String, String) {
    #if compiler(>=6.2)
    if #available(iOS 26, *) {
      do { return try await ModernLocalSpeech.transcribe(pcm, hints: hints) }
      catch ModernLocalSpeech.Failure.notInstalled { throw Failure.notInstalled }
    }
    #endif
    throw Failure.notInstalled
  }
}
