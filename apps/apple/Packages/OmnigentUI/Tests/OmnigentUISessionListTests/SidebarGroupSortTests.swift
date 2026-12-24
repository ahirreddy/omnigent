import enum OmnigentCoreFFI.AttentionState
import enum OmnigentCoreFFI.SessionFilter
import enum OmnigentCoreFFI.SessionListStatus
import struct OmnigentCoreFFI.SessionFamily
import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("Sidebar grouping")
struct SidebarSectionsTests {
  @Test("Recents take the latest root conversations across projects and pins")
  func recents() {
    var archived = SessionSummary(id: "archived", title: "Archived", updatedAt: 1200)
    archived.isArchived = true
    var run = SessionSummary(id: "run", title: "Scheduled run", updatedAt: 1100)
    run.isAutomationRun = true
    let draft = SessionSummary(id: "draft", title: "Draft", updatedAt: 850)
    let pin = SessionSummary(id: "pin", title: "Pinned", updatedAt: 800, isPinned: true)
    let oldPin = SessionSummary(id: "old-pin", title: "Older pin", updatedAt: 10, isPinned: true)
    var state = FamilyFixture.state([oldPin, pin, archived, run, draft] + FamilyFixture.sessions)
    state.nestedDrafts[draft.id] = FamilyFixture.coordinator.id
    state.projects = [
      SessionProject(id: "project", name: "Project", sessionIds: [FamilyFixture.solo.id])
    ]
    #expect(SidebarSections.recents(state).map(\.id) == ["pin", "solo", "coord", "old-pin"])
    #expect(SidebarSections.recents(state, limit: 2).map(\.id) == ["pin", "solo"])
  }

  @Test("status grouping keeps Pinned on top, uses the web's buckets, and keeps Working")
  func statusSections() {
    var state = PreviewData.sidebar
    state.display.groupBy = .status
    let sections = SidebarSections.sections(state)
    #expect(
      sections.map(\.title) == ["Pinned", "Needs attention", "Unread", "Working", "Done"])
    let ids = Dictionary(uniqueKeysWithValues: sections.map { ($0.title, $0.sessions.map(\.id)) })
    #expect(ids["Pinned"] == ["sess_p1"])
    #expect(ids["Needs attention"] == ["sess_a2", "sess_a3"])
    #expect(ids["Unread"] == ["sess_y1"])
    #expect(sections[1].showsDisplayMenu)

    state.list.sessions = state.list.sessions.filter { $0.attention != .working }
    #expect(
      SidebarSections.sections(state).first { $0.title == "Working" }?.sessions.isEmpty == true)
  }

  @Test("date and harness grouping use the web's titles and local midnight buckets")
  func dateAndHarnessSections() throws {
    var state = PreviewData.sidebar
    state.display.groupBy = .updated
    #expect(
      SidebarSections.sections(state).map(\.title) == [
        "Pinned", "Updated today", "Updated yesterday", "Updated in the last 7 days",
        "Updated in the last 30 days", "Updated earlier",
      ])
    state.display.groupBy = .harness
    let harness = SidebarSections.sections(state).dropFirst().map(\.title)
    #expect(harness == harness.sorted { $0.localizedCompare($1) == .orderedAscending })

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let now = try #require(
      calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 9)))
    let daysAgo = { (days: Int) in
      calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
    }
    let bucket = SidebarSections.DateBuckets(now: now, calendar: calendar).bucket(for:)
    #expect(bucket(daysAgo(0)) == "today")
    #expect(bucket(daysAgo(0).addingTimeInterval(-1)) == "yesterday")
    #expect(bucket(daysAgo(7)) == "in the last 7 days")
    #expect(bucket(daysAgo(8)) == "in the last 30 days")
    #expect(bucket(daysAgo(30)) == "in the last 30 days")
    #expect(bucket(daysAgo(30).addingTimeInterval(-1)) == "earlier")
  }
}

@MainActor
private enum SortFixture {
  static let work = SessionProject(id: "work", name: "Work", sessionIds: ["w3", "w2", "w1"])
  static let home = SessionProject(id: "home", name: "Home", sessionIds: ["h2", "h1"])

  static func session(_ id: String, _ title: String, updated: Int64, pinned: Bool = false)
    -> SessionSummary
  {
    SessionSummary(id: id, title: title, updatedAt: updated, isPinned: pinned)
  }

