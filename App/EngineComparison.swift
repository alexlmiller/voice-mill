import AVFoundation
import SwiftUI

struct EngineComparison: View {
  let rules: [Rule]
  private enum Step { case raw, cleaned, formatted }
  private typealias Variant = FormattingExperiment.Method
  @State private var step: Step = .raw
  @State private var variant: Variant = .edge
  @Environment(\.scenePhase) private var phase
  @Environment(\.dynamicTypeSize) private var typeSize
  @ObservedObject private var models = ModelDownloader.shared
  @StateObject private var trial = EngineTrial {
    SpeechLink {
      let bundle = Bundle.main.builtInPlugInsURL.flatMap {
        Bundle(url: $0.appendingPathComponent("VoiceMillSpeech.appex"))
      }
      return TranscriptionAUMessageChannel(resources: bundle)
    }
  }
  @State private var take: UUID?
  @State private var mic: ComparisonMic?
  @State private var started = Date()

  private var activeOfflineModel: SpeechModelID {
    ModelStore.preferredOfflineModel()?.id ?? .fluidSpeechMini
  }

  private var hasOfflineModel: Bool {
    models.state(for: .fluidSpeechPro) == .installed
      || models.state(for: .fluidSpeechMini) == .installed
      || models.state(for: .parakeet) == .installed
  }

  private var missingModels: [SpeechModelID] {
    var result: [SpeechModelID] = []
    if !hasOfflineModel {
      let target: SpeechModelID =
        models.state(for: .fluidSpeechPro).isBusy ? .fluidSpeechPro : .fluidSpeechMini
      result.append(target)
    }
    if models.state(for: .nemotron) != .installed {
      result.append(.nemotron)
    }
    return result
  }

