import Foundation

@main enum TapTests {
  static func main() {
    // Non-overlapping, rolling and reverse-release orders, including repeats.
    let phrase = "audio queue coffee bookkeeper beautiful vowels aeioouu"
    var cases = 0
    for n in 1...5 {
      for reverse in [false, true] {
        for offset in 0..<n {
          let input = Array(String(repeating: "a", count: offset) + phrase)
          var output = ""
          var order = TapOrder<Int>()
          for i in stride(from: 0, to: input.count, by: n) {
            var fingers = Array(i..<min(i + n, input.count))
            for j in fingers {
              for (_, value) in order.settle(except: []) { output += value }
              order.land(j, letter: String(input[j]))
            }
            if reverse { fingers.reverse() }
            for j in fingers { if let key = order.finish(j) { output += key } }
          }
          precondition(output == String(input))
          cases += 1
        }
      }
    }
    let edge = CGPoint(x: 160, y: 600)
    let roll = CGPoint(x: 168, y: 573)
    precondition(TapOrder<Int>.spaceRoll(from: edge, to: roll, duration: 0.08))
    precondition(TapOrder<Int>.spaceRoll(from: edge, to: roll, duration: 0.24))
    precondition(!TapOrder<Int>.spaceRoll(from: edge, to: roll, duration: 0.29))
    precondition(!TapOrder<Int>.spaceRoll(from: edge, to: CGPoint(x: 0, y: 0), duration: 0.05))
    var order = TapOrder<Int>()
    order.land(0, letter: "i")
    order.land(1, letter: "e")
    precondition(order.settle(except: [0]).map(\.1) == ["e"])
    precondition(order.finish(1) == nil && order.finish(0) == "i")
    precondition(
      !TapOrder<Int>.swipeIntent(confirmed: false, duration: 0.07, distance: 100, pitch: 40))
    precondition(
      !TapOrder<Int>.swipeIntent(confirmed: true, duration: 0.04, distance: 88, pitch: 40))
    precondition(
      TapOrder<Int>.swipeIntent(confirmed: true, duration: 0.21, distance: 88, pitch: 40))
    precondition(
      TapOrder<Int>.swipeIntent(confirmed: false, duration: 0.15, distance: 141, pitch: 40))

    // GestureTap rollover rules: Space, Shift, single-char punctuation/digits,
    // layer rebuilds, trackpad/Shift-drag/variant-bar protection, and drag-off cancel.
    precondition(GestureTap<Int>.isPendingKey("space"))
    precondition(GestureTap<Int>.isPendingKey("shift"))
    precondition(GestureTap<Int>.isPendingKey(","))
    precondition(GestureTap<Int>.isPendingKey("'"))
    precondition(GestureTap<Int>.isPendingKey("5"))
    precondition(!GestureTap<Int>.isPendingKey("123"))
    precondition(!GestureTap<Int>.isPendingKey("#+="))

    precondition(GestureTap<Int>.rebuildsOnCommit(key: "'", page: 1))
    precondition(GestureTap<Int>.rebuildsOnCommit(key: "space", page: 1))
    precondition(GestureTap<Int>.rebuildsOnCommit(key: "return", page: 2))
    precondition(!GestureTap<Int>.rebuildsOnCommit(key: "space", page: 0))
    precondition(!GestureTap<Int>.rebuildsOnCommit(key: "5", page: 1))

    let spaceFrame = CGRect(x: 90, y: 170, width: 180, height: 42)
    let spaceTap = GestureTap(
      id: 1, key: "space", start: CGPoint(x: 160, y: 185), current: CGPoint(x: 165, y: 155),
      landed: 10.0)
    // Space rolling slightly above key before Shift/letter lands still settles.
    precondition(
      spaceTap.canSettle(in: spaceFrame, at: 10.10, moving: false, variantVisible: false))
    // Trackpad mode or open variant bar must never settle prematurely.
    precondition(
      !spaceTap.canSettle(in: spaceFrame, at: 10.10, moving: true, variantVisible: false))
    precondition(
      !spaceTap.canSettle(in: spaceFrame, at: 10.10, moving: false, variantVisible: true))
    // Slow drag outside bounds cancels instead of settling.
    precondition(
      !spaceTap.canSettle(in: spaceFrame, at: 10.40, moving: false, variantVisible: false))

    let shiftFrame = CGRect(x: 4, y: 120, width: 48, height: 42)
    var shiftTap = GestureTap(
      id: 2, key: "shift", start: CGPoint(x: 24, y: 140), current: CGPoint(x: 26, y: 141),
      landed: 11.0)
    precondition(
      shiftTap.canSettle(in: shiftFrame, at: 11.05, moving: false, variantVisible: false))
    shiftTap.dragged = true
    precondition(
      !shiftTap.canSettle(in: shiftFrame, at: 11.05, moving: false, variantVisible: false))

    let commaFrame = CGRect(x: 60, y: 120, width: 42, height: 42)
    var commaTap = GestureTap(
      id: 3, key: ",", start: CGPoint(x: 80, y: 140), current: CGPoint(x: 81, y: 141),
      landed: 12.0)
    precondition(
      commaTap.canSettle(in: commaFrame, at: 12.04, moving: false, variantVisible: false))
    commaTap.current = CGPoint(x: 140, y: 140)
    precondition(
      !commaTap.canSettle(in: commaFrame, at: 12.04, moving: false, variantVisible: false))

    // Simulate overlapping multi-key rollovers in landing order:
    // letter->123, space->shift->letter, letter->delete, letter->return,
    // ','->space, and two-thumb overlapping double-space.
    struct MockBoard {
      var order = TapOrder<Int>()
      var pending: (tap: GestureTap<Int>, frame: CGRect)?
      var page = 0
      var shifted = false
      var events = [String]()

      mutating func settle(at time: TimeInterval) {
        if let p = pending,
          p.tap.canSettle(in: p.frame, at: time, moving: false, variantVisible: false)
        {
          pending = nil
          commit(p.tap.key)
        }
        for (_, letter) in order.settle(except: []) { commit(letter) }
      }
      mutating func commit(_ key: String) {
        if key == "shift" {
          shifted.toggle()
          events.append("shift:\(shifted)")
          return
        }
        let out = key.count == 1 && page == 0 && shifted ? key.uppercased() : key
        events.append(out)
        if key != "shift" { shifted = false }
        if GestureTap<Int>.rebuildsOnCommit(key: key, page: page) { page = 0 }
      }
      mutating func landLetter(_ id: Int, _ ch: String, at time: TimeInterval) {
        settle(at: time)
        order.land(id, letter: ch)
      }
      mutating func liftLetter(_ id: Int) {
        if let ch = order.finish(id) { commit(ch) }
      }
      mutating func landGesture(_ id: Int, _ key: String, frame: CGRect, at time: TimeInterval) {
        let beforePage = page
        settle(at: time)
        if beforePage != page {
          commit(key)
          return
        }
        let c = CGPoint(x: frame.midX, y: frame.midY)
        if GestureTap<Int>.isPendingKey(key) {
          pending = (GestureTap(id: id, key: key, start: c, current: c, landed: time), frame)
        } else if key == "123" {
          page = 1
          events.append("123")
        }
      }
      mutating func liftGesture(_ id: Int, at time: TimeInterval) {
        guard let p = pending, p.tap.id == id else { return }
        pending = nil
        if p.tap.shouldCommit(in: p.frame, at: p.tap.current, time: time) { commit(p.tap.key) }
      }
      mutating func tapPlain(_ key: String, at time: TimeInterval) {
        settle(at: time)
        commit(key)
      }
    }

    var b = MockBoard()
    // 1. Letter -> 123 (letter settles before page switch)
    b.landLetter(1, "a", at: 1.00)
    b.landGesture(2, "123", frame: shiftFrame, at: 1.03)
    b.liftLetter(1)
    precondition(b.events == ["a", "123"] && b.page == 1)

    // 2. ',' -> space on page 1, then "'" -> space across rebuild to page 0
    b.events.removeAll()
    b.landGesture(3, ",", frame: commaFrame, at: 1.10)
    b.landGesture(4, "space", frame: spaceFrame, at: 1.13)
    b.liftGesture(3, at: 1.15)
    b.liftGesture(4, at: 1.17)
    precondition(b.events == [",", "space"] && b.page == 0)

    b.events.removeAll()
    b.page = 1
    b.landGesture(5, "'", frame: commaFrame, at: 1.20)
    b.landGesture(6, "space", frame: spaceFrame, at: 1.22)
    b.liftGesture(5, at: 1.25)
    b.liftGesture(6, at: 1.27)
    precondition(b.events == ["'", "space"] && b.page == 0)

    // 3. Space -> Shift -> Letter (reverse lifts preserve uppercase)
    b.events.removeAll()
    b.landGesture(7, "space", frame: spaceFrame, at: 2.00)
    b.landGesture(8, "shift", frame: shiftFrame, at: 2.03)
    b.landLetter(9, "t", at: 2.06)
    b.liftLetter(9)
    b.liftGesture(8, at: 2.08)
    b.liftGesture(7, at: 2.09)
    precondition(b.events == ["space", "shift:true", "T"] && !b.shifted)

    // 4. Overlapping two-thumb double-space
    b.events.removeAll()
    b.landGesture(10, "space", frame: spaceFrame, at: 3.00)
    b.landGesture(11, "space", frame: spaceFrame, at: 3.04)
    b.liftGesture(10, at: 3.06)
    b.liftGesture(11, at: 3.09)
    precondition(b.events == ["space", "space"])

    // 5. Letter -> delete and Letter -> return preserve landing order
    b.events.removeAll()
    b.landLetter(12, "x", at: 4.00)
    b.tapPlain("delete", at: 4.03)
    b.liftLetter(12)
    b.landLetter(13, "y", at: 4.10)
    b.tapPlain("return", at: 4.12)
    b.liftLetter(13)
    precondition(b.events == ["x", "delete", "y", "return"])

    print(
      "\(cases) tap order cases passed, including repeated vowels, rapid rolls, gesture rollovers and swipe protection"
    )
  }
}
