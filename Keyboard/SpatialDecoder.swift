import CoreGraphics
import Foundation

// Unified touch-coordinate Bayesian decoder combining Gaussian tap likelihoods,
// physical length-change costs, trie beam splits, apostrophe contractions,
// 1-word lookahead, extra-space merging, and spatial/contextual safety gates.
struct SpatialDecoder {
  struct Config: Sendable {
    var sigmaX: Double = 0.34
    var sigmaY: Double = 0.32
    var lmWeight: Double = 1.0
    var realWordMaxTap: Double = 2.6
    var realWordMaxTotal: Double = 4.2
    var rareWordMaxTap: Double = 6.8
    var rareWordMaxTotal: Double = 7.0
    var shortUnkMaxTap: Double = 3.2
    var margin: Double = 1.5
    var realWordBonus: Double = 4.0
    var unkBonus: Double = 1.0
    var lookahead: Bool = true
    var merge: Bool = true
    var ambiguousContractions: Bool = false
    var ambiguousContractionMargin: Double = 1.8
    var contractions: Bool = true
    var hybridFallback: Bool = false

    static let strict = Config(
      realWordMaxTap: 1.8,
      realWordMaxTotal: 3.0,
      rareWordMaxTap: 2.5,
      rareWordMaxTotal: 3.0,
      shortUnkMaxTap: 2.5,
      margin: 1.8,
      realWordBonus: 4.5,
      unkBonus: 1.2,
      lookahead: false,
      merge: false
    )

    static let balanced = Config(
      realWordMaxTap: 2.8,
      realWordMaxTotal: 4.5,
      rareWordMaxTap: 5.5,
      rareWordMaxTotal: 5.8,
      shortUnkMaxTap: 3.4,
      margin: 1.5,
      realWordBonus: 4.0,
      unkBonus: 1.0,
      lookahead: false,
      merge: false
    )

    static let jointMerge = Config(
      realWordMaxTap: 3.6,
      realWordMaxTotal: 4.5,
      rareWordMaxTap: 6.8,
      rareWordMaxTotal: 7.0,
      shortUnkMaxTap: 3.2,
      margin: 1.5,
      realWordBonus: 4.5,
      unkBonus: 1.0,
      lookahead: true,
      merge: true,
      ambiguousContractions: true,
      ambiguousContractionMargin: 2.2
    )

    static let jointMergeStrict = Config(
      realWordMaxTap: 1.8,
      realWordMaxTotal: 3.0,
      rareWordMaxTap: 3.2,
      rareWordMaxTotal: 3.5,
      shortUnkMaxTap: 2.4,
      margin: 1.6,
      realWordBonus: 4.5,
      unkBonus: 1.1,
      lookahead: true,
      merge: true,
      ambiguousContractions: true,
      ambiguousContractionMargin: 2.2
    )
  }

  // Flat 27-slot relative negative log-likelihood array: 0..<26 = a...z, 26 = space.
  struct TapCosts: Sendable {
    let values: [Double]
    let hasPoint: Bool

    @inline(__always) subscript(ascii: UInt8) -> Double {
      if ascii >= 97 && ascii <= 122 { return values[Int(ascii - 97)] }
      if ascii == 32 { return values[26] }
      return 12.0
    }

    @inline(__always) var space: Double { values[26] }

    static let hardTable: [TapCosts] = (0..<26).map { i in
      let hit = UInt8(97 + i)
      var vals = [Double](repeating: 12.0, count: 27)
      for j in 0..<26 {
        let other = UInt8(97 + j)
        if other == hit { vals[j] = 0.0 }
        else if Words.neighbor(hit, other) { vals[j] = 4.5 }
      }
      if "cvbnm".utf8.contains(hit) { vals[26] = 4.5 }
      return TapCosts(values: vals, hasPoint: false)
    }

    static func hard(for ascii: UInt8) -> TapCosts {
      if ascii >= 97 && ascii <= 122 { return hardTable[Int(ascii - 97)] }
      return TapCosts(values: [Double](repeating: 12.0, count: 27), hasPoint: false)
    }
  }

  struct Grid: Sendable {
    // 27 slots: 0..<26 = a...z, 26 = space.
    let midX: [Double]
    let midY: [Double]
    let halfFlatX: [Double]
    let dx: Double
    let dy: Double
    let spaceTopY: Double

    init?(_ boxes: [Character: CGRect], profile: SpatialProfile? = nil) {
      guard let w = boxes["w"], let e = boxes["e"], let s = boxes["s"] else { return nil }
      let pdx = Double(e.midX - w.midX)
      let pdy = Double(s.midY - w.midY)
      guard pdx.isFinite, pdy.isFinite, pdx > 0, pdy > 0 else { return nil }
      dx = pdx
      dy = pdy
      var xs = [Double](repeating: 0, count: 27)
      var ys = [Double](repeating: 0, count: 27)
      var flats = [Double](repeating: 0, count: 27)
      for i in 0..<26 {
        let ch = Character(UnicodeScalar(97 + i)!)
        guard let b = boxes[ch], b.midX.isFinite, b.midY.isFinite,
          b.width.isFinite, b.height.isFinite, b.width > 0, b.height > 0
        else {
          return nil
        }
        let off = profile?.offset(for: ch) ?? (dx: 0, dy: 0)
        xs[i] = Double(b.midX) + off.dx * Double(b.width)
        ys[i] = Double(b.midY) + off.dy * Double(b.height)
        flats[i] = max(0, Double(b.width) - pdx) / 2.0
      }
      guard let sp = boxes[" "], sp.midX.isFinite, sp.midY.isFinite,
        sp.width.isFinite, sp.height.isFinite, sp.width > 0, sp.height > 0
      else { return nil }
      let spOff = profile?.offset(for: " ") ?? (dx: 0, dy: 0)
      xs[26] = Double(sp.midX) + spOff.dx * Double(sp.width)
      ys[26] = Double(sp.midY) + spOff.dy * Double(sp.height)
      flats[26] = max(0, Double(sp.width) - pdx) / 2.0
      spaceTopY = Double(sp.minY)
      midX = xs
      midY = ys
      halfFlatX = flats
    }

    func costs(_ hit: UInt8, at p: CGPoint, sigmaX: Double = 0.34, sigmaY: Double = 0.32) -> TapCosts? {
      guard p.x.isFinite, p.y.isFinite else { return nil }
      let px = Double(p.x), py = Double(p.y)
      let invX = 1.0 / (sigmaX * dx)
      let invY = 1.0 / (sigmaY * dy)
      var raw = [Double](repeating: 0, count: 27)
      for i in 0..<27 {
        let rx = max(0.0, abs(px - midX[i]) - halfFlatX[i]) * invX
        let ry = (py - midY[i]) * invY
        raw[i] = 0.5 * (rx * rx + ry * ry)
      }
      let hitIdx = (hit >= 97 && hit <= 122) ? Int(hit - 97) : (hit == 32 ? 26 : -1)
      guard hitIdx >= 0 else { return nil }
      let base = raw[hitIdx]
      guard base.isFinite else { return nil }
      var out = [Double](repeating: 0, count: 27)
      for i in 0..<27 {
        out[i] = min(16.0, max(-3.0, raw[i] - base))
      }
      return TapCosts(values: out, hasPoint: true)
    }
  }

  enum EditKind: Sendable {
    case literal
    case substitution
    case structural
    case structuralDeletion
    case contraction
    case ambiguousContraction
    case unknownEdit
  }

  struct Option: Sendable {
    let text: String           // lowercased or properly cased contraction ("I'm", "he's")
    let parts: [String]        // lowercased LM tokens
    let cost: Double
    let maxTap: Double
    let isLiteral: Bool
    let isContraction: Bool
    let isAmbiguousContraction: Bool
    let bonus: Double
    let kind: EditKind

    init(
      text: String, parts: [String], cost: Double, maxTap: Double,
      isLiteral: Bool, isContraction: Bool, isAmbiguousContraction: Bool,
      bonus: Double, kind: EditKind? = nil
    ) {
      self.text = text
      self.parts = parts
      self.cost = cost
      self.maxTap = maxTap
      self.isLiteral = isLiteral
      self.isContraction = isContraction
      self.isAmbiguousContraction = isAmbiguousContraction
      self.bonus = bonus
      if let kind {
        self.kind = kind
      } else if isLiteral {
        self.kind = .literal
      } else if isContraction {
        self.kind = .contraction
      } else if isAmbiguousContraction {
        self.kind = .ambiguousContraction
      } else {
        self.kind = .substitution
      }
    }
  }

  private static let ambiguousContractionMap: [String: String] = [
    "were": "we're", "well": "we'll", "its": "it's", "ill": "I'll", "lets": "let's",
    "shed": "she'd", "shell": "she'll", "wed": "we'd", "id": "I'd", "hell": "he'll",
  ]

  let table: SwipeLexicon.Tables
  let context: EnglishContext
  let names: [String: String]
  let config: Config
  let deadline: TimeInterval

  @inline(__always)
  private var isExpired: Bool {
    deadline.isFinite && ProcessInfo.processInfo.systemUptime >= deadline
  }

  private enum LexiconTier {
    case unknown
    case rare
    case common
  }

  @inline(__always)
  private func frequency(_ word: String) -> Int {
    table.spellingFrequency(of: Array(word.utf8)) ?? 0
  }

  @inline(__always)
  private func frequencyBytes(_ bytes: [UInt8]) -> Int {
    table.spellingFrequency(of: bytes) ?? 0
  }

  // Classify lexicon entries into common words, rare words, and unknown/noise strings.
  // Entries with lexFreq < 55 and absent from the 107k LM (~36k typo/junk strings like
  // "wwll", "tuis", "soms", "ghat") are treated as unknown so they neither block
  // corrections nor receive the real-word prior.
  private func lexiconTier(_ lower: String, bytes: [UInt8]) -> (tier: LexiconTier, unigram: Double?) {
    let lexF = frequencyBytes(bytes)
    let uni = context.unigramLogCount(lower)
    guard lexF > 0 else { return (.unknown, uni) }
    if lexF < 55 && uni == nil { return (.unknown, nil) }
    // Do not promote low-lexFreq 2-letter abbreviations (e.g. kn, dk, od, yo) into .common
    // solely on unigram frequency; keep genuinely common 2-letter words (lexF >= 110) in .common.
    if bytes.count == 2 {
      return lexF >= 110 ? (.common, uni) : (.rare, uni)
    }
    if lexF >= 110 || (uni ?? 0) >= 4.0 { return (.common, uni) }
    return (.rare, uni)
  }

