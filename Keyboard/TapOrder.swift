import Foundation

// A second landing settles an earlier overlapping tap before either thumb
// lifts. UIKit can deliver their lifts in reverse order, even on one key.
struct TapOrder<ID: Hashable> {
  private var pending: [(ID, String)] = []
  mutating func land(_ id: ID, letter: String) {
    pending.append((id, letter))
  }
  mutating func finish(_ id: ID) -> String? {
    guard let index = pending.firstIndex(where: { $0.0 == id }) else { return nil }
    return pending.remove(at: index).1
  }
  mutating func settle(except protected: Set<ID>) -> [(ID, String)] {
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
