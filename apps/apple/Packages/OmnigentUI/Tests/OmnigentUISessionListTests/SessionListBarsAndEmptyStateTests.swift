import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import enum OmnigentCoreFFI.AttentionState
  import enum OmnigentCoreFFI.AuthenticationMode
  import enum OmnigentCoreFFI.SessionFilter
  import enum OmnigentCoreFFI.SessionListStatus
  import struct OmnigentCoreFFI.ConnectedServer
  import struct OmnigentCoreFFI.SessionFamily
  import AppKit
  import OmnigentAuthUI
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

#if os(macOS)
  extension OffscreenWindow {
    var sidebarBarButtons: [SidebarBarButton] {
      allViews.compactMap { $0 as? SidebarBarButton }.filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    func sidebarBarButton(_ identifier: String) throws -> SidebarBarButton {
      try #require(sidebarBarButtons.first { $0.accessibilityIdentifier() == identifier })
    }

    func clickSidebarBarButton(_ identifier: String) throws {
      try click(try sidebarBarButton(identifier))
    }
  }

  @Suite("Sidebar: bulk selection, undo and account bars", .serialized)
  @MainActor
  struct SessionListBarTests {
    private let one = SessionSummary(id: "one", title: "One")
    private let two = SessionSummary(id: "two", title: "Two")
    private let done = SessionSummary(id: "done", title: "Done", isArchived: true)
    private let project = SessionProject(id: "p", name: "Work", sessionIds: [])

    private func bar(
      _ selected: [SessionSummary], spy: SidebarSpy, actions: SidebarActions? = nil
    ) -> NSView {
      BulkActionBar(
        selected: selected, state: spy.state, actions: actions ?? spy.actions,
        exit: { spy.calls.append("exit") }, clear: { spy.calls.append("clear") },
        confirmDelete: { spy.calls.append("confirm \($0.map(\.id).joined(separator: ","))") }
      )
      .bar.makeView()
    }

    @Test("Exit, Mark as read/unread and muted rows behave cleanly in bulk selection")
    func exitAndReadUnread() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(bar([one, two], spy: spy), width: 320, height: 60)
      defer { screen.close() }
      #expect(try screen.sidebarBarButtons.count == 4 && screen.shows("2 selected"))
      try screen.clickSidebarBarButton("bulk-exit")
      #expect(spy.calls == ["exit"])

      var unreadState = SidebarFixture.state
      unreadState.list.unreadIds = ["one"]
      let unreadSpy = SidebarSpy(unreadState)
      let unreadScreen = OffscreenWindow(bar([one, two], spy: unreadSpy), width: 320, height: 60)
      defer { unreadScreen.close() }
      try unreadScreen.clickSidebarBarButton("bulk-mark-read")
      #expect(unreadSpy.calls == ["unread one false", "exit"])

      var mutedOne = one
      mutedOne.isMuted = true
      var mutedTwo = two
      mutedTwo.isMuted = true
      let mutedSpy = SidebarSpy(SidebarFixture.state)
      let mixed = OffscreenWindow(bar([mutedOne, two], spy: mutedSpy), width: 320, height: 60)
      defer { mixed.close() }
      try mixed.clickSidebarBarButton("bulk-mark-unread")
      #expect(mutedSpy.calls == ["unread two true", "exit"])
      let allMuted = OffscreenWindow(
        bar([mutedOne, mutedTwo], spy: mutedSpy), width: 320, height: 60)
      defer { allMuted.close() }
      #expect(try !allMuted.sidebarBarButton("bulk-mark-unread").isEnabled)
    }

    @Test("Archive/Unarchive, owned-only Delete, and Move to project act on the selection")
    func archiveDeleteAndMove() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let active = OffscreenWindow(bar([one, two], spy: spy), width: 320, height: 60)
      defer { active.close() }
      try active.clickSidebarBarButton("bulk-archive")
      #expect(spy.calls == ["archive many one,two true", "clear"])

      spy.calls = []
      let archived = OffscreenWindow(bar([done], spy: spy), width: 320, height: 60)
      defer { archived.close() }
      try archived.clickSidebarBarButton("bulk-unarchive")
      #expect(spy.calls == ["archive many done false", "clear"])

      let mixed = OffscreenWindow(bar([one, done], spy: spy), width: 320, height: 60)
      defer { mixed.close() }
      #expect(mixed.sidebarBarButtons.count == 3)
      try mixed.clickSidebarBarButton("bulk-delete")
      #expect(spy.calls.last == "confirm one,done")

      var sharedState = SidebarFixture.state
      sharedState.rowInfo = ["two": SessionRowInfo(isShared: true)]
      sharedState.projects = [project]
      let sharedSpy = SidebarSpy(sharedState)
      let sharedScreen = OffscreenWindow(bar([one, two], spy: sharedSpy), width: 320, height: 60)
      defer { sharedScreen.close() }
      #expect(try sharedScreen.sidebarBarButton("bulk-delete").accessibilityLabel() == "Delete 1")
      try sharedScreen.clickSidebarBarButton("bulk-delete")
      let menu = try sharedScreen.openMenu(try sharedScreen.sidebarBarButton("bulk-move-to-project"))
      try sharedScreen.choose("Work", in: menu)
      #expect(sharedSpy.calls == ["confirm one", "move many one p", "exit"])
    }

    @Test("Undo bar offers Undo (and Command-Z), Dismiss, and View archived after an archive")
    func undoBar() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        UndoBar(
          banner: UndoBanner(id: "u", kind: .archived(count: 1), note: "Keeps the worktree"),
          actions: spy.actions
        ).bar.makeView(), width: 320, height: 90)
      defer { screen.close() }
      #expect(try screen.shows("Keeps the worktree"))
      try screen.clickSidebarBarButton("undo-view-archived")
      try screen.clickSidebarBarButton("undo-action")
      try screen.clickSidebarBarButton("undo-dismiss")
      #expect(spy.calls == ["view archived", "undo u", "dismiss undo"])
      spy.calls = []
      try screen.press(keyCode: 6, characters: "z", modifiers: .command)
      #expect(spy.calls == ["undo u"])

      let pinned = OffscreenWindow(
        UndoBar(banner: UndoBanner(id: "u", kind: .pinned), actions: spy.actions).bar.makeView(),
        width: 320, height: 90)
      defer { pinned.close() }
      #expect(pinned.sidebarBarButtons.count == 2)
    }

    @Test("Account footer displays the signed-in user and signs out from its menu")
    func accountFooter() throws {
      let account = SignedInAccount(
        baseUrl: "https://omnigent.example.com", serverName: "Example Agents", userId: "ada",
        accountId: "a1", mode: .oidc)
      let spy = SidebarSpy(SidebarFixture.state)
      spy.state.account = account
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 600)
      defer { screen.close() }
      #expect(try screen.shows("ada") && screen.shows("Example Agents"))
      let footer = try #require(screen.controlFrames.last)
      let menu = try screen.openMenu(CGPoint(x: footer.midX, y: footer.midY))
      #expect(menu.items.map(\.title).contains("Signed in as ada"))
      try screen.choose("Sign Out", in: menu)
      #expect(spy.calls == ["sign out"])
    }
  }

  @Suite("Sidebar: search bar and empty states", .serialized)
  @MainActor
  struct SidebarSearchAndEmptyStateTests {
    private let project = SessionProject(id: "p", name: "Work", sessionIds: [])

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

    @Test("Search box reflects host text, updates on typing, and clears from its cancel button")
    func searchBox() throws {
      let text = NativeValue.local("")
      let boxModel = SidebarSearchBox(text: text)
      let view = boxModel.makeView()
      let screen = OffscreenWindow(view, width: 260, height: 60)
      defer { screen.close() }
      let box = try #require(screen.allViews.compactMap { $0 as? NSSearchField }.first)
      #expect(box.placeholderString == "Search sessions")
      try screen.click(box)
      try screen.type("zeta")
      #expect(text.value == "zeta")
      let cell = try #require(box.cell as? NSSearchFieldCell)
      let clear = box.convert(cell.cancelButtonRect(forBounds: box.bounds), to: screen.host)
      try screen.click(CGPoint(x: clear.midX, y: clear.midY))
      #expect(text.value.isEmpty && box.stringValue.isEmpty)
    }

    @Test("Empty state reflects loading, quick filters, searches, archived and project folders")
    func emptyStateRules() {
      #expect(
        SidebarEmptyState.content(
          state: state(sessions: [SidebarFixture.beta], filter: .running), searchText: "x")
          == .nothing)
      #expect(
        SidebarEmptyState.content(state: state(filter: .running), searchText: "")
          == .filteredOut("Nothing is running"))
      #expect(
        SidebarEmptyState.content(state: state(filter: .needsResponse), searchText: "")
          == .filteredOut("Nothing needs you"))
      #expect(
        SidebarEmptyState.content(state: state(filter: .running), searchText: "q")
          == .noMatches("q"))
      #expect(
        SidebarEmptyState.content(state: state(projects: [project]), searchText: "") == .nothing)
      #expect(
        SidebarEmptyState.content(state: state(projects: [project]), searchText: "zebra")
          == .noMatches("zebra"))
      #expect(
        SidebarEmptyState.content(
          state: state(projects: [project], show: .archived), searchText: "")
          == .empty("No archived sessions"))
      #expect(SidebarEmptyState.content(state: state(phase: .loading), searchText: "") == .loading)
      #expect(SidebarEmptyState.content(state: state(), searchText: "") == .empty("No sessions"))
    }

    @Test("An empty Running filter auto-loads older pages and inline search hands text to palette")
    func filterPagingAndSearchAll() async throws {
      let spy = SidebarSpy(state(filter: .running))
      spy.state.display.groupBy = .harness
      spy.state.paging.hasMore = true
      spy.state.paging.loadedCount = 50
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 360, height: 800)
      defer { screen.close() }
      await screen.settleTasks()
      #expect(try screen.shows("No loaded sessions are running"))
      #expect(spy.calls == ["load more"])
      spy.state.paging.isLoading = true
      await screen.settleTasks()
      spy.state.paging.isLoading = false
      spy.state.paging.loadedCount = 100
      await screen.settleTasks()
      #expect(spy.calls == ["load more", "load more"])

      let searchSpy = SidebarSpy(state())
      searchSpy.search = "old message"
      let presenter = PalettePresenter()
      var searched: [String] = []
      presenter.open = { searched.append($0) }
      var context = NativeViewContext()
      context.openCommandPalette = OpenCommandPaletteAction(presenter: presenter)
      let searchScreen = OffscreenWindow(
        SidebarHarness(spy: searchSpy, in: context), width: 360, height: 740)
      defer { searchScreen.close() }
      try searchScreen.clickListElement("sidebar-search-all")
      #expect(searched == ["old message"] && searchSpy.selection == nil)
    }

    @Test("Scrolling to the footer loads the next page while preserving scroll position and selection")
    func pageArrivalAtEnd() async throws {
      let sessions = (0..<80).map {
        SessionSummary(id: "s\($0)", title: "Session \($0)", updatedAt: Int64(1_000 - $0))
      }
      let spy = SidebarSpy(state(sessions: sessions))
      spy.state.paging.hasMore = true
      spy.state.paging.loadedCount = sessions.count
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 320, height: 580)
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
      spy.state.list.sessions += (0..<20).map {
        SessionSummary(id: "older\($0)", title: "Older \($0)", updatedAt: Int64(100 - $0))
      }
      spy.state.paging.loadedCount += 20
      #expect(await screen.waitUntil { outline.outline.ids.lastIndex(of: .paging) == footer + 20 })
      #expect(outline.outline.ids[table.rows(in: table.visibleRect).location] == anchor)
      #expect(outline.outline.destinations[table.selectedRow] == .session("s77"))
    }
  }
