import Foundation

// A text-only comparison. Neither the target nor the participant reaches Words.
private struct Trial: Codable {
  let user: String
  let raw: String
  let target: String
}

@main
struct TouchReplay {
  static func main() throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let trials = try JSONDecoder().decode([Trial].self, from: data)
    var words = try Words(directory: URL(fileURLWithPath: "Keyboard/English"))
    // One fixed profile per benchmark. Never derive it from evaluation labels.
    if let profile = ProcessInfo.processInfo.environment["TOUCH_KEY_PATTERNS"] {
      words.keyBias = Set(profile.split(separator: ",").map(String.init))
    }
    var total = 0, raw = 0, final = 0, damaged = 0, better = 0, worse = 0, clean = 0
    var observations = [Trial]()
    let groups = Dictionary(grouping: trials, by: \.user)
    for user in groups.keys.sorted() {
      var initial = 0, result = 0
      for trial in groups[user] ?? [] {
        let before = PracticeDiff.typing(trial.target, trial.raw)
        let text = words.replay(trial.raw)
        let after = PracticeDiff.typing(trial.target, text)
        observations.append(Trial(user: user, raw: text.lowercased(), target: trial.target))
        total += before.units
        initial += before.errors
        result += after.errors
        if after.errors < before.errors { better += 1 }
        if after.errors > before.errors { worse += 1 }
        if after.errors == 0 { clean += 1 }
        if PracticeDiff.typing(trial.target, words.replay(trial.target)).errors > 0 { damaged += 1 }
      }
      raw += initial
      final += result
      print(user, "raw", initial, "final", result)
    }
    print("phrases", trials.count, "units", total, "raw", raw, "final", final,
      "better", better, "worse", worse, "clean", clean, "clean controls damaged", damaged)
    if CommandLine.arguments.count == 3 {
      try JSONEncoder().encode(observations).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    }
  }
}
