import AVFoundation

struct SpeechResult: Sendable {
  let text: String?
  // Fixed codes only. No device errors or transcript content go into diagnostics.
  let route: String
  var inferenceMS: Int?
  var overlapped = false
}

@MainActor
final class SpeechClient {
  typealias Completion = @MainActor (SpeechResult) -> Void
  private let link: SpeechLink
  init(link: SpeechLink? = nil) { self.link = link ?? SpeechLink() }
  private var buffer: VoiceBuffer?
  private var completion: Completion?
  private var generation = UUID()
  private var backup: Task<Void, Never>?
  private var preferApple = false
  private var pending: Data?
  private var hints = [String]()
  private var earlyID: UUID?
  private var earlySignal = 0
  private var passes = 0
  private var candidate: SpeechResult?
  private var deadline: Task<Void, Never>?
  private var primaryStarted = false
  private var primaryFailure: String?
  private var backupFailure: String?
  var rollingPreview: Bool { preview?.rolling == true }
  var canRetry: Bool { pending != nil }
  var hasAudio: Bool { buffer?.hasAudio == true }
  var silentStartExpired: Bool { buffer?.silentStartExpired == true }

  func prepare(nemotron: Bool = false) { link.warm(nemotron: nemotron) }
  func begin(preferApple: Bool = false, hints: [String] = [], _ callback: @escaping Completion) {
    cancel()
    buffer = VoiceBuffer()
    self.preferApple = preferApple
    self.hints = hints
    completion = callback
  }

  // Comparison uses the production Nemotron stream but never substitutes a
  // different engine. Send the same buffer, including its flushed converter
  // tail, to the independent Parakeet channel exactly once at Stop.
  private var compareAudio: (@MainActor (Data) -> Void)?
  func beginComparison(
    parakeet: @escaping @MainActor (Data) -> Void, nemotron: @escaping Completion
  ) {
    begin(nemotron)
    compareAudio = parakeet
    preview(.nemotron) { _, _ in }
  }
  // One request in flight. New audio accumulates in VoiceBuffer while Core ML is busy.
  private var streamID: String?
  private var streamOffset = 0
  private var streaming = false
  private var draft: LivePreview.Deliver?
  private var lastDraft = ""
  private var streamMS = 0

  private func pumpStream() {
    guard let id = streamID, !streaming, let pcm = pending ?? buffer?.previewBytes else { return }
    let final = pending != nil
    guard final || pcm.count - streamOffset >= 10240 else { return }
    let start = streamOffset
    streamOffset = pcm.count
    streaming = true
    link.decode(pcm.subdata(in: start..<pcm.count), stream: id, offset: start, final: final) {
      [weak self] result in
      guard let self, self.streamID == id else { return }
      self.streaming = false
      guard let text = result.text, !final || !text.isEmpty,
        self.compareAudio == nil || result.route == "Nemotron" else {
        self.recoverStream()
        return
      }
      self.streamMS += result.inferenceMS ?? 0
      if final {
        self.finish(text, result.route, ms: self.streamMS, early: true)
      } else {
        if self.pending == nil, !text.isEmpty, text != self.lastDraft {
          self.lastDraft = text
          self.draft?(text, result.route)
        }
        self.pumpStream()
      }
    }
  }

  private func recoverStream() {
    let callback = draft
    deadline?.cancel()
    link.abandon()
    endStream()
    callback?("", "Nemotron unavailable")
    if compareAudio != nil {
      // A failed partial must not end capture for the other engine.
      if pending != nil { finish(nil, "Nemotron unavailable") }
      return
    }
    if let audio = pending { finishRecording(audio) }
  }

