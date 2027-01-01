import UIKit

final class Board: UIView, UIInputViewAudioFeedback {
  var enableInputClicksWhenVisible: Bool { true }
  var haptics = true
  var swipeEnabled = true
  var onPracticeTouch: ((CGPoint, BoardKey) -> Void)?
  var practiceSlots: [Character: CGRect] {
    var slots: [Character: CGRect] = [:]
    for button in currentRows {
      if let letter = (button as? Letter)?.letter.lowercased().first {
        slots[letter] = button.frame
      } else if (button as? GestureKey)?.key == "space" {
        slots[" "] = button.frame
      }
    }
    return slots
  }
  var onPracticeCancel: (() -> Void)?
  var onChoice: ((Int) -> Void)?
  var onSwipe: (([SwipeTouchSample], KeyCenterMap, Bool, Bool) -> Bool)?
  let preview = UILabel()
  var previewID = 0
  var previewShadowSize = CGSize.zero
  var previewStyle = UIUserInterfaceStyle.unspecified
  let choices = ChoiceRow()
  let impact = UIImpactFeedbackGenerator(style: .rigid)
  var lastHapticPrepare: TimeInterval = 0
  static let shiftImage = UIImage(systemName: "shift")
  static let shiftFillImage = UIImage(systemName: "shift.fill")
  static let capsImage = UIImage(systemName: "capslock.fill")
  private static let micImage = UIImage(
    systemName: "mic.fill",
    withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .medium))
  private static let stopImage = UIImage(
    systemName: "stop.fill",
    withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
  let trail = CAShapeLayer()
  var touches = [ObjectIdentifier: [SwipeTouchSample]]()
  var tapOrder = TapOrder<ObjectIdentifier>()
  weak var pendingKey: GestureKey?
  weak var highlighted: Letter?
  weak var shiftKey: BoardKey?
  var letters = [Letter]()
  var gate = SwipeGate<ObjectIdentifier>()
  var centers = KeyCenterMap(geometry: LetterKeyLayout().defaultGeometry)
  let letterColor = UIColor {
    $0.userInterfaceStyle == .dark ? UIColor(white: 0.267, alpha: 1) : .white
  }
  let letterHighlightColor = UIColor {
    $0.userInterfaceStyle == .dark
      ? UIColor(red: 0.14, green: 0.56, blue: 0.57, alpha: 1)
      : UIColor(red: 0.36, green: 0.78, blue: 0.79, alpha: 1)
  }
  let modifierColor = UIColor {
    $0.userInterfaceStyle == .dark
      ? UIColor(red: 0.16, green: 0.21, blue: 0.21, alpha: 1)
      : UIColor(red: 0.81, green: 0.85, blue: 0.85, alpha: 1)
  }
  private let micColor = UIColor {
    $0.userInterfaceStyle == .dark
      ? UIColor(red: 0.07, green: 0.56, blue: 0.50, alpha: 1)
      : UIColor(red: 0.01, green: 0.42, blue: 0.38, alpha: 1)
  }
  var onKey: ((String) -> Void)?
  private(set) var lastTapPoint: CGPoint?
  private(set) var spatialBoxes = [Character: CGRect]()
  var onLayoutGridChanged: (([Character: CGRect]) -> Void)?
  var onPress: ((TimeInterval) -> Void)?
  var onHold: (() -> Void)?
  var onRelease: ((Bool) -> Void)?
  var eraseContext: (() -> (Boundary, String)?)?
  var eraseWords: ((String) -> Void)?
  private var pressTimer: Timer?
  private var held = false
  private var micTouched = false
  private let removal = UILabel()
  private var origin: CGPoint?
  private var original: Boundary?
  private var dragging = false
  private var didRepeat = false
  private var selected = ""
  var onCancelPress: (() -> Void)?
  var onGlobe: ((UIButton, UIEvent) -> Void)?
  var onReview: ((FeedbackMeter.Review) -> Void)?
  var nextKeyboard = true
  var shifted = true
  var caps = false
  var letterFont: UIFont { .systemFont(ofSize: shifted ? 19 : 22) }
  private var lastShift = Date.distantPast
  var page = 0
  var hand = 0
  var onResize: (() -> Void)?
  var web: Bool { kind == .URL || kind == .webSearch }
  private let smile = BoardKey(type: .custom)
  private let mode = BoardKey(type: .custom)
  private static let modeKey = "compactKeyboard"
  private var prefersCompact = UserDefaults.standard.bool(forKey: Board.modeKey)
  func restoreMode() {
    prefersCompact = UserDefaults.standard.bool(forKey: Self.modeKey)
    updateMode()
  }
  var compact: Bool { prefersCompact && !typingTest && search == nil }
  private var browsing: Bool { compact && page == 3 }
  private var showsDetails: Bool {
    active || !good.isHidden || (!status.isHidden && status.text?.isEmpty == false)
  }
  func preferredHeight(width: CGFloat) -> CGFloat {
    if browsing { return VoiceRow.height + VoiceRow.pickerHeight }
    return compact ? VoiceRow.height + (showsDetails ? VoiceRow.statusHeight : 0) : grid(width: width).height
  }
  private func updateMode() {
    for view in [status, good, flag] { view.alpha = browsing ? 0 : 1 }
    smile.isHidden = !compact
    smile.isEnabled = !active
    smile.alpha = active ? 0.4 : 1
    smile.accessibilityLabel = browsing ? "Close emoji" : "Show emoji"
    smile.setImage(UIImage(systemName: browsing ? "xmark" : "face.smiling"), for: .normal)
    let action: (label: String, icon: String)
    if browsing { action = ("Search emoji", "magnifyingglass") }
    else if compact { action = ("Show full keyboard", "keyboard") }
    else { action = ("Collapse keyboard", "keyboard.chevron.compact.down") }
    mode.accessibilityLabel = action.label
    mode.setImage(UIImage(systemName: action.icon), for: .normal)
    mode.face.backgroundColor = compact ? modifierColor : .clear
    mode.tintColor = compact ? .label : .secondaryLabel
    styleMic()
    setNeedsLayout()
    onResize?()
  }
  private func toggleMode() {
    guard !typingTest, !mic.isTracking else { return }
    if browsing {
      pulse()
      type("search")
      return
    }
    guard panel == nil else { return }
    settlePending(at: ProcessInfo.processInfo.systemUptime)
    clearTouches()
    stopErase()
    pulse()
    prefersCompact.toggle()
    UserDefaults.standard.set(prefersCompact, forKey: Self.modeKey)
    updateMode()
    UIAccessibility.post(notification: .layoutChanged, argument: mode)
  }
  func grid(width: CGFloat, height: CGFloat? = nil) -> KeyGrid {
    let size = window?.windowScene?.screen.bounds.size ?? bounds.size
    return KeyGrid(layout: TypingLayout.current(in: self) ?? .outerPortrait,
                   displayWidth: max(size.width, width), available: width,
                   toolbar: !web || showsDetails || search != nil || !choices.isHidden, height: height)
  }
  private weak var deleteKey: BoardKey?
  private weak var returnKey: BoardKey?
  private var returnEnabled = true
  private func styleReturn() {
    guard let key = returnKey else { return }
    let primary = returnTitle != nil || web
    key.isEnabled = !active && returnEnabled
    key.tintColor = !returnEnabled ? .tertiaryLabel : primary ? .white : .label
    key.face.backgroundColor =
      !returnEnabled ? modifierColor.withAlphaComponent(0.55) : primary ? .systemBlue : modifierColor
  }
  private var returnIcon: String {
    switch action {
    case .google, .yahoo, .search: return web ? "arrow.right" : "magnifyingglass"
    case .send: return "arrow.up"
    case .done: return "checkmark"
    default: return web || returnTitle != nil ? "arrow.right" : "return"
    }
  }
  var onMove: ((Int) -> Void)?
  private var kind = UIKeyboardType.default
  private var action = UIReturnKeyType.default
  private var manual = false
  private var automatic = true
  var automaticShift: Bool { automatic && shifted && !manual && !caps && page == 0 && search == nil }
  let variantBar = VariantBar()
  var hold: Timer?
  var holding: ObjectIdentifier?
  var panel: EmojiPanel?
  var search: String?
  let expand = UIButton(type: .system)
  var moving = false
  var currentRows: [UIButton] { keys.flatMap { $0.map { $0.0 } } }
  private var numericKind: Bool {
    [.numberPad, .phonePad, .decimalPad, .numbersAndPunctuation, .asciiCapableNumberPad]
      .contains(kind)
  }
  func resetPage() {
    page = numericKind ? 1 : 0
    caps = false
    manual = false
    lastShift = .distantPast
    search = nil
    panel?.removeFromSuperview()
    panel = nil
    rebuild()
  }
  func context(
    automatic: Bool, consumed: Bool, kind: UIKeyboardType, action: UIReturnKeyType,
    hasText: Bool, enablesReturnAutomatically: Bool
  ) {
    let change = self.kind != kind || self.action != action
    self.kind = kind
    self.action = action
    returnEnabled = hasText || !(enablesReturnAutomatically || web)
    self.automatic = automatic
    if consumed || change { manual = false }
    let upper = caps || (manual ? shifted : (search == nil && automatic))
    let refresh = shifted != upper
    shifted = upper
    if change {
      page = numericKind ? 1 : 0
      rebuild()
    } else if refresh {
      refreshCase()
    }
    styleReturn()
  }
  var returnTitle: String? {
    switch action {
    case .go: return "Go"
    case .join: return "Join"
    case .next: return "Next"
    case .route: return "Route"
    case .google, .yahoo, .search: return "Search"
    case .send: return "Send"
    case .done: return "Done"
    case .emergencyCall: return "Emergency"
    case .continue: return "Continue"
    default: return nil
    }
  }
  private struct PageKey: Hashable {
    let page: Int
    let nextKeyboard: Bool
    let compactEmoji: Bool
    let searching: Bool
    let variant: Int // 0 = normal, 1 = web, 2 = email, 3 = twitter
  }
  private struct CachedPage {
    let rows: [[(BoardKey, CGFloat)]]
    let letters: [Letter]
    let shiftKey: BoardKey?
    let deleteKey: BoardKey?
    let returnKey: BoardKey?
  }
  private var pageCache = [PageKey: CachedPage]()
  private var activePageKey: PageKey?
  private var currentPageKey: PageKey {
    let variant = kind == .twitter ? 3 : kind == .emailAddress ? 2 : web ? 1 : 0
    return PageKey(page: page, nextKeyboard: nextKeyboard, compactEmoji: browsing,
                   searching: search != nil, variant: variant)
  }
  private var keys = [[(BoardKey, CGFloat)]]()
  private var repeating: Timer?
  private let mic = BoardKey(type: .custom)
  private var busy = false
  private var recording = false
  var typingTest = false {
    didSet { updateMode() }
  }
  private func styleMic() {
    let enabled = !typingTest && !busy
    mic.isEnabled = enabled
    mic.setTitle(compact ? (recording ? "Stop" : busy ? "Working…" : "Talk") : nil, for: .normal)
    if recording {
      mic.face.backgroundColor = .systemRed
      mic.tintColor = .white
      if mic.image(for: .normal) !== Self.stopImage { mic.setImage(Self.stopImage, for: .normal) }
      mic.accessibilityLabel = "Stop dictation"
    } else {
      mic.face.backgroundColor = enabled ? micColor : micColor.withAlphaComponent(0.35)
      mic.tintColor = enabled ? .white : .white.withAlphaComponent(0.75)
      if mic.image(for: .normal) !== Self.micImage { mic.setImage(Self.micImage, for: .normal) }
      mic.accessibilityLabel = "Dictate"
    }
  }
  private let switcher = BoardKey(type: .custom)
  let status = UILabel()
  private let flag = UIButton(type: .system)
  let good = UIButton(type: .system)
  let cancel = UIButton(type: .system)
  var active = false
  private let accent = UIColor {
    $0.userInterfaceStyle == .dark
      ? .systemMint : UIColor(red: 0.01, green: 0.4, blue: 0.37, alpha: 1)
  }

  init() {
    super.init(frame: .zero)
    // Transparent gaps in the remote keyboard can be excluded from touch
    // delivery before hitTest. Keep a continuous, lightly tinted surface.
    backgroundColor = UIColor.systemGray.withAlphaComponent(0.015)
    isMultipleTouchEnabled = true
    removal.isHidden = true
    removal.isUserInteractionEnabled = false
    removal.textAlignment = .center
    removal.font = .systemFont(ofSize: 16, weight: .semibold)
    removal.textColor = .white
    removal.backgroundColor = UIColor(red: 0.72, green: 0.09, blue: 0.16, alpha: 1)
    removal.layer.cornerRadius = 9
    removal.clipsToBounds = true
    removal.adjustsFontSizeToFitWidth = true
    removal.minimumScaleFactor = 0.78
    removal.lineBreakMode = .byTruncatingHead
    addSubview(removal)
    status.font = .systemFont(ofSize: 15, weight: .medium)
    status.textAlignment = .center
    status.adjustsFontSizeToFitWidth = true
    status.minimumScaleFactor = 0.78
    status.textColor = .secondaryLabel
    addSubview(status)
    for b in [mic, flag, cancel, good] {
      b.tintColor = accent
      addSubview(b)
    }
    mic.addTarget(self, action: #selector(prime(_:event:)), for: .touchDown)
    mic.addTarget(self, action: #selector(unprime), for: [.touchCancel, .touchUpOutside])
    mic.addTarget(self, action: #selector(tapMic), for: .touchUpInside)
    cancel.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
    cancel.accessibilityLabel = "Cancel dictation"
    cancel.addAction(UIAction { [weak self] _ in self?.onKey?("cancel") }, for: .touchUpInside)
    good.setImage(UIImage(systemName: "checkmark.circle"), for: .normal)
    good.accessibilityLabel = "Good dictation"
    good.addAction(UIAction { [weak self] _ in self?.onReview?(.usable) }, for: .touchUpInside)
    flag.setImage(UIImage(systemName: "flag"), for: .normal)
    flag.accessibilityLabel = "Flag an issue"
    flag.showsMenuAsPrimaryAction = true
    flag.menu = UIMenu(
      children: FeedbackMeter.Review.allCases.filter { $0 != .usable }.map { r in
        UIAction(title: r.label) { [weak self] _ in self?.onReview?(r) }
      })
    configureTouch()
    switcher.setImage(UIImage(systemName: "globe"), for: .normal)
    switcher.tintColor = .label
    switcher.face.backgroundColor = modifierColor
    mic.titleLabel?.font = .preferredFont(forTextStyle: .headline)
    mic.titleLabel?.adjustsFontForContentSizeCategory = true
    mic.titleLabel?.adjustsFontSizeToFitWidth = true
    mic.titleLabel?.minimumScaleFactor = 0.5
    smile.tintColor = .label
    smile.face.backgroundColor = modifierColor
    smile.addAction(UIAction { [weak self] _ in
      guard let self, !self.mic.isTracking else { return }
      self.pulse()
      self.type(self.browsing ? "exit" : "emoji")
    }, for: .touchUpInside)
    addSubview(smile)
    mode.addAction(UIAction { [weak self] _ in self?.toggleMode() }, for: .touchUpInside)
    addSubview(mode)
    switcher.accessibilityLabel = "Next keyboard"
    switcher.addTarget(self, action: #selector(globe(_:event:)), for: .allTouchEvents)
    addSubview(switcher)
    addSubview(variantBar)
    variantBar.isHidden = true
    variantBar.layer.zPosition = 15
    expand.addAction(
      UIAction { [weak self] _ in
        self?.hand = 0
        self?.setNeedsLayout()
      }, for: .touchUpInside)
    expand.accessibilityLabel = "Full width keyboard"
    expand.tintColor = .secondaryLabel
    addSubview(expand)
    mic.addTarget(self, action: #selector(keyDown(_:)), for: .touchDown)
    mic.addTarget(
      self, action: #selector(keyUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
    show("")
    rebuild()
  }
  required init?(coder: NSCoder) { fatalError() }

  private var confirmation: Timer?
  func show(_ message: String, recording: Bool = false, busy: Bool = false, feedback: Bool = false,
            transient: Bool = false) {
    confirmation?.invalidate()
    if transient {
      confirmation = timer(1.2) { board in
        if board.status.text == message && !board.status.isHidden { board.show("") }
      }
    }
    active = recording || busy
    self.recording = recording
    if (active || (!message.isEmpty && !feedback && !transient)) && (page == 3 || search != nil) {
      resetPage()
    }
    if active {
      clearTouches()
      stopErase()
    }
    offer([])
    cancel.isHidden = !active
    good.isHidden = !feedback
    flag.isHidden = !feedback
    status.adjustsFontSizeToFitWidth = true
    status.lineBreakMode = .byTruncatingTail
    status.textAlignment = .center
    status.text = message
    status.textColor = active ? .label : .secondaryLabel
    self.busy = busy
    updateMode()
    keys.flatMap { $0 }.forEach {
      if $0.0 !== mic && $0.0 !== switcher { $0.0.isEnabled = !active }
    }
    styleReturn()
  }
  private func timer(
    _ delay: TimeInterval, repeats: Bool = false, _ callback: @escaping @MainActor (Board) -> Void
  ) -> Timer {
    let value = Timer(timeInterval: delay, repeats: repeats) { [weak self] _ in
      MainActor.assumeIsolated { if let self { callback(self) } }
    }
    RunLoop.main.add(value, forMode: .common)
    return value
  }
  @objc private func prime(_ button: UIButton, event: UIEvent) {
    let time = event.touches(for: button)?.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
    micTouched = true
    KeyboardMicrophoneCapture.mark("Mic touch down")
    settlePending(at: time)
    endPress()
    guard !active, let onPress else { return }
    onPress(time)
    pressTimer = timer(0.34) { board in
      guard board.mic.isTracking, board.mic.isTouchInside, board.window != nil, !board.active else {
        return
      }
      board.held = true
      board.onHold?()
    }
  }
  func endPress() {
    pressTimer?.invalidate()
    pressTimer = nil
    held = false
  }
  @objc private func unprime() {
    micTouched = false
    if held { onRelease?(false) }
    endPress()
    onCancelPress?()
  }
  @objc private func tapMic() {
    // Accessibility activation can arrive without touchDown. A physical release
    // after an interruption must not open a replacement stream.
    if !micTouched && !active { onPress?(ProcessInfo.processInfo.systemUptime) }
    micTouched = false
    let release = held
    endPress()
    if release { onRelease?(true) } else { onKey?("mic") }
  }
  @objc private func globe(_ button: UIButton, event: UIEvent) { onGlobe?(button, event) }
  @objc private func startErase(_ button: UIButton, event: UIEvent) {
    let time = event.touches(for: button)?.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
    settlePending(at: time)
    guard !active, !moving else { return }
    if button.superview == nil || button.isHidden {
      pulse()
      type("delete")
      return
    }
    keyDown(button)
    stopErase()
    original = eraseContext?()?.0
    origin = event.touches(for: button)?.first?.location(in: self)
    repeating = timer(0.42) { board in
      guard board.window != nil, !board.active, !board.dragging else { return }
      board.didRepeat = true
      board.type("delete")
      guard board.didRepeat else { return }
      board.repeating = board.timer(0.095, repeats: true) { board in
        guard board.window != nil, !board.active else {
          board.stopErase()
          return
        }
        board.type("delete")
      }
    }
  }
  @objc private func moveErase(_ button: UIButton, event: UIEvent) {
    guard let origin, let point = event.touches(for: button)?.first?.location(in: self) else {
      return
    }
    let distance = origin.x - point.x
    if abs(point.y - origin.y) > 42 || distance < -30 || (didRepeat && !button.isTouchInside) {
      stopErase()
      return
    }
    // Stop repeat on the first deliberate left movement, even before
    // the first whole word is selected. A slow slide must not erase text.
    guard !didRepeat, dragging || distance > 6 else { return }
    repeating?.invalidate()
    dragging = true
    guard search == nil, let (anchor, before) = eraseContext?(), anchor == original else {
      stopErase()
      return
    }
    let n = distance > 17 ? min(8, 1 + Int((distance - 17) / 37)) : 0
    selected = ""
    for amount in (0..<n).reversed() {
      let candidate = EraseRange.suffix(before, count: amount + 1)
      let width = ("⌫  " + candidate as NSString).size(withAttributes: [.font: removal.font!]).width
      if width * removal.minimumScaleFactor <= removal.bounds.width - 12 {
        selected = candidate
        break
      }
    }
    removal.text = selected.isEmpty ? "Release to cancel" : "⌫  " + selected
    removal.isHidden = false
    bringSubviewToFront(removal)
  }
  @objc private func endErase(_ button: UIButton, event: UIEvent) {
    defer { stopErase() }
    guard repeating != nil, !active, !didRepeat else { return }
    if dragging {
      guard !selected.isEmpty, let (anchor, before) = eraseContext?(), anchor == original,
        before.hasSuffix(selected)
      else { return }
      eraseWords?(selected)
    } else if button.isTouchInside {
      type("delete")
    }
  }
  @objc func stopErase() {
    repeating?.invalidate()
    repeating = nil
    didRepeat = false
    original = nil
    origin = nil
    selected = ""
    dragging = false
    removal.isHidden = true
    removal.text = nil
  }

  func rebuild(keeping held: UIButton? = nil) {
    let targetKey = currentPageKey
    if held == nil, targetKey == activePageKey, !keys.isEmpty {
      if let ret = returnKey {
        ret.setImage(UIImage(systemName: returnIcon), for: .normal)
        ret.accessibilityLabel = returnTitle ?? "return"
      }
      if page == 0 { refreshCase() }
      updatePanel()
      styleReturn()
      return
    }
    clearTouches()
    stopErase()
    keys.flatMap { $0 }.forEach {
      if $0.0 !== mic && $0.0 !== switcher && $0.0 !== held { $0.0.isHidden = true }
    }
    switcher.isHidden = !nextKeyboard
    if let cached = pageCache[targetKey] {
      keys = cached.rows
      letters = cached.letters
      shiftKey = cached.shiftKey
      deleteKey = cached.deleteKey
      returnKey = cached.returnKey
      for row in keys {
        for (button, _) in row {
          if button.superview == nil { addSubview(button) }
          button.isHidden = false
          button.transform = .identity
          button.layer.opacity = 1
          if button !== mic && button !== switcher { button.isEnabled = !active }
        }
      }
      if let ret = returnKey {
        ret.setImage(UIImage(systemName: returnIcon), for: .normal)
        ret.accessibilityLabel = returnTitle ?? "return"
      }
      if page == 0 { refreshCase() }
      activePageKey = targetKey
      updatePanel()
      styleReturn()
      return
    }
    letters.removeAll()
    shiftKey = nil
    deleteKey = nil
    returnKey = nil
    var glyphs = [
      "shift": caps ? "capslock.fill" : shifted ? "shift.fill" : "shift",
      "delete": "delete.backward",
      "emoji": "face.smiling", "return": returnIcon,
    ]
    glyphs["search"] = "magnifyingglass"
    glyphs["exit"] = "xmark.circle"
    func row(_ text: String, _ units: CGFloat = 1) -> [(String, CGFloat)] {
      text.map { (String($0), units) }
    }
    let abc = page == 0
    let shift = abc ? "shift" : page == 1 ? "#+=" : "123"
    var rows: [[(String, CGFloat)]]
    switch page {
    case 1:
      rows = [
        row("1234567890"), row("-/:;()$&@\""), [(shift, 1.5)] + row(".,?!'", 1.4) + [("delete", 1.5)],
      ]
    case 2:
      rows = [
        row("[]{}#%^*+="), row("_\\|~<>€£¥•"), [(shift, 1.5)] + row(".,?!'", 1.4) + [("delete", 1.5)],
      ]
    case 3: rows = [[], [], []]
    default:
      rows = [
        row("qwertyuiop"), row("asdfghjkl"), [(shift, 1.5)] + row("zxcvbnm") + [("delete", 1.5)],
      ]
    }
    // The zero-width placeholder for Space absorbs all remaining width.
    var bottom: [(String, CGFloat)] = [(abc ? "123" : "ABC", 1)]
    if nextKeyboard { bottom.append(("globe", 1)) }
    if page == 3 {
      bottom += [("search", 1), ("space", 0), ("mic", 1), ("delete", 1.5)]
      if browsing { bottom.append(("return", 1.5)) }
    } else if search != nil {
      bottom += [("emoji", 1), ("space", 0), ("exit", 1.5)]
    } else {
      bottom.append(("emoji", 1))
      let social = kind == .twitter
      let address = kind == .emailAddress || social
      if abc && address { bottom.append(("@", 1)) }
      bottom.append(("space", 0))
      if abc && (web || address) { bottom.append((social ? "#" : ".", 1)) }
      bottom += [("mic", 1), ("return", 1.5)]
    }
    rows.append(bottom)
    keys = rows.map { row in
      row.map { text, width in
        if text == "globe" { return (switcher, width) }
        if text == "mic" { return (mic, width) }
        let b: BoardKey
        if abc && text.count == 1 && text.first?.isLetter == true {
          let letter = Letter(type: .custom)
          letter.isMultipleTouchEnabled = true
          letter.letter = text
          letter.board = self
          letters.append(letter)
          b = letter
        } else if text == "space" || text == "shift" || text == "123" || text == "#+="
          || text.count == 1
        {
          let special = GestureKey(type: .custom)
          special.isMultipleTouchEnabled = true
          special.key = text
          special.board = self
          b = special
          if text == "shift" { shiftKey = b }
        } else {
          b = BoardKey(type: .custom)
          if text == "shift" { shiftKey = b }
          if text != "delete" {
            b.addAction(
              UIAction { [weak self, weak b] _ in
                guard let self, let b, !self.active, !self.moving else { return }
                self.settlePending(at: ProcessInfo.processInfo.systemUptime)
                if b.superview == nil || b.isHidden {
                  self.pulse()
                  self.type(text)
                  return
                }
                self.keyDown(b)
              }, for: .touchDown)
          }
          b.addTarget(
            self, action: #selector(keyUp(_:)),
            for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        }
        let isModifier = ["shift", "delete", "123", "ABC", "#+=", "emoji", "search", "exit"].contains(text)
        b.face.backgroundColor =
          text == "shift" && shifted ? .white : isModifier ? modifierColor : letterColor
        b.tintColor = text == "shift" && shifted ? .black : .label
        b.setTitleColor(.label, for: .normal)
        b.titleLabel?.font = b is Letter ? letterFont : .systemFont(ofSize: text.count == 1 ? 20 : 16)
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.titleLabel?.minimumScaleFactor = 0.66
        if text == "space" {
          b.accessibilityLabel = "space"
          let mark = UILabel()
          mark.text = "Voice Mill"
          mark.textColor = .tertiaryLabel
          mark.font = .systemFont(ofSize: 14, weight: .regular)
          mark.textAlignment = .center
          mark.adjustsFontSizeToFitWidth = true
          mark.minimumScaleFactor = 0.72
          mark.isAccessibilityElement = false
          b.watermark = mark
          b.face.addSubview(mark)
        } else if let icon = glyphs[text] {
          b.setImage(UIImage(systemName: icon), for: .normal)
          b.accessibilityLabel = text == "return" ? returnTitle ?? text : text
          if text == "return" { returnKey = b }
        } else {
          b.setTitle(abc && shifted && text.count == 1 ? text.uppercased() : text, for: .normal)
        }
        if b is Letter || b is GestureKey {
          b.accessibilityTraits = .keyboardKey
        } else if text == "delete" {
          deleteKey = b
          b.addTarget(self, action: #selector(startErase(_:event:)), for: .touchDown)
          b.addTarget(
            self, action: #selector(moveErase(_:event:)),
            for: [.touchDragInside, .touchDragOutside, .touchDragExit, .touchDragEnter])
          b.addTarget(
            self, action: #selector(endErase(_:event:)), for: [.touchUpInside, .touchUpOutside])
          b.addTarget(self, action: #selector(stopErase), for: .touchCancel)
          b.accessibilityHint = "Slide left to preview words to delete. Slide back to cancel."
        } else {
          b.addAction(UIAction { [weak self] _ in self?.type(text) }, for: .touchUpInside)
        }
        addSubview(b)
        return (b, width)
      }
    }
    pageCache[targetKey] = CachedPage(rows: keys, letters: letters, shiftKey: shiftKey,
                                      deleteKey: deleteKey, returnKey: returnKey)
    activePageKey = targetKey
    updatePanel()
    styleReturn()
  }
  func type(_ key: String, at point: CGPoint? = nil) {
    guard !active, !moving else { return }
    if search != nil && !["exit", "emoji", "ABC", "123", "#+=", "shift"].contains(key) {
      if key == "delete" {
        if search?.isEmpty == false { search?.removeLast() }
      } else if (search?.count ?? 0) < 32 {
        search?.append(contentsOf: key == "space" ? " " : key.lowercased())
      }
      panel?.find(search ?? "")
      return
    }
    if key != "shift" { lastShift = .distantPast }
    switch key {
    case "123": page = 1
    case "#+=": page = 2
    case "ABC": page = 0
    case "emoji":
      search = nil
      page = 3
    case "search":
      search = ""
      page = 0
      shifted = false
    case "exit":
      search = nil
      page = numericKind ? 1 : 0
      shifted = caps || automatic
    case "shift":
      let double = Date().timeIntervalSince(lastShift) < 0.34
      if caps {
        caps = false
        shifted = false
        lastShift = .distantPast
      } else {
        caps = double
        shifted = caps || !shifted
        lastShift = caps ? .distantPast : Date()
      }
      manual = true
      refreshCase()
      return
    default:
      let output =
        key == "space"
        ? " "
        : key == "return" ? "\n" : page == 0 && shifted && key.count == 1 ? key.uppercased() : key
      lastTapPoint = (page == 0 && (key == "space" || (key.count == 1 && key.first?.isLetter == true)))
        ? point : nil
      defer { lastTapPoint = nil }
      onKey?(output)
      guard GestureTap<ObjectIdentifier>.rebuildsOnCommit(key: key, page: page) else { return }
      let target = numericKind ? 1 : 0
      guard page != target else { return }
      page = target
    }
    if search == nil && !manual { shifted = caps || automatic }
    rebuild()
  }
  var domainKey: Bool { kind == .URL || kind == .emailAddress || kind == .webSearch }
  func symbolLayer(_ key: GestureKey) {
    page = key.key == "123" ? 1 : 2
    rebuild(keeping: key)
    layoutIfNeeded()
  }
  private func updatePanel() {
    if page == 3 || search != nil {
      if panel == nil {
        let panel = EmojiPanel()
        self.panel = panel
        panel.insert = { [weak self] emoji in
          guard let self, !self.active else { return }
          self.pulse()
          self.onKey?(emoji)
          if self.search != nil || self.browsing { self.type("exit") }
        }
        addSubview(panel)
      }
      if let search { panel?.find(search) } else { panel?.browse() }
      if let panel { bringSubviewToFront(panel) }
    } else {
      panel?.removeFromSuperview()
      panel = nil
    }
    updateMode()
  }
  func releaseCachedViews(keepActivePage: Bool) {
    clearTouches()
    stopErase()
    // A memory warning can arrive mid-hold. Keep the release/cancel gesture
    // and the current emoji search intact while trimming inactive pages.
    if !keepActivePage {
      endPress()
      search = nil
      panel?.removeFromSuperview()
      panel = nil
    }
    let activeKey = keepActivePage ? activePageKey : nil
    for (key, cached) in pageCache where key != activeKey {
      for row in cached.rows {
        for (button, _) in row where button !== mic && button !== switcher {
          button.removeFromSuperview()
        }
      }
    }
    if let activeKey, let kept = pageCache[activeKey] {
      pageCache = [activeKey: kept]
    } else {
      pageCache.removeAll(keepingCapacity: false)
      keys.removeAll(keepingCapacity: false)
      letters.removeAll(keepingCapacity: false)
      shiftKey = nil
      deleteKey = nil
      returnKey = nil
      activePageKey = nil
    }
  }
  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil else { return }
    if activePageKey == nil { resetPage() }
    setNeedsLayout()
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    let inset = safeAreaInsets
    let available = max(1, bounds.width - inset.left - inset.right)
    mode.isHidden = typingTest || (panel != nil && !browsing)
    switcher.isHidden = !nextKeyboard
    mic.isHidden = search != nil
    for button in currentRows where button !== mic && button !== switcher {
      button.isHidden = compact && button !== deleteKey && button !== returnKey
    }
    choices.alpha = compact && !active ? 0 : 1
    if compact {
      expand.isHidden = true
      let area = CGRect(x: inset.left, y: 0, width: available, height: bounds.height)
      let row = VoiceRow(bounds: area, preferredHeight: preferredHeight(width: available),
                         needsGlobe: nextKeyboard)
      // Reuse the current page's editing keys, including repeat, drag and field-specific Return.
      let controls: [(BoardKey?, CGRect)] = [
        (switcher, row.globe), (smile, row.emoji), (mic, row.mic),
        (deleteKey, row.backspace), (returnKey, row.enter), (mode, row.toggle),
      ]
      for case let (button?, slot) in controls where !button.isHidden {
        button.place(slot: slot, face: slot.insetBy(dx: 4, dy: 5))
      }
      let details = CGRect(x: area.minX, y: 0, width: available, height: row.mic.minY)
      panel?.frame = details
      layoutTools(details)
      return
    }
    let w = hand == 0 ? available : min(available, max(310, min(410, available * 0.84)))
    let gap = available - w
    let left = inset.left + (hand > 0 ? gap : 0)
    expand.isHidden = gap < 28
    expand.frame = CGRect(
      x: hand > 0 ? inset.left : left + w, y: 0, width: gap, height: bounds.height)
    expand.setImage(UIImage(systemName: hand > 0 ? "chevron.left" : "chevron.right"), for: .normal)
    let grid = grid(width: w, height: bounds.height)
    let bar = grid.bar
    let tools = CGRect(x: left + grid.margin, y: 0, width: 10 * grid.pitch, height: bar)
    panel?.frame = CGRect(x: left, y: 0, width: w,
                          height: search == nil ? bar + 3 * grid.rowPitch : bar)
    let toggleWidth: CGFloat = mode.isHidden ? 0 : 48
    let slot = CGRect(x: tools.maxX - toggleWidth, y: 0, width: toggleWidth, height: bar)
    if bar > 0 { mode.place(slot: slot, face: slot) }
    layoutTools(CGRect(x: tools.minX, y: 0, width: max(0, tools.width - toggleWidth), height: bar))
    for (i, keysInRow) in keys.enumerated() where !keysInRow.isEmpty {
      var row = keysInRow
      // URL fields omit the suggestion bar. Keep that height and take one unit from Space.
      if i == 3 && bar == 0 && !mode.isHidden, let index = row.firstIndex(where: { $0.0 === mic }) {
        row.insert((mode, 1), at: index)
      }
      let space = row.firstIndex { ($0.0 as? GestureKey)?.key == "space" }
      let frames = grid.frames(row: i, units: row.map { $0.1 }, space: space)
      for ((button, _), frame) in zip(row, frames) {
        button.place(slot: frame.slot.offsetBy(dx: left, dy: 0),
                     face: frame.face.offsetBy(dx: left, dy: 0))
      }
    }
    if letters.count == 26 {
      var boxes = [Character: CGRect]()
      boxes.reserveCapacity(27)
      for button in letters {
        if let ch = button.letter.lowercased().first {
          boxes[ch] = button.referenceFrame
        }
      }
      if let sp = currentRows.first(where: { ($0 as? GestureKey)?.key == "space" }) as? BoardKey {
        boxes[" "] = sp.referenceFrame
      }
      if boxes != spatialBoxes {
        spatialBoxes = boxes
        centers = KeyCenterMap(
          geometry: letters.map {
            PredictionKeyGeometry(character: Character($0.letter), frame: $0.referenceFrame)
          })
        if boxes.count == 27 { onLayoutGridChanged?(boxes) }
      }
    }
  }

  private func layoutTools(_ tools: CGRect) {
    let bar = tools.height
    status.frame = good.isHidden ? tools.insetBy(dx: 48, dy: 0)
      : CGRect(x: tools.minX + 84, y: 0, width: max(0, tools.width - 96), height: bar)
    choices.frame = tools
    removal.frame = CGRect(x: tools.minX, y: 3, width: tools.width, height: max(32, bar - 6))
    cancel.frame = CGRect(x: tools.minX, y: 0, width: 48, height: bar)
    good.frame = CGRect(x: tools.minX, y: 0, width: 41, height: bar)
    flag.frame = CGRect(x: tools.minX + 41, y: 0, width: 41, height: bar)
  }
}
