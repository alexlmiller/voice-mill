import Foundation

// Optional standalone benchmark only. Compile alongside the pinned MIT
// SymSpellSwift sources, never in the keyboard extension.
@main struct Symmetric {
  static func main() throws {
    let vocab = try JSONDecoder().decode([String: Int].self, from:
      Data(contentsOf: URL(fileURLWithPath: "vocabulary.json")))
    let queries = try JSONDecoder().decode([String].self,
      from: FileHandle.standardInput.readDataToEndOfFile())
    let index = SymSpell(maxDictionaryEditDistance: 2)
    for (word, count) in vocab.sorted(by: { $0.key < $1.key }) {
      index.createDictionaryEntry(key: word, count: count)
    }
    precondition(index.wordCount == vocab.count)
    let terms = queries.map { word in
      index.lookup(word, verbosity: .all).map(\.term).sorted()
    }
    try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(terms))
  }
}
