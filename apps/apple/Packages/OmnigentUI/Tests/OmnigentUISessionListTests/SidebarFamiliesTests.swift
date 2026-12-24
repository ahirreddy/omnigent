import enum OmnigentCoreFFI.AttentionState
import enum OmnigentCoreFFI.SessionFilter
import enum OmnigentCoreFFI.SessionListStatus
import struct OmnigentCoreFFI.SessionFamily
import Foundation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("Sidebar families: order, pins and moves")
struct SidebarFamiliesTests {
  private let createdAt: (SessionSummary) -> Int64 = { FamilyFixture.created[$0.id] ?? 0 }
  private let ids = FamilyFixture.ids

  @Test("A family's head is its loaded representative, else oldest; family stands at best rank")
  func headAndPlacement() {
    let groups = SidebarFamilies.groups(FamilyFixture.sessions, createdAt: createdAt)
    #expect(ids(groups[FamilyFixture.familyID] ?? []) == ["coord", "impl", "review"])

    let family = SessionFamilyInfo(id: "src", representativeID: "gone")
    let members = ["zed", "src", "alpha", "late"].map {
      SessionSummary(id: $0, title: $0, family: family)
    }
    let created: [String: Int64] = ["zed": 10, "src": 10, "alpha": 10, "late": 5]
    #expect(ids(SidebarFamilies.groups(members) { created[$0.id] ?? 0 }["src"] ?? []) == [
      "late", "src", "alpha", "zed",
    ])

    #expect(
      ids(SidebarFamilies.ordered(FamilyFixture.sessions, createdAt: createdAt)) == [
        "coord", "impl", "review", "solo",
      ])
    let soloFirst = [
      FamilyFixture.solo, FamilyFixture.review, FamilyFixture.coordinator,
      FamilyFixture.implementation,
    ]
    #expect(
      ids(SidebarFamilies.ordered(soloFirst, createdAt: createdAt)) == [
        "solo", "coord", "impl", "review",
      ])
  }

  @Test("Collapsed families show head alone; pins follow representative and take one slot")
  func collapseAndPins() {
    let rows = SidebarFamilies.ordered(FamilyFixture.sessions, createdAt: createdAt)
    #expect(
      ids(SidebarFamilies.visible(rows) { $0 == FamilyFixture.familyID }) == ["coord", "solo"])
    #expect(
      ids(SidebarFamilies.visible(rows) { _ in false }) == ["coord", "impl", "review", "solo"])

    #expect(
      SidebarFamilies.pinnedIDs(FamilyFixture.pinnedState.list.sessions) == [
        "coord", "impl", "review",
      ])
    let legacyMemberPin = [
      FamilyFixture.coordinator,
      FamilyFixture.member("impl", "Implementation", updatedAt: 900, isPinned: true),
      FamilyFixture.solo,
    ]
    #expect(SidebarFamilies.pinnedIDs(legacyMemberPin).isEmpty)

    var pinnedState = FamilyFixture.pinnedState
    pinnedState.list.sessions.append(SessionSummary(id: "lone", title: "Lone", isPinned: true))
    #expect(pinnedState.pinnedCount == 2)
  }

  @Test("Group rules, move-together validation, nesting and search breadcrumbs")
  func groupRulesAndBreadcrumbs() {
    let groupOf: [String: String] = ["impl": "B", "coord": "C", "review": "A", "solo": "S"]
    let titles = { (rule: SidebarFamilies.GroupRule) in
      SidebarFamilies.groupTitles(
        FamilyFixture.sessions, rule: rule, createdAt: createdAt, title: { groupOf[$0.id] ?? "" })
    }
    #expect(titles(.head) == ["coord": "C", "impl": "C", "review": "C", "solo": "S"])
    #expect(titles(.first) == ["coord": "B", "impl": "B", "review": "B", "solo": "S"])
    #expect(
      titles(.earliest(order: ["A", "B", "C"])) == [
        "coord": "A", "impl": "A", "review": "A", "solo": "S",
      ])

    #expect(!SidebarFamilies.canMoveTogether([FamilyFixture.implementation, FamilyFixture.solo]))
    #expect(
      SidebarFamilies.canMoveTogether([
        FamilyFixture.coordinator, FamilyFixture.implementation, FamilyFixture.solo,
      ]))
    #expect(FamilyFixture.implementation.nestedUnder == "coord")
    #expect(FamilyFixture.coordinator.nestedUnder == nil)

    let loaded = { (id: String) in id == "coord" ? "Loaded coordinator" : nil }
    #expect(
      PaletteBreadcrumb.nested(FamilyFixture.implementation, project: "Work", loadedTitle: loaded)
        == PaletteBreadcrumb(project: "Work", parent: "Coordinator"))
    #expect(
      PaletteBreadcrumb.nested(FamilyFixture.coordinator, project: "Work", loadedTitle: loaded)
        == nil)
  }
}

