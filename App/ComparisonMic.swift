import AVFoundation

// The input tap only copies the microphone channel. Drain packets already
// delivered before asking VoiceBuffer to flush its sample-rate converter.
@MainActor final class ComparisonMic {
  struct Packet: Sendable {
    let bytes: Data
    let rate: Double
  }
  enum Failure: Error { case input }
  typealias Packets = AsyncThrowingStream<Packet, Error>
  private let engine = AVAudioEngine()
  private var sink: Packets.Continuation?
  private(set) var stopped: TimeInterval?
  private var ownsSession = false

  static func requestAccess() async -> Bool {
    #if DEBUG && targetEnvironment(simulator)
      if useFixture { return true }
    #endif
    return await AVAudioApplication.requestRecordPermission()
  }

  func start() throws -> Packets {
    #if DEBUG && targetEnvironment(simulator)
      if Self.useFixture { return try synthetic() }
    #endif
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.record, mode: .measurement)
    try session.setActive(true)
    ownsSession = true
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.channelCount > 0, (8000...96000).contains(format.sampleRate),
      format.commonFormat == .pcmFormatFloat32, !format.isInterleaved || format.channelCount == 1
    else { throw Failure.input }
    let (packets, continuation) = Packets.makeStream(bufferingPolicy: .bufferingOldest(64))
    sink = continuation
    input.installTap(onBus: 0, bufferSize: 1024, format: nil, block: Self.tap(continuation))
    try engine.start()
    return packets
  }

  private nonisolated static func tap(_ output: Packets.Continuation) -> AVAudioNodeTapBlock {
    { buffer, _ in
      guard buffer.frameLength > 0 else { return }
      guard let first = buffer.floatChannelData?[0],
        !buffer.format.isInterleaved || buffer.format.channelCount == 1
      else { output.finish(throwing: Failure.input); return }
      let data = Data(bytes: first, count: Int(buffer.frameLength) * MemoryLayout<Float>.size)
      let packet = Packet(bytes: data, rate: buffer.format.sampleRate)
      if case .dropped = output.yield(packet) {
        output.finish(throwing: Failure.input)
      }
    }
  }

  func stop() {
    guard stopped == nil else { return }
    stopped = ProcessInfo.processInfo.systemUptime
    if let sink {
      if ownsSession {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
      }
      sink.finish()
      self.sink = nil
    }
    if ownsSession {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      ownsSession = false
    }
  }

  #if DEBUG && targetEnvironment(simulator)
    // Send synthetic audio through the actual tap callback and screen.
    static let useFixture = CommandLine.arguments.contains("--engine-fixture")
    private func synthetic() throws -> Packets {
      let file = try AVAudioFile(forReading: URL.cachesDirectory.appendingPathComponent("engine-trial.wav"))
      let format = file.processingFormat
      guard format.channelCount == 1, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)
      else { throw Failure.input }
      let (packets, output) = Packets.makeStream()
      sink = output
      let send = Self.tap(output)
      Task { [weak self] in
        let start = ContinuousClock.now
        do {
          while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: 1024)
            guard buffer.frameLength > 0 else { throw Failure.input }
            let time = Double(file.framePosition) / format.sampleRate
            try await Task.sleep(until: start + .seconds(time), clock: .continuous)
            guard self?.sink != nil else { return }
            send(buffer, AVAudioTime(sampleTime: file.framePosition, atRate: format.sampleRate))
          }
          self?.stop()
        } catch { output.finish(throwing: error) }
      }
      return packets
    }
  #endif
}
