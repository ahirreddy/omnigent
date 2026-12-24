import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores
@testable import OmnigentUIComponents

// MARK: - State Memo

/// The sidebar's kept state is the one a build from the list gives, its reader is told when a
/// row can have moved and not when a session says something new, and a row's own reader is told
/// of its session alone.
@MainActor
@Suite("Sidebar state memo and live rows")
struct SidebarStateMemoTests {
  private typealias Change = (step: String, apply: (SessionListStore) -> Void)

  private static let sessions = SidebarBenchmarks.sessions(8)

  private static func row(
    _ index: Int, _ edit: (inout OmnigentCoreFFI.SessionSummary) -> Void
  ) -> SessionListChange {
    var row = sessions[index]
    edit(&row)
    return .upsert(sessions: [row])
  }

  /// One session's own changes: none of them moves its row among rows sorted by update.
  private static let ownChanges: [Change] = [
    ("a preview", { $0.apply(row(3) { $0.preview = "A new message" }) }),
    (
      "a goal report",
      {
        $0.apply(
          row(3) { $0.goalObservation = .init(source: "codex-native", reportedAt: 1, goal: nil) })
      }
    ),
    ("a title", { $0.apply(row(3) { $0.title = "Renamed" }) }),
    ("a read mark", { $0.unreadIDs = ["s2"] }),
    ("a draft", { $0.setDraft("s1", true) }),
    ("a status", { $0.apply(row(3) { $0.status = .running }) }),
    (
      "a request",
      {
        $0.apply(
          row(3) {
            $0.status = .needsResponse
            $0.pendingRequests = 2
          })
      }
    ),
  ]

  /// Changes that move a row, or put other rows on screen.
  private static let moves: [Change] = [
    ("a row that passes the others", { $0.apply(row(5) { $0.updatedAt = 20_000 }) }),
    ("a pin", { $0.apply(row(6) { $0.isPinned = true }) }),
    ("a search", { $0.searchText = "#1" }),
    ("the search cleared", { $0.searchText = "" }),
    ("a filter", { $0.filter = .running }),
    ("every session again", { $0.filter = .all }),
    ("a removal", { $0.apply(.remove(ids: ["s7"])) }),
    ("the projects", { $0.projects = Array(SidebarBenchmarks.projects.prefix(2)) }),
    ("a page", { $0.paging.pagingChanged(hasMore: true, isLoading: false) }),
  ]

