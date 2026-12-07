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

    @Test("A mounted expanded folder reads its first page and every remaining Show All page")
    func mountedPaging() async throws {
      let spy = spy(boards: true)
      let project = try #require(spy.state.projects.first)
      ProjectShowAll.set(project.id, true)
      defer { ProjectShowAll.set(project.id, false) }
      UserDefaults.standard.set(project.id, forKey: SidebarNavigationOrder.expandedProjectsKey)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, true), width: 300, height: 800
      )
      defer { screen.close() }
      let table = try #require(screen.list)
      let row = try #require(
        table.view(atColumn: 0, row: workRow, makeIfNecessary: true) as? MacSidebarProjectCell)
      #expect(unsafe row.window != nil)
      await screen.settleTasks()
      #expect(spy.calls == ["load project p1"])
      spy.state.paging.loadedProjects = [project.id]
      spy.state.paging.projectsWithMore = [project.id]
      await screen.settleTasks()
      #expect(spy.calls.count == 2)
      spy.state.list.sessions.append(SessionSummary(id: "other", title: "Another session"))
      spy.state.projects[0].sessionIds.append("other")
      await screen.settleTasks()
      #expect(spy.calls.count == 3)
      spy.state.paging.projectsWithMore = []
      await screen.settleTasks()
      #expect(spy.calls.count == 3)
    }

    @Test(
      "Closed headers keep their revision for navigation and refresh for hidden activity and permissions"
    )
    func closedHeaderUpdates() {
      let spy = spy(boards: true)
      var updates = MacSidebarSessionUpdates()
      var actions = spy.actions
      var inputs = MacSidebarSessionInputs(
        state: spy.state, selection: nil, actions: .init(actions), bulk: .init(),
        editingID: nil, harness: .default, search: "")
      func revision() -> Int {
        _ = updates.affected(inputs, environment: .init(), quickActions: true)
        return updates.closedProjectRevision
      }
      let original = revision()
      inputs.selection = .project("p1")
      inputs.state.inboxCount += 1
      inputs.state.collapsedFamilies.insert("family")
      #expect(revision() == original)
      inputs.state.list.unreadIds.insert("hidden-member")
      let unread = revision()
      #expect(unread != original)
      inputs.state.rowInfo["beta", default: .init()].isDisconnected.toggle()
      let disconnected = revision()
      #expect(disconnected != unread)
      actions.newSessionInProject = nil
      inputs = MacSidebarSessionInputs(
        state: inputs.state, selection: inputs.selection, actions: .init(actions),
        bulk: inputs.bulk, editingID: nil, harness: .default, search: "")
      #expect(revision() != disconnected)
    }

    @Test("Retained project headers follow the selected board as a neighbor expands")
    func retainedBoardSelection() async throws {
      let spy = spy(boards: true)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, true), width: 300, height: 800
      )
      defer { screen.close() }
      let table = try #require(screen.list)
      let work = try #require(
        table.view(atColumn: 0, row: workRow, makeIfNecessary: true)
          as? MacSidebarProjectCell)
      let home = try #require(
        table.view(atColumn: 0, row: workRow + 1, makeIfNecessary: true)
          as? MacSidebarProjectCell)
      spy.selection = .project("p1")
      #expect(await screen.waitUntil { work.isAccessibilitySelected() })
      spy.selection = .project("p2")
      #expect(
        await screen.waitUntil { home.isAccessibilitySelected() && !work.isAccessibilitySelected() }
      )
      let toggle = try disclosure(in: work, id: "p1")
      let before = table.numberOfRows
      toggle.performClick(nil)
      #expect(await screen.waitUntil { table.numberOfRows == before + 1 })
      #expect(home.isAccessibilitySelected() && spy.selection == .project("p2"))
    }

    @Test("Board, disclosure and create controls use the currently bound project")
    func nativeActivation() throws {
      _ = NSApplication.shared
      let spy = spy(boards: true)
      let cell = MacSidebarProjectCell(frame: CGRect(x: 0, y: 0, width: 300, height: 30))
      var reads = 0
      func show(
        _ project: SessionProject, opensBoard: Bool, toggle: String = "toggle", revision: Int = 1
      ) {
        let pages = ProjectFolderPages(
          visibleCount: 0, hasMore: false, isLoading: false, isLoaded: true, showMore: {}, load: nil
        )
        let menu = ProjectMenu(
          project: project, projects: spy.state.projects, sort: .recent, actions: spy.actions,
          rename: {}, confirmDelete: {})
        let source = MacSidebarProjectSource(
          project: project, expanded: false, composing: false, opensBoard: opensBoard,
          memberCount: 0, pages: pages, marker: nil, menu: menu,
          toggle: { spy.calls.append("\(toggle) \(project.id)") }, drop: { _ in false })
        let closed = MacSidebarProjectRow.Closed(
          id: project.id, composes: false, opensBoard: opensBoard, selected: false)
        let row = MacSidebarProjectRow(closed: closed) {
          reads += 1
          return source
        }
        cell.bind(row, revision: revision, environment: .init(), fontSize: 13) {
          spy.selection = .project($0)
        }
      }
      let work = try #require(spy.state.projects.first)
      show(work, opensBoard: true, toggle: "previous")
      show(work, opensBoard: true)
      #expect(reads == 1)
      #expect(cell.accessibilityPerformPress())
      #expect(spy.selection == .project(work.id))
      let disclosure = try disclosure(in: cell, id: work.id)
      disclosure.performClick(nil)
      #expect(cell.accessibilityCustomActions()?.first?.handler?() == true)
      var renamed = work
      renamed.name = "Arbitrary"
      renamed.icon = "🚀"
      show(renamed, opensBoard: true, revision: 2)
      #expect(cell.accessibilityLabel() == "Arbitrary")
      try checkProjectLayout(cell, project: renamed, disclosure: disclosure)
      var home = try #require(spy.state.projects.last)
      home.isPlaceholder = true
      show(home, opensBoard: false)
      #expect(cell.accessibilityPerformPress())
      #expect(cell.dragWriter() == nil && cell.registeredDraggedTypes.isEmpty)
      #expect(cell.accessibilityCustomActions()?.isEmpty != false)
      #expect(spy.calls == ["toggle p1", "new in p1", "toggle p2"])
    }

    private func disclosure(in cell: MacSidebarProjectCell, id: String) throws -> NSButton {
      try #require(
        cell.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "sidebar-project-toggle-\(id)"
        })
    }

    private func checkProjectLayout(
      _ cell: MacSidebarProjectCell, project: SessionProject, disclosure: NSButton
    ) throws {
      let title = try #require(
        cell.subviews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == project.name
        })
      let emoji = try #require(
        cell.subviews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == project.icon
        })
      for width: CGFloat in [143, 320] {
        cell.setFrameSize(NSSize(width: width, height: 28))
        cell.layoutSubtreeIfNeeded()
        #expect(title.frame.width >= ceil(title.intrinsicContentSize.width) + 4)
        #expect(disclosure.frame.minX == SidebarBoxMetrics.contentInset)
        let iconLeading = SidebarBoxMetrics.contentInset + SessionFamilyMetrics.lead
        let text = title.alignmentRect(forFrame: title.frame)
        let mark = emoji.alignmentRect(forFrame: emoji.frame)
        #expect(text.minX == iconLeading + SessionFamilyMetrics.markWidth + Theme.Spacing.small)
        #expect(text.maxX <= width - SidebarBoxMetrics.contentInset)
        #expect(mark.width >= emoji.intrinsicContentSize.width)
        #expect(mark.midX == iconLeading + SessionFamilyMetrics.markWidth / 2)
      }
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

  extension SessionListProjectBoardTests {
    @Test("Quiet folders expose disclosure and acquire their current actions on hover")
    func retainedHoverControls() async throws {
      let spy = spy(boards: true)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, true), width: 300, height: 800
      )
      defer { screen.close() }
      let table = try #require(screen.list)
      let cell = try #require(
        table.view(atColumn: 0, row: workRow, makeIfNecessary: true) as? MacSidebarProjectCell)
      let initialButtons = cell.subviews.compactMap { $0 as? NSButton }
      #expect(initialButtons.map { $0.accessibilityIdentifier() } == ["sidebar-project-toggle-p1"])
      #expect(cell.activity == nil)
      cell.mouseEntered(with: NSEvent())
      let create = try #require(
        cell.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "project-new-session" && !$0.isHidden
        })
      #expect(create.accessibilityLabel() == "New session in Work")
      #expect(cell.accessibilityChildren()?.contains { ($0 as? NSButton) === create } == true)
      create.performClick(nil)
      #expect(spy.calls.contains("new in p1"))
      cell.mouseExited(with: NSEvent())
      #expect(create.isHidden)
      #expect(cell.accessibilityChildren()?.contains { ($0 as? NSButton) === create } == false)
      cell.mouseEntered(with: NSEvent())
      #expect(!create.isHidden)
      #expect(cell.subviews.compactMap { $0 as? NSButton }.count == 3)
      cell.mouseExited(with: NSEvent())
      spy.state.projects[0].icon = "📁"
      spy.state.projects[0].isMuted = true
      #expect(await screen.waitUntil { cell.accessibilityValue() as? String == "Muted project" })
      let emoji = try #require(
        cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "📁" })
      #expect(!emoji.isHidden)
      spy.state.projects[0].icon = nil
      spy.state.projects[0].isMuted = false
      #expect(
        await screen.waitUntil {
          emoji.isHidden && (cell.accessibilityValue() as? String)?.isEmpty == true
        })
    }
  }
#endif
