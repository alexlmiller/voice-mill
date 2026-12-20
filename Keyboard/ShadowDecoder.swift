import Foundation

extension Words {
  func practiceReplay(_ input: String, autoCap: Bool = true, reviewNext: Bool = true) -> PracticeReplay {
    var splits = [Int: Int]()
    let text = replay(input, autoCap: autoCap, reviewNext: reviewNext) { splits[$0] = $1 }
    return PracticeReplay(text: text, splits: splits)
  }
}

// Practice-only port of DecoderLab's joint1 search and both release overlays.
// Only the caller can score these readings. No learning or proxy access here.
struct ShadowDecoder {
  private let table: SwipeLexicon.Tables
  private let context: EnglishContext
  private let names: [String: String]
  private let deadline: TimeInterval

  static func decode(
    _ input: PracticeTaps, control: PracticeReplay, words: Words,
    budget: TimeInterval = ShadowReadings.budget
  ) -> ShadowReadings? {
    let end = ProcessInfo.processInfo.systemUptime + budget
    guard let context = EnglishContext.bundled, input.supported, control.text.count <= 256,
      input.points.count == input.text.count, let grid = Grid(input.boxes) else { return nil }
    return words.withPracticeLexicon { table, names in
      let decoder = Self(table: table, context: context, names: names, deadline: end)
      return decoder.readings(input, grid: grid, control: control)
    }
  }

  // Relative negative log likelihood, in key pitches. Extra-wide keys
  // (including space) have a flat central region. Only letters can be revised.
  typealias Costs = [UInt8: Double]
  struct Grid {
    let slots: [(UInt8, CGRect)]
    let dx: CGFloat, dy: CGFloat

    init?(_ boxes: [Character: CGRect]) {
      // Q/P and A/L own the outside margins. Use interior centers for
      // the pitch, but keep the full targets for edge and space costs.
      guard let w = boxes["w"], let e = boxes["e"], let s = boxes["s"] else { return nil }
      dx = e.midX - w.midX
      dy = s.midY - w.midY
      guard dx.isFinite, dy.isFinite, dx > 0, dy > 0 else { return nil }
      slots = "abcdefghijklmnopqrstuvwxyz ".compactMap { key in
        guard let b = boxes[key], b.midX.isFinite, b.midY.isFinite,
          b.width.isFinite, b.height.isFinite, b.width > 0, b.height > 0 else { return nil }
        return (key.asciiValue!, b)
      }
      guard slots.count == 27 else { return nil }
    }

    func costs(_ hit: UInt8, at p: CGPoint) -> Costs? {
      guard p.x.isFinite, p.y.isFinite else { return nil }
      var losses = Costs()
      for (c, box) in slots {
        let x = max(0, abs(p.x - box.midX) - max(0, box.width - dx) / 2) / (0.34 * dx)
        let y = (p.y - box.midY) / (0.32 * dy)
        losses[c] = Double(x * x + y * y) / 2
      }
      guard let base = losses[hit], base.isFinite else { return nil }
      return losses.mapValues { min(16, max(-3, $0 - base)) }
    }
  }

  private func edit(_ src: [UInt8], _ dst: [UInt8], _ taps: [Costs]) -> Double {
    if src.count == dst.count {
      let diffs = dst.indices.filter { src[$0] != dst[$0] }
      let cost = diffs.reduce(0.0) { $0 + (taps[$1][dst[$1]] ?? 12) }
      if diffs.count == 2, diffs[0] + 1 == diffs[1],
        src[diffs[0]] == dst[diffs[1]], src[diffs[1]] == dst[diffs[0]] {
        return min(cost, 5)
      }
      return cost
    }
    guard abs(src.count - dst.count) == 1 else { return .infinity }
    var best = Double.infinity
    for gap in 0..<max(src.count, dst.count) {
      var cost = 6.0
      for i in 0..<min(src.count, dst.count) {
        let s = src.count > dst.count && i >= gap ? i + 1 : i
        let d = dst.count > src.count && i >= gap ? i + 1 : i
        cost += taps[s][dst[d]] ?? 12
      }
      best = min(best, cost)
    }
    return best
  }

