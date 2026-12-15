#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentTerminalUI

  @MainActor @Suite("Native terminal status interaction", .serialized)
  struct MacTerminalStatusViewTests {
    @Test(
      "Retry retains keyboard focus and uses the current action while the terminal stays clickable")
    func inputAndGeometry() throws {
      let screen = OffscreenWindow(NSView(frame: .zero), width: 280, height: 260)
      defer { screen.close() }
      let surface = NSButton(frame: screen.host.bounds)
      let status = MacTerminalStatusView(frame: screen.host.bounds)
      screen.host.addSubview(surface)
      screen.host.addSubview(status)
      let state = TerminalConnectionState.reconnecting(
        failures: 1, retryInMilliseconds: 240, reason: "lost")
      var first = 0
      var second = 0
      status.show(state, wasAttached: false) { first += 1 }
      screen.settle()
      let button = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Retry" })
      let panel = try #require(status.subviews.first)
      #expect(abs(panel.frame.midX - status.bounds.midX) <= 1)
      #expect(abs(panel.frame.minY - status.bounds.minY - 12) <= 1)
      #expect(status.bounds.contains(panel.frame))
      let label = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == "Reconnecting to the host…"
        })
      let center = CGPoint(x: label.bounds.midX, y: label.bounds.midY)
      let labelPoint = label.convert(center, to: screen.host)
      #expect(
        unsafe screen.host.hitTest(screen.host.convert(labelPoint, to: screen.host.superview))
          === surface)
      #expect(screen.window.makeFirstResponder(button))
      status.show(
        .reconnecting(failures: 2, retryInMilliseconds: 500, reason: "again"), wasAttached: false
      ) {
        second += 1
      }
      #expect(status.subviews.first === panel)
      #expect(screen.window.firstResponder === button)
      let rect = button.convert(button.bounds, to: screen.host)
      try screen.click(CGPoint(x: rect.midX, y: rect.midY))
      #expect(first == 0 && second == 1)
      status.isRetryEnabled = false
      #expect(!button.isEnabled)
      try screen.click(CGPoint(x: rect.midX, y: rect.midY))
      #expect(second == 1)
    }

    @Test("A centered close status exposes the native action to accessibility")
    func closeStatusAccessibility() throws {
      let screen = OffscreenWindow(NSView(frame: .zero), width: 280, height: 260)
      defer { screen.close() }
      let status = MacTerminalStatusView(frame: screen.host.bounds)
      screen.host.addSubview(status)
      status.show(
        .closed(
          .serverClosed(code: 1001, reason: "This terminal connection was closed by its server.")),
        wasAttached: true
      ) {}
      screen.settle()
      let card = try #require(status.subviews.first)
      #expect(card.accessibilityIdentifier() == "terminal-status-card")
      #expect(abs(card.frame.midY - status.bounds.midY) <= 1)
      #expect(status.bounds.contains(card.frame))
      let reattach = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Reattach" })
      #expect(reattach.accessibilityIdentifier() == "terminal-reattach")
      let stack = try #require(card.subviews.compactMap { $0 as? NSStackView }.first)
      let exposed = (stack.accessibilityChildren() ?? []).compactMap {
        $0 as? any NSAccessibilityProtocol
      }
      let action = try #require(
        exposed.first { $0.accessibilityIdentifier() == "terminal-reattach" })
      #expect(action.accessibilityRole() == .button)
      #expect(action.accessibilityLabel() == "Reattach")
      status.show(.attached(readOnly: false), wasAttached: true) {}
      #expect(status.subviews.isEmpty)
    }

    @Test("A reconnect outlasts its grace period only while the same terminal remains disconnected")
    func reconnectGrace() async throws {
      let screen = OffscreenWindow(NSView(frame: .zero), width: 420, height: 240)
      defer { screen.close() }
      let waiting = MacTerminalStatusView(frame: screen.host.bounds)
      let recovered = MacTerminalStatusView(frame: screen.host.bounds)
      let state = TerminalConnectionState.reconnecting(
        failures: 1, retryInMilliseconds: 300, reason: "lost")
      for status in [waiting, recovered] {
        screen.host.addSubview(status)
        status.show(state, wasAttached: true) {}
        #expect(status.subviews.isEmpty)
      }
      recovered.show(.attached(readOnly: false), wasAttached: true) {}
      try await Task.sleep(for: .seconds(1))
      waiting.show(
        .reconnecting(failures: 2, retryInMilliseconds: 900, reason: "quiet"), wasAttached: true
      ) {}
      #expect(waiting.subviews.isEmpty)
      #expect(await eventually(timeout: .milliseconds(2800)) { !waiting.subviews.isEmpty })
      #expect(recovered.subviews.isEmpty)
      waiting.removeFromSuperview()
      #expect(waiting.subviews.isEmpty)
      screen.host.addSubview(waiting)
      #expect(waiting.subviews.isEmpty)
      waiting.show(.idle, wasAttached: false) {}
    }
  }
#endif