@Suite("Sidebar families: sections, groups and order")
@MainActor
struct SidebarFamilySectionsTests {
  private let ids = FamilyFixture.ids
  private let work = SessionProject(
    id: "work", name: "Work", sessionIds: ["impl", "solo", "coord", "review"])

  @Test("Pinned families leave folders; legacy member pins stay nested; shared stays flat")
  func pinnedAndFolders() {
    var pinned = FamilyFixture.pinnedState
    pinned.projects = [SessionProject(id: "work", name: "Work", sessionIds: ["impl", "review"])]
    let sections = SidebarSections.sections(pinned)
    #expect(sections.first?.isPinned == true)
    #expect(ids(sections.first?.sessions ?? []) == ["coord", "impl", "review"])
    #expect(SidebarSections.sessions(of: pinned.projects[0], in: pinned).isEmpty)
    #expect(ids(sections.last?.sessions ?? []) == ["solo"])

    let memberPin = FamilyFixture.member("impl", "Implementation", updatedAt: 900, isPinned: true)
    let legacy = FamilyFixture.state([
      FamilyFixture.coordinator, memberPin, FamilyFixture.solo, FamilyFixture.review,
    ])
    #expect(!SidebarSections.sections(legacy).contains { $0.isPinned })
    #expect(ids(SidebarSections.sections(legacy).last?.sessions ?? []) == [
      "coord", "impl", "review", "solo",
    ])

    var shared = FamilyFixture.state()
    shared.projects = [work]
    shared.rowInfo["other", default: SessionRowInfo()].isShared = true
    shared.list.sessions.append(SessionSummary(id: "other", title: "Theirs", updatedAt: 1))
    #expect(
      ids(SidebarSections.sessions(of: work, in: shared)) == ["coord", "impl", "review", "solo"])
    #expect(
      ids(SidebarSections.sections(shared).first { $0.title == "Shared" }?.sessions ?? []) == [
        "other",
      ])
  }

  @Test("Folder paging, keyboard navigation and collapsed family skipping")
  func pagingAndNavigation() {
    let loose = (1..<ProjectFolderPaging.pageSize).map {
      SessionSummary(id: "s\($0)", title: "S\($0)", updatedAt: Int64(2000 - $0))
    }
    var paged = FamilyFixture.state(
      loose + [FamilyFixture.coordinator, FamilyFixture.implementation, FamilyFixture.review])
    paged.projects = [
      SessionProject(
        id: "work", name: "Work", sessionIds: loose.map(\.id) + ["coord", "impl", "review"])
    ]
    #expect(
      SidebarNavigationOrder.sessionIDs(paged, collapsed: [], expandedProjects: ["work"])
        == loose.map(\.id) + ["coord"])
    #expect(
      SidebarNavigationOrder.sessionIDs(
        paged, collapsed: [], expandedProjects: ["work"],
        shownInProject: ["work": ProjectFolderPaging.pageSize * 2])
        == loose.map(\.id) + ["coord", "impl", "review"])

    var state = FamilyFixture.state()
    state.collapsedFamilies = [SidebarFamilyScope.section("Sessions").key(family: "coord")]
    #expect(
      SidebarNavigationOrder.sessionIDs(state, collapsed: [], expandedProjects: []) == [
        "coord", "solo",
      ])
  }

  @Test("Status, date, harness and custom project order each keep families intact")
  func groupingsAndCustomOrder() throws {
    let waiting = FamilyFixture.member("review", "Review", updatedAt: 300, attention: .needsYou)
    var status = FamilyFixture.state([
      FamilyFixture.implementation, FamilyFixture.solo, FamilyFixture.coordinator, waiting,
    ])
    status.display.groupBy = .status
    let statusSections = SidebarSections.sections(status)
    #expect(
      ids(statusSections.first { $0.title == "Needs attention" }?.sessions ?? []) == [
        "coord", "impl", "review",
      ])

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let day: Int64 = 86_400
    let now = 40 * day + day / 2
    var timed = FamilyFixture.state([
      FamilyFixture.member("impl", "Implementation", updatedAt: now - 60),
      FamilyFixture.member("coord", "Coordinator", updatedAt: now - 20 * day),
    ])
    timed.list.now = Date(timeIntervalSince1970: TimeInterval(now))
    timed.rowInfo = [
      "coord": SessionRowInfo(harness: "claude-code", createdAt: now - 20 * day),
      "impl": SessionRowInfo(harness: "codex", createdAt: now - 60),
    ]
    timed.display.groupBy = .created
    #expect(
      SidebarSections.sections(timed, calendar: calendar).first?.title
        == "Created in the last 30 days")
    timed.display.groupBy = .updated
    #expect(SidebarSections.sections(timed, calendar: calendar).first?.title == "Updated today")

    let family = SessionFamilyInfo(id: "origin", representativeID: "coord")
    var custom = FamilyFixture.state([
      FamilyFixture.member("impl", "Implementation", updatedAt: 900, family: family),
      FamilyFixture.solo,
      FamilyFixture.member("coord", "Coordinator", updatedAt: 500, family: family),
    ])
    custom.projects = [work]
    let key = SessionGroup.project("work").key
    custom.groupSorts = SessionGroupSorts(
      chosen: [key: .custom], customOrder: [key: ["solo", "origin"]])
    #expect(ids(SidebarSections.sessions(of: work, in: custom)) == ["solo", "coord", "impl"])
  }

  @Test("Nested member drops are ignored; representative moves/orders family and layout toggles disclosure")
  func dropsAndLayout() {
    var pinned = FamilyFixture.pinnedState
    let home = SessionProject(id: "home", name: "Home", sessionIds: [])
    pinned.projects = [home]
    pinned.list.sessions.append(SessionSummary(id: "lone", title: "Lone", isPinned: true))
    var calls: [String] = []
    var actions = SidebarActions(sessions: SessionListActions())
    actions.dropSession = { calls.append("drop \($0.id) \($1)") }
    actions.reorderGroup = { calls.append("order \($0.key) \($1.joined(separator: ","))") }
    let handler = SidebarDropHandler(state: pinned, actions: actions)
    #expect(!handler.drop(.session("impl"), on: .project(home)))
    #expect(handler.drop(.session("lone"), on: .pinSlot("coord")))
    #expect(handler.drop(.session("coord"), on: .project(home)))
    #expect(
      calls == [
        "order pinned lone,coord",
        "drop coord \(SidebarDropAction.move(to: home, unpin: true))",
      ])

    var state = FamilyFixture.state()
    let rows = SidebarSections.sections(state).last?.sessions ?? []
    let scope = SidebarFamilyScope.section("Sessions")
    var toggled: [String] = []
    let layout = SidebarFamilyLayout(rows: rows, scope: scope, state: state) { key, collapsed in
      toggled.append("\(collapsed) \(key)")
    }
    if case .head(_, let toggle) = layout.family(of: rows[0]) { toggle() }
    #expect(toggled == ["true \(scope.key(family: "coord"))"])
    state.collapsedFamilies = [scope.key(family: "coord")]
    let collapsed = SidebarFamilyLayout(rows: rows, scope: scope, state: state) { _, _ in }
    #expect(ids(collapsed.visible) == ["coord", "solo"])
  }
}

