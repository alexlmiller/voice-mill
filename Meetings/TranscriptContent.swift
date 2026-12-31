import SwiftUI

struct TranscriptContent: View {
  let transcript: String
  @State private var copied = false

  @MainActor static func copy(_ transcript: String) -> Bool {
    let sample = MeetingSession.isSample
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

struct MeetingSettingsSection: View {
  @ObservedObject var library: MeetingLibrary
  @State private var confirming = false
  private var cloudAvailable: Bool {
    Bundle.main.object(forInfoDictionaryKey: "VoiceMillMeetingCloud") as? Bool == true
      && !MeetingSession.isSample
  }
  var body: some View {
    Section("Meetings") {
      Toggle(
        "Sync transcripts with iCloud",
        isOn: Binding(
          get: { library.syncing },
          set: { if $0 { confirming = true } else { library.setSync(false) } })
      )
      .disabled(!cloudAvailable && !library.syncing)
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
      if !cloudAvailable && library.status == "On this device" {
        Text("This build saves transcripts on this device only.").font(.callout).foregroundStyle(.secondary)
      } else if !library.status.isEmpty {
        Text(library.status).font(.callout).foregroundStyle(.secondary)
      }
    }
  }
}

struct MeetingRefresh: ViewModifier {
  @ObservedObject var library: MeetingLibrary
  @Environment(\.scenePhase) private var scene

  func body(content: Content) -> some View {
    content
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
