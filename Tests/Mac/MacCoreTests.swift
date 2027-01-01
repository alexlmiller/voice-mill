import Foundation

var failures = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
  if !condition() {
    fputs("FAIL [line \(line)]: \(message)\n", stderr)
    failures += 1
  }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", line: Int = #line) {
  if actual != expected {
    fputs("FAIL [line \(line)]: \(message)\n  actual:   \(actual)\n  expected: \(expected)\n", stderr)
    failures += 1
  }
}

struct MockLLMBackend: TextFormatterBackend {
  let name = "MockLLM"
  var isAvailable: Bool = true
  var responder: @Sendable (String, String?, StyleProfile) throws -> String

  func format(
    block: String,
    priorContext: String?,
    style: StyleProfile,
    pauseCuesWordIndices: [Int]
  ) async throws -> String {
    try responder(block, priorContext, style)
  }
}

func runHotkeyTests() {
  // 1. Push-to-Talk Hold
  do {
    var fsm = HotkeyStateMachine(config: HotkeyConfig(binding: .rightOption, holdThresholdMS: 250, doubleTapWindowMS: 300))
    expectEqual(fsm.handle(.hotkeyDown), [.startCapture(handsFree: false), .scheduleHoldTimer(ms: 250)], "hold down")
    expectEqual(fsm.state, .armedHold)
    expectEqual(fsm.handle(.holdTimerFired), [.promoteToHolding], "hold threshold")
    expectEqual(fsm.state, .holding)
    expectEqual(fsm.handle(.hotkeyUp), [.cancelTimers, .stopAndTranscribe], "hold release")
    expectEqual(fsm.state, .idle)
  }

  // 2. Double-Tap -> Hands-Free -> Clean Tap Stop
  do {
    var fsm = HotkeyStateMachine(config: HotkeyConfig(binding: .rightOption))
    _ = fsm.handle(.hotkeyDown)
    expectEqual(fsm.handle(.hotkeyUp), [.cancelTimers, .scheduleDoubleTapTimer(ms: 300)], "quick release")
    expectEqual(fsm.state, .awaitingSecondTap)
    expectEqual(fsm.handle(.hotkeyDown), [.cancelTimers, .promoteToHandsFree], "double tap locks hands-free")
    expectEqual(fsm.state, .handsFree)
    // Release of second tap does NOT stop hands-free.
    expectEqual(fsm.handle(.hotkeyUp), [], "release of 2nd tap stays hands-free")
    expectEqual(fsm.state, .handsFree)
    // Pressing another shortcut using Right Option while speaking does NOT stop hands-free!
    expectEqual(fsm.handle(.hotkeyDown), [], "modifier down arms stop")
    expectEqual(fsm.state, .handsFreeStopArmed)
    expectEqual(fsm.handle(.otherKeyDown), [], "other key disarms stop")
    expectEqual(fsm.state, .handsFree)
    expectEqual(fsm.handle(.hotkeyUp), [], "releasing after chord stays hands-free")
    // Clean single tap stops hands-free.
    expectEqual(fsm.handle(.hotkeyDown), [], "clean tap down")
    expectEqual(fsm.handle(.hotkeyUp), [.cancelTimers, .stopAndTranscribe], "clean tap up stops")
    expectEqual(fsm.state, .idle)
  }

  // 3. Accidental Single Quick Tap Discarded Silently
  do {
    var fsm = HotkeyStateMachine(config: HotkeyConfig(binding: .rightOption))
    _ = fsm.handle(.hotkeyDown)
    _ = fsm.handle(.hotkeyUp)
    expectEqual(fsm.handle(.doubleTapTimerFired), [.discardSilent], "single tap expires silently")
    expectEqual(fsm.state, .idle)
  }

  // 4. Modifier Shortcut Rejection (Right Option + Left Arrow)
  do {
    var fsm = HotkeyStateMachine(config: HotkeyConfig(binding: .rightOption))
    _ = fsm.handle(.hotkeyDown)
    expectEqual(fsm.handle(.otherKeyDown), [.cancelTimers, .discardSilent], "shortcut cancels armed hold")
    expectEqual(fsm.state, .chordConsumed)
    expectEqual(fsm.handle(.hotkeyUp), [], "release after shortcut returns idle")
    expectEqual(fsm.state, .idle)
  }

  // 5. Key Combo Stops Hands-Free Immediately on Key Down
  do {
    var fsm = HotkeyStateMachine(config: HotkeyConfig(binding: .optionSpace))
    _ = fsm.handle(.hotkeyDown)
    _ = fsm.handle(.hotkeyUp)
    _ = fsm.handle(.hotkeyDown)
    expectEqual(fsm.state, .handsFree)
    _ = fsm.handle(.hotkeyUp)
    expectEqual(fsm.handle(.hotkeyDown), [.cancelTimers, .stopAndTranscribe], "combo stops on down")
    expectEqual(fsm.state, .idle)
  }

  // 6. Escape Cancel
  do {
    var fsm = HotkeyStateMachine(config: HotkeyConfig(binding: .rightOption, escapeToCancel: true))
    _ = fsm.handle(.externalStartHandsFree)
    expectEqual(fsm.handle(.escapeDown), [.cancelTimers, .cancelRecording], "escape cancels hands-free")
    expectEqual(fsm.state, .idle)
  }
}

