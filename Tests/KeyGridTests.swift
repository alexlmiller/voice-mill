import CoreGraphics

enum KeyGridTests {
  static func run() {
    for width: CGFloat in [264, 310, 320, 375, 393, 402, 452, 528, 655, 801] {
      for height in [VoiceRow.height, VoiceRow.height + VoiceRow.statusHeight,
                     VoiceRow.height + VoiceRow.pickerHeight] {
        func layout(_ globe: Bool, _ actual: CGFloat) -> VoiceRow {
          VoiceRow(bounds: CGRect(x: 12, y: 0, width: width, height: actual),
                   preferredHeight: height, needsGlobe: globe)
        }
        let standard = layout(true, height)
        for globe in [true, false] {
          let row = layout(globe, height)
          let restored = layout(globe, 267)
          let slots = [row.globe, row.emoji, row.mic, row.backspace, row.enter, row.toggle]
          precondition(slots == [restored.globe, restored.emoji, restored.mic,
                                restored.backspace, restored.enter, restored.toggle],
                       "controls outside restored keyboard")
          precondition(row.globe.width == (globe ? row.emoji.width : 0))
          var edge: CGFloat = 12
          for slot in slots {
            precondition(slot.minX == edge && slot.height == 56 && slot.maxY == height)
            precondition(slot.width >= 44 || (!globe && slot == row.globe))
            edge = slot.maxX
          }
          precondition(edge == width + 12)
          precondition(row.mic.width >= min(100, width - 5 * 44))
          precondition(row.mic.width == standard.mic.width + (globe ? 0 : standard.globe.width))
          precondition(row.backspace == standard.backspace && row.enter == standard.enter
                       && row.toggle == standard.toggle)
        }
      }
    }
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

    // Standard portrait iPhones (SE through Pro Max) span edge-to-edge with 3.5 pt inset.
    let phones: [(CGFloat, CGFloat)] = [
      (375, 36.8), (393, 38.6), (402, 39.5), (440, 43.3),
    ]
    for (width, expectedPitch) in phones {
      let grid = KeyGrid(layout: .outerPortrait, displayWidth: width, available: width, toolbar: false)
      precondition(close(grid.pitch, expectedPitch) && close(grid.gap, 6))
      let row0 = grid.frames(row: 0, units: letters)
      precondition(close(row0[0].face.minX, 6.5) && close(width - row0[9].face.maxX, 6.5))
      precondition(close(row0[0].face.width, expectedPitch - 6))
      let row3 = grid.frames(row: 3, units: web, space: 3)
      precondition(close(row3.first!.face.minX, 6.5) && close(width - row3.last!.face.maxX, 6.5))
      for (row, units) in [(0, letters), (1, home), (2, shift), (3, web), (3, text)] {
        let frames = grid.frames(row: row, units: units, space: units.firstIndex(of: 0))
        var edge: CGFloat = 0
        for (slot, face) in frames {
          precondition(close(edge, slot.minX) && slot.contains(face))
          edge = slot.maxX
        }
        precondition(close(edge, width))
      }
    }
    print("Keyboard geometry passed")
  }
}
