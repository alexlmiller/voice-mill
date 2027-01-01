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

  @State private var query = ""
  @State private var previewID: UUID?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.scenePhase) private var scene
  @Environment(\.dynamicTypeSize) private var typeSize

  private var matches: [SavedMeeting] {
    library.items.filter {
      query.isEmpty || ($0.title ?? "").localizedCaseInsensitiveContains(query)
        || $0.transcript.localizedCaseInsensitiveContains(query)
    }
  }

  var body: some View {
    NavigationStack {
      content
        #if os(iOS)
          .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $session.showingSetup) { setup }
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
    .onChange(of: query) { previewID = nil }
    .onChange(of: library.items.map(\.id)) { _, ids in
      if let previewID, !ids.contains(previewID) { self.previewID = nil }
      if let id = session.selectedMeeting?.id, !ids.contains(id) { session.selectedMeeting = nil }
    }
    .onChange(of: session.phase) { _, phase in
      if phase == .finished && !session.canRetry {
        session.selectedMeeting = library.items.first { $0.id == session.lastSavedID }
      }
    }
    .onChange(of: scene) { if scene != .active { session.persistDraft() } }
    #if os(macOS)
      .onAppear { session.visibility(true) }
      .onDisappear {
        session.visibility(false)
        session.persistDraft()
      }
    #endif
  }

  @ViewBuilder private var content: some View {
    Group {
      if let item = session.selectedMeeting {
        SavedTranscriptView(item: item, library: library) { session.selectedMeeting = $0 }
          .toolbar { back }
      } else if session.phase == .review && !session.browsing {
        MeetingReviewView(session: session)
          .onDisappear { session.stopPlayback() }
          .toolbar { back }
      } else if session.phase == .recording {
        RecordingView(session: session)
      } else if session.phase == .idle || session.phase == .review
        || (session.phase == .finished && !session.canRetry)
      {
        catalog
      } else {
        VStack(spacing: 16) {
          if !session.message.isEmpty { Text(session.message).foregroundStyle(.orange) }
          switch session.phase {
          case .starting: ProgressView("Starting…")
          case .processing: ProgressView("Transcribing and identifying speakers…")
          case .failed:
            if session.canRetry {
              Button("Retry transcription") { Task { await session.retry() } }
                .buttonStyle(.borderedProminent)
              Button("Discard temporary audio", role: .destructive) { discarding = true }
            } else {
              Button("Back to meetings") { session.finish(keepText: false) }
            }
          case .finished:
            Button("Retry temporary file deletion") { session.finish(keepText: false) }
          default: EmptyView()
          }
        }.padding()
      }
    }
  }

  private var back: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button("Meetings", systemImage: "chevron.left") {
        session.selectedMeeting = nil
        session.browsing = session.phase == .review
      }
    }
  }

  private var catalog: some View {
    GeometryReader { geometry in
      let split = geometry.size.width >= 640 && !typeSize.isAccessibilitySize
      let results = matches
      VStack(spacing: 0) {
        HStack {
          Text("Meetings").font(.largeTitle.bold())
          Spacer()
          if split && session.phase != .review { primary }
          if session.phase != .review && !MeetingSession.isSample {
            Menu {
              Button("Import a WAV copy", systemImage: "waveform") {
                resetFinished()
                importing = true
              }
            } label: {
              Label("Meeting options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .fixedSize()
          }
        }.padding(.horizontal, 20).padding(.vertical, 12)
        if !session.message.isEmpty && session.phase == .idle {
          Text(session.message).foregroundStyle(.orange).padding(.horizontal)
        }
        if let warning = library.recoveryWarning {
          Text(warning).font(.callout).foregroundStyle(.orange).padding(8)
        }
        if split { Divider() }
        HStack(spacing: 0) {
          VStack(spacing: 0) {
            HStack {
              Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
              TextField("Search meetings", text: $query).textFieldStyle(.plain)
              if !query.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                  .labelStyle(.iconOnly).buttonStyle(.plain)
              }
            }.padding(11).background(
              .quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 11)
            )
            .padding(.horizontal, 15).padding(.vertical, 8)
            if results.isEmpty && (session.phase != .review || !query.isEmpty) {
              ContentUnavailableView(
                query.isEmpty ? "No meetings yet" : "No matches",
                systemImage: query.isEmpty ? "person.2" : "magnifyingglass")
            } else {
              history(results, split: split)
            }
            if library.syncing || library.status != "On this device" {
              Label(
                library.status, systemImage: library.syncing ? "icloud" : "exclamationmark.triangle"
              ).font(.caption)
                .foregroundStyle(.secondary).padding(8)
            }
          }.frame(maxWidth: split ? min(300, geometry.size.width * 0.35) : .infinity)
          if split {
            Divider()
            if session.phase == .review && query.isEmpty && previewID == nil {
              preview(session.title, session.review, session.review.transcript, "Resume review") {
                session.browsing = false
              }
            } else if let item = results.first(where: { $0.id == previewID }) ?? results.first {
              preview(
                item.title ?? "Untitled meeting", item.review, item.transcript, "Open transcript"
              ) {
                session.selectedMeeting = item
              }
            } else {
              ContentUnavailableView("Select a meeting", systemImage: "text.alignleft")
            }
          }
        }.frame(maxHeight: .infinity)
        if !split && (session.phase != .review || !query.isEmpty) {
          primary.padding(.horizontal, 18).padding(.vertical, 10)
        }
      }
    }
  }

  private func preview(
    _ title: String, _ review: MeetingReview?, _ text: String, _ action: String,
    open: @escaping () -> Void
  ) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Text(title).font(.title.bold())
        Button(action, action: open).buttonStyle(.borderedProminent).controlSize(.large)
        if let review {
          ForEach(review.turns.prefix(5)) { turn in
            let index = review.speakers.firstIndex(of: turn.speaker) ?? 0
            let color = speakerColor(index, scheme)
            let name = review.name(turn.speaker)
            HStack(alignment: .top, spacing: 10) {
              SpeakerInitial(name: name, index: index, color: color)
              VStack(alignment: .leading, spacing: 5) {
                HStack {
                  Text(name).fontWeight(.semibold).foregroundStyle(color)
                  Text(turn.timestamp).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(turn.text).lineSpacing(3)
              }
            }
          }
        } else {
          Text(text).lineLimit(14)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
    }
  }

  private func resetFinished() {
    if session.phase == .finished && !session.canRetry { session.finish(keepText: false) }
    session.browsing = false
    query = ""
  }

  private var primary: some View {
    Button {
      resetFinished()
      if session.phase == .idle { session.showingSetup = true }
    } label: {
      Label(
        session.phase == .review ? "Resume review" : "Record meeting",
        systemImage: session.phase == .review ? "person.2" : "record.circle"
      )
      .frame(minHeight: 26)
      #if os(iOS)
        .frame(maxWidth: .infinity)
      #endif
    }.buttonStyle(.borderedProminent).controlSize(.large)
      .disabled(MeetingSession.isSample && session.phase != .review)
  }

  private func groupLabel(_ day: Date) -> String {
    if Calendar.current.isDateInToday(day) { return "Today" }
    if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
    return day.formatted(date: .abbreviated, time: .omitted)
  }

  private func history(_ results: [SavedMeeting], split: Bool) -> some View {
    let groups = Dictionary(grouping: results) { Calendar.current.startOfDay(for: $0.date) }
    return List {
      if session.phase == .review && query.isEmpty {
        Button {
          session.browsing = false
        } label: {
          VStack(alignment: .leading, spacing: 5) {
            Text(session.title).font(.headline)
            Label("Review speakers", systemImage: "person.2").foregroundStyle(Color.accentColor)
          }.padding(.vertical, 6)
        }.buttonStyle(.plain)
      }
      ForEach(groups.keys.sorted(by: >), id: \.self) { day in
        Section(groupLabel(day)) {
          ForEach(groups[day] ?? []) { item in
            Button {
              if split && previewID != item.id {
                previewID = item.id
              } else {
                session.selectedMeeting = item
              }
            } label: {
              MeetingRow(item: item)
                .padding(.horizontal, 6)
                .background(
                  .tint.opacity(split && previewID == item.id ? 0.1 : 0),
                  in: RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain)
              .contextMenu { Button("Delete transcript", role: .destructive) { deleting = item } }
              .swipeActions { Button("Delete", role: .destructive) { deleting = item } }
          }
        }
      }
    }.listStyle(.plain)
  }

  private var setup: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Meeting title", text: $session.title)
            .onAppear { if session.title == "Untitled meeting" { session.title = "" } }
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
                "Records the whole browser and your microphone, even when muted in Meet. Close other audio tabs and use headphones."
              )
            }
          #else
            Label("In person · iPhone microphone", systemImage: "mic")
          #endif
        } footer: {
          Text(
            "Get everyone’s permission first. Audio stays on this device until review ends. The first transcription downloads about 250 MB of models."
          )
        }
        Button {
          if session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            session.title = "Meeting · " + Date().formatted(date: .abbreviated, time: .shortened)
          }
          session.showingSetup = false
          Task { await session.start() }
        } label: {
          Label("Start recording", systemImage: "record.circle").frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent).controlSize(.large)
      }.formStyle(.grouped)
        .navigationTitle("Record meeting")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { session.showingSetup = false }
          }
        }
    }
    #if os(macOS)
      .frame(width: 460, height: 400)
    #else
      .presentationDetents([.medium, .large])
    #endif
  }
}

private struct MeetingRow: View {
  let item: SavedMeeting
  var body: some View {
    let review = item.review
    let seconds = review?.turns.map(\.end).max() ?? 0
    VStack(alignment: .leading, spacing: 5) {
      Text(item.title ?? "Untitled meeting").font(.headline).lineLimit(2)
      HStack {
        Text(item.date, style: .time)
        if seconds > 0 { Text("· \(Int(ceil(seconds / 60))) min") }
      }.font(.subheadline).foregroundStyle(.secondary)
      if let review {
        Text(review.speakers.map(review.name).joined(separator: ", "))
          .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
      } else {
        Text(item.transcript).font(.subheadline).lineLimit(1)
      }
    }.padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading).contentShape(
      Rectangle())
  }
}
