import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@main
struct MeetingLab: App {
  @StateObject private var session = MeetingSession()
  var body: some Scene {
    #if os(macOS)
      Window("Voice Mill · Meetings", id: "meeting") {
        MeetingView(session: session).frame(minWidth: 480, minHeight: 500)
          #if DEBUG
            .task {
              guard CommandLine.arguments.contains("--sample"),
                CommandLine.arguments.contains("--verify")
              else { return }
              await session.verifySample()
            }
          #endif
      }.defaultSize(width: 610, height: 720)
    #else
      WindowGroup { MeetingView(session: session) }
    #endif
  }
}

@MainActor
final class MeetingSession: ObservableObject {
  enum Phase { case idle, starting, recording, processing, review, finished, failed }
  let library = MeetingLibrary()
  private var meetingID = UUID()
  private var hidden = false
  private var saved = false
  private var micOnly = false
  var canRetry: Bool { !files.isEmpty }
  @Published var phase = Phase.idle
  @Published var review = MeetingReview([])
  @Published var message = ""
  @Published var browser = "com.google.Chrome"
  @Published var call = false
  var began = Date()
  private var recorder = MeetingRecorder()
  private var files = [URL]()
  private var player: AVAudioPlayer?
  private var playback: Task<Void, Never>?
  private let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent(
      ProcessInfo.processInfo.arguments.contains("--sample")
        ? "org.example.voicemill.lab.sample" : "org.example.voicemill.lab.audio", isDirectory: true)

  init() {
    // This single-window lab never resumes recordings across launches.
    do {
      try clearAudio()
      #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--sample") {
          try prepare()
          let url = directory.appendingPathComponent("sample.wav")
          let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
          let file = try AVAudioFile(forWriting: url, settings: format.settings)
          let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160000)!
          pcm.frameLength = pcm.frameCapacity
          pcm.floatChannelData![0].update(repeating: 0, count: 160000)
          try file.write(from: pcm)
          file.close()
          files = [url]
          review = MeetingReview([
            MeetingTurn(
              speaker: "Speaker 1", start: 0, end: 3,
              text: "Can we send the invitations on Thursday?", track: 0),
            MeetingTurn(
              speaker: "Speaker 2", start: 3, end: 6, text: "Yes. How many seats do we have?",
              track: 0),
            MeetingTurn(
              speaker: "Speaker 1", start: 6, end: 9,
              text: "Forty inside, plus twelve on the patio.", track: 0),
          ])
          phase = .review
        }
      #endif
    } catch { fail(error) }
  }

  private func prepare() throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
  }

  private func clearAudio() throws {
    playback?.cancel()
    player?.stop()
    player = nil
    #if os(iOS)
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    #endif
    if FileManager.default.fileExists(atPath: directory.path) {
      try FileManager.default.removeItem(at: directory)
    }
    files = []
  }

  private func fail(_ error: Error) {
    message = error.localizedDescription
    phase = .failed
  }

  func visibility(_ visible: Bool) {
    hidden = !visible
    if hidden && phase == .recording { Task { await stop() } }
  }

  func start() async {
    guard phase == .idle else { return }
    phase = .starting
    do {
      try prepare()
      recorder = MeetingRecorder()
      #if os(macOS)
        recorder.browserBundleID = browser
      #endif
      recorder.onFailure = { [weak self] reason in
        Task { @MainActor in
          guard let self, self.phase == .recording else { return }
          self.message = reason
          await self.stop()
        }
      }
      try await recorder.start(in: directory, call: call)
      began = Date()
      phase = .recording
      if hidden { await stop() }
    } catch { fail(error) }
  }

  func stop() async {
    guard phase == .recording else { return }
    phase = .processing
    do {
      files = try await recorder.stop()
      if call && files.count == 1 {
        micOnly = files[0].lastPathComponent == "mic.wav"
        message = micOnly ? "Only the microphone was captured." : "Only browser audio was captured."
      }
      if hidden {
        message = "Recording stopped when the window closed."
        phase = .failed
        return
      }
      try await analyze()
    } catch { fail(error) }
  }

  func load(_ url: URL) async {
    guard phase == .idle else { return }
    phase = .processing
    do {
      try prepare()
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      let copy = directory.appendingPathComponent("input.wav")
      try await importMeetingAudio(from: url, to: copy)
      began = Date()
      files = [copy]
      try await analyze()
    } catch { fail(error) }
  }

  func retry() async {
    guard phase == .failed && canRetry else { return }
    phase = .processing
    message = ""
    do { try await analyze() } catch { fail(error) }
  }

  private func analyze() async throws {
    let turns = try await MeetingEngine.process(files)
    guard !turns.isEmpty else {
      message = "No speech recognized."
      phase = .failed
      return
    }
    review = MeetingReview(
      turns.map { turn in
        var line = turn
        if micOnly { line.speaker = "Me" }
        return line
      })
    phase = .review
  }

  func play(_ turn: MeetingTurn) {
    guard phase == .review, files.indices.contains(turn.track) else { return }
    playback?.cancel()
    player?.stop()
    do {
      #if os(iOS)
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playback, mode: .spokenAudio)
        try audio.setActive(true)
      #endif
      let clip = try AVAudioPlayer(contentsOf: files[turn.track])
      player = clip
      clip.currentTime = turn.start
      guard clip.play() else {
        message = "Playback unavailable."
        return
      }
      playback = Task {
        try? await Task.sleep(for: .seconds(max(0.1, turn.end - turn.start)))
        if !Task.isCancelled { clip.stop() }
      }
    } catch { message = error.localizedDescription }
  }

  func finish(keepText: Bool) {
    if keepText {
      guard phase == .review else { return }
      do {
        try library.save(id: meetingID, date: began, transcript: review.transcript)
        saved = true
      } catch {
        message = "Couldn’t save transcript. " + error.localizedDescription
        return
      }
    }
    do { try clearAudio() } catch {
      if saved { phase = .finished }
      message = "Temporary audio remains. " + error.localizedDescription
      return
    }
    message = ""
    meetingID = UUID()
    saved = false
    micOnly = false
    if !keepText { review = MeetingReview([]) }
    phase = keepText ? .finished : .idle
  }
}

