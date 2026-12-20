import UIKit

final class GestureKey: BoardKey {
  weak var board: Board?
  var key = ""
  private var first: CGPoint?
  private var landed: TimeInterval = 0
  private var current: CGPoint = .zero
  private var dragTarget: UIButton?
  private var timer: Timer?
  private var original = 0
  private var dragged = false
  override func accessibilityActivate() -> Bool {
    guard isEnabled else { return false }
    board?.type(key)
    return true
  }
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let board, !board.active, let touch = touches.first else { return }
    if key == "space" {
      board.settleTaps(at: touch.timestamp)
      if board.page == 0 { board.pendingSpace = self }
    }
    landed = touch.timestamp
    first = touch.location(in: board)
    current = first!
    if key == "space" { board.onPracticeTouch?(current, self) }
    original = board.page
    dragged = false
    board.keyDown(self)
    if key == "123" || key == "#+=" {
      board.symbolLayer(self)
      return
    }
    if key == "space" && board.search == nil {
      timer = .scheduledTimer(withTimeInterval: 0.33, repeats: false) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.first != nil, let board = self.board, self.window != nil,
            !board.active
          else { return }
          board.trackpad(true)
        }
      }
    } else if key.count == 1 {
      board.arm(touch, button: self, letter: key)
    }
  }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let board, let first, let touch = touches.first else { return }
    let p = touch.location(in: board)
    if key == "space" {
      if board.moving {
        let delta = Int((p.x - current.x) / 9)
        if delta != 0 {
          current.x += CGFloat(delta) * 9
          board.onMove?(delta)
        }
      } else {
        current = p
      }
    } else if key == "shift" || key == "123" || key == "#+=" {
      if hypot(p.x - first.x, p.y - first.y) > 12 { dragged = true }
      guard dragged else { return }
      dragTarget?.layer.opacity = 1
      dragTarget = board.currentRows.first { key in
        if self.key == "shift" && !(key is Letter) { return false }
        return key.title(for: .normal)?.count == 1 && key.frame.insetBy(dx: -3, dy: -4).contains(p)
      }
      dragTarget?.layer.opacity = 0.45
    } else {
      _ = board.dragVariant(touch)
    }
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    finish(touches.first, cancel: false)
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    finish(touches.first, cancel: true)
  }
  // A fast following letter can lift before Space. Resolve the space
  // first, once, without taking a held trackpad gesture away from the user.
  func settleSpace(at time: TimeInterval) {
    guard let board, board.pendingSpace === self, let start = first, !board.moving,
      frame.insetBy(dx: -10, dy: -13).contains(current)
        || TapOrder<ObjectIdentifier>.spaceRoll(from: start, to: current, duration: time - landed)
    else { return }
    first = nil
    timer?.invalidate()
    board.pendingSpace = nil
    board.keyUp(self)
    board.type("space")
  }
  private func finish(_ touch: UITouch?, cancel: Bool) {
    guard let start = first else { return }
    first = nil
    timer?.invalidate()
    guard let board else { return }
    if board.pendingSpace === self { board.pendingSpace = nil }
    board.keyUp(self)
    dragTarget?.layer.opacity = 1
    defer { dragTarget = nil }
    if key == "123" || key == "#+=" {
      if dragged || cancel {
        let value = dragTarget?.title(for: .normal)
        if !cancel, let value { board.type(value) }
        board.page = original
        board.rebuild()
      }
      removeFromSuperview()
      return
    }
    if key == "space" && board.moving {
      board.trackpad(false)
      return
    }
    let variant = board.takeVariant(touch)
    guard !cancel, !board.active, let touch else { return }
    if let variant {
      if !variant.isEmpty { board.type(variant) }
      return
    }
    if key == "shift" && dragged {
      if let letter = dragTarget as? Letter { board.type(letter.letter.uppercased()) }
      return
    }
    let end = touch.location(in: board)
    if frame.insetBy(dx: -10, dy: -13).contains(end)
      || (key == "space"
        && TapOrder<ObjectIdentifier>.spaceRoll(
          from: start, to: end, duration: touch.timestamp - landed))
    {
      board.type(key)
    }
  }
}

