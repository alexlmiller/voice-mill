import Foundation

// Compile against the frozen release. Defaults are constructed in memory.
struct Trial: Codable {
  let text: String
  let dictionary: [String: String]
}
struct Output: Encodable {
  let cleaned: String
  let ms: Double
}

@main
struct Baseline {
  static func main() throws {
    let decoder = JSONDecoder(), encoder = JSONEncoder()
    while let line = readLine() {
      let input = try decoder.decode(Trial.self, from: Data(line.utf8))
      let rules = Preferences().rules + input.dictionary.map { Rule(heard: $0.key, intended: $0.value) }
      let start = DispatchTime.now().uptimeNanoseconds
      let cleaned = Cleanup.apply(input.text, rules: rules)
      let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
      print(String(decoding: try encoder.encode(Output(cleaned: cleaned, ms: ms)), as: UTF8.self))
    }
  }
}
