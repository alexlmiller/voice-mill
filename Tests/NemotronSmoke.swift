import Foundation
import AVFoundation

@main enum NemotronSmoke {
  static func main() throws {
    let engine = try NemotronSession(directory: URL(fileURLWithPath: ".build/models/nemotron"))
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length))!
    try file.read(into: buffer)
    precondition(buffer.format.sampleRate == 16000 && buffer.format.channelCount == 1)
    let audio = Data(bytes: buffer.floatChannelData![0], count: Int(buffer.frameLength)*4)
    var previous = ""
    for start in stride(from: 0, to: audio.count, by: 10240) {
      let end = min(start+10240, audio.count)
      let text = try engine.process(audio.subdata(in: start..<end), id: "smoke", offset: start, final: false)
      if text != previous { print(end/64, text); previous = text }
    }
    let final = try engine.process(Data(), id: "smoke", offset: audio.count, final: true)
    print("Final", final)
    precondition(!previous.isEmpty && final.hasPrefix(previous))
    let replay = try engine.process(audio, id: "replay", offset: 0, final: true)
    precondition(final == replay)
  }
}
