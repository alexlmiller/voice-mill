import SwiftUI

struct SettingsView: View {
  @Bindable var controller: AppController
  @ObservedObject var session: MeetingSession
  let resume: () -> Void
  @State private var showingFormatLab = false
  @State private var confirmClearHistory = false

  var body: some View {
    NavigationStack {
      Form {
        if session.phase == .review {
          Button(action: resume) {
            Label("Resume meeting review", systemImage: "chevron.left").fontWeight(.semibold)
          }
          .buttonStyle(.link)
        }
        MeetingSettingsSection(library: session.library)
        Section("Dictation") {
          NavigationLink("Hotkey & Recording") { Form { hotkeySection } }
          NavigationLink("Microphone & Audio") { Form { audioSection } }
          NavigationLink("App & Appearance") { Form { pillAndAppSection } }
          NavigationLink("Models & Formatting") { Form { modelsAndFormattingSection } }
          NavigationLink("Privacy & Permissions") {
            Form {
              privacyAndPermissionsSection
              editCountsSection
            }
          }
        }
        .disabled(MeetingSession.isSample)
      }
      .navigationTitle("Settings")
    }
    .formStyle(.grouped)
    .onAppear {
      guard !MeetingSession.isSample else { return }
      controller.refreshSystemStatus()
      controller.startPermissionPolling()
    }
    .onDisappear {
      controller.stopPermissionPolling()
    }
    .sheet(isPresented: $showingFormatLab) {
      FormatterLabSheet(controller: controller)
    }
    .confirmationDialog("Clear all local dictation history?", isPresented: $confirmClearHistory) {
      Button("Clear History", role: .destructive) { controller.clearAllHistory() }
    }
  }

  private var hotkeySection: some View {
    Section {
      HotkeyRecorderView(controller: controller)

      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text("Hold threshold")
          Spacer()
          Text("\(controller.prefs.hotkey.holdThresholdMS) ms")
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        Slider(
          value: Binding(
            get: { Double(controller.prefs.hotkey.holdThresholdMS) },
            set: { controller.prefs.hotkey.holdThresholdMS = Int($0.rounded()) }
          ),
          in: 150...500,
          step: 25
        )
      }

      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text("Double-tap window")
          Spacer()
          Text("\(controller.prefs.hotkey.doubleTapWindowMS) ms")
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        Slider(
          value: Binding(
            get: { Double(controller.prefs.hotkey.doubleTapWindowMS) },
            set: { controller.prefs.hotkey.doubleTapWindowMS = Int($0.rounded()) }
          ),
          in: 200...500,
          step: 25
        )
      }

