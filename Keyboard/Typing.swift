import UIKit

// Only auto-edit text that we just inserted and can still verify around the
// same cursor. Keep a hash and length for taps, never a history of keystrokes.
@MainActor
final class Typing {
  private enum Carry: Equatable {
    case none, its, edited
    // Only a length. The preceding word and space fit inside Tail.left.
    case review(Int)
  }

  private struct Tail {
    let field: UUID
    let size: Int
    let hash: Int
    let left: Int
    let right: Int
    // Eligibility travels only across adjacent verified edits and is
    // discarded with this tail. The preceding text stays in the host.
    let carry: Carry
    let automaticInitial: Bool
    init(
      field: UUID, prior: String, word: String, after: String, carry: Carry = .none,
      automaticInitial: Bool = false
    ) {
      self.carry = carry
      self.automaticInitial = automaticInitial
      self.field = field
      size = word.count
      hash = word.hashValue
      left = String(prior.suffix(8)).hashValue
      right = String(after.prefix(8)).hashValue
    }
    @MainActor func match(_ proxy: UITextDocumentProxy) -> String? {
      let text = proxy.documentContextBeforeInput ?? ""
      guard KeyboardDocumentIdentifier.read(from: proxy) == field,
        proxy.selectedText?.isEmpty != false,
        text.count >= size,
        String(text.dropLast(size).suffix(8)).hashValue == left,
        String((proxy.documentContextAfterInput ?? "").prefix(8)).hashValue == right
      else { return nil }
      let suffix = String(text.suffix(size))
      return suffix.hashValue == hash ? suffix : nil
    }
  }
  private enum Edit {
    case typed(Tail)
    case next(Tail)
    case offeredPair(Tail)
    case corrected(Tail, String, String, split: Bool)
    case swiped(Tail, String, [String])
    case reverted(Tail)

    var tail: Tail {
      switch self {
      case .typed(let tail), .next(let tail), .offeredPair(let tail), .reverted(let tail),
        .corrected(let tail, _, _, _), .swiped(let tail, _, _):
        return tail
      }
    }
  }

