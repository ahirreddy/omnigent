#if os(macOS)
  import AppKit
  import QuartzCore

  /// A hoverable action button that keeps its message controls visible while focused.
  final class TranscriptMessageActionButton: NSButton {
    /// Told once the button has taken or given up the keyboard.
    var focusChanged: (() -> Void)?
    /// The highlight's color; `nil` shows none.
    var hoverColor: NSColor?
    private var hoverArea: NSTrackingArea?
    private(set) var isHovered = false

    /// Duration of the hover transition in seconds.
    static let hoverFade: CFTimeInterval = 0.16

    override func accessibilityPerformPress() -> Bool {
      isEnabled && sendAction(action, to: target)
    }

    override func becomeFirstResponder() -> Bool {
      let became = super.becomeFirstResponder()
      if became { focusChanged?() }
      return became
    }

    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      if resigned { focusChanged?() }
      return resigned
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      // One area that follows the visible rect, so scrolling rebuilds nothing.
      guard hoverArea == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      setHovered(false)
    }

    /// Highlight enabled buttons on hover, respecting reduced motion.
    func setHovered(_ hovered: Bool) {
      isHovered = hovered
      wantsLayer = true
      guard let layer else { return }
      layer.cornerRadius = Theme.Radius.small
      layer.cornerCurve = .continuous
      let shown = hovered && isEnabled ? hoverColor : nil
      let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      CATransaction.begin()
      CATransaction.setDisableActions(!Theme.Motion.isEnabled || reduced)
      CATransaction.setAnimationDuration(Self.hoverFade)
      CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
      layer.backgroundColor = (shown ?? .clear).cgColor
      CATransaction.commit()
    }
  }
#endif
