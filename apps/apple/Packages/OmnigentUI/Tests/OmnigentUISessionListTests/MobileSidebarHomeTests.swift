#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Foldable phone Home navigation", .serialized)
  struct MobileSidebarHomeTests {
    @Observable final class Workspace {
      var inbox = SidebarCounts()
      var state = SidebarSamples.empty
      var selection: SidebarDestination?
      var section = PhoneSidebarSection.home
      var liveRow: SidebarRowContent?
    }

    func home(_ workspace: Workspace, defaults: UserDefaults = .standard) -> UIView {
      var context = NativeViewContext()
      context.settingsDefaults = defaults
      context.hingePosture = .fullyOpen
      let selection = NativeValue(get: { workspace.selection }, set: { workspace.selection = $0 })
      let section = NativeValue(get: { workspace.section }, set: { workspace.section = $0 })
      return SidebarHarness(in: context) {
        var actions = SidebarActions(sessions: SessionListActions())
        actions.live = SidebarLive(
          rowSource: workspace, row: { _, _ in nil }, counts: { workspace.inbox })
        return SidebarView(
          state: workspace.state, selection: selection,
          searchText: .constant(""), actions: actions
        ).phoneNavigation(section)
      }
    }

    @Test("Live filter counts stay on the matching native Home row")
    func filters() async throws {
      let workspace = Workspace()
      workspace.inbox.filters[.running] = 3
      var actions = SidebarActions(sessions: SessionListActions())
      actions.setQuickFilter = { workspace.state.quickFilter = $0 }
      actions.live = SidebarLive(row: { _, _ in nil }, counts: { workspace.inbox })
      let controller = MobileSidebarHomeController(style: .plain)
      let window = try InProcessWindow(controller: controller, width: 393, height: 852)
      defer { window.close() }
      func update() {
        let sidebar = SidebarView(
          state: workspace.state, selection: .constant(nil),
          searchText: .constant(""), actions: actions)
        controller.show(
          MobileSidebarHome(sidebar: sidebar, section: .constant(.home)), environment: .init())
      }
      update()
      await window.settle()
      let running = try #require(
        controller.tableView.visibleCells.first {
          $0.accessibilityIdentifier == "quick-filter-running"
        })
      let count = try #require(running.accessoryView as? UILabel)
      #expect(count.text == "3")
      workspace.inbox.filters[.running] = 5
      await window.settle()
      #expect(count.text == "5" && running.accessoryView === count)
      #expect(running.accessibilityActivate())
      #expect(workspace.state.quickFilter == .running)
      update()
      await window.settle()
      #expect(running.accessibilityTraits.contains(.selected))
      #expect(running.accessibilityActivate())
      #expect(workspace.state.quickFilter == nil)
      workspace.inbox.filters[.running] = 0
      await window.settle()
      #expect(running.accessoryView == nil)

      try await checkReusedFilter(workspace, actions: actions, window: window)
    }

    private func checkReusedFilter(
      _ workspace: Workspace, actions: SidebarActions, window: InProcessWindow
    ) async throws {
      let retired = MobileSidebarHomeController.Cell(style: .default, reuseIdentifier: nil)
      let filter = try #require(
        SidebarNavigationSource(
          .filter(.running), state: workspace.state, selection: nil, actions: actions))
      retired.begin(.navigation(filter.label.identifier))
      retired.showNavigation(filter, environment: .init())
      workspace.inbox.filters[.running] = 7
      await window.settle()
      #expect(retired.accessibilityValue == "7")
      retired.prepareForReuse()
      retired.begin(.projects)
      retired.nativeLabel(title: "Projects", symbol: "folder", id: "phone-sidebar-projects")
      workspace.inbox.filters[.running] = 8
      await window.settle()
      #expect(retired.accessibilityValue == nil && retired.accessoryView == nil)
      #expect(retired.accessibilityHint == nil)
    }

    @Test("A failed Pages lookup offers only the current retry action")
    func retryPages() async throws {
      let controller = MobileSidebarHomeController(style: .plain)
      let window = try InProcessWindow(controller: controller)
      defer { window.close() }
      var state = SidebarSamples.empty
      state.pagesFailure = "Unavailable"
      var attempts = 0
      func update(_ retry: (@MainActor () -> Void)?) {
        var actions = SidebarActions(sessions: .init())
        actions.retryPages = retry
        let sidebar = SidebarView(
          state: state, selection: .constant(nil), searchText: .constant(""), actions: actions)
        controller.show(
          MobileSidebarHome(sidebar: sidebar, section: .constant(.home)), environment: .init())
      }
      update { attempts += 10 }
      await window.settle()
      let cell = try #require(
        controller.tableView.visibleCells.first {
          $0.accessibilityIdentifier == "sidebar-pages-failure"
        })
      let button = try #require(cell.accessoryView as? UIButton)
      #expect(button.accessibilityIdentifier == "sidebar-pages-retry")
      #expect(cell.accessibilityHint == "Unavailable")
      update { attempts += 1 }
      button.sendActions(for: .primaryActionTriggered)
      #expect(attempts == 1)
      update(nil)
      #expect(cell.accessoryView == nil && !cell.accessibilityTraits.contains(.button))
      #expect(!cell.accessibilityActivate())
      update { attempts += 100 }
      button.sendActions(for: .primaryActionTriggered)
      #expect(attempts == 1)
    }

    @Test("A recent session follows the live row and discards stale swipe actions on reuse")
    func recentActions() async throws {
      let workspace = Workspace()
      let first = SessionSummary(id: "first", title: "First")
      let second = SessionSummary(id: "second", title: "Second")
      workspace.state.list.sessions = [first, second]
      var reads: [String] = []
      var actions = SidebarActions(
        sessions: .init(
          setPinned: { _, _ in }, setArchived: { _, _ in },
          setUnread: { session, _ in reads.append(session.id) }))
      actions.live = SidebarLive(
        rowSource: workspace,
        row: { id, _ in workspace.liveRow?.session.id == id ? workspace.liveRow : nil },
        counts: { .init() })
      let sidebar = SidebarView(
        state: workspace.state, selection: .constant(nil), searchText: .constant(""),
        actions: actions)
      let cell = MobileRecentSessionCell(style: .default, reuseIdentifier: "recent")
      let window = try InProcessWindow(view: cell)
      defer { window.close() }
      func show(_ session: SessionSummary) {
        cell.begin(.session(session.id))
        cell.show(
          sidebar.tableSession(
            session, place: .init(family: .standalone, target: nil, detail: nil)),
          environment: .init())
      }
      show(first)
      await window.settle()
      let face = try #require(window.views(MobileSessionFaceView.self).first)
      #expect(face.title.text == "First")
      #expect(cell.menuConfiguration() != nil)
      workspace.liveRow = .init(session: .init(id: first.id, title: "Latest"), isUnread: true)
      await window.settle()
      #expect(face.title.text == "Latest")
      #expect(cell.accessibilityCustomActions?.contains { $0.name == "Mark as read" } == true)
      let leading = try #require(cell.swipeActions(leading: true))
      #expect(leading.actions.map(\.title) == ["Read", "Pin"])
      #expect(cell.swipeActions(leading: false)?.actions.first?.title == "Archive")
      let read = try #require(leading.actions.first)
      read.handler(read, cell) { success in #expect(success) }
      cell.prepareForReuse()
      show(second)
      workspace.liveRow?.session.title = "Obsolete"
      await window.settle()
      read.handler(read, cell) { success in #expect(!success) }
      #expect(face.title.text == "Second")
      #expect(reads == [first.id])
    }

    @Test("Home opens projects, returns to live recents, and opens sessions and tools")
    func navigation() async throws {
      let workspace = Workspace()
      let pinned = SessionSummary(id: "pinned", title: "Pinned chat", updatedAt: 10, isPinned: true)
      var nested = SessionSummary(id: "nested", title: "Nested", updatedAt: 50)
      nested.isNestedMember = true
      workspace.state.list.sessions = [pinned, nested]
      workspace.state.projects = [
        SessionProject(id: "project", name: "Roadmap", sessionIds: [pinned.id])
      ]
      let window = try InProcessWindow(view: self.home(workspace), width: 393, height: 852)
      defer { window.close() }
      window.window.windowScene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window.window.makeKeyAndVisible()
      await window.settle()

      func home() throws -> MobileSidebarHomeController {
        try #require(
          window.views(UITableView.self).compactMap { $0.delegate as? MobileSidebarHomeController }
            .first)
      }
      try await window.activate("phone-sidebar-projects")
      await window.settle()
      #expect(workspace.section == .projects)
      #expect(window.labels.contains("Roadmap"))
      try await window.activate("phone-sidebar-back")
      await window.settle()
      let list = try home()
      #expect(list.tableView.numberOfRows(inSection: 1) == 2)
      let recent = SessionSummary(id: "recent", title: "Newest", updatedAt: 30)
      workspace.state.list.sessions.append(recent)
      await window.settle()
      #expect(try home() === list)
      #expect(list.tableView.numberOfRows(inSection: 1) == 3)
      try await window.activate("session-row-recent")
      #expect(workspace.selection == .session(recent.id))
      workspace.state.list.sessions[2].title = "Updated title"
      await window.settle()
      #expect(
        window.views(MobileSessionFaceView.self).contains { $0.title.text == "Updated title" })
      let inbox = try #require(
        list.tableView.visibleCells.first { $0.accessibilityIdentifier == "sidebar-inbox" })
      workspace.inbox = .init(inbox: 4, inboxIsAtLeast: true)
      await window.settle()
      #expect((inbox.contentConfiguration as? UIListContentConfiguration)?.secondaryText == "4+")
      try await window.activate("sidebar-inbox")
      #expect(workspace.selection == .inbox)
      try await window.activate("phone-sidebar-all-sessions")
      await window.settle()
      #expect(workspace.section == .allSessions)
      #expect(workspace.selection == .inbox)
    }
  }

  extension MobileSidebarHomeTests {
    @Test("Reusing a project with the same identifier on a different account retires its actions")
    func projectActions() throws {
      let cell = MobileProjectHeaderCell(style: .default, reuseIdentifier: "project")
      let window = try InProcessWindow(view: cell)
      defer { window.close() }
      let project = SessionProject(id: "design", name: "Design", sessionIds: [])
      var created: [String] = []
      func show(_ account: String) throws -> UIAccessibilityCustomAction {
        var actions = SidebarActions(sessions: .init())
        actions.newSessionInProject = { _ in created.append(account) }
        let header = SidebarProjectSource(
          project: project, expanded: false, composing: false, opensBoard: true, memberCount: 0,
          pages: .init(
            visibleCount: 0, hasMore: false, isLoading: false, isLoaded: false,
            showMore: {}, load: nil),
          marker: nil,
          menu: .init(
            project: project, projects: [project], sort: .recent, actions: actions,
            rename: {}, confirmDelete: {}), toggle: {}, drop: { _ in false })
        cell.show(header, account: account, environment: .init())
        return try #require(
          window.views(UIButton.self).first {
            $0.accessibilityIdentifier == "sidebar-project-design"
          }?.accessibilityCustomActions?.first)
      }
      let old = try show("first")
      cell.showHoverActions(true)
      let oldButton = try #require(
        window.views(UIButton.self).first {
          $0.accessibilityIdentifier == "project-new-session"
        })
      oldButton.sendActions(for: .primaryActionTriggered)
      let current = try show("second")
      #expect(oldButton.window == nil)
      oldButton.sendActions(for: .primaryActionTriggered)
      #expect(old.actionHandler?(old) == false)
      #expect(current.actionHandler?(current) == true)
      cell.prepareForReuse()
      #expect(current.actionHandler?(current) == false)
      #expect(created == ["first", "second"])
    }

    @Test("Recent session actions and inline edits stay in their account")
    func recentRename() async throws {
      let cell = MobileRecentSessionCell(style: .default, reuseIdentifier: "recent")
      let window = try InProcessWindow(view: cell)
      defer { window.close() }
      let session = SessionSummary(id: "shared-id", title: "Original")
      var saves: [String] = []
      func show(_ account: String) {
        var state = SidebarSamples.empty
        state.list.sessions = [session]
        state.disclosureAccount = account
        let actions = SessionListActions(
          rename: { _, title in saves.append(account + "/" + title) },
          setUnread: { _, _ in saves.append("mark") })
        let sidebar = SidebarView(
          state: state, selection: .constant(nil), searchText: .constant(""),
          actions: .init(sessions: actions))
        cell.begin(.session(session.id))
        cell.show(
          sidebar.tableSession(
            session, place: .init(family: .standalone, target: nil, detail: nil)),
          environment: .init())
      }
      show("one")
      await window.settle()
      let face = try #require(window.views(MobileSessionFaceView.self).first)
      let swipe = try #require(cell.swipeActions(leading: true)?.actions.first)
      cell.startEditing()
      let old = try #require(face.titleEditor)
      old.text = "Private draft"
      show("one")
      #expect(face.titleEditor === old && cell.menuConfiguration() == nil)
      #expect(old.frame == face.title.frame && old.frame.width > 0)
      show("two")
      cell.textFieldDidEndEditing(old)
      swipe.handler(swipe, cell) { success in #expect(!success) }
      #expect(saves.isEmpty && face.titleEditor == nil)
      cell.startEditing()
      let current = try #require(face.titleEditor)
      #expect(current.text == "Original")
      current.text = "  Updated  "
      cell.textFieldDidEndEditing(current)
      cell.prepareForReuse()
      #expect(saves == ["two/Updated"])
      #expect(!face.title.isHidden && cell.isAccessibilityElement)
    }
  }
#endif
