#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentTerminalUI

  @Suite("The attached terminal's overlays", .serialized)
  struct AttachedTerminalOverlayTests {
    private func attached(_ surface: NeverShownSurface) -> OffscreenWindow<NSView> {
      let screen = OffscreenWindow(
        SessionTerminalView(controller: surface.controller), width: 600, height: 400)
      screen.settle(0.2)
      return screen
    }

    @Test("a program that exits shows the card over its last screen, and Reattach starts it again")
    func deadTerminalCard() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      let screen = attached(surface)
      defer { screen.close() }
      #expect(try !screen.shows("Terminal ended"))
      surface.connection.simulateExit()
      #expect(await eventually { surface.controller.state != .attached(readOnly: false) })
      // The card follows the state on a main actor update, which a settle alone may not run.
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

    @Test("on a read-only terminal the badge leaves the banners' buttons clickable")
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
      #expect(try !screen.shows("something broke"))

      surface.controller.remoteCopied("copied", policy: .ask)
      await screen.settleTasks()
      #expect(try screen.shows("The terminal copied 6 characters."))
      screen.window.recalculateKeyViewLoop()
      let copy = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Copy" })
      try screen.click(copy)
      #expect(surface.controller.pendingClipboard == nil)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "copied")
    }

    @Test("Find opens its bar over the terminal, and closing it takes the bar away")
    func findOverTheTerminal() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      let screen = attached(surface)
      defer { screen.close() }
      #expect(!screen.allViews.contains { ($0 as? NSButton)?.accessibilityLabel() == "Close find" })
      surface.controller.startSearch()
      await screen.settleTasks()
      #expect(screen.allViews.contains { ($0 as? NSButton)?.accessibilityLabel() == "Close find" })
      surface.controller.endSearch()
      await screen.settleTasks()
      #expect(!screen.allViews.contains { ($0 as? NSButton)?.accessibilityLabel() == "Close find" })
    }

    @Test("a view that makes its own controller shows the terminal it makes")
    func ownController() async throws {
      SystemSideEffects.install()
      let connection = EchoTerminalConnection(prompt: "$ ", banner: "ready")
      let screen = OffscreenWindow(
        SessionTerminalView(connection: connection), width: 600, height: 400)
      defer { screen.close() }
      screen.settle(0.2)
      #expect(await eventually { connection.state == .attached(readOnly: false) })
      screen.settle()
      #expect(screen.allViews.contains { $0 is TerminalSurfaceNSView })
    }
  }

  @Suite("The surface's edit menu and shortcuts", .serialized)
  struct SurfaceContextMenuTests {
    @Test("the app's shortcuts pass through a focused terminal; its own chords don't")
    func appShortcuts() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      surface.window.makeFirstResponder(surface.view)
      // Letters with their key codes: new tab, new window, close, quit, settings, reload.
      let appChords: [(String, UInt16)] = [
        ("t", 17), ("n", 45), ("w", 13), ("q", 12), (",", 43), ("r", 15),
      ]
      for (letter, keyCode) in appChords {
        let event = try Events.key(characters: letter, keyCode: keyCode, flags: .command)
        #expect(!surface.view.performKeyEquivalent(with: event), "\(letter)")
      }
      // Copy with nothing selected does nothing, and must not reach the program as a byte.
      let copy = try Events.key(characters: "c", keyCode: 8, flags: .command)
      _ = surface.view.performKeyEquivalent(with: copy)
      #expect(surface.connection.received.isEmpty)

      let find = try Events.key(characters: "f", keyCode: 3, flags: .command)
      #expect(surface.view.performKeyEquivalent(with: find))
      #expect(await eventually { surface.controller.search != nil })
    }

    @Test("a surface can share a runtime it was given")
    func givenRuntime() throws {
      SystemSideEffects.install()
      let runtime = try GhosttyRuntime.shared()
      let controller = try TerminalSurfaceController(
        connection: EchoTerminalConnection(), runtime: runtime)
      #expect(controller.runtime === runtime)
    }

    @Test("the edit menu's Copy needs a selection and its Paste needs something to paste")
    func editMenu() async throws {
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
#endif
