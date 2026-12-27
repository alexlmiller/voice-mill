import CoreGraphics
import Foundation

// Standalone offline replay harness for decrypted personal typing failure traces.
// Usage:
//   PersonalReplay [path/to/traces.jsonl] [--emit-tests] [--english-dir Keyboard/English]
//                  [--config jointMerge|jointMergeStrict|balanced|strict]
@main enum PersonalReplay {
  struct Outcome {
    let trace: TypingFailureTrace
    let target: String
    let predicted: String
    let fixed: Bool
    let sameAsEmitted: Bool
  }

  static func normalize(_ s: String) -> String {
    s.replacingOccurrences(of: "’", with: "'")
  }

  static func makeProfile(from snapshot: [String: SpatialRegionOffset]?) -> SpatialProfile? {
    guard let snapshot, !snapshot.isEmpty else { return nil }
    var profile = SpatialProfile()
    for (region, off) in snapshot where SpatialProfile.regionKeys.contains(region) && off.n > 0 {
      profile.regions[region] = TapOffset(n: off.n, dx: off.dx, dy: off.dy)
    }
    return profile.regions.isEmpty ? nil : profile
  }

  static func replay(
    _ trace: TypingFailureTrace,
    words: Words,
    context: EnglishContext,
    config: SpatialDecoder.Config
  ) -> Outcome {
    let boxes = trace.characterBoxes
    let profile = makeProfile(from: trace.profileSnapshot)
    let grid = SpatialDecoder.Grid(boxes, profile: profile)
    let rawPoints: [CGPoint?] = trace.rawPoints.map { $0?.cgPoint }
    let spacePoint: CGPoint? = trace.spacePoint?.cgPoint
    let left = Array(trace.left2Tokens.suffix(2).map { $0.lowercased() })

    let predicted: String = words.withPracticeLexicon { table, names in
      let decoder = SpatialDecoder(
        table: table, context: context, names: names, config: config,
        deadline: ProcessInfo.processInfo.systemUptime + 2.0)

      let parts = trace.rawWord.split(separator: " ", maxSplits: 1).map(String.init)
      if parts.count == 2 {
        let w1 = parts[0]
        let w2 = parts[1]
        let l1 = w1.lowercased()
        let l2 = w2.lowercased()
        let pts1 = Array(rawPoints.prefix(w1.count))
        let spPt: CGPoint? = {
          if let spacePoint { return spacePoint }
          if rawPoints.count > w1.count { return rawPoints[w1.count] }
          return nil
        }()
        let pts2Start = rawPoints.count == w1.count + 1 + w2.count ? w1.count + 1 : w1.count
        let pts2 = pts2Start < rawPoints.count ? Array(rawPoints[pts2Start...].prefix(w2.count)) : []
        let auto1 = left.isEmpty && w1.first?.isUppercase == true && w1.dropFirst() == l1.dropFirst()
        let ok1 = decoder.isEligible(w1, automaticInitial: auto1)
        let ok2 = decoder.isEligible(w2, automaticInitial: false)
        let opts1 = ok1
          ? decoder.shortlist(l1, taps: decoder.tapCosts(for: l1, points: pts1, grid: grid), left: left)
          : []
        let (imm1, _) = decoder.choose(lower: l1, options: opts1, after: left, next: [])
        let emitted1 = words.weekdayCapitalize(decoder.render(imm1.text, rawWord: w1))
        let pending = SpatialDecoder.PendingWord(
          rawWord: w1, emittedWord: emitted1, lower: l1, automaticInitial: auto1,
          rawPoints: pts1, spacePoint: spPt, historyBefore: left, options: opts1,
          didAutoCorrect: !imm1.isLiteral)
        let leftFor2 = Array(
          (left + emitted1.lowercased().split(separator: " ").map(String.init)).suffix(2))
        let taps2 = ok2 ? decoder.tapCosts(for: l2, points: pts2, grid: grid) : []
        let opts2 = ok2 ? decoder.shortlist(l2, taps: taps2, left: leftFor2) : []
        var (chosenFirst, pairScore) = decoder.choose(
          lower: l1, options: opts1, after: left, next: opts2)
        let mergeResult = decoder.evaluateMerge(
          pending: pending, nextWord: w2, nextOptions: opts2,
          chosenFirst: chosenFirst, pairScore: pairScore, grid: grid)
        if let merged = mergeResult.merged {
          return words.weekdayCapitalize(merged)
        }
        if mergeResult.suppressFirst {
          chosenFirst = opts1.first(where: \.isLiteral) ?? chosenFirst
        }
        let rendered1 = ok1
          ? words.weekdayCapitalize(decoder.render(chosenFirst.text, rawWord: w1))
          : (w1 == "i" ? "I" : words.weekdayCapitalize(w1))
        let histAfter1 = Array(
          (left + rendered1.lowercased().split(separator: " ").map(String.init)).suffix(2))
        let rendered2: String
        if ok2 {
          let secondOpts = decoder.shortlist(l2, taps: taps2, left: histAfter1)
          let (chosen2, _) = decoder.choose(lower: l2, options: secondOpts, after: histAfter1, next: [])
          rendered2 = words.weekdayCapitalize(decoder.render(chosen2.text, rawWord: w2))
        } else if w2 == "i" {
          rendered2 = "I"
        } else {
          rendered2 = words.weekdayCapitalize(w2)
        }
        return rendered1 + " " + rendered2
      }

      let raw = trace.rawWord
      let lower = raw.lowercased()
      let autoCap = left.isEmpty && raw.first?.isUppercase == true && raw.dropFirst() == lower.dropFirst()
      if decoder.isEligible(raw, automaticInitial: autoCap) {
        let taps = decoder.tapCosts(for: lower, points: rawPoints, grid: grid)
        let opts = decoder.shortlist(lower, taps: taps, left: left)
        let (chosen, _) = decoder.choose(lower: lower, options: opts, after: left, next: [])
        let rendered = decoder.render(chosen.text, rawWord: raw)
        return words.weekdayCapitalize(rendered)
      }
      if raw == "i" { return "I" }
      return words.weekdayCapitalize(raw)
    }

    let target = trace.intendedWord ?? trace.rawWord
    let normPred = normalize(predicted)
    let normTarget = normalize(target)
    let normEmitted = normalize(trace.emittedWord)
    let fixed = normPred == normTarget
    return Outcome(
      trace: trace,
      target: target,
      predicted: predicted,
      fixed: fixed,
      sameAsEmitted: normPred == normEmitted
    )
  }

