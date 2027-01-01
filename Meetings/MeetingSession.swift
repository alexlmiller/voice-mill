import AVFoundation
import SwiftUI

@MainActor
final class MeetingSession: ObservableObject {
  static let isSample: Bool = {
    #if DEBUG
      return CommandLine.arguments.contains("--meeting-sample")
    #else
      return false
    #endif
  }()
  @Published var showingSetup = false
  @Published var browsing = false
  #if os(macOS)
    weak var dictation: AppController?
  #endif
  @Published var selectedMeeting: SavedMeeting?
  @Published var title = "Untitled meeting" { didSet { scheduleDraft() } }
  @Published var speakerIndex = 0
  @Published var transcriptMode = false
  @Published var sourceLabel = "In person"
  var busyRecording: Bool { phase == .starting || phase == .recording }

  enum Phase { case idle, starting, recording, processing, review, finished, failed }
  let library = MeetingLibrary()
  private(set) var lastSavedID: UUID?
  private var meetingID = UUID()
  private var hidden = false
  private var saved = false
  private var micOnly = false
  var canRetry: Bool { !files.isEmpty || (saved && library.draft != nil) }
  @Published var phase = Phase.idle
  @Published var review = MeetingReview([]) { didSet { scheduleDraft() } }
  @Published var message = ""
  @Published var browser = "com.google.Chrome"
  @Published var call = false
  var began = Date()
  private(set) var recorder = MeetingRecorder()
  private var files = [URL]()
  @Published private(set) var playingID: UUID?
  var hasAudio: Bool { !files.isEmpty }
  private var draftTask: Task<Void, Never>?
  private var player: AVAudioPlayer?
  private var playback: Task<Void, Never>?
  private let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent(
      MeetingSession.isSample
        ? "VoiceMill.Meetings.sample" : "VoiceMill.Meetings.audio", isDirectory: true)

  init() {
    // Temporary audio from an interrupted review expires on the next launch.
    do {
      try clearAudio()
      if let draft = library.draft, let recovered = draft.review,
        !library.items.contains(where: { $0.id == draft.id })
      {
        meetingID = draft.id
        title = draft.title ?? title
        began = draft.date
        review = recovered
        sourceLabel = "Recovered draft"
        message = "Recovered your transcript. Temporary audio was deleted."
        phase = .review
      }
      #if DEBUG
        if MeetingSession.isSample {
          title = "Spring dinner planning"
          for (index, name) in ["Venue walkthrough", "Menu tasting", "Spring calendar"].enumerated()
          {
            try library.save(
              id: UUID(), date: Date().addingTimeInterval(-86400 * Double(index + 1)),
              transcript: "[00:00] Jamie: Let's schedule the next planning session.", title: name)
          }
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
          phase = CommandLine.arguments.contains("--sample-recording") ? .recording : .review
          browsing = CommandLine.arguments.contains("--sample-library")
        }
      #endif
    } catch { fail(error) }
  }

