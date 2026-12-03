#if os(macOS)
  public import AppKit

  extension OffscreenWindow {
    /// Clicks a point that opens a `Menu`, and returns the menu after closing it at once.
    /// - Parameter point: The point, from the top left of the view.
    /// - Returns: The menu; pass it to `choose(_:in:)` to run an item.
    /// - Throws: `OffscreenWindowError` when the click opened no menu.
    public func openMenu(_ point: CGPoint) throws -> NSMenu {
      nonisolated(unsafe) var intercepted: NSMenu?
      let center = NotificationCenter.default
      let observer = center.addObserver(
        forName: SystemSideEffects.menuIntercepted, object: activeWindow, queue: nil
      ) { note in
        unsafe intercepted = note.userInfo?["menu"] as? NSMenu
      }
      defer { center.removeObserver(observer) }
      let tracking = try clickClosingMenus(point, clickCount: 1, modifiers: [], after: 0)
      guard let menu = tracking?.menu ?? (unsafe intercepted) else {
        throw OffscreenWindowError.notFound("a menu")
      }
      return menu
    }

    /// The menu offered by a view in the active window or its sheet.
    /// - Parameter view: The view receiving the secondary click.
    /// - Returns: Its context menu.
    /// - Throws: When AppKit cannot create the event.
    public func contextMenu(of view: NSView) throws -> NSMenu? {
      let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
      guard
        let event = NSEvent.mouseEvent(
          with: .rightMouseDown, location: view.convert(center, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: activeWindow.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
      else { throw OffscreenWindowError.eventUnavailable }
      return view.menu(for: event)
    }
  }
#endif
