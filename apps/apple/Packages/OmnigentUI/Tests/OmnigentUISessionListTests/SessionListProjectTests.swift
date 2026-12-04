#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Sidebar: project folders", .serialized)
  @MainActor
  struct SessionListProjectTests {
    private let work = SessionProject(
      id: "p1", name: "Work", sessionIds: ["beta"], icon: "\u{1F680}")
    private let home = SessionProject(id: "p2", name: "Home", sessionIds: [])

    /// Rows: 5 Pinned header, 6 pinned, 7 Projects header, 8 Work, 9 Home, 10 Sessions, 11 gamma.
    private func spy() -> SidebarSpy {
      var state = SidebarFixture.state
      state.projects = [work, home]
      state.projectSort = .alphabetical
      return SidebarSpy(state)
    }
    private let workRow = 8

    private func expanded() -> String? {
      UserDefaults.standard.string(forKey: SidebarNavigationOrder.expandedProjectsKey)
    }

    @Test("The folder menu toggles its project mute", arguments: [false, true])
    func muteProject(muted: Bool) throws {
      let spy = spy()
      spy.state.projects[0].isMuted = muted
      var actions = spy.actions
      actions.setProjectMuted = { project, value in spy.calls.append("\(project.id) \(value)") }
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions), width: 300, height: 800)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: workRow))
      try screen.choose(muted ? "Unmute project" : "Mute project", in: menu)
      #expect(spy.calls == ["p1 \(!muted)"])
    }

    @Test("a folder's context menu lists the web's items and runs them", arguments: [false, true])
    func folderMenu(native: Bool) throws {
      let spy = spy()
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 300,
        height: 800)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: workRow))
      #expect(
        menu.titles == [
          "New session", "Rename project\u{2026}", "Project settings\u{2026}",
          "Sort sessions by", "Show All Sessions", "Move", "Delete project\u{2026}",
        ])
      if native { #expect(type(of: menu) == NSMenu.self) }
      try screen.choose("New session", in: menu)
      try screen.choose("Project settings\u{2026}", in: menu)
      #expect(spy.calls == ["new in p1", "project settings p1"])
    }

    @Test("Move reorders projects, and the top one can't move up", arguments: [false, true])
    func moveMenu(native: Bool) throws {
      let spy = spy()
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 300,
        height: 800)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: workRow))
      let move = try #require(menu.item(named: "Move")?.submenu)
      menu.update()
      move.update()
      let titles = move.titles
      #expect(titles.count == ProjectMove.allCases.count)
      for moveCase in ProjectMove.allCases {
        let moved = SessionProject.moved([work, home], id: "p1", moveCase)
        #expect(move.item(named: moveCase.title)?.isEnabled == !moved.isEmpty)
      }
      let down = try #require(
        ProjectMove.allCases.first { !SessionProject.moved([work, home], id: "p1", $0).isEmpty })
      try screen.choose(down.title, in: move)
      #expect(spy.calls == ["reorder p2,p1"])
    }

    @Test("Delete project asks first and runs only on confirmation", arguments: [false, true])
    func deleteProject(native: Bool) throws {
      let spy = spy()
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 300,
        height: 800)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: workRow))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.choose("Delete project\u{2026}", in: menu)
      #expect(SystemSideEffects.record.alertMessages.contains("Delete project?"))
      #expect(spy.calls.isEmpty)

      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try screen.choose("Delete project\u{2026}", in: menu)
      #expect(spy.calls == ["delete project p1"])
    }

    @Test("a lone project can't move, and no actions leave no menu items")
    func folderMenuVariants() throws {
      var state = SidebarFixture.state
      state.projects = [home]
      let spy = SidebarSpy(state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: workRow))
      #expect(menu.item(named: "Delete project\u{2026}") != nil)
      #expect(menu.item(named: "Move") == nil)
      let items = ProjectMenu(
        project: home, projects: [home], sort: .recent,
        actions: SidebarActions(sessions: SessionListActions()), rename: {}, confirmDelete: {})
      #expect(items.nativeMenu(in: EnvironmentValues()).numberOfItems == 0)
    }

    @Test("expanding a folder reads its first page and remembers it")
    func expandReadsPage() throws {
      let spy = spy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      #expect(spy.calls.isEmpty)
      let rowsBefore = try #require(screen.list).numberOfRows
      try screen.clickListElement("sidebar-project-toggle-p1")
      #expect(MainLoop.settle(until: { screen.list?.numberOfRows == rowsBefore + 1 }))
      #expect(spy.calls == ["load project p1"])
      #expect(expanded() == "p1")
      try screen.clickListElement("sidebar-project-toggle-p1")
      #expect(MainLoop.settle(until: { expanded()?.isEmpty == true }))
    }

    @Test("a project's sessions are rows of the outline's top level: its box marks them")
    func noOutlineIndent() throws {
      let spy = spy()
      let key = SidebarNavigationOrder.expandedProjectsKey
      let before = UserDefaults.standard.string(forKey: key)
      defer { UserDefaults.standard.set(before, forKey: key) }
      UserDefaults.standard.set("p1", forKey: key)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let outline = try #require(screen.list as? NSOutlineView)
      // Rows: 6 the pinned session, 8 Work, 9 beta inside it.
      #expect(outline.level(forRow: 9) == outline.level(forRow: 6))
      #expect(
        outline.frameOfCell(atColumn: 0, row: 9).minX
          == outline.frameOfCell(atColumn: 0, row: 6).minX)
    }

    @Test("an empty open folder says it's loading, then that it's empty", arguments: [false, true])
    func emptyFolder(native: Bool) async throws {
      let spy = spy()
      UserDefaults.standard.set("p2", forKey: SidebarNavigationOrder.expandedProjectsKey)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 300,
        height: 800)
      defer { screen.close() }
      await screen.settleTasks()
      #expect(spy.calls == ["load project p2"])
      #expect(screen.allViews.contains { $0 is NSProgressIndicator })
      spy.state.paging.loadedProjects = ["p2"]
      screen.settle()
      #expect(!screen.allViews.contains { $0 is NSProgressIndicator })
    }

    @Test(
      "Show more on the folder's row works, and waits while the page is loading",
      arguments: [false, true])
    func showMoreRow(native: Bool) async throws {
      let size = ProjectFolderPaging.pageSize
      let ids = (0..<size + 2).map { "s\($0)" }
      var state = SidebarFixture.state
      state.list.sessions += ids.map { SessionSummary(id: $0, title: $0) }
      state.projects = [SessionProject(id: "big", name: "Big", sessionIds: ids)]
      state.paging.loadedProjects = ["big"]
      let spy = SidebarSpy(state)
      UserDefaults.standard.set("big", forKey: SidebarNavigationOrder.expandedProjectsKey)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 300,
        height: 1_200)
      defer { screen.close() }
      let table = try #require(screen.list)
      let before = table.numberOfRows
      try screen.clickListElement("project-show-more-big")
      #expect(await screen.waitUntil { table.numberOfRows == before + 1 })
      // A page more runs past the two left, so the next server page is read.
      #expect(spy.calls == ["load project big"])
    }

    @Test(
      "Show more takes a click anywhere on its row, and its marker is drawn only",
      arguments: [SessionAttentionState.needsYou, .working])
    func showMoreRowTakesClicks(hidden: SessionAttentionState) throws {
      let size = ProjectFolderPaging.pageSize
      let ids = (0..<size + 2).map { "s\($0)" }
      var state = SidebarFixture.state
      state.list.sessions += ids.map {
        SessionSummary(id: $0, title: $0, attention: $0 == ids.last ? hidden : nil)
      }
      state.projects = [SessionProject(id: "big", name: "Big", sessionIds: ids)]
      state.paging.loadedProjects = ["big"]
      // Rows: 7 Projects, 8 Big, then its first page, then Show more with the last's marker.
      for place in ["gap", "marker", "top edge", "bottom edge"] {
        let spy = SidebarSpy(state)
        UserDefaults.standard.set("big", forKey: SidebarNavigationOrder.expandedProjectsKey)
        let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 1_200)
        defer { screen.close() }
        let table = try #require(screen.list)
        let before = table.numberOfRows
        let row = table.convert(table.rect(ofRow: 9 + size), to: screen.host)
        // A progress control would stand in for the button, in accessibility and for clicks.
        #expect(
          !screen.allViews.contains { view in
            view is NSProgressIndicator
              && view.convert(view.bounds, to: screen.host).intersects(row)
          })
        // The marker is all that draws in the row's right half, against the gap's color.
        let picture = try Snapshot(screen)
        let gap = CGPoint(x: row.midX - 20, y: row.midY)
        let marker = stride(from: row.midX, to: row.maxX - 4, by: 0.5).filter {
          picture.inks(CGPoint(x: $0, y: row.midY), against: gap)
        }
        let left = try #require(marker.first, "the marker draws")
        let right = try #require(marker.last)
        let point =
          switch place {
          case "marker": CGPoint(x: (left + right) / 2, y: row.midY)
          case "top edge": CGPoint(x: gap.x, y: row.minY + 2)
          case "bottom edge": CGPoint(x: gap.x, y: row.maxY - 2)
          default: gap
          }
        try screen.click(point)
        #expect(
          MainLoop.settle(until: { table.numberOfRows == before + 1 }),
          "a click on the \(place) shows more")
      }
    }

    @Test("A click on a folder's row or on its expand button shows and hides its sessions")
    func folderRowClickToggles() throws {
      let ids = (0..<3).map { "s\($0)" }
      var state = SidebarFixture.state
      state.list.sessions += ids.map { SessionSummary(id: $0, title: $0) }
      state.projects = [SessionProject(id: "big", name: "Big", sessionIds: ids)]
      state.paging.loadedProjects = ["big"]
      UserDefaults.standard.removeObject(forKey: SidebarNavigationOrder.expandedProjectsKey)
      let screen = OffscreenWindow(
        SidebarHarness(spy: SidebarSpy(state)), width: 300, height: 900)
      defer { screen.close() }
      let table = try #require(screen.list)
      let closed = table.numberOfRows
      // Rows: 7 Projects, 8 Big; a point left of the middle, past its name.
      let folder = table.convert(table.rect(ofRow: 8), to: screen.host)
      try screen.click(CGPoint(x: folder.midX - 20, y: folder.midY))
      #expect(
        MainLoop.settle(until: { table.numberOfRows == closed + ids.count }),
        "a click on the row opens it")
      try screen.clickListElement("sidebar-project-toggle-big")
      #expect(MainLoop.settle(until: { table.numberOfRows == closed }), "its button closes it")
    }

    @Test("hovering a folder offers New session and its menu")
    func hoverButtons() throws {
      let spy = spy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      // The expand button always shows; New session, left of it, only while the row is hovered.
      let buttons = { try screen.plainButtons(inRow: workRow) }
      #expect(try buttons().count == 1)
      try screen.hoverRow(workRow)
      #expect(try buttons().count == 2)
      let left = { (button: NSButton) in button.convert(button.bounds, to: nil).minX }
      let newSession = try #require(try buttons().min { left($0) < left($1) })
      try screen.click(newSession)
      #expect(spy.calls == ["new in p1"])
      let menu = try screen.openMenu(try #require(try screen.popUps(inRow: workRow).first))
      #expect(menu.item(named: "Rename project\u{2026}") != nil)
      try screen.endRowHover()
      #expect(try buttons().count == 1)
    }

  }

  extension SessionListProjectTests {
    @Test(
      "a folder's open New session page leads it as a row of its own, collapsed or not",
      arguments: [false, true])
    func composingRow(native: Bool) throws {
      let spy = spy()
      spy.selection = .newSession
      let plain = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 300,
        height: 800)
      let rows = plain.list?.numberOfRows ?? 0
      plain.close()
      #expect(!spy.state.composesInFolder)
      spy.state.composingFolderID = "p1"
      #expect(spy.state.composesInFolder)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 300,
        height: 800)
      defer { screen.close() }
      #expect(screen.list?.numberOfRows == rows + 1)
      if native { #expect(screen.list?.selectedRow == workRow + 1) }
      // It is the page that's open, so a click on it stays there.
      try screen.clickRow(workRow + 1)
      #expect(spy.selection == .newSession)
    }

    @Test("Pins, other groupings and shared runs identify their own project")
    func projectRowLabels() {
      let folder = SessionProject(
        id: "a", name: "Alpha", sessionIds: [], projectID: "a", icon: "🌱")
      var info = SessionRowInfo()
      func label(in enclosing: SessionProject?) -> SessionProject? {
        SessionProject.rowLabel(info: info, projectsByID: ["a": folder], enclosing: enclosing)
      }
      #expect(label(in: nil) == nil)
      info.projectID = "a"
      info.projectLabel = "Original"
      #expect(label(in: nil) == folder)
      #expect(label(in: folder) == nil)
      info.isShared = true
      #expect(label(in: folder) == folder)
      info.projectID = nil
      #expect(label(in: folder)?.name == "Original")
      info.isShared = false
      info.projectLabel = "Alpha"
      #expect(label(in: folder) == nil)
    }
  }

  extension SessionListProjectTests {
    @Test("An open menu keeps its folder while the table rebinds its rows")
    func openProjectTarget() throws {
      let spy = spy()
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, true), width: 300, height: 800
      )
      defer { screen.close() }
      let original = try #require(try screen.menu(ofRow: workRow))
      spy.state.projects = [home, work]
      screen.settle()
      let current = try #require(try screen.menu(ofRow: workRow))
      try screen.choose("New session", in: original)
      try screen.choose("New session", in: current)
      #expect(spy.calls == ["new in p1", "new in p2"])
    }

    @Test("Expanded AppKit project rows keep their box through paging, selection and collapse")
    func nativeProjectSessions() async throws {
      let spy = spy()
      spy.state.projects[0].sessionIds = ["beta", "gamma"]
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, true), width: 300, height: 800
      )
      defer { screen.close() }
      let table = try #require(screen.list)
      func cell(_ id: String) -> MacSidebarSessionCell? {
        for row in 0..<table.numberOfRows {
          if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false)
            as? MacSidebarSessionCell,
            cell.face.accessibilityIdentifier() == "session-row-\(id)"
          {
            return cell
          }
        }
        return nil
      }
      #expect(cell("beta") == nil && cell("gamma") == nil)
      try screen.clickListElement("sidebar-project-toggle-p1")
      #expect(MainLoop.settle(until: { cell("gamma") != nil }))
      let beta = try #require(cell("beta"))
      let gamma = try #require(cell("gamma"))
      #expect(beta.hosted == nil && beta.face.projectBox == .middle)
      #expect(gamma.hosted == nil && gamma.face.projectBox == .bottom)
      #expect(gamma.face.labels.drawnText == "Gamma")
      #expect(
        gamma.dragWriter()?.string(forType: .string) == SidebarDragItem.session("gamma").payload)
      #expect(await screen.waitUntil { spy.calls == ["load project p1"] })

      spy.state.paging.projectsWithMore.insert("p1")
      #expect(MainLoop.settle(until: { gamma.face.projectBox == .middle }))
      spy.selection = .session("gamma")
      #expect(await screen.waitUntil { gamma.face.isAccessibilitySelected() })
      #expect(cell("gamma") === gamma && gamma.hosted == nil)
      spy.selection = .inbox
      spy.state.paging.projectsWithMore.remove("p1")
      #expect(
        await screen.waitUntil {
          !gamma.face.isAccessibilitySelected() && gamma.face.projectBox == .bottom
        })
      try screen.clickListElement("sidebar-project-toggle-p1")
      #expect(MainLoop.settle(until: { cell("beta") == nil && cell("gamma") == nil }))
    }
  }
#endif