func runSegmenterTests() {
  // 1. Speech detection + pause-based chunk cut between 8s and 14.5s
  do {
    var seg = IncrementalSegmenter(minChunkSeconds: 8.0, maxChunkSeconds: 14.5, minPauseToCutMS: 250, maxDurationSeconds: 1200)
    let speech9s = [Float](repeating: 0.08, count: 9 * 16_000)
    let silence400ms = [Float](repeating: 0.0, count: 6_400)
    let r1 = seg.append(speech9s)
    expect(seg.hasDetectedSpeech, "should detect audible speech")
    expectEqual(r1.sealed.count, 0, "no cut during continuous speech below ceiling")
    let r2 = seg.append(silence400ms)
    expectEqual(r2.sealed.count, 1, "should seal 1 chunk after 400ms pause past 8s")
    expect(r2.sealed[0].trailingPauseMS >= 250, "should record trailing pause duration")
    let tail = seg.finish()
    let totalSealed = r2.sealed[0].samples.count + (tail?.samples.count ?? 0)
    expectEqual(totalSealed, speech9s.count + silence400ms.count, "zero samples dropped across cut + finish")
  }

  // 2. Nonstop 30s speech seals cleanly at <=14.5s ceiling with zero dropped samples
  do {
    var seg = IncrementalSegmenter(minChunkSeconds: 8.0, maxChunkSeconds: 14.5, minPauseToCutMS: 250, maxDurationSeconds: 1200)
    let block = [Float](repeating: 0.05, count: 16_000) // 1s
    var sealedSamples = 0
    var chunkCount = 0
    for _ in 0..<30 {
      let res = seg.append(block)
      for c in res.sealed {
        expect(c.samples.count <= Int(14.5 * 16_000), "chunk must stay within Parakeet 14.5s window")
        sealedSamples += c.samples.count
        chunkCount += 1
      }
    }
    if let tail = seg.finish() { sealedSamples += tail.samples.count }
    expect(chunkCount >= 2, "30s nonstop speech should seal at least 2 chunks")
    expectEqual(sealedSamples, 30 * 16_000, "all 30s of samples preserved")
  }

  // 3. Safety max duration cap
  do {
    var seg = IncrementalSegmenter(minChunkSeconds: 8.0, maxChunkSeconds: 14.5, minPauseToCutMS: 250, maxDurationSeconds: 20)
    let res = seg.append([Float](repeating: 0.02, count: 25 * 16_000))
    expect(res.reachedMaxDuration, "exceeding maxDurationSeconds must flag reachedMaxDuration")
  }
}

