import Foundation

/// Infer a single list from punctuated dictation. Words come from the original
/// slices, including qualifications and closing remarks. No generated summary.
enum SmartLists {
  private static let protected = try! NSRegularExpression(
    pattern: #"[\r\n\u2028\u2029"\x60“”‘@_/\\{}=<>]|(?<!\w)['’]|\b(?:Mr|Ms|Dr|Mrs|Prof|St|[A-Z])\. |[a-zA-Z]\.[a-zA-Z]|--\w|(?:^| )\d+[.)] "#)
  private static let boundary = try! NSRegularExpression(pattern: #"(?<=[.!?:]) +"#)
  private static let closing = try! NSRegularExpression(
    pattern: #"(?i)^(?:thanks|thank you|let me know|if (?:we|you|that)|that(?:['’]s| should)|can you|could you|I(?:['’]m|['’]ll| think| can)|we can|anyway|separately|once (?:I|we|that|those)|after that|see you|talk to you)\b"#)
  private static let ordinals = "first second third fourth fifth sixth seventh eighth ninth tenth".components(separatedBy: " ")
  private static let numbers = "one two three four five six seven eight nine ten".components(separatedBy: " ")
  private static let marker = try! NSRegularExpression(
    pattern: #"(?i)^("# + ordinals.joined(separator: "|") + "|number (?:" + numbers.joined(separator: "|") + #"|10|[1-9]))([,:]?) +(\S.*)$"#)
  private static let count = try! NSRegularExpression(
    pattern: #"(?i)\b("# + numbers.dropFirst().joined(separator: "|") + #"|[2-9]|10|a couple of|a few) (things|tasks|items|steps|questions|issues|points)\b"#)
  private static let intent = try! NSRegularExpression(
    pattern: #"(?:^|, so |\. (?:And )?|,? and |,? )((?:Then,? (?:of course,? )?)?(?:I|[Ww]e)(?:['’](?:m|re))? (?:number (?:one|1) )?(?:(?:definitely|also|still|probably) )?(?:going to )?(?:need|want|have) to )(?=[a-zA-Z])"#)
  private static let quantity = try! NSRegularExpression(pattern: #", (?:and )?| and (?=(?:a|an|some|two|three|\d+) )"#)

  static func apply(_ text: String) -> String {
    guard text.utf8.count >= 12, text.first?.isWhitespace == false, text.last?.isWhitespace == false,
          !has(protected, text) else { return text }
    let parts = split(text, at: boundary)
    let markers = parts.indices.compactMap { i -> (Int, [String])? in
      guard let fields = captures(marker, parts[i]) else { return nil }
      return (i, fields)
    }
    if markers.count >= 2 { return ordered(parts, markers) ?? text }
    if let tasks = repeatedIntent(text, parts) { return tasks }
    guard markers.isEmpty, parts.count >= 2 else { return text }
    return prices(parts) ?? shopping(parts) ?? introduced(parts) ?? text
  }

  private static func ordered(_ parts: [String], _ markers: [(Int, [String])]) -> String? {
    let start = markers[0].0
    let cue = start > 0 ? captures(count, parts[start - 1]) : nil
    if let cue, let expected = value(cue[0]), expected != markers.count { return nil }
    let last = markers[markers.count - 1].0 + 1
    let end = parts.indices.dropFirst(last).first { has(closing, parts[$0]) } ?? parts.count
    // Without a clear ending, do not pull the rest of the message into a step.
    guard last == parts.count || end < parts.count else { return nil }
    var items = [String]()
    for (n, entry) in markers.enumerated() {
      let (i, fields) = entry
      let label = fields[0].lowercased()
      let explicit = label.hasPrefix("number ")
      let index = explicit ? value(String(label.dropFirst(7))) : ordinals.firstIndex(of: label).map { $0 + 1 }
      guard index == n + 1 else { return nil }
      if !explicit && fields[1].isEmpty && cue == nil {
        guard markers.count >= 3, !matches(fields[2], #"(?i)^(?:place|time|day|floor|class|person|grade|prize|round|year|week|month|quarter|choice)\b"#)
        else { return nil }
      }
      let stop = n + 1 < markers.count ? markers[n + 1].0 : end
      items.append(([fields[2]] + parts[(i + 1)..<stop]).joined(separator: " "))
    }
    return render(parts[..<start].joined(separator: " "), items, parts[end...].joined(separator: " "), numbered: true)
  }

  private static func value(_ label: String) -> Int? {
    if label.lowercased() == "a couple of" { return 2 }
    return Int(label) ?? numbers.firstIndex(of: label.lowercased()).map { $0 + 1 }
  }

  // Speakers sometimes mark only the first task and repeat the same frame.
  // Require three independent clauses and distinguish embedded obligations.
  private static func repeatedIntent(_ text: String, _ parts: [String]) -> String? {
    guard text.contains(" to ") else { return nil }
    let end = parts.indices.dropFirst().first { has(closing, parts[$0]) } ?? parts.count
    let body = parts[..<end].joined(separator: " ")
    let hits = intent.matches(in: body, range: NSRange(body.startIndex..., in: body))
    guard hits.count >= 3, let first = Range(hits[0].range(at: 1), in: body)?.lowerBound else { return nil }
    var head = String(body[..<first])
    let firstOnly = head == "First, " || head.hasSuffix(". First, ")
    let numbered = body[first...].hasPrefix("I number ") || body[first...].hasPrefix("We number ")
    if firstOnly {
      head.removeLast("First, ".count)
    } else if numbered && head.hasSuffix(", so ") {
      head.removeLast(", so ".count)
    } else if !head.isEmpty && !head.hasSuffix(". ") { return nil }
    if !firstOnly && !numbered && !(has(count, head) || matches(head, #"(?i)\b(?:tasks|plan|list|agenda)\b"#)) {
      return nil
    }
    if let cue = captures(count, head), let expected = value(cue[0]), hits.count != expected { return nil }
    var items = [String]()
    for (n, hit) in hits.enumerated() {
      guard let range = Range(hit.range, in: body), let start = Range(hit.range(at: 1), in: body)?.lowerBound
      else { return nil }
      let separator = body[range.lowerBound..<start]
      if n > 0 && separator == " " {
        guard firstOnly, !matches(items[n-1], #"(?i)\b(?:why|because|when|how|what|if|that|say|know|or|and|before|after|so|until|whether|think|explain)\.$"#)
        else { return nil }
      }
      let stop = n + 1 < hits.count ? Range(hits[n + 1].range, in: body)?.lowerBound : body.endIndex
      guard let stop, start < stop else { return nil }
      var item = String(body[start..<stop])
      if n == 0 && numbered {
        item = item.replacingOccurrences(of: #"^(I|We) number (?:1|one) "#, with: "$1 ", options: .regularExpression)
      }
      if n == hits.count - 1, let qualifier = item.range(
        of: #"\. (?:In general|As usual|For now)\.$"#, options: .regularExpression) {
        item = String(item[..<qualifier.lowerBound]) + " " + item[qualifier].dropFirst(2).lowercased()
      }
      guard !matches(item, #"[.!?:] |[,:;?-]$"#) else { return nil }
      items.append(item.hasSuffix(".") || item.hasSuffix("!") ? item : item + ".")
    }
    return render(head.trimmingCharacters(in: .whitespaces), items, parts[end...].joined(separator: " "), numbered: true)
  }

  private static func prices(_ p: [String]) -> String? {
    guard (p.count == 3 || (p.count == 4 && has(closing, p[3]))),
          matches(p[0], #"(?i)\b(?:two|2) (?:options|choices|alternatives)\b"#),
          p[1...2].allSatisfy({ matches($0, #"(?i)(?:[$€£]\d|\b\d+(?:\.\d+)? (?:dollars?|euros?|pounds?|each|(?:per|an?) (?:pound|ounce|kg|kilo|liter|gallon|unit|item))\b)"#) })
    else { return nil }
    return render(p[0], Array(p[1...2]), p.dropFirst(3).joined())
  }

  private static func shopping(_ p: [String]) -> String? {
    if let lead = p[0].range(of: #"(?i)^(?:for |about )?(?:grocery shopping|groceries|shopping|the shopping list), "#, options: .regularExpression) {
      var items = [String]()
      for (i, part) in p.enumerated() {
        let item = i == 0 ? String(part[lead.upperBound...]) : part
        if matches(item, #"(?i)\b(?:need(?:ed)?|pick up|buy|grab)\b"#) {
          items.append(item)
        } else if !items.isEmpty && matches(item, #"(?i)^(?:also )?(?:ideally|especially|preferably|if possible)\b"#) {
          items[items.count - 1] += " " + item
        } else {
          return items.count >= 3 ? render(String(p[0][lead].dropLast(2)), items, p[i...].joined(separator: " ")) : nil
        }
      }
      return items.count >= 3 ? render(String(p[0][lead].dropLast(2)), items, "") : nil
    }
    guard p.count == 2 || has(closing, p[2]),
          let lead = p[0].range(of: #"(?i)^(?:(?:let['’]s|please|we need to|I (?:want|need) to) )?(?:go ahead and )?(?:buy|pick up|grab) "#, options: .regularExpression),
          matches(p[1], #"(?i)^(?:(?:we|I) )?(?:also |definitely )?need (?!to )"#) else { return nil }
    let first = String(p[0][lead.upperBound...])
    guard first.components(separatedBy: ", ").count >= 3 else { return nil }
    let items = [first, p[1]].flatMap { split($0.hasSuffix(".") ? String($0.dropLast()) : $0, at: quantity) }
    guard items.allSatisfy({ !$0.isEmpty && $0.split(separator: " ").count <= 7 &&
      !matches($0, #"(?i)^(?:too|also|thanks|as well|though|please)$|\b(?:then|when|if|but|or|you)\b|[?!]"#) }) else { return nil }
    return render(String(p[0][lead].dropLast()), items, p.dropFirst(2).joined(separator: " "))
  }

  private static func introduced(_ p: [String]) -> String? {
    for i in p.indices.dropLast() {
      guard matches(p[i], #"(?i)\b(?:here(?:['’]s| is| are)|we (?:still )?need|I (?:have|need|wrote down)|there are|the following)\b"#)
      else { continue }
      let cue = captures(count, p[i])
      guard cue != nil || matches(p[i], #"(?i)\b(?:list(?=[:.]?$)|the following|what(?:['’]s| was| is) (?:left|on|required|needed))\b"#)
      else { continue }
      let questions = cue?[1].lowercased() == "questions"
      let expected = cue.flatMap { value($0[0]) }
      let start = i + 1
      let end = p.indices.dropFirst(start).first { questions ? !p[$0].hasSuffix("?") : has(closing, p[$0]) || p[$0].hasSuffix("?") } ?? p.count
      var items = Array(p[start..<end])
      if items.count == 1 && !questions && matches(p[i], #"(?i)\b(?:list|what was on it|the following)\b"#) {
        items = items[0].components(separatedBy: ", ")
        guard items.count >= 3, items.allSatisfy({ !$0.isEmpty && $0.split(separator: " ").count <= 8 &&
          !has(closing, $0) && !matches($0, #"(?i)\b(?:and|or|who|which|but|then|because|when)\b"#) }) else { return nil }
      }
      guard items.count >= (expected != nil || questions ? 2 : 3), expected == nil || expected == items.count else { continue }
      return render(p[...i].joined(separator: " "), items, p[end...].joined(separator: " "))
    }
    return nil
  }

  private static func render(_ intro: String, _ items: [String], _ tail: String, numbered: Bool = false) -> String {
    var result = intro.isEmpty ? "" : (intro.hasSuffix(".") ? String(intro.dropLast()) : intro)
    if !result.isEmpty {
      if let last = result.last, !":?!".contains(last) { result += ":" }
      result += "\n"
    }
    for (n, item) in items.enumerated() {
      if n > 0 { result += "\n" }
      result += numbered ? "\(n + 1). " : "- "
      if matches(item, #"^[a-z]+(?:[ .,?!]|$)"#) {
        result += item.prefix(1).uppercased() + item.dropFirst()
      } else {
        result += item
      }
    }
    if !tail.isEmpty { result += "\n\n" + tail }
    return result
  }

  private static func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: .regularExpression) != nil
  }

  private static func has(_ pattern: NSRegularExpression, _ text: String) -> Bool {
    pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
  }

  private static func captures(_ pattern: NSRegularExpression, _ text: String) -> [String]? {
    guard let hit = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (1..<hit.numberOfRanges).compactMap { Range(hit.range(at: $0), in: text).map { String(text[$0]) } }
  }

  private static func split(_ text: String, at pattern: NSRegularExpression) -> [String] {
    var start = text.startIndex
    var parts = [String]()
    for hit in pattern.matches(in: text, range: NSRange(start..., in: text)) {
      guard let range = Range(hit.range, in: text) else { return [text] }
      parts.append(String(text[start..<range.lowerBound]))
      start = range.upperBound
    }
    parts.append(String(text[start...]))
    return parts
  }
}
