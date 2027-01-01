import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// A short-lived check of one insertion. Only the resulting counts go to disk.
/// AX offsets and lengths are UTF-16 code units.
struct DictationObservation {
  struct Span {
    let inserted: String
    let before: String
    let after: String

    func read(_ window: String) -> String? {
      let units = window.utf16
      guard units.count >= before.utf16.count + after.utf16.count,
        units.starts(with: before.utf16),
        units.suffix(after.utf16.count).elementsEqual(after.utf16)
      else { return nil }
      return String(units.dropFirst(before.utf16.count).dropLast(after.utf16.count))
    }

    func result(_ window: String) -> FeedbackMeter.Observation {
      guard let revised = read(window), revised.utf8.count <= 4096 else { return .lost }
      // Snapshots cannot tell a continuation or replacement of the entire field
      // from corrections. Require stable word boundaries for lexical changes.
      let old = FeedbackMeter.tokens(inserted)
      let new = FeedbackMeter.tokens(revised)
      guard !old.isEmpty, !new.isEmpty else { return .lost }
      if old != new {
        guard old.first == new.first, old.last == new.last,
          min(old.count, new.count) >= 2,
          !new.starts(with: old), !new.suffix(old.count).elementsEqual(old)
        else { return .lost }
      }
      return .bounded(inserted: inserted, revised: revised)
    }
  }

  private let field: AXUIElement
  private let start: Int
  private let trailing: Int
  private let span: Span

  static func capture(_ inserted: String) -> Self? {
    guard inserted.utf8.count <= 4096, let field = focusedField(),
      let (count, selection) = position(field), selection.length == 0
    else { return nil }
    let start = selection.location
    let trailing = count - start
    let left = min(start, 32)
    let right = min(trailing, 32)
    guard let before = text(field, start - left, left),
      let after = text(field, start, right)
    else { return nil }
    return Self(field: field, start: start, trailing: trailing,
                span: Span(inserted: inserted, before: before, after: after))
  }

  func confirmed() -> Bool {
    guard let window = snapshot(confirming: true) else { return false }
    return span.read(window) == span.inserted
  }

  func finish() -> FeedbackMeter.Observation {
    guard let window = snapshot(confirming: false) else { return .lost }
    return span.result(window)
  }

  private func snapshot(confirming: Bool) -> String? {
    guard let current = Self.focusedField(), CFEqual(current, field),
      let (count, selection) = Self.position(current), count >= start + trailing
    else { return nil }
    let end = count - trailing
    guard end - start <= 4096, selection.location >= start,
      selection.location + selection.length <= end,
      !confirming || (selection.length == 0 && selection.location == end && end - start == span.inserted.utf16.count)
    else { return nil }
    let left = span.before.utf16.count
    return Self.text(current, start - left, left + (end - start) + span.after.utf16.count)
  }

  private static func focusedField() -> AXUIElement? {
    guard !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
      let app = NSWorkspace.shared.frontmostApplication, app.isActive
    else { return nil }
    let target = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(target, 0.05)
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(target, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
      let ref, CFGetTypeID(ref) == AXUIElementGetTypeID()
    else { return nil }
    let field = ref as! AXUIElement
    AXUIElementSetMessagingTimeout(field, 0.05)
    var role: CFTypeRef?
    var subrole: CFTypeRef?
    guard AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role) == .success,
      let name = role as? String, name == kAXTextAreaRole || name == kAXTextFieldRole
    else { return nil }
    let status = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
    switch status {
    case .success:
      guard let value = subrole as? String, value != kAXSecureTextFieldSubrole else { return nil }
    case .attributeUnsupported, .noValue:
      break
    default:
      return nil
    }
    return app.isActive ? field : nil
  }

  private static func position(_ field: AXUIElement) -> (Int, CFRange)? {
    var number: CFTypeRef?
    var ref: CFTypeRef?
    var range = CFRange()
    guard AXUIElementCopyAttributeValue(field, kAXNumberOfCharactersAttribute as CFString, &number) == .success,
      let count = number as? Int, count >= 0,
      AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &ref) == .success,
      let ref, CFGetTypeID(ref) == AXValueGetTypeID(),
      AXValueGetValue(ref as! AXValue, .cfRange, &range),
      range.location >= 0, range.location <= count, range.length >= 0, range.length <= count - range.location
    else { return nil }
    return (count, range)
  }

  private static func text(_ field: AXUIElement, _ start: Int, _ length: Int) -> String? {
    if length == 0 { return "" }
    var range = CFRange(location: start, length: length)
    var ref: CFTypeRef?
    guard let param = AXValueCreate(.cfRange, &range),
      AXUIElementCopyParameterizedAttributeValue(
        field, kAXStringForRangeParameterizedAttribute as CFString, param, &ref
      ) == .success,
      let value = ref as? String, value.utf16.count == length
    else { return nil }
    return value
  }
}
