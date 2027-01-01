import AVFoundation
import SwiftUI
#if VOICE_MILL_PERSONAL
  import UniformTypeIdentifiers

  private struct PersonalTypingTracesTransfer: Transferable {
    static var transferRepresentation: some TransferRepresentation {
      FileRepresentation(exportedContentType: .data) { _ in
        SentTransferredFile(try PersonalTypingTraceStore.exportToTemporaryFile())
      }
    }
  }
#endif

@main
struct VoiceMill: App {
  @StateObject private var session = MeetingSession()
  @State private var meetings = MeetingSession.isSample || UserDefaults.standard.bool(forKey: "LastTabMeetings")

  var body: some Scene {
    WindowGroup {
      TabView(selection: Binding(
        get: { meetings },
        set: { if !session.busyRecording { meetings = $0 } }
      )) {
        Tab("Meetings", systemImage: "person.2", value: true) {
          MeetingView(session: session)
        }
        Tab("Settings", systemImage: "gearshape", value: false) {
          Dashboard(session: session) { meetings = true }
        }
      }
      .onChange(of: meetings) {
        if !MeetingSession.isSample { UserDefaults.standard.set(meetings, forKey: "LastTabMeetings") }
      }
      .onAppear { if session.phase == .review { meetings = true } }
      .modifier(MeetingRefresh(library: session.library))
      .tint(
          Color(
            uiColor: .init(dynamicProvider: {
              $0.userInterfaceStyle == .dark
                ? .systemMint : UIColor(red: 0.00, green: 0.42, blue: 0.38, alpha: 1)
            })))
    }
  }
}

struct Dashboard: View {
  @ObservedObject var session: MeetingSession
  let resume: () -> Void

  @Environment(\.scenePhase) private var phase
  @StateObject private var models = ModelDownloader.shared
  @State private var prefs = Preferences()
  @State private var stats = Metrics()
  @State private var mic = false
  @State private var keyboardAdded = false
  @State private var fullAccessVerified = false
  @State private var preferredFluidModel: SpeechModelID =
    ModelStore.preferredOfflineModel()?.id ?? .fluidSpeechPro
  @State private var legacyParakeetBytes: Int64?
  @State private var backupReady = false
  @State private var installing = false
  @State private var downloadIssue = false
  @State private var trying = false
  @State private var scratch = ""
  @State private var problem = false
  @State private var reportIssue = false
  @State private var reset = false
  @State private var loaded = false
  @State private var editing: Rule?
  @State private var learned = PersonalWords()
  @State private var calibrationCount = 0
  #if VOICE_MILL_PERSONAL
    @State private var personalTypingTracesEnabled = PersonalTypingTraceStore.isEnabled()
    @State private var personalTypingTraceCount = PersonalTypingTraceStore.recordCount()
    @State private var confirmClearTraces = false
  #endif
  #if DEBUG
    @State private var probe = SpeechClient()
    @State private var probeResult = ""
  #endif

  private var parakeetReady: Bool {
    models.state(for: .fluidSpeechMini) == .installed
      || models.state(for: .fluidSpeechPro) == .installed
      || models.state(for: .parakeet) == .installed
  }
  private var needsSetup: Bool { !mic || !keyboardAdded || !parakeetReady }

  private var livePreviewOn: Binding<Bool> {
    Binding(
      get: { prefs.activePreview != nil },
      set: { on in
        if prefs.speechEngine == .nemotron {
          prefs.showNemotronDraft = on
        } else {
          prefs.livePreview = on ? prefs.speechEngine : nil
        }
      }
    )
  }

