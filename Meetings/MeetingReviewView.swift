import SwiftUI

private func durationText(_ duration: Double) -> String {
  let seconds = Int(max(0, duration.rounded()))
  return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

func speakerColor(_ index: Int, _ scheme: ColorScheme) -> Color {
  let palette =
    scheme == .dark
    ? [0x71ddca, 0x93bcff, 0xc9acff, 0xffc283]
    : [0x006c60, 0x3661a2, 0x7951ac, 0xa45818]
  let hex = palette[index % palette.count]
  return Color(
    red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
    blue: Double(hex & 255) / 255)
}

struct SpeakerInitial: View {
  var name: String
  var index: Int
  var color: Color
  var body: some View {
    Text(name.hasPrefix("Speaker ") ? "\(index + 1)" : name.prefix(1).uppercased())
      .font(.subheadline.bold()).foregroundStyle(color)
      .frame(width: 32, height: 32).background(color.opacity(0.14), in: Circle())
      .accessibilityHidden(true)
  }
}

private struct MeetingMetadata: View {
  let review: MeetingReview
  let date: Date
  var body: some View {
    let length = durationText(review.turns.map(\.end).max() ?? 0)
    let count = review.speakers.count
    let speakers = count == 1 ? "1 speaker" : "\(count) speakers"
    Text("\(date.formatted(date: .abbreviated, time: .shortened)) · \(length) · \(speakers)")
      .font(.callout).foregroundStyle(.secondary)
  }
}

struct MeetingReviewView: View {
  @ObservedObject var session: MeetingSession
  @ObservedObject private var library: MeetingLibrary
  @State private var finishing = false
  @State private var discarding = false

  private var playTurn: ((MeetingTurn) -> Void)? {
    guard session.hasAudio else { return nil }
    return { session.play($0) }
  }

  init(session: MeetingSession) {
    self.session = session
    library = session.library
  }

  var body: some View {
    VStack(spacing: 0) {
      if !session.message.isEmpty {
        Text(session.message).font(.callout).foregroundStyle(.orange).padding(10)
      }
      if session.transcriptMode {
        TranscriptReader(
          review: session.review, title: session.title, date: session.began,
          playingID: session.playingID, play: playTurn
        ) { review, title in
          session.review = review
          session.title = title
          session.speakerIndex = min(session.speakerIndex, max(0, review.speakers.count - 1))
        }
        Divider()
        HStack {
          Button("Speakers", systemImage: "person.2") { session.transcriptMode = false }
            .buttonStyle(.borderless)
          Spacer()
          Button("Finish review") { finishing = true }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .confirmationDialog(
              "Finish review?", isPresented: $finishing, titleVisibility: .visible
            ) {
              Button("Save & delete audio") { session.finish(keepText: true) }
            } message: {
              Text(
                library.syncing
                  ? "The transcript and speaker names will be saved with iCloud sync enabled. Temporary audio will be deleted. You can still edit the text and names."
                  : "The transcript and speaker names will be saved on this device. Temporary audio will be deleted. You can still edit the text and names."
              )
            }
        }.padding(.horizontal, 18).padding(.vertical, 12)
      } else {
        SpeakerIdentification(session: session)
          .toolbar {
            ToolbarItem(placement: .primaryAction) {
              Button("Transcript", systemImage: "doc.text") { session.transcriptMode = true }
                .labelStyle(.titleAndIcon)
            }
          }
      }
    }
    .onChange(of: session.transcriptMode) { session.stopPlayback() }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Button("Discard meeting", role: .destructive) { discarding = true }
        } label: {
          Label("Meeting options", systemImage: "ellipsis.circle")
        }
      }
    }
    .confirmationDialog(
      "Discard transcript and temporary audio?", isPresented: $discarding,
      titleVisibility: .visible
    ) {
      Button("Discard meeting", role: .destructive) { session.finish(keepText: false) }
    }
  }
}

private struct SpeakerIdentification: View {
  @ObservedObject var session: MeetingSession
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var size
  @State private var merge = false
  @FocusState private var naming: Bool

