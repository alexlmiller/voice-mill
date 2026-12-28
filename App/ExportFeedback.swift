#if VOICE_MILL_PERSONAL
import AppIntents
import Foundation
import UniformTypeIdentifiers

struct ExportVoiceMillFeedback: AppIntent {
  static var title: LocalizedStringResource = "Export Voice Mill Feedback"
  static var description = IntentDescription(
    "Exports encrypted dictation counts and timing statistics."
  )
  static var supportedModes: IntentModes { .background }
  static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
  static var isDiscoverable: Bool { true }

  func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
    let data: Data
    do { data = try ReportStore.export() } catch ReportError.disabled {
      throw ExportIssue.disabled
    } catch { throw ExportIssue.unavailable }
    return .result(value: IntentFile(data: data, filename: ReportBox.file, type: .data))
  }
  enum ExportIssue: LocalizedError {
    case disabled, unavailable
    var errorDescription: String? {
      switch self {
      case .disabled: return "Enable encrypted reports in Voice Mill’s Advanced settings."
      case .unavailable: return "Unlock this iPhone once after restarting, then try again."
      }
    }
  }
}

struct ExportVoiceMillTypingTraces: AppIntent {
  static var title: LocalizedStringResource = "Export Voice Mill Typing Traces"
  static var description = IntentDescription(
    "Exports encrypted failure-only typing traces for offline decoder replay."
  )
  static var supportedModes: IntentModes { .background }
  static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
  static var isDiscoverable: Bool { true }

  @Parameter(title: "Clear After Export", default: false)
  var clearAfterExport: Bool

  func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
    let data: Data
    do {
      data = try PersonalTypingTraceStore.export(clear: clearAfterExport)
    } catch ReportError.disabled {
      throw ExportIssue.disabled
    } catch {
      throw ExportIssue.unavailable
    }
    return .result(
      value: IntentFile(
        data: data,
        filename: PersonalTypingTraceStore.exportFilename,
        type: .data
      )
    )
  }

  enum ExportIssue: LocalizedError {
    case disabled, unavailable
    var errorDescription: String? {
      switch self {
      case .disabled: return "Enable personal typing traces in Voice Mill’s Advanced settings."
      case .unavailable: return "Unlock this iPhone once after restarting, then try again."
      }
    }
  }
}

struct VoiceMillShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: ExportVoiceMillTypingTraces(),
      phrases: [
        "Export typing traces from \(.applicationName)",
        "Export \(.applicationName) typing traces",
      ],
      shortTitle: "Export Typing Traces",
      systemImageName: "waveform.path.ecg"
    )
    AppShortcut(
      intent: ExportVoiceMillFeedback(),
      phrases: [
        "Export feedback from \(.applicationName)",
        "Export \(.applicationName) feedback",
      ],
      shortTitle: "Export Feedback",
      systemImageName: "lock.doc"
    )
  }
}

#if DEBUG && targetEnvironment(simulator)
  extension ExportVoiceMillFeedback {
    @MainActor static func probe() async {
      let dir = URL.documentsDirectory
      let outcome = dir.appendingPathComponent("probe-status")
      do {
        try ReportStore.configure(enabled: true, reset: true)
        defer { try? ReportStore.configure(enabled: false) }
        let day = ReviewCalendar.day()
        let measurement = SpeechTiming(
          capture: 21, recognition: 881, insertion: 8, inference: 1000, early: true,
          route: "never export this phrase", total: 910)
        for version in [5, 6] {
          try ReportStore.record(day: day, build: version) { stats in
            for i in 0..<130 {
              stats.attempts += 1
              let attempt = ReportAttempt(
                day: day, first: i == 0, retried: false, engine: .parakeet)
              attempt.inserted(&stats, timing: measurement, start: 77)
            }
          }
        }
        guard let result = try await ExportVoiceMillFeedback().perform().value,
          result.filename == ReportBox.file, result.data.count > 128,
          result.data.range(of: Data(measurement.route.utf8)) == nil
        else { throw ReportError.invalid }
        try result.data.write(to: dir.appendingPathComponent(result.filename), options: .atomic)
        try ReportStore.configure(enabled: false)
        guard (try? ReportStore.export()) == nil else { throw ReportError.invalid }
        try "PASS \(result.filename) \(result.data.count) bytes".write(
          to: outcome, atomically: true, encoding: .utf8)
      } catch {
        try? "FAILED \(error)".write(to: outcome, atomically: true, encoding: .utf8)
      }
    }
  }
#endif
#endif
