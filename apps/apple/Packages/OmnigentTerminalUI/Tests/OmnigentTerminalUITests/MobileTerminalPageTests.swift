#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentTerminalUI

  @MainActor
  @Suite(.serialized)
  struct MobileTerminalPageTests {
    final class Route {
      var active: TerminalSurfaceController
      var opened: [String] = []
      init(_ active: TerminalSurfaceController) { self.active = active }
    }

    private func opener(_ route: Route) -> TerminalLinkOpener {
      TerminalLinkOpener { [active = route.active] _ in
        route.opened.append(active === route.active ? "current" : "previous")
        return true
      }
    }

    private func exerciseSearch(_ first: TerminalSurfaceController, in screen: InProcessWindow)
      async throws
    {
      first.startSearch()
      await screen.settle()
      let bar = try #require(screen.views(MobileTerminalFind.self).first)
      #expect(bar.field.isFirstResponder)
      bar.field.text = "text"
      bar.field.sendActions(for: .editingChanged)
      #expect(first.search?.needle == "text")
      first.search?.total = 4
      await screen.settle()
      #expect(bar.field.isFirstResponder && screen.views(MobileTerminalFind.self).first === bar)
      let escape = try #require(bar.keyCommands.first { $0.input == UIKeyCommand.inputEscape })
      #expect(
        UIApplication.shared.sendAction(
          try #require(escape.action), to: nil, from: escape, for: nil))
      await screen.settle()
      #expect(first.search == nil && first.view.isFirstResponder)
    }

    @Test func switchingSessionsKeepsTheRightKeyboardAndLinkRoute() async throws {
      let echo = EchoTerminalConnection()
      let first = try TerminalSurfaceController(connection: echo)
      let secondEcho = EchoTerminalConnection()
      let second = try TerminalSurfaceController(connection: secondEcho)
      let route = Route(first)
      let session = SessionTerminalView(controller: route.active, opener: opener(route))
      let screen = try InProcessWindow(view: session)
      defer { screen.close() }
      await screen.settle()
      let page = try #require(screen.views(MobileTerminalPage.self).first)
      let tap = try #require(
        first.view.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
      #expect(page.hitTest(CGPoint(x: 30, y: 160), with: nil) === first.view)
      first.view.tapped(tap)
      first.view.insertText("first")
      await screen.settle()
      #expect(
        first.view.isFirstResponder && String(bytes: echo.received, encoding: .utf8) == "first")
      try await exerciseSearch(first, in: screen)
      route.active = second
      session.show(second)
      session.openTerminalURL = opener(route)
      await screen.settle()
      #expect(screen.views(MobileTerminalPage.self).first === page)
      #expect(
        first.view.window == nil && second.view.window === screen.window && first.linkHandler == nil
      )
      let url = try #require(URL(string: "https://example.com/"))
      #expect(await second.linkHandler?.open?(url) == true)
      #expect(route.opened == ["current"])
      second.view.tapped(
        try #require(
          second.view.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first))
      second.view.insertText("second")
      await screen.settle()
      #expect(String(bytes: secondEcho.received, encoding: .utf8) == "second")
      #expect(String(bytes: echo.received, encoding: .utf8) == "first")
    }

    @Test func findKeepsItsFieldAndSurfaceThroughCompactAndRegularWidths() async throws {
      let echo = EchoTerminalConnection()
      let controller = try TerminalSurfaceController(connection: echo)
      let screen = try InProcessWindow(
        view: SessionTerminalView(controller: controller), width: 390, height: 670)
      defer { screen.close() }
      await screen.settle()
      let mountedGrid = try #require(controller.gridSize)
      #expect(echo.sizes == [mountedGrid])
      controller.startSearch()
      await screen.settle()
      let find = try #require(screen.views(MobileTerminalFind.self).first)
      find.field.text = "kept"
      find.field.sendActions(for: .editingChanged)
      let narrow = controller.view.bounds.width
      screen.controller.traitOverrides.horizontalSizeClass = .regular
      screen.window.frame.size.width = 834
      await screen.settle()
      #expect(controller.view.bounds.width > narrow && controller.search?.needle == "kept")
      #expect(screen.views(MobileTerminalFind.self).first === find && find.field.isFirstResponder)
      let drag = ScriptedPan()
      drag.phase = .began
      controller.view.panned(drag)
      drag.moved = CGPoint(x: 0, y: 65)
      drag.phase = .changed
      controller.view.panned(drag)
      drag.phase = .ended
      controller.view.panned(drag)
      #expect(controller.view.lastPan == drag.moved && find.field.isFirstResponder)
      screen.controller.traitOverrides.horizontalSizeClass = .compact
      screen.window.frame.size.width = 390
      await screen.settle()
      #expect(abs(controller.view.bounds.width - narrow) < 1)
      let close = try #require(
        screen.views(UIButton.self).first { $0.accessibilityLabel == "Close find" })
      var fieldRemovalAnimations: [Bool] = []
      find.field.addAction(
        UIAction { _ in fieldRemovalAnimations.append(UIView.areAnimationsEnabled) },
        for: .editingDidEnd)
      let pageAnimations = UIView.areAnimationsEnabled
      close.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(fieldRemovalAnimations == [false] && UIView.areAnimationsEnabled == pageAnimations)
      #expect(controller.search == nil && !controller.view.isFirstResponder)
    }

    @Test func terminalNoticesDispatchOnlyCurrentActions() async throws {
      let echo = EchoTerminalConnection(readOnly: true)
      let controller = try TerminalSurfaceController(connection: echo)
      let screen = try InProcessWindow(
        view: SessionTerminalView(controller: controller), width: 340, height: 580)
      defer { screen.close() }
      await screen.settle()
      #expect(screen.views(UILabel.self).contains { $0.accessibilityLabel == "Read-only terminal" })
      controller.pendingClipboard = .init(id: UUID(), text: "old")
      await screen.settle()
      let old = try #require(screen.views(UIButton.self).first { $0.accessibilityLabel == "Copy" })
      controller.pendingClipboard = .init(id: UUID(), text: "updated")
      await screen.settle()
      old.sendActions(for: .primaryActionTriggered)
      #expect(controller.pendingClipboard?.text == "updated")
      let ignore = try #require(
        screen.views(UIButton.self).first { $0.accessibilityLabel == "Ignore" })
      ignore.sendActions(for: .primaryActionTriggered)
      #expect(controller.pendingClipboard == nil)
      controller.report("Sample error")
      await screen.settle()
      let dismiss = try #require(
        screen.views(UIButton.self).first { $0.accessibilityLabel == "Dismiss" })
      dismiss.sendActions(for: .primaryActionTriggered)
      #expect(controller.lastError == nil)
      echo.simulateFailure(.init(message: "Expired", requiresSignIn: true))
      await screen.settle()
      #expect(screen.views(UILabel.self).contains { $0.text == "Sign in again" })
      #expect(
        !screen.views(UIButton.self).contains { $0.accessibilityIdentifier == "terminal-reattach" })
      echo.simulateExit()
      await screen.settle()
      let retry = try #require(
        screen.views(UIButton.self).first { $0.accessibilityIdentifier == "terminal-reattach" })
      retry.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(controller.state == .attached(readOnly: true))
      #expect(screen.views(MobileTerminalPage.self).first === controller.view.superview)
    }
  }
#endif