  // Physical spatial edit distance with duplicate, adjacent-brush, distant-stray,
  // transposition, and 2-length-edit support for long words.
  func editCost(
    _ src: [UInt8], _ dst: [UInt8], _ taps: [TapCosts], allowTransposition: Bool = true
  ) -> (cost: Double, maxTap: Double) {
    let n = src.count, m = dst.count
    if n == m {
      var cost = 0.0, mx = 0.0, diffs = 0
      var d0 = -1, d1 = -1
      for i in 0..<n where src[i] != dst[i] {
        if diffs == 0 { d0 = i } else if diffs == 1 { d1 = i }
        diffs += 1
        let c = taps[i][dst[i]]
        cost += c
        if c > mx { mx = c }
      }
      if allowTransposition && diffs == 2 && d0 + 1 == d1 && src[d0] == dst[d1] && src[d1] == dst[d0] {
        return (min(cost, 4.2), min(mx, 2.5))
      }
      // Allow an adjacent transposition combined with 1-2 neighbor substitutions
      // (e.g. "strucutee" -> "structure", "thga" -> "that").
      if allowTransposition && n >= 3 && diffs >= 2 {
        var bestCost = cost, bestMx = mx
        for i in 0..<(n - 1) where src[i] != dst[i] || src[i + 1] != dst[i + 1] {
          var swapCost = 4.2
          var swapMx = 2.5
          var extraSubs = 0
          var ok = true
          if src[i] != dst[i + 1] {
            let c = taps[i][dst[i + 1]]
            if c > 2.2 && !Words.neighbor(src[i], dst[i + 1]) { ok = false }
            swapCost += c
            if c > swapMx { swapMx = c }
            extraSubs += 1
          }
          if ok && src[i + 1] != dst[i] {
            let c = taps[i + 1][dst[i]]
            if c > 2.2 && !Words.neighbor(src[i + 1], dst[i]) { ok = false }
            swapCost += c
            if c > swapMx { swapMx = c }
            extraSubs += 1
          }
          if ok {
            for j in 0..<n where j != i && j != i + 1 && src[j] != dst[j] {
              extraSubs += 1
              if extraSubs > 2 { ok = false; break }
              let c = taps[j][dst[j]]
              if c > 2.2 && !Words.neighbor(src[j], dst[j]) { ok = false; break }
              swapCost += c
              if c > swapMx { swapMx = c }
            }
          }
          if ok && extraSubs <= 2 && swapCost < bestCost {
            bestCost = swapCost
            bestMx = swapMx
          }
        }
        return (bestCost, bestMx)
      }
      return (cost, mx)
    }
    if n == m + 1 {
      // 1-letter deletion (extra tap at index `gap` in src).
      var best = Double.infinity, bestMx = Double.infinity
      for gap in 0..<n {
        let g = src[gap]
        let dup = (gap > 0 && src[gap - 1] == g) || (gap + 1 < n && src[gap + 1] == g)
        let adjPrev = gap > 0 && Words.neighbor(src[gap - 1], g)
        let adjNext = gap + 1 < n && Words.neighbor(src[gap + 1], g)
        let gapCost: Double
        let gapMax: Double
        if dup {
          gapCost = 3.2; gapMax = 2.0
        } else if adjPrev || adjNext {
          let p1 = adjPrev ? taps[gap][src[gap - 1]] : 12.0
          let p2 = adjNext ? taps[gap][src[gap + 1]] : 12.0
          let prox = min(p1, p2)
          gapCost = min(5.5, 2.5 + prox * 0.5)
          gapMax = gapCost
        } else {
          gapCost = 6.5; gapMax = 6.5
        }
        var cost = gapCost, mx = gapMax
        for i in 0..<m {
          let s = i >= gap ? i + 1 : i
          if src[s] != dst[i] {
            let c = taps[s][dst[i]]
            cost += c
            if c > mx { mx = c }
          }
        }
        if cost < best { best = cost; bestMx = mx }
      }
      return (best, bestMx)
    }
    if n + 1 == m {
      // 1-letter insertion (omitted tap at index `gap` in dst).
      var best = Double.infinity, bestMx = Double.infinity
      for gap in 0..<m {
        let repeated = gap > 0 && dst[gap] == dst[gap - 1]
        let internalGap = gap > 0 && gap + 1 < m
        let gapCost: Double = repeated ? 4.5 : (internalGap ? 5.5 : 6.5)
        let gapMax: Double = repeated ? 2.5 : (internalGap ? 3.5 : 4.5)
        var cost = gapCost, mx = gapMax
        for i in 0..<n {
          let d = i >= gap ? i + 1 : i
          if src[i] != dst[d] {
            let c = taps[i][dst[d]]
            cost += c
            if c > mx { mx = c }
          }
        }
        if cost < best { best = cost; bestMx = mx }
      }
      return (best, bestMx)
    }
    // Allow 2-letter length edits on longer words (e.g. intermittenrtx -> intermittent).
    guard abs(n - m) == 2 && n >= 7 else { return (.infinity, .infinity) }
    var dp = [[Double]](repeating: [Double](repeating: 1e9, count: m + 1), count: n + 1)
    dp[0][0] = 0
    for i in 0...n {
      let jLo = max(0, i - 3), jHi = min(m, i + 3)
      for j in jLo...jHi {
        let cur = dp[i][j]
        if cur >= 1e8 { continue }
        if i < n && j < m {
          let sub = src[i] == dst[j] ? 0.0 : taps[i][dst[j]]
          if cur + sub < dp[i + 1][j + 1] { dp[i + 1][j + 1] = cur + sub }
        }
        if i < n {
          let g = src[i]
          let dup = (i > 0 && src[i - 1] == g) || (i + 1 < n && src[i + 1] == g)
          let delCost = dup ? 3.2 : 4.8
          if cur + delCost < dp[i + 1][j] { dp[i + 1][j] = cur + delCost }
        }
        if j < m {
          let rep = j > 0 && dst[j] == dst[j - 1]
          let insCost = rep ? 4.2 : 5.2
          if cur + insCost < dp[i][j + 1] { dp[i][j + 1] = cur + insCost }
        }
      }
    }
    let finalCost = dp[n][m]
    return finalCost < 1e8 ? (finalCost, 6.0) : (.infinity, .infinity)
  }

  private struct BeamState: Hashable {
    let head: String
    let tail: [UInt8]
    let node: Int
  }

  @inline(__always)
  private static func isValidSingleLetterWord(_ b: UInt8) -> Bool {
    b == 97 || b == 105 // 'a' or 'i'
  }

  private static func isSpaceRow(_ b: UInt8) -> Bool {
    b == 99 || b == 118 || b == 98 || b == 110 || b == 109 // c, v, b, n, m
  }

  private func extend(_ src: [UInt8], _ taps: [TapCosts], pool: inout [String: (Double, Double)]) {
    var beam: [(BeamState, Double, Double)] = [(BeamState(head: "", tail: [], node: 0), 0.0, 0.0)]
    var options = [(UInt8, Double)]()
    options.reserveCapacity(12)
    for (idx, tap) in taps.enumerated() {
      if isExpired { return }
      var next = [BeamState: (Double, Double)]()
      options.removeAll(keepingCapacity: true)
      for i in 0..<26 {
        let v = tap.values[i]
        if v < 6.0 { options.append((UInt8(97 + i), v)) }
      }
      let spCost = tap.space
      let grazeSpace = Self.isSpaceRow(src[idx]) && spCost < 9.0
      for (state, cost, mx) in beam {
        let validHead = state.tail.count == 1
          ? Self.isValidSingleLetterWord(state.tail[0])
          : frequencyBytes(state.tail) >= 75
        let boundary = state.head.isEmpty && !state.tail.isEmpty && validHead
        if boundary && (spCost < 6.0 || grazeSpace) {
          let baseSp = grazeSpace ? min(spCost, 5.2) : spCost
          let effSp = spCost > 1.0 ? min(5.2, baseSp + 2.5) : baseSp
          let headStr = String(decoding: state.tail, as: UTF8.self)
          let k = BeamState(head: headStr, tail: [], node: 0)
          let nc = cost + effSp
          if nc < (next[k]?.0 ?? .infinity) { next[k] = (nc, max(mx, effSp)) }
        }
        for (letter, loss) in options {
          let child = state.tail.last == letter ? state.node : table.child(for: letter, from: state.node)
          if let child {
            var nt = state.tail
            nt.append(letter)
            let k = BeamState(head: state.head, tail: nt, node: child)
            let nc = cost + loss
            if nc < (next[k]?.0 ?? .infinity) { next[k] = (nc, max(mx, loss)) }
          }
          if boundary, let first = table.child(for: letter, from: 0) {
            let headStr = String(decoding: state.tail, as: UTF8.self)
            let k = BeamState(head: headStr, tail: [letter], node: first)
            let splitPen = headStr == "i" ? 4.2 : 5.0
            let nc = cost + splitPen + loss
            if nc < (next[k]?.0 ?? .infinity) { next[k] = (nc, max(mx, max(splitPen, loss))) }
          }
        }
      }
      guard !next.isEmpty else { return }
      // Preserve both unsplit and split hypotheses so split paths are not starved by lower-cost single-word prefixes.
      var unsplit = [(BeamState, Double, Double)]()
      var split = [(BeamState, Double, Double)]()
      for (k, v) in next {
        if k.head.isEmpty { unsplit.append((k, v.0, v.1)) } else { split.append((k, v.0, v.1)) }
      }
      unsplit.sort {
        $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.tail.lexicographicallyPrecedes($1.0.tail)
      }
      split.sort {
        if $0.1 != $1.1 { return $0.1 < $1.1 }
        if $0.0.head != $1.0.head { return $0.0.head < $1.0.head }
        return $0.0.tail.lexicographicallyPrecedes($1.0.tail)
      }
      beam = Array(unsplit.prefix(24)) + Array(split.prefix(16))
    }
    for (state, cost, mx) in beam where !state.tail.isEmpty
      && (state.tail.count == 1
        ? Self.isValidSingleLetterWord(state.tail[0])
        : frequencyBytes(state.tail) >= 60)
    {
      let tailStr = String(decoding: state.tail, as: UTF8.self)
      let cand = state.head.isEmpty ? tailStr : state.head + " " + tailStr
      // Penalize space-graze splits that delete a bottom-row letter to leave a <=2-letter tail
      // (e.g. truenas -> "true as"), without affecting longer real splits or missed-space splits.
      var finalCost = cost
      if !state.head.isEmpty && state.head.utf8.count + state.tail.count < src.count
        && state.tail.count <= 2 && mx > 1.0
      {
        finalCost += 1.5
      }
      if finalCost < (pool[cand]?.0 ?? .infinity) { pool[cand] = (finalCost, mx) }
    }
  }

  private func lmScore(_ opt: Option, after history: [String]) -> (value: Double, maxOrder: Int, nextHistory: [String]) {
    var value = opt.bonus - opt.cost
    var maxOrder = 1
    var h = history
    for part in opt.parts {
      var (lp, ord) = context.logProbabilityAndOrder(part, after: h)
      // Real dictionary words missing from the 107k LM unigram table shouldn't drop to the OOV cliff,
      // but exclude bottom-bucket lexicon noise (< 55) so typo entries never receive an OOV boost.
      if ord == 1 && context.unigramLogCount(part) == nil && frequency(part) >= 55 {
        lp += 2.8
      }
      value += config.lmWeight * lp
      if ord > maxOrder { maxOrder = ord }
      h = Array(h.suffix(1)) + [part]
    }
    return (value, maxOrder, h)
  }

