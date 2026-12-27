import AVFoundation
import CoreAudio
import Foundation

/// Thread-safe, strictly FIFO bridge from real-time audio callbacks to async Swift concurrency.
/// Buffers packets produced before the consumer starts (e.g., while ASR session setup completes)
/// and guarantees strict in-order delivery and complete draining on `finish()`.
final class OrderedAudioDispatcher<Packet: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: AsyncStream<Packet>.Continuation?

  func beginStream() -> AsyncStream<Packet> {
    var createdContinuation: AsyncStream<Packet>.Continuation?
    let stream = AsyncStream<Packet>(bufferingPolicy: .unbounded) { continuation in
      createdContinuation = continuation
    }
    let previous: AsyncStream<Packet>.Continuation? = lock.withLock {
      let old = continuation
      continuation = createdContinuation
      return old
    }
    previous?.finish()
    return stream
  }

  func yield(_ packet: Packet) {
    let cont = lock.withLock { continuation }
    cont?.yield(packet)
  }

  func finish() {
    let cont: AsyncStream<Packet>.Continuation? = lock.withLock {
      let old = continuation
      continuation = nil
      return old
    }
    cont?.finish()
  }
}

/// Direct in-process macOS microphone capture using `AVAudioEngine`.
/// Stays completely stopped while idle so the macOS orange mic indicator stays off.
/// Converts hardware input into 16 kHz mono Float32 PCM, emits smooth audio RMS levels,
/// and automatically hot-swaps when default/connected CoreAudio input devices change mid-recording.
final class MacAudioCapture: @unchecked Sendable {
  private let targetFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
  private let restartQueue = DispatchQueue(label: "org.example.voicemill.audio.hotswap")
  private var engine: AVAudioEngine?
  private var converter: AVAudioConverter?
  private var deviceWatcher: AudioDeviceWatcher?
  private var configObserver: NSObjectProtocol?
  private var pendingRestart: DispatchWorkItem?
  private var preferredDeviceUID: String?
  private var activeDeviceID: AudioDeviceID?
  private let lock = NSLock()
  private var running = false

  var onSamples: (@Sendable ([Float]) -> Void)?
  var onLevel: (@Sendable (Float) -> Void)?
  var onDeviceChange: (@Sendable () -> Void)?

  enum CaptureError: Error, LocalizedError {
    case invalidHardwareFormat
    case engineStartFailed(String)

    var errorDescription: String? {
      switch self {
      case .invalidHardwareFormat:
        "Microphone audio format is unavailable."
      case .engineStartFailed(let reason):
        "Microphone capture failed: \(reason)"
      }
    }
  }

  deinit {
    stop()
  }

  func start(preferredDeviceUID: String? = nil) throws {
    stop()
    lock.withLock {
      self.preferredDeviceUID = preferredDeviceUID
    }
    try configureAndStartEngine(preferredDeviceUID: preferredDeviceUID)
    startObservingDeviceChanges()
  }

  func stop() {
    let (activeEngine, observer, watcher, restartItem): (
      AVAudioEngine?, NSObjectProtocol?, AudioDeviceWatcher?, DispatchWorkItem?
    ) = lock.withLock {
      let currentEngine = engine
      let currentObserver = configObserver
      let currentWatcher = deviceWatcher
      let currentRestart = pendingRestart
      engine = nil
      converter = nil
      configObserver = nil
      deviceWatcher = nil
      pendingRestart = nil
      activeDeviceID = nil
      running = false
      return (currentEngine, currentObserver, currentWatcher, currentRestart)
    }

    restartItem?.cancel()
    watcher?.stop()
    if let observer {
      NotificationCenter.default.removeObserver(observer)
    }
    if let activeEngine {
      activeEngine.inputNode.removeTap(onBus: 0)
      activeEngine.stop()
    }
  }

  private func configureAndStartEngine(preferredDeviceUID: String?) throws {
    let engine = AVAudioEngine()
    let inputNode = engine.inputNode

    let resolvedDeviceID: AudioDeviceID?
    if let uid = preferredDeviceUID, let matchedID = AudioDeviceManager.deviceID(forUID: uid) {
      resolvedDeviceID = matchedID
      if let audioUnit = inputNode.audioUnit {
        var id = matchedID
        AudioUnitSetProperty(
          audioUnit,
          kAudioOutputUnitProperty_CurrentDevice,
          kAudioUnitScope_Global,
          0,
          &id,
          UInt32(MemoryLayout<AudioDeviceID>.size)
        )
      }
    } else {
      resolvedDeviceID = AudioDeviceManager.defaultInputDevice()?.id
    }

    let hwFormat = inputNode.outputFormat(forBus: 0)
    guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
      throw CaptureError.invalidHardwareFormat
    }

    // Mix down to mono at the hardware sample rate first if multi-channel, then resample to 16 kHz.
    let monoHWFormat = AVAudioFormat(standardFormatWithSampleRate: hwFormat.sampleRate, channels: 1)!
    guard let converter = AVAudioConverter(from: monoHWFormat, to: targetFormat) else {
      throw CaptureError.invalidHardwareFormat
    }

    let samplesHandler = onSamples
    let levelHandler = onLevel

    inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
      guard let self else { return }
      self.process(
        buffer: buffer,
        monoFormat: monoHWFormat,
        converter: converter,
        onSamples: samplesHandler,
        onLevel: levelHandler
      )
    }

    engine.prepare()
    do {
      try engine.start()
    } catch {
      inputNode.removeTap(onBus: 0)
      throw CaptureError.engineStartFailed(error.localizedDescription)
    }

    let observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: engine,
      queue: nil
    ) { [weak self] _ in
      self?.scheduleEngineHotSwap(reason: .configurationChanged)
    }

    let previous: (AVAudioEngine?, NSObjectProtocol?) = lock.withLock {
      let oldEngine = self.engine
      let oldObserver = self.configObserver
      self.engine = engine
      self.converter = converter
      self.configObserver = observer
      self.activeDeviceID = resolvedDeviceID
      self.running = true
      return (oldEngine, oldObserver)
    }

    if let oldObserver = previous.1 {
      NotificationCenter.default.removeObserver(oldObserver)
    }
    if let oldEngine = previous.0 {
      oldEngine.inputNode.removeTap(onBus: 0)
      oldEngine.stop()
    }
  }

  private enum HotSwapReason {
    case defaultInputChanged
    case deviceListChanged
    case configurationChanged
  }

  private func startObservingDeviceChanges() {
    let watcher = AudioDeviceWatcher(queue: restartQueue) { [weak self] kind in
      guard let self else { return }
      switch kind {
      case .defaultInputDeviceChanged:
        self.scheduleEngineHotSwap(reason: .defaultInputChanged)
      case .deviceListChanged:
        self.scheduleEngineHotSwap(reason: .deviceListChanged)
      }
    }
    lock.withLock {
      self.deviceWatcher = watcher
    }
    watcher.start()
  }

  private func scheduleEngineHotSwap(reason: HotSwapReason) {
    let shouldRestart: Bool = lock.withLock {
      guard running else { return false }
      switch reason {
      case .configurationChanged:
        return true
      case .defaultInputChanged:
        // Hot-swap if tracking System Default, or if the preferred mic is no longer available.
        if preferredDeviceUID == nil { return true }
        if let uid = preferredDeviceUID, AudioDeviceManager.deviceID(forUID: uid) == nil {
          return true
        }
        return false
      case .deviceListChanged:
        // Hot-swap if our active device disappeared or the preferred device just reconnected.
        if let uid = preferredDeviceUID {
          let currentMatch = AudioDeviceManager.deviceID(forUID: uid)
          return currentMatch != activeDeviceID
        }
        let currentDefault = AudioDeviceManager.defaultInputDevice()?.id
        return currentDefault != activeDeviceID
      }
    }
    guard shouldRestart else { return }

    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      let (isStillRunning, preferredUID): (Bool, String?) = self.lock.withLock {
        (self.running, self.preferredDeviceUID)
      }
      guard isStillRunning else { return }
      // Retry briefly if the newly switched Bluetooth/USB device needs a moment to settle.
      for attempt in 0..<3 {
        do {
          try self.configureAndStartEngine(preferredDeviceUID: preferredUID)
          self.onDeviceChange?()
          return
        } catch {
          if attempt < 2 {
            Thread.sleep(forTimeInterval: 0.15)
          }
        }
      }
    }

    lock.withLock {
      pendingRestart?.cancel()
      pendingRestart = work
    }
    restartQueue.asyncAfter(deadline: .now() + 0.12, execute: work)
  }

  private func process(
    buffer: AVAudioPCMBuffer,
    monoFormat: AVAudioFormat,
    converter: AVAudioConverter,
    onSamples: (@Sendable ([Float]) -> Void)?,
    onLevel: (@Sendable (Float) -> Void)?
  ) {
    let frameCount = Int(buffer.frameLength)
    guard frameCount > 0, let channels = buffer.floatChannelData else { return }

    // Downmix to mono Float32 buffer.
    guard let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength) else {
      return
    }
    monoBuffer.frameLength = buffer.frameLength
    let dst = monoBuffer.floatChannelData![0]
    let channelCount = Int(buffer.format.channelCount)
    var energy: Float = 0

    if channelCount == 1 {
      let src = channels[0]
      for i in 0..<frameCount {
        let s = src[i]
        dst[i] = s
        energy += s * s
      }
    } else {
      let scale = 1.0 / Float(channelCount)
      for i in 0..<frameCount {
        var sum: Float = 0
        for c in 0..<channelCount { sum += channels[c][i] }
        let s = sum * scale
        dst[i] = s
        energy += s * s
      }
    }

    // Compute normalized perceptual loudness [0...1] for the waveform UI.
    let rms = sqrt(energy / Float(frameCount))
    let db = 20 * log10(max(rms, 1e-5))
    let normalized = max(0, min(1, (db + 52) / 42))
    onLevel?(normalized)

    // Resample to 16 kHz mono Float32.
    let estimatedFrames = Int(ceil(Double(frameCount) * 16000.0 / monoFormat.sampleRate)) + 64
    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(estimatedFrames)) else {
      return
    }

    nonisolated(unsafe) var provided = false
    var error: NSError?
    let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
      if provided {
        outStatus.pointee = .noDataNow
        return nil
      }
      provided = true
      outStatus.pointee = .haveData
      return monoBuffer
    }
    guard status != .error, outBuffer.frameLength > 0, let outPtr = outBuffer.floatChannelData?[0] else {
      return
    }
    let outCount = Int(outBuffer.frameLength)
    let samples = Array(UnsafeBufferPointer(start: outPtr, count: outCount))
    if samples.allSatisfy(\.isFinite) {
      onSamples?(samples)
    }
  }
}