  static var state: SidebarViewState {
    var state = SidebarViewState(
      list: SessionListViewState(sessions: [
        session("p1", "Zebra", updated: 10, pinned: true),
        session("p2", "apple", updated: 30, pinned: true),
        session("p3", "Mango", updated: 20, pinned: true),
        session("w3", "Charlie", updated: 9), session("w2", "alpha", updated: 8),
        session("h2", "Kiwi", updated: 7), session("w1", "Bravo", updated: 6),
        session("h1", "Fig", updated: 5),
      ]))
    state.projects = [work, home]
    state.rowInfo = [
      "p1": SessionRowInfo(createdAt: 300), "p2": SessionRowInfo(createdAt: 100),
      "p3": SessionRowInfo(createdAt: 200), "w1": SessionRowInfo(createdAt: 900),
      "w2": SessionRowInfo(createdAt: 100),
    ]
    return state
  }

  static func ids(_ group: SessionGroup, _ state: SidebarViewState) -> [String] {
    SidebarSections.rows(of: group, in: state).map(\.id)
  }
}

@Suite("Sidebar group sort: each group's order")
@MainActor
struct SidebarGroupSortTests {
  private let workGroup = SessionGroup.project("work")
  private let homeGroup = SessionGroup.project("home")

  @Test("Until a sort is chosen, Pinned keeps the pin order and a project lists recent first")
  func defaults() {
    var state = SortFixture.state
    #expect(state.sort(of: .pinned) == .custom)
    #expect(state.sort(of: workGroup) == .recent)
    #expect(SortFixture.ids(.pinned, state) == ["p1", "p2", "p3"])
    #expect(SortFixture.ids(workGroup, state) == ["w3", "w2", "w1"])
    #expect(SortFixture.ids(.project("gone"), state).isEmpty)

    state.display.sortBy = .created
    #expect(state.sort(of: .pinned) == .created)
    #expect(state.sort(of: workGroup) == .recent)
    #expect(SortFixture.ids(.pinned, state) == ["p1", "p3", "p2"])
    #expect(SortFixture.ids(workGroup, state) == ["w3", "w2", "w1"])

    state.groupSorts.chosen[SessionGroup.pinned.key] = .custom
    #expect(SortFixture.ids(.pinned, state) == ["p1", "p2", "p3"])
  }

  @Test("Recent activity, Name and Date created each order a group their own way")
  func eachSort() {
    var state = SortFixture.state
    let pinned: [SessionGroupSort: [String]] = [
      .recent: ["p2", "p3", "p1"], .name: ["p2", "p3", "p1"], .created: ["p1", "p3", "p2"],
    ]
    let work: [SessionGroupSort: [String]] = [
      .recent: ["w3", "w2", "w1"], .name: ["w2", "w1", "w3"], .created: ["w1", "w2", "w3"],
    ]
    for sort in [SessionGroupSort.recent, .name, .created] {
      state.groupSorts.chosen = [SessionGroup.pinned.key: sort, workGroup.key: sort]
      #expect(SortFixture.ids(.pinned, state) == pinned[sort], "\(sort)")
      #expect(SortFixture.ids(workGroup, state) == work[sort], "\(sort)")
      #expect(SortFixture.ids(homeGroup, state) == ["h2", "h1"])
    }
  }

  @Test("Equal names and dates keep the order the list gave")
  func tiesAreStable() {
    let sessions = ["b", "a", "c"].map { SessionSummary(id: $0, title: "Same", updatedAt: 5) }
    for sort in [SessionGroupSort.recent, .name, .created] {
      let ordered = sort.ordered(sessions, createdAt: { _ in 1 }, custom: [])
      #expect(ordered.map(\.id) == ["b", "a", "c"], "\(sort)")
    }
  }

  @Test("Custom shows the remembered order, new sessions first and gone ones nowhere")
  func customOrder() {
    var state = SortFixture.state
    state.groupSorts.chosen[workGroup.key] = .custom
    #expect(SortFixture.ids(workGroup, state) == ["w3", "w2", "w1"])

    state.groupSorts.customOrder[workGroup.key] = ["w1", "left", "w3"]
    #expect(SortFixture.ids(workGroup, state) == ["w2", "w1", "w3"])

    state.groupSorts.customOrder[workGroup.key] = ["w1"]
    #expect(SortFixture.ids(workGroup, state) == ["w3", "w2", "w1"])

    state.groupSorts.chosen[SessionGroup.pinned.key] = .custom
    state.groupSorts.customOrder[SessionGroup.pinned.key] = ["p3", "p2", "p1"]
    #expect(SortFixture.ids(.pinned, state) == ["p1", "p2", "p3"])
  }

