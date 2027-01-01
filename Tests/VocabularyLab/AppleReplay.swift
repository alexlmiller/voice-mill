import Foundation

@main
struct AppleReplay {
  static func main() async throws {
    while let path = readLine() {
      let data = try Data(contentsOf: URL(fileURLWithPath: path))
      let samples = data.withUnsafeBytes { buffer in
        buffer.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 }
      }
      let pcm = samples.withUnsafeBytes { Data($0) }
      let (text, route) = try await LocalSpeech.transcribe(pcm)
      guard route == "Apple" else {
        throw NSError(domain: "Expected SpeechTranscriber, got \(route)", code: 1)
      }
      print(String(decoding: try JSONEncoder().encode(text), as: UTF8.self))
    }
  }
}
