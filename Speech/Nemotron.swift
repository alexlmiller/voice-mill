import Foundation

enum NemoError: Error {
  case missingAssets(String), unsupportedLanguage(String), invalidResult(String)
}

final class NemotronSession {
  private let engine: CoreMLNemotronEngine
  private let vocabulary: NemoVocabulary
  private var recognizer: NemotronRecognizer?
  private var pieces = [String]()
  private var session = ""

  private let maxBytes: Int

  init(directory: URL, maxSeconds: Int = 61) throws {
    maxBytes = max(1, maxSeconds) * 64000
    vocabulary = try NemoVocabulary(contentsOf: directory.appendingPathComponent("vocab.json"))
    engine = try CoreMLNemotronEngine(directory: directory, configuration: .init(function: "chunk_560ms"))
  }

  func discard(_ id: String) { if id == session { clear() } }

  private func clear() {
    recognizer = nil
    pieces.removeAll()
    session = ""
  }

  func process(_ data: Data, id: String, offset: Int, final: Bool) throws -> String {
    if offset == 0 {
      clear()
      session = id
      // Slot zero is en-US in the pinned prompts.json.
      recognizer = try NemotronRecognizer(engine: engine, vocabulary: vocabulary, prompt: 0)
    }
    guard let recognizer, session == id, offset == recognizer.receivedSampleCount * 4,
          data.count % 4 == 0, offset + data.count <= maxBytes else {
      throw NemoError.invalidResult("Discontinuous audio")
    }
    defer { if final { clear() } }
    var samples = [Float](repeating: 0, count: data.count / 4)
    _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
    guard samples.allSatisfy(\.isFinite) else { throw NemoError.invalidResult("Invalid PCM") }
    recognizer.append(samples)
    let update = try recognizer.process(endOfInput: final)
    pieces += update.committed.map(\.piece)
    return NemoVocabulary.text(pieces: pieces).split(separator: " ").joined(separator: " ")
  }
}
