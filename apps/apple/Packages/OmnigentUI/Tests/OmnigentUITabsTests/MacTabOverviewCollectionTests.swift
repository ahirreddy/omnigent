#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Mac tab overview collection", .serialized)
  struct MacTabOverviewCollectionTests {
    @Observable fileprivate final class WindowTabs {
      var shown = false
      var state = TabFixture.pair
      let spy = TabSpy()
    }

    private func entry(tabs: WindowTabs) -> NSView {
      ObservedTabControl {
        TabOverviewPresentation(
          isPresented: NativeValue(get: { tabs.shown }, set: { tabs.shown = $0 }),
          state: tabs.state, actions: tabs.spy.actions)
      }
    }

    @Test("The attached overview keeps the search, current actions and owning window")
    func attachedOverview() async throws {
      let tabs = WindowTabs()
      let other = WindowTabs()
      let first = OffscreenWindow(entry(tabs: tabs), width: 800, height: 600)
      defer { first.close() }
      let second = OffscreenWindow(entry(tabs: other), width: 800, height: 600)
      defer { second.close() }
      tabs.shown = true
      #expect(await first.waitUntil { first.window.attachedSheet != nil })
      let sheet = try #require(first.window.attachedSheet)
      let content = try #require(sheet.contentView as? MacOverviewSheetContent)
      #expect(content.search.currentEditor() != nil)
      #expect(content.frame.size == NSSize(width: 470, height: 420))
      #expect(!sheet.styleMask.contains(.resizable))
      #expect(second.window.attachedSheet == nil)

      let collection = try #require(first.allViews.compactMap { $0 as? NSCollectionView }.first)
      func card(_ id: String) -> MacOverviewCard? {
        collection.visibleItems().compactMap { ($0 as? MacOverviewItem)?.card }.first {
          $0.accessibilityIdentifier() == "tab-overview-row-\(id)"
        }
      }
      #expect(await first.waitUntil { card("one")?.isAccessibilitySelected() == true })
      try first.type("notes")
      tabs.state = TabsState(
        tabs: [TabFixture.tab("notes"), TabFixture.tab("two")], selectedID: "notes")
      #expect(await first.waitUntil { card("notes") != nil })
      #expect(content.search.stringValue == "notes")
      #expect(
        await first.waitUntil { collection.numberOfItems(inSection: 0) == 2 && card("two") == nil })
      let notes = try #require(card("notes"))
      #expect(notes.isAccessibilitySelected())
      other.shown = true
      #expect(await second.waitUntil { second.window.attachedSheet != nil })
      #expect(notes.accessibilityPerformPress())
      #expect(await first.waitUntil { !tabs.shown && first.window.attachedSheet == nil })
      #expect(tabs.spy.calls == ["select notes"] && other.spy.calls.isEmpty)
      #expect(other.shown && second.window.attachedSheet != nil)
      try second.press(keyCode: 53, characters: "\u{1b}")
      #expect(await second.waitUntil { !other.shown && second.window.attachedSheet == nil })
    }

    @Test("Filtered tabs and recently closed entries have stable, separate identities")
    func sections() {
      var newest = TabFixture.tab("one")
      newest.title = "Renamed before closing"
      let recent =
        [newest, TabFixture.tab("recent0"), TabFixture.tab("one")]
        + (1..<12).map { TabFixture.tab("recent\($0)") }
      let shown = [TabFixture.tab("one"), TabFixture.tab("three")]
      let rows = MacTabOverviewRow.rows(matches: shown, closed: recent, canReopen: true)
      #expect(
        rows.map(\.id).prefix(5) == [.tab("one"), .tab("three"), .newTab, .heading, .closed("one")])
      let closed = rows.compactMap { row -> TabItemState? in
        guard case .closed(let tab) = row else { return nil }
        return tab
      }
      #expect(closed.first == newest)
      #expect(closed.map(\.id) == ["one"] + (0..<9).map { "recent\($0)" })
      #expect(rows.count == 15 && rows.last?.id == .reopen)
      #expect(MacTabOverviewRow.rows(matches: [], closed: recent, canReopen: false) == [.newTab])
    }

    @Test("Current, new and recently closed cards dispatch through their own commands")
    func commands() {
      let spy = TabSpy()
      let tab = TabFixture.tab("one")
      var dismissed = 0
      for row in [MacTabOverviewRow.tab(tab), .newTab, .heading, .closed(tab), .reopen] {
        row.activate(with: spy.actions) { dismissed += 1 }
      }
      #expect(spy.calls == ["select one", "new tab", "reopen one", "reopen"])
      #expect(dismissed == 4)
      MacTabOverviewRow.closed(tab).activate(with: spy.basicActions) { dismissed += 1 }
      #expect(dismissed == 4)
    }

    @Test("A large overview creates items only for the viewport and scrolls to distant cards")
    func scrollReuse() throws {
      let tabs = (0..<300).map { TabFixture.tab("page\($0)") }
      let state = TabsState(tabs: tabs, selectedID: "page299")
      let spy = TabSpy()
      let screen = OffscreenWindow(
        TabOverviewSheet(state: state, actions: spy.actions) {}.makeView(), width: 550, height: 440)
      defer { screen.close() }
      let collection = try #require(screen.allViews.compactMap { $0 as? NSCollectionView }.first)
      #expect(collection.numberOfItems(inSection: 0) == tabs.count + 1)
      #expect((1..<tabs.count).contains(collection.visibleItems().count))
      let path = IndexPath(item: 299, section: 0)
      collection.scrollToItems(at: [path], scrollPosition: .centeredVertically)
      screen.settle()
      let item = try #require(collection.item(at: path) as? MacOverviewItem)
      #expect(item.card.accessibilityIdentifier() == "tab-overview-row-page299")
      #expect(item.card.isAccessibilitySelected())
      let menu = try #require(try screen.contextMenu(of: item.card))
      #expect(menu.item(withTitle: "Close Tabs to the Right")?.isEnabled == false)
      try screen.choose("Pin Tab", in: menu)
      #expect(spy.calls == ["pin page299 true"])
    }
  }
#endif