  var body: some View {
    NavigationStack {
      List {
        if session.phase == .review {
          Button("Resume meeting review") {
            session.browsing = false
            session.selectedMeeting = nil
            resume()
          }
        }
        if needsSetup && !MeetingSession.isSample {
          Section {
            setupRows
          } header: {
            Text("Setup")
          } footer: {
            Text(
              "To switch keyboards, tap \(Image(systemName: "globe")) at the bottom-left (or hold it) and choose Voice Mill."
            )
          }
        }

        MeetingSettingsSection(library: session.library)
        Section("Keyboard") {
          Toggle(
            "Autocorrect",
            isOn: Binding(get: { prefs.autoFix ?? true }, set: { prefs.autoFix = $0 }))
          Toggle(
            "Key haptics",
            isOn: Binding(get: { prefs.haptics ?? true }, set: { prefs.haptics = $0 }))
          NavigationLink("Typing options") { typingOptions }
        }

        Section {
          Toggle("Smart Clean", isOn: Binding(
            get: { prefs.smartClean == true }, set: { prefs.smartClean = $0 }))
          Toggle("Live preview", isOn: livePreviewOn)
          Toggle("Pause media while dictating", isOn: $prefs.interruptPlayback)
        } header: {
          Text("Dictation")
        } footer: {
          Text("Smart Clean fixes clear restarts and adds punctuation, paragraphs and lists on device when you finish dictating.")
          if prefs.activePreview != nil {
            Text("Live preview inserts drafts as you speak; the receiving app may retain them if you cancel.")
          }
        }

        Section("Personalization") {
          NavigationLink {
            PracticeView(prefs: $prefs, initialMode: .type, embedded: true)
          } label: {
            LabeledContent("Typing calibration") {
              if calibrationCount > 0 {
                Text("Calibrated").foregroundStyle(.secondary)
              }
            }
          }
          NavigationLink {
            dictionary
          } label: {
            LabeledContent("Dictionary") {
              let total = prefs.rules.count + learned.entries.count
              if total > 0 {
                Text("\(total)").foregroundStyle(.secondary).monospacedDigit()
              }
            }
          }
        }

        Section {
          NavigationLink {
            advanced
          } label: {
            Label("Advanced", systemImage: "wrench.and.screwdriver")
          }
          NavigationLink {
            privacy
          } label: {
            Label("Privacy & Licenses", systemImage: "hand.raised")
          }
        }

        #if DEBUG
          if !probeResult.isEmpty {
            Section { Text(probeResult).font(.footnote) }
          }
        #endif
      }
      .navigationTitle("Settings")
      .onAppear { refresh() }
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Try") {
            scratch = ""
            trying = true
          }
        }
      }
      .sheet(isPresented: $trying, onDismiss: {
        scratch = ""
        refresh()
      }) {
        TryKeyboardSheet(text: $scratch) {
          fullAccessVerified = true
        }
          .presentationDetents([.medium, .large])
      }
    }
    .onAppear {
      refresh()
      if !MeetingSession.isSample { models.ensureDefaultModelIfNeeded() }
      if loaded, prefs.layoutBias?.isEmpty == false,
        let history = Vault.read(PracticeRound.historyKey, initial: PracticeBook())
      {
        var updated = prefs
        history.refreshEnabledPatterns(in: &updated)
        if updated != prefs { prefs = updated }
      }
    }
    .task { backupReady = await LocalSpeech.installed() }
    #if DEBUG && targetEnvironment(simulator)
      .task {
        guard CommandLine.arguments.contains("--format-probe") else { return }
        let sample = "They had the other. Things we needed on the shelf."
        let result = try? await FormatTrial.compare(sample)
        let control = "The lid is on the pan. Tilt it a bit."
        let unchanged = try? await FormatTrial.compare(control)
        let padded = try? await FormatTrial.compare("  " + sample + " \n")
        let report = ["edge": result?.edgeAccepted == true, "context": EnglishContext.bundled != nil,
                      "padded": padded?.text == "  They had the other things we needed on the shelf. \n",
                      "clean": unchanged?.edgeAccepted == true && unchanged?.text == control,
                      "joined": result?.text == "They had the other things we needed on the shelf."]
        let file = URL.cachesDirectory.appendingPathComponent("format-probe.json")
        try? JSONEncoder().encode(report).write(to: file, options: .atomic)
      }
    #endif
    .onChange(of: prefs) { save() }
    .onChange(of: phase) { if phase == .active { refresh() } }
    .alert("Local storage is unavailable", isPresented: $problem) { Button("Retry") { refresh() } }
    #if DEBUG
      .task { if CommandLine.arguments.contains("--sample") { sample() } }
        #if targetEnvironment(simulator)
          .task {
            #if VOICE_MILL_PERSONAL
              if CommandLine.arguments.contains("--report-probe") {
                await ExportVoiceMillFeedback.probe()
              }
            #endif
            if let action = ProcessInfo.processInfo.environment["VOICE_MILL_CALIBRATION_PROBE"] {
              try? CalibrationProbe.run(action)
            }
            if CommandLine.arguments.contains("--live-probe") { try? await LiveProbe.run(probe) }
            if CommandLine.arguments.contains("--timed-probe") { try? await SpeedProbe.run(probe) }
          }
        #endif
    #endif
  }

  @ViewBuilder private var setupRows: some View {
    if mic {
      LabeledContent {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
      } label: {
        Label("Microphone", systemImage: "mic.fill")
      }
    } else {
      Button {
        if AVAudioApplication.shared.recordPermission == .undetermined {
          AVAudioApplication.requestRecordPermission { _ in
            DispatchQueue.main.async { refresh() }
          }
        } else {
          settings()
        }
      } label: {
        Label("Allow microphone", systemImage: "mic.fill")
      }
    }
    Button {
      settings()
    } label: {
      HStack {
        Label(
          keyboardAdded ? "Keyboard & Full Access" : "Add Keyboard & Full Access",
          systemImage: "keyboard"
        )
        Spacer()
        if keyboardAdded && fullAccessVerified {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
        } else if keyboardAdded {
          Text("Added · Check Full Access")
            .font(.footnote)
            .foregroundStyle(.secondary)
          Image(systemName: "arrow.up.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
        } else {
          Image(systemName: "arrow.up.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
      }
    }
    modelRow(
      ModelStore.preferredOfflineModel()?.id ?? .fluidSpeechMini,
      title: "Speech model",
      actionName: "Fluid Speech Mini",
      showRemove: false
    )
  }

  @ViewBuilder private func modelRow(
    _ id: SpeechModelID, title: String, actionName: String, showRemove: Bool
  ) -> some View {
    let state = models.state(for: id)
    let sizeText = models.spec(for: id).map { ModelDownloader.formatBytes($0.archiveBytes) } ?? ""
    switch state {
    case .installed:
      HStack {
        Label(title, systemImage: "waveform")
        Spacer()
        if showRemove {
          Text("Installed").foregroundStyle(.secondary)
          Button("Remove", role: .destructive) {
            models.remove(id)
            refresh()
          }
          .buttonStyle(.borderless)
          .font(.footnote)
        } else {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
        }
      }
    case .downloading(let fraction, let written, let total):
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Label("Downloading \(actionName)", systemImage: "arrow.down.circle")
          Spacer()
          Text("\(ModelDownloader.formatBytes(written)) / \(ModelDownloader.formatBytes(total))")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .monospacedDigit()
          Button("Cancel") { models.cancel(id) }
            .buttonStyle(.borderless)
            .font(.footnote)
        }
        ProgressView(value: fraction)
      }
      .padding(.vertical, 2)
    case .verifying:
      HStack {
        Label("Verifying \(actionName)…", systemImage: "checkmark.shield")
        Spacer()
        ProgressView()
      }
    case .failed(let message):
      VStack(alignment: .leading, spacing: 4) {
        Button {
          models.start(id)
        } label: {
          HStack {
            Label("Retry \(actionName)", systemImage: "arrow.clockwise")
            Spacer()
            if !sizeText.isEmpty {
              Text(sizeText).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
          }
        }
        Text(message).font(.footnote).foregroundStyle(.secondary)
      }
    case .notInstalled:
      Button {
        models.start(id)
      } label: {
        HStack {
          Label("Download \(actionName)", systemImage: "arrow.down.circle")
          Spacer()
          if !sizeText.isEmpty {
            Text(sizeText).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
          }
        }
      }
    }
  }

  func refresh() {
    guard !MeetingSession.isSample else { return }
    models.refresh()
    mic = AVAudioApplication.shared.recordPermission == .granted
    let keyboardID = AppIdentity.base + ".keyboard"
    let installed = (UserDefaults.standard.array(forKey: "AppleKeyboards") as? [String]) ?? []
    keyboardAdded = installed.contains(keyboardID)
    if !keyboardAdded { fullAccessVerified = false }
    preferredFluidModel = ModelStore.preferredOfflineModel()?.id ?? .fluidSpeechPro
    legacyParakeetBytes = ModelStore.onDiskBytes(for: .parakeet)
    guard let options = Vault.read(Vault.settings, initial: Preferences()),
      let learned = Vault.read(Vault.learned, initial: PersonalWords()),
      let stats = Vault.read(Vault.stats, initial: Metrics())
    else {
      problem = true
      return
    }
    reportIssue = Vault.read("reportError.v1", initial: false) ?? true
    let history = Vault.read(PracticeRound.historyKey, initial: PracticeBook()) ?? PracticeBook()
    calibrationCount = history.scores.filter { $0.mode == .type && !$0.interrupted }.count
    #if VOICE_MILL_PERSONAL
      personalTypingTracesEnabled = PersonalTypingTraceStore.isEnabled()
      personalTypingTraceCount = PersonalTypingTraceStore.recordCount()
    #endif
    self.prefs = options
    self.learned = learned
    self.stats = stats
    loaded = true
  }

  func save() {
    guard loaded else { return }
    if ReportStore.available && !prefs.tracking && prefs.reporting == true {
      setReports(false)
      return
    }
    if !Vault.save(Vault.settings, prefs) { problem = true }
  }

  // Foreground refreshes and background App Intent launches must never
  // change consent or reset a pending export.
  func setReports(_ on: Bool) {
    guard loaded, ReportStore.available else { return }
    var next = prefs
    if on { next.tracking = true }
    next.reporting = on
    do {
      try ReportStore.configure(enabled: on)
      guard Vault.save(Vault.settings, next) else {
        try ReportStore.configure(enabled: false)
        throw ReportError.unavailable
      }
      prefs = next
      if !on {
        reportIssue = false
        Vault.save("reportError.v1", false)
      }
    } catch { problem = true }
  }

  func forget(_ offsets: IndexSet) {
    var changed = learned
    changed.entries.remove(atOffsets: offsets)
    if Vault.save(Vault.learned, changed) { learned = changed } else { problem = true }
  }

  func settings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
  }

  func installAppleBackup() {
    installing = true
    Task {
      defer { installing = false }
      do { try await LocalSpeech.install() } catch { downloadIssue = true }
      backupReady = await LocalSpeech.installed()
      downloadIssue = !backupReady
    }
  }

  func option(_ name: String, _ key: WritableKeyPath<Preferences, Bool?>) -> some View {
    Toggle(
      name, isOn: Binding(get: { prefs[keyPath: key] ?? true }, set: { prefs[keyPath: key] = $0 }))
  }

  var typingOptions: some View {
    List {
      Section {
        Picker(
          "One-handed layout",
          selection: Binding(get: { prefs.hand ?? 0 }, set: { prefs.hand = $0 })
        ) {
          Text("Left").tag(-1)
          Text("Full").tag(0)
          Text("Right").tag(1)
        }
      }
      Section {
        option("Auto-capitalization", \.autoCap)
        option("Double-space period", \.period)
        option("Word and emoji suggestions", \.suggestions)
        option("Smart quotes and dashes", \.smart)
        option("iOS text replacements", \.replacements)
      }
    }
    .navigationTitle("Typing options")
    .navigationBarTitleDisplayMode(.inline)
  }

  var advanced: some View {
    List {
      Section {
        Picker("Speech model", selection: $prefs.speechEngine) {
          Text("Fluid Speech").tag(PreviewMode.parakeet)
          Text("Nemotron").tag(PreviewMode.nemotron)
          if backupReady || prefs.speechEngine == .apple {
            Text("Apple").tag(PreviewMode.apple)
          }
        }
        if prefs.speechEngine == .nemotron {
          Toggle("Stream live drafts", isOn: Binding(
            get: { prefs.showNemotronDraft == true }, set: { prefs.showNemotronDraft = $0 }))
          if models.state(for: .nemotron) != .installed {
            Text("Dictation uses Fluid Speech until Nemotron is downloaded.")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
        } else {
          Picker("Live preview model", selection: $prefs.livePreview) {
            Text("Off").tag(PreviewMode?.none)
            Text("Fluid Speech").tag(Optional(PreviewMode.parakeet))
            Text("Apple").tag(Optional(PreviewMode.apple))
          }
        }
        if models.state(for: .fluidSpeechMini) == .installed
          && models.state(for: .fluidSpeechPro) == .installed
        {
          Picker(
            "Active Fluid Speech",
            selection: Binding(
              get: {
                preferredFluidModel == .fluidSpeechMini ? SpeechModelID.fluidSpeechMini : .fluidSpeechPro
              },
              set: { choice in
                preferredFluidModel = choice
                ModelStore.setPreferredOfflineModel(choice)
              }
            )
          ) {
            Text("Mini (Fast English)").tag(SpeechModelID.fluidSpeechMini)
            Text("Pro (25 languages)").tag(SpeechModelID.fluidSpeechPro)
          }
        }
        modelRow(.fluidSpeechMini, title: "Fluid Speech Mini (Default)", actionName: "Fluid Speech Mini", showRemove: true)
        modelRow(.fluidSpeechPro, title: "Fluid Speech Pro (25 langs)", actionName: "Fluid Speech Pro", showRemove: true)
        modelRow(.nemotron, title: "Nemotron (Streaming)", actionName: "Nemotron", showRemove: true)
        if let legacyBytes = legacyParakeetBytes {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Label("Legacy Parakeet", systemImage: "internaldrive")
              Text("Superseded by Fluid Speech · \(ModelDownloader.formatBytes(legacyBytes))")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove", role: .destructive) {
              models.remove(.parakeet)
              refresh()
            }
            .buttonStyle(.borderless)
            .font(.footnote)
          }
        }
        if backupReady {
          LabeledContent("Apple offline backup", value: "Installed")
        } else {
          Button(installing ? "Downloading…" : "Download Apple offline backup") {
            installAppleBackup()
          }.disabled(installing)
          if downloadIssue {
            Text("Apple’s English speech model is unavailable.").font(.footnote)
              .foregroundStyle(.secondary)
          }
          if prefs.speechEngine == .apple {
            Button("Switch to Fluid Speech") { prefs.speechEngine = .parakeet }
          }
        }
        if let status = stats.lastSpeech {
          LabeledContent("Last dictation", value: status)
        }
      } header: {
        Text("Speech engine")
      } footer: {
        Text("Fluid Speech Mini is the fast English default; install Fluid Speech Pro for 25 languages. When both are installed, choose which one to use above. Nemotron streams while you speak and falls back to Fluid Speech.")
      }

      Section("Autocorrect") {
        option("Touch-aware autocorrect", \.spatialDecoder)
          .disabled(prefs.autoFix == false)
        option("Use next word for corrections", \.reviewNext)
          .disabled(prefs.autoFix == false)
      }

      Section("Diagnostics") {
        NavigationLink {
          feedback
        } label: {
          Label("Dictation feedback", systemImage: "chart.bar")
        }
        NavigationLink {
          EngineComparison(rules: prefs.rules)
        } label: {
          Label("Compare engines", systemImage: "waveform.badge.magnifyingglass")
        }
        NavigationLink {
          PracticeView(prefs: $prefs, initialMode: .speak, embedded: true)
        } label: {
          Label("Speech test", systemImage: "waveform")
        }
      }

      Section {
        Toggle("Track corrections locally", isOn: $prefs.tracking)
        if ReportStore.available {
          Toggle(
            isOn: Binding(
              get: { prefs.reporting == true && prefs.tracking },
              set: { setReports($0) })
          ) { Label("Encrypted reports", systemImage: "lock.doc") }
          if prefs.reporting == true && reportIssue {
            Label("Report history may be incomplete", systemImage: "exclamationmark.triangle")
              .foregroundStyle(.orange)
          }
        }
        #if VOICE_MILL_PERSONAL
          Toggle(
            isOn: Binding(
              get: { personalTypingTracesEnabled },
              set: { enabled in
                personalTypingTracesEnabled = enabled
                PersonalTypingTraceStore.setEnabled(enabled)
              })
          ) { Label("Personal typing traces", systemImage: "waveform.path.ecg") }
          LabeledContent("Stored typing traces") {
            Text("\(personalTypingTraceCount)")
              .foregroundStyle(.secondary)
              .monospacedDigit()
          }
          ShareLink(
            item: PersonalTypingTracesTransfer(),
            preview: SharePreview(
              PersonalTypingTraceStore.exportFilename,
              image: Image(systemName: "waveform.path.ecg")
            )
          ) {
            Label("Export typing traces", systemImage: "square.and.arrow.up")
          }
          .disabled(
            personalTypingTraceCount == 0 || !personalTypingTracesEnabled
              || !PersonalTypingTraceStore.available)
          Button("Clear traces", role: .destructive) {
            confirmClearTraces = true
          }
          .disabled(personalTypingTraceCount == 0)
        #endif
      } header: {
        Text("Local telemetry")
      } footer: {
        Text("Off by default. Enables a 30-second post-dictation feedback bar and records only local counts and timings.")
      }

      Section {
        setupRows
      } header: {
        Text("Setup & permissions")
      } footer: {
        Text(
          "To switch keyboards, tap \(Image(systemName: "globe")) at the bottom-left (or hold it) and choose Voice Mill."
        )
      }
    }
    .navigationTitle("Advanced")
    .navigationBarTitleDisplayMode(.inline)
    #if VOICE_MILL_PERSONAL
      .onAppear {
        personalTypingTracesEnabled = PersonalTypingTraceStore.isEnabled()
        personalTypingTraceCount = PersonalTypingTraceStore.recordCount()
      }
      .confirmationDialog("Clear typing traces?", isPresented: $confirmClearTraces) {
        Button("Clear traces", role: .destructive) {
          try? PersonalTypingTraceStore.clear()
          personalTypingTraceCount = PersonalTypingTraceStore.recordCount()
        }
      }
    #endif
  }

  var privacy: some View {
    List {
      Section("Full Access") {
        Text(
          "The keyboard uses a bundled WebKit page for microphone access and a local audio extension for recognition. Speech models are downloaded once over HTTPS from Voice Mill’s Cloudflare R2 CDN (with pinned Hugging Face fallback), verified by SHA-256 on device, and stored in the shared App Group container so app updates do not re-download them. After download, all dictation runs offline on this iPhone. If Apple is preferred, Fluid Speech also starts after half a second or on failure. The first successful result wins. Nemotron streams locally and falls back to Fluid Speech if needed. For Fluid Speech, installed Apple speech can help on failure or after a 1.25-second wait on a short clip. An unsuccessful recording stays in memory for retry for up to two minutes while this keyboard and field stay open. Dictation audio and text stay on this device. Meetings use temporary local audio until review ends. Saved meeting titles, speakers and transcripts sync only if you turn on iCloud."
        )
        Text(
          "Audio starts on mic press and stops on release outside, cancellation, dismissal or stop. The limit is one minute. Playback resumption depends on iOS and the player."
        )
      }
      Section("Local feedback") {
        Text(
          "When local tracking is enabled in Advanced, a 30-second window compares edits made on this keyboard in the same field. The text stays in memory. Only counts, ratings, timing samples and a status code are retained. The report excludes text and learned words."
        )
        Text(
          "With learning on, suggestions also use up to 64 accepted words and their counts. Remove them in Dictionary. Learning saves no swipe paths or sentences. Keychain data can survive app removal. Dictionary entries stay on this iPhone. Clear counters under Advanced → Dictation feedback. The tryout field clears on dismissal."
        )
        if ReportStore.available {
          Text(
            "Encrypted reports contain counts, ratings, timing samples, speech engine and build numbers for up to 16 days. The configured Mac holds the decryption key. Shortcuts can read only encrypted reports after first unlock. Turning reports off clears the report history here. The last file in iCloud Drive remains until you delete it."
          )
        }
        Text(
          "The destination app controls storage of the text you insert. With live preview on, it can see and store drafts even if you cancel. Voice Mill keeps drafts in memory only."
        )
      }
      Section("Calibration") {
        Text(
          "Typing calibration keeps up to 32 results on this iPhone, including practice text, original taps or speech results, timing and accuracy. Each layout separately keeps key mix-up counts and spatial offsets. Only manual sharing includes test data. Reset calibration removes test history and resets all layouts."
        )
      }
      Section("Credits") {
        if let url = Bundle.main.url(forResource: "FormatNotices", withExtension: "txt") {
          ShareLink("Formatting model and runtime licenses", item: url)
        }
        Text(
          (try? String(
            contentsOf: Bundle.main.url(forResource: "Notices", withExtension: "txt")!,
            encoding: .utf8)) ?? ""
        ).font(.footnote)
      }
    }
    .navigationTitle("Privacy & Licenses")
    .navigationBarTitleDisplayMode(.inline)
  }

  var feedback: some View {
    List {
      if ReportStore.available {
        Section {
          Toggle(
            isOn: Binding(
              get: { prefs.reporting == true && prefs.tracking },
              set: { setReports($0) })
          ) { Label("Encrypted reports", systemImage: "lock.doc") }
          if prefs.reporting == true {
            LabeledContent("Recipient", value: "Configured Mac")
            if reportIssue {
              Label("Report history may be incomplete", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            }
          }
        } footer: {
          Text(
            "Shortcuts can export up to 16 days of counts and timings. No audio, text or dictionary entries."
          )
        }
      }
      Section {
        HStack {
          VStack(alignment: .leading, spacing: 5) {
            Text("\(stats.observed) of \(stats.inserts)").font(.title.bold()).monospacedDigit()
            Text("Verified insertions").foregroundStyle(.secondary)
          }
          Spacer()
          if stats.inserts > 0 {
            Text((Double(stats.observed) / Double(stats.inserts)).formatted(.percent.precision(.fractionLength(0))))
              .font(.title2).monospacedDigit().foregroundStyle(.secondary)
              .accessibilityLabel("Coverage")
              .accessibilityValue((Double(stats.observed) / Double(stats.inserts)).formatted(.percent))
          }
        }.padding(.vertical, 4)
        row("Mic taps", stats.attempts)
        row("Failed", stats.result(.failed))
        row("Discarded", stats.result(.discarded))
        row("Unknown or pending", stats.unknown)
      }
      Section {
        LabeledContent("Word edits per 100 words", value: stats.counts.rateLabel)
        row("Unchanged", stats.result(.unchanged))
        row("Capitalization only", stats.counts.caseOnly)
        row("Punctuation only", stats.counts.punctuationOnly)
        row("Other or earlier formatting", stats.counts.otherSurface)
        row("Wording changed", stats.result(.wordEdit))
        row("Word edits", stats.counts.wordEdits)
        row("Original words", stats.counts.observableWords)
      } header: {
        Text("Verified edits")
      } footer: {
        Text("Each verified dictation counts once. The rate counts words added, removed or replaced, including intentional revisions. Formatting changes are excluded. Earlier versions grouped capitalization and punctuation together.")
      }
      Section("Ratings") {
        ForEach(FeedbackMeter.Review.allCases, id: \.rawValue) { r in
          row(r.label, stats.counts.reviews[r.rawValue] ?? 0)
        }
      }
      if let t = stats.timing {
        Section {
          if let mode = t.preview {
            LabeledContent(
              "First draft · " + mode.title,
              value: t.firstDraftMS.map { "\($0) ms" } ?? "No draft")
          }
          LabeledContent("Stop to insert", value: "\(t.total) ms").bold()
          LabeledContent("Finish capture", value: "\(t.capture) ms")
          LabeledContent("Wait for speech", value: "\(t.recognition) ms")
          LabeledContent("Format and insert", value: "\(t.insertion) ms")
          if let ms = t.inference { LabeledContent("Model time", value: "\(ms) ms") }
        } header: {
          Text("Last insertion · " + t.route)
        } footer: {
          Text(
            t.early
              ? "The model started before Stop. Its time overlaps recording."
              : "Model time is included in the wait for speech. Retry starts a new timer.")
        }
      }
      if stats.formatting != nil || (prefs.tracking && prefs.compareFormatting == true) {
        let trial = stats.formatting ?? FormatCounts()
        Section {
          row("Compared", trial.comparisons)
          row("Messages skipped", trial.skippedInputs ?? 0)
          row("Sentence checks skipped", trial.edgeSkipped)
          row("Periods removed", trial.joins)
          row("Stops added", trial.stops)
          row("Paragraph checks", trial.paragraphChecks)
          row("Breaks proposed", trial.paragraphs)
          row("Rejected", trial.rejected)
          row("Apple unavailable", trial.unavailable)
          LabeledContent("Median / 95th percentile", value: Metrics.latency(trial.times))
        } header: {
          Text("Formatting proposals")
        } footer: {
          Text("Automatic checks run in regular text fields outside practice. Use Advanced → Compare engines to inspect each step.")
        }
      }
      Section("Median / 95th percentile · Last 100") {
        LabeledContent("Tap to audio", value: Metrics.latency(stats.start))
        LabeledContent("Stop to insert", value: Metrics.latency(stats.finish))
      }
      Section {
        ShareLink(item: stats.report) {
          Label("Share counts & times", systemImage: "square.and.arrow.up")
        }
        Button("Clear feedback", role: .destructive) { reset = true }
      }
    }
    .navigationTitle("Dictation feedback")
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { refresh() }
    .confirmationDialog("Clear feedback?", isPresented: $reset) {
      Button("Clear counts and times", role: .destructive) {
        do {
          if ReportStore.available {
            try ReportStore.configure(
              enabled: prefs.reporting == true && prefs.tracking, reset: true)
          }
          if !Vault.save(Vault.stats, Metrics()) || !Vault.save("reportError.v1", false) {
            problem = true
          }
        } catch { problem = true }
        refresh()
      }
    }
  }

  func row(_ name: String, _ number: Int) -> some View {
    LabeledContent(name, value: String(number)).monospacedDigit()
  }

  var dictionary: some View {
    List {
      Section("Replacements") {
        if prefs.rules.isEmpty {
          Text("No custom replacements").foregroundStyle(.secondary)
        }
        ForEach(prefs.rules) { rule in
          Button {
            editing = rule
          } label: {
            HStack {
              VStack(alignment: .leading) {
                Text(rule.heard).foregroundStyle(.primary)
                if let alias = rule.pronunciation {
                  Text(alias).font(.caption).foregroundStyle(.secondary)
                }
              }
              Spacer()
              Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
              Text(rule.intended).bold().foregroundStyle(.primary)
            }
          }.foregroundStyle(.primary)
        }.onDelete { prefs.rules.remove(atOffsets: $0) }
      }
      Section("Learned words") {
        option("Learn accepted words", \.learning)
        ForEach(learned.entries) { item in
          LabeledContent(item.word, value: "\(item.uses)").privacySensitive()
        }.onDelete(perform: forget)
        if !learned.entries.isEmpty {
          Button("Forget all learned words", role: .destructive) {
            forget(IndexSet(integersIn: learned.entries.indices))
          }
        }
      }
    }
    .navigationTitle("Dictionary")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      Button("Add replacement", systemImage: "plus") {
        editing = Rule(heard: "", intended: "")
      }
    }
    .sheet(item: $editing) { rule in
      ReplacementEditor(rule: rule) { replacement in
        prefs.rules.removeAll {
          $0.id == rule.id || $0.heard.caseInsensitiveCompare(replacement.heard) == .orderedSame
        }
        prefs.rules.append(replacement)
      }.presentationDetents([.medium, .large])
    }
  }

  #if DEBUG
    private func sample() {
      let url = URL.documentsDirectory.appendingPathComponent("sample.wav")
      guard let file = try? AVAudioFile(forReading: url),
        let buffer = AVAudioPCMBuffer(
          pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)),
        (try? file.read(into: buffer)) != nil
      else {
        probeResult = "Sample missing"
        return
      }
      let data = Data(bytes: buffer.floatChannelData![0], count: Int(buffer.frameLength) * 4)
      probeResult = "Loading model"
      probe.prepare()
      probe.begin { result in
        probeResult = result.text ?? result.route
        try? probeResult.write(
          to: URL.documentsDirectory.appendingPathComponent("probe.txt"), atomically: true,
          encoding: .utf8)
      }
      for i in stride(from: 0, to: data.count, by: 8192) {
        probe.append(
          data.subdata(in: i..<min(i + 8192, data.count)), file.processingFormat.sampleRate)
      }
      probe.finish()
    }
  #endif
}

