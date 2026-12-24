import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import enum OmnigentCoreFFI.AttentionState
  import enum OmnigentCoreFFI.SessionFilter
  import enum OmnigentCoreFFI.SessionListStatus
  import struct OmnigentCoreFFI.SessionFamily
  import AppKit
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUITestSupport
#endif

@Suite("Sidebar paging")
@MainActor
struct SidebarPagingTests {
  private let size = ProjectFolderPaging.pageSize

  @Test("a folder lists pages up to its members, never hides the open session, and remembers Show All")
  func pagingAndShowAll() throws {
    let count = size * 4
    #expect(ProjectFolderPaging.visibleCount(count: count, shown: 0, selectedIndex: nil) == size)
    #expect(
      ProjectFolderPaging.visibleCount(count: count, shown: size * 2, selectedIndex: nil)
        == size * 2)
    #expect(
      ProjectFolderPaging.visibleCount(
        count: 500, shown: ProjectFolderPaging.all, selectedIndex: nil) == 500)
    #expect(ProjectFolderPaging.visibleCount(count: count, shown: 0, selectedIndex: size) == size * 2)
    #expect(
      ProjectFolderPaging.visibleCount(count: count, shown: 0, selectedIndex: size * 2 + 3)
        == size * 3)

    let suite = "show-all-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    ProjectShowAll.set("work", true, in: defaults)
    ProjectShowAll.set("home", true, in: defaults)
    ProjectShowAll.set("home", false, in: defaults)
    #expect(ProjectShowAll.shows("work", in: defaults) && !ProjectShowAll.shows("home", in: defaults))
    #expect(ProjectShowAll.shown("work", in: defaults) == ProjectFolderPaging.all)

    let budget = SidebarAutoLoads()
    #expect((0..<4).map { _ in budget.take(in: "all") } == [true, true, true, false])
    #expect(budget.take(in: "mine"))
  }
}

struct ProjectRepositoryDraftTests {
  @Test("A new project starts from a repository on a sandbox always, on a host by choice")
  func projectSource() {
    let choices = [
      ProjectRunChoice(id: "mac", title: "Mac"),
      ProjectRunChoice(id: "__sandbox__:modal", title: "Modal Sandbox", isSandbox: true),
    ]
    var draft = ProjectRepositoryDraft()
    draft.targetID = "mac"
    #expect(!draft.startsFromRepository(choices))
    draft.fromRepository = true
    #expect(draft.startsFromRepository(choices))
    draft.fromRepository = false
    draft.targetID = "__sandbox__:modal"
    #expect(draft.startsFromRepository(choices))
  }
}

