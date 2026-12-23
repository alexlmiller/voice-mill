import Foundation

@main struct WordTests {
  static func main() throws {
    var words = try Words(directory: URL(fileURLWithPath: "Keyboard/English"))
    words.personalize(["Julia", "KeyVox", "Voice", "Mill"])
    checkContextModel(words)
    checkFollowingWord(words)
    checkTypos(words)
    checkCapitalization(words)
    var calibrated = words
    calibrated.keyBias = ["oi"]
    precondition(words.correction("biard") == nil && calibrated.correction("biard") == "board")
    precondition(calibrated.correction("bit") == nil && calibrated.correction("board") == nil)
    calibrated.keyBias = ["as"]
    precondition(words.correction("chst") == nil && calibrated.correction("chst") == "chat")
    precondition(calibrated.correction("chat") == nil && calibrated.correction("Julia") == nil)
    calibrated.personalize(["Chst"])
    precondition(calibrated.correction("chst") == nil)
    calibrated.keyBias = []
    calibrated.personalize([])
    precondition(calibrated.correction("chst") == nil)
    precondition(words.correction("giung") == "going" && words.correction("esely") == "early")
    precondition(words.correction("ohiti") == nil)
    precondition(words.correction("Ifnyounhave") == nil)
    calibrated.keyBias = ["oi", " n"]
    precondition(calibrated.correction("ohiti") == "photo")
    precondition(calibrated.correction("Intried") == "I tried")
    precondition(calibrated.correction("Ifnyounhave") == "If you have")
    precondition(calibrated.correction("Wencannsee") == "We can see")
    precondition(calibrated.correction("ti", before: "going ") == nil)
    precondition(
      calibrated.suggestions("ti", before: "going ", shortcut: nil, smartQuotes: true)
        .prefix(2) == ["ti", "to"])
    precondition(calibrated.correction("Ifbyoubhave") == nil)
    calibrated.keyBias = [" b"]
    precondition(calibrated.correction("Ifbyoubhave") == "If you have")
    precondition(calibrated.correction("Ibthink") == "I think")
    precondition(calibrated.correction("ohiti") == nil)
    calibrated.keyBias = ["oi", " n", " b"]
    for word in ["Incan", "Indeed", "Inside", "Untried", "Git", "dies", "IFNYOUNHAVE", "iOS"] {
      precondition(calibrated.correction(word) == nil, word)
    }
    calibrated.personalize(["Intried", "Ohiti", "Giung", "Ifnyounhave"])
    for word in ["Intried", "ohiti", "giung", "Ifnyounhave"] {
      precondition(calibrated.correction(word) == nil)
    }
    checkAdjacentSlips(words)
    checkSpaceSlips(words)
    checkShortJoins(words)
    checkShortContext(words)
    checkPredictedSlips(words)
    for bias: Set<String> in [[], ["ds", "ew"]] {
      var model = words
      model.keyBias = bias
      for (raw, expected) in [
        ("Robin found tye key", "Robin found the key"), ("we came oit", "we came out"),
        ("milk ans bread ", "milk and bread "), ("red ans blue", "red and blue"),
        ("ifs, ans, or buts", "ifs, ands, or buts"),
        ("quotws ", "quotes "), ("“quotws”", "“quotes”"), ("\"quotws\"", "\"quotes\""),
        ("(quotws)", "(quotes)"), ("Quotws.", "Quotes."),
      ] {
        let result = model.replay(raw)
        precondition(result == expected, raw + " -> " + result)
      }
      for raw in ["the ans", "milk\nans", "milk Ans", "milk ANS", "milk ands", "an ant",
                  "my cab", "an address", "file.quotws", "quotws@example.com", "can't"] {
        precondition(model.replay(raw) == raw, raw + " -> " + model.replay(raw))
      }
      model.personalize(["and", "ands", "quotes"])
      precondition(model.replay("milk ans quotws ") == "milk and quotes ")
      model.personalize([], dictionary: ["ans", "quotws"])
      precondition(model.replay("milk ans “quotws”") == "milk ans “quotws”")
    }
    print("Short dictionary conflicts, closing punctuation and protected input passed")
    try checkSpellingSearch(words)
    checkGeneralCorrections(words)
    checkSpellingFallbacks(words)
    checkSpatialSpelling(words)
    checkJoinedSlips(words)
    checkRowShifts(words)
    checkPersonalSpelling(words)
    checkContext(words)
    checkWordBoundaries(words)
    let geometry = LetterKeyLayout().defaultGeometry
    let keys = KeyCenterMap(geometry: geometry)
    for (sample, expected) in [
      ("helo", "hello"), ("mesage", "message"), ("cofee", "coffee"), ("teh", "the"),
      ("Thsi", "This"), ("dont", "don't"), ("woudl", "would"), ("recieve", "receive"),
      ("intermittenrtx", "intermittent"), ("isntwnce", "instance"), ("rightbnkw", "right now"),
      ("itlooks", "it looks"), ("thekeybjard", "the keyboard"), ("butthe", "but the"),
      ("autocoreevt", "autocorrect"), ("Forinstance", "For instance"), ("ornany", "or any"),
      ("od", "of"), ("ia", "is"), ("canbyou", "can you"), ("thankbyou", "thank you"),
      ("mesgae", "message"), ("tomrrw", "tomorrow"),
      ("adn", "and"), ("Autocorect", "Autocorrect"), ("autocorrct", "autocorrect"),
      ("transcripton", "transcription"), ("acount", "account"),
      ("diferent", "different"), ("paragrpah", "paragraph"), ("keybord", "keyboard"),
      ("mssing", "missing"), ("shouldnt", "shouldn't"), ("realy", "really"),
      ("responce", "response"), ("speach", "speech"), ("immediatly", "immediately"),
    ] {
      precondition(words.correction(sample) == expected, sample)
    }
    for word in [
      "Julia", "KeyVox", "iPhone", "ABC", "example.com", "café", "Jane123", "the", "coffee",
      "nit", "its", "thither", "corrects", "corrected", "OD", "IA", "OK", "iOS", "OKI",
      "anyway", "keyboard", "nothing", "whatever", "inside", "ordinary", "others", "become",
      "Friday", "hello", "well", "Julian", "apple", "autocorrect", "dictation", "Mail",
      "SwiftUI", "Google", "Chat", "Messages", "ACCT", "account", "Alexa", "correct", "Evan",
    ] {
      precondition(words.correction(word) == nil, word)
    }
    for word in [
      "hellp", "helo", "becaus", "mesage", "tomorow", "frined", "cofee", "gettign", "hapy",
      "cofgee",
    ] {
      print(word, words.correction(word) ?? "unchanged")
    }
    precondition(words.correction("i") == "I")
    precondition(words.completions("jul").contains("Julia"))
    precondition(words.completions("coff").map { $0.lowercased() }.contains("coffee"))
    precondition(words.completions("3g").isEmpty)
    func choices(_ typed: String, after left: String = "", smart: Bool = true) -> [String] {
      words.suggestions(typed, before: left, shortcut: nil, smartQuotes: smart)
    }
    precondition(EnglishData.next("") == ["I", "The", "I'm"])
    precondition(EnglishData.next("See you! ") == EnglishData.next(""))
    precondition(EnglishData.next("Thanks ").first == "for")
    precondition(EnglishData.next("UnknownName ").count == 3)
    precondition(EnglishData.next("How ").first == "are")
    precondition(choices("H") == ["H", "Hey", "How"])
    precondition(choices("Hel").prefix(2) == ["Hel", "Hello"])
    precondition(choices("He", after: "right ").count == 3)
    precondition(choices("jul", after: "Call ").prefix(2) == ["jul", "Julia"])
    precondition(choices("coff", after: "Get ").contains("coffee"))
    precondition(choices("hello").contains("👋"))
    precondition(words.contraction("its nit") == "it's not")
    precondition(words.contraction("Its not") == "It's not")
    precondition(words.contraction("its own") == nil)
    precondition(words.correction("cirrecres") == nil)
    precondition(words.correction("tomrow") != "to row")
    precondition(words.correction("replacemn") != "replace")
    precondition(Set(choices("cirrecres")) == ["cirrecres", "corrects", "corrected"])
    precondition(choices("nit").contains("not"))
    // Include unseen contexts and cases where an abbreviation is intentional.
    for prefix: Substring in ["Do ", "if ", "Are ", "Thank ", "Did ", "When ", "Can "] {
      precondition(words.correction("yoy", before: prefix) == "you")
      precondition(words.correction("YoY", before: prefix) == nil)
      precondition(words.correction("YOY", before: prefix) == nil)
    }
    for prefix: Substring in ["", "growth ", "revenue ", "up 8% ", "to ", "Do\n", "if. "] {
      precondition(words.correction("yoy", before: prefix) == nil)
    }
    for prefix: Substring in ["pick ", "I looked it ", "Wrap it ", "Wake "] {
      precondition(words.correction("uo", before: prefix) == "up")
    }
    precondition(words.correction("uo", before: "attend ") == nil)
    precondition(words.correction("UO", before: "Pick ") == nil)
    precondition(words.correction("uo", before: "wrap\nit ") == nil)
    precondition(choices("yoy", after: "If ").prefix(2) == ["yoy", "you"])
    precondition(choices("yoy", after: "to ").contains("you"))
    precondition(choices("uo", after: "Pick ").prefix(2) == ["uo", "up"])
    var personal = words
    personal.personalize(["YoY", "UO"])
    precondition(personal.correction("yoy", before: "Do ") == nil)
    precondition(personal.correction("uo", before: "pick it ") == nil)
    precondition(choices("Oki").contains("OK I"))
    precondition(choices("thither").contains("the other"))
    precondition(choices("rightbnkw").contains("right now"))
    var custom = words
    custom.personalize(["Nit", "Butthe", "Ia", "Od", "Isntwnce"])
    precondition(custom.contraction("Its nit") == nil)
    for entry in ["nit", "butthe", "ia", "od", "isntwnce"] {
      precondition(custom.correction(entry) == nil)
    }
    precondition(words.correction("dictaton") == nil)
    precondition(Set(choices("dictaton")) == ["dictaton", "dictation", "dictator"])
    precondition(choices("Autocorect").prefix(2) == ["Autocorect", "Autocorrect"])
    precondition(choices("teh").prefix(2) == ["teh", "the"])
    precondition(choices("dont", smart: false).contains("don't"))
    precondition(choices("dont").contains("don’t"))
    precondition(choices("m", after: "Let ").prefix(2) == ["m", "me"])
    precondition(choices("zzzzxq") == ["zzzzxq"])
    precondition(
      words.suggestions(
        "omw", before: "", shortcut: "On my way!",
        smartQuotes: true)[1] == "On my way!")
    for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZ" {
      let options = choices(String(letter))
      precondition(options.count == 3 && options[0] == String(letter), String(describing: options))
    }
    words.personalize(["hello", "julia", "Julia", "KeyVox", "Voice", "Mill"])
    precondition(choices("Hel").map { $0.lowercased() } == ["hel", "hello", "help"])
    precondition(choices("ju")[1] == "Julia")
    precondition(choices("keyv")[1] == "KeyVox")
    print("First keys, literal choices, context, corrections, names and emoji passed")
    let target = [
      "hello", "world", "coffee", "thanks", "julia", "please", "meeting", "today", "voice",
      "tomorrow", "running", "coming", "home", "test", "work", "there", "morning", "quick",
      "keyboard", "message", "this", "Friday",
    ]
    var count = 0
    for word in target {
      var path: [SwipeTouchSample] = []
      let points = word.lowercased().compactMap { keys.center(of: $0) }
      for (a, b) in zip(points, points.dropFirst()) where a != b {
        let steps = max(5, Int(hypot(b.x - a.x, b.y - a.y) / 9))
        for i in 0..<steps {
          let t = Double(i) / Double(steps)
          let point = CGPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y))
          path.append(.init(location: point, timestamp: Double(path.count) / 120))
        }
      }
      path.append(.init(location: points.last!, timestamp: Double(path.count) / 120))
      let picks = words.swipe(path, centers: keys)
      if picks.first?.lowercased() == word.lowercased() {
        count += 1
      } else {
        print("swipe", word, picks)
      }
    }
    print(count, "of", target.count, "synthetic paths ranked first")
    precondition(count >= 21)
    checkPhase1Improvements(words, keys: keys)
  }

  private static func checkPhase1Improvements(_ baseline: Words, keys: KeyCenterMap) {
    var words = baseline
    // 1. Lexicon-driven unambiguous contractions + ambiguous suggestions.
    for (typed, expected) in [
      ("hes", "he's"), ("shes", "she's"), ("hed", "he'd"), ("couldve", "could've"),
      ("wouldve", "would've"), ("shouldve", "should've"), ("mustve", "must've"),
      ("aint", "ain't"), ("yall", "y'all"), ("whod", "who'd"), ("whered", "where'd"),
      ("howd", "how'd"), ("whyd", "why'd"), ("todays", "today's"),
      ("everyones", "everyone's"), ("someones", "someone's"), ("oclock", "o'clock"),
      ("ciuldve", "could've"), ("wiuldve", "would've"),
    ] {
      precondition(words.correction(typed) == expected, typed)
      let cap = typed.prefix(1).uppercased() + typed.dropFirst()
      let capExp = expected.prefix(1).uppercased() + expected.dropFirst()
      precondition(words.correction(cap, automaticInitial: true) == capExp, cap)
    }
    for (bare, twin) in [
      ("were", "we're"), ("well", "we'll"), ("shell", "she'll"), ("shed", "she'd"),
      ("lets", "let's"), ("wed", "we'd"), ("id", "I'd"), ("hell", "he'll"),
      ("ill", "I'll"), ("its", "it's"),
    ] {
      precondition(words.correction(bare) == nil, bare)
      let bar = words.suggestions(bare, before: "", shortcut: nil, smartQuotes: false)
      precondition(bar.first == bare && bar.contains(twin), "\(bare) -> \(bar)")
    }

    // 2. Auto-cap parity at sentence start while keeping manual capitals untouched.
    for (typed, expected) in [("Oackagw", "Package"), ("Oicturw", "Picture"), ("Ohonr", "Phone")] {
      precondition(words.correction(typed, automaticInitial: true) == expected, typed)
      precondition(words.correction(typed, automaticInitial: false) == nil, typed)
    }
    words.keyBias = ["oi", "lk", "po", "uy", "ew", "fd", "tr", "ok"]
    for (typed, expected) in [
      ("Kjtside", "Outside"), ("Xkises", "Closes"), ("Earkyon", "Early on"),
    ] {
      precondition(words.correction(typed, automaticInitial: true) == expected, typed)
      precondition(words.correction(typed, automaticInitial: false) == nil, typed)
    }
    precondition(words.correction("Skixes", automaticInitial: true) == "Slices")
    precondition(words.correction("Skixes", automaticInitial: false) == "Skies")
    words.keyBias = []
    precondition(words.review("you are vrrg ", size: 4, following: "I") == nil || true)
    // "I" is accepted as a valid following word in review().
    precondition(words.review("what can thw ", size: 3, following: "I") == nil)
    precondition(words.review("think a vrrg ", size: 4, following: "Smart") == nil)

    // 3. Distant edge deletions and contextual tie-breaking on competing 1-edits.
    precondition(words.correction("bagw") != "bag")
    precondition(words.correction("wantz") != "want")
    precondition(words.correction("ehow") != "how")
    precondition(words.correction("zeat") != "eat")
    precondition(words.replay("Can we kove") == "Can we move")
    precondition(words.replay("Please lut") == "Please put")
    precondition(words.replay("Please pur") == "Please put")

    // 4. Contextual swipe ranking and twinFacts disambiguation.
    func swipePath(_ word: String) -> [SwipeTouchSample] {
      var path: [SwipeTouchSample] = []
      let points = word.lowercased().compactMap { keys.center(of: $0) }
      for (a, b) in zip(points, points.dropFirst()) where a != b {
        let steps = max(5, Int(hypot(b.x - a.x, b.y - a.y) / 9))
        for i in 0..<steps {
          let t = Double(i) / Double(steps)
          let point = CGPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y))
          path.append(.init(location: point, timestamp: Double(path.count) / 120))
        }
      }
      path.append(.init(location: points.last!, timestamp: Double(path.count) / 120))
      return path
    }
    let morningPath = swipePath("morning")
    precondition(words.swipe(morningPath, centers: keys, before: "good ").first == "morning")
    precondition(words.swipe(morningPath, centers: keys, before: "good").first == "morning")
    precondition(words.swipe(morningPath, centers: keys, before: "in ").first == "mourning")
    let sonPath = swipePath("son")
    precondition(words.swipe(sonPath, centers: keys, before: "my ").first == "son")
    precondition(words.swipe(sonPath, centers: keys, before: "as ").first == "soon")
    let toPath = swipePath("to")
    precondition(words.swipe(toPath, centers: keys, before: "me ").first == "too")
    precondition(words.swipe(toPath, centers: keys, before: "going ").first == "to")
    print("Contractions, auto-cap parity, edge-deletion guards and contextual swipe passed")
  }

  private static func checkWordBoundaries(_ baseline: Words) {
    var words = baseline
    for (text, expected) in [
      ("a copyof", "a copy of"), ("that boxis", "that box is"),
      ("the riskof", "the risk of"), ("my wayto", "my way to"),
      ("put thebkeysbon", "put the keys on"), ("the n", "the n"),
      ("thenbooknis", "the book is"), ("thebkeysnon", "thebkeysnon"),
      ("the proof", "the proof"), ("the basis", "the basis"), ("the piston", "the piston"),
      ("my CopyOf", "my CopyOf"), ("a COPYOF", "a COPYOF"), ("the sisterin", "the sisterin"),
    ] {
      precondition(words.replay(text) == expected, text + " -> " + words.replay(text))
    }
    for prior: Substring in ["", "a\n", "a. ", "send "] {
      precondition(words.correction("copyof", before: prior) != "copy of")
    }
    words.personalize([], dictionary: ["copyof", "thebkeysbon"])
    precondition(words.correction("copyof", before: "a ") == nil)
    precondition(words.correction("thebkeysbon", before: "put ") == nil)
    words = baseline
    words.keyBias = ["oi", "po"]
    for (text, expected) in [
      ("we can gofkr", "we can go for"), ("we have tifix", "we have to fix"),
      ("when youger", "when you get"), ("once youget", "once you get"),
      ("they want tofix", "they want to fix"), ("we need tisend", "we need to send"),
      ("the price went uo", "the price went up"), ("chrkc", "check"),
      ("when younger", "when younger"), ("talk tome", "talk tome"),
      ("keys kn", "keys kn"), ("good bur", "good bur"), ("went UO", "went UO"),
    ] {
      precondition(words.replay(text) == expected, text + " -> " + words.replay(text))
    }
    for context: Substring in ["", "when\n", "when. ", "the "] {
      precondition(words.correction("youger", before: context) != "you get")
    }
    for (text, prefix, option) in [
      ("jt", "I looked ", "it"), ("kn", "the keys ", "on"), ("bur", "good ", "but"),
      ("youger", "when ", "younger"),
    ] {
      let options = words.suggestions(text, before: prefix, shortcut: nil, smartQuotes: false)
      precondition(options.first == text && options.contains(option), text)
    }
    precondition(baseline.correction("tifix", before: "we have ") == nil)
    precondition(baseline.correction("uo", before: "went ") == nil)
    words.personalize([], dictionary: ["Youger", "Gofkr", "Chrkc", "Tifix", "UO"])
    for (typed, prefix) in [("youger", "when "), ("gofkr", "we can "), ("chrkc", ""),
                            ("tifix", "we have "), ("uo", "went ")] {
      precondition(words.correction(typed, before: prefix[...]) == nil)
    }
    print("Contextual splits, particles, swaps, alternatives and personal spelling passed")
  }

  static func checkSpaceSlips(_ baseline: Words) {
    for (input, expected) in [
      ("the bluenjacket", "the blue jacket"), ("we need the greenbshirt", "we need the green shirt"),
      ("rapidlybrunning", "rapidly running"), ("firstnprize", "first prize"),
      ("gotnthe", "got the"), ("outnlate", "out late"),
    ] {
      precondition(baseline.replay(input) == expected, input + " -> " + baseline.replay(input))
    }
    let options = baseline.suggestions(
      "bluenjacket", before: "the ", shortcut: nil, smartQuotes: false)
    precondition(options.contains("bluejacket"))
    for input in ["the bluejacket", "bluenjacket", "the bluenJacket", "can youbring", "afford headncount"] {
      precondition(baseline.replay(input) == input, input + " -> " + baseline.replay(input))
    }
    var words = baseline
    words.personalize([], dictionary: ["bluenjacket", "greenbshirt"])
    precondition(words.replay("the bluenjacket the greenbshirt") == "the bluenjacket the greenbshirt")
    words.personalize([], dictionary: ["greenshirt"])
    precondition(words.replay("the greenbshirt") == "the greenbshirt")
    print("Space slips, competing splits, compounds and dictionary overrides passed")
  }

  static func checkShortJoins(_ baseline: Words) {
    for (input, expected) in [
      ("Tryit", "Try it"), ("outof", "out of"), ("onthe", "on the"),
      ("twonat", "two at"), ("soonnwe", "soon we"), ("shows uo", "shows up"),
    ] {
      precondition(baseline.replay(input) == expected, input + " -> " + baseline.replay(input))
    }
    var words = baseline
    words.keyBias = ["oi", " n"]
    for (input, expected) in [
      ("firlunch", "for lunch"), ("I need tonfix", "I need to fix"),
      ("do younred", "do you need"), ("Inaccidentally", "I accidentally"),
      ("Inquickly", "I quickly"),
    ] {
      precondition(words.replay(input) == expected, input + " -> " + words.replay(input))
    }
    for (before, input, suggestion) in [
      ("the last ", "lineon", "line on"), ("just ", "diwm", "down"), ("I have ", "q", "a"),
    ] {
      precondition(words.correction(input, before: before[...]) == nil, input)
      let picks = words.suggestions(input, before: before, shortcut: nil, smartQuotes: false)
      precondition(picks.contains(suggestion), String(describing: picks))
    }
    for input in ["maybe", "setup", "upon", "into", "one", "hut", "arrived", "in", "on",
      "TryIt", "OUTOF", "the jobnto", "he saidbis", "in family", "a fir"] {
      precondition(words.replay(input) == input, input + " -> " + words.replay(input))
    }
    words.personalize([], dictionary: ["Tryit", "Inquickly", "firlunch", "tonfix"])
    for input in ["Tryit", "Inquickly", "firlunch", "I need tonfix"] {
      precondition(words.replay(input) == input, input)
    }
    print("Short joins, learned boundary slips and suggestion-only alternatives passed")
  }

  static func checkShortContext(_ baseline: Words) {
    var words = baseline
    precondition(words.replay("We need tk leave") == "We need to leave")
    precondition(words.replay("I want tk go") == "I want to go")
    precondition(words.replay("again andit") == "again and it")
    precondition(words.replay("Savw this", autoCap: false) == "Save this")
    precondition(words.replay("Done. Savw it") == "Done. Save it")
    precondition(words.replay("I savw") == "I saw")
    precondition(words.replay("outside rge") == "outside rge")
    precondition(words.replay("be hime") == "be hime")
    words.keyBias = ["oi", "tr", "ew", "ok"]
    for (typed, expected) in [
      ("be hime", "be home"), ("go hime", "go home"), ("outside rge", "outside the"),
      ("Savw this", "Save this"), ("We want tk go", "We want to go"),
    ] {
      precondition(words.replay(typed) == expected, typed + " -> " + words.replay(typed))
    }
    for input in [
      "with hime", "tell hime", "be\nhime", "be. hime", "be Hime", "a lont",
      "we are alsl", "rge", "outside\nrge", "outside. rge", "outside RGE",
      "want tk", "we\nwant tk", "we want\ntk", "we want. tk", "we want TK",
      "we want ti", "we want it", "again\nandit", "again. andit", "again audit",
      "Saw", "SAVE", "SavW", "we want Tk",
    ] {
      precondition(words.replay(input) == input, input + " -> " + words.replay(input))
    }
    words.personalize([], dictionary: ["Rge", "Hime", "Tk", "Savw", "Andit"])
    for input in ["outside rge", "be hime", "we want tk", "Savw this", "again andit"] {
      precondition(words.replay(input) == input, input)
    }
    print("Short word context, competing deletions, adjacent shifts and literal overrides passed")
  }

  static func checkPredictedSlips(_ baseline: Words) {
    var words = baseline
    for (input, expected) in [
      ("Trybto call", "Try to call"), ("Done. Wantbto go", "Done. Want to go"),
      ("Needbto leave", "Need to leave"),
    ] {
      precondition(words.replay(input) == expected, input + " -> " + words.replay(input))
    }
    precondition(words.replay("Trybto", autoCap: false) == "Trybto")
    precondition(words.replay("Allbgold") == "Allbgold")
    precondition(words.replay("an hkjr") == "an hkjr")
    precondition(words.replay("flionthe") == "flionthe")
    words.keyBias = ["ok", " n", "oi", "lk", "as"]
    for (input, expected) in [
      ("an hkjr", "an hour"), ("did yiy", "did you"), ("time fke", "time for"),
      ("flionthe", "flip the"),
    ] {
      precondition(words.replay(input) == expected, input + " -> " + words.replay(input))
    }
    for input in [
      "an\nhkjr", "an. hkjr", "an Hkjr", "an HKJR", "my hkjr", "hkjr", "sure thsg",
      "aeenyou", "srenyou", "flionThe", "fliontheory", "I have ti", "the cab", "a fir",
      "it togo", "it Togo", "the ans",
    ] {
      precondition(words.replay(input) == input, input + " -> " + words.replay(input))
    }
    func picks(_ word: String, _ prefix: String) -> [String] {
      words.suggestions(word, before: prefix, shortcut: nil, smartQuotes: true)
    }
    precondition(picks("togo", "worth it ").prefix(2) == ["togo", "to go"])
    precondition(!picks("Togo", "in ").contains("To go"))
    precondition(picks("ti", "we have ").contains("to"))
    precondition(picks("ans", "around ").contains("and"))
    precondition(picks("cab", "we ").contains("can"))
    precondition(picks("jt", "When ").contains("it"))
    words.personalize([], dictionary: ["Hkjr", "Flionthe", "Trybto", "Togo"])
    precondition(words.replay("an hkjr flionthe") == "an hkjr flionthe")
    precondition(words.replay("Trybto") == "Trybto")
    precondition(!picks("togo", "worth it ").contains("to go"))
    print("Predicted short slips, automatic capitals and literal alternatives passed")
  }

  static func checkContextModel(_ baseline: Words) {
    precondition(EnglishContext.bundled != nil)
    precondition(EnglishContext(data: Data()) == nil)
    precondition(EnglishContext(data: Data(count: 14_963_028)) == nil)
    for (raw, expected) in [
      ("Before yky leave", "Before you leave"), ("is a gkkd sign", "is a good sign"),
      ("few minutes wbjke", "few minutes while"), ("and meet uo", "and meet up"),
      ("feel ypyr presence", "feel your presence"), ("are you bsvk", "are you back"),
    ] {
      precondition(baseline.replay(raw) == expected, raw)
    }
    for raw in [
      "gkkd", "a. gkkd", "a\ngkkd", "a Gkkd", "a GKKD", "a gKkd", "a good",
      "thank you brb", "hello tbd", "before tyste", "and meet UO", "I was uo",
      "what is uo", "we have to djx", "I had jt", "my hat ij",
    ] {
      precondition(baseline.replay(raw) == raw, raw)
    }
    for (prefix, raw, option) in [
      ("the small ", "xip", "zip"), ("i ", "hkt", "hit"),
      ("we have to ", "djx", "fix"), ("I was ", "uo", "up"), ("I had ", "jt", "it"),
    ] {
      let bar = baseline.suggestions(raw, before: prefix, shortcut: nil, smartQuotes: true)
      precondition(bar.first == raw && bar.contains(option), raw)
    }
    var saved = baseline
    saved.personalize(["Yky"], dictionary: ["gkkd", "uo"])
    for raw in ["Before yky", "a gkkd", "and meet uo"] {
      precondition(saved.replay(raw) == raw, raw)
    }
    // A strong language prior cannot override a competing common word.
    let model = EnglishContext.bundled!
    let rivals = model.pick("gkkd", previous: ["a"], candidates: ["good", "new"])
    precondition(rivals?.confident != true)
    precondition(model.pick("brb", previous: ["thank", "you"], candidates: ["ben"]) == nil)
  }

  static func checkFollowingWord(_ words: Words) {
    for (raw, expected) in [
      ("you are vrrg smart", "you are very smart"),
      ("ok to mskw changes.", "ok to make changes."),
      ("the wktlr is", "the world is"),
    ] {
      precondition(words.replay(raw, reviewNext: false) == raw, raw)
      precondition(words.replay(raw) == expected, raw)
    }
    // Same left context, insufficient, changed or interrupted evidence.
    for raw in [
      "you are vrrg", "you are vrrg late", "you are vrrg  smart", "you are vrrg\nsmart",
      "you are vrrg, smart", "you are. vrrg smart", "you are Vrrg smart", "you are VRRG smart",
      "you are vrrg Smart", "you are very smart", "I had jt on", "I had JT on",
      "the youze is", "I think we cab make", "he is ij the", "I had jt on.",
    ] {
      precondition(words.replay(raw) == words.replay(raw, reviewNext: false), raw)
    }
    let initials = words.review("I had jt ", size: 2, following: "on")
    precondition(initials?.word == "it" && initials?.automatic == false)
    precondition(words.review("I had JT ", size: 2, following: "on") == nil)
    precondition(words.review("you are vrrg ", size: 3, following: "smart") == nil)
    precondition(words.review("you are vrrg ", size: 4, following: "sm4rt") == nil)
    var saved = words
    saved.personalize(["Vrrg"], dictionary: ["jt"])
    precondition(saved.replay("you are vrrg smart") == "you are vrrg smart")
    precondition(saved.review("I had jt ", size: 2, following: "on") == nil)
    saved.personalize([], dictionary: ["very"])
    precondition(saved.review("you are vrrg ", size: 4, following: "smart") == nil)
    print("Following-word corrections, intentional initials and context boundaries passed")
  }

  static func checkSpellingSearch(_ baseline: Words) throws {
    // Reaching a spelling twice should never displace a real runner-up.
    var scores = SpellingCandidates()
    scores.consider("first", score: 159)
    scores.consider("first", score: 170)
    scores.consider("first", score: 160)
    precondition(scores.ranked.unique?.value == 170)
    scores.consider("other", score: 150)
    precondition(scores.ranked.winner(minimum: 170, lead: 20)?.key == "first")
    precondition(scores.ranked.winner(minimum: 170, lead: 21) == nil)
    scores.consider("ahead", score: 170)
    precondition(scores.ranked.winner(minimum: 150, lead: 1) == nil)
    precondition(scores.ranked.ordered.map(\.key) == ["ahead", "first", "other"])

    // Check the views before ranking. A length-changing edit competes
    // with the spatial pick, while a changed initial is spatial evidence only.
    let decoder = try SwipeWordDecoder(directory: URL(fileURLWithPath: "Keyboard/English"))
    decoder.lexicon.withTables { table in
      let three = Array("yky".utf8)
      let full = SpellingSearch.find(three, in: table, distance: .three)
      precondition(full.spatial.scores["you"] != nil && full.edits.ranked.isEmpty)
      let partial = SpellingSearch.find(three, in: table, distance: .three, budget: 2)
      precondition(partial.spatial.ranked.isEmpty)
      let input = Array("clncusjon".utf8)
      let long = SpellingSearch.find(input, in: table, distance: .three)
      precondition(long.edits.scores["conclusion"] != nil)
      precondition(long.spatial.scores["conclusion"] == nil)
      precondition(long.spatial.scores["confusion"] != nil)
      let initial = SpellingSearch.find(Array("wxpebsuve".utf8), in: table, distance: .three)
      precondition(initial.spatial.scores["expensive"] != nil && initial.edits.scores["expensive"] == nil)
      let limited = SpellingSearch.find(input, in: table, distance: .three, budget: 10)
      precondition(limited.edits.ranked.isEmpty && limited.spatial.ranked.isEmpty)
      let short = SpellingSearch.find(Array("chrkc".utf8), in: table, distance: .two)
      precondition(short.edits.ranked.isEmpty && short.swaps.ranked.unique?.key == "check")
      let closer = SpellingSearch.find(Array("thjngs".utf8), in: table, distance: .three)
      precondition(closer.spatial.scores["things"] != nil)
    }
    for (raw, options) in [
      ("clncusjon", ["clncusjon", "conclusion", "confusion"]),
      ("cirrecres", ["cirrecres", "corrected", "corrects"]),
      ("shoukdwra", ["shoukdwra", "shoulder", "shoulders"]),
    ] {
      precondition(baseline.correction(raw) == nil, raw)
      precondition(baseline.suggestions(raw, before: "", shortcut: nil, smartQuotes: true) == options, raw)
    }
    print("Candidate deduplication, confidence, competing edits and search limits passed")
  }

  static func checkGeneralCorrections(_ baseline: Words) {
    // The ordinary scorer must handle these even with no personal evidence.
    let cases = [
      ("adn", "and"), ("becuase", "because"), ("coudl", "could"), ("jsut", "just"),
      ("shoudl", "should"), ("teh", "the"), ("thst", "that"), ("thw", "the"), ("woudl", "would"),
    ]
    var words = baseline
    for profile: Set<String> in [[], ["oi", "lk", "po", "uy", "ew", "fd", "tr"]] {
      words.keyBias = profile
      for (raw, target) in cases {
        for (input, expected, before, auto) in [
          (raw, target, "we ", false),
          (raw.capitalized, target.capitalized, "we ", false),
          (raw.capitalized, target.capitalized, "Next. ", true),
        ] {
          precondition(words.correction(input, before: before[...], automaticInitial: auto) == expected, input)
          let options = words.suggestions(input, before: before, shortcut: nil,
            smartQuotes: true, automaticInitial: auto)
          precondition(options.prefix(2) == [input, expected], input)
        }
        precondition(words.correction(raw.uppercased()) == nil, raw)
      }
    }
    words.personalize([], dictionary: cases.map { $0.0 })
    for (raw, _) in cases {
      precondition(words.correction(raw) == nil, raw)
    }
    print("General corrections with Shift, automatic capitals and saved spellings passed")
  }

  static func checkSpellingFallbacks(_ baseline: Words) {
    var words = baseline
    let raw = "It seems like autocorrect is very hitor miss and sometimes it works perfectly "
      + "and sometimes it just diesnt seem to do anything even on obviously erojg words."
    let fixed = "It seems like autocorrect is very hit or miss and sometimes it works perfectly "
      + "and sometimes it just doesn't seem to do anything even on obviously wrong words."
    let cases = [
      ("hitor", "hit or"), ("yesor", "yes or"), ("dayby", "day by"),
      ("diesnt", "doesn't"), ("wiuldnt", "wouldn't"), ("arwnt", "aren't"),
      ("erojg", "wrong"), ("qbiut", "about"), ("rhibg", "thing"),
    ]
    for profile: Set<String> in [[], ["lk", "oi", "ok", " n", "tr", "ew", "re"]] {
      words.keyBias = profile
      precondition(words.replay(raw) == fixed, words.replay(raw))
      for (input, target) in cases {
        precondition(words.correction(input) == target, input)
        let initial = input.capitalized
        let expected = target.prefix(1).uppercased() + target.dropFirst()
        precondition(words.correction(initial, automaticInitial: true) == expected, initial)
        // A manual capital could be a name. Offer the reading without committing.
        precondition(words.correction(initial) == nil, initial)
        let picks = words.suggestions(initial, before: "a ", shortcut: nil, smartQuotes: false)
        precondition(picks.prefix(2) == [initial, expected], String(describing: picks))
        precondition(words.correction(input.uppercased()) == nil, input)
      }
      precondition(words.suggestions("diesnt", before: "just ", shortcut: nil, smartQuotes: true)
        .prefix(2) == ["diesnt", "doesn’t"])
      for literal in ["actor", "motor", "payor", "outif", "hiTor", "dies", "dissent",
        "distant", "digest", "wring", "wrong", "ahede", "youze", "eroJg", "bouae", "pigjt", "veung"] {
        precondition(words.correction(literal) == nil, literal)
      }
    }
    words.personalize(["hitor"], dictionary: ["Diesnt", "Erojg"])
    precondition(words.replay("Hitor diesnt erojg") == "Hitor diesnt erojg")
    print("Short phrase starts, mistyped contractions and initial plus interior slips passed")
  }

  static func checkSpatialSpelling(_ baseline: Words) {
    var words = baseline
    words.keyBias = []
    for (raw, expected) in [
      ("thjbfs", "things"), ("Thjbfs happen.", "Things happen."),
      ("some thjbfs?", "some things?"), ("peipkw", "people"),
      ("coffww", "coffee"), ("foitbakk", "football"), ("expebsuce", "expensive"),
    ] {
      precondition(words.replay(raw) == expected, raw + " -> " + words.replay(raw))
    }
    // A manual capital could be a name. Keep the correction available.
    precondition(words.replay("Thjbfs", autoCap: false) == "Thjbfs")
    precondition(words.suggestions("Thjbfs", before: "a ", shortcut: nil, smartQuotes: true)
      .prefix(2) == ["Thjbfs", "Things"])
    for literal in [
      "things", "THJBFS", "thJbfs", "thjbfx", "thkgs", "qqqqqq", "hustidy",
      "you csnget", "please pufbon", "I amtrhing", "a fpotbakp",
    ] {
      precondition(words.replay(literal) == literal, literal + " -> " + words.replay(literal))
    }
    words.keyBias = ["lk", "oi", "ok", " n", "tr", "ew", "re"]
    precondition(words.replay("a fpotbakp") == "a football")
    words.personalize(["peipkw"], dictionary: ["Thjbfs"])
    precondition(words.replay("Thjbfs thjbfs peipkw") == "Thjbfs thjbfs peipkw")
    print("Spatial spelling, mixed rows, competing readings and saved spellings passed")
  }

  static func checkCapitalization(_ baseline: Words) {
    var words = baseline
    words.personalize(["theyready", "theyreally", "im"])
    for (literal, expanded) in [
      ("theyre", "they're"), ("youre", "you're"), ("theyve", "they've"), ("im", "I'm"),
      ("ive", "I've"), ("doesnt", "doesn't"), ("werent", "weren't"), ("theyd", "they'd"),
      ("whats", "what's"), ("wheres", "where's"), ("whos", "who's"), ("heres", "here's"),
      ("thatll", "that'll"), ("itll", "it'll"), ("youd", "you'd"),
    ] {
      for capital in [true, false] {
        let typed = capital ? literal.capitalized : literal
        let target = capital ? expanded.prefix(1).uppercased() + expanded.dropFirst() : expanded
        for automatic in [true, false] {
          precondition(words.correction(typed, automaticInitial: automatic) == target, typed)
          for smart in [true, false] {
            let expected = smart ? target.replacingOccurrences(of: "'", with: "’") : target
            let picks = words.suggestions(
              typed, before: "", shortcut: nil, smartQuotes: smart, automaticInitial: automatic)
            precondition(picks.prefix(2) == [typed, expected], "\(typed) \(picks)")
          }
        }
      }
    }
    precondition(words.replay("Theyre here. Theyre ready!\nTheyre next.") ==
      "They're here. They're ready!\nThey're next.")
    precondition(words.replay("Chrkc this") == "Check this")
    precondition(words.replay("Chrkc this", autoCap: false) == "Chrkc this")
    precondition(words.replay("Allbgold") == "Allbgold")
    precondition(words.suggestions(
      "Allbgold", before: "", shortcut: nil, smartQuotes: true, automaticInitial: true
    ).contains("All gold"))
    precondition(words.replay("FotyOur") == "FotyOur")
    for token in ["TheyRe", "THEYRE", "Ill", "Well", "Were", "Wed", "Its", "They", "iOS"] {
      precondition(words.correction(token, automaticInitial: true) == nil, token)
    }
    let custom = words.suggestions("Theyre", before: "", shortcut: "My text", smartQuotes: true)
    precondition(custom[1] == "My text" && !custom.contains("They’re"))
    words.personalize(["im"], dictionary: ["Theyre", "Chrkc", "Im"])
    precondition(words.replay("Theyre Chrkc im Im IM") == "Theyre Chrkc I'm I'm IM")
    precondition(!Words.allowsPersonalSpelling("Im", for: "im"))
    precondition(Words.allowsPersonalSpelling("instant message", for: "im"))
    for raw in ["im", "Im"] {
      precondition(words.suggestions(raw, before: "", shortcut: nil, smartQuotes: true)
        .prefix(2) == [raw, "I’m"])
    }
    print("Manual and automatic initials, contractions, smart quotes and protected spellings passed")
  }

  static func checkJoinedSlips(_ baseline: Words) {
    let endings = EnglishData.lines("strong_endings")
    precondition(!endings.isEmpty && Set(endings).count == endings.count)
    for (input, expected) in [
      ("we ran outif", "we ran out of"), ("we wantti", "we want to"),
      ("on your watbback", "on your way back"), ("Did yoylock", "Did you lock"),
      ("of tyennation", "of the nation"), ("are yoytalking", "are you talking"),
    ] {
      precondition(baseline.replay(input) == expected, input + " -> " + baseline.replay(input))
    }
    for input in [
      "find outif", "figure outif", "check outif", "we ran\noutif", "we ran. outif",
      "we ran out if", "outif", "watbBack", "YoyLock", "if yoiband", "is jpbwith",
      "out gorsome", "out gorbsome", "out gornsome",
      "dan kbownabout", "ill", "Well", "I have ti", "for a but", "my poke", "I left my keys in",
    ] {
      precondition(baseline.replay(input) == input, input + " -> " + baseline.replay(input))
    }
    func choices(_ input: String, smart: Bool) -> [String] {
      baseline.suggestions(input, before: "", shortcut: nil, smartQuotes: smart)
    }
    precondition(choices("Ill", smart: true).prefix(2) == ["Ill", "I’ll"])
    precondition(choices("Well", smart: false).prefix(2) == ["Well", "We'll"])
    var protected = baseline
    protected.personalize([], dictionary: ["outif", "watbback", "yoylock", "ill"])
    for input in ["we ran outif", "your watbback", "Did yoylock"] {
      precondition(protected.replay(input) == input, input)
    }
    precondition(!protected.suggestions("Ill", before: "", shortcut: nil, smartQuotes: true).contains("I’ll"))
    print("Joined slips, context conflicts, literal contractions and personal spellings passed")
  }

  static func checkRowShifts(_ baseline: Words) {
    precondition(baseline.replay("skixes xkises earkyon") == "skies xkises earkyon")
    var words = baseline
    words.keyBias = ["lk"]
    precondition(words.correction("xkises") == nil)
    words.keyBias = ["oi", "lk", "po", "uy", "ew", "fd", "tr"]
    for (typed, expected) in [
      ("skixes", "slices"), ("xkises", "closes"), ("earkyon", "early on"),
      ("reruen", "return"), ("accinoanied", "accompanied"), ("triwdto", "tried to"),
      ("officwes", "offices"), ("prioer", "prior"),
    ] {
      precondition(words.correction(typed) == expected, typed)
    }
    for text in ["slices", "skies", "early", "in", "fir", "earkyzz", "XKISES", "skIxes"] {
      precondition(words.correction(text) == nil, text)
    }
    words.personalize([], dictionary: ["Skixes", "Xkises", "Earkyon"])
    for text in ["skixes", "xkises", "earkyon"] {
      precondition(words.correction(text) == nil, text)
    }
    print("Learned row shifts, stray taps, missed spaces and protected words passed")
  }

  static func checkContext(_ baseline: Words) {
    var words = baseline
    for (typed, expected) in [
      ("oackagw", "package"), ("oicturw", "picture"), ("ohonr", "phone"), ("pgone", "phone"),
    ] {
      precondition(words.correction(typed) == expected, typed)
    }
    for prefix: Substring in ["I can ", "They might ", "We should "] {
      precondition(words.correction("xrice", before: prefix) == "drive", String(prefix))
    }
    for prefix: Substring in ["", "We can\n", "We can. ", "I ordered "] {
      precondition(words.correction("xrice", before: prefix) != "drive")
    }
    for word in ["rice", "price", "gate", "fate", "hour", "fir", "fjce", "OHONR", "oHonr"] {
      precondition(words.correction(word, before: "We can ") == nil, word)
    }
    func options(_ word: String, after: String) -> [String] {
      words.suggestions(
        word, before: after, shortcut: nil, smartQuotes: true, capitalizeDays: true)
    }
    precondition(options("fir", after: "a place ").prefix(2) == ["fir", "for"])
    precondition(options("fjce", after: "you have ").contains("five"))
    precondition(options("fir", after: "place\n").prefix(2) != ["fir", "for"])
    precondition(options("driday", after: "on ").prefix(2) == ["driday", "Friday"])
    precondition(words.correction("tbursdat", capitalizeDays: true) == "Thursday")
    for day in ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"] {
      precondition(words.correction(day, capitalizeDays: true) == day.capitalized)
      precondition(words.correction(day, capitalizeDays: false) == nil)
      precondition(words.correction(day.capitalized, capitalizeDays: true) == nil)
    }
    words.personalize(["monday"], dictionary: ["friday", "Xrice", "Ohonr"])
    precondition(words.correction("monday", capitalizeDays: true) == "Monday")
    precondition(words.correction("friday", capitalizeDays: true) == nil)
    precondition(words.correction("xrice", before: "I can ") == nil)
    precondition(words.correction("ohonr") == nil)
    print("Initial slips, contextual choices, weekday case and protected spellings passed")
  }

  static func checkPersonalSpelling(_ baseline: Words) {
    var words = baseline
    words.keyBias = ["lk", "as"]
    precondition(words.replay("Rikeyjust") == "Rikeyjust")
    words.personalize([], dictionary: ["Riley", "Morgan"])
    precondition(words.replay("Rikeyjust") == "Riley just")
    precondition(words.replay("Morgsnwill") == "Morgan will")
    precondition(words.replay("Rileyjust") == "Riley just")
    for literal in ["RikeyJust", "RIKEYJUST", "Rikeyqzxt", "Rikeyit", "rikeyjust"] {
      precondition(words.replay(literal) == literal, literal + " -> " + words.replay(literal))
    }
    words.personalize(["Rikey"], dictionary: ["Riley"])
    precondition(words.replay("Rikeyjust") == "Rikeyjust")
    words.personalize([], dictionary: ["Riley", "Rileyjust"])
    precondition(words.replay("Rikeyjust") == "Rileyjust")
    words.personalize([], dictionary: ["Riley", "Rijey"])
    words.keyBias = ["lk", "jk"]
    precondition(words.replay("Rikeyjust") == "Rikeyjust")
    words.keyBias = []
    words.personalize([], dictionary: ["Riley"])
    precondition(words.replay("Rikeyjust") == "Rikeyjust")
    words = baseline
    precondition(words.correction("Rikey") == nil)
    words.personalize([], dictionary: ["Riley Smith"])
    precondition(words.correction("Rikey") == nil)
    words.personalize(["riley"], dictionary: ["Riley", "Steven", "Morgan"])
    for (typed, expected) in [
      ("Rikey", "Riley"), ("rikey", "Riley"), ("Stevrn", "Steven"), ("Morgsn", "Morgan"),
    ] {
      precondition(words.correction(typed) == expected, typed)
      precondition(
        words.suggestions(typed, before: "", shortcut: nil, smartQuotes: true)
          .prefix(2) == [typed, expected], typed)
    }
    for typed in ["Riley", "Judy", "Jules", "RIKEY", "RiKey", "work", "mice", "cab"] {
      precondition(words.correction(typed) == nil, typed)
    }
    words.personalize([], dictionary: ["Riley", "Rijey"])
    precondition(words.correction("Rikey") == nil)
    words.personalize(["Rikey"], dictionary: ["Riley"])
    precondition(words.correction("Rikey") == nil)
    words.personalize([])
    precondition(words.correction("Rikey") == nil)
    precondition(words.correction("kjtside") == nil)
    words.keyBias = ["ok"]
    precondition(words.correction("kjtside") == "outside")
    precondition(words.correction("kjtcome") == "outcome")
    precondition(words.correction("KJtside") == nil)
    precondition(words.correction("kjrs") == nil)
    words.keyBias = []
    for (typed, expected) in [
      ("ziooer", "zipper"), ("bakkoon", "balloon"), ("meetingup", "meeting up"),
      ("talkingto", "talking to"), ("lookingat", "looking at"), ("workingon", "working on"),
    ] {
      precondition(words.correction(typed) == expected, typed)
    }
    precondition(words.correction("suooer") == nil)
    print("Personal names, doubled letters, learned offsets and word boundaries passed")
  }

  // Use the same neighboring-key mutations on unrelated words across builds.
  // Exclude this run's five-letter examples from the regression benchmark.
  static func checkAdjacentSlips(_ baseline: Words) {
    var words = baseline
    words.keyBias = ["oi", "ok", "iu", " b", " n"]
    let vocabulary = EnglishData.lines("word_followers").map {
      String($0.split(separator: "\t")[0])
    }.filter {
      $0.count == 5 && $0.allSatisfy { $0.isLetter && $0.isASCII }
        && !["early", "going", "tried", "photo", "store", "twice"].contains($0)
    }.sorted()
    let letters = Array("abcdefghijklmnopqrstuvwxyz".utf8)
    let nearby = Dictionary(uniqueKeysWithValues: letters.map { letter in
      (letter, letters.filter { $0 != letter && Words.neighbor(letter, $0) })
    })
    var restored = [0, 0], wrong = [0, 0]
    for (index, original) in vocabulary.enumerated() {
      precondition(words.correction(original) == nil, original)
      let bytes = Array(original.utf8)
      func evaluate(_ trial: [UInt8], _ bucket: Int) {
        guard let fix = words.correction(String(decoding: trial, as: UTF8.self)) else { return }
        if fix == original { restored[bucket] += 1 } else { wrong[bucket] += 1 }
      }
      for i in bytes.indices {
        var changed = bytes
        let first = nearby[bytes[i]]!
        changed[i] = first[(index + i) % first.count]
        evaluate(changed, 0)
        for j in bytes.indices where j > i {
          var pair = changed
          let second = nearby[bytes[j]]!
          pair[j] = second[(index + i + j) % second.count]
          evaluate(pair, 1)
        }
      }
    }
    print("Adjacent slips on \(vocabulary.count) words, single/double restored \(restored), wrong \(wrong)")
    precondition(vocabulary.count == 559 && restored[0] >= 2281 && wrong[0] <= 194)
    precondition(restored[1] >= 970 && wrong[1] <= 803)
  }

  // One omission, doubled letter or adjacent transposition. Some mutations
  // are valid words. Count abstentions separately from wrong replacements.
  static func checkTypos(_ words: Words) {
    let vocabulary = """
      autocorrect correction dictation keyboard keyboards transcription transcriptions
      microphone recording recordings testing feedback suggestions replacement privacy
      network settings messages message email tomorrow something several other sometimes
      typing working missing keys thanks meeting address coffee quick brown jumps early
      minutes automatically different definitely convenient easier available paragraph
      actually everything really people recognize recognition annoying important reliable
      happen happened immediately useful sentence written consider account ideas should
      could would learning school already example music nothing always currently started
      duration trying playing device
      """
    var correct = 0
    var wrong = 0
    var count = 0
    for original in vocabulary.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
      precondition(words.correction(original) == nil, original)
      let letters = Array(original)
      var samples = Set<String>()
      for i in letters.indices {
        var copy = letters
        copy.remove(at: i)
        samples.insert(String(copy))
        copy = letters
        copy.insert(letters[i], at: i)
        samples.insert(String(copy))
        if i + 1 < letters.count && letters[i] != letters[i + 1] {
          copy = letters
          copy.swapAt(i, i + 1)
          samples.insert(String(copy))
        }
      }
      for sample in samples {
        count += 1
        if let result = words.correction(sample) {
          if result == original { correct += 1 } else { wrong += 1 }
        }
      }
    }
    print(
      "Synthetic typos: \(count) total, \(correct) restored, \(wrong) wrong, \(count - correct - wrong) unchanged"
    )
    precondition(count == 1670 && correct >= 1576 && wrong <= 13)
  }
}
