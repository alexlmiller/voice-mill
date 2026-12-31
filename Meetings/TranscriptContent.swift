import SwiftUI

struct TranscriptContent: View {
  let transcript: String
  @State private var copied = false

  @MainActor static func copy(_ transcript: String) -> Bool {
    let sample = CommandLine.arguments.contains("--sample")
    #if os(macOS)
      let board =
        sample ? NSPasteboard.withUniqueName() : NSPasteboard.general
      board.clearContents()
      defer { if sample { board.releaseGlobally() } }
      return board.setString(transcript, forType: .string)
        && (!sample || board.string(forType: .string) == transcript)
    #else
      let board =
        sample ? UIPasteboard.withUniqueName() : UIPasteboard.general
      board.string = transcript
      defer { if sample { UIPasteboard.remove(withName: board.name) } }
      return !sample || board.string == transcript
    #endif
  }

  var body: some View {
    HStack {
      Button {
        copied = Self.copy(transcript)
      } label: {
        Label(
          copied ? "Copied" : "Copy transcript", systemImage: copied ? "checkmark" : "doc.on.doc")
      }
      Spacer()
      ShareLink(item: transcript)
    }
    .buttonStyle(.borderless)
    .task(id: copied) {
      if copied {
        try? await Task.sleep(for: .seconds(2))
        copied = false
      }
    }
    Text(transcript).textSelection(.enabled)
  }
}

struct LibrarySection: View {
  @ObservedObject var library: MeetingLibrary
  @Environment(\.scenePhase) private var scene
  @State private var confirming = false
  @State private var deleting: SavedMeeting?
  var body: some View {
    Section("Library") {
      NavigationLink("Saved transcripts (\(library.items.count))") {
        List {
          ForEach(library.items, id: \.id) { item in
            NavigationLink {
              Form { TranscriptContent(transcript: item.transcript) }
                .formStyle(.grouped).navigationTitle(item.date.formatted())
            } label: {
              VStack(alignment: .leading) {
                Text(item.date.formatted()).font(.headline)
                Text(item.transcript).lineLimit(2).foregroundStyle(.secondary)
              }
            }
            .contextMenu {
              Button("Delete transcript", role: .destructive) { deleting = item }
            }
            .swipeActions {
              Button("Delete", role: .destructive) { deleting = item }
            }
          }
        }
        .navigationTitle("Saved transcripts")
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
      }.disabled(library.items.isEmpty)
      Toggle(
        "Sync transcripts with iCloud",
        isOn: Binding(
          get: { library.syncing },
          set: { if $0 { confirming = true } else { library.setSync(false) } })
      )
      .confirmationDialog("Sync all saved transcripts?", isPresented: $confirming) {
        Button("Enable iCloud sync") { library.setSync(true) }
      } message: {
        Text(
          "Existing and future transcripts, including speaker names, will sync across your devices. Audio stays on this device. Deletions sync too. Turning off sync leaves existing copies in place."
        )
      }
      if library.syncing {
        Button("Refresh iCloud") { library.refresh() }
      }
      if !library.status.isEmpty { Text(library.status).font(.callout).foregroundStyle(.secondary) }
    }
    .onAppear { library.refresh() }
    .task(id: library.syncing && scene == .active) {
      guard library.syncing && scene == .active else { return }
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(30)) } catch { break }
        library.refreshIfIdle()
      }
    }
    .onChange(of: scene) { _, phase in if phase == .active { library.refresh() } }
  }
}