  private lazy var words: Words? = {
    guard let dir = Bundle.main.url(forResource: "English", withExtension: nil) else { return nil }
    return try? Words(directory: dir)
  }()
  private var learned = PersonalWords()
  private var dictionary = [String]()
  private var learnEnabled = false
  var practicing = false
  func replayPractice(_ input: String) -> PracticeReplay? {
    enabled ? words?.practiceReplay(input, autoCap: autoCap, reviewNext: reviewNext) : nil
  }
  func shadowPractice(_ input: PracticeTaps, control: PracticeReplay) -> ShadowReadings? {
    guard enabled, reviewNext, let words else { return nil }
    return ShadowDecoder.decode(input, control: control, words: words)
  }
  var onCorrection: ((PracticeTrace.Correction) -> Void)?
  // A letter after an accepted correction must not wait for a Keychain
  // round trip. Serialize read-modify-write, and drop stale UI updates.
  private static let learning = DispatchQueue(label: "VoiceMill.learning", qos: .utility)
  private var session = UUID()
  func learn(_ word: String) {
    guard !practicing, learnEnabled, (2...26).contains(word.count), word.allSatisfy(\.isLetter)
    else { return }
    let token = session
    Self.learning.async { [weak self] in
      guard let settings = Vault.read(Vault.settings, initial: Preferences()),
        settings.learning != false,
        let stored = Vault.read(Vault.learned, initial: PersonalWords())
      else { return }
      var updated = stored
      updated.accept(word)
      guard updated != stored, Vault.save(Vault.learned, updated) else { return }
      DispatchQueue.main.async { [weak self, updated] in
        guard let self, self.session == token, self.learnEnabled else { return }
        self.learned = updated
        self.personalize()
      }
    }
  }
  private func personalize() {
    words?.personalize(learned.entries.map(\.word), dictionary: dictionary)
  }
  private var last: Edit?
  func applyPatterns(_ patterns: [String]?) {
    let updated = Set(patterns ?? [])
    guard words?.keyBias != updated else { return }
    words?.keyBias = updated
    // The initial layout can settle after the first keystroke. Invalidate
    // predictions, but keep the verified edit for the next key's match.
    if case .typed(let span) = last {
      remember(.typed(span))
    } else {
      clear()
    }
  }
  private var enabled = true
  private var reviewNext = true
  private var autoCap = true
  private var predict = true
  private var smart = true
  private var shortcuts = [String: String]()
  private var candidates = [String]()
  func setShortcuts(_ entries: [UILexiconEntry]) {
    shortcuts.removeAll()
    for entry in entries
    where !entry.userInput.isEmpty && entry.userInput.count <= 22
      && entry.userInput != entry.documentText && !entry.documentText.isEmpty
    {
      shortcuts[entry.userInput.lowercased()] = entry.documentText
    }
  }
  private weak var board: Board?
  private var expiry: Timer?
  private var prediction: Task<Void, Never>?
  private var revision = 0
  func setup(_ board: Board, _ prefs: Preferences, storage: Bool) {
    session = UUID()
    self.board = board
    enabled = prefs.autoFix ?? true
    reviewNext = prefs.reviewNext ?? true
    autoCap = prefs.autoCap ?? true
    predict = prefs.suggestions ?? true
    smart = prefs.smart ?? true
    shortcuts.removeAll()
    board.haptics = prefs.haptics ?? true
    dictionary = prefs.rules.map(\.intended)
    learnEnabled = storage && prefs.learning != false
    learned =
      learnEnabled
      ? Vault.read(Vault.learned, initial: PersonalWords()) ?? PersonalWords() : PersonalWords()
    personalize()
    board.swipeEnabled = words != nil
  }
  private func resetEdit() {
    prediction?.cancel()
    prediction = nil
    revision &+= 1
    expiry?.invalidate()
    last = nil
    candidates = []
  }
  func clear() {
    resetEdit()
    board?.offer([])
  }
  // Only immutable values cross threads. Obsolete lookups never touch UIKit
  // or write into a field, even when the same prefix is typed again.
  private func suggest(typed: Bool, _ lookup: @escaping @Sendable () -> [String]) {
    prediction?.cancel()
    let token = revision
    prediction = Task.detached(priority: .userInitiated) { [weak self] in
      guard !Task.isCancelled else { return }
      let picks = lookup()
      guard !Task.isCancelled else { return }
      await self?.present(picks, typed: typed, token: token)
    }
  }
  private func present(_ picks: [String], typed: Bool, token: Int) {
    guard token == revision, let board, !board.active, board.good.isHidden, last != nil else {
      return
    }
    candidates = picks
    board.offer(picks, typed: typed)
    prediction = nil
  }
  private func remember(_ state: Edit, _ buttons: [String] = []) {
    resetEdit()
    last = state
    candidates = buttons
    if case .typed = state { board?.offer(buttons, typed: true) } else { board?.offer(buttons) }
    if case .next = state, state.tail.carry == .none { return }
    expiry = .scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.clear() }
    }
  }
  private func allowsWords(_ p: UITextDocumentProxy) -> Bool {
    guard p.isSecureTextEntry != true, p.selectedText?.isEmpty != false else { return false }
    switch p.keyboardType ?? .default {
    case .default, .asciiCapable, .twitter, .webSearch: return true
    default: return false
    }
  }
  private func next(_ before: String, _ proxy: UITextDocumentProxy) -> [String] {
    guard predict, proxy.autocorrectionType != .no else { return [] }
    let words = EnglishData.next(before)
    guard smart, proxy.smartQuotesType != .no else { return words }
    return words.map { $0.replacingOccurrences(of: "'", with: "’") }
  }

  // Only suggest insertions at a word boundary. Never adopt an existing
  // word from the host as something that we can correct or replace.
  func refresh(_ p: UITextDocumentProxy) {
    guard predict, let board, !board.active, board.good.isHidden else { return }
    guard allowsWords(p), p.autocorrectionType != .no,
      let field = KeyboardDocumentIdentifier.read(from: p)
    else {
      if last != nil { clear() }
      return
    }
    if let last, last.tail.match(p) == nil { clear() }
    guard last == nil, board.status.text?.isEmpty != false else { return }
    let before = p.documentContextBeforeInput ?? ""
    let after = p.documentContextAfterInput ?? ""
    guard before.last?.isWhitespace != false,
      after.first.map({ $0.isWhitespace || ".,!?;:)]}".contains($0) }) ?? true
    else { return }
    let previous = String(before.suffix(64))
    let curly = smart && p.smartQuotesType != .no
    remember(.next(Tail(field: field, prior: before, word: "", after: after)))
    suggest(typed: false) {
      EnglishData.next(previous).map { curly ? $0.replacingOccurrences(of: "'", with: "’") : $0 }
    }
  }

  private func capitalizeDays(_ proxy: UITextDocumentProxy) -> Bool {
    guard autoCap, (proxy.autocapitalizationType ?? .sentences) != .none else { return false }
    switch proxy.keyboardType ?? .default {
    case .default, .asciiCapable, .twitter: return true
    default: return false
    }
  }
  private func typed(
    _ value: String, prior: String, after: String, field: UUID, proxy: UITextDocumentProxy,
    carry: Carry = .none, automaticInitial: Bool = false
  ) {
    let state = Edit.typed(
      Tail(
        field: field, prior: prior, word: value, after: after, carry: carry,
        automaticInitial: automaticInitial))
    guard predict, value.first?.isLetter == true, let words else {
      remember(state)
      return
    }
    // Show the literal immediately. The lexicon and spelling search must
    // never stand between a key event and proxy.insertText.
    remember(state, [value])
    let previous = String(prior.suffix(64))
    let shortcut = shortcuts[value.lowercased()]
    let curly = smart && proxy.smartQuotesType != .no
    let days = capitalizeDays(proxy)
    suggest(typed: true) {
      words.suggestions(
        value, before: previous, shortcut: shortcut, smartQuotes: curly, capitalizeDays: days,
        automaticInitial: automaticInitial)
    }
  }

  private func replace(_ old: String, _ new: String, _ proxy: UITextDocumentProxy) {
    // The unchanged prefix is already in the field. Each deletion is a
    // separate host edit, so only send the suffix that actually changed.
    let common = zip(old, new).prefix { $0 == $1 }.count
    for _ in old.dropFirst(common) { proxy.deleteBackward() }
    let suffix = new.dropFirst(common)
    if !suffix.isEmpty { proxy.insertText(String(suffix)) }
  }
  func select(_ index: Int, proxy p: UITextDocumentProxy) {
    let previous = last
    let picks = candidates
    clear()
    guard allowsWords(p) else { return }
    guard picks.indices.contains(index) else { return }
    let word = picks[index]
    let before = p.documentContextBeforeInput ?? ""
    let right = p.documentContextAfterInput ?? ""
    func commit(_ field: UUID, replacing old: String, prefix: String = "", learnWord: Bool = true) {
      let left = String(before.dropLast(old.count))
      let text = prefix + word
      if old != text { replace(old, text, p) }
      if learnWord, p.autocorrectionType != .no {
        learn(
          word.first?.isUppercase == true && old.first?.isUppercase == true
            ? word.lowercased() : word)
      }
      // Defer the space so punctuation can still attach to this word.
      let tail = Tail(field: field, prior: left, word: text, after: right)
      remember(.swiped(tail, prefix, []), next(word, p))
    }
    switch previous {
    case .offeredPair(let span):
      guard p.autocorrectionType != .no, let current = span.match(p),
        (p.keyboardType ?? .default) == .default else { return }
      if index == 0 {
        let original = String(current.dropLast())
        let text = word + " "
        replace(current, text, p)
        let tail = Tail(field: span.field, prior: String(before.dropLast(current.count)),
          word: text, after: right)
        remember(.corrected(tail, original, " ", split: false),
          ["Undo “" + original + "”"] + next(word, p).prefix(2))
      } else {
        commit(span.field, replacing: "")
      }
    case .typed(let span), .next(let span):
      guard p.autocorrectionType != .no, let current = span.match(p) else { return }
      commit(
        span.field, replacing: current,
        learnWord: current != word && shortcuts[current.lowercased()] != word)
    case .swiped(let span, let prefix, let options):
      guard let current = span.match(p) else { return }
      if options.isEmpty {
        guard p.autocorrectionType != .no else { return }
        commit(span.field, replacing: "", prefix: current.last?.isWhitespace == true ? "" : " ")
      } else {
        commit(span.field, replacing: current, prefix: prefix, learnWord: current != prefix + word)
      }
    case .corrected(let span, let original, let delimiter, let split):
      guard let current = span.match(p) else { return }
      if index == 0 {
        onCorrection?(.undone(split: split))
        replace(current, original + delimiter, p)
      } else if p.autocorrectionType != .no {
        commit(span.field, replacing: "")
      }
    default: break
    }
  }

  func swipe(
    path: [SwipeTouchSample], centers: KeyCenterMap, shifted: Bool, caps: Bool,
    proxy p: UITextDocumentProxy, insert: (String) -> Void
  ) -> Bool {
    guard allowsWords(p), let id = KeyboardDocumentIdentifier.read(from: p), let words else {
      return false
    }
    let before = p.documentContextBeforeInput ?? ""
    let after = p.documentContextAfterInput ?? ""
    var choices = words.swipe(path, centers: centers)
    // A rejected swipe must not eat the landing key.
    guard !choices.isEmpty else { return false }
    let capitalize = caps || shifted
    choices = choices.map { word in
      if caps { return word.uppercased() }
      return capitalize ? word.prefix(1).uppercased() + word.dropFirst() : word
    }
    let prefix = before.last.map { $0.isWhitespace || "([{“/".contains($0) ? "" : " " } ?? ""
    let text = prefix + choices[0]
    clear()
    insert(text)
    remember(
      .swiped(Tail(field: id, prior: before, word: text, after: after), prefix, choices), choices)
    return true
  }

  // Return true only for events fully handled here. Ordinary keys still pass
  // through the controller's correction window.
  func handle(_ key: String, proxy p: UITextDocumentProxy, tracking: Bool) -> Bool {
    guard !tracking, allowsWords(p), let id = KeyboardDocumentIdentifier.read(from: p) else {
      clear()
      return false
    }
    let previous = last
    resetEdit()
    defer { if last == nil && previous != nil { board?.offer([]) } }
    let before = p.documentContextBeforeInput ?? ""
    let after = p.documentContextAfterInput ?? ""
    if key == "delete" {
      switch previous {
      case .typed(let span):
        guard let current = span.match(p), current.count > 1, p.autocorrectionType != .no
        else { return false }
        typed(
          String(current.dropLast()), prior: String(before.dropLast(current.count)),
          after: after, field: id, proxy: p, carry: span.carry == .its ? .its : .edited,
          automaticInitial: span.automaticInitial)
        return false
      case .corrected(let span, let original, _, let split):
        guard let typed = span.match(p) else { return false }
        onCorrection?(.undone(split: split))
        replace(typed, original, p)
        remember(
          .reverted(
            Tail(
              field: id, prior: String(before.dropLast(typed.count)), word: original, after: after))
        )
        return true
      case .swiped(let span, _, _):
        guard let typed = span.match(p) else { return false }
        replace(typed, "", p)
        return true
      default: return false
      }
    }
    if case .corrected(let span, let original, let delimiter, _) = previous,
      p.autocorrectionType != .no, shortcuts[original.lowercased()] == nil,
      key.first?.isLetter == true, let corrected = span.match(p)
    {
      learn(String(corrected.dropLast(delimiter.count)).lowercased())
    }
    if case .swiped(let span, _, _) = previous, span.match(p) != nil, key.first?.isLetter == true {
      let space = before.last?.isWhitespace == true ? "" : " "
      p.insertText(space + key)
      if p.autocorrectionType != .no {
        typed(key, prior: before + space, after: after, field: id, proxy: p)
      }
      return true
    }
    guard p.autocorrectionType != .no,
      after.first.map({ $0.isWhitespace || ".,!?;:)]}".contains($0) }) ?? true
    else { return false }
    if key.count == 1, let first = key.first, first.isASCII && (first.isLetter || first.isNumber) {
      let value: String
      let left: String
      var carry = Carry.none
      let automaticInitial: Bool
      if case .typed(let span) = previous, let typed = span.match(p), typed.count < 22 {
        carry = span.carry
        automaticInitial = span.automaticInitial
        value = typed + key
        left = String(before.dropLast(typed.count))
      } else if before.last.map({ $0.isWhitespace || "([{\"“‘".contains($0) }) ?? true {
        if case .next(let span) = previous, span.carry != .none, span.match(p) != nil {
          carry = span.carry
        }
        value = key
        left = before
        automaticInitial = first.isUppercase && board?.automaticShift == true
          && (p.autocapitalizationType ?? .sentences) == .sentences
      } else {
        return false
      }
      typed(
        value, prior: left, after: after, field: id, proxy: p, carry: carry,
        automaticInitial: automaticInitial)
      return false
    }
    guard key.count == 1, let delimiter = key.first, Conventions.commitsWord(delimiter) else {
      return false
    }
    guard case .typed(let span) = previous, var typed = span.match(p) else { return false }
    let shortcut = shortcuts[typed.lowercased()]
    guard enabled || shortcut != nil else { return false }
    if key == " ", shortcut == nil, typed == "its" || typed == "Its" {
      let cursor = Tail(field: id, prior: before + " ", word: "", after: after, carry: .its)
      remember(.next(cursor), next(typed, p))
      return false
    }
    // Only a fresh pair at the end of a normal text field. A choice,
    // swipe, field change, edit or unmatched cursor loses eligibility.
    let canReview = reviewNext && enabled && after.isEmpty && (p.keyboardType ?? .default) == .default
    let prior = before.dropLast(typed.count)
    let proposed: String
    var previousWord = false
    if let shortcut {
      proposed = shortcut
    } else if span.carry == .its, typed == "nit" || typed == "not",
      let phrase = words?.contraction(String(before.suffix(typed.count + 4)))
    {
      typed = String(before.suffix(typed.count + 4))
      proposed = phrase
    } else if let correction = words?.correction(
      typed, before: prior, capitalizeDays: capitalizeDays(p),
      automaticInitial: span.automaticInitial)
    {
      proposed = correction
    } else if canReview, case .review(let size) = span.carry,
      shortcuts[String(prior.dropLast().suffix(size))] == nil,
      let fix = words?.review(prior, size: size, following: typed),
      span.match(p) == typed, p.documentContextBeforeInput == before
    {
      proposed = fix.word + " " + typed
      let pair = String(before.suffix(size + 1 + typed.count))
      if !fix.automatic {
        if predict, key == " " {
          let tail = Tail(field: id, prior: String(before.dropLast(pair.count)),
            word: pair + " ", after: after)
          remember(.offeredPair(tail), [proposed] + next(typed, p).prefix(2))
        }
        return false
      }
      typed = pair
      previousWord = true
    } else {
      if canReview, span.carry != .edited, key == " ", prior.last == " ",
        words?.canReview(typed) == true
      {
        let cursor = Tail(field: id, prior: before + " ", word: "", after: after,
          carry: .review(typed.count))
        remember(.next(cursor), next(typed, p))
      }
      return false
    }
    guard proposed != typed else { return false }
    let replacement =
      smart && p.smartQuotesType != .no && shortcut == nil
      ? proposed.replacingOccurrences(of: "'", with: "’") : proposed
    let split = onCorrection != nil && shortcut == nil && !typed.contains(" ")
      && replacement.contains(" ")
    onCorrection?(.applied(split: split, previousWord: previousWord))
    replace(typed, replacement + key, p)
    let following = key == " " ? Array(next(replacement, p).prefix(2)) : []
    remember(
      .corrected(
        Tail(
          field: id, prior: String(before.dropLast(typed.count)), word: replacement + key,
          after: after), typed, key, split: split), ["Undo “" + typed + "”"] + following)
    return true
  }
}
