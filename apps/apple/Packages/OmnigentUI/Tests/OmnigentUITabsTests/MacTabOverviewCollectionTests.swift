#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Mac tab overview collection")
  struct MacTabOverviewCollectionTests {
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
        TabOverviewSheet(state: state, actions: spy.actions) {}, width: 550, height: 440)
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
