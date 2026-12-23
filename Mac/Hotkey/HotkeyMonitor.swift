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
/// to drive `HotkeyStateMachine`, intercept `Esc` while recording, and handle `⌃⌘V` Paste Last.
@MainActor
final class HotkeyMonitor {
  var onEffect: ((HotkeyStateMachine.Effect) -> Void)?
  var onPasteLastShortcut: (() -> Void)?
  var onRawKeyForRecorder: ((HotkeyBinding) -> Void)?

  private(set) var machine: HotkeyStateMachine
  private var eventTap: CFMachPort?
  private var runLoopSource: CFRunLoopSource?
  private var fallbackGlobalMonitor: Any?
  private var fallbackLocalMonitor: Any?
  private var holdTimer: Task<Void, Never>?
  private var doubleTapTimer: Task<Void, Never>?
  private var hotkeyCurrentlyDown = false
  var isRecordingNewBinding = false

  init(config: HotkeyConfig = HotkeyConfig()) {
    self.machine = HotkeyStateMachine(config: config)
  }

  func updateConfig(_ config: HotkeyConfig) {
    let wasRecording = machine.isRecording
    machine.config = config
    if !wasRecording {
      hotkeyCurrentlyDown = false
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
    hotkeyCurrentlyDown = false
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
          kind: event.type,
          keyCode: event.keyCode,
          flags: Self.modifiers(from: event.modifierFlags),
          isRepeat: event.type == .keyDown ? event.isARepeat : false
        )
      }
    }
    fallbackLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
      guard let self else { return event }
      let swallow = self.processEvent(
        kind: event.type,
        keyCode: event.keyCode,
        flags: Self.modifiers(from: event.modifierFlags),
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
      }
      return Unmanaged.passUnretained(event)
    }

    let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
    let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let flags = Self.modifiers(from: event.flags)
    let eventKind: NSEvent.EventType
    switch type {
    case .flagsChanged: eventKind = .flagsChanged
    case .keyDown: eventKind = .keyDown
    case .keyUp: eventKind = .keyUp
    default: return Unmanaged.passUnretained(event)
    }

    // CGEventTap runs on the main run loop so MainActor isolation is guaranteed.
    let shouldSwallow = MainActor.assumeIsolated {
      self.processEvent(kind: eventKind, keyCode: keyCode, flags: flags, isRepeat: isRepeat)
    }
    return shouldSwallow ? nil : Unmanaged.passUnretained(event)
  }

  /// Returns `true` if the event should be swallowed (not delivered to the frontmost app).
  private func processEvent(
    kind: NSEvent.EventType,
    keyCode: UInt16,
    flags: Set<ModifierKind>,
    isRepeat: Bool
  ) -> Bool {
    // Hotkey recorder capture mode inside Settings/Onboarding.
    if isRecordingNewBinding {
      return captureBindingForRecorder(kind: kind, keyCode: keyCode, flags: flags)
    }

    // Global Paste Last Transcript shortcut: Control + Command + V (keyCode 9).
    if kind == .keyDown, !isRepeat, keyCode == UInt16(kVK_ANSI_V),
      flags == [.control, .command], !machine.isRecording
    {
      onPasteLastShortcut?()
      return true
    }

    // Escape cancels active dictation and swallows the Esc so it won't dismiss underlying dialogs.
    if kind == .keyDown, !isRepeat, keyCode == UInt16(kVK_Escape), machine.isRecording {
      let wasVisiblyActive = machine.isVisiblyActive
      dispatch(.escapeDown)
      return machine.config.escapeToCancel && wasVisiblyActive
    }

    switch machine.config.binding {
    case .singleModifier(let targetKeyCode, let targetModifier):
      if kind == .flagsChanged {
        if keyCode == targetKeyCode {
          let isNowDown = flags.contains(targetModifier)
          if isNowDown && !hotkeyCurrentlyDown {
            hotkeyCurrentlyDown = true
            dispatch(.hotkeyDown)
          } else if !isNowDown && hotkeyCurrentlyDown {
            hotkeyCurrentlyDown = false
            dispatch(.hotkeyUp)
          }
        } else if hotkeyCurrentlyDown {
          // Another modifier pressed alongside our single modifier hotkey.
          dispatch(.otherKeyDown)
        }
      } else if kind == .keyDown, !isRepeat {
        dispatch(.otherKeyDown)
      }
      return false

    case .modifierChord(let requiredModifiers):
      let required = Set(requiredModifiers)
      if kind == .flagsChanged {
        let allDown = required.isSubset(of: flags) && flags.count == required.count
        if allDown && !hotkeyCurrentlyDown {
          hotkeyCurrentlyDown = true
          dispatch(.hotkeyDown)
        } else if !allDown && hotkeyCurrentlyDown {
          hotkeyCurrentlyDown = false
          dispatch(.hotkeyUp)
        } else if hotkeyCurrentlyDown && flags.count > required.count {
          dispatch(.otherKeyDown)
        }
      } else if kind == .keyDown, !isRepeat {
        dispatch(.otherKeyDown)
      }
      return false

    case .keyCombo(let targetKeyCode, let requiredModifiers, _):
      let required = Set(requiredModifiers)
      if kind == .keyDown, keyCode == targetKeyCode, flags == required {
        if !isRepeat && !hotkeyCurrentlyDown {
          hotkeyCurrentlyDown = true
          dispatch(.hotkeyDown)
        }
        return true
      } else if kind == .keyUp, keyCode == targetKeyCode, hotkeyCurrentlyDown {
        hotkeyCurrentlyDown = false
        dispatch(.hotkeyUp)
        return true
      } else if kind == .keyDown, !isRepeat {
        dispatch(.otherKeyDown)
      }
      return false
    }
  }

  private func captureBindingForRecorder(
    kind: NSEvent.EventType,
    keyCode: UInt16,
    flags: Set<ModifierKind>
  ) -> Bool {
    if kind == .keyDown, keyCode == UInt16(kVK_Escape) {
      isRecordingNewBinding = false
      return true
    }
    if kind == .flagsChanged {
      if flags.count >= 2 {
        let ordered = ModifierKind.allCases.filter { flags.contains($0) }
        onRawKeyForRecorder?(.modifierChord(modifiers: ordered))
        isRecordingNewBinding = false
        return true
      } else if flags.isEmpty, let modifier = Self.modifierKind(forKeyCode: keyCode) {
        // Released a single modifier without pressing any other key -> bind single modifier!
        onRawKeyForRecorder?(.singleModifier(keyCode: keyCode, modifier: modifier))
        isRecordingNewBinding = false
        return true
      }
    } else if kind == .keyDown, !flags.isEmpty {
      let ordered = ModifierKind.allCases.filter { flags.contains($0) }
      let label = Self.keyLabel(for: keyCode)
      onRawKeyForRecorder?(.keyCombo(keyCode: keyCode, modifiers: ordered, keyLabel: label))
      isRecordingNewBinding = false
      return true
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

  private nonisolated static func modifierKind(forKeyCode keyCode: UInt16) -> ModifierKind? {
    switch keyCode {
    case 58, 61: .option
    case 54, 55: .command
    case 59, 62: .control
    case 56, 60: .shift
    case 63: .function
    default: nil
    }
  }

  private nonisolated static func keyLabel(for keyCode: UInt16) -> String {
    switch Int(keyCode) {
    case kVK_Space: "Space"
    case kVK_Return: "Return"
    case kVK_Tab: "Tab"
    case kVK_ANSI_A: "A"
    case kVK_ANSI_B: "B"
    case kVK_ANSI_C: "C"
    case kVK_ANSI_D: "D"
    case kVK_ANSI_E: "E"
    case kVK_ANSI_F: "F"
    case kVK_ANSI_G: "G"
    case kVK_ANSI_H: "H"
    case kVK_ANSI_I: "I"
    case kVK_ANSI_J: "J"
    case kVK_ANSI_K: "K"
    case kVK_ANSI_L: "L"
    case kVK_ANSI_M: "M"
    case kVK_ANSI_N: "N"
    case kVK_ANSI_O: "O"
    case kVK_ANSI_P: "P"
    case kVK_ANSI_Q: "Q"
    case kVK_ANSI_R: "R"
    case kVK_ANSI_S: "S"
    case kVK_ANSI_T: "T"
    case kVK_ANSI_U: "U"
    case kVK_ANSI_V: "V"
    case kVK_ANSI_W: "W"
    case kVK_ANSI_X: "X"
    case kVK_ANSI_Y: "Y"
    case kVK_ANSI_Z: "Z"
    default: "Key \(keyCode)"
    }
  }
}