      Toggle("Press Esc to cancel recording", isOn: $controller.prefs.hotkey.escapeToCancel)
      Toggle("Enable “scratch that” voice command", isOn: $controller.prefs.enableScratchThat)
      LabeledContent("Paste last transcript", value: "⌃⌘V")
    } header: {
      Text("Hotkey & Recording")
    }
  }

  private var audioSection: some View {
    Section {
      Picker("Microphone", selection: $controller.prefs.preferredMicUID) {
        Text("System Default").tag(String?.none)
        ForEach(controller.availableMics) { mic in
          HStack {
            Text(mic.name)
            if mic.isBluetooth { Text("(Bluetooth)") }
          }
          .tag(Optional(mic.uid))
        }
      }

      if controller.activeMicIsBluetooth {
        Label(
          "Using a Bluetooth mic can cause macOS to lower audio output quality while recording. Consider selecting the Built-in Microphone.",
          systemImage: "exclamationmark.triangle"
        )
        .font(.caption)
        .foregroundStyle(.orange)
      }

      Toggle("Play subtle start/stop sound cues", isOn: $controller.prefs.soundFeedback)

      Picker("Max hands-free duration", selection: $controller.prefs.maxHandsFreeMinutes) {
        Text("5 minutes").tag(5)
        Text("10 minutes").tag(10)
        Text("20 minutes").tag(20)
        Text("30 minutes").tag(30)
      }
    } header: {
      Text("Audio")
    }
  }

  private var pillAndAppSection: some View {
    Section {
      Picker("Floating pill visibility", selection: $controller.prefs.pillVisibility) {
        ForEach(PillVisibility.allCases) { mode in
          Text(mode.title).tag(mode)
        }
      }

      Picker("Pill position", selection: $controller.prefs.pillAnchor) {
        ForEach(PillAnchor.allCases) { anchor in
          Text(anchor.title).tag(anchor)
        }
      }

      Toggle("Show live rolling transcript drawer in hands-free mode", isOn: $controller.prefs.showLiveTranscriptDrawer)

      Toggle(
        "Launch Voice Mill at login",
        isOn: Binding(
          get: { controller.launchAtLoginEnabled },
          set: { controller.setLaunchAtLogin($0) }
        )
      )
    } header: {
      Text("Floating Bar & Startup")
    }
  }

  private var modelsAndFormattingSection: some View {
    Section {
      Picker("Speech engine", selection: $controller.prefs.speechEngine) {
        Text("Fluid Speech Pro (Highest accuracy · 25 languages)").tag(PreviewMode.parakeet)
        Text("Nemotron (True streaming)").tag(PreviewMode.nemotron)
        if controller.appleSpeechInstalled || controller.prefs.speechEngine == .apple {
          Text("Apple SpeechAnalyzer").tag(PreviewMode.apple)
        }
      }

      Picker("Unload models when idle", selection: $controller.prefs.idleUnloadMinutes) {
        Text("After 5 minutes").tag(5)
        Text("After 15 minutes").tag(15)
        Text("After 30 minutes").tag(30)
        Text("Keep warm in memory").tag(0)
      }

      modelRow(id: .fluidSpeechPro, title: "Fluid Speech Pro 0.6B Core ML")
      modelRow(id: .fluidSpeechMini, title: "Fluid Speech Mini Core ML (Fast English)")
      modelRow(id: .nemotron, title: "Nemotron 0.6B Core ML")
      LabeledContent("Apple On-Device Formatter (FoundationModels)") {
        statusBadge(available: controller.foundationModelAvailable, ok: "Available", bad: "Unavailable (Edge fallback)")
      }

      Toggle(
        "Fast Smart Clean (skip AI on clean short phrases)",
        isOn: Binding(
          get: { controller.prefs.usesFastPathCleanBlocks },
          set: { controller.prefs.usesFastPathCleanBlocks = $0 }
        )
      )

      Button("Open Formatter Lab…") {
        showingFormatLab = true
      }
    } header: {
      Text("On-Device Models & Formatting")
    } footer: {
      Text("All transcription and formatting execute locally on your Mac. If Apple Intelligence is turned off, Voice Mill automatically uses bundled Edge-Punct-Casing + trigram context.")
    }
  }

  private var privacyAndPermissionsSection: some View {
    Section {
      LabeledContent("Microphone") {
        if controller.microphoneAuthorized {
          statusBadge(available: true, ok: "Granted", bad: "")
        } else {
          Button("Grant Access") { controller.requestMicrophonePermission() }
        }
      }
      LabeledContent("Accessibility") {
        if controller.accessibilityTrusted {
          statusBadge(available: true, ok: "Granted", bad: "")
        } else {
          Button("Open Settings") { controller.requestAccessibilityPermission() }
        }
      }

      Toggle("Zero-Retention Privacy Mode for dictation", isOn: $controller.prefs.privacyMode)

      Picker("Local dictation history", selection: $controller.prefs.historyRetention) {
        ForEach(HistoryRetention.allCases) { option in
          Text(option.title).tag(option)
        }
      }
      .disabled(controller.prefs.privacyMode)

      HStack {
        Button("Clear History", role: .destructive) {
          confirmClearHistory = true
        }
        .disabled(controller.history.isEmpty)
        Spacer()
        Button("Reset Usage Counters") {
          controller.clearUsageStats()
        }
      }

      Button("Re-run Onboarding") {
        controller.prefs.completedOnboarding = false
      }
    } header: {
      Text("Privacy & Permissions")
    }
  }

  private var editCountsSection: some View {
    let counts = controller.editCounts
    return Section {
      Toggle("Measure dictation edits", isOn: Binding(
        get: { controller.prefs.measureEdits == true },
        set: { controller.prefs.measureEdits = $0 }
      ))
      .disabled(controller.prefs.privacyMode)
      if controller.prefs.privacyMode {
        Text("Measurement pauses in Zero-Retention Privacy Mode.").foregroundStyle(.secondary)
      }
      if let warning = controller.editStorageWarning {
        Label(warning, systemImage: "exclamationmark.triangle")
      }
      if counts.attempts > 0 {
        LabeledContent("Word edits per 100 words", value: counts.rateLabel)
        LabeledContent("Word edits", value: "\(counts.wordEdits) in \(counts.observableWords) words")
        LabeledContent("Observed dictations", value: "\(counts.observed) of \(counts.attempts)")
        LabeledContent("Unchanged", value: "\(counts.result(.unchanged))")
        LabeledContent("Capitalization only", value: "\(counts.caseOnly)")
        LabeledContent("Punctuation only", value: "\(counts.punctuationOnly)")
        LabeledContent("Other formatting", value: "\(counts.otherSurface)")
        LabeledContent("Wording changed", value: "\(counts.result(.wordEdit))")
        LabeledContent("Couldn’t verify", value: "\(counts.result(.unknown))")
        LabeledContent("Not inserted", value: "\(counts.result(.failed))")
        Button("Reset Edit Counts", role: .destructive) { controller.clearEditCounts() }
      }
    } header: {
      Text("Dictation Edits")
    } footer: {
      Text("Uses Accessibility to compare inserted text in the same field for up to 30 seconds. Only counts are saved on this Mac. The rate includes intentional edits and excludes unverified text, including changes to the first or last word.")
    }
  }

  private func modelRow(id: SpeechModelID, title: String) -> some View {
    let state = controller.modelDownloader.state(for: id)
    let statusLabel = controller.modelDownloader.statusLabel(for: id)
    return VStack(alignment: .leading, spacing: 6) {
      LabeledContent(title) {
        switch state {
        case .installed:
          HStack(spacing: 8) {
            statusBadge(available: true, ok: "Ready", bad: "")
            if ModelStore.isDownloaded(id) {
              Button("Remove", role: .destructive) {
                controller.modelDownloader.remove(id)
                controller.refreshSystemStatus()
              }
              .controlSize(.small)
            }
          }
        case .notInstalled:
          Button("Download") {
            controller.modelDownloader.start(id)
          }
          .controlSize(.small)
        case .downloading:
          Button("Cancel") {
            controller.modelDownloader.cancel(id)
          }
          .controlSize(.small)
        case .verifying:
          HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("Verifying SHA-256…")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        case .failed:
          Button("Retry") {
            controller.modelDownloader.start(id)
          }
          .controlSize(.small)
        }
      }
      if case let .downloading(fraction, written, total) = state {
        ProgressView(value: fraction)
          .progressViewStyle(.linear)
        Text(
          statusLabel
            ?? "\(MacModelDownloader.formatBytes(written)) / \(MacModelDownloader.formatBytes(total))"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
      } else if case let .failed(message) = state {
        Text(message)
          .font(.caption)
          .foregroundStyle(.orange)
      }
    }
  }

  private func statusBadge(available: Bool, ok: String, bad: String) -> some View {
    Label(available ? ok : bad, systemImage: available ? "checkmark.circle.fill" : "exclamationmark.circle")
      .font(.callout)
      .foregroundStyle(available ? VoiceMillTheme.accent : .orange)
  }
}