@Suite("Sidebar: moving sessions between nests", .serialized)
@MainActor
struct SidebarNestMoveTests {
  private static let team = SessionFamilyInfo(
    id: "team", representativeID: "lead", representativeTitle: "Team lead")

  private static var lead: SessionSummary {
    FamilyFixture.member("lead", "Team lead", updatedAt: 400, family: team)
  }

  private static var helper: SessionSummary {
    FamilyFixture.member("helper", "Helper", updatedAt: 800, family: team)
  }

  @Test("Nest destinations list owned non-archived families and merge live server search results")
  func destinationsAndSearch() {
    let archived = SessionSummary(
      id: "old", title: "Old", isArchived: true,
      family: SessionFamilyInfo(id: "old", representativeID: "old"))
    let theirs = SessionSummary(
      id: "theirs", title: "Theirs", family: SessionFamilyInfo(id: "theirs"))
    let sessions = [
      Self.helper, FamilyFixture.implementation, FamilyFixture.solo, Self.lead,
      FamilyFixture.coordinator, archived, theirs,
    ]
    let shared: (String) -> Bool = { $0 == "theirs" }
    #expect(
      SidebarFamilies.nestDestinations(
        for: FamilyFixture.solo, among: sessions, isShared: shared
      ).map(\.id) == ["lead", "coord"])
    #expect(
      SidebarFamilies.nestDestinations(
        for: FamilyFixture.review, among: sessions, isShared: shared
      ).map(\.id) == ["lead"])

    let far = SessionSummary(
      id: "far", title: "Lead review",
      family: SessionFamilyInfo(id: "far", representativeID: "far", representativeTitle: "Far"))
    let loaded = [Self.lead, FamilyFixture.coordinator]
    let results = NestSearchResults(found: [far, Self.helper], query: "LEAD")
    #expect(
      NestPickerSheet.destinations(
        for: FamilyFixture.solo, local: loaded, results: results, query: " LEAD ",
        isShared: { _ in false }
      ).map(\.id) == ["lead", "far"])
    #expect(
      NestPickerSheet.destinations(
        for: FamilyFixture.solo, local: loaded, results: results, query: "lea",
        isShared: { _ in false }
      ).map(\.id) == ["lead"])
  }

  #if os(macOS)
    private func sidebar(canJoin: Bool = true) -> (SidebarSpy, OffscreenWindow<NSView>) {
      let state = FamilyFixture.state([
        FamilyFixture.coordinator, FamilyFixture.implementation, Self.lead, Self.helper,
        FamilyFixture.solo,
      ])
      let spy = SidebarSpy(state)
      var actions = spy.actions
      actions.sessions.moveToNest = { [spy] session, destination in
        spy.calls.append("nest \(session.id) \(destination?.id ?? "none")")
      }
      actions.sessions.canJoinNests = canJoin
      actions.sessions.searchNests = { [spy] session in spy.calls.append("search \(session.id)") }
      return (
        spy, OffscreenWindow(SidebarHarness(spy: spy, actions: actions), width: 300, height: 700)
      )
    }

    private func nests(
      in screen: OffscreenWindow<NSView>, where matches: (NSMenu) -> Bool
    ) throws -> NSMenu {
      let list = try #require(screen.list)
      for row in 0..<list.numberOfRows {
        if let menu = try screen.menu(ofRow: row),
          let nests = menu.item(named: "Move session")?.submenu?.item(named: "Nests")?.submenu,
          matches(nests)
        {
          return nests
        }
      }
      throw OffscreenWindowError.notFound("a matching Nests menu")
    }

    @Test("A drag joins a row's nest or leaves its own; others' sessions and own nests refuse")
    func dragsBetweenNests() {
      let theirs = SessionSummary(
        id: "theirs", title: "Theirs", family: SessionFamilyInfo(id: "theirs"))
      var state = FamilyFixture.state([Self.lead, Self.helper, FamilyFixture.solo, theirs])
      state.rowInfo = ["theirs": SessionRowInfo(isShared: true)]
      let spy = SidebarSpy(state)
      var actions = spy.actions
      actions.sessions.moveToNest = { [spy] session, destination in
        spy.calls.append("nest \(session.id) \(destination?.id ?? "none")")
      }
      actions.sessions.canJoinNests = true
      let handler = SidebarDropHandler(state: state, actions: actions)
      #expect(handler.rowDrag(Self.lead, movesWithFamily: false).joinsNest)
      #expect(handler.rowDrag(theirs, movesWithFamily: true).payload == nil)
      #expect(handler.drop(.session("solo"), on: .nest(Self.lead)))
      #expect(!handler.drop(.session("helper"), on: .nest(Self.lead)))
      #expect(handler.drop(.session("helper"), on: .leaveNest))
      #expect(
        handler.rowDrop(.session("helper"), on: FamilyFixture.solo, zone: .row, target: .sessions))
      #expect(handler.rowDrop(.session("solo"), on: Self.lead, zone: .nest, target: .sessions))
      #expect(
        spy.calls == ["nest solo lead", "nest helper none", "nest helper none", "nest solo lead"])

      actions.sessions.canJoinNests = false
      let leaveOnly = SidebarDropHandler(state: state, actions: actions)
      #expect(!leaveOnly.drop(.session("solo"), on: .nest(Self.lead)))
    }

    @Test("Move session > Nests joins another nest, opens Search Nests, and leaves its own nest")
    func nestMenus() throws {
      let (spy, screen) = sidebar()
      defer { screen.close() }
      let soloMenu = try nests(in: screen) { $0.item(named: "Remove from nest") == nil }
      try screen.choose("Team lead", in: soloMenu)
      try screen.choose("Search Nests\u{2026}", in: soloMenu)
      let nestedMenu = try nests(in: screen) { $0.item(named: "Coordinator") != nil }
      #expect(nestedMenu.item(named: "Team lead") == nil)
      try screen.choose("Remove from nest", in: nestedMenu)
      #expect(spy.calls.prefix(2) == ["nest solo lead", "search solo"])
      #expect(["nest lead none", "nest helper none"].contains(spy.calls.last ?? ""))

      let (leaveSpy, leaveScreen) = sidebar(canJoin: false)
      defer { leaveScreen.close() }
      let leaveMenu = try nests(in: leaveScreen) { $0.item(named: "Remove from nest") != nil }
      #expect(leaveMenu.item(named: "Coordinator") == nil && leaveMenu.item(named: "Search Nests\u{2026}") == nil)
      try leaveScreen.choose("Remove from nest", in: leaveMenu)
      #expect(leaveSpy.calls.last?.hasSuffix(" none") == true)
    }
  #endif
}