  @Test(
    "After every change the kept state is the one built from the list",
    arguments: [
      SessionDisplayOptions(), SessionDisplayOptions(groupBy: .status),
      SessionDisplayOptions(groupBy: .updated), SessionDisplayOptions(groupBy: .created),
      SessionDisplayOptions(groupBy: .harness), SessionDisplayOptions(sortBy: .created),
      SessionDisplayOptions(show: .mine),
    ])
  func keptStateMatchesAFreshBuild(_ display: SessionDisplayOptions) {
    let list = SidebarBenchmarks.list(8)
    let memo = SidebarStateMemo()
    for change in Self.ownChanges + Self.moves {
      change.apply(list)
      let kept = memo.state(list: list, display: display, server: nil)
      #expect(
        kept == SidebarAdapter.state(list: list, display: display, server: nil),
        "after \(change.step)")
      // The rows and counts a live reader gives are the ones this state holds.
      let live = SidebarAdapter.live(list)
      for session in kept.list.sessions {
        #expect(live.row(session.id, true) == kept.rowContent(session), "after \(change.step)")
      }
      #expect(live.counts() == kept.counts, "after \(change.step)")
    }
  }

  @Test("Detecting a hinge adds the project directory to an already cached grouped sidebar")
  func projectDirectoryChanges() {
    let list = SidebarBenchmarks.list(8)
    let memo = SidebarStateMemo()
    let display = SessionDisplayOptions(groupBy: .status)
    func directory(_ available: Bool) -> [SessionProject] {
      memo.state(list: list, display: display, server: nil, hasProjectDirectory: available).projects
    }
    #expect(directory(false).isEmpty)
    #expect(!directory(true).isEmpty)
    #expect(!directory(true).isEmpty)
    #expect(memo.builds == 2)
    #expect(directory(false).isEmpty)
  }

  @Test("The list's reader is told when a row moves, not when a session says something new")
  func readerIsToldOfMoves() {
    let list = SidebarBenchmarks.list(8)
    let memo = SidebarStateMemo()
    let reads = { _ = memo.state(list: list, display: SessionDisplayOptions(), server: nil) }
    reads()
    for change in Self.ownChanges {
      #expect(!observationNotifies(reads) { change.apply(list) }, "\(change.step) told the list")
    }
    reads()
    #expect(memo.builds == 1 + Self.ownChanges.filter { $0.step != "a draft" }.count)
    for change in Self.moves {
      #expect(observationNotifies(reads) { change.apply(list) }, "\(change.step) was not told")
    }
  }

  @Test("A draft entering or leaving a saved status filter updates just its cached row")
  func draftsInSavedFilter() {
    let list = SidebarBenchmarks.list(8)
    let memo = SidebarStateMemo()
    var filters = SidebarSessionFilters()
    filters.status = "Draft"
    func read() -> SidebarViewState {
      memo.state(list: list, display: SessionDisplayOptions(), savedFilters: filters, server: nil)
    }
    let reads = { _ = read() }
    for hasDraft in [true, false] {
      #expect(observationNotifies(reads) { list.setDraft("s1", hasDraft) })
      let state = read()
      #expect(filters.matching(state).map(\.id) == (hasDraft ? ["s1"] : []))
      #expect(state == SidebarAdapter.state(list: list, display: state.display, server: nil))
      #expect(memo.builds == 1)
    }
    list.apply(Self.row(1) { $0.status = .running })
    #expect(!observationNotifies(reads) { list.setDraft("s1", true) })
    #expect(filters.matching(read()).isEmpty)
  }

  @Test("Grouped by status, a row that changes group is told to the list; its text is not")
  func statusGroupingFollowsRows() {
    let list = SidebarBenchmarks.list(8)
    let memo = SidebarStateMemo()
    let display = SessionDisplayOptions(groupBy: .status)
    let reads = { _ = memo.state(list: list, display: display, server: nil) }
    reads()
    let told: (String) -> Bool = { step in
      let change = Self.ownChanges.first { $0.step == step }
      return observationNotifies(reads) { change?.apply(list) }
    }
    #expect(!told("a preview"))
    #expect(!told("a title"))
    #expect(told("a read mark"), "Done to Unread")
    #expect(told("a draft"), "Done to Draft")
    #expect(told("a status"), "Done to Working")
    #expect(!observationNotifies(reads) { list.setDraft("s3", true) }, "it stays in Working")
    #expect(told("a request"), "Working to Needs attention")
    #expect(
      !observationNotifies(reads) {
        list.apply(
          Self.row(3) {
            $0.status = .needsResponse
            $0.pendingRequests = 1
          })
      },
      "it stays under Needs attention")
  }

  /// Three sessions the core keeps in one order while the second one's update goes from a
  /// minute ago to ten days ago.
  private static func datedSessions(secondUpdated secondsAgo: Int64 = 60) -> [OmnigentCoreFFI
    .SessionSummary]
  {
    let now = Int64(Date().timeIntervalSince1970)
    let day: Int64 = 86_400
    var rows = SidebarBenchmarks.sessions(3)
    rows[0].updatedAt = now
    rows[1].updatedAt = now - secondsAgo
    rows[2].updatedAt = now - 40 * day
    return rows
  }

  @Test("Grouped by update, an update that keeps the core's order can still change a row's group")
  func updateGroupingFollowsRows() {
    let list = SidebarBenchmarks.list(3)
    list.apply(.reset(sessions: Self.datedSessions()))
    let memo = SidebarStateMemo()
    let display = SessionDisplayOptions(groupBy: .updated)
    let reads = { _ = memo.state(list: list, display: display, server: nil) }
    reads()
    let placement = list.placementRevision
    var talks = Self.datedSessions()[1]
    talks.preview = "A new message"
    #expect(!observationNotifies(reads) { list.apply(.upsert(sessions: [talks])) })
    let older = Self.datedSessions(secondUpdated: 10 * 86_400)[1]
    #expect(observationNotifies(reads) { list.apply(.upsert(sessions: [older])) })
    #expect(list.placementRevision == placement, "the core's order did not change")
    #expect(
      memo.state(list: list, display: display, server: nil)
        == SidebarAdapter.state(list: list, display: display, server: nil))
  }

  @Test(
    "Where rows are not placed by what they say, the same update is the row's alone",
    arguments: [
      SessionDisplayOptions(), SessionDisplayOptions(groupBy: .harness),
      SessionDisplayOptions(groupBy: .created), SessionDisplayOptions(sortBy: .created),
    ])
  func otherOrdersDoNotFollowRows(_ display: SessionDisplayOptions) {
    let list = SidebarBenchmarks.list(3)
    list.apply(.reset(sessions: Self.datedSessions()))
    let memo = SidebarStateMemo()
    let reads = { _ = memo.state(list: list, display: display, server: nil) }
    reads()
    let older = Self.datedSessions(secondUpdated: 10 * 86_400)[1]
    #expect(!observationNotifies(reads) { list.apply(.upsert(sessions: [older])) })
    #expect(
      memo.state(list: list, display: display, server: nil)
        == SidebarAdapter.state(list: list, display: display, server: nil))
  }

  @Test("A memo that reads another list follows that one and forgets the first")
  func followsTheListItReads() {
    let first = SidebarBenchmarks.list(8)
    let second = SidebarBenchmarks.list(3)
    let memo = SidebarStateMemo()
    let display = SessionDisplayOptions(groupBy: .status)
    #expect(memo.state(list: first, display: display, server: nil).list.sessions.count == 8)
    let reads = { _ = memo.state(list: second, display: display, server: nil) }
    reads()
    #expect(memo.builds == 2)
    #expect(!observationNotifies(reads) { first.apply(Self.row(3) { $0.status = .running }) })
    reads()
    #expect(memo.builds == 2, "the first list's change is not this state's")
    #expect(observationNotifies(reads) { second.apply(Self.row(1) { $0.status = .running }) })
    #expect(memo.state(list: second, display: display, server: nil).list.sessions.count == 3)
    #expect(memo.builds == 3)
  }
}

