#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// A window presenting the overview sheet, as the strip's controls do.
  private func overviewHost(state: TabsState, actions: TabActions, spy: TabSpy)
    -> TabOverviewPresentation
  {
    let visible = NativeValue<Bool>.local(true)
    let presented = NativeValue(
      get: { visible.value },
      set: { show in
        if !show && visible.value { spy.calls.append("dismissed") }
        visible.value = show
      })
    return TabOverviewPresentation(isPresented: presented, state: state, actions: actions)
  }

  @Suite("Tabs: the overview sheet", .serialized)
  @MainActor
  struct TabsOverviewSheetTests {
    private func overviewRow(_ id: String, in screen: OffscreenWindow<NSView>) throws -> NSView {
      try #require(
        screen.allViews.first {
          $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor
            && !$0.visibleRect.isEmpty
        })
    }

    private func sheet(_ state: TabsState, spy: TabSpy, actions: TabActions? = nil)
      -> OffscreenWindow<NSView>
    {
      OffscreenWindow(
        overviewHost(state: state, actions: actions ?? spy.actions, spy: spy).makeView(),
        width: 600, height: 600)
    }

    /// The sheet's content as a window's root, where context menus can be read.
    private func rootSheet(_ state: TabsState, spy: TabSpy) -> OffscreenWindow<NSView> {
      let view = TabOverviewSheet(state: state, actions: spy.actions) {}
      return OffscreenWindow(view.makeView(), width: 600, height: 600)
    }

    @Test("It lists each tab with its detail, and marks pinned and selected")
    func rows() throws {
      let screen = sheet(
        TabsState(
          tabs: [TabFixture.tab("one"), TabFixture.tab("two", status: .failed, isPinned: true)],
          selectedID: "one"), spy: TabSpy())
      defer { screen.close() }
      #expect(try screen.shows("One"))
      #expect(try screen.shows("Chat"))
      #expect(try screen.shows("Failed \u{00B7} Chat"))
    }

    @Test("A row selects its tab and closes the sheet")
    func selectRow() throws {
      let spy = TabSpy()
      let screen = sheet(TabFixture.pair, spy: spy)
      defer { screen.close() }
      try screen.click(overviewRow("tab-overview-row-two", in: screen))
      #expect(spy.calls == ["select two", "dismissed"])
    }

    @Test("Return and Escape each close the sheet, selecting nothing")
    func keysClose() async throws {
      let keys: [(code: UInt16, characters: String)] = [(36, "\r"), (53, "\u{1B}")]
      for key in keys {
        let spy = TabSpy()
        let screen = sheet(TabFixture.pair, spy: spy)
        defer { screen.close() }
        #expect(await screen.waitUntil { screen.window.attachedSheet != nil })
        try screen.press(keyCode: key.code, characters: key.characters)
        screen.settle(0.2)
        #expect(spy.calls == ["dismissed"], "key \(key.code)")
        #expect(screen.window.attachedSheet == nil, "key \(key.code)")
      }
    }

    @Test("A row's context menu is the tab's")
    func contextMenu() throws {
      let spy = TabSpy()
      let screen = rootSheet(TabFixture.pair, spy: spy)
      defer { screen.close() }
      let menu = try #require(
        try screen.contextMenu(of: overviewRow("tab-overview-row-one", in: screen)))
      try screen.choose("Close Other Tabs", in: menu)
      #expect(spy.calls == ["close others one"])
    }

    @Test("The last tab can't close tabs to its right; others can")
    func closeRightInMenu() throws {
      let screen = rootSheet(TabFixture.pair, spy: TabSpy())
      defer { screen.close() }
      let first = try #require(
        try screen.contextMenu(of: overviewRow("tab-overview-row-one", in: screen)))
      #expect(first.item(named: "Close Tabs to the Right")?.isEnabled == true)
      let last = try #require(
        try screen.contextMenu(of: overviewRow("tab-overview-row-two", in: screen)))
      #expect(last.item(named: "Close Tabs to the Right")?.isEnabled == false)
    }

    @Test("An empty overview keeps New Tab available beside the empty-state hint")
    func empty() throws {
      let spy = TabSpy()
      let screen = sheet(TabsState(tabs: []), spy: spy)
      defer { screen.close() }
      #expect(try screen.shows("No Tabs"))
      try screen.click(overviewRow("tab-overview-new", in: screen))
      #expect(spy.calls == ["new tab", "dismissed"])
    }

    @Test("Ten recently closed tabs are listed at most")
    func recentlyClosed() throws {
      let closed = (0..<12).map { TabFixture.tab("closed\($0)") }
      let screen = sheet(TabsState(tabs: [], recentlyClosed: closed), spy: TabSpy())
      defer { screen.close() }
      #expect(try screen.shows("Recently Closed"))
      #expect(try screen.shows("Closed0"))
      // New Tab, the recent heading, ten tabs and Reopen.
      let collection = try #require(screen.allViews.compactMap { $0 as? NSCollectionView }.first)
      #expect(collection.numberOfItems(inSection: 0) == 13)
    }

    @Test("Reopen brings a tab back and closes the sheet")
    func reopen() throws {
      let spy = TabSpy()
      let screen = sheet(
        TabsState(
          tabs: [TabFixture.tab("one")], selectedID: "one", recentlyClosed: [TabFixture.tab("gone")]
        ),
        spy: spy)
      defer { screen.close() }
      try screen.click(overviewRow("tab-overview-reopen", in: screen))
      #expect(spy.calls == ["reopen", "dismissed"])
    }

    @Test("Without a way to reopen, closed tabs aren't listed")
    func noReopen() throws {
      let spy = TabSpy()
      let screen = sheet(
        TabsState(tabs: [TabFixture.tab("one")], recentlyClosed: [TabFixture.tab("closed")]),
        spy: spy, actions: spy.basicActions)
      defer { screen.close() }
      #expect(try !screen.shows("Recently Closed"))
    }

    @Test("Done closes the sheet; New Tab opens a tab and closes it")
    func toolbar() throws {
      let spy = TabSpy()
      let screen = sheet(TabFixture.pair, spy: spy)
      defer { screen.close() }
      let done = try overviewRow("tab-overview-done", in: screen)
      try screen.click(done)
      #expect(spy.calls == ["dismissed"])
    }

    @Test("New Tab opens a tab and closes the sheet")
    func newTab() throws {
      let spy = TabSpy()
      let screen = sheet(TabFixture.pair, spy: spy)
      defer { screen.close() }
      #expect(try screen.shows("New Tab"))
      try screen.click(overviewRow("tab-overview-new", in: screen))
      #expect(spy.calls == ["new tab", "dismissed"])
    }

    @Test("A live tab change keeps the filter and uses the current tab commands")
    func liveSearch() throws {
      let first = TabSpy()
      let next = TabSpy()
      var old = TabFixture.tab("one")
      old.subtitle = "needle"
      let screen = sheet(TabsState(tabs: [old]), spy: first)
      defer { screen.close() }
      let field = try #require(screen.allViews.compactMap { $0 as? NSSearchField }.first)
      try screen.click(field)
      try screen.type("needle")
      old.subtitle = "updated"
      var new = TabFixture.tab("two")
      new.subtitle = "needle"
      let root = try #require(screen.host.subviews.first)
      overviewHost(state: TabsState(tabs: [old, new]), actions: next.actions, spy: next).update(
        root, in: .init())
      screen.settle()
      #expect(field.stringValue == "needle")
      #expect(!screen.allViews.contains { $0.accessibilityIdentifier() == "tab-overview-row-one" })
      try screen.click(overviewRow("tab-overview-row-two", in: screen))
      #expect(next.calls.contains("select two"))
      #expect(first.calls.isEmpty)
    }

    @Test("Searching keeps the tabs whose title or subtitle matches")
    func search() throws {
      var subtitled = TabFixture.tab("two")
      subtitled.subtitle = "main branch"
      let state = TabsState(tabs: [TabFixture.tab("one"), subtitled, TabFixture.tab("three")])
      let screen = sheet(state, spy: TabSpy())
      defer { screen.close() }
      let field = try #require(screen.allViews.compactMap { $0 as? NSSearchField }.first)
      try screen.click(field)
      try screen.type("TWO")
      let collection = try #require(screen.allViews.compactMap { $0 as? NSCollectionView }.first)
      func visibleRows() -> Set<MacTabOverviewRow.ID> {
        Set(collection.visibleItems().compactMap { ($0 as? MacOverviewItem)?.rowID })
      }
      #expect(visibleRows() == [.tab("two"), .newTab])
      for _ in 0..<3 { try screen.press(keyCode: 51, characters: "\u{7F}") }
      try screen.type("BRANCH")
      #expect(visibleRows() == [.tab("two"), .newTab])
    }
  }

  @Suite("Tabs: reordering in the overview")
  struct TabsOverviewMoveTests {
    private let tabs = ["a", "b", "c", "d"].map { TabFixture.tab($0) }

    private func move(_ source: Int, to destination: Int, visible: [String]) -> String? {
      let shown = tabs.filter { visible.contains($0.id) }
      let result = TabOverviewSheet.move(
        from: IndexSet(integer: source), to: destination, visible: shown, in: tabs)
      return result.map { "\($0.id) \($0.index)" }
    }

    @Test("Dragging down the whole list lands before the row it's dropped on")
    func down() {
      #expect(move(0, to: 2, visible: ["a", "b", "c", "d"]) == "a 1")
      #expect(move(0, to: 4, visible: ["a", "b", "c", "d"]) == "a 3")
    }

    @Test("Dragging up lands at the row's place")
    func up() {
      #expect(move(3, to: 0, visible: ["a", "b", "c", "d"]) == "d 0")
    }

    @Test("In a filtered list the move is by the rows shown")
    func filtered() {
      #expect(move(1, to: 0, visible: ["b", "d"]) == "d 1")
      #expect(move(0, to: 2, visible: ["b", "d"]) == "b 3")
    }

    @Test("Dropping a row on itself does nothing; an unknown row does nothing")
    func nothing() {
      #expect(move(1, to: 1, visible: ["a", "b"]) == nil)
      #expect(move(9, to: 0, visible: ["a", "b"]) == nil)
      let empty = TabOverviewSheet.move(from: IndexSet(), to: 0, visible: tabs, in: tabs)
      #expect(empty == nil)
    }

    @Test("A row alone at the end stays at the end of the strip")
    func aloneAtTheEnd() {
      #expect(move(0, to: 1, visible: ["b"]) == "b 3")
    }
  }

  @Suite("Tabs: the tab-count button", .serialized)
  @MainActor
  struct TabsSwitcherTests {
    @Test("Counts up to 50 show in the symbol")
    func symbols() {
      #expect(TabSwitcherButton.symbol(count: 1) == "1.square")
      #expect(TabSwitcherButton.symbol(count: 50) == "50.square")
      #expect(TabSwitcherButton.symbol(count: 0) == "square.on.square")
      #expect(TabSwitcherButton.symbol(count: 51) == "square.on.square")
    }

    @Test("It opens its own sheet")
    func ownSheet() async throws {
      let view = TabSwitcherButton(state: TabFixture.pair, actions: TabSpy().actions)
        .makeView()
      let screen = OffscreenWindow(view, width: 400, height: 400)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(await screen.waitUntil { screen.window.attachedSheet != nil })
    }

    @Test("A window's presenter takes the click instead")
    func presenter() throws {
      let presenter = TabOverviewPresenter()
      var opened = 0
      presenter.open = { opened += 1 }
      var context = NativeViewContext()
      context.tabOverviewPresenter = presenter
      let view = TabSwitcherButton(state: TabFixture.pair, actions: TabSpy().actions).makeView(
        in: context)
      let screen = OffscreenWindow(view, width: 400, height: 400)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(opened == 1)
      #expect(screen.window.attachedSheet == nil)
    }
  }

  extension TabsOverviewMenuTests {
    @Test("The menu follows tab IDs and uses the current window actions")
    func changingTabs() throws {
      let old = TabSpy()
      let current = TabSpy()
      let button = MacTabOverviewMenu.Button(frame: .zero, pullsDown: true)
      let menu = try #require(button.menu)
      func show(_ state: TabsState, _ actions: TabActions) {
        button.configure(
          MacTabOverviewMenu(state: state, actions: actions, showAll: {}), locale: .current)
      }
      var state = TabFixture.pair
      state.tabs[1].title = state.tabs[0].title
      show(state, old.actions)
      #expect(menu.numberOfItems == 1)
      button.menuNeedsUpdate(menu)
      let tabs = menu.items.filter { $0.title == "One" }
      #expect(tabs.map(\.state) == [.on, .off])
      let second = try #require(tabs.last)
      let invoke = try #require(second.action)
      show(state, current.actions)
      #expect(NSApplication.shared.sendAction(invoke, to: second.target, from: second))
      #expect(current.calls == ["select two"])
      state.tabs.removeLast()
      state.recentlyClosed = [TabFixture.tab("archived")]
      show(state, current.basicActions)
      #expect(NSApplication.shared.sendAction(invoke, to: second.target, from: second))
      button.menuNeedsUpdate(menu)
      #expect(menu.item(named: "Archived")?.isEnabled == false)
      #expect(menu.item(named: "Reopen Closed Tab") == nil)
      #expect(current.calls == ["select two"])
      #expect(old.calls.isEmpty)
    }
  }
#endif
