import AppKit
import SwiftUI

/// Borderless, non-activating floating NSPanel hosting Voice Mill's Wispr-style dictation pill.
/// Never steals keyboard focus from the user's active editor and works above full-screen windows.
@MainActor
final class FloatingPillPanel: NSPanel {
  var anchor: PillAnchor = .bottomCenter
  private var hostingView: NSHostingView<FloatingPillView>?
  private var dragOrigin: NSPoint?

  init(controller: AppController) {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 380, height: 150),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    level = .floating
    isFloatingPanel = true
    hidesOnDeactivate = false
    isMovableByWindowBackground = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

    let view = FloatingPillView(
      controller: controller,
      onDragEnd: { [weak self] screenY in
        guard let self else { return }
        let screen = self.activeScreen()
        let midY = screen.visibleFrame.midY
        let nextAnchor: PillAnchor = screenY >= midY ? .topCenter : .bottomCenter
        self.anchor = nextAnchor
        controller.prefs.pillAnchor = nextAnchor
        self.reposition(animated: true)
      }
    )
    let hosting = NSHostingView(rootView: view)
    hosting.translatesAutoresizingMaskIntoConstraints = false
    contentView = hosting
    self.hostingView = hosting
    reposition(animated: false)
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  func reposition(animated: Bool, expanded: Bool = false) {
    let screen = activeScreen()
    let visible = screen.visibleFrame
    let panelWidth: CGFloat = 390
    let panelHeight: CGFloat = expanded ? 168 : 54

    let x = visible.midX - panelWidth / 2
    let y: CGFloat
    switch anchor {
    case .bottomCenter:
      y = visible.minY + 12
    case .topCenter:
      y = visible.maxY - panelHeight - 10
    }
    let target = NSRect(x: round(x), y: round(y), width: panelWidth, height: panelHeight)
    if animated {
      animator().setFrame(target, display: true)
    } else {
      setFrame(target, display: true)
    }
  }

  private func activeScreen() -> NSScreen {
    let mouse = NSEvent.mouseLocation
    if let hit = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
      return hit
    }
    return NSScreen.main ?? NSScreen.screens.first!
  }
}
