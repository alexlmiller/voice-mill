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
    var reachedDeadline = false
    var edgeJoins = 0
    var edgeStops = 0
    var elapsedMS = 0
  }
}

/// One optional AI wait per live dictation. Work done while recording is free.
/// The pipeline processes blocks serially, so only one request can be pending.
actor LiveFormattingBudget {
  private let limit: Duration?
  private var deadline: ContinuousClock.Instant?
  private var pending: AsyncStream<String>.Continuation?

  init(limit: Duration? = nil) { self.limit = limit }

  func startFinishing(text: String) {
    guard deadline == nil else { return }
    // Preserve useful semantic repairs while keeping ordinary punctuation responsive.
    let longForm = text.split(whereSeparator: \.isWhitespace).count >= FormatterPipeline.runOnWords
    let allowance = limit ?? (longForm || FormatterPipeline.hasCorrectionCue(text)
      ? .milliseconds(2400) : .milliseconds(650))
    let end = ContinuousClock.now + allowance
    deadline = end
    Task { [weak self] in
      try? await Task.sleep(until: end, clock: .continuous)
      await self?.pending?.finish()
    }
  }

  private var expired: Bool { deadline.map { .now >= $0 } ?? false }

  func run(_ operation: @escaping @Sendable () async throws -> String) async throws -> String {
    try Task.checkCancellation()
    guard !expired else { throw Timeout() }
    // A task group would still wait for an uncooperative model after cancellation.
    // Closing this one-shot stream releases the caller and ignores any late reply.
    let (stream, continuation) = AsyncStream<String>.makeStream()
    pending = continuation
    let work = Task.detached(priority: Task.currentPriority) {
      defer { continuation.finish() }
      guard !Task.isCancelled, let text = try? await operation() else { return }
      continuation.yield(text)
    }
    defer {
      work.cancel()
      continuation.finish()
      pending = nil
    }
    var iterator = stream.makeAsyncIterator()
    let reply = await iterator.next()
    try Task.checkCancellation()
    guard !expired else { throw Timeout() }
    guard let reply else { throw FormattingError.backendUnavailable }
    return reply
  }

  struct Timeout: Error {}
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
    fastPathCleanBlocks: Bool = true,
    liveBudget: LiveFormattingBudget? = nil
  ) async -> FormattedResult {
    let start = ProcessInfo.processInfo.systemUptime
    await liveBudget?.startFinishing(text: raw)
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
      fastPathCleanBlocks: fastPathCleanBlocks,
      liveBudget: liveBudget
    )

    let protectedTerms = Set(rules.map { $0.intended.lowercased() }.filter { !$0.isEmpty })
    let finalText = Self.applyStage4Polish(
      body.text,
      style: style,
      cursor: cursor,
      protectedTerms: protectedTerms,
      protectedPhrases: rules.map(\.intended) + snippets.map(\.expansion),
      context: context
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

    if hasCorrectionCue(block) { return true }

    // Require a pause for ambiguous fillers. "Do you know" and "what kind
    // of" are ordinary speech, whereas "we should, you know, go" is not.
    if block.contains(fillerCue) { return true }

    // Long unparagraphed block needing semantic topic-shift breaks.
    if style.paragraphBreaks && wordCount >= 65 && sentences >= 4 && !hasParagraphs {
      return true
    }

    // Preserve the semantic pass on long stretches without a sentence boundary.
    let hasInternalStop = block.dropLast().contains(where: { ".!?".contains($0) })
    if wordCount >= runOnWords && !hasInternalStop {
      return true
    }

    return false
  }

  static let runOnWords = 28

  // A pivot after a pause can be a revision. A modal question or a
  // sentence ending in "instead" alone does not revoke anything.
  static func hasCorrectionCue(_ text: String) -> Bool {
    text.contains(/(?i)\b(?:wait,? no|no,? wait|i mean|never mind|nevermind|or wait|actually|make that)\b/)
      || text.contains(/(?i)\b(?:\d+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|\w+day|today|tomorrow)\s+(?:make it|sorry)\s+\w/)
      || text.contains(/(?i)[,;.!?—-]\s*(?:sorry|rather|instead|make it)\b/)
  }

  private static var fillerCue: Regex<Substring> {
    /(?i)(?:\b(?:basically|literally)\b|(?:^|[,;—])\s*(?:you know|sort of|kind of|like)\s*[,;—])/
  }

  // For a self-contained final correction, avoid making the model regenerate
  // earlier sentences. Keep the whole block when paragraphing or earlier
  // repairs are needed, or the correction refers back across the boundary.
  static func correctionPrefix(_ block: String, style: StyleProfile) -> String {
    guard style.depth == .smartClean, hasCorrectionCue(block),
          !block.contains("\n"), block.split(whereSeparator: \.isWhitespace).count < 65,
          let stop = block.matches(of: /[.!?] +/).last else { return "" }
    let prefix = String(block[..<stop.range.upperBound])
    let tail = String(block[stop.range.upperBound...])
    guard prefix.split(whereSeparator: \.isWhitespace).count >= 12,
          !hasCorrectionCue(prefix), !prefix.contains(fillerCue),
          tail.contains(/(?i)\b(?:at|on|by|for|to)\s+\S+\s*,?\s+(?:actually|make it|make that|sorry|wait,? no)\b/)
    else { return "" }
    return prefix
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
    fastPathCleanBlocks: Bool = true,
    liveBudget: LiveFormattingBudget?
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

    let stage2Text = style.autoLists && style.depth != .smartClean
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
      var shouldRunLLM = !Task.isCancelled && !stats.reachedDeadline
        && Self.shouldEscalateToLLM(block: block.text, style: style, fastPathCleanBlocks: fastPathCleanBlocks)
        && (style.depth != .smartClean || (!SmartClean.hasRestart(block.text) && SpokenRepair.apply(block.text) == block.text))

      // On the fast path, avoid waiting for another layout proposal when
      // the local pass already found structure. Render after reassembly so
      // a closing thought in the next segment stays outside the list.
      if shouldRunLLM && fastPathCleanBlocks && style.depth == .smartClean {
        let preview = SmartClean.apply(block.text, lists: style.autoLists, paragraphs: style.paragraphBreaks)
        shouldRunLLM = !preview.contains("\n")
      }

      if shouldRunLLM {
        let prefix = liveBudget != nil && s1.expandedSnippets.isEmpty
          ? Self.correctionPrefix(block.text, style: style) : ""
        let input = String(block.text.dropFirst(prefix.count))
        let firstWord = block.wordRange.lowerBound + prefix.split(whereSeparator: \.isWhitespace).count
        let localPauseIndices = pauseMSAfterWord
          .filter { (firstWord..<block.wordRange.upperBound).contains($0.key) && $0.value >= 1200 }
          .map { $0.key - firstWord }
          .sorted()
        do {
          let request: @Sendable () async throws -> String = { [llmBackend, priorContext] in
            guard llmBackend.isAvailable else { throw FormattingError.backendUnavailable }
            return try await llmBackend.format(
              block: input, priorContext: prefix.isEmpty ? priorContext : nil, style: style,
              pauseCuesWordIndices: localPauseIndices)
          }
          let candidate: String
          if let liveBudget {
            candidate = try await liveBudget.run(request)
          } else {
            candidate = try await request()
          }
          switch FormattingGuard.validate(
            input: input,
            proposal: candidate,
            depth: style.depth,
            rules: rules,
            expandedSnippets: s1.expandedSnippets,
            context: context
          ) {
          case .accepted(let accepted):
            formattedBlocks.append(block.leadingSeparator + prefix + accepted)
            priorContext = LongFormChunker.tailContext(of: prefix + accepted)
            stats.blocksLLMFormatted += 1
          case .rejected:
            formattedBlocks.append(block.leadingSeparator + block.text)
            priorContext = LongFormChunker.tailContext(of: block.text)
            stats.blocksFallback += 1
          }
        } catch {
          if error is LiveFormattingBudget.Timeout { stats.reachedDeadline = true }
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
    protectedTerms: Set<String> = [],
    protectedPhrases: [String] = [],
    context: EnglishContext? = .bundled
  ) -> String {
    var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return "" }

    if style.depth == .smartClean {
      let candidate = SmartClean.apply(SpokenRepair.apply(text), lists: style.autoLists, paragraphs: style.paragraphBreaks)
      if !protectedPhrases.contains(where: { phrase in
        !phrase.isEmpty && text.contains(phrase) &&
          candidate.components(separatedBy: phrase).count < text.components(separatedBy: phrase).count
      }) { text = candidate }
    }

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
      text = lowercaseLeadingWordIfSafe(text, protectedTerms, protectedPhrases, context)
    }

    // 4. Cursor-aware mid-sentence casing & leading space.
    let before = cursor.beforeCursor
    if let lastBefore = before.last {
      let trimmedBefore = before.trimmingCharacters(in: .whitespaces)
      let afterSentenceEnd = trimmedBefore.isEmpty
        || trimmedBefore.last.map({ ".!?\n:".contains($0) }) == true
        || before.hasSuffix("\n")
      if !afterSentenceEnd && !text.hasPrefix("\n") && !text.hasPrefix("- ") {
        text = lowercaseLeadingWordIfSafe(text, protectedTerms, protectedPhrases, context)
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

  private static func lowercaseLeadingWordIfSafe(
    _ text: String, _ protectedTerms: Set<String>, _ phrases: [String], _ context: EnglishContext?
  ) -> String {
    guard let first = text.first, first.isUppercase else { return text }
    let firstWord = String(text.prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" }))
    guard !firstWord.isEmpty else { return text }
    let normalized = firstWord.lowercased().replacingOccurrences(of: "’", with: "'")
    let rest = text.dropFirst(firstWord.count)
    if let separator = rest.first, !separator.isWhitespace {
      guard ".,!?;:".contains(separator), rest.dropFirst().first?.isWhitespace != false else { return text }
    }
    guard !protectedTerms.contains(normalized), !phrases.contains(where: { phrase in
      guard !phrase.isEmpty, text.hasPrefix(phrase) else { return false }
      let suffix = text.dropFirst(phrase.count)
      guard let next = suffix.first else { return true }
      return next.isWhitespace || (".,!?;:".contains(next) && suffix.dropFirst().first?.isWhitespace != false)
    }) else { return text }
    let next = rest.drop(while: \.isWhitespace).prefix(while: \.isLetter)
    guard DictationCase.mayLower(firstWord, next: String(next), context: context) else { return text }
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
  private let liveBudget: LiveFormattingBudget?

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
    fastPathCleanBlocks: Bool = true,
    budget: LiveFormattingBudget = LiveFormattingBudget()
  ) {
    self.liveBudget = fastPathCleanBlocks ? budget : nil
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
    // Start the semantic pass on a complete, eligible sentence while the
    // next audio chunk is recording, without splitting at arbitrary words.
    let readyForModel = endsSentence && pendingWords >= FormatterPipeline.runOnWords
      && fastPathCleanBlocks && FormatterPipeline.shouldEscalateToLLM(
        block: pendingText, style: style, fastPathCleanBlocks: true)
    if readyForModel || hasLongPause || (pendingWords >= 55 && (trailingPauseMS >= 600 || endsSentence)) || pendingWords >= 100 {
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
      await Self.waitForBlock(previousTask)
      guard !Task.isCancelled else { return }
      let body = await pipeline.formatBody(
        block,
        priorContext: lastTailContext,
        style: style,
        rules: rules,
        snippets: snippets,
        enableScratchThat: enableScratchThat,
        fastPathCleanBlocks: fastPathCleanBlocks,
        liveBudget: liveBudget
      )
      guard !Task.isCancelled else { return }
      let text = body.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty {
        formattedBlocks.append((text, appendParagraphBreak && style.paragraphBreaks))
        lastTailContext = LongFormChunker.tailContext(of: text)
      }
      if body.stats.reachedDeadline { accumulatedStats.reachedDeadline = true }
      accumulatedStats.blocksTotal += body.stats.blocksTotal
      accumulatedStats.blocksLLMFormatted += body.stats.blocksLLMFormatted
      accumulatedStats.blocksFallback += body.stats.blocksFallback
      accumulatedStats.edgeJoins += body.stats.edgeJoins
      accumulatedStats.edgeStops += body.stats.edgeStops
    }
  }

  // Propagate cancellation up the chain, including the block currently generating.
  private static func waitForBlock(_ task: Task<Void, Never>?) async {
    await withTaskCancellationHandler {
      await task?.value
    } onCancel: {
      task?.cancel()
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

    let rawJoined = rawSegments.map(\.text).joined(separator: " ")
    await liveBudget?.startFinishing(text: rawJoined)
    // A spoken undo may revoke a sentence already formatted in the background.
    // Replay the original segments together, sharing the existing deadline.
    let replay = enableScratchThat && rawJoined.contains(/(?i)\bscratch[ \t]+that\b/)
    if replay { inFlightTask?.cancel() }
    await Self.waitForBlock(inFlightTask)
    inFlightTask = nil

    // If nothing was pre-formatted (typical short Hold recording), run full single pass directly.
    if replay || formattedBlocks.isEmpty {
      return await pipeline.format(
        rawJoined,
        style: style,
        category: category,
        rules: rules,
        snippets: snippets,
        cursor: cursor,
        enableScratchThat: enableScratchThat,
        fastPathCleanBlocks: fastPathCleanBlocks,
        liveBudget: liveBudget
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
        fastPathCleanBlocks: fastPathCleanBlocks,
        liveBudget: liveBudget
      )
      let tailFormatted = tailBody.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !tailFormatted.isEmpty {
        if !combined.isEmpty {
          combined += endsWithParagraphBreak ? "\n\n" : " "
        }
        combined += tailFormatted
      }
      if tailBody.stats.reachedDeadline { finalStats.reachedDeadline = true }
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
      protectedTerms: protectedTerms,
      protectedPhrases: rules.map(\.intended) + snippets.map(\.expansion),
      context: pipeline.context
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
