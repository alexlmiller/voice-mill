import Foundation

public struct PredictionKeyGeometry: Sendable {
  let character: Character
  let frame: CGRect
}
enum PredictiveKeyboardError: Error { case invalidSwipeModel(String) }

struct LetterKeyLayout {
  let defaultGeometry: [PredictionKeyGeometry] = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated()
    .flatMap { row, letters in
      let offset = Double(10 - letters.count) / 2
      return letters.enumerated().map { col, ch in
        PredictionKeyGeometry(
          character: ch,
          frame: CGRect(x: (offset + Double(col)) * 40, y: Double(row) * 50, width: 40, height: 50))
      }
    }
}
