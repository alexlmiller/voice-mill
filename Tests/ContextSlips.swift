import CoreGraphics
import Foundation

// Deterministic one-key errors in realistic left contexts. Only the test
// chooses the target. The keyboard sees the preceding text and the typo.
@main enum ContextSlips {
  private static var englishDirectory: URL {
    let cwd = URL(fileURLWithPath: "Keyboard/English")
    if FileManager.default.fileExists(atPath: cwd.path) { return cwd }
    return Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Keyboard/English")
  }

  static func main() throws {
    let words = try Words(directory: englishDirectory)
    let alphabet = Array("abcdefghijklmnopqrstuvwxyz".utf8)
    let nearby = Dictionary(uniqueKeysWithValues: alphabet.map { key in
      (key, alphabet.filter { $0 != key && Words.neighbor(key, $0) })
    })
    let alternate = CommandLine.arguments.contains("--alternate") ? 1 : 0
    let detail = CommandLine.arguments.contains("--detail")
    #if SPATIAL_CONTEXT_SLIPS
      if CommandLine.arguments.contains("--spatial")
        || CommandLine.arguments.contains("--spatial-centered")
        || CommandLine.arguments.contains("--spatial-near")
        || CommandLine.arguments.contains("--spatial-nopoints")
      {
        try runSpatial(words: words, nearby: nearby, alternate: alternate, detail: detail)
        return
      }
    #endif
    var seen = Set<String>()
    var trials = 0, restored = 0, wrong = 0, clean = 0, damaged = 0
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

  #if SPATIAL_CONTEXT_SLIPS
    private static func defaultBoxes() -> [Character: CGRect] {
      var boxes = [Character: CGRect]()
      for g in LetterKeyLayout().defaultGeometry {
        boxes[g.character] = g.frame
      }
      if let b = boxes["b"], let v = boxes["v"], let n = boxes["n"] {
        let rowH = boxes["a"]!.midY - boxes["q"]!.midY
        boxes[" "] = CGRect(
          x: v.minX,
          y: b.midY + rowH - b.height / 2,
          width: (n.maxX - v.minX) * 1.4,
          height: b.height)
      }
      return boxes
    }

    private static func runSpatial(
      words: Words, nearby: [UInt8: [UInt8]], alternate: Int, detail: Bool
    ) throws {
      let lmData = try Data(
        contentsOf: englishDirectory.appendingPathComponent("context_model.bin"),
        options: .alwaysMapped)
      let context = EnglishContext(data: lmData)!
      let boxes = defaultBoxes()
      let grid = SpatialDecoder.Grid(boxes)!
      let centered = CommandLine.arguments.contains("--spatial-centered")
      let near = CommandLine.arguments.contains("--spatial-near")
      let noPoints = CommandLine.arguments.contains("--spatial-nopoints")
      let fraction: CGFloat = centered ? 0.0 : (near ? 0.15 : 0.25)
      let modeLabel = noPoints ? "nopoints" : (centered ? "centered" : (near ? "near-0.15" : "slip-0.25"))

      var seen = Set<String>()
      var trials = 0, restored = 0, wrong = 0, clean = 0, damaged = 0

      words.withPracticeLexicon { table, names in
        var cfg = SpatialDecoder.Config.jointMerge
        cfg.lookahead = false
        cfg.merge = false
        let dec = SpatialDecoder(
          table: table, context: context, names: names, config: cfg, deadline: .infinity)

        func decodeWord(_ typed: String, before: String, points: [CGPoint?]) -> String? {
          let lower = typed.lowercased()
          guard dec.isEligible(typed, automaticInitial: false) else { return nil }
          let hist = SpatialDecoder.historyTokens(from: before[...])
          let taps = dec.tapCosts(for: lower, points: points, grid: noPoints ? nil : grid)
          let opts = dec.shortlist(lower, taps: taps, left: hist)
          let (chosen, _) = dec.choose(lower: lower, options: opts, after: hist, next: [])
          guard !chosen.isLiteral else { return nil }
          let rendered = dec.render(chosen.text, rawWord: typed)
          return rendered != typed ? rendered : nil
        }

        func centeredPts(_ word: String) -> [CGPoint?] {
          word.map { ch in boxes[ch].map { CGPoint(x: $0.midX, y: $0.midY) } }
        }

        func control(_ before: String, _ word: String) {
          clean += 1
          let pts = noPoints ? [] : centeredPts(word)
          if let fix = decodeWord(word, before: before, points: pts), fix != word {
            damaged += 1
            if detail { print("spatial-clean\t\(before)\t\(word)\t\(fix)") }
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
              let hitByte = choices[(id + i + prefix.utf8.count + alternate) % choices.count]
              changed[i] = hitByte
              let typo = String(decoding: changed, as: UTF8.self)
              var pts = noPoints ? [] : centeredPts(typo)
              if !noPoints, fraction > 0,
                let bHit = boxes[Character(UnicodeScalar(hitByte))],
                let bWant = boxes[Character(UnicodeScalar(bytes[i]))]
              {
                pts[i] = CGPoint(
                  x: bHit.midX + (bWant.midX - bHit.midX) * fraction,
                  y: bHit.midY + (bWant.midY - bHit.midY) * fraction)
              }
              let fix = decodeWord(typo, before: prefix, points: pts)
              trials += 1
              if fix == word { restored += 1 } else if fix != nil { wrong += 1 }
              if detail { print("\(id)\t\(prefix)\t\(typo)\t\(word)\t\(fix ?? "-")") }
            }
          }
        }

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
      }

      print(
        "Spatial context slips (\(modeLabel)): \(trials) total, \(restored) restored, \(wrong) wrong. Controls: \(damaged) changes / \(clean)"
      )
      precondition(trials >= 8000 && clean >= 23000)
    }
  #endif
}
