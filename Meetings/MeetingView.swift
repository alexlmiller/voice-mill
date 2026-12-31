import SwiftUI
import UniformTypeIdentifiers

struct MeetingView: View {
  @ObservedObject var session: MeetingSession
  @ObservedObject private var library: MeetingLibrary
  @State private var importing = false
  @State private var discarding = false
  @State private var deleting: SavedMeeting?

  init(session: MeetingSession) {
    self.session = session
    self.library = session.library
  }

  var body: some View {
    NavigationStack {
      Group {
        if let meeting = session.selectedMeeting {
          Form {
            Section(meeting.title ?? meeting.date.formatted()) {
              TranscriptContent(transcript: meeting.transcript)
            }
          }.formStyle(.grouped)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("Back", systemImage: "chevron.left") { session.selectedMeeting = nil }
              }
            }
        } else if session.browsing {
          List {
            if session.phase == .review {
              Button("Resume meeting review") { session.browsing = false }
            } else {
              Button("New meeting", systemImage: "plus") { session.browsing = false }
            }
            history
          }
        } else if session.phase == .review {
          MeetingReviewView(session: session)
            .onDisappear { session.stopPlayback() }
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("Meetings", systemImage: "chevron.left") { session.browsing = true }
              }
            }
        } else {
          Form {
            if !session.message.isEmpty { Text(session.message).foregroundStyle(.orange) }
            switch session.phase {
            case .idle:
              if !MeetingSession.isSample { newMeeting }
              history
            case .recording:
              Section {
                Label("Recording", systemImage: "record.circle").foregroundStyle(.red)
                Text(session.began, style: .timer).font(.largeTitle.monospacedDigit())
                Text(session.sourceLabel + " · Microphone on").foregroundStyle(.secondary)
                Button("Stop and transcribe") { Task { await session.stop() } }
                  .buttonStyle(.borderedProminent)
              }
            case .starting: ProgressView("Starting…")
            case .processing: ProgressView("Preparing models and identifying speakers…")
            case .failed:
              if session.canRetry {
                Button("Retry transcription") { Task { await session.retry() } }
              }
              Button("Discard temporary audio", role: .destructive) { discarding = true }
            case .finished:
              Section(session.canRetry ? "Transcript saved" : "Transcript saved · Audio deleted") {
                Button(session.canRetry ? "Retry audio deletion" : "Back to meetings") {
                  session.finish(keepText: false)
                }
                TranscriptContent(transcript: session.review.transcript)
              }
            case .review: EmptyView()
            }
          }.formStyle(.grouped)
        }
      }
      .navigationTitle(
        session.phase == .review && !session.browsing && session.selectedMeeting == nil
          ? "" : "Meetings"
      )
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
      .confirmationDialog("Discard temporary audio?", isPresented: $discarding) {
        Button("Discard meeting", role: .destructive) { session.finish(keepText: false) }
      }
      .confirmationDialog(
        "Delete this transcript?",
        isPresented: Binding(
          get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting
      ) { item in
        Button("Delete transcript", role: .destructive) { library.delete(item) }
      } message: { _ in
        Text("Deletion also applies to synced copies when iCloud sync runs.")
      }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.wav]) { result in
        switch result {
        case .success(let url): Task { await session.load(url) }
        case .failure(let error): session.message = error.localizedDescription
        }
      }
    }
    .onChange(of: library.items.map(\.id), initial: true) { _, ids in
      if let id = session.selectedMeeting?.id, !ids.contains(id) { session.selectedMeeting = nil }
    }
    #if os(macOS)
      .onAppear { session.visibility(true) }
      .onDisappear { session.visibility(false) }
    #endif
  }

  private var history: some View {
    Section("Saved transcripts") {
      if library.items.isEmpty { Text("No saved meetings").foregroundStyle(.secondary) }
      ForEach(library.items) { meeting in
        Button {
          session.selectedMeeting = meeting
        } label: {
          VStack(alignment: .leading, spacing: 4) {
            Text(meeting.title ?? "Untitled meeting").font(.headline)
            Text(meeting.date.formatted()).font(.caption).foregroundStyle(.secondary)
            Text(meeting.transcript).lineLimit(2)
          }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Delete transcript", role: .destructive) { deleting = meeting } }
        .swipeActions { Button("Delete", role: .destructive) { deleting = meeting } }
      }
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

}