struct MeetingView: View {
  @ObservedObject var session: MeetingSession
  @State private var grouped = true
  @State private var importing = false
  @State private var discarding = false

  var body: some View {
    NavigationStack {
      Form {
        if !session.message.isEmpty { Text(session.message).foregroundStyle(.orange) }
        switch session.phase {
        case .idle: setup
        case .starting: ProgressView("Starting…")
        case .recording:
          Label("Recording", systemImage: "record.circle").foregroundStyle(.red)
          Text(session.began, style: .timer).font(.title.monospacedDigit())
          Button("Stop and transcribe") { Task { await session.stop() } }.buttonStyle(
            .borderedProminent)
        case .processing: ProgressView("Preparing models and identifying speakers…")
        case .failed:
          if session.canRetry { Button("Retry transcription") { Task { await session.retry() } } }
          Button("Discard temporary audio", role: .destructive) { discarding = true }
        case .review: reviewPane
        case .finished:
          Section(session.canRetry ? "Transcript saved" : "Transcript saved · Audio deleted") {
            Button(session.canRetry ? "Retry audio deletion" : "Back to meetings") {
              session.finish(keepText: false)
            }
            TranscriptContent(transcript: session.review.transcript)
          }
        }
        if session.phase == .review {
          Button("Discard meeting", role: .destructive) { discarding = true }
        }
      }
      .formStyle(.grouped)
      .navigationTitle("Meetings")
      #if os(macOS)
        .onAppear { session.visibility(true) }
        .onDisappear { session.visibility(false) }
      #endif
      .confirmationDialog("Discard transcript and temporary audio?", isPresented: $discarding) {
        Button("Discard meeting", role: .destructive) { session.finish(keepText: false) }
      }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.wav]) { result in
        switch result {
        case .success(let url): Task { await session.load(url) }
        case .failure(let error): session.message = error.localizedDescription
        }
      }
    }
  }

  @ViewBuilder var setup: some View {
    LibrarySection(library: session.library)
    if CommandLine.arguments.contains("--sample") {
      Text("Sample only. Saved examples and the test clipboard are temporary.")
    } else {
      newMeeting
    }
  }

  @ViewBuilder var newMeeting: some View {
    Section("New meeting") {
      #if os(macOS)
        Picker("Source", selection: $session.call) {
          Text("In person").tag(false)
          Text("Browser call").tag(true)
        }.pickerStyle(.segmented)
        if session.call {
          Picker("Browser", selection: $session.browser) {
            ForEach(MeetingRecorder.browsers, id: \.id) { Text($0.name).tag($0.id) }
          }
          Text(
            "macOS may ask for Screen & System Audio Recording. Only audio is saved. Records all audio from this browser and your microphone, even when muted in Meet. Close other tabs and use headphones."
          )
        }
      #endif
      Text(
        "Get everyone’s permission before recording. Audio stays on this device until you finish or discard review. Quitting before saving loses the session. Leftover audio is cleared on next launch."
      )
      Button("Start recording") { Task { await session.start() } }.buttonStyle(.borderedProminent)
    }
    Section {
      Button("Import a WAV copy") { importing = true }
      Text(
        "First transcription downloads speech and speaker models (about 250 MB). Imported originals stay untouched."
      )
      .font(.callout).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder var reviewPane: some View {
    Section("Name each speaker") {
      ForEach(session.review.speakers, id: \.self) { speaker in
        LabeledContent(speaker) {
          TextField(
            "Name",
            text: Binding(
              get: { session.review.names[speaker] ?? "" },
              set: { session.review.names[speaker] = $0 })
          )
          .labelsHidden().textFieldStyle(.roundedBorder).accessibilityLabel("Name for " + speaker)
        }
      }
      Picker("Order", selection: $grouped) {
        Text("By speaker").tag(true)
        Text("In order").tag(false)
      }.pickerStyle(.segmented)
      Button("Save transcript and delete audio") { session.finish(keepText: true) }
    }
    if grouped {
      ForEach(session.review.speakers, id: \.self) { key in
        Section(session.review.name(key)) { rows(key) }
      }
    } else {
      Section("Transcript") { rows(nil) }
    }
  }

  @ViewBuilder func rows(_ key: String?) -> some View {
    ForEach($session.review.turns) { $turn in
      if key == nil || turn.speaker == key {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            if key == nil { Text(session.review.name(turn.speaker)).fontWeight(.medium) }
            Button {
              session.play(turn)
            } label: {
              Label(turn.timestamp, systemImage: "play.circle")
            }.buttonStyle(.borderless).foregroundStyle(.secondary)
            Spacer()
            Menu {
              Picker("Assign this line", selection: $turn.speaker) {
                ForEach(session.review.speakers, id: \.self) {
                  Text(session.review.name($0)).tag($0)
                }
              }.pickerStyle(.inline)
              Button("New speaker") { session.review.split(turn.id) }
            } label: {
              Image(systemName: "pencil").font(.footnote).foregroundStyle(.secondary)
                .frame(width: 32, height: 32).contentShape(Rectangle())
            }.menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
              .accessibilityLabel("Change speaker at " + turn.timestamp)
          }
          Text(turn.text)
        }
      }
    }
  }
}

