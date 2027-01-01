import Foundation

@main
struct DictationCleanupTests {
  static func main() throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: "Keyboard/English/context_model.bin"))
    let context = EnglishContext(data: data)!
    func clean(_ text: String, rules: [Rule] = []) -> String {
      DictationCleanup.apply(text, rules: rules, context: context)
    }
    func unchanged(_ text: String) {
      let result = clean(text)
      precondition(result == Cleanup.apply(text, rules: []), "\(text) -> \(result)")
    }
    func smart(_ text: String, rules: [Rule] = []) -> String {
      DictationCleanup.apply(text, rules: rules, context: context, smartClean: true)
    }
    for format in [clean, smart] {
      precondition(format("Um, iPad and macOS.", []) == "iPad and macOS.")
      precondition(format("Notes. New paragraph. iPhone news.", []) == "Notes.\n\niPhone news.")
      precondition(format("Review the. Boston area.", []) == "Review the. Boston area.")
      precondition(format("They had the other. Things we needed.", []) == "They had the other things we needed.")
    }
    precondition(smart("Bullet point macOS, next bullet iPhone.") == "- macOS\n- iPhone.")
    let tasks = "First, dry it. Second, paint it. Third, seal it."
    precondition(clean(tasks) == tasks)
    precondition(smart(tasks) == "1. Dry it.\n2. Paint it.\n3. Seal it.")
    precondition(smart("Supplies. New line. Bullet point pens, next bullet ink.") == "Supplies.\n- Pens\n- Ink.")
    for literal in ["Use the earlier period. Next week we compare.", "Discuss bulleted formatting.",
                    "Take the bullet train.", "I want to go to the park at 2 o'clock today. Actually no, I might stay home."] {
      precondition(smart(literal) == literal, smart(literal))
    }
    precondition(smart("I want to head to the store at 2 o'clock today. Actually no, I want to go to the store at 5 o'clock today.") ==
      "I want to go to the store at 5 o'clock today.")
    precondition(smart("I was talking to Sam and Joe about sorry, not Joe, Jane. I was talking to Sam and Jane about books.") ==
      "I was talking to Sam and Jane about books.")
    precondition(smart("I sent it yesterday period. Next we wait.") == "I sent it yesterday. Next we wait.")
    precondition(smart("Packing.", rules: [Rule(heard: "packing", intended: "First, dry it. Second, paint it. Third, seal it")]) == tasks)
    let messages = try String(contentsOfFile: "Tests/FormatLab/messages.txt", encoding: .utf8)
    var fixed = 0
    for line in messages.split(separator: "\n") {
      let parts = line.replacingOccurrences(of: " / ", with: " ").components(separatedBy: " | ")
      let expected = parts.joined(separator: " ")
      unchanged(expected)
      let split = parts[0] + ". " + parts[1].prefix(1).uppercased() + parts[1].dropFirst()
      let result = clean(split)
      precondition(result == expected || result == split, result)
      if result == expected { fixed += 1 }
    }
    print("Repaired \(fixed) false stops")
    precondition(fixed >= 9)
    let capitals = try String(contentsOfFile: "Tests/FormatLab/capitals.txt", encoding: .utf8)
    for line in capitals.split(separator: "\n") { unchanged(String(line)) }
    for text in [
      "Please drop by. The way is clear.", "I just got in. The last train was late.",
      "We love each other. The other issue can wait.", "I can. Just wait.", "Thank you. Thank you.", "We are ready. To be honest, that's fine.",
      "That is all. The time is right.", "The lid is on the pan. Tilt it a bit.",
      "They had the other.\nThings we needed.", "They had the other. THINGS we needed.",
      "They had the other. Things we.example.com", "They had the other. Things weNeeded.",
      "They had the other. Things", "They had the other? Things we needed.",
      "They had the other.  Things we needed.", "Read “They had the other. Things we needed.”",
      "Meet at 2, make that 3 Main Street.", "Meet at 3, make it 4 days later.",
    ] { unchanged(text) }
    let split = "They had the other. Things we needed."
    let joined = "They had the other things we needed."
    precondition(clean("Discuss Voice Mill at three, actually make it four.",
      rules: [Rule(heard: "voice mill", intended: "Voice Mill")]) == "Discuss Voice Mill at four.")
    precondition(clean(split) == joined)
    precondition(clean(split + " " + split) == joined + " " + joined)
    precondition(clean(split, rules: [Rule(heard: "stuff", intended: "Things")]) == split)
    precondition(DictationCleanup.apply(split, rules: [], context: nil) == split)
    precondition(clean("Meet at 3, wait, no, 4.") == "Meet at 4.")
    precondition(clean("Meet on Friday, sorry, Saturday.") == "Meet on Saturday.")
    print("Keyboard dictation cleanup passed.")
  }
}
