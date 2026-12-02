#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Tab hover details", .serialized)
  struct TabHoverCardTests {
    @Test("a tab outside the split retains its session and current activity")
    func outsideSplit() {
      var tab = TabFixture.tab("chat", status: .running, pane: .leading)
      tab.title = "Analyze results"
      tab.subtitle = "Experiment"
      let details = TabHoverDetails(tab, liveStatus: "Reading the report", hasSplit: true)
      #expect(details.context == "Chat · Outside the split")
      #expect(details.details == ["Experiment", "Reading the report"])
    }

    @Test("An open preview wraps in small windows and redraws its text on live updates")
    func livePreview() async throws {
      var tab = TabFixture.tab("docs", .remoteBrowser)
      tab.title = "Documentation for reviewing proposed changes to the project"
      tab.subtitle = "Release notes"
      let screen = OffscreenWindow(
        TabHoverCard(details: .init(tab, liveStatus: "Loading", hasSplit: false))
          .frame(width: 130, height: 30), width: 320, height: 230)
      defer { screen.close() }
      let anchor = try #require(screen.allViews.compactMap { $0 as? TabHoverCard.Anchor }.first)
      try #require(
        await screen.waitUntil(timeout: .seconds(3)) {
          screen.allViews.contains { $0 is TabHoverCard.Card }
        })
      let card = try #require(screen.allViews.compactMap { $0 as? TabHoverCard.Card }.first)
      let labels = try #require(card.subviews.compactMap { $0 as? MacTabHoverLabels }.first)
      func pixels() throws -> Data {
        let bounds = labels.bounds
        let image = try #require(labels.bitmapImageRepForCachingDisplay(in: bounds))
        labels.cacheDisplay(in: bounds, to: image)
        return try #require(image.representation(using: .png, properties: [:]))
      }
      let original = try pixels()
      let wide = labels.titleFrame.height
      card.userInterfaceLayoutDirection = .rightToLeft
      card.fit(in: 134)
      let icon = try #require(card.subviews.compactMap { $0 as? NSImageView }.first)
      #expect(card.frame.width == 134)
      #expect(labels.titleFrame.height > wide)
      #expect(labels.convert(labels.titleFrame, to: card).maxX <= icon.frame.minX)
      card.userInterfaceLayoutDirection = .leftToRight
      anchor.details = TabHoverDetails(tab, liveStatus: "Running", hasSplit: false)
      anchor.updateCard()
      #expect(try pixels() != original)
      tab.title = "Review"
      tab.subtitle = nil
      anchor.details = TabHoverDetails(tab, liveStatus: "Ready", hasSplit: false)
      anchor.updateCard()
      #expect(card.subviews.contains { $0 === labels })
      #expect(try Set(screen.shownText(under: card)) == ["Review", "Remote browser", "Ready"])
    }

    @Test(
      "the hovered tab's preview identifies a hidden title without taking space, focus or clicks",
      arguments: [false, true])
    func tabHoverCard(pinned: Bool) async throws {
      let spy = TabSpy()
      var state = TabFixture.pair
      var tab = TabFixture.tab("docs", .remoteBrowser, status: .loading, isPinned: pinned)
      tab.title = "Documentation for reviewing the proposed changes"
      tab.paneNumber = 3
      tab.subtitle = "Release review"
      tab.link = URL(string: "https://example.org/report?private=value")
      state.tabs.insert(tab, at: 0)
      let screen = OffscreenWindow(
        VStack(spacing: 0) {
          TabStrip(state: state, actions: spy.actions, isInTitlebar: true)
          Spacer()
        }, width: 530, height: 260)
      defer { screen.close() }
      let identifier = "tab-remoteBrowser-docs"
      let frame = try screen.withAccessibilityTree { try screen.accessibilityFrame(identifier) }
      let focus = screen.window.firstResponder
      let point = CGPoint(x: frame.midX, y: frame.midY)
      let button = try #require(
        screen.allViews.compactMap { $0 as? MacTabStripButton }.first { $0.tabID == tab.id })
      button.mouseEntered(with: try trackingEvent(.mouseEntered, for: button))
      #expect(
        await screen.waitUntil(timeout: .seconds(3)) {
          screen.allViews.contains { $0 is TabHoverCard.Card }
        })
      let card = try #require(screen.allViews.compactMap { $0 as? TabHoverCard.Card }.first)
      #expect(card.frame.height > 55)
      let drawn = try screen.shownText(under: card)
      let context = pinned ? "Remote browser · Pane 3 · Pinned" : "Remote browser · Pane 3"
      #expect(Set(drawn) == Set([tab.title, context, "Release review", "example.org", "Loading"]))
      #expect(
        try screen.withAccessibilityTree { try screen.accessibilityFrame(identifier) } == frame)
      #expect(card.hitTest(.zero) == nil)
      #expect(!card.acceptsFirstResponder)
      #expect(screen.window.firstResponder === focus)
      #expect(spy.calls.isEmpty)
      if pinned {
        let menu = try #require(button.currentMenu())
        #expect(!menu.items.isEmpty)
        #expect(await screen.waitUntil { !screen.allViews.contains { $0 is TabHoverCard.Card } })
      }
      try screen.click(point)
      #expect(spy.calls == ["select docs"])
      button.mouseExited(with: try trackingEvent(.mouseExited, for: button))
      #expect(await screen.waitUntil { !screen.allViews.contains { $0 is TabHoverCard.Card } })
    }
    private func trackingEvent(_ type: NSEvent.EventType, for button: MacTabStripButton) throws
      -> NSEvent
    {
      let area = try #require(
        button.trackingAreas.first { $0.options.contains(.mouseEnteredAndExited) })
      #expect(area.owner === button)
      let window = try #require(unsafe button.window)
      let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
      let event = unsafe NSEvent.enterExitEvent(
        with: type, location: button.convert(center, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, trackingNumber: 0, userData: nil)
      return try #require(event)
    }
  }
#endif
