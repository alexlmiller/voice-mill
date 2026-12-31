import UIKit

// The system can filter a touch outside a control before the extension
// sees it. Size the actual UIButton to the full slot, with an inset face.
// The visible cap is the reference for swipe geometry, practice offsets
// and popups. A and L have slots wider than their caps.
class BoardKey: UIButton {
  let face = UIView()
  var watermark: UILabel?
  private(set) var referenceFrame = CGRect.zero
  override init(frame: CGRect) {
    super.init(frame: frame)
    face.isUserInteractionEnabled = false
    face.layer.zPosition = -1
    face.layer.cornerCurve = .continuous
    setPreferredSymbolConfiguration(.init(pointSize: 20, weight: .regular), forImageIn: .normal)
    insertSubview(face, at: 0)
  }
  required init?(coder: NSCoder) { fatalError() }
  func place(slot: CGRect, face cap: CGRect) {
    referenceFrame = cap
    bounds = CGRect(origin: .zero, size: slot.size)
    center = CGPoint(x: slot.midX, y: slot.midY)
    let inset = cap.offsetBy(dx: -slot.minX, dy: -slot.minY)
    if face.frame != inset {
      face.layer.cornerRadius = min(12, inset.height * 0.25, inset.width * 0.30)
      face.frame = inset
      watermark?.frame = face.bounds.insetBy(dx: 6, dy: 0)
      setNeedsLayout()
    }
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    let center = CGPoint(x: face.frame.midX, y: face.frame.midY)
    if currentTitle != nil, currentImage != nil, let imageView, let titleLabel {
      let gap: CGFloat = 8
      imageView.center = CGPoint(x: center.x - (titleLabel.bounds.width + gap) / 2, y: center.y)
      titleLabel.center = CGPoint(x: center.x + (imageView.bounds.width + gap) / 2, y: center.y)
      return
    }
    titleLabel?.center = center
    imageView?.center = center
  }
}

// Keep receiving movement even outside the initial key. Do not let a lifted
// swipe generate an extra touchUpInside or turn the keys under it into taps.
final class Letter: BoardKey {
  weak var board: Board?
  var letter = ""
  private var flash = 0
  func light() {
    flash &+= 1
    face.backgroundColor = board?.letterHighlightColor ?? .systemTeal
  }
  func releaseLight() {
    // A rapid pair of landings can settle in a single display frame.
    // Leave each key lit independently even as the shared popup moves.
    let token = flash
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) { [weak self] in
      guard let self, token == self.flash else { return }
      self.face.backgroundColor = self.board?.letterColor
    }
  }
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard isEnabled else { return }
    for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
      board?.began(touch, on: self)
    }
  }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    for touch in touches {
      board?.moved(touch, samples: event?.coalescedTouches(for: touch) ?? [touch])
    }
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    for touch in touches { board?.ended(touch, on: self, cancel: false) }
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    for touch in touches { board?.ended(touch, on: self, cancel: true) }
  }
  override func accessibilityActivate() -> Bool {
    guard isEnabled else { return false }
    board?.accessLetter(letter)
    return true
  }
}

// Fixed equal slots. Updating one label shouldn't relayout the other 35 keys.
final class ChoiceRow: UIView {
  override func layoutSubviews() {
    super.layoutSubviews()
    let visible = subviews.filter { !$0.isHidden }
    guard !visible.isEmpty else { return }
    let width = bounds.width / CGFloat(visible.count)
    for (index, button) in visible.enumerated() {
      button.frame = CGRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
    }
  }
}

private final class SuggestionButton: UIButton {
  let divider = UIView()
  override func layoutSubviews() {
    super.layoutSubviews()
    divider.frame = CGRect(x: 0, y: bounds.height * 0.225, width: 0.5, height: bounds.height * 0.55)
    titleLabel?.textAlignment = .center
    titleLabel?.frame = bounds.insetBy(dx: min(6, bounds.width / 2), dy: 0)
  }
  override var isHighlighted: Bool {
    didSet { backgroundColor = isHighlighted ? .tertiarySystemFill : .clear }
  }
}