extension SidebarStateMemoTests {
  @Test("A changed sidebar count invalidates only the rows that display it")
  func independentCounts() {
    let list = SidebarBenchmarks.list(4)
    let live = SidebarAdapter.live(list)
    let running = { _ = live.filterCount(.running) }
    let needsYou = { _ = live.filterCount(.needsResponse) }
    let inbox = { _ = live.inboxBadge() }
    let readsInboxAndNeedsYou = {
      inbox()
      needsYou()
    }
    #expect(
      !observationNotifies(readsInboxAndNeedsYou) {
        list.apply(Self.row(1) { $0.status = .running })
      })
    #expect(live.filterCount(.running) == 1)
    #expect(observationNotifies(running) { list.apply(Self.row(1) { $0.status = .idle }) })
    let readsRunningAndNeedsYou = {
      running()
      needsYou()
    }
    #expect(
      !observationNotifies(readsRunningAndNeedsYou) { list.unreadIDs = ["s2"] })
    #expect(live.inboxBadge() == "1")
    #expect(observationNotifies(inbox) { list.unreadIDs = [] })
    #expect(
      observationNotifies(needsYou) {
        list.apply(
          Self.row(2) {
            $0.status = .needsResponse
            $0.pendingRequests = 1
          })
      })
    #expect(live.filterCount(.needsResponse) == 1)
    #expect(live.inboxBadge() == "1")
  }

  @Test("A row's reader is told of its own session, and of its draft only where it shows one")
  func liveRowReadsItsOwnSession() {
    let list = SidebarBenchmarks.list(4)
    let live = SidebarAdapter.live(list)
    #expect(live.row("gone", true) == nil)
    let shown = { _ = live.row("s1", true) }
    let open = { _ = live.row("s1", false) }
    #expect(!observationNotifies(shown) { list.apply(Self.row(2) { $0.preview = "Other" }) })
    #expect(observationNotifies(shown) { list.apply(Self.row(1) { $0.preview = "Mine" }) })
    #expect(live.row("s1", true)?.session.preview == "Mine")
    #expect(!observationNotifies(open) { list.setDraft("s1", true) }, "its row hides the mark")
    #expect(live.row("s1", false)?.info.hasDraft == false)
    #expect(live.row("s1", true)?.info.hasDraft == true)
    #expect(observationNotifies(shown) { list.setDraft("s1", false) })
    #expect(!observationNotifies(shown) { list.unreadIDs = ["s2"] })
    #expect(observationNotifies(shown) { list.unreadIDs = ["s1", "s2"] })
    #expect(live.row("s1", true)?.isUnread == true)
    let asks = Self.row(1) {
      $0.status = .needsResponse
      $0.pendingRequests = 2
    }
    let counts = { _ = live.counts() }
    #expect(!observationNotifies(counts) { list.apply(Self.row(2) { $0.preview = "Again" }) })
    #expect(observationNotifies(counts) { list.apply(asks) })
    #expect(live.row("s1", true)?.requests == 2)
    #expect(live.row("s2", true)?.requests == nil)
    // The Inbox counts s1's two approvals and unread s2, as the web's badge does.
    #expect(live.counts() == SidebarCounts(inbox: 3, filters: [.running: 0, .needsResponse: 1]))
  }
}

