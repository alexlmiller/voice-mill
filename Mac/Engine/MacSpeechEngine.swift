import Foundation

/// Direct in-process macOS speech recognition engine supporting:
/// - **Fluid Speech Pro (default, Parakeet-compatible Core ML):** Incremental background decoding of
///   sealed quiet-window chunks during recording so Stop-to-paste latency stays sub-second even after
///   10+ minute sessions. Automatically falls back to bundled `parakeet` if `fluid-speech-pro` is absent.
/// - **Nemotron 0.6B Streaming:** True 560 ms cache-aware streaming up to 20 minutes.
/// - **Apple SpeechAnalyzer (`LocalSpeech`):** Automatic offline fallback or selectable primary.
actor MacSpeechEngine {
  struct SegmentTranscript: Sendable {
    var text: String
    var trailingPauseMS: Int
    var inferenceMS: Int
  }

  struct FinalTranscript: Sendable {
    var text: String
    var segments: [SegmentTranscript]
    /// Text decoded exclusively from the final unstreamed tail chunk (never passed to `onLiveSegment`).
    var unstreamedTailText: String
    var engineName: String
    var totalInferenceMS: Int
    /// Whether `onLiveSegment` emitted a monotonic prefix of `text` that `IncrementalFormatter` can finalize.
    var preservesIncrementalOutput: Bool = true
  }

  enum EngineError: Error, LocalizedError {
    case modelDirectoryMissing(String)
    case noSpeechDetected
    case recognitionFailed(String)

    var errorDescription: String? {
      switch self {
      case .modelDirectoryMissing(let name):
        "Missing \(name) model. Download it in Settings."
      case .noSpeechDetected:
        "No speech detected."
      case .recognitionFailed(let reason):
        "Speech recognition failed: \(reason)"
      }
    }
  }

  private var parakeet: Parakeet?
  private var parakeetWarmTask: Task<Parakeet, Error>?
  private var parakeetCPUOnly = false
  private var parakeetModelName = "Fluid Speech Pro"
  private var nemotron: NemotronSession?
  private var lastActivity = Date()
  private var idleUnloadTask: Task<Void, Never>?

  // Active streaming / incremental session state
  private var activeEngine: PreviewMode = .parakeet
  private var activeSessionID = ""
  private var committedSegments = [SegmentTranscript]()
  private var pendingChunkTasks = [Task<SegmentTranscript?, Never>]()
  private var fallbackAudioSamples = [Float]()
  private var parakeetLastError: Error?
  private var nemotronSamplesSent = 0
  private var nemotronPendingSamples = [Float]()
  private var nemotronFallbackSamples = [Float]()
  private var nemotronAccumulatedText = ""
  private var nemotronInferenceMS = 0
  private var nemotronLastError: Error?
  private var nemotronRevisedEarlier = false
  private var appleAccumulatedSamples = [Float]()
  private var onLiveSegment: (@Sendable (String, Int) async -> Void)?

  static func modelDirectory(named name: String) -> URL? {
    // 1. On-demand verified model in shared ModelStore (Application Support / App Group)
    if let id = SpeechModelID(rawValue: name),
      let installed = ModelStore.installedDirectory(for: id)
    {
      return installed
    }
    // 2. Bundled inside VoiceMillMac.app/Contents/Resources/<name> (if MILL_BUNDLE_MODELS=1)
    if let bundled = Bundle.main.url(forResource: name, withExtension: nil),
      FileManager.default.fileExists(atPath: bundled.path)
    {
      return bundled
    }
    // 3. Explicit environment override (Debug / CI fast iteration)
    if let env = ProcessInfo.processInfo.environment["VOICEMILL_MODELS_DIR"], !env.isEmpty {
      let url = URL(fileURLWithPath: env).appendingPathComponent(name)
      if FileManager.default.fileExists(atPath: url.path) { return url }
    }
    // 4. Legacy Application Support location if user placed models manually
    if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      let url = support.appendingPathComponent("VoiceMill/Models/\(name)")
      if FileManager.default.fileExists(atPath: url.path) { return url }
    }
    return nil
  }

  /// Resolves the preferred primary FastConformer-TDT model bundle:
  /// `fluid-speech-pro` → `fluid-speech-mini` → legacy `parakeet` (matching `ModelStore.preferredOfflineModel()`).
  static func primaryModelDirectory() -> (url: URL, name: String)? {
    if let fluid = modelDirectory(named: "fluid-speech-pro") {
      return (fluid, "Fluid Speech Pro")
    }
    if let mini = modelDirectory(named: "fluid-speech-mini") {
      return (mini, "Fluid Speech Mini")
    }
    if let parakeet = modelDirectory(named: "parakeet") {
      return (parakeet, "Parakeet")
    }
    return nil
  }

  var isParakeetLoaded: Bool { parakeet != nil }
  var isParakeetWarming: Bool { parakeet == nil && parakeetWarmTask != nil }
  var isNemotronLoaded: Bool { nemotron != nil }

  func warm(engine: PreviewMode, idleUnloadMinutes: Int) async {
    touchActivity(idleUnloadMinutes: idleUnloadMinutes)
    switch engine {
    case .parakeet:
      _ = try? await ensureParakeetLoaded(primeInference: true)
    case .nemotron:
      _ = try? loadNemotron()
    case .apple:
      break
    }
  }

  func unloadModels() {
    parakeetWarmTask?.cancel()
    parakeetWarmTask = nil
    parakeet?.unload()
    parakeet = nil
    nemotron = nil
  }

  func beginSession(
    engine: PreviewMode,
    idleUnloadMinutes: Int,
    onLiveSegment: (@Sendable (String, Int) async -> Void)? = nil
  ) {
    cancelSession()
    touchActivity(idleUnloadMinutes: idleUnloadMinutes)
    activeEngine = engine
    activeSessionID = UUID().uuidString
    committedSegments = []
    pendingChunkTasks = []
    fallbackAudioSamples = []
    parakeetLastError = nil
    nemotronSamplesSent = 0
    nemotronPendingSamples = []
    nemotronFallbackSamples = []
    nemotronAccumulatedText = ""
    nemotronInferenceMS = 0
    nemotronLastError = nil
    nemotronRevisedEarlier = false
    appleAccumulatedSamples = []
    self.onLiveSegment = onLiveSegment
  }

  func cancelSession() {
    for task in pendingChunkTasks { task.cancel() }
    pendingChunkTasks.removeAll()
    committedSegments.removeAll()
    fallbackAudioSamples.removeAll()
    parakeetLastError = nil
    if !activeSessionID.isEmpty {
      nemotron?.discard(activeSessionID)
    }
    activeSessionID = ""
    nemotronSamplesSent = 0
    nemotronPendingSamples.removeAll()
    nemotronFallbackSamples.removeAll()
    nemotronAccumulatedText = ""
    nemotronInferenceMS = 0
    nemotronLastError = nil
    nemotronRevisedEarlier = false
    appleAccumulatedSamples.removeAll()
    onLiveSegment = nil
  }

  /// Feed raw live 16 kHz samples for Nemotron streaming, Apple backup capture,
  /// or first-launch fast fallback if Parakeet is still finishing its one-time ANE compile.
  func appendLiveSamples(_ samples: [Float]) async {
    guard !activeSessionID.isEmpty, !samples.isEmpty else { return }
    switch activeEngine {
    case .parakeet:
      if parakeet == nil {
        fallbackAudioSamples.append(contentsOf: samples)
      }
    case .nemotron:
      nemotronFallbackSamples.append(contentsOf: samples)
      guard nemotronLastError == nil else { return }
      nemotronPendingSamples.append(contentsOf: samples)
      // Process in ~560ms chunks (8,960 samples) to match `chunk_560ms`.
      if nemotronPendingSamples.count >= 8960 {
        _ = await pumpNemotron(final: false)
      }
    case .apple:
      appleAccumulatedSamples.append(contentsOf: samples)
    }
  }

  /// Enqueue a sealed quiet-window chunk (8–14.5 s) for background Parakeet transcription
  /// while the user continues speaking.
  func enqueueParakeetChunk(_ chunk: IncrementalSegmenter.SealedChunk) {
    guard !activeSessionID.isEmpty, activeEngine == .parakeet else { return }
    let sessionID = activeSessionID
    let previous = pendingChunkTasks.last
    let callback = onLiveSegment

    let task = Task<SegmentTranscript?, Never> {
      _ = await previous?.value
      guard !Task.isCancelled else { return nil }
      let decoded = await self.decodeParakeetSlice(
        chunk.samples,
        trailingPauseMS: chunk.trailingPauseMS,
        expectedSessionID: sessionID
      )
      if let decoded, !decoded.text.isEmpty {
        await callback?(decoded.text, decoded.trailingPauseMS)
      }
      return decoded
    }
    pendingChunkTasks.append(task)
  }

  /// Finish the active session by decoding only the final tail chunk and returning the complete transcript.
  func finishSession(
    finalTailChunk: IncrementalSegmenter.SealedChunk?,
    hints: [String] = [],
    idleUnloadMinutes: Int
  ) async throws -> FinalTranscript {
    touchActivity(idleUnloadMinutes: idleUnloadMinutes)
    let sessionID = activeSessionID

    switch activeEngine {
    case .parakeet:
      // Fast-fallback during the one-time first-install ANE compilation (~20s):
      // if Parakeet is still warming up in the background and Apple offline speech is installed,
      // transcribe immediately with Apple SpeechAnalyzer instead of blocking for 20 seconds!
      if parakeet == nil, parakeetWarmTask != nil, await LocalSpeech.installed() {
        let rawAudio = !fallbackAudioSamples.isEmpty ? fallbackAudioSamples : (finalTailChunk?.samples ?? [])
        if !rawAudio.isEmpty {
          for task in pendingChunkTasks { task.cancel() }
          pendingChunkTasks.removeAll()
          let start = ProcessInfo.processInfo.systemUptime
          let pcm = floatArrayToData(rawAudio)
          if let (fallbackText, route) = try? await LocalSpeech.transcribe(pcm, hints: hints),
            !fallbackText.isEmpty
          {
            let ms = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
            let seg = SegmentTranscript(text: fallbackText, trailingPauseMS: 0, inferenceMS: ms)
            return FinalTranscript(
              text: fallbackText,
              segments: [seg],
              unstreamedTailText: fallbackText,
              engineName: "\(route) (\(parakeetModelName) warming)",
              totalInferenceMS: ms,
              preservesIncrementalOutput: false
            )
          }
        }
      }

      var segments = [SegmentTranscript]()
      for task in pendingChunkTasks {
        if let seg = await task.value, !seg.text.isEmpty {
          segments.append(seg)
        }
      }
      pendingChunkTasks.removeAll()

      var unstreamedTailText = ""
      if let tail = finalTailChunk, !tail.samples.isEmpty {
        if let decoded = await decodeParakeetSlice(
          tail.samples,
          trailingPauseMS: tail.trailingPauseMS,
          expectedSessionID: sessionID
        ), !decoded.text.isEmpty {
          segments.append(decoded)
          unstreamedTailText = decoded.text
        }
      }

      let combined = segments.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
      let totalMS = segments.reduce(0) { $0 + $1.inferenceMS }
      if !combined.isEmpty {
        return FinalTranscript(
          text: combined,
          segments: segments,
          unstreamedTailText: unstreamedTailText,
          engineName: parakeetCPUOnly ? "\(parakeetModelName) (CPU)" : parakeetModelName,
          totalInferenceMS: totalMS,
          preservesIncrementalOutput: true
        )
      }

      // Automatic Apple offline fallback if Parakeet returned empty on audible tail.
      if let tail = finalTailChunk, !tail.samples.isEmpty, await LocalSpeech.installed() {
        let pcm = floatArrayToData(tail.samples)
        if let (fallbackText, route) = try? await LocalSpeech.transcribe(pcm, hints: hints),
          !fallbackText.isEmpty
        {
          let seg = SegmentTranscript(text: fallbackText, trailingPauseMS: 0, inferenceMS: 0)
          return FinalTranscript(
            text: fallbackText,
            segments: [seg],
            unstreamedTailText: fallbackText,
            engineName: route,
            totalInferenceMS: 0,
            preservesIncrementalOutput: false
          )
        }
      }
      if let err = parakeetLastError {
        if let engineErr = err as? EngineError {
          throw engineErr
        }
        throw EngineError.recognitionFailed(err.localizedDescription)
      }
      throw EngineError.noSpeechDetected

    case .nemotron:
      let finalDelta = nemotronLastError == nil ? await pumpNemotron(final: true) : ""
      let fallbackAudio = nemotronFallbackSamples
      nemotronFallbackSamples.removeAll()
      let text = nemotronAccumulatedText.trimmingCharacters(in: .whitespacesAndNewlines)
      let ms = nemotronInferenceMS
      if nemotronLastError == nil, !text.isEmpty {
        let seg = SegmentTranscript(text: text, trailingPauseMS: 0, inferenceMS: ms)
        return FinalTranscript(
          text: text,
          segments: [seg],
          unstreamedTailText: finalDelta,
          engineName: "Nemotron",
          totalInferenceMS: ms,
          preservesIncrementalOutput: !nemotronRevisedEarlier
        )
      }

      if let nemotronError = nemotronLastError {
        // Nemotron failed (e.g. missing model or Core ML failure): fall back cleanly to Fluid Speech
        // if installed, then Apple SpeechAnalyzer, otherwise propagate the real error.
        let audioForFallback = !fallbackAudio.isEmpty ? fallbackAudio : (finalTailChunk?.samples ?? [])
        if !audioForFallback.isEmpty, Self.primaryModelDirectory() != nil {
          if let decoded = await decodeParakeetSlice(
            audioForFallback,
            trailingPauseMS: 0,
            expectedSessionID: sessionID
          ), !decoded.text.isEmpty {
            return FinalTranscript(
              text: decoded.text,
              segments: [decoded],
              unstreamedTailText: decoded.text,
              engineName: "\(parakeetModelName) (Nemotron fallback)",
              totalInferenceMS: decoded.inferenceMS,
              preservesIncrementalOutput: false
            )
          }
        }
        if !audioForFallback.isEmpty, await LocalSpeech.installed() {
          let start = ProcessInfo.processInfo.systemUptime
          let pcm = floatArrayToData(audioForFallback)
          if let (fallbackText, route) = try? await LocalSpeech.transcribe(pcm, hints: hints),
            !fallbackText.isEmpty
          {
            let fallbackMS = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
            let seg = SegmentTranscript(text: fallbackText, trailingPauseMS: 0, inferenceMS: fallbackMS)
            return FinalTranscript(
              text: fallbackText,
              segments: [seg],
              unstreamedTailText: fallbackText,
              engineName: "\(route) (Nemotron fallback)",
              totalInferenceMS: fallbackMS,
              preservesIncrementalOutput: false
            )
          }
        }
        if let engineErr = nemotronError as? EngineError {
          throw engineErr
        }
        throw EngineError.recognitionFailed(nemotronError.localizedDescription)
      }
      throw EngineError.noSpeechDetected

    case .apple:
      guard !appleAccumulatedSamples.isEmpty else { throw EngineError.noSpeechDetected }
      let start = ProcessInfo.processInfo.systemUptime
      let pcm = floatArrayToData(appleAccumulatedSamples)
      let (text, route) = try await LocalSpeech.transcribe(pcm, hints: hints)
      let ms = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
      guard !text.isEmpty else { throw EngineError.noSpeechDetected }
      let seg = SegmentTranscript(text: text, trailingPauseMS: 0, inferenceMS: ms)
      return FinalTranscript(
        text: text,
        segments: [seg],
        unstreamedTailText: text,
        engineName: route,
        totalInferenceMS: ms,
        preservesIncrementalOutput: false
      )
    }
  }

  // MARK: - Private Decoders

  /// Loads Parakeet off-actor in `Task.detached` so heavy first-launch Core ML ANE compilation
  /// never blocks actor entry for `beginSession` or `finishSession`. Runs an optional 0.25s silent
  /// prime pass so the ANE graph is hot before the very first dictation.
  private func ensureParakeetLoaded(primeInference: Bool) async throws -> Parakeet {
    nemotron = nil
    if let parakeet { return parakeet }
    if let existing = parakeetWarmTask {
      return try await existing.value
    }
    guard let resolved = Self.primaryModelDirectory() else {
      throw EngineError.modelDirectoryMissing("fluid-speech-pro")
    }
    parakeetModelName = resolved.name
    let url = resolved.url
    let cpu = parakeetCPUOnly
    let task = Task.detached(priority: .userInitiated) { () throws -> Parakeet in
      let loaded = try Parakeet(
        fromModelURL: url,
        backendFactory: { try ParakeetCoreMLBackend(modelDirectoryURL: $0, cpuOnly: cpu) }
      )
      if primeInference {
        // Tiny 0.25s zero-frame pass warms Core ML execution pipelines before dictation #1.
        _ = try? await loaded.transcribe(audioFrames: [Float](repeating: 0, count: 4000))
      }
      return loaded
    }
    parakeetWarmTask = task
    do {
      let loaded = try await task.value
      parakeet = loaded
      parakeetWarmTask = nil
      return loaded
    } catch {
      parakeetWarmTask = nil
      throw error
    }
  }

  private func loadNemotron() throws -> NemotronSession {
    parakeetWarmTask?.cancel()
    parakeetWarmTask = nil
    parakeet?.unload()
    parakeet = nil
    if let nemotron { return nemotron }
    guard let url = Self.modelDirectory(named: "nemotron") else {
      throw EngineError.modelDirectoryMissing("nemotron")
    }
    let loaded = try NemotronSession(directory: url, maxSeconds: 1200)
    nemotron = loaded
    return loaded
  }

  private func decodeParakeetSlice(
    _ samples: [Float],
    trailingPauseMS: Int,
    expectedSessionID: String
  ) async -> SegmentTranscript? {
    guard activeSessionID == expectedSessionID else { return nil }
    guard samples.allSatisfy(\.isFinite), samples.contains(where: { abs($0) > 0.002 }) else {
      return nil
    }
    let start = ProcessInfo.processInfo.systemUptime
    do {
      let text = try await runParakeet(samples)
      let ms = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
      return SegmentTranscript(text: text, trailingPauseMS: trailingPauseMS, inferenceMS: ms)
    } catch {
      guard activeSessionID == expectedSessionID, !Task.isCancelled else { return nil }
      if error is EngineError || !ParakeetError.allowsCPUFallback(error) {
        parakeetLastError = error
        return nil
      }
      guard !parakeetCPUOnly else {
        parakeetLastError = error
        return nil
      }
      // Retry on CPU-only backend if ANE fails (matches Speech/Channel.swift recovery).
      parakeetWarmTask?.cancel()
      parakeetWarmTask = nil
      parakeet?.unload()
      parakeet = nil
      parakeetCPUOnly = true
      do {
        let text = try await runParakeet(samples)
        let ms = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
        return SegmentTranscript(text: text, trailingPauseMS: trailingPauseMS, inferenceMS: ms)
      } catch {
        parakeetLastError = error
        return nil
      }
    }
  }

  private func runParakeet(_ samples: [Float]) async throws -> String {
    let model = try await ensureParakeetLoaded(primeInference: false)
    var parts = [String]()
    for range in QuietWindows.ranges(samples) {
      try Task.checkCancellation()
      var segment = Array(samples[range])
      segment.append(contentsOf: repeatElement(0, count: 3200)) // Proven 200 ms tail pad
      let words = try await model.transcribe(audioFrames: segment)
        .map(\.text)
        .joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if !words.isEmpty { parts.append(words) }
    }
    return parts.joined(separator: " ")
  }

  private func pumpNemotron(final: Bool) async -> String {
    guard !activeSessionID.isEmpty else { return "" }
    let chunk = nemotronPendingSamples
    guard final || !chunk.isEmpty else { return "" }
    nemotronPendingSamples.removeAll(keepingCapacity: true)
    let offset = nemotronSamplesSent * 4
    nemotronSamplesSent += chunk.count
    let data = floatArrayToData(chunk)
    let start = ProcessInfo.processInfo.systemUptime
    do {
      let session = try loadNemotron()
      let fullText = try session.process(data, id: activeSessionID, offset: offset, final: final)
      let ms = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
      nemotronInferenceMS += ms
      guard !fullText.isEmpty, fullText != nemotronAccumulatedText else { return "" }
      let delta: String
      if nemotronAccumulatedText.isEmpty {
        delta = fullText.trimmingCharacters(in: .whitespaces)
      } else if fullText.hasPrefix(nemotronAccumulatedText) {
        delta = String(fullText.dropFirst(nemotronAccumulatedText.count)).trimmingCharacters(in: .whitespaces)
      } else {
        // Nemotron revised earlier text; mark non-monotonic so finalize formats fullText cleanly.
        nemotronRevisedEarlier = true
        delta = ""
      }
      nemotronAccumulatedText = fullText
      if final {
        return delta
      }
      if !delta.isEmpty {
        await onLiveSegment?(delta, 0)
      }
      return ""
    } catch {
      nemotronLastError = error
      return ""
    }
  }

  private func floatArrayToData(_ samples: [Float]) -> Data {
    samples.withUnsafeBufferPointer { Data(buffer: $0) }
  }

  private func touchActivity(idleUnloadMinutes: Int) {
    lastActivity = Date()
    idleUnloadTask?.cancel()
    idleUnloadTask = nil
    guard idleUnloadMinutes > 0 else { return }
    let minutes = idleUnloadMinutes
    idleUnloadTask = Task {
      try? await Task.sleep(for: .seconds(minutes * 60))
      guard !Task.isCancelled else { return }
      if self.activeSessionID.isEmpty && Date().timeIntervalSince(self.lastActivity) >= Double(minutes * 60 - 1) {
        self.unloadModels()
      }
    }
  }
}
