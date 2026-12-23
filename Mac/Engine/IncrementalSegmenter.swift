import Foundation

/// Pure-Swift incremental VAD and quiet-window segmenter for unbounded long-form recording.
/// Seals 8–14.5 second chunks at natural pauses so Parakeet decodes continuously in the background
/// while the user speaks, keeping Stop-to-paste latency sub-second even after 10+ minute sessions.
struct IncrementalSegmenter: Sendable {
  struct SealedChunk: Equatable, Sendable {
    var samples: [Float]
    var startSample: Int
    var endSample: Int
    /// Silence duration immediately trailing this chunk (in milliseconds).
    var trailingPauseMS: Int
  }

  struct AppendResult: Equatable, Sendable {
    var sealed: [SealedChunk] = []
    var reachedMaxDuration = false
  }

  static let sampleRate = 16_000
  private static let frameSize = 160 // 10 ms at 16 kHz
  // Matches VoiceBuffer: -60 dBFS RMS over 10 ms to latch speech presence.
  private static let speechThreshold: Float = 160 * 0.001 * 0.001
  // Matches QuietWindows: quiet frame power threshold for splitting.
  private static let quietPowerThreshold: Float = 0.01

  let minChunkSamples: Int
  let maxChunkSamples: Int
  let minPauseToCutSamples: Int
  let maxTotalSamples: Int

  private var pending = [Float]()
  private var totalSamplesReceived = 0
  private var pendingStartSample = 0
  private var consecutiveQuietSamples = 0
  private var windowEnergy: Float = 0
  private var windowFrames = 0
  private var recentSpeechBits: UInt8 = 0

  private(set) var hasDetectedSpeech = false
  private(set) var totalDurationSeconds: Double = 0

  init(
    minChunkSeconds: Double = 8.0,
    maxChunkSeconds: Double = 14.5,
    minPauseToCutMS: Int = 250,
    maxDurationSeconds: Int = 1200
  ) {
    self.minChunkSamples = Int(minChunkSeconds * Double(Self.sampleRate))
    self.maxChunkSamples = Int(maxChunkSeconds * Double(Self.sampleRate))
    self.minPauseToCutSamples = minPauseToCutMS * (Self.sampleRate / 1000)
    self.maxTotalSamples = max(15, maxDurationSeconds) * Self.sampleRate
  }

  mutating func append(_ samples: [Float]) -> AppendResult {
    var result = AppendResult()
    guard !samples.isEmpty else { return result }

    let remainingBudget = max(0, maxTotalSamples - totalSamplesReceived)
    if remainingBudget == 0 {
      result.reachedMaxDuration = true
      return result
    }

    let accepted = samples.count <= remainingBudget ? samples : Array(samples.prefix(remainingBudget))
    pending.append(contentsOf: accepted)
    totalSamplesReceived += accepted.count
    totalDurationSeconds = Double(totalSamplesReceived) / Double(Self.sampleRate)

    // Update 10 ms energy windows for speech detection and live silence tracking.
    for sample in accepted {
      windowEnergy += sample * sample
      windowFrames += 1
      if windowFrames == Self.frameSize {
        if !hasDetectedSpeech {
          recentSpeechBits = (recentSpeechBits << 1) | (windowEnergy >= Self.speechThreshold ? 1 : 0)
          if recentSpeechBits.nonzeroBitCount >= 3 {
            hasDetectedSpeech = true
          }
        }
        if windowEnergy < Self.quietPowerThreshold {
          consecutiveQuietSamples += Self.frameSize
        } else {
          consecutiveQuietSamples = 0
        }
        windowEnergy = 0
        windowFrames = 0
      }
    }

    // Seal chunks whenever we hit a natural pause after minChunkSamples, or the 14.5s hard ceiling.
    while pending.count >= minChunkSamples {
      if consecutiveQuietSamples >= minPauseToCutSamples {
        let cutIndex = max(minChunkSamples - minPauseToCutSamples, pending.count - consecutiveQuietSamples / 2)
        let clampedCut = min(pending.count, max(Self.frameSize, cutIndex))
        let pauseMS = consecutiveQuietSamples / (Self.sampleRate / 1000)
        result.sealed.append(sealPrefix(clampedCut, trailingPauseMS: pauseMS))
        // Keep remaining silence state proportional to the unsealed half.
        consecutiveQuietSamples = max(0, consecutiveQuietSamples - (pending.count > 0 ? consecutiveQuietSamples / 2 : consecutiveQuietSamples))
        break
      } else if pending.count >= maxChunkSamples {
        let cut = bestQuietCut(in: pending, from: minChunkSamples, through: min(pending.count, maxChunkSamples))
        result.sealed.append(sealPrefix(cut, trailingPauseMS: 0))
      } else {
        break
      }
    }

    if totalSamplesReceived >= maxTotalSamples {
      result.reachedMaxDuration = true
    }

    return result
  }

  /// Flush the remaining tail audio at Stop.
  mutating func finish() -> SealedChunk? {
    guard !pending.isEmpty else { return nil }
    let pauseMS = consecutiveQuietSamples / (Self.sampleRate / 1000)
    let chunk = SealedChunk(
      samples: pending,
      startSample: pendingStartSample,
      endSample: pendingStartSample + pending.count,
      trailingPauseMS: pauseMS
    )
    pendingStartSample += pending.count
    pending.removeAll(keepingCapacity: false)
    return chunk
  }

  private mutating func sealPrefix(_ count: Int, trailingPauseMS: Int) -> SealedChunk {
    let slice = Array(pending.prefix(count))
    let chunk = SealedChunk(
      samples: slice,
      startSample: pendingStartSample,
      endSample: pendingStartSample + count,
      trailingPauseMS: trailingPauseMS
    )
    pending.removeFirst(count)
    pendingStartSample += count
    return chunk
  }

  /// Finds the midpoint of the longest quiet run in `[from..<through]`, falling back to `through`
  /// if the speaker spoke nonstop without any quiet frame.
  private func bestQuietCut(in samples: [Float], from start: Int, through end: Int) -> Int {
    guard end - start >= Self.frameSize else { return end }
    var quiet = 0
    var best = 0
    var bestCut = end
    var frame = start
    while frame + Self.frameSize <= end {
      var power: Float = 0
      for i in frame..<(frame + Self.frameSize) {
        let s = samples[i]
        power += s * s
      }
      if power < Self.quietPowerThreshold {
        quiet += Self.frameSize
        if quiet > best {
          best = quiet
          bestCut = frame + Self.frameSize - quiet / 2
        }
      } else {
        quiet = 0
      }
      frame += Self.frameSize
    }
    return best >= 1600 ? bestCut : end
  }
}
