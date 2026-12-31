import SwiftUI

struct OnboardingView: View {
  @Bindable var controller: AppController
  @State private var step = 0
  @State private var tryoutText = ""

  var body: some View {
    VStack(spacing: 0) {
      // Progress header
      HStack(spacing: 8) {
        ForEach(0..<3, id: \.self) { index in
          Capsule()
            .fill(index <= step ? VoiceMillTheme.accent : Color.secondary.opacity(0.22))
            .frame(height: 4)
        }
      }
      .padding(.horizontal, 28)
      .padding(.top, 20)

      Spacer(minLength: 16)

      Group {
        switch step {
        case 0: welcomeStep
        case 1: permissionsStep
        default: hotkeyTryoutStep
        }
      }
      .padding(.horizontal, 32)
      .frame(maxWidth: 560)

      Spacer(minLength: 16)

      Divider()
      HStack {
        if step > 0 {
          Button("Back") {
            withAnimation { step -= 1 }
          }
          .buttonStyle(.bordered)
        }
        Spacer()
        if step < 2 {
          Button("Continue") {
            withAnimation { step += 1 }
          }
          .buttonStyle(.borderedProminent)
          .tint(VoiceMillTheme.accent)
          .disabled(step == 1 && !controller.microphoneAuthorized)
        } else {
          Button("Start Using Voice Mill") {
            controller.prefs.completedOnboarding = true
          }
          .buttonStyle(.borderedProminent)
          .tint(VoiceMillTheme.accent)
        }
      }
      .padding(.horizontal, 28)
      .padding(.vertical, 16)
    }
    .frame(minWidth: 580, minHeight: 460)
    .onAppear {
      controller.refreshSystemStatus()
      controller.startPermissionPolling()
    }
    .onDisappear {
      controller.stopPermissionPolling()
    }
  }

  private var welcomeStep: some View {
    VStack(spacing: 18) {
      Image(systemName: "waveform.circle.fill")
        .font(.system(size: 56))
        .foregroundStyle(VoiceMillTheme.accent)

      Text("Welcome to Voice Mill")
        .font(.largeTitle.weight(.bold))

      Text("Fast, private voice writing anywhere on your Mac. Voice Mill transcribes on Apple Silicon. Meeting transcripts sync only if you enable iCloud.")
        .font(.body)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)

      VStack(alignment: .leading, spacing: 12) {
        featureRow(
          symbol: "hand.tap",
          title: "Hold or Double-Tap",
          detail: "Hold your hotkey for quick replies, or double-tap for hands-free multi-minute writing."
        )
        featureRow(
          symbol: "text.alignleft",
          title: "Built for Long-Form Writing",
          detail: "Cleans fillers and self-corrections, structures lists, and adds natural paragraph breaks on device."
        )
        featureRow(
          symbol: "lock.shield",
          title: "On-device recognition",
          detail: "Powered by Fluid Speech Pro, Nemotron, Edge punctuation, and Apple's on-device language model."
        )
      }
      .padding(16)
      .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
  }

  private var permissionsStep: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Grant Two macOS Permissions")
        .font(.title.weight(.bold))
      Text("Voice Mill needs Microphone access to hear you and Accessibility access to listen for your global hotkey and drop formatted text into any focused text box.")
        .foregroundStyle(.secondary)

      permissionCard(
        symbol: "mic.fill",
        title: "Microphone",
        subtitle: "Dictation audio stays in memory. Meetings use temporary audio files until you finish review.",
        granted: controller.microphoneAuthorized,
        buttonTitle: "Allow Microphone"
      ) {
        controller.requestMicrophonePermission()
      }

      permissionCard(
        symbol: "accessibility",
        title: "Accessibility",
        subtitle: "Enables global hold/double-tap hotkeys and instant paste into any app without clobbering your clipboard.",
        granted: controller.accessibilityTrusted,
        buttonTitle: "Open Accessibility Settings"
      ) {
        controller.requestAccessibilityPermission()
      }

      if !controller.accessibilityTrusted {
        Text("Tip: Click the + button or toggle Voice Mill on in Privacy & Security → Accessibility. This screen updates automatically.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  private var hotkeyTryoutStep: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Set Your Hotkey & Try It")
        .font(.title.weight(.bold))
      Text("Right Option (⌥) works out of the box with zero macOS shortcut conflicts, or pick Fn / 🌐 or any custom combo.")
        .foregroundStyle(.secondary)

      HotkeyRecorderView(controller: controller)

      VStack(alignment: .leading, spacing: 6) {
        Text("Live Tryout Box")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        TextEditor(text: $tryoutText)
          .font(.body)
          .frame(height: 110)
          .padding(6)
          .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
          )
        Text("Click inside the box above. Hold \(controller.prefs.hotkey.binding.displayName) to speak a sentence, or double-tap it for continuous hands-free dictation (tap again to finish).")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  private func featureRow(symbol: String, title: String, detail: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: symbol)
        .font(.title3)
        .foregroundStyle(VoiceMillTheme.accent)
        .frame(width: 24)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline)
        Text(detail).font(.subheadline).foregroundStyle(.secondary)
      }
    }
  }

  private func permissionCard(
    symbol: String,
    title: String,
    subtitle: String,
    granted: Bool,
    buttonTitle: String,
    action: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 14) {
      Image(systemName: symbol)
        .font(.title2)
        .foregroundStyle(granted ? VoiceMillTheme.accent : .secondary)
        .frame(width: 30)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.headline)
        Text(subtitle).font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      if granted {
        Label("Enabled", systemImage: "checkmark.circle.fill")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(VoiceMillTheme.accent)
      } else {
        Button(buttonTitle, action: action)
          .buttonStyle(.borderedProminent)
          .tint(VoiceMillTheme.accent)
      }
    }
    .padding(14)
    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }
}
