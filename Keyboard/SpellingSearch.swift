// A word may be reached by multiple edit paths (especially doubled letters).
// Only the best score for each spelling competes for the confidence margin.
struct SpellingCandidates {
  private(set) var scores = [String: Int]()

  mutating func consider(_ word: String, score: Int) {
    scores[word] = max(scores[word] ?? 0, score)
  }

  var ranked: SpellingRanking { SpellingRanking(scores) }
}

struct SpellingRanking {
  typealias Candidate = (key: String, value: Int)
  let ordered: [Candidate]
  let margin: Int

  fileprivate init(_ scores: [String: Int]) {
    ordered = scores.sorted {
      $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
    }
    margin = (ordered.first?.value ?? 0) - (ordered.dropFirst().first?.value ?? 0)
  }

  var first: Candidate? { ordered.first }
  var unique: Candidate? { ordered.count == 1 ? first : nil }
  var isEmpty: Bool { ordered.isEmpty }

  func winner(minimum: Int, lead: Int) -> Candidate? {
    guard let first, first.value >= minimum, margin >= lead else { return nil }
    return first
  }
}

// Search the mapped lexicon once per distance. The two views share matching
// prefixes, but keep independent work limits and competing spellings.
// At distance two, five-letter words can fall back to a distant swap.
// At distance three, the ordinary search permits one length change on long
// words. The spatial view permits a changed initial and no length change.
struct SpellingSearch {
  enum Distance: Int { case two = 2, three = 3 }

  private(set) var edits = SpellingCandidates()
  private(set) var swaps = SpellingCandidates()
  private(set) var spatial = SpellingCandidates()
  private(set) var firstKeyDeletes = SpellingCandidates()

  // One edit also admits non-neighbor substitutions and arbitrary
  // insertions. Use direct lookups before expanding the wider trie search.
  static func singleEdit(
    _ bytes: [UInt8], in table: SwipeLexicon.Tables, keyBias: Set<String>
  ) -> SpellingCandidates {
    var single = SpellingCandidates()
    func consider(_ v: [UInt8], _ bonus: Int) {
      if let f = table.spellingFrequency(of: v), f > 0 {
        let key = String(decoding: v, as: UTF8.self)
        single.consider(key, score: f + bonus)
      }
    }
    for i in bytes.indices {
      var v = bytes
      if i + 1 < bytes.count && v[i] != v[i + 1] {
        v.swapAt(i, i + 1)
        consider(v, 26)
      }
      v = bytes
      v.remove(at: i)
      // Prefer retaining the initial and distinguish plausible duplicate or
      // adjacent-key extra taps from distant stray taps at word edges.
      let duplicate = (i > 0 && bytes[i - 1] == bytes[i])
        || (i + 1 < bytes.count && bytes[i + 1] == bytes[i])
      let adjacent = (i > 0 && Words.neighbor(bytes[i - 1], bytes[i]))
        || (i + 1 < bytes.count && Words.neighbor(bytes[i + 1], bytes[i]))
      let deleteBonus: Int
      if duplicate {
        deleteBonus = 17
      } else if adjacent {
        deleteBonus = i == 0 && bytes.count >= 5 ? 0 : 2
      } else if i == 0 || (i == bytes.count - 1 && bytes.count >= 5) {
        deleteBonus = -10
      } else if i == bytes.count - 1 {
        deleteBonus = -2
      } else {
        deleteBonus = 2
      }
      consider(v, deleteBonus)
      for letter: UInt8 in 97...122 where letter != bytes[i] {
        let nearby = Words.neighbor(bytes[i], letter)
        guard nearby || bytes.count >= 6 else { continue }
        v = bytes
        v[i] = letter
        let boosted =
          nearby && !keyBias.isEmpty
          && keyBias.contains(String(decoding: [letter, bytes[i]], as: UTF8.self))
        consider(v, boosted ? 17 : nearby ? 5 : -20)
      }
    }
    for i in 0...bytes.count {
      for letter: UInt8 in 97...122 {
        var v = bytes
        v.insert(letter, at: i)
        let repeated = i > 0 && bytes[i - 1] == letter
        let internalGap = i > 0 && i < bytes.count
        consider(v, repeated ? 23 : (internalGap ? 11 : 0))
      }
    }
    return single
  }