func runSpokenCommandsAndSpanProtectorTests() {
  // 1. Scratch that removes previous clause, respects literal quote
  let s1 = SpokenCommands.apply("Send it to Bob scratch that send it to Alice.", rules: [])
  expectEqual(s1.text, "Send it to Alice.", "scratch that should drop earlier clause")

  // Accidental word stutters collapse while valid English doubles survive
  let stutter = SpokenCommands.apply("We we should ship the the build today.", rules: [])
  expectEqual(stutter.text, "We should ship the build today.", "accidental stutters collapse")
  let validDouble = SpokenCommands.apply("I knew that that had had an effect.", rules: [])
  expectEqual(validDouble.text, "I knew that that had had an effect.", "legitimate doubles preserved")

  let sLiteral = SpokenCommands.apply("You can say scratch that to cancel.", rules: [])
  expect(sLiteral.text.contains("scratch that"), "literal mention of scratch that must stay literal")

  // 2. Bullet points & punctuation commands
  let bullets = SpokenCommands.apply("Action items bullet point update docs next bullet ship build", rules: [])
  expect(bullets.text.contains("\n- Update docs\n- Ship build"), "bullet commands should format list: got \(bullets.text)")

  let punct = SpokenCommands.apply("Are you ready question mark Yes exclamation point", rules: [])
  expectEqual(punct.text, "Are you ready? Yes!", "spoken question/exclamation marks")

  let literalQ = SpokenCommands.apply("Add a question mark at the end.", rules: [])
  expectEqual(literalQ.text, "Add a question mark at the end.", "literal 'a question mark' stays literal")

  // 3. Snippets expansion (longest trigger first)
  let snippets = [
    VoiceSnippet(trigger: "my link", expansion: "https://example.com/short"),
    VoiceSnippet(trigger: "my calendar link", expansion: "https://cal.example.com/team/sync"),
  ]
  let expanded = SpokenCommands.apply("Book time via my calendar link please.", rules: [], snippets: snippets)
  expectEqual(expanded.text, "Book time via https://cal.example.com/team/sync please.", "longest snippet trigger wins")
  expectEqual(expanded.expandedSnippets, ["https://cal.example.com/team/sync"])

  // 4. Spoken enumerations
  let enumText = SpokenCommands.formatSpokenEnumerations(
    "Here is the plan. First, build the parser. Second, add tests. Third, ship it."
  )
  expect(enumText.contains("1. Build the parser.\n2. Add tests.\n3. Ship it."), "spoken enumeration -> numbered list: \(enumText)")

  // 5. SpanProtector roundtrip preserves URLs, numbers, code identifiers, and mixed case verbatim
  let techText = "Check https://example.com/pr/42 on macOS with --strict-mode and run_tests at 99.5%."
  let masked = SpanProtector.maskBlock(techText)
  expectEqual(SpanProtector.render(masked), techText, "SpanProtector render must be bit-exact roundtrip")
  expect(masked.allSatisfy { $0.modelWord.allSatisfy { $0.isLetter || $0 == "'" || $0 == "’" } }, "model words must be plain alpha")
}

