// Exercise the keyboard's draft ownership rules against different host behaviors.
import Foundation

@MainActor final class UITextDocumentProxy {
  var field = UUID()
  var isSecureTextEntry: Bool? = false
  var selectedText: String?
  var left = "Call"
  var documentContextAfterInput: String? = " tomorrow"
  var exposesMark = false
  var ignoresMark = false
  var mark = ""
  var writes = 0
  var documentContextBeforeInput: String? { left + (exposesMark ? mark : "") }
  func setMarkedText(_ text: String, selectedRange: NSRange) {
    precondition(selectedRange == NSRange(location: text.utf16.count, length: 0))
    writes += 1
    if !ignoresMark { mark = text }
  }
  func unmarkText() {
    left += mark
    mark = ""
  }
}
@MainActor enum KeyboardDocumentIdentifier {
  static func read(from proxy: UITextDocumentProxy) -> UUID? { proxy.field }
}
@main enum DraftTests {
  @MainActor static func main() {
    for exposed in [true, false] {
      for ignored in [false, true] {
        let p = UITextDocumentProxy()
        p.exposesMark = exposed
        p.ignoresMark = ignored
        let edge = Boundary(field: p.field, before: "Call", after: " tomorrow")
        let draft = InlineDraft()
        for text in ["Julian", "Julia 👋", "Julia 👋"] { draft.show(text, proxy: p, target: edge) }
        precondition(p.writes == 2 && p.mark == (ignored ? "" : " Julia 👋"))
        precondition(draft.base(p, target: edge) == "Call")
        draft.end(p)
        precondition(p.writes == 3 && p.left == "Call" && p.mark.isEmpty && !draft.active)
        draft.end(p)
        precondition(p.writes == 3)
      }
    }
    do {
      let p = UITextDocumentProxy()
      let edge = Boundary(field: p.field, before: p.left, after: " tomorrow")
      let draft = InlineDraft()
      let limit = String(repeating: "a", count: InlineDraft.inlineLimit)
      draft.show(limit, proxy: p, target: edge)
      draft.show(limit + "b", proxy: p, target: edge)
      precondition(p.writes == 1 && p.mark == " " + limit)
      draft.end(p)
      precondition(p.left == "Call" && !draft.active && p.mark.isEmpty)
    }
    // Sending from an empty field (e.g. tapping iMessage Send while recording)
    // clears the exposed marked text back to "". base() must detect the send
    // and refuse re-insertion instead of matching the initial empty boundary.
    do {
      let p = UITextDocumentProxy()
      p.left = ""
      p.documentContextAfterInput = ""
      p.exposesMark = true
      let edge = Boundary(field: p.field, before: "", after: "")
      let draft = InlineDraft()
      draft.show("On my way now", proxy: p, target: edge)
      precondition(draft.base(p, target: edge) == "")
      p.mark = ""
      p.left = ""
      precondition(draft.base(p, target: edge) == nil)
      draft.end(p)
      precondition(p.writes == 1 && !draft.active)
    }
    // Long inline draft where host exposes only a trailing window of context.
    do {
      let p = UITextDocumentProxy()
      p.left = ""
      p.documentContextAfterInput = ""
      p.exposesMark = true
      let edge = Boundary(field: p.field, before: "", after: "")
      let draft = InlineDraft()
      let longText = String(repeating: "word ", count: 60)
      draft.show(longText, proxy: p, target: edge)
      p.mark = String(longText.suffix(120))
      precondition(draft.base(p, target: edge) == "")
      p.mark = ""
      precondition(draft.base(p, target: edge) == nil)
    }
    for change: (UITextDocumentProxy) -> Void in [
      { $0.field = UUID() }, { $0.selectedText = "x" }, { $0.left = "Other" },
      { $0.documentContextAfterInput = " now" }, { $0.isSecureTextEntry = true },
    ] {
      let p = UITextDocumentProxy()
      let edge = Boundary(field: p.field, before: p.left, after: " tomorrow")
      let draft = InlineDraft()
      draft.show("Julia", proxy: p, target: edge)
      change(p)
      precondition(draft.base(p, target: edge) == nil)
      draft.show("stale", proxy: p, target: edge)
      draft.end(p)
      precondition(p.writes == 1 && !draft.active)
      draft.show("stale", proxy: p, target: edge)
      precondition(p.writes == 1)
    }
    print("Inline draft ownership, revisions, ignored marks, cancellation and field changes passed")
  }
}