  static func find(
    _ input: [UInt8], in table: SwipeLexicon.Tables, distance: Distance, budget: Int = 3000
  ) -> Self {
    var result = Self()
    let third = distance == .three
    // Short context lookups need only the spatial view. Visit at most
    // two neighboring substitutions for three- and four-letter inputs.
    let minimum = third ? 3 : 5
    guard (minimum...18).contains(input.count), budget > 0 else { return result }
    let limit = input.count < 5 ? 2 : distance.rawValue
    let short = input.count == 5
    var editBudget = budget, fallbackBudget = budget
    var prefix = [UInt8]()
    prefix.reserveCapacity(input.count + 2)

    func step(_ letter: UInt8, from node: Int) -> Int? {
      prefix.last == letter ? node : table.child(for: letter, from: node)
    }

    func walk(
      _ node: Int, _ i: Int, _ edits: Int, _ bonus: Int, ordinary: Bool, fallback: Bool
    ) {
      let ordinary = ordinary && editBudget > 0
      let fallback = fallback && fallbackBudget > 0
      guard ordinary || fallback else { return }
      if ordinary { editBudget -= 1 }
      if fallback { fallbackBudget -= 1 }
      let end = i == input.count
      let atLimit = edits == limit
      // Keep closer spatial matches too. They veto a more distant guess.
      if end && (atLimit || (third && fallback)) && prefix.count >= minimum {
        for f in Int(table.formStart[node])..<Int(table.formStart[node + 1]) {
          for entry in table.spellings(of: f) where entry.probability >= 60 {
            let word = entry.spelling.lowercased()
            guard word.utf8.elementsEqual(prefix) else { continue }
            let score = entry.probability + bonus
            if ordinary && atLimit { result.edits.consider(word, score: score) }
            if fallback {
              if third { result.spatial.consider(word, score: score) }
              else { result.swaps.consider(word, score: score) }
            }
          }
        }
      }
      if !end, let next = step(input[i], from: node) {
        prefix.append(input[i])
        walk(next, i + 1, edits, bonus, ordinary: ordinary, fallback: fallback)
        prefix.removeLast()
      }
      // Only the spatial view can change the first key.
      guard !atLimit, i > 0 || (third && fallback) else { return }
      let canChangeLength = ordinary && i > 0 && !short && (!third || i == prefix.count)
      if !end {
        if canChangeLength {
          walk(node, i + 1, edits + 1, bonus, ordinary: true, fallback: false)
        }
        if !third, i + 1 < input.count, input[i] != input[i + 1],
          !short || !Words.neighbor(input[i], input[i + 1]),
          let a = step(input[i + 1], from: node)
        {
          prefix.append(input[i + 1])
          if let b = step(input[i], from: a) {
            prefix.append(input[i])
            walk(b, i + 2, edits + 1, bonus + (short ? 0 : 12),
              ordinary: ordinary && !short, fallback: fallback)
            prefix.removeLast()
          }
          prefix.removeLast()
        }
      }
      guard !end || canChangeLength else { return }
      func tryLetter(_ letter: UInt8, _ child: Int) {
        if !end && input[i] == letter { return }
        prefix.append(letter)
        if canChangeLength {
          walk(child, i, edits + 1, bonus, ordinary: true, fallback: false)
        }
        if !end && Words.neighbor(input[i], letter) {
          walk(child, i + 1, edits + 1, bonus + 4, ordinary: ordinary && i > 0, fallback: fallback)
        }
        prefix.removeLast()
      }
      if let repeated = prefix.last { tryLetter(repeated, node) }
      for j in Int(table.childStart[node])..<Int(table.childStart[node + 1]) {
        let child = Int(table.childNode[j])
        tryLetter(table.nodeKey[child] + 97, child)
      }
    }
    walk(0, 0, 0, 0, ordinary: !third || input.count >= 9, fallback: third || short)
    // Never rank a partially explored set. One view running out of work
    // must not make a complete result from the other view disappear.
    if editBudget == 0 { result.edits = SpellingCandidates() }
    if fallbackBudget == 0 {
      result.spatial = SpellingCandidates()
      result.swaps = SpellingCandidates()
    }
    // Allow first-key neighbor substitution + duplicate-letter deletion on len >= 5
    // (e.g. "gourr" -> "hour"/"your") without disturbing the same-length spatial set.
    if !third && input.count >= 5 {
      for dup in 1..<input.count where input[dup] == input[dup - 1] {
        var shorter = input
        shorter.remove(at: dup)
        let origFirst = shorter[0]
        for alt: UInt8 in 97...122 where alt != origFirst && Words.neighbor(origFirst, alt) {
          shorter[0] = alt
          if let f = table.spellingFrequency(of: shorter), f >= 100 {
            result.firstKeyDeletes.consider(String(decoding: shorter, as: UTF8.self), score: f)
          }
        }
      }
    }
    return result
  }
}

