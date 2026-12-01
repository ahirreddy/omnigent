#if os(macOS)
  public import AppKit

  extension OffscreenWindow {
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
