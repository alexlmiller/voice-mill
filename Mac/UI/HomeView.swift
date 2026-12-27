import SwiftUI

struct HomeView: View {
  @Bindable var controller: AppController
  @State private var scratchpad = ""
  @State private var searchText = ""
  @State private var expandedRawIDs = Set<UUID>()
  @State private var reformattingID: UUID?
  @State private var copiedID: UUID?
  @State private var dictionaryHeard = ""
  @State private var dictionaryIntended = ""
  @State private var dictionaryPronunciation = ""
  @State private var addingWordForEntry: TranscriptEntry?

  private var filteredHistory: [TranscriptEntry] {
    guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return controller.history }
    let q = searchText.lowercased()
    return controller.history.filter {
      $0.formattedText.lowercased().contains(q)
        || $0.rawText.lowercased().contains(q)
        || ($0.appName?.lowercased().contains(q) ?? false)
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        headerBar
        statsGrid
        permissionWarningBanner
        scratchpadCard
        recentHistorySection
      }
      .padding(24)
    }
    .navigationTitle("Home")
    .sheet(item: $addingWordForEntry) { _ in
      quickAddDictionarySheet
    }
  }

  private var headerBar: some View {
    HStack(alignment: .firstTextBaseline) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Voice Mill")
          .font(.largeTitle.weight(.bold))
        Text("Hold \(controller.prefs.hotkey.binding.displayName) to speak · Double-tap for hands-free · ⌃⌘V to paste last")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Toggle(isOn: $controller.prefs.privacyMode) {
        Label("Privacy Mode", systemImage: controller.prefs.privacyMode ? "lock.fill" : "lock.open")
      }
      .toggleStyle(.button)
      .tint(controller.prefs.privacyMode ? VoiceMillTheme.accent : nil)
      .help("Zero retention: disables local transcript history while enabled.")
    }
  }

  private var statsGrid: some View {
    HStack(spacing: 12) {
      statTile(title: "Words Today", value: "\(controller.stats.todayWords)", symbol: "text.word.spacing")
      statTile(
        title: "Average Speed",
        value: controller.stats.averageWPM > 0 ? "\(controller.stats.averageWPM) WPM" : "—",
        symbol: "gauge.with.needle"
      )
      statTile(
        title: "Time Saved",
        value: controller.stats.estimatedMinutesSaved > 0 ? "\(controller.stats.estimatedMinutesSaved) min" : "—",
        symbol: "clock"
      )
      statTile(title: "Total Words", value: "\(controller.stats.totalWords)", symbol: "waveform")
    }
  }

  private func statTile(title: String, value: String, symbol: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(title, systemImage: symbol)
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
      Text(value)
        .font(.title2.weight(.semibold).monospacedDigit())
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  @ViewBuilder
  private var permissionWarningBanner: some View {
    if !controller.microphoneAuthorized || !controller.accessibilityTrusted {
      HStack(spacing: 12) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.title3)
          .foregroundStyle(.orange)
        VStack(alignment: .leading, spacing: 2) {
          Text("Permissions Needed")
            .font(.headline)
          Text(
            !controller.microphoneAuthorized
              ? "Grant Microphone access so Voice Mill can capture audio."
              : "Grant Accessibility access so global hotkeys and auto-paste work across every app."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        Spacer()
        if !controller.microphoneAuthorized {
          Button("Allow Microphone") { controller.requestMicrophonePermission() }
            .buttonStyle(.borderedProminent)
            .tint(VoiceMillTheme.accent)
        }
        if !controller.accessibilityTrusted {
          Button("Enable Accessibility") { controller.requestAccessibilityPermission() }
            .buttonStyle(.borderedProminent)
            .tint(VoiceMillTheme.accent)
        }
      }
      .padding(14)
      .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
  }

  private var scratchpadCard: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label("Quick Try Scratchpad", systemImage: "square.and.pencil")
          .font(.headline)
        Spacer()
        if !scratchpad.isEmpty {
          Button("Copy") { controller.copyText(scratchpad) }
            .buttonStyle(.bordered)
            .controlSize(.small)
          Button("Clear") { scratchpad = "" }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
      }
      TextEditor(text: $scratchpad)
        .font(.body)
        .frame(height: 92)
        .padding(8)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
        )
    }
    .padding(16)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  private var recentHistorySection: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Recent Dictations")
          .font(.title3.weight(.semibold))
        Spacer()
        if !controller.history.isEmpty {
          TextField("Search transcripts…", text: $searchText)
            .textFieldStyle(.roundedBorder)
            .frame(width: 220)
        }
      }

      if controller.prefs.privacyMode || controller.prefs.historyRetention == .off {
        ContentUnavailableView(
          "Zero-Retention Privacy Mode Active",
          systemImage: "lock.shield",
          description: Text("Transcripts are not stored on disk. Turn off Privacy Mode or adjust retention in Settings to keep recoverable dictation history.")
        )
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
      } else if filteredHistory.isEmpty {
        ContentUnavailableView(
          controller.history.isEmpty ? "No Dictations Yet" : "No Matching Dictations",
          systemImage: "waveform",
          description: Text(
            controller.history.isEmpty
              ? "Hold \(controller.prefs.hotkey.binding.displayName) or double-tap to start dictating in any app."
              : "Try a different search term."
          )
        )
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
      } else {
        LazyVStack(spacing: 10) {
          ForEach(filteredHistory) { entry in
            historyRow(entry)
          }
        }
      }
    }
  }

  private func historyRow(_ entry: TranscriptEntry) -> some View {
    let showRaw = expandedRawIDs.contains(entry.id)
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Text(entry.createdAt, style: .relative)
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
        if let app = entry.appName, !app.isEmpty {
          Text("· \(app)")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        Text("· \(entry.wordCount) words · \(entry.formattingMS) ms")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
        Text(entry.style.depth.title)
          .font(.caption2.weight(.semibold))
          .padding(.horizontal, 7)
          .padding(.vertical, 2)
          .background(VoiceMillTheme.accent.opacity(0.14), in: Capsule())
          .foregroundStyle(VoiceMillTheme.accent)
        Spacer()

        Button {
          controller.copyText(showRaw ? entry.rawText : entry.formattedText)
          copiedID = entry.id
          Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copiedID == entry.id { copiedID = nil }
          }
        } label: {
          Label(copiedID == entry.id ? "Copied" : "Copy", systemImage: copiedID == entry.id ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Menu {
          Button("Re-format as Formal") { reformatEntry(entry, style: .formalDefault) }
          Button("Re-format as Casual") { reformatEntry(entry, style: .casualDefault) }
          Button("Re-format as Technical") { reformatEntry(entry, style: .technicalDefault) }
          Button("Re-format as Faithful (Verbatim)") {
            var s = entry.style
            s.depth = .faithful
            reformatEntry(entry, style: s)
          }
          Divider()
          Button(showRaw ? "Show Formatted" : "Compare Raw ASR") {
            if showRaw { expandedRawIDs.remove(entry.id) } else { expandedRawIDs.insert(entry.id) }
          }
          Button("Add Custom Word to Dictionary…") {
            dictionaryHeard = ""
            dictionaryIntended = ""
            dictionaryPronunciation = ""
            addingWordForEntry = entry
          }
          Divider()
          Button("Delete", role: .destructive) {
            controller.deleteHistoryEntry(entry)
          }
        } label: {
          if reformattingID == entry.id {
            ProgressView().controlSize(.small)
          } else {
            Image(systemName: "ellipsis.circle")
          }
        }
        .menuStyle(.borderlessButton)
        .frame(width: 24)
      }

      Text(entry.formattedText)
        .font(.body)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)

      if showRaw {
        VStack(alignment: .leading, spacing: 4) {
          Text("Raw Speech Output (\(entry.engineName))")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
          Text(entry.rawText)
            .font(.callout)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
    }
    .padding(14)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  private func reformatEntry(_ entry: TranscriptEntry, style: StyleProfile) {
    reformattingID = entry.id
    Task {
      _ = await controller.reformat(entry, with: style)
      reformattingID = nil
    }
  }

  private var quickAddDictionarySheet: some View {
    let intendedTrimmed = dictionaryIntended.trimmingCharacters(in: .whitespacesAndNewlines)
    let heardTrimmed = dictionaryHeard.trimmingCharacters(in: .whitespacesAndNewlines)
    let pronTrimmed = dictionaryPronunciation.trimmingCharacters(in: .whitespacesAndNewlines)

    return VStack(alignment: .leading, spacing: 14) {
      Text("Add Word to Dictionary")
        .font(.headline)

      if let entry = addingWordForEntry {
        Text("From: “\(String(entry.formattedText.prefix(90)))\(entry.formattedText.count > 90 ? "…" : "")”")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }

      VStack(alignment: .leading, spacing: 8) {
        TextField("Spell as (e.g. Kubernetes)", text: $dictionaryIntended)
          .textFieldStyle(.roundedBorder)
        TextField("When heard (optional, e.g. kuber netes)", text: $dictionaryHeard)
          .textFieldStyle(.roundedBorder)
        TextField("Sounds like (optional phonetic hint)", text: $dictionaryPronunciation)
          .textFieldStyle(.roundedBorder)
      }

      Text("Leave “When heard” blank to enforce exact capitalization and protect this spelling from rewriting.")
        .font(.caption)
        .foregroundStyle(.secondary)

      HStack {
        Spacer()
        Button("Cancel") { addingWordForEntry = nil }
        Button("Add") {
          guard !intendedTrimmed.isEmpty else { return }
          let effectiveHeard = heardTrimmed.isEmpty ? intendedTrimmed.lowercased() : heardTrimmed
          let newRule = Rule(
            heard: effectiveHeard,
            intended: intendedTrimmed,
            pronunciation: pronTrimmed.isEmpty ? nil : pronTrimmed
          )
          controller.prefs.rules = Rule.merged(existing: controller.prefs.rules, incoming: [newRule]).rules
          addingWordForEntry = nil
        }
        .buttonStyle(.borderedProminent)
        .tint(VoiceMillTheme.accent)
        .disabled(intendedTrimmed.isEmpty)
      }
    }
    .padding(20)
    .frame(width: 400)
  }
}
