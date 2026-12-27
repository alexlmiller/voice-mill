import Foundation

var auditFailures = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: Int = #line) {
  if !condition() {
    fputs("FAIL [line \(line)]: \(message)\n", stderr)
    auditFailures += 1
  }
}

func expectEqual<T: Equatable>(
  _ actual: T,
  _ expected: T,
  _ message: String = "",
  line: Int = #line
) {
  if actual != expected {
    fputs(
      "FAIL [line \(line)]: \(message)\n  actual:   \(actual)\n  expected: \(expected)\n",
      stderr
    )
    auditFailures += 1
  }
}

// MARK: - 1. Hotkey Left/Right Option & 3-Modifier Chord Tests

func runHotkeyAuditTests() {
  // A. Device-specific Left/Right Option masks prevent stuck-down when both Options overlap.
  do {
    var interpreter = HotkeyEventInterpreter()
    var fsm = HotkeyStateMachine(config: HotkeyConfig(binding: .rightOption))

    // 1. Press Right Option (keyCode 61)
    let r1 = interpreter.interpret(
      .init(
        kind: .flagsChanged,
        keyCode: 61,
        flags: [.option],
        rawModifierFlags: HotkeyEventInterpreter.rightOptionMask
      ),
      binding: .rightOption
    )
    expectEqual(r1.events, [.hotkeyDown], "Right Option down triggers hotkeyDown")
    for e in r1.events { _ = fsm.handle(e) }
    expectEqual(fsm.state, .armedHold)

    // 2. Press Left Option (keyCode 58) while still holding Right Option
    let r2 = interpreter.interpret(
      .init(
        kind: .flagsChanged,
        keyCode: 58,
        flags: [.option],
        rawModifierFlags: HotkeyEventInterpreter.rightOptionMask | HotkeyEventInterpreter.leftOptionMask
      ),
      binding: .rightOption
    )
    expectEqual(r2.events, [.otherKeyDown], "Pressing Left Option alongside Right Option rejects as chord")
    for e in r2.events { _ = fsm.handle(e) }
    expectEqual(fsm.state, .chordConsumed)

    // 3. Release Right Option (61) while Left Option (58) is STILL held!
    let r3 = interpreter.interpret(
      .init(
        kind: .flagsChanged,
        keyCode: 61,
        flags: [.option],
        rawModifierFlags: HotkeyEventInterpreter.leftOptionMask
      ),
      binding: .rightOption
    )
    expectEqual(r3.events, [.hotkeyUp], "Releasing Right Option while Left Option held must emit hotkeyUp")
    expect(!interpreter.hotkeyCurrentlyDown, "hotkeyCurrentlyDown must NOT be stuck true")
    for e in r3.events { _ = fsm.handle(e) }
    expectEqual(fsm.state, .idle)

    // 4. Release Left Option (58) -> no stray events
    let r4 = interpreter.interpret(
      .init(kind: .flagsChanged, keyCode: 58, flags: [], rawModifierFlags: 0),
      binding: .rightOption
    )
    expectEqual(r4.events, [], "Releasing Left Option afterward emits nothing")
    expectEqual(fsm.state, .idle)
  }

  // B. Pressing Left Option FIRST then Right Option must NOT trigger Right Option hotkey or get stuck.
  do {
    var interpreter = HotkeyEventInterpreter()
    let r1 = interpreter.interpret(
      .init(
        kind: .flagsChanged,
        keyCode: 58,
        flags: [.option],
        rawModifierFlags: HotkeyEventInterpreter.leftOptionMask
      ),
      binding: .rightOption
    )
    expectEqual(r1.events, [])
    let r2 = interpreter.interpret(
      .init(
        kind: .flagsChanged,
        keyCode: 61,
        flags: [.option],
        rawModifierFlags: HotkeyEventInterpreter.leftOptionMask | HotkeyEventInterpreter.rightOptionMask
      ),
      binding: .rightOption
    )
    expectEqual(r2.events, [], "Right Option while Left Option is already held must not trigger")
    expect(!interpreter.hotkeyCurrentlyDown)
  }

  // C. Fallback safety when device-specific flags are absent (e.g., synthetic/NSEvent without L/R bits).
  do {
    var interpreter = HotkeyEventInterpreter()
    var fsm = HotkeyStateMachine(config: HotkeyConfig(binding: .rightOption))

    for e in interpreter.interpret(
      .init(kind: .flagsChanged, keyCode: 61, flags: [.option], rawModifierFlags: 0),
      binding: .rightOption
    ).events { _ = fsm.handle(e) }
    expectEqual(fsm.state, .armedHold)

    for e in interpreter.interpret(
      .init(kind: .flagsChanged, keyCode: 58, flags: [.option], rawModifierFlags: 0),
      binding: .rightOption
    ).events { _ = fsm.handle(e) }
    expectEqual(fsm.state, .chordConsumed)

    // Right Option released while Left still down (no device bits so flags still has .option),
    // then Left Option released (flags becomes empty): must reconcile hotkeyUp!
    let rReleaseLast = interpreter.interpret(
      .init(kind: .flagsChanged, keyCode: 58, flags: [], rawModifierFlags: 0),
      binding: .rightOption
    )
    expectEqual(rReleaseLast.events, [.hotkeyUp], "Final option release must reconcile stuck hotkeyUp")
    expect(!interpreter.hotkeyCurrentlyDown)
    for e in rReleaseLast.events { _ = fsm.handle(e) }
    expectEqual(fsm.state, .idle)
  }

  // D. Modifier chord extra-modifier rejection (Ctrl+Opt hotkey + Cmd pressed -> otherKeyDown, not hotkeyUp).
  do {
    var interpreter = HotkeyEventInterpreter()
    var fsm = HotkeyStateMachine(config: HotkeyConfig(binding: .controlOption))

    let down = interpreter.interpret(
      .init(kind: .flagsChanged, keyCode: 58, flags: [.control, .option]),
      binding: .controlOption
    )
    expectEqual(down.events, [.hotkeyDown])
    for e in down.events { _ = fsm.handle(e) }
    expectEqual(fsm.state, .armedHold)

    let extra = interpreter.interpret(
      .init(kind: .flagsChanged, keyCode: 55, flags: [.control, .option, .command]),
      binding: .controlOption
    )
    expectEqual(extra.events, [.otherKeyDown], "3rd modifier on 2-modifier chord must emit otherKeyDown")
    for e in extra.events { _ = fsm.handle(e) }
    expectEqual(fsm.state, .chordConsumed)

    let up = interpreter.interpret(
      .init(kind: .flagsChanged, keyCode: 58, flags: [.control]),
      binding: .controlOption
    )
    expectEqual(up.events, [.hotkeyUp])
    for e in up.events { _ = fsm.handle(e) }
    expectEqual(fsm.state, .idle)
  }

  // E. 3-modifier chord recording & multi-modifier key combo recording (no premature commit on 2nd modifier).
  do {
    var recorder = HotkeyRecorderSession()
    let r1 = recorder.process(kind: .flagsChanged, keyCode: 59, flags: [.control], keyLabel: { "K\($0)" })
    expectEqual(r1, .inProgress(preview: "⌃"))
    let r2 = recorder.process(kind: .flagsChanged, keyCode: 58, flags: [.control, .option], keyLabel: { "K\($0)" })
    expectEqual(r2, .inProgress(preview: "⌥ + ⌃"), "Must NOT commit prematurely at 2 modifiers")
    let r3 = recorder.process(
      kind: .flagsChanged,
      keyCode: 55,
      flags: [.control, .option, .command],
      keyLabel: { "K\($0)" }
    )
    expectEqual(r3, .inProgress(preview: "⌥ + ⌘ + ⌃"))
    // Release one by one; only final release commits the full 3-modifier chord.
    let r4 = recorder.process(kind: .flagsChanged, keyCode: 55, flags: [.control, .option], keyLabel: { "K\($0)" })
    expectEqual(r4, .inProgress(preview: "⌥ + ⌘ + ⌃"))
    let r5 = recorder.process(kind: .flagsChanged, keyCode: 58, flags: [.control], keyLabel: { "K\($0)" })
    expectEqual(r5, .inProgress(preview: "⌥ + ⌘ + ⌃"))
    let r6 = recorder.process(kind: .flagsChanged, keyCode: 59, flags: [], keyLabel: { "K\($0)" })
    expectEqual(
      r6,
      .recorded(.modifierChord(modifiers: [.option, .command, .control])),
      "3-modifier chord must commit all 3 modifiers on final release"
    )
  }

  // F. 2-modifier + key combo recording (e.g. Cmd + Shift + D) and Escape cancellation.
  do {
    var recorder = HotkeyRecorderSession()
    _ = recorder.process(kind: .flagsChanged, keyCode: 55, flags: [.command], keyLabel: { _ in "D" })
    let mid = recorder.process(kind: .flagsChanged, keyCode: 56, flags: [.command, .shift], keyLabel: { _ in "D" })
    expectEqual(mid, .inProgress(preview: "⌘ + ⇧"))
    let done = recorder.process(kind: .keyDown, keyCode: 2, flags: [.command, .shift], keyLabel: { _ in "D" })
    expectEqual(done, .recorded(.keyCombo(keyCode: 2, modifiers: [.command, .shift], keyLabel: "D")))

    let cancelled = recorder.process(kind: .keyDown, keyCode: 53, flags: [], keyLabel: { _ in "Esc" })
    expectEqual(cancelled, .cancelled, "Escape with no modifiers cancels recorder")
  }

  // G. Single modifier recording preserves Left vs Right keyCode (Right Option = 61).
  do {
    var recorder = HotkeyRecorderSession()
    _ = recorder.process(kind: .flagsChanged, keyCode: 61, flags: [.option], keyLabel: { _ in "" })
    let committed = recorder.process(kind: .flagsChanged, keyCode: 61, flags: [], keyLabel: { _ in "" })
    expectEqual(committed, .recorded(.singleModifier(keyCode: 61, modifier: .option)))
  }
}

