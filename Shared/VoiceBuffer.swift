import AVFoundation

// A recording owns its conversion state and never needs a working recognizer
// until stop. At most 61 seconds of 16 kHz mono Float32 are kept (~3.9 MB).
final class VoiceBuffer {
  // Speak test only. Count complete 10 ms windows below -40 dBFS RMS
  // from each edge of the converted stream, before model padding. Ambient
  // sound can cross this threshold too. Never use it to trim a recording.
  struct Margins {
    let durationMS: Int
    let leadingMS: Int
    let trailingMS: Int
    init(_ pcm: Data) {
      let frames = pcm.count / 4
      durationMS = frames / 16
      func quiet(_ backwards: Bool) -> Int {
        pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
          let windows = min(50, frames / 160)
          for i in 0..<windows {
            let start = backwards ? frames - (i + 1) * 160 : i * 160
            var energy: Float = 0
            for j in start..<(start + 160) {
              let sample = raw.loadUnaligned(fromByteOffset: j * 4, as: Float.self)
              energy += sample * sample
            }
            if !(energy < 0.016) { return i * 10 }
          }
          return windows * 10
        }
      }
      leadingMS = quiet(false)
      trailingMS = quiet(true)
    }
  }

  static let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
  private var converter: AVAudioConverter?
  private var bytes = Data()
  private var failed = false
  private(set) var lastSignal = 0
  // Separate from lastSignal, which must invalidate an early decode on
  // even a single quiet sample. Keep the original audio, including onset.
  private(set) var hasAudio = false
  private var windowFrames = 0
  private var windowEnergy: Float = 0
  private var recent: UInt8 = 0
  var silentStartExpired: Bool {
    let durationMS = bytes.count / (16 * 4)
    guard !failed, !hasAudio, durationMS >= 3000 else { return false }
    // Give a sound starting at the deadline time to fill the next windows.
    return (recent == 0 && windowEnergy < Self.threshold) || durationMS >= 3100
  }
  // Three of the last eight 10 ms windows at -60 dBFS RMS. A brief
  // tap or spike alone shouldn't keep the mic open. Latch until Stop.
  private static let threshold: Float = 160 * 0.001 * 0.001
  private func detectAudio(_ samples: UnsafeBufferPointer<Float>) {
    for sample in samples {
      windowEnergy += sample * sample
      windowFrames += 1
      if windowFrames == 160 {
        recent = (recent << 1) | (windowEnergy >= Self.threshold ? 1 : 0)
        windowFrames = 0
        windowEnergy = 0
        if recent.nonzeroBitCount >= 3 {
          hasAudio = true
          return
        }
      }
    }
  }
  var previewBytes: Data? { failed ? nil : bytes }
  var earlySample: Data? {
    // An early pass can never end a capture. Reuse only if every later
    // sample is also quiet, including the converter tail at Stop.
    guard !failed, lastSignal > 0, bytes.count >= 32000,
      bytes.count < 14 * 64000, bytes.count - lastSignal >= 9600
    else { return nil }
    return bytes
  }

  func append(_ chunk: Data, rate: Double) {
    guard !failed, (8000...96000).contains(rate), !chunk.isEmpty, chunk.count <= 65536,
      chunk.count % 4 == 0,
      let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
      let input = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk.count / 4))
    else {
      failed = true
      return
    }
    if converter?.inputFormat.sampleRate != rate {
      flush()
      converter = AVAudioConverter(from: format, to: Self.format)
    }
    input.frameLength = input.frameCapacity
    chunk.copyBytes(
      to: UnsafeMutableRawBufferPointer(start: input.floatChannelData![0], count: chunk.count))
    convert(input)
  }
  private func convert(_ input: AVAudioPCMBuffer?) {
    // The input callback hands off the entire packet exactly once. Size
    // output for that packet even for large or low-rate inputs.
    let frames = input.map { Int(ceil(Double($0.frameLength) * 16000 / $0.format.sampleRate)) } ?? 0
    guard let converter,
      let output = AVAudioPCMBuffer(
        pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(max(4096, frames + 256)))
    else {
      failed = true
      return
    }
    nonisolated(unsafe) var remaining = input
    repeat {
      var error: NSError?
      let status = converter.convert(to: output, error: &error) { _, state in
        guard let next = remaining else {
          state.pointee = input == nil ? .endOfStream : .noDataNow
          return nil
        }
        remaining = nil
        state.pointee = .haveData
        return next
      }
      let count = Int(output.frameLength) * 4
      guard status != .error, bytes.count + count <= 61 * 16000 * 4 else {
        failed = true
        return
      }
      if count > 0 {
        let samples = UnsafeBufferPointer(start: output.floatChannelData![0], count: count / 4)
        guard samples.allSatisfy(\.isFinite) else {
          failed = true
          return
        }
        if !hasAudio { detectAudio(samples) }
        if let last = samples.lastIndex(where: { !($0.magnitude < 0.0005) }) {
          lastSignal = bytes.count + (last + 1) * 4
        }
        bytes.append(
          UnsafeRawPointer(output.floatChannelData![0]).assumingMemoryBound(to: UInt8.self),
          count: count)
      }
      if status != .haveData || count == 0 { return }
    } while true
  }
  private func flush() {
    if converter != nil {
      convert(nil)
      converter = nil
    }
  }
  func finish() -> Data? {
    flush()
    defer { bytes = Data() }
    return failed ? nil : bytes
  }
}
