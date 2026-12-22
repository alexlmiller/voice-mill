import CoreML
import Foundation

@main enum ModelInputTests {
  static func main() throws {
    let limit = 14_700 * 16
    let speech = [Float](repeating: 0.25, count: 16_000 * 31)
    precondition(QuietWindows.ranges(Array(speech.prefix(limit))) == [0..<limit])
    precondition(QuietWindows.ranges(speech) == [0..<speech.count])
    var recording = speech
    for start in [10, 21] {
      let first = start * 16_000
      recording.replaceSubrange(first..<(first + 3200), with: repeatElement(0, count: 3200))
    }
    let cuts = QuietWindows.ranges(recording)
    precondition(cuts == [0..<161600, 161600..<337600, 337600..<speech.count])
    precondition(cuts.flatMap { recording[$0] } == recording)
    print("Parakeet quiet cuts, continuous speech and lossless sample coverage passed")
    let length = ParakeetCoreMLBackend.Constants.chunkFrameCount
    let row = [NSNumber(value: 1), NSNumber(value: length)]
    var samples = [Float](repeating: 0, count: length)
    for i in 0..<65920 { samples[i] = Float(sin(Double(i) * 0.001)) }
    samples[32] = -0.0
    samples[length - 1] = 0.25
    let reference = try MLMultiArray(shape: row, dataType: .float32)
    let actual = try MLMultiArray(shape: row, dataType: .float32)
    func scalar() throws {
      for (i, value) in samples.enumerated() {
        try ParakeetCoreMLBackend.setFloatValue(value, in: reference, atLinearIndex: i)
      }
    }
    func measure(_ run: () throws -> Void) rethrows -> Double {
      let start = DispatchTime.now().uptimeNanoseconds
      try run()
      return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }
    var previous = [Double](), current = [Double]()
    for i in 0..<17 {
      samples[i * 160] = Float(i) / 17
      previous.append(try measure(scalar))
      current.append(try measure {
        try ParakeetCoreMLBackend.fillFloatValues(in: actual, with: samples)
      })
      precondition(memcmp(reference.dataPointer, actual.dataPointer, length * 4) == 0)
    }
    for type: MLMultiArrayDataType in [.float16, .float32] {
      let small = try MLMultiArray(shape: [1, 2], dataType: type)
      try ParakeetCoreMLBackend.fillFloatValues(in: small, with: [0.5, -0.25, 0.75])
      try ParakeetCoreMLBackend.fillFloatValues(in: small, with: [1])
      try ParakeetCoreMLBackend.fillFloatValues(in: small, with: [])
      precondition(small[0].floatValue == 1 && small[1].floatValue == -0.25)
    }
    print("Bitwise model input comparison passed, median ms", previous.sorted()[8], current.sorted()[8])
  }
}