  private var busy: Bool {
    take != nil || trial.stage == .processing || (trial.stage == .done && trial.report == nil)
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        controls
        if let message = trial.error {
          Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
        }
        if trial.stage == .done || trial.stage == .processing {
          results
          Text(explanation).font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if take == nil {
          Text("Nemotron streams as you speak. \(activeOfflineModel.displayName) transcribes the same audio when you stop. Compare keyboard cleanup, Edge, Apple, Edge followed by Apple, and an experimental rewrite. Everything runs on this iPhone.")
            .font(.subheadline).foregroundStyle(.secondary)
          Text("Up to 59 seconds. Audio stays in memory. Leaving clears the results.")
            .font(.footnote).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: 880)
      .padding()
      .frame(maxWidth: .infinity)
    }
    .background(Color(.systemGroupedBackground))
    .navigationTitle("Compare engines")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if busy { Button("Cancel") { cancel() } }
      else if trial.stage == .done { Button("Clear") { cancel() } }
    }
    .task(id: take) {
      if let id = take { await record(id) }
    }
    .task(id: trial.stage) {
      guard trial.stage == .done else { return }
      let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
      await trial.compareSteps(rules: rules, build: build)
      #if DEBUG && targetEnvironment(simulator)
        if ComparisonMic.useFixture, CommandLine.arguments.contains("--comparison-probe"),
          !Task.isCancelled, let json = trial.report?.json {
          try? Data(json.utf8).write(to: URL.cachesDirectory.appendingPathComponent("comparison-probe.json"),
            options: .withoutOverwriting)
        }
      #endif
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
      if mic != nil,
        note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
        cancel("Recording interrupted.")
      }
    }
    .onChange(of: phase) {
      if phase == .background || (phase == .inactive && mic != nil) { cancel() }
    }
    .onDisappear { cancel() }
  }

  @ViewBuilder private var controls: some View {
    if trial.stage == .recording {
      TimelineView(.periodic(from: started, by: 1)) { context in
        Text(Duration.seconds(max(0, Int(context.date.timeIntervalSince(started)))).formatted(.time(pattern: .minuteSecond)))
          .font(.title.monospacedDigit())
      }
      Button { mic?.stop() } label: {
        Label("Stop and compare", systemImage: "stop.fill").frame(maxWidth: .infinity)
      }.buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
    } else if trial.stage == .processing {
      ProgressView("Comparing on this iPhone")
    } else if take != nil {
      ProgressView("Starting microphone")
    } else if trial.stage == .done {
      if let report = trial.report {
        let layout = typeSize > .large
          ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
          if let json = report.json {
            ShareLink(item: json) {
              Label("Share results", systemImage: "square.and.arrow.up")
                .frame(maxWidth: .infinity, minHeight: 32)
            }.buttonStyle(.borderedProminent)
            .accessibilityHint("Shares transcripts, timings and rejected suggestions with reasons. Audio is excluded.")
          }
          Button(action: recordAgain) {
            Label("Record again", systemImage: "mic.fill")
              .frame(maxWidth: .infinity, minHeight: 32)
          }.buttonStyle(.bordered)
        }
      } else {
        ProgressView(trial.progress ?? "Comparing formatting").font(.subheadline)
      }
    } else {
      let missing = missingModels
      if !missing.isEmpty {
        VStack(spacing: 10) {
          ForEach(missing) { id in
            switch models.state(for: id) {
            case .downloading(let fraction, let written, let total):
              VStack(alignment: .leading, spacing: 6) {
                HStack {
                  Text("Downloading \(id.displayName)…").font(.subheadline)
                  Spacer()
                  Text("\(ModelDownloader.formatBytes(written)) / \(ModelDownloader.formatBytes(total))")
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                ProgressView(value: fraction)
              }
            case .verifying:
              ProgressView("Verifying \(id.displayName)…").font(.subheadline)
            case .failed(let msg):
              VStack(spacing: 4) {
                Button {
                  models.start(id)
                } label: {
                  Label("Retry \(id.displayName) download", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent)
                Text(msg).font(.footnote).foregroundStyle(.secondary)
              }
            default:
              let size = models.spec(for: id).map { " (\(ModelDownloader.formatBytes($0.archiveBytes)))" } ?? ""
              Button {
                models.start(id)
              } label: {
                Label("Download \(id.displayName)\(size)", systemImage: "arrow.down.circle")
                  .frame(maxWidth: .infinity)
              }.buttonStyle(.borderedProminent)
            }
          }
        }
      } else {
        Button(action: recordAgain) {
          Label("Record once", systemImage: "mic.fill").frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent).controlSize(.large)
      }
    }
  }

  private func recordAgain() {
    step = .raw
    variant = .edge
    trial.clear()
    take = UUID()
  }

  private var explanation: String {
    switch step {
    case .raw:
      return "After Stop measures the wait for each transcript. Model time includes work while you speak. Running both together can affect speed."
    case .cleaned:
      return "Keyboard cleanup removes fillers, handles spoken commands and applies your dictionary. Times cover cleanup alone."
    case .formatted:
      return "Times exclude keyboard cleanup. Both includes Edge and the following Apple pass. Results are previews only."
    }
  }

  private var results: some View {
    VStack(spacing: 12) {
      Text("Recording · \(Double(trial.durationMS) / 1000, specifier: "%.2f") s")
        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
      if let report = trial.report, report.parakeet.cleaned != nil || report.nemotron.cleaned != nil {
        Group {
          Picker("Step", selection: $step) {
            Text("Raw").tag(Step.raw)
            Text("Cleaned").tag(Step.cleaned)
            Text("Formatted").tag(Step.formatted)
          }
          if step == .formatted {
            Picker("Formatting", selection: $variant) {
              Text("Edge").tag(Variant.edge)
              Text("Apple").tag(Variant.apple)
              Text("Both").tag(Variant.edgeThenApple)
              Text("Rewrite").tag(Variant.appleCleanup)
            }
          }
        }.pickerStyle(.segmented)
        if step == .formatted {
          VStack(spacing: 4) {
            Text(variant.title).font(.subheadline.weight(.medium))
            if report.nemotron.reusedFormatting {
              Text("Same cleaned text · shared timings").font(.footnote).foregroundStyle(.secondary)
            }
          }
        }
      }
      let layout = typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(spacing: 12))
        : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
      layout {
        column(activeOfflineModel.displayName, trial.parakeet, trial.report?.parakeet)
        column("Nemotron", trial.nemotron, trial.report?.nemotron)
      }
      if trial.report != nil {
        Text("Sharing includes all transcripts, timings and rejected suggestions with reasons. Audio is excluded.")
          .font(.footnote).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private func column(_ title: String, _ reading: EngineTrial.Reading?, _ result: ComparisonReport.Result?) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title).font(.headline)
      if let reading {
        if let status = reading.status { note(status) }
        if step != .raw, let result, let cleaned = result.cleaned {
          if step == .cleaned {
            if let ms = result.cleanupMS {
              LabeledContent("Cleanup") { Text("\(ms, specifier: "%.1f") ms") }
                .font(.subheadline.monospacedDigit())
            }
            note(cleaned == reading.transcript ? "No changes" : "Text changed")
            transcript(cleaned)
          } else {
            formatted(result, cleaned)
          }
        } else if let raw = reading.transcript {
          metric("After Stop", reading.afterStopMS)
          metric("Model time", reading.modelMS)
          transcript(raw)
        }
      } else {
        ProgressView().accessibilityLabel("Transcribing")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder private func formatted(_ result: ComparisonReport.Result, _ cleaned: String) -> some View {
    if let outcome = result.formatting?[variant] {
      if let ms = outcome.totalMS {
        metric(variant == .edgeThenApple ? "Combined time" : "Time", ms)
        if variant == .edgeThenApple, let apple = outcome.elapsedMS {
          note("Apple · \(apple) ms")
        }
      }
      switch outcome.status {
      case .accepted:
        note(outcome.text == cleaned ? "No changes" : "Text changed")
      case .review:
        Label("Review rewrite", systemImage: "eye").font(.subheadline)
      case .rejected:
        Label("Rejected", systemImage: "exclamationmark.triangle").font(.subheadline)
      case .skipped: note("Skipped")
      case .unavailable: note("Unavailable")
      case .failed: note("Failed")
      }
      if let reason = outcome.reason { note(reason) }
      if let text = outcome.text { transcript(text) }
      if let reply = outcome.rejectedSuggestion, !reply.isEmpty {
        note("Rejected suggestion")
        transcript(reply)
      }
    } else {
      note(result.skipped ?? "Formatting skipped")
      note("Showing cleaned text")
      transcript(cleaned)
    }
  }

  private func note(_ text: String) -> some View {
    Text(text).font(.subheadline).foregroundStyle(.secondary)
  }

  @ViewBuilder private func transcript(_ text: String) -> some View {
    Divider()
    Text(text.isEmpty ? "No words after cleanup" : text)
      .textSelection(.enabled).privacySensitive().fixedSize(horizontal: false, vertical: true)
  }

  private func metric(_ label: String, _ ms: Int?) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      Text(ms.map { "\($0) ms" } ?? "—").font(.body.monospacedDigit().weight(.medium))
    }.accessibilityElement(children: .combine)
  }

  private func cancel(_ message: String? = nil) {
    take = nil
    mic?.stop()
    mic = nil
    trial.clear(message: message)
  }

  private func record(_ id: UUID) async {
    let allowed = await ComparisonMic.requestAccess()
    guard !Task.isCancelled, take == id else { return }
    guard allowed else { cancel("Microphone access is off for Voice Mill in Settings."); return }
    let input = ComparisonMic()
    mic = input
    defer { input.stop() }
    do {
      let packets = try input.start()
      started = Date()
      trial.start()
      // VoiceBuffer handles quiet packets. A missing input route may
      // never send a packet, so bound that wait independently.
      func stopAfter(_ delay: Duration) -> Task<Void, Never> {
        Task { @MainActor in
          try? await Task.sleep(for: delay)
          if !Task.isCancelled, take == id { input.stop() }
        }
      }
      let startup = stopAfter(.seconds(3))
      let limit = stopAfter(.seconds(59))
      defer { startup.cancel(); limit.cancel() }
      var received = false
      for try await packet in packets {
        guard !Task.isCancelled, take == id else { return }
        if !received {
          received = true
          startup.cancel()
        }
        if !trial.append(packet.bytes, rate: packet.rate) { break }
      }
      guard !Task.isCancelled, take == id else { return }
      input.stop()
      guard received else { cancel("No microphone input. Try recording again."); return }
      trial.stop(at: input.stopped ?? ProcessInfo.processInfo.systemUptime)
      mic = nil
      take = nil
    } catch {
      if take == id { cancel("Couldn’t record audio. Check your microphone and try again.") }
    }
  }
}
