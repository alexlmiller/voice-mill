// Adapted for Voice Mill from mattt/AnySpeechRecognizer 5d78eda (Apache-2.0).
import Accelerate
import Foundation
final class NemoMelFrontend {
    static let sampleRate = 16_000
    static let hopLength = 160
    static let windowLength = 400
    static let fftLength = 512
    static let melBinCount = 128
    static let preemphasis: Float = 0.97
    static let logGuard: Float = 0x1p-24

    private static let binCount = fftLength / 2 + 1
    static func slaneyFilterbank() -> [Float] {
        func mel(_ hertz: Double) -> Double {
            hertz < 1000 ? hertz * 3 / 200 : 15 + log(hertz / 1000) / (log(6.4) / 27)
        }
        func hertz(_ mel: Double) -> Double {
            mel < 15 ? mel * 200 / 3 : 1000 * exp((log(6.4) / 27) * (mel - 15))
        }
        let maximum = mel(Double(sampleRate) / 2)
        let edges = (0..<(melBinCount + 2)).map {
            hertz(maximum * Double($0) / Double(melBinCount + 1))
        }
        var weights = [Float](repeating: 0, count: melBinCount * binCount)
        for bin in 0..<melBinCount {
            let (lower, center, upper) = (edges[bin], edges[bin + 1], edges[bin + 2])
            let scale = 2 / (upper - lower)
            for frequencyBin in 0..<binCount {
                let frequency = Double(frequencyBin * sampleRate) / Double(fftLength)
                let rising = (frequency - lower) / (center - lower)
                let falling = (upper - frequency) / (upper - center)
                weights[bin * binCount + frequencyBin] = Float(
                    max(0, min(rising, falling)) * scale)
            }
        }
        return weights
    }
}
