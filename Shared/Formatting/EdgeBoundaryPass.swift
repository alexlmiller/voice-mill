import Foundation

/// Stage 2: Span-safe, arbitrary-length boundary repair using Edge-Punct-Casing + EnglishContext.
/// Preserves Voice Mill's zero-regression `edge-cue` behavior while lifting the 180-word and
/// plain-English-only restrictions via block splitting, `SpanProtector` masking, and sliding windows.
enum EdgeBoundaryPass {
  /// Provider signature returning punctuation marks aligned 1:1 to `modelWords`.
  typealias VoteProvider = @Sendable ([String]) async -> [String]?

  struct Stats: Sendable {
    var joins = 0
    var stops = 0
    var windows = 0
  }

  /// Default live Edge provider backed by `FormatTrial.Edge` (when `SherpaOnnxC` is linked).
  static let liveProvider: VoteProvider = { words in
    let tokens = words.map { FormatTrial.Token(word: $0, mark: "", leading: " ") }
    guard let reply = await FormatTrial.Edge.shared.suggest(tokens),
      let projected = FormatTrial.project(reply, source: tokens)
    else { return nil }
    return projected.marks
  }

  static func run(
    _ text: String,
    protectedTerms: Set<String> = [],
    pauseMSAfterWord: [Int: Int] = [:],
    context: EnglishContext? = .bundled,
    voteProvider: VoteProvider = liveProvider
  ) async -> (text: String, stats: Stats) {
    // Split preserving exact newline separators so explicit paragraphs and lists survive intact.
    let segments = splitLinesPreservingDelimiters(text)
    var output = ""
    var stats = Stats()
    var globalWordOffset = 0

    for segment in segments {
      if segment.isDelimiter {
        output += segment.value
        continue
      }
      let trimmed = segment.value.trimmingCharacters(in: .whitespaces)
      // Preserve markdown bullet / numbered list prefixes outside boundary scoring.
      let (listPrefix, body) = splitListPrefix(segment.value)
      let blockTokens = SpanProtector.maskBlock(body, protectedTerms: protectedTerms)
      let wordCount = blockTokens.count
      defer { globalWordOffset += wordCount }

      guard wordCount >= 4, !trimmed.isEmpty else {
        output += segment.value
        continue
      }

      let votes = await slidingWindowVotes(
        for: blockTokens.map(\.modelWord),
        provider: voteProvider,
        windowCount: &stats.windows
      )
      guard let votes, votes.count == blockTokens.count else {
        output += segment.value
        continue
      }

      let (updated, joins, stops) = applyEdgeCue(
        blockTokens,
        votes: votes,
        globalWordOffset: globalWordOffset,
        pauseMSAfterWord: pauseMSAfterWord,
        context: context
      )
      stats.joins += joins
      stats.stops += stops
      let pauseBreaks: Set<Int>
      if pauseMSAfterWord.isEmpty {
        pauseBreaks = []
      } else {
        var breaks = Set<Int>()
        for i in 0..<(updated.count - 1) {
          let pause = pauseMSAfterWord[globalWordOffset + i] ?? 0
          if pause >= 1800 && updated[i].endsSentence {
            breaks.insert(i)
          }
        }
        pauseBreaks = breaks
      }
      output += listPrefix + SpanProtector.render(updated, paragraphBreaks: pauseBreaks)
    }

    return (output, stats)
  }

  private static func slidingWindowVotes(
    for words: [String],
    provider: VoteProvider,
    windowCount: inout Int
  ) async -> [String]? {
    let maxWindow = 140
    let overlap = 24
    if words.count <= maxWindow {
      windowCount += 1
      return await provider(words)
    }
    var merged = Array(repeating: "", count: words.count)
    var start = 0
    while start < words.count {
      let end = min(words.count, start + maxWindow)
      let slice = Array(words[start..<end])
      windowCount += 1
      guard let sliceVotes = await provider(slice), sliceVotes.count == slice.count else {
        return nil
      }
      let commitStart = start == 0 ? 0 : overlap / 2
      let commitEnd = end == words.count ? slice.count : slice.count - overlap / 2
      for local in commitStart..<commitEnd {
        merged[start + local] = sliceVotes[local]
      }
      if end == words.count { break }
      start = end - overlap
    }
    return merged
  }

  private static func applyEdgeCue(
    _ source: [SpanProtector.MaskedToken],
    votes: [String],
    globalWordOffset: Int,
    pauseMSAfterWord: [Int: Int],
    context: EnglishContext?
  ) -> (tokens: [SpanProtector.MaskedToken], joins: Int, stops: Int) {
    let keepCapitalized: Set<String> = [
      "i", "i'm", "i've", "i'll", "i'd",
      "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]
    let lowerWords = source.map { $0.modelWord }
    var updated = source
    var joins = 0
    var stops = 0

    for i in 0..<(source.count - 1) {
      let nextToken = source[i + 1]
      let nextLower = nextToken.originalWord.lowercased().replacingOccurrences(of: "’", with: "'")
      let protectedNext = nextToken.isProtected || keepCapitalized.contains(nextLower)
      let edgeEnds = [".", "!", "?"].contains(votes[i])
      let pauseMS = pauseMSAfterWord[globalWordOffset + i] ?? 0

      // Repeating the last noun phrase as the next subject is a real boundary.
      // A local four-word context can otherwise favor joining "a car. A car ...".
      let repeatsPhrase = i > 0 && i + 2 < lowerWords.count
        && lowerWords[i - 1] == lowerWords[i + 1] && lowerWords[i] == lowerWords[i + 2]
      // Never join across a very long intentional pause (> 1,800 ms).
      if source[i].mark == ".", !edgeEnds, !repeatsPhrase, pauseMS < 1800,
        !source[i].isProtected, i > 0, i + 2 < lowerWords.count,
        context?.supportsJoin(lowerWords[i - 1], lowerWords[i], lowerWords[i + 1], lowerWords[i + 2]) == true
      {
        updated[i].mark = ""
        if !protectedNext, DictationCase.mayLower(nextToken.originalWord, next: source[i + 2].originalWord, context: context) {
          updated[i + 1].originalWord = nextToken.originalWord.lowercased()
        }
        joins += 1
      } else if source[i].mark.isEmpty, edgeEnds, !protectedNext,
        nextToken.originalWord.first?.isUppercase == true
      {
        updated[i].mark = votes[i]
        stops += 1
      }
    }
    return (updated, joins, stops)
  }

  private struct LineSegment {
    var value: String
    var isDelimiter: Bool
  }

  private static func splitLinesPreservingDelimiters(_ text: String) -> [LineSegment] {
    var result = [LineSegment]()
    var current = ""
    var inNewlines = false
    for ch in text {
      if ch.isNewline != inNewlines {
        if !current.isEmpty {
          result.append(LineSegment(value: current, isDelimiter: inNewlines))
          current = ""
        }
        inNewlines = ch.isNewline
      }
      current.append(ch)
    }
    if !current.isEmpty {
      result.append(LineSegment(value: current, isDelimiter: inNewlines))
    }
    return result
  }

  private static func splitListPrefix(_ line: String) -> (prefix: String, body: String) {
    guard
      let rx = try? NSRegularExpression(pattern: #"^([ \t]*(?:[-*•]|[0-9]+[.)])[ \t]+)"#),
      let match = rx.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
      let range = Range(match.range, in: line)
    else {
      return ("", line)
    }
    return (String(line[range]), String(line[range.upperBound...]))
  }
}
