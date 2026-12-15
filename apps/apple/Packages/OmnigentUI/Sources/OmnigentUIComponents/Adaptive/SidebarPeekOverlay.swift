#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Observes the window edge without intercepting the detail's events.
  final class LeadingEdgePointerTracker: NSView {
    var visibility: NativeValue<Bool>?
    var panelWidth: CGFloat = 0
    var peek = SidebarPeek()
    var isRightToLeft = false
    private var area: NSTrackingArea?
    private var delay: Task<Void, Never>?

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard area == nil else { return }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      self.area = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      delay?.cancel()
      delay = nil
      peek = SidebarPeek(isShown: peek.isShown)
    }

    override func mouseEntered(with event: NSEvent) { report(event) }
    override func mouseMoved(with event: NSEvent) { report(event) }
    override func mouseExited(with event: NSEvent) { move(to: nil) }

    private func report(_ event: NSEvent) {
      let pointX = convert(event.locationInWindow, from: nil).x
      move(to: isRightToLeft ? bounds.width - pointX : pointX)
    }

    private func move(to offset: CGFloat?) {
      let previous = peek.pendingTimer
      peek.pointerMoved(to: offset, panelWidth: panelWidth, isBlocked: isBlocked)
      guard previous != peek.pendingTimer else { return }
      delay?.cancel()
      delay = nil
      guard let timer = peek.pendingTimer else { return }
      delay = Task { [weak self] in
        do {
          try await Task.sleep(for: Theme.Timing.pause(timer.delay))
        } catch {
          return  // Superseded by another move or detached from the window.
        }
        guard !Task.isCancelled, let self, peek.pendingTimer == timer else { return }
        delay = nil
        if isBlocked {
          peek.pointerMoved(to: offset, panelWidth: panelWidth, isBlocked: true)
        } else {
          peek.timerFired(timer.token)
          visibility?.wrappedValue = peek.isShown
        }
      }
    }

    /// A button is down (a tab, divider or selection drag) or a sheet or modal is up.
    private var isBlocked: Bool {
      // AppKit declares `window` unowned(unsafe); it is only read here, never retained.
      let hasSheet = unsafe window?.attachedSheet != nil
      return NSEvent.pressedMouseButtons != 0 || hasSheet || NSApp.modalWindow != nil
    }
  }
#endif
