import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias SessionSummary = OmnigentUIComponents.SessionSummary

@Suite("Sidebar grouping, sorting, families, selection & paging rules")
@MainActor
struct SidebarRulesAndModelTests {
  private typealias Fam = FamilyFixture
  private func sum(
    _ id: String, _ title: String? = nil, updatedAt: Int64 = 0, pinned: Bool = false,
    archived: Bool = false, family: SessionFamilyInfo? = nil
  ) -> SessionSummary {
    SessionSummary(
      id: id, title: title ?? id, updatedAt: updatedAt, isPinned: pinned, isArchived: archived,
      family: family)
  }
  private func proj(_ id: String, _ name: String? = nil, _ ids: [String] = []) -> SessionProject {
    SessionProject(id: id, name: name ?? id, sessionIds: ids)
  }

  @Test func sectionsBucketsPruningAndInlineRename() throws {
    var run = sum("run", "Scheduled run", updatedAt: 1100)
    run.isAutomationRun = true
    let (archived, draft, pin, oldPin) = (
      sum("archived", "Archived", updatedAt: 1200, archived: true),
      sum("draft", "Draft", updatedAt: 850),
      sum("pin", "Pinned", updatedAt: 800, pinned: true),
      sum("old-pin", "Older pin", updatedAt: 10, pinned: true)
    )
    var recentState = Fam.state([oldPin, pin, archived, run, draft] + Fam.sessions)
    (recentState.nestedDrafts[draft.id], recentState.projects) = (
      Fam.coordinator.id, [proj("project", "Project", [Fam.solo.id])]
    )
    var grouped = PreviewData.sidebar
    grouped.display.groupBy = .status
    let statusSecs = SidebarSections.sections(grouped)
    let byTitle = Dictionary(
      uniqueKeysWithValues: statusSecs.map { ($0.title, $0.sessions.map(\.id)) })
    grouped.list.sessions.removeAll { $0.attention == .working }
    let emptyWorking =
      SidebarSections.sections(grouped).first { $0.title == "Working" }?.sessions.isEmpty == true
    grouped.display.groupBy = .updated
    let updatedTitles = SidebarSections.sections(grouped).map(\.title)
    grouped.display.groupBy = .harness
    let harness = SidebarSections.sections(grouped).dropFirst().map(\.title)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let now = try #require(cal.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 9)))
    let day = { (ago: Int) in
      cal.date(byAdding: .day, value: -ago, to: cal.startOfDay(for: now)) ?? now
    }
    let bucket = SidebarSections.DateBuckets(now: now, calendar: cal).bucket(for:)
    let workGroup = SessionGroup.project("work")
    func pruneState(_ edit: (inout SidebarViewState) -> Void = { _ in }) -> SidebarViewState {
      var state = SidebarViewState(list: SessionListViewState(sessions: [sum("a", "A")]))
      (state.projects, state.projectSort, state.paging.loadedProjects) = (
        [proj("work", "Work", ["a"])], .manual, ["work"]
      )
      edit(&state)
      return state
    }
    let saved = SessionGroupSorts(
      chosen: [workGroup.key: .custom, SessionGroup.project("del").key: .name],
      customOrder: [workGroup.key: ["left", "a"]])
    var (pruned, searching) = (saved, saved)
    pruned.prune(to: pruneState(), isSearching: false)
    searching.prune(to: pruneState(), isSearching: true)
    let keptPrunes =
      ([
        { $0.quickFilter = .running }, { $0.display.show = .archived },
        { $0.paging.loadedProjects = [] }, { $0.paging.projectsWithMore = ["work"] },
      ] as [(inout SidebarViewState) -> Void]).allSatisfy { edit in
        var kept = saved
        kept.prune(to: pruneState(edit), isSearching: false)
        return kept.customOrder == saved.customOrder && kept.chosen == [workGroup.key: .custom]
      }
    let rows = ["a", "b", "c"].map { sum($0) }
    let decoded = try JSONDecoder().decode(
      SessionGroupSorts.self, from: try JSONEncoder().encode(saved))
    var (edit, sample) = (SidebarInlineEdit(), PreviewData.sessions[0])
    sample.title = "Old"
    edit.begin(sample)
    edit.text = "  New  "
    let renamedOK = edit.finish()?.title == "New" && edit.session == nil && edit.finish() == nil
    let badEditsOK = [
      "   ", "Old", String(repeating: "x", count: SessionDialogs.maxTitleLength + 1),
    ].allSatisfy { bad in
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
      SidebarSections.recents(recentState).map(\.id) == ["pin", "solo", "coord", "old-pin"]
        && SidebarSections.recents(recentState, limit: 2).map(\.id) == ["pin", "solo"]
        && statusSecs.map(\.title) == ["Pinned", "Needs attention", "Unread", "Working", "Done"]
        && byTitle["Pinned"] == ["sess_p1"] && byTitle["Needs attention"] == ["sess_a2", "sess_a3"]
        && byTitle["Unread"] == ["sess_y1"] && statusSecs[1].showsDisplayMenu && emptyWorking
        && updatedTitles == [
          "Pinned", "Updated today", "Updated yesterday", "Updated in the last 7 days",
          "Updated in the last 30 days", "Updated earlier",
        ] && harness == harness.sorted { $0.localizedCompare($1) == .orderedAscending }
        && [
          (day(0), "today"), (day(0).addingTimeInterval(-1), "yesterday"),
          (day(7), "in the last 7 days"), (day(8), "in the last 30 days"),
          (day(30), "in the last 30 days"), (day(30).addingTimeInterval(-1), "earlier"),
        ].allSatisfy { bucket($0.0) == $0.1 }
        && pruned
          == SessionGroupSorts(
            chosen: [workGroup.key: .custom], customOrder: [workGroup.key: ["a"]])
        && keptPrunes && searching.customOrder == saved.customOrder
        && rows.moved("c", .upOne).map(\.id) == ["a", "c", "b"]
        && rows.moved("a", .bottom).map(\.id) == ["b", "c", "a"]
        && rows.moved("a", .upOne).isEmpty
        && rows.reordered(moving: "a", onto: "c").map(\.id) == ["b", "c", "a"] && decoded == saved
        && renamedOK && badEditsOK && edit.session?.id == "second" && edit.text == "Second")
  }

