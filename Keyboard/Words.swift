import Foundation

// Share the decoder's mapped lexicon instead of copying a dictionary into the
// keyboard heap. English keys are consecutive a...z, repeated keys collapse.
struct Words: Sendable {
  private let decoder: SwipeWordDecoder
  private var custom: SwipeLexicon?
  private var names = [String: String]()
  private var preferred = [String]()
  private var explicitNames = Set<String>()
  private static let weekdays: Set<String> = [
    "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
  ]
  private var days = weekdays
  // Each approved pair is expected key, then observed key. Apply to
  // unknown words at a delimiter, never to raw taps.
  var keyBias = Set<String>()
  // SwipeWordDecoder is read-only and memory-mapped. Share one instance per
  // directory across KeyboardViewController instances to avoid duplicate maps.
  private static let decoderLock = NSLock()
  private static var sharedDecoders = [String: SwipeWordDecoder]()

  private static func sharedDecoder(directory: URL) throws -> SwipeWordDecoder {
    let key = directory.standardizedFileURL.path
    decoderLock.lock()
    if let existing = sharedDecoders[key] {
      decoderLock.unlock()
      return existing
    }
    decoderLock.unlock()
    let loaded = try SwipeWordDecoder(directory: directory)
    decoderLock.lock()
    defer { decoderLock.unlock() }
    if let existing = sharedDecoders[key] { return existing }
    sharedDecoders[key] = loaded
    return loaded
  }

  var decoderIdentity: ObjectIdentifier { ObjectIdentifier(decoder) }

  init(directory: URL) throws {
    decoder = try Self.sharedDecoder(directory: directory)
    guard decoder.settings.letters == "abcdefghijklmnopqrstuvwxyz" else {
      throw PredictiveKeyboardError.invalidSwipeModel("English")
    }
  }
  // Neither a name nor a case-only system entry should block im → I'm.
  // Keep actual text replacements (e.g. a multiword shortcut) intact.
  static func allowsPersonalSpelling(_ spelling: String, for key: String) -> Bool {
    key != "im" || spelling.lowercased() != key
  }

  mutating func personalize(_ learned: [String], dictionary: [String] = []) {
    // Only a single, explicitly saved name can promote a near match.
    // Learned spellings and individual pieces of phrases still complete.
    explicitNames = Set(dictionary.compactMap { word in
      guard (5...22).contains(word.utf8.count), word.first?.isUppercase == true,
        word.allSatisfy({ $0.isASCII && $0.isLetter }),
        word.dropFirst().allSatisfy(\.isLowercase)
      else { return nil }
      return word.lowercased()
    })
    let explicit = dictionary.flatMap { $0.split(separator: " ").map(String.init) }
    // Preserve an intentional lowercase dictionary spelling. A learned
    // lowercase form shouldn't suppress weekday casing.
    days = Self.weekdays.subtracting(explicit)
    let words = learned + explicit
    var next = [String: String]()
    var order = [String]()
    for word in words where !word.isEmpty && word.count <= 30 && word.allSatisfy({ $0.isLetter }) {
      let key = word.lowercased()
      guard Self.allowsPersonalSpelling(word, for: key) else { continue }
      if next[key] == nil { order.append(key) }
      next[key] = word
    }
    // Learned words arrive ranked. The explicit dictionary owns spelling.
    preferred = order
    if next == names { return }
    names = next
    custom = try? decoder.personalLexicon(Array(next.values))
  }

