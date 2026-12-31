import SwiftUI

struct MeetingReviewView: View {
  @ObservedObject var session: MeetingSession
  @ObservedObject private var library: MeetingLibrary

  init(session: MeetingSession) {
    self.session = session
    self.library = session.library
  }

  @State private var allExamples = false
  @State private var copied = false
  @State private var finishing = false
  @State private var discarding = false
  @FocusState private var naming: Bool

  private var keys: [String] { session.review.speakers }
  private var selected: String? {
    guard !session.transcriptMode, keys.indices.contains(session.speakerIndex) else { return nil }
    return keys[session.speakerIndex]
  }

  #if os(macOS)
    private let card = Color(nsColor: .textBackgroundColor)
    private let inset: CGFloat = 23
  #else
    private let card = Color(uiColor: .secondarySystemGroupedBackground)
    private let inset: CGFloat = 16
  #endif

  var body: some View {
    ScrollViewReader { scroll in
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          header.id("top")
          if !session.message.isEmpty {
            Text(session.message).foregroundStyle(.orange)
          }
          if selected != nil { chips }
          let lines = session.review.turns.filter { selected == nil || $0.speaker == selected }
          LazyVStack(alignment: .leading, spacing: 10) {
            if let selected {
              identify(selected, example: lines.first)
            } else {
              HStack {
                Text("Transcript").font(.title3.bold())
                Spacer()
                Button("Identify speakers") { session.transcriptMode = false }
                  .buttonStyle(.borderless)
              }
            }
            let limit = selected == nil || allExamples ? lines.count : 3
            ForEach(lines.prefix(limit)) { turn in
              Divider()
              row(turn)
            }
            if lines.count > limit {
              Button("Show all \(lines.count) lines") { allExamples = true }.buttonStyle(
                .borderless)
            }
          }
          .padding(inset)
          .background(card, in: RoundedRectangle(cornerRadius: 17))
          .overlay(RoundedRectangle(cornerRadius: 17).stroke(.quaternary))
          if selected != nil { navigation }
        }
        .frame(maxWidth: 760, alignment: .leading)
        .padding(.horizontal, inset + 4).padding(.vertical, 22)
        .frame(maxWidth: .infinity)
      }
      #if os(macOS)
      .background(Color(nsColor: .windowBackgroundColor))
      #else
      .background(Color(uiColor: .systemGroupedBackground))
      #endif
      .onChange(of: selected) {
        allExamples = false
        session.stopPlayback()
        scroll.scrollTo("top", anchor: .top)
      }
    }
    .toolbar {
      ToolbarItemGroup(placement: .primaryAction) {
        Menu {
          Button("Discard meeting", role: .destructive) { discarding = true }
        } label: {
          Label("Meeting options", systemImage: "ellipsis.circle")
        }
        Button {
          copied = TranscriptContent.copy(session.review.transcript)
          if !copied { session.message = "Couldn’t copy the transcript." }
        } label: {
          Label(
            copied ? "Copied" : "Copy transcript", systemImage: copied ? "checkmark" : "doc.on.doc"
          )
          #if os(macOS)
            .labelStyle(.titleAndIcon)
          #else
            .labelStyle(.iconOnly)
          #endif
        }
        Button("Finish") { finishing = true }
          .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
          .confirmationDialog(
            "Finish this meeting?", isPresented: $finishing, titleVisibility: .visible
          ) {
            Button("Save transcript and delete audio") { session.finish(keepText: true) }
          } message: {
            Text(
              library.syncing
                ? "Your transcript and speaker names will be saved with iCloud sync enabled. Temporary audio will be deleted."
                : "Your transcript and speaker names will be saved on this device. Temporary audio will be deleted."
            )
          }
      }
    }
    .confirmationDialog(
      "Discard transcript and temporary audio?", isPresented: $discarding, titleVisibility: .visible
    ) {
      Button("Discard meeting", role: .destructive) { session.finish(keepText: false) }
    }
    .task(id: copied) {
      if copied {
        try? await Task.sleep(for: .seconds(2))
        copied = false
      }
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 5) {
      TextField("Meeting title", text: $session.title, axis: .vertical)
        .textFieldStyle(.plain).font(.title.bold()).accessibilityLabel("Meeting title")
      let seconds = Int(session.review.turns.map(\.end).max() ?? 0)
      let length = String(format: "%d:%02d", seconds / 60, seconds % 60)
      let date = session.began.formatted(date: .abbreviated, time: .shortened)
      Text("\(date)  ·  \(session.sourceLabel)  ·  \(length)")
        .font(.callout).foregroundStyle(.secondary)
    }
  }

  private var chips: some View {
    ScrollViewReader { scroll in
      ScrollView(.horizontal) {
        HStack(spacing: 10) {
          ForEach(Array(keys.enumerated()), id: \.element) { index, key in
            let active = key == selected
            let color: Color = [.teal, .purple, .orange, .blue][index % 4]
            Button {
              naming = false
              session.speakerIndex = index
            } label: {
              HStack(spacing: 6) {
                Text("\(index + 1)").foregroundStyle(color)
                  .frame(width: 28, height: 28).background(color.opacity(0.13), in: Circle())
                Text(session.review.name(key)).lineLimit(1).frame(maxWidth: 180)
              }
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
              .padding(12)
              .background(card, in: RoundedRectangle(cornerRadius: 12))
              .overlay(
                RoundedRectangle(cornerRadius: 12)
                  .strokeBorder(
                    active ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary.opacity(0.2)),
                    lineWidth: active ? 2 : 1))
            }
            .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
            .id(index)
          }
        }
      }
      .scrollIndicators(.hidden)
      .onChange(of: session.speakerIndex, initial: true) { scroll.scrollTo(session.speakerIndex) }
    }
  }

  private func identify(_ key: String, example: MeetingTurn?) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Who’s speaking?").font(.title3.bold())
        Spacer()
        if let example {
          Button {
            session.play(example)
          } label: {
            Label("Listen", systemImage: "play.fill")
          }
          .buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
      }
      TextField(
        "Name for " + key,
        text: Binding(
          get: { session.review.names[key] ?? "" },
          set: { session.review.names[key] = $0 })
      )
      .textFieldStyle(.plain).font(.body)
      .padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
      .accessibilityLabel("Name for " + key)
      .focused($naming)
      .onSubmit { advance() }
      if example == nil { Text("No lines assigned.").foregroundStyle(.secondary) }
    }
  }

  private var navigation: some View {
    HStack {
      let more = session.speakerIndex + 1 < keys.count
      if more {
        Button("View transcript") { session.transcriptMode = true }.buttonStyle(.borderless)
      }
      Spacer()
      Button(action: advance) {
        HStack {
          Text(more ? "Next speaker" : "View transcript")
          Image(systemName: "chevron.right").font(.caption)
        }
      }
      .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
    }
    .font(.subheadline.weight(.semibold))
    .controlSize(.large)
  }

  private func advance() {
    naming = false
    if session.speakerIndex + 1 < keys.count {
      session.speakerIndex += 1
    } else {
      session.transcriptMode = true
    }
  }

  private func row(_ turn: MeetingTurn) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        if session.transcriptMode {
          Text(session.review.name(turn.speaker)).fontWeight(.semibold)
        }
        Button {
          session.play(turn)
        } label: {
          Label(turn.timestamp, systemImage: "play.fill").font(.caption.monospacedDigit())
            .frame(minHeight: 32).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).accessibilityLabel("Play at " + turn.timestamp)
        Spacer()
        Menu {
          ForEach(keys, id: \.self) { key in
            Button {
              if let index = session.review.turns.firstIndex(where: { $0.id == turn.id }) {
                session.review.turns[index].speaker = key
              }
            } label: {
              if key == turn.speaker {
                Label(session.review.name(key), systemImage: "checkmark")
              } else {
                Text(session.review.name(key))
              }
            }
          }
          Divider()
          Button("New speaker") {
            session.review.split(turn.id)
            session.speakerIndex = max(0, keys.count - 1)
            session.transcriptMode = false
          }
        } label: {
          Image(systemName: "pencil").foregroundStyle(.secondary)
            .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .accessibilityLabel("Change speaker at " + turn.timestamp)
      }
      Text(turn.text).lineSpacing(3).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }.padding(.bottom, 6)
  }
}
