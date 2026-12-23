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
    case (.idle, .hotkeyDown):
      state = .armedHold
      return [
        .startCapture(handsFree: false),
        .scheduleHoldTimer(ms: config.holdThresholdMS),
      ]

    case (.idle, .externalStartHandsFree):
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
