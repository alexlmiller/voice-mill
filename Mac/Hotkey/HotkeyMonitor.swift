import AppKit
import Carbon.HIToolbox
import Foundation

enum FnKeyUsage: Int, Sendable {
  case doNothing = 0
  case changeInputSource = 1
  case showEmojiAndSymbols = 2
  case startDictation = 3

  var description: String {
    switch self {
    case .doNothing: "Do Nothing"
    case .changeInputSource: "Change Input Source"
    case .showEmojiAndSymbols: "Show Emoji & Symbols"
    case .startDictation: "Start Dictation"
    }
  }

  var conflictsWithFnHotkey: Bool { self != .doNothing }

  static func currentSystemSetting() -> FnKeyUsage? {
    guard let value = UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int else {
      return nil
    }
    return FnKeyUsage(rawValue: value)
  }
}

/// Global keyboard monitor using an active `CGEventTap` (with automatic timeout recovery)
/// to drive `HotkeyStateMachine`, intercept `Esc` while recording, and handle the optional
/// layout-aware Paste Last shortcut.
@MainActor
final class HotkeyMonitor {
  struct ShortcutSpec: Equatable, Sendable {
    var character: Character
    var modifiers: Set<ModifierKind>
    var fallbackKeyCode: UInt16
  }

  var onEffect: ((HotkeyStateMachine.Effect) -> Void)?
  var onPasteLastShortcut: (() -> Void)?
  var onRawKeyForRecorder: ((HotkeyBinding) -> Void)?
  var onRecorderPreview: ((String?) -> Void)?
  var onRecorderCancelled: (() -> Void)?

  /// Optional global Paste Last shortcut resolved against the active keyboard layout.
  /// Set to `nil` to disable the global shortcut intercept.
  var pasteLastShortcut: ShortcutSpec? = ShortcutSpec(
    character: "v",
    modifiers: [.control, .command],
    fallbackKeyCode: UInt16(kVK_ANSI_V)
  )

  private(set) var machine: HotkeyStateMachine
  private var interpreter = HotkeyEventInterpreter()
  private var recorderSession = HotkeyRecorderSession()
  private var eventTap: CFMachPort?
  private var runLoopSource: CFRunLoopSource?
  private var fallbackGlobalMonitor: Any?
  private var fallbackLocalMonitor: Any?
  private var holdTimer: Task<Void, Never>?
  private var doubleTapTimer: Task<Void, Never>?

  var isRecordingNewBinding = false {
    didSet {
      if isRecordingNewBinding != oldValue {
        recorderSession.reset()
        onRecorderPreview?(nil)
      }
    }
  }

  init(config: HotkeyConfig = HotkeyConfig()) {
    self.machine = HotkeyStateMachine(config: config)
  }

  func updateConfig(_ config: HotkeyConfig) {
    let wasRecording = machine.isRecording
    machine.config = config
    if !wasRecording {
      interpreter.reset()
    }
  }

  var hasActiveEventTap: Bool { eventTap != nil }

  func start() {
    stop()
    if installCGEventTap() {
      return
    }
    installFallbackMonitors()
  }

  func stop() {
    cancelTimers()
    if let source = runLoopSource {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
      runLoopSource = nil
    }
    if let tap = eventTap {
      CGEvent.tapEnable(tap: tap, enable: false)
      eventTap = nil
    }
    if let monitor = fallbackGlobalMonitor {
      NSEvent.removeMonitor(monitor)
      fallbackGlobalMonitor = nil
    }
    if let monitor = fallbackLocalMonitor {
      NSEvent.removeMonitor(monitor)
      fallbackLocalMonitor = nil
    }
    interpreter.reset()
    recorderSession.reset()
  }

  func triggerExternal(_ event: HotkeyStateMachine.Event) {
    dispatch(event)
  }

