#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentTerminalUI

  @Suite(.serialized)
  struct MacTerminalPageTests {
    @Test("moving a session between panes preserves its surface and sends links to the new pane")
    func movingSurface() async throws {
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
      let previous = try #require(first.allViews.compactMap { $0 as? MacTerminalPage }.first)
      #expect(unsafe surface.view.superview === previous)

      let second = OffscreenWindow(
        SessionTerminalView(controller: surface.controller, opener: opener("second")), width: 360,
        height: 220)
      defer { second.close() }
      second.settle()
      let current = try #require(second.allViews.compactMap { $0 as? MacTerminalPage }.first)
      // The previous pane can refresh and detach after the destination has mounted.
      origin.openTerminalURL = opener("old")
      first.settle()
      first.close()
      second.settle()
      #expect(unsafe surface.view.superview === current)
      #expect(surface.view.frame == current.bounds)
      let url = try #require(URL(string: "https://example.com"))
      #expect(await surface.controller.linkHandler?.open?(url) == true)
      #expect(destination == "second")
      #expect(surface.controller.visibleText().contains("ready"))
    }

    @Test(
      "a narrow pane keeps its controls on screen and sends clicks between notices to the terminal")
    func narrowNotices() async throws {
      let surface = try NeverShownSurface(
        connection: EchoTerminalConnection(banner: "ready", readOnly: true))
      #expect(await surface.ready())
      let controller = surface.controller
      // Terminal output and attachment state arrive on independent streams.
      try #require(await eventually { controller.state == .attached(readOnly: true) })
      controller.startSearch()
      controller.remoteCopied("allowed only once", policy: .ask)
      controller.report(String(repeating: "long detail ", count: 30))
      for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
        let session = SessionTerminalView(controller: controller)
        session.userInterfaceLayoutDirection = direction
        let screen = OffscreenWindow(
          session,
          width: 210, height: 350)
        defer { screen.close() }
        screen.settle()
        let page = try #require(screen.allViews.compactMap { $0 as? MacTerminalPage }.first)
        let badge = try #require(
          page.subviews.compactMap { $0 as? MacTerminalNotice }.first {
            $0.kind == .readOnly
          })
        let finder = try #require(page.subviews.compactMap { $0 as? TerminalFindBar }.first)
        let buttons = screen.allViews.compactMap { $0 as? NSButton }
          .filter { ["Copy", "Ignore", "Dismiss"].contains($0.title) }
        #expect(buttons.count == 3)
        for button in buttons {
          let frame = button.convert(button.bounds, to: page)
          #expect(!frame.isEmpty && page.bounds.contains(frame))
        }
        #expect(badge.frame.maxY < finder.frame.minY)
        if direction == .rightToLeft {
          #expect(badge.frame.midX < page.bounds.midX)
        } else {
          #expect(badge.frame.midX > page.bounds.midX)
        }
        let gap = NSPoint(x: page.bounds.midX, y: badge.frame.maxY + 2)
        #expect(unsafe page.hitTest(page.convert(gap, to: page.superview)) === surface.view)
      }
    }
  }
#endif
