#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentTerminalUI

  func statusFixture(
    state: TerminalConnectionState, wasAttached: Bool = false,
    retry: @escaping () -> Void
  ) -> MacTerminalStatusView {
    let view = MacTerminalStatusView(frame: .zero)
    view.show(state, wasAttached: wasAttached, retry: retry)
    return view
  }

  /// Counts retries from the overlay's button.
  @MainActor
  private final class RetryCounter {
    var count = 0
  }

  @MainActor
  private func overlay(
    _ state: TerminalConnectionState, wasAttached: Bool = false,
    retries: RetryCounter = RetryCounter()
  )
    -> OffscreenWindow<NSView>
  {
    SystemSideEffects.install()
    let screen = OffscreenWindow(
      statusFixture(state: state, wasAttached: wasAttached) { retries.count += 1 },
      width: 500, height: 320)
    screen.settle()
    return screen
  }

  @Suite("The dead-terminal card and connection status", .serialized)
  struct TerminalStatusOverlayTests {
    private func buttons(in screen: OffscreenWindow<NSView>) -> [NSButton] {
      screen.allViews.compactMap { $0 as? NSButton }.filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    private func clickRetry(in screen: OffscreenWindow<NSView>) throws {
      let button = try #require(buttons(in: screen).first)
      let frame = button.convert(button.bounds, to: screen.host)
      try screen.click(CGPoint(x: frame.midX, y: frame.midY))
    }

    @Test("a shell that's gone says so and offers Reattach")
    func shellGone() throws {
      let retries = RetryCounter()
      let failure = TerminalFailure(message: "runner attach factory failed: no process")
      let screen = overlay(.failed(failure), retries: retries)
      defer { screen.close() }
      let shown = try screen.shownText()
      #expect(shown.contains("This terminal isn't running"))
      #expect(!shown.contains { $0.contains("runner attach factory") })
      #expect(buttons(in: screen).count == 1)
      try clickRetry(in: screen)
      #expect(retries.count == 1)
    }

    @Test("a failed connection shows its reason and retries")
    func connectionFailed() throws {
      let retries = RetryCounter()
      let screen = overlay(.failed(TerminalFailure(message: "boom")), retries: retries)
      defer { screen.close() }
      let shown = try screen.shownText()
      #expect(shown.contains("Terminal connection failed"))
      #expect(shown.contains("boom"))
      try clickRetry(in: screen)
      #expect(retries.count == 1)
    }

    @Test("an expired sign-in asks to sign in and doesn't offer a retry that can't work")
    func signInRequired() throws {
      let screen = overlay(.failed(TerminalFailure(message: "401", requiresSignIn: true)))
      defer { screen.close() }
      #expect(try screen.shows("Sign in again"))
      #expect(buttons(in: screen).isEmpty)
    }

    @Test("each way a terminal closes has its own title and detail, and can be reattached")
    func closedCards() throws {
      let cases: [(TerminalCloseReason, [String])] = [
        (.terminalEnded(reason: ""), ["Terminal ended", "The terminal's program exited."]),
        (.terminalEnded(reason: "exit 3"), ["Terminal ended", "exit 3"]),
        (
          .detached(reason: ""),
          ["Terminal detached", "The terminal is still running. Reattach to continue."]
        ),
        (.detached(reason: "kicked"), ["Terminal detached", "kicked"]),
        (
          .serverClosed(code: 1011, reason: ""),
          ["Connection closed", "The server closed the terminal (code 1011)."]
        ),
        (.serverClosed(code: 1000, reason: "bye"), ["Connection closed", "bye (code 1000)"]),
        (.stopped, ["Disconnected", "You detached from this terminal."]),
      ]
      for (reason, lines) in cases {
        let retries = RetryCounter()
        let screen = overlay(.closed(reason), retries: retries)
        defer { screen.close() }
        let shown = try screen.shownText()
        #expect(lines.allSatisfy(shown.contains), "\(reason)")
        try clickRetry(in: screen)
        #expect(retries.count == 1, "\(reason)")
      }
    }

    @Test("a first attach offers Retry immediately and a previously connected shell waits quietly")
    func reconnecting() throws {
      let retries = RetryCounter()
      let state = TerminalConnectionState.reconnecting(
        failures: 2, retryInMilliseconds: 1500, reason: "socket disconnected")
      let first = overlay(state, retries: retries)
      defer { first.close() }
      #expect(try first.shows("Reconnecting to the host…"))
      #expect(try !first.shows("socket disconnected"))
      try clickRetry(in: first)
      #expect(retries.count == 1)
      let warm = overlay(state, wasAttached: true)
      defer { warm.close() }
      #expect(try warm.shownText().isEmpty)
      #expect(buttons(in: warm).isEmpty)
    }

    @Test("connecting shows progress; attached and idle draw nothing over the terminal")
    func quietStates() throws {
      let connecting = overlay(.connecting)
      defer { connecting.close() }
      #expect(try connecting.shows("Connecting…"))
      for state in [TerminalConnectionState.idle, .attached(readOnly: false)] {
        let screen = overlay(state)
        defer { screen.close() }
        #expect(try screen.shownText().isEmpty, "\(state)")
      }
    }
  }

  @Suite("Find in the terminal", .serialized)
  struct TerminalFindBarTests {
    private func findBar(_ controller: TerminalSurfaceController)
      -> OffscreenWindow<NSView>
    {
      let screen = OffscreenWindow(
        SessionTerminalView(controller: controller), width: 460, height: 80)
      screen.settle()
      return screen
    }

    private func button<Content>(_ label: String, in screen: OffscreenWindow<Content>) throws
      -> NSButton
    {
      try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label })
    }

    @Test("the bar counts matches, moves with its buttons and Return, and Close ends the search")
    func findBarControls() async throws {
      let surface = try NeverShownSurface()
      let controller = surface.controller
      #expect(await surface.ready())
      controller.feed(Array("needle one\r\nneedle two\r\nneedle three\r\n".utf8))
      await Task.yield()
      #expect(await eventually { controller.visibleText().contains("needle three") })
      controller.startSearch()
      let screen = findBar(controller)
      defer { screen.close() }

      try screen.type("needle")
      screen.settle()
      #expect(controller.search?.needle == "needle")
      #expect(await eventually { controller.search?.total == 3 })
      screen.settle()
      #expect(try screen.shows("3 matches"))

      // Down, then Return: each moves on, and the label says where.
      try screen.click(button("Next match", in: screen))
      #expect(await eventually { controller.search?.selected != nil })
      screen.settle()
      let first = try #require(controller.search?.selected)
      #expect(try screen.shows("\(first + 1) of 3"))
      try screen.press(keyCode: 36, characters: "\r")
      #expect(await eventually { controller.search?.selected != first })
      let second = try #require(controller.search?.selected)
      try screen.click(button("Previous match", in: screen))
      #expect(await eventually { controller.search?.selected != second })

      try screen.click(button("Close find", in: screen))
      #expect(await eventually { controller.search == nil })
    }

    @Test("live match counts preserve the field editor and Escape returns typing to this terminal")
    func editingWhileResultsArrive() async throws {
      let surface = try NeverShownSurface()
      let controller = surface.controller
      #expect(await surface.ready())
      let screen = OffscreenWindow(
        SessionTerminalView(controller: controller), width: 480, height: 240)
      defer { screen.close() }
      await screen.settleTasks()
      controller.startSearch()
      await screen.settleTasks()
      try screen.type("find this")
      // Wait for the live search result before simulating a subsequent match.
      #expect(await screen.waitUntil { controller.search?.total != nil })
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityLabel() == "Find in terminal"
        })
      let editor = try #require(field.currentEditor() as? NSTextView)
      let selection = NSRange(location: 2, length: 3)
      editor.setSelectedRange(selection)
      controller.search = TerminalSearch(needle: "find this", total: 5, selected: 2)
      await screen.settleTasks()
      #expect(try screen.shows("3 of 5"))
      #expect(field.currentEditor() === editor)
      #expect(editor.selectedRange() == selection)
      try screen.press(keyCode: 53, characters: "\u{1b}")
      await screen.settleTasks()
      #expect(controller.search == nil)
      let window = try #require(unsafe controller.view.window)
      #expect(window.firstResponder === controller.view)

      controller.startSearch()
      await screen.settleTasks()
      #expect(window.makeFirstResponder(controller.view))
      #expect(controller.search != nil)
      try screen.press(keyCode: 53, characters: "\u{1b}")
      await screen.settleTasks()
      #expect(controller.search == nil)
      #expect(window.firstResponder === controller.view)

      controller.startSearch()
      await screen.settleTasks()
      #expect(window.makeFirstResponder(try button("Next match", in: screen)))
      try screen.press(keyCode: 53, characters: "\u{1b}")
      await screen.settleTasks()
      #expect(controller.search == nil)
      #expect(window.firstResponder === controller.view)
    }

    @Test("the find field and navigation buttons fit a narrow pane and mirror their order")
    func narrowBarInBothDirections() throws {
      let surface = try NeverShownSurface()
      surface.controller.search = TerminalSearch(needle: "needle", total: 42, selected: 1)
      for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
        let session = SessionTerminalView(controller: surface.controller)
        session.userInterfaceLayoutDirection = direction
        let screen = OffscreenWindow(
          session,
          width: 260, height: 40)
        defer { screen.close() }
        screen.settle()
        let previous = try button("Previous match", in: screen)
        let close = try button("Close find", in: screen)
        let query = try #require(
          screen.allViews.compactMap { $0 as? NSTextField }.first {
            $0.accessibilityLabel() == "Find in terminal"
          })
        let regions = [query, previous, close].map { $0.convert($0.bounds, to: screen.host) }
        #expect(regions.allSatisfy { !$0.isEmpty && screen.host.bounds.contains($0) })
        if direction == .leftToRight {
          #expect(regions[0].maxX <= regions[1].minX && regions[1].maxX <= regions[2].minX)
        } else {
          #expect(regions[2].maxX <= regions[1].minX && regions[1].maxX <= regions[0].minX)
        }
      }
    }

    @Test("a find bar that reappears, as on switching tabs and back, keeps its count and needle")
    func reappearingBar() async throws {
      let surface = try NeverShownSurface()
      let controller = surface.controller
      #expect(await surface.ready())
      controller.startSearch()
      controller.updateSearch("absent-text")
      #expect(await eventually { controller.search?.total == 0 })
      let screen = findBar(controller)
      defer { screen.close() }
      screen.settle()
      #expect(controller.search?.total == 0)
      #expect(try screen.shows("No matches"))
      #expect(screen.allViews.contains { ($0 as? NSTextField)?.stringValue == "absent-text" })
    }
  }
#endif
