import SwiftUI

struct HotkeyRecorderView: View {
  @Bindable var controller: AppController
  @State private var listening = false
  @State private var livePreview: String?

  private let presets: [(String, HotkeyBinding)] = [
    ("Right ⌥", .rightOption),
    ("Fn / 🌐", .fnGlobe),
    ("Right ⌘", .rightCommand),
    ("⌃ + ⌥", .controlOption),
    ("⌥ Space", .optionSpace),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Button {
          toggleListening()
        } label: {
          HStack(spacing: 8) {
            Image(systemName: listening ? "record.circle" : "keyboard")
              .foregroundStyle(listening ? .red : VoiceMillTheme.accent)
            Text(
              listening
                ? (livePreview.map { "\($0) (release or press key)…" } ?? "Press a modifier, chord, or key combo…")
                : controller.prefs.hotkey.binding.displayName
            )
              .font(.body.weight(.semibold))
              .monospaced()
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 8)
          .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .fill(listening ? Color.red.opacity(0.12) : Color.secondary.opacity(0.12))
          )
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .strokeBorder(listening ? Color.red.opacity(0.5) : Color.secondary.opacity(0.25), lineWidth: 1)
          )
        }
        .buttonStyle(.plain)

        if listening {
          Button("Cancel") {
            stopListening()
          }
          .buttonStyle(.bordered)
        } else {
          Text("Hold to talk · Double-tap for hands-free")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      HStack(spacing: 6) {
        Text("Presets:")
          .font(.caption)
          .foregroundStyle(.secondary)
        ForEach(presets, id: \.0) { label, binding in
          Button(label) {
            stopListening()
            controller.prefs.hotkey.binding = binding
            controller.refreshSystemStatus()
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .tint(controller.prefs.hotkey.binding == binding ? VoiceMillTheme.accent : nil)
        }
      }

      if controller.prefs.hotkey.binding.usesFnKey,
        let usage = controller.fnKeyUsage, usage.conflictsWithFnHotkey
      {
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
          VStack(alignment: .leading, spacing: 4) {
            Text("macOS Globe / Fn key is currently set to “\(usage.description)”.")
              .font(.caption.weight(.semibold))
            Text("Set System Settings → Keyboard → Press 🌐 key to “Do Nothing” so double-tapping Fn won't open Emoji & Symbols.")
              .font(.caption)
              .foregroundStyle(.secondary)
            HStack(spacing: 8) {
              Button("Open Keyboard Settings") {
                controller.openKeyboardSystemSettings()
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
              Button("Use Right ⌥ Instead") {
                controller.prefs.hotkey.binding = .rightOption
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }
          }
        }
        .padding(10)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
    }
    .onDisappear { stopListening() }
  }

  private func toggleListening() {
    if listening {
      stopListening()
    } else {
      listening = true
      livePreview = nil
      controller.hotkeyMonitor.onRecorderPreview = { preview in
        livePreview = preview
      }
      controller.hotkeyMonitor.onRecorderCancelled = {
        listening = false
        livePreview = nil
      }
      controller.hotkeyMonitor.onRawKeyForRecorder = { binding in
        controller.prefs.hotkey.binding = binding
        controller.refreshSystemStatus()
        listening = false
        livePreview = nil
      }
      controller.hotkeyMonitor.isRecordingNewBinding = true
    }
  }

  private func stopListening() {
    listening = false
    livePreview = nil
    controller.hotkeyMonitor.isRecordingNewBinding = false
    controller.hotkeyMonitor.onRawKeyForRecorder = nil
    controller.hotkeyMonitor.onRecorderPreview = nil
    controller.hotkeyMonitor.onRecorderCancelled = nil
  }
}
