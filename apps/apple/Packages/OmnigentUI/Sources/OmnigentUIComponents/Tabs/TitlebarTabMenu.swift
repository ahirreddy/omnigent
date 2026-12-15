#if os(macOS)
  import AppKit

  /// Shows a menu for a secondary click inside its visible frame. It takes no clicks itself.
  final class TitlebarMenuClickView: NSView {
    var makeMenu: (@MainActor () -> NSMenu)?
    var menuAtPoint: ((NSPoint) -> (@MainActor () -> NSMenu)?)?
    /// Shows the menu at a point of this view. Replaced in tests, which have no menu tracking.
    var present: @MainActor (NSMenu, NSPoint, NSView) -> Void = { menu, point, view in
      menu.popUp(positioning: nil, at: point, in: view)
    }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      // AppKit declares `window` unowned(unsafe); it is only compared here, never retained.
      guard unsafe window != nil else { return }
      let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
      monitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
        // coverage:off the monitor sees only real clicks; the tab menu flow
        self?.takes(event) == true ? nil : event
        // coverage:on
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    func menuBuilder(at point: NSPoint) -> (@MainActor () -> NSMenu)? {
      menuAtPoint?(point) ?? makeMenu
    }

    /// Shows the menu when `event` is a secondary click on this view.
    /// - Returns: Whether the click was taken, so nothing else answers it.
    func takes(_ event: NSEvent) -> Bool {
      guard let window = unsafe window, event.window === window,
        !isHiddenOrHasHiddenAncestor
      else { return false }
      let point = convert(event.locationInWindow, from: nil)
      guard
        Self.isMenuClick(
          isRightButton: event.type == .rightMouseDown, modifiers: event.modifierFlags,
          isInside: visibleRect.contains(point)), let makeMenu = menuBuilder(at: point)
      else { return false }
      // After the monitor returns: the menu tracks the mouse in a loop of its own.
      Task { @MainActor [weak self] in
        guard let self else { return }
        present(makeMenu(), point, self)
      }
      return true
    }

    /// A right click, or a Control-click, inside the view.
    static func isMenuClick(
      isRightButton: Bool, modifiers: NSEvent.ModifierFlags, isInside: Bool
    ) -> Bool {
      isInside && (isRightButton || modifiers.contains(.control))
    }
  }
#endif