#if os(macOS)
  @Suite("Sidebar families: interactive rows and disclosure", .serialized)
  @MainActor
  struct SidebarFamilyViewTests {
    private let home = SessionProject(id: "home", name: "Home", sessionIds: [])

    private func sidebar(_ state: SidebarViewState = FamilyFixture.state()) -> (
      SidebarSpy, OffscreenWindow<NSView>
    ) {
      let spy = SidebarSpy(state)
      return (spy, OffscreenWindow(SidebarHarness(spy: spy), width: 320, height: 700))
    }

    private func rowFrame(_ id: String, _ screen: OffscreenWindow<NSView>) throws -> CGRect {
      try screen.withAccessibilityTree { try screen.listElementFrame("session-row-\(id)") }
    }

    private func center(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    @Test("Clicking a family chevron collapses/expands members and keeps the head selected")
    func chevronAndSelection() async throws {
      var state = FamilyFixture.state()
      state.display.groupBy = .harness
      let spy = SidebarSpy(state)
      spy.selection = .session("coord")
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 320, height: 800)
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      let expandedCount = table.numberOfRows
      try screen.clickListElement("session-family-toggle-coord")
      await screen.settleTasks()
      #expect(table.numberOfRows == expandedCount - 2 && spy.selection == .session("coord"))
      try screen.clickListElement("session-family-toggle-coord")
      await screen.settleTasks()
      #expect(table.numberOfRows == expandedCount && spy.selection == .session("coord"))
    }

    @Test("Member menus omit Pin/Add to project; only representative files a drop or enables bulk move")
    func memberVsRepresentativeActions() async throws {
      var state = FamilyFixture.state()
      state.projects = [home]
      let (spy, screen) = sidebar(state)
      defer { screen.close() }
      let head = try #require(try screen.contextMenu(at: center(try rowFrame("coord", screen))))
      #expect(head.titles.contains("Pin") && head.titles.contains("Add to project"))
      let member = try #require(try screen.contextMenu(at: center(try rowFrame("impl", screen))))
      #expect(!member.titles.contains("Pin") && !member.titles.contains("Add to project"))

      let folder = try screen.withAccessibilityTree {
        try screen.listElementFrame("sidebar-project-home")
      }
      try await screen.drop(SidebarDragItem.session("impl").payload, at: center(folder))
      #expect(spy.calls.isEmpty)
      try await screen.drop(SidebarDragItem.session("coord").payload, at: center(folder))
      #expect(spy.calls == ["drop coord \(SidebarDropAction.move(to: home, unpin: false))"])

      let bulkSpy = SidebarSpy(state)
      let bar = { (selected: [SessionSummary]) in
        BulkActionBar(
          selected: selected, state: bulkSpy.state, actions: bulkSpy.actions,
          exit: { bulkSpy.calls.append("exit") }, clear: {}, confirmDelete: { _ in }
        ).bar.makeView()
      }
      let partial = OffscreenWindow(bar([FamilyFixture.implementation]), width: 320, height: 60)
      defer { partial.close() }
      #expect(try !partial.sidebarBarButton("bulk-move-to-project").isEnabled)
      let whole = OffscreenWindow(
        bar([FamilyFixture.coordinator, FamilyFixture.implementation, FamilyFixture.solo]),
        width: 320, height: 60)
      defer { whole.close() }
      let move = try whole.sidebarBarButton("bulk-move-to-project")
      try whole.choose("Home", in: try whole.openMenu(move))
      #expect(bulkSpy.calls == ["move many coord,impl,solo home", "exit"])
    }

    @Test("An open folder scopes family disclosure separately; collapsed automation folders hide new runs")
    func folderScopedDisclosureAndAutomation() async throws {
      var state = FamilyFixture.state()
      state.projects = [
        SessionProject(id: "work", name: "Work", sessionIds: ["impl", "coord", "review"])
      ]
      let spy = SidebarSpy(state)
      UserDefaults.standard.set("work", forKey: SidebarNavigationOrder.expandedProjectsKey)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 320, height: 700)
      defer { screen.close() }
      try screen.clickListElement("session-family-toggle-coord")
      await screen.settleTasks()
      #expect(
        spy.state.collapsedFamilies == [SidebarFamilyScope.project("work").key(family: "coord")])
      #expect(try !screen.shows("Implementation") && screen.shows("Coordinator") && screen.shows("Solo"))

      let autoSpy = SidebarSpy(FamilyFixture.state())
      var folder = SessionProject(id: "runs", name: "Omnigent Automation", sessionIds: ["solo"])
      folder.isPlaceholder = true
      autoSpy.state.projects = [folder]
      autoSpy.selection = .session("coord")
      let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
      var context = NativeViewContext()
      context.settingsDefaults = defaults
      let autoScreen = OffscreenWindow(SidebarHarness(spy: autoSpy, in: context), width: 320, height: 850)
      defer { autoScreen.close() }
      await autoScreen.settleTasks()
      let table = try #require(autoScreen.list as? MacSidebarListView)
      let coordinator = try #require(table.delegate as? MacSidebarTable.Coordinator)
      autoSpy.state.list.sessions.append(SessionSummary(id: "new-run", title: "New run"))
      autoSpy.state.projects[0].sessionIds.append("new-run")
      await autoScreen.settleTasks()
      #expect(!coordinator.outline.destinations.contains(.session("new-run")))
      let button = try #require(
        autoScreen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "sidebar-project-toggle-runs"
        })
      try autoScreen.click(button)
      await autoScreen.settleTasks()
      #expect(coordinator.outline.destinations.contains(.session("new-run")))
      #expect(autoSpy.selection == .session("coord"))
    }
  }
#endif