private struct TryKeyboardSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @Binding var text: String
  var onFullAccessVerified: () -> Void = {}
  @FocusState private var focused: Bool
  @State private var marker = PracticeRound.tryPrefix + UUID().uuidString
  @State private var keyboardAdded = false
  @State private var voiceMillConnected = false
  @State private var settled = false

  private var showSwitchGuide: Bool { !voiceMillConnected && settled }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Type or tap the teal mic", text: $text, axis: .vertical)
            .textContentType(UITextContentType(rawValue: marker))
            .lineLimit(3...8)
            .focused($focused)
            .privacySensitive()
        } footer: {
          if voiceMillConnected {
            Label("Voice Mill is active — tap the teal mic to dictate.", systemImage: "checkmark.circle.fill")
              .foregroundStyle(.tint)
              .font(.footnote)
          }
        }
        if showSwitchGuide {
          Section {
            VStack(alignment: .leading, spacing: 8) {
              Label(
                keyboardAdded ? "Switch to the Voice Mill keyboard" : "Add the Voice Mill keyboard first",
                systemImage: keyboardAdded ? "globe" : "keyboard.badge.exclamationmark"
              )
              .font(.subheadline.weight(.semibold))
              if keyboardAdded {
                Text(
                  "Tap \(Image(systemName: "globe")) at the bottom-left (or press and hold it) and choose Voice Mill. Already on Voice Mill? Turn on Allow Full Access in Settings."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
              } else {
                Text(
                  "Go to Settings → General → Keyboard → Keyboards, add Voice Mill, and turn on Allow Full Access."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
              }
              Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                  UIApplication.shared.open(url)
                }
              } label: {
                Label("Open Settings", systemImage: "gear")
                  .font(.footnote.weight(.medium))
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }
            .padding(.vertical, 4)
          }
        }
      }
      .navigationTitle("Try Voice Mill")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
      .onAppear {
        refreshInstalled()
        Vault.save(PracticeRound.tryConnectedKey, String?.none)
        focused = true
      }
      .onDisappear {
        if (Vault.read(PracticeRound.tryConnectedKey, initial: String?.none) ?? nil) == marker {
          Vault.save(PracticeRound.tryConnectedKey, String?.none)
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: UITextInputMode.currentInputModeDidChangeNotification)) { _ in
        checkConnection()
      }
      .task(id: phase) {
        guard phase == .active else { return }
        let started = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
          checkConnection()
          if !settled && (voiceMillConnected || ProcessInfo.processInfo.systemUptime - started >= 0.45) {
            settled = true
          }
          let delay: Int = voiceMillConnected ? 500 : 150
          do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
        }
      }
    }
  }

  private func refreshInstalled() {
    let keyboardID = AppIdentity.base + ".keyboard"
    let installed = (UserDefaults.standard.array(forKey: "AppleKeyboards") as? [String]) ?? []
    keyboardAdded = installed.contains(keyboardID)
  }

  private func checkConnection() {
    let connected = (Vault.read(PracticeRound.tryConnectedKey, initial: String?.none) ?? nil) == marker
    voiceMillConnected = connected
    if connected { onFullAccessVerified() }
  }
}