// MARK: - 2. Rule Deduplication & JSON Round-Trip Tests

func runRuleAuditTests() throws {
  // Deduplication: case-insensitive, whitespace trimmed, empties dropped, last write wins.
  let raw = [
    Rule(heard: "  voice mill ", intended: "Voice mill"),
    Rule(heard: "VOICE MILL", intended: "Voice Mill", pronunciation: "  voyce mil "),
    Rule(heard: "   ", intended: "Ignored"),
    Rule(heard: "parakeet", intended: "Parakeet"),
    Rule(heard: "kuber netes", intended: "Kubernetes"),
  ]
  let deduped = Rule.deduplicated(raw)
  expectEqual(deduped.count, 3, "Should deduplicate case-insensitively and strip empties")
  expectEqual(deduped[0].heard, "VOICE MILL")
  expectEqual(deduped[0].intended, "Voice Mill")
  expectEqual(deduped[0].pronunciation, "voyce mil")
  expectEqual(deduped[1].intended, "Parakeet")
  expectEqual(deduped[2].intended, "Kubernetes")

  // Merge: preserves existing ID on update, counts added & updated accurately.
  let existingID = UUID()
  let existing = [
    Rule(id: existingID, heard: "parakeet", intended: "parakeet"),
    Rule(heard: "swift", intended: "Swift"),
  ]
  let incoming = [
    Rule(heard: "Parakeet", intended: "Parakeet", pronunciation: "para keet"),
    Rule(heard: "swift", intended: "Swift"),  // unchanged -> not counted as updated
    Rule(heard: "nemotron", intended: "Nemotron"),
  ]
  let merged = Rule.merged(existing: existing, incoming: incoming)
  expectEqual(merged.rules.count, 3)
  expectEqual(merged.added, 1, "1 new rule added")
  expectEqual(merged.updated, 1, "1 existing rule updated")
  expectEqual(merged.rules[0].id, existingID, "Existing rule ID preserved on update")
  expectEqual(merged.rules[0].intended, "Parakeet")
  expectEqual(merged.rules[0].pronunciation, "para keet")

  // JSON round-trip (versioned envelope).
  let jsonData = try Rule.encodeJSON(merged.rules)
  let decoded = try Rule.decodeJSON(jsonData)
  expectEqual(decoded, merged.rules, "JSON encode/decode round-trip must match exactly")

  // Bare array JSON without `id` field also decodes and deduplicates cleanly.
  let bareJSON = Data("""
    [
      {"heard": "ghosty", "intended": "Ghostty"},
      {"heard": "GHOSTY", "intended": "Ghostty", "pronunciation": "ghost tee"}
    ]
    """.utf8)
  let decodedBare = try Rule.decodeJSON(bareJSON)
  expectEqual(decodedBare.count, 1)
  expectEqual(decodedBare[0].intended, "Ghostty")
  expectEqual(decodedBare[0].pronunciation, "ghost tee")
}