  @Test("One group's sort leaves every other group as it was")
  func groupsAreIndependent() {
    var state = SortFixture.state
    state.groupSorts.chosen = [workGroup.key: .name, SessionGroup.pinned.key: .recent]
    state.groupSorts.customOrder[homeGroup.key] = ["h1", "h2"]
    #expect(SortFixture.ids(.pinned, state) == ["p2", "p3", "p1"])
    #expect(SortFixture.ids(workGroup, state) == ["w2", "w1", "w3"])
    #expect(SortFixture.ids(homeGroup, state) == ["h2", "h1"])
    state.groupSorts.chosen[homeGroup.key] = .custom
    #expect(SortFixture.ids(homeGroup, state) == ["h1", "h2"])
  }

  @Test("The sections, keyboard order and pinned shortcuts follow each group's sort")
  func navigationFollows() {
    var state = SortFixture.state
    state.groupSorts.chosen = [SessionGroup.pinned.key: .name, workGroup.key: .name]
    let pinned = SidebarSections.sections(state).first(where: \.isPinned)
    #expect(pinned?.sessions.map(\.id) == ["p2", "p3", "p1"])
    #expect(SidebarNavigationOrder.groupIDs(.pinned, in: state) == ["p2", "p3", "p1"])
    let order = SidebarNavigationOrder.sessionIDs(
      state, collapsed: [], expandedProjects: ["work"], shownInProject: ["work": 10])
    #expect(order == ["p2", "p3", "p1", "w2", "w1", "w3"])

    state.display.groupBy = .status
    let grouped = SidebarSections.sections(state).first(where: \.isPinned)
    #expect(grouped?.sessions.map(\.id) == ["p2", "p3", "p1"])
  }

  @Test("Arrangement, row-following and menu choices reflect group sorts")
  func arrangementAndChoices() {
    var state = SortFixture.state
    var sorted = state
    sorted.groupSorts.chosen[workGroup.key] = .name
    #expect(SidebarArrangement(sorted) != SidebarArrangement(state))
    #expect(SessionGroupSorts(chosen: [workGroup.key: .name]).followsRows)
    #expect(!SessionGroupSorts(chosen: [workGroup.key: .recent]).followsRows)

    state.groupSorts.chosen[homeGroup.key] = .name
    let choices = GroupSortChoice.choices(state)
    #expect(choices.map(\.id) == [.pinned, workGroup, homeGroup])
    #expect(choices.map(\.sort) == [.custom, .recent, .name])
    state.list.sessions.removeAll(where: \.isPinned)
    #expect(GroupSortChoice.choices(state).map(\.id) == [workGroup, homeGroup])
  }
}

@Suite("Sidebar group sort: choosing, reordering and forgetting")
@MainActor
struct SidebarGroupSortEditTests {
  private let work = SessionGroup.project("work")

  private func state(_ edit: (inout SidebarViewState) -> Void = { _ in }) -> SidebarViewState {
    var state = SidebarViewState(
      list: SessionListViewState(sessions: [SessionSummary(id: "a", title: "A")]))
    state.projects = [SessionProject(id: "work", name: "Work", sessionIds: ["a"])]
    state.projectSort = .manual
    state.paging.loadedProjects = ["work"]
    edit(&state)
    return state
  }

  @Test("Choosing Custom remembers the order; reordering switches to Custom and merges hidden rows")
  func choosingAndReordering() {
    var sorts = SessionGroupSorts()
    sorts.choose(.name, for: work, shown: ["a", "b"])
    #expect(sorts.chosen == [work.key: .name] && sorts.customOrder.isEmpty)

    sorts.choose(.custom, for: work, shown: ["b", "a"])
    #expect(sorts.customOrder == [work.key: ["b", "a"]])
    sorts.choose(.recent, for: work, shown: ["a", "b"])
    sorts.choose(.custom, for: work, shown: ["a", "b"])
    #expect(sorts.customOrder == [work.key: ["b", "a"]])

    sorts.reorder(work, shown: ["b", "c", "a"])
    #expect(sorts.chosen[work.key] == .custom && sorts.customOrder[work.key] == ["b", "c", "a"])
    sorts.reorder(.pinned, shown: ["p2", "p1"])
    #expect(sorts.chosen[SessionGroup.pinned.key] == .custom)
    #expect(sorts.customOrder[SessionGroup.pinned.key] == nil)

    #expect(SessionGroupSorts.merged(stored: ["a", "b", "c", "d"], shown: ["c", "a"]) == ["c", "d", "a", "b"])
    #expect(SessionGroupSorts.merged(stored: ["hidden", "a", "b"], shown: ["b", "a"]) == ["hidden", "b", "a"])
  }

