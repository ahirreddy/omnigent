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

@Suite("Sidebar grouping, sorting, families, selection & paging rules")
@MainActor struct SidebarRulesAndModelTests {
  private typealias Fam = FamilyFixture
  private typealias Sec = SidebarSections
  private typealias Fams = SidebarFamilies
  private typealias Nav = SidebarNavigationOrder
  private typealias GGrp = SessionGroup
  private typealias GSorts = SessionGroupSorts
  private typealias Paging = OmnigentUIComponents.ProjectFolderPaging

  @Test func sectionsBucketsPruningAndInlineRename() throws {
    var run = sum("run", "Scheduled run", updatedAt: 1100)
    run.isAutomationRun = true
    let (archived, draft, pin, oldPin) = (
      sum("archived", "Archived", updatedAt: 1200, archived: true),
      sum("draft", "Draft", updatedAt: 850), sum("pin", "Pinned", updatedAt: 800, pinned: true),
      sum("old-pin", "Older pin", updatedAt: 10, pinned: true)
    )
    var recentSt = Fam.state([oldPin, pin, archived, run, draft] + Fam.sessions)
    (recentSt.nestedDrafts[draft.id], recentSt.projects) = (
      Fam.coordinator.id, [proj("project", "Project", [Fam.solo.id])]
    )
    var grouped = PreviewData.sidebar
    grouped.display.groupBy = .status
    let statusSecs = Sec.sections(grouped)
    let byTitle = Dictionary(
      uniqueKeysWithValues: statusSecs.map { ($0.title, $0.sessions.map(\.id)) })
    grouped.list.sessions.removeAll { $0.attention == .working }
    let emptyWork = Sec.sections(grouped).first { $0.title == "Working" }?.sessions.isEmpty == true
    grouped.display.groupBy = .updated
    let updatedTitles = Sec.sections(grouped).map(\.title)
    grouped.display.groupBy = .harness
    let harness = Sec.sections(grouped).dropFirst().map(\.title)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let now = try #require(cal.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 9)))
    let day = { (ago: Int) in
      cal.date(byAdding: .day, value: -ago, to: cal.startOfDay(for: now)) ?? now
    }
    let bucket = Sec.DateBuckets(now: now, calendar: cal).bucket(for:)
    let workKey = GGrp.project("work").key
    func pruneSt(_ edit: (inout SidebarViewState) -> Void = { _ in }) -> SidebarViewState {
      var val = side([sum("a", "A")])
      (val.projects, val.projectSort, val.paging.loadedProjects) = (
        [proj("work", "Work", ["a"])], .manual, ["work"]
      )
      edit(&val)
      return val
    }
    let saved = GSorts(
      chosen: [workKey: .custom, GGrp.project("del").key: .name],
      customOrder: [workKey: ["left", "a"]])
    var (pruned, searching) = (saved, saved)
    pruned.prune(to: pruneSt(), isSearching: false)
    searching.prune(to: pruneSt(), isSearching: true)
    let keptPrunes =
      ([
        { $0.quickFilter = .running }, { $0.display.show = .archived },
        { $0.paging.loadedProjects = [] }, { $0.paging.projectsWithMore = ["work"] },
      ] as [(inout SidebarViewState) -> Void]).allSatisfy { edit in
        var kept = saved
        kept.prune(to: pruneSt(edit), isSearching: false)
        return kept.customOrder == saved.customOrder && kept.chosen == [workKey: .custom]
      }
    let (rows, decoded) = (
      ["a", "b", "c"].map { sum($0) },
      try JSONDecoder().decode(GSorts.self, from: try JSONEncoder().encode(saved))
    )
    var (edit, sample) = (SidebarInlineEdit(), PreviewData.sessions[0])
    sample.title = "Old"
    edit.begin(sample)
    edit.text = "  New  "
    let renamedOK = edit.finish()?.title == "New" && edit.session == nil && edit.finish() == nil
    let badOK = ["   ", "Old", String(repeating: "x", count: SessionDialogs.maxTitleLength + 1)]
      .allSatisfy { bad in
        edit.begin(sample)
        edit.text = bad
        return edit.finish() == nil && edit.session == nil
      }
    edit.begin(sum("first", "First"))
    let firstField = SidebarInlineEdit.field(
      NativeValue(get: { edit }, set: { edit = $0 }), rename: nil)
    edit.begin(sum("second", "Second"))
    firstField.text.wrappedValue = "Late"
    firstField.commit()
    firstField.cancel()
    #expect(
      Sec.recents(recentSt).map(\.id) == ["pin", "solo", "coord", "old-pin"]
        && Sec.recents(recentSt, limit: 2).map(\.id) == ["pin", "solo"]
        && statusSecs.map(\.title) == ["Pinned", "Needs attention", "Unread", "Working", "Done"]
        && byTitle["Pinned"] == ["sess_p1"] && byTitle["Needs attention"] == ["sess_a2", "sess_a3"]
        && byTitle["Unread"] == ["sess_y1"] && statusSecs[1].showsDisplayMenu && emptyWork
        && updatedTitles == [
          "Pinned", "Updated today", "Updated yesterday", "Updated in the last 7 days",
          "Updated in the last 30 days", "Updated earlier",
        ] && harness == harness.sorted { $0.localizedCompare($1) == .orderedAscending }
        && [
          (day(0), "today"), (day(0).addingTimeInterval(-1), "yesterday"),
          (day(7), "in the last 7 days"), (day(8), "in the last 30 days"),
          (day(30), "in the last 30 days"), (day(30).addingTimeInterval(-1), "earlier"),
        ].allSatisfy { bucket($0.0) == $0.1 }
        && pruned == GSorts(chosen: [workKey: .custom], customOrder: [workKey: ["a"]]) && keptPrunes
        && searching.customOrder == saved.customOrder
        && rows.moved("c", .upOne).map(\.id) == ["a", "c", "b"]
        && rows.moved("a", .bottom).map(\.id) == ["b", "c", "a"] && rows.moved("a", .upOne).isEmpty
        && rows.reordered(moving: "a", onto: "c").map(\.id) == ["b", "c", "a"] && decoded == saved
        && renamedOK && badOK && edit.session?.id == "second" && edit.text == "Second")
  }

  @Test func groupSortingPruningCodableAndInlineRename() throws {
    let (workGrp, homeGrp) = (GGrp.project("work"), GGrp.project("home"))
    let (pinKey, workKey) = (GGrp.pinned.key, workGrp.key)
    var sortSt = side(
      [
        ("p1", "Zebra", 10, true), ("p2", "apple", 30, true), ("p3", "Mango", 20, true),
        ("w3", "Charlie", 9, false), ("w2", "alpha", 8, false), ("h2", "Kiwi", 7, false),
        ("w1", "Bravo", 6, false), ("h1", "Fig", 5, false),
      ].map { sum($0.0, $0.1, updatedAt: Int64($0.2), pinned: $0.3) })
    sortSt.projects = [
      proj("work", "Work", ["w3", "w2", "w1"]), proj("home", "Home", ["h2", "h1"]),
    ]
    sortSt.rowInfo = [
      "p1": .init(createdAt: 300), "p2": .init(createdAt: 100), "p3": .init(createdAt: 200),
      "w1": .init(createdAt: 900), "w2": .init(createdAt: 100),
    ]
    func ids(_ grp: GGrp) -> [String] { Sec.rows(of: grp, in: sortSt).map(\.id) }
    func mrg(_ stored: [String], _ shown: [String]) -> [String] {
      GSorts.merged(stored: stored, shown: shown)
    }
    let initOK =
      sortSt.sort(of: .pinned) == .custom && sortSt.sort(of: workGrp) == .recent
      && ids(.pinned) == ["p1", "p2", "p3"] && ids(workGrp) == ["w3", "w2", "w1"]
      && ids(.project("gone")).isEmpty
    sortSt.display.sortBy = .created
    let createdOK = ids(.pinned) == ["p1", "p3", "p2"] && ids(workGrp) == ["w3", "w2", "w1"]
    sortSt.display.sortBy = .updated
    let ties = ["b", "a", "c"].map { sum($0, "Same", updatedAt: 5) }
    for (sort, wantPin, wantWork) in [
      (SessionGroupSort.recent, ["p2", "p3", "p1"], ["w3", "w2", "w1"]),
      (.name, ["p2", "p3", "p1"], ["w2", "w1", "w3"]),
      (.created, ["p1", "p3", "p2"], ["w1", "w2", "w3"]),
    ] {
      sortSt.groupSorts.chosen = [pinKey: sort, workKey: sort]
      #expect(
        ids(.pinned) == wantPin && ids(workGrp) == wantWork && ids(homeGrp) == ["h2", "h1"]
          && sort.ordered(ties, createdAt: { _ in 1 }, custom: []).map(\.id) == ["b", "a", "c"])
    }
    (sortSt.groupSorts.chosen, sortSt.groupSorts.customOrder) = (
      [workKey: .custom, pinKey: .custom],
      [workKey: ["w1", "left", "w3"], pinKey: ["p3", "p2", "p1"]]
    )
    let customOK = ids(workGrp) == ["w2", "w1", "w3"] && ids(.pinned) == ["p1", "p2", "p3"]
    sortSt.groupSorts.chosen = [pinKey: .name, workKey: .name]
    var sorts = GSorts()
    sorts.choose(.custom, for: workGrp, shown: ["b", "a"])
    sorts.choose(.recent, for: workGrp, shown: ["a", "b"])
    sorts.choose(.custom, for: workGrp, shown: ["a", "b"])
    let keptOrder = sorts.customOrder == [workKey: ["b", "a"]]
    sorts.reorder(workGrp, shown: ["b", "c", "a"])
    sorts.reorder(.pinned, shown: ["p2", "p1"])
    #expect(
      initOK && createdOK && customOK && keptOrder
        && Nav.sessionIDs(
          sortSt, collapsed: [], expandedProjects: ["work"], shownInProject: ["work": 10]) == [
            "p2", "p3", "p1", "w2", "w1", "w3",
          ]
        && SidebarArrangement(sortSt) != SidebarArrangement(SidebarViewState(list: sortSt.list))
        && GSorts(chosen: [workKey: .name]).followsRows
        && !GSorts(chosen: [workKey: .recent]).followsRows
        && GroupSortChoice.choices(sortSt).map(\.id) == [.pinned, workGrp, homeGrp]
        && sorts.customOrder[workKey] == ["b", "c", "a"] && sorts.customOrder[pinKey] == nil
        && mrg(["a", "b", "c", "d"], ["c", "a"]) == ["c", "d", "a", "b"]
        && mrg(["hidden", "a", "b"], ["b", "a"]) == ["hidden", "b", "a"])
  }

  @Test func selectionDropsNavigationAndMarkers() {
    let order = ["a", "b", "c", "d", "e"]
    var sel = SidebarBulkSelection()
    sel.begin()
    sel.toggle("b", extending: false, order: order)
    sel.toggle("d", extending: true, order: order)
    let range1 = sel.ids == ["b", "c", "d"]
    sel.toggle("a", extending: true, order: order)
    sel.toggle("c", extending: false, order: order)
    let range2 = sel.ids == ["a", "b", "d"] && sel.anchor == "c"
    sel.clear()
    let cleared = sel.isActive && sel.ids.isEmpty && sel.anchor == nil
    sel.end()
    let (alpha, beta) = (
      SessionProject(id: "p1", name: "Alpha", sessionIds: ["filed"], projectID: "p1"),
      SessionProject(id: "p2", name: "Beta", sessionIds: [], projectID: "p2")
    )
    let (loose, pinned, filed) = (
      sum("loose", "Loose"), sum("pin", "Pin", pinned: true), sum("filed", "Filed")
    )
    let dropsOK =
      ([
        (loose, nil, false, .project(alpha), .move(to: alpha, unpin: false)),
        (filed, alpha, false, .project(alpha), .none),
        (filed, alpha, false, .project(beta), .move(to: beta, unpin: false)),
        (pinned, nil, false, .project(alpha), .move(to: alpha, unpin: true)),
        (loose, nil, true, .project(alpha), .none), (loose, nil, false, .pinned, .pin(slotOf: nil)),
        (pinned, nil, false, .pinned, .none),
        (filed, alpha, false, .sessions, .ungroup(unpin: false)),
        (pinned, nil, false, .sessions, .unpin),
      ] as [(SessionSummary, SessionProject?, Bool, SidebarDropTarget, SidebarDropAction)])
      .allSatisfy {
        SidebarDropAction.resolve(session: $0.0, project: $0.1, isShared: $0.2, target: $0.3)
          == $0.4
      }
    let (projs, allNav, colNav) = (
      ["a", "b", "c"].map { proj($0) },
      Nav.sessionIDs(PreviewData.sidebar, collapsed: [], expandedProjects: ["proj_gitspoke"]),
      Nav.sessionIDs(PreviewData.sidebar, collapsed: ["Pinned", "Shared"], expandedProjects: [])
    )
    let live = [sum("p", pinned: true), sum("n"), sum("c"), sum("a"), sum("b")]
    let mState = SidebarViewState(list: PreviewData.sessionList, rowInfo: PreviewData.rowInfo)
    let mRows = mState.list.sessions.map(mState.rowContent)
    func drag(_ txt: String) -> SidebarDragItem? { SidebarDragItem(payload: txt) }
    func mov(_ id: String, _ dir: ProjectMove) -> [String] {
      SessionProject.moved(projs, id: id, dir).map(\.id)
    }
    func step(_ from: String?, _ delta: Int, _ list: [String] = order) -> String? {
      Nav.step(from: from, by: delta, in: list)
    }
    func act(_ state: SessionAttentionState) -> SidebarMarker? {
      SidebarMarker.activity(state, backgroundOnly: true, unread: true, requests: 0)
    }
    #expect(
      range1 && range2 && cleared && !sel.isActive && dropsOK
        && drag(SidebarDragItem.session("s1").payload) == .session("s1")
        && drag(SidebarDragItem.project("p1").payload) == .project("p1") && drag("plain") == nil
        && SessionProject.reordered(projs, moving: "c", onto: "a").map(\.id) == ["c", "a", "b"]
        && mov("b", .upOne) == ["b", "a", "c"] && mov("a", .bottom) == ["b", "c", "a"]
        && mov("a", .upOne).isEmpty && step("e", 1) == "a" && step("a", -1) == "e"
        && step(nil, 1) == "a" && step("a", 1, ["a"]) == nil && allNav.first == "sess_p1"
        && allNav.contains("sess_a2") && !allNav.contains("sess_w1") && !colNav.contains("sess_p1")
        && !colNav.contains("sess_a4")
        && SidebarBehavior.holding(live, order: ["p": 0, "a": 1, "b": 2, "c": 3]).map(\.id) == [
          "p", "n", "a", "b", "c",
        ] && SidebarMarker.strongest(mRows) == .needsYou(requests: 2)
        && SidebarMarker.strongest(mRows.filter { $0.session.attention != .needsYou }) == .working
        && act(.working) == .unread && act(.failed) == .failed)
  }

  @Test func emptyStatesPagingRepoDraftAndArchiveDecision() throws {
    func emptySt(
      _ sessions: [SessionSummary] = [], _ projects: [SessionProject] = [],
      filter: SessionFilter? = nil, show: SessionShowScope = .all, phase: SessionListPhase = .loaded
    ) -> SidebarViewState {
      var val = side(sessions, phase: phase)
      (val.projects, val.quickFilter, val.display.show) = (projects, filter, show)
      return val
    }
    let (work, pageSize, wtIDs) = (proj("p", "Work"), Paging.pageSize, Set(["a"]))
    let emptyOK =
      ([
        (emptySt([sum("b", "B")], filter: .running), "x", .nothing),
        (emptySt(filter: .running), "", .filteredOut("Nothing is running")),
        (emptySt(filter: .needsResponse), "", .filteredOut("Nothing needs you")),
        (emptySt(filter: .running), "q", .noMatches("q")), (emptySt([], [work]), "", .nothing),
        (emptySt([], [work]), "zebra", .noMatches("zebra")),
        (emptySt([], [work], show: .archived), "", .empty("No archived sessions")),
        (emptySt(phase: .loading), "", .loading), (emptySt(), "", .empty("No sessions")),
      ] as [(SidebarViewState, String, SidebarEmptyState.Content)]).allSatisfy {
        SidebarEmptyState.content(state: $0.0, searchText: $0.1) == $0.2
      }
    let pageOK = [
      (pageSize * 4, 0, nil as Int?, pageSize), (pageSize * 4, pageSize * 2, nil, pageSize * 2),
      (500, Paging.all, nil, 500), (pageSize * 4, 0, pageSize, pageSize * 2),
      (pageSize * 4, 0, pageSize * 2 + 3, pageSize * 3),
    ].allSatisfy { Paging.visibleCount(count: $0.0, shown: $0.1, selectedIndex: $0.2) == $0.3 }
    let archOK = [
      (false, "true" as String?, ArchiveWorktreeDecision.archive(deletingWorktrees: [])),
      (true, "true", .archive(deletingWorktrees: wtIDs)),
      (true, "false", .archive(deletingWorktrees: [])),
      (true, nil, .ask(worktreeSessionIDs: wtIDs)),
    ].allSatisfy {
      ArchiveWorktreeDecision.resolve(
        worktreeSessionIDs: wtIDs, cleanupSupported: $0.0, preference: $0.1) == $0.2
    }
    try withScratchDefaults("show-all") { defs in
      ProjectShowAll.set("work", true, in: defs)
      ProjectShowAll.set("home", true, in: defs)
      ProjectShowAll.set("home", false, in: defs)
      let (budget, choices) = (
        SidebarAutoLoads(),
        [
          ProjectRunChoice(id: "mac", title: "Mac"),
          ProjectRunChoice(id: "__sandbox__:modal", title: "Modal", isSandbox: true),
        ]
      )
      var draft = ProjectRepositoryDraft()
      draft.targetID = "mac"
      let macOff = !draft.startsFromRepository(choices)
      draft.fromRepository = true
      let repoOn = draft.startsFromRepository(choices)
      (draft.fromRepository, draft.targetID) = (false, "__sandbox__:modal")
      #expect(
        emptyOK && pageOK && archOK && ProjectShowAll.shows("work", in: defs)
          && !ProjectShowAll.shows("home", in: defs)
          && ProjectShowAll.shown("work", in: defs) == Paging.all
          && (0..<4).map { _ in budget.take(in: "all") } == [true, true, true, false]
          && budget.take(in: "mine") && macOff && repoOn && draft.startsFromRepository(choices))
    }
  }

  @Test func familyOrderingSectionsAndPaging() throws {
    let createdAt: (SessionSummary) -> Int64 = { Fam.created[$0.id] ?? 0 }
    let missingRep = SessionFamilyInfo(id: "src", representativeID: "gone")
    let (fallback, cMap, ordered) = (
      ["zed", "src", "alpha", "late"].map { sum($0, family: missingRep) },
      ["zed": Int64(10), "src": 10, "alpha": 10, "late": 5],
      Fams.ordered(Fam.sessions, createdAt: createdAt)
    )
    var (pinCntSt, pinned, shared) = (Fam.pinnedState, Fam.pinnedState, Fam.state())
    let work = proj("work", "Work", ["impl", "solo", "coord", "review"])
    pinCntSt.list.sessions.append(sum("lone", "Lone", pinned: true))
    pinned.projects = [proj("work", "Work", ["impl", "review"])]
    shared.projects = [work]
    shared.rowInfo["other", default: SessionRowInfo()].isShared = true
    shared.list.sessions.append(sum("other", "Theirs", updatedAt: 1))
    let (loaded, grp, pinSecs) = (
      { (id: String) in id == "coord" ? "Loaded coordinator" : nil },
      ["impl": "B", "coord": "C", "review": "A", "solo": "S"], Sec.sections(pinned)
    )
    let legacy = Fam.state([
      Fam.coordinator, Fam.member("impl", "Impl", updatedAt: 900, isPinned: true), Fam.solo,
      Fam.review,
    ])
    let loose = (1..<Paging.pageSize).map { sum("s\($0)", "S\($0)", updatedAt: Int64(2000 - $0)) }
    var paged = Fam.state(loose + [Fam.coordinator, Fam.implementation, Fam.review])
    paged.projects = [proj("work", "Work", loose.map(\.id) + ["coord", "impl", "review"])]
    let rulesOK = [
      (Fams.GroupRule.head, ["coord": "C", "impl": "C", "review": "C", "solo": "S"]),
      (.first, ["coord": "B", "impl": "B", "review": "B", "solo": "S"]),
      (
        .earliest(order: ["A", "B", "C"]), ["coord": "A", "impl": "A", "review": "A", "solo": "S"]
      ),
    ].allSatisfy {
      Fams.groupTitles(Fam.sessions, rule: $0.0, createdAt: createdAt, title: { grp[$0.id] ?? "" })
        == $0.1
    }
    func ids(_ list: [SessionSummary]) -> [String] { Fam.ids(list) }
    func bread(_ item: SessionSummary) -> PaletteBreadcrumb? {
      PaletteBreadcrumb.nested(item, project: "Work", loadedTitle: loaded)
    }
    func nav(_ shown: [String: Int] = [:]) -> [String] {
      Nav.sessionIDs(paged, collapsed: [], expandedProjects: ["work"], shownInProject: shown)
    }
    #expect(
      ids(Fams.groups(Fam.sessions, createdAt: createdAt)[Fam.familyID] ?? []) == [
        "coord", "impl", "review",
      ]
        && ids(Fams.groups(fallback) { cMap[$0.id] ?? 0 }["src"] ?? []) == [
          "late", "src", "alpha", "zed",
        ] && ids(ordered) == ["coord", "impl", "review", "solo"]
        && ids(
          Fams.ordered(
            [Fam.solo, Fam.review, Fam.coordinator, Fam.implementation], createdAt: createdAt)) == [
            "solo", "coord", "impl", "review",
          ]
        && ids(Fams.visible(ordered) { $0 == Fam.familyID }) == ["coord", "solo"]
        && ids(Fams.visible(ordered) { _ in false }) == ["coord", "impl", "review", "solo"]
        && Fams.pinnedIDs(Fam.pinnedState.list.sessions) == ["coord", "impl", "review"]
        && Fams.pinnedIDs([
          Fam.coordinator, Fam.member("impl", "Impl", updatedAt: 900, isPinned: true), Fam.solo,
        ]).isEmpty && pinCntSt.pinnedCount == 2
        && !Fams.canMoveTogether([Fam.implementation, Fam.solo])
        && Fams.canMoveTogether([Fam.coordinator, Fam.implementation, Fam.solo])
        && Fam.implementation.nestedUnder == "coord" && Fam.coordinator.nestedUnder == nil
        && bread(Fam.implementation) == PaletteBreadcrumb(project: "Work", parent: "Coordinator")
        && bread(Fam.coordinator) == nil && pinSecs.first?.isPinned == true
        && ids(pinSecs.first?.sessions ?? []) == ["coord", "impl", "review"]
        && Sec.sessions(of: pinned.projects[0], in: pinned).isEmpty
        && ids(pinSecs.last?.sessions ?? []) == ["solo"]
        && !Sec.sections(legacy).contains { $0.isPinned }
        && ids(Sec.sections(legacy).last?.sessions ?? []) == ["coord", "impl", "review", "solo"]
        && ids(Sec.sessions(of: work, in: shared)) == ["coord", "impl", "review", "solo"]
        && ids(Sec.sections(shared).first { $0.title == "Shared" }?.sessions ?? []) == ["other"]
        && nav() == loose.map(\.id) + ["coord"]
        && nav(["work": Paging.pageSize * 2]) == loose.map(\.id) + ["coord", "impl", "review"]
        && rulesOK)
  }

  @Test func familyStatusDatesDropsDisclosureAndNests() throws {
    let (work, home, day, nowTS) = (
      proj("work", "Work", ["impl", "solo", "coord", "review"]), proj("home", "Home"),
      Int64(86_400), Int64(40 * 86_400 + 43_200)
    )
    var (status, utc) = (
      Fam.state([
        Fam.implementation, Fam.solo, Fam.coordinator,
        Fam.member("review", "Review", updatedAt: 300, attention: .needsYou),
      ]), Calendar(identifier: .gregorian)
    )
    (status.display.groupBy, utc.timeZone) = (.status, try #require(TimeZone(identifier: "UTC")))
    var timed = Fam.state([
      Fam.member("impl", "Impl", updatedAt: nowTS - 60),
      Fam.member("coord", "Coord", updatedAt: nowTS - 20 * day),
    ])
    (timed.list.now, timed.rowInfo, timed.display.groupBy) = (
      Date(timeIntervalSince1970: TimeInterval(nowTS)),
      [
        "coord": .init(harness: "claude-code", createdAt: nowTS - 20 * day),
        "impl": .init(harness: "codex", createdAt: nowTS - 60),
      ], .created
    )
    let createdTitle = Sec.sections(timed, calendar: utc).first?.title
    timed.display.groupBy = .updated
    let originFam = SessionFamilyInfo(id: "origin", representativeID: "coord")
    var custom = Fam.state([
      Fam.member("impl", "Impl", updatedAt: 900, family: originFam), Fam.solo,
      Fam.member("coord", "Coord", updatedAt: 500, family: originFam),
    ])
    (custom.projects, custom.groupSorts) = (
      [work],
      GSorts(
        chosen: [GGrp.project("work").key: .custom],
        customOrder: [GGrp.project("work").key: ["solo", "origin"]])
    )
    var (dropSt, dropCalls, dropActs) = (
      Fam.pinnedState, [] as [String], SidebarActions(sessions: SessionListActions())
    )
    dropSt.projects = [home]
    dropSt.list.sessions.append(sum("lone", "Lone", pinned: true))
    (dropActs.dropSession, dropActs.reorderGroup) = (
      { dropCalls.append("drop \($0.id) \($1)") },
      { dropCalls.append("order \($0.key) \($1.joined(separator: ","))") }
    )
    let handler = SidebarDropHandler(state: dropSt, actions: dropActs)
    var (discSt, layouts) = (Fam.state(), SidebarSectionLayouts())
    (discSt.display.groupBy, discSt.list.unreadIds) = (.status, ["impl"])
    func famLayout() throws -> SidebarFamilyLayout {
      let sec = try #require(Sec.sections(discSt).first { $0.sessions.contains(Fam.coordinator) })
      layouts.update(discSt) { key, col in
        if col {
          discSt.collapsedFamilies.insert(key)
        } else {
          discSt.collapsedFamilies.remove(key)
        }
      }
      return layouts.layout(sec, state: discSt)
    }
    if case .head(_, let collapse) = try famLayout().family(of: Fam.coordinator) { collapse() }
    discSt.list.unreadIds = []
    for grp in [SessionGrouping.status, .updated, .created, .harness, .default] {
      discSt.display.groupBy = grp
      let (vis, nav) = (
        try famLayout().visible, Nav.sessionIDs(discSt, collapsed: [], expandedProjects: [])
      )
      #expect(
        !vis.contains(Fam.implementation) && nav.contains("coord") && !nav.contains("impl")
          && !nav.contains("review"))
    }
    if case .head(_, let expand) = try famLayout().family(of: Fam.coordinator) { expand() }
    (discSt.display.groupBy, discSt.list.unreadIds) = (.status, ["impl"])
    let team = SessionFamilyInfo(
      id: "team", representativeID: "lead", representativeTitle: "Team lead")
    let (lead, helper) = (
      Fam.member("lead", "Team lead", updatedAt: 400, family: team),
      Fam.member("helper", "Helper", updatedAt: 800, family: team)
    )
    let (arch, theirs, far) = (
      sum("old", "Old", archived: true, family: .init(id: "old", representativeID: "old")),
      sum("theirs", "Theirs", family: .init(id: "theirs")),
      sum(
        "far", "Lead review",
        family: .init(id: "far", representativeID: "far", representativeTitle: "Far"))
    )
    let (all, results, visAfter) = (
      [helper, Fam.implementation, Fam.solo, lead, Fam.coordinator, arch, theirs],
      NestSearchResults(found: [far, helper], query: "LEAD"), try famLayout().visible
    )
    func nest(_ item: SessionSummary) -> [String] {
      Fams.nestDestinations(for: item, among: all, isShared: { $0 == "theirs" }).map(\.id)
    }
    func pick(_ qry: String) -> [String] {
      NestPickerSheet.destinations(
        for: Fam.solo, local: [lead, Fam.coordinator], results: results, query: qry,
        isShared: { _ in false }
      ).map(\.id)
    }
    #expect(
      Fam.ids(Sec.sections(status).first { $0.title == "Needs attention" }?.sessions ?? []) == [
        "coord", "impl", "review",
      ] && createdTitle == "Created in the last 30 days"
        && Sec.sections(timed, calendar: utc).first?.title == "Updated today"
        && Fam.ids(Sec.sessions(of: work, in: custom)) == ["solo", "coord", "impl"]
        && !handler.drop(.session("impl"), on: .project(home))
        && handler.drop(.session("lone"), on: .pinSlot("coord"))
        && handler.drop(.session("coord"), on: .project(home))
        && dropCalls == [
          "order pinned lone,coord", "drop coord \(SidebarDropAction.move(to: home, unpin: true))",
        ] && visAfter.contains(Fam.implementation) && nest(Fam.solo) == ["lead", "coord"]
        && nest(Fam.review) == ["lead"] && pick(" LEAD ") == ["lead", "far"]
        && pick("lea") == ["lead"])
  }
}
