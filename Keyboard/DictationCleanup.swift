import Foundation

/// Final transcripts only. Preview and recognition remain verbatim.
enum DictationCleanup {
  static func apply(_ raw: String, rules: [Rule], context: EnglishContext? = .bundled, smartClean: Bool = false) -> String {
    let cleaned = Cleanup.apply(raw, rules: rules)
    let literalCheck = smartClean ? cleaned.replacing(/(?:^|\s)['’]cause\b/, with: "because") : cleaned
    guard !literalCheck.contains(/["“”‘\x60]|(?:^|\s)['’]|['’](?:\s|$)/)
    else { return cleaned }
    let commands = smartClean ? SpokenCommands.applyBulletCommands(cleaned) : cleaned
    let repaired = SpokenRepair.apply(commands)
    let joined = repaired.contains(". ") ? context.map { joinPauses(repaired, context: $0) } ?? repaired : repaired
    let result = smartClean ? SmartClean.apply(joined) : joined
    guard result != cleaned else { return cleaned }
    // An expansion may contain punctuation or a repair command. Preserve
    // every occurrence, but allow unrelated edits in the same utterance.
    for rule in rules where !rule.intended.isEmpty && cleaned.contains(rule.intended) {
      if result.components(separatedBy: rule.intended).count < cleaned.components(separatedBy: rule.intended).count {
        return cleaned
      }
    }
    return result
  }

  // Restrict the Mac context check to unfinished phrases. The four-word
  // window alone can prefer "thank you thank you" over two real sentences.
  private static let incomplete: Set<String> = [
    "a", "an", "the", "my", "your", "our", "their", "its",
    "every",
  ]
  private static let articles: Set<String> = ["a", "an", "the", "my", "your", "our", "their"]
  private static let afterPause: Set<String> = [
    "i", "you", "he", "she", "we", "they", "it", "this", "that", "there", "here",
    "but", "and", "or", "so", "then", "now", "please", "thanks", "yes", "no",
    "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
  ]

  private static func joinPauses(_ text: String, context: EnglishContext) -> String {
    let tokens = text.matches(of: /\S+/)
    guard tokens.count >= 4 else { return text }
    var output = text
    for i in (1..<(tokens.count - 2)).reversed() {
      let left = tokens[i].output
      guard left.last == ".", left.dropLast().wholeMatch(of: /[a-z]+/) != nil,
            tokens[i + 1].output.wholeMatch(of: /[A-Z][a-z]*/) != nil,
            tokens[i - 1].output.wholeMatch(of: /[A-Za-z]+/) != nil,
            tokens[i + 2].output.wholeMatch(of: /[a-z]+[,.!?]?/) != nil,
            ((i - 1)...(i + 1)).allSatisfy({ text[tokens[$0].range.upperBound..<tokens[$0 + 1].range.lowerBound] == " " })
      else { continue }
      let a = tokens[i - 1].output.lowercased()
      let b = String(left.dropLast())
      let c = tokens[i + 1].output.lowercased()
      let d = String(tokens[i + 2].output.prefix(while: \.isLetter))
      // Prepositions can complete phrasal verbs ("I got in. The ...").
      // Only join these when the preceding phrase also supports continuation.
      let nounPhrase = incomplete.contains(b)
        || (articles.contains(a) && ["other", "few"].contains(b))
        || (b == "much" && c.hasSuffix("er"))
      let articleBeforeNoun = i >= 2 && articles.contains(tokens[i - 2].output.lowercased())
      let continuation = (nounPhrase && !afterPause.contains(c) && !articles.contains(c))
        || (b == "of" && articles.contains(c))
        || (b == "in" && articleBeforeNoun && articles.contains(c))
        || (b == "along" && ["walk", "run", "drive", "ride"].contains(a) && articles.contains(c))
        || (b == "when" && ["even", "only", "especially"].contains(a) && c == "i")
        || (b == "get" && ["us", "me", "them", "to"].contains(a) && ["ready", "back", "started"].contains(c))
      guard continuation, context.supportsJoin(a, b, c, d) else { continue }
      guard c == "i" || DictationCase.mayLower(String(tokens[i + 1].output), next: d, context: context)
      else { continue }
      let start = text.index(before: tokens[i].range.upperBound)
      output.replaceSubrange(start..<tokens[i + 1].range.upperBound, with: c == "i" ? " I" : " " + c)
    }
    return output
  }
}