func runFormattingPipelineTests() async {
  let contextURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    .appendingPathComponent("English/context_model.bin")
  let context = (try? Data(contentsOf: contextURL)).flatMap { EnglishContext(data: $0) }
  expect(context != nil, "expected English/context_model.bin to load")

  // 1. Stage 2 EdgeBoundaryPass repairs pause false period even with URLs & numbers nearby!
  let falseStopInput = "Check https://example.com/pr/42 because they had the other. Things we needed on the shelf."
  let (repaired, stats) = await EdgeBoundaryPass.run(
    falseStopInput,
    context: context,
    voteProvider: { words in
      var marks = Array(repeating: "", count: words.count)
      if !marks.isEmpty { marks[marks.count - 1] = "." }
      return marks
    }
  )
  expectEqual(
    repaired,
    "Check https://example.com/pr/42 because they had the other things we needed on the shelf.",
    "Stage 2 should join false period while keeping URL intact"
  )
  expectEqual(stats.joins, 1, "expected 1 join")

  let repeated = "We could use a car. A car would let us explore."
  let (separate, _) = await EdgeBoundaryPass.run(
    repeated, context: context, voteProvider: { words in Array(repeating: "", count: words.count) })
  expectEqual(separate, repeated, "Keep repeated subjects separate")

  // 2. Long pause (>1800ms) vetoes false-period join and inserts paragraph break
  let (keptWithLongPause, _) = await EdgeBoundaryPass.run(
    "They had the other. Things we needed on the shelf.",
    pauseMSAfterWord: [3: 2200],
    context: context,
    voteProvider: { words in Array(repeating: "", count: words.count) }
  )
  expectEqual(
    keptWithLongPause,
    "They had the other.\n\nThings we needed on the shelf.",
    "long pause >= 1800ms vetoes join and breaks paragraph at sentence end"
  )

  // 3. Sliding window over >200 words works cleanly
  let longParagraph = (0..<220).map { "word\($0)" }.joined(separator: " ") + "."
  let (longOut, longStats) = await EdgeBoundaryPass.run(
    longParagraph,
    context: context,
    voteProvider: { words in Array(repeating: "", count: words.count) }
  )
  expect(longStats.windows >= 2, "expected multiple sliding windows for 220 words")
  expectEqual(longOut, longParagraph, "220-word sliding window preserved all tokens")

  // 4. LongFormChunker splits 450 words cleanly into ~180-word blocks at sentence boundaries
  let sentence = "This is a complete test sentence with ten words total."
  let essay = Array(repeating: sentence, count: 45).joined(separator: " ") // 450 words
  let blocks = LongFormChunker.chunk(essay)
  expect(blocks.count >= 2 && blocks.count <= 4, "450 words should chunk into 2-4 blocks, got \(blocks.count)")
  for block in blocks {
    expect(block.text.hasSuffix("."), "blocks should split at sentence ends")
  }

  // 5. FormattingGuard: Smart Clean vs Faithful vs Safety Rejections
  do {
    // Accepts valid self-correction in Smart Clean
    let v1 = FormattingGuard.validate(
      input: "Let's meet at 3, actually make it 4 tomorrow.",
      proposal: "Let's meet at 4 tomorrow.",
      depth: .smartClean,
      rules: [],
      expandedSnippets: []
    )
    expectEqual(v1, .accepted("Let's meet at 4 tomorrow."), "Smart Clean accepts self-correction")

    // Rejects assistant chatter
    let v2 = FormattingGuard.validate(
      input: "Should we launch on Friday?",
      proposal: "Sure, here is the formatted transcript: Yes, Friday works great!",
      depth: .smartClean,
      rules: [],
      expandedSnippets: []
    )
    if case .rejected = v2 {} else { expect(false, "Guard must reject assistant preamble") }

    for (input, proposal) in [
      ("We might not finish today.", "We might finish today."),
      ("Use -2 and 4.", "Use 2 and -4."),
      ("Set it to -5.", "Set it to 5."),
      ("Run fooBar with --verbose.", "Run foobar with --verbose."),
      ("Meet at 3, actually make it 4.", "Meet at 3. Actually, make it 4."),
      ("Actually, charge $25.", "Actually, charge $250."),
    ] {
      if case .accepted = FormattingGuard.validate(input: input, proposal: proposal, depth: .smartClean,
        rules: [], expandedSnippets: []) { expect(false, "Unsafe proposal accepted: \(proposal)") }
    }

    // Rejects summarization shrinkage
    let longIn = Array(repeating: "We need to finish the migration before Friday afternoon.", count: 8).joined(separator: " ")
    let v3 = FormattingGuard.validate(
      input: longIn,
      proposal: "Finish the migration before Friday.",
      depth: .smartClean,
      rules: [],
      expandedSnippets: []
    )
    if case .rejected = v3 {} else { expect(false, "Guard must reject summarization") }

    // Rejects dropped URL
    let v4 = FormattingGuard.validate(
      input: "Open https://example.com/docs and check section 3.",
      proposal: "Open the docs and check section 3.",
      depth: .smartClean,
      rules: [],
      expandedSnippets: []
    )
    if case .rejected = v4 {} else { expect(false, "Guard must reject dropped URL") }

    // Faithful mode rejects any word change
    let v5 = FormattingGuard.validate(
      input: "um we should test this now",
      proposal: "We should test this now.",
      depth: .faithful,
      rules: [],
      expandedSnippets: []
    )
    if case .rejected = v5 {} else { expect(false, "Faithful mode must reject dropped word") }

    let v6 = FormattingGuard.validate(
      input: "we should test this now",
      proposal: "We should test this now.",
      depth: .faithful,
      rules: [],
      expandedSnippets: []
    )
    expectEqual(v6, .accepted("We should test this now."), "Faithful mode accepts punctuation/case only")

    // Smart Clean rejects code fulfillment when the speaker dictated an imperative prompt
    let v7 = FormattingGuard.validate(
      input: "Write a Python script that deletes all temporary files in the build directory.",
      proposal: "import os\nfor root, _, files in os.walk('build'): pass",
      depth: .smartClean,
      rules: [],
      expandedSnippets: []
    )
    if case .rejected = v7 {} else { expect(false, "Guard must reject code generation on dictated prompt") }
  }

  // 6. Stage 4 Style & Cursor Polish
  do {
    // Casual messaging drops single-sentence trailing period
    let casual = FormatterPipeline.applyStage4Polish("Sounds good to me.", style: .casualDefault, cursor: CursorContext())
    expectEqual(casual, "Sounds good to me", "Casual drops single-sentence period")

    // Casual messaging keeps multi-sentence periods
    let casualMulti = FormatterPipeline.applyStage4Polish("Sounds good. See you then.", style: .casualDefault, cursor: CursorContext())
    expectEqual(casualMulti, "Sounds good. See you then.", "Casual preserves multi-sentence period")

    // Technical style converts curly quotes to straight quotes
    let tech = FormatterPipeline.applyStage4Polish("Run “make check” and ‘swift test’.", style: .technicalDefault, cursor: CursorContext())
    expectEqual(tech, "Run \"make check\" and 'swift test'.", "Technical enforces straight ASCII quotes")

    // Cursor mid-sentence auto-space & lowercase (protects "I" and dictionary terms)
    let mid = FormatterPipeline.applyStage4Polish(
      "Because we shipped it.",
      style: .formalDefault,
      cursor: CursorContext(beforeCursor: "I am happy")
    )
    expectEqual(mid, " because we shipped it.", "Mid-sentence prepends space and lowercases")

    let midI = FormatterPipeline.applyStage4Polish(
      "I think it works.",
      style: .formalDefault,
      cursor: CursorContext(beforeCursor: "Yes,")
    )
    expectEqual(midI, " I think it works.", "Mid-sentence preserves pronoun I")
  }

  // 7. AppStyleRouter category mapping
  do {
    let config = StyleConfiguration()
    expectEqual(AppStyleRouter.resolve(bundleID: "com.tinyspeck.slackmacgap", config: config).category, .messaging)
    expectEqual(AppStyleRouter.resolve(bundleID: "com.mitchellh.ghostty", config: config).category, .codeAndAI)
    expectEqual(AppStyleRouter.resolve(bundleID: "com.apple.mail", config: config).category, .emailAndDocs)
    expectEqual(AppStyleRouter.resolve(bundleID: "com.apple.dt.Xcode", config: config).profile.straightQuotesOnly, true)
  }

  // 8. IncrementalFormatter pipelines multi-block long-form text and applies Stage 4 once
  do {
    let mockBackend = MockLLMBackend { block, _, _ in block }
    let pipeline = FormatterPipeline(
      edgeProvider: { _ in nil },
      llmBackend: mockBackend,
      context: context
    )
    let inc = IncrementalFormatter(
      pipeline: pipeline,
      style: .casualDefault,
      category: .messaging,
      rules: [Rule(heard: "voice mill", intended: "Voice Mill")],
      snippets: []
    )
    let chunk1 = Array(repeating: "We are testing voice mill for long writing sessions.", count: 22).joined(separator: " ")
    await inc.appendSegment(chunk1, trailingPauseMS: 2000)
    let result = await inc.finish(finalTail: "And this is the closing thought.", cursor: CursorContext())
    expect(result.finalText.contains("Voice Mill"), "IncrementalFormatter applies dictionary rules")
    expect(result.finalText.contains("\n\n"), "Long pause >=1800ms inserts paragraph break")
    expect(result.finalText.hasSuffix("And this is the closing thought."), "Multi-sentence casual output keeps final period")
  }

  // 9. Smart fast-path gating skips slow LLM on clean short phrases, escalates on self-corrections & long monologues
  do {
    expect(
      !FormatterPipeline.shouldEscalateToLLM(
        block: "Can you send me the link to the PR when it's ready?",
        style: .formalDefault,
        fastPathCleanBlocks: true
      ),
      "Clean short question must stay on fast path"
    )
    expect(
      FormatterPipeline.shouldEscalateToLLM(
        block: "Let's meet tomorrow at 2, actually make it 3:30.",
        style: .formalDefault,
        fastPathCleanBlocks: true
      ),
      "Spoken self-correction must escalate to LLM"
    )
    expect(
      FormatterPipeline.shouldEscalateToLLM(
        block: "So we should, you know, check the logs before deploying.",
        style: .formalDefault,
        fastPathCleanBlocks: true
      ),
      "Conversational filler must escalate to LLM"
    )
    let longMonologue = Array(repeating: "This is a clean sentence with ten distinct words total.", count: 8).joined(separator: " ")
    expect(
      FormatterPipeline.shouldEscalateToLLM(
        block: longMonologue,
        style: .formalDefault,
        fastPathCleanBlocks: true
      ),
      "Long unparagraphed monologue (>=65 words, >=4 sentences) must escalate for topic paragraphing"
    )
    expect(
      FormatterPipeline.shouldEscalateToLLM(
        block: "Can you send me the link?",
        style: .formalDefault,
        fastPathCleanBlocks: false
      ),
      "Disabling fast path forces LLM on >=4-word blocks"
    )
  }
}