  private static func swipeHistory(from before: Substring) -> [String] {
    var history = [String]()
    for part in previousWords(before).reversed() {
      let token = part.hasSuffix(",") ? part.dropLast() : part
      let word = token.lowercased().replacingOccurrences(of: "’", with: "'")
      guard !word.isEmpty, word.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "'") }) else {
        break
      }
      history.insert(word, at: 0)
      if token != part { break }
    }
    return history
  }

  func swipe(_ path: [SwipeTouchSample], centers: KeyCenterMap, before: Substring = "") -> [String] {
    guard let scores = decoder.emissions(for: path, keys: centers) else { return [] }
    let history = Self.swipeHistory(from: before)
    let landing = decoder.landingLosses(path: path, keys: centers)
    let lift = decoder.lift(path: path, keys: centers)
    let options: [SwipeCandidate]
    if let model = EnglishContext.bundled {
      options = decoder.candidates(
        emissions: scores, personal: custom,
        contextLift: { model.contextLift($0, after: history) },
        hasWordsBefore: !history.isEmpty,
        doublingKeys: { self.decoder.doublingKeys(path: path, keyPath: $0, keys: centers) },
        twinFacts: { SwipeTwinFacts(logFrequency: model.unigramLogFrequency($0)) },
        landingLosses: landing,
        lift: lift)
    } else {
      options = decoder.candidates(
        emissions: scores, personal: custom, contextLift: nil, hasWordsBefore: false,
        doublingKeys: { self.decoder.doublingKeys(path: path, keyPath: $0, keys: centers) },
        landingLosses: landing,
        lift: lift)
    }
    var seen = Set<String>()
    var results = [String]()
    for option in options {
      let word = names[option.spelling.lowercased()] ?? option.spelling
      if seen.insert(word.lowercased()).inserted { results.append(word) }
      if results.count == 3 { break }
    }
    return results
  }

  static let usual = [
    "od": "of", "ia": "is", "tge": "the", "thsi": "this", "taht": "that", "hte": "the",
    "yuo": "you", "ypu": "you", "definately": "definitely",
    "recieve": "receive", "wont": "won't", "dont": "don't", "cant": "can't", "didnt": "didn't",
    "wouldnt": "wouldn't", "isnt": "isn't", "couldnt": "couldn't", "havent": "haven't",
    "im": "I'm", "ive": "I've", "youre": "you're", "theyre": "they're", "thats": "that's",
    "alot": "a lot", "definetly": "definitely", "definatly": "definitely", "speach": "speech",
    "youve": "you've", "shouldnt": "shouldn't", "hasnt": "hasn't", "hadnt": "hadn't",
    "theyve": "they've", "weve": "we've", "youll": "you'll", "theyll": "they'll",
    "helo": "hello", "theres": "there's", "wasnt": "wasn't", "doesnt": "doesn't", "arent": "aren't",
    "werent": "weren't", "whats": "what's", "wheres": "where's", "whos": "who's",
    "heres": "here's", "thatll": "that'll", "itll": "it'll", "theyd": "they'd", "youd": "you'd",
  ]
  static func exactContraction(_ lower: String) -> String? {
    guard let fix = usual[lower], fix.contains("'") else { return nil }
    return fix
  }

  private static let contractionSuffixes = ["n't", "'re", "'ve", "'ll", "'d", "'m"]
  private static let contractionSpecials: Set<String> = ["o'clock", "y'all", "ma'am", "c'mon"]

  static func isUnambiguousContraction(_ word: String, probability: Int) -> Bool {
    let lower = word.lowercased()
    if probability >= 65
      && (contractionSuffixes.contains(where: { lower.hasSuffix($0) })
        || contractionSpecials.contains(lower))
    {
      return true
    }
    if lower.hasSuffix("'s"), !lower.hasSuffix("s's") {
      if probability >= 140 { return true }
      // Common non-plural possessives/contractions like today's, everyone's, someone's.
      let stem = String(lower.dropLast(2))
      if probability >= 102 && ["today", "everyone", "someone", "everything", "nobody",
        "else", "something", "everybody", "anyone", "tonight", "nothing", "children",
        "women", "company", "country", "family", "child", "life", "wife", "woman"].contains(stem)
      {
        return true
      }
    }
    return false
  }
  // A missing apostrophe isn't a missed letter key. Match the same
  // contractions as the exact path, with one neighboring slip in the stem.
  static let contractions: [Int: [(key: String, value: String)]] = Dictionary(
    grouping: (usual.filter { $0.value.contains("'") && (3...10).contains($0.key.utf8.count) }).merging(
      [
        "shes": "she's", "hes": "he's", "hed": "he'd", "hows": "how's",
        "whod": "who'd", "wholl": "who'll", "whove": "who've",
        "whens": "when's", "whys": "why's", "aint": "ain't", "yall": "y'all",
        "couldve": "could've", "wouldve": "would've", "shouldve": "should've",
        "mustve": "must've", "mightve": "might've", "mustnt": "mustn't",
        "neednt": "needn't", "everyones": "everyone's", "someones": "someone's",
        "todays": "today's", "whered": "where'd", "therell": "there'll", "thered": "there'd",
      ],
      uniquingKeysWith: { first, _ in first }),
    by: { $0.key.utf8.count })

  static func nearbyContraction(_ input: [UInt8]) -> String? {
    guard input.count >= 5, let forms = contractions[input.count] else { return nil }
    var choice: String?
    for (key, expansion) in forms
      where key.utf8.first == input.first && key.utf8.suffix(2).elementsEqual(input.suffix(2))
    {
      let slips = zip(key.utf8, input).filter { $0 != $1 }
      guard slips.count == 1, neighbor(slips[0].0, slips[0].1) else { continue }
      guard choice == nil else { return nil }
      choice = expansion
    }
    return choice
  }

  private static let grid = Dictionary(
    uniqueKeysWithValues: LetterKeyLayout().defaultGeometry.map {
      ($0.character.asciiValue!, CGPoint(x: $0.frame.midX / 40, y: $0.frame.midY / 50))
    })
  static func neighbor(_ a: UInt8, _ b: UInt8) -> Bool {
    guard let x = grid[a], let y = grid[b] else { return false }
    return hypot(x.x - y.x, x.y - y.y) < 1.25
  }

  private static let neighbors = Dictionary(uniqueKeysWithValues: grid.keys.map { key in
    (key, grid.keys.filter { $0 != key && neighbor(key, $0) })
  })

  // The edit-distance search fixes the first letter in place. Check a
  // separate, bounded set of same-length words for two adjacent-key hits.
  // Reject ties and near ties even if one of the keys is personalized.
  private static func pairedSlip(
    _ bytes: [UInt8], first: Int, frequency: ([UInt8]) -> Int?
  ) -> (word: String, score: Int, unique: Bool)? {
    guard (3...12).contains(bytes.count), first + 1 < bytes.count else { return nil }
    var candidate = bytes
    var picks = SpellingCandidates()
    for a in neighbors[bytes[first]] ?? [] {
      candidate[first] = a
      for j in (first + 1)..<bytes.count {
        for b in neighbors[bytes[j]] ?? [] {
          candidate[j] = b
          guard let score = frequency(candidate) else { continue }
          picks.consider(String(decoding: candidate, as: UTF8.self), score: score)
        }
        candidate[j] = bytes[j]
      }
    }
    let ranked = picks.ranked
    guard let pick = ranked.winner(minimum: 125, lead: 20) else { return nil }
    return (pick.key, pick.value, ranked.unique != nil)
  }

  private static func previousWords(_ before: Substring) -> ArraySlice<Substring> {
    let tail = before.suffix(64)
    let line = tail.lastIndex(where: \.isNewline).map { tail[tail.index(after: $0)...] } ?? tail
    return line.split(whereSeparator: \.isWhitespace).suffix(2)
  }

  private static func precedingWord(_ before: Substring) -> String? {
    previousWords(before).last?.lowercased()
  }

  // Name candidates need exactly one neighboring substitution, a matching
  // initial and no strong competing correction. The typed spelling has
  // already been checked against both the personal and English lexicons.
  private func nearbyName(_ bytes: [UInt8], alternatives: [String: Int]) -> String? {
    guard bytes.count >= 5, !explicitNames.isEmpty else { return nil }
    var match: String?
    for key in explicitNames where key.utf8.count == bytes.count && key.utf8.first == bytes.first {
      let changes = zip(key.utf8, bytes).filter { $0 != $1 }
      guard changes.count == 1, Self.neighbor(changes[0].0, changes[0].1) else { continue }
      guard match == nil, !alternatives.contains(where: { $0.key != key && $0.value >= 120 })
      else { return nil }
      match = names[key]
    }
    return match
  }

  // Only an explicitly saved name can anchor a split without prior context.
  // Keep a common trailing word intact. A changed letter in the name also
  // needs a learned slip, and must not replace an existing spelling.
  private func joinedName(_ bytes: [UInt8], frequency: ([UInt8]) -> Int?) -> String? {
    guard bytes.count >= 9, !explicitNames.isEmpty else { return nil }
    var match: String?
    for key in explicitNames where key.utf8.first == bytes.first {
      let n = key.utf8.count
      guard n + 4 <= bytes.count else { continue }
      let prefix = Array(bytes.prefix(n))
      let slips = zip(key.utf8, prefix).filter { $0 != $1 }
      guard slips.count <= 1 else { continue }
      let suffix = Array(bytes.dropFirst(n))
      guard (frequency(suffix) ?? 0) >= 150 else { continue }
      if let (expected, hit) = slips.first {
        guard Self.neighbor(expected, hit), frequency(prefix) == nil,
          names[String(decoding: prefix, as: UTF8.self)] == nil,
          keyBias.contains(String(decoding: [expected, hit], as: UTF8.self))
        else { continue }
      }
      let tail = String(decoding: suffix, as: UTF8.self)
      guard match == nil, names[key + tail] == nil, frequency(Array(key.utf8) + suffix) == nil,
        let name = names[key] else { return nil }
      match = name + " " + tail
    }
    return match
  }

  // The general search preserves the first key. Only revisit that choice
  // when the first key is a learned slip, the second key shifted the same
  // way, and an unchanged suffix of four or more letters agrees.
  private func displacedStart(_ bytes: [UInt8], frequency: ([UInt8]) -> Int?) -> String? {
    guard bytes.count >= 6, !keyBias.isEmpty,
      let a = Self.grid[bytes[0]], let b = Self.grid[bytes[1]] else { return nil }
    var match: String?
    var candidate = bytes
    for code in keyBias where code.utf8.last == bytes[0] {
      guard let first = code.utf8.first, let x = Self.grid[first],
        Self.neighbor(first, bytes[0]), first != bytes[0] else { continue }
      candidate[0] = first
      for (second, y) in Self.grid where second != bytes[1] && Self.neighbor(second, bytes[1]) {
        // Staggered rows have two possible neighbors above or below.
        guard y.y - b.y == x.y - a.y, x.y != a.y || y.x - b.x == x.x - a.x else { continue }
        candidate[1] = second
        guard (frequency(candidate) ?? 0) >= 125 else { continue }
        guard match == nil else { return nil }
        match = String(decoding: candidate, as: UTF8.self)
      }
    }
    return match
  }

  private static func repeatedSlip(_ bytes: [UInt8], _ word: String) -> Bool {
    guard bytes.count == word.utf8.count else { return false }
    let letters = Array(word.utf8)
    let changes = bytes.indices.filter { bytes[$0] != letters[$0] }
    guard changes.count == 2, changes[1] == changes[0] + 1 else { return false }
    let i = changes[0]
    return bytes[i] == bytes[i + 1] && letters[i] == letters[i + 1] && neighbor(bytes[i], letters[i])
  }

  // A missed space and one nearby slip are cheaper than three slips.
  // This competing reading only blocks an edit, never inserts a space.
  private static func plausibleSplit(_ input: [UInt8], frequency: ([UInt8]) -> Int?) -> Bool {
    func common(_ part: [UInt8]) -> Bool { (frequency(part) ?? 0) >= 140 }
    func nearby(_ part: [UInt8]) -> Bool {
      if common(part) { return true }
      var trial = part
      for i in part.indices {
        for key in neighbors[part[i]] ?? [] {
          trial[i] = key
          if common(trial) { return true }
        }
        trial[i] = part[i]
      }
      return false
    }
    for i in 2...(input.count - 2) {
      let left = Array(input[..<i])
      for j in i...i + 1 where j + 2 <= input.count && (j == i || "bn".utf8.contains(input[i])) {
        let right = Array(input[j...])
        if (common(left) && nearby(right)) || (common(right) && nearby(left)) { return true }
      }
    }
    return false
  }

  // Noisy-channel fallback for words the nearer searches couldn't resolve.
  // Only consider same-length candidates with three neighboring taps.
  // A closer match, even one that changes the initial, blocks this pass.
  private func spatialMatch(
    _ input: [UInt8], candidates: SpellingCandidates, before: Substring,
    frequency: ([UInt8]) -> Int?
  ) -> (word: String, confident: Bool)? {
    guard !candidates.scores.isEmpty else { return nil }
    let prior = Self.precedingWord(before).map(EnglishData.continuations) ?? []
    var picks = SpellingCandidates()
    for (word, base) in candidates.scores {
      var score = base
      if prior.contains(word) { score += 16 }
      var dx = 0.0, dy = 0.0, energy = 0.0
      var learned = 0, misses = 0
      for (expected, hit) in zip(word.utf8, input) where expected != hit {
        misses += 1
        guard let a = Self.grid[expected], let b = Self.grid[hit] else { return nil }
        let x = b.x - a.x, y = b.y - a.y
        dx += x
        dy += y
        energy += x * x + y * y
        if keyBias.contains(String(decoding: [expected, hit], as: UTF8.self)) { learned += 1 }
      }
      // Squared key distances after fitting a common offset, regularized
      // by two centered taps. Mixing rows is fine when the offsets agree.
      guard misses == 3 else { return nil }
      let cost = energy - (dx * dx + dy * dy) / Double(misses + 2)
      // Relative to three independent one-key misses, in the lexicon's
      // log-frequency units. Limit how far personal evidence can tip it.
      score += Int((12 * (Double(misses) - cost)).rounded()) + 6 * min(learned, 2)
      picks.consider(word, score: score)
    }
    let ranked = picks.ranked
    guard let winner = ranked.winner(minimum: 135, lead: 1) else { return nil }
    let confident = winner.key.utf8.first == input.first && winner.value >= 150
      && ranked.margin >= 48 && !Self.plausibleSplit(input, frequency: frequency)
    return (winner.key, confident)
  }

  private static let right = Dictionary(
    uniqueKeysWithValues: ["qwertyuiop", "asdfghjkl", "zxcvbnm"].flatMap {
      Array(zip($0.utf8, $0.utf8.dropFirst()))
    })
  private static let left = Dictionary(uniqueKeysWithValues: right.map { ($0.value, $0.key) })

  private static func rowShift(_ bytes: [UInt8], to expected: [UInt8]) -> [Int]? {
    guard expected.count == bytes.count else { return nil }
    let changes = bytes.indices.filter { bytes[$0] != expected[$0] }
    guard changes.count == 3,
      [left, right].contains(where: { row in
        changes.allSatisfy { row[bytes[$0]] == expected[$0] }
      })
    else { return nil }
    return changes
  }

  // Filter the same three-slip candidates used by the spatial scorer. A
  // learned shift can change the first key, but must identify just one word.
  private func learnedShift(
    _ bytes: [UInt8], candidates: SpellingCandidates, frequency: ([UInt8]) -> Int?
  ) -> String? {
    guard (5...12).contains(bytes.count), !keyBias.isEmpty else { return nil }
    var matches = SpellingCandidates()
    for word in candidates.scores.keys {
      let expected = Array(word.utf8)
      guard let changes = Self.rowShift(bytes, to: expected) else { continue }
      let learned = changes.filter {
        keyBias.contains(String(decoding: [expected[$0], bytes[$0]], as: UTF8.self))
      }
      if bytes.count == 5 {
        // Two occurrences of the same mistyped letter must both shift.
        guard learned.contains(where: { i in
          let hits = bytes.indices.filter { bytes[$0] == bytes[i] }
          return hits.count == 2 && hits.allSatisfy(changes.contains)
        }) else { continue }
      } else {
        // Require three consecutive slips and two distinct learned pairs.
        guard changes[2] == changes[0] + 2, Set(learned.map { bytes[$0] }).count >= 2 else { continue }
      }
      guard let score = frequency(expected), score >= (bytes.count == 5 ? 125 : 100) else { continue }
      matches.consider(word, score: score)
    }
    return matches.ranked.unique?.key
  }

  // A strong one-edit deletion preempts the full search. Only challenge
  // it with two internal shifts when the discarded tap looks out of place.
  private func shiftInsteadOfDeletion(
    _ bytes: [UInt8], deletion: SpellingRanking.Candidate, frequency: ([UInt8]) -> Int?
  ) -> String? {
    guard (6...12).contains(bytes.count), !keyBias.isEmpty else { return nil }
    let j = zip(bytes, deletion.key.utf8).prefix(while: { $0 == $1 }).count
    guard j > 0, j < bytes.count - 1,
      !Self.neighbor(bytes[j], bytes[j - 1]), !Self.neighbor(bytes[j], bytes[j + 1])
    else { return nil }
    var matches = SpellingCandidates()
    for row in [Self.left, Self.right] {
      guard let b = row[bytes[j]] else { continue }
      let learned = keyBias.contains(String(decoding: [b, bytes[j]], as: UTF8.self))
      for i in 1..<(bytes.count - 1) where i != j {
        guard let a = row[bytes[i]],
          learned || keyBias.contains(String(decoding: [a, bytes[i]], as: UTF8.self))
        else { continue }
        var trial = bytes
        trial[i] = a
        trial[j] = b
        guard let score = frequency(trial), score >= max(100, deletion.value) else { continue }
        matches.consider(String(decoding: trial, as: UTF8.self), score: score)
      }
    }
    return matches.ranked.unique?.key
  }

  // A learned substitution and a missing space. Keep the initial and
  // second word intact. A short head needs a frequent function word
  // and an independently recognizable long tail.
  private func shiftedSplit(_ bytes: [UInt8], frequency: ([UInt8]) -> Int?) -> String? {
    guard (7...12).contains(bytes.count), !keyBias.isEmpty else { return nil }
    var matches = Set<String>()
    for n in [bytes.count - 2, 3] {
      let head = Array(bytes.prefix(n)), tail = Array(bytes.dropFirst(n))
      let ending = String(decoding: tail, as: UTF8.self)
      if n == 3 {
        guard (frequency(head) ?? 0) < 100, (frequency(tail) ?? 0) >= 125 else { continue }
      } else if frequency(head) != nil { continue }
      for code in keyBias {
        guard let want = code.utf8.first, let hit = code.utf8.last, Self.neighbor(want, hit)
        else { continue }
        for i in 1..<head.count where head[i] == hit {
          var trial = head
          trial[i] = want
          guard (frequency(trial) ?? 0) >= (n == 3 ? 180 : 135) else { continue }
          let word = String(decoding: trial, as: UTF8.self)
          if n == 3 {
            guard Self.phraseStarts.contains(word), frequency(trial + tail) == nil else { continue }
          } else if !EnglishData.continuations(word).prefix(3).contains(ending) { continue }
          matches.insert(word + " " + ending)
        }
      }
    }
    return matches.count == 1 ? matches.first : nil
  }

  // Look for a missed Space or a bottom-row key in its place. Require a
  // local word pair or a familiar beginning and a common second word.
  private static let phraseStarts: Set<String> = [
    "it", "he", "we", "in", "at", "on", "or", "if", "do", "my", "to", "of", "is", "as", "so",
    "the", "and", "but", "for", "can", "how", "you", "was", "are", "not", "have", "this", "that",
    "just", "what", "with", "from", "when", "like", "your", "will", "would", "there", "they",
  ]
  // Consider a learned boundary before a weak single-word alternative.
  // A three-word split requires two independent predicted word pairs.
  // Never look up the test prompt or alter the underlying touch geometry.
  private func learnedSplit(_ bytes: [UInt8], frequency: ([UInt8]) -> Int?) -> String? {
    guard (5...20).contains(bytes.count), keyBias.contains(" n") || keyBias.contains(" b")
    else { return nil }
    let gaps = bytes.indices.filter { i in
      guard i > 0, i + 2 < bytes.count else { return false }
      switch bytes[i] {
      case 110: return keyBias.contains(" n")
      case 98: return keyBias.contains(" b")
      default: return false
      }
    }
    var matches = Set<String>()
    for i in gaps {
      let first = String(decoding: bytes[..<i], as: UTF8.self)
      guard first == "i" || Self.phraseStarts.contains(first) else { continue }
      let prefix = first == "i" ? "I" : first
      let following = EnglishData.followers(first)
      let tail = Array(bytes[(i + 1)...])
      let second = String(decoding: tail, as: UTF8.self)
      let past = first == "i" && tail.count >= 4 && second.hasSuffix("ed")
        && (frequency(tail) ?? 0) >= 135
      // A learned Space slip can also look like "in" before an adverb.
      // Preserve "in" before nouns, including shorter words ending in ly.
      let adverb = first == "i" && tail.count >= 7 && second.hasSuffix("ly")
        && (frequency(tail) ?? 0) >= 120
      if past || adverb || following.contains(second) {
        matches.insert(prefix + " " + second)
      }
      for j in gaps where j >= i + 3 {
        let middle = String(decoding: bytes[(i + 1)..<j], as: UTF8.self)
        guard following.contains(middle) else { continue }
        let last = String(decoding: bytes[(j + 1)...], as: UTF8.self)
        if EnglishData.followers(middle).contains(last) {
          matches.insert(prefix + " " + middle + " " + last)
        }
      }
    }
    return matches.count == 1 ? matches.first : nil
  }

  // A determiner supports a noun followed by a short function word.
  // Two identical stray keys at both boundaries provide independent
  // evidence even on a layout with no personal key patterns.
  private static let determiners: Set<String> = [
    "a", "an", "the", "this", "that", "my", "your", "his", "her", "our", "their", "its",
  ]
  private static let nounTails: Set<String> = ["is", "of", "in", "on", "at", "to", "by"]
  private static func nounPhrase(
    _ bytes: [UInt8], before: Substring, frequency: ([UInt8]) -> Int?
  ) -> String? {
    let tail = String(decoding: bytes.suffix(2), as: UTF8.self)
    guard nounTails.contains(tail) else { return nil }
    let head = bytes.dropLast(2)
    func supported(_ part: ArraySlice<UInt8>, limit: Int) -> String? {
      guard part.count >= 3, (frequency(Array(part)) ?? 0) >= 125 else { return nil }
      let word = String(decoding: part, as: UTF8.self)
      guard EnglishData.continuations(word).prefix(limit).contains(tail) else { return nil }
      return word + " " + tail
    }
    // Locative endings also occur in intact words. Require both slips there.
    if ["is", "of", "to"].contains(tail),
      let previous = precedingWord(before), determiners.contains(previous),
      let pair = supported(head, limit: 4)
    {
      return pair
    }
    guard let key = head.last, "bn".utf8.contains(key) else { return nil }
    for i in head.indices where head[i] == key && i + 5 <= head.count {
      let first = String(decoding: head[..<i], as: UTF8.self)
      if determiners.contains(first), let pair = supported(head[(i + 1)...].dropLast(), limit: 12) {
        return first + " " + pair
      }
    }
    return nil
  }

  // A short join is often one edit away from a real word. Keep an
  // alternative for the strip, and require two common words and a strong
  // corpus prediction to commit a split ahead of weak spelling guesses.
  private static func shortJoin(
    _ bytes: [UInt8], before: Substring, strongest: Int, frequency: ([UInt8]) -> Int?
  ) -> (phrase: String, strong: Bool, opensPhrase: Bool)? {
    guard (4...5).contains(bytes.count) else { return nil }
    var match: (String, Bool, Bool)?
    var competingBoundary = false
    for i in 2...(bytes.count - 2) {
      let head = Array(bytes[..<i]), tail = Array(bytes[i...])
      guard let x = frequency(head), let y = frequency(tail), min(x, y) >= 135 else { continue }
      let a = String(decoding: head, as: UTF8.self), b = String(decoding: tail, as: UTF8.self)
      let phrase = a + " " + b
      let rank = EnglishData.continuations(a).prefix(8).firstIndex(of: b)
      // A pair that reliably opens a longer expression can fall outside
      // the top continuations. Require an unambiguous 3+2 boundary and
      // let the spelling search finish before committing it.
      let opensPhrase = i == 3 && !competingBoundary && strongest < 65
        && EnglishData.phraseStarts.contains(phrase)
      competingBoundary = true
      guard let rank else {
        if opensPhrase { match = (phrase, false, true) }
        continue
      }
      guard match == nil else { return nil }
      let predicted = strongest < 100 && min(x, y) >= 180 && precedingWord(before).map {
        EnglishData.continuations($0).first == a
      } == true
      let strong = strongest < 65 && rank < 3 && x >= (i == 2 ? 190 : 150) && y >= 150
      match = (phrase, predicted || strong, opensPhrase)
    }
    return match
  }

  private static func splitPhrase(_ bytes: [UInt8], frequency: ([UInt8]) -> Int?) -> String? {
    guard (6...20).contains(bytes.count) else { return nil }
    var matches = Set<String>()
    // Two-letter endings need stronger evidence than ordinary splits.
    // Check a common inflected verb and its stem for the same particle.
    if bytes.count >= 7 {
      let head = String(decoding: bytes.dropLast(2), as: UTF8.self)
      let ending = String(decoding: bytes.suffix(2), as: UTF8.self)
      if head.hasSuffix("ing"), (frequency(Array(head.utf8)) ?? 0) >= 110 {
        let stem = String(head.dropLast(3))
        if [head, stem, stem + "e"].contains(where: { EnglishData.followers($0).contains(ending) }) {
          matches.insert(head + " " + ending)
        }
      }
    }
    for i in 2...(bytes.count - 3) {
      let first = String(decoding: bytes[..<i], as: UTF8.self)
      let followers = EnglishData.followers(first)
      let anchor = phraseStarts.contains(first)
      guard anchor || !followers.isEmpty else { continue }
      for j in i...i + 1 {
        if j != i && !"cvbnm".utf8.contains(bytes[i]) { continue }
        let suffix = Array(bytes[j...])
        guard suffix.count >= 3 else { continue }
        let second = String(decoding: suffix, as: UTF8.self)
        // Short parts make accidental splits common. Require stronger
        // evidence for a three-letter suffix after a stray key.
        let threshold = suffix.count >= 4 ? 115 : 155
        if followers.contains(second)
          || (anchor && (suffix.count >= 4 || j != i) && (frequency(suffix) ?? 0) >= threshold)
        {
          matches.insert(first + " " + second)
          continue
        }
        // A strongly predicted pair can repair a short, neighboring-key
        // slip. For less predictable phrases require a long common word.
        for word in followers where j != i && word.utf8.count == suffix.count {
          let diff = zip(suffix, word.utf8).filter { $0 != $1 }
          if diff.count == 1 && neighbor(diff[0].0, diff[0].1) {
            matches.insert(first + " " + word)
          }
        }
        if anchor && suffix.count >= 6 && frequency(suffix) == nil {
          var candidate = suffix
          for k in 1..<suffix.count {
            for letter: UInt8 in 97...122 where letter != suffix[k] {
              candidate[k] = letter
              if (frequency(candidate) ?? 0) >= 125 {
                matches.insert(first + " " + String(decoding: candidate, as: UTF8.self))
              }
            }
            candidate[k] = suffix[k]
          }
        }
      }
    }
    return matches.count == 1 ? matches.first : nil
  }

  // The keys just above Space can join two familiar words that rarely
  // occur together. Require intact words and a single possible boundary.
  // Only try this after ordinary spelling and predicted splits fail.
  private func spaceSlip(
    _ bytes: [UInt8], before: Substring, frequency: ([UInt8]) -> Int?
  ) -> (automatic: String?, options: [String])? {
    guard (6...20).contains(bytes.count) else { return nil }
    var match: (String?, [String])?
    for i in 3..<(bytes.count - 2) where "bn".utf8.contains(bytes[i]) {
      let left = Array(bytes[..<i]), right = Array(bytes[(i + 1)...])
      guard let a = frequency(left), let b = frequency(right),
        min(a, b) >= 115, max(a, b) >= 135 else { continue }
      if bytes.count < 8 || right.count == 2 {
        guard right.count == 2, a >= 150, b >= 170 else { continue }
        // A short tail gives little evidence. Keep B/N if a single
        // neighboring slip at the boundary could produce a common word.
        for j in [i - 1, i] {
          var trial = bytes
          for letter in Self.neighbors[bytes[j]] ?? [] {
            trial[j] = letter
            let part = j == i ? Array(trial[i...]) : Array(trial[...i])
            if (frequency(part) ?? 0) >= 150 { return nil }
          }
        }
      }
      // If the key belongs to either word, two readings compete (e.g.
      // "you bring" and "you ring"). Do not discard a real letter.
      guard (frequency(Array(bytes[...i])) ?? 0) < 100,
        (frequency(Array(bytes[i...])) ?? 0) < 100 else { return nil }
      let joined = left + right
      let compound = String(decoding: joined, as: UTF8.self)
      guard match == nil, names[compound] == nil else { return nil }
      let pair = String(decoding: left, as: UTF8.self) + " " + String(decoding: right, as: UTF8.self)
      // A rare compound could also be a single word with an extra tap.
      // Only split it in a noun phrase, keeping the compound as a choice.
      if frequency(joined) != nil {
        guard let prior = Self.precedingWord(before), Self.determiners.contains(prior)
        else { return nil }
        match = (pair, [pair, compound])
      } else {
        match = (pair, [pair])
      }
    }
    return match
  }

  // Consider a missed space plus a slip only when the preceding word
  // predicts the first half. Keep one side intact and reject ambiguous cuts.
  private func joined(
    _ bytes: [UInt8], after previous: String, strongest: Int, frequency: ([UInt8]) -> Int?
  ) -> String? {
    var choice: String?
    for (rank, head) in EnglishData.continuations(previous).enumerated() {
      let n = head.utf8.count
      guard n >= 2, n + 3 <= bytes.count, head.utf8.first == bytes.first,
        head.utf8.allSatisfy({ (97...122).contains($0) })
      else { continue }
      let start = bytes.prefix(n), tail = Array(bytes.dropFirst(n))
      let endings = EnglishData.continuations(head)
      var candidates = Set<String>()
      if start.elementsEqual(head.utf8) {
        for word in endings where word.utf8.count == tail.count && word.utf8.first == tail.first {
          let slips = zip(word.utf8, tail).filter { $0 != $1 }
          guard slips.isEmpty || (slips.count == 1 && Self.neighbor(slips[0].0, slips[0].1))
          else { continue }
          // Displacing a credible single word needs support for both
          // halves and the highest-ranked continuation of the prior word.
          if strongest >= 65 {
            guard rank == 0, n >= 3, (frequency(Array(head.utf8)) ?? 0) > strongest + 20,
              (frequency(Array(word.utf8)) ?? 0) > strongest + 20
            else { continue }
          }
          candidates.insert(word)
        }
        if strongest < 65 && rank == 0 && (frequency(tail) ?? 0) >= 135 {
          candidates.insert(String(decoding: tail, as: UTF8.self))
        }
        // Only drop a learned Space slip if no predicted word fits the
        // entire tail. For instance, "you need" should beat "you red".
        if candidates.isEmpty, strongest < 65, rank == 0, tail.count >= 4,
          "bn".utf8.contains(tail[0]), keyBias.contains(" " + String(decoding: tail.prefix(1), as: UTF8.self)),
          frequency(tail) == nil, (frequency(Array(tail.dropFirst())) ?? 0) >= 135
        {
          candidates.insert(String(decoding: tail.dropFirst(), as: UTF8.self))
        }
      } else if strongest < 65 && rank == 0 && (frequency(tail) ?? 0) >= 135 {
        let slips = zip(head.utf8, start).filter { $0 != $1 }
        if slips.count == 1, Self.neighbor(slips[0].0, slips[0].1),
          keyBias.contains(String(decoding: [slips[0].0, slips[0].1], as: UTF8.self))
        {
          candidates.insert(String(decoding: tail, as: UTF8.self))
        }
      }
      for word in candidates {
        guard choice == nil else { return nil }
        choice = head + " " + word
      }
    }
    return choice
  }

  // Last resort for an unknown token with no spelling candidates. Require
  // an intact word on one side and independent context for the other.
  private func joinedSlip(
    _ bytes: [UInt8], before: Substring, frequency: ([UInt8]) -> Int?
  ) -> String? {
    guard (5...12).contains(bytes.count) else { return nil }
    let previous = Self.precedingWord(before)
    var matches = Set<String>()
    // Require the full two-word history for very short endings. "Ran out"
    // and "find out" need different evidence for what comes next.
    let first = String(decoding: bytes.dropLast(2), as: UTF8.self)
    if let previous, let ending = EnglishData.strongEnding(previous, first),
      ending.utf8.count == 2, names[first + ending] == nil,
      frequency(Array((first + ending).utf8)) == nil
    {
      let slips = zip(ending.utf8, bytes.suffix(2)).filter { $0 != $1 }
      if slips.count == 1, Self.neighbor(slips[0].0, slips[0].1) {
        matches.insert(first + " " + ending)
      }
    }
    // Keep the ending exactly as typed. A B/N at the boundary can
    // stand for Space only if it cannot belong to either component.
    let predictions = previous.map(EnglishData.continuations) ?? []
    for i in 3...6 where i + 4 <= bytes.count {
      let left = Array(bytes[..<i])
      guard (frequency(left) ?? 0) < 100 else { continue }
      // The following word may support a different repair than the
      // preceding word. Check rivals even if the initial would change.
      let rivals = predictions.filter { option in
        guard option.utf8.count == i else { return false }
        let edits = zip(option.utf8, left).filter { $0 != $1 }
        return edits.count == 1 && Self.neighbor(edits[0].0, edits[0].1)
      }
      for j in i...i + 1 where bytes.count - j >= 3 {
        // For a short suffix, require a learned Space slip and a highly
        // ranked continuation of the repaired word.
        let short = bytes.count - j == 3
        if short && (j == i || !keyBias.contains(String(decoding: [32, bytes[i]], as: UTF8.self))) {
          continue
        }
        if j == i {
          // Avoid competing readings such as "known" vs "know" or
          // "band" vs "and" with an accidental B at the split.
          if "bn".utf8.contains(bytes[i - 1]) { continue }
          if "bn".utf8.contains(bytes[i]), (frequency(Array(bytes[(i + 1)...])) ?? 0) >= 100 {
            continue
          }
        } else {
          guard "bn".utf8.contains(bytes[i]), (frequency(Array(bytes[..<j])) ?? 0) < 100,
            (frequency(Array(bytes[i...])) ?? 0) < 100 else { continue }
        }
        let right = Array(bytes[j...])
        guard (frequency(right) ?? 0) >= (short ? 170 : 125) else { continue }
        let tail = String(decoding: right, as: UTF8.self)
        for k in (short ? 0 : 1)..<i {
          var trial = left
          for letter in Self.neighbors[left[k]] ?? [] {
            trial[k] = letter
            guard (frequency(trial) ?? 0) >= (short ? 100 : 150) else { continue }
            let head = String(decoding: trial, as: UTF8.self)
            let follows = EnglishData.continuations(head)
            let supported = short ? follows.prefix(3).contains(tail)
              : head == predictions.first || follows.contains(tail)
            guard supported, rivals.allSatisfy({ $0 == head }),
              frequency(trial + right) == nil, names[head + tail] == nil else { continue }
            // A different initial is evidence against this reading only.
            if k == 0 { return nil }
            matches.insert(head + " " + tail)
          }
        }
      }
    }
    return matches.count == 1 ? matches.first : nil
  }

  // Only the keyboard can vouch for both words. Never expand a possessive
  // by itself, a personal spelling, or "nit" in isolation.
  func contraction(_ pair: String) -> String? {
    guard names["its"] == nil, names["nit"] == nil, names["not"] == nil else { return nil }
    switch pair {
    case "its nit", "its not": return "it's not"
    case "Its nit", "Its not": return "It's not"
    default: return nil
    }
  }

  // Two letters alone provide little evidence. Require both preceding
  // words to predict a strong ending, and keep the initial intact.
  private static func shortEnding(_ bytes: [UInt8], before: Substring) -> String? {
    let words = previousWords(before)
    guard words.count == 2, let first = words.first, let second = words.last,
      let ending = EnglishData.strongEnding(first.lowercased(), second.lowercased()),
      ending.utf8.count == 2, ending.utf8.first == bytes[0],
      let last = ending.utf8.last, last != bytes[1], neighbor(last, bytes[1])
    else { return nil }
    return ending
  }

  // A pair of hits to the same side of the intended keys can hide a
  // frequent short word. Require both the corpus and a learned key pair.
  private func shortShift(
    _ bytes: [UInt8], after previous: String,
    frequency: ([UInt8]) -> Int?
  ) -> String? {
    var match: String?
    for word in EnglishData.continuations(previous).prefix(2) {
      let letters = Array(word.utf8)
      guard letters.count == 3, letters.last == bytes.last,
        (frequency(letters) ?? 0) >= 180 else { continue }
      for row in [Self.left, Self.right] where row[bytes[0]] == letters[0]
        && row[bytes[1]] == letters[1]
      {
        if (0...1).contains(where: {
          keyBias.contains(String(decoding: [letters[$0], bytes[$0]], as: UTF8.self))
        }) {
          guard match == nil else { return nil }
          match = word
        }
      }
    }
    return match
  }

  // Keep the first key. Two nearby substitutions on a short word need
  // a strong prediction, one learned miss and no competing prediction.
  private func predictedSlips(
    _ bytes: [UInt8], after previous: String, strongest: Int, frequency: ([UInt8]) -> Int?
  ) -> String? {
    var match: String?
    for word in EnglishData.continuations(previous).prefix(3) {
      guard word.utf8.count == bytes.count, word.utf8.first == bytes.first,
        let score = frequency(Array(word.utf8)), score >= 135, score >= strongest + 40
      else { continue }
      let aligned = zip(word.utf8, bytes)
      let slips = aligned.filter { $0 != $1 }
      guard slips.count == 2, slips.allSatisfy({ Self.neighbor($0.0, $0.1) }),
        slips.contains(where: { keyBias.contains(String(decoding: [$0.0, $0.1], as: UTF8.self)) }),
        Self.pairedSlip(bytes, first: aligned.prefix(while: { $0 == $1 }).count,
          frequency: frequency)?.word == word
      else { continue }
      guard match == nil else { return nil }
      match = word
    }
    return match
  }

  // A nearby extra tap is plausible. Only reconsider a distant deletion
  // when the corpus supports the four-letter word over its shorter rival.
  private func keepFour(
    _ bytes: [UInt8], ranked: [SpellingRanking.Candidate], before: Substring, ordinary: Bool
  ) -> (String, String)? {
    guard ranked.count >= 2 else { return nil }
    let top = ranked[0], next = ranked[1]
    let (full, shorter) = top.key.utf8.count == 4 ? (top, next) : (next, top)
    guard shorter.key.utf8.count == 3, full.key.utf8.count == 4, full.value >= 145,
      full.value >= shorter.value - 12, full.value >= (ranked.dropFirst(2).first?.value ?? 0) + 15
    else { return nil }
    let cut = zip(bytes, shorter.key.utf8).prefix(while: { $0 == $1 }).count
    let slips = zip(full.key.utf8, bytes).filter { $0 != $1 }
    guard cut > 0, !Self.neighbor(bytes[cut], bytes[cut - 1]),
      cut == 3 || !Self.neighbor(bytes[cut], bytes[cut + 1]), slips.count == 1
    else { return nil }
    let (expected, hit) = slips[0]
    let context: String
    if Conventions.upper(String(before.suffix(128)), mode: .sentences) {
      // At a sentence opening, require an intact prefix and a final
      // tap exactly one place to the side.
      guard cut < 3, full.key.utf8.last != bytes.last,
        Self.left[hit] == expected || Self.right[hit] == expected else { return nil }
      context = "<s>"
    } else {
      guard ordinary, full.value > shorter.value,
        keyBias.contains(String(decoding: [expected, hit], as: UTF8.self)),
        let previous = Self.precedingWord(before) else { return nil }
      context = previous
    }
    guard EnglishData.favors(full.key, over: shorter.key, after: context) else { return nil }
    return (full.key, shorter.key)
  }

  // These short slips can also be abbreviations. Offer the correction but
  // require strong local context to apply it. Never replace the prior text.
  private func shortOption(_ typed: String, before: Substring) -> (String?, [String])? {
    guard typed == "yoy" || typed == "uo" else { return nil }
    let word = typed == "yoy" ? "you" : "up"
    let previous = Self.previousWords(before)
    guard let last = previous.last?.lowercased() else { return (nil, [word]) }
    let likely: Bool
    if word == "up", last == "it", previous.count == 2 {
      // A particle can follow an object, as in "wrap it up".
      likely = EnglishData.followers(previous[previous.startIndex].lowercased()).prefix(3)
        .contains(word)
    } else {
      let followers = EnglishData.followers(last)
      likely = followers.first == word
        || (word == "up" && followers.prefix(keyBias.contains("po") ? 8 : 3).contains(word))
    }
    return (likely ? word : nil, [word])
  }

  // Personal taps must never turn an ordinary dictionary entry into a
  // mistake. Require both strong language evidence and a neighboring key.
  private func contextualEdit(
    _ typed: String, before: Substring, known: Bool, single: SpellingCandidates
  ) -> String? {
    guard before.last == " ", let model = EnglishContext.bundled else { return nil }
    var history = [String]()
    for part in Self.previousWords(before).reversed() {
      let token = part.hasSuffix(",") ? part.dropLast() : part
      guard !token.isEmpty, token.allSatisfy({ $0.isASCII && $0.isLetter }) else { break }
      history.insert(token.lowercased(), at: 0)
      if token != part { break }
    }
    guard let best = model.contextualEdit(typed, history: history, known: known, edits: single),
      names[best] == nil || names[best] == best,
      (!known || best.first == typed.first),
      best.count == typed.count || (known && best.count == typed.count + 1)
    else { return nil }
    if best.count == typed.count {
      guard zip(best.utf8, typed.utf8).allSatisfy({ $0 == $1 || Self.neighbor($0, $1) })
      else { return nil }
    }
    return best
  }

  // Consult the full model only after ordinary spelling declined to commit.
  // Deletions and swaps compete for the lead but cannot win this fallback.
  private func contextual(
    _ typed: String, before: Substring, in table: SwipeLexicon.Tables,
    single: SpellingCandidates, spatial: SpellingCandidates? = nil, options: [String],
    following: String? = nil
  ) -> (String?, [String])? {
    let unchanged: (String?, [String])? = options.isEmpty ? nil : (nil, options)
    let bytes = Array(typed.utf8)
    guard (2...5).contains(bytes.count), typed == typed.lowercased(),
      before.last?.isWhitespace == true, !options.contains(where: { $0.contains(" ") }),
      let model = EnglishContext.bundled else { return unchanged }
    var previous = [String]()
    for part in Self.previousWords(before).reversed() {
      let word = part.lowercased().replacingOccurrences(of: "’", with: "'")
      guard word.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "'") }) else { break }
      previous.insert(word, at: 0)
    }
    guard !previous.isEmpty else { return unchanged }
    var pool = Set(single.scores.keys)
    if bytes.count >= 3 {
      let neighbors = spatial ?? SpellingSearch.find(bytes, in: table, distance: .three).spatial
      guard !neighbors.scores.isEmpty else { return unchanged }
      pool.formUnion(neighbors.scores.keys)
    }
    guard let pick = model.pick(typed, previous: previous, candidates: pool, following: following),
      pick.word.utf8.count == bytes.count, names[pick.word] == nil,
      zip(bytes, pick.word.utf8).allSatisfy({ $0 == $1 || Self.neighbor($0, $1) }),
      let frequency = table.spellingFrequency(of: Array(pick.word.utf8)), frequency >= 125
    else { return unchanged }
    if following != nil {
      // Ordinary-looking spellings and possible initials stay tappable.
      // Treat y as a possible vowel when reconsidering a previous word.
      let cluster = typed.split(whereSeparator: { "aeiouy".contains($0) }).contains { $0.count >= 3 }
      let unusual = cluster && frequency >= 140 && EnglishData.hasUnusualPair(bytes)
      return (pick.confident && (bytes.count == 2 || unusual) ? pick.word : nil, [pick.word])
    }
    if bytes.count == 2 {
      guard pick.confident, options.contains(pick.word) else { return unchanged }
      return (pick.word, options)
    }
    // Uncommon spellings are fragile. Require an intact first key and
    // an unlikely run of consonants before replacing a multi-key miss.
    let clustered = typed.split(whereSeparator: { "aeiou".contains($0) }).contains { $0.count >= 3 }
    let apply = pick.confident && clustered && EnglishData.hasUnusualPair(bytes)
      && bytes.first == pick.word.utf8.first
      && frequency >= 150 && (bytes.count == 3 || bytes.last == pick.word.utf8.last)
    // A speculative choice must not crowd a closer same-length spelling
    // out of the three slots. Prefer it over guesses that drop a letter.
    if !apply && options.contains(where: { $0.utf8.count == bytes.count }) {
      return (nil, options.contains(pick.word) ? options : options + [pick.word])
    }
    return (apply ? pick.word : nil, [pick.word] + options.filter { $0 != pick.word })
  }

  // Retain only eligibility for an unresolved typo across one space.
  // Personal spellings and intact English words are never reconsidered.
  func canReview(_ word: String) -> Bool {
    guard (2...5).contains(word.utf8.count), word.utf8.allSatisfy({ (97...122).contains($0) }),
      names[word] == nil, EnglishContext.bundled != nil else { return false }
    return decoder.lexicon.withTables { $0.spellingFrequency(of: Array(word.utf8)) == nil }
  }

  func review(_ prior: Substring, size: Int, following: String)
    -> (word: String, automatic: Bool)?
  {
    let isPronounI = following == "I"
    let nextLower = isPronounI ? "i" : following
    guard (2...5).contains(size), prior.last == " ", prior.count > size + 1,
      isPronounI
        || ((2...8).contains(following.utf8.count)
          && following.utf8.allSatisfy({ (97...122).contains($0) })),
      names[nextLower] == nil else { return nil }
    let before = prior.dropLast(size + 1)
    let word = String(prior.dropLast().suffix(size))
    guard before.last == " ", canReview(word) else { return nil }
    return decoder.lexicon.withTables { table -> (String, Bool)? in
      guard isPronounI || table.spellingFrequency(of: Array(nextLower.utf8)) != nil else { return nil }
      let single = SpellingSearch.singleEdit(Array(word.utf8), in: table, keyBias: keyBias)
      guard let result = contextual(word, before: before, in: table, single: single, options: [],
        following: nextLower), let fix = result.1.first else { return nil }
      return (fix, result.0 != nil)
    }
  }

  // Keep mapped tables scoped to the call. Never copy the dictionary or
  // give a practice experiment a reference to the live typing controller.
  func withPracticeLexicon<T>(_ body: (SwipeLexicon.Tables, [String: String]) -> T) -> T {
    decoder.lexicon.withTables { body($0, names) }
  }

  func weekdayCapitalize(_ word: String) -> String {
    days.contains(word) ? word.capitalized : word
  }

  func savedName(for lower: String) -> String? {
    names[lower]
  }

  func isCommonDictionaryWord(_ word: String, minFrequency: Int = 120) -> Bool {
    guard (3...22).contains(word.utf8.count), word.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 }) else {
      return false
    }
    return decoder.lexicon.withTables { table in
      (table.spellingFrequency(of: Array(word.utf8)) ?? 0) >= minFrequency
    }
  }

  // Returns true when `word` is already in the bundled English lexicon or curated
  // contraction/typo map, so personal learning only retains genuine OOV words.
  // All-caps acronyms (e.g. ZFS, JMAP, API) are preserved as personal tokens.
  func isDictionaryWord(_ word: String) -> Bool {
    if word.count >= 2 && word == word.uppercased() { return false }
    let lower = word.lowercased()
    guard (1...26).contains(lower.utf8.count),
      lower.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 })
    else { return false }
    if Self.usual[lower] != nil || Self.weekdays.contains(lower) { return true }
    let bytes = Array(lower.utf8)
    let freq = decoder.lexicon.withTables { $0.spellingFrequency(of: bytes) ?? 0 }
    if freq >= 55 { return true }
    if freq > 0, let ctx = EnglishContext.bundled, ctx.unigramLogCount(lower) != nil {
      return true
    }
    return false
  }

  func personalNameRepair(_ typed: String, automaticInitial: Bool) -> String? {
    guard !explicitNames.isEmpty else { return nil }
    let lower = typed.lowercased()
    guard (5...22).contains(lower.utf8.count), lower.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 }),
      names[lower] == nil, typed == lower || automaticInitial
    else { return nil }
    let bytes = Array(lower.utf8)
    return decoder.lexicon.withTables { table in
      guard table.spellingFrequency(of: bytes) == nil else { return nil }
      if let joined = joinedName(bytes, frequency: { table.spellingFrequency(of: $0) }) {
        return joined
      }
      let single = SpellingSearch.singleEdit(bytes, in: table, keyBias: keyBias)
      return nearbyName(bytes, alternatives: single.scores)
    }
  }

  // Shared by the offline benchmark and the two practice simulations.
  // The caller supplies taps alone. No host proxy, learning or field edits.
  func replay(
    _ input: String, autoCap: Bool = true, reviewNext: Bool = true,
    onSplit: ((Int, Int) -> Void)? = nil
  ) -> String {
    var index = 0
    var output = ""
    var token = ""
    var pending = 0
    func commit(_ delimiter: Character? = nil) {
      let size = pending
      pending = 0
      guard !token.isEmpty else { return }
      if output.last.map({ $0.isWhitespace || "([{\"“‘".contains($0) }) ?? true {
        let initial = autoCap && token.first?.isUppercase == true
          && Conventions.upper(output, mode: .sentences)
        if let fix = correction(token, before: output[...], automaticInitial: initial) {
          // Only a direct correction can expand a token. Report the source
          // index so practice never has to guess between repeated words.
          if let onSplit, fix.contains(" ") {
            onSplit(index, fix.split(separator: " ").count)
          }
          output += fix
        } else {
          if size > 0, let fix = review(output[...], size: size, following: token), fix.automatic {
            output.removeLast(size + 1)
            output += fix.word + " "
          } else if reviewNext, delimiter == " ", output.last == " ", canReview(token) {
            pending = token.count
          }
          output += token
        }
      } else {
        output += token
      }
      index += 1
      token = ""
    }
    for char in input {
      if char.isLetter || char.isNumber {
        token.append(char)
      } else if Conventions.commitsWord(char) {
        commit(char)
        output.append(char)
      } else {
        pending = 0
        output += token + String(char)
        token = ""
      }
    }
    commit()
    return output
  }

  // Restrict automatic changes to complete tokens typed on this keyboard.
  func correction(
    _ typed: String, before: Substring = "", capitalizeDays: Bool = false,
    automaticInitial: Bool = false
  ) -> String? {
    let fix = spelling(typed, before: before, automaticInitial: automaticInitial)?.automatic
    if capitalizeDays, days.contains(fix ?? typed) { return (fix ?? typed).capitalized }
    return fix
  }
  private func spelling(
    _ typed: String, before: Substring, automaticInitial: Bool
  ) -> (automatic: String?, options: [String])? {
    if typed == "i" { return ("I", ["I"]) }
    let lower = typed.lowercased()
    guard (2...22).contains(typed.count), typed.allSatisfy({ $0.isASCII && $0.isLetter }),
      typed.dropFirst() == typed.dropFirst().lowercased(), names[lower] == nil
    else { return nil }
    func cased(_ candidate: String) -> String {
      typed.first?.isUppercase == true
        ? candidate.prefix(1).uppercased() + candidate.dropFirst() : candidate
    }
    if let fix = Self.usual[lower] { return (cased(fix), [cased(fix)]) }
    let ordinary = typed == lower || automaticInitial
    if ordinary, let option = shortOption(lower, before: before) {
      if typed == lower, lower.utf8.count == 2, option.0 == nil {
        return decoder.lexicon.withTables { table in
          let bytes = Array(lower.utf8)
          guard table.spellingFrequency(of: bytes) == nil else { return option }
          let single = SpellingSearch.singleEdit(bytes, in: table, keyBias: keyBias)
          return contextual(typed, before: before, in: table, single: single, options: option.1)
        }
      }
      return (option.0.map(cased), option.1.map(cased))
    }
    let bytes = Array(lower.utf8)
    return decoder.lexicon.withTables { table -> (String?, [String])? in
      func frequency(_ spelling: [UInt8]) -> Int? { table.spellingFrequency(of: spelling) }
      if let literal = frequency(bytes) {
        guard typed == lower, (3...12).contains(bytes.count), literal < 110, before.last == " "
        else { return nil }
        let single = SpellingSearch.singleEdit(bytes, in: table, keyBias: [])
        guard let fix = contextualEdit(lower, before: before, known: true, single: single)
        else { return nil }
        return (fix, [fix])
      }
      if bytes.count == 2 {
        guard typed == lower, let word = Self.shortEnding(bytes, before: before) else { return nil }
        return (word, [word])
      }
      if let apos = table.apostropheSpelling(of: bytes),
        Self.isUnambiguousContraction(apos.word, probability: apos.probability)
      {
        let fix = cased(apos.word)
        return (fix, [fix])
      }
      let single = SpellingSearch.singleEdit(bytes, in: table, keyBias: keyBias)
      var distance = 1
      var ranked = single.ranked
      var three: SpellingSearch?
      let strongest = ranked.first?.value ?? 0
      if let name = nearbyName(bytes, alternatives: single.scores) { return (name, [name]) }
      if strongest < 105, let phrase = learnedSplit(bytes, frequency: frequency) {
        return (cased(phrase), [cased(phrase)])
      }
      if bytes.count == 3, typed == lower, strongest < 150, !keyBias.isEmpty,
        let previous = Self.precedingWord(before),
        let shifted = shortShift(bytes, after: previous, frequency: frequency)
      {
        return (shifted, [shifted])
      }
      if typed == lower, (3...4).contains(bytes.count), !keyBias.isEmpty,
        strongest < (bytes.count == 3 ? 150 : 65),
        let previous = Self.precedingWord(before),
        let word = predictedSlips(bytes, after: previous, strongest: strongest, frequency: frequency)
      {
        return (word, [word] + ranked.ordered.prefix(1).map(\.key))
      }
      let join = Self.shortJoin(bytes, before: typed == lower ? before : "",
        strongest: strongest, frequency: frequency)
      if let join, join.strong {
        return (cased(join.phrase), [cased(join.phrase)])
      }
      if typed == lower, (5...12).contains(bytes.count), strongest < 155,
        let prior = Self.precedingWord(before),
        let phrase = joined(bytes, after: prior, strongest: strongest, frequency: frequency)
      {
        return (phrase, [phrase] + ranked.ordered.prefix(1).map(\.key))
      }
      if typed == lower, bytes.count == 4, strongest < 65,
        let pick = Self.pairedSlip(bytes, first: 1, frequency: frequency)
      {
        return contextual(typed, before: before, in: table, single: single, options: [pick.word])
      }
      // Following a modal, a plausible verb can beat an edit that would
      // silently discard the initial. Keep the shorter option available.
      if typed == lower, (5...12).contains(bytes.count),
        let shorter = single.scores[String(lower.dropFirst())], shorter == strongest,
        let last = Self.precedingWord(before),
        ["can", "could", "should", "would", "will", "might", "must"].contains(last),
        let pick = Self.pairedSlip(bytes, first: 0, frequency: frequency),
        pick.score >= 145, pick.score >= strongest + 10
      {
        return (pick.word, [pick.word, String(lower.dropFirst())])
      }
      if ordinary, strongest >= 65, !keyBias.isEmpty,
        let shorter = ranked.first, ranked.margin > 0, shorter.key.utf8.count + 1 == bytes.count,
        let word = shiftInsteadOfDeletion(bytes, deletion: shorter, frequency: frequency)
      {
        return (cased(word), [cased(word), cased(shorter.key)])
      }
      if strongest < 65, bytes.count >= 5 {
        if let phrase = Self.splitPhrase(bytes, frequency: frequency) {
          return (cased(phrase), [cased(phrase)])
        }
        if typed == lower, let phrase = Self.nounPhrase(bytes, before: before, frequency: frequency) {
          return (phrase, [phrase])
        }
        let two = SpellingSearch.find(bytes, in: table, distance: .two)
        ranked = two.edits.ranked
        distance = 2
        if ranked.isEmpty, ordinary, let word = displacedStart(bytes, frequency: frequency) {
          return (cased(word), [cased(word)])
        }
        // The second letter must agree. Retain the established first/last
        // repair and set aside any new five-letter reading until all the
        // other spelling and space repairs have had their chance.
        var shortPair: String?
        if ranked.isEmpty, ordinary || bytes.count == 5,
          let pick = Self.pairedSlip(bytes, first: 0, frequency: frequency),
          pick.word.utf8.dropFirst().first == bytes[1]
        {
          if ordinary, bytes.count > 5 || (pick.word.utf8.last != bytes.last && pick.score >= 150) {
            return (cased(pick.word), [cased(pick.word)])
          }
          if bytes.count == 5, join == nil, pick.score >= 150, pick.unique, single.scores.isEmpty,
            !Self.plausibleSplit(bytes, frequency: frequency)
          {
            shortPair = pick.word
          }
        }
        // Only a repeated, learned slip justifies three edits on a short word.
        let repeated = bytes.count == 5 && ordinary && !keyBias.isEmpty
          && Set(bytes).count < bytes.count
        if ranked.isEmpty && (bytes.count >= 6 || repeated || shortPair != nil) {
          three = SpellingSearch.find(bytes, in: table, distance: .three)
        }
        if ranked.isEmpty, ordinary, !keyBias.isEmpty {
          let split = shiftedSplit(bytes, frequency: frequency)
          let shifted = learnedShift(bytes, candidates: three?.spatial ?? SpellingCandidates(), frequency: frequency)
          if let split, let shifted { return (nil, [cased(split), cased(shifted)]) }
          if let choice = split ?? shifted { return (cased(choice), [cased(choice)]) }
        }
        // A swap can rescue a short token only after the ordinary adjacent
        // search has no candidates. Never displace an existing correction.
        if ranked.isEmpty, ordinary, let match = two.swaps.ranked.unique, match.value >= 155 {
          return (cased(match.key), [cased(match.key)])
        }
        if ranked.isEmpty, ordinary,
          let pair = spaceSlip(bytes, before: before, frequency: frequency)
        {
          if typed == lower { return pair }
          // At an automatic capital, only commit a split when the
          // exact second word is the most likely continuation.
          let parts = pair.automatic?.split(separator: " ") ?? []
          let predicted = parts.count == 2 && pair.options.count == 1
            && EnglishData.continuations(String(parts[0])).first == String(parts[1])
          return (predicted ? pair.automatic.map(cased) : nil, pair.options.map(cased))
        }
        if ranked.isEmpty, bytes.count >= 9 {
          ranked = (three?.edits ?? SpellingCandidates()).ranked
          distance = 3
        }
        if ranked.isEmpty, ordinary,
          let pair = joinedSlip(bytes, before: before, frequency: frequency)
        {
          return (cased(pair), [cased(pair)])
        }
        if ranked.isEmpty, typed.first?.isUppercase == true,
          let pair = joinedName(bytes, frequency: frequency)
        {
          return (pair, [pair])
        }
        if ranked.isEmpty, two.swaps.scores.isEmpty {
          // Three keys shifted together can look like two independent
          // misses in a different word. Require a complete spatial search
          // containing our candidate and no such competing shift.
          if let shortPair, let three, three.spatial.scores[shortPair] != nil,
            !three.spatial.scores.keys.contains(where: { Self.rowShift(bytes, to: Array($0.utf8)) != nil })
          {
            let fix = cased(shortPair)
            return (ordinary ? fix : nil, [fix])
          }
          if let join, join.opensPhrase {
            let fix = cased(join.phrase)
            return (ordinary ? fix : nil, [fix])
          }
        }
      }
      var alternative = join?.phrase
      // No determiner or prediction required to offer an optional split.
      if typed == lower, (6...12).contains(bytes.count), Self.nounTails.contains(String(lower.suffix(2))),
        (frequency(Array(bytes.dropLast(2))) ?? 0) >= 135
      {
        alternative = String(lower.dropLast(2)) + " " + lower.suffix(2)
      }
      // Preserve competing splits and spelling choices. On longer words the
      // existing three-edit search may already suggest the same word.
      if alternative == nil, (6...18).contains(bytes.count),
        ranked.isEmpty || (distance == 3 && ranked.unique != nil),
        let pick = spatialMatch(bytes, candidates: three?.spatial ?? SpellingCandidates(), before: before, frequency: frequency),
        ranked.isEmpty || ranked.first?.key == pick.word
      {
        let word = cased(pick.word)
        return (ordinary && pick.confident ? word : nil, [word])
      }
      if strongest < 65, (ranked.first?.value ?? 0) < 115, alternative == nil,
        let contraction = Self.nearbyContraction(bytes)
      {
        let fix = cased(contraction)
        return (ordinary ? fix : nil, [fix] + ranked.ordered.prefix(1).map { cased($0.key) })
      }
      guard let first = ranked.first else {
        if let alternative { return (nil, [cased(alternative)]) }
        return contextual(typed, before: before, in: table, single: single, spatial: three?.spatial, options: [])
      }
      // The swipe frequency scale penalizes specific, longer vocabulary.
      // Require a clear winner. Keep close calls available as choices.
      let unique = ranked.unique != nil && bytes.count >= 6
      let minimum = bytes.count <= 3 ? 150 : (unique ? 65 : 98)
      if distance == 1, bytes.count == 4,
        let (full, shorter) = keepFour(bytes, ranked: ranked.ordered, before: before, ordinary: ordinary)
      {
        return (cased(full), [cased(full), cased(shorter)])
      }
      let certain: Bool
      switch distance {
      case 1:
        var lead = 9
        if first.key.utf8.count + 1 == bytes.count,
          ranked.ordered.dropFirst().contains(where: { $0.key.utf8.count == bytes.count && $0.value >= 120 })
        {
          let cut = zip(bytes, first.key.utf8).prefix(while: { $0 == $1 }).count
          let atEdge = cut == 0 || cut == bytes.count - 1
          let touchesAdjacent =
            (cut > 0 && (bytes[cut - 1] == bytes[cut] || Self.neighbor(bytes[cut - 1], bytes[cut])))
            || (cut + 1 < bytes.count
              && (bytes[cut + 1] == bytes[cut] || Self.neighbor(bytes[cut + 1], bytes[cut])))
          if atEdge && !touchesAdjacent { lead = 18 }
        }
        certain = ranked.winner(minimum: minimum, lead: lead) != nil
      case 2 where bytes.count == 5:
        certain = ranked.winner(minimum: 150, lead: 24) != nil
      case 2:
        // Two extra trailing letters could instead be the beginning of
        // the next word. Offer the shorter form without silently erasing them.
        let truncation = first.key.utf8.count + 2 == bytes.count && lower.hasPrefix(first.key)
        let repeated = unique && first.value >= 90 && Self.repeatedSlip(bytes, first.key)
        let floor = unique && bytes.count >= 9 ? 72 : 115
        certain = repeated || (!truncation && ranked.winner(minimum: floor, lead: 18) != nil)
      default: certain = false
      }
      var options = ranked.ordered.prefix(2).filter { $0.value >= 65 }.map { cased($0.key) }
      if let alternative, !certain { options.insert(cased(alternative), at: 0) }
      if !certain, typed == lower, bytes.count == 4, !keyBias.isEmpty,
        let pick = Self.pairedSlip(bytes, first: 1, frequency: frequency),
        pick.score >= first.value + 20,
        zip(pick.word.utf8, bytes).contains(where: {
          $0 != $1 && keyBias.contains(String(decoding: [$0, $1], as: UTF8.self))
        })
      {
        options.insert(pick.word, at: 0)
      }
      if distance == 1, typed == lower, bytes.count <= 12, alternative == nil,
        !certain || ranked.ordered.count >= 2,
        let fix = contextualEdit(lower, before: before, known: false, single: single)
      {
        return (fix, [fix] + options.filter { $0 != fix })
      }
      if !certain, bytes.count <= 5 {
        return contextual(typed, before: before, in: table, single: single, spatial: three?.spatial, options: options)
      }
      return (certain ? cased(first.key) : nil, options)
    }
  }
}

