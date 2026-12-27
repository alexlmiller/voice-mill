import Foundation

enum ModifierKind: String, Codable, CaseIterable, Hashable, Sendable {
  case option
  case command
  case control
  case shift
  case function

  var symbol: String {
    switch self {
    case .option: "⌥"
    case .command: "⌘"
    case .control: "⌃"
    case .shift: "⇧"
    case .function: "🌐"
    }
  }

  var label: String {
    switch self {
    case .option: "Option"
    case .command: "Command"
    case .control: "Control"
    case .shift: "Shift"
    case .function: "Fn"
    }
  }
}

enum HotkeyBinding: Codable, Equatable, Hashable, Sendable {
  case singleModifier(keyCode: UInt16, modifier: ModifierKind)
  case modifierChord(modifiers: [ModifierKind])
  case keyCombo(keyCode: UInt16, modifiers: [ModifierKind], keyLabel: String)

  static let rightOption = HotkeyBinding.singleModifier(keyCode: 61, modifier: .option)
  static let fnGlobe = HotkeyBinding.singleModifier(keyCode: 63, modifier: .function)
  static let rightCommand = HotkeyBinding.singleModifier(keyCode: 54, modifier: .command)
  static let leftControl = HotkeyBinding.singleModifier(keyCode: 59, modifier: .control)
  static let controlOption = HotkeyBinding.modifierChord(modifiers: [.control, .option])
  static let optionSpace = HotkeyBinding.keyCombo(keyCode: 49, modifiers: [.option], keyLabel: "Space")

  var isModifierOnly: Bool {
    switch self {
    case .singleModifier, .modifierChord: true
    case .keyCombo: false
    }
  }

  var usesFnKey: Bool {
    switch self {
    case .singleModifier(_, let modifier): modifier == .function
    case .modifierChord(let modifiers), .keyCombo(_, let modifiers, _): modifiers.contains(.function)
    }
  }

  var displayName: String {
    switch self {
    case .singleModifier(let keyCode, let modifier):
      switch keyCode {
      case 61: return "Right ⌥"
      case 58: return "Left ⌥"
      case 54: return "Right ⌘"
      case 55: return "Left ⌘"
      case 62: return "Right ⌃"
      case 59: return "Left ⌃"
      case 60: return "Right ⇧"
      case 56: return "Left ⇧"
      case 63: return "Fn / 🌐"
      default: return modifier.label
      }
    case .modifierChord(let modifiers):
      return modifiers.map(\.symbol).joined(separator: " + ")
    case .keyCombo(_, let modifiers, let keyLabel):
      let prefix = modifiers.map(\.symbol).joined()
      return prefix.isEmpty ? keyLabel : "\(prefix) \(keyLabel)"
    }
  }
}

struct HotkeyConfig: Codable, Equatable, Sendable {
  var binding: HotkeyBinding = .rightOption
  var holdThresholdMS: Int = 250
  var doubleTapWindowMS: Int = 300
  var escapeToCancel: Bool = true
}

/// Pure, deterministic Hold vs. Double-Tap hotkey state machine.
/// Starts audio capture immediately on first press (zero onset clipping), rejects normal modifier
/// shortcuts cleanly, and supports both Push-to-Talk (hold) and Hands-Free (double-tap).
struct HotkeyStateMachine: Equatable, Sendable {
  enum State: Equatable, Sendable {
    case idle
    case armedHold
    case chordConsumed
    case holding
    case awaitingSecondTap
    case handsFree
    case handsFreeStopArmed
  }

  enum Event: Equatable, Sendable {
    case hotkeyDown
    case hotkeyUp
    case otherKeyDown
    case escapeDown
    case holdTimerFired
    case doubleTapTimerFired
    case externalStartHandsFree
    case externalStop
    case externalCancel
  }

  enum Effect: Equatable, Sendable {
    case startCapture(handsFree: Bool)
    case promoteToHolding
    case promoteToHandsFree
    case discardSilent
    case stopAndTranscribe
    case cancelRecording
    case scheduleHoldTimer(ms: Int)
    case scheduleDoubleTapTimer(ms: Int)
    case cancelTimers
  }

  var config: HotkeyConfig
  private(set) var state: State = .idle

  init(config: HotkeyConfig = HotkeyConfig()) {
    self.config = config
  }

  var isRecording: Bool {
    switch state {
    case .armedHold, .holding, .awaitingSecondTap, .handsFree, .handsFreeStopArmed: true
    case .idle, .chordConsumed: false
    }
  }

  var isVisiblyActive: Bool {
    switch state {
    case .holding, .handsFree, .handsFreeStopArmed: true
    default: false
    }
  }

