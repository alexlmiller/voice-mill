import SwiftUI

private struct DisplayReader: UIViewRepresentable {
  @Binding var layout: TypingLayout?
  final class Reader: UIView {
    var report: ((TypingLayout?) -> Void)?
    override func didMoveToWindow() {
      super.didMoveToWindow()
      setNeedsLayout()
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      guard window != nil else { return }
      let value = TypingLayout.current(in: self)
      DispatchQueue.main.async { [weak self] in self?.report?(value) }
    }
  }
  func makeUIView(context: Context) -> Reader { Reader() }
  func updateUIView(_ view: Reader, context: Context) {
    view.report = { if $0 != layout { layout = $0 } }
  }
}

extension PracticeRound {
  fileprivate func openField() -> Bool {
    Vault.save(Self.replyKey, PracticeReply?.none)
      && Vault.save(Self.speechReadyKey, UUID?.none)
      && Vault.save(Self.requestKey, self)
  }
  fileprivate func closeField() {
    guard let ticket = Vault.read(Self.requestKey, initial: PracticeRound?.none) ?? nil,
      ticket.id == id
    else { return }
    Vault.save(Self.requestKey, PracticeRound?.none)
    Vault.save(Self.replyKey, PracticeReply?.none)
    Vault.save(Self.speechReadyKey, UUID?.none)
  }
}

struct PracticeView: View {
  @Binding var prefs: Preferences
  private let mode: PracticeMode
  private let embedded: Bool
  @State private var book = PracticeBook()
  @State private var round: PracticeRound?
  @State private var next: PracticeRound?
  @State private var layout: TypingLayout?
  @State private var confirm = false
  @State private var problem = false
  private var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?" }
  private var results: [PracticeScore] { book.scores.filter { $0.mode == mode } }

  init(prefs: Binding<Preferences>, initialMode: PracticeMode = .type, embedded: Bool = false) {
    _prefs = prefs
    self.mode = initialMode
    self.embedded = embedded
  }

  var body: some View {
    Group {
      if embedded {
        content
          .navigationTitle(mode == .type ? "Typing calibration" : "Speech test")
          .navigationBarTitleDisplayMode(.inline)
      } else {
        NavigationStack {
          content
            .navigationTitle("Typing calibration")
        }
      }
    }
    .background(DisplayReader(layout: $layout))
    .onAppear { load() }
    .fullScreenCover(item: $round, onDismiss: plan) { first in
      PracticeEditor(round: first, build: build, save: save, prepare: prepare)
    }
    .confirmationDialog("Reset all calibration history and learned key patterns?", isPresented: $confirm) {
      Button("Reset calibration", role: .destructive) {
        if Vault.save(PracticeRound.requestKey, PracticeRound?.none),
          Vault.save(PracticeRound.replyKey, PracticeReply?.none),
          Vault.save(PracticeRound.speechReadyKey, UUID?.none),
          Vault.save(PracticeRound.historyKey, PracticeBook())
        {
          book = PracticeBook()
          plan()
          prefs.keyBias = nil
          prefs.layoutBias = nil
          prefs.layoutBiasDisabled = nil
          Vault.save(Vault.spatial, SpatialProfiles())
        } else {
          problem = true
        }
      }
    }
    .alert("Could not access calibration history", isPresented: $problem) {
      Button("Retry") { load() }
    }
  }