  private var keys: [String] { session.review.speakers }
  private var index: Int { keys.indices.contains(session.speakerIndex) ? session.speakerIndex : 0 }
  private var current: String { keys.indices.contains(index) ? keys[index] : "" }
  private func named(_ key: String) -> Bool {
    !(session.review.names[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  private var count: String { "\(keys.filter(named).count) of \(keys.count) named" }

  var body: some View {
    GeometryReader { proxy in
      let compact = proxy.size.width < 640 || size.isAccessibilitySize
      VStack(spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: compact ? 16 : 26) {
            VStack(alignment: .leading, spacing: 6) {
              TextField("Meeting title", text: $session.title, axis: .vertical)
                .textFieldStyle(.plain).font(.title.bold()).accessibilityLabel("Meeting title")
              MeetingMetadata(review: session.review, date: session.began)
            }
            if compact {
              roster(true)
              identify(true)
            } else {
              HStack(alignment: .top, spacing: 22) {
                roster(false).frame(width: min(196, proxy.size.width * 0.26))
                Divider()
                identify(false)
              }
            }
          }
          .padding(compact ? 18 : 28).frame(maxWidth: 850, alignment: .leading)
          .frame(maxWidth: .infinity)
        }
        Divider()
        HStack {
          Label(
            compact ? "This meeting only" : "Names apply only to this meeting", systemImage: "lock"
          )
          .foregroundStyle(.secondary).font(.callout)
          Spacer()
          Button(action: advance) {
            HStack {
              Text(index + 1 < keys.count ? "Next speaker" : "View transcript")
              Image(systemName: "arrow.right")
            }
          }
          .buttonStyle(.borderedProminent).controlSize(.large)
          .keyboardShortcut(.return, modifiers: [.command])
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
      }
    }
    .onChange(of: current) { session.stopPlayback() }
  }

  private func advance() {
    naming = false
    if index + 1 < keys.count {
      session.speakerIndex = index + 1
    } else {
      session.transcriptMode = true
    }
  }

  private func roster(_ compact: Bool) -> some View {
    let durations = session.review.turns.reduce(into: [String: Double]()) {
      $0[$1.speaker, default: 0] += $1.end - $1.start
    }
    return LazyVGrid(
      columns: compact ? [GridItem(.adaptive(minimum: 88))] : [GridItem(.flexible())], spacing: 5
    ) {
      if !compact {
        Text("Speakers · " + count).font(.callout.weight(.medium)).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 6)
      }
      ForEach(Array(keys.enumerated()), id: \.element) { number, key in
        let active = current == key
        let name = session.review.name(key)
        let layout =
          compact ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 9))
        Button {
          naming = false
          session.speakerIndex = number
        } label: {
          layout {
            SpeakerInitial(name: name, index: number, color: speakerColor(number, scheme))
            VStack(alignment: .leading, spacing: 3) {
              Text(name).font(.subheadline.weight(active ? .semibold : .regular)).lineLimit(2)
              if !compact {
                Text(durationText(durations[key] ?? 0)).font(.caption).foregroundStyle(.secondary)
              }
            }
            if !compact {
              Spacer(minLength: 0)
              if named(key) { Image(systemName: "checkmark").font(.caption) }
            }
          }
          .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
          .frame(maxWidth: .infinity).padding(.vertical, 9).padding(.horizontal, compact ? 3 : 10)
          .background(.tint.opacity(active ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 10))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
      }
    }
  }