// MARK: - 3. ModelDownloaderCore Fallback & Resume Tests

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let handler = Self.handler else {
      client?.urlProtocol(self, didFailWithError: URLError(.unknown))
      return
    }
    do {
      let (response, data) = try handler(request)
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  override func stopLoading() {}
}

@MainActor
func waitForTerminalState(
  core: ModelDownloaderCore,
  id: SpeechModelID,
  timeoutSeconds: Double = 5.0
) async -> ModelDownloadState {
  let deadline = Date().addingTimeInterval(timeoutSeconds)
  while Date() < deadline {
    let st = core.state(for: id)
    switch st {
    case .installed, .failed:
      return st
    default:
      try? await Task.sleep(for: .milliseconds(25))
    }
  }
  return core.state(for: id)
}

private final class LockedFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var _value = false
  var value: Bool {
    get { lock.withLock { _value } }
    set { lock.withLock { _value = newValue } }
  }
}

@MainActor
func runModelDownloaderFallbackTests() async {
  // A. Static predicate coverage: DNS, TLS, timeout, 5xx, 404 -> fallback; cancel -> no fallback.
  expect(ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveError: URLError(.cannotFindHost)))
  expect(ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveError: URLError(.timedOut)))
  expect(ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveError: URLError(.secureConnectionFailed)))
  expect(ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveError: URLError(.networkConnectionLost)))
  expect(!ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveError: URLError(.cancelled)))
  expect(!ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveError: CancellationError()))
  expect(ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveStatusCode: 500))
  expect(ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveStatusCode: 503))
  expect(ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveStatusCode: 403))
  expect(ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveStatusCode: 404))
  expect(ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveStatusCode: 410))
  expect(!ModelDownloaderCore.shouldFallbackToDirectFiles(afterArchiveStatusCode: 200))

  // B. End-to-end R2 -> Hugging Face fallback across DNS, timeout, HTTP 503, and HTTP 404!
  let testSpec = SpeechModelSpec(
    id: .fluidSpeechMini,
    revision: "rev-test-1",
    archive: "fluid-speech-mini.aar",
    archiveSHA256: String(repeating: "a", count: 64),
    archiveBytes: 2048,
    sourceBaseURL: "https://hf.test/model/rev-test-1",
    files: [
      "config.json": "stub-1",
      "weights.bin": "stub-2",
    ]
  )
  let r2URL = URL(string: "https://r2.test/fluid-speech-mini.aar")!

  let scenarios: [(String, (URLRequest) throws -> (HTTPURLResponse, Data))] = [
    ("DNS failure", { req in
      if req.url?.host == "r2.test" { throw URLError(.cannotFindHost) }
      let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
      return (resp, Data("hf-file-payload".utf8))
    }),
    ("Timeout", { req in
      if req.url?.host == "r2.test" { throw URLError(.timedOut) }
      let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
      return (resp, Data("hf-file-payload".utf8))
    }),
    ("HTTP 503", { req in
      if req.url?.host == "r2.test" {
        let resp = HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
        return (resp, Data("service unavailable".utf8))
      }
      let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
      return (resp, Data("hf-file-payload".utf8))
    }),
    ("HTTP 404", { req in
      if req.url?.host == "r2.test" {
        let resp = HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
        return (resp, Data("not found".utf8))
      }
      let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
      return (resp, Data("hf-file-payload".utf8))
    }),
  ]

  for (name, scenarioHandler) in scenarios {
    var requestedHosts: [String] = []
    let installedFromDirectory = LockedFlag()
    var observedProgress = false

    MockURLProtocol.handler = { req in
      if let host = req.url?.host { requestedHosts.append(host) }
      return try scenarioHandler(req)
    }

    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockURLProtocol.self]

    let core = ModelDownloaderCore(
      specProvider: { $0 == .fluidSpeechMini ? testSpec : nil },
      archiveURLProvider: { _ in r2URL },
      directFileURLsProvider: { ModelStore.directFileURLs(for: $0) },
      isInstalledCheck: { _ in false },
      removeInstalled: { _ in },
      installArchive: { url, _ in url },
      installDirectory: { stagedDir, _ in
        let fm = FileManager.default
        precondition(fm.fileExists(atPath: stagedDir.appendingPathComponent("config.json").path))
        precondition(fm.fileExists(atPath: stagedDir.appendingPathComponent("weights.bin").path))
        installedFromDirectory.value = true
        return stagedDir
      },
      sessionConfiguration: config
    )
    core.onStateChange = { _, state, _ in
      if case .downloading(_, let written, _) = state, written > 0 {
        observedProgress = true
      }
    }

    core.start(.fluidSpeechMini)
    let finalState = await waitForTerminalState(core: core, id: .fluidSpeechMini)
    core.invalidate()

    expectEqual(finalState, .installed, "\(name) should fall back to HF and finish installed")
    expect(installedFromDirectory.value, "\(name) should install via HF staged directory")
    expect(requestedHosts.contains("r2.test"), "\(name) should attempt R2 primary first")
    expect(requestedHosts.contains("hf.test"), "\(name) should fall back to HF mirror")
    expect(observedProgress, "\(name) should report byte progress during HF fallback")
  }

  // C. HF resume skips already-completed file after a mid-download error!
  do {
    var configRequests = 0
    var weightsRequests = 0
    var failWeightsOnce = true

    MockURLProtocol.handler = { req in
      let path = req.url?.path ?? ""
      if path.hasSuffix("config.json") {
        configRequests += 1
        let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (resp, Data("config-ok".utf8))
      }
      weightsRequests += 1
      if failWeightsOnce {
        failWeightsOnce = false
        throw URLError(.networkConnectionLost)
      }
      let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
      return (resp, Data("weights-ok".utf8))
    }

    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockURLProtocol.self]

    let core = ModelDownloaderCore(
      specProvider: { $0 == .fluidSpeechMini ? testSpec : nil },
      archiveURLProvider: { _ in nil },
      directFileURLsProvider: { ModelStore.directFileURLs(for: $0) },
      isInstalledCheck: { _ in false },
      removeInstalled: { _ in },
      installArchive: { url, _ in url },
      installDirectory: { stagedDir, _ in stagedDir },
      sessionConfiguration: config
    )

    core.start(.fluidSpeechMini)
    let firstState = await waitForTerminalState(core: core, id: .fluidSpeechMini)
    if case .failed = firstState {} else {
      expect(false, "Expected initial HF weights failure, got \(firstState)")
    }
    expectEqual(configRequests, 1, "config.json downloaded once before failure")
    expectEqual(weightsRequests, 1, "weights.bin attempted once before failure")

    // Retry: must resume from weights.bin without re-downloading config.json!
    core.start(.fluidSpeechMini)
    let secondState = await waitForTerminalState(core: core, id: .fluidSpeechMini)
    core.invalidate()
    expectEqual(secondState, .installed, "Retry should resume and finish installed")
    expectEqual(configRequests, 1, "Resumed HF download must NOT re-download already-staged config.json")
    expectEqual(weightsRequests, 2, "Resumed HF download must fetch remaining weights.bin")
  }

  MockURLProtocol.handler = nil
}

