#if os(macOS)
  import AppKit

  /// Keeps the responder in place while tracking a press in a hosted view.
  class MacPressButton: NSButton {
    /// Some AppKit containers expose the cell itself to assistive clients.
    final class AccessibleCell: NSButtonCell {
      override func accessibilityPerformPress() -> Bool {
        (unsafe controlView as? MacPressButton)?.accessibilityPerformPress() ?? false
      }
    }

    private var trackingPress = false

    override var isEnabled: Bool {
      didSet { if !isEnabled { cancelPress() } }
    }

    func cancelPress() {
      guard trackingPress else { return }
      trackingPress = false
      highlight(false)
    }

    override func mouseDown(with event: NSEvent) {
      guard isEnabled else { return }
      trackingPress = true
      highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
      guard trackingPress else { return }
      highlight(bounds.contains(convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
      guard trackingPress else { return }
      cancelPress()
      if bounds.contains(convert(event.locationInWindow, from: nil)) {
        _ = accessibilityPerformPress()
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      cancelPress()
    }

    override func accessibilityPerformPress() -> Bool {
      isEnabled && sendAction(action, to: target)
    }
  }
#endif