  private func endStream() {
    streamMS = 0
    if let streamID { link.discard(streamID) }
    streamID = nil
    streaming = false
    streamOffset = 0
    lastDraft = ""
    draft = nil
  }
  private var preview: LivePreview?
  func preview(_ mode: LivePreview.Mode, deliver: @escaping LivePreview.Deliver) {
    guard buffer != nil, earlyID == nil else { return }
    preview?.cancel()
    if mode == .nemotron {
      preferApple = false
      streamID = UUID().uuidString
      draft = deliver
      return
    }
    preview = LivePreview(mode: mode, link: link, hints: hints, deliver: deliver)
  }
  private func stopPreview() {
    preview?.cancel()
    preview = nil
  }
  func append(_ data: Data, _ hz: Double) {
    guard let buffer else { return }
    buffer.append(data, rate: hz)
    guard buffer.hasAudio else { return }
    if streamID != nil { pumpStream(); return }
    if compareAudio != nil { return }
    if let preview {
      if let audio = buffer.previewBytes { preview.append(audio, signal: buffer.lastSignal) }
      return
    }
    invalidateIfResumed(buffer)
    #if DEBUG && targetEnvironment(simulator) && VOICE_MILL_UNAVAILABLE
      return
    #else
      // A pause can hide some decoding time. Keep recording while the audio
      // unit works. No result leaves this object until finish() verifies the tail.
      guard !preferApple, earlyID == nil, passes < 2, let audio = buffer.earlySample else { return }
      passes += 1
      let token = UUID()
      earlyID = token
      earlySignal = buffer.lastSignal
      link.decode(audio) { [weak self] result in
        guard let self, self.earlyID == token else { return }
        self.candidate = result
        if let pcm = self.pending { self.useCandidate(pcm) }
      }
    #endif
  }
  private func invalidateIfResumed(_ buffer: VoiceBuffer) {
    if earlyID != nil && earlySignal != buffer.lastSignal {
      earlyID = nil
      candidate = nil
      link.abandon()
    }
  }
  private func useCandidate(_ pcm: Data) {
    guard let result = candidate else { return }
    earlyID = nil
    candidate = nil
    if let text = result.text, !text.isEmpty {
      finish(text, result.route, ms: result.inferenceMS, early: true)
    } else if result.text == nil {
      primaryStarted = true
      primaryFailure = result.route
      if let backupFailure {
        finish(nil, result.route + " · " + backupFailure)
      } else if backup == nil {
        apple(pcm, id: generation)
      }
    } else {
      transcribe(pcm)
    }
  }
  func cancel() {
    compareAudio = nil
    endStream()
    stopPreview()
    generation = UUID()
    earlyID = nil
    candidate = nil
    passes = 0
    deadline?.cancel()
    deadline = nil
    primaryStarted = false
    primaryFailure = nil
    backupFailure = nil
    pending = nil
    buffer = nil
    completion = nil
    backup?.cancel()
    backup = nil
    link.abandon()
  }
  func releaseResources(unload: Bool = true) {
    cancel()
    link.disconnect(unload: unload)
  }
  func finish(measure: ((VoiceBuffer.Margins) -> Void)? = nil) {
    guard let recording = buffer else { return }
    stopPreview()
    buffer = nil
    guard let pcm = recording.finish() else {
      finish(nil, "conversion")
      return
    }
    guard recording.hasAudio, pcm.count >= 16000 * 4 / 10 else {
      finish("", "no audio")
      return
    }
    if let measure { measure(VoiceBuffer.Margins(pcm)) }
    pending = pcm
    if let compareAudio {
      compareAudio(pcm)
      if streamID == nil { finish(nil, "Nemotron unavailable") }
      else { pumpStream() }
      return
    }
    if let streamID {
      // Bound a stuck last chunk as well as a stalled final flush.
      deadline = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(1250))
        guard !Task.isCancelled, let self, self.streamID == streamID else { return }
        self.recoverStream()
      }
      pumpStream()
      return
    }
    invalidateIfResumed(recording)
    finishRecording(pcm)
  }

  private func finishRecording(_ pcm: Data, retry: Bool = false) {
    #if DEBUG && targetEnvironment(simulator) && VOICE_MILL_UNAVAILABLE
      if !retry {
        finish(nil, "discovery · no backup")
        return
      }
    #endif
    // If a short clip is stuck loading Core ML, give an installed system
    // model a chance without canceling or starting a second Parakeet load.
    if !preferApple, pcm.count < 14 * 64000 {
      let id = generation
      deadline = Task { [weak self] in
        try? await Task.sleep(for: .seconds(1.25))
        guard !Task.isCancelled, let self, self.generation == id, self.backup == nil else { return }
        self.apple(pcm, id: id)
      }
    }
    if earlyID != nil { useCandidate(pcm) } else { transcribe(pcm) }
  }

  func suspendForRetry() {
    let audio = pending
    cancel()
    pending = audio
  }

  func retry(_ callback: @escaping Completion) {
    guard let pcm = pending else { return }
    cancel()
    pending = pcm
    completion = callback
    preferApple = false
    finishRecording(pcm, retry: true)
  }

  private func transcribe(_ pcm: Data) {
    let id = generation
    if preferApple {
      apple(pcm, id: id)
      // Don't let a slow or unavailable Apple extension stall an entire clip.
      deadline = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled, self?.generation == id else { return }
        self?.parakeet(pcm, id: id)
      }
    } else {
      parakeet(pcm, id: id)
    }
  }

  private func parakeet(_ audio: Data, id: UUID) {
    guard !primaryStarted else { return }
    primaryStarted = true
    link.decode(audio) { [weak self] result in
      guard let self, self.generation == id else { return }
      let route = self.backupFailure.map { result.route + " · " + $0 } ?? result.route
      if let text = result.text, !text.isEmpty {
        self.finish(text, route, ms: result.inferenceMS)
      } else {
        self.primaryFailure = result.text == nil ? result.route : "no words"
        if let reason = self.backupFailure {
          self.finish(nil, (self.primaryFailure ?? result.route) + " · " + reason)
        } else if self.backup == nil {
          self.apple(audio, id: id)
        }
      }
    }
  }
  private func apple(_ audio: Data, id: UUID) {
    backup = Task { [weak self, hints] in
      let reason: String
      do {
        let (text, name) = try await LocalSpeech.transcribe(audio, hints: hints)
        guard !Task.isCancelled, let self, self.generation == id else { return }
        if !text.isEmpty {
          self.finish(text, self.primaryFailure.map { name + " · " + $0 } ?? name)
          return
        }
        reason = "no words"
      } catch LocalSpeech.Failure.notInstalled { reason = "Apple unavailable" } catch {
        reason = "Apple failed"
      }
      guard !Task.isCancelled, let self, self.generation == id else { return }
      self.backupFailure = reason
      if let previous = self.primaryFailure {
        self.finish(nil, previous + " · " + reason)
      } else if self.preferApple {
        self.parakeet(audio, id: id)
      }
    }
  }
  private func finish(_ text: String?, _ route: String, ms: Int? = nil, early: Bool = false) {
    let callback = completion
    let retained = text == nil && compareAudio == nil ? pending : nil
    cancel()
    pending = retained
    callback?(SpeechResult(text: text, route: route, inferenceMS: ms, overlapped: early))
  }
}