  private func identify(_ compact: Bool) -> some View {
    let key = current
    return VStack(alignment: .leading, spacing: 15) {
      HStack {
        Text("Who’s speaking?").font(.title3.bold())
        Spacer()
        if compact { Text(count).font(.caption).foregroundStyle(.secondary) }
      }
      VoiceSample(session: session, speaker: key, color: speakerColor(index, scheme)).id(key)
      VStack(alignment: .leading, spacing: 6) {
        Text("Speaker name").font(.callout.weight(.semibold))
        TextField(
          "Enter a name",
          text: Binding(
            get: { session.review.names[key] ?? "" },
            set: { session.review.names[key] = $0 })
        )
        .font(.body).textFieldStyle(.plain).padding(12)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.tertiary))
        .accessibilityLabel("Name for " + key).focused($naming).onSubmit { advance() }
      }
      HStack {
        if keys.count > 1 {
          Button("Merge with…", systemImage: "arrow.triangle.merge") { merge = true }
            .foregroundStyle(.secondary)
            .confirmationDialog(
              "Merge \(session.review.name(key)) with…", isPresented: $merge,
              titleVisibility: .visible
            ) {
              ForEach(keys.filter { $0 != key }, id: \.self) { target in
                Button(session.review.name(target)) {
                  session.review.merge(key, into: target)
                  session.speakerIndex = keys.firstIndex(of: target) ?? 0
                }
              }
            } message: {
              Text("All of this voice’s lines will move to the selected person.")
            }
        }
        Spacer()
        Button("Skip for now", action: advance)
      }.buttonStyle(.borderless)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct VoiceSample: View {
  @ObservedObject var session: MeetingSession
  let speaker: String
  let color: Color
  @State private var clip = 0
  @State private var peaks = [Float]()
  @State private var started = Date()

  // Prefer complete phrases close to six seconds, then cycle through all examples.
  private var examples: [MeetingTurn] {
    session.review.turns.filter { $0.speaker == speaker }.sorted {
      abs($0.end - $0.start - 6) < abs($1.end - $1.start - 6)
    }
  }

  var body: some View {
    let choices = examples
    VStack(alignment: .leading, spacing: 13) {
      if choices.indices.contains(clip) {
        let turn = choices[clip]
        if session.hasAudio {
          let playing = session.playingID == turn.id
          HStack(spacing: 12) {
            Button {
              started = Date()
              session.play(turn)
            } label: {
              Image(systemName: playing ? "stop.fill" : "play.fill")
                .frame(width: 44, height: 44).foregroundStyle(.background)
                .background(color, in: Circle())
            }
            .buttonStyle(.plain).keyboardShortcut("p", modifiers: [.command, .shift])
            .accessibilityLabel(playing ? "Stop sample" : "Play sample")
            TimelineView(.animation(minimumInterval: 0.08, paused: !playing)) { frame in
              let fraction =
                playing
                ? frame.date.timeIntervalSince(started) / max(0.1, turn.end - turn.start) : 0
              Canvas { context, size in
                let count = min(peaks.count, Int(size.width / 4))
                guard count > 0 else { return }
                let width = size.width / CGFloat(count)
                for i in 0..<count {
                  let height = max(3, CGFloat(peaks[i * peaks.count / count]) * size.height)
                  let rect = CGRect(
                    x: CGFloat(i) * width, y: (size.height - height) / 2,
                    width: width - 1.6, height: height)
                  let opacity = Double(i) < fraction * Double(count) ? 1.0 : 0.42
                  context.fill(
                    Path(roundedRect: rect, cornerRadius: 2), with: .color(color.opacity(opacity)))
                }
              }
            }
            .frame(height: 44).accessibilityHidden(true)
            Text(durationText(turn.end - turn.start)).font(.callout.monospacedDigit())
              .foregroundStyle(.secondary)
          }
          .task(id: turn.id) {
            peaks = []
            let values = await session.waveform(for: turn)
            if !Task.isCancelled { peaks = values }
          }
        }
        Text("“\(turn.text)”").lineSpacing(4).fixedSize(horizontal: false, vertical: true)
          #if os(macOS)
            .font(.system(size: 15))
          #endif
        HStack {
          Text("Clip \(clip + 1) of \(choices.count)")
          Spacer()
          if choices.count > 1 {
            Button {
              session.stopPlayback()
              clip = (clip + 1) % choices.count
            } label: {
              HStack {
                Text("Another clip")
                Image(systemName: "arrow.right")
              }.frame(minHeight: 44)
            }
            .buttonStyle(.plain).keyboardShortcut("]", modifiers: .command)
          }
        }.font(.callout.weight(.medium)).foregroundStyle(color)
      } else {
        Text("No lines assigned.").foregroundStyle(.secondary)
      }
    }
    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
    .background(color.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    .overlay(RoundedRectangle(cornerRadius: 16).stroke(color.opacity(0.16)))
  }
}

struct SavedTranscriptView: View {
  let item: SavedMeeting
  @ObservedObject var library: MeetingLibrary
  let onUpdate: (SavedMeeting) -> Void

  var body: some View {
    if let review = item.review {
      TranscriptReader(
        review: review, title: item.title ?? "", date: item.date,
        savedSync: library.syncing
      ) {
        updated, title in
        onUpdate(try library.update(item, review: updated, title: title))
      }
    } else {
      Form {
        Section(item.title ?? item.date.formatted()) {
          TranscriptContent(transcript: item.transcript)
        }
      }.formStyle(.grouped)
    }
  }
}

private enum TranscriptEdit: Identifiable {
  case title
  case name(String)
  case line(MeetingTurn)
  var id: String {
    switch self {
    case .title: "title"
    case .name(let key): "name:" + key
    case .line(let turn): turn.id.uuidString
    }
  }
}

private struct TranscriptReader: View {
  let review: MeetingReview
  let title: String
  let date: Date
  var savedSync: Bool?
  var playingID: UUID?
  var play: ((MeetingTurn) -> Void)?
  let save: (MeetingReview, String) throws -> Void
  @State private var editing: TranscriptEdit?
  @State private var query = ""
  @State private var searching = false
  @State private var copied = false
  @State private var copyFailed = false
  @FocusState private var finding: Bool
  @Environment(\.colorScheme) private var scheme

  private func copy() {
    copied = TranscriptContent.copy(review.transcript)
    copyFailed = !copied
  }

  var body: some View {
    let transcript = review.transcript
    let matches =
      query.isEmpty
      ? review.turns
      : review.turns.filter {
        $0.text.localizedStandardContains(query)
          || review.name($0.speaker).localizedStandardContains(query)
          || $0.timestamp.contains(query)
      }
    VStack(spacing: 0) {
      if searching {
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Find in transcript", text: $query)
            .textFieldStyle(.plain).font(.body).focused($finding)
          Button("Cancel") {
            query = ""
            searching = false
          }.buttonStyle(.borderless)
        }.padding(12).background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
          .padding(.horizontal, 16).padding(.top, 10)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 19) {
          VStack(alignment: .leading, spacing: 6) {
            Button {
              editing = .title
            } label: {
              Text(title.isEmpty ? "Untitled meeting" : title).font(.title.bold())
                .multilineTextAlignment(.leading)
            }.buttonStyle(.plain).accessibilityHint("Rename meeting")
            MeetingMetadata(review: review, date: date)
          }
          if matches.isEmpty { Text("No matching lines").foregroundStyle(.secondary) }
          ForEach(matches) { turn in
            let number = review.speakers.firstIndex(of: turn.speaker) ?? 0
            TranscriptLine(
              turn: turn, name: review.name(turn.speaker), index: number,
              color: speakerColor(number, scheme), playing: playingID == turn.id,
              play: play, editing: $editing)
          }
        }
        .padding(18).frame(maxWidth: 850, alignment: .leading).frame(maxWidth: .infinity)
      }
      if let savedSync {
        Divider()
        HStack {
          Label(
            savedSync ? "iCloud sync on" : "Saved locally",
            systemImage: savedSync ? "icloud" : "checkmark"
          )
          .font(.callout).foregroundStyle(.secondary)
          Spacer()
          Button(copied ? "Copied" : "Copy transcript", action: copy)
            .buttonStyle(.bordered).controlSize(.large)
        }.padding(.horizontal, 18).padding(.vertical, 12)
      }
    }
    .toolbar {
      ToolbarItemGroup(placement: .primaryAction) {
        Button("Search transcript", systemImage: "magnifyingglass") {
          searching = true
          finding = true
        }.labelStyle(.iconOnly).keyboardShortcut("f", modifiers: .command)
        Button(
          copied ? "Copied" : "Copy transcript", systemImage: copied ? "checkmark" : "doc.on.doc"
        ) {
          copy()
        }.labelStyle(.iconOnly).keyboardShortcut("c", modifiers: [.command, .shift])
        ShareLink(item: transcript).labelStyle(.iconOnly)
      }
    }
    .task(id: copied) {
      if copied {
        try? await Task.sleep(for: .seconds(2))
        copied = false
      }
    }
    .alert("Couldn’t copy the transcript.", isPresented: $copyFailed) { Button("OK") {} }
    .sheet(item: $editing) { edit in
      TranscriptEditor(edit: edit, review: review, title: title, save: save)
    }
  }
}

