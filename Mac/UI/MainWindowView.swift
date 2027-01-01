import AppKit
import SwiftUI

enum SidebarTab: String, CaseIterable, Identifiable {
  case home, meetings, styles, dictionary, snippets, settings

  var id: String { rawValue }
  var title: String { rawValue.capitalized }
  var symbol: String {
    switch self {
    case .home: "house"
    case .meetings: "person.2"
    case .styles: "textformat"
    case .dictionary: "character.book.closed"
    case .snippets: "text.badge.plus"
    case .settings: "gearshape"
    }
  }
}

struct MainWindowView: View {
  @Bindable var controller: AppController
  @ObservedObject var session: MeetingSession
  @Binding var selectedTab: SidebarTab

  private func openMeeting(_ item: SavedMeeting? = nil) {
    guard !session.busyRecording else { return }
    session.browsing = false
    session.selectedMeeting = item
    selectedTab = .meetings
  }

  var body: some View {
    Group {
      if !MeetingSession.isSample && !controller.prefs.completedOnboarding {
        OnboardingView(controller: controller)
      } else {
        NavigationSplitView {
          sidebar
            .navigationSplitViewColumnWidth(min: 200, ideal: 228, max: 290)
        } detail: {
          switch selectedTab {
          case .home:
            HomeView(controller: controller)
          case .meetings:
            MeetingView(session: session)
          case .styles:
            StylesView(controller: controller)
          case .dictionary:
            DictionaryView(controller: controller)
          case .snippets:
            SnippetsView(controller: controller)
          case .settings:
            SettingsView(controller: controller, session: session) { openMeeting() }
          }
        }
      }
    }
    .modifier(MeetingRefresh(library: session.library))
    .tint(VoiceMillTheme.accent)
    .frame(minWidth: 780, minHeight: 540)
    .onAppear {
      if !MeetingSession.isSample { controller.refreshSystemStatus() }
    }
    #if DEBUG
      .task {
        if MeetingSession.isSample && CommandLine.arguments.contains("--verify") {
          await verifyNavigation()
        }
      }
    #endif
  }

  private func tab(_ tab: SidebarTab) -> some View {
    let selected = selectedTab == tab
    return Button {
      if tab == .meetings {
        openMeeting()
        session.browsing = session.phase == .review
      } else { selectedTab = tab }
    } label: {
      Label {
        Text(tab.title).font(.body.weight(.semibold))
      } icon: {
        Image(systemName: tab.symbol).foregroundStyle(VoiceMillTheme.accent)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(10)
      .background(VoiceMillTheme.accent.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 9))
      .contentShape(Rectangle())
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
    .disabled(MeetingSession.isSample && tab != .settings && tab != .meetings)
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 8) {
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          Label("Voice Mill", systemImage: "waveform")
            .font(.title3.bold())
            .padding(10)
          ForEach(SidebarTab.allCases.filter { $0 != .settings }) { tab($0) }
          if session.phase == .review && selectedTab != .meetings && selectedTab != .settings {
            Button { openMeeting() } label: {
              Label("Resume review", systemImage: "play.circle").padding(10)
            }.foregroundStyle(VoiceMillTheme.accent)
          }
        }
      }
      if selectedTab != .meetings && (session.phase == .idle || (session.phase == .finished && !session.canRetry)) {
        Button {
          if session.phase == .finished { session.finish(keepText: false) }
          openMeeting()
          session.showingSetup = true
        } label: {
          Label("New meeting", systemImage: "plus")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(MeetingSession.isSample)
      }
      tab(.settings)
      if !MeetingSession.isSample {
        HStack(spacing: 6) {
          Circle()
            .fill(controller.accessibilityTrusted && controller.microphoneAuthorized ? VoiceMillTheme.accent : .orange)
            .frame(width: 7, height: 7)
          Text(controller.prefs.hotkey.binding.displayName).font(.caption.weight(.semibold))
          Spacer()
          Text(controller.isSpeechModelWarming ? "Warming…" : controller.prefs.speechEngine.title)
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 10)
      }
    }
    .padding(12)
    .buttonStyle(.plain)
    .disabled(session.busyRecording)
  }

  #if DEBUG
    private func verifyNavigation() async {
      try? await Task.sleep(for: .milliseconds(600))
      precondition(session.phase == .review && selectedTab == .meetings)
      session.speakerIndex = 1
      session.browsing = true
      selectedTab = .settings
      try? await Task.sleep(for: .milliseconds(700))
      guard let view = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 450 })?.contentView,
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
      else { fatalError("Missing settings window") }
      view.cacheDisplay(in: view.bounds, to: bitmap)
      let output = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingSettings.png")
      try! bitmap.representation(using: .png, properties: [:])!.write(to: output, options: .atomic)
      openMeeting()
      try? await Task.sleep(for: .milliseconds(500))
      precondition(session.phase == .review && selectedTab == .meetings && session.selectedMeeting == nil)
      precondition(!session.browsing && session.speakerIndex == 1)
      session.speakerIndex = 0
      await session.verifySample()
    }
  #endif
}
