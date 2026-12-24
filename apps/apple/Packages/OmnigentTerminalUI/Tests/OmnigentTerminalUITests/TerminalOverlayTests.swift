#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentTerminalUI

  @Suite("Attached terminal overlays and pane transitions", .serialized)
  struct AttachedTerminalOverlayTests {
    private func attached(_ surface: NeverShownSurface) -> OffscreenWindow<NSView> {
      let screen = OffscreenWindow(
        SessionTerminalView(controller: surface.controller), width: 600, height: 400)
      screen.settle(0.2)
      return screen
    }

    @Test("exited terminal shows dead-terminal card and Reattach restarts the connection")
    func deadTerminalCard() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      let screen = attached(surface)
      defer { screen.close() }
      #expect(try !screen.shows("Terminal ended"))
      surface.connection.simulateExit()
      #expect(
        try await screen.waitUntil(idleRecheck: .milliseconds(50)) {
          try screen.shows("Terminal ended")
        })
      let reattach = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Reattach" })
      try screen.click(reattach)
      #expect(await eventually { surface.controller.state == .attached(readOnly: false) })
      await screen.settleTasks()
      #expect(try !screen.shows("Terminal ended"))
    }

    @Test("read-only badge leaves error dismiss and remote clipboard Copy buttons interactive")
    func readOnlyBanners() async throws {
      let surface = try NeverShownSurface(
        connection: EchoTerminalConnection(prompt: "$ ", banner: "ready", readOnly: true))
      #expect(await surface.ready())
      SystemSideEffects.reset()
      let screen = attached(surface)
      defer { screen.close() }

      surface.controller.report("something broke")
      await screen.settleTasks()
      #expect(try screen.shows("something broke"))
      #expect(
        try await screen.waitUntil(idleRecheck: .milliseconds(50)) { try screen.shows("Read-only") }
      )
      let dismiss = try #require(screen.controlFrames.first)
      try screen.click(CGPoint(x: dismiss.midX, y: dismiss.midY))
      await screen.settleTasks()
      #expect(surface.controller.lastError == nil)

      surface.controller.remoteCopied("copied", policy: .ask)
      await screen.settleTasks()
      let copy = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Copy" })
      try screen.click(copy)
      #expect(surface.controller.pendingClipboard == nil)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "copied")
    }

    @Test("moving a surface between panes preserves the surface and updates link routing")
    func movingSurfaceAcrossPanes() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      var destination = ""
      func opener(_ name: String) -> TerminalLinkOpener {
        TerminalLinkOpener { _ in
          destination = name
          return true
        }
      }
      let origin = SessionTerminalView(controller: surface.controller, opener: opener("first"))
      let first = OffscreenWindow(origin, width: 480, height: 180)
      first.settle()
      let second = OffscreenWindow(
        SessionTerminalView(controller: surface.controller, opener: opener("second")), width: 360,
        height: 220)
      defer { second.close() }
      second.settle()
      let current = try #require(second.allViews.compactMap { $0 as? MacTerminalPage }.first)
      origin.openTerminalURL = opener("old")
      first.settle()
      first.close()
      second.settle()
      #expect(unsafe surface.view.superview === current)
      #expect(await surface.controller.linkHandler?.open?(try #require(URL(string: "https://example.com"))) == true)
      #expect(destination == "second" && surface.controller.visibleText().contains("ready"))
    }

    @Test("edit menu validates Copy and Paste based on selection and pasteboard contents")
    func editMenuValidation() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      SystemSideEffects.reset()
      let menu = try #require(surface.view.menu(for: try Events.mouse(.rightMouseDown)))
      #expect(menu.items.map(\.title) == ["Copy", "Paste", "", "Select All", "Find…"])
      #expect(!surface.view.validateMenuItem(menu.items[0]))
      #expect(!surface.view.validateMenuItem(menu.items[1]))
      #expect(surface.view.validateMenuItem(menu.items[3]))
      SystemSideEffects.pasteboard.setString("x", forType: .string)
      #expect(surface.view.validateMenuItem(menu.items[1]))
      surface.controller.selectAll()
      #expect(surface.view.validateMenuItem(menu.items[0]))
    }
  }

  @MainActor
  private final class RetryCounter { var count = 0 }

  @MainActor
  private func statusOverlay(
    _ state: TerminalConnectionState, wasAttached: Bool = false,
    retries: RetryCounter = RetryCounter()
  ) -> OffscreenWindow<NSView> {
    SystemSideEffects.install()
    let view = MacTerminalStatusView(frame: .zero)
    view.show(state, wasAttached: wasAttached) { retries.count += 1 }
    let screen = OffscreenWindow(view, width: 500, height: 320)
    screen.settle()
    return screen
  }

  @Suite("Terminal status overlays and find bar", .serialized)
  struct TerminalStatusAndFindBarTests {
    private func button(_ label: String, in screen: OffscreenWindow<NSView>) throws -> NSButton {
      try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label })
    }

    @Test("status overlay distinguishes shell-gone, failure, sign-in required, closed, and reconnect states")
    func statusOverlayStates() throws {
      #expect(TerminalStatusCard.shellIsGone("attach failed: runner attach factory failed"))
      #expect(!TerminalStatusCard.shellIsGone("attach failed: busy"))

      let retries = RetryCounter()
      let gone = statusOverlay(
        .failed(TerminalFailure(message: "runner attach factory failed: no process")),
        retries: retries)
      defer { gone.close() }
      #expect(try gone.shows("This terminal isn't running"))
      let retryButton = try #require(gone.allViews.compactMap { $0 as? NSButton }.first)
      try gone.click(retryButton)
      #expect(retries.count == 1)

      let signIn = statusOverlay(.failed(TerminalFailure(message: "401", requiresSignIn: true)))
      defer { signIn.close() }
      #expect(try signIn.shows("Sign in again"))
      #expect(signIn.allViews.compactMap { $0 as? NSButton }.filter { !$0.isHiddenOrHasHiddenAncestor }.isEmpty)

      let detached = statusOverlay(.closed(.detached(reason: "kicked")))
      defer { detached.close() }
      #expect(try detached.shows("Terminal detached") && detached.shows("kicked"))

      let reconnect = TerminalConnectionState.reconnecting(
        failures: 2, retryInMilliseconds: 1500, reason: "socket disconnected")
      let cold = statusOverlay(reconnect)
      defer { cold.close() }
      #expect(try cold.shows("Reconnecting to the host…"))
      let warm = statusOverlay(reconnect, wasAttached: true)
      defer { warm.close() }
      #expect(try warm.shownText().isEmpty)
    }

    @Test("reconnect grace period shows status only if the same terminal stays disconnected")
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
      waiting.show(.reconnecting(failures: 2, retryInMilliseconds: 900, reason: "quiet"), wasAttached: true) {}
      #expect(waiting.subviews.isEmpty)
      #expect(await eventually(timeout: .milliseconds(2800)) { !waiting.subviews.isEmpty })
      #expect(recovered.subviews.isEmpty)
    }

    @Test("find bar counts matches, steps with buttons/Return, preserves editing, and closes on Escape")
    func findBarWorkflow() async throws {
      let surface = try NeverShownSurface()
      let controller = surface.controller
      #expect(await surface.ready())
      controller.feed(Array("needle one\r\nneedle two\r\nneedle three\r\n".utf8))
      #expect(await eventually { controller.visibleText().contains("needle three") })

      let screen = OffscreenWindow(
        SessionTerminalView(controller: controller), width: 480, height: 240)
      defer { screen.close() }
      await screen.settleTasks()

      controller.startSearch()
      await screen.settleTasks()
      try screen.type("needle")
      #expect(await eventually { controller.search?.total == 3 })
      screen.settle()
      #expect(try screen.shows("3 matches"))

      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityLabel() == "Find in terminal"
        })
      let editor = try #require(field.currentEditor() as? NSTextView)
      let selection = NSRange(location: 1, length: 3)
      editor.setSelectedRange(selection)
      try screen.click(button("Next match", in: screen))
      #expect(await eventually { controller.search?.selected != nil })
      let first = try #require(controller.search?.selected)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(await eventually { controller.search?.selected != first })
      let second = try #require(controller.search?.selected)
      try screen.click(button("Previous match", in: screen))
      #expect(await eventually { controller.search?.selected != second })

      controller.search = TerminalSearch(needle: "needle", total: 5, selected: 2)
      await screen.settleTasks()
      #expect(field.currentEditor() === editor && editor.selectedRange() == selection)

      try screen.press(keyCode: 53, characters: "\u{1b}")
      await screen.settleTasks()
      #expect(controller.search == nil)
      let window = try #require(unsafe controller.view.window)
      #expect(window.firstResponder === controller.view)
    }
  }
#endif
