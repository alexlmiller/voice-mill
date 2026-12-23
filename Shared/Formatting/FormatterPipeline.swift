import Foundation

struct FormattedResult: Sendable, Equatable {
  var rawText: String
  var stage2Text: String
  var finalText: String
  var category: AppCategory
  var style: StyleProfile
  var stats: Stats

  struct Stats: Sendable, Equatable {
    var wordCount = 0
    var blocksTotal = 0
    var blocksLLMFormatted = 0
    var blocksFallback = 0
    var edgeJoins = 0
    var edgeStops = 0
    var elapsedMS = 0
  }
}

/// Multi-stage, long-form-safe on-device formatting pipeline:
/// Stage 1: Deterministic cleanup, spoken commands, dictionary, snippets, SpokenNumbers
/// Stage 2: Span-safe sliding-window Edge-Punct-Casing + EnglishContext trigram guard
/// Stage 3: Chunked on-device LLM formatting (Smart Clean or Faithful) with per-chunk safety guards
/// Stage 4: Target-app style & cursor-aware insertion polish
struct FormatterPipeline: Sendable {
  var edgeProvider: EdgeBoundaryPass.VoteProvider
  var llmBackend: any TextFormatterBackend
  var context: EnglishContext?

  init(
    edgeProvider: @escaping EdgeBoundaryPass.VoteProvider = EdgeBoundaryPass.liveProvider,
    llmBackend: any TextFormatterBackend = AppleFoundationModelBackend(),
    context: EnglishContext? = .bundled
  ) {
    self.edgeProvider = edgeProvider
    self.llmBackend = llmBackend
    self.context = context
  }

  func prewarm(for style: StyleProfile) async {
    // Touch the mmap'd trigram context model so pages are faulted in before dictation #1.
    _ = context?.unigramLogFrequency("the")
    #if canImport(SherpaOnnxC) && os(macOS)
      await FormatTrial.Edge.shared.prewarm()
    #endif
    await llmBackend.prewarm(for: style)
  }

  func format(
    _ raw: String,
    style: StyleProfile,
    category: AppCategory = .other,
    rules: [Rule] = [],
    snippets: [VoiceSnippet] = [],
    cursor: CursorContext = CursorContext(),
    pauseMSAfterWord: [Int: Int] = [:],
    enableScratchThat: Bool = true,
    fastPathCleanBlocks: Bool = true
  ) async -> FormattedResult {
    let start = ProcessInfo.processInfo.systemUptime
    let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedRaw.isEmpty else {
      return FormattedResult(
        rawText: raw, stage2Text: "", finalText: "",
        category: category, style: style, stats: .init()
      )
    }

    let body = await formatBody(
      trimmedRaw,
      priorContext: nil,
      style: style,
      rules: rules,
      snippets: snippets,
      pauseMSAfterWord: pauseMSAfterWord,
      enableScratchThat: enableScratchThat,
      fastPathCleanBlocks: fastPathCleanBlocks
    )

    let protectedTerms = Set(rules.map { $0.intended.lowercased() }.filter { !$0.isEmpty })
    let finalText = Self.applyStage4Polish(
      body.text,
      style: style,
      cursor: cursor,
      protectedTerms: protectedTerms
    )

    var stats = body.stats
    stats.wordCount = finalText.split(whereSeparator: \.isWhitespace).count
    stats.elapsedMS = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())