  @Test("Pruning forgets removed sessions only when a project's full list is visible")
  func pruningFromTheSidebar() {
    let saved = SessionGroupSorts(
      chosen: [work.key: .custom, SessionGroup.project("deleted").key: .name],
      customOrder: [work.key: ["left", "a"]])
    var sorts = saved
    sorts.prune(to: state(), isSearching: false)
    #expect(sorts == SessionGroupSorts(chosen: [work.key: .custom], customOrder: [work.key: ["a"]]))

    let keepsSessions: [(String, (inout SidebarViewState) -> Void)] = [
      ("a quick filter", { $0.quickFilter = .running }),
      ("the archived list", { $0.display.show = .archived }),
      ("a folder not read yet", { $0.paging.loadedProjects = [] }),
      ("a folder with more pages", { $0.paging.projectsWithMore = ["work"] }),
    ]
    for (reason, edit) in keepsSessions {
      sorts = saved
      sorts.prune(to: state(edit), isSearching: false)
      #expect(sorts.customOrder == saved.customOrder, "\(reason)")
      #expect(sorts.chosen == [work.key: .custom], "\(reason)")
    }
    sorts = saved
    sorts.prune(to: state(), isSearching: true)
    #expect(sorts.customOrder == saved.customOrder)
  }

  @Test("Sorts round-trip through Codable and row moves compute new orders")
  func codableAndMoves() throws {
    let sorts = SessionGroupSorts(
      chosen: [work.key: .custom, SessionGroup.pinned.key: .name],
      customOrder: [work.key: ["b", "a"]])
    let data = try JSONEncoder().encode(sorts)
    #expect(try JSONDecoder().decode(SessionGroupSorts.self, from: data) == sorts)

    let rows = ["a", "b", "c"].map { SessionSummary(id: $0, title: $0) }
    #expect(rows.moved("c", .upOne).map(\.id) == ["a", "c", "b"])
    #expect(rows.moved("a", .bottom).map(\.id) == ["b", "c", "a"])
    #expect(rows.moved("a", .upOne).isEmpty)
    #expect(rows.reordered(moving: "a", onto: "c").map(\.id) == ["b", "c", "a"])
  }
}