extension Words {
  // The first button always commits exactly what was typed. The other two
  // never change the text unless tapped. Auto-fixes stay on the delimiter path.
  func suggestions(
    _ typed: String, before: String, shortcut: String?, smartQuotes: Bool,
    capitalizeDays: Bool = false, automaticInitial: Bool = false
  ) -> [String] {
    let lower = typed.lowercased()
    var picks = [typed]
    func add(_ option: String?, verbatim: Bool = false) {
      guard let option, !option.isEmpty, picks.count < 3 else { return }
      var value = option
      if capitalizeDays && !verbatim && days.contains(value) {
        value = value.capitalized
      } else if !verbatim {
        if smartQuotes { value = value.replacingOccurrences(of: "'", with: "’") }
        if typed.count > 1 && typed == typed.uppercased() {
          value = value.uppercased()
        } else if typed.first?.isUppercase == true {
          value = value.prefix(1).uppercased() + value.dropFirst()
        } else if before.isEmpty && value != "I" && !value.hasPrefix("I’") && !value.hasPrefix("I'")
        {
          value = value.lowercased()
        }
      }
      guard value != typed,
        !picks.dropFirst().contains(where: {
          $0.caseInsensitiveCompare(value) == .orderedSame
        })
      else { return }
      picks.append(value)
    }
    add(shortcut, verbatim: true)
    if capitalizeDays && days.contains(typed) { add(typed.capitalized, verbatim: true) }
    if let name = names[lower], name != typed { add(name, verbatim: true) }
    // Reserve the first choice after the literal for a complete contraction.
    // Two longer personal completions must not push it out of the bar.
    if shortcut == nil, names[lower] == nil, typed.dropFirst() == lower.dropFirst(),
      let fix = Self.exactContraction(lower)
    {
      add(fix)
    }
    if typed.count >= 2 {
      for key in preferred where key.count > typed.count && key.hasPrefix(lower) {
        let word = names[key]
        add(word, verbatim: word != key)
        if picks.count == 3 { return picks }
      }
    }
    // A personal prefix like "keyv" is a stronger signal than deleting
    // its last letter to make a common word.
    let matches = shortcut == nil
      ? spelling(typed, before: before[...], automaticInitial: automaticInitial) : nil
    if let fix = matches?.automatic {
      add(fix, verbatim: explicitNames.contains(fix.lowercased()))
    }
    if let split = matches?.options.first, split.contains(" ") { add(split) }
    // Valid bare spellings with common apostrophe twins ("well"/"we'll",
    // "were"/"we're", "shell"/"she'll", "shed"/"she'd", "lets"/"let's",
    // "ill"/"I'll", "id"/"I'd", "its"/"it's") stay literal on Space while
    // offering the contraction in the suggestion bar.
    if matches == nil, shortcut == nil, names[lower] == nil,
      (2...16).contains(lower.utf8.count), lower.utf8.allSatisfy({ (97...122).contains($0) }),
      typed.dropFirst() == lower.dropFirst()
    {
      let contraction: String? = decoder.lexicon.withTables { table in
        guard let apos = table.apostropheSpelling(of: Array(lower.utf8)),
          apos.probability >= 115
        else { return nil }
        let aposLower = apos.word.lowercased()
        if !aposLower.hasSuffix("'s") || ["its", "lets", "hows"].contains(lower) {
          return apos.word
        }
        return nil
      }
      if let contraction { add(contraction) }
    }
    // A real word can still be a slip. Never overwrite one just because
    // its neighbor is a common continuation.
    if matches == nil, shortcut == nil, names[lower] == nil,
      (1...6).contains(typed.count), typed == lower,
      let previous = Self.precedingWord(before[...])
    {
      let followers = EnglishData.continuations(previous)
      if !followers.contains(lower) {
        if lower.utf8.count == 4 {
          let head = String(lower.prefix(2)), tail = String(lower.suffix(2))
          if followers.prefix(4).contains(head), EnglishData.continuations(head).prefix(6).contains(tail) {
            add(head + " " + tail)
          }
        }
        for predicted in followers where predicted.utf8.count == lower.utf8.count {
          let slips = zip(predicted.utf8, lower.utf8).filter { $0 != $1 }
          guard slips.count == 1, Self.neighbor(slips[0].0, slips[0].1) else { continue }
          add(predicted)
        }
        // A short object can intervene between a verb and its particle.
        // Initials are ambiguous, so leave this as a choice.
        if typed.count == 2 && !followers.isEmpty && followers.prefix(3).contains("up") {
          let slips = zip("it".utf8, lower.utf8).filter { $0 != $1 }
          if slips.count == 1 && Self.neighbor(slips[0].0, slips[0].1) { add("it") }
        }
      }
    }
    if lower == "its" { add("it's") }
    if lower == "nit" { add("not") }
    if lower == "oki" { add("OK I", verbatim: true) }
    if lower == "thither" { add("the other") }
    let icon = EnglishData.picture(typed)
    if picks.count > 1 { add(icon) }
    if picks.count < 3 {
      for match in EnglishData.next(before, prefix: typed) {
        add(match)
        add(icon)
        if picks.count == 3 { return picks }
      }
    }
    if picks.count < 3 {
      for match in completions(typed) {
        let name = names[match.lowercased()]
        add(name ?? match, verbatim: name != nil && name != name?.lowercased())
        add(icon)
        if picks.count == 3 { break }
      }
    }
    if picks.count < 3, let matches {
      for option in matches.options { add(option) }
    }
    add(icon)
    return picks
  }

