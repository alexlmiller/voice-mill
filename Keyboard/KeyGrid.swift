import CoreGraphics

/// Measurements in points. The system supplies the outside bezel, including
/// the home-indicator area. Center the rows on the display inside that bezel.
struct KeyGrid {
  let span: CGFloat
  let pitch: CGFloat
  let control: CGFloat
  let gap: CGFloat
  let rowPitch: CGFloat
  let rowGap: CGFloat
  let bar: CGFloat
  let height: CGFloat
  private let faceOffset: CGFloat
  var margin: CGFloat { (span - 10 * pitch) / 2 }

  init(
    layout: TypingLayout, displayWidth: CGFloat, available: CGFloat, toolbar: Bool,
    height: CGFloat? = nil
  ) {
    // The host adds different amounts of padding below the extension on
    // each display. Measure the baseline from the bottom of its window.
    let inset: CGFloat
    let rows: CGFloat
    let spacing: CGFloat
    let lastInset: CGFloat
    let tools: CGFloat
    switch layout {
    case .outerPortrait:
      // Standard iPhones span edge-to-edge in portrait; the wider closed Duo
      // outer display adds extra side bezel to clear its corner radius.
      let side: CGFloat = displayWidth >= 460 ? 15.5 : 3.5
      (inset, rows, spacing, lastInset, tools) = (side, 228, 11, 7, 39)
    case .outerLandscape:
      (inset, rows, spacing, lastInset, tools) = (76.5, 169, 9, 4, 33)
    case .innerPortrait:
      (inset, rows, spacing, lastInset, tools) = (13.5, 239, 14, 3, 39)
    case .innerLandscape:
      (inset, rows, spacing, lastInset, tools) = (80, 207, 13, 4, 37)
    }
    span = max(1, available)
    pitch = min(span, max(320, displayWidth - 2 * inset)) / 10
    control = pitch * (layout == .innerPortrait || layout == .innerLandscape ? 0.935 : 1)
    let minGap: CGFloat = pitch >= 36 ? 6 : 0
    gap = min(10, max(minGap, (pitch * 0.138).rounded()), pitch / 4)
    let preferred = rows + (toolbar ? tools : 0)
    let actual = max(0, height ?? preferred)
    let scale = min(1, actual / preferred)
    self.height = actual
    bar = toolbar ? tools * scale : 0
    // Keep the same row pitch with and without suggestions. The host
    // can also supply a taller window when the Duo is partially folded.
    let extra = layout == .outerPortrait ? 4 * scale : 0
    rowPitch = (actual - bar - extra) / 4
    rowGap = spacing * scale
    faceOffset = rowGap - lastInset * scale + extra
  }

  /// Place faces inside contiguous targets. Home-row end keys own the
  /// half-key margins. Shift and Delete keep their full 1.5-key targets.
  func frames(row: Int, units: [CGFloat], space: Int? = nil) -> [(slot: CGRect, face: CGRect)] {
    let step = space == nil ? pitch : control
    let slack = 10 * pitch - units.reduce(0, +) * step
    var x = margin + (space == nil ? slack / 2 : 0)
    let y = bar + CGFloat(row) * rowPitch
    return units.enumerated().map { index, count in
      let width = count * step + (index == space ? slack : 0)
      let first = index == 0
      let last = index == units.count - 1
      let left = first ? 0 : x
      let right = last ? span : x + width
      let slot = CGRect(x: left, y: y, width: right - left,
                        height: row == 3 ? height - y : rowPitch)
      let trim = row == 2 && (first || last) ? pitch * 0.2 : 0
      let face = CGRect(x: x + gap / 2 + (last ? trim : 0), y: y + faceOffset,
                        width: width - gap - trim, height: rowPitch - rowGap)
      x += width
      return (slot, face)
    }
  }

  /// Visible keycap (`face`) frames for the 26 letters and spacebar in board
  /// coordinates, matching `BoardKey.referenceFrame` without bezel slot bias.
  func spatialFaces(leftOffset: CGFloat = 0, bottomUnits: [CGFloat] = [1, 1, 1, 0, 1, 1.5])
    -> [Character: CGRect]
  {
    var boxes = [Character: CGRect]()
    boxes.reserveCapacity(27)
    let rows: [(Int, [Character], [CGFloat])] = [
      (0, Array("qwertyuiop"), [CGFloat](repeating: 1, count: 10)),
      (1, Array("asdfghjkl"), [CGFloat](repeating: 1, count: 9)),
      (2, Array("zxcvbnm"), [1.5] + [CGFloat](repeating: 1, count: 7) + [1.5]),
    ]
    for (row, chars, units) in rows {
      let placed = frames(row: row, units: units)
      let start = row == 2 ? 1 : 0
      for (i, ch) in chars.enumerated() {
        boxes[ch] = placed[start + i].face.offsetBy(dx: leftOffset, dy: 0)
      }
    }
    if let spIdx = bottomUnits.firstIndex(of: 0) {
      let bottom = frames(row: 3, units: bottomUnits, space: spIdx)
      boxes[" "] = bottom[spIdx].face.offsetBy(dx: leftOffset, dy: 0)
    }
    return boxes
  }
}

/// The host supplies the bottom bezel. Keep the mic anchored above it as status changes.
struct VoiceRow {
  static let height: CGFloat = 56
  static let pickerHeight: CGFloat = 168
  static let statusHeight: CGFloat = 44
  let emoji: CGRect
  let globe: CGRect
  let mic: CGRect
  let backspace: CGRect
  let enter: CGRect
  let toggle: CGRect

  init(bounds: CGRect, preferredHeight: CGFloat, needsGlobe: Bool) {
    // Give Talk three shares and each side key one. Keep the edit keys in
    // place when the system supplies its own globe, giving Talk the extra room.
    let side = min(bounds.width / 6, 60, max(44, (bounds.width / 8).rounded()))
    // The host can clip to the compact height before the old full-height bounds resize.
    let visible = min(bounds.height, preferredHeight)
    let row = CGRect(x: bounds.minX, y: bounds.minY + max(0, visible - Self.height),
                     width: bounds.width, height: min(visible, Self.height))
    globe = CGRect(x: row.minX, y: row.minY, width: needsGlobe ? side : 0, height: row.height)
    toggle = CGRect(x: row.maxX - side, y: row.minY, width: side, height: row.height)
    enter = CGRect(x: toggle.minX - side, y: row.minY, width: side, height: row.height)
    backspace = CGRect(x: enter.minX - side, y: row.minY, width: side, height: row.height)
    emoji = CGRect(x: globe.maxX, y: row.minY, width: side, height: row.height)
    mic = CGRect(x: emoji.maxX, y: row.minY, width: backspace.minX - emoji.maxX, height: row.height)
  }
}