private struct TranscriptLine: View {
  let turn: MeetingTurn
  let name: String
  let index: Int
  let color: Color
  let playing: Bool
  let play: ((MeetingTurn) -> Void)?
  @Binding var editing: TranscriptEdit?
  @State private var hovering = false
  @Environment(\.accessibilityDifferentiateWithoutColor) private var contrast

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      SpeakerInitial(name: name, index: index, color: color)
      VStack(alignment: .leading, spacing: 3) {
        HStack {
          Button(name) { editing = .name(turn.speaker) }
            .font(.subheadline.bold()).foregroundStyle(color).accessibilityHint("Rename speaker")
          if let play {
            Button {
              play(turn)
            } label: {
              Label(turn.timestamp, systemImage: playing ? "stop.fill" : "play.fill")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityLabel((playing ? "Stop at " : "Play at ") + turn.timestamp)
          } else {
            Text(turn.timestamp).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
          Button {
            editing = .line(turn)
          } label: {
            Image(systemName: "pencil").foregroundStyle(.secondary)
              #if os(macOS)
                .opacity(hovering || contrast ? 1 : 0.5)
                .frame(width: 32, height: 32)
              #else
                .frame(width: 44, height: 44)
              #endif
              .contentShape(Rectangle())
          }.accessibilityLabel("Correct line at " + turn.timestamp)
        }.buttonStyle(.plain)
        Text(turn.text).lineSpacing(4).textSelection(.enabled)
          #if os(macOS)
            .font(.system(size: 15))
          #endif
          .fixedSize(horizontal: false, vertical: true)
      }
    }.onHover { hovering = $0 }
  }
}