private struct ReplacementEditor: View {
  @Environment(\.dismiss) private var dismiss
  @State var rule: Rule
  let save: (Rule) -> Void

  private var prepared: Rule? {
    var next = rule
    next.heard = rule.heard.trimmingCharacters(in: .whitespacesAndNewlines)
    next.intended = rule.intended.trimmingCharacters(in: .whitespacesAndNewlines)
    let alias = (rule.pronunciation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard [next.heard, next.intended].allSatisfy({ (1...80).contains($0.count) }),
      alias.isEmpty
        || (alias.count <= 48 && alias.filter(\.isLetter).count >= 4
          && alias.split(separator: " ").count <= 4
          && alias.allSatisfy({ $0 == " " || $0.isASCII && $0.isLetter }))
    else { return nil }
    next.pronunciation = alias.isEmpty ? nil : alias
    return next
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Heard") { TextField("voice mill", text: $rule.heard) }
        Section("Use instead") { TextField("Voice Mill", text: $rule.intended) }
        Section {
          TextField(
            "Jew lee",
            text: Binding(get: { rule.pronunciation ?? "" }, set: { rule.pronunciation = $0 }))
        } header: {
          Text("Sounds like · Optional")
        } footer: {
          Text(
            "Use at least four English letters and up to four words. Similar sounds such as “ee” and “ie” can match."
          )
        }
      }.autocorrectionDisabled().textInputAutocapitalization(.never)
        .navigationTitle("Replacement").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              if let prepared {
                save(prepared)
                dismiss()
              }
            }.disabled(prepared == nil)
          }
        }
    }
  }
}
