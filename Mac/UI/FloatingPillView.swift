import AppKit
import SwiftUI

enum VoiceMillTheme {
  static let accent = Color(
    nsColor: NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? .systemMint
        : NSColor(red: 0.0, green: 0.42, blue: 0.38, alpha: 1.0)
    }
  )

  static let pillAccent = Color(red: 0.32, green: 0.88, blue: 0.78)
}

struct FloatingPillView: View {
  @Bindable var controller: AppController
  var onDragEnd: ((CGFloat) -> Void)?

  @State private var isHovering = false
  @State private var expandedDrawer = false

  private var alignsToBottom: Bool {
    controller.prefs.pillAnchor == .bottomCenter
  }

  var body: some View {
    VStack(spacing: 8) {
      if alignsToBottom {
        Spacer(minLength: 0)
        transcriptDrawerIfNeeded
        pillCapsule
      } else {
        pillCapsule
        transcriptDrawerIfNeeded
        Spacer(minLength: 0)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(.horizontal, 12)
    .animation(.spring(response: 0.24, dampingFraction: 0.82), value: controller.pillState)
    .animation(.easeOut(duration: 0.16), value: isHovering)
  }

  @ViewBuilder
  private var transcriptDrawerIfNeeded: some View {
    if controller.prefs.showLiveTranscriptDrawer,
      controller.pillState == .recordingHandsFree,
      !controller.liveTranscriptPreview.isEmpty
    {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Label("Live transcript", systemImage: "waveform")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
          Spacer()
          Button {
            expandedDrawer.toggle()
          } label: {
            Image(systemName: expandedDrawer ? "chevron.down" : "chevron.up")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
        }
        Text(controller.liveTranscriptPreview)
          .font(.callout)
          .foregroundStyle(.white.opacity(0.92))
          .lineLimit(expandedDrawer ? 6 : 2)
          .truncationMode(.head)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .frame(width: 340)
      .background(.ultraThinMaterial.opacity(0.95), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
      )
      .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
      .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }
  }

  @ViewBuilder
  private var pillCapsule: some View {
    Group {
      switch controller.pillState {
      case .idle:
        idlePill
      case .recordingHold:
        holdPill
      case .recordingHandsFree:
        handsFreePill
      case .preparingModel:
        processingPill(label: "Preparing model…")
      case .transcribing:
        processingPill(label: "Transcribing…")
      case .formatting:
        processingPill(label: "Formatting…")
      case .toast(let toast):
        toastPill(toast)
      }
    }
    .onHover { hovering in
      isHovering = hovering
    }
    .gesture(
      DragGesture(minimumDistance: 12)
        .onEnded { _ in
          onDragEnd?(NSEvent.mouseLocation.y)
        }
    )
    .contextMenu {
      Button("Start Hands-Free Dictation") {
        controller.toggleHandsFreeManually()
      }
      if controller.lastTranscript != nil {
        Button("Paste Last Transcript (⌃⌘V)") {
          controller.pasteLastTranscript()
        }
      }
      Divider()
      Button(controller.prefs.pillAnchor == .bottomCenter ? "Dock to Top" : "Dock to Bottom") {
        controller.prefs.pillAnchor = controller.prefs.pillAnchor == .bottomCenter ? .topCenter : .bottomCenter
      }
      Button("Hide Pill for 1 Hour") {
        controller.hidePillForOneHour()
      }
    }
  }

  private var idlePill: some View {
    Button {
      controller.toggleHandsFreeManually()
    } label: {
      HStack(spacing: 6) {
        if isHovering {
          Image(systemName: "mic.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(VoiceMillTheme.pillAccent)
          Text("Hold \(controller.prefs.hotkey.binding.displayName) · Double-tap hands-free")
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.9))
            .lineLimit(1)
        } else {
          Capsule()
            .fill(.white.opacity(0.38))
            .frame(width: 28, height: 3.5)
        }
      }
      .padding(.horizontal, isHovering ? 12 : 14)
      .frame(height: isHovering ? 28 : 11)
      .background(
        Capsule()
          .fill(Color.black.opacity(isHovering ? 0.80 : 0.42))
      )
      .overlay(
        Capsule()
          .strokeBorder(.white.opacity(isHovering ? 0.18 : 0.12), lineWidth: 0.75)
      )
      .shadow(color: .black.opacity(isHovering ? 0.28 : 0.14), radius: isHovering ? 10 : 4, y: 2)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Start Voice Mill dictation")
  }

  private var holdPill: some View {
    HStack(spacing: 8) {
      Circle()
        .fill(VoiceMillTheme.pillAccent)
        .frame(width: 7, height: 7)
      WaveformBars(levels: controller.audioLevels, barCount: 14, color: VoiceMillTheme.pillAccent)
        .frame(width: 96, height: 20)
    }
    .padding(.horizontal, 14)
    .frame(height: 34)
    .background(pillBackground)
  }

  private var handsFreePill: some View {
    HStack(spacing: 10) {
      Button {
        controller.cancelManually()
      } label: {
        Image(systemName: "xmark")
          .font(.caption.weight(.bold))
          .foregroundStyle(.white.opacity(0.75))
          .frame(width: 22, height: 22)
          .background(.white.opacity(0.12), in: Circle())
      }
      .buttonStyle(.plain)
      .help("Cancel (Esc)")

      WaveformBars(levels: controller.audioLevels, barCount: 12, color: VoiceMillTheme.pillAccent)
        .frame(width: 78, height: 20)

      Text(formattedElapsed(controller.recordingElapsed))
        .font(.caption.monospacedDigit().weight(.medium))
        .foregroundStyle(.white.opacity(0.9))
        .frame(minWidth: 38, alignment: .trailing)

      Button {
        controller.stopManually()
      } label: {
        Image(systemName: "stop.fill")
          .font(.caption2.weight(.bold))
          .foregroundStyle(.black)
          .frame(width: 22, height: 22)
          .background(VoiceMillTheme.pillAccent, in: Circle())
      }
      .buttonStyle(.plain)
      .help("Finish & Insert (\(controller.prefs.hotkey.binding.displayName))")
    }
    .padding(.horizontal, 10)
    .frame(height: 36)
    .background(pillBackground)
  }

  private func processingPill(label: String) -> some View {
    HStack(spacing: 8) {
      ProgressView()
        .controlSize(.small)
        .tint(VoiceMillTheme.pillAccent)
      Text(label)
        .font(.caption.weight(.medium))
        .foregroundStyle(.white.opacity(0.9))
    }
    .padding(.horizontal, 14)
    .frame(height: 34)
    .background(pillBackground)
  }

  private func toastPill(_ toast: PillToast) -> some View {
    HStack(spacing: 8) {
      Image(systemName: toast.symbol)
        .font(.caption.weight(.semibold))
        .foregroundStyle(VoiceMillTheme.pillAccent)
      Text(toast.message)
        .font(.caption.weight(.medium))
        .foregroundStyle(.white.opacity(0.92))
        .lineLimit(1)
      if let actionTitle = toast.actionTitle, let kind = toast.actionKind {
        Button(actionTitle) {
          controller.handleToastAction(kind)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.black)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(VoiceMillTheme.pillAccent, in: Capsule())
        .buttonStyle(.plain)
      }
    }
    .padding(.horizontal, 12)
    .frame(height: 34)
    .background(pillBackground)
  }

  private var pillBackground: some View {
    Capsule()
      .fill(Color(nsColor: NSColor(white: 0.08, alpha: 0.90)))
      .overlay(
        Capsule()
          .strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
      )
      .shadow(color: .black.opacity(0.32), radius: 14, y: 4)
  }

  private func formattedElapsed(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds))
    let mins = total / 60
    let secs = total % 60
    return String(format: "%02d:%02d", mins, secs)
  }
}

struct WaveformBars: View {
  let levels: [Float]
  let barCount: Int
  let color: Color

  var body: some View {
    HStack(spacing: 3) {
      ForEach(0..<barCount, id: \.self) { idx in
        let level = barLevel(at: idx)
        Capsule()
          .fill(color.opacity(0.45 + 0.55 * Double(level)))
          .frame(width: 3, height: max(4, CGFloat(level) * 20))
      }
    }
    .animation(.easeOut(duration: 0.08), value: levels)
  }

  private func barLevel(at index: Int) -> Float {
    guard !levels.isEmpty else { return 0.1 }
    // Mirror slightly toward the center for a natural Wispr-style symmetric pulse.
    let center = Double(barCount - 1) / 2.0
    let dist = abs(Double(index) - center) / max(1.0, center)
    let sampleIdx = max(0, levels.count - 1 - Int(dist * Double(min(levels.count - 1, 8))))
    let envelope = Float(1.0 - 0.35 * dist)
    return max(0.08, min(1.0, levels[sampleIdx] * envelope))
  }
}