  private func scheduleDraft() {
    guard phase == .review else { return }
    draftTask?.cancel()
    draftTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      if !Task.isCancelled { self?.persistDraft() }
    }
  }

  func persistDraft() {
    guard phase == .review, !saved else { return }
    do {
      try library.saveDraft(id: meetingID, date: began, review: review, title: title)
    } catch { message = "Couldn't save a recovery copy. Finish review before quitting." }
  }

  func waveform(for turn: MeetingTurn) async -> [Float] {
    guard files.indices.contains(turn.track) else { return [] }
    let url = files[turn.track]
    return await Task.detached(priority: .userInitiated) {
      guard let file = try? AVAudioFile(forReading: url) else { return [Float]() }
      let format = file.processingFormat
      let rate = format.sampleRate
      file.framePosition = min(file.length, AVAudioFramePosition(max(0, turn.start) * rate))
      let count = min(60, turn.end - turn.start) * rate
      guard count > 0,
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
        (try? file.read(into: buffer)) != nil,
        let samples = buffer.floatChannelData?[0]
      else { return [] }
      let frames = Int(buffer.frameLength)
      var peaks = Array(repeating: Float.zero, count: 96)
      for i in 0..<frames {
        let bin = i * peaks.count / frames
        peaks[bin] = max(peaks[bin], abs(samples[i * buffer.stride]))
      }
      let maxPeak = max(peaks.max() ?? 0, 0.001)
      return peaks.map { sqrt($0 / maxPeak) }
    }.value
  }

  private func prepare() throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
  }

  func stopPlayback() {
    playingID = nil
    playback?.cancel()
    player?.stop()
    player = nil
    #if os(iOS)
      if playback != nil {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      }
    #endif
    playback = nil
  }

  private func clearAudio() throws {
    stopPlayback()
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
    #if os(macOS)
      guard dictation?.hotkeyMonitor.machine.isRecording != true else {
        message = "Finish dictation before starting a meeting."
        return
      }
    #endif
    message = ""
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
      #if os(macOS)
        sourceLabel =
          call
          ? (MeetingRecorder.browsers.first { $0.id == browser }?.name ?? "Browser") : "In person"
      #endif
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
      sourceLabel = "Imported audio"
      title = url.deletingPathExtension().lastPathComponent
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
    persistDraft()
  }

  func play(_ turn: MeetingTurn) {
    guard phase == .review, files.indices.contains(turn.track) else { return }
    if playingID == turn.id {
      stopPlayback()
      return
    }
    stopPlayback()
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
      playingID = turn.id
      playback = Task { [weak self] in
        try? await Task.sleep(for: .seconds(max(0.1, turn.end - turn.start)))
        if !Task.isCancelled { self?.stopPlayback() }
      }
    } catch { message = error.localizedDescription }
  }

  func finish(keepText: Bool) {
    if keepText {
      guard phase == .review else { return }
      do {
        try library.save(
          id: meetingID, date: began, transcript: review.transcript, title: title, review: review)
        lastSavedID = meetingID
        saved = true
      } catch {
        message = "Couldn’t save transcript. " + error.localizedDescription
        return
      }
    }
    draftTask?.cancel()
    do {
      try clearAudio()
      if library.draft?.id == meetingID { try library.clearDraft() }
    } catch {
      if saved { phase = .finished }
      message = "Temporary files could not be deleted. " + error.localizedDescription
      return
    }
    message = ""
    meetingID = UUID()
    saved = false
    micOnly = false
    phase = keepText ? .finished : .idle
    if !keepText {
      review = MeetingReview([])
      title = "Untitled meeting"
      transcriptMode = false
      speakerIndex = 0
      sourceLabel = "In person"
    }
    browsing = false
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
      browsing = true
      await snapshot("MeetingLibrary")
      browsing = false
      phase = .recording
      await snapshot("MeetingRecording")
      phase = .review
      review.names["Speaker 1"] = "Casey"
      persistDraft()
      await snapshot("MeetingReview")
      precondition(library.draft?.review == review)
      precondition(review.transcript.components(separatedBy: "Casey").count == 3)
      review.split(review.turns[1].id)
      precondition(review.turns.map(\.speaker) == ["Speaker 1", "Speaker 3", "Speaker 1"])
      review.turns[1].speaker = "Speaker 1"
      precondition(review.transcript.components(separatedBy: "Casey").count == 4)
      review.turns[1].speaker = "Speaker 2"
      review.removeUnusedSpeakers()
      transcriptMode = true
      await snapshot("MeetingTranscript")
      let url = files[0]
      precondition(FileManager.default.fileExists(atPath: url.path))
      finish(keepText: true)
      precondition(phase == .finished && !FileManager.default.fileExists(atPath: url.path))
      precondition(
        library.items.first?.transcript == review.transcript && library.items.first?.title == title)
      precondition(TranscriptContent.copy(review.transcript))
      await snapshot("MeetingFinished")
      NSApp.terminate(nil)
    }
  }
#endif
