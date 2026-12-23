import AppKit
import ApplicationServices
import Foundation

/// Read-only inspector for the currently focused macOS app and text input element.
/// Reads at most 32 characters before/after the caret strictly in memory for Stage 4 spacing
/// and capitalization—never logs or stores surrounding document text.
enum ContextInspector {
  static var isAccessibilityTrusted: Bool {
    AXIsProcessTrusted()
  }

  @discardableResult
  static func promptAccessibilityIfNeeded() -> Bool {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
  }

  static func capture() -> CursorContext {
    let frontApp = NSWorkspace.shared.frontmostApplication
    var context = CursorContext(
      beforeCursor: "",
      afterCursor: "",
      selectedText: "",
      appBundleID: frontApp?.bundleIdentifier,
      appName: frontApp?.localizedName,
      isEditable: nil
    )

    guard AXIsProcessTrusted() else { return context }

    let systemWide = AXUIElementCreateSystemWide()
    var focusedRef: CFTypeRef?
    let focusedStatus = AXUIElementCopyAttributeValue(
      systemWide,
      kAXFocusedUIElementAttribute as CFString,
      &focusedRef
    )
    guard focusedStatus == .success, let ref = focusedRef else {
      return context
    }
    let element = ref as! AXUIElement

    let role = stringAttribute(kAXRoleAttribute, of: element)
    let subrole = stringAttribute(kAXSubroleAttribute, of: element)
    context.isEditable = inferEditable(element: element, role: role, subrole: subrole, bundleID: context.appBundleID)

    // Read small ephemeral caret window if exposed by the app.
    if let fullValue = stringAttribute(kAXValueAttribute, of: element),
      let range = selectedTextRange(of: element)
    {
      let nsString = fullValue as NSString
      let length = nsString.length
      let start = max(0, min(length, range.location))
      let end = max(start, min(length, range.location + range.length))
      let beforeStart = max(0, start - 32)
      let afterEnd = min(length, end + 32)
      context.beforeCursor = nsString.substring(with: NSRange(location: beforeStart, length: start - beforeStart))
      if end > start && (end - start) <= 256 {
        context.selectedText = nsString.substring(with: NSRange(location: start, length: end - start))
      }
      context.afterCursor = nsString.substring(with: NSRange(location: end, length: afterEnd - end))
    }

    return context
  }

  private static func inferEditable(
    element: AXUIElement,
    role: String?,
    subrole: String?,
    bundleID: String?
  ) -> Bool? {
    // Electron/browser/terminal apps often expose AXWebArea or AXGroup even when editable;
    // avoid false negatives so Cmd+V still works reliably.
    if let role {
      let editableRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField",
        "AXWebArea",
      ]
      if editableRoles.contains(role) { return true }
      if subrole == (kAXSearchFieldSubrole as String) { return true }
      if role == "AXStaticText" || role == "AXImage" || role == "AXButton" || role == "AXScrollArea" {
        if let bundleID, bundleID == "com.apple.finder" || bundleID == "com.apple.Preview" {
          return false
        }
      }
    }
    var settable = DarwinBoolean(false)
    if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success {
      if settable.boolValue { return true }
    }
    if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success {
      if settable.boolValue { return true }
    }
    // Finder desktop / empty window has no text field focused.
    if bundleID == "com.apple.finder" && role != (kAXTextFieldRole as String) {
      return false
    }
    return nil
  }

  private static func stringAttribute(_ attribute: String, of element: AXUIElement) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
      return nil
    }
    return value as? String
  }

  private static func selectedTextRange(of element: AXUIElement) -> CFRange? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
      let axValue = value
    else { return nil }
    guard CFGetTypeID(axValue) == AXValueGetTypeID() else { return nil }
    var range = CFRange(location: 0, length: 0)
    guard AXValueGetValue(axValue as! AXValue, .cfRange, &range) else { return nil }
    return range
  }
}