    return FormattedResult(
      rawText: raw,
      stage2Text: body.stage2Text,
      finalText: finalText,
      category: category,
      style: style,
      stats: stats
    )
  }

  /// Decides whether a Stage 2 block genuinely benefits from the slower (~1–2s) on-device LLM pass,
  /// or is already clean enough for the ~12 ms fast path.
  static func shouldEscalateToLLM(
    block: String,
    style: StyleProfile,
    fastPathCleanBlocks: Bool
  ) -> Bool {
    guard style.depth != .literal else { return false }
    let words = block.split(whereSeparator: \.isWhitespace)
    let wordCount = words.count
    if !fastPathCleanBlocks {
      return style.depth == .smartClean ? wordCount >= 4 : wordCount >= 24
    }

    let sentences = sentenceCount(block)
    let hasParagraphs = block.contains("\n\n")

    // Faithful mode only escalates long unparagraphed monologues that need topic-shift paragraphing.
    if style.depth == .faithful {
      return style.paragraphBreaks && wordCount >= 65 && sentences >= 4 && !hasParagraphs
    }

    // Smart Clean fast-path escalation triggers:
    let lower = block.lowercased()

    // 1. Explicit spoken self-correction cues ("meet at 2, actually make it 3:30").
    let selfCorrectionMarkers = [
      "actually", "wait no", "no wait", "make that", "make it", "i mean",
      "sorry", "rather", "instead", "never mind", "nevermind", "or wait",
    ]
    if selfCorrectionMarkers.contains(where: { containsPhrase(lower, phrase: $0) }) {
      return true
    }

    // 2. Conversational fillers / verbal disfluencies needing semantic cleanup.
    let disfluencyMarkers = [
      "you know", "basically", "literally", "sort of", "kind of", ", like,",
    ]
    if disfluencyMarkers.contains(where: { lower.contains($0) }) {
      return true
    }

    // 3. Long unparagraphed block needing semantic topic-shift breaks.
    if style.paragraphBreaks && wordCount >= 65 && sentences >= 4 && !hasParagraphs {
      return true
    }

    // 4. Long run-on sentence lacking internal punctuation.
    let hasInternalStop = block.dropLast().contains(where: { ".!?".contains($0) })
    if wordCount >= 28 && !hasInternalStop {
      return true
    }

    return false
  }

  private static func containsPhrase(_ text: String, phrase: String) -> Bool {
    let escaped = NSRegularExpression.escapedPattern(for: phrase)
    return text.range(of: #"(?<![\p{L}\p{N}_])"# + escaped + #"(?![\p{L}\p{N}_])"#, options: .regularExpression) != nil
  }

  /// Runs Stages 1–3 on a transcript segment without Stage 4 cursor/single-sentence polish.
  func formatBody(
    _ trimmedRaw: String,
    priorContext initialContext: String?,
    style: StyleProfile,
    rules: [Rule],
    snippets: [VoiceSnippet],
    pauseMSAfterWord: [Int: Int] = [:],
    enableScratchThat: Bool = true,
    fastPathCleanBlocks: Bool = true
  ) async -> (text: String, stage2Text: String, stats: FormattedResult.Stats) {
    // Stage 1: Deterministic cleanup, commands, dictionary, snippets, numbers.
    let s1 = SpokenCommands.apply(
      trimmedRaw,
      rules: rules,
      snippets: snippets,
      enableScratchThat: enableScratchThat
    )
    let protectedTerms = Set(rules.map { $0.intended.lowercased() }.filter { !$0.isEmpty })

    if style.depth == .literal {
      return (s1.text, s1.text, FormattedResult.Stats())
    }

    // Stage 2: Span-safe sliding-window Edge + EnglishContext boundary repair + deterministic lists.
    let (stage2Raw, edgeStats) = await EdgeBoundaryPass.run(
      s1.text,
      protectedTerms: protectedTerms,
      pauseMSAfterWord: pauseMSAfterWord,
      context: context,
      voteProvider: edgeProvider
    )

    let stage2Text = style.autoLists
      ? SpokenCommands.formatSpokenEnumerations(stage2Raw)
      : stage2Raw

    // Stage 3: Chunked on-device LLM pass (with fast-path skip for clean blocks + per-chunk fallback).
    var stats = FormattedResult.Stats()
    stats.edgeJoins = edgeStats.joins
    stats.edgeStops = edgeStats.stops

    let blocks = LongFormChunker.chunk(stage2Text, pauseMSAfterWord: pauseMSAfterWord)
    stats.blocksTotal = blocks.count

    var formattedBlocks = [String]()
    var priorContext = initialContext

    for block in blocks {
      let shouldRunLLM = llmBackend.isAvailable
        && Self.shouldEscalateToLLM(block: block.text, style: style, fastPathCleanBlocks: fastPathCleanBlocks)

      if shouldRunLLM {
        let localPauseIndices = pauseMSAfterWord
          .filter { block.wordRange.contains($0.key) && $0.value >= 1200 }
          .map { $0.key - block.wordRange.lowerBound }
          .sorted()
        do {
          let candidate = try await llmBackend.format(
            block: block.text,
            priorContext: priorContext,
            style: style,
            pauseCuesWordIndices: localPauseIndices
          )
          switch FormattingGuard.validate(
            input: block.text,
            proposal: candidate,
            depth: style.depth,
            rules: rules,
            expandedSnippets: s1.expandedSnippets
          ) {
          case .accepted(let accepted):
            formattedBlocks.append(block.leadingSeparator + accepted)
            priorContext = LongFormChunker.tailContext(of: accepted)
            stats.blocksLLMFormatted += 1
          case .rejected:
            formattedBlocks.append(block.leadingSeparator + block.text)
            priorContext = LongFormChunker.tailContext(of: block.text)
            stats.blocksFallback += 1
          }
        } catch {
          formattedBlocks.append(block.leadingSeparator + block.text)
          priorContext = LongFormChunker.tailContext(of: block.text)
          stats.blocksFallback += 1
        }
      } else {
        formattedBlocks.append(block.leadingSeparator + block.text)
        priorContext = LongFormChunker.tailContext(of: block.text)
      }
    }

    return (formattedBlocks.joined(), stage2Text, stats)
  }

  /// Stage 4 deterministic polish: straight quotes, casual single-sentence trailing period,
  /// very-casual casing, mid-sentence lowercase, and cursor-aware leading space.
  static func applyStage4Polish(
    _ input: String,
    style: StyleProfile,
    cursor: CursorContext,
    protectedTerms: Set<String> = []
  ) -> String {
    var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return "" }

    // 1. Straight ASCII quotes & dashes in Code & Technical style.
    if style.straightQuotesOnly {
      text = text
        .replacingOccurrences(of: "“", with: "\"")
        .replacingOccurrences(of: "”", with: "\"")
        .replacingOccurrences(of: "‘", with: "'")
        .replacingOccurrences(of: "’", with: "'")
    }

    // 2. Casual / Very Casual single-sentence trailing period drop (keep ? and !, keep multi-sentence).
    let isSingleSentence = !text.contains("\n") && sentenceCount(text) <= 1
    if style.dropTrailingPeriodOnSingleSentence && isSingleSentence && text.hasSuffix(".")
      && !text.hasSuffix("...")
    {
      text.removeLast()
    }

    // 3. Very Casual leading lowercase on single short messages (preserve "I", acronyms, dictionary terms).
    if style.tone == .veryCasual && isSingleSentence {
      text = lowercaseLeadingWordIfSafe(text, protectedTerms: protectedTerms)
    }

    // 4. Cursor-aware mid-sentence casing & leading space.
    let before = cursor.beforeCursor
    if let lastBefore = before.last {
      let trimmedBefore = before.trimmingCharacters(in: .whitespaces)
      let afterSentenceEnd = trimmedBefore.isEmpty
        || trimmedBefore.last.map({ ".!?\n:".contains($0) }) == true
        || before.hasSuffix("\n")
      if !afterSentenceEnd && !text.hasPrefix("\n") && !text.hasPrefix("- ") {
        text = lowercaseLeadingWordIfSafe(text, protectedTerms: protectedTerms)
      }
      if !lastBefore.isWhitespace && !"([{\"'/`".contains(lastBefore) && !text.hasPrefix("\n") {
        text = " " + text
      }
    }

    return text
  }

  private static func sentenceCount(_ text: String) -> Int {
    let matches = text.matches(of: /[.!?]+(?:\s|$)/)
    return max(1, matches.count)
  }

  private static func lowercaseLeadingWordIfSafe(_ text: String, protectedTerms: Set<String>) -> String {
    guard let first = text.first, first.isUppercase else { return text }
    let firstWord = String(text.prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" }))
    guard !firstWord.isEmpty else { return text }
    let normalized = firstWord.lowercased().replacingOccurrences(of: "’", with: "'")
    // Protect pronoun "I" and contractions, acronyms ("API", "PR"), mixed case ("GitHub"), and dictionary terms.
    if ["i", "i'm", "i've", "i'll", "i'd"].contains(normalized) { return text }
    if firstWord.dropFirst().contains(where: \.isUppercase) { return text }
    if protectedTerms.contains(normalized) { return text }
    return first.lowercased() + text.dropFirst()
  }
}

