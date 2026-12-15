#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Reports where the panes are clicked or tapped, without taking the click from their content,
/// so the pane under it can take focus. On the Mac it watches mouse-down events, so pages and
/// terminals (AppKit views) focus their pane too.
#if os(macOS)
  final class PaneClickMonitor: NSView {
    var onClick: (@MainActor (CGPoint) -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      // AppKit declares `window` unowned(unsafe); it is only compared here, never retained.
      guard unsafe window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(
        matching: [.leftMouseDown, .rightMouseDown]
      ) { [weak self] event in
        self?.handleMouseDown(at: event.locationInWindow, in: event.window)
        return event
      }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    func handleMouseDown(at location: NSPoint, in source: NSWindow?) {
      guard let window = unsafe window, source === window else { return }
      let point = convert(location, from: nil)
      if bounds.contains(point) { onClick?(point) }
    }
  }
#else
  /// Observe taps alongside the button, text selection or scroll view in the pane.
  final class PaneTapRecognizer: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
      super.init(target: nil, action: nil)
      cancelsTouchesInView = false
      delaysTouchesBegan = false
      delaysTouchesEnded = false
      delegate = self
    }

    func gestureRecognizer(
      _ recognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
  }
#endif
