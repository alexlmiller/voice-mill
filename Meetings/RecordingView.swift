import SwiftUI

struct RecordingView: View {
  @ObservedObject var session: MeetingSession
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var paused = false
  @State private var seconds = 0
  @State private var microphone = 0.0
  @State private var browser = 0.0
  @State private var history = Array(repeating: 0.0, count: 91)
  @State private var showSources = false
  @State private var stopping = false

  private var sourceInfo: String {
    if session.call {
      return
        "Voice Mill records all \(session.sourceLabel) audio and your microphone, even when you’re muted in Meet."
    }
    #if os(iOS)
      return "Audio stays on this iPhone during review."
    #else
      return "Audio stays on this Mac during review."
    #endif
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("New meeting").font(.headline)
        Spacer()
        Button {
          showSources = true
        } label: {
          Label(session.call ? "Browser call" : "In person", systemImage: "slider.horizontal.3")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .frame(minHeight: 44)
      }
      .padding(.horizontal, 20)
      Divider()
      GeometryReader { area in
        ScrollView {
          VStack(spacing: area.size.height < 500 ? 12 : 19) {
            Label(
              paused ? "Paused" : "Recording", systemImage: paused ? "pause.fill" : "record.circle"
            )
            .font(.headline).foregroundStyle(.red)
            Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
              .font(.system(size: min(72, max(49, area.size.width * 0.095)), weight: .light))
              .monospacedDigit()
              .accessibilityLabel("Recorded time")
              .accessibilityValue("\(seconds / 60) minutes, \(seconds % 60) seconds")
            Text(session.title).font(.title2.weight(.semibold)).lineLimit(2)
            waveform.frame(height: area.size.height < 500 ? 70 : 105)
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 22) { meters }
              VStack(spacing: 12) { meters }
            }
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 12) { controls }
              VStack(spacing: 10) { controls }
            }
            .padding(.top, 10)
            .disabled(stopping)
            Text(sourceInfo).font(.callout).foregroundStyle(.secondary)
          }
          .multilineTextAlignment(.center)
          .frame(maxWidth: 560)
          .padding(20)
          .frame(maxWidth: .infinity, minHeight: area.size.height)
        }
      }
    }
    .alert("Recording sources", isPresented: $showSources) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(
        (session.call ? "Microphone and \(session.sourceLabel) audio." : "Microphone only.")
          + " Stop recording before changing sources.")
    }
    .task { await monitor() }
  }

  private var waveform: some View {
    Canvas { context, size in
      let stride = size.width / CGFloat(history.count)
      let width = max(1, stride * 0.55)
      for (index, level) in history.enumerated() {
        let height = max(3, size.height * level)
        let rect = CGRect(
          x: CGFloat(index) * stride, y: (size.height - height) / 2,
          width: width, height: height)
        context.fill(
          Path(roundedRect: rect, cornerRadius: width / 2),
          with: .color(Color.accentColor.opacity(paused ? 0.35 : 0.95)))
      }
    }
    .accessibilityHidden(true)
  }

  @ViewBuilder private var meters: some View {
    meter("Microphone", icon: "mic", level: microphone)
    if session.call { meter(session.sourceLabel, icon: "display", level: browser) }
  }

  private func meter(_ title: String, icon: String, level: Double) -> some View {
    HStack(spacing: 8) {
      Label(title, systemImage: icon).font(.callout).foregroundStyle(.secondary)
      HStack(spacing: 2) {
        ForEach(0..<13, id: \.self) { index in
          RoundedRectangle(cornerRadius: 1)
            .fill(Double(index) < level * 13 ? Color.accentColor : Color.secondary.opacity(0.2))
            .frame(width: 3, height: 12)
        }
      }
    }
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(title) level")
    .accessibilityValue(level.formatted(.percent.precision(.fractionLength(0))))
  }

  @ViewBuilder private var controls: some View {
    Button {
      if MeetingSession.isSample {
        paused.toggle()
      } else {
        session.recorder.setPaused(!paused)
        paused = session.recorder.isPaused
      }
      microphone = 0
      browser = 0
    } label: {
      Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
        .fixedSize()
    }
    .buttonStyle(.bordered)
    .controlSize(.large)
    Button {
      stopping = true
      if MeetingSession.isSample { session.phase = .review } else { Task { await session.stop() } }
    } label: {
      Label("Stop & transcribe", systemImage: "stop.fill").fixedSize()
    }
    .buttonStyle(.borderedProminent)
    .tint(.red)
    .controlSize(.large)
  }

  private func monitor() async {
    paused = session.recorder.isPaused
    seconds = Int(session.recorder.elapsed)
    var sampleTick = 0
    if MeetingSession.isSample {
      history = history.indices.map { i in
        0.06 + 0.83 * abs(sin(Double(i) * 1.97) * cos(Double(i) * 0.19))
      }
    }
    while !Task.isCancelled {
      if !paused {
        if MeetingSession.isSample {
          seconds = 754 + sampleTick / 10
          microphone = abs(sin(Double(sampleTick) * 0.4)) * 0.8
          browser = session.call ? abs(cos(Double(sampleTick) * 0.7)) * 0.55 : 0
          sampleTick += reduceMotion ? 5 : 1
        } else {
          seconds = Int(session.recorder.elapsed)
          (microphone, browser) = session.recorder.levels()
        }
        history.removeFirst()
        history.append(max(microphone, browser))
      }
      do { try await Task.sleep(for: .milliseconds(reduceMotion ? 500 : 100)) } catch { return }
    }
  }
}
