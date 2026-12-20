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
    print(
      "\(cases) tap order cases passed, including repeated vowels, rapid rolls and swipe protection"
    )
  }
}
