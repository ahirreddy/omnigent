import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

typealias SessionSummary = OmnigentUIComponents.SessionSummary
func sum(
  _ id: String, _ title: String? = nil, updatedAt: Int64 = 0, pinned: Bool = false,
  archived: Bool = false, family: SessionFamilyInfo? = nil
) -> SessionSummary {
  SessionSummary(
    id: id, title: title ?? id, updatedAt: updatedAt, isPinned: pinned, isArchived: archived,
    family: family)
}
func proj(_ id: String, _ name: String? = nil, _ ids: [String] = []) -> SessionProject {
  SessionProject(id: id, name: name ?? id, sessionIds: ids)
}
func side(_ list: [SessionSummary] = [], phase: SessionListPhase = .loaded) -> SidebarViewState {
  SidebarViewState(list: SessionListViewState(sessions: list, phase: phase))
}
@Suite("Sidebar grouping, sorting, families, selection & paging rules") @MainActor
struct SidebarRulesAndModelTests {
  private typealias Fam = FamilyFixture
  private typealias Sec = SidebarSections
  private typealias Fams = SidebarFamilies
  private typealias Nav = SidebarNavigationOrder
  private typealias GGrp = SessionGroup
  private typealias GSorts = SessionGroupSorts
  private typealias Paging = OmnigentUIComponents.ProjectFolderPaging
  @Test func sectionsBucketsGroupSortsAndInlineRename() throws {
    var run = sum("run", "Scheduled run", updatedAt: 1100)
    run.isAutomationRun = true
    let (archived, draft, pin, oldPin) = (
      sum("archived", "Archived", updatedAt: 1200, archived: true),
      sum("draft", "Draft", updatedAt: 850), sum("pin", "Pinned", updatedAt: 800, pinned: true),
      sum("old-pin", "Older pin", updatedAt: 10, pinned: true)
    )
    var recentSt = Fam.state([oldPin, pin, archived, run, draft] + Fam.sessions)
    recentSt.nestedDrafts[draft.id] = Fam.coordinator.id
    recentSt.projects = [proj("project", "Project", [Fam.solo.id])]
    var grouped = PData.sidebar
    grouped.display.groupBy = .status
    let statusSecs = Sec.sections(grouped)
    let byTitle = Dictionary(
      uniqueKeysWithValues: statusSecs.map { ($0.title, $0.sessions.map(\.id)) })
    grouped.display.groupBy = .updated
    let updatedTitles = Sec.sections(grouped).map(\.title)
    grouped.display.groupBy = .harness
    let harness = Sec.sections(grouped).dropFirst().map(\.title)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = try req(TimeZone(identifier: "America/Los_Angeles"))
    let now = try req(cal.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 9)))
    let day = { (ago: Int) in
      cal.date(byAdding: .day, value: -ago, to: cal.startOfDay(for: now)) ?? now
    }
    let bucket = Sec.DateBuckets(now: now, calendar: cal).bucket(for:)
    let (workGrp, homeGrp) = (GGrp.project("work"), GGrp.project("home"))
    let (pinKey, workKey) = (GGrp.pinned.key, workGrp.key)
    var sortSt = side(
      [
        ("p1", "Zebra", 10, true), ("p2", "apple", 30, true), ("p3", "Mango", 20, true),
        ("w3", "Charlie", 9, false), ("w2", "alpha", 8, false), ("w1", "Bravo", 6, false),
        ("h1", "Fig", 5, false),
      ].map { sum($0.0, $0.1, updatedAt: Int64($0.2), pinned: $0.3) })
    sortSt.projects = [proj("work", "Work", ["w3", "w2", "w1"]), proj("home", "Home", ["h1"])]
    sortSt.rowInfo = [
      "p1": .init(createdAt: 300), "p2": .init(createdAt: 100), "p3": .init(createdAt: 200),
      "w1": .init(createdAt: 900), "w2": .init(createdAt: 100),
    ]
    func ids(_ grp: GGrp) -> [String] { Sec.rows(of: grp, in: sortSt).map(\.id) }
    var pruneTarget = side([sum("a", "A")])
    (pruneTarget.projects, pruneTarget.paging.loadedProjects) = (
      [proj("work", "Work", ["a"])], ["work"]
    )
    let saved = GSorts(
      chosen: [workKey: .custom, GGrp.project("del").key: .name],
      customOrder: [workKey: ["left", "a"]])
    var (pruned, searching) = (saved, saved)
    pruned.prune(to: pruneTarget, isSearching: false)
    searching.prune(to: pruneTarget, isSearching: true)
    for (sort, wantPin, wantWork) in [
      (SessionGroupSort.recent, ["p2", "p3", "p1"], ["w3", "w2", "w1"]),
      (.name, ["p2", "p3", "p1"], ["w2", "w1", "w3"]),
      (.created, ["p1", "p3", "p2"], ["w1", "w2", "w3"]),
    ] {
      sortSt.groupSorts.chosen = [pinKey: sort, workKey: sort]
      chk(ids(.pinned) == wantPin, ids(workGrp) == wantWork, ids(homeGrp) == ["h1"])
    }
    var sorts = GSorts()
    sorts.choose(.custom, for: workGrp, shown: ["b", "a"])
    sorts.choose(.recent, for: workGrp, shown: ["a", "b"])
    sorts.choose(.custom, for: workGrp, shown: ["a", "b"])
    let keptOrder = sorts.customOrder == [workKey: ["b", "a"]]
    sorts.reorder(workGrp, shown: ["b", "c", "a"])
    let rows = ["a", "b", "c"].map { sum($0) }
    var (edit, sample) = (SidebarInlineEdit(), PData.sessions[0])
    sample.title = "Old"
    edit.begin(sample)
    edit.text = "  New  "
    let renamedOK = edit.finish()?.title == "New" && edit.session == nil
    edit.begin(sample)
    edit.text = "   "
    let blankNil = edit.finish() == nil
    chk(
      Sec.recents(recentSt).map(\.id) == ["pin", "solo", "coord", "old-pin"],
      statusSecs.map(\.title) == ["Pinned", "Needs attention", "Unread", "Working", "Done"],
      byTitle["Needs attention"] == ["sess_a2", "sess_a3"],
      updatedTitles.prefix(3) == ["Pinned", "Updated today", "Updated yesterday"],
      harness == harness.sorted { $0.localizedCompare($1) == .orderedAscending },
      bucket(day(0)) == "today", bucket(day(0).addingTimeInterval(-1)) == "yesterday",
      bucket(day(30).addingTimeInterval(-1)) == "earlier",
      pruned == GSorts(chosen: [workKey: .custom], customOrder: [workKey: ["a"]]),
      searching.customOrder == saved.customOrder, keptOrder,
      sorts.customOrder[workKey] == ["b", "c", "a"],
      GSorts.merged(stored: ["a", "b", "c", "d"], shown: ["c", "a"]) == ["c", "d", "a", "b"],
      rows.moved("c", .upOne).map(\.id) == ["a", "c", "b"],
      rows.reordered(moving: "a", onto: "c").map(\.id) == ["b", "c", "a"],
      try JSONDecoder().decode(GSorts.self, from: JSONEncoder().encode(saved)) == saved,
      renamedOK, blankNil)
  }
  @Test func selectionDropsNavigationEmptyStatesAndPaging() throws {
    let order = ["a", "b", "c", "d", "e"]
    var sel = SidebarBulkSelection()
    _ = (sel.begin(), sel.toggle("b", extending: false, order: order))
    sel.toggle("d", extending: true, order: order)
    let range1 = sel.ids == ["b", "c", "d"]
    sel.toggle("c", extending: false, order: order)
    let range2 = sel.ids == ["b", "d"] && sel.anchor == "c"
    _ = (sel.clear(), sel.end())
    let alpha = SessionProject(id: "p1", name: "Alpha", sessionIds: ["filed"], projectID: "p1")
    let (loose, pinned, filed) = (
      sum("loose", "Loose"), sum("pin", "Pin", pinned: true), sum("filed", "Filed")
    )
    let dropsOK =
      ([
        (loose, nil, false, .project(alpha), .move(to: alpha, unpin: false)),
        (filed, alpha, false, .project(alpha), .none),
        (pinned, nil, false, .project(alpha), .move(to: alpha, unpin: true)),
        (loose, nil, true, .project(alpha), .none), (loose, nil, false, .pinned, .pin(slotOf: nil)),
        (filed, alpha, false, .sessions, .ungroup(unpin: false)),
        (pinned, nil, false, .sessions, .unpin),
      ] as [(SessionSummary, SessionProject?, Bool, SidebarDropTarget, SidebarDropAction)])
      .allSatisfy {
        SidebarDropAction.resolve(session: $0.0, project: $0.1, isShared: $0.2, target: $0.3)
          == $0.4
      }
    let projs = ["a", "b", "c"].map { proj($0) }
    let allNav = Nav.sessionIDs(PData.sidebar, collapsed: [], expandedProjects: ["proj_gitspoke"])
    let colNav = Nav.sessionIDs(
      PData.sidebar, collapsed: ["Pinned", "Shared"], expandedProjects: [])
    let mState = SidebarViewState(list: PData.sessionList, rowInfo: PData.rowInfo)
    let mRows = mState.list.sessions.map(mState.rowContent)
    let (work, pageSize, wtIDs) = (proj("p", "Work"), Paging.pageSize, Set(["a"]))
    func emptySt(
      _ sessions: [SessionSummary] = [], _ projects: [SessionProject] = [],
      filter: SessionFilter? = nil, show: SessionShowScope = .all, phase: SessionListPhase = .loaded
    ) -> SidebarViewState {
      var val = side(sessions, phase: phase)
      (val.projects, val.quickFilter, val.display.show) = (projects, filter, show)
      return val
    }
    try withDefaults("show-all") { defs in
      ProjectShowAll.set("work", true, in: defs)
      let budget = SidebarAutoLoads()
      let choices = [
        ProjectRunChoice(id: "mac", title: "Mac"),
        ProjectRunChoice(id: "__sandbox__:modal", title: "Modal", isSandbox: true),
      ]
      var draft = ProjectRepositoryDraft()
      draft.targetID = "mac"
      let macOff = !draft.startsFromRepository(choices)
      draft.targetID = "__sandbox__:modal"
      chk(
        range1, range2, !sel.isActive, dropsOK,
        SidebarDragItem(payload: SidebarDragItem.session("s1").payload) == .session("s1"),
        SidebarDragItem(payload: "plain") == nil,
        SessionProject.moved(projs, id: "b", .upOne).map(\.id) == ["b", "a", "c"],
        Nav.step(from: "e", by: 1, in: order) == "a",
        Nav.step(from: "a", by: -1, in: order) == "e",
        allNav.first == "sess_p1", allNav.contains("sess_a2"), !colNav.contains("sess_p1"),
        SidebarBehavior.holding(
          [sum("p", pinned: true), sum("n"), sum("c"), sum("a")],
          order: ["p": 0, "a": 1, "c": 2]
        ).map(\.id) == ["p", "n", "a", "c"],
        SidebarMarker.strongest(mRows) == .needsYou(requests: 2),
        SidebarEmptyState.content(state: emptySt(filter: .running), searchText: "")
          == .filteredOut("Nothing is running"),
        SidebarEmptyState.content(state: emptySt([], [work]), searchText: "z") == .noMatches("z"),
        SidebarEmptyState.content(state: emptySt(phase: .loading), searchText: "") == .loading,
        Paging.visibleCount(count: pageSize * 4, shown: 0, selectedIndex: pageSize) == pageSize * 2,
        ArchiveWorktreeDecision.resolve(
          worktreeSessionIDs: wtIDs, cleanupSupported: true, preference: nil)
          == .ask(worktreeSessionIDs: wtIDs),
        ArchiveWorktreeDecision.resolve(
          worktreeSessionIDs: wtIDs, cleanupSupported: true, preference: "true")
          == .archive(deletingWorktrees: wtIDs),
        ProjectShowAll.shows("work", in: defs),
        (0..<4).map { _ in budget.take(in: "all") } == [true, true, true, false], macOff,
        draft.startsFromRepository(choices))
    }
  }
  @Test func familyOrderingSectionsDropsDisclosureAndNests() throws {
    let createdAt: (SessionSummary) -> Int64 = { Fam.created[$0.id] ?? 0 }
    let ordered = Fams.ordered(Fam.sessions, createdAt: createdAt)
    var (pinCntSt, pinned, shared) = (Fam.pinnedState, Fam.pinnedState, Fam.state())
    let work = proj("work", "Work", ["impl", "solo", "coord", "review"])
    let home = proj("home", "Home")
    pinCntSt.list.sessions.append(sum("lone", "Lone", pinned: true))
    (pinned.projects, shared.projects) = ([proj("work", "Work", ["impl", "review"])], [work])
    shared.rowInfo["other", default: SessionRowInfo()].isShared = true
    shared.list.sessions.append(sum("other", "Theirs", updatedAt: 1))
    let pinSecs = Sec.sections(pinned)
    let loose = (1..<Paging.pageSize).map { sum("s\($0)", "S\($0)", updatedAt: Int64(2000 - $0)) }
    var paged = Fam.state(loose + [Fam.coordinator, Fam.implementation, Fam.review])
    paged.projects = [proj("work", "Work", loose.map(\.id) + ["coord", "impl", "review"])]
    var status = Fam.state([
      Fam.implementation, Fam.solo, Fam.coordinator,
      Fam.member("review", "Review", updatedAt: 300, attention: .needsYou),
    ])
    status.display.groupBy = .status
    var (dropSt, dropCalls) = (Fam.pinnedState, [] as [String])
    var dropActs = SidebarActions(sessions: SessionListActions())
    dropSt.projects = [home]
    dropSt.list.sessions.append(sum("lone", "Lone", pinned: true))
    dropActs.dropSession = { dropCalls.append("drop \($0.id) \($1)") }
    dropActs.reorderGroup = { dropCalls.append("order \($0.key) \($1.joined(separator: ","))") }
    let handler = SidebarDropHandler(state: dropSt, actions: dropActs)
    var (discSt, layouts) = (Fam.state(), SidebarSectionLayouts())
    func famLayout() throws -> SidebarFamilyLayout {
      let sec = try req(Sec.sections(discSt).first { $0.sessions.contains(Fam.coordinator) })
      layouts.update(discSt) { key, col in
        _ =
          col
          ? discSt.collapsedFamilies.insert(key).inserted
          : discSt.collapsedFamilies.remove(key) != nil
      }
      return layouts.layout(sec, state: discSt)
    }
    if case .head(_, let collapse) = try famLayout().family(of: Fam.coordinator) { collapse() }
    let hiddenCollapsed = try !famLayout().visible.contains(Fam.implementation)
    let navCollapsed = Nav.sessionIDs(discSt, collapsed: [], expandedProjects: [])
    if case .head(_, let expand) = try famLayout().family(of: Fam.coordinator) { expand() }
    let team = SessionFamilyInfo(
      id: "team", representativeID: "lead", representativeTitle: "Team lead")
    let lead = Fam.member("lead", "Team lead", updatedAt: 400, family: team)
    let helper = Fam.member("helper", "Helper", updatedAt: 800, family: team)
    let theirs = sum("theirs", "Theirs", family: .init(id: "theirs"))
    let far = sum(
      "far", "Lead review",
      family: .init(id: "far", representativeID: "far", representativeTitle: "Far"))
    let all = [helper, Fam.implementation, Fam.solo, lead, Fam.coordinator, theirs]
    let results = NestSearchResults(found: [far, helper], query: "LEAD")
    chk(
      Fam.ids(ordered) == ["coord", "impl", "review", "solo"],
      Fam.ids(Fams.visible(ordered) { $0 == Fam.familyID }) == ["coord", "solo"],
      Fams.pinnedIDs(Fam.pinnedState.list.sessions) == ["coord", "impl", "review"],
      pinCntSt.pinnedCount == 2, !Fams.canMoveTogether([Fam.implementation, Fam.solo]),
      Fams.canMoveTogether([Fam.coordinator, Fam.implementation, Fam.solo]),
      Fam.implementation.nestedUnder == "coord",
      PaletteBreadcrumb.nested(Fam.implementation, project: "Work") { _ in nil }
        == PaletteBreadcrumb(project: "Work", parent: "Coordinator"),
      Fam.ids(pinSecs.first?.sessions ?? []) == ["coord", "impl", "review"],
      Sec.sessions(of: pinned.projects[0], in: pinned).isEmpty,
      Fam.ids(Sec.sections(shared).first { $0.title == "Shared" }?.sessions ?? []) == ["other"],
      Nav.sessionIDs(paged, collapsed: [], expandedProjects: ["work"], shownInProject: [:])
        == loose.map(\.id) + ["coord"],
      Fam.ids(Sec.sections(status).first { $0.title == "Needs attention" }?.sessions ?? []) == [
        "coord", "impl", "review",
      ], !handler.drop(.session("impl"), on: .project(home)),
      handler.drop(.session("lone"), on: .pinSlot("coord")),
      handler.drop(.session("coord"), on: .project(home)),
      dropCalls == [
        "order pinned lone,coord", "drop coord \(SidebarDropAction.move(to: home, unpin: true))",
      ], hiddenCollapsed, !navCollapsed.contains("impl"),
      try famLayout().visible.contains(Fam.implementation),
      Fams.nestDestinations(for: Fam.solo, among: all, isShared: { $0 == "theirs" }).map(\.id)
        == ["lead", "coord"],
      NestPickerSheet.destinations(
        for: Fam.solo, local: [lead, Fam.coordinator], results: results, query: " LEAD ",
        isShared: { _ in false }
      ).map(\.id) == ["lead", "far"])
  }
}