  static func swiftEscaped(_ s: String) -> String {
    s
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
  }

  static func emitTestSnippet(for outcome: Outcome, index: Int) -> String? {
    guard let safe = TypingTraceSanitizer.sanitize(outcome.trace) else { return nil }
    let target = normalize(outcome.target)
    let prefix = safe.left2Tokens.joined(separator: " ")
    let rawPhrase = prefix.isEmpty ? safe.rawWord : "\(prefix) \(safe.rawWord)"
    let wantPhrase = prefix.isEmpty ? target : "\(prefix) \(target)"
    let boxes = safe.characterBoxes
    let baseOffset = prefix.isEmpty ? 0 : prefix.count + 1

    var lines = [String]()
    lines.append(
      "// PersonalReplay #\(index) [\(safe.failureKind.rawValue)] raw=\"\(swiftEscaped(safe.rawWord))\" want=\"\(swiftEscaped(target))\" was=\"\(swiftEscaped(safe.emittedWord))\""
    )
    lines.append("do {")
    lines.append("  let phrase = \"\(swiftEscaped(rawPhrase))\"")
    lines.append("  var pts = centeredPoints(for: phrase, in: boxes)")

    let rawChars = Array(safe.rawWord.lowercased())
    for (j, ch) in rawChars.enumerated() where j < safe.rawPoints.count {
      guard let sample = safe.rawPoints[j], let box = boxes[ch], box.width > 0, box.height > 0 else {
        continue
      }
      let nx = (sample.x - Double(box.midX)) / Double(box.width)
      let ny = (sample.y - Double(box.midY)) / Double(box.height)
      guard nx.isFinite, ny.isFinite else { continue }
      let idx = baseOffset + j
      let chStr = swiftEscaped(String(ch))
      let fx = String(format: "%.3f", nx)
      let fy = String(format: "%.3f", ny)
      lines.append(
        "  if let b = boxes[\"\(chStr)\"] { pts[\(idx)] = CGPoint(x: b.midX + \(fx) * b.width, y: b.midY + \(fy) * b.height) }"
      )
    }

    lines.append("  let out = decode(phrase, points: pts, online: true)")
    lines.append(
      "  expect(out == \"\(swiftEscaped(wantPhrase))\", \"PersonalReplay #\(index) [\(safe.failureKind.rawValue)]: '\\(phrase)' -> '\\(out)' (want '\(swiftEscaped(wantPhrase))')\")"
    )
    lines.append("}")
    return lines.joined(separator: "\n")
  }