  func shortlist(_ lower: String, taps: [TapCosts], left: [String]) -> [Option] {
    if isExpired {
      return [Option(
        text: lower, parts: [lower], cost: 0, maxTap: 0,
        isLiteral: true, isContraction: false, isAmbiguousContraction: false, bonus: 0,
        kind: .literal)]
    }
    // An exact missing apostrophe needs no key substitutions. Score the
    // expansion for neighboring words without competing against edge taps.
    if config.contractions, let fix = Words.exactContraction(lower) {
      return [Option(
        text: fix, parts: [fix.lowercased()], cost: 0, maxTap: 0,
        isLiteral: false, isContraction: true, isAmbiguousContraction: false, bonus: 0,
        kind: .contraction)]
    }
    let bytes = Array(lower.utf8)
    let (tier, uni) = lexiconTier(lower, bytes: bytes)
    let isKnown = tier != .unknown
    let inCorpus = uni != nil
    let hasTouch = taps.allSatisfy(\.hasPoint)

    var pool = [String: (cost: Double, maxTap: Double, kind: EditKind)]()
    pool[lower] = (0.0, 0.0, .literal)

    // Single-letter typos (e.g. "o" -> "i", "s" -> "a") only with genuine spatial touch evidence.
    // Keep "u" intact because people intentionally type it as shorthand.
    if bytes.count == 1 {
      if hasTouch && lower != "a" && lower != "i" && lower != "u" {
        for target in ["a", "i"] {
          let c = taps[0][target.utf8.first!]
          if c <= 2.8 {
            pool[target] = (c, c, .substitution)
          }
        }
      }
      let bonus = (lower == "a" || lower == "i") ? 6.0 : 3.5
      return pool.map { text, info in
        Option(
          text: text, parts: [text], cost: info.cost, maxTap: info.maxTap,
          isLiteral: text == lower, isContraction: false, isAmbiguousContraction: false,
          bonus: text == lower ? bonus : 0.0, kind: info.kind)
      }
    }

    // 1. Exact apostrophe contractions from bundled lexicon + usual map.
    if config.contractions {
      if let apos = table.apostropheSpelling(of: bytes) {
        if !isKnown && Words.isUnambiguousContraction(apos.word, probability: apos.probability) {
          pool[apos.word] = (0.0, 0.0, .contraction)
        } else if isKnown && config.ambiguousContractions && apos.probability >= 115
          && Self.ambiguousContractionMap[lower] != nil
        {
          pool[apos.word] = (0.0, 0.0, .ambiguousContraction)
        }
      }
      if isKnown && config.ambiguousContractions, let mapped = Self.ambiguousContractionMap[lower],
        pool[mapped] == nil
      {
        pool[mapped] = (0.0, 0.0, .ambiguousContraction)
      }
      if let usual = Words.usual[lower], usual != lower {
        pool[usual] = (0.0, 0.0, .contraction)
      }
      if !isKnown {
        if let forms = Words.contractions[bytes.count] {
          let maxDiffs = bytes.count >= 5 ? 2 : 1
          for (key, expansion) in forms {
            let keyBytes = Array(key.utf8)
            var diffs = 0
            var c = 0.0
            var mx = -Double.infinity
            var ok = true
            for idx in 0..<bytes.count where bytes[idx] != keyBytes[idx] {
              diffs += 1
              if diffs > maxDiffs { ok = false; break }
              let tc = taps[idx][keyBytes[idx]]
              if !Words.neighbor(bytes[idx], keyBytes[idx]) && !(hasTouch && tc <= 2.2) {
                ok = false; break
              }
              c += tc
              if tc > mx { mx = tc }
            }
            guard ok, diffs >= 1 else { continue }
            if hasTouch {
              let valid = diffs == 1 ? (mx <= 7.2) : (mx <= 1.2 && c <= 2.5)
              guard valid else { continue }
              if let existing = pool[expansion] {
                if c < existing.cost {
                  let keepKind: EditKind = existing.kind == .contraction ? .contraction : .unknownEdit
                  pool[expansion] = (c, mx, keepKind)
                }
              } else {
                pool[expansion] = (c, mx, .unknownEdit)
              }
            }
          }
        }
        if !hasTouch, let near = Words.nearbyContraction(bytes) {
          if pool[near] == nil { pool[near] = (2.5, 2.5, .contraction) }
        }
      }
    }

    // Without touch coordinates, don't rewrite short (2-3 letter) unknown tokens beyond exact contractions.
    if !hasTouch && !isKnown && bytes.count <= 3 {
      let bonus = config.unkBonus
      return pool.map { text, info in
        Option(
          text: text, parts: text.lowercased().split(separator: " ").map(String.init),
          cost: info.cost, maxTap: info.maxTap, isLiteral: text == lower,
          isContraction: info.kind == .contraction,
          isAmbiguousContraction: info.kind == .ambiguousContraction,
          bonus: text == lower ? bonus : 0.0, kind: info.kind)
      }
    }

    // 2. Spelling candidates.
    if isKnown {
      var mutated = bytes
      if hasTouch {
        let tapCap =
          tier == .common
          ? config.realWordMaxTap
          : max(config.realWordMaxTap, config.rareWordMaxTap)
        for i in 0..<bytes.count {
          let orig = bytes[i]
          let tap = taps[i]
          for j in 0..<26 {
            let alt = UInt8(97 + j)
            guard alt != orig else { continue }
            let c = tap.values[j]
            guard c <= tapCap else { continue }
            // Beyond classic boundary ambiguity (2.2), only permit physical keyboard neighbors.
            if c > 2.2 && !Words.neighbor(orig, alt) { continue }
            mutated[i] = alt
            let cf = frequencyBytes(mutated)
            guard cf > 0 else { continue }
            if c > config.realWordMaxTap && cf < 135 { continue }
            let cand = String(decoding: mutated, as: UTF8.self)
            guard cf >= 55 || context.unigramLogCount(cand) != nil else { continue }
            let effCost = tier == .common ? c * 0.30 : c
            if let existing = pool[cand] {
              if effCost < existing.cost {
                let keepKind: EditKind = existing.kind == .contraction ? .contraction : .substitution
                pool[cand] = (effCost, c, keepKind)
              }
            } else {
              pool[cand] = (effCost, c, .substitution)
            }
          }
          mutated[i] = orig
        }
      }
      // Edit-distance-1 structural edits on common English words: adjacent transpositions,
      // single-letter insertions (omitted taps), and single-letter deletions (extra taps).
      // Rare lexicon words (e.g. "ans", "ont", "si") keep their dedicated rare-word path so
      // short deletions or transpositions don't interfere with neighbor repairs or merges.
      let literalLexFreq = frequencyBytes(bytes)
      if !isExpired && tier == .rare && config.rareWordMaxTap > config.realWordMaxTap {
        if bytes.count >= 3 {
          // Rare-word adjacent transposition (e.g. ont -> not).
          for i in 0..<(bytes.count - 1) where bytes[i] != bytes[i + 1] {
            mutated.swapAt(i, i + 1)
            let cf = frequencyBytes(mutated)
            if cf >= 135 {
              let cand = String(decoding: mutated, as: UTF8.self)
              let c = 4.2
              if c < (pool[cand]?.cost ?? .infinity) {
                pool[cand] = (c, max(config.realWordMaxTap + 0.1, 2.5), .substitution)
              }
            }
            mutated.swapAt(i, i + 1)
          }
          // Rare-word 1-letter deletion (e.g. ont -> on). For 3-letter rare words, restrict
          // to trailing extra taps or consecutive duplicates so middle/leading slips like
          // tao->two or fon->don aren't shortened to 2-letter function words.
          var delBuf = [UInt8](repeating: 0, count: bytes.count - 1)
          for gap in 0..<bytes.count {
            let g = bytes[gap]
            let dup = (gap > 0 && bytes[gap - 1] == g) || (gap + 1 < bytes.count && bytes[gap + 1] == g)
            if bytes.count == 3 && gap != bytes.count - 1 && !dup { continue }
            for i in 0..<(bytes.count - 1) {
              delBuf[i] = bytes[i >= gap ? i + 1 : i]
            }
            let cf = frequencyBytes(delBuf)
            guard cf >= 135 else { continue }
            let adj = (gap > 0 && Words.neighbor(bytes[gap - 1], g))
              || (gap + 1 < bytes.count && Words.neighbor(bytes[gap + 1], g))
            let c: Double = dup ? 3.2 : (adj ? 4.2 : 5.0)
            let cand = String(decoding: delBuf, as: UTF8.self)
            if cand != lower, c < (pool[cand]?.cost ?? .infinity) {
              pool[cand] = (c, max(config.realWordMaxTap + 0.1, 2.5), .substitution)
            }
          }
          // Rare-word 1-letter insertion (e.g. craY -> crazy).
          let rn = bytes.count
          var insBuf = [UInt8](repeating: 0, count: rn + 1)
          for gap in 0...rn {
            if isExpired { break }
            for i in 0..<gap { insBuf[i] = bytes[i] }
            for i in gap..<rn { insBuf[i + 1] = bytes[i] }
            for letter: UInt8 in 97...122 {
              insBuf[gap] = letter
              let cf = frequencyBytes(insBuf)
              guard cf >= 130 else { continue }
              let doubled = (gap > 0 && bytes[gap - 1] == letter) || (gap < rn && bytes[gap] == letter)
              let c: Double = rn >= 4 ? (doubled ? 2.0 : 2.6) : (doubled ? 3.2 : 4.2)
              let cand = String(decoding: insBuf, as: UTF8.self)
              if cand != lower, c < (pool[cand]?.cost ?? .infinity) {
                pool[cand] = (c, 2.0, .structural)
              }
            }
          }
        } else if bytes.count == 2 && hasTouch {
          // 2-letter rare token with a shifted tap + omitted letter (e.g. rh -> the).
          var insBuf = [UInt8](repeating: 0, count: 3)
          for subIdx in 0..<2 {
            let orig = bytes[subIdx]
            let tap = taps[subIdx]
            for alt: UInt8 in 97...122 where alt != orig && Words.neighbor(orig, alt) {
              let subCost = tap[alt]
              guard subCost <= 2.5 else { continue }
              let b0 = subIdx == 0 ? alt : bytes[0]
              let b1 = subIdx == 1 ? alt : bytes[1]
              for gap in 0...2 {
                for letter: UInt8 in 97...122 {
                  switch gap {
                  case 0: insBuf[0] = letter; insBuf[1] = b0; insBuf[2] = b1
                  case 1: insBuf[0] = b0; insBuf[1] = letter; insBuf[2] = b1
                  default: insBuf[0] = b0; insBuf[1] = b1; insBuf[2] = letter
                  }
                  let cf = frequencyBytes(insBuf)
                  guard cf >= 180 else { continue }
                  let cand = String(decoding: insBuf, as: UTF8.self)
                  let totalCost = subCost + 3.5
                  let mx = max(config.realWordMaxTap + 0.1, totalCost)
                  if totalCost < (pool[cand]?.cost ?? .infinity) {
                    pool[cand] = (totalCost, mx, .substitution)
                  }
                }
              }
            }
          }
        }
      }
      if !isExpired && tier == .common && literalLexFreq >= 120
        && bytes.count >= 2 && bytes.count <= 14
      {
        let n = bytes.count
        // 2a. Adjacent transpositions (e.g. form/from, on/no).
        for i in 0..<(n - 1) where bytes[i] != bytes[i + 1] {
          mutated.swapAt(i, i + 1)
          let cf = frequencyBytes(mutated)
          if cf >= 130 {
            let cand = String(decoding: mutated, as: UTF8.self)
            let c = 1.4
            if c < (pool[cand]?.cost ?? .infinity) {
              pool[cand] = (c, 2.0, .structural)
            }
          }
          mutated.swapAt(i, i + 1)
        }
        // 2b. Single-letter insertions (omitted tap: he->the, you->your, to->too, of->off,
        // now->know, hat->that, god->good, thin->think).
        // Note: SwipeLexicon collapses consecutive duplicate letters in its trie, so
        // inserting a doubled letter stays on the same trie node instead of calling child().
        var prefixNodes = [Int](repeating: -1, count: n + 1)
        prefixNodes[0] = 0
        for i in 0..<n {
          let prev = prefixNodes[i]
          guard prev >= 0 else { break }
          if i > 0 && bytes[i] == bytes[i - 1] {
            prefixNodes[i + 1] = prev
          } else if let next = table.child(for: bytes[i], from: prev) {
            prefixNodes[i + 1] = next
          } else {
            break
          }
        }
        var insBuf = [UInt8](repeating: 0, count: n + 1)
        for gap in 0...n {
          if isExpired { break }
          let baseNode = prefixNodes[gap]
          guard baseNode >= 0 else { break }
          for i in 0..<gap { insBuf[i] = bytes[i] }
          for i in gap..<n { insBuf[i + 1] = bytes[i] }
          let prevByte: UInt8 = gap > 0 ? bytes[gap - 1] : 0
          for letter: UInt8 in 97...122 {
            let startNode: Int
            if letter == prevByte {
              startNode = baseNode
            } else if let next = table.child(for: letter, from: baseNode) {
              startNode = next
            } else {
              continue
            }
            var node = startNode
            var lastByte = letter
            var ok = true
            for i in gap..<n {
              let b = bytes[i]
              if b == lastByte { continue }
              if let next = table.child(for: b, from: node) {
                node = next
                lastByte = b
              } else {
                ok = false
                break
              }
            }
            guard ok else { continue }
            insBuf[gap] = letter
            let cf = frequencyBytes(insBuf)
            guard cf >= 130 else { continue }
            let doubled = (gap > 0 && bytes[gap - 1] == letter) || (gap < n && bytes[gap] == letter)
            let c = doubled ? 1.0 : 1.4
            let cand = String(decoding: insBuf, as: UTF8.self)
            if cand != lower, c < (pool[cand]?.cost ?? .infinity) {
              pool[cand] = (c, 2.0, .structural)
            }
          }
        }
        // 2c. Single-letter deletions (extra tap: your->you, that->hat, off->of, too->to).
        // Higher cost and strict bidirectional gate prevent deleting letters from intentional
        // words like "two"->"to", "off"->"of", "them"->"the", "shelf"->"self".
        if !isExpired && n >= 3 {
          var delBuf = [UInt8](repeating: 0, count: n - 1)
          for gap in 0..<n {
            for i in 0..<(n - 1) {
              delBuf[i] = bytes[i >= gap ? i + 1 : i]
            }
            let cf = frequencyBytes(delBuf)
            guard cf >= 130 else { continue }
            let g = bytes[gap]
            let dup = (gap > 0 && bytes[gap - 1] == g) || (gap + 1 < n && bytes[gap + 1] == g)
            let adj = (gap > 0 && Words.neighbor(bytes[gap - 1], g))
              || (gap + 1 < n && Words.neighbor(bytes[gap + 1], g))
            let c: Double = dup ? 2.4 : (adj ? 2.8 : 3.4)
            let cand = String(decoding: delBuf, as: UTF8.self)
            if cand != lower, c < (pool[cand]?.cost ?? .infinity) {
              pool[cand] = (c, 2.0, .structuralDeletion)
            }
          }
        }
      }
    } else {
      let single = SpellingSearch.singleEdit(bytes, in: table, keyBias: [])
      var candidates = Set(single.scores.keys)
      if !isExpired {
        let two = SpellingSearch.find(bytes, in: table, distance: .two)
        candidates.formUnion(two.edits.scores.keys)
        candidates.formUnion(two.swaps.scores.keys)
        candidates.formUnion(two.firstKeyDeletes.scores.keys)
      }
      if !isExpired {
        let three = SpellingSearch.find(bytes, in: table, distance: .three)
        candidates.formUnion(three.edits.scores.keys)
        candidates.formUnion(three.spatial.scores.keys)
      }
      // 4-letter OOV: adjacent transposition + 1 neighbor substitution (e.g. thga -> that).
      if !isExpired && bytes.count == 4 {
        var swapped = bytes
        for i in 0..<3 where swapped[i] != swapped[i + 1] {
          swapped.swapAt(i, i + 1)
          for j in 0..<4 {
            let orig = swapped[j]
            for alt: UInt8 in 97...122 where alt != orig && Words.neighbor(orig, alt) {
              swapped[j] = alt
              if frequencyBytes(swapped) >= 120 {
                candidates.insert(String(decoding: swapped, as: UTF8.self))
              }
            }
            swapped[j] = orig
          }
          swapped.swapAt(i, i + 1)
        }
      }

      var checked = 0
      for cand in candidates where cand != lower {
        checked &+= 1
        if (checked & 15) == 0 && isExpired { break }
        let cf = frequency(cand)
        guard cf >= 55 || (cf > 0 && context.unigramLogCount(cand) != nil) else { continue }
        let candBytes = Array(cand.utf8)
        // Don't delete a letter from a 2-letter token (e.g. ij -> i) or turn a 3-letter unknown into an obscure 2-letter abbr (gtg -> gt).
        if bytes.count == 2 && candBytes.count == 1 { continue }
        if bytes.count == 3 && candBytes.count == 2 && cf < 120 { continue }
        let (cost, maxTap) = editCost(bytes, candBytes, taps, allowTransposition: true)
        guard cost <= 16.0 else { continue }
        if hasTouch && bytes.count <= 3 {
          let isSingleNeighborSub =
            candBytes.count == bytes.count && {
              var diff = 0
              for idx in 0..<bytes.count where bytes[idx] != candBytes[idx] {
                if !Words.neighbor(bytes[idx], candBytes[idx]) { return false }
                diff += 1
              }
              return diff == 1
            }()
          let isNonAdjacentTrailingDel =
            bytes.count == 3 && candBytes.count == 2 && cf >= 160
            && (uni == nil || uni! < 2.5)
            && bytes[0] == candBytes[0] && bytes[1] == candBytes[1]
            && bytes[1] != bytes[2] && !Words.neighbor(bytes[1], bytes[2])
          let cap: Double
          if isSingleNeighborSub && cf >= 160 {
            cap = inCorpus ? 5.5 : 7.8
          } else if isNonAdjacentTrailingDel {
            cap = 6.6
          } else {
            cap = inCorpus ? config.shortUnkMaxTap : 5.5
          }
          guard maxTap <= cap else { continue }
        }
        if let existing = pool[cand] {
          if cost < existing.cost {
            let keepKind: EditKind = existing.kind == .contraction ? .contraction : .unknownEdit
            pool[cand] = (cost, maxTap, keepKind)
          }
        } else {
          pool[cand] = (cost, maxTap, .unknownEdit)
        }
      }
    }

    // 3. Direct exact missing-space and space-graze splits for unknown tokens.
    if !isExpired && !isKnown && bytes.count >= 4 {
      let n = bytes.count
      for k in 1..<n {
        let leftB = Array(bytes[0..<k])
        let rightB = Array(bytes[k..<n])
        let leftOk = leftB.count == 1 ? Self.isValidSingleLetterWord(leftB[0]) : frequencyBytes(leftB) >= 75
        let rightOk = rightB.count == 1 ? Self.isValidSingleLetterWord(rightB[0]) : frequencyBytes(rightB) >= 60
        if leftOk && rightOk {
          let cand = String(decoding: leftB, as: UTF8.self) + " " + String(decoding: rightB, as: UTF8.self)
          let c = leftB == [105] ? 4.2 : 5.0
          if c < (pool[cand]?.cost ?? .infinity) { pool[cand] = (c, c, .unknownEdit) }
        }
        if k + 1 < n && Self.isSpaceRow(bytes[k]) {
          let rightAfter = Array(bytes[(k + 1)..<n])
          let leftOkG = leftB.count == 1 ? Self.isValidSingleLetterWord(leftB[0]) : frequencyBytes(leftB) >= 60
          let rightOkG = rightAfter.count == 1 ? Self.isValidSingleLetterWord(rightAfter[0]) : frequencyBytes(rightAfter) >= 60
          if leftOkG && rightOkG {
            let cand = String(decoding: leftB, as: UTF8.self) + " " + String(decoding: rightAfter, as: UTF8.self)
            let baseSp = hasTouch ? min(taps[k].space, 5.2) : 5.0
            let grazed = hasTouch && taps[k].space > 1.0
            var c = grazed ? min(5.2, baseSp + 2.5) : baseSp
            if rightAfter.count <= 2 && (!hasTouch || taps[k].space > 1.0) {
              c += 1.5
            }
            if c < (pool[cand]?.cost ?? .infinity) { pool[cand] = (c, c, .unknownEdit) }
          }
        }
      }
    }

    // 4. Spatial trie beam (multi-slip + missed space / space-graze splits).
    let nearSplit = hasTouch && taps.contains(where: { $0.space < 5.0 })
    let nearBoundary = hasTouch && taps.contains(where: { t in
      var second = 16.0
      for i in 0..<26 {
        let v = t.values[i]
        if v > 0 && v < second { second = v }
      }
      return second <= config.realWordMaxTap
    })
    if !isExpired && ((bytes.count >= 3 && (!isKnown || nearSplit || nearBoundary))
      || (bytes.count == 2 && !isKnown))
    {
      var beamPool = [String: (Double, Double)]()
      extend(bytes, taps, pool: &beamPool)
      for (cand, val) in beamPool where cand != lower {
        if isKnown {
          guard hasTouch, val.1 <= config.realWordMaxTap, val.0 <= config.realWordMaxTotal else {
            continue
          }
        } else if hasTouch && bytes.count <= 3 {
          let cf = cand.contains(" ") ? 0 : frequency(cand)
          if bytes.count == 2 && (cand.utf8.count != 2 || cf < 175) { continue }
          let cap = inCorpus ? (bytes.count == 2 ? max(config.shortUnkMaxTap, 3.8) : config.shortUnkMaxTap) : 5.5
          guard val.1 <= cap else { continue }
        }
        if let existing = pool[cand] {
          if val.0 < existing.cost {
            let keepKind: EditKind = existing.kind == .contraction ? .contraction : (isKnown ? .substitution : .unknownEdit)
            pool[cand] = (val.0, val.1, keepKind)
          }
        } else {
          pool[cand] = (val.0, val.1, isKnown ? .substitution : .unknownEdit)
        }
      }
    }

    // Length-aware prior bonus: common dictionary words get realWordBonus; rare lexicon words
    // get a tapered prior; corpus-seen OOV tokens keep unkBonus; genuinely unknown 5+ letter
    // non-words incur an OOV length prior penalty so mid-frequency real words defeat non-word typos.
    let bonus: Double
    if Words.usual[lower] != nil {
      bonus = 0.0
    } else if tier == .common {
      bonus = config.realWordBonus
    } else if tier == .rare {
      bonus = (uni ?? 0) < 2.0 ? 1.5 : 2.8
    } else if inCorpus {
      bonus = bytes.count <= 3 ? max(config.unkBonus, 2.2) : config.unkBonus
    } else if bytes.count >= 7 {
      // Longer unrecognized strings have exponentially lower prior probability of being a real OOV word;
      // scaling with excess length also puts 2-word splits (which pay two LM terms) on equal footing.
      bonus = -3.8 - 0.85 * Double(min(bytes.count - 7, 8))
    } else if bytes.count == 6 {
      bonus = -2.2
    } else if bytes.count == 5 {
      bonus = -0.8
    } else if bytes.count == 4 {
      bonus = -0.3
    } else {
      bonus = config.unkBonus
    }
    if pool.count == 1 || isExpired {
      return [
        Option(
          text: lower, parts: [lower], cost: 0.0, maxTap: 0.0,
          isLiteral: true, isContraction: false, isAmbiguousContraction: false, bonus: bonus,
          kind: .literal)
      ]
    }
    let ranked = pool.map { text, info -> (Option, Double) in
      let parts = text.lowercased().split(separator: " ").map(String.init)
      // Ambiguous contractions (ill/I'll, were/we're, well/we'll, its/it's, etc.) share the
      // same real-word prior as their bare spelling so contextual margin isn't double-penalized.
      // Common-word neighbor substitutions and structural edits receive a partial real-word
      // prior so strong contextual evidence (200:1+) isn't buried under both realWordBonus and cost.
      let optBonus: Double
      if text == lower || info.kind == .ambiguousContraction {
        optBonus = bonus
      } else if tier == .common && (info.kind == .substitution || info.kind == .structural) {
        optBonus = min(bonus, 1.7)
      } else {
        optBonus = 0.0
      }
      let opt = Option(
        text: text,
        parts: parts,
        cost: info.cost,
        maxTap: info.maxTap,
        isLiteral: text == lower,
        isContraction: info.kind == .contraction,
        isAmbiguousContraction: info.kind == .ambiguousContraction,
        bonus: optBonus,
        kind: info.kind
      )
      return (opt, lmScore(opt, after: left).value)
    }.sorted { (-$0.1, $0.0.text) < (-$1.1, $1.0.text) }

    return ranked.enumerated().compactMap { i, item in
      i < 8 || item.0.isLiteral ? item.0 : nil
    }
  }

