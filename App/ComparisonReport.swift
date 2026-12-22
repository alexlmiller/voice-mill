import Foundation

// Explicit export boundary. Only the two readings from this take and their
// text transformations belong here. Never encode settings or input buffers.
struct ComparisonReport: Encodable {
  let build: String
  let recordingMS: Int
  let parakeet: Result
  let nemotron: Result

  struct Result: Encodable {
    let recognition: EngineTrial.Reading
    var cleaned: String?
    var cleanupMS: Double?
    var formatting: FormattingExperiment.Results?
    var skipped: String?
    var reusedFormatting = false

    static func process(
      _ reading: EngineTrial.Reading, rules: [Rule], reusing first: Result? = nil,
      experiment: FormattingExperiment, progress: @MainActor @Sendable (FormattingExperiment.Method) -> Void
    ) async throws -> Result {
      var result = Result(recognition: reading)
      guard let raw = reading.transcript else { return result }
      try Task.checkCancellation()
      let start = ProcessInfo.processInfo.systemUptime
      let cleaned = Cleanup.apply(raw, rules: rules)
      result.cleanupMS = ((ProcessInfo.processInfo.systemUptime - start) * 10000).rounded() / 10
      result.cleaned = cleaned
      // Only reuse the other engine's formatting within this recording.
      // Comparing identical text twice would measure cold vs warm startup.
      if let original = first?.cleaned, let check = first?.formatting,
        original.utf8.elementsEqual(cleaned.utf8) {
        result.formatting = check
        result.reusedFormatting = true
        return result
      }
      do {
        result.formatting = try await experiment.run(cleaned, progress: progress)
      } catch let issue as FormatTrial.InputIssue {
        result.skipped = issue.rawValue
      } catch {
        try Task.checkCancellation()
        result.skipped = "Formatting interrupted."
      }
      return result
    }
  }

  var json: String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
  }
}