  mutating func handle(_ event: Event) -> [Effect] {
    switch (state, event) {
    case (.idle, .hotkeyDown), (.chordConsumed, .hotkeyDown):
      state = .armedHold
      return [
        .startCapture(handsFree: false),
        .scheduleHoldTimer(ms: config.holdThresholdMS),
      ]

    case (.idle, .externalStartHandsFree), (.chordConsumed, .externalStartHandsFree):
      state = .handsFree
      return [.startCapture(handsFree: true)]

    case (.armedHold, .otherKeyDown):
      // User pressed a normal modifier shortcut (e.g., Right Option + Left Arrow).
      state = .chordConsumed
      return [.cancelTimers, .discardSilent]

    case (.armedHold, .escapeDown):
      if config.escapeToCancel {
        state = .chordConsumed
        return [.cancelTimers, .discardSilent]
      }
      return []

    case (.armedHold, .holdTimerFired):
      state = .holding
      return [.promoteToHolding]

    case (.armedHold, .hotkeyUp):
      // Released before hold threshold: wait briefly for a second tap (double-tap).
      state = .awaitingSecondTap
      return [.cancelTimers, .scheduleDoubleTapTimer(ms: config.doubleTapWindowMS)]

    case (.chordConsumed, .hotkeyUp):
      state = .idle
      return []

    case (.chordConsumed, .externalCancel), (.chordConsumed, .externalStop):
      state = .idle
      return [.cancelTimers]

    case (.awaitingSecondTap, .hotkeyDown):
      // Second tap within window -> Hands-Free continuous mode!
      state = .handsFree
      return [.cancelTimers, .promoteToHandsFree]

    case (.awaitingSecondTap, .doubleTapTimerFired):
      // Accidental quick single tap -> silently discard the <250ms buffer.
      state = .idle
      return [.discardSilent]

    case (.awaitingSecondTap, .otherKeyDown):
      // User resumed typing immediately after a quick tap -> discard cleanly.
      state = .idle
      return [.cancelTimers, .discardSilent]

    case (.awaitingSecondTap, .escapeDown):
      state = .idle
      return [.cancelTimers, .discardSilent]

    case (.holding, .hotkeyUp), (.holding, .externalStop):
      state = .idle
      return [.cancelTimers, .stopAndTranscribe]

    case (.holding, .escapeDown) where config.escapeToCancel:
      state = .chordConsumed
      return [.cancelTimers, .cancelRecording]

    case (.holding, .externalCancel):
      state = .idle
      return [.cancelTimers, .cancelRecording]

    case (.handsFree, .hotkeyDown):
      if config.binding.isModifierOnly {
        // Wait for a clean modifier release so user can still use shortcuts while speaking.
        state = .handsFreeStopArmed
        return []
      } else {
        state = .idle
        return [.cancelTimers, .stopAndTranscribe]
      }

    case (.handsFreeStopArmed, .otherKeyDown):
      // User pressed a shortcut while holding the modifier in hands-free mode -> keep recording!
      state = .handsFree
      return []

    case (.handsFreeStopArmed, .hotkeyUp):
      state = .idle
      return [.cancelTimers, .stopAndTranscribe]

    case (.handsFree, .externalStop), (.handsFreeStopArmed, .externalStop):
      state = .idle
      return [.cancelTimers, .stopAndTranscribe]

    case (.handsFree, .escapeDown) where config.escapeToCancel,
      (.handsFreeStopArmed, .escapeDown) where config.escapeToCancel,
      (.handsFree, .externalCancel),
      (.handsFreeStopArmed, .externalCancel):
      state = .idle
      return [.cancelTimers, .cancelRecording]

    case (.armedHold, .externalCancel), (.awaitingSecondTap, .externalCancel):
      state = .idle
      return [.cancelTimers, .discardSilent]

    default:
      return []
    }
  }
}

/// Pure, testable interpreter mapping low-level modifier/key events to `HotkeyStateMachine.Event`s.
/// Handles device-specific Left/Right modifier flags so pressing or releasing Left Option while
/// holding Right Option (or vice versa) never leaves `hotkeyCurrentlyDown` stuck.
struct HotkeyEventInterpreter: Equatable, Sendable {
  enum InputKind: Equatable, Sendable {
    case flagsChanged
    case keyDown
    case keyUp
  }

  struct InputEvent: Equatable, Sendable {
    var kind: InputKind
    var keyCode: UInt16
    var flags: Set<ModifierKind>
    /// Raw `CGEventFlags.rawValue` / `NSEvent.ModifierFlags.rawValue` containing device-specific L/R bits.
    var rawModifierFlags: UInt64 = 0
    var isRepeat: Bool = false
  }