#if os(macOS)
  extension OffscreenWindow {
    fileprivate func projectButton(_ name: String) throws -> NSButton {
      try #require(
        allViews.compactMap { $0 as? NSButton }.first {
          !$0.isHiddenOrHasHiddenAncestor
            && ($0.accessibilityIdentifier() == name || $0.title == name
              || $0.accessibilityLabel() == name)
        })
    }
  }

  @Suite("Sidebar: project folders and paging", .serialized)
  @MainActor
  struct SessionListProjectTests {
    private let work = SessionProject(
      id: "p1", name: "Work", sessionIds: ["beta"], icon: "\u{1F680}")
    private let home = SessionProject(id: "p2", name: "Home", sessionIds: [])
    private let workRow = 8

    private func spy() -> SidebarSpy {
      var state = SidebarFixture.state
      state.projects = [work, home]
      state.projectSort = .alphabetical
      return SidebarSpy(state)
    }

    private func expanded() -> String? {
      UserDefaults.standard.string(forKey: SidebarNavigationOrder.expandedProjectsKey)
    }

    @Test("Folder menu toggles mute, runs actions, reorders projects and confirms deletion")
    func folderMenuAndActions() throws {
      let spy = spy()
      spy.state.projects[0].isMuted = false
      var actions = spy.actions
      actions.setProjectMuted = { project, value in spy.calls.append("mute \(project.id) \(value)") }
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions), width: 300, height: 800)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: workRow))
      try screen.choose("Mute project", in: menu)
      try screen.choose("New session", in: menu)
      try screen.choose("Project settings\u{2026}", in: menu)
      let move = try #require(menu.item(named: "Move")?.submenu)
      menu.update()
      move.update()
      #expect(move.item(named: ProjectMove.upOne.title)?.isEnabled == false)
      try screen.choose(ProjectMove.downOne.title, in: move)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.choose("Delete project\u{2026}", in: menu)
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try screen.choose("Delete project\u{2026}", in: menu)
      #expect(
        spy.calls == [
          "mute p1 true", "new in p1", "project settings p1", "reorder p2,p1",
          "delete project p1",
        ])
    }

    @Test("Expanding a folder reads its first page, remembers disclosure, and toggles on row click")
    func expandAndCollapse() async throws {
      let spy = spy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let rowsBefore = try #require(screen.list).numberOfRows
      try screen.clickListElement("sidebar-project-toggle-p1")
      #expect(MainLoop.settle(until: { screen.list?.numberOfRows == rowsBefore + 1 }))
      #expect(await screen.waitUntil { spy.calls == ["load project p1"] })
      #expect(expanded() == "p1")
      try screen.clickListElement("sidebar-project-toggle-p1")
      #expect(MainLoop.settle(until: { expanded()?.isEmpty == true }))

      let ids = (0..<3).map { "s\($0)" }
      var state = SidebarFixture.state
      state.list.sessions += ids.map { SessionSummary(id: $0, title: $0) }
      state.projects = [SessionProject(id: "big", name: "Big", sessionIds: ids)]
      state.paging.loadedProjects = ["big"]
      UserDefaults.standard.removeObject(forKey: SidebarNavigationOrder.expandedProjectsKey)
      let clickScreen = OffscreenWindow(
        SidebarHarness(spy: SidebarSpy(state)), width: 300, height: 900)
      defer { clickScreen.close() }
      let table = try #require(clickScreen.list)
      let closed = table.numberOfRows
      let folder = table.convert(table.rect(ofRow: 8), to: clickScreen.host)
      try clickScreen.click(CGPoint(x: folder.midX - 20, y: folder.midY))
      #expect(MainLoop.settle(until: { table.numberOfRows == closed + ids.count }))
    }

    @Test("Empty open folder transitions from loading to empty; Show more and Show All load pages")
    func emptyFolderAndPaging() async throws {
      let spy = spy()
      UserDefaults.standard.set("p2", forKey: SidebarNavigationOrder.expandedProjectsKey)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      await screen.settleTasks()
      #expect(spy.calls == ["load project p2"])
      #expect(screen.allViews.contains { $0 is NSProgressIndicator && !$0.isHiddenOrHasHiddenAncestor })
      spy.state.paging.loadedProjects = ["p2"]
      screen.settle()
      #expect(
        screen.allViews.contains {
          ($0 as? NSTextField)?.stringValue == "No sessions" && !$0.isHiddenOrHasHiddenAncestor
        })

      let size = ProjectFolderPaging.pageSize
      let ids = (0..<size + 2).map { "s\($0)" }
      var bigState = SidebarFixture.state
      bigState.list.sessions += ids.map { SessionSummary(id: $0, title: $0) }
      bigState.projects = [SessionProject(id: "big", name: "Big", sessionIds: ids)]
      bigState.paging.loadedProjects = ["big"]
      let bigSpy = SidebarSpy(bigState)
      UserDefaults.standard.set("big", forKey: SidebarNavigationOrder.expandedProjectsKey)
      let bigScreen = OffscreenWindow(SidebarHarness(spy: bigSpy), width: 300, height: 1_200)
      defer { bigScreen.close() }
      let table = try #require(bigScreen.list)
      let before = table.numberOfRows
      try bigScreen.clickListElement("project-show-more-big")
      #expect(await bigScreen.waitUntil { table.numberOfRows == before + 1 })
      #expect(bigSpy.calls == ["load project big"])

      defer { ProjectShowAll.set(work.id, false) }
      var calls: [Int] = []
      var loads = 0
      var paging = SidebarPaging()
      paging.projectsWithMore = [work.id]
      let sessions = (0..<size + 2).map { SessionSummary(id: "s\($0)", title: "S\($0)") }
      let pages = ProjectFolderPages(
        project: work, sessions: sessions, paging: paging, shown: nil, selection: nil,
        load: { _ in loads += 1 }, setShown: { calls.append($0) })
      pages.setShowsAll(true)
      #expect(calls == [ProjectFolderPaging.all] && loads == 1 && ProjectShowAll.shows(work.id))
      let kept = ProjectFolderPages(
        project: work, sessions: sessions, paging: paging, shown: nil, selection: nil,
        load: { _ in loads += 1 }, setShown: { calls.append($0) })
      #expect(kept.showsAll && kept.visibleCount == sessions.count)
    }

    @Test("Hovering a folder reveals New session and menu; open New session row leads the folder")
    func hoverAndComposingRow() throws {
      let spy = spy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let cell = try #require(
        screen.list?.view(atColumn: 0, row: workRow, makeIfNecessary: false)
          as? MacSidebarProjectCell)
      cell.mouseEntered(with: NSEvent())
      screen.settle()
      let buttons = cell.subviews.compactMap { $0 as? NSButton }.filter {
        !$0.isHiddenOrHasHiddenAncestor
      }
      let newSession = try #require(
        buttons.first { $0.accessibilityIdentifier() == "project-new-session" })
      try screen.click(newSession)
      #expect(spy.calls == ["new in p1"])

      spy.selection = .newSession
      spy.state.composingFolderID = "p1"
      let composing = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { composing.close() }
      #expect(composing.list?.selectedRow == workRow + 1)
    }
  }

  @MainActor
  @Observable
  private final class SettingsHost {
    var draft = ProjectSettingsDraft()
    var calls: [String] = []
  }

  @Suite("Session list: project settings", .serialized)
  @MainActor
  struct SessionListProjectSettingsTests {
    private func sheet(_ host: SettingsHost, _ state: ProjectSettingsViewState)
      -> OffscreenWindow<NSView>
    {
      let screen = OffscreenWindow(NSView(), width: 700, height: 700)
      let model = ProjectSettingsSheet(
        state: state, draft: NativeValue(get: { host.draft }, set: { host.draft = $0 }),
        actions: ProjectSettingsActions(
          save: { host.calls.append("save") }, cancel: { host.calls.append("cancel") }))
      let context = NativeViewContext(view: screen.host)
      let presented = context.presentSheet(
        "Project Settings", size: CGSize(width: 540, height: 620), showsDone: false
      ) { model.makeView(in: $0) }
      #expect(presented != nil)
      screen.settle()
      return screen
    }

    private var loaded: ProjectSettingsViewState {
      var state = ProjectSettingsViewState(projectName: "Work", phase: .loaded)
      state.hosts = [ProjectSettingsChoice(id: "mac", title: "My Mac")]
      state.agents = [ProjectSettingsChoice(id: "a", title: "Agent A")]
      state.models = [ProjectSettingsChoice(id: "m", title: "Model M")]
      state.efforts = [ProjectSettingsChoice(id: "high", title: "High")]
      return state
    }

    @Test("Loading, failed read and saving disable Save while keeping Cancel active")
    func loadingFailedAndSavingStates() throws {
      var saving = loaded
      saving.isSaving = true
      for state in [
        ProjectSettingsViewState(projectName: "Work", phase: .loading),
        ProjectSettingsViewState(projectName: "Work", phase: .failed("boom")),
        saving,
      ] {
        let host = SettingsHost()
        let screen = sheet(host, state)
        defer { screen.close() }
        #expect(try !screen.projectButton("project-settings-save").isEnabled)
        try screen.click(screen.projectButton("Cancel"))
        #expect(host.calls == ["cancel"])
      }

      var saveError = loaded
      saveError.saveError = "Couldn't save"
      let errorScreen = sheet(SettingsHost(), saveError)
      defer { errorScreen.close() }
      #expect(try errorScreen.shows("Couldn't save"))
    }

    @Test("Working directory field appears only when a folder host is selected")
    func workingDirectory() throws {
      var state = loaded
      let empty = sheet(SettingsHost(), state)
      defer { empty.close() }
      #expect(try empty.shows("Pick a host first"))

      state.hostTakesFolder = true
      let host = SettingsHost()
      let filling = sheet(host, state)
      defer { filling.close() }
      try filling.click(#require(filling.firstTextField))
      try filling.type("/repo")
      #expect(host.draft.workspace == "/repo")

      state.hostTakesFolder = false
      let chosen = SettingsHost()
      chosen.draft.hostID = "mac"
      let without = sheet(chosen, state)
      defer { without.close() }
      #expect(without.firstTextField == nil)
    }

    @Test("Host, agent, model and effort pickers store picks and respect disabled choices")
    func pickers() throws {
      let host = SettingsHost()
      var state = loaded
      state.showsModel = true
      state.showsEffort = true
      state.agents.append(
        ProjectSettingsChoice(id: "b", title: "Agent B (Needs sign-in)", isDisabled: true))
      let screen = sheet(host, state)
      defer { screen.close() }
      #expect(screen.pickers.count == 4)
      let hostMenu = try screen.openMenu(screen.pickers[0])
      #expect(hostMenu.titles == ["No default", "My Mac"])
      try screen.choose("My Mac", in: hostMenu)
      let agents = try screen.openMenu(screen.pickers[1])
      #expect(agents.item(named: "Agent B (Needs sign-in)")?.isEnabled == false)
      try screen.choose("Agent A", in: agents)
      try screen.pick("Model M", in: screen.pickers[2])
      try screen.pick("High", in: screen.pickers[3])
      #expect(
        host.draft.hostID == "mac" && host.draft.agentID == "a" && host.draft.model == "m"
          && host.draft.effort == "high")
    }

    @Test("Random worktree reveals base branch and Save/Cancel notify host")
    func worktreeAndSubmit() async throws {
      let host = SettingsHost()
      let screen = sheet(host, loaded)
      defer { screen.close() }
      #expect(screen.firstTextField == nil)
      try screen.click(screen.projectButton("project-settings-worktree"))
      await screen.settleTasks()
      #expect(host.draft.useWorktree)
      try screen.click(#require(screen.firstTextField))
      try screen.type("main")
      #expect(host.draft.baseBranch == "main")
      try screen.click(screen.projectButton("project-settings-save"))
      try screen.click(screen.projectButton("Cancel"))
      #expect(host.calls == ["save", "cancel"])
    }
  }
#endif