  private struct Prefix: Hashable {
    let head: String
    let tail: String
    let node: Int
  }

  private func frequency(_ word: String) -> Int {
    table.spellingFrequency(of: Array(word.utf8)) ?? 0
  }

  // Traverse the shared mapped trie instead of building a second prefix
  // index. Allow one missing boundary or one letter that landed near space.
  private func extend(_ taps: [Costs], pool: inout [String: Double]) {
    var beam = [(Prefix(head: "", tail: "", node: 0), 0.0)]
    for tap in taps {
      var next = [Prefix: Double]()
      let options = tap.filter { $0.key != 32 && $0.value < 6 }
      for (p, cost) in beam {
        let boundary = p.head.isEmpty && !p.tail.isEmpty && frequency(p.tail) >= 75
        if boundary, let space = tap[32], space < 6 {
          let k = Prefix(head: p.tail, tail: "", node: 0)
          next[k] = min(next[k] ?? .infinity, cost + space)
        }
        for (letter, loss) in options {
          let c = String(UnicodeScalar(letter))
          let child = p.tail.utf8.last == letter ? p.node : table.child(for: letter, from: p.node)
          if let child {
            let k = Prefix(head: p.head, tail: p.tail + c, node: child)
            next[k] = min(next[k] ?? .infinity, cost + loss)
          }
          if boundary, let first = table.child(for: letter, from: 0) {
            let k = Prefix(head: p.tail, tail: c, node: first)
            next[k] = min(next[k] ?? .infinity, cost + 5 + loss)
          }
        }
      }
      guard !next.isEmpty else { return }
      beam = next.sorted {
        ($0.value, $0.key.head, $0.key.tail) < ($1.value, $1.key.head, $1.key.tail)
      }.prefix(32).map { ($0.key, $0.value) }
    }
    for (p, cost) in beam where !p.tail.isEmpty && frequency(p.tail) >= 60 {
      let candidate = p.head.isEmpty ? p.tail : p.head + " " + p.tail
      pool[candidate] = min(pool[candidate] ?? .infinity, cost)
    }
  }

  private struct Option {
    let text: String
    let parts: [String]
    let cost: Double
    let bonus: Double
  }

  private func score(_ choice: Option, after history: [String]) -> (Double, [String]) {
    var value = choice.bonus - choice.cost
    var h = history
    for part in choice.parts {
      value += context.logProbability(part, after: h)
      h = Array(h.suffix(1)) + [part]
    }
    return (value, h)
  }

  private func shortlist(_ word: String, _ taps: [Costs], left: [String]) -> [Option] {
    let bytes = Array(word.utf8)
    let single = SpellingSearch.singleEdit(bytes, in: table, keyBias: [])
    let two = SpellingSearch.find(bytes, in: table, distance: .two)
    let three = SpellingSearch.find(bytes, in: table, distance: .three)
    let candidates = Set(single.scores.keys).union(two.edits.scores.keys).union(two.swaps.scores.keys)
      .union(three.edits.scores.keys).union(three.spatial.scores.keys)
    var pool = [word: 0.0]
    for candidate in candidates where candidate != word && frequency(candidate) > 0 {
      let cost = edit(bytes, Array(candidate.utf8), taps)
      if cost <= 16 { pool[candidate] = cost }
    }
    if bytes.count >= 3 { extend(taps, pool: &pool) }
    let bonus = frequency(word) > 0 ? 4.0 : 1.0
    let ranked = pool.map { text, cost -> (Option, Double) in
      let opt = Option(text: text, parts: text.split(separator: " ").map(String.init),
        cost: cost, bonus: text == word ? bonus : 0)
      return (opt, score(opt, after: left).0)
    }.sorted { (-$0.1, $0.0.text) < (-$1.1, $1.0.text) }
    return ranked.enumerated().compactMap { i, item in i < 8 || item.0.text == word ? item.0 : nil }
  }