extension Board {
  func configureTouch() {
    trail.strokeColor = UIColor.systemTeal.withAlphaComponent(0.83).cgColor
    trail.fillColor = nil
    trail.lineJoin = .round
    trail.lineCap = .round
    trail.lineWidth = 6
    trail.zPosition = 10
    layer.addSublayer(trail)
    preview.isUserInteractionEnabled = false
    preview.font = .systemFont(ofSize: 30, weight: .medium)
    preview.textAlignment = .center
    preview.layer.cornerRadius = 10
    preview.layer.shadowOpacity = 0.23
    preview.layer.shadowRadius = 4
    preview.layer.shadowOffset = .init(width: 0, height: 2)
    preview.layer.zPosition = 11
    preview.isHidden = true
    addSubview(preview)
    choices.isHidden = true
    addSubview(choices)
    for i in 0..<3 {
      let choice = SuggestionButton(type: .custom)
      choice.layer.cornerRadius = 8
      choice.titleLabel?.lineBreakMode = .byTruncatingTail
      if i > 0 {
        choice.divider.isUserInteractionEnabled = false
        choice.divider.backgroundColor = .separator
        choice.addSubview(choice.divider)
      }
      choice.accessibilityIdentifier = "keyboard.choice.\(i)"
      choice.titleLabel?.adjustsFontSizeToFitWidth = true
      choice.titleLabel?.minimumScaleFactor = 0.65
      choice.setTitleColor(.label, for: .normal)
      choice.addAction(UIAction { [weak self] _ in self?.onChoice?(i) }, for: .touchUpInside)
      choices.addSubview(choice)
    }
  }
  func offer(_ strings: [String], typed: Bool = false, retry: Bool = false) {
    let canShow = retry || (!web && !active && good.isHidden && !strings.isEmpty)
    if retry { cancel.isHidden = true } else if canShow { status.text = nil }
    let changed = choices.isHidden == canShow
    choices.isHidden = !canShow
    status.isHidden = canShow
    if changed && (web || compact) {
      setNeedsLayout()
      onResize?()
    }
    for (i, view) in choices.subviews.enumerated() {
      guard let button = view as? UIButton else { continue }
      let title = i < strings.count ? strings[i] : nil
      let literal = typed && i == 0
      let font = UIFont.systemFont(ofSize: 17, weight: typed && i == 1 ? .semibold : .regular)
      if button.titleLabel?.font != font { button.titleLabel?.font = font }
      let label = literal ? title.map { "“" + $0 + "”" } : title
      if button.title(for: .normal) != label {
        button.setTitle(label, for: .normal)
        button.accessibilityLabel = literal ? title.map { "Keep " + $0 } : title
      }
      let hidden = title == nil && !typed
      if button.isHidden != hidden {
        button.isHidden = hidden
        choices.setNeedsLayout()
      }
      if button.isEnabled != (title != nil) {
        button.isEnabled = title != nil
        button.isAccessibilityElement = title != nil
      }
    }
  }
  func prepareHaptics() {
    if haptics {
      impact.prepare()
      lastHapticPrepare = ProcessInfo.processInfo.systemUptime
    }
  }
  func pulse() {
    UIDevice.current.playInputClick()
    if haptics {
      let now = ProcessInfo.processInfo.systemUptime
      if now - lastHapticPrepare > 0.8 {
        impact.prepare()
      }
      impact.impactOccurred(intensity: 0.48)
      lastHapticPrepare = now
    }
  }
  @objc func keyDown(_ button: UIButton) {
    pulse()
    button.transform = CGAffineTransform(scaleX: 0.92, y: 0.91)
    button.layer.opacity = 0.62
  }
  @objc func keyUp(_ button: UIButton) {
    button.transform = .identity
    button.layer.opacity = 1
  }
  func clearTouches() {
    disarm()
    if moving { trackpad(false) }
    pendingKey?.cancelPending()
    pendingKey = nil
    touches.removeAll()
    tapOrder = TapOrder()
    gate.reset()
    preview.isHidden = true
    highlighted = nil
    trail.path = nil
    for b in letters {
      b.face.backgroundColor = letterColor
    }
  }
  func settlePending(at time: TimeInterval) {
    guard !active, !moving, variantBar.isHidden else { return }
    pendingKey?.settle(at: time)
    settleTaps(at: time)
  }
  func settleTaps(at time: TimeInterval) {
    guard !active, !moving, variantBar.isHidden else { return }
    let swipes = Set(touches.keys.filter { gate.isSwipe($0) })
    for (id, letter, point) in tapOrder.settleWithPoints(except: swipes) {
      if holding == id { disarm() }
      highlighted?.releaseLight()
      highlighted = nil
      preview.isHidden = true
      gate.touchCancelled(id)
      touches[id] = nil
      gate.recordTap(at: time)
      accessLetter(letter, at: point)
    }
  }
  func began(_ touch: UITouch, on key: Letter) {
    guard !active, !moving else { return }
    let overlapping = !touches.isEmpty
    settlePending(at: touch.timestamp)
    pulse()
    let id = ObjectIdentifier(touch)
    let point = touch.location(in: self)
    tapOrder.land(id, letter: key.letter, at: point)
    onPracticeTouch?(point, key)
    touches[id] = [.init(location: point, timestamp: touch.timestamp)]
    gate.touchBegan(
      id, at: point, time: touch.timestamp, pitch: centers.pitch.width,
      isEligible: swipeEnabled && !overlapping)
    if previewStyle != traitCollection.userInterfaceStyle {
      previewStyle = traitCollection.userInterfaceStyle
      preview.layer.backgroundColor =
        UIColor.secondarySystemGroupedBackground.resolvedColor(with: traitCollection).cgColor
    }
    key.light()
    previewID &+= 1
    highlighted = key
    preview.text = key.title(for: .normal)
    arm(touch, button: key, letter: preview.text ?? key.letter)
    let width = min(64, max(45, key.referenceFrame.width + 13))
    let x = min(max(key.referenceFrame.midX - width / 2, 1), bounds.width - width - 1)
    let nextFrame = CGRect(x: x, y: max(0, key.referenceFrame.minY - 48), width: width, height: 46)
    if preview.frame != nextFrame {
      preview.frame = nextFrame
      if previewShadowSize != nextFrame.size {
        previewShadowSize = nextFrame.size
        preview.layer.shadowPath = UIBezierPath(roundedRect: preview.bounds, cornerRadius: 10).cgPath
      }
    }
    preview.isHidden = false
  }
  func moved(_ touch: UITouch, samples: [UITouch]) {
    let id = ObjectIdentifier(touch)
    guard touches[id] != nil, !active else { return }
    if dragVariant(touch) { return }
    for sample in samples {
      let point = sample.location(in: self)
      guard (touches[id]?.count ?? 0) < 1200 else { break }
      touches[id]?.append(.init(location: point, timestamp: sample.timestamp))
      _ = gate.touchMoved(id, to: point, time: sample.timestamp)
    }
    guard gate.isSwipe(id) || gate.isTraveling(id), let path = touches[id] else { return }
    preview.isHidden = true
    let line = UIBezierPath()
    for (i, point) in path.suffix(60).enumerated() {
      if i == 0 { line.move(to: point.location) } else { line.addLine(to: point.location) }
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    trail.path = line.cgPath
    CATransaction.commit()
  }
  func ended(_ touch: UITouch, on key: Letter, cancel: Bool) {
    let id = ObjectIdentifier(touch)
    let pending = tapOrder.finishWithPoint(id)
    guard var path = touches.removeValue(forKey: id) else { return }
    if cancel { onPracticeCancel?() }
    if cancel || active { key.face.backgroundColor = letterColor } else { key.releaseLight() }
    if highlighted === key {
      highlighted = nil
      if cancel || active {
        preview.isHidden = true
      } else if !preview.isHidden {
        let expected = previewID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) { [weak self] in
          guard let self, self.previewID == expected else { return }
          self.preview.isHidden = true
        }
      }
    }
    trail.path = nil
    let variant = takeVariant(touch)
    if let variant {
      gate.touchCancelled(id)
      if !cancel && !active && !variant.isEmpty { type(variant) }
      return
    }
    guard !cancel, !active else {
      gate.touchCancelled(id)
      return
    }
    let point = touch.location(in: self)
    let result = gate.touchEnded(id, at: point, time: touch.timestamp)
    _ = gate.settleUndecidedAsTaps()
    guard bounds.insetBy(dx: -16, dy: -16).contains(point) else { return }
    if result != .tap, let first = path.first,
      TapOrder<ObjectIdentifier>.swipeIntent(
        confirmed: result == .swipe, duration: touch.timestamp - first.timestamp,
        distance: path.reduce(hypot(point.x - first.location.x, point.y - first.location.y)) {
          max($0, hypot($1.location.x - first.location.x, $1.location.y - first.location.y))
        }, pitch: centers.pitch.width)
    {
      path.append(.init(location: point, timestamp: touch.timestamp))
      if search == nil, let onSwipe, onSwipe(path, centers, shifted, caps) {
        return
      }
    }
    gate.recordTap(at: touch.timestamp)
    if let pending { accessLetter(pending.letter, at: pending.point) }
  }
  func accessLetter(_ letter: String, at point: CGPoint? = nil) { type(letter, at: point) }
  func refreshCase() {
    let font = letterFont
    for button in letters {
      let title = shifted ? button.letter.uppercased() : button.letter
      if button.title(for: .normal) != title { button.setTitle(title, for: .normal) }
      if button.titleLabel?.font != font { button.titleLabel?.font = font }
    }
    let img = caps ? Self.capsImage : shifted ? Self.shiftFillImage : Self.shiftImage
    if shiftKey?.image(for: .normal) !== img { shiftKey?.setImage(img, for: .normal) }
    shiftKey?.tintColor = shifted ? .black : .label
    shiftKey?.face.backgroundColor = shifted ? .white : modifierColor
  }
}