// The mapped trie folds doubles. Check each complete spelling at the
// terminal so "later" and "latter" remain distinct.
extension SwipeLexicon.Tables {
  @inline(__always)
  func child(for letter: UInt8, from node: Int) -> Int? {
    guard letter >= 97 && letter <= 122 else { return nil }
    let target = letter - 97
    let start = Int(childStart[node])
    let end = Int(childStart[node + 1])
    if end - start <= 6 {
      var i = start
      while i < end {
        let child = Int(childNode[i])
        let k = nodeKey[child]
        if k == target { return child }
        if k > target { return nil }
        i += 1
      }
      return nil
    }
    var lo = start
    var hi = end
    while lo < hi {
      let mid = (lo + hi) &>> 1
      let child = Int(childNode[mid])
      let k = nodeKey[child]
      if k == target { return child }
      if k < target { lo = mid + 1 } else { hi = mid }
    }
    return nil
  }

  func spellingFrequency(of spelling: [UInt8]) -> Int? {
    var node = 0
    var last: UInt8 = 0
    for letter in spelling where letter != last {
      guard let next = child(for: letter, from: node) else { return nil }
      last = letter
      node = next
    }
    let count = spelling.count
    let fStart = Int(formStart[node])
    let fEnd = Int(formStart[node + 1])
    var form = fStart
    while form < fEnd {
      let sStart = Int(formSpellingStart[form])
      let sEnd = Int(formSpellingStart[form + 1])
      var s = sStart
      while s < sEnd {
        let off = Int(spellingOffset[s])
        let len = Int(spellingOffset[s + 1]) - off
        if len == count {
          var matched = true
          var j = 0
          while j < count {
            let raw = spellingBytes[off + j]
            let lower = (raw >= 65 && raw <= 90) ? (raw + 32) : raw
            if lower != spelling[j] {
              matched = false
              break
            }
            j += 1
          }
          if matched { return Int(spellingFrequency[s]) }
        }
        s += 1
      }
      form += 1
    }
    return nil
  }

  func apostropheSpelling(of spelling: [UInt8]) -> (word: String, probability: Int)? {
    var node = 0
    var last: UInt8 = 0
    for letter in spelling where letter != last {
      guard let next = child(for: letter, from: node) else { return nil }
      last = letter
      node = next
    }
    let count = spelling.count
    var best: (word: String, probability: Int)?
    for form in Int(formStart[node])..<Int(formStart[node + 1]) {
      for s in Int(formSpellingStart[form])..<Int(formSpellingStart[form + 1]) {
        let off = Int(spellingOffset[s])
        let len = Int(spellingOffset[s + 1]) - off
        guard len > count else { continue }
        var hasApos = false
        var i = 0
        var matched = true
        for j in 0..<len {
          let raw = spellingBytes[off + j]
          if raw == 39 {
            hasApos = true
            continue
          }
          let lower = (raw >= 65 && raw <= 90) ? (raw + 32) : raw
          if i >= count || spelling[i] != lower {
            matched = false
            break
          }
          i += 1
        }
        guard hasApos, matched, i == count else { continue }
        let prob = Int(spellingFrequency[s])
        if best == nil || prob > best!.probability {
          let buf = UnsafeBufferPointer(start: spellingBytes + off, count: len)
          let text = String(decoding: buf, as: UTF8.self)
          let word =
            (len >= 2 && (spellingBytes[off] == 105 || spellingBytes[off] == 73)
              && spellingBytes[off + 1] == 39)
            ? "I" + text.dropFirst() : text
          best = (word, prob)
        }
      }
    }
    return best
  }
}