// MARK: - Benchmarks

/// The sidebar with hundreds of sessions: its state is built once per list change, and how long
/// a build takes. Run the timings with
/// `OMNIGENT_BENCH=1 swift test --package-path apps/apple/Packages/OmnigentAppUI --filter SidebarBenchmarks`.
@Suite("Sidebar benchmarks")
@MainActor
struct SidebarBenchmarks {
  nonisolated static let isEnabled = ProcessInfo.processInfo.environment["OMNIGENT_BENCH"] != nil

  static let projects = (0..<6).map {
    ProjectSummary(id: "p\($0)", name: "Project \($0)", icon: nil)
  }

  /// `count` sessions, filed round-robin into six projects with every fifth unfiled, as
  /// `seed-large-fixtures.py` seeds them.
  static func sessions(_ count: Int) -> [OmnigentCoreFFI.SessionSummary] {
    (0..<count).map { index in
      OmnigentCoreFFI.SessionSummary(
        id: "s\(index)", title: "Fix the cache #\(index)", preview: "", status: .idle,
        pendingRequests: 0, isReadOnly: false, updatedAt: Int64(10_000 - index),
        workspace: "/Users/me/src/repo\(index % 9)", agentName: "mock-model", isPinned: false,
        isArchived: false, permissionLevel: 4, failureMessage: nil, canRename: true,
        canPin: true, canArchive: true, configuration: nil, terminalFirst: false,
        createdAt: Int64(5_000 - index), owner: "me",
        projectId: index % 5 == 4 ? nil : "p\(index % 6)", projectLabel: nil, canStop: false)
    }
  }

  static func list(_ count: Int) -> SessionListStore {
    let list = SessionListStore()
    list.viewerID = "me"
    list.projects = projects
    list.apply(.reset(sessions: sessions(count)))
    return list
  }

  @Test("the memo rebuilds the sidebar only when the list changes")
  func memoRebuildsOnChange() {
    let list = Self.list(40)
    let memo = SidebarStateMemo()
    let first = memo.state(list: list, display: SessionDisplayOptions(), server: nil)
    let again = memo.state(list: list, display: SessionDisplayOptions(), server: nil)
    #expect(memo.builds == 1)
    #expect(again == first)
    // A server row that changes nothing leaves the list's values, so nothing is rebuilt.
    list.apply(.upsert(sessions: [Self.sessions(40)[3]]))
    _ = memo.state(list: list, display: SessionDisplayOptions(), server: nil)
    #expect(memo.builds == 1)
    var renamed = Self.sessions(40)[3]
    renamed.title = "Renamed"
    list.apply(.upsert(sessions: [renamed]))
    let updated = memo.state(list: list, display: SessionDisplayOptions(), server: nil)
    #expect(memo.builds == 2)
    #expect(updated.list.sessions.contains { $0.title == "Renamed" })
    _ = memo.state(list: list, display: SessionDisplayOptions(groupBy: .status), server: nil)
    #expect(memo.builds == 3)
  }

