import AVFoundation
import CoreAudio
import Foundation

/// Direct in-process macOS microphone capture using `AVAudioEngine`.
/// Stays completely stopped while idle so the macOS orange mic indicator stays off.
/// Converts hardware input into 16 kHz mono Float32 PCM and emits smooth audio RMS levels.
final class MacAudioCapture {
  private let targetFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
  private var engine: AVAudioEngine?
  private var converter: AVAudioConverter?
  private let lock = NSLock()
  private var running = false

  var onSamples: (@Sendable ([Float]) -> Void)?
  var onLevel: (@Sendable (Float) -> Void)?

  enum CaptureError: Error {
    case invalidHardwareFormat
    case engineStartFailed(String)
  }

  func start(preferredDeviceUID: String? = nil) throws {
    stop()
    let engine = AVAudioEngine()
    let inputNode = engine.inputNode

    if let uid = preferredDeviceUID, let deviceID = AudioDeviceManager.deviceID(forUID: uid),
      let audioUnit = inputNode.audioUnit
    {
      var id = deviceID
      AudioUnitSetProperty(
        audioUnit,
        kAudioOutputUnitProperty_CurrentDevice,
        kAudioUnitScope_Global,
        0,
        &id,
        UInt32(MemoryLayout<AudioDeviceID>.size)
      )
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

    self.converter = converter
    self.engine = engine

    let samplesHandler = onSamples
    let levelHandler = onLevel

    inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
      guard let self else { return }
      self.process(buffer: buffer, monoFormat: monoHWFormat, converter: converter, onSamples: samplesHandler, onLevel: levelHandler)
    }

    engine.prepare()
    do {
      try engine.start()
      lock.withLock { running = true }
    } catch {
      inputNode.removeTap(onBus: 0)
      self.engine = nil
      self.converter = nil
      throw CaptureError.engineStartFailed(error.localizedDescription)
    }
  }

  func stop() {
    let activeEngine: AVAudioEngine? = lock.withLock {
      let current = engine
      engine = nil
      converter = nil
      running = false
      return current
    }
    guard let activeEngine else { return }
    activeEngine.inputNode.removeTap(onBus: 0)
    activeEngine.stop()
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