  private static func isClearNonWordSlip(_ src: [UInt8], to dst: [UInt8]) -> Bool {
    let n = src.count, m = dst.count
    if n == m {
      var diffs = [Int]()
      for i in 0..<n where src[i] != dst[i] {
        diffs.append(i)
        if diffs.count > 2 { return false }
      }
      return diffs.count == 2 && diffs[0] + 1 == diffs[1]
        && src[diffs[0]] == dst[diffs[1]] && src[diffs[1]] == dst[diffs[0]]
    }
    if n == m + 1 {
      // Extra duplicate letter (e.g. Tommorow -> Tomorrow, Untill -> Until).
      for gap in 0..<n {
        let g = src[gap]
        let dup = (gap > 0 && src[gap - 1] == g) || (gap + 1 < n && src[gap + 1] == g)
        guard dup else { continue }
        var match = true
        for i in 0..<m where src[i >= gap ? i + 1 : i] != dst[i] {
          match = false
          break
        }
        if match { return true }
      }
      return false
    }
    if n + 1 == m {
      // Omitted duplicate letter (e.g. Autocorect -> Autocorrect, Tomorow -> Tomorrow).
      for gap in 0..<m {
        let dup = (gap > 0 && dst[gap - 1] == dst[gap]) || (gap + 1 < m && dst[gap + 1] == dst[gap])
        guard dup else { continue }
        var match = true
        for i in 0..<n where src[i] != dst[i >= gap ? i + 1 : i] {
          match = false
          break
        }
        if match { return true }
      }
      return false
    }
    return false
  }