// MARK: - 4. Ordered Audio Buffer Delivery Tests

func runOrderedAudioDeliveryTests() async {
  let dispatcher = OrderedAudioDispatcher<Int>()
  let stream = dispatcher.beginStream()

  // Simulate onset audio packets arriving BEFORE the async consumer begins (e.g., while beginSession runs).
  for i in 0..<100 {
    dispatcher.yield(i)
  }

  let producer = Task.detached {
    for i in 100..<500 {
      dispatcher.yield(i)
    }
    dispatcher.finish()
  }

  var received: [Int] = []
  received.reserveCapacity(500)
  for await seq in stream {
    received.append(seq)
  }
  await producer.value

  expectEqual(received.count, 500, "All 500 onset + streaming audio packets must be delivered")
  expectEqual(received, Array(0..<500), "Audio packets must arrive in strict FIFO order without reordering")
}

@main
struct MacAuditTests {
  static func main() async throws {
    runHotkeyAuditTests()
    try runRuleAuditTests()
    await runModelDownloaderFallbackTests()
    await runOrderedAudioDeliveryTests()

    if auditFailures > 0 {
      fputs("MacAuditTests failed with \(auditFailures) failure(s).\n", stderr)
      exit(1)
    }
    print("MacAuditTests passed.")
  }
}
