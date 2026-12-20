import AVFoundation
import Speech

// A draft never replaces the full recording used at Stop.
@MainActor final class LivePreview {
  typealias Mode = PreviewMode
  typealias Deliver = @MainActor (String, String) -> Void
  private let mode: Mode
  private let link: SpeechLink
  private var deliver: Deliver?
  private var apple: ApplePreview?
  private var sent = 0
  private var lastSignal = 0
  private var busy = false
  private var last = ""
  init(mode: Mode, link: SpeechLink, hints: [String], deliver: @escaping Deliver) {
    self.mode = mode
    self.link = link
    self.deliver = deliver
    if mode == .apple {
      apple = ApplePreview(hints: hints) { [weak self] text, engine in
        self?.emit(text, engine)
      }
    }
  }
  private func emit(_ value: String, _ engine: String) {
    let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text != last || text.isEmpty else { return }
    last = text
    deliver?(text, engine)
  }
  func append(_ pcm: Data, signal: Int) {
    guard deliver != nil, pcm.count > sent else { return }
    if let apple {
      apple.push(pcm.subdata(in: sent..<pcm.count))
      sent = pcm.count
      return
    }
    // The bundled TDT engine takes snapshots. One in flight, no queue,
    // bounded to short messages. Skip silence and unchanged drafts.
    guard mode == .parakeet, !busy, signal > lastSignal, pcm.count <= 14 * 64000,
      pcm.count - sent >= (sent == 0 ? 53760 : 25600)
    else { return }
    busy = true
    sent = pcm.count
    lastSignal = signal
    link.decode(pcm) { [weak self] result in
      guard let self, self.deliver != nil else { return }
      self.busy = false
      if let text = result.text, !text.isEmpty {
        self.emit(text, result.route)
      } else if result.text == nil {
        // Avoid retrying a broken speech link for every preview. The final
        // pass still has the complete recording and the usual recovery path.
        self.emit("", result.route)
        self.deliver = nil
      }
    }
  }
  func cancel() {
    deliver = nil
    apple?.cancel()
    if busy { link.abandon() }
  }
}
