import CoreGraphics
import Foundation

// A second landing settles an earlier overlapping tap before either thumb
// lifts. UIKit can deliver their lifts in reverse order, even on one key.
struct TapOrder<ID: Hashable> {
  private var pending: [(ID, String, CGPoint?)] = []
  mutating func land(_ id: ID, letter: String, at point: CGPoint? = nil) {
    pending.append((id, letter, point))
  }
  mutating func finish(_ id: ID) -> String? {
    finishWithPoint(id)?.letter
  }
  mutating func finishWithPoint(_ id: ID) -> (letter: String, point: CGPoint?)? {
    guard let index = pending.firstIndex(where: { $0.0 == id }) else { return nil }
    let item = pending.remove(at: index)
    return (item.1, item.2)
  }
  mutating func settle(except protected: Set<ID>) -> [(ID, String)] {
    settleWithPoints(except: protected).map { ($0.0, $0.1) }
  }
  mutating func settleWithPoints(except protected: Set<ID>) -> [(ID, String, CGPoint?)] {
    let taps = pending.filter { !protected.contains($0.0) }
    pending.removeAll { !protected.contains($0.0) }
    return taps
  }
  // A quick Space press can roll upward just outside the key while
  // reaching for the next letter. Preserve deliberate drag-off cancellation.
  static func spaceRoll(from: CGPoint, to: CGPoint, duration: TimeInterval) -> Bool {
    (0...0.28).contains(duration) && hypot(from.x - to.x, from.y - to.y) <= 34
  }
  static func swipeIntent(
    confirmed: Bool, duration: TimeInterval, distance: CGFloat, pitch: CGFloat
  ) -> Bool {
    // Short rolls between adjacent keys are taps, even with many coalesced events.
    guard pitch > 0, duration >= 0.055 else { return false }
    if confirmed { return distance >= pitch * 1.25 || duration >= 0.13 }
    return duration >= 0.1 && distance >= pitch * 2.5
  }
}

// Tracks an active gesture key press (Space, Shift, or single-character
// punctuation/digits) so overlapping touches settle in landing order without
// disrupting trackpad drags, Shift-drags, or open variant pickers.
struct GestureTap<ID: Hashable> {
  var id: ID
  var key: String
  var start: CGPoint
  var current: CGPoint
  var landed: TimeInterval
  var dragged = false

  static func isPendingKey(_ key: String) -> Bool {
    key == "space" || key == "shift" || key.count == 1
  }

  static func rebuildsOnCommit(key: String, page: Int) -> Bool {
    (page == 1 || page == 2) && ["space", "return", "'", "’"].contains(key)
  }

  func shouldCommit(
    in frame: CGRect, at point: CGPoint, time: TimeInterval,
    moving: Bool = false, variantVisible: Bool = false
  ) -> Bool {
    guard !moving, !variantVisible else { return false }
    if key == "shift" && dragged { return false }
    if frame.insetBy(dx: -10, dy: -13).contains(point) { return true }
    return key == "space"
      && TapOrder<ID>.spaceRoll(from: start, to: point, duration: time - landed)
  }

  func canSettle(
    in frame: CGRect, at time: TimeInterval, moving: Bool, variantVisible: Bool
  ) -> Bool {
    Self.isPendingKey(key)
      && shouldCommit(
        in: frame, at: current, time: time, moving: moving, variantVisible: variantVisible)
  }
}
