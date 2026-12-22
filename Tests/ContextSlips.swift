import Foundation

// Deterministic one-key errors in realistic left contexts. Only the test
// chooses the target. The keyboard sees the preceding text and the typo.
@main enum ContextSlips {
  static func main() throws {
    let words = try Words(directory: URL(fileURLWithPath: "Keyboard/English"))
    let alphabet = Array("abcdefghijklmnopqrstuvwxyz".utf8)
    let nearby = Dictionary(uniqueKeysWithValues: alphabet.map { key in
      (key, alphabet.filter { $0 != key && Words.neighbor(key, $0) })
    })
    var seen = Set<String>()
    var trials = 0, restored = 0, wrong = 0, clean = 0, damaged = 0
    let alternate = CommandLine.arguments.contains("--alternate") ? 1 : 0
    let detail = CommandLine.arguments.contains("--detail")
    func control(_ before: String, _ word: String) {
      clean += 1
      if let fix = words.correction(word, before: before[...]), fix != word {
        damaged += 1
        if detail { print("clean\t\(before)\t\(word)\t\(fix)") }
      }
    }
    for id in 0..<2000 where id < 1200 || id >= 1600 {
      guard let phrase = PracticeDeck.cue(id, mode: .type)?.target else { continue }
      var prefix = ""
      for part in phrase.split(separator: " ") {
        defer { prefix += part + " " }
        let word = String(part.prefix(while: \.isLetter))
        guard !prefix.isEmpty, word == word.lowercased(), (3...12).contains(word.count),
          word.utf8.allSatisfy({ nearby[$0] != nil }),
          seen.insert(prefix + word).inserted else { continue }
        control(prefix, word)
        let bytes = Array(word.utf8)
        for i in bytes.indices {
          var changed = bytes
          let choices = nearby[bytes[i]]!
          changed[i] = choices[(id + i + prefix.utf8.count + alternate) % choices.count]
          let typo = String(decoding: changed, as: UTF8.self)
          let fix = words.correction(typo, before: prefix[...])
          trials += 1
          if fix == word { restored += 1 } else if fix != nil { wrong += 1 }
          if detail { print("\(id)\t\(prefix)\t\(typo)\t\(word)\t\(fix ?? "-")") }
        }
      }
    }
    // Plausible completions are additional false-correction controls.
    for line in EnglishData.lines("word_followers") {
      let parts = line.split(separator: "\t")
      let previous = String(parts[0]) + " "
      for pair in parts[1].split(separator: " ") {
        let word = String(pair.prefix { $0 != ":" })
        if (3...12).contains(word.count), word.utf8.allSatisfy({ nearby[$0] != nil }) {
          control(previous, word)
        }
      }
    }
    print("Context slips: \(trials) total, \(restored) restored, \(wrong) wrong. Controls: \(damaged) changes / \(clean)")
    // Build 38 restored 5715/5770 with 496/504 wrong changes. Exercise
    // both key sets, and fail separately on changed clean controls.
    precondition(trials >= 8000 && clean >= 23000 && damaged == 0)
    precondition(restored >= 6200 && wrong <= 415)
  }
}