  // Device-dependent left/right modifier masks from IOKit/hidsystem/IOLLEvent.h.
  static let leftControlMask: UInt64 = 0x0000_0001
  static let leftShiftMask: UInt64 = 0x0000_0002
  static let rightShiftMask: UInt64 = 0x0000_0004
  static let leftCommandMask: UInt64 = 0x0000_0008
  static let rightCommandMask: UInt64 = 0x0000_0010
  static let leftOptionMask: UInt64 = 0x0000_0020
  static let rightOptionMask: UInt64 = 0x0000_0040
  static let rightControlMask: UInt64 = 0x0000_2000

  private(set) var hotkeyCurrentlyDown = false

  mutating func reset() {
    hotkeyCurrentlyDown = false
  }

  mutating func interpret(
    _ input: InputEvent,
    binding: HotkeyBinding
  ) -> (events: [HotkeyStateMachine.Event], swallow: Bool) {
    switch binding {
    case .singleModifier(let targetKeyCode, let targetModifier):
      let (targetIsDown, otherSameSideIsDown) = singleModifierState(
        targetKeyCode: targetKeyCode,
        targetModifier: targetModifier,
        flags: input.flags,
        rawModifierFlags: input.rawModifierFlags
      )
      var emitted: [HotkeyStateMachine.Event] = []

      switch input.kind {
      case .flagsChanged:
        if input.keyCode == targetKeyCode {
          if targetIsDown && !hotkeyCurrentlyDown {
            // Do not activate if another modifier (including opposite Left/Right key) is already held.
            if !otherSameSideIsDown && input.flags.count <= 1 {
              hotkeyCurrentlyDown = true
              emitted.append(.hotkeyDown)
            }
          } else if !targetIsDown && hotkeyCurrentlyDown {
            hotkeyCurrentlyDown = false
            emitted.append(.hotkeyUp)
          } else if hotkeyCurrentlyDown && (otherSameSideIsDown || input.flags.count > 1) {
            emitted.append(.otherKeyDown)
          }
        } else if hotkeyCurrentlyDown {
          if !targetIsDown {
            // Reconcile release if target keyUp occurred while opposite side was held (no device bits)
            // or if all modifiers were cleared externally.
            hotkeyCurrentlyDown = false
            emitted.append(.hotkeyUp)
          } else {
            emitted.append(.otherKeyDown)
          }
        }

      case .keyDown:
        if hotkeyCurrentlyDown && !targetIsDown {
          hotkeyCurrentlyDown = false
          emitted.append(.hotkeyUp)
        }
        if !input.isRepeat {
          emitted.append(.otherKeyDown)
        }

      case .keyUp:
        if hotkeyCurrentlyDown && !targetIsDown {
          hotkeyCurrentlyDown = false
          emitted.append(.hotkeyUp)
        }
      }
      return (emitted, false)

    case .modifierChord(let requiredModifiers):
      let required = Set(requiredModifiers)
      var emitted: [HotkeyStateMachine.Event] = []

      switch input.kind {
      case .flagsChanged:
        let hasRequired = required.isSubset(of: input.flags)
        let hasExtra = hasRequired && input.flags.count > required.count
        let exactMatch = hasRequired && input.flags.count == required.count

        if hotkeyCurrentlyDown && hasExtra {
          emitted.append(.otherKeyDown)
        } else if exactMatch && !hotkeyCurrentlyDown {
          hotkeyCurrentlyDown = true
          emitted.append(.hotkeyDown)
        } else if !hasRequired && hotkeyCurrentlyDown {
          hotkeyCurrentlyDown = false
          emitted.append(.hotkeyUp)
        }

      case .keyDown:
        if hotkeyCurrentlyDown && !required.isSubset(of: input.flags) {
          hotkeyCurrentlyDown = false
          emitted.append(.hotkeyUp)
        }
        if !input.isRepeat {
          emitted.append(.otherKeyDown)
        }

      case .keyUp:
        if hotkeyCurrentlyDown && !required.isSubset(of: input.flags) {
          hotkeyCurrentlyDown = false
          emitted.append(.hotkeyUp)
        }
      }
      return (emitted, false)

    case .keyCombo(let targetKeyCode, let requiredModifiers, _):
      let required = Set(requiredModifiers)
      switch input.kind {
      case .keyDown:
        if input.keyCode == targetKeyCode && input.flags == required {
          if !input.isRepeat && !hotkeyCurrentlyDown {
            hotkeyCurrentlyDown = true
            return ([.hotkeyDown], true)
          }
          return ([], true)
        } else if !input.isRepeat {
          return ([.otherKeyDown], false)
        }
        return ([], false)

      case .keyUp:
        if input.keyCode == targetKeyCode && hotkeyCurrentlyDown {
          hotkeyCurrentlyDown = false
          return ([.hotkeyUp], true)
        }
        return ([], false)

      case .flagsChanged:
        return ([], false)
      }
    }
  }

