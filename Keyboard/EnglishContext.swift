import Foundation

// KeyVox KVLM0002. The file is read-only and shared across keyboards. Only
// the current lookup holds the two preceding tokens, never a text cache.
struct EnglishContext: Sendable {
  private let data: Data
  private static let unigrams = 28
  private static let bigrams = unigrams + 107_000 * 9
  private static let trigrams = bigrams + 800_000 * 10
  private static let tokens = 31_167_351

  init?(data: Data) {
    // Pin the format, dimensions and file length before any unaligned read.
    guard data.count == Self.trigrams + 600_000 * 10,
      data.prefix(8).elementsEqual("KVLM0002".utf8),
      data.withUnsafeBytes({ bytes in
        UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self)) == Self.tokens
          && UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 16, as: UInt32.self)) == 107_000
          && UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 20, as: UInt32.self)) == 800_000
          && UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 24, as: UInt32.self)) == 600_000
      })
    else { return nil }
    self.data = data
  }

  static let bundled: Self? = {
    #if FORMAT_CONTEXT_ONLY && os(iOS)
      guard let plugins = Bundle.main.builtInPlugInsURL,
        let bundle = Bundle(url: plugins.appendingPathComponent("VoiceMillKeyboard.appex")) else { return nil }
    #else
      let bundle = Bundle.main
    #endif
    let url = bundle.url(forResource: "context_model", withExtension: "bin", subdirectory: "English")
      ?? bundle.url(forResource: "context_model", withExtension: "bin")
    guard let url,
      let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
    return Self(data: data)
  }()

  private static func hash(_ word: String, from prefix: UInt64 = 14695981039346656037) -> UInt64 {
    word.utf8.reduce(prefix) { ($0 ^ UInt64($1)) &* 1099511628211 }
  }

  // Sorted 64-bit FNV-1a hashes are uniformly distributed across 0...UInt64.max.
  // Estimate the index via one full-width multiply, gallop to bracket, then finish
  // with binary search. Zero extra RAM and bit-exact with plain binary search.
  private func lookup(_ key: UInt64, at offset: Int) -> Double? {
    let stride = offset == Self.unigrams ? 9 : 10
    let end = offset == Self.unigrams ? Self.bigrams : offset == Self.bigrams ? Self.trigrams : data.count
    let count = (end - offset) / stride
    guard count > 0 else { return nil }
    return data.withUnsafeBytes { bytes in
      @inline(__always) func hashAt(_ index: Int) -> UInt64 {
        UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + index * stride, as: UInt64.self))
      }
      @inline(__always) func valueAt(_ index: Int) -> Double {
        Double(bytes[offset + index * stride + stride - 1]) * 16 / 255
      }
      var low = 0, high = count
      let est = Int(UInt64(count - 1).multipliedFullWidth(by: key).high)
      let estVal = hashAt(est)
      if estVal == key { return valueAt(est) }
      if estVal < key {
        low = est + 1
        var step = 1
        while low < count {
          let probe = min(count - 1, low + step)
          let probeVal = hashAt(probe)
          if probeVal == key { return valueAt(probe) }
          if probeVal < key {
            low = probe + 1
            step &*= 2
          } else {
            high = probe
            break
          }
        }
      } else {
        high = est
        var step = 1
        while high > 0 {
          let probe = max(0, high - step)
          let probeVal = hashAt(probe)
          if probeVal == key { return valueAt(probe) }
          if probeVal > key {
            high = probe
            step &*= 2
          } else {
            low = probe + 1
            break
          }
        }
      }
      while low < high {
        let mid = low + (high - low) / 2
        let found = hashAt(mid)
        if found == key { return valueAt(mid) }
        if found < key { low = mid + 1 } else { high = mid }
      }
      return nil
    }
  }

  // Use the same backoff as Tests/context_probe.py. Keep the evidence
  // order so a backed-off bigram cannot trigger a retrospective edit.
  private func score(_ word: String, older: String, last: String, count: Double)
    -> (value: Double, order: Int)
  {
    let start = (Self.hash(older) ^ 254) &* 1099511628211
    let trigram = (Self.hash(last, from: start) ^ 255) &* 1099511628211
    if let v = lookup(Self.hash(word, from: trigram), at: Self.trigrams) {
      return (v - 16, 3)
    }
    let bigram = (Self.hash(last) ^ 255) &* 1099511628211
    if let v = lookup(Self.hash(word, from: bigram), at: Self.bigrams) {
      return (v - 16 + log(0.4), 2)
    }
    return (count - log(Double(Self.tokens)) + 2 * log(0.4), 1)
  }

  // Shared backoff for DecoderLab replay, including a fresh sentence.
  func logProbabilityAndOrder(_ word: String, after history: [String]) -> (value: Double, order: Int) {
    let count = lookup(Self.hash(word), at: Self.unigrams) ?? 0
    if let last = history.last {
      let older = history.dropLast().last ?? "<s>"
      return score(word, older: older, last: last, count: count)
    }
    let start = (Self.hash("<s>") ^ 255) &* 1099511628211
    if let v = lookup(Self.hash(word, from: start), at: Self.bigrams) { return (v - 16, 2) }
    return (count - log(Double(Self.tokens)) + log(0.4), 1)
  }

  func logProbability(_ word: String, after history: [String]) -> Double {
    logProbabilityAndOrder(word, after: history).value
  }

  func unigramLogCount(_ word: String) -> Double? {
    lookup(Self.hash(word), at: Self.unigrams)
  }

  func unigramLogFrequency(_ word: String) -> Double {
    let key = word.lowercased().replacingOccurrences(of: "’", with: "'")
    return lookup(Self.hash(key), at: Self.unigrams) ?? 0
  }

  func contextLift(_ word: String, after history: [String]) -> Double {
    let key = word.lowercased().replacingOccurrences(of: "’", with: "'")
    let count = lookup(Self.hash(key), at: Self.unigrams) ?? 0
    return logProbability(key, after: history) - (count - log(Double(Self.tokens)))
  }

  func supportsJoin(_ a: String, _ b: String, _ c: String, _ d: String) -> Bool {
    let left = score(c, older: a, last: b, count: lookup(Self.hash(c), at: Self.unigrams) ?? 0)
    let right = score(d, older: b, last: c, count: lookup(Self.hash(d), at: Self.unigrams) ?? 0)
    guard left.order == 3 || right.order == 3 else { return false }
    return left.value + right.value - logProbability(c, after: []) - logProbability(d, after: [c]) > log(10)
  }

  #if !FORMAT_CONTEXT_ONLY
  // Score one-edit alternatives against up to two preceding words. A
  // backoff can compete but cannot win. Keep real words if the sequence
  // itself was observed, even when another completion is more common.
  func contextualEdit(
    _ typed: String, history: [String], known: Bool, edits: SpellingCandidates
  ) -> String? {
    guard let last = history.last, !edits.scores.isEmpty else { return nil }
    let older = history.dropLast().last ?? "<s>"
    let count = lookup(Self.hash(typed), at: Self.unigrams) ?? 0
    guard count < log(32) else { return nil }
    let original = score(typed, older: older, last: last, count: count)
    guard original.order == 1 else { return nil }
    var scores = SpellingCandidates()
    for word in edits.scores.keys {
      guard let frequency = lookup(Self.hash(word), at: Self.unigrams) else { continue }
      let fit = score(word, older: older, last: last, count: frequency)
      // Reward a specific phrase over a ubiquitous short word, with a cap
      // so an isolated rare pairing cannot dominate.
      let lift = min(3.2, max(0, fit.value - frequency + log(Double(Self.tokens))) * 0.3)
      scores.consider(word, score: Int((fit.value + lift - original.value) * 1000))
    }
    let ranked = scores.ranked
    guard let best = ranked.first, best.value >= (known ? 9000 : 7000),
      let frequency = lookup(Self.hash(best.key), at: Self.unigrams) else { return nil }
    let fit = score(best.key, older: older, last: last, count: frequency)
    // Allow a rarer completion only when this specific pairing carries
    // substantially more evidence than its standalone frequency.
    let specific = frequency >= log(11) && fit.value > -4
      && fit.value - frequency + log(Double(Self.tokens)) > log(10000)
    guard ranked.margin >= 1800, fit.order > 1,
      fit.value > (known ? -4.9 : -6.8),
      specific || frequency >= log(known ? 10000 : 200) else { return nil }
    return best.key
  }

  func pick(
    _ typed: String, previous: [String], candidates: Set<String>, following: String? = nil
  ) -> (word: String, confident: Bool)? {
    guard let last = previous.last, !candidates.isEmpty else { return nil }
    let unigram = lookup(Self.hash(typed), at: Self.unigrams)
    // A second look has stronger evidence requirements. Still exclude
    // common abbreviations and every attested spelling of 3+ characters.
    if typed.utf8.count == 2 {
      if following != nil {
        guard (unigram ?? 0) < log(200) else { return nil }
      } else {
        guard previous.count == 2, (unigram ?? 0) < log(11) else { return nil }
      }
    } else if unigram != nil { return nil }

    let older = previous.count == 2 ? previous[0] : "<s>"
    let rightCount = following.flatMap { lookup(Self.hash($0), at: Self.unigrams) } ?? 0
    func joint(_ word: String, count: Double) -> Double {
      let left = score(word, older: older, last: last, count: count)
      guard let following else { return left.value }
      return left.value + score(following, older: last, last: word, count: rightCount).value
    }
    let literal = joint(typed, count: unigram ?? 0)
    var scores = SpellingCandidates()
    for word in candidates {
      guard let count = lookup(Self.hash(word), at: Self.unigrams), count >= log(11) else { continue }
      let delta = joint(word, count: count) - literal
      if delta > 0 { scores.consider(word, score: Int(delta * 1000)) }
    }
    // Millinats relative to the literal. A runner-up closer than 100:1
    // can only be shown as a choice. This is a score ratio, not confidence.
    let ranked = scores.ranked
    guard let best = ranked.winner(minimum: 1387, lead: 1387) else { return nil }
    let winner = score(best.key, older: older, last: last, count: 0)
    guard winner.order > 1 else { return nil }
    if let following {
      // Require the entire three-word span, independent support from
      // the new word, and a clear lead over both literal and rivals.
      let right = score(following, older: last, last: best.key, count: rightCount)
      let original = score(following, older: last, last: typed, count: rightCount)
      guard right.order == 3, right.value - original.value >= log(4),
        winner.value >= log(typed.utf8.count == 2 ? 0.01 : 0.0005) else { return nil }
      let safeShort = typed.utf8.count != 2 || (previous.count == 2 && (unigram ?? 0) < log(11))
      return (best.key, safeShort && ranked.margin >= 4606)
    }
    // Two letters may be initials. Even a large relative margin on
    // a very unlikely expression is insufficient to commit on Space.
    let supported = typed.utf8.count > 2 || winner.value >= log(0.01)
    return (best.key, supported && ranked.margin >= 4606)
  }
  #endif
}