  private var content: some View {
    List {
      if let next {
        let latest = book.latestRun(mode, build: build)
        Section {
          VStack(alignment: .leading, spacing: 14) {
            if let latest, latest.scores.count == PracticeRound.prompts.count {
              Label(
                "All \(latest.scores.count) phrases saved", systemImage: "checkmark.circle.fill"
              )
              .foregroundStyle(.tint)
              Button {
                start(next)
              } label: {
                HStack(spacing: 8) {
                  Image(systemName: mode == .type ? "keyboard" : "waveform")
                  Text(mode == .type ? "Calibrate again" : "Start another set")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
              }.buttonStyle(.borderedProminent).controlSize(.large)
              ShareLink(item: latest.report) {
                HStack(spacing: 8) {
                  Image(systemName: "square.and.arrow.up")
                  Text("Share \(latest.scores.count) results")
                }
                .frame(maxWidth: .infinity)
              }.buttonStyle(.bordered)
            } else {
              if mode == .type, let layout {
                let count = book.patterns(for: layout).count
                HStack {
                  Text(layout.label).font(.subheadline.weight(.medium))
                  Spacer()
                  if count > 0 {
                    Text("\(count) phrases").font(.subheadline).foregroundStyle(.secondary)
                      .monospacedDigit()
                  }
                }
              }
              Button {
                start(next)
              } label: {
                HStack(spacing: 8) {
                  Image(systemName: mode == .type ? "keyboard" : "waveform")
                  Text(
                    next.index == 0
                      ? (mode == .type ? "Start typing calibration" : "Start \(PracticeRound.prompts.count) phrases")
                      : "Resume · \(next.index + 1) of \(PracticeRound.prompts.count)"
                  )
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
              }.buttonStyle(.borderedProminent).controlSize(.large)
            }
          }.padding(.vertical, 6)
        }
      }

      if mode == .type, let layout {
        let patterns = book.patterns(for: layout)
        let calibrated = prefs.patterns(for: layout) != nil
        Section("Personalization") {
          Toggle(
            "Adapt to my typing",
            isOn: Binding(
              get: { calibrated },
              set: { on in
                if on {
                  prefs.layoutBiasDisabled?[layout.rawValue] = nil
                  prefs.setPatterns(patterns.boosts, for: layout)
                } else {
                  var disabled = prefs.layoutBiasDisabled ?? [:]
                  disabled[layout.rawValue] = true
                  prefs.layoutBiasDisabled = disabled
                  prefs.setPatterns(nil, for: layout)
                }
              })
          ).disabled(!calibrated && patterns.boosts.isEmpty)
          if patterns.recurring.isEmpty {
            LabeledContent(
              "Learned key patterns",
              value: patterns.count > 0 ? "None needed" : "Not calibrated")
          } else {
            ForEach(patterns.recurring.prefix(5), id: \.code) { pair in
              LabeledContent(label(pair.code), value: "\(pair.hits)×").monospacedDigit()
            }
          }
        }
      }

      if !results.isEmpty || !book.scores.isEmpty {
        Section {
          NavigationLink {
            historyView
          } label: {
            LabeledContent("Calibration history", value: "\(results.count)")
              .monospacedDigit()
          }
          Button("Reset calibration", role: .destructive) { confirm = true }
        }
      }
    }
  }

  private var historyView: some View {
    List {
      if mode == .type, let layout {
        let taps = book.tapErrors(
          build: build, layout: layout, hand: prefs.hand ?? 0, wide: false)
        if taps.units > 0 {
          Section {
            let rate = Double(taps.errors) / Double(taps.units)
            LabeledContent("Raw tap errors · \(layout.label)") {
              Text("\(taps.errors) / \(taps.units) · \(rate, format: .percent.precision(.fractionLength(1)))")
                .monospacedDigit()
            }
          } footer: {
            Text("Unedited phrases before autocorrect on this build and layout.")
          }
        }
      }
      if !results.isEmpty {
        Section("Recent phrases") {
          ForEach(results.prefix(10)) { row in
            NavigationLink {
              List {
                if row.comparison == nil {
                  Section { Text(row.prompt).font(.headline) }
                }
                Section { PracticeDetails(score: row) }
              }.navigationTitle("Build \(row.build)")
            } label: {
              HStack {
                Text("Phrase \(row.index + 1) · Build \(row.build)")
                Spacer()
                Text(row.interrupted ? "Partial" : "\(row.accuracy)%").monospacedDigit()
                  .foregroundStyle(.secondary)
              }
            }
          }
        }
      }
      if !book.scores.isEmpty {
        Section {
          if let latest = book.latestRun(mode, build: build),
            latest.scores.count == PracticeRound.prompts.count
          {
            ShareLink(item: latest.report) {
              Label("Share \(latest.scores.count) results", systemImage: "square.and.arrow.up")
            }
          }
          ShareLink(item: book.report) {
            Label("Share calibration summary", systemImage: "square.and.arrow.up")
          }
        }
      }
    }
    .navigationTitle("History")
    .navigationBarTitleDisplayMode(.inline)
  }

  private func load() {
    guard let history = Vault.read(PracticeRound.historyKey, initial: PracticeBook()) else {
      problem = true
      return
    }
    book = history
    book.scores.removeAll { !PracticeRound.prompts.indices.contains($0.index) }
    book.prepareProfiles()
    plan()
  }
  private func plan() {
    next = book.start(mode, build: build)
  }
  private func prepare(_ ticket: PracticeRound) -> PracticeRound {
    var ticket = ticket
    ticket.tapTraining = book.training(for: ticket)
    return ticket
  }
  private func start(_ ticket: PracticeRound) {
    // A list row can remain visible longer than a ticket's five-minute lifetime.
    let fresh = prepare(ticket.renewed())
    guard fresh.openField() else {
      problem = true
      return
    }
    round = fresh
  }
  private func save(_ score: PracticeScore) -> Bool {
    var changed = book
    changed.add(score)
    guard Vault.save(PracticeRound.historyKey, changed) else { return false }
    book = changed
    if let layout = score.signals?.layout {
      let boosts = book.patterns(for: layout).boosts
      if prefs.patterns(for: layout) != nil {
        prefs.setPatterns(boosts, for: layout)
      } else if !boosts.isEmpty && prefs.layoutBiasDisabled?[layout.rawValue] != true {
        prefs.setPatterns(boosts, for: layout)
      }
      if let groups = score.signals?.tapGroups, !groups.isEmpty {
        var profiles = Vault.read(Vault.spatial, initial: SpatialProfiles()) ?? SpatialProfiles()
        profiles.merge(groups, for: layout)
        Vault.save(Vault.spatial, profiles)
      }
    }
    return true
  }
  private func label(_ code: String) -> String {
    func name(_ ch: Character) -> String {
      ch == " " ? "Space" : ch == "-" ? "Missing" : ch.uppercased()
    }
    guard let first = code.first, let last = code.last else { return "" }
    if first == "-" { return "Extra " + name(last) }
    return name(first) + " → " + name(last)
  }
}

// Keep the cover in place throughout the run. Replacing the field resets
// focus, the reply deadline, typing timers and any marked live draft together.
private struct PracticeEditor: View {
  @State var round: PracticeRound
  let build: String
  let save: (PracticeScore) -> Bool
  let prepare: (PracticeRound) -> PracticeRound
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @State private var pending: PracticeScore?
  @State private var problem: String?

  var body: some View {
    NavigationStack {
      PracticeField(round: round, build: build) { result in
        guard result.id == round.id, phase != .background else { return }
        pending = result
        advance()
      } retry: { message in
        problem = message
      } cancel: {
        dismiss()
      }.id(round.id)
    }
    .onChange(of: phase) {
      if phase == .background {
        round.closeField()
        dismiss()
      }
    }
    .onDisappear { round.closeField() }
    .alert(
      "Calibration paused",
      isPresented: Binding(
        get: { problem != nil }, set: { if !$0 { problem = nil } })
    ) {
      Button(pending == nil ? "Retry phrase" : "Retry save") { advance() }
      Button("End test", role: .cancel) { dismiss() }
    } message: {
      Text(problem ?? "")
    }
  }

  private func advance() {
    let next: PracticeRound
    if let pending {
      guard save(pending) else {
        problem = "Couldn’t save this result."
        return
      }
      round.closeField()
      guard let following = round.next() else {
        dismiss()
        return
      }
      next = prepare(following)
    } else {
      round.closeField()
      next = prepare(round.renewed())
    }
    guard next.openField() else {
      problem = "Couldn’t open the next test field."
      return
    }
    pending = nil
    round = next
  }
}

private struct PracticeField: View {
  let round: PracticeRound
  let build: String
  let complete: (PracticeScore) -> Void
  let retry: (String) -> Void
  let cancel: () -> Void
  @FocusState private var focused: Bool
  @State private var response = ""
  @State private var start: TimeInterval?
  @State private var elapsed = 0
  @State private var submitted: String?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Text(round.prompt).font(.title2.weight(.semibold))
          .fixedSize(horizontal: false, vertical: true)
        TextField(
          round.mode == .type ? "Type the phrase" : "Voice Mill mic", text: $response,
          axis: .vertical
        )
        .textContentType(UITextContentType(rawValue: round.marker))
        .textInputAutocapitalization(.sentences)
        .font(.title3).lineLimit(2...4).focused($focused).privacySensitive()
        .padding(14).background(.background, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(.tint.opacity(0.6)))
        .disabled(submitted != nil)
        .onChange(of: response) {
          guard submitted == nil else { return }
          if round.mode == .type && response.hasSuffix("\n") {
            if round.submission(response) != nil { submit() } else { response = "" }
            return
          }
          let now = ProcessInfo.processInfo.systemUptime
          if start == nil && !response.isEmpty { start = now }
          if let start { elapsed = Int(max(0, now - start) * 1000) }
        }
        if submitted != nil { ProgressView().frame(maxWidth: .infinity) }
      }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22).padding(.vertical, 12)
    }.background(Color(uiColor: .systemGroupedBackground))
      .navigationTitle(
        round.mode.rawValue + " · \(round.index+1) of \(PracticeRound.prompts.count)"
      )
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("End test", action: cancel).disabled(submitted != nil)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(round.action, action: submit)
            .disabled(submitted != nil || round.submission(response) == nil)
        }
      }
      .onAppear { focused = true }
      .task(id: round.mode == .speak ? response : "") {
        // A preview can have exactly the same value as the final insertion.
        // Wait for the keyboard's round-specific completion, never a text match.
        guard round.mode == .speak, !response.isEmpty else { return }
        while !Task.isCancelled, submitted == nil, round.active() {
          do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
          guard !Task.isCancelled, submitted == nil else { return }
          if round.canAutoSubmit(
            Vault.read(PracticeRound.speechReadyKey, initial: UUID?.none) ?? nil)
          {
            submit()
            return
          }
        }
      }
      .task(id: submitted) {
        guard let submitted else { return }
        for _ in 0..<24 {
          guard !Task.isCancelled else { return }
          if let reply = Vault.read(PracticeRound.replyKey, initial: PracticeReply?.none) ?? nil,
            reply.id == round.id
          {
            guard round.active(), reply.signals.interrupted != true,
              round.mode == .type || reply.signals.speechEdits != nil
            else {
              retry("Voice Mill didn’t capture the whole phrase. Earlier results are saved.")
              return
            }
            var checked = round
            checked.checking = true
            complete(
              PracticeScore(
                checked, response: submitted, elapsed: elapsed, build: build, reply: reply))
            return
          }
          do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        retry("No measurements arrived. Select Voice Mill for this phrase.")
      }
  }
  private func submit() {
    guard submitted == nil, let value = round.submission(response) else { return }
    var ending = round
    ending.checking = true
    guard round.active(), Vault.save(PracticeRound.requestKey, ending) else {
      retry("The test field expired or couldn’t be accessed.")
      return
    }
    submitted = value
    focused = false
  }
}

