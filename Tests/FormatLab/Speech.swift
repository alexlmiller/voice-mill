import Foundation

@main
struct SpeechReplay {
  static func main() async throws {
    let model = URL(fileURLWithPath: CommandLine.arguments[1])
    let engine = try Parakeet(fromModelURL: model, backendFactory: {
      try ParakeetCoreMLBackend(modelDirectoryURL: $0, cpuOnly: false)
    })
    while let file = readLine() {
      let bytes = try Data(contentsOf: URL(fileURLWithPath: file))
      precondition(bytes.count % 2 == 0 && bytes.count < 59 * 32000)
      var samples = bytes.withUnsafeBytes { raw in
        raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 }
      }
      // Same 200 ms tail and segment join as Speech/Channel.swift.
      samples.append(contentsOf: repeatElement(0, count: 3200))
      let text = try await engine.transcribe(audioFrames: samples).map(\.text)
        .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
      print(String(decoding: try JSONEncoder().encode(text), as: UTF8.self))
    }
  }
}
