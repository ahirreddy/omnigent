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
      try screen.hover(point)
      #expect(
        await screen.waitUntil(timeout: .seconds(3)) {
          screen.allViews.contains { $0 is TabHoverCard.Card }
        })
      let card = try #require(screen.allViews.compactMap { $0 as? TabHoverCard.Card }.first)
      let preview = card.rootView.details
      #expect(preview.title == tab.title)
      #expect(
        preview.context == (pinned ? "Remote browser · Pane 3 · Pinned" : "Remote browser · Pane 3")
      )
      #expect(preview.details == ["Release review", "example.org", "Loading"])
      #expect(card.frame.height > 55)
      let drawn = try screen.shownText(under: card)
      #expect(drawn.contains(tab.title) && drawn.contains("example.org"))
      #expect(
        try screen.withAccessibilityTree { try screen.accessibilityFrame(identifier) } == frame)
      #expect(card.hitTest(.zero) == nil)
      #expect(!card.acceptsFirstResponder)
      #expect(screen.window.firstResponder === focus)
      #expect(spy.calls.isEmpty)
      if pinned {
        try openHoveredMenu(screen)
        #expect(await screen.waitUntil { !screen.allViews.contains { $0 is TabHoverCard.Card } })
      }
      try screen.click(point)
      #expect(spy.calls == ["select docs"])
      try screen.endHover()
      #expect(await screen.waitUntil { !screen.allViews.contains { $0 is TabHoverCard.Card } })
    }
    private func openHoveredMenu(_ screen: OffscreenWindow<some View>) throws {
      let anchor = try #require(screen.allViews.compactMap { $0 as? TabHoverCard.Anchor }.first)
      let menuTarget = try #require(
        screen.allViews.compactMap { $0 as? TitlebarMenuClickView }.first {
          $0.bounds.contains(
            $0.convert(CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), from: anchor))
        })
      let point = menuTarget.convert(
        NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), from: anchor)
      let makeMenu = try #require(menuTarget.menuBuilder(at: point))
      #expect(!makeMenu().items.isEmpty)
    }
  }
#endif