  // Choose the winning option for position `i`, optionally factoring in 1-word lookahead.
  func choose(
    lower: String, options: [Option], after history: [String], next: [Option],
    manualCapital: Bool = false
  ) -> (chosen: Option, bestScore: Double) {
    let fallback = Option(
      text: lower, parts: [lower], cost: 0, maxTap: 0, isLiteral: true,
      isContraction: false, isAmbiguousContraction: false, bonus: 0, kind: .literal)
    guard !options.isEmpty else { return (fallback, 0) }
    if isExpired {
      let lit = options.first(where: \.isLiteral) ?? fallback
      return (lit, 0)
    }
    var scored = [(opt: Option, score: Double, hasContext: Bool, leftOrd: Int, rightOrd: Int)]()
    scored.reserveCapacity(options.count)
    for item in options {
      if isExpired {
        let lit = options.first(where: \.isLiteral) ?? fallback
        return (lit, 0)
      }
      let (v, leftOrd, h) = lmScore(item, after: history)
      var bestCont = 0.0
      var rightOrd = 1
      if config.lookahead && !next.isEmpty {
        bestCont = -.infinity
        for nxt in next {
          let (nv, nOrd, _) = lmScore(nxt, after: h)
          if nv > bestCont {
            bestCont = nv
            if nxt.parts.count == 1 {
              rightOrd = nOrd
            } else if let first = nxt.parts.first {
              rightOrd = context.logProbabilityAndOrder(first, after: h).order
            } else {
              rightOrd = 1
            }
          }
        }
      }
      scored.append((item, v + bestCont, leftOrd >= 2 || rightOrd >= 2, leftOrd, rightOrd))
    }
    scored.sort { (-$0.score, $0.opt.text) < (-$1.score, $1.opt.text) }

    let top = scored[0]
    guard !top.opt.isLiteral, let literalEntry = scored.first(where: { $0.opt.isLiteral })
    else { return (top.opt, top.score) }
    let literal = literalEntry.opt
    let lowerBytes = Array(lower.utf8)
    let (tier, _) = lexiconTier(lower, bytes: lowerBytes)
    let isKnown = tier != .unknown
    let runnerUpScore = scored.count > 1 ? scored[1].score : -.infinity
    let lead = top.score - runnerUpScore
    let gainOverLiteral = top.score - literalEntry.score

    // Unambiguous contraction or curated misspelling (e.g. hes -> he's, dont -> don't, definately -> definitely)
    if top.opt.isContraction {
      if lead >= 0.5 || !isKnown || Words.usual[lower] != nil { return (top.opt, top.score) }
      return (literal, literalEntry.score)
    }

    // Manual-Shift capital guard: protect intentional capitalized proper nouns while allowing
    // clear non-word typos (transpositions, omitted/extra double letters, or strong spatial slips)
    // and rare words whose calibrated touch literally landed closer to a common target key.
    if manualCapital {
      let targetFreq = top.opt.parts.count == 1 ? frequency(top.opt.text) : 0
      let minFreq = top.opt.text.utf8.count >= 8 ? 55 : 140
      let tapPrefersTarget = top.opt.maxTap <= 0.0 && top.opt.cost < 0.0
      let tierAllowed = !isKnown || (tier == .rare && tapPrefersTarget)
      guard tierAllowed, top.opt.parts.count == 1, targetFreq >= minFreq,
        gainOverLiteral >= 3.0, lead >= config.margin,
        Self.isClearNonWordSlip(lowerBytes, to: Array(top.opt.text.utf8)) || top.opt.maxTap <= 2.5
      else { return (literal, literalEntry.score) }
      return (top.opt, top.score)
    }

    // Ambiguous contraction (e.g. were -> we're, well -> we'll, its -> it's, ill -> I'll)
    // At sentence start (history empty), require following-word lookahead so "its own" / "well done"
    // aren't prematurely rewritten on <s> bigram frequency alone.
    if top.opt.isAmbiguousContraction {
      let hasWordContext = history.isEmpty
        ? (!next.isEmpty && top.rightOrd >= 2)
        : (top.leftOrd >= 2 || (!next.isEmpty && top.rightOrd >= 2))
      if hasWordContext && lead >= config.margin && gainOverLiteral >= config.ambiguousContractionMargin {
        return (top.opt, top.score)
      }
      return (literal, literalEntry.score)
    }

    // Single-letter gate ("o" -> "i", "s" -> "a"): strict context + strong margin.
    if lowerBytes.count == 1 {
      guard top.hasContext, lead >= max(config.margin, 2.0) else {
        return (literal, literalEntry.score)
      }
      return (top.opt, top.score)
    }

    // Real-word safety gate:
    // - Known-word structural edits (transpositions, 1-letter insertions/deletions) require
    //   real neighboring-word context and decisive LM superiority while protecting literals
    //   that already fit bidirectional context.
    // - Common-word same-length substitutions allow boundary touches (<= 2.2) and near-center
    //   neighboring-key thumb slips (<= realWordMaxTap) with strong contextual support.
    // - Rare lexicon words (e.g. "ans", "ont", "wad", "tye") can also correct a 1-neighbor-key
    //   slip to a genuinely common word when the literal has zero contextual support.
    if tier == .common {
      if top.opt.kind == .structuralDeletion {
        // Known-word 1-letter deletion: never shorten a valid common word on left-context
        // alone (e.g. "need two" -> "to", "cup off" -> "of", "sort them" -> "the"). Require
        // confirming right-word lookahead AND zero literal bigram fit on at least one side.
        let hasRightConfirm = !next.isEmpty && top.rightOrd >= 2
        let hasLeftConfirm = !history.isEmpty && top.leftOrd >= 2
        let literalBiContext =
          (!history.isEmpty && literalEntry.leftOrd >= 2)
          && (!next.isEmpty && literalEntry.rightOrd >= 2)
        guard hasRightConfirm && (history.isEmpty || hasLeftConfirm),
          !literalBiContext, gainOverLiteral >= 2.0, lead >= config.margin
        else { return (literal, literalEntry.score) }
        return (top.opt, top.score)
      }
      if top.opt.kind == .structural {
        let hasWordContext = history.isEmpty
          ? (!next.isEmpty && top.rightOrd >= 2)
          : (top.leftOrd >= 2 || (!next.isEmpty && top.rightOrd >= 2))
        let topBothTrigram = !history.isEmpty && !next.isEmpty && top.leftOrd == 3 && top.rightOrd == 3
        let literalBiContext =
          (!history.isEmpty && literalEntry.leftOrd >= 2)
          && (!next.isEmpty && literalEntry.rightOrd >= 2)
        let literalTrigram =
          (!history.isEmpty && literalEntry.leftOrd == 3)
          || (!next.isEmpty && literalEntry.rightOrd == 3)
        guard hasWordContext,
          (!literalBiContext || (topBothTrigram && !literalTrigram && gainOverLiteral >= 1.5)),
          (!literalTrigram || (topBothTrigram && gainOverLiteral >= 1.5) || gainOverLiteral >= 3.0),
          gainOverLiteral >= 1.5, lead >= config.margin
        else { return (literal, literalEntry.score) }
        return (top.opt, top.score)
      }
      let runnerUpIsLiteral = scored.count > 1 && scored[1].opt.isLiteral
      let nearBoundaryTie = top.opt.maxTap <= 0.35
      let targetFreq = top.opt.parts.count == 1 ? frequency(top.opt.text) : 0
      let hasSufficientContext = top.opt.maxTap > 2.2
        ? (history.isEmpty
          ? (!next.isEmpty && top.rightOrd >= 2)
          : (top.leftOrd >= 2 || (!next.isEmpty && top.rightOrd >= 2)))
        : (top.hasContext || (nearBoundaryTie && gainOverLiteral >= 2.0 && targetFreq >= 150))
      let requiredLead = (!runnerUpIsLiteral && nearBoundaryTie && gainOverLiteral >= 2.0)
        ? min(config.margin, 0.5)
        : config.margin
      guard hasSufficientContext, top.opt.maxTap <= config.realWordMaxTap,
        top.opt.cost <= config.realWordMaxTotal, gainOverLiteral >= config.margin,
        lead >= requiredLead
      else { return (literal, literalEntry.score) }
      return (top.opt, top.score)
    }
    if tier == .rare {
      if top.opt.kind == .structural {
        let hasWordContext = history.isEmpty
          ? (!next.isEmpty && top.rightOrd >= 2)
          : (top.leftOrd >= 2 || (!next.isEmpty && top.rightOrd >= 2))
        let literalHasWordContext =
          (!history.isEmpty && literalEntry.leftOrd >= 2)
          || (!next.isEmpty && literalEntry.rightOrd >= 2)
        guard hasWordContext, !literalHasWordContext,
          gainOverLiteral >= 2.0, lead >= config.margin
        else { return (literal, literalEntry.score) }
        return (top.opt, top.score)
      }
      if top.opt.maxTap <= config.realWordMaxTap && top.opt.cost <= config.realWordMaxTotal {
        let runnerUpIsLiteral = scored.count > 1 && scored[1].opt.isLiteral
        let tapPrefersTarget = top.opt.maxTap <= 0.0 && top.opt.cost < 0.0
        let targetFreq = top.opt.parts.count == 1 ? frequency(top.opt.text) : 0
        let ctxOk = top.hasContext || (tapPrefersTarget && gainOverLiteral >= 2.5 && targetFreq >= 135)
        let requiredLead = (!runnerUpIsLiteral && tapPrefersTarget && gainOverLiteral >= 3.5)
          ? min(config.margin, 0.2)
          : config.margin
        guard ctxOk, lead >= requiredLead else {
          return (literal, literalEntry.score)
        }
        return (top.opt, top.score)
      }
      // Require actual neighboring-word context (never <s> alone): when a preceding word
      // exists, the replacement must fit it (leftOrd >= 2); at a clause/sentence start,
      // require following-word lookahead (rightOrd >= 2).
      let hasWordContext = history.isEmpty
        ? (!next.isEmpty && top.rightOrd >= 2)
        : (top.leftOrd >= 2)
      let literalHasWordContext =
        (!history.isEmpty && literalEntry.leftOrd >= 2)
        || (!next.isEmpty && literalEntry.rightOrd >= 2)
      let targetFreq = top.opt.parts.count == 1 ? frequency(top.opt.text) : 0
      guard hasWordContext, !literalHasWordContext,
        targetFreq >= 135,
        top.opt.maxTap <= config.rareWordMaxTap, top.opt.cost <= config.rareWordMaxTotal,
        gainOverLiteral >= 3.5, lead >= config.margin
      else { return (literal, literalEntry.score) }
      return (top.opt, top.score)
    }

    // Short (2-3 letter) unknown token gate: require multi-word context so centered/isolated
    // abbreviations (brb, tbd, api, lmk, sql, vpn) are never rewritten on unigram backoff.
    if lowerBytes.count <= 3 {
      guard top.hasContext, lead >= config.margin else {
        return (literal, literalEntry.score)
      }
      return (top.opt, top.score)
    }

    // 4-letter unknown token gate: protect centered 4-letter abbreviations (tldr, repo, etc.)
    // when there is no contextual support and the edit cost is high.
    if lowerBytes.count == 4 && !top.hasContext && top.opt.maxTap > 3.5 {
      return (literal, literalEntry.score)
    }

    // Standard 4+ letter unknown typo gate.
    // When both #1 and #2 are real candidates that decisively beat an OOV non-word literal,
    // require a smaller inter-candidate lead rather than leaving an obvious non-word untouched.
    let runnerUpIsLiteral = scored.count > 1 && scored[1].opt.isLiteral
    let isExactZeroSlipSplit = top.opt.parts.count == 2 && top.opt.parts.joined() == lower
    let runnerUpNoisy = scored.count > 1 && !runnerUpIsLiteral && scored[1].opt.cost > top.opt.cost + 1.5
    let requiredLead: Double
    if isExactZeroSlipSplit && runnerUpNoisy && gainOverLiteral >= 1.5
      && context.unigramLogCount(lower) == nil
    {
      requiredLead = 0.0
    } else if !runnerUpIsLiteral && gainOverLiteral >= 2.5 && context.unigramLogCount(lower) == nil {
      requiredLead = min(config.margin, 0.5)
    } else {
      requiredLead = config.margin
    }
    guard gainOverLiteral >= config.margin, lead >= requiredLead else {
      return (literal, literalEntry.score)
    }
    return (top.opt, top.score)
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
  }

