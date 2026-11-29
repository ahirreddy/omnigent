import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// Reports where the panes are clicked or tapped, without taking the click from their content,
/// so the pane under it can take focus. On the Mac it watches mouse-down events, so pages and
/// terminals (AppKit views) focus their pane too.
struct PaneFocusOnClick: ViewModifier {
  let isActive: Bool
  /// Called with the click's horizontal position in the content.
  let focus: @MainActor (CGPoint) -> Void

  func body(content: Content) -> some View {
    #if os(macOS)
      content.background { PaneClickMonitor(isActive: isActive, onClick: focus) }
    #else
      content.simultaneousGesture(
        SpatialTapGesture().onEnded { if isActive { focus($0.location) } })
    #endif
  }
}

#if os(macOS)
  /// Calls `onClick` for a mouse-down inside its frame while `isActive`.
  private struct PaneClickMonitor: NSViewRepresentable {
    let isActive: Bool
    let onClick: @MainActor (CGPoint) -> Void

    func makeNSView(context: Context) -> MonitorView {
      let view = MonitorView()
      view.onClick = onClick
      view.isActive = isActive
      return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
      view.onClick = onClick
      view.isActive = isActive
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
      view.stop()
    }

    final class MonitorView: NSView {
      var onClick: (@MainActor (CGPoint) -> Void)?
      var isActive = false
      private var monitor: Any?

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        // AppKit declares `window` unowned(unsafe); it is only compared here, never retained.
        guard unsafe window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
          matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
          self?.handle(event)
          return event
        }
      }

      override var isFlipped: Bool { true }

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
      }

      private func handle(_ event: NSEvent) {
        guard isActive, let window = unsafe window, event.window === window else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) { onClick?(point) }
      }
    }
  }
#endif