  private func installCGEventTap() -> Bool {
    let mask =
      (1 << CGEventType.flagsChanged.rawValue)
      | (1 << CGEventType.keyDown.rawValue)
      | (1 << CGEventType.keyUp.rawValue)

    let refcon = Unmanaged.passUnretained(self).toOpaque()
    guard
      let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .headInsertEventTap,
        options: .defaultTap,
        eventsOfInterest: CGEventMask(mask),
        callback: { _, type, event, refcon in
          guard let refcon else { return Unmanaged.passUnretained(event) }
          let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
          return monitor.handleCGEvent(type: type, event: event)
        },
        userInfo: refcon
      )
    else {
      return false
    }

    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    self.eventTap = tap
    self.runLoopSource = source
    return true
  }

  private func installFallbackMonitors() {
    let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
    fallbackGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
      Task { @MainActor in
        _ = self?.processEvent(
          kind: Self.inputKind(from: event.type),
          keyCode: event.keyCode,
          flags: Self.modifiers(from: event.modifierFlags),
          rawModifierFlags: UInt64(event.modifierFlags.rawValue),
          isRepeat: event.type == .keyDown ? event.isARepeat : false
        )
      }
    }
    fallbackLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
      guard let self else { return event }
      let swallow = self.processEvent(
        kind: Self.inputKind(from: event.type),
        keyCode: event.keyCode,
        flags: Self.modifiers(from: event.modifierFlags),
        rawModifierFlags: UInt64(event.modifierFlags.rawValue),
        isRepeat: event.type == .keyDown ? event.isARepeat : false
      )
      return swallow ? nil : event
    }
  }

  nonisolated private func handleCGEvent(
    type: CGEventType,
    event: CGEvent
  ) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      MainActor.assumeIsolated {
        if let tap = self.eventTap {
          CGEvent.tapEnable(tap: tap, enable: true)
        }
        // If a modifier release was missed while the tap was disabled, reset cleanly.
        if self.interpreter.hotkeyCurrentlyDown && !self.machine.isRecording {
          self.interpreter.reset()
        }
      }
      return Unmanaged.passUnretained(event)
    }

    let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
    let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let flags = Self.modifiers(from: event.flags)
    let rawFlags = event.flags.rawValue
    let eventKind: HotkeyEventInterpreter.InputKind
    switch type {
    case .flagsChanged: eventKind = .flagsChanged
    case .keyDown: eventKind = .keyDown
    case .keyUp: eventKind = .keyUp
    default: return Unmanaged.passUnretained(event)
    }

    // CGEventTap runs on the main run loop so MainActor isolation is guaranteed.
    let shouldSwallow = MainActor.assumeIsolated {
      self.processEvent(
        kind: eventKind,
        keyCode: keyCode,
        flags: flags,
        rawModifierFlags: rawFlags,
        isRepeat: isRepeat
      )
    }
    return shouldSwallow ? nil : Unmanaged.passUnretained(event)
  }

  /// Returns `true` if the event should be swallowed (not delivered to the frontmost app).
  private func processEvent(
    kind: HotkeyEventInterpreter.InputKind?,
    keyCode: UInt16,
    flags: Set<ModifierKind>,
    rawModifierFlags: UInt64,
    isRepeat: Bool
  ) -> Bool {
    guard let kind else { return false }

    // Hotkey recorder capture mode inside Settings/Onboarding.
    if isRecordingNewBinding {
      return captureBindingForRecorder(kind: kind, keyCode: keyCode, flags: flags)
    }

    // Layout-aware Paste Last Transcript shortcut (skipped if it collides with the dictation hotkey).
    if kind == .keyDown, !isRepeat, !machine.isRecording,
      let shortcut = pasteLastShortcut,
      onPasteLastShortcut != nil,
      flags == shortcut.modifiers
    {
      let expectedCode = UInt16(
        KeyboardLayoutKeyCode.virtualKeyCode(
          for: shortcut.character,
          fallback: CGKeyCode(shortcut.fallbackKeyCode)
        )
      )
      if keyCode == expectedCode && !bindingCollides(keyCode: expectedCode, modifiers: shortcut.modifiers) {
        onPasteLastShortcut?()
        return true
      }
    }

    // Escape cancels active dictation and swallows the Esc so it won't dismiss underlying dialogs.
    if kind == .keyDown, !isRepeat, keyCode == UInt16(kVK_Escape), machine.isRecording {
      let wasVisiblyActive = machine.isVisiblyActive
      dispatch(.escapeDown)
      return machine.config.escapeToCancel && wasVisiblyActive
    }

    let input = HotkeyEventInterpreter.InputEvent(
      kind: kind,
      keyCode: keyCode,
      flags: flags,
      rawModifierFlags: rawModifierFlags,
      isRepeat: isRepeat
    )
    let (events, swallow) = interpreter.interpret(input, binding: machine.config.binding)
    for event in events {
      dispatch(event)
    }
    return swallow
  }

  private func bindingCollides(keyCode: UInt16, modifiers: Set<ModifierKind>) -> Bool {
    guard case .keyCombo(let boundKey, let boundMods, _) = machine.config.binding else {
      return false
    }
    return boundKey == keyCode && Set(boundMods) == modifiers
  }

  private func captureBindingForRecorder(
    kind: HotkeyEventInterpreter.InputKind,
    keyCode: UInt16,
    flags: Set<ModifierKind>
  ) -> Bool {
    let result = recorderSession.process(
      kind: kind,
      keyCode: keyCode,
      flags: flags,
      escapeKeyCode: UInt16(kVK_Escape),
      keyLabel: { Self.keyLabel(for: $0) }
    )
    switch result {
    case .inProgress(let preview):
      if let preview { onRecorderPreview?(preview) }
    case .recorded(let binding):
      isRecordingNewBinding = false
      onRawKeyForRecorder?(binding)
    case .cancelled:
      isRecordingNewBinding = false
      onRecorderCancelled?()
    }
    return true
  }

  private func dispatch(_ event: HotkeyStateMachine.Event) {
    let effects = machine.handle(event)
    for effect in effects {
      switch effect {
      case .scheduleHoldTimer(let ms):
        holdTimer?.cancel()
        holdTimer = Task { [weak self] in
          try? await Task.sleep(for: .milliseconds(ms))
          guard !Task.isCancelled else { return }
          self?.dispatch(.holdTimerFired)
        }
      case .scheduleDoubleTapTimer(let ms):
        doubleTapTimer?.cancel()
        doubleTapTimer = Task { [weak self] in
          try? await Task.sleep(for: .milliseconds(ms))
          guard !Task.isCancelled else { return }
          self?.dispatch(.doubleTapTimerFired)
        }
      case .cancelTimers:
        cancelTimers()
      default:
        onEffect?(effect)
      }
    }
  }

  private func cancelTimers() {
    holdTimer?.cancel()
    holdTimer = nil
    doubleTapTimer?.cancel()
    doubleTapTimer = nil
  }

  private nonisolated static func inputKind(from type: NSEvent.EventType) -> HotkeyEventInterpreter.InputKind? {
    switch type {
    case .flagsChanged: .flagsChanged
    case .keyDown: .keyDown
    case .keyUp: .keyUp
    default: nil
    }
  }

  private nonisolated static func modifiers(from flags: CGEventFlags) -> Set<ModifierKind> {
    var result = Set<ModifierKind>()
    if flags.contains(.maskAlternate) { result.insert(.option) }
    if flags.contains(.maskCommand) { result.insert(.command) }
    if flags.contains(.maskControl) { result.insert(.control) }
    if flags.contains(.maskShift) { result.insert(.shift) }
    if flags.contains(.maskSecondaryFn) { result.insert(.function) }
    return result
  }

  private nonisolated static func modifiers(from flags: NSEvent.ModifierFlags) -> Set<ModifierKind> {
    var result = Set<ModifierKind>()
    if flags.contains(.option) { result.insert(.option) }
    if flags.contains(.command) { result.insert(.command) }
    if flags.contains(.control) { result.insert(.control) }
    if flags.contains(.shift) { result.insert(.shift) }
    if flags.contains(.function) { result.insert(.function) }
    return result
  }

  private static func keyLabel(for keyCode: UInt16) -> String {
    switch Int(keyCode) {
    case kVK_Space: return "Space"
    case kVK_Return: return "Return"
    case kVK_Tab: return "Tab"
    case kVK_Delete: return "Delete"
    case kVK_ForwardDelete: return "Fwd Del"
    case kVK_UpArrow: return "↑"
    case kVK_DownArrow: return "↓"
    case kVK_LeftArrow: return "←"
    case kVK_RightArrow: return "→"
    default:
      if let layoutChar = KeyboardLayoutKeyCode.characterLabel(for: keyCode) {
        return layoutChar.uppercased()
      }
      return "Key \(keyCode)"
    }
  }
}
