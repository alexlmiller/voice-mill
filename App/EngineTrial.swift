import Combine
import Foundation

/// Recognition stays independent of dictionary cleanup, keyboard feedback and
/// the other engine. Only the post-processing pass uses dictionary rules.
@MainActor final class EngineTrial: ObservableObject {
  enum Stage { case idle, recording, processing, done }
  struct Reading: Encodable {
    let transcript: String?
    let afterStopMS: Int?
    let modelMS: Int?
    let status: String?
  }

  @Published private(set) var stage = Stage.idle
  @Published private(set) var parakeet: Reading?
  @Published private(set) var nemotron: Reading?
  @Published private(set) var progress: String?
  @Published private(set) var report: ComparisonReport?
  @Published private(set) var durationMS = 0
  @Published private(set) var error: String?

  private let makeLink: @MainActor () -> SpeechLink
  init(makeLink: @escaping @MainActor () -> SpeechLink) { self.makeLink = makeLink }

  private var stream: SpeechClient?
  private var batch: SpeechLink?
  private var generation = UUID()
  private var stopped = 0.0
  private var deadline: Task<Void, Never>?

  func start() {
    clear()
    stage = .recording
    let id = generation
    let client = SpeechClient(link: makeLink())
    let link = makeLink()
    stream = client
    batch = link
    client.beginComparison { [weak self] audio in
      guard let self, self.generation == id, self.stage == .processing else { return }
      self.durationMS = audio.count / 64
      link.decode(audio) { [weak self] result in
        guard let self, self.generation == id, self.stage == .processing else { return }
        self.parakeet = self.reading(result, streaming: false)
        self.completeIfReady()
      }
    } nemotron: { [weak self] result in
      guard let self, self.generation == id, self.stage == .processing else { return }
      if self.durationMS == 0 {
        self.clear(message: result.route == "no audio" ? nil : "Couldn’t convert the recording.")
        return
      }
      self.nemotron = self.reading(result, streaming: true)
      self.completeIfReady()
    }
    client.prepare(nemotron: true)
    link.warm()
  }

  // False ends an initially silent capture before either model can hallucinate.
  func append(_ packet: Data, rate: Double) -> Bool {
    guard stage == .recording, let stream else { return false }
    stream.append(packet, rate)
    if stream.silentStartExpired { clear(); return false }
    return true
  }

  func stop(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    guard stage == .recording else { return }
    stopped = time
    stage = .processing
    let id = generation
    deadline = Task { [weak self] in
      try? await Task.sleep(for: .seconds(45))
      guard !Task.isCancelled, let self, self.generation == id, self.stage == .processing else { return }
      let timeout = Reading(transcript: nil, afterStopMS: nil, modelMS: nil, status: "Timed out")
      if self.parakeet == nil { self.parakeet = timeout }
      if self.nemotron == nil { self.nemotron = timeout }
      self.completeIfReady()
    }
    stream?.finish()
  }

  private func reading(_ result: SpeechResult, streaming: Bool) -> Reading {
    let elapsed = max(0, Int(((ProcessInfo.processInfo.systemUptime - stopped) * 1000).rounded()))
    // The AU only sets engine=Nemotron for an actual stream. Fluid Speech (or legacy
    // Parakeet) can retry a broken channel or execute on the CPU without changing models.
    let route = result.route
    let valid = streaming ? route == "Nemotron" :
      (ModelStore.offlineEngineNames.contains(route) || route == "CPU" || route.hasPrefix("retry · "))
    guard valid, let text = result.text, !text.isEmpty else {
      return Reading(transcript: nil, afterStopMS: nil, modelMS: nil,
                     status: route == "timeout" ? "Timed out" : result.text == "" ? "No words" : "Engine unavailable")
    }
    return Reading(transcript: text, afterStopMS: elapsed, modelMS: result.inferenceMS,
                   status: route == "CPU" ? "CPU" : route.hasPrefix("retry · ") ? "Retried" : nil)
  }

  private func completeIfReady() {
    guard parakeet != nil, nemotron != nil else { return }
    releaseAudio()
    stage = .done
  }

  // Finish and release both recognizers before timing either formatter.
  // Serial runs keep the second formatter out of the first one's timing.
  func compareSteps(rules: [Rule], build: String, experiment: FormattingExperiment = .live) async {
    guard stage == .done, report == nil, let parakeet, let nemotron else { return }
    let id = generation
    defer { if generation == id { progress = nil } }
    do {
      let offlineTitle = ModelStore.preferredOfflineModel()?.id.displayName ?? "Fluid Speech"
      let first = try await ComparisonReport.Result.process(parakeet, rules: rules, experiment: experiment) { method in
        if self.generation == id { self.progress = offlineTitle + " · " + method.title }
      }
      guard generation == id, !Task.isCancelled else { return }
      let second = try await ComparisonReport.Result.process(
        nemotron, rules: rules, reusing: first, experiment: experiment
      ) { method in
        if self.generation == id { self.progress = "Nemotron · " + method.title }
      }
      guard generation == id, !Task.isCancelled else { return }
      report = ComparisonReport(build: build, recordingMS: durationMS, parakeet: first, nemotron: second)
    } catch { /* The user cancelled or left the comparison. */ }
  }

  private func releaseAudio() {
    generation = UUID()
    deadline?.cancel()
    deadline = nil
    stream?.cancel()
    stream = nil
    batch?.abandon()
    batch = nil
  }

  func clear(message: String? = nil) {
    releaseAudio()
    progress = nil
    report = nil
    parakeet = nil
    nemotron = nil
    durationMS = 0
    stage = .idle
    error = message
  }
}
