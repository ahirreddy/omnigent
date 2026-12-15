#if os(macOS)
  import OmnigentPlatform
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentDesktop

  /// The tabs, handed to the page that lays them out.
  @MainActor
  @Suite("Settings tabs for a page", .serialized)
  struct SettingsTabsPageTests {
    @MainActor
    private final class Seen {
      var tabs: [SettingsTabItem] = []
      var builds = 0

      func content(_ title: String) -> NSTextField {
        builds += 1
        return NSTextField(labelWithString: title)
      }
    }

    init() { DesktopSideEffects.reset() }

    private func select(_ tab: Int, in screen: OffscreenWindow<NSView>) throws {
      let control = try #require(screen.allViews.compactMap { $0 as? NSSegmentedControl }.first)
      let frame = control.convert(control.bounds, to: screen.host)
      let width = frame.width / CGFloat(control.segmentCount)
      try screen.click(CGPoint(x: frame.minX + width * (CGFloat(tab) + 0.5), y: frame.midY))
    }

    @Test("a page gets every tab in order, with its icon, and shows the one that is clicked")
    func page() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let seen = Seen()
      let extra = SettingsTabItem("Extra", systemImage: "star", isWide: true) { _ in
        seen.content("Extra content")
      }
      let settings = OmnigentSettingsView(desktop: fixture.desktop, extraTabs: [extra]) {
        [DesktopSettingsSection(rows: [SettingsValueRow.content("Browser section")])]
      }
      seen.tabs = settings.tabs
      let screen = OffscreenWindow(settings.makeView(), width: 700, height: 900)
      defer { screen.close() }
      await flush(screen)
      #expect(
        seen.tabs.map(\.title) == ["General", "Notifications", "Extra", "Local Server", "Advanced"])
      #expect(
        seen.tabs.map(\.systemImage)
          == ["gearshape", "bell.badge", "star", "server.rack", "gearshape.2"])
      #expect(seen.tabs.map(\.isWide) == [false, false, true, false, false])
      #expect(try screen.allText().contains("Browser section"), "it opens on General")
      #expect(seen.builds == 0)

      let expected = [
        (1, "A turn finishes"), (2, "Extra content"), (3, "Data directory"),
        (4, "Managed by your organization"), (0, "New windows open on"),
      ]
      for (tab, text) in expected {
        try select(tab, in: screen)
        await flush(screen)
        #expect(try screen.allText().contains(text), "\(text)")
        if tab == 2 { #expect(seen.builds > 0) }
      }
    }

    @Test("a page can be opened at a tab from outside")
    func selection() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      var tab = SettingsTabID.advanced
      let binding = NativeValue(get: { tab }, set: { tab = $0 })
      let seen = Seen()
      let settings = OmnigentSettingsView(desktop: fixture.desktop, selection: binding) {
        [
          DesktopSettingsSection(
            content: NativeSettingsContent(
              makeView: { seen.content("Browser section") },
              update: { _, _ in }, height: { _, _ in 30 }))
        ]
      }
      let screen = OffscreenWindow(settings.makeView(), width: 700, height: 900)
      defer { screen.close() }
      await flush(screen)
      #expect(screen.allViews.contains { ($0 as? NSButton)?.title == "Reset Window Position" })
      #expect(seen.builds == 0)
      try select(1, in: screen)
      #expect(tab == SettingsTabID.notifications)
    }
  }
#endif
