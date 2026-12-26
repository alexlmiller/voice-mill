import Foundation

#if canImport(UIKit)
  import UIKit
#endif

// Never approximate a draft with backspaces or replace a selection.
@MainActor final class InlineDraft {
  static let inlineLimit = 2000
  private var shown = ""
  private var priorBefore = ""
  private var anchor: Boundary?
  private var hostExposesDraft = false
  private var hostObservedHasText = false
  private(set) var writing = false
  var active: Bool { anchor != nil }
  func base(_ p: UITextDocumentProxy, target: Boundary) -> String? {
    guard p.isSecureTextEntry != true, p.selectedText?.isEmpty != false,
      KeyboardDocumentIdentifier.read(from: p) == target.field,
      anchor == nil || anchor == target
    else { return nil }
    let left = p.documentContextBeforeInput ?? ""
    let after = p.documentContextAfterInput ?? ""
    if !shown.isEmpty {
      if p.hasText {
        hostObservedHasText = true
      } else if hostObservedHasText {
        // Real iOS UITextView/UITextField keeps markedText out of
        // documentContextBeforeInput while reflecting it in hasText. Once the
        // host has confirmed non-empty text for our active draft, hasText
        // dropping back to false means the host sent or cleared the field.
        return nil
      }
      if left.hasSuffix(shown) {
        let prior = String(left.dropLast(shown.count))
        if Boundary(field: target.field, before: prior, after: after) == target {
          hostExposesDraft = true
          return prior
        }
      }
      // Some hosts truncate documentContextBeforeInput to a trailing window on
      // long drafts. Accept a non-empty suffix of our own marked text.
      if !left.isEmpty, shown.count > left.count, left.count >= min(shown.count, 32),
        shown.hasSuffix(left),
        Boundary(field: target.field, before: priorBefore, after: after) == target
      {
        hostExposesDraft = true
        return priorBefore
      }
    }
    // A host can keep the composition out of the proxy's committed context.
    // Only accept the original boundary if the host has not exposed the draft;
    // once exposed, returning to an empty/original box means the host sent or
    // cleared the text (for example, tapping iMessage Send while recording).
    if !hostExposesDraft,
      Boundary(field: target.field, before: left, after: after) == target
    {
      return left
    }
    return nil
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
    if anchor == nil { priorBefore = prior }
    anchor = target
    shown = update
    write(shown, to: p, commit: false)
    if p.hasText { hostObservedHasText = true }
    let left = p.documentContextBeforeInput ?? ""
    if left.hasSuffix(shown)
      || (!left.isEmpty && shown.count > left.count && left.count >= min(shown.count, 32)
        && shown.hasSuffix(left))
    {
      hostExposesDraft = true
    }
  }
  func end(_ p: UITextDocumentProxy) {
    defer {
      shown = ""
      priorBefore = ""
      anchor = nil
      hostExposesDraft = false
      hostObservedHasText = false
    }
    guard let anchor, base(p, target: anchor) != nil else { return }
    write("", to: p, commit: true)
  }
}
