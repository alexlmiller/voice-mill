import Foundation

// Compiled against the unmodified release sources. Only the distance command
// takes reference answers. Arrays preserve the caller's ordering.
@main
struct Reference {
  static func main() throws {
    let folder = URL(fileURLWithPath: "Keyboard/English")
    func dictionary() throws -> SwipeLexicon {
      try SwipeLexicon(contentsOf: folder.appendingPathComponent("swipe_lexicon.kvsl"))
    }
    let args = CommandLine.arguments
    let input = try JSONDecoder().decode([String].self, from: Data(FileHandle.standardInput.readDataToEndOfFile()))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    func emit<T: Encodable>(_ result: T) throws {
      try FileHandle.standardOutput.write(contentsOf: encoder.encode(result))
    }
    switch args[1] {
    case "replay":
      let words = try Words(directory: folder)
      precondition(EnglishContext.bundled != nil)
      try emit(input.map { words.replay($0) })
    case "distance":
      precondition(input.count % 2 == 0)
      try emit(stride(from: 0, to: input.count, by: 2).map {
        let d = PracticeDiff.typing(input[$0], input[$0 + 1])
        return [d.units, d.errors]
      })
    case "dictionary":
      var vocabulary = [String: Int]()
      try dictionary().withTables { t in
        for form in 0..<Int(t.formStart[t.nodeCount]) {
          for (spelling, frequency) in t.spellings(of: form) where frequency > 0 {
            let word = spelling.lowercased()
            guard word.utf8.allSatisfy({ (97...122).contains($0) }) else { continue }
            vocabulary[word] = max(frequency, vocabulary[word] ?? 0)
          }
        }
      }
      try emit(vocabulary)
    case "neighbors":
      try emit(dictionary().withTables { t in
        input.map { word in
          let bytes = Array(word.utf8)
          let single = SpellingSearch.singleEdit(bytes, in: t, keyBias: [])
          let two = SpellingSearch.find(bytes, in: t, distance: .two)
          let three = SpellingSearch.find(bytes, in: t, distance: .three)
          return Set(single.scores.keys).union(two.edits.scores.keys).union(two.swaps.scores.keys)
            .union(three.edits.scores.keys).union(three.spatial.scores.keys).sorted()
        }
      })
    case "deck":
      try emit((0..<2000).filter { !(1200..<1600).contains($0) }.compactMap { PracticeDeck.cue($0, mode: .type)?.target })
    default:
      fatalError("Unknown command")
    }
  }
}