// Deliberately ignore cancellation until released. Stop must never have to wait
// for the model service to acknowledge cancellation or deliver a late response.
private actor DelayedModel: TextFormatterBackend {
  nonisolated let name = "Delayed"
  nonisolated let isAvailable = true
  private(set) var calls = 0
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var released = false

  func format(block: String, priorContext: String?, style: StyleProfile,
              pauseCuesWordIndices: [Int]) async throws -> String {
    calls += 1
    if !released { await withCheckedContinuation { waiting.append($0) } }
    return block
  }

  func release() {
    released = true
    for reply in waiting { reply.resume() }
    waiting.removeAll()
  }
}

func runLiveFormatTests() async {
  for phrase in [
    "Can we meet tomorrow instead?", "Do you know the answer?", "What kind of soup is that?",
    "Would you rather go on Monday?", "I'm sorry for the delay.", "Can we make it on time?",
  ] {
    expect(!FormatterPipeline.shouldEscalateToLLM(
      block: phrase, style: .formalDefault, fastPathCleanBlocks: true), phrase)
  }
  for phrase in ["Meet at 3 make it 4", "Friday sorry Saturday", "Meet at three, make it four.", "Friday, sorry, Saturday.", "Wait, no, tomorrow."] {
    expect(FormatterPipeline.hasCorrectionCue(phrase), phrase)
  }
  expectEqual(FormattingGuard.validate(input: "Meet at 3, wait, no, 4.", proposal: "Meet at 4.",
    depth: .smartClean, rules: [], expandedSnippets: []), .accepted("Meet at 4."), "Punctuated correction")
  let prefix = "We have finished the first draft and will send it to the team for review. "
  let correction = "Meet me at three, actually make it four."
  expectEqual(FormatterPipeline.correctionPrefix(prefix + correction, style: .formalDefault), prefix,
              "Keep clean sentences out of the model request")
  for text in [prefix + "Actually make it four.", "Actually, " + prefix + correction,
               String(repeating: prefix, count: 5) + correction] {
    expectEqual(FormatterPipeline.correctionPrefix(text, style: .formalDefault), "", "Needs full context")
  }
  let model = DelayedModel()
  let pipeline = FormatterPipeline(edgeProvider: { _ in nil }, llmBackend: model, context: nil)
  let longSentence = "I checked the schedule this morning and we have a few more days to finish the report so please take a look at the first section when you get back from lunch."
  let early = IncrementalFormatter(
    pipeline: pipeline, style: .formalDefault, category: .other, rules: [], snippets: [])
  await early.appendSegment(longSentence, trailingPauseMS: 250)
  let earlyLimit = ContinuousClock.now + .seconds(2)
  while await model.calls == 0 && ContinuousClock.now < earlyLimit { await Task.yield() }
  let beforeStop = await model.calls
  expectEqual(beforeStop, 1, "Complete run-on starts formatting before Stop")
  await model.release()
  let finished = await early.finish(finalTail: "Thanks.", cursor: CursorContext())
  expectEqual(finished.finalText, longSentence + " Thanks.", "Early pass preserves the tail")

  let list = IncrementalFormatter(
    pipeline: pipeline, style: .formalDefault, category: .other, rules: [], snippets: [])
  await list.appendSegment("First, dry it. Second, paint it. Third, seal it.", trailingPauseMS: 2000)
  let listed = await list.finish(finalTail: "Thanks.", cursor: CursorContext())
  expectEqual(listed.finalText, "1. Dry it.\n2. Paint it.\n3. Seal it.\n\nThanks.", "List before long pause")

  let undo = IncrementalFormatter(
    pipeline: pipeline, style: .formalDefault, category: .other, rules: [], snippets: [])
  await undo.appendSegment(longSentence, trailingPauseMS: 250)
  let revised = await undo.finish(finalTail: "Scratch that. Use Friday.", cursor: CursorContext())
  expectEqual(revised.finalText, "Use Friday.", "Spoken undo can revoke a preformatted sentence")

  let stalled = DelayedModel()
  let slowPipeline = FormatterPipeline(edgeProvider: { _ in nil }, llmBackend: stalled, context: nil)
  let first = "Actually, schedule voice mill for tomorrow."
  let second = "Actually, make that Friday."
  let tail = "We should, you know, bring coffee."
  let inc = IncrementalFormatter(
    pipeline: slowPipeline, style: .formalDefault, category: .other,
    rules: [Rule(heard: "voice mill", intended: "Voice Mill")], snippets: [],
    budget: LiveFormattingBudget(limit: .milliseconds(60)))
  // Bound the test itself if the production deadline regresses.
  let watchdog = Task {
    try? await Task.sleep(for: .seconds(3))
    await stalled.release()
  }
  await inc.appendSegment(first, trailingPauseMS: 2000)
  let startDeadline = ContinuousClock.now + .seconds(2)
  while await stalled.calls == 0 && ContinuousClock.now < startDeadline { await Task.yield() }
  let started = await stalled.calls
  expectEqual(started, 1, "Background formatting started before Stop")
  await inc.appendSegment(second, trailingPauseMS: 2000)
  let result = await inc.finish(finalTail: tail, cursor: CursorContext())
  let calls = await stalled.calls
  await stalled.release()
  watchdog.cancel()
  expect(result.stats.reachedDeadline && result.stats.elapsedMS < 1500,
         "Stop must release an in-flight noncooperative model")
  expectEqual(calls, 1, "Queued blocks and the tail share one deadline")
  expectEqual(result.finalText, "Actually, schedule Voice Mill for tomorrow.\n\n" + second + "\n\n" + tail,
              "Timeout retains dictionary edits, paragraph boundaries and tail")
  let expired = await pipeline.format(
    first + "\n\n" + second, style: .formalDefault, liveBudget: LiveFormattingBudget(limit: .zero))
  expect(expired.stats.reachedDeadline && expired.stats.blocksLLMFormatted == 0,
         "No model request after the deadline")
  let tasks = "First, check the supply closet. Second, make sure we have the new brushes, you know, for painting. Third, return the tools."
  let fastList = await pipeline.format(tasks, style: .formalDefault, liveBudget: LiveFormattingBudget(limit: .zero))
  expect(fastList.finalText.contains("\n2. Make sure") && !fastList.stats.reachedDeadline,
         "Fast Smart Clean should not wait on the model for clear lists")
  let full = await pipeline.format("This is already clean.", style: .formalDefault, fastPathCleanBlocks: false)
  expectEqual(full.stats.blocksLLMFormatted, 1, "Full formatting still runs")
  let fast = await pipeline.format(second, style: .formalDefault, liveBudget: LiveFormattingBudget())
  expectEqual(fast.stats.blocksLLMFormatted, 1, "Prompt response accepted within budget")
}