  // Decode a full phrase with optional per-character touch points and grid.
  func decodePhrase(
    _ raw: String, points: [CGPoint?]?, grid: Grid?,
    fallbackWords: Words? = nil, autoCap: Bool = true
  ) -> String {
    let phrase = Phrase(raw)
    guard !phrase.words.isEmpty else { return raw }

    var choices = [[Option]]()
    var eligible = [Bool]()
    var isAutoCapFlags = [Bool]()
    var left = [String]()

    for (i, word) in phrase.words.enumerated() {
      if ProcessInfo.processInfo.systemUptime >= deadline { return raw }
      if phrase.gaps[i].contains(where: { $0 != " " }) { left = [] }
      let lower = word.lowercased()
      let isSentenceStart = i == 0 || phrase.gaps[i].contains(where: { ".!?\n".contains($0) })
      let isAuto = autoCap && isSentenceStart && word.first?.isUppercase == true
        && word.dropFirst() == word.dropFirst().lowercased()
      let prevGap = phrase.gaps[i]
      let nextGap = phrase.gaps[i + 1]
      let attachedToSymbol: Bool = {
        if let last = prevGap.last, last.isNumber || "@/\\_.:".contains(last) { return true }
        if let first = nextGap.first, first.isNumber || "@/\\_".contains(first) { return true }
        // Domain segment like erac.com (dot followed immediately by another word)
        if nextGap == "." && i + 1 < phrase.words.count { return true }
        return false
      }()
      let okWord = !attachedToSymbol && isEligible(word, automaticInitial: isAuto)

      isAutoCapFlags.append(isAuto)
      if okWord {
        var taps = [TapCosts]()
        taps.reserveCapacity(lower.utf8.count)
        for (j, hit) in lower.utf8.enumerated() {
          if let points, let grid, phrase.offsets[i] + j < points.count,
            let pt = points[phrase.offsets[i] + j],
            let c = grid.costs(hit, at: pt, sigmaX: config.sigmaX, sigmaY: config.sigmaY)
          {
            taps.append(c)
          } else {
            taps.append(TapCosts.hard(for: hit))
          }
        }
        eligible.append(true)
        choices.append(shortlist(lower, taps: taps, left: left))
      } else {
        eligible.append(false)
        choices.append([])
      }
      left = Array(left.suffix(1)) + [lower]
    }

    var out = ""
    var history = [String]()
    var skipNext = false

    for i in phrase.words.indices {
      if skipNext {
        skipNext = false
        continue
      }
      let gap = phrase.gaps[i]
      if gap.contains(where: { $0 != " " }) { history = [] }
      out += gap
      let word = phrase.words[i]
      let lower = word.lowercased()

      if !eligible[i] {
        // Handle single-letter "i" -> "I" and apostrophe contractions "i'm"/"i'll" -> "I'm"/"I'll".
        let normLower = lower.replacingOccurrences(of: "’", with: "'")
        if word == "i" && config.contractions {
          out += "I"
          history = Array((history + ["i"]).suffix(2))
        } else if config.contractions, let fixed = Self.capitalizeApostrophePronoun(word) {
          out += fixed
          history = Array((history + [normLower]).suffix(2))
        } else {
          out += word
          history = Array((history + [normLower]).suffix(2))
        }
        continue
      }

      let hasNext = i + 1 < phrase.words.count && phrase.gaps[i + 1] == " "
      let nextOpts = (hasNext && eligible[i + 1]) ? choices[i + 1] : []
      let isManualCap = Self.isManualCapital(word, automaticInitial: isAutoCapFlags[i])
      var (chosen, pairScore) = choose(
        lower: lower, options: choices[i], after: history, next: nextOpts,
        manualCapital: isManualCap)

      // Extra-space merge: compete `word_i + word_{i+1}` against the best two-token reading.
      if config.merge && hasNext && phrase.words[i + 1] == phrase.words[i + 1].lowercased() {
        let nextWord = phrase.words[i + 1]
        let nextLower = nextWord.lowercased()
        let nextAlpha = nextLower.utf8.allSatisfy { $0 >= 97 && $0 <= 122 }
        if nextAlpha && names[lower] == nil && names[nextLower] == nil {
          let joined = lower + nextLower
          let f1 = frequency(lower)
          let f2 = frequency(nextLower)
          let bothKnown = f1 > 0 && f2 > 0
          let joinedFreq = joined.utf8.count <= 18 ? frequency(joined) : 0
          if joinedFreq >= (bothKnown ? 120 : 60) {
            var mergeCost = bothKnown ? 3.2 : 6.0
            let spaceOffset = phrase.offsets[i] + word.count
            if let points, let grid, spaceOffset < points.count, let spPt = points[spaceOffset] {
              let distFromTop = (Double(spPt.y) - grid.spaceTopY) / grid.dy
              if distFromTop < 0.25 { mergeCost -= 1.2 }
            }
            let (jLP, jOrd) = context.logProbabilityAndOrder(joined, after: history)
            let (_, _, h1) = lmScore(chosen, after: history)
            let (nLP, pairOrd) = context.logProbabilityAndOrder(nextLower, after: h1)
            let bestTwoScore = !nextOpts.isEmpty ? pairScore : (pairScore + config.lmWeight * nLP)
            // When comparing 1 common word against 2 common words, bestTwoScore carries
            // 2x realWordBonus (one per word); neutralize both so LM + spatial cost decide.
            let mergeBonus = bothKnown ? 2.0 * config.realWordBonus : 0.0
            var allowMerge = true
            if bothKnown {
              if jOrd < 2 || pairOrd == 3 { allowMerge = false }
            }
            if allowMerge {
              let gain = config.lmWeight * jLP + mergeBonus - mergeCost - bestTwoScore
              if gain >= config.margin {
                let rendered = word.first?.isUppercase == true
                  ? joined.prefix(1).uppercased() + joined.dropFirst() : joined
                out += rendered
                history = Array((history + [joined]).suffix(2))
                skipNext = true
                continue
              }
              if gain > -config.margin {
                chosen = choices[i].first(where: \.isLiteral) ?? chosen
              }
            }
          }
        }
      }

      var finalText = chosen.text
      if chosen.isLiteral, config.hybridFallback, let fallbackWords {
        // Hybrid fallback: only rescue unrecognized 4+ letter typos when SpatialDecoder abstained;
        // never override known words, corpus tokens, or short abbreviations.
        let isUnk4Plus = lower.utf8.count >= 4 && frequency(lower) == 0 && context.unigramLogCount(lower) == nil
        if isUnk4Plus,
          let fix = fallbackWords.correction(word, before: out[...], automaticInitial: isAutoCapFlags[i])
        {
          finalText = fix
        }
      }
      if config.contractions {
        if finalText == "i" {
          finalText = "I"
        } else if finalText.hasPrefix("i ") {
          finalText = "I" + finalText.dropFirst()
        }
      }
      let rendered: String
      if finalText.hasPrefix("I'") || finalText == "I" || finalText.hasPrefix("I ") {
        rendered = finalText
      } else if chosen.isLiteral && finalText == lower && word != "i" {
        rendered = word
      } else if word.first?.isUppercase == true && !finalText.isEmpty {
        rendered = finalText.prefix(1).uppercased() + finalText.dropFirst()
      } else {
        rendered = finalText
      }
      out += rendered
      let parts = finalText.lowercased().split(separator: " ").map(String.init)
      history = Array((history + parts).suffix(2))
    }
    out += phrase.gaps.last ?? ""
    return out
  }

