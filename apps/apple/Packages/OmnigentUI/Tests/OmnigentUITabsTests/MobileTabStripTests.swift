#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Observable
  private final class StripState {
    var tabs: TabsState

    init(count: Int) {
      let items = (0..<count).map { TabFixture.tab("item-\($0)", .terminal, isPinned: $0 < 2) }
      tabs = TabsState(tabs: items, selectedID: "item-2")
    }
  }

  @MainActor
  @Suite("Scrolling touch tab strip", .serialized)
  struct MobileTabStripTests {
    @Test("Many tabs reuse visible cells and reveal a new selection", arguments: [393, 1024])
    func revealsSelection(width: Int) async throws {
      let model = StripState(count: 160)
      let spy = TabSpy()
      let screen = try InProcessWindow(
        StripUnderTest(model: model, actions: spy.actions), width: CGFloat(width),
        horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let lists = screen.views(MobileTabStripList.self)
      let pinned = try #require(lists.first { !$0.isScrollEnabled })
      let scrolling = try #require(lists.first { $0.isScrollEnabled })
      #expect(pinned.numberOfItems(inSection: 0) == 2)
      #expect(scrolling.numberOfItems(inSection: 0) == 158)
      #expect((1...12).contains(scrolling.visibleCells.count))
      #expect(scrolling.indexPathsForVisibleItems.contains(IndexPath(item: 0, section: 0)))

      model.tabs.selectedID = "item-159"
      let last = IndexPath(item: 157, section: 0)
      await screen.settle()
      let cell = try #require(scrolling.cellForItem(at: last))
      #expect(scrolling.indexPathsForVisibleItems.contains(last))
      #expect(cell.bounds.width == TabMetrics.selectedWidth)
      #expect(pinned.contentOffset.x == 0)
      #expect(scrolling.visibleCells.count < 12)

      try await screen.activate(TabCloseButton.identifier("item-159"))
      #expect(spy.calls == ["close item-159"])
      try await screen.activate("tab-terminal-item-158")
      #expect(spy.calls.last == "select item-158")

      scrolling.setContentOffset(.zero, animated: false)
      model.tabs.tabs[159].status = .needsYou
      await screen.settle()
      #expect(scrolling.contentOffset.x == 0)
      #expect(screen.views(MobileTabStripList.self).contains { $0 === scrolling })
    }

    @Test("Resizing an existing strip recomputes the visible tab widths")
    func resize() async throws {
      let model = StripState(count: 6)
      let screen = try InProcessWindow(
        StripUnderTest(model: model, actions: TabActions()), width: 1024,
        horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let list = try #require(screen.views(MobileTabStripList.self).first { $0.isScrollEnabled })
      let first = IndexPath(item: 0, section: 0)
      let initial = try #require(list.cellForItem(at: first)).bounds.width
      screen.window.frame.size.width = 450
      await screen.settle()
      let resized = try #require(list.cellForItem(at: first))
      #expect(resized.bounds.width < initial)
      #expect(resized.bounds.width == TabMetrics.selectedWidth)
      #expect(resized.contentView.bounds.width == resized.bounds.width)
    }

    @Test("The native tab keeps selection, mode, close and reordering as separate actions")
    func nativeControls() async throws {
      let model = StripState(count: 12)
      model.tabs.tabs[0].agentControl = .active
      model.tabs.tabs[2].viewMode = .chat
      model.tabs.tabs[3].paneNumber = 2
      model.tabs.tabs[3].status = .unread
      model.tabs.tabs[3].isPlayingAudio = true
      let spy = TabSpy()
      let screen = try InProcessWindow(
        StripUnderTest(model: model, actions: spy.actions), width: 1024,
        horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let list = try #require(screen.views(MobileTabStripList.self).first { $0.isScrollEnabled })
      let background = IndexPath(item: 1, section: 0)
      let cell = try #require(list.cellForItem(at: background) as? MobileTabStripCell)
      #expect(cell.contentConfiguration == nil)
      #expect(
        try screen.element("tab-terminal-item-0").accessibilityLabel?.contains(
          "Agent is controlling") == true)
      let face = try #require(screen.element("tab-terminal-item-3") as? UIButton)
      #expect(face.accessibilityValue?.contains("Shown") == true)
      #expect(face.accessibilityValue?.contains("Unread") == true)
      #expect(face.accessibilityValue?.contains("Playing audio") == true)
      #expect(!screen.identifiers.contains("tab-close-item-3"))
      cell.setHovered(true)
      try await screen.activate("tab-close-item-3")
      cell.setHovered(false)
      try await screen.activate("tab-view-mode-terminal")
      try await screen.activate("tab-terminal-item-3")
      let pin = try #require(face.accessibilityCustomActions?.first { $0.name == "Pin Tab" })
      let invoke = try #require(pin.actionHandler)
      #expect(invoke(pin))
      #expect(
        spy.calls == ["close item-3", "view item-2 terminal", "select item-3", "pin item-3 true"])
      let scope = try #require(list.group?.scope)
      let local = TabReorderDrag(scope: scope, tab: "item-2").dragItem()
      #expect(list.acceptedDrop([local], at: background)?.target == "item-3")
      #expect(
        list.acceptedDrop([TabReorderDrag(scope: UUID(), tab: "item-2").dragItem()], at: background)
          == nil)
      #expect(
        list.acceptedDrop([TabReorderDrag(scope: scope, tab: "item-0").dragItem()], at: background)
          == nil)
    }

    private struct StripUnderTest: View {
      let model: StripState
      let actions: TabActions

      var body: some View {
        TabStrip(state: model.tabs, actions: actions, includesControls: false)
      }
    }
  }
#endif