private struct PracticeDetails: View {
  let score: PracticeScore
  private func line(_ heading: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(heading).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        .privacySensitive().textSelection(.enabled)
    }
  }
  private func offset(_ value: Int, _ negative: String, _ positive: String) -> String {
    value == 0 ? "0%" : "\(value < 0 ? negative : positive) \(abs(value))%"
  }
  var body: some View {
    let d = score.typing ?? score.diff
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("\(score.accuracy)%").font(.largeTitle.bold()).monospacedDigit()
        Spacer()
        Text(
          score.typing != nil
            ? "Letters & spaces" : score.mode == .type ? "Character match" : "Word match"
        ).foregroundStyle(.secondary)
      }
      ProgressView(value: Double(score.accuracy), total: 100)
      if let layout = score.signals?.layout {
        LabeledContent("Layout", value: layout.label)
        if let wide = score.signals?.wideKeyGaps {
          LabeledContent("Key gaps", value: wide ? "Wide" : "Standard")
        }
      } else if score.signals?.mixedLayout == true {
        Text("Layout changed or unavailable. Excluded from key calibration.").font(.footnote)
      }
      if let comparison = score.comparison {
        if let prompt = comparison.spokenPrompt { line("Spoken prompt", prompt) }
        line("Target", comparison.target)
        if let taps = comparison.rawTaps { line("Original taps", taps) }
        if let speech = comparison.speech {
          line("Before cleanup", speech.recognized)
          line("After cleanup", speech.cleaned)
        }
        line("Final text", comparison.finalText)
        Divider()
      }
      if score.interrupted {
        Label(
          "Partial input. Only the field was scored. This round won’t change your key patterns.",
          systemImage: "keyboard.badge.ellipsis"
        ).font(.footnote).foregroundStyle(.secondary)
      }
      LabeledContent("Exact text", value: score.exact ? "Yes" : "No")
      if let punctuation = score.punctuationMatches {
        LabeledContent("Punctuation matched", value: punctuation ? "Yes" : "No")
      }
      LabeledContent(
        score.mode == .type ? "Character edits" : "Word edits", value: "\(d.errors) of \(d.units)")
      if score.mode == .type {
        LabeledContent("Missing · Extra", value: "\(d.missed) · \(d.extra)")
      }
      if let s = score.signals, !score.interrupted {
        if score.mode == .type {
          if s.usedMic == true {
            LabeledContent("Microphone", value: s.failures > 0 ? "Attempt failed" : "Used")
          } else if let raw = s.rawTyping ?? s.raw {
            LabeledContent("Edits before correction", value: "\(raw.errors)")
          } else {
            Text("Raw comparison unavailable after edits, swipes or suggestions.").font(.footnote)
              .foregroundStyle(.secondary)
          }
          LabeledContent(
            "Letters · Spaces · Deletes", value: "\(s.letters) · \(s.spaces) · \(s.deletes)")
          LabeledContent("Autocorrections", value: "\(s.corrections)")
          if let enabled = s.reviewNextEnabled {
            LabeledContent("Previous word repairs", value: enabled ? "\(s.previousWordRepairs ?? 0)" : "Off")
          }
          LabeledContent("Suggestions · Swipes", value: "\(s.choices) · \(s.swipes)")
          LabeledContent(
            "Touches · Edge · Canceled", value: "\(s.touches) · \(s.edges) · \(s.cancelled)")
          if s.touches > 0 {
            LabeledContent(
              "Mean offset",
              value: offset(s.dx / s.touches, "←", "→") + "   " + offset(s.dy / s.touches, "↑", "↓")
            )
          }
          if s.intervals > 0 {
            LabeledContent("Mean key interval", value: "\(s.intervalMS/s.intervals) ms")
          }
        } else {
          if let engine = s.engine { LabeledContent("Recognizer", value: engine) }
          if s.failures > 0 || (s.retries ?? 0) > 0 {
            LabeledContent("Failures · Retry offers", value: "\(s.failures) · \(s.retries ?? 0)")
          }
          if let n = s.speechEdits {
            LabeledContent("Word edits before manual changes", value: "\(n)")
          }
          if let ok = s.firstWordMatched {
            LabeledContent("First word matched", value: ok ? "Yes" : "No")
          }
          if let ok = s.nameMatched { LabeledContent("Name recognized", value: ok ? "Yes" : "No") }
          if let ok = s.paragraphMatched {
            LabeledContent("One blank line", value: ok ? "Yes" : "No")
          }
          if let ok = s.fillersRemoved {
            LabeledContent("No fillers left", value: ok ? "Yes" : "No")
          }
          if let n = s.firstAudioMS { LabeledContent("Mic to first audio", value: "\(n) ms") }
          if let n = s.micToStopMS { LabeledContent("Mic to stop", value: "\(n) ms") }
          if let n = s.firstDraftMS { LabeledContent("Mic to first draft", value: "\(n) ms") }
          if let n = s.finishMS { LabeledContent("Stop to insert", value: "\(n) ms") }
          if let n = s.recognitionMS {
            LabeledContent("Recognition after capture", value: "\(n) ms")
          }
        }
      } else if !score.interrupted {
        Text("Field score only. Voice Mill did not send keyboard measurements.").font(.footnote)
          .foregroundStyle(.secondary)
      }
    }.monospacedDigit().padding(.vertical, 4)
  }
}