  static func resolveConfig(_ name: String) -> SpatialDecoder.Config? {
    switch name {
    case "jointMerge": return .jointMerge
    case "jointMergeStrict": return .jointMergeStrict
    case "balanced": return .balanced
    case "strict": return .strict
    default: return nil
    }
  }

  static func main() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    var inputPath = ".local/typing-corpus/traces.jsonl"
    var englishDir = "Keyboard/English"
    var configName = "jointMerge"
    var emitTests = false

    var i = 0
    while i < args.count {
      switch args[i] {
      case "--emit-tests":
        emitTests = true
        i += 1
      case "--english-dir":
        guard i + 1 < args.count else {
          fputs("Missing value for --english-dir\n", stderr)
          exit(2)
        }
        englishDir = args[i + 1]
        i += 2
      case "--config":
        guard i + 1 < args.count else {
          fputs("Missing value for --config\n", stderr)
          exit(2)
        }
        configName = args[i + 1]
        i += 2
      case "-h", "--help":
        print("Usage: PersonalReplay [traces.jsonl] [--emit-tests] [--english-dir Keyboard/English] [--config jointMerge|jointMergeStrict|balanced|strict]")
        return
      default:
        inputPath = args[i]
        i += 1
      }
    }

    guard let config = resolveConfig(configName) else {
      fputs("Unknown config: \(configName)\n", stderr)
      exit(2)
    }

    let inputURL = URL(fileURLWithPath: inputPath)
    guard FileManager.default.fileExists(atPath: inputURL.path) else {
      fputs("Trace file not found: \(inputPath)\n", stderr)
      exit(1)
    }

    let englishURL = URL(fileURLWithPath: englishDir)
    let words = try Words(directory: englishURL)
    let lmData = try Data(
      contentsOf: englishURL.appendingPathComponent("context_model.bin"),
      options: .alwaysMapped)
    guard let context = EnglishContext(data: lmData) else {
      fputs("Failed to load EnglishContext from \(englishDir)\n", stderr)
      exit(1)
    }

    let rawText = try String(contentsOf: inputURL, encoding: .utf8)
    let decoder = JSONDecoder()
    var traces = [TypingFailureTrace]()
    var parseErrors = 0
    for line in rawText.split(separator: "\n", omittingEmptySubsequences: true) {
      if let data = line.data(using: .utf8),
        let trace = try? decoder.decode(TypingFailureTrace.self, from: data)
      {
        traces.append(trace)
      } else {
        parseErrors += 1
      }
    }

    var outcomes = [Outcome]()
    outcomes.reserveCapacity(traces.count)
    for trace in traces {
      outcomes.append(replay(trace, words: words, context: context, config: config))
    }

    let total = outcomes.count
    let fixed = outcomes.filter(\.fixed).count
    let missed = total - fixed
    let pct = total > 0 ? String(format: "%.1f%%", Double(fixed) * 100.0 / Double(total)) : "0.0%"
    print(
      "PersonalReplay (\(configName)): \(total) trace(s) — \(fixed) fixed (\(pct)), \(missed) still missed"
        + (parseErrors > 0 ? ", \(parseErrors) unreadable line(s)" : "")
    )

    for kind in TypingFailureKind.allCases {
      let group = outcomes.filter { $0.trace.failureKind == kind }
      guard !group.isEmpty else { continue }
      let gFixed = group.filter(\.fixed).count
      let gMissed = group.count - gFixed
      let gPct = String(format: "%.1f%%", Double(gFixed) * 100.0 / Double(group.count))
      print("  \(kind.rawValue): \(gFixed)/\(group.count) fixed (\(gPct)), \(gMissed) missed")
    }

    let stillMissed = outcomes.filter { !$0.fixed }
    if !stillMissed.isEmpty {
      print("Still missed (showing up to 25):")
      for item in stillMissed.prefix(25) {
        let leftStr = item.trace.left2Tokens.joined(separator: " ")
        let ctx = leftStr.isEmpty ? "" : " [after: \(leftStr)]"
        print(
          "  [\(item.trace.failureKind.rawValue)] \"\(item.trace.rawWord)\"\(ctx) -> \"\(item.predicted)\" (want \"\(item.target)\", was \"\(item.trace.emittedWord)\")"
        )
      }
    }

    if emitTests {
      print("\n// --- Emitted SpatialTests.swift regression snippets ---")
      var emittedCount = 0
      for (idx, item) in outcomes.enumerated() {
        if let snippet = emitTestSnippet(for: item, index: idx + 1) {
          print(snippet)
          emittedCount += 1
        }
      }
      print("// --- Total emitted: \(emittedCount) ---")
    }
  }
}
