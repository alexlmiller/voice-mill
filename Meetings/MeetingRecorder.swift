import AVFoundation

#if os(macOS)
  import ScreenCaptureKit
#endif

private struct RecordingFailure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

private let waveSettings: [String: Any] = [
  AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
  AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
  AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
]

// Use the same -60 dB floor and headroom on room and call meters.
private func meterLevel(_ decibels: Double) -> Double {
  max(0, min(1, (decibels + 60) / 60))
}

@MainActor final class MeetingRecorder: NSObject, AVAudioRecorderDelegate {
  var onFailure: ((String) -> Void)?
  private var room: AVAudioRecorder?
  private var active = false
  private var segmentStart: TimeInterval?
  private var recorded: TimeInterval = 0
  private(set) var isPaused = false

  var elapsed: TimeInterval {
    recorded + (segmentStart.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0)
  }

  func levels() -> (mic: Double, browser: Double) {
    guard active, !isPaused else { return (0, 0) }
    #if os(macOS)
      if let output { return output.levels() }
    #endif
    guard let room else { return (0, 0) }
    room.updateMeters()
    return (meterLevel(Double(room.averagePower(forChannel: 0))), 0)
  }

  func setPaused(_ paused: Bool) {
    guard active, isPaused != paused else { return }
    if let room {
      if paused {
        room.pause()
      } else if !room.record() {
        failed("Couldn’t resume microphone recording.")
        return
      }
    }
    #if os(macOS)
      if let output, let stream {
        output.setPaused(paused, clock: stream.synchronizationClock ?? CMClockGetHostTimeClock())
      }
    #endif
    recorded = elapsed
    segmentStart = paused ? nil : ProcessInfo.processInfo.systemUptime
    isPaused = paused
  }

  #if os(macOS)
    static let browsers: [(name: String, id: String)] = [
      ("Google Chrome", "com.google.Chrome"), ("Safari", "com.apple.Safari"),
      ("Firefox", "org.mozilla.firefox"), ("Microsoft Edge", "com.microsoft.edgemac"),
      ("Brave", "com.brave.Browser"), ("Arc", "company.thebrowser.Browser"),
    ]
    var browserBundleID: String?
    private var stream: SCStream?
    private var output: CallOutput?
  #else
    private var interruption: NSObjectProtocol?
  #endif

  func start(in directory: URL, call: Bool) async throws {
    guard !active else { throw RecordingFailure("Already recording.") }
    active = true
    recorded = 0
    isPaused = false
    do {
      #if os(macOS)
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
          throw RecordingFailure("Allow microphone access in System Settings to record a meeting.")
        }
        if call {
          try await startCall(in: directory)
          segmentStart = ProcessInfo.processInfo.systemUptime
          return
        }
      #else
        guard !call else { throw RecordingFailure("Call recording requires a Mac.") }
        guard await AVAudioApplication.requestRecordPermission() else {
          throw RecordingFailure("Allow microphone access in Settings to record a meeting.")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        interruption = NotificationCenter.default.addObserver(
          forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
          guard
            note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
              == AVAudioSession.InterruptionType.began.rawValue
          else { return }
          Task { @MainActor in self?.failed("Microphone recording was interrupted.") }
        }
      #endif
      let mic = try AVAudioRecorder(
        url: directory.appendingPathComponent("mic.wav"), settings: waveSettings)
      mic.delegate = self
      mic.isMeteringEnabled = true
      room = mic
      guard mic.record() else { throw RecordingFailure("Couldn’t start microphone recording.") }
      segmentStart = ProcessInfo.processInfo.systemUptime
    } catch {
      _ = try? await stop()
      throw error
    }
  }

  private func failed(_ message: String) {
    if active { onFailure?(message) }
  }

  nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
    Task { @MainActor in self.failed("Couldn’t write microphone audio.") }
  }

  nonisolated func audioRecorderDidFinishRecording(
    _ recorder: AVAudioRecorder, successfully flag: Bool
  ) {
    Task { @MainActor in self.failed("Microphone recording ended unexpectedly.") }
  }

  func stop() async throws -> [URL] {
    active = false
    recorded = elapsed
    segmentStart = nil
    #if os(macOS)
      if let stream, let output {
        self.stream = nil
        self.output = nil
        // A system interruption may have stopped the stream already.
        try? await stream.stopCapture()
        return try output.finish()
      }
    #else
      guard let interruption else { return [] }
      NotificationCenter.default.removeObserver(interruption)
      self.interruption = nil
      defer {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      }
    #endif
    guard let room else { return [] }
    room.delegate = nil
    room.stop()
    self.room = nil
    return [room.url]
  }

  #if os(macOS)
    private func startCall(in directory: URL) async throws {
      let content = try await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: false)
      let candidates = content.applications.filter { app in
        Self.browsers.contains { $0.id == app.bundleIdentifier }
          && (browserBundleID == nil || app.bundleIdentifier == browserBundleID)
      }
      guard let display = content.displays.first, let browser = candidates.first else {
        throw RecordingFailure("Open the selected browser and join the call first.")
      }
      guard candidates.count == 1 else {
        throw RecordingFailure("Choose the browser running the call.")
      }
      let filter = SCContentFilter(display: display, including: [browser], exceptingWindows: [])
      let config = SCStreamConfiguration()
      config.capturesAudio = true
      config.captureMicrophone = true
      config.channelCount = 1
      config.width = 16
      config.height = 16
      config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
      let sink = try CallOutput(directory) { [weak self] message in
        Task { @MainActor in self?.failed(message) }
      }
      let stream = SCStream(filter: filter, configuration: config, delegate: sink)
      for type in [SCStreamOutputType.audio, .microphone] {
        try stream.addStreamOutput(sink, type: type, sampleHandlerQueue: sink.queue)
      }
      self.stream = stream
      self.output = sink
      try await stream.startCapture()
    }
  #endif
}