  // MARK: - Live Streaming & Practice Comparison API

  struct PendingWord: Sendable {
    let rawWord: String
    let emittedWord: String
    let lower: String
    let automaticInitial: Bool
    let rawPoints: [CGPoint?]
    let spacePoint: CGPoint?
    let historyBefore: [String]
    let options: [Option]
    let didAutoCorrect: Bool
  }

  static func capitalizeApostrophePronoun(_ word: String) -> String? {
    let normalized = word.replacingOccurrences(of: "’", with: "'")
    switch normalized {
    case "i'm", "i'll", "i've", "i'd":
      return "I" + word.dropFirst()
    default:
      return nil
    }
  }

  static func isManualCapital(_ word: String, automaticInitial: Bool) -> Bool {
    guard !automaticInitial, let first = word.first, first.isUppercase else { return false }
    let tail = word.dropFirst()
    return tail == tail.lowercased()
  }

  // Extract up to 2 preceding ASCII tokens before the current word, stopping at
  // sentence/clause boundaries so LM history matches Phrase decoding.
  static func historyTokens(from before: Substring) -> [String] {
    let tail = before.suffix(64)
    var tokens = [String]()
    var i = tail.endIndex
    while i > tail.startIndex && tokens.count < 2 {
      let prev = tail.index(before: i)
      let ch = tail[prev]
      if ch == " " {
        i = prev
        continue
      }
      guard (ch.isASCII && ch.isLetter) || ch == "'" || ch == "’" else { break }
      var start = prev
      while start > tail.startIndex {
        let p = tail.index(before: start)
        let c = tail[p]
        if (c.isASCII && c.isLetter) || c == "'" || c == "’" {
          start = p
        } else {
          break
        }
      }
      let tok = String(tail[start..<i]).lowercased().replacingOccurrences(of: "’", with: "'")
      tokens.append(tok)
      i = start
      if i > tail.startIndex && tail[tail.index(before: i)] != " " { break }
    }
    return tokens.reversed()
  }

  static func isTrailingCapTypo(_ word: String, lower: String) -> Bool {
    lower.utf8.count >= 3 && word.last?.isUppercase == true && word.dropLast() == lower.dropLast()
  }