  @Test func groupSortingPruningCodableAndInlineRename() throws {
    let (work, home) = (
      proj("work", "Work", ["w3", "w2", "w1"]), proj("home", "Home", ["h2", "h1"])
    )
    let (workGroup, homeGroup) = (SessionGroup.project("work"), SessionGroup.project("home"))
    var sortState = SidebarViewState(
      list: SessionListViewState(sessions: [
        sum("p1", "Zebra", updatedAt: 10, pinned: true),
        sum("p2", "apple", updatedAt: 30, pinned: true),
        sum("p3", "Mango", updatedAt: 20, pinned: true),
        sum("w3", "Charlie", updatedAt: 9), sum("w2", "alpha", updatedAt: 8),
        sum("h2", "Kiwi", updatedAt: 7), sum("w1", "Bravo", updatedAt: 6),
        sum("h1", "Fig", updatedAt: 5),
      ]))
    sortState.projects = [work, home]
    sortState.rowInfo = [
      "p1": .init(createdAt: 300), "p2": .init(createdAt: 100), "p3": .init(createdAt: 200),
      "w1": .init(createdAt: 900), "w2": .init(createdAt: 100),
    ]
    func ids(_ group: SessionGroup, _ state: SidebarViewState) -> [String] {
      SidebarSections.rows(of: group, in: state).map(\.id)
    }
    #expect(
      sortState.sort(of: .pinned) == .custom && sortState.sort(of: workGroup) == .recent
        && ids(.pinned, sortState) == ["p1", "p2", "p3"]
        && ids(workGroup, sortState) == ["w3", "w2", "w1"]
        && ids(.project("gone"), sortState).isEmpty)
    sortState.display.sortBy = .created
    #expect(
      ids(.pinned, sortState) == ["p1", "p3", "p2"]
        && ids(workGroup, sortState) == ["w3", "w2", "w1"])
    sortState.display.sortBy = .updated
    let ties = ["b", "a", "c"].map { sum($0, "Same", updatedAt: 5) }
    for (sort, wantPin, wantWork) in [
      (SessionGroupSort.recent, ["p2", "p3", "p1"], ["w3", "w2", "w1"]),
      (.name, ["p2", "p3", "p1"], ["w2", "w1", "w3"]),
      (.created, ["p1", "p3", "p2"], ["w1", "w2", "w3"]),
    ] {
      sortState.groupSorts.chosen = [SessionGroup.pinned.key: sort, workGroup.key: sort]
      #expect(
        ids(.pinned, sortState) == wantPin && ids(workGroup, sortState) == wantWork
          && ids(homeGroup, sortState) == ["h2", "h1"]
          && sort.ordered(ties, createdAt: { _ in 1 }, custom: []).map(\.id) == ["b", "a", "c"])
    }
    sortState.groupSorts.chosen = [workGroup.key: .custom, SessionGroup.pinned.key: .custom]
    sortState.groupSorts.customOrder = [
      workGroup.key: ["w1", "left", "w3"], SessionGroup.pinned.key: ["p3", "p2", "p1"],
    ]
    #expect(
      ids(workGroup, sortState) == ["w2", "w1", "w3"]
        && ids(.pinned, sortState) == ["p1", "p2", "p3"])
    sortState.groupSorts.chosen = [SessionGroup.pinned.key: .name, workGroup.key: .name]
    var sorts = SessionGroupSorts()
    sorts.choose(.custom, for: workGroup, shown: ["b", "a"])
    sorts.choose(.recent, for: workGroup, shown: ["a", "b"])
    sorts.choose(.custom, for: workGroup, shown: ["a", "b"])
    #expect(sorts.customOrder == [workGroup.key: ["b", "a"]])
    sorts.reorder(workGroup, shown: ["b", "c", "a"])
    sorts.reorder(.pinned, shown: ["p2", "p1"])
    #expect(
      SidebarNavigationOrder.sessionIDs(
        sortState, collapsed: [], expandedProjects: ["work"], shownInProject: ["work": 10])
        == ["p2", "p3", "p1", "w2", "w1", "w3"]
        && SidebarArrangement(sortState)
          != SidebarArrangement(SidebarViewState(list: sortState.list))
        && SessionGroupSorts(chosen: [workGroup.key: .name]).followsRows
        && !SessionGroupSorts(chosen: [workGroup.key: .recent]).followsRows
        && GroupSortChoice.choices(sortState).map(\.id) == [.pinned, workGroup, homeGroup]
        && sorts.customOrder[workGroup.key] == ["b", "c", "a"]
        && sorts.customOrder[SessionGroup.pinned.key] == nil
        && SessionGroupSorts.merged(stored: ["a", "b", "c", "d"], shown: ["c", "a"]) == [
          "c", "d", "a", "b",
        ]
        && SessionGroupSorts.merged(stored: ["hidden", "a", "b"], shown: ["b", "a"]) == [
          "hidden", "b", "a",
        ])
  }

  @Test func selectionDropsNavigationAndMarkers() {
    let order = ["a", "b", "c", "d", "e"]
    var sel = SidebarBulkSelection()
    sel.begin()
    sel.toggle("b", extending: false, order: order)
    sel.toggle("d", extending: true, order: order)
    #expect(sel.ids == ["b", "c", "d"])
    sel.toggle("a", extending: true, order: order)
    sel.toggle("c", extending: false, order: order)
    #expect(sel.ids == ["a", "b", "d"] && sel.anchor == "c")
    sel.clear()
    #expect(sel.isActive && sel.ids.isEmpty && sel.anchor == nil)
    sel.end()
    #expect(!sel.isActive)
    let alpha = SessionProject(id: "p1", name: "Alpha", sessionIds: ["filed"], projectID: "p1")
    let beta = SessionProject(id: "p2", name: "Beta", sessionIds: [], projectID: "p2")
    let (loose, pinned, filed) = (
      sum("loose", "Loose"), sum("pin", "Pin", pinned: true), sum("filed", "Filed")
    )
    for (session, project, shared, target, want):
      (SessionSummary, SessionProject?, Bool, SidebarDropTarget, SidebarDropAction) in [
        (loose, nil, false, .project(alpha), .move(to: alpha, unpin: false)),
        (filed, alpha, false, .project(alpha), .none),
        (filed, alpha, false, .project(beta), .move(to: beta, unpin: false)),
        (pinned, nil, false, .project(alpha), .move(to: alpha, unpin: true)),
        (loose, nil, true, .project(alpha), .none),
        (loose, nil, false, .pinned, .pin(slotOf: nil)), (pinned, nil, false, .pinned, .none),
        (filed, alpha, false, .sessions, .ungroup(unpin: false)),
        (pinned, nil, false, .sessions, .unpin),
      ]
    {
      #expect(
        SidebarDropAction.resolve(
          session: session, project: project, isShared: shared, target: target) == want)
    }
    let projs = ["a", "b", "c"].map { proj($0) }
    let allNav = SidebarNavigationOrder.sessionIDs(
      PreviewData.sidebar, collapsed: [], expandedProjects: ["proj_gitspoke"])
    let colNav = SidebarNavigationOrder.sessionIDs(
      PreviewData.sidebar, collapsed: ["Pinned", "Shared"], expandedProjects: [])
    let live = [sum("p", pinned: true), sum("n"), sum("c"), sum("a"), sum("b")]
    let markerState = SidebarViewState(list: PreviewData.sessionList, rowInfo: PreviewData.rowInfo)
    let markerRows = markerState.list.sessions.map(markerState.rowContent)
    #expect(
      SidebarDragItem(payload: SidebarDragItem.session("s1").payload) == .session("s1")
        && SidebarDragItem(payload: SidebarDragItem.project("p1").payload) == .project("p1")
        && SidebarDragItem(payload: "plain") == nil
        && SessionProject.reordered(projs, moving: "c", onto: "a").map(\.id) == ["c", "a", "b"]
        && SessionProject.moved(projs, id: "b", .upOne).map(\.id) == ["b", "a", "c"]
        && SessionProject.moved(projs, id: "a", .bottom).map(\.id) == ["b", "c", "a"]
        && SessionProject.moved(projs, id: "a", .upOne).isEmpty
        && SidebarNavigationOrder.step(from: "e", by: 1, in: order) == "a"
        && SidebarNavigationOrder.step(from: "a", by: -1, in: order) == "e"
        && SidebarNavigationOrder.step(from: nil, by: 1, in: order) == "a"
        && SidebarNavigationOrder.step(from: "a", by: 1, in: ["a"]) == nil
        && allNav.first == "sess_p1" && allNav.contains("sess_a2") && !allNav.contains("sess_w1")
        && !colNav.contains("sess_p1") && !colNav.contains("sess_a4")
        && SidebarBehavior.holding(live, order: ["p": 0, "a": 1, "b": 2, "c": 3]).map(\.id) == [
          "p", "n", "a", "b", "c",
        ] && SidebarMarker.strongest(markerRows) == .needsYou(requests: 2)
        && SidebarMarker.strongest(markerRows.filter { $0.session.attention != .needsYou })
          == .working
        && SidebarMarker.activity(.working, backgroundOnly: true, unread: true, requests: 0)
          == .unread
        && SidebarMarker.activity(.failed, backgroundOnly: true, unread: true, requests: 0)
          == .failed
    )
  }

  @Test func emptyStatesPagingRepoDraftAndArchiveDecision() throws {
    func emptyState(
      _ sessions: [SessionSummary] = [], _ projects: [SessionProject] = [],
      filter: SessionFilter? = nil, show: SessionShowScope = .all,
      phase: SessionListPhase = .loaded
    ) -> SidebarViewState {
      var state = SidebarViewState(list: SessionListViewState(sessions: sessions, phase: phase))
      (state.projects, state.quickFilter, state.display.show) = (projects, filter, show)
      return state
    }
    let work = proj("p", "Work")
    for (state, query, want) in [
      (emptyState([sum("b", "B")], filter: .running), "x", .nothing),
      (emptyState(filter: .running), "", .filteredOut("Nothing is running")),
      (emptyState(filter: .needsResponse), "", .filteredOut("Nothing needs you")),
      (emptyState(filter: .running), "q", .noMatches("q")),
      (emptyState([], [work]), "", .nothing),
      (emptyState([], [work]), "zebra", .noMatches("zebra")),
      (emptyState([], [work], show: .archived), "", .empty("No archived sessions")),
      (emptyState(phase: .loading), "", .loading), (emptyState(), "", .empty("No sessions")),
    ] as [(SidebarViewState, String, SidebarEmptyState.Content)] {
      #expect(SidebarEmptyState.content(state: state, searchText: query) == want)
    }
    let pageSize = ProjectFolderPaging.pageSize
    for (count, shown, selected, want) in [
      (pageSize * 4, 0, nil as Int?, pageSize), (pageSize * 4, pageSize * 2, nil, pageSize * 2),
      (500, ProjectFolderPaging.all, nil, 500), (pageSize * 4, 0, pageSize, pageSize * 2),
      (pageSize * 4, 0, pageSize * 2 + 3, pageSize * 3),
    ] {
      #expect(
        ProjectFolderPaging.visibleCount(count: count, shown: shown, selectedIndex: selected)
          == want)
    }
    try withScratchDefaults("show-all") { defaults in
      ProjectShowAll.set("work", true, in: defaults)
      ProjectShowAll.set("home", true, in: defaults)
      ProjectShowAll.set("home", false, in: defaults)
      let budget = SidebarAutoLoads()
      let choices = [
        ProjectRunChoice(id: "mac", title: "Mac"),
        ProjectRunChoice(id: "__sandbox__:modal", title: "Modal", isSandbox: true),
      ]
      var repoDraft = ProjectRepositoryDraft()
      repoDraft.targetID = "mac"
      #expect(
        ProjectShowAll.shows("work", in: defaults) && !ProjectShowAll.shows("home", in: defaults)
          && ProjectShowAll.shown("work", in: defaults) == ProjectFolderPaging.all
          && (0..<4).map { _ in budget.take(in: "all") } == [true, true, true, false]
          && budget.take(in: "mine") && !repoDraft.startsFromRepository(choices))
      repoDraft.fromRepository = true
      #expect(repoDraft.startsFromRepository(choices))
      (repoDraft.fromRepository, repoDraft.targetID) = (false, "__sandbox__:modal")
      #expect(repoDraft.startsFromRepository(choices))
    }
    let wtIDs: Set<String> = ["a"]
    for (supported, pref, want) in [
      (false, "true" as String?, ArchiveWorktreeDecision.archive(deletingWorktrees: [])),
      (true, "true", .archive(deletingWorktrees: wtIDs)),
      (true, "false", .archive(deletingWorktrees: [])),
      (true, nil, .ask(worktreeSessionIDs: wtIDs)),
    ] {
      #expect(
        ArchiveWorktreeDecision.resolve(
          worktreeSessionIDs: wtIDs, cleanupSupported: supported, preference: pref) == want)
    }
  }

  @Test func familyOrderingSectionsAndPaging() throws {
    let createdAt: (SessionSummary) -> Int64 = { Fam.created[$0.id] ?? 0 }
    let missingRep = SessionFamilyInfo(id: "src", representativeID: "gone")
    let fallbackMembers = ["zed", "src", "alpha", "late"].map { sum($0, family: missingRep) }
    let createdMap: [String: Int64] = ["zed": 10, "src": 10, "alpha": 10, "late": 5]
    let ordered = SidebarFamilies.ordered(Fam.sessions, createdAt: createdAt)
    var pinCountState = Fam.pinnedState
    pinCountState.list.sessions.append(sum("lone", "Lone", pinned: true))
    let loaded = { (id: String) in id == "coord" ? "Loaded coordinator" : nil }
    let grp: [String: String] = ["impl": "B", "coord": "C", "review": "A", "solo": "S"]
    let work = proj("work", "Work", ["impl", "solo", "coord", "review"])
    var pinned = Fam.pinnedState
    pinned.projects = [proj("work", "Work", ["impl", "review"])]
    let pinSecs = SidebarSections.sections(pinned)
    let legacy = Fam.state([
      Fam.coordinator, Fam.member("impl", "Impl", updatedAt: 900, isPinned: true), Fam.solo,
      Fam.review,
    ])
    var shared = Fam.state()
    shared.projects = [work]
    shared.rowInfo["other", default: SessionRowInfo()].isShared = true
    shared.list.sessions.append(sum("other", "Theirs", updatedAt: 1))
    let loose = (1..<ProjectFolderPaging.pageSize).map {
      sum("s\($0)", "S\($0)", updatedAt: Int64(2000 - $0))
    }
    var paged = Fam.state(loose + [Fam.coordinator, Fam.implementation, Fam.review])
    paged.projects = [proj("work", "Work", loose.map(\.id) + ["coord", "impl", "review"])]
    #expect(
      Fam.ids(SidebarFamilies.groups(Fam.sessions, createdAt: createdAt)[Fam.familyID] ?? []) == [
        "coord", "impl", "review",
      ]
        && Fam.ids(SidebarFamilies.groups(fallbackMembers) { createdMap[$0.id] ?? 0 }["src"] ?? [])
          == ["late", "src", "alpha", "zed"]
        && Fam.ids(ordered) == ["coord", "impl", "review", "solo"]
        && Fam.ids(
          SidebarFamilies.ordered(
            [Fam.solo, Fam.review, Fam.coordinator, Fam.implementation], createdAt: createdAt))
          == ["solo", "coord", "impl", "review"]
        && Fam.ids(SidebarFamilies.visible(ordered) { $0 == Fam.familyID }) == ["coord", "solo"]
        && Fam.ids(SidebarFamilies.visible(ordered) { _ in false }) == [
          "coord", "impl", "review", "solo",
        ]
        && SidebarFamilies.pinnedIDs(Fam.pinnedState.list.sessions) == ["coord", "impl", "review"]
        && SidebarFamilies.pinnedIDs([
          Fam.coordinator, Fam.member("impl", "Impl", updatedAt: 900, isPinned: true), Fam.solo,
        ]).isEmpty && pinCountState.pinnedCount == 2
        && !SidebarFamilies.canMoveTogether([Fam.implementation, Fam.solo])
        && SidebarFamilies.canMoveTogether([Fam.coordinator, Fam.implementation, Fam.solo])
        && Fam.implementation.nestedUnder == "coord" && Fam.coordinator.nestedUnder == nil
        && PaletteBreadcrumb.nested(Fam.implementation, project: "Work", loadedTitle: loaded)
          == PaletteBreadcrumb(project: "Work", parent: "Coordinator")
        && PaletteBreadcrumb.nested(Fam.coordinator, project: "Work", loadedTitle: loaded) == nil
        && pinSecs.first?.isPinned == true
        && Fam.ids(pinSecs.first?.sessions ?? []) == ["coord", "impl", "review"]
        && SidebarSections.sessions(of: pinned.projects[0], in: pinned).isEmpty
        && Fam.ids(pinSecs.last?.sessions ?? []) == ["solo"]
        && !SidebarSections.sections(legacy).contains { $0.isPinned }
        && Fam.ids(SidebarSections.sections(legacy).last?.sessions ?? []) == [
          "coord", "impl", "review", "solo",
        ]
        && Fam.ids(SidebarSections.sessions(of: work, in: shared)) == [
          "coord", "impl", "review", "solo",
        ]
        && Fam.ids(SidebarSections.sections(shared).first { $0.title == "Shared" }?.sessions ?? [])
          == ["other"]
        && SidebarNavigationOrder.sessionIDs(paged, collapsed: [], expandedProjects: ["work"])
          == loose.map(\.id) + ["coord"]
        && SidebarNavigationOrder.sessionIDs(
          paged, collapsed: [], expandedProjects: ["work"],
          shownInProject: ["work": ProjectFolderPaging.pageSize * 2]) == loose.map(\.id) + [
            "coord", "impl", "review",
          ]
    )
    for (rule, want) in [
      (SidebarFamilies.GroupRule.head, ["coord": "C", "impl": "C", "review": "C", "solo": "S"]),
      (.first, ["coord": "B", "impl": "B", "review": "B", "solo": "S"]),
      (
        .earliest(order: ["A", "B", "C"]), ["coord": "A", "impl": "A", "review": "A", "solo": "S"]
      ),
    ] {
      #expect(
        SidebarFamilies.groupTitles(
          Fam.sessions, rule: rule, createdAt: createdAt, title: { grp[$0.id] ?? "" }) == want)
    }
  }

  @Test func familyStatusDatesDropsDisclosureAndNests() throws {
    let work = proj("work", "Work", ["impl", "solo", "coord", "review"])
    var status = Fam.state([
      Fam.implementation, Fam.solo, Fam.coordinator,
      Fam.member("review", "Review", updatedAt: 300, attention: .needsYou),
    ])
    status.display.groupBy = .status
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = try #require(TimeZone(identifier: "UTC"))
    let (day, nowTS): (Int64, Int64) = (86_400, 40 * 86_400 + 43_200)
    var timed = Fam.state([
      Fam.member("impl", "Impl", updatedAt: nowTS - 60),
      Fam.member("coord", "Coord", updatedAt: nowTS - 20 * day),
    ])
    timed.list.now = Date(timeIntervalSince1970: TimeInterval(nowTS))
    timed.rowInfo = [
      "coord": .init(harness: "claude-code", createdAt: nowTS - 20 * day),
      "impl": .init(harness: "codex", createdAt: nowTS - 60),
    ]
    timed.display.groupBy = .created
    let createdTitle = SidebarSections.sections(timed, calendar: utc).first?.title
    timed.display.groupBy = .updated
    let originFam = SessionFamilyInfo(id: "origin", representativeID: "coord")
    var custom = Fam.state([
      Fam.member("impl", "Impl", updatedAt: 900, family: originFam), Fam.solo,
      Fam.member("coord", "Coord", updatedAt: 500, family: originFam),
    ])
    (custom.projects, custom.groupSorts) = (
      [work],
      SessionGroupSorts(
        chosen: [SessionGroup.project("work").key: .custom],
        customOrder: [SessionGroup.project("work").key: ["solo", "origin"]])
    )
    var (dropState, dropCalls, dropActions) = (
      Fam.pinnedState, [] as [String], SidebarActions(sessions: SessionListActions())
    )
    let home = proj("home", "Home")
    dropState.projects = [home]
    dropState.list.sessions.append(sum("lone", "Lone", pinned: true))
    dropActions.dropSession = { dropCalls.append("drop \($0.id) \($1)") }
    dropActions.reorderGroup = { dropCalls.append("order \($0.key) \($1.joined(separator: ","))") }
    let handler = SidebarDropHandler(state: dropState, actions: dropActions)
    var (discState, layouts) = (Fam.state(), SidebarSectionLayouts())
    (discState.display.groupBy, discState.list.unreadIds) = (.status, ["impl"])
    func famLayout() throws -> SidebarFamilyLayout {
      let sec = try #require(
        SidebarSections.sections(discState).first { $0.sessions.contains(Fam.coordinator) })
      layouts.update(discState) { key, collapsed in
        if collapsed {
          discState.collapsedFamilies.insert(key)
        } else {
          discState.collapsedFamilies.remove(key)
        }
      }
      return layouts.layout(sec, state: discState)
    }
    if case .head(_, let collapse) = try famLayout().family(of: Fam.coordinator) { collapse() }
    discState.list.unreadIds = []
    for grouping in [SessionGrouping.status, .updated, .created, .harness, .default] {
      discState.display.groupBy = grouping
      let vis = try famLayout().visible
      let nav = SidebarNavigationOrder.sessionIDs(discState, collapsed: [], expandedProjects: [])
      #expect(
        !vis.contains(Fam.implementation) && nav.contains("coord") && !nav.contains("impl")
          && !nav.contains("review"))
    }
    if case .head(_, let expand) = try famLayout().family(of: Fam.coordinator) { expand() }
    (discState.display.groupBy, discState.list.unreadIds) = (.status, ["impl"])
    let team = SessionFamilyInfo(
      id: "team", representativeID: "lead", representativeTitle: "Team lead")
    let lead = Fam.member("lead", "Team lead", updatedAt: 400, family: team)
    let helper = Fam.member("helper", "Helper", updatedAt: 800, family: team)
    let arch = sum("old", "Old", archived: true, family: .init(id: "old", representativeID: "old"))
    let theirs = sum("theirs", "Theirs", family: .init(id: "theirs"))
    let all = [helper, Fam.implementation, Fam.solo, lead, Fam.coordinator, arch, theirs]
    let far = sum(
      "far", "Lead review",
      family: .init(id: "far", representativeID: "far", representativeTitle: "Far"))
    let results = NestSearchResults(found: [far, helper], query: "LEAD")
    let visAfter = try famLayout().visible
    #expect(
      Fam.ids(
        SidebarSections.sections(status).first { $0.title == "Needs attention" }?.sessions ?? [])
        == ["coord", "impl", "review"]
        && createdTitle == "Created in the last 30 days"
        && SidebarSections.sections(timed, calendar: utc).first?.title == "Updated today"
        && Fam.ids(SidebarSections.sessions(of: work, in: custom)) == ["solo", "coord", "impl"]
        && !handler.drop(.session("impl"), on: .project(home))
        && handler.drop(.session("lone"), on: .pinSlot("coord"))
        && handler.drop(.session("coord"), on: .project(home))
        && dropCalls == [
          "order pinned lone,coord", "drop coord \(SidebarDropAction.move(to: home, unpin: true))",
        ] && visAfter.contains(Fam.implementation)
        && SidebarFamilies.nestDestinations(for: Fam.solo, among: all, isShared: { $0 == "theirs" })
          .map(\.id) == ["lead", "coord"]
        && SidebarFamilies.nestDestinations(
          for: Fam.review, among: all, isShared: { $0 == "theirs" }
        ).map(\.id) == ["lead"]
        && NestPickerSheet.destinations(
          for: Fam.solo, local: [lead, Fam.coordinator], results: results, query: " LEAD ",
          isShared: { _ in false }
        ).map(\.id) == ["lead", "far"]
        && NestPickerSheet.destinations(
          for: Fam.solo, local: [lead, Fam.coordinator], results: results, query: "lea",
          isShared: { _ in false }
        ).map(\.id) == ["lead"])
  }
}