#endif

@MainActor
@Suite("Saved sidebar disclosures", .serialized)
struct SidebarDisclosureRestartTests {
  @Test("A collapsed family stays closed as its status and date group change")
  func groupedDisclosure() throws {
    var state = FamilyFixture.state()
    state.display.groupBy = .status
    state.list.unreadIds = ["impl"]
    let layouts = SidebarSectionLayouts()
    func toggle(_ key: String, _ collapse: Bool) {
      if collapse {
        state.collapsedFamilies.insert(key)
      } else {
        state.collapsedFamilies.remove(key)
      }
    }
    func family() throws -> SidebarFamilyLayout {
      let section = try #require(
        SidebarSections.sections(state).first {
          $0.sessions.contains(FamilyFixture.coordinator)
        })
      layouts.update(state, setCollapsed: toggle)
      return layouts.layout(section, state: state)
    }
    let initial = try family()
    guard case .head(_, let collapse) = initial.family(of: FamilyFixture.coordinator) else {
      Issue.record("Missing family disclosure")
      return
    }
    collapse()
    state.list.unreadIds = []
    for grouping in [SessionGrouping.status, .updated, .created, .harness, .default] {
      state.display.groupBy = grouping
      #expect(try !family().visible.contains(FamilyFixture.implementation))
      let order = SidebarNavigationOrder.sessionIDs(state, collapsed: [], expandedProjects: [])
      #expect(order.contains("coord") && !order.contains("impl") && !order.contains("review"))
    }
    let moved = try family()
    guard case .head(_, let expand) = moved.family(of: FamilyFixture.coordinator) else {
      Issue.record("Missing collapsed head")
      return
    }
    expand()
    state.display.groupBy = .status
    state.list.unreadIds = ["impl"]
    #expect(try family().visible.contains(FamilyFixture.implementation))
  }

  #if os(macOS)
    private func window(_ spy: SidebarSpy, defaults: UserDefaults) -> OffscreenWindow<NSView> {
      var context = NativeViewContext()
      context.settingsDefaults = defaults
      return OffscreenWindow(SidebarHarness(spy: spy, in: context), width: 320, height: 850)
    }

    private func toggle(_ id: String, in window: OffscreenWindow<NSView>) async throws {
      let button = try #require(
        window.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == id
        })
      button.performClick(nil)
      await window.settleTasks()
    }

    @Test("A fresh native sidebar restores disclosures per account across restarts")
    func restart() async throws {
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let account = "https://example.test\nviewer"
      var state = SidebarFixture.state
      state.disclosureAccount = account
      state.grids = [SidebarGrid(id: "grid", title: "Grid")]
      var automation = SessionProject(id: "runs", name: "Automation", sessionIds: ["beta"])
      automation.isPlaceholder = true
      state.projects = [automation]

      let first = window(SidebarSpy(state), defaults: defaults)
      for id in [
        "sidebar-project-toggle-runs", "sidebar-disclosure-Pinned", "sidebar-disclosure-Grids",
      ] {
        try await toggle(id, in: first)
      }
      first.close()

      var empty = SidebarViewState(list: SessionListViewState(sessions: []))
      empty.disclosureAccount = account
      let spy = SidebarSpy(empty)
      let restored = window(spy, defaults: defaults)
      defer { restored.close() }
      let table = try #require(restored.list?.delegate as? MacSidebarTable.Coordinator)
      spy.state = state
      await restored.settleTasks()
      #expect(table.outline.destinations.contains(.session("beta")))
      #expect(!table.outline.destinations.contains(.session("pinned")))
      #expect(!table.outline.destinations.contains(.grid("grid")))

      spy.state.disclosureAccount = "https://example.test\nother-viewer"
      await restored.settleTasks()
      #expect(!table.outline.destinations.contains(.session("beta")))
      #expect(table.outline.destinations.contains(.session("pinned")))
    }

    @Test("Legacy sidebar preferences migrate to one account, including Show All and reveal")
    func legacy() throws {
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      defaults.set("Pinned\nProjects", forKey: SidebarNavigationOrder.collapsedSectionsKey)
      defaults.set("one", forKey: SidebarNavigationOrder.expandedProjectsKey)
      ProjectShowAll.set("one", true, in: defaults)
      for account in ["a", "b", "a"] {
        SidebarNavigationOrder.adoptLegacyDisclosures(for: account, defaults: defaults)
      }
      var state = SidebarFixture.state
      state.disclosureAccount = "a"
      #expect(SidebarNavigationOrder.expandedProjects(account: "a", defaults: defaults) == ["one"])
      #expect(ProjectShowAll.shows("one", account: "a", in: defaults))
      #expect(!ProjectShowAll.shows("one", account: "b", in: defaults))
      #expect(SidebarNavigationOrder.pinnedIDs(state, defaults: defaults).isEmpty)
      state.projects = [SessionProject(id: "two", name: "Work", sessionIds: ["beta"])]
      _ = SidebarNavigationOrder.reveal("beta", in: state, defaults: defaults)
      #expect(SidebarNavigationOrder.sessionIDs(state, defaults: defaults).contains("beta"))
    }
  #endif
}
