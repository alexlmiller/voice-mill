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
      // Prefer retaining the initial when a neighboring key is also
      // plausible. Repeated letters still get the full duplicate bonus.
      let duplicate = i > 0 && bytes[i - 1] == bytes[i]
      consider(v, duplicate ? 17 : (i == 0 && bytes.count >= 5 ? 0 : 2))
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
    return result
  }
}

// The mapped trie folds doubles. Check each complete spelling at the
// terminal so "later" and "latter" remain distinct.
extension SwipeLexicon.Tables {
  fileprivate func child(for letter: UInt8, from node: Int) -> Int? {
    for i in Int(childStart[node])..<Int(childStart[node + 1]) {
      let child = Int(childNode[i])
      if nodeKey[child] + 97 == letter { return child }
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
    for form in Int(formStart[node])..<Int(formStart[node + 1]) {
      for entry in spellings(of: form) where entry.spelling.lowercased().utf8.elementsEqual(spelling) {
        return entry.probability
      }
    }
    return nil
  }
}
