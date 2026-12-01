#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Sidebar: project rows with boards", .serialized)
  @MainActor
  struct SessionListProjectBoardTests {
    /// Rows: 5 Pinned header, 6 pinned, 7 Projects header, 8 Work, 9 Home, 10 Sessions, 11 gamma.
    private func spy(boards: Bool) -> SidebarSpy {
      var state = SidebarFixture.state
      state.projects = [
        SessionProject(id: "p1", name: "Work", sessionIds: ["beta"]),
        SessionProject(id: "p2", name: "Home", sessionIds: []),
      ]
      state.projectSort = .alphabetical
      state.projectBoards = boards
      return SidebarSpy(state)
    }
    private let workRow = 8

    private func expanded() -> String? {
      UserDefaults.standard.string(forKey: SidebarNavigationOrder.expandedProjectsKey)
    }

    @Test(
      "a folder's row opens its board and only its button shows or hides its sessions",
      arguments: [false, true])
    func rowOpensBoard(native: Bool) throws {
      let spy = spy(boards: true)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 300,
        height: 800)
      defer { screen.close() }
      #expect((screen.list is MacSidebarListView) == native)
      if native {
        let table = try #require(screen.list)
        let folder = try #require(
          table.view(atColumn: 0, row: workRow, makeIfNecessary: true) as? MacSidebarProjectCell)
        #expect(
          folder.dragWriter()?.string(forType: .string) == SidebarDragItem.project("p1").payload)
        #expect(folder.accessibilityLabel() == "Work")
      }
      try screen.clickRow(workRow)
      #expect(spy.selection == .project("p1"))
      #expect(expanded()?.contains("p1") != true, "opening the board leaves the folder closed")
      let rowsBefore = try #require(screen.list).numberOfRows
      try screen.clickListElement("sidebar-project-toggle-p1")
      #expect(MainLoop.settle(until: { screen.list?.numberOfRows == rowsBefore + 1 }))
      #expect(expanded() == "p1")
      #expect(spy.selection == .project("p1"), "the button leaves the board open")
      try screen.clickListElement("sidebar-project-toggle-p1")
      #expect(MainLoop.settle(until: { expanded()?.isEmpty == true }))
    }

    @Test("Only the current visible folder request survives collapse and cell reuse")
    func nativePaging() {
      let screen = OffscreenWindow(Color.clear, width: 300, height: 100)
      defer { screen.close() }
      let row = MacSidebarProjectCell(frame: screen.host.bounds)
      screen.host.addSubview(row)
      let project = SessionProject(id: "folder", name: "Work", sessionIds: [])
      let menu = ProjectMenu(
        project: project, projects: [project], sort: .recent,
        actions: SidebarActions(sessions: SessionListActions()), rename: {}, confirmDelete: {})
      var calls = 0
      func show(expanded: Bool = true, loaded: Bool = false, more: Bool = false, count: Int = 0) {
        let pages = ProjectFolderPages(
          visibleCount: count, hasMore: more, isLoading: false, isLoaded: loaded, showMore: {},
          load: { calls += 1 }, showsAll: true)
        let header = MacSidebarProjectSource(
          project: project, expanded: expanded, composing: false, opensBoard: true,
          memberCount: count, pages: pages, marker: nil, menu: menu, toggle: {},
          drop: { _ in false })
        row.show(header, environment: .init(), fontSize: 13, openBoard: {})
      }
      show()
      show(expanded: false)
      show()
      screen.settle()
      #expect(calls == 1)
      show(loaded: true, more: true, count: 10)
      show(loaded: true, more: true, count: 10)
      screen.settle()
      #expect(calls == 2)
      show(loaded: true, more: true, count: 20)
      show(loaded: true, count: 30)
      screen.settle()
      #expect(calls == 2)
    }

    @Test("Placeholder folders keep disclosure and omit the project menu, drag and create actions")
    func placeholder() throws {
      let spy = spy(boards: true)
      spy.state.projects[0].isPlaceholder = true
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, true), width: 300, height: 800
      )
      defer { screen.close() }
      let row = try #require(
        screen.list?.view(atColumn: 0, row: workRow, makeIfNecessary: true)
          as? MacSidebarProjectCell)
      #expect(row.dragWriter() == nil)
      #expect(row.registeredDraggedTypes.isEmpty)
      #expect(row.accessibilityCustomActions()?.isEmpty != false)
      #expect(try screen.menu(ofRow: workRow) == nil)
      #expect(row.accessibilityPerformPress())
      #expect(MainLoop.settle(until: { expanded() == "p1" }))
      #expect(spy.selection != .project("p1"))
    }

    @Test(
      "without boards, or with them off in Settings, the row shows or hides the sessions",
      arguments: [false, true])
    func rowTogglesWithoutBoards(native: Bool) throws {
      let key = InterfacePreferences.projectBoardKey
      for (boards, preference) in [(false, true), (true, false)] {
        UserDefaults.standard.set(preference, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let spy = spy(boards: boards)
        let screen = OffscreenWindow(
          SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 300,
          height: 800)
        defer { screen.close() }
        try screen.clickRow(workRow)
        #expect(MainLoop.settle(until: { expanded() == "p1" }), "boards \(boards)")
        #expect(spy.selection != .project("p1"))
      }
    }
  }
#endif