#if DEBUG && targetEnvironment(simulator)
  // Exercise the production Keychain path on two simulators with isolated test keys.
  enum CalibrationProbe {
    static func run(_ action: String) throws {
      let settings = "probe." + Vault.settings
      let history = "probe." + PracticeRound.historyKey
      let result = URL.documentsDirectory.appendingPathComponent("calibration-result")
      var prefs = Preferences()
      var book = PracticeBook()
      if action == "clear" || action.hasPrefix("train-") {
        if action.hasPrefix("train-") {
          let pair = String(action.suffix(2))
          var pattern = KeyPatterns()
          for _ in 0..<3 { pattern.add([pair: 1]) }
          book.profiles = [TypingLayout.outerPortrait.rawValue: pattern]
          prefs.setPatterns(pattern.boosts, for: .outerPortrait)
        }
        guard Vault.save(settings, prefs), Vault.save(history, book) else {
          throw ReportError.unavailable
        }
      }
      guard let saved = Vault.read(settings, initial: Preferences()),
        let scores = Vault.read(history, initial: PracticeBook()),
        saved.patterns(for: .innerPortrait) == nil, saved.patterns(for: .outerLandscape) == nil,
        saved.patterns(for: .innerLandscape) == nil, !ReportStore.available,
        saved.rules.map(\.intended) == ["Voice Mill"],
        scores.patterns(for: .outerPortrait).boosts == (saved.patterns(for: .outerPortrait) ?? [])
      else { throw ReportError.invalid }
      let value = saved.patterns(for: .outerPortrait)?.first ?? "empty"
      try value.write(to: result, atomically: true, encoding: .utf8)
    }
  }
#endif
