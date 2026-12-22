import Foundation

#if canImport(UIKit)
  import UIKit
#endif

// Never approximate a draft with backspaces or replace a selection.
@MainActor final class InlineDraft {
  static let inlineLimit = 140
  private var shown = ""
  private var anchor: Boundary?
  private(set) var writing = false
  var active: Bool { anchor != nil }
  func base(_ p: UITextDocumentProxy, target: Boundary) -> String? {
    guard p.isSecureTextEntry != true, p.selectedText?.isEmpty != false,
      KeyboardDocumentIdentifier.read(from: p) == target.field,
      anchor == nil || anchor == target
    else { return nil }
    let left = p.documentContextBeforeInput ?? ""
    // A host can keep the composition out of the proxy's committed
    // context. Accept only that exact starting boundary or our own suffix.
    if Boundary(field: target.field, before: left, after: p.documentContextAfterInput ?? "")
      == target
    {
      return left
    }
    guard left.hasSuffix(shown) else { return nil }
    let prior = String(left.dropLast(shown.count))
    guard
      Boundary(field: target.field, before: prior, after: p.documentContextAfterInput ?? "")
        == target
    else { return nil }
    return prior
  }
  private func write(_ text: String, to p: UITextDocumentProxy, commit: Bool) {
    writing = true
    defer { writing = false }
    p.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
    if commit { p.unmarkText() }
  }
  func show(_ text: String, proxy p: UITextDocumentProxy, target: Boundary) {
    guard !text.isEmpty, text.count <= Self.inlineLimit, let prior = base(p, target: target) else { return }
    let prefix = prior.last.map { $0.isWhitespace || "([{“".contains($0) ? "" : " " } ?? ""
    let update = prefix + text
    guard update != shown else { return }
    anchor = target
    shown = update
    write(shown, to: p, commit: false)
  }
  func end(_ p: UITextDocumentProxy) {
    defer {
      shown = ""
      anchor = nil
    }
    guard let anchor, base(p, target: anchor) != nil else { return }
    write("", to: p, commit: true)
  }
}
