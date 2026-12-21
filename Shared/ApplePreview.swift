import AVFoundation
import Speech

#if compiler(>=6.2)
@available(iOS 26, *)

// Only installed on-device assets. Feed incremental PCM with a continuous
// resampler and bound any backlog while assets are being prepared.
@MainActor final class ModernApplePreview {
  typealias Deliver = @MainActor @Sendable (String, String) -> Void
  private let input = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(128))
  private var task: Task<Void, Never>?
  init(hints: [String], deliver: @escaping Deliver) {
    let stream = input.stream
    task = Task.detached(priority: .userInitiated) {
      let locale = Locale(identifier: "en-US")
      var moduleName = "SpeechTranscriber"
      do {
        if await ModernLocalSpeech.installed() {
          let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
          try await Self.run(module, hints: hints, stream: stream) {
            var committed = ""
            for try await part in module.results {
              try Task.checkCancellation()
              let draft = committed + String(part.text.characters)
              if part.isFinal { committed = draft }
              await deliver(draft, "SpeechTranscriber")
            }
          }
        } else if await DictationTranscriber.installedLocales.contains(where: {
          $0.identifier.replacingOccurrences(of: "_", with: "-") == "en-US"
        }) {
          moduleName = "DictationTranscriber"
          let module = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
          try await Self.run(module, hints: hints, stream: stream) {
            var committed = ""
            for try await part in module.results {
              try Task.checkCancellation()
              let draft = committed + String(part.text.characters)
              if part.isFinal { committed = draft }
              await deliver(draft, "DictationTranscriber")
            }
          }
        } else if !Task.isCancelled {
          await deliver("", "Apple assets unavailable")
        }
      } catch {
        if !Task.isCancelled {
          let code = (error as NSError).code
          let domain = (error as NSError).domain
          await deliver("", "\(moduleName) failed \(domain) \(code)")
        }
      }
    }
  }
  deinit {
    input.continuation.finish()
    task?.cancel()
  }
  func push(_ bytes: Data) {
    if case .dropped = input.continuation.yield(bytes) { cancel() }
  }
  func cancel() {
    input.continuation.finish()
    task?.cancel()
    task = nil
  }
  nonisolated private static func run(
    _ module: any SpeechModule, hints: [String], stream: AsyncStream<Data>,
    read: @escaping @Sendable () async throws -> Void
  ) async throws {
    let best = await SpeechAnalyzer.bestAvailableAudioFormat(
      compatibleWith: [module], considering: VoiceBuffer.format)
    #if targetEnvironment(simulator)
      // The simulator can return no advertised formats for installed dictation.
      // Try standard mono 16 kHz PCM. The analyzer still validates the input.
      let format =
        best
        ?? AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)
    #else
      let format = best
    #endif
    guard let format, let converter = AVAudioConverter(from: VoiceBuffer.format, to: format)
    else { throw ModernLocalSpeech.Failure.conversion }
    let analyzer = SpeechAnalyzer(modules: [module])
    if !hints.isEmpty {
      let context = AnalysisContext()
      context.contextualStrings[.general] = hints
      try? await analyzer.setContext(context)
    }
    let buffers = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(128))
    try await withTaskCancellationHandler {
      async let reader: Void = read()
      do {
        try Task.checkCancellation()
        try await analyzer.start(inputSequence: buffers.stream)
        for await bytes in stream {
          try Task.checkCancellation()
          let frames = AVAudioFrameCount(bytes.count / 4)
          guard let pcm = AVAudioPCMBuffer(pcmFormat: VoiceBuffer.format, frameCapacity: frames),
            let out = AVAudioPCMBuffer(
              pcmFormat: format,
              frameCapacity: AVAudioFrameCount(ceil(Double(frames) * format.sampleRate / 16000))
                + 512)
          else { throw ModernLocalSpeech.Failure.conversion }
          pcm.frameLength = frames
          bytes.copyBytes(
            to: UnsafeMutableRawBufferPointer(start: pcm.floatChannelData![0], count: bytes.count)
          )
          nonisolated(unsafe) var remaining: AVAudioPCMBuffer? = pcm
          var error: NSError?
          let status = converter.convert(to: out, error: &error) { _, flag in
            guard let next = remaining else {
              flag.pointee = .noDataNow
              return nil
            }
            remaining = nil
            flag.pointee = .haveData
            return next
          }
          guard status != .error else { throw ModernLocalSpeech.Failure.conversion }
          if out.frameLength > 0,
            case .dropped = buffers.continuation.yield(AnalyzerInput(buffer: out))
          {
            throw ModernLocalSpeech.Failure.unavailable
          }
        }
        buffers.continuation.finish()
        await analyzer.cancelAndFinishNow()
        try await reader
      } catch {
        buffers.continuation.finish()
        await analyzer.cancelAndFinishNow()
        throw error
      }
    } onCancel: {
      buffers.continuation.finish()
      Task { await analyzer.cancelAndFinishNow() }
    }
  }
}

#endif

@MainActor final class ApplePreview {
  private var feed: ((Data) -> Void)?
  private var stop: (() -> Void)?
  init(hints: [String], deliver: @escaping @MainActor @Sendable (String, String) -> Void) {
    #if compiler(>=6.2)
    if #available(iOS 26, *) {
      let preview = ModernApplePreview(hints: hints, deliver: deliver)
      feed = { preview.push($0) }
      stop = { preview.cancel() }
    }
    #endif
  }
  func push(_ bytes: Data) { feed?(bytes) }
  func cancel() { stop?() }
}
