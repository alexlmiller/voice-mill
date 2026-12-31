// Substitute the two engines with controllable completions, including stale callbacks.
import AVFoundation

@MainActor enum LocalSpeech {
  enum Failure: Error { case notInstalled }
  static var work: CheckedContinuation<(String, String), Error>?
  static func transcribe(_ pcm: Data, hints: [String]) async throws -> (String, String) {
    try await withCheckedThrowingContinuation { work = $0 }
  }
  static func complete(_ text: String?) {
    let done = work!
    work = nil
    if let text {
      done.resume(returning: (text, "Apple"))
    } else {
      done.resume(throwing: Failure.notInstalled)
    }
  }
}
@MainActor final class ApplePreview {
  static var output: (@MainActor (String, String) -> Void)?
  static var bytes = 0
  static var cancelled = false
  init(hints: [String], deliver: @escaping @MainActor (String, String) -> Void) {
    Self.bytes = 0
    Self.cancelled = false
    Self.output = deliver
  }
  func push(_ chunk: Data) { Self.bytes += chunk.count }
  func cancel() { Self.cancelled = true }
}

@MainActor final class SpeechLink {
  static var requests = [(Int, SpeechClient.Completion)]()
  static var disconnects = [Bool]()
  func warm(nemotron: Bool = false) {}
  func abandon() {}
  func disconnect(unload: Bool = true) { Self.disconnects.append(unload) }
  static var observed: ((Data, Bool) -> Void)?
  static var chunks = [(Int, Int, Bool)]()
  func discard(_ id: String) {}
  func decode(_ pcm: Data, stream: String? = nil, offset: Int = 0, final: Bool = false, callback: @escaping SpeechClient.Completion) {
    Self.observed?(pcm, stream != nil)
    if stream != nil { Self.chunks.append((offset, pcm.count, final)) }
    Self.requests.append((pcm.count, callback))
  }
  static func next(_ text: String?) {
    requests.removeFirst().1(.init(text: text, route: text == nil ? "timeout" : "Parakeet"))
  }
}
@main enum RoutingTests {
  @MainActor static func main() async {
    let c = SpeechClient()
    var values = [String]()
    let done: SpeechClient.Completion = { values.append($0.text ?? "-") }
    func speak() {
      for _ in 0..<5 {
        c.append([Float](repeating: 0.5, count: 2000).withUnsafeBytes { Data($0) }, 16000)
      }
    }
    func pause() { for _ in 0..<4 { c.append(Data(count: 4096), 16000) } }
    func settle() async { try? await Task.sleep(for: .milliseconds(25)) }
    c.begin(done)
    c.finish()
    precondition(values == [""] && !c.canRetry)
    for mode in [PreviewMode?.none, .parakeet, .apple, .nemotron] {
      c.begin(preferApple: mode == .apple, done)
      if let mode { c.preview(mode) { _, _ in preconditionFailure("Silent preview") } }
      c.append([Float(0.5)].withUnsafeBytes { Data($0) }, 48000)
      for _ in 0..<72 { c.append(Data(count: 2048 * 4), 48000) }
      precondition(c.silentStartExpired && !c.hasAudio)
      c.finish { _ in preconditionFailure("Discard measured as a dictation") }
      await settle()
      precondition(!c.canRetry && !c.silentStartExpired && LocalSpeech.work == nil)
      precondition(SpeechLink.requests.isEmpty && ApplePreview.bytes == 0)
    }
    precondition(values == ["", "", "", "", ""] && ApplePreview.cancelled)
    c.begin(done)
    c.append(Data([1]), 16000)
    c.finish()
    precondition(values.last == "-" && !c.canRetry)
    // Holding or draining packets after Stop can still deliver speech.
    c.begin(done)
    for _ in 0..<12 { pause() }
    precondition(c.silentStartExpired)
    speak()
    precondition(!c.silentStartExpired && c.hasAudio)
    c.finish()
    precondition(SpeechLink.requests.first?.0 == 12 * 4 * 4096 + 40000)
    SpeechLink.next("heard")
    precondition(values.last == "heard")
    print("Empty stops, silent previews, no retry, capture errors and delayed speech passed")
    // A retried short clip still needs the local backup when the primary stalls.
    values = []
    c.begin(done)
    speak()
    c.finish()
    c.suspendForRetry()
    c.retry(done)
    precondition(SpeechLink.requests.map { $0.0 } == [40000, 40000])
    SpeechLink.next("Suspended")
    try? await Task.sleep(for: .milliseconds(1400))
    precondition(values.isEmpty && LocalSpeech.work != nil, "Retry missed the short-clip fallback")
    LocalSpeech.complete("Recovered on retry")
    await settle()
    SpeechLink.next("Late retry")
    precondition(values == ["Recovered on retry"] && !c.canRetry)
    values = []
    c.begin(done)
    speak()
    pause()
    SpeechLink.next("partial")
    precondition(values.isEmpty)
    speak()
    var duration: Int?
    c.finish { duration = $0.durationMS }
    precondition(duration == 1506)
    precondition(SpeechLink.requests[0].0 == 96384)
    SpeechLink.next("full")
    precondition(values == ["full"])
    c.begin(done)
    speak()
    pause()
    c.cancel()
    SpeechLink.next("stale")
    precondition(values == ["full"])
    c.begin(done)
    speak()
    pause()
    c.finish()
    SpeechLink.next(nil)
    await settle()
    LocalSpeech.complete(nil)
    await settle()
    precondition(c.canRetry && SpeechLink.requests.isEmpty && values == ["full", "-"])
    c.retry(done)
    SpeechLink.next("retried")
    precondition(!c.canRetry)
    c.begin(preferApple: true, done)
    speak()
    c.finish()
    try? await Task.sleep(for: .milliseconds(620))
    SpeechLink.next("primary")
    LocalSpeech.complete("late")
    await settle()
    precondition(values == ["full", "-", "retried", "primary"])
    c.begin(done)
    speak()
    c.finish()
    try? await Task.sleep(for: .milliseconds(1400))
    LocalSpeech.complete("backup")
    await settle()
    SpeechLink.next("late")
    precondition(values == ["full", "-", "retried", "primary", "backup"])
    c.begin(done)
    speak()
    pause()
    c.finish()
    try? await Task.sleep(for: .milliseconds(1400))
    LocalSpeech.complete(nil)
    await settle()
    precondition(SpeechLink.requests.count == 1)
    SpeechLink.next("one")
    precondition(values == ["full", "-", "retried", "primary", "backup", "one"])
    var drafts = [String]()
    let preview: LivePreview.Deliver = { text, _ in drafts.append(text) }
    values = []
    c.begin(done)
    c.preview(.parakeet, deliver: preview)
    speak()
    precondition(SpeechLink.requests.isEmpty)
    speak()
    speak()
    precondition(SpeechLink.requests.count == 1)
    SpeechLink.next("First")
    precondition(drafts == ["First"] && values.isEmpty)
    speak()
    c.finish()
    precondition(SpeechLink.requests.count == 2 && SpeechLink.requests.last?.0 == 160000)
    SpeechLink.next("too late")
    SpeechLink.next("Complete")
    precondition(drafts == ["First"] && values == ["Complete"])

    c.begin(done)
    c.preview(.apple, deliver: preview)
    speak()
    speak()
    precondition(ApplePreview.bytes == 80000 && SpeechLink.requests.isEmpty)
    let old = ApplePreview.output!
    old("One", "Apple")
    old("One", "Apple")
    old("One two", "Apple")
    c.cancel()
    precondition(ApplePreview.cancelled)
    c.begin(done)
    old("Wrong session", "Apple")
    speak()
    c.finish()
    SpeechLink.next("Off")
    precondition(drafts == ["First", "One", "One two"] && values == ["Complete", "Off"])

    c.begin(done)
    c.preview(.apple, deliver: preview)
    let unavailable = ApplePreview.output!
    unavailable("", "unavailable")
    speak()
    c.finish()
    unavailable("Late draft", "Apple")
    precondition(ApplePreview.cancelled && SpeechLink.requests.first?.0 == 40000)
    SpeechLink.next("Still complete")
    precondition(drafts.last == "" && values.last == "Still complete")

    c.begin(preferApple: true, done)
    c.preview(.parakeet, deliver: preview)
    speak()
    speak()
    SpeechLink.next("Different preview")
    c.finish()
    await settle()
    LocalSpeech.complete("Apple final")
    await settle()
    precondition(drafts.last == "Different preview" && values.last == "Apple final")
    precondition(SpeechLink.requests.isEmpty)
    c.begin(done)
    c.preview(.parakeet, deliver: preview)
    speak()
    speak()
    SpeechLink.next(nil)
    speak()
    precondition(SpeechLink.requests.isEmpty && drafts.last == "")
    c.finish()
    precondition(SpeechLink.requests.first?.0 == 120000)
    SpeechLink.next("Recovered")
    precondition(values.last == "Recovered")
    c.begin(done)
    c.preview(.nemotron, deliver: preview)
    speak()
    precondition(SpeechLink.requests.count == 1)
    SpeechLink.next("The")
    precondition(drafts.last == "The")
    speak()
    c.finish()
    SpeechLink.next("The fox")
    precondition(drafts.last == "The")
    SpeechLink.next("The fox.")
    precondition(values.last == "The fox.")
    var sent = 0
    for (offset, length, _) in SpeechLink.chunks {
      precondition(offset == sent)
      sent += length
    }
    precondition(sent == 80000 && SpeechLink.chunks.last?.2 == true)
    c.begin(done)
    c.preview(.nemotron, deliver: preview)
    speak()
    c.finish()
    SpeechLink.next(nil)
    precondition(SpeechLink.requests.first?.0 == 40000)
    SpeechLink.next("Fallback")
    precondition(values.last == "Fallback")
    // An empty flush and a stuck chunk both recover the original audio.
    c.begin(preferApple: true, done)
    c.preview(.nemotron, deliver: preview)
    speak()
    while !SpeechLink.requests.isEmpty { SpeechLink.next("Unfinished") }
    c.finish()
    precondition(SpeechLink.chunks.last?.2 == true && SpeechLink.chunks.last?.1 == 0)
    SpeechLink.next("")
    precondition(SpeechLink.requests.first?.0 == 40000 && LocalSpeech.work == nil)
    SpeechLink.next("Complete fallback")
    precondition(values.last == "Complete fallback" && drafts.last == "")
    c.begin(done)
    c.preview(.nemotron, deliver: preview)
    speak()
    speak()
    c.finish()
    try? await Task.sleep(for: .milliseconds(1450))
    precondition(SpeechLink.requests.count == 2 && SpeechLink.requests.last?.0 == 80000)
    SpeechLink.next("Stale partial")
    precondition(drafts.last == "" && values.last == "Complete fallback")
    SpeechLink.next("Timeout recovery")
    precondition(values.last == "Timeout recovery")
    c.begin(done)
    c.preview(.nemotron, deliver: preview)
    speak()
    c.finish()
    c.cancel()
    SpeechLink.next("After cancel")
    precondition(values.last == "Timeout recovery" && SpeechLink.requests.isEmpty && !c.canRetry)
    c.begin(done)
    c.preview(.parakeet, deliver: preview)
    for _ in 0..<24 { speak() }
    SpeechLink.next("First snapshot")
    speak()
    precondition(c.rollingPreview && SpeechLink.requests.first?.0 == 14 * 64000)
    SpeechLink.next("Later snapshot")
    c.finish()
    precondition(!c.rollingPreview && SpeechLink.requests.first?.0 == 25 * 40000)
    SpeechLink.next("Entire transcript")
    precondition(values.last == "Entire transcript" && drafts.last == "Later snapshot")
    // Use a nonconstant waveform at the device rate. The final Parakeet
    // input must include every stream byte, even with a partial in flight.
    let trial = EngineTrial { SpeechLink() }
    var streaming = Data(), batch = Data()
    SpeechLink.observed = { pcm, isStream in
      if isStream { streaming.append(pcm) } else { batch.append(pcm) }
    }
    func feed() {
      for n in 0..<14 {
        let values = (0..<1019).map { Float(($0 + n) % 31) / 100 }
        precondition(trial.append(values.withUnsafeBytes { Data($0) }, rate: 48000))
      }
    }
    trial.start()
    feed()
    precondition(SpeechLink.requests.count == 1 && batch.isEmpty)
    trial.stop(at: ProcessInfo.processInfo.systemUptime - 0.15)
    trial.stop()
    precondition(batch.count > streaming.count && SpeechLink.requests.count == 2)
    SpeechLink.requests.removeFirst().1(.init(text: "Draft", route: "Nemotron", inferenceMS: 11))
    precondition(streaming == batch && trial.durationMS == batch.count / 64)
    SpeechLink.requests.removeLast().1(.init(text: "Second", route: "Nemotron", inferenceMS: 13))
    precondition(trial.stage == .processing && trial.nemotron?.modelMS == 24)
    SpeechLink.next("First")
    precondition(trial.stage == .done && trial.parakeet?.transcript == "First"
      && trial.nemotron?.transcript == "Second" && (trial.nemotron?.afterStopMS ?? 0) >= 149)
    precondition(trial.report == nil)
    await trial.compareSteps(rules: [], build: "test")
    precondition(trial.report?.parakeet.skipped == FormatTrial.InputIssue.short.rawValue)
    precondition(trial.report?.nemotron.recognition.modelMS == 24)
    // A failed partial cannot substitute another engine or end capture.
    trial.start()
    feed()
    SpeechLink.next(nil)
    feed()
    precondition(trial.stage == .recording && SpeechLink.requests.isEmpty)
    trial.stop()
    precondition(SpeechLink.requests.count == 1 && trial.nemotron?.status != nil)
    SpeechLink.next("Still here")
    precondition(trial.parakeet?.transcript == "Still here" && trial.nemotron?.transcript == nil)
    await trial.compareSteps(rules: [], build: "test")
    precondition(trial.report?.nemotron.recognition.status != nil && trial.report?.nemotron.cleaned == nil)
    precondition(trial.report?.parakeet.cleaned == "Still here")
    trial.start()
    feed()
    trial.stop()
    trial.clear()
    trial.start()
    SpeechLink.next("Old stream")
    SpeechLink.next("Old batch")
    precondition(trial.stage == .recording && trial.nemotron == nil && trial.parakeet == nil)
    trial.stop()
    precondition(trial.stage == .idle && trial.error == nil)
    trial.start()
    for _ in 0..<4 { _ = trial.append(Data(count: 64000), rate: 16000) }
    precondition(trial.stage == .idle && SpeechLink.requests.isEmpty)
    trial.start()
    feed()
    trial.stop()
    SpeechLink.next("Wrong engine")
    SpeechLink.next(nil)
    precondition(trial.stage == .done && trial.nemotron?.transcript == nil
      && trial.parakeet?.transcript == nil && LocalSpeech.work == nil && SpeechLink.requests.isEmpty)
    trial.clear()
    precondition(trial.report == nil)
    trial.start()
    feed()
    trial.stop()
    let fake = FormattingExperiment { method, input, _ in
      switch method {
      case .edge: return "we left. the bag outside!"
      case .apple: return "We left the bag inside."
      case .edgeThenApple:
        precondition(input == "We left. The bag outside!")
        return "We left.\n\nThe bag outside!"
      case .appleCleanup:
        precondition(input == "We left the bag outside.")
        return "The bag is outside."
      }
    }
    let words = "Um, we left the box outside."
    let different = "We left the box outside at 3."
    SpeechLink.requests.removeFirst().1(.init(text: "Draft", route: "Nemotron", inferenceMS: 10))
    SpeechLink.requests.removeFirst().1(.init(text: words, route: "Parakeet", inferenceMS: 27))
    precondition(trial.report == nil)
    SpeechLink.requests.removeFirst().1(.init(text: different, route: "Nemotron", inferenceMS: 16))
    let rules = [Rule(heard: "box", intended: "bag"), Rule(heard: "Never shared", intended: "Private entry")]
    await trial.compareSteps(rules: rules, build: "43", experiment: fake)
    let report = trial.report!
    precondition(report.parakeet.cleaned == "We left the bag outside.")
    precondition(report.nemotron.cleaned == "We left the bag outside at 3.")
    precondition(report.nemotron.formatting == nil && report.nemotron.skipped == FormatTrial.InputIssue.numbers.rawValue)
    let comparison = report.parakeet.formatting!
    precondition(!report.nemotron.reusedFormatting)
    precondition(comparison.edge.text == "We left. The bag outside!")
    precondition(comparison.edgeThenApple.text == "We left.\n\nThe bag outside!")
    precondition(comparison.edgeThenApple.totalMS == comparison.edge.elapsedMS! + comparison.edgeThenApple.elapsedMS!)
    precondition(comparison.apple.status == .rejected && comparison.apple.text == nil)
    precondition(comparison.appleCleanup.status == .review && comparison.appleCleanup.text == "The bag is outside.")
    let json = report.json!
    let root = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    precondition(Set(root.keys) == ["build", "recordingMS", "parakeet", "nemotron"])
    precondition(root["build"] as? String == "43" && root["recordingMS"] as? Int == trial.durationMS)
    for (name, raw, ms) in [("parakeet", words, 27), ("nemotron", different, 26)] {
      let row = root[name] as! [String: Any]
      let recognition = row["recognition"] as! [String: Any]
      precondition(recognition["transcript"] as? String == raw && recognition["modelMS"] as? Int == ms)
      precondition(recognition["afterStopMS"] is Int && row["cleanupMS"] is NSNumber)
    }
    let row = root["parakeet"] as! [String: Any]
    let checks = row["formatting"] as! [String: [String: Any]]
    precondition(Set(checks.keys) == ["edge", "apple", "edgeThenApple", "appleCleanup"])
    precondition(row["cleaned"] as? String == "We left the bag outside.")
    precondition(checks["apple"]?["rejectedSuggestion"] as? String == "We left the bag inside.")
    precondition((checks["apple"]?["reason"] as? String)?.contains("Word 5") == true)
    precondition(checks["apple"]?["status"] as? String == "rejected" && checks["apple"]?["text"] == nil)
    precondition(checks.values.allSatisfy { $0["elapsedMS"] is Int && $0["totalMS"] is Int })
    precondition(!json.contains("Never shared") && !json.contains("Private entry") && !json.contains("Draft"))
    precondition(!json.contains("audio") && !json.contains("rules") && !json.contains("generation"))
    trial.start()
    precondition(trial.report == nil)
    feed()
    trial.stop()
    SpeechLink.requests.removeFirst().1(.init(text: "", route: "Nemotron", inferenceMS: 4))
    SpeechLink.requests.removeFirst().1(.init(text: words, route: "Parakeet", inferenceMS: 10))
    SpeechLink.requests.removeFirst().1(.init(text: "We left the bag outside.", route: "Nemotron", inferenceMS: 7))
    await trial.compareSteps(rules: rules, build: "43", experiment: fake)
    let shared = trial.report!
    precondition(shared.parakeet.recognition.transcript != shared.nemotron.recognition.transcript)
    precondition(shared.parakeet.cleaned == shared.nemotron.cleaned && shared.nemotron.reusedFormatting)
    precondition(shared.parakeet.formatting?.edge.elapsedMS == shared.nemotron.formatting?.edge.elapsedMS)
    precondition(shared.nemotron.recognition.modelMS == 11 && shared.parakeet.recognition.modelMS == 10)
    trial.clear()
    precondition(trial.report == nil)
    trial.start()
    feed()
    trial.stop()
    let batchText = "The change in version five point six is fifteen to twenty percent."
    let streamText = "The change in version 5 point six is fifteen to 20%."
    SpeechLink.requests.removeFirst().1(.init(text: "", route: "Nemotron", inferenceMS: 4))
    SpeechLink.requests.removeFirst().1(.init(text: batchText, route: "Parakeet", inferenceMS: 10))
    SpeechLink.requests.removeFirst().1(.init(text: streamText, route: "Nemotron", inferenceMS: 7))
    await trial.compareSteps(rules: [], build: "44", experiment: fake)
    let numbers = trial.report!
    precondition(numbers.parakeet.recognition.transcript == batchText)
    precondition(numbers.nemotron.recognition.transcript == streamText)
    for result in [numbers.parakeet, numbers.nemotron] {
      precondition(result.cleaned == "The change in version 5.6 is 15–20%.")
      precondition(result.skipped == FormatTrial.InputIssue.numbers.rawValue)
    }
    trial.clear()
    print("Parakeet and Nemotron preserve raw speech and share spoken number cleanup")
    await checkFormattingVariants()
    SpeechLink.disconnects = []
    c.begin(done)
    speak()
    c.releaseResources(unload: true)
    precondition(!c.hasAudio && !c.canRetry && SpeechLink.disconnects == [true])
    print("SpeechClient releaseResources disconnects and unloads passed")
    print("Comparison export, separate transcript stages, skip reasons and privacy passed")
    print("Identical engine inputs, timing, stream isolation, silence and stale comparisons passed")
    print("Nemotron streams, empty/stalled recovery, cancellation and rolling snapshots passed")
    print(
      "Both previews, Off, preference independence, full audio, failures and stale drafts passed")
    print(
      "Passed full resumption, cancellation, short-clip timeout, retry, both engine races and late callbacks"
    )
  }

