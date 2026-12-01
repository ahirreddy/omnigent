import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Reports where the panes are clicked or tapped, without taking the click from their content,
/// so the pane under it can take focus. On the Mac it watches mouse-down events, so pages and
/// terminals (AppKit views) focus their pane too.
struct PaneFocusOnClick: ViewModifier {
  let isActive: Bool
  @Environment(\.isTabContentHidden) private var isHidden
  /// Called with the pointer position in the split content.
  let focus: @MainActor (CGPoint) -> Void

  func body(content: Content) -> some View {
    #if os(macOS)
      content.background {
        if isActive && !isHidden { PaneClickMonitor(onClick: focus) }
      }
    #else
      content.gesture(PaneFocusTap(enabled: isActive && !isHidden, focus: focus))
    #endif
  }
}

#if os(macOS)
  /// Calls `onClick` for a mouse-down inside its frame.
  struct PaneClickMonitor: NSViewRepresentable {
    let onClick: @MainActor (CGPoint) -> Void

    func makeNSView(context: Context) -> MonitorView {
      let view = MonitorView()
      view.onClick = onClick
      return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
      view.onClick = onClick
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
      view.stop()
    }

    final class MonitorView: NSView {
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
  }
#else
  private struct PaneFocusTap: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let focus: @MainActor (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> PaneTapRecognizer {
      let tap = PaneTapRecognizer()
      tap.isEnabled = enabled
      return tap
    }

    func updateUIGestureRecognizer(_ recognizer: PaneTapRecognizer, context: Context) {
      if recognizer.isEnabled != enabled { recognizer.isEnabled = enabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: PaneTapRecognizer, context: Context) {
      guard enabled, recognizer.state == .ended else { return }
      focus(context.converter.location(in: .local))
    }
  }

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