  private func singleModifierState(
    targetKeyCode: UInt16,
    targetModifier: ModifierKind,
    flags: Set<ModifierKind>,
    rawModifierFlags: UInt64
  ) -> (targetIsDown: Bool, otherSameSideIsDown: Bool) {
    if let (targetBit, pairMask) = Self.deviceModifierMask(for: targetKeyCode),
      (rawModifierFlags & pairMask) != 0
    {
      let targetDown = (rawModifierFlags & targetBit) != 0
      let otherDown = (rawModifierFlags & (pairMask & ~targetBit)) != 0
      return (targetDown, otherDown)
    }
    return (flags.contains(targetModifier), false)
  }

  static func deviceModifierMask(for keyCode: UInt16) -> (targetBit: UInt64, pairMask: UInt64)? {
    switch keyCode {
    case 58: (leftOptionMask, leftOptionMask | rightOptionMask)
    case 61: (rightOptionMask, leftOptionMask | rightOptionMask)
    case 55: (leftCommandMask, leftCommandMask | rightCommandMask)
    case 54: (rightCommandMask, leftCommandMask | rightCommandMask)
    case 59: (leftControlMask, leftControlMask | rightControlMask)
    case 62: (rightControlMask, leftControlMask | rightControlMask)
    case 56: (leftShiftMask, leftShiftMask | rightShiftMask)
    case 60: (rightShiftMask, leftShiftMask | rightShiftMask)
    default: nil
    }
  }
}

/// Pure, testable recorder for capturing single modifiers, 2+ modifier chords (including 3-modifier
/// chords like `⌃ + ⌥ + ⌘`), and multi-modifier key combos without premature commit on the 2nd modifier.
struct HotkeyRecorderSession: Equatable, Sendable {
  enum Result: Equatable, Sendable {
    case inProgress(preview: String?)
    case recorded(HotkeyBinding)
    case cancelled
  }

  private(set) var peakModifiers: Set<ModifierKind> = []
  private(set) var singleModifierKeyCode: UInt16?

  mutating func reset() {
    peakModifiers.removeAll()
    singleModifierKeyCode = nil
  }

  mutating func process(
    kind: HotkeyEventInterpreter.InputKind,
    keyCode: UInt16,
    flags: Set<ModifierKind>,
    escapeKeyCode: UInt16 = 53,
    modifierForKeyCode: (UInt16) -> ModifierKind? = Self.defaultModifierKind(forKeyCode:),
    keyLabel: (UInt16) -> String
  ) -> Result {
    if kind == .keyDown && keyCode == escapeKeyCode && flags.isEmpty {
      reset()
      return .cancelled
    }

    switch kind {
    case .flagsChanged:
      if !flags.isEmpty {
        peakModifiers.formUnion(flags)
        if peakModifiers.count == 1 && flags.count == 1 {
          singleModifierKeyCode = keyCode
        } else if peakModifiers.count > 1 {
          singleModifierKeyCode = nil
        }
        let ordered = ModifierKind.allCases.filter { peakModifiers.contains($0) }
        return .inProgress(preview: ordered.map(\.symbol).joined(separator: " + "))
      }

      // All modifiers released without pressing a regular key -> commit peak chord or single modifier!
      let committedModifiers = peakModifiers
      let committedSingleKeyCode = singleModifierKeyCode
      reset()

      if committedModifiers.count >= 2 {
        let ordered = ModifierKind.allCases.filter { committedModifiers.contains($0) }
        return .recorded(.modifierChord(modifiers: ordered))
      }
      if committedModifiers.count == 1, let mod = committedModifiers.first {
        return .recorded(.singleModifier(keyCode: committedSingleKeyCode ?? keyCode, modifier: mod))
      }
      if let mod = modifierForKeyCode(keyCode) {
        return .recorded(.singleModifier(keyCode: keyCode, modifier: mod))
      }
      return .inProgress(preview: nil)

    case .keyDown:
      let active = !flags.isEmpty ? flags : peakModifiers
      guard !active.isEmpty else { return .inProgress(preview: nil) }
      let ordered = ModifierKind.allCases.filter { active.contains($0) }
      let label = keyLabel(keyCode)
      reset()
      return .recorded(.keyCombo(keyCode: keyCode, modifiers: ordered, keyLabel: label))

    case .keyUp:
      return .inProgress(preview: nil)
    }
  }

  static func defaultModifierKind(forKeyCode keyCode: UInt16) -> ModifierKind? {
    switch keyCode {
    case 58, 61: .option
    case 54, 55: .command
    case 59, 62: .control
    case 56, 60: .shift
    case 63: .function
    default: nil
    }
  }
}