#if os(macOS)
  @MainActor
  private enum GroupSortFixture {
    static let work = SessionProject(id: "work", name: "Work", sessionIds: ["w1", "w2", "w3"])
    static let home = SessionProject(id: "home", name: "Home", sessionIds: ["h1"])

    static var state: SidebarViewState {
      let pins = [("p1", "Cherry"), ("p2", "Apple"), ("p3", "Banana")].map {
        SessionSummary(id: $0.0, title: $0.1, isPinned: true)
      }
      let rest = [("w1", "Walnut"), ("w2", "Almond"), ("w3", "Pecan"), ("h1", "Hazel")].map {
        SessionSummary(id: $0.0, title: $0.1)
      }
      let loose = SessionSummary(id: "loose", title: "Loose")
      var state = SidebarViewState(list: SessionListViewState(sessions: pins + rest + [loose]))
      state.projects = [work, home]
      return state
    }

    static func openSpy(_ edit: (inout SidebarViewState) -> Void = { _ in }) -> SidebarSpy {
      var state = state
      edit(&state)
      let spy = SidebarSpy(state)
      UserDefaults.standard.set("work", forKey: SidebarNavigationOrder.expandedProjectsKey)
      return spy
    }
    static let pinnedHeader = 5
    static let firstPin = 6
    static let workFolder = 10
    static let firstWorkRow = 11
    static let looseRow = 16
  }

  @Suite("Sidebar group sort: drops and menus", .serialized)
  @MainActor
  struct SidebarGroupSortViewTests {
    private let work = GroupSortFixture.work

    private func handler(
      _ spy: SidebarSpy, actions: SidebarActions? = nil,
      edit: (inout SidebarViewState) -> Void = { _ in }
    ) -> SidebarDropHandler {
      var state = spy.state
      edit(&state)
      return SidebarDropHandler(state: state, actions: actions ?? spy.actions)
    }

    private func sidebar(_ spy: SidebarSpy) -> OffscreenWindow<NSView> {
      OffscreenWindow(SidebarHarness(spy: spy), width: 320, height: 900)
    }

    private func asked(_ spy: SidebarSpy) -> [String] {
      spy.calls.filter { !$0.hasPrefix("load project") }
    }

    private func pinnedSortButton(in screen: OffscreenWindow<NSView>)
      -> MacSidebarHeadingButton?
    {
      screen.allViews.compactMap { $0 as? MacSidebarHeadingButton }.first {
        $0.accessibilityIdentifier() == "sidebar-sort-pinned"
          && screen.list?.row(for: $0) == GroupSortFixture.pinnedHeader
      }
    }

    @Test("Drops reorder within a pin or project group, and cross-group drops pin or move")
    func dropHandler() throws {
      let spy = SidebarSpy(GroupSortFixture.state)
      #expect(handler(spy).drop(.session("p3"), on: .pinSlot("p1")))
      #expect(handler(spy).drop(.session("w3"), on: .projectSlot(work, "w1")))
      #expect(!handler(spy).drop(.session("w1"), on: .projectSlot(work, "w1")))
      #expect(handler(spy).drop(.session("loose"), on: .pinSlot("p2")))
      #expect(handler(spy).drop(.session("h1"), on: .projectSlot(work, "w1")))
      #expect(
        spy.calls == [
          "order pinned p3,p1,p2", "order project:work w3,w1,w2",
          "drop loose pin(slotOf: Optional(\"p2\"))",
          "drop h1 \(SidebarDropAction.move(to: work, unpin: false))",
        ])

      let move = try #require(handler(spy).move(in: .project("work")))
      #expect(move.rows().map(\.id) == ["w1", "w2", "w3"])
      #expect(handler(spy).move(in: .project("home")) == nil)
    }

    @Test("The Pinned header's menu checks the sort in effect and hides while selecting")
    func pinnedHeaderMenu() throws {
      let spy = GroupSortFixture.openSpy()
      let screen = sidebar(spy)
      defer { screen.close() }
      let menu = try screen.openMenu(try #require(pinnedSortButton(in: screen)))
      for sort in SessionGroupSort.allCases {
        #expect(menu.item(named: sort.title)?.state == (sort == .custom ? .on : .off))
      }
      try screen.choose(SessionGroupSort.name.title, in: menu)
      #expect(asked(spy) == ["sort pinned name"])

      try screen.clickListElement("toggle-selection-mode")
      #expect(pinnedSortButton(in: screen) == nil)
    }

    @Test("Project sort menu and row Reorder menu dispatch group sort and reorder actions")
    func projectAndRowReorderMenus() throws {
      let spy = GroupSortFixture.openSpy {
        $0.groupSorts.chosen[SessionGroup.project("home").key] = .name
      }
      let screen = sidebar(spy)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: GroupSortFixture.workFolder))
      let sorts = try #require(menu.item(named: "Sort sessions by")?.submenu)
      #expect(sorts.item(named: SessionGroupSort.recent.title)?.state == .on)
      try screen.choose(SessionGroupSort.custom.title, in: sorts)
      #expect(asked(spy) == ["sort project:work custom"])

      spy.calls = []
      let pinMenu = try #require(try screen.menu(ofRow: GroupSortFixture.firstPin))
      let reorder = try #require(pinMenu.item(named: "Reorder")?.submenu)
      pinMenu.update()
      reorder.update()
      #expect(reorder.item(named: ProjectMove.upOne.title)?.isEnabled == false)
      try screen.choose(ProjectMove.downOne.title, in: reorder)
      #expect(asked(spy) == ["order pinned p2,p1,p3"])

      let loose = try #require(try screen.menu(ofRow: GroupSortFixture.looseRow))
      #expect(loose.item(named: "Reorder") == nil)
    }

    @Test("Rows display in each group's order and dragging within a group saves the new order")
    func rowsAndDragOrder() async throws {
      let spy = GroupSortFixture.openSpy {
        $0.groupSorts = SessionGroupSorts(
          chosen: [SessionGroup.pinned.key: .name, SessionGroup.project("work").key: .custom],
          customOrder: [SessionGroup.project("work").key: ["w3", "w1", "w2"]])
      }
      let screen = sidebar(spy)
      defer { screen.close() }
      let titles = ["Cherry", "Apple", "Banana", "Walnut", "Almond", "Pecan"]
      let rows = [6, 7, 8, 11, 12, 13]
      let list = try #require(screen.list)
      let shown = {
        try rows.map { row in
          let view = try #require(list.rowView(atRow: row, makeIfNecessary: false))
          return try screen.shownText(under: view).first(where: titles.contains)
        }
      }
      #expect(try shown() == ["Apple", "Banana", "Cherry", "Pecan", "Walnut", "Almond"])

      spy.state.groupSorts.chosen = [SessionGroup.project("work").key: .name]
      screen.settle()
      #expect(try shown() == ["Cherry", "Apple", "Banana", "Almond", "Pecan", "Walnut"])

      let dragSpy = GroupSortFixture.openSpy()
      let dragScreen = sidebar(dragSpy)
      defer { dragScreen.close() }
      try await dragScreen.drop(
        SidebarDragItem.session("p3").payload,
        at: try dragScreen.center(ofRow: GroupSortFixture.firstPin))
      try await dragScreen.drop(
        SidebarDragItem.session("w2").payload,
        at: try dragScreen.center(ofRow: GroupSortFixture.firstWorkRow))
      #expect(asked(dragSpy) == ["order pinned p3,p1,p2", "order project:work w2,w1,w3"])
    }
  }
