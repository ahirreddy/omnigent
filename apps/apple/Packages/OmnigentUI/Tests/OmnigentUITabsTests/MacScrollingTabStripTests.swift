#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Scrolling Mac tab strip")
  struct MacScrollingTabStripTests {
    @Test("Reveal moves only far enough to show the tab and clamps both ends")
    func revealTab() {
      func origin(_ current: CGFloat, _ start: CGFloat?, width: CGFloat = 140) -> CGFloat {
        MacTabScrollViewport.revealOrigin(
          current: current, viewport: 300, content: 900,
          button: start.map { NSRect(x: $0, y: 0, width: width, height: 30) })
      }
      #expect(origin(160, 201) == 160)
      #expect(origin(160, 20) == 20)
      #expect(origin(0, 200) == 40)
      #expect(origin(0, 760) == 600)
      #expect(origin(12, -10) == 0)
      #expect(origin(800, nil) == 600)
      #expect(origin(0, 100, width: 400) == 100)
    }

    @Test(
      "Selecting a distant tab reveals its retained button and status changes preserve a manual scroll"
    )
    func retainsAndReveals() throws {
      var tabs = (0..<10).map { TabFixture.tab("tab\($0)") }
      let viewport = MacTabScrollViewport(pinned: false)
      viewport.frame = NSRect(x: 0, y: 0, width: 420, height: 30)
      func update(_ id: String) {
        let strip = MacTabStripGroup(
          tabs: tabs, activeID: id, isFocused: true, isSplit: false, isInTitlebar: false,
          numberedPanes: [], actions: TabActions(), drag: nil, origin: .zero,
          dragChanged: { _, _, _, _ in }, dragEnded: { _, _ in }, pinned: false)
        viewport.update(strip, environment: EnvironmentValues())
        viewport.layoutSubtreeIfNeeded()
      }
      update("tab0")
      let scroll = try #require(viewport.subviews.compactMap { $0 as? NSScrollView }.first)
      let document = try #require(scroll.documentView as? MacTabStripGroupView)
      let last = try #require(document.buttons.last)
      update("tab9")
      #expect(document.buttons.last === last)
      #expect(scroll.contentView.bounds.contains(last.frame))
      scroll.contentView.scroll(to: .zero)
      tabs[9].status = .needsYou
      update("tab9")
      #expect(scroll.contentView.bounds.minX == 0)
      #expect(last.accessibilityHelp()?.contains("Needs you") == true)
    }
  }
#endif
