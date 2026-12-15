#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Sidebar: what an empty list says", .serialized)
  @MainActor
  struct SessionListEmptyStateTests {
    private let project = SessionProject(id: "p", name: "Work", sessionIds: [])
    private typealias Content = SidebarEmptyState.Content

    private func state(
      sessions: [SessionSummary] = [], projects: [SessionProject] = [],
      filter: SessionFilter? = nil, show: SessionShowScope = SessionDisplayOptions().show,
      phase: SessionListPhase = .loaded
    ) -> SidebarViewState {
      var state = SidebarViewState(list: SessionListViewState(sessions: sessions, phase: phase))
      state.projects = projects
      state.quickFilter = filter
      state.display.show = show
      return state
    }

    @Test(
      "Project notices retain the selected session while their native accessibility content changes",
      arguments: [false, true])
    func nativeProjectNotices(rightToLeft: Bool) async throws {
      let spy = SidebarSpy(state(sessions: [SidebarFixture.beta]))
      spy.selection = .session(SidebarFixture.beta.id)
      UserDefaults.standard.set(project.id, forKey: SidebarNavigationOrder.expandedProjectsKey)
      var context = NativeViewContext()
      context.isRightToLeft = rightToLeft
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, in: context),
        width: 320, height: 600)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.list as? MacSidebarListView)
      let coordinator = try #require(table.delegate as? MacSidebarTable.Coordinator)
      func notice(_ id: MacSidebarTable.RowID) -> MacSidebarNoticeCell? {
        guard let row = coordinator.outline.ids.firstIndex(of: id) else { return nil }
        return table.view(atColumn: 0, row: row, makeIfNecessary: false) as? MacSidebarNoticeCell
      }
      let first = try #require(notice(.noProjects))
      let text = try #require(first.accessibilityChildren()?.first as? NSTextField)
      #expect(text.stringValue == "No projects")
      #expect(first.subviews.count == 1)
      spy.state.projects = [project]
      let id = MacSidebarTable.RowID.projectEntry(project.id, .notice)
      #expect(await screen.waitUntil { notice(id) != nil })
      let cell = try #require(notice(id))
      let indicator = try #require(cell.accessibilityChildren()?.first as? NSProgressIndicator)
      #expect(indicator.accessibilityLabel() == "Loading sessions")
      let loadingX = indicator.frame.midX
      #expect((loadingX > cell.bounds.midX) == rightToLeft)
      spy.state.paging.loadedProjects = [project.id]
      #expect(await screen.waitUntil { cell.accessibilityChildren()?.first is NSTextField })
      let label = try #require(cell.accessibilityChildren()?.first as? NSTextField)
      #expect(notice(id) === cell && label.stringValue == "No sessions" && indicator.isHidden)
      #expect(label.alignment == (rightToLeft ? .right : .left))
      #expect(
        table.selectedRow
          == coordinator.outline.destinations.firstIndex(of: .session(SidebarFixture.beta.id)))
      let row = try #require(coordinator.outline.ids.firstIndex(of: id))
      #expect(coordinator.tableView(table, shouldSelectRow: row) == false)
    }

    @Test("a list with sessions never explains itself")
    func sessionsShowNothing() {
      let list = state(sessions: [SidebarFixture.beta], filter: .running)
      #expect(SidebarEmptyState.content(state: list, searchText: "x") == .nothing)
      #expect(SidebarEmptyState.content(state: list, searchText: "") == .nothing)
    }

    @Test("a quick filter says what it hid, unless a search is on")
    func quickFilters() {
      #expect(
        SidebarEmptyState.content(state: state(filter: .running), searchText: "")
          == .filteredOut("Nothing is running"))
      #expect(
        SidebarEmptyState.content(state: state(filter: .needsResponse), searchText: "")
          == .filteredOut("Nothing needs you"))
      #expect(
        SidebarEmptyState.content(state: state(filter: .running), searchText: "q")
          == .noMatches("q"))
      #expect(SidebarEmptyState.content(state: state(filter: .all), searchText: "") != .nothing)
    }

    @Test("An empty Running filter keeps older pages reachable even with an empty harness group")
    func olderFilterPages() async throws {
      let spy = SidebarSpy(state(filter: .running))
      spy.state.display.groupBy = .harness
      spy.state.paging.hasMore = true
      spy.state.paging.loadedCount = 50
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy), width: 360, height: 800)
      defer { screen.close() }
      await screen.settleTasks()
      #expect(try screen.shows("No loaded sessions are running"))
      #expect(try screen.shows("Find older running sessions"))
      #expect(spy.calls == ["load more"])
      spy.state.paging.isLoading = true
      await screen.settleTasks()
      spy.state.paging.isLoading = false
      spy.state.paging.loadedCount = 100
      await screen.settleTasks()
      #expect(spy.calls == ["load more", "load more"])
      spy.state.list.sessions = [SidebarFixture.beta]
      spy.state.paging.isLoading = true
      await screen.settleTasks()
      spy.state.paging.isLoading = false
      spy.state.paging.loadedCount = 150
      await screen.settleTasks()
      #expect(spy.calls.count == 2)
      spy.state.quickFilter = nil
      await screen.settleTasks()
      #expect(try !screen.shows("Find older running sessions"))
    }

    @Test(
      "Native search and paging keep the live query, loaded count and automatic read budget",
      arguments: [false, true])
    func nativePagingActions(rightToLeft: Bool) async throws {
      let spy = SidebarSpy(state(filter: .running))
      spy.state.paging.hasMore = true
      spy.state.paging.loadedCount = 50
      spy.search = "first"
      let presenter = PalettePresenter()
      var searches: [String] = []
      presenter.open = { searches.append($0) }
      var context = NativeViewContext()
      context.isRightToLeft = rightToLeft
      context.openCommandPalette = OpenCommandPaletteAction(presenter: presenter)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, in: context),
        width: 360, height: 800)
      defer { screen.close() }
      #expect(await screen.waitUntil { spy.calls == ["load more"] })
      let cell = try #require(screen.allViews.compactMap { $0 as? MacSidebarPagingCell }.first)
      let buttons = cell.subviews.compactMap { $0 as? NSButton }
      let search = try #require(
        buttons.first { $0.accessibilityIdentifier() == "sidebar-search-all" })
      let more = try #require(buttons.first { $0.accessibilityIdentifier() == "sidebar-load-more" })
      #expect((search.frame.midX > cell.bounds.midX) == rightToLeft)
      #expect(more.accessibilityValue() as? String == "50 sessions loaded")
      #expect(more.accessibilityLabel() == "Find older running sessions")
      #expect(
        search.frame.height > 0 && more.frame.height > 0 && !search.frame.intersects(more.frame))
      for loaded in [100, 150, 200] {
        spy.state.paging.isLoading = true
        #expect(await screen.waitUntil { !more.isEnabled })
        #expect(more.accessibilityLabel() == "Loading more sessions")
        spy.state.paging.loadedCount = loaded
        spy.state.paging.isLoading = false
        #expect(await screen.waitUntil { more.isEnabled })
        await screen.settleTasks()
      }
      #expect(spy.calls == Array(repeating: "load more", count: SidebarAutoLoads.limit))
      try screen.clickListElement("sidebar-load-more")
      #expect(spy.calls.count == SidebarAutoLoads.limit + 1)
      spy.search = "new request"
      await screen.settleTasks()
      try screen.clickListElement("sidebar-search-all")
      #expect(searches == ["new request"])
      #expect(screen.allViews.contains { $0 === cell })
    }

    @Test("The native footer waits for the viewport, and an arriving page preserves the reader")
    func pageArrivalAtEnd() async throws {
      let sessions = (0..<80).map {
        SessionSummary(id: "s\($0)", title: "Session \($0)", updatedAt: Int64(1_000 - $0))
      }
      let spy = SidebarSpy(state(sessions: sessions))
      spy.state.paging.hasMore = true
      spy.state.paging.loadedCount = sessions.count
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy), width: 320, height: 580
      )
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.list as? MacSidebarListView)
      let outline = try #require(table.delegate as? MacSidebarTable.Coordinator)
      let footer = try #require(outline.outline.ids.firstIndex(of: .paging))
      #expect(spy.calls.isEmpty)
      table.scrollRowToVisible(footer)
      #expect(await screen.waitUntil { spy.calls == ["load more"] })
      let selected = try #require(outline.outline.destinations.firstIndex(of: .session("s77")))
      try screen.selectRow(selected)
      let first = table.rows(in: table.visibleRect).location
      let anchor = outline.outline.ids[first]
      let offset = table.visibleRect.minY - table.rect(ofRow: first).minY
      spy.state.list.sessions += (0..<20).map {
        SessionSummary(id: "older\($0)", title: "Older \($0)", updatedAt: Int64(100 - $0))
      }
      spy.state.paging.loadedCount += 20
      #expect(await screen.waitUntil { outline.outline.ids.lastIndex(of: .paging) == footer + 20 })
      let visible = table.rows(in: table.visibleRect).location
      #expect(outline.outline.ids[visible] == anchor)
      #expect(table.visibleRect.minY - table.rect(ofRow: visible).minY == offset)
      #expect(outline.outline.destinations[table.selectedRow] == .session("s77"))
      #expect(spy.calls == ["load more"])
    }

    @Test("Inline search hands its current text to window session search")
    func searchAll() throws {
      let spy = SidebarSpy(state())
      spy.search = "old message"
      let presenter = PalettePresenter()
      var searched: [String] = []
      presenter.open = { searched.append($0) }
      var context = NativeViewContext()
      context.openCommandPalette = OpenCommandPaletteAction(presenter: presenter)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, in: context),
        width: 360, height: 740)
      defer { screen.close() }
      let search = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "sidebar-search-all" && !$0.isHiddenOrHasHiddenAncestor
        })
      #expect(search.title == "Search all sessions")
      try screen.clickListElement("sidebar-search-all")
      #expect(searched == ["old message"])
      #expect(spy.search == "old message")
      #expect(spy.selection == nil)
    }

    @Test("project folders alone need no explanation")
    func foldersAlone() {
      #expect(
        SidebarEmptyState.content(state: state(projects: [project]), searchText: "") == .nothing)
    }

    @Test("a search or Archived that finds nothing says so even beside project folders")
    func searchBesideFolders() {
      #expect(
        SidebarEmptyState.content(state: state(projects: [project]), searchText: "zebra")
          == .noMatches("zebra"))
      #expect(
        SidebarEmptyState.content(
          state: state(projects: [project], show: .archived), searchText: "")
          == .empty("No archived sessions"))
    }

    @Test("an empty list reads as loading, then as empty")
    func phases() {
      #expect(SidebarEmptyState.content(state: state(phase: .loading), searchText: "") == .loading)
      #expect(SidebarEmptyState.content(state: state(), searchText: "") == .empty("No sessions"))
      #expect(
        SidebarEmptyState.content(state: state(phase: .failed(message: "x")), searchText: "")
          == .empty("No sessions"))
      #expect(
        SidebarEmptyState.content(state: state(show: .archived), searchText: "")
          == .empty("No archived sessions"))
    }

  }

  extension SessionListEmptyStateTests {
    @Test("every empty state draws without a list around it")
    func draws() throws {
      for (list, query) in [
        (state(), ""), (state(phase: .loading), ""), (state(), "q"), (state(show: .archived), ""),
        (state(sessions: [SidebarFixture.beta]), ""),
      ] {
        let content = SidebarEmptyState.content(state: list, searchText: query)
        guard let placeholder = MacSidebarPlaceholder(content, setQuickFilter: nil) else {
          #expect(content == .nothing)
          continue
        }
        let cell = MacSidebarPlaceholderCell()
        cell.frame = NSRect(x: 0, y: 0, width: 280, height: 120)
        cell.show(placeholder, environment: .init())
        cell.layoutSubtreeIfNeeded()
        #expect(cell.subviews.contains { !$0.isHidden && !$0.frame.isEmpty })
      }
    }
  }
#endif
