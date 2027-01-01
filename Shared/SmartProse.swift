import Foundation

/// Final US English dictation only. Never synthesize a word or rearrange the transcript.
enum SmartProse {
  private static func pattern(_ source: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: source)
  }

  // Leave explicit layout, quotations, abbreviations and technical text intact.
  private static let protected = pattern(
    #"["“”‘`@_/\\{}=<>]|(?<!\w)['’](?!cause\b)|[a-zA-Z]\.[a-zA-Z]|--\w|\w[a-z][A-Z]|\.\.\.|^ *(?:[-•*]|\d+[.)])\s"#
      + #"|\b(?:[A-Z]|Mr|Ms|Mrs|Dr|Prof|St|Jr|Sr|Inc|No|vs|etc|e\.g)\. "#)
  private static let gap = pattern(#"(?<=[.!?]) +(?=\w)"#)
  private static let lowercaseStart = pattern(#"^[a-z]{2,}\b"#)

  // A lowercase continuation after an apparent stop is evidence of a pause.
  private static let continuation = pattern(
    #"(?<=[a-z])\. (?=(?:and|or|but|with|to|from|through|at|in|on|for|especially) |as well[.!?])"#)
  private static let fragment = pattern(
    #"\b((?:the|my|our|your|their) (?:best|worst|only|first|last|main|next|biggest|smallest))"#
      + #"\. (?!(?:thanks|yes|okay|sorry|right|please)\b)(?=[a-z]{3,}[.!?](?: |$))"#)
  private static let compound = pattern(
    #"\b([a-z]+(?:board|less|ing)|paper|spare|plastic|wooden|metal)\. (?=[a-z]{3,}s[.!?])"#)
  private static let observation = pattern(
    #"(?<=[a-z]) and (?=(?:then )?(?:I|we) (?:realized|noticed|wondered|was wondering|were wondering|decided|found out|figured out)\b)"#)

  private static let inversion = #"(?:do|did|can|could|should|would|will|are|have) (?:I|you|we|they)\b"#
  private static let question = pattern(
    #"(?i)^(?:(?:and then|then|so|but|also|next|and),? )?(?:(?:even )?if [^,.!?]{2,55}, )?"#
      + #"(?:(?:where|why|how|what|when) )?"# + inversion)
  private static let alternate = pattern(#"(?<=[a-z]) or (?=(?i:"# + inversion + "))")
  private static let lead = pattern(
    #"(?i)^(by the way|in other words|as a result|in the meantime|for the most part|for example|for instance|"#
      + #"in contrast|meanwhile|ideally|obviously|frankly|on the other hand|in practice|of course) (?=\w)"#)
  private static let aside = pattern(#"\b(then|and) of course (?=\w)"#)
  private static let explanation = pattern(#"^(The (?:main |biggest )?thing is) (?=I |we |they )"#)
  private static let condition = pattern(#"(?i)^(?:if|when|once|unless|although|even though|as soon as|while) "#)
  private static let clause = #"(?:i|you|we|they|he|she|it)['’](?:ll|d|ve|re|m|s)\b|"#
    + #"(?:(?:i|you|we|they|he|she|it|there) |(?:the|my|your|our|their|this|that) "#
    + #"(?:(?!(?:it|i|we|they|you|he|she|there|the|when|but) )[a-z]+ ){1,3})"#
    + #"(?:am|is|are|was|were|has|have|can|will|would|should|could|might|do|did|got|"#
    + #"(?:can|won|wouldn|shouldn|couldn|don|doesn|didn|isn|aren)['’]t|"#
    + #"gets?|goes|go|starts?|ends?|works?|fits?|looks?|seems?|takes?|needs?)\b"#
  private static let secondSubject = pattern("(?i) (?=" + clause + ")")
  private static let link = pattern(
    #"(?i)\b(?:and|or|but|that|what|how|where|when|because|if|while|before|after|until|to|into|of|for|from|on|at|in|"#
      + #"with|by|about|think|know|say|see|tell|believe|thought|wish|hope|want|mean|feel|sure|like|whether)$"#)
  private static let contrast = pattern(#"(?i)(?<=[\w%]) but (?:then |now |sometimes |still |also )?(?="# + clause + ")")
  private static let exception = pattern(#"(?i)\b(?:all|anything|nothing|everything|everyone|anyone|nobody)$"#)

  private static let greeting = pattern(#"^(?:Hi|Hello|Hey|Dear) (?:[A-Z][a-z'’-]+|everyone|folks|team), "#)
  private static let closing = pattern(#"(?i)^(?:thanks|thank you|(?:I )?look forward|talk to you|see you|best regards)\b"#)
  private static let pivot = pattern(
    #"(?i)^(?:by the way|on (?:another|a different) note|separately|changing (?:topics|the subject)|oh,? and|"#
      + #"as for|as far as [^,]{1,45} go(?:es)?(?=,)|(?:the other|one more|another) thing (?:i|we)|"#
      + #"there['’]s one more thing|i (?:also|nearly forgot to|almost forgot to)|we should also)\b"#)
  private static let transition = pattern(
    #"(?i)^(?:but|however|and then,? (?:do|should|would)|so (?:if|think|imagine)|for example|for instance|"#
      + #"the (?:only )?exception|except (?:when|that)|the (?:other|main|biggest) (?:issue|thing|reason|difference)|"#
      + #"on the other hand|as well as|meanwhile|in contrast|in practice|one more thing)\b"#)
  private static let request = pattern(
    #"(?i)^(?:please|let me know|take a look|what i(?:['’]d| would) like you to|(?:can|could|would) you|i need you to)\b"#)
  private static let plan = pattern(#"(?i)^(?:(?:i|we)(?:['’]ll| will| can)|(?:i['’]m|we['’]re) going to)\b"#)

  static func apply(_ text: String, paragraphs: Bool) -> String {
    guard !text.isEmpty, !text.contains(where: \.isNewline), !text.has(protected),
      text.first?.isWhitespace == false, text.last?.isWhitespace == false else { return text }
    var draft = text.replacing(fragment, with: "$1 ")
    if draft.words >= 8 {
      draft = draft.replacing(continuation, with: " ").replacing(compound, with: "$1 ")
    }
    let gaps = gap.matches(in: draft, range: draft.bounds)
    var start = draft.startIndex
    var sentences: [String] = []
    var separators: [String] = []
    for hit in gaps {
      guard let range = Range(hit.range, in: draft) else { return text }
      sentences.append(String(draft[start..<range.lowerBound]))
      separators.append(String(draft[range]))
      start = range.upperBound
    }
    sentences.append(String(draft[start...]))
    var prefix = ""
    let email = paragraphs && sentences.count >= 3 && sentences.last!.has(closing)
    if email, let salutation = sentences[0].firstRange(greeting) {
      prefix = String(sentences[0][salutation].dropLast()) + "\n\n"
      sentences[0].removeSubrange(salutation)
    }

    var result = prefix
    var sentenceCount = 0
    var wordCount = 0
    for (i, part) in sentences.enumerated() {
      let sentence = punctuate(part)
      if i > 0 {
        let newTopic = sentence.has(pivot)
        let question = sentence.hasSuffix("?") && !sentence.lowercased().hasPrefix("if ")
        let shift = wordCount >= 16 && (sentence.has(transition) || question)
        let ending = i >= sentences.count - 2 && sentence.has(plan)
        let requestBreak = sentenceCount >= 2 && (question || sentence.has(request) || ending)
        let signature = !prefix.isEmpty && i == sentences.count - 1
        if paragraphs && (signature || newTopic || (!result.hasSuffix("?") && (shift || requestBreak))) {
          result += "\n\n"
          sentenceCount = 0
          wordCount = 0
        } else {
          result += separators[i-1]
        }
      }
      result += sentence
      sentenceCount += 1
      wordCount += sentence.words
    }
    return result
  }

  private static func punctuate(_ part: String) -> String {
    var s = part
    if s.has(lowercaseStart), let initial = s.first, let end = s.last, ".!?".contains(end) {
      s.replaceSubrange(...s.startIndex, with: initial.uppercased())
    }
    if s.has(question) {
      if s.last == "." { s = String(s.dropLast()) + "?" }
      s = s.replacing(alternate, with: ", or ")
    }
    if s.has(condition) {
      // A probable second subject starts the main clause. Don't split
      // between a linking word and the clause it introduces.
      let head = String(s.components(separatedBy: " but ")[0])
      if !head.contains(where: { ",;:".contains($0) }) {
        for hit in secondSubject.matches(in: head, range: head.bounds) {
          guard let gap = Range(hit.range, in: s) else { continue }
          let left = String(s[..<gap.lowerBound])
          guard left.words >= 3 else { continue }
          if left.words <= 15 && !left.has(link) {
            s.insert(",", at: gap.lowerBound)
          }
          break
        }
      }
    } else if !s.hasSuffix("?"), let split = s.firstRange(observation),
      s[..<split.lowerBound].split(separator: " ").count >= 14
    {
      s.replaceSubrange(split, with: ". And ")
    }
    for hit in contrast.matches(in: s, range: s.bounds).reversed() {
      guard let split = Range(hit.range, in: s) else { continue }
      let left = String(s[..<split.lowerBound])
      if left.words >= 3 && !left.has(exception) { s.insert(",", at: split.lowerBound) }
    }
    return s.replacing(lead, with: "$1, ").replacing(aside, with: "$1, of course, ")
      .replacing(explanation, with: "$1, ")
  }
}

private extension String {
  var bounds: NSRange { NSRange(startIndex..., in: self) }
  var words: Int { split(whereSeparator: \.isWhitespace).count }
  func has(_ pattern: NSRegularExpression) -> Bool {
    pattern.firstMatch(in: self, range: bounds) != nil
  }
  func firstRange(_ pattern: NSRegularExpression) -> Range<String.Index>? {
    pattern.firstMatch(in: self, range: bounds).flatMap { Range($0.range, in: self) }
  }
  func replacing(_ pattern: NSRegularExpression, with replacement: String) -> String {
    pattern.stringByReplacingMatches(in: self, range: bounds, withTemplate: replacement)
  }
}
