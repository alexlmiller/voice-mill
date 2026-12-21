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
  func warm(nemotron: Bool = false) {}
  func abandon() {}
  static var chunks = [(Int, Int, Bool)]()
  func discard(_ id: String) {}
  func decode(_ pcm: Data, stream: String? = nil, offset: Int = 0, final: Bool = false, callback: @escaping SpeechClient.Completion) {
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
    for mode in [PreviewMode?.none, .parakeet, .apple] {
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
    precondition(values == ["", "", "", ""] && ApplePreview.cancelled)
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
    print("Nemotron incremental audio, stop during inference and recovery passed")
    print(
      "Both previews, Off, preference independence, full audio, failures and stale drafts passed")
    print(
      "Passed full resumption, cancellation, short-clip timeout, retry, both engine races and late callbacks"
    )
  }
}
