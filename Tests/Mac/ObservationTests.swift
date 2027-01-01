import Foundation

@main
struct ObservationTests {
  static func main() {
    let span = DictationObservation.Span(inserted: "send the file", before: "👋 ", after: " today")
    precondition(span.read("👋 send the file today") == "send the file")
    for edit in ["send the file", "Send the file", "send the file!", "send a file", "send the new file"] {
      guard case .bounded(let original, let revised) = span.result("👋 " + edit + " today"),
        original == span.inserted, revised == edit
      else { fatalError("Expected a verified edit") }
    }
    for unknown in ["send the file today", "👋 send the file", "👋 send the file again today",
                    "👋 then send the file today", "👋  today", "👋 other message today",
                    "👋 send the file and second file today"] {
      guard case .lost = span.result(unknown) else { fatalError("Ambiguous span") }
    }
    let blank = DictationObservation.Span(inserted: "Test", before: "", after: "")
    precondition(blank.read("Test") == "Test")
    guard case .lost = blank.result("Testing") else { fatalError("Extended final word") }
    print("Mac observation checks passed")
  }
}
