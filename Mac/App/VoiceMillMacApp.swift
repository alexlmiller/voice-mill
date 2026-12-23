import AppKit
import SwiftUI

@MainActor
final class VoiceMillMacDelegate: NSObject, NSApplicationDelegate {
  let controller = AppController()
  var reopenMainWindow: (() -> Void)?

  func applicationDidFinishLaunching(_ notification: Notification) {
    controller.start()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      reopenMainWindow?()
    }
    return true
  }

  func applicationWillTerminate(_ notification: Notification) {
    controller.shutdown()
  }
}

@main
struct VoiceMillMacApp: App {
  @NSApplicationDelegateAdaptor(VoiceMillMacDelegate.self) private var delegate
  @Environment(\.openWindow) private var openWindow

  var body: some Scene {
    Window("Voice Mill", id: "main") {
      MainWindowView(controller: delegate.controller)
        .onAppear {
          delegate.reopenMainWindow = {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
          }
        }
    }
    .defaultSize(width: 900, height: 620)

    MenuBarExtra {
      MenuBarContentView(controller: delegate.controller) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
      }
    } label: {
      Image(systemName: menuBarSymbol)
        .symbolRenderingMode(.hierarchical)
    }
  }

  private var menuBarSymbol: String {
    switch delegate.controller.pillState {
    case .recordingHold, .recordingHandsFree:
      return "waveform.circle.fill"
    case .preparingModel, .transcribing, .formatting:
      return "ellipsis.circle"
    default:
      return "waveform"
    }
  }
}

struct MenuBarContentView: View {
  @Bindable var controller: AppController
  let openMainWindow: () -> Void

  var body: some View {
    Text("Hold \(controller.prefs.hotkey.binding.displayName) · Double-tap hands-free")
      .font(.caption)
      .foregroundStyle(.secondary)
    if controller.isSpeechModelWarming {
      Text("Warming up \(controller.prefs.speechEngine.title) in background…")
        .font(.caption2)
        .foregroundStyle(.secondary)
    } else if controller.lastStatusMessage != "Ready" {
      Text(controller.lastStatusMessage)
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }

    Divider()

    Button(controller.hotkeyMonitor.machine.isRecording ? "Stop Dictating" : "Start Hands-Free Dictation") {
      controller.toggleHandsFreeManually()
    }

    if let last = controller.lastTranscript, !last.isEmpty {
      Button("Paste Last Transcript") {
        controller.pasteLastTranscript()
      }
      .keyboardShortcut("v", modifiers: [.control, .command])

      Button("Copy “\(String(last.prefix(28)))\(last.count > 28 ? "…" : "")”") {
        controller.copyText(last)
      }
    }

    Divider()

    Menu("Style: \(controller.prefs.styles.manualPreset.title)") {
      ForEach(QuickStylePreset.allCases) { preset in
        Button {
          controller.prefs.styles.manualPreset = preset
        } label: {
          if controller.prefs.styles.manualPreset == preset {
            Label(preset.title, systemImage: "checkmark")
          } else {
            Text(preset.title)
          }
        }
      }
    }

    Menu("Microphone") {
      Button {
        controller.prefs.preferredMicUID = nil
      } label: {
        if controller.prefs.preferredMicUID == nil {
          Label("System Default", systemImage: "checkmark")
        } else {
          Text("System Default")
        }
      }
      if !controller.availableMics.isEmpty { Divider() }
      ForEach(controller.availableMics) { mic in
        Button {
          controller.prefs.preferredMicUID = mic.uid
        } label: {
          let label = mic.isBluetooth ? "\(mic.name) (Bluetooth)" : mic.name
          if controller.prefs.preferredMicUID == mic.uid {
            Label(label, systemImage: "checkmark")
          } else {
            Text(label)
          }
        }
      }
    }

    Toggle("Zero-Retention Privacy Mode", isOn: $controller.prefs.privacyMode)

    if controller.isPillCurrentlyHidden {
      Button("Show Floating Pill") {
        controller.showPillNow()
      }
    } else {
      Button("Hide Floating Pill for 1 Hour") {
        controller.hidePillForOneHour()
      }
    }

    Divider()

    Button("Open Voice Mill…") {
      openMainWindow()
    }
    .keyboardShortcut(",", modifiers: .command)

    Button("Quit Voice Mill") {
      NSApp.terminate(nil)
    }
    .keyboardShortcut("q", modifiers: .command)
  }
}
