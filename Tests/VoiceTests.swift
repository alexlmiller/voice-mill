import AVFoundation
import Foundation

@main struct VoiceTests {
  static func main() {
    for packet in [1024, 2048] {
      for rate in [16000, 44100, 48000, 96000] {
        let audio = VoiceBuffer()
        var offset = 0
        while offset < rate {
          let frames = min(packet, rate - offset)
          let wave = (offset..<(offset + frames)).map {
            Float(sin(Double($0) * 440 * 2 * .pi / Double(rate)))
          }
          audio.append(wave.withUnsafeBytes { Data($0) }, rate: Double(rate))
          offset += frames
        }
        let result = audio.finish()!
        precondition(audio.hasAudio && !audio.silentStartExpired)
        precondition(abs(result.count / 4 - 16000) <= 4, "sample count")
        result.withUnsafeBytes { raw in
          let data = raw.bindMemory(to: Float.self)
          for span in [data.prefix(160), data.suffix(160)] {
            precondition(span.contains { abs($0) > 0.9 }, "lost beginning or end")
          }
        }
      }
    }
    let loud = [Float](repeating: -0.05, count: 3200)
    let low = [Float](repeating: 0.001, count: 1600)
    func edges(_ samples: [Float]) -> VoiceBuffer.Margins {
      VoiceBuffer.Margins(samples.withUnsafeBytes { Data($0) })
    }
    let clip = edges(low + loud + low + low)
    precondition(clip.durationMS == 500 && clip.leadingMS == 100 && clip.trailingMS == 200)
    let active = edges(loud)
    precondition(active.leadingMS == 0 && active.trailingMS == 0)
    let quiet = edges([Float](repeating: 0, count: 16000))
    precondition(quiet.leadingMS == 500 && quiet.trailingMS == 500)
    print("Audio margins and both capture packet sizes passed")
    // A click straddling two windows in quiet background noise, delivered
    // in packets that don't line up with the detector windows.
    let empty = VoiceBuffer()
    var noise = [Float](repeating: 0.0003, count: 48000)
    noise[159] = 0.75
    noise[160] = -0.75
    for start in stride(from: 0, to: noise.count, by: 1024) {
      precondition(!empty.silentStartExpired)
      empty.append(noise[start...].prefix(1024).withUnsafeBytes { Data($0) }, rate: 16000)
    }
    precondition(empty.silentStartExpired && !empty.hasAudio && empty.lastSignal > 0)
    precondition(empty.finish()?.count == 48000 * 4)
    let late = VoiceBuffer()
    for _ in 0..<3 { late.append(Data(count: 15900 * 4), rate: 16000) }
    let soft = (0..<320).map { Float(sin(Double($0) * 2 * .pi / 40)) * 0.002 }
      .withUnsafeBytes { Data($0) }
    late.append(soft, rate: 16000)
    precondition(!late.hasAudio && !late.silentStartExpired)
    late.append(soft, rate: 16000)
    precondition(late.hasAudio)
    for _ in 0..<5 { late.append(Data(count: 16000 * 4), rate: 16000) }
    precondition(!late.silentStartExpired && late.finish()?.count == (47700 + 640 + 80000) * 4)
    print("Silent start, click rejection, quiet onset and long pause passed")
    let pause = VoiceBuffer()
    pause.append(Data(count: 32000), rate: 16000)
    precondition(pause.earlySample == nil)
    let signal = [Float](repeating: 0.01, count: 1024).withUnsafeBytes { Data($0) }
    pause.append(signal, rate: 16000)
    let first = pause.lastSignal
    precondition(first > 0 && pause.earlySample == nil)
    pause.append(Data(count: 12800), rate: 16000)
    // A converter can deliver the end of the signal with the next input.
    let boundary = pause.lastSignal
    precondition(pause.earlySample != nil && boundary == 32000 + 4096)
    pause.append([Float](repeating: 0.0006, count: 128).withUnsafeBytes { Data($0) }, rate: 16000)
    precondition(pause.lastSignal > boundary && pause.earlySample == nil)
    precondition(pause.finish()!.count == 32000 + 4096 + 12800 + 512)
    let changing = VoiceBuffer()
    for rate in [48000, 16000, 44100] {
      changing.append(Data(count: rate / 10 * 4), rate: Double(rate))
    }
    precondition(abs(changing.finish()!.count / 4 - 4800) <= 5)
    let invalid = VoiceBuffer()
    invalid.append(Data([1, 2, 3]), rate: 48000)
    precondition(invalid.finish() == nil)
    let broken = VoiceBuffer()
    broken.append([Float.nan].withUnsafeBytes { Data($0) }, rate: 16000)
    precondition(!broken.silentStartExpired && broken.finish() == nil)
    let full = VoiceBuffer()
    for _ in 0..<490 { full.append(Data(count: 2048 * 4), rate: 16000) }
    precondition(full.finish() == nil)
    print(
      "Voice buffering passed at 16, 44.1, 48 and 96 kHz, including a rate change, malformed data and the size cap"
    )
  }
}