  @MainActor static func checkFormattingVariants() async {
    let original = "We left the bag outside we came back later"
    let tokens = try! FormatTrial.parse(original)
    let fixed = "We left the bag outside.\n\nWe came back later."
    func checked(_ method: FormattingExperiment.Method, _ reply: String) -> FormattingExperiment.Outcome {
      FormattingExperiment.validate(method, input: original, reply: reply, tokens: tokens)
    }
    precondition(checked(.apple, fixed).text == fixed)
    precondition(checked(.apple, original).status == .accepted)
    for (reply, reason) in [
      ("", "No words"), ("  \n", "No words"),
      ("We left the bag outside we came back later tomorrow.", "Added"),
      ("We left the bag outside we came back.", "Dropped"),
      ("We left bag outside we came back later.", "Dropped"),
      ("We left the blue bag outside we came back later.", "Added"),
      ("We left the bag outside we came later back.", "Word 8")
    ] {
      let check = checked(.apple, reply)
      precondition(check.status == .rejected && check.rejectedSuggestion == reply)
      precondition(check.reason!.contains(reason) && check.text == nil)
    }
    precondition(checked(.edgeThenApple, "We left\n\nthe bag outside we came back later").reason!.contains("inside"))
    precondition(checked(.edgeThenApple, fixed).reason!.contains("punctuation"))
    let failEdge = FormattingExperiment { method, _, _ in
      switch method {
      case .edge: return "We came back later."
      case .apple: return fixed
      case .edgeThenApple: fatalError("Tried to format a rejected Edge result")
      case .appleCleanup: return nil
      }
    }
    let failed = try! await failEdge.run(original) { _ in }
    precondition(failed.edge.status == .rejected && failed.edge.rejectedSuggestion == "We came back later.")
    precondition(failed.apple.status == .accepted && failed.edgeThenApple.status == .skipped)
    precondition(failed.appleCleanup.status == .unavailable)
    let cancel = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await failEdge.run(original) { _ in fatalError("Cancelled trial continued") }
    }
    do {
      _ = try await cancel.value
      fatalError("Cancelled formatting completed")
    } catch is CancellationError {} catch { fatalError("Unexpected failure") }
    print("Five paths, punctuation recovery, rejected replies, unavailable models and cancellation passed")
  }
}
