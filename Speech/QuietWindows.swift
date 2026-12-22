// Mono 16 kHz. Keep the 200 ms tail within Parakeet’s 15-second window.
// No samples are dropped. With no good cut, let the decoder handle the rest.
enum QuietWindows {
  static func ranges(_ samples: [Float]) -> [Range<Int>] {
    var ranges = [Range<Int>]()
    var start = 0
    while samples.count - start > 14_700 * 16 {
      var quiet = 0, best = 0, cut = start
      for frame in stride(from: start + 9000 * 16, through: start + 14_690 * 16, by: 160) {
        let power = samples[frame..<(frame + 160)].reduce(Float.zero) { $0 + $1 * $1 }
        quiet = power < 0.01 ? quiet + 160 : 0
        if quiet > best {
          best = quiet
          cut = frame + 160 - quiet / 2
        }
      }
      guard best >= 1600 else { break }
      ranges.append(start..<cut)
      start = cut
    }
    ranges.append(start..<samples.count)
    return ranges
  }
}
