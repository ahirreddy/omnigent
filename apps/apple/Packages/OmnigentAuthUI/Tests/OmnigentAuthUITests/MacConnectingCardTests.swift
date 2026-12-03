#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing
  @testable import OmnigentAuthUI

  @MainActor
  @Suite("Mac connection progress", .serialized)
  struct MacConnectingCardTests {
    private let address = "https://agents.example.com"

    private func flow(_ phase: SignInPhase, spy: AuthSpy) -> AuthFlowView {
      AuthFlowView(
        state: AuthViewState(phase: phase, lastServerUrl: address),
        actions: spy.actions(), validator: .preview)
    }

    @Test("Discovery retains keyboard focus, updates the host, and uses the current cancel action")
    func discoveryChanges() throws {
      let first = AuthSpy()
      let second = AuthSpy()
      let screen = OffscreenWindow(
        flow(.discovering(serverUrl: address), spy: first), width: 480, height: 340)
      defer { screen.close() }
      let card = try #require(screen.allViews.compactMap { $0 as? MacConnectingCard.Card }.first)
      let button = try #require(card.subviews.compactMap { $0 as? NSButton }.first)
      let spinner = try #require(card.subviews.compactMap { $0 as? NSProgressIndicator }.first)
      #expect(spinner.accessibilityLabel() == "Connecting\u{2026}")
      #expect(button.accessibilityLabel() == "Cancel")
      #expect(button.accessibilityIdentifier() == "auth.cancel")
      #expect(screen.window.makeFirstResponder(button))
      screen.host.rootView = flow(
        .discovering(serverUrl: "https://second.example.com"), spy: second)
      screen.settle()
      #expect(screen.window.firstResponder === button)
      #expect(try screen.allText().contains("second.example.com"))
      screen.host.rootView = flow(.connecting(baseUrl: address), spy: second)
      screen.settle()
      #expect(screen.window.firstResponder === button)
      #expect(spinner.accessibilityLabel() == "Confirming your account\u{2026}")
      let children = (card.accessibilityChildren() ?? []).compactMap {
        $0 as? any NSAccessibilityProtocol
      }
      #expect(children.contains { $0.accessibilityRole()?.rawValue == "AXHeading" })
      let exposed = try #require(children.first { $0.accessibilityIdentifier() == "auth.cancel" })
      #expect(exposed.accessibilityRole() == .button && exposed.accessibilityLabel() == "Cancel")
      _ = exposed.accessibilityPerformPress()
      #expect(first.log.isEmpty && second.log == ["cancel"])
    }

    @Test("Cancel stays reachable at compact width and follows right-to-left layout")
    func narrowLayout() throws {
      let spy = AuthSpy()
      let screen = OffscreenWindow(
        ConnectingView(title: "Confirming your account", serverUrl: address, actions: spy.actions())
          .environment(\.horizontalSizeClass, .regular)
          .environment(\.layoutDirection, .rightToLeft), width: 260, height: 260)
      defer { screen.close() }
      let card = try #require(screen.allViews.compactMap { $0 as? MacConnectingCard.Card }.first)
      let button = try #require(card.subviews.compactMap { $0 as? NSButton }.first)
      let indicator = try #require(card.subviews.compactMap { $0 as? NSProgressIndicator }.first)
      #expect(
        button.frame.minX == 0 && indicator.frame.width > 0
          && indicator.frame.maxX == card.bounds.width)
      screen.host.rootView = ConnectingView(
        title: "Confirming your account", serverUrl: address, actions: spy.actions()
      )
      .environment(\.horizontalSizeClass, .compact)
      .environment(\.layoutDirection, .rightToLeft)
      screen.settle()
      #expect(
        button.frame.width == card.bounds.width && button.frame.maxY <= card.bounds.height + 1)
    }

    @Test("Confirmation shows only the host and routes a transport failure to the retryable form")
    func confirmationFailure() throws {
      let spy = AuthSpy()
      let screen = OffscreenWindow(
        flow(.connecting(baseUrl: address + "/private"), spy: spy), width: 360, height: 420)
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("Confirming your account\u{2026}"))
      #expect(text.contains("agents.example.com") && !text.contains("/private"))
      try screen.pressReturn()
      #expect(spy.log.isEmpty)
      let failure = SignInError(category: .transport, message: "Connection interrupted.")
      screen.host.rootView = flow(.failed(serverUrl: address, error: failure), spy: spy)
      screen.settle()
      #expect(!screen.allViews.contains { $0 is MacConnectingCard.Card })
      #expect(try screen.allText().contains("Connection interrupted."))
      let retry = try #require(screen.controlsAboveFields.last)
      try screen.click(retry)
      #expect(spy.log == ["retry"])
    }
  }
#endif