func runHistoryAndStatsTests() {
  let now = Date()
  let recent = TranscriptEntry(
    createdAt: now.addingTimeInterval(-3600),
    durationSeconds: 10,
    wordCount: 25,
    rawText: "raw",
    formattedText: "formatted",
    category: .other,
    style: .formalDefault,
    engineName: "Parakeet",
    formattingMS: 120
  )
  let expired = TranscriptEntry(
    createdAt: now.addingTimeInterval(-9 * 24 * 3600),
    durationSeconds: 10,
    wordCount: 25,
    rawText: "old",
    formattedText: "old",
    category: .other,
    style: .formalDefault,
    engineName: "Parakeet",
    formattingMS: 120
  )
  let pruned = TranscriptHistoryStore.prune([recent, expired], retention: .sevenDays, now: now)
  expectEqual(pruned.count, 1, "7-day retention must prune 9-day-old entry")
  expectEqual(TranscriptHistoryStore.prune([recent], retention: .off, now: now).count, 0, "off retention returns empty")

  var stats = LocalUsageStats()
  stats.record(words: 150, durationSeconds: 60, now: now)
  expectEqual(stats.averageWPM, 150, "150 words in 60s = 150 WPM")
  expectEqual(stats.todayWords, 150)
  expectEqual(stats.estimatedMinutesSaved, 2, "150 words at 45 WPM typing = 3.33m - 1m speaking ≈ 2 min saved")

  // Verify existing preferences.json without newer optional fields decodes cleanly.
  let legacyJSON = Data("""
    {"completedOnboarding":true,"enableScratchThat":true,"historyRetention":"sevenDays","hotkey":{"binding":{"singleModifier":{"keyCode":61,"modifier":"option"}},"doubleTapWindowMS":300,"escapeToCancel":true,"holdThresholdMS":250},"idleUnloadMinutes":15,"maxHandsFreeMinutes":20,"pillAnchor":"bottomCenter","pillVisibility":"alwaysSubtle","privacyMode":false,"rules":[],"showLiveTranscriptDrawer":false,"snippets":[],"soundFeedback":true,"speechEngine":"parakeet","styles":{"appOverrides":{},"categories":{},"manualPreset":"auto"}}
    """.utf8)
  let decodedPrefs = try? JSONDecoder().decode(MacPreferences.self, from: legacyJSON)
  expect(decodedPrefs != nil, "legacy preferences JSON must decode")
  expectEqual(decodedPrefs?.usesFastPathCleanBlocks, true, "fastPathCleanBlocks defaults to true on upgrade")
}

@main
struct MacCoreTests {
  static func main() async {
    runHotkeyTests()
    runSegmenterTests()
    runSpokenCommandsAndSpanProtectorTests()
    await runFormattingPipelineTests()
    await runLiveFormatTests()
    runHistoryAndStatsTests()

    if failures > 0 {
      fputs("MacCoreTests failed with \(failures) failure(s).\n", stderr)
      exit(1)
    }
    print("MacCoreTests passed.")
  }
}