private struct TranscriptEditor: View {
  let edit: TranscriptEdit
  let review: MeetingReview
  let title: String
  let save: (MeetingReview, String) throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var value = ""
  @State private var speaker = ""
  @State private var error = ""
  @FocusState private var focused: Bool

  private var heading: String {
    switch edit {
    case .title: "Rename meeting"
    case .name: "Rename speaker"
    case .line: "Correct this line"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(heading).font(.title2.bold())
      switch edit {
      case .title:
        TextField("Meeting title", text: $value).focused($focused)
      case .name:
        Text("Updates every line by this speaker in this meeting.").foregroundStyle(.secondary)
        TextField("Speaker name", text: $value).focused($focused)
      case .line:
        Picker("Speaker", selection: $speaker) {
          ForEach(review.speakers, id: \.self) { key in Text(review.name(key)).tag(key) }
          Text("New speaker").tag("")
        }.pickerStyle(.menu)
        TextField("Text", text: $value, axis: .vertical).lineLimit(4...8).focused($focused)
      }
      if !error.isEmpty { Text(error).foregroundStyle(.red) }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save changes", action: commit)
          .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
          .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .textFieldStyle(.roundedBorder).font(.body).controlSize(.large).padding(22)
    #if os(macOS)
      .frame(width: 420)
    #else
      .presentationDetents([.medium, .large])
    #endif
    .onAppear {
      switch edit {
      case .title: value = title
      case .name(let key): value = review.name(key)
      case .line(let turn):
        speaker = turn.speaker
        value = turn.text
      }
      focused = true
    }
  }

  private func commit() {
    var updated = review
    var newTitle = title
    let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    switch edit {
    case .title: newTitle = text
    case .name(let key): updated.names[key] = text
    case .line(let turn):
      guard let index = updated.turns.firstIndex(where: { $0.id == turn.id }) else {
        error = "This line changed. Reopen the transcript to try again."
        return
      }
      updated.turns[index].text = text
      if speaker.isEmpty { updated.split(turn.id) } else { updated.turns[index].speaker = speaker }
    }
    updated.removeUnusedSpeakers()
    do {
      if updated != review || newTitle != title { try save(updated, newTitle) }
      dismiss()
    } catch { self.error = "Couldn’t save changes. " + error.localizedDescription }
  }
}
