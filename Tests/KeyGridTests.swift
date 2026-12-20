import CoreGraphics

enum KeyGridTests {
  static func run() {
    let letters = [CGFloat](repeating: 1, count: 10)
    let home = Array(letters.dropLast())
    let shift = [CGFloat(1.5)] + Array(letters.dropLast(3)) + [1.5]
    let symbols: [CGFloat] = [1.5, 1.4, 1.4, 1.4, 1.4, 1.4, 1.5]
    let web: [CGFloat] = [1, 1, 1, 0, 1, 1, 1.5]
    let text: [CGFloat] = [1, 1, 1, 0, 1, 1.5]
    func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }
    let dimensions: [(TypingLayout, CGFloat, CGFloat, CGFloat, CGFloat)] = [
      (.outerPortrait, 466, 452, 43.5, 45), (.outerLandscape, 678, 528, 52.5, 33.25),
      (.innerPortrait, 669, 655, 64.2, 45.75), (.innerLandscape, 951, 801, 79.1, 38.75),
    ]
    for (layout, display, available, pitch, height) in dimensions {
      let plain = KeyGrid(layout: layout, displayWidth: display, available: available, toolbar: false)
      let bar = KeyGrid(layout: layout, displayWidth: display, available: available, toolbar: true)
      precondition(close(plain.pitch, pitch) && close(plain.rowPitch - plain.rowGap, height))
      precondition(close(plain.height + bar.bar, bar.height) && plain.rowPitch == bar.rowPitch)
      for grid in [plain, bar,
        KeyGrid(layout: layout, displayWidth: display, available: 310, toolbar: true, height: 180),
        KeyGrid(layout: layout, displayWidth: display, available: available, toolbar: false, height: 321)]
      {
        for (row, units) in [(0, letters), (1, home), (2, shift), (2, symbols),
                             (3, web), (3, text), (3, Array(text.dropFirst()))] {
          let frames = grid.frames(row: row, units: units, space: units.firstIndex(of: 0))
          var edge: CGFloat = 0
          for (slot, face) in frames {
            precondition(close(edge, slot.minX) && slot.contains(face))
            precondition(face.width > 0 && face.height > 0 && face.maxY <= grid.height)
            edge = slot.maxX
          }
          precondition(close(edge, grid.span))
        }
      }
    }
    // Closed Duo, Safari. The extension sits seven points from each edge.
    let duo = KeyGrid(layout: .outerPortrait, displayWidth: 466, available: 452, toolbar: false)
    let bottom = duo.frames(row: 3, units: web, space: 3)
    let q = duo.frames(row: 0, units: letters)[0].face
    precondition(q == CGRect(x: 11.5, y: 8, width: 37.5, height: 45))
    precondition(bottom[3].face == CGRect(x: 142, y: 176, width: 146.25, height: 45))
    precondition(close(bottom[5].face.midX, q.midX + 7.5 * duo.pitch))
    precondition(close(bottom[6].face.width, 59.25))
    let standard = duo.frames(row: 3, units: text, space: 3)
    precondition(close(standard[3].face.width, bottom[3].face.width + duo.pitch))
    precondition(standard[4].face == bottom[5].face)
    print("Duo keyboard geometry passed")
  }
}