#if os(macOS)
  // Both audio outputs use the stream clock. Never register a screen output.
  private final class CallOutput: NSObject, SCStreamDelegate, SCStreamOutput {
    let queue = DispatchQueue(label: "VoiceMill.CallAudio")
    private let failure: (String) -> Void
    private let remote: AudioTrack
    private let microphone: AudioTrack
    private var origin: CMTime?
    private var closed = false
    private var paused = false
    private var segmentOffset: TimeInterval = 0
    private var resumeTime: CMTime?

    // Both outputs run on this same queue. Drop paused audio before conversion
    // and start the next segment at the longer track’s end. Late buffers that
    // contain any paused samples are excluded using the stream clock.
    func setPaused(_ value: Bool, clock: CMClock) {
      queue.sync {
        paused = value
        if paused {
          microphone.resetMeterAndConverter()
          remote.resetMeterAndConverter()
        } else {
          resumeTime = CMClockGetTime(clock)
          origin = resumeTime
          segmentOffset =
            Double(max(microphone.file.framePosition, remote.file.framePosition)) / 16_000
        }
      }
    }

    func levels() -> (Double, Double) {
      queue.sync { (microphone.takeLevel(), remote.takeLevel()) }
    }

    init(_ directory: URL, failure: @escaping (String) -> Void) throws {
      self.failure = failure
      remote = try AudioTrack(directory.appendingPathComponent("call.wav"))
      microphone = try AudioTrack(directory.appendingPathComponent("mic.wav"))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
      failure(error.localizedDescription)
    }

    func stream(
      _ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {
      guard !closed, !paused, buffer.isValid, buffer.numSamples > 0 else { return }
      let pts = buffer.presentationTimeStamp
      let start = origin ?? pts
      origin = start
      if let resumeTime, pts < resumeTime { return }
      do {
        try (type == .audio ? remote : microphone).write(
          buffer, offset: segmentOffset + (pts - start).seconds)
      } catch {
        closed = true
        failure(error.localizedDescription)
      }
    }

    func finish() throws -> [URL] {
      try queue.sync {
        closed = true
        remote.file.close()
        microphone.file.close()
        guard remote.received || microphone.received else {
          throw RecordingFailure(
            "Missing browser or microphone audio. Check your call and recording permissions.")
        }
        return [remote, microphone].filter { $0.received }.map { $0.file.url }
      }
    }
  }

  // The microphone can have a different native sample rate from browser audio.
  private final class AudioTrack {
    let file: AVAudioFile
    private var converter: AVAudioConverter?
    private(set) var received = false
    private var peak: Double = 0

    func takeLevel() -> Double {
      defer { peak = 0 }
      return peak
    }

    func resetMeterAndConverter() {
      converter = nil
      peak = 0
    }

    init(_ url: URL) throws {
      file = try AVAudioFile(forWriting: url, settings: waveSettings)
    }

    func write(_ sample: CMSampleBuffer, offset: Double) throws {
      let invalid = RecordingFailure("Couldn’t convert call audio.")
      guard let description = sample.formatDescription else { throw invalid }
      let inputFormat = AVAudioFormat(cmAudioFormatDescription: description)
      guard
        let input = AVAudioPCMBuffer(
          pcmFormat: inputFormat, frameCapacity: UInt32(sample.numSamples))
      else { throw invalid }
      input.frameLength = input.frameCapacity
      try sample.copyPCMData(fromRange: 0..<sample.numSamples, into: input.mutableAudioBufferList)
      let target = file.processingFormat
      if converter?.inputFormat != inputFormat {
        converter = AVAudioConverter(from: inputFormat, to: target)
        converter?.downmix = true
      }
      guard let converter, offset.isFinite, abs(offset) < 86400,
        let pcm = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 16_000)
      else { throw invalid }
      // Insert silence for a late start or missing packets, tolerating converter latency.
      var gap = Int64(offset * target.sampleRate) - file.framePosition
      if gap > 800 {
        while gap > 0 {
          pcm.frameLength = UInt32(min(gap, Int64(pcm.frameCapacity)))
          pcm.floatChannelData![0].update(repeating: 0, count: Int(pcm.frameLength))
          try file.write(from: pcm)
          gap -= Int64(pcm.frameLength)
        }
      }
      var supplied = false
      var error: NSError?
      let status = converter.convert(to: pcm, error: &error) { _, state in
        if supplied {
          state.pointee = .noDataNow
          return nil
        }
        supplied = true
        state.pointee = .haveData
        return input
      }
      if let error { throw error }
      guard status != .error else { throw invalid }
      if pcm.frameLength > 0 {
        try file.write(from: pcm)
        let count = Int(pcm.frameLength)
        let samples = UnsafeBufferPointer(start: pcm.floatChannelData![0], count: count)
        let power = samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(count)
        peak = max(peak, meterLevel(10 * log10(Double(max(power, 1e-6)))))
        received = true
      }
    }
  }
#endif

// Keep converted audio in the same disposable directory as live recordings.
// FluidAudio can map mono 16 kHz PCM16 WAV directly.
func importMeetingAudio(from source: URL, to destination: URL) async throws {
  try await Task.detached(priority: .userInitiated) {
    let input = try AVAudioFile(forReading: source)
    let output = try AVAudioFile(forWriting: destination, settings: waveSettings)
    defer { output.close() }
    let invalid = RecordingFailure("Couldn’t convert this recording.")
    guard
      let converter = AVAudioConverter(from: input.processingFormat, to: output.processingFormat),
      let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 32768),
      let chunk = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 16000)
    else { throw invalid }
    converter.downmix = true
    while true {
      var error: NSError?
      nonisolated(unsafe) var readError: Error?
      let result = converter.convert(to: chunk, error: &error) { count, state in
        do {
          let remaining = input.length - input.framePosition
          guard remaining > 0 else {
            state.pointee = .endOfStream
            return nil
          }
          let requested = min(count, buffer.frameCapacity, UInt32(clamping: remaining))
          try input.read(into: buffer, frameCount: requested)
          guard buffer.frameLength > 0 else {
            state.pointee = .endOfStream
            return nil
          }
          state.pointee = .haveData
          return buffer
        } catch {
          readError = error
          state.pointee = .endOfStream
          return nil
        }
      }
      if let readError { throw readError }
      if let error { throw error }
      if chunk.frameLength > 0 { try output.write(from: chunk) }
      if result == .endOfStream { break }
      guard result == .haveData, chunk.frameLength > 0 else { throw invalid }
    }
    if output.framePosition == 0 { throw invalid }
  }.value
}