/// Pipelined long-form formatter for Hands-Free sessions.
/// While the user is still speaking, completed ~180-word blocks followed by a pause are formatted
/// in the background so Stop-to-paste latency stays sub-second even on 10+ minute recordings.
actor IncrementalFormatter {
  private let pipeline: FormatterPipeline
  private let style: StyleProfile
  private let category: AppCategory
  private let rules: [Rule]
  private let snippets: [VoiceSnippet]
  private let enableScratchThat: Bool
  private let fastPathCleanBlocks: Bool

  private var rawSegments = [(text: String, trailingPauseMS: Int)]()
  private var formattedBlocks = [(text: String, paragraphBreakAfter: Bool)]()
  private var pendingText = ""
  private var pendingWords = 0
  private var lastTailContext: String?
  private var inFlightTask: Task<Void, Never>?

  init(
    pipeline: FormatterPipeline,
    style: StyleProfile,
    category: AppCategory,
    rules: [Rule],
    snippets: [VoiceSnippet],
    enableScratchThat: Bool = true,
    fastPathCleanBlocks: Bool = true
  ) {
    self.pipeline = pipeline
    self.style = style
    self.category = category
    self.rules = rules
    self.snippets = snippets
    self.enableScratchThat = enableScratchThat
    self.fastPathCleanBlocks = fastPathCleanBlocks
  }

  /// Feed a committed ASR chunk while recording continues.
  func appendSegment(_ text: String, trailingPauseMS: Int) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    rawSegments.append((trimmed, trailingPauseMS))
    if !pendingText.isEmpty { pendingText += " " }
    pendingText += trimmed
    pendingWords += trimmed.split(whereSeparator: \.isWhitespace).count

    // Pipeline background formatting much earlier (~55 words at pause/sentence end, or 100 words max)
    // so long runs finish formatting *while* the user is still speaking.
    let endsSentence = trimmed.last.map({ ".!?".contains($0) }) == true
    let hasLongPause = trailingPauseMS >= 1800
    if hasLongPause || (pendingWords >= 55 && (trailingPauseMS >= 600 || endsSentence)) || pendingWords >= 100 {
      let blockToFormat = pendingText
      pendingText = ""
      pendingWords = 0
      enqueueFormat(block: blockToFormat, appendParagraphBreak: hasLongPause)
    }
  }

  private var accumulatedStats = FormattedResult.Stats()

  private func enqueueFormat(block: String, appendParagraphBreak: Bool) {
    let previousTask = inFlightTask
    inFlightTask = Task {
      await previousTask?.value
      guard !Task.isCancelled else { return }
      let body = await pipeline.formatBody(
        block,
        priorContext: lastTailContext,
        style: style,
        rules: rules,
        snippets: snippets,
        enableScratchThat: enableScratchThat,
        fastPathCleanBlocks: fastPathCleanBlocks
      )
      guard !Task.isCancelled else { return }
      let text = body.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty {
        formattedBlocks.append((text, appendParagraphBreak && style.paragraphBreaks))
        lastTailContext = LongFormChunker.tailContext(of: text)
      }
      accumulatedStats.blocksTotal += body.stats.blocksTotal
      accumulatedStats.blocksLLMFormatted += body.stats.blocksLLMFormatted
      accumulatedStats.blocksFallback += body.stats.blocksFallback
      accumulatedStats.edgeJoins += body.stats.edgeJoins
      accumulatedStats.edgeStops += body.stats.edgeStops
    }
  }

  func cancel() {
    inFlightTask?.cancel()
    inFlightTask = nil
  }

  /// Finalize any remaining tail segment and apply Stage 4 cursor polish once.
  func finish(finalTail: String, cursor: CursorContext) async -> FormattedResult {
    let start = ProcessInfo.processInfo.systemUptime
    let tailTrimmed = finalTail.trimmingCharacters(in: .whitespacesAndNewlines)
    if !tailTrimmed.isEmpty {
      rawSegments.append((tailTrimmed, 0))
      if !pendingText.isEmpty { pendingText += " " }
      pendingText += tailTrimmed
    }

    await inFlightTask?.value
    inFlightTask = nil

    let rawJoined = rawSegments.map(\.text).joined(separator: " ")

    // If nothing was pre-formatted (typical short Hold recording), run full single pass directly.
    if formattedBlocks.isEmpty {
      return await pipeline.format(
        rawJoined,
        style: style,
        category: category,
        rules: rules,
        snippets: snippets,
        cursor: cursor,
        enableScratchThat: enableScratchThat,
        fastPathCleanBlocks: fastPathCleanBlocks
      )
    }

    // Assemble already-formatted blocks preserving intentional paragraph breaks between blocks.
    var combined = ""
    var endsWithParagraphBreak = false
    for block in formattedBlocks {
      if !combined.isEmpty {
        combined += endsWithParagraphBreak ? "\n\n" : " "
      }
      combined += block.text
      endsWithParagraphBreak = block.paragraphBreakAfter
    }

    var finalStats = accumulatedStats

    if !pendingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let tailBody = await pipeline.formatBody(
        pendingText,
        priorContext: lastTailContext,
        style: style,
        rules: rules,
        snippets: snippets,
        enableScratchThat: enableScratchThat,
        fastPathCleanBlocks: fastPathCleanBlocks
      )
      let tailFormatted = tailBody.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !tailFormatted.isEmpty {
        if !combined.isEmpty {
          combined += endsWithParagraphBreak ? "\n\n" : " "
        }
        combined += tailFormatted
      }
      finalStats.blocksTotal += tailBody.stats.blocksTotal
      finalStats.blocksLLMFormatted += tailBody.stats.blocksLLMFormatted
      finalStats.blocksFallback += tailBody.stats.blocksFallback
      finalStats.edgeJoins += tailBody.stats.edgeJoins
      finalStats.edgeStops += tailBody.stats.edgeStops
    }

    let protectedTerms = Set(rules.map { $0.intended.lowercased() }.filter { !$0.isEmpty })
    let polished = FormatterPipeline.applyStage4Polish(
      combined,
      style: style,
      cursor: cursor,
      protectedTerms: protectedTerms
    )
    finalStats.wordCount = polished.split(whereSeparator: \.isWhitespace).count
    finalStats.elapsedMS = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())

    return FormattedResult(
      rawText: rawJoined,
      stage2Text: combined,
      finalText: polished,
      category: category,
      style: style,
      stats: finalStats
    )
  }
}