#endif

@Suite("Sidebar selection, drag-and-drop and navigation")
struct SidebarInteractionTests {
  private let order = ["a", "b", "c", "d", "e"]

  @Test("Clicks toggle rows; Shift-click checks the range from the last toggled row")
  func bulkSelection() {
    var selection = SidebarBulkSelection()
    selection.begin()
    selection.toggle("b", extending: false, order: order)
    selection.toggle("d", extending: true, order: order)
    #expect(selection.ids == ["b", "c", "d"])
    selection.toggle("a", extending: true, order: order)
    #expect(selection.ids == ["a", "b", "c", "d"])
    selection.toggle("c", extending: false, order: order)
    #expect(selection.ids == ["a", "b", "d"] && selection.anchor == "c")
    selection.clear()
    #expect(selection.isActive && selection.ids.isEmpty && selection.anchor == nil)
    selection.end()
    #expect(!selection.isActive)
  }

  @Test("Drops resolve for projects, pins, shared sessions and project reordering")
  func dropAndProjectReorder() {
    let alpha = SessionProject(id: "p1", name: "Alpha", sessionIds: ["filed"], projectID: "p1")
    let beta = SessionProject(id: "p2", name: "Beta", sessionIds: [], projectID: "p2")
    let loose = SessionSummary(id: "loose", title: "Loose")
    let pinned = SessionSummary(id: "pin", title: "Pin", isPinned: true)
    let filed = SessionSummary(id: "filed", title: "Filed")
    func resolve(
      _ session: SessionSummary, in project: SessionProject? = nil, shared: Bool = false,
      on target: SidebarDropTarget
    ) -> SidebarDropAction {
      .resolve(session: session, project: project, isShared: shared, target: target)
    }
    #expect(resolve(loose, on: .project(alpha)) == .move(to: alpha, unpin: false))
    #expect(resolve(filed, in: alpha, on: .project(alpha)) == .none)
    #expect(resolve(filed, in: alpha, on: .project(beta)) == .move(to: beta, unpin: false))
    #expect(resolve(pinned, on: .project(alpha)) == .move(to: alpha, unpin: true))
    #expect(resolve(loose, shared: true, on: .project(alpha)) == .none)
    #expect(resolve(loose, on: .pinned) == .pin(slotOf: nil))
    #expect(resolve(pinned, on: .pinned) == .none)
    #expect(resolve(filed, in: alpha, on: .sessions) == .ungroup(unpin: false))
    #expect(resolve(pinned, on: .sessions) == .unpin)

    #expect(SidebarDragItem(payload: SidebarDragItem.session("s1").payload) == .session("s1"))
    #expect(SidebarDragItem(payload: SidebarDragItem.project("p1").payload) == .project("p1"))
    #expect(SidebarDragItem(payload: "plain text") == nil)

    let projects = ["a", "b", "c"].map { SessionProject(id: $0, name: $0, sessionIds: []) }
    #expect(SessionProject.reordered(projects, moving: "c", onto: "a").map(\.id) == ["c", "a", "b"])
    #expect(SessionProject.moved(projects, id: "b", .upOne).map(\.id) == ["b", "a", "c"])
    #expect(SessionProject.moved(projects, id: "a", .bottom).map(\.id) == ["b", "c", "a"])
    #expect(SessionProject.moved(projects, id: "a", .upOne).isEmpty)
  }