  // Bounded breadth-first lookup in the same mapped trie used for swipes.
  func completions(_ typed: String) -> [String] {
    let prefix = typed.lowercased()
    guard (1...20).contains(prefix.count), prefix.utf8.allSatisfy({ (97...122).contains($0) })
    else { return [] }
    var list = preferred.compactMap { key in
      key.hasPrefix(prefix) && key != prefix ? names[key] : nil
    }
    decoder.lexicon.withTables { t in
      var queue = [Int]()
      var node = 0
      var previous: UInt8 = 0
      for c in prefix.utf8 where c != previous {
        previous = c
        var next: Int?
        for i in Int(t.childStart[node])..<Int(t.childStart[node + 1]) {
          let child = Int(t.childNode[i])
          if t.nodeKey[child] == c - 97 {
            next = child
            break
          }
        }
        guard let next else { return }
        node = next
      }
      queue.append(node)
      var index = 0
      var ranked = [(String, Int)]()
      while index < queue.count && index < 550 {
        let n = queue[index]
        index += 1
        for i in Int(t.childStart[n])..<Int(t.childStart[n + 1]) where queue.count < 550 {
          queue.append(Int(t.childNode[i]))
        }
        for f in Int(t.formStart[n])..<Int(t.formStart[n + 1]) {
          for entry in t.spellings(of: f)
          where entry.spelling.count > prefix.count && entry.spelling.lowercased().hasPrefix(prefix)
          {
            ranked.append((entry.spelling, entry.probability))
          }
        }
      }
      list += ranked.sorted { $0.1 > $1.1 }.prefix(6).map { $0.0 }
    }
    if typed.first?.isUppercase == true {
      list = list.map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }
    return list
  }
}