  // Rank each first word by its best continuation. Similar following words
  // must not consume the confidence margin between distinct first words.
  private func winner(_ options: [Option], after history: [String], next: [Option]) -> Option {
    let ranked = options.map { item -> (Option, Double) in
      let (value, h) = score(item, after: history)
      let continuation = next.map { score($0, after: h).0 }.max() ?? 0
      return (item, value + continuation)
    }.sorted { (-$0.1, $0.0.text) < (-$1.1, $1.0.text) }
    if ranked.count > 1 && ranked[0].1 - ranked[1].1 < 1.5 {
      return options.first { $0.bonus != 0 }!
    }
    return ranked[0].0
  }

  private struct Phrase {
    var words = [String]()
    var gaps = [String]()
    var offsets = [Int]()

    init(_ text: String) {
      var start = text.startIndex
      for m in text.matches(of: /[A-Za-z’']+/) {
        gaps.append(String(text[start..<m.range.lowerBound]))
        words.append(String(text[m.range]))
        offsets.append(text.distance(from: text.startIndex, to: m.range.lowerBound))
        start = m.range.upperBound
      }
      gaps.append(String(text[start...]))
    }

    func joined() -> String {
      zip(gaps, words).map(+).joined() + (gaps.last ?? "")
    }
  }

  private func readings(_ input: PracticeTaps, grid: Grid, control: PracticeReplay) -> ShadowReadings? {
    let raw = Phrase(input.text), base = Phrase(control.text)
    guard !raw.words.isEmpty else { return nil }
    // Rank in raw tap order. Only overlay unchanged one-to-one words,
    // validating every separator against the actual release replay.
    var destinations = [Int?]()
    var cursor = 0
    for i in raw.words.indices {
      let count = control.splits[i] ?? 1
      guard count > 0, count <= base.words.count - cursor,
        raw.gaps[i] == base.gaps[cursor],
        base.gaps[(cursor + 1)..<(cursor + count)].allSatisfy({ $0 == " " })
      else { return nil }
      destinations.append(count == 1 && raw.words[i] == base.words[cursor] ? cursor : nil)
      cursor += count
    }
    guard cursor == base.words.count, raw.gaps.last == base.gaps.last else { return nil }
    var choices = [[Option]](), left = [String]()
    for (i, word) in raw.words.enumerated() {
      guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
      if raw.gaps[i].contains(where: { $0 != " " }) { left = [] }
      let lower = word.lowercased()
      if word == lower, word.count <= 18, names[word] == nil {
        var taps = [Costs]()
        for (j, hit) in word.utf8.enumerated() {
          guard let point = input.points[raw.offsets[i] + j],
            let costs = grid.costs(hit, at: point) else { return nil }
          taps.append(costs)
        }
        choices.append(shortlist(word, taps, left: left))
      } else {
        choices.append([])
      }
      left = Array(left.suffix(1)) + [lower]
    }

    var supplement = base, gated = base, additions = 0, strict = 0
    var history = [String](), evaluated = 0
    for i in raw.words.indices {
      guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
      if choices[i].isEmpty || raw.gaps[i].contains(where: { $0 != " " }) { history = [] }
      if choices[i].isEmpty { continue }
      let follows = i + 1 < choices.count && raw.gaps[i + 1].allSatisfy { $0 == " " }
      let choice = winner(choices[i], after: history, next: follows ? choices[i + 1] : [])
      history = Array((history + choice.parts).suffix(2))
      let typed = raw.words[i]
      guard let destination = destinations[i] else { continue }
      evaluated += 1
      guard choice.text != typed else { continue }
      supplement.words[destination] = choice.text
      additions += 1
      if frequency(typed) == 0 && choice.cost < 4.5 {
        gated.words[destination] = choice.text
        strict += 1
      }
    }
    guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
    return ShadowReadings(supplement: supplement.joined(), gated: gated.joined(),
      supplementChanges: additions, gatedChanges: strict,
      evaluatedWords: evaluated, protectedSplits: control.splits.count)
  }
}