  @Test("Keyboard navigation skips collapsed sections and wraps at ends; held order keeps row places")
  func navigationAndHeldOrder() {
    #expect(SidebarNavigationOrder.step(from: "e", by: 1, in: order) == "a")
    #expect(SidebarNavigationOrder.step(from: "a", by: -1, in: order) == "e")
    #expect(SidebarNavigationOrder.step(from: nil, by: 1, in: order) == "a")
    #expect(SidebarNavigationOrder.step(from: "a", by: 1, in: ["a"]) == nil)

    let state = PreviewData.sidebar
    let all = SidebarNavigationOrder.sessionIDs(
      state, collapsed: [], expandedProjects: ["proj_gitspoke"])
    #expect(all.first == "sess_p1" && all.contains("sess_a2") && !all.contains("sess_w1"))
    let collapsed = SidebarNavigationOrder.sessionIDs(
      state, collapsed: ["Pinned", "Shared"], expandedProjects: [])
    #expect(!collapsed.contains("sess_p1") && !collapsed.contains("sess_a4"))

    let sessions = ["p", "a", "b", "c"].map {
      SessionSummary(id: $0, title: $0, isPinned: $0 == "p")
    }
    let live = [
      sessions[0], SessionSummary(id: "n", title: "n"), sessions[3], sessions[1], sessions[2],
    ]
    #expect(
      SidebarBehavior.holding(live, order: ["p": 0, "a": 1, "b": 2, "c": 3]).map(\.id)
        == ["p", "n", "a", "b", "c"])
  }

  @Test("Collapsed headers and activity markers pick the strongest hidden state")
  func markers() {
    let state = SidebarViewState(list: PreviewData.sessionList, rowInfo: PreviewData.rowInfo)
    let rows = state.list.sessions.map(state.rowContent)
    #expect(SidebarMarker.strongest(rows) == .needsYou(requests: 2))
    let quiet = rows.filter { $0.session.attention != .needsYou }
    #expect(SidebarMarker.strongest(quiet) == .working)
    #expect(SidebarMarker.activity(.working, backgroundOnly: true, unread: true, requests: 0) == .unread)
    #expect(SidebarMarker.activity(.failed, backgroundOnly: true, unread: true, requests: 0) == .failed)
  }
}

@Suite("Sidebar inline rename")
struct SidebarInlineEditTests {
  private func session(_ title: String) -> SessionSummary {
    var session = PreviewData.sessions[0]
    session.title = title
    return session
  }

  @Test func savesATrimmedNewTitleOnceAndRejectsInvalidTitles() {
    var edit = SidebarInlineEdit()
    edit.begin(session("Old"))
    edit.text = "  New  "
    #expect(edit.finish()?.title == "New")
    #expect(edit.session == nil && edit.finish() == nil)

    for text in ["   ", "Old", String(repeating: "x", count: SessionDialogs.maxTitleLength + 1)] {
      edit.begin(session("Old"))
      edit.text = text
      #expect(edit.finish() == nil && edit.session == nil)
    }
  }

  @MainActor @Test func delayedFieldEventsLeaveTheNextEditAlone() {
    var edit = SidebarInlineEdit()
    edit.begin(SessionSummary(id: "first", title: "First"))
    let first = SidebarInlineEdit.field(NativeValue(get: { edit }, set: { edit = $0 }), rename: nil)
    edit.begin(SessionSummary(id: "second", title: "Second"))
    first.text.wrappedValue = "Late"
    first.commit()
    first.cancel()
    #expect(edit.session?.id == "second" && edit.text == "Second")
  }
}