  @Test("A page loading or ending, with the sessions as they were, reaches a reused state")
  func pagingIsNeverReused() {
    let list = Self.list(40)
    let memo = SidebarStateMemo()
    let first = memo.state(list: list, display: SessionDisplayOptions(), server: nil)
    #expect(!first.paging.hasMore && !first.paging.isLoading)
    list.paging.pagingChanged(hasMore: true, isLoading: false)
    let more = memo.state(list: list, display: SessionDisplayOptions(), server: nil)
    #expect(more.paging.hasMore && !more.paging.isLoading, "Load more shows")
    list.paging.pagingChanged(hasMore: true, isLoading: true)
    let loading = memo.state(list: list, display: SessionDisplayOptions(), server: nil)
    #expect(loading.paging.isLoading, "the row reads Loading")
    list.paging.pagingChanged(hasMore: false, isLoading: false)
    let ended = memo.state(list: list, display: SessionDisplayOptions(), server: nil)
    #expect(!ended.paging.hasMore && !ended.paging.isLoading, "the last page was empty")
    #expect(memo.builds == 1, "the sessions were not walked again")
    #expect(ended == first)
  }

  @Test("benchmark: sidebar state for 650 sessions", .enabled(if: isEnabled))
  func sidebarState() {
    let sessions = Self.sessions(650)
    let list = Self.list(650)
    let clock = ContinuousClock()
    func perCall(_ count: Int, _ body: (Int) -> Void) -> Duration {
      clock.measure { for index in 0..<count { body(index) } } / count
    }
    let built = perCall(20) { _ in
      _ = SidebarAdapter.state(list: list, display: SessionDisplayOptions(), server: nil)
    }
    let memo = SidebarStateMemo()
    _ = memo.state(list: list, display: SessionDisplayOptions(), server: nil)
    let reused = perCall(20) { _ in
      _ = memo.state(list: list, display: SessionDisplayOptions(), server: nil)
    }
    for grouping in [SessionGrouping.default, .status] {
      let display = SessionDisplayOptions(groupBy: grouping)
      _ = memo.state(list: list, display: display, server: nil)
      let draft = perCall(20) { index in
        list.setDraft("s1", index.isMultiple(of: 2))
        _ = memo.state(list: list, display: display, server: nil)
      }
      print("benchmark: 650 sessions, draft update and sidebar read, \(grouping): \(draft)")
    }
    // What every server row cost before: the whole list through the core.
    let everyRow = perCall(20) { _ in
      _ = filterSessions(sessions: sessions, text: "", filter: .all)
      _ = sessions.map { sessionAttention(session: $0, isUnread: false) }
      _ = attentionTotals(sessions: sessions, unreadIds: [])
    }
    let unchanged = perCall(20) { _ in list.apply(.upsert(sessions: [sessions[10]])) }
    let changed = perCall(20) { index in
      var row = sessions[10]
      row.updatedAt = Int64(20_000 + index)
      list.apply(.upsert(sessions: [row]))
    }
    // The palette and Inbox read the sessions needing the user on every shell redraw.
    let needsYouRead = perCall(20) { _ in _ = list.needsResponse }
    let needsYouFiltered = perCall(20) { _ in
      _ = filterSessions(sessions: sessions, text: "", filter: .needsResponse)
    }
    print(
      "benchmark: 650 sessions; sidebar state built \(built), memo hit \(reused); "
        + "a server row through the whole list \(everyRow), now unchanged \(unchanged), "
        + "changed \(changed); needs-you read \(needsYouRead) (filtering every session "
        + "\(needsYouFiltered))")
  }
}
