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
  var overrideHasText: Bool?
  var reads = 0
  var afterUnmark: (() -> Void)?
  var documentContextBeforeInput: String? {
    reads += 1
    return left + (exposesMark ? mark : "")
  }
  var hasText: Bool {
    overrideHasText
      ?? (!left.isEmpty || !mark.isEmpty || !(documentContextAfterInput ?? "").isEmpty
        || !(selectedText ?? "").isEmpty)
  }
  func setMarkedText(_ text: String, selectedRange: NSRange) {
    precondition(selectedRange == NSRange(location: text.utf16.count, length: 0))
    writes += 1
    if !ignoresMark { mark = text }
  }
  func unmarkText() {
    left += mark
    mark = ""
    afterUnmark?()
  }
}
@MainActor enum KeyboardDocumentIdentifier {
  static func read(from proxy: UITextDocumentProxy) -> UUID? { proxy.field }
}
@main enum DraftTests {
  @MainActor static func main() {
    for (left, words, right, expected) in [
      ("Meet ", "me", "today", "me "), ("Meet", "me", " today", " me"),
      ("Hey", ", Julia", "!", ", Julia"), ("Call (", "Julia", ")", "Julia"),
      ("Hello", "\nWorld", "", "\nWorld"), ("Done", ".", "Next", ". "),
      ("Save ", "20%", "off", "20% "), ("Pay ", "20", "dollars", "20 "), ("Go", "now", "", " now"),
    ] {
      let p = UITextDocumentProxy()
      p.left = left
      p.documentContextAfterInput = right
      p.exposesMark = true
      let edge = Boundary(field: p.field, before: left, after: right)
      let draft = InlineDraft()
      draft.show(words, proxy: p, target: edge)
      precondition(p.mark == expected)
      p.reads = 0
      let context = draft.insertionContext(p, target: edge)
      precondition(context?.insertion(words) == expected && p.mark.isEmpty && p.reads == 2)
    }
    do {
      let p = UITextDocumentProxy()
      let draft = InlineDraft()
      let edge = Boundary(field: p.field, before: p.left, after: " tomorrow")
      draft.show("Julia", proxy: p, target: edge)
      p.afterUnmark = { [weak p] in p?.left = "Changed" }
      precondition(draft.insertionContext(p, target: edge) == nil)
    }
    do {
      let p = UITextDocumentProxy()
      let draft = InlineDraft()
      p.selectedText = "Sam"
      let edge = Boundary(field: p.field, before: p.left, after: " tomorrow", selected: "Sam")
      draft.show("Julia", proxy: p, target: edge)
      precondition(!draft.active)
      p.reads = 0
      precondition(draft.insertionContext(p, target: edge)?.insertion("Julia") == " Julia")
      precondition(p.reads == 1)
      p.selectedText = "Lee"
      precondition(draft.insertionContext(p, target: edge) == nil)
    }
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
    // Real iOS UITextView / UITextField keeps markedText out of
    // documentContextBeforeInput (exposesMark == false) while flipping
    // hasText from false to true on setMarkedText and back to false on Send.
    // base() must detect the hasText drop and refuse any subsequent show/insert.
    do {
      let p = UITextDocumentProxy()
      p.left = ""
      p.documentContextAfterInput = ""
      p.exposesMark = false
      let edge = Boundary(field: p.field, before: "", after: "")
      let draft = InlineDraft()
      draft.show("Sounds good see you then", proxy: p, target: edge)
      precondition(p.hasText && (p.documentContextBeforeInput ?? "").isEmpty)
      precondition(draft.base(p, target: edge) == "")
      // Host Send clears the message box directly without unmarkText().
      p.mark = ""
      p.left = ""
      precondition(!p.hasText)
      precondition(draft.base(p, target: edge) == nil)
      draft.show("Sounds good see you then bye", proxy: p, target: edge)
      draft.end(p)
      precondition(p.writes == 1 && p.mark.isEmpty && !draft.active)
    }
    // Async hasText update: host does not expose marked text and updates hasText
    // after setMarkedText returns; once observed true, dropping to false means Send.
    do {
      let p = UITextDocumentProxy()
      p.left = ""
      p.documentContextAfterInput = ""
      p.exposesMark = false
      p.overrideHasText = false
      let edge = Boundary(field: p.field, before: "", after: "")
      let draft = InlineDraft()
      draft.show("On my way", proxy: p, target: edge)
      precondition(draft.base(p, target: edge) == "")
      p.overrideHasText = true
      precondition(draft.base(p, target: edge) == "")
      p.overrideHasText = false
      p.mark = ""
      precondition(draft.base(p, target: edge) == nil)
      draft.end(p)
      precondition(p.writes == 1 && !draft.active)
    }
    // Empty-field host that ignores setMarkedText completely: hasText stays false,
    // so dictation must still succeed at Stop without false Send detection.
    do {
      let p = UITextDocumentProxy()
      p.left = ""
      p.documentContextAfterInput = ""
      p.exposesMark = false
      p.ignoresMark = true
      let edge = Boundary(field: p.field, before: "", after: "")
      let draft = InlineDraft()
      draft.show("On my way", proxy: p, target: edge)
      precondition(!p.hasText)
      precondition(draft.base(p, target: edge) == "")
      draft.end(p)
      precondition(p.writes == 2 && !draft.active)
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
