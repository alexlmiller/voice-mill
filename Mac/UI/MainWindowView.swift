import SwiftUI

enum SidebarTab: String, CaseIterable, Identifiable {
  case home
  case styles
  case dictionary
  case snippets
  case settings

  var id: String { rawValue }

  var title: String {
    switch self {
    case .home: "Home"
    case .styles: "Styles"
    case .dictionary: "Dictionary"
    case .snippets: "Snippets"
    case .settings: "Settings"
    }
  }

  var symbol: String {
    switch self {
    case .home: "house"
    case .styles: "textformat"
    case .dictionary: "character.book.closed"
    case .snippets: "text.badge.plus"
    case .settings: "gearshape"
    }
  }
}

struct MainWindowView: View {
  @Bindable var controller: AppController
  @State private var selectedTab: SidebarTab? = .home

  var body: some View {
    Group {
      if !controller.prefs.completedOnboarding {
        OnboardingView(controller: controller)
      } else {
        NavigationSplitView {
          List(SidebarTab.allCases, selection: $selectedTab) { tab in
            Label(tab.title, systemImage: tab.symbol)
              .tag(tab)
          }
          .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
          .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
              Divider()
              HStack(spacing: 6) {
                Circle()
                  .fill(controller.accessibilityTrusted && controller.microphoneAuthorized ? VoiceMillTheme.accent : .orange)
                  .frame(width: 7, height: 7)
                Text(controller.prefs.hotkey.binding.displayName)
                  .font(.caption.weight(.semibold))
                Spacer()
                Text(controller.isSpeechModelWarming ? "Warming…" : controller.prefs.speechEngine.title)
                  .font(.caption2)
                  .foregroundStyle(.secondary)
              }
              .padding(.horizontal, 14)
              .padding(.vertical, 10)
            }
          }
        } detail: {
          switch selectedTab ?? .home {
          case .home:
            HomeView(controller: controller)
          case .styles:
            StylesView(controller: controller)
          case .dictionary:
            DictionaryView(controller: controller)
          case .snippets:
            SnippetsView(controller: controller)
          case .settings:
            SettingsView(controller: controller)
          }
        }
      }
    }
    .tint(VoiceMillTheme.accent)
    .frame(minWidth: 780, minHeight: 540)
    .onAppear {
      controller.refreshSystemStatus()
    }
  }
}
