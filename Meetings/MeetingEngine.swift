import FluidAudio
import Foundation

enum MeetingEngine {
  // Room or call output first. A separate call microphone belongs to the local user.
  static func process(_ urls: [URL], modelsDirectory: URL? = nil) async throws -> [MeetingTurn] {
    guard let room = urls.first else { return [] }
    // FluidAudio's default debug logs can include recognized text.
    AppLogger.minimumLevel = .error
    AppLogger.mirrorsToConsole = false
    try Task.checkCancellation()
    let segments = try await speakers(in: room, modelsDirectory: modelsDirectory)
    try Task.checkCancellation()
    let version = AsrModelVersion.tdtCtc110m
    let directory = try await AsrModels.download(
      to: modelsDirectory?.appending(
        path: AsrModels.defaultCacheDirectory(for: version).lastPathComponent), version: version)
    // Avoid loading an additional CTC model for custom vocabulary.
    let models = try AsrModels.loadLocal(from: directory, version: version)
    let recognizer = AsrManager(config: .default)
    try await recognizer.loadModels(models)

    var result = [MeetingTurn]()
    for (track, url) in urls.enumerated() {
      try Task.checkCancellation()
      var state = try TdtDecoderState(decoderLayers: version.decoderLayers)
      let transcript = try await recognizer.transcribe(url, decoderState: &state)
      try Task.checkCancellation()
      let words = buildWordTimings(from: transcript.tokenTimings ?? [])
      if words.isEmpty && !transcript.text.isEmpty {
        result.append(
          MeetingTurn(
            speaker: track == 0 ? "Unknown" : "Me", start: 0, end: transcript.duration,
            text: transcript.text, track: track))
      } else {
        result += turns(words, segments: segments, track: track)
      }
    }
    return result.sorted { $0.start < $1.start }
  }

  private static func speakers(in url: URL, modelsDirectory: URL?) async throws
    -> [TimedSpeakerSegment]
  {
    let manager = OfflineDiarizerManager()
    try await manager.prepareModels(directory: modelsDirectory)
    try Task.checkCancellation()
    do {
      return try await manager.process(url).segments.sorted {
        $0.startTimeSeconds < $1.startTimeSeconds
      }
    } catch OfflineDiarizationError.noSpeechDetected {
      // The other side of a call may be silent. Keep any words that ASR finds.
      return []
    }
  }

  static func turns(
    _ words: [WordTiming], segments: [TimedSpeakerSegment], track: Int
  ) -> [MeetingTurn] {
    var labels = [String: String]()
    var result = [MeetingTurn]()
    var first = 0
    var speaker = ""
    var start = 0.0
    var end = 0.0
    var text = ""

    func flush() {
      guard !text.isEmpty else { return }
      result.append(MeetingTurn(speaker: speaker, start: start, end: end, text: text, track: track))
      text = ""
    }

    for word in words {
      let from = word.startTime
      let to = max(from + 0.04, word.endTime)
      var label = "Me"
      if track == 0 {
        // Allow a small timing discrepancy between the two models, but don't
        // assign a word to a distant speaker just because they spoke last.
        while first < segments.count && Double(segments[first].endTimeSeconds) < from - 0.35 {
          first += 1
        }
        var score = -0.35
        var best: String?
        for segment in segments[first...] {
          let onset = Double(segment.startTimeSeconds)
          if onset > to + 0.35 { break }
          let overlap = min(to, Double(segment.endTimeSeconds)) - max(from, onset)
          if overlap > score {
            score = overlap
            best = segment.speakerId
          }
        }
        if let best {
          if labels[best] == nil { labels[best] = "Speaker \(labels.count + 1)" }
          label = labels[best] ?? "Unknown"
        } else {
          label = "Unknown"
        }
      }
      // Limit the size of a single playback or correction during a monologue.
      if speaker != label || from - end > 1.2 || from - start >= 20 { flush() }
      if text.isEmpty {
        speaker = label
        start = from
      } else {
        text += " "
      }
      text += word.word
      end = to
    }
    flush()
    return result
  }
}