  func isEligible(_ word: String, automaticInitial: Bool) -> Bool {
    let lower = word.lowercased()
    guard (1...18).contains(lower.utf8.count),
      lower.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 }),
      names[lower] == nil
    else { return false }
    if word == lower { return true }
    if Self.isTrailingCapTypo(word, lower: lower) { return true }
    guard word.first?.isUppercase == true && word.dropFirst() == lower.dropFirst() else {
      return false
    }
    if automaticInitial { return true }
    if Words.usual[lower] != nil { return true }
    let bytes = Array(lower.utf8)
    let (tier, uni) = lexiconTier(lower, bytes: bytes)
    if config.contractions, tier == .unknown, let apos = table.apostropheSpelling(of: bytes),
      Words.isUnambiguousContraction(apos.word, probability: apos.probability)
    {
      return true
    }
    return lower.utf8.count >= 3 && (tier == .unknown || tier == .rare) && (uni == nil || uni! < 3.0)
  }

  func tapCosts(for lower: String, points: [CGPoint?], grid: Grid?) -> [TapCosts] {
    var taps = [TapCosts]()
    taps.reserveCapacity(lower.utf8.count)
    for (j, hit) in lower.utf8.enumerated() {
      if let grid, j < points.count, let pt = points[j],
        let c = grid.costs(hit, at: pt, sigmaX: config.sigmaX, sigmaY: config.sigmaY)
      {
        taps.append(c)
      } else {
        taps.append(TapCosts.hard(for: hit))
      }
    }
    return taps
  }

  func render(_ chosenText: String, rawWord: String) -> String {
    var text = chosenText
    if config.contractions {
      if text == "i" {
        text = "I"
      } else if text.hasPrefix("i ") {
        text = "I" + text.dropFirst()
      }
    }
    if text.hasPrefix("I'") || text == "I" || text.hasPrefix("I ") { return text }
    if text == rawWord.lowercased() && rawWord != "i" { return rawWord }
    if rawWord.first?.isUppercase == true && !text.isEmpty {
      return text.prefix(1).uppercased() + text.dropFirst()
    }
    return text
  }

  // Primary touch-aware autocorrect preview for the suggestion bar while typing,
  // matching what Space would commit right now without blocking prefix completions.
  func barSuggestion(
    _ typed: String, points: [CGPoint?], before: Substring, grid: Grid?,
    automaticInitial: Bool, capitalizeDays: Bool
  ) -> String? {
    guard typed.count >= 2, isEligible(typed, automaticInitial: automaticInitial) else { return nil }
    let lower = typed.lowercased()
    let hist = Self.historyTokens(from: before)
    let taps = tapCosts(for: lower, points: points, grid: grid)
    let opts = shortlist(lower, taps: taps, left: hist)
    let (chosen, _) = choose(
      lower: lower, options: opts, after: hist, next: [],
      manualCapital: Self.isManualCapital(typed, automaticInitial: automaticInitial))
    guard !chosen.isLiteral else { return nil }
    var rendered = render(chosen.text, rawWord: typed)
    if capitalizeDays && Self.weekdays.contains(rendered) && names[rendered] == nil {
      rendered = rendered.capitalized
    }
    return rendered != typed ? rendered : nil
  }

  private static let bottomRowBytes: [UInt8] = [99, 118, 98, 110, 109] // c, v, b, n, m

  func evaluateMerge(
    pending: PendingWord, nextWord: String, nextOptions: [Option],
    chosenFirst: Option, pairScore: Double, grid: Grid?
  ) -> (merged: String?, suppressFirst: Bool) {
    if isExpired { return (nil, false) }
    guard config.merge, nextWord == nextWord.lowercased() else { return (nil, false) }
    let nextLower = nextWord.lowercased()
    guard nextLower.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 }),
      names[pending.lower] == nil, names[nextLower] == nil
    else { return (nil, false) }

    let f1 = frequency(pending.lower)
    let f2 = frequency(nextLower)
    let (_, _, h1) = lmScore(chosenFirst, after: pending.historyBefore)
    let (nLP, pairOrd) = context.logProbabilityAndOrder(nextLower, after: h1)
    let bestTwoScore = !nextOptions.isEmpty ? pairScore : (pairScore + config.lmWeight * nLP)

    // 1. Exact extra-space merge (e.g. "tomor row" -> "tomorrow", "to gether" -> "together",
    // and real-word accidental splits like "with out" -> "without", "to day" -> "today",
    // "every thing" -> "everything", "be cause" -> "because", "in to" -> "into", "can not" -> "cannot").
    let joined = pending.lower + nextLower
    let bothKnown = f1 > 0 && f2 > 0
    let joinedFreq = joined.utf8.count <= 18 ? frequency(joined) : 0
    var bestGain = -Double.infinity
    var bestMerged: String?
    if joinedFreq >= (bothKnown ? 120 : 60) {
      var mergeCost = bothKnown ? 3.2 : 6.0
      if let grid, let spPt = pending.spacePoint {
        let distFromTop = (Double(spPt.y) - grid.spaceTopY) / grid.dy
        if distFromTop < 0.25 { mergeCost -= 1.2 }
      }
      let (jLP, jOrd) = context.logProbabilityAndOrder(joined, after: pending.historyBefore)
      // When comparing 1 common word against 2 common words, bestTwoScore carries
      // 2x realWordBonus (one per word); neutralize both so LM + spatial cost decide.
      let mergeBonus = bothKnown ? 2.0 * config.realWordBonus : 0.0
      var allowMerge = true
      if bothKnown {
        if jOrd < 2 || pairOrd == 3 { allowMerge = false }
      }
      if allowMerge {
        let gain = config.lmWeight * jLP + mergeBonus - mergeCost - bestTwoScore
        if gain > bestGain {
          bestGain = gain
          bestMerged = joined
        }
      }
    }

    // 2. Space-for-bottom-row-letter merge (e.g. "su day" / "si day" -> "sunday",
    // "mor ing" -> "morning", "be ause" -> "because") when Space landed near c/v/b/n/m.
    let totalLen = pending.lower.utf8.count + 1 + nextLower.utf8.count
    if !isExpired && totalLen <= 18 && (f1 < 120 || f2 < 120),
      let grid, let spPt = pending.spacePoint,
      let spCosts = grid.costs(32, at: spPt, sigmaX: config.sigmaX, sigmaY: config.sigmaY)
    {
      // Account for 1x realWordBonus when a real merged word competes against two known halves.
      let mergeBonus = bothKnown ? config.realWordBonus : 0.0
      let leftBytes = Array(pending.lower.utf8)
      let rightBytes = Array(nextLower.utf8)
      let leftTaps = tapCosts(for: pending.lower, points: pending.rawPoints, grid: grid)

      for ch in Self.bottomRowBytes {
        if isExpired { break }
        let spChCost = spCosts[ch]
        guard spChCost <= 6.5 else { continue }
        var candBytes = leftBytes
        candBytes.append(ch)
        candBytes.append(contentsOf: rightBytes)

        // 2a. Exact bottom-row replacement (e.g. su + n + day -> sunday).
        if frequencyBytes(candBytes) >= 80 {
          let cand = String(decoding: candBytes, as: UTF8.self)
          let (jLP, jOrd) = context.logProbabilityAndOrder(cand, after: pending.historyBefore)
          if !bothKnown || jOrd >= 2 {
            let gain = config.lmWeight * jLP + mergeBonus - spChCost - bestTwoScore
            if gain > bestGain {
              bestGain = gain
              bestMerged = cand
            }
          }
        }

        // 2b. Bottom-row replacement + 1 neighbor slip in left half (e.g. si + n + day -> sunday).
        if leftBytes.count <= 5 && leftTaps.count == leftBytes.count {
          for i in 0..<leftBytes.count {
            let orig = leftBytes[i]
            for alt: UInt8 in 97...122 where alt != orig && Words.neighbor(orig, alt) {
              let subCost = leftTaps[i][alt]
              guard subCost <= 4.5 else { continue }
              candBytes[i] = alt
              if frequencyBytes(candBytes) >= 100 {
                let cand = String(decoding: candBytes, as: UTF8.self)
                let (jLP, jOrd) = context.logProbabilityAndOrder(cand, after: pending.historyBefore)
                if jOrd >= 2 {
                  let gain = config.lmWeight * jLP + mergeBonus - (spChCost + subCost) - bestTwoScore
                  if gain > bestGain {
                    bestGain = gain
                    bestMerged = cand
                  }
                }
              }
              candBytes[i] = orig
            }
          }
        }
      }
    }

    if let bestMerged, bestGain >= config.margin {
      let rendered = pending.rawWord.first?.isUppercase == true
        ? bestMerged.prefix(1).uppercased() + bestMerged.dropFirst() : bestMerged
      return (rendered, false)
    }
    return (nil, bestGain > -config.margin)
  }

  private static let weekdays: Set<String> = [
    "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
  ]

  // Exact online streaming pass matching live Typing.swift: commit confident Word 1
  // fixes at Space 1; defer literal Word 1 across Space 1 for 1-word lookahead and merge.
  func decodeOnline(
    _ raw: String, points: [CGPoint?]?, grid: Grid?, autoCap: Bool = true,
    capitalizeDays: Bool = false
  ) -> String {
    let phrase = Phrase(raw)
    guard !phrase.words.isEmpty else { return raw }

    func applyWeekday(_ text: String) -> String {
      capitalizeDays && Self.weekdays.contains(text) && names[text] == nil ? text.capitalized : text
    }

    var out = ""
    var history = [String]()
    var pending: PendingWord?

    func flushPending(as text: String? = nil) {
      guard let p = pending else { return }
      pending = nil
      let rendered = applyWeekday(text ?? render(p.lower, rawWord: p.rawWord))
      out += rendered
      let parts = rendered.lowercased().split(separator: " ").map(String.init)
      history = Array((history + parts).suffix(2))
    }

    for i in phrase.words.indices {
      if ProcessInfo.processInfo.systemUptime >= deadline { return raw }
      let gap = phrase.gaps[i]
      let word = phrase.words[i]
      let lower = word.lowercased()
      let isSentenceStart = i == 0 || gap.contains(where: { ".!?\n".contains($0) })
      let isAuto = autoCap && isSentenceStart && word.first?.isUppercase == true
        && word.dropFirst() == word.dropFirst().lowercased()
      let nextGap = phrase.gaps[i + 1]
      let attachedToSymbol: Bool = {
        if let last = gap.last, last.isNumber || "@/\\_.:".contains(last) { return true }
        if let first = nextGap.first, first.isNumber || "@/\\_".contains(first) { return true }
        if nextGap == "." && i + 1 < phrase.words.count { return true }
        return false
      }()
      let okWord = !attachedToSymbol && isEligible(word, automaticInitial: isAuto)

      // Compute current word shortlist using the history before current word.
      var wordPoints = [CGPoint?]()
      if let points {
        wordPoints.reserveCapacity(word.count)
        for j in 0..<word.count {
          let idx = phrase.offsets[i] + j
          wordPoints.append(idx < points.count ? points[idx] : nil)
        }
      }

      var reusedOpts: [Option]?
      if let p = pending {
        if gap == " " {
          let leftForCur = Array(
            (p.historyBefore + p.emittedWord.lowercased().split(separator: " ").map(String.init))
              .suffix(2))
          let curOpts = okWord ? shortlist(lower, taps: tapCosts(for: lower, points: wordPoints, grid: grid), left: leftForCur) : []
          var (chosenFirst, pairScore) = choose(
            lower: p.lower, options: p.options, after: p.historyBefore, next: curOpts,
            manualCapital: Self.isManualCapital(p.rawWord, automaticInitial: p.automaticInitial))
          let mergeResult = evaluateMerge(
            pending: p, nextWord: word, nextOptions: curOpts,
            chosenFirst: chosenFirst, pairScore: pairScore, grid: grid)
          if let merged = mergeResult.merged {
            pending = nil
            let finalMerged = applyWeekday(merged)
            out += finalMerged
            history = Array((history + [finalMerged.lowercased()]).suffix(2))
            continue
          }
          if p.didAutoCorrect {
            flushPending(as: p.emittedWord)
            out += gap
            reusedOpts = curOpts
          } else {
            if mergeResult.suppressFirst {
              chosenFirst = p.options.first(where: \.isLiteral) ?? chosenFirst
            }
            let renderedFirst = render(chosenFirst.text, rawWord: p.rawWord)
            flushPending(as: renderedFirst)
            out += gap
            if renderedFirst == p.emittedWord { reusedOpts = curOpts }
          }
        } else {
          flushPending(as: p.emittedWord)
          if gap.contains(where: { $0 != " " }) { history = [] }
          out += gap
        }
      } else {
        if gap.contains(where: { $0 != " " }) { history = [] }
        out += gap
      }

      if !okWord {
        let normLower = lower.replacingOccurrences(of: "’", with: "'")
        if word == "i" && config.contractions {
          out += "I"
          history = Array((history + ["i"]).suffix(2))
        } else if config.contractions, let fixed = Self.capitalizeApostrophePronoun(word) {
          out += fixed
          history = Array((history + [normLower]).suffix(2))
        } else {
          out += word
          history = Array((history + [normLower]).suffix(2))
        }
        continue
      }

      let opts: [Option]
      if let reusedOpts {
        opts = reusedOpts
      } else {
        let taps = tapCosts(for: lower, points: wordPoints, grid: grid)
        opts = shortlist(lower, taps: taps, left: history)
      }
      let (immediate, _) = choose(
        lower: lower, options: opts, after: history, next: [],
        manualCapital: Self.isManualCapital(word, automaticInitial: isAuto))
      let renderedImmediate = applyWeekday(render(immediate.text, rawWord: word))
      let canDefer = (config.lookahead || config.merge)
        && i + 1 < phrase.words.count && nextGap == " "
        && (immediate.isLiteral || (config.merge && frequency(lower) < 120))
      if canDefer {
        let spaceIdx = phrase.offsets[i] + word.count
        let spPt = (points != nil && spaceIdx < points!.count) ? points![spaceIdx] : nil
        pending = PendingWord(
          rawWord: word, emittedWord: renderedImmediate, lower: lower, automaticInitial: isAuto,
          rawPoints: wordPoints, spacePoint: spPt, historyBefore: history, options: opts,
          didAutoCorrect: !immediate.isLiteral)
      } else {
        out += renderedImmediate
        let parts = renderedImmediate.lowercased().split(separator: " ").map(String.init)
        history = Array((history + parts).suffix(2))
      }
    }
    flushPending(as: pending?.emittedWord)
    out += phrase.gaps.last ?? ""
    return out
  }

  static func shadowReadings(
    _ input: PracticeTaps, control: PracticeReplay, words: Words,
    profile: SpatialProfile? = nil, autoCap: Bool = true,
    budget: TimeInterval = ShadowReadings.budget
  ) -> ShadowReadings? {
    let end = ProcessInfo.processInfo.systemUptime + budget
    guard let context = EnglishContext.bundled, input.supported, control.text.count <= 256,
      input.points.count == input.text.count,
      let grid = Grid(input.boxes, profile: profile)
    else { return nil }
    return words.withPracticeLexicon { table, names in
      let joint = SpatialDecoder(
        table: table, context: context, names: names, config: .jointMerge, deadline: end)
      let strict = SpatialDecoder(
        table: table, context: context, names: names, config: .jointMergeStrict, deadline: end)
      let supp = joint.decodeOnline(
        input.text, points: input.points, grid: grid, autoCap: autoCap, capitalizeDays: autoCap)
      guard ProcessInfo.processInfo.systemUptime < end else { return nil }
      let gated = strict.decodeOnline(
        input.text, points: input.points, grid: grid, autoCap: autoCap, capitalizeDays: autoCap)
      guard ProcessInfo.processInfo.systemUptime < end else { return nil }
      let rawTokens = FeedbackMeter.tokens(input.text)
      let suppTokens = FeedbackMeter.tokens(supp)
      let gatedTokens = FeedbackMeter.tokens(gated)
      let suppChanges = FeedbackMeter.distance(rawTokens, suppTokens)
      let gatedChanges = FeedbackMeter.distance(rawTokens, gatedTokens)
      return ShadowReadings(
        supplement: supp, gated: gated,
        supplementChanges: suppChanges, gatedChanges: gatedChanges,
        evaluatedWords: rawTokens.count, protectedSplits: control.splits.count)
    }
  }
}