#if DEBUG && os(macOS)
  extension MeetingSession {
    func verifySample() async {
      func snapshot(_ name: String) async {
        try? await Task.sleep(for: .milliseconds(700))
        guard
          let view = NSApp.windows.first(where: {
            $0.isVisible && $0.contentView != nil && $0.frame.width > 450
          })?.contentView,
          let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { fatalError("Missing meeting view") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".png")
        try! bitmap.representation(using: .png, properties: [:])!.write(
          to: output, options: .atomic)
      }
      precondition(phase == .review && files.count == 1)
      review.names["Speaker 1"] = "Casey"
      await snapshot("MeetingReview")
      precondition(review.transcript.components(separatedBy: "Casey").count == 3)
      review.split(review.turns[1].id)
      precondition(review.turns.map(\.speaker) == ["Speaker 1", "Speaker 3", "Speaker 1"])
      review.turns[1].speaker = "Speaker 1"
      precondition(review.transcript.components(separatedBy: "Casey").count == 4)
      review.turns[1].speaker = "Speaker 2"
      let url = files[0]
      precondition(FileManager.default.fileExists(atPath: url.path))
      finish(keepText: true)
      precondition(phase == .finished && !FileManager.default.fileExists(atPath: url.path))
      precondition(library.items.first?.transcript == review.transcript)
      precondition(TranscriptContent.copy(review.transcript))
      await snapshot("MeetingFinished")
      NSApp.terminate(nil)
    }
  }
#endif