final class VariantBar: UIStackView {
  private var variants = [String]()
  private var origin: CGFloat = 0
  private var initial = 0
  private var index = 0
  func present(_ values: [String], from key: CGRect, in width: CGFloat) {
    variants = values
    arrangedSubviews.forEach { $0.removeFromSuperview() }
    let step = min(44, (width - 8) / CGFloat(values.count))
    let right = key.midX > width / 2
    if right { variants.reverse() }
    initial = right ? variants.count - 1 : 0
    origin = key.midX
    let size = step * CGFloat(values.count)
    frame = CGRect(
      x: min(max(4, key.midX - (CGFloat(initial) + 0.5) * step), width - size - 4),
      y: max(0, key.minY - 46), width: size, height: 44)
    distribution = .fillEqually
    backgroundColor = .secondarySystemGroupedBackground
    layer.cornerRadius = 9
    layer.shadowOpacity = 0.18
    layer.shadowRadius = 3
    for value in variants {
      let label = UILabel()
      label.font = .systemFont(ofSize: value.count > 1 ? 15 : 23)
      label.text = value
      label.adjustsFontSizeToFitWidth = true
      label.textAlignment = .center
      label.layer.cornerRadius = 8
      label.clipsToBounds = true
      addArrangedSubview(label)
    }
    isHidden = false
    point(key.midX)
  }
  func point(_ x: CGFloat) {
    let step = bounds.width / CGFloat(max(1, variants.count))
    guard step > 0 else { return }
    let offset = abs(x - origin) < step / 2 ? initial : Int((x - frame.minX) / step)
    index = min(max(0, offset), variants.count - 1)
    for (n, v) in arrangedSubviews.enumerated() {
      v.backgroundColor = index == n ? .systemBlue : .clear
      (v as? UILabel)?.textColor = index == n ? .white : .label
    }
  }
  var result: String { variants[index] }
}

extension Board {
  func trackpad(_ on: Bool) {
    moving = on
    for button in currentRows {
      button.titleLabel?.alpha = on ? 0.05 : 1
      button.imageView?.alpha = on ? 0.05 : 1
    }
    if on { pulse() }
  }
  static let variants: [String: [String]] = {
    guard
      let file = Bundle.main.url(
        forResource: "held_key_characters", withExtension: "txt", subdirectory: "English"),
      let lines = try? String(contentsOf: file, encoding: .utf8)
    else { return [:] }
    var result = [String: [String]]()
    for line in lines.split(separator: "\n") {
      let parts = line.split(separator: "\t")
      guard parts.count == 3 else { continue }
      result[parts[0] == "’" ? "'" : String(parts[0])] = parts[2].split(separator: " ").map(
        String.init)
    }
    return result
  }()
  func disarm() {
    hold?.invalidate()
    holding = nil
    variantBar.isHidden = true
  }
  func arm(_ touch: UITouch, button: UIButton, letter: String) {
    disarm()
    let entries =
      letter == "." && domainKey
      ? [".", ".com", ".net", ".org", ".io", ".edu"] : Self.variants[letter] ?? []
    guard entries.count > 1, search == nil else { return }
    let id = ObjectIdentifier(touch)
    holding = id
    hold = .scheduledTimer(withTimeInterval: 0.37, repeats: false) { [weak self, weak button] _ in
      MainActor.assumeIsolated {
        guard let self, self.holding == id, !self.active, let button, button.window != nil else {
          return
        }
        self.preview.isHidden = true
        self.variantBar.present(
          entries, from: (button as? BoardKey)?.referenceFrame ?? button.frame, in: self.bounds.width)
      }
    }
  }
  func dragVariant(_ touch: UITouch) -> Bool {
    guard ObjectIdentifier(touch) == holding else { return false }
    let point = touch.location(in: self)
    if !variantBar.isHidden {
      variantBar.point(point.x)
      return true
    }
    if let origin = touch.view?.frame, !origin.insetBy(dx: -3, dy: -5).contains(point) { disarm() }
    return false
  }
  func takeVariant(_ touch: UITouch?) -> String? {
    guard let touch, holding == ObjectIdentifier(touch) else { return nil }
    defer { disarm() }
    guard !variantBar.isHidden else { return nil }
    let p = touch.location(in: self)
    guard bounds.contains(p), p.y < variantBar.frame.maxY + 90 else { return "" }
    variantBar.point(p.x)
    return variantBar.result
  }
}