struct FormatterLabSheet: View {
  @Bindable var controller: AppController
  @Environment(\.dismiss) private var dismiss

  @State private var sampleText =
    "um so we should ship the mac app on Tuesday wait actually let's target Thursday instead because first we need to verify parakeet chunking second we should test slack and vs code paste and third we should run make check on https://example.com/pr/42"
  @State private var results: [(title: String, output: String, ms: Int)] = []
  @State private var running = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("On-Device Formatter Lab")
          .font(.title2.weight(.bold))
        Spacer()
        Button("Done") { dismiss() }
      }

      Text("Compare Literal, Faithful, and Smart Clean styles side-by-side using your current Dictionary and Snippets.")
        .font(.subheadline)
        .foregroundStyle(.secondary)

      TextEditor(text: $sampleText)
        .font(.body)
        .frame(height: 90)
        .padding(6)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
        )

      HStack {
        Button {
          runComparison()
        } label: {
          if running {
            ProgressView().controlSize(.small)
          } else {
            Label("Compare Modes", systemImage: "play.fill")
          }
        }
        .buttonStyle(.borderedProminent)
        .tint(VoiceMillTheme.accent)
        .disabled(running || sampleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Spacer()
      }

      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(results, id: \.title) { item in
            VStack(alignment: .leading, spacing: 4) {
              HStack {
                Text(item.title).font(.headline)
                Spacer()
                Text("\(item.ms) ms")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              Text(item.output)
                .font(.body)
                .textSelection(.enabled)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          }
        }
      }
    }
    .padding(20)
    .frame(width: 640, height: 540)
  }

  private func runComparison() {
    running = true
    let text = sampleText
    Task {
      results = await controller.compareFormattingModes(on: text)
      running = false
    }
  }
}
