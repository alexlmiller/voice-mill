import UIKit

// Only auto-edit text that we just inserted and can still verify around the
// same cursor. Keep a hash and length for taps, never a history of keystrokes.
@MainActor
final class Typing {
  private enum Carry: Equatable {
    case none, its, edited
    // Only a length. The preceding word and space fit inside Tail.left.
    case review(Int)
    case spatialReview(Int)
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
    @MainActor func match(
      field: UUID?, before text: String, after: String, selectedEmpty: Bool
    ) -> String? {
      guard field == self.field, selectedEmpty, text.count >= size,
        String(text.dropLast(size).suffix(8)).hashValue == left,
        String(after.prefix(8)).hashValue == right
      else { return nil }
      let suffix = String(text.suffix(size))
      return suffix.hashValue == hash ? suffix : nil
    }
    @MainActor func match(_ proxy: UITextDocumentProxy) -> String? {
      match(
        field: KeyboardDocumentIdentifier.read(from: proxy),
        before: proxy.documentContextBeforeInput ?? "",
        after: proxy.documentContextAfterInput ?? "",
        selectedEmpty: proxy.selectedText?.isEmpty != false)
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

  private var wordsStorage: Words?
  private var pendingKeyBias = Set<String>()
  private var words: Words? {
    get {
      if let wordsStorage { return wordsStorage }
      guard let dir = Bundle.main.url(forResource: "English", withExtension: nil),
        var loaded = try? Words(directory: dir)
      else { return nil }
      loaded.personalize(learned.entries.map(\.word), dictionary: dictionary)
      if !pendingKeyBias.isEmpty { loaded.keyBias = pendingKeyBias }
      wordsStorage = loaded
      return loaded
    }
    set { wordsStorage = newValue }
  }
  private var learned = PersonalWords()
  private var dictionary = [String]()
  private var learnEnabled = false
  var practicing = false
  func replayPractice(_ input: String) -> PracticeReplay? {
    enabled ? words?.practiceReplay(input, autoCap: autoCap, reviewNext: reviewNext) : nil
  }
  func shadowPractice(_ input: PracticeTaps, control: PracticeReplay) -> ShadowReadings? {
    guard enabled, reviewNext, let words else { return nil }
    let profile = spatialProfiles.profile(for: currentLayout)
    return SpatialDecoder.shadowReadings(
      input, control: control, words: words, profile: profile, autoCap: autoCap)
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
    guard wordsStorage != nil else { return }
    wordsStorage?.personalize(learned.entries.map(\.word), dictionary: dictionary)
  }
  private var last: Edit?
  private var spatialEnabled = true
  private var spatialProfiles = SpatialProfiles()
  private var currentLayout: TypingLayout?
  private var spatialBoxes = [Character: CGRect]()
  private var spatialGrid: SpatialDecoder.Grid?
  private var activePoints = [CGPoint?]()
  private var pendingSpatial: SpatialDecoder.PendingWord?
  private var bufferedSpatial = [String: TapOffset]()
  private var bufferedSpatialCount = 0

  private func rebuildSpatialGrid() {
    guard spatialBoxes.count == 27 else {
      spatialGrid = nil
      return
    }
    spatialGrid = SpatialDecoder.Grid(
      spatialBoxes, profile: spatialProfiles.profile(for: currentLayout))
  }

  func updateSpatialBoxes(_ boxes: [Character: CGRect]) {
    guard boxes.count == 27, boxes != spatialBoxes else { return }
    spatialBoxes = boxes
    rebuildSpatialGrid()
  }

  func applyLayout(_ layout: TypingLayout?, patterns: [String]?) {
    if layout != currentLayout {
      flushSpatial()
      currentLayout = layout
      rebuildSpatialGrid()
    }
    applyPatterns(patterns)
  }

  // Safeguarded per-layout spatial offset learning: only high-confidence,
  // unedited common dictionary words where every tap landed inside its own key.
  private func recordSpatialObservation(word: String, points: [CGPoint?]) {
    guard !practicing, learnEnabled, let layout = currentLayout, spatialBoxes.count == 27,
      points.count == word.count, word.count >= 3
    else { return }
    var offsets = [(Character, Double, Double)]()
    offsets.reserveCapacity(word.count)
    for (ch, pt) in zip(word, points) {
      guard let pt, let box = spatialBoxes[ch], box.width > 0, box.height > 0 else { return }
      let nx = Double((pt.x - box.midX) / box.width)
      let ny = Double((pt.y - box.midY) / box.height)
      guard nx.isFinite, ny.isFinite, abs(nx) <= 0.55, abs(ny) <= 0.55 else { return }
      offsets.append((ch, nx, ny))
    }
    for (ch, nx, ny) in offsets {
      let region = SpatialProfile.region(for: ch)
      guard !region.isEmpty else { continue }
      var entry = bufferedSpatial[region] ?? TapOffset()
      entry.n += 1
      entry.dx += Int((100.0 * nx).rounded())
      entry.dy += Int((100.0 * ny).rounded())
      bufferedSpatial[region] = entry
      bufferedSpatialCount += 1
    }
    if bufferedSpatialCount >= 15 {
      flushSpatial(for: layout)
    }
  }

  func flushSpatial(for layout: TypingLayout? = nil) {
    let targetLayout = layout ?? currentLayout
    guard !practicing, learnEnabled, let targetLayout, !bufferedSpatial.isEmpty else {
      bufferedSpatial.removeAll(keepingCapacity: true)
      bufferedSpatialCount = 0
      return
    }
    let batch = bufferedSpatial
    bufferedSpatial.removeAll(keepingCapacity: true)
    bufferedSpatialCount = 0
    let token = session
    Self.learning.async { [weak self] in
      guard let settings = Vault.read(Vault.settings, initial: Preferences()),
        settings.learning != false,
        var stored = Vault.read(Vault.spatial, initial: SpatialProfiles())
      else { return }
      stored.merge(batch, for: targetLayout)
      guard Vault.save(Vault.spatial, stored) else { return }
      DispatchQueue.main.async { [weak self, stored] in
        guard let self, self.session == token, self.learnEnabled else { return }
        self.spatialProfiles = stored
        self.rebuildSpatialGrid()
      }
    }
  }

  func refreshSpatialProfile() {
    guard learnEnabled || practicing else { return }
    if let stored = Vault.read(Vault.spatial, initial: SpatialProfiles()) {
      if stored != spatialProfiles {
        spatialProfiles = stored
        rebuildSpatialGrid()
      }
    }
  }

  func applyPatterns(_ patterns: [String]?) {
    let updated = Set(patterns ?? [])
    guard pendingKeyBias != updated else { return }
    pendingKeyBias = updated
    wordsStorage?.keyBias = updated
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
      let key = entry.userInput.lowercased()
      guard Words.allowsPersonalSpelling(entry.documentText, for: key) else { continue }
      shortcuts[key] = entry.documentText
    }
  }
  private weak var board: Board?
  private var expiry: Timer?
  private var prediction: Task<Void, Never>?
  private var revision = 0
  func setup(_ board: Board, _ prefs: Preferences, storage: Bool) {
    session = UUID()
    let token = session
    self.board = board
    enabled = prefs.autoFix ?? true
    spatialEnabled = prefs.spatialDecoder ?? true
    reviewNext = prefs.reviewNext ?? true
    autoCap = prefs.autoCap ?? true
    predict = prefs.suggestions ?? true
    smart = prefs.smart ?? true
    shortcuts.removeAll()
    board.haptics = prefs.haptics ?? true
    dictionary = prefs.rules.map(\.intended)
    learnEnabled = storage && prefs.learning != false
    if !learnEnabled { learned = PersonalWords() }
    if !storage { spatialProfiles = SpatialProfiles() }
    spatialBoxes = board.spatialBoxes
    rebuildSpatialGrid()
    personalize()
    let englishDir = Bundle.main.url(forResource: "English", withExtension: nil)
    board.swipeEnabled = englishDir != nil
    let needWords = wordsStorage == nil && englishDir != nil
    let readLearned = learnEnabled
    let readSpatial = storage
    guard needWords || readLearned || readSpatial else { return }
    Self.learning.async { [weak self] in
      let loadedWords = needWords ? englishDir.flatMap { try? Words(directory: $0) } : nil
      let loadedLearned =
        readLearned ? (Vault.read(Vault.learned, initial: PersonalWords()) ?? PersonalWords()) : nil
      let loadedSpatial =
        readSpatial
        ? (Vault.read(Vault.spatial, initial: SpatialProfiles()) ?? SpatialProfiles()) : nil
      DispatchQueue.main.async { [weak self] in
        guard let self, self.session == token else { return }
        if var w = loadedWords, self.wordsStorage == nil {
          w.personalize(self.learned.entries.map(\.word), dictionary: self.dictionary)
          if !self.pendingKeyBias.isEmpty { w.keyBias = self.pendingKeyBias }
          self.wordsStorage = w
        }
        if let loadedLearned, self.learnEnabled, loadedLearned != self.learned {
          self.learned = loadedLearned
          self.personalize()
        }
        if let loadedSpatial, loadedSpatial != self.spatialProfiles {
          self.spatialProfiles = loadedSpatial
          self.rebuildSpatialGrid()
        }
      }
    }
  }
  private func resetEdit() {
    prediction?.cancel()
    prediction = nil
    revision &+= 1
    expiry?.invalidate()
    last = nil
    candidates = []
    activePoints.removeAll(keepingCapacity: true)
    pendingSpatial = nil
  }
  func clear() {
    resetEdit()
    board?.offer([])
  }
  func releaseTransientState(dropWords: Bool = false) {
    clear()
    shortcuts.removeAll(keepingCapacity: false)
    if dropWords {
      wordsStorage = nil
    }
  }
  // Only immutable values cross threads. Obsolete lookups never touch UIKit
  // or write into a field, even when the same prefix is typed again.
  private func suggest(typed: Bool, _ lookup: @escaping @Sendable () -> [String]) {
    prediction?.cancel()
    let token = revision
    prediction = Task.detached(priority: .userInitiated) { [weak self] in
      if typed {
        try? await Task.sleep(for: .milliseconds(20))
      }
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
  private func allowsWords(isSecure: Bool, selectedEmpty: Bool, kind: UIKeyboardType) -> Bool {
    guard !isSecure, selectedEmpty else { return false }
    switch kind {
    case .default, .asciiCapable, .twitter, .webSearch: return true
    default: return false
    }
  }
  private func allowsWords(_ p: UITextDocumentProxy) -> Bool {
    allowsWords(
      isSecure: p.isSecureTextEntry == true,
      selectedEmpty: p.selectedText?.isEmpty != false,
      kind: p.keyboardType ?? .default)
  }
  private func next(_ before: String, _ proxy: UITextDocumentProxy) -> [String] {
    guard predict, proxy.autocorrectionType != .no else { return [] }
    let words = EnglishData.next(before)
    guard smart, proxy.smartQuotesType != .no else { return words }
    return words.map { $0.replacingOccurrences(of: "'", with: "’") }
  }

  // Only suggest insertions at a word boundary. Never adopt an existing
  // word from the host as something that we can correct or replace.
  func refresh(
    _ p: UITextDocumentProxy,
    field preField: UUID? = nil,
    before preBefore: String? = nil,
    after preAfter: String? = nil,
    selectedEmpty preSelectedEmpty: Bool? = nil,
    isSecure preIsSecure: Bool? = nil,
    kind preKind: UIKeyboardType? = nil
  ) {
    guard predict, let board, !board.active, board.good.isHidden else { return }
    let isSecure = preIsSecure ?? (p.isSecureTextEntry == true)
    let selectedEmpty = preSelectedEmpty ?? (p.selectedText?.isEmpty != false)
    let kind = preKind ?? (p.keyboardType ?? .default)
    let resolvedField = preField ?? KeyboardDocumentIdentifier.read(from: p)
    guard allowsWords(isSecure: isSecure, selectedEmpty: selectedEmpty, kind: kind),
      p.autocorrectionType != .no,
      let field = resolvedField
    else {
      if last != nil { clear() }
      return
    }
    let before = preBefore ?? (p.documentContextBeforeInput ?? "")
    let after = preAfter ?? (p.documentContextAfterInput ?? "")
    if let last,
      last.tail.match(field: field, before: before, after: after, selectedEmpty: selectedEmpty)
        == nil
    {
      clear()
    }
    guard last == nil, board.status.text?.isEmpty != false else { return }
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

  private func capitalizeDays(_ proxy: UITextDocumentProxy, kind: UIKeyboardType? = nil) -> Bool {
    guard autoCap, (proxy.autocapitalizationType ?? .sentences) != .none else { return false }
    switch kind ?? proxy.keyboardType ?? .default {
    case .default, .asciiCapable, .twitter: return true
    default: return false
    }
  }
  private func typed(
    _ value: String, prior: String, after: String, field: UUID, proxy: UITextDocumentProxy,
    kind: UIKeyboardType? = nil,
    carry: Carry = .none, automaticInitial: Bool = false,
    points: [CGPoint?] = [], pending: SpatialDecoder.PendingWord? = nil
  ) {
    let state = Edit.typed(
      Tail(
        field: field, prior: prior, word: value, after: after, carry: carry,
        automaticInitial: automaticInitial))
    guard predict, value.first?.isLetter == true, let words else {
      remember(state)
      activePoints = points
      pendingSpatial = pending
      return
    }
    // Show the literal immediately. The lexicon and spelling search must
    // never stand between a key event and proxy.insertText.
    remember(state, [value])
    activePoints = points
    pendingSpatial = pending
    let previous = String(prior.suffix(64))
    let shortcut = shortcuts[value.lowercased()]
    let curly = smart && proxy.smartQuotesType != .no
    let days = capitalizeDays(proxy, kind: kind)
    let useSpatial = spatialEnabled && enabled && shortcut == nil && value.count >= 2
    let grid = useSpatial ? spatialGrid : nil
    let pts = useSpatial ? points : []
    suggest(typed: true) {
      let picks = words.suggestions(
        value, before: previous, shortcut: shortcut, smartQuotes: curly, capitalizeDays: days,
        automaticInitial: automaticInitial)
      guard useSpatial, let context = EnglishContext.bundled else { return picks }
      let spatialPick: String? = words.withPracticeLexicon { table, names in
        var cfg = SpatialDecoder.Config.jointMerge
        cfg.lookahead = false
        cfg.merge = false
        let decoder = SpatialDecoder(
          table: table, context: context, names: names, config: cfg,
          deadline: ProcessInfo.processInfo.systemUptime + 0.03)
        return decoder.barSuggestion(
          value, points: pts, before: previous[...], grid: grid,
          automaticInitial: automaticInitial, capitalizeDays: days)
      }
      guard var pick = spatialPick else { return picks }
      if curly { pick = pick.replacingOccurrences(of: "'", with: "’") }
      guard pick != value else { return picks }
      var merged = [picks.first ?? value, pick]
      for item in picks.dropFirst() {
        if merged.count == 3 { break }
        if item.caseInsensitiveCompare(pick) != .orderedSame {
          merged.append(item)
        }
      }
      return merged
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
    var choices = words.swipe(path, centers: centers, before: before[...])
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
  func handle(
    _ key: String, at point: CGPoint? = nil, proxy p: UITextDocumentProxy, tracking: Bool,
    field preField: UUID? = nil,
    before preBefore: String? = nil,
    after preAfter: String? = nil,
    selectedEmpty preSelectedEmpty: Bool? = nil,
    isSecure preIsSecure: Bool? = nil,
    kind preKind: UIKeyboardType? = nil
  ) -> Bool {
    let isSecure = preIsSecure ?? (p.isSecureTextEntry == true)
    let selectedEmpty = preSelectedEmpty ?? (p.selectedText?.isEmpty != false)
    let kind = preKind ?? (p.keyboardType ?? .default)
    let resolvedField = preField ?? KeyboardDocumentIdentifier.read(from: p)
    guard !tracking, allowsWords(isSecure: isSecure, selectedEmpty: selectedEmpty, kind: kind),
      let id = resolvedField
    else {
      clear()
      return false
    }
    let previous = last
    let previousPoints = activePoints
    let previousPending = pendingSpatial
    resetEdit()
    defer { if last == nil && previous != nil { board?.offer([]) } }
    let before = preBefore ?? (p.documentContextBeforeInput ?? "")
    let after = preAfter ?? (p.documentContextAfterInput ?? "")
    let autocorrectOn = p.autocorrectionType != .no
    func matched(_ span: Tail) -> String? {
      span.match(field: id, before: before, after: after, selectedEmpty: selectedEmpty)
    }
    if key == "delete" {
      switch previous {
      case .typed(let span):
        guard let current = matched(span), current.count > 1, autocorrectOn else { return false }
        let keptPoints = previousPoints.count == current.count ? Array(previousPoints.dropLast()) : []
        typed(
          String(current.dropLast()), prior: String(before.dropLast(current.count)),
          after: after, field: id, proxy: p, kind: kind,
          carry: span.carry == .its ? .its : .edited,
          automaticInitial: span.automaticInitial, points: keptPoints)
        return false
      case .corrected(let span, let original, _, let split):
        guard let typed = matched(span) else { return false }
        onCorrection?(.undone(split: split))
        replace(typed, original, p)
        remember(
          .reverted(
            Tail(
              field: id, prior: String(before.dropLast(typed.count)), word: original, after: after))
        )
        return true
      case .swiped(let span, _, _):
        guard let typed = matched(span) else { return false }
        replace(typed, "", p)
        return true
      default: return false
      }
    }
    if case .corrected(let span, let original, let delimiter, _) = previous,
      autocorrectOn, shortcuts[original.lowercased()] == nil,
      key.first?.isLetter == true, let corrected = matched(span)
    {
      learn(String(corrected.dropLast(delimiter.count)).lowercased())
    }
    if case .swiped(let span, _, _) = previous, matched(span) != nil, key.first?.isLetter == true {
      let space = before.last?.isWhitespace == true ? "" : " "
      p.insertText(space + key)
      if autocorrectOn {
        typed(
          key, prior: before + space, after: after, field: id, proxy: p, kind: kind,
          points: [point])
      }
      return true
    }
    guard autocorrectOn,
      after.first.map({ $0.isWhitespace || ".,!?;:)]}".contains($0) }) ?? true
    else { return false }
    if key.count == 1, let first = key.first, first.isASCII && (first.isLetter || first.isNumber) {
      let value: String
      let left: String
      var carry = Carry.none
      let automaticInitial: Bool
      let nextPoints: [CGPoint?]
      var carriedPending: SpatialDecoder.PendingWord?
      if case .typed(let span) = previous, let typed = matched(span), typed.count < 22 {
        carry = span.carry
        automaticInitial = span.automaticInitial
        value = typed + key
        left = String(before.dropLast(typed.count))
        nextPoints =
          previousPoints.count == typed.count
          ? previousPoints + [point] : Array(repeating: nil, count: typed.count) + [point]
        if case .spatialReview = carry { carriedPending = previousPending }
      } else if before.last.map({ $0.isWhitespace || "([{\"“‘".contains($0) }) ?? true {
        if case .next(let span) = previous, span.carry != .none, matched(span) != nil {
          carry = span.carry
          if case .spatialReview = carry { carriedPending = previousPending }
        } else if case .corrected(let span, _, let delim, _) = previous, delim == " ",
          span.carry != .none, matched(span) != nil
        {
          carry = span.carry
          if case .spatialReview = carry { carriedPending = previousPending }
        }
        value = key
        left = before
        nextPoints = [point]
        automaticInitial = first.isUppercase && board?.automaticShift == true
          && (p.autocapitalizationType ?? .sentences) == .sentences
      } else {
        return false
      }
      typed(
        value, prior: left, after: after, field: id, proxy: p, kind: kind, carry: carry,
        automaticInitial: automaticInitial, points: nextPoints, pending: carriedPending)
      return false
    }
    guard key.count == 1, let delimiter = key.first, Conventions.commitsWord(delimiter) else {
      return false
    }
    guard case .typed(let span) = previous, var typed = matched(span) else { return false }
    let shortcut = shortcuts[typed.lowercased()]
    guard enabled || shortcut != nil else { return false }
    if !spatialEnabled, key == " ", shortcut == nil, typed == "its" || typed == "Its" {
      let cursor = Tail(field: id, prior: before + " ", word: "", after: after, carry: .its)
      remember(.next(cursor), next(typed, p))
      return false
    }
    // Only a fresh pair at the end of a normal text field. A choice,
    // swipe, field change, edit or unmatched cursor loses eligibility.
    let canReview = reviewNext && enabled && after.isEmpty && kind == .default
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
    } else if spatialEnabled, let words, let context = EnglishContext.bundled {
      let grid = spatialGrid
      let capDays = capitalizeDays(p, kind: kind)
      let spatialOutcome: (replacement: String?, replaceSpan: String?, prevWord: Bool, deferPending: SpatialDecoder.PendingWord?) =
        words.withPracticeLexicon { table, names in
          var cfg = SpatialDecoder.Config.jointMerge
          cfg.lookahead = canReview
          cfg.merge = canReview
          let decoder = SpatialDecoder(
            table: table, context: context, names: names, config: cfg,
            deadline: ProcessInfo.processInfo.systemUptime + 0.05)

          let lower = typed.lowercased()
          let curEligible = decoder.isEligible(typed, automaticInitial: span.automaticInitial)
          let curTaps = curEligible ? decoder.tapCosts(for: lower, points: previousPoints, grid: grid) : []

          // 1. Evaluate 1-word lookahead & extra-space merge for a preceding word.
          var reusedOpts: [SpatialDecoder.Option]?
          if canReview, case .spatialReview = span.carry, let pending = previousPending,
            shortcuts[pending.lower] == nil, prior.hasSuffix(pending.emittedWord + " ")
          {
            let f1 = table.spellingFrequency(of: Array(pending.lower.utf8)) ?? 0
            let f2 = table.spellingFrequency(of: Array(lower.utf8)) ?? 0
            let needLookahead = !pending.didAutoCorrect && pending.options.count > 1
            let needMerge = f1 < 120 || f2 < 120
            if needLookahead || needMerge {
              let leftForCur = Array(
                (pending.historyBefore
                  + pending.emittedWord.lowercased().split(separator: " ").map(String.init))
                  .suffix(2))
              let curOpts = curEligible ? decoder.shortlist(lower, taps: curTaps, left: leftForCur) : []
              var (chosenFirst, pairScore) = decoder.choose(
                lower: pending.lower, options: pending.options,
                after: pending.historyBefore, next: curOpts)
              let mergeResult = needMerge
                ? decoder.evaluateMerge(
                  pending: pending, nextWord: typed, nextOptions: curOpts,
                  chosenFirst: chosenFirst, pairScore: pairScore, grid: grid)
                : (merged: nil, suppressFirst: false)
              if let merged = mergeResult.merged {
                let pair = pending.emittedWord + " " + typed
                let finalMerged = capDays ? words.weekdayCapitalize(merged) : merged
                return (finalMerged, pair, true, nil)
              }
              if needLookahead {
                if mergeResult.suppressFirst {
                  chosenFirst = pending.options.first(where: \.isLiteral) ?? chosenFirst
                }
                var renderedFirst = decoder.render(chosenFirst.text, rawWord: pending.rawWord)
                if capDays { renderedFirst = words.weekdayCapitalize(renderedFirst) }
                if renderedFirst != pending.rawWord {
                  let histAfterFirst = Array(
                    (pending.historyBefore
                      + renderedFirst.lowercased().split(separator: " ").map(String.init))
                      .suffix(2))
                  var renderedSecond = typed
                  if curEligible {
                    let secondOpts = decoder.shortlist(lower, taps: curTaps, left: histAfterFirst)
                    let (chosenSecond, _) = decoder.choose(
                      lower: lower, options: secondOpts, after: histAfterFirst, next: [])
                    renderedSecond = decoder.render(chosenSecond.text, rawWord: typed)
                  } else if typed == "i" {
                    renderedSecond = "I"
                  }
                  if capDays { renderedSecond = words.weekdayCapitalize(renderedSecond) }
                  let pair = pending.rawWord + " " + typed
                  return (renderedFirst + " " + renderedSecond, pair, true, nil)
                }
              }
              reusedOpts = curOpts
            }
          }

          // 2. Evaluate current word directly.
          let hist = SpatialDecoder.historyTokens(from: prior)
          if curEligible {
            let opts = reusedOpts ?? decoder.shortlist(lower, taps: curTaps, left: hist)
            let (chosen, _) = decoder.choose(lower: lower, options: opts, after: hist, next: [])
            var rendered = decoder.render(chosen.text, rawWord: typed)
            if capDays { rendered = words.weekdayCapitalize(rendered) }
            if rendered != typed {
              var mergePending: SpatialDecoder.PendingWord?
              if canReview && span.carry != .edited && key == " "
                && (table.spellingFrequency(of: Array(lower.utf8)) ?? 0) == 0
              {
                mergePending = SpatialDecoder.PendingWord(
                  rawWord: typed, emittedWord: rendered, lower: lower,
                  automaticInitial: span.automaticInitial, rawPoints: previousPoints,
                  spacePoint: point, historyBefore: hist, options: opts, didAutoCorrect: true)
              }
              return (rendered, nil, false, mergePending)
            }
            if let nameFix = words.personalNameRepair(typed, automaticInitial: span.automaticInitial) {
              return (nameFix, nil, false, nil)
            }
            if canReview && span.carry != .edited && key == " " {
              let nextPending = SpatialDecoder.PendingWord(
                rawWord: typed, emittedWord: typed, lower: lower,
                automaticInitial: span.automaticInitial, rawPoints: previousPoints,
                spacePoint: point, historyBefore: hist, options: opts, didAutoCorrect: false)
              return (nil, nil, false, nextPending)
            }
            return (nil, nil, false, nil)
          }
          if typed == "i" {
            return ("I", nil, false, nil)
          }
          if capDays {
            let day = words.weekdayCapitalize(typed)
            if day != typed { return (day, nil, false, nil) }
          }
          if let nameFix = words.personalNameRepair(typed, automaticInitial: span.automaticInitial) {
            return (nameFix, nil, false, nil)
          }
          return (nil, nil, false, nil)
        }

      if let fix = spatialOutcome.replacement {
        if let replaceSpan = spatialOutcome.replaceSpan { typed = replaceSpan }
        proposed = fix
        previousWord = spatialOutcome.prevWord
        let carriedMerge = spatialOutcome.deferPending
        let replacement =
          smart && p.smartQuotesType != .no && shortcut == nil
          ? proposed.replacingOccurrences(of: "'", with: "’") : proposed
        let split = onCorrection != nil && shortcut == nil && !typed.contains(" ")
          && replacement.contains(" ")
        onCorrection?(.applied(split: split, previousWord: previousWord))
        replace(typed, replacement + key, p)
        let following = key == " " ? Array(next(replacement, p).prefix(2)) : []
        let carry: Carry = carriedMerge != nil ? .spatialReview(replacement.count) : .none
        remember(
          .corrected(
            Tail(
              field: id, prior: String(before.dropLast(typed.count)), word: replacement + key,
              after: after, carry: carry), typed, key, split: split),
          ["Undo “" + typed + "”"] + following)
        pendingSpatial = carriedMerge
        return true
      } else {
        let lower = typed.lowercased()
        if span.carry != .edited && typed == lower && words.isCommonDictionaryWord(lower) {
          recordSpatialObservation(word: lower, points: previousPoints)
        }
        if let nextPending = spatialOutcome.deferPending {
          let cursor = Tail(
            field: id, prior: before + " ", word: "", after: after,
            carry: .spatialReview(typed.count))
          remember(.next(cursor), next(typed, p))
          pendingSpatial = nextPending
        }
        return false
      }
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
