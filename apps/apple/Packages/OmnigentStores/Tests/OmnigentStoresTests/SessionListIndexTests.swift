import Observation
import OmnigentCoreFFI
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentStores

/// The list hands the core's index the rows that changed. What it keeps must be what filtering
/// every session would give, and a change that only rewrites a row's own text must not count as
/// one that moves it.
@MainActor
struct SessionListIndexTests {
  private func summary(
    _ id: String, updatedAt: Int64, status: SessionListStatus = .idle, requests: UInt32 = 0,
    pinned: Bool = false, archived: Bool = false
  ) -> SessionSummary {
    SessionSummary(
      id: id, title: "Session \(id)", preview: "", status: status, pendingRequests: requests,
      isReadOnly: false, updatedAt: updatedAt, workspace: "", agentName: "", isPinned: pinned,
      isArchived: archived, permissionLevel: 4, failureMessage: nil, canRename: true,
      canPin: true, canArchive: true)
  }

  /// Fails unless every kept value is what the core computes from all the sessions at once.
  private func expectKeptValuesMatchTheCore(_ store: SessionListStore, _ step: String) {
    let all = Array(store.sessionsByID.values)
    #expect(
      store.archivedByID == store.sessionsByID.mapValues(\.isArchived), "membership after \(step)")
    let unread = Array(store.unreadIDs)
    #expect(
      store.visible == filterSessions(sessions: all, text: store.searchText, filter: store.filter),
      "visible after \(step)")
    #expect(store.hasSeveralVisible == (store.visible.count > 1), "several after \(step)")
    #expect(
      store.attentionTotals == attentionTotals(sessions: all, unreadIds: unread),
      "totals after \(step)")
    let attention = Dictionary(
      uniqueKeysWithValues: all.map { session in
        (
          session.id,
          sessionAttention(session: session, isUnread: store.unreadIDs.contains(session.id))
        )
      })
    #expect(store.attentionByID == attention, "attention after \(step)")
    let needing = all.filter { attention[$0.id]?.state == .needsYou }
    #expect(
      store.needsResponse == filterSessions(sessions: needing, text: "", filter: .needsResponse),
      "needs response after \(step)")
    #expect(store.contents.visible == store.visible, "contents after \(step)")
    #expect(store.contents.attention == store.attentionByID, "contents after \(step)")
    #expect(store.contents.totals == store.attentionTotals, "contents after \(step)")
  }

  private typealias Step = (String, () -> Void)

  /// Rows arriving, changing in place, moving and asking for the user.
  private func rowSteps(_ store: SessionListStore) -> [Step] {
    let first = [
      summary("a", updatedAt: 1), summary("b", updatedAt: 2, status: .running),
      summary("c", updatedAt: 3, status: .needsResponse, requests: 2),
      summary("d", updatedAt: 4, archived: true),
    ]
    let asking = [
      summary("b", updatedAt: 2, status: .needsResponse, requests: 1),
      summary("e", updatedAt: 5, status: .needsResponse, requests: 3),
    ]
    let answered = summary("e", updatedAt: 5, status: .needsResponse, requests: 1)
    return [
      ("the first rows", { store.apply(.reset(sessions: first)) }),
      ("a row in place", { store.apply(.upsert(sessions: [self.summary("c", updatedAt: 3)])) }),
      ("a row that moves", { store.apply(.upsert(sessions: [self.summary("a", updatedAt: 9)])) }),
      ("two that need the user", { store.apply(.upsert(sessions: asking)) }),
      ("one of them answered in place", { store.apply(.upsert(sessions: [answered])) }),
      ("an expected status", { store.expect(.running, for: "b") }),
      ("unread marks", { store.unreadIDs = ["a", "d", "gone"] }),
      (
        "a pin", { store.apply(.upsert(sessions: [self.summary("c", updatedAt: 3, pinned: true)])) }
      ),
    ]
  }

  /// A search, a filter, a removal, a reload and signing out.
  private func listSteps(_ store: SessionListStore) -> [Step] {
    let archived = summary("d", updatedAt: 8, archived: true)
    let reload = [summary("b", updatedAt: 2), summary("f", updatedAt: 7, status: .running)]
    return [
      ("a search", { store.searchText = "session b" }),
      ("a filter", { store.filter = .archived }),
      (
        "an archive",
        { store.apply(.upsert(sessions: [self.summary("b", updatedAt: 2, archived: true)])) }
      ),
      ("a row under a filter", { store.apply(.upsert(sessions: [archived])) }),
      ("the search cleared", { store.searchText = "" }),
      ("every session again", { store.filter = .all }),
      ("a removal", { store.apply(.remove(ids: ["a", "unknown"])) }),
      ("a reload", { store.apply(.reset(sessions: reload)) }),
      ("the same reload", { store.apply(.reset(sessions: reload)) }),
      ("signing out", { store.clear() }),
    ]
  }

  @Test("tab membership ignores streaming activity but observes archive and removal")
  func tabMembership() {
    let store = SessionListStore()
    let read = { _ = store.archivedByID }
    #expect(
      observationNotifies(read) { store.apply(.reset(sessions: [summary("a", updatedAt: 1)])) })
    let active = summary("a", updatedAt: 2, status: .running)
    #expect(!observationNotifies(read) { store.apply(.upsert(sessions: [active])) })
    let archived = summary("a", updatedAt: 3, archived: true)
    #expect(observationNotifies(read) { store.apply(.upsert(sessions: [archived])) })
    #expect(observationNotifies(read) { store.apply(.remove(ids: ["a"])) })
  }

  @Test("what the list keeps is what the core gives for all the sessions, after every change")
  func keptValuesMatchTheCore() {
    let store = SessionListStore()
    for (step, change) in rowSteps(store) + listSteps(store) {
      change()
      expectKeptValuesMatchTheCore(store, step)
    }
    #expect(store.visible.isEmpty)
    #expect(store.contents.unreadIDs.isEmpty)
  }

  @Test("a watch's news of a row's host and runner redraws the row, not the list")
  func livenessIsNoMove() {
    let store = SessionListStore()
    var row = summary("a", updatedAt: 1)
    row.configuration = SessionConfiguration(
      agentId: "agent", harness: "claude-sdk", wrapper: nil, modelOverride: nil, baseModel: nil,
      effort: nil, modelReported: true, effortReported: true, models: [], hostId: "host",
      hostOnline: nil, runnerOnline: nil, runnerBound: nil, hostResumable: nil, parentId: nil,
      routingMode: nil)
    store.apply(.reset(sessions: [row]))
    let revision = store.placementRevision
    // The list reads leave liveness out; the snapshot of the watch tells it.
    row.configuration?.hostOnline = true
    row.configuration?.runnerOnline = true
    row.configuration?.runnerBound = true
    store.apply(.upsert(sessions: [row]))
    #expect(store.placementRevision == revision)
    #expect(store.session("a")?.configuration?.runnerOnline == true)
  }

  @Test("a row's own text, status and marks do not count as a move; order, pins and search do")
  func placementCountsOnlyMoves() {
    let store = SessionListStore()
    let rows = [summary("a", updatedAt: 1), summary("b", updatedAt: 2), summary("c", updatedAt: 3)]
    store.apply(.reset(sessions: rows))
    #expect(store.visible.map(\.id) == ["c", "b", "a"])
    var revision = store.placementRevision
    let stays: (String, () -> Void) -> Void = { step, change in
      change()
      #expect(store.placementRevision == revision, "\(step) counted as a move")
    }
    let moves: (String, () -> Void) -> Void = { step, change in
      change()
      #expect(store.placementRevision == revision + 1, "\(step) did not count as one move")
      revision = store.placementRevision
    }
    var first = summary("c", updatedAt: 6, status: .running)
    first.title = "Renamed"
    first.preview = "A new message"
    first.canStop = true
    first.backgroundWorkRunning = true
    first.blockedOn = "permission prompt"
    stays("the first row's text, time and status") { store.apply(.upsert(sessions: [first])) }
    #expect(store.visible.first == first)
    stays("an unchanged row") { store.apply(.upsert(sessions: [first])) }
    stays("a read mark") { store.unreadIDs = ["a"] }
    stays("a draft") { store.setDraft("a", true) }
    stays("an expected status") { store.expect(.needsResponse, for: "b") }
    #expect(store.visible[1].status == .needsResponse)
    var asked = summary("b", updatedAt: 2, status: .needsResponse, requests: 1)
    stays("a request") { store.apply(.upsert(sessions: [asked])) }
    asked.preview = "Approve?"
    stays("a waiting row's text") { store.apply(.upsert(sessions: [asked])) }
    #expect(store.needsResponse == [asked])
    var pinned = summary("a", updatedAt: 9)
    moves("a row that passes another") { store.apply(.upsert(sessions: [pinned])) }
    #expect(store.visible.map(\.id) == ["a", "c", "b"])
    pinned.isPinned = true
    moves("a pin that keeps the order") { store.apply(.upsert(sessions: [pinned])) }
    pinned.workspace = "/work/a"
    moves("a workspace") { store.apply(.upsert(sessions: [pinned])) }
    moves("a search") { store.searchText = "renamed" }
    #expect(store.visible.map(\.id) == ["c"])
    stays("a search that shows the same") { store.searchText = "Renamed" }
    moves("a filter") { store.filter = .archived }
    moves("a session that arrives") {
      store.apply(.upsert(sessions: [self.summary("d", updatedAt: 4, archived: true)]))
    }
    moves("a session that leaves") { store.apply(.remove(ids: ["d"])) }
    stays("a hidden row's text") {
      store.apply(.upsert(sessions: [self.summary("b", updatedAt: 3)]))
    }
  }

  @Test("a view that read one session's read mark or draft is not notified for another's")
  func marksNotifyTheirOwnSession() {
    let store = SessionListStore()
    store.apply(.reset(sessions: [summary("a", updatedAt: 1), summary("b", updatedAt: 2)]))
    let unreadOfA = { _ = store.isUnread("a") }
    #expect(!observationNotifies(unreadOfA) { store.unreadIDs = ["b"] })
    #expect(!store.isUnread("a"))
    #expect(observationNotifies(unreadOfA) { store.unreadIDs = ["a", "b"] })
    #expect(store.isUnread("a"))
    #expect(observationNotifies(unreadOfA) { store.unreadIDs = ["b"] })
    let draftOfA = { _ = store.hasDraft("a") }
    #expect(!observationNotifies(draftOfA) { store.setDraft("b", true) })
    #expect(!store.hasDraft("a"))
    #expect(observationNotifies(draftOfA) { store.setDraft("a", true) })
    #expect(store.hasDraft("a"))
    #expect(store.contents.draftSessionIDs == ["a", "b"])
    // Signing out clears both, and says so.
    #expect(observationNotifies(draftOfA) { store.clear() })
    #expect(!store.hasDraft("a"))
  }

  @Test("the rows read without observing notify no one; the revision is the reader's signal")
  func contentsAreNotObserved() {
    let store = SessionListStore()
    store.apply(.reset(sessions: [summary("a", updatedAt: 1), summary("b", updatedAt: 2)]))
    let reads = { _ = (store.contents, store.placementRevision) }
    #expect(
      !observationNotifies(reads) {
        store.apply(.upsert(sessions: [self.summary("b", updatedAt: 3)]))
      })
    #expect(store.contents.visible.first?.updatedAt == 3)
    #expect(!observationNotifies(reads) { store.unreadIDs = ["a"] })
    #expect(store.contents.unreadIDs == ["a"])
    #expect(
      observationNotifies(reads) {
        store.apply(.upsert(sessions: [self.summary("a", updatedAt: 4)]))
      })
  }

  private final class Follower: SessionListFollower {
    var told = 0

    func sessionListChanged(_ list: SessionListStore) {
      told += 1
    }
  }

  @Test("a follower is told once after each change, and is not kept alive")
  func followersAreToldAndHeldWeakly() {
    let store = SessionListStore()
    let follower = Follower()
    store.follow(follower)
    store.follow(follower)
    store.apply(.reset(sessions: [summary("a", updatedAt: 1), summary("b", updatedAt: 2)]))
    #expect(follower.told == 1)
    store.apply(.upsert(sessions: [summary("a", updatedAt: 1)]))
    #expect(follower.told == 1, "an unchanged row is not a change")
    store.unreadIDs = ["a"]
    store.setDraft("b", true)
    store.searchText = "a"
    #expect(follower.told == 4)
    var dropped: Follower? = Follower()
    weak let held = dropped
    if let dropped { store.follow(dropped) }
    dropped = nil
    #expect(held == nil)
    store.filter = .archived
    #expect(follower.told == 5)
  }
}

// MARK: - SessionListNotificationTests

/// The session list notifies its views only when a derived value changes: with hundreds of
/// sessions every notification redraws the sidebar, tab strip, menu bar and Dock.
@MainActor
struct SessionListNotificationTests {
  private func summary(
    _ id: String, updatedAt: Int64, status: SessionListStatus = .idle, requests: UInt32 = 0
  ) -> SessionSummary {
    SessionSummary(
      id: id, title: id, preview: "", status: status, pendingRequests: requests,
      isReadOnly: false,
      updatedAt: updatedAt, workspace: "", agentName: "", isPinned: false, isArchived: false,
      permissionLevel: 4, failureMessage: nil, canRename: true, canPin: true, canArchive: true)
  }

  @Test("a server row or setting that changes nothing notifies no view")
  func unchangedRowsDoNotNotify() {
    let store = SessionListStore()
    let rows = [summary("a", updatedAt: 1), summary("b", updatedAt: 2, status: .running)]
    store.apply(.reset(sessions: rows))
    store.unreadIDs = ["a"]
    let notified = Mutex(false)
    withObservationTracking {
      _ = (store.sessionsByID, store.visible, store.attentionByID, store.attentionTotals)
    } onChange: {
      notified.withLock { $0 = true }
    }
    store.apply(.upsert(sessions: [rows[1]]))
    store.unreadIDs = ["a"]
    store.searchText = ""
    #expect(!notified.withLock { $0 })
    store.apply(.upsert(sessions: [summary("b", updatedAt: 3)]))
    #expect(notified.withLock { $0 })
    #expect(store.attention(of: "b").state == .idle)
    #expect(store.attention(of: "a").state == .unread)
  }

  @Test("a view that read one session is not notified for another session's row")
  func oneSessionsReaderIgnoresOtherSessions() {
    let store = SessionListStore()
    store.apply(.reset(sessions: [summary("a", updatedAt: 1), summary("b", updatedAt: 2)]))
    let readsA = { _ = (store.session("a"), store.attention(of: "a"), store.parent(of: "a")) }
    let changeB = { store.apply(.upsert(sessions: [self.summary("b", updatedAt: 3)])) }
    #expect(!observationNotifies(readsA, when: changeB))
    #expect(
      !observationNotifies(readsA) {
        store.apply(.upsert(sessions: [self.summary("c", updatedAt: 4)]))
      })
    #expect(!observationNotifies(readsA) { store.apply(.remove(ids: ["c"])) })
    #expect(!observationNotifies(readsA) { store.unreadIDs = ["b"] })
    // Its own row, read state and removal reach it.
    #expect(
      observationNotifies(readsA) {
        store.apply(.upsert(sessions: [self.summary("a", updatedAt: 5)]))
      })
    #expect(store.session("a")?.updatedAt == 5)
    #expect(
      observationNotifies({ _ = store.attention(of: "a") }, when: { store.unreadIDs = ["a", "b"] }))
    #expect(store.attention(of: "a").state == .unread)
    // A changed row that leaves the attention alone notifies the summary's reader only.
    let rowOfB = { store.apply(.upsert(sessions: [self.summary("b", updatedAt: 6)])) }
    #expect(!observationNotifies({ _ = store.attention(of: "b") }, when: rowOfB))
    #expect(observationNotifies(readsA) { store.apply(.remove(ids: ["a"])) })
    #expect(store.session("a") == nil)
    // A session that arrives reaches the view that asked for it before it was known.
    let rowOfD = { store.apply(.upsert(sessions: [self.summary("d", updatedAt: 7)])) }
    #expect(observationNotifies({ _ = store.session("d") }, when: rowOfD))
  }

  @Test("a view that read a session without its activity hears of its title, not of a message")
  func readerWithoutActivityIgnoresPreviewAndTime() {
    let store = SessionListStore()
    store.apply(.reset(sessions: [summary("a", updatedAt: 1), summary("b", updatedAt: 2)]))
    let reads = { _ = store.sessionWithoutActivity("a") }
    var row = summary("a", updatedAt: 9)
    row.preview = "A new message"
    #expect(!observationNotifies(reads) { store.apply(.upsert(sessions: [row])) })
    #expect(store.session("a")?.preview == "A new message")
    #expect(store.sessionWithoutActivity("a")?.preview.isEmpty == true)
    #expect(store.sessionWithoutActivity("a")?.updatedAt == 0)
    row.title = "Renamed"
    #expect(observationNotifies(reads) { store.apply(.upsert(sessions: [row])) })
    #expect(store.sessionWithoutActivity("a")?.title == "Renamed")
    #expect(
      !observationNotifies(reads) {
        store.apply(.upsert(sessions: [self.summary("b", updatedAt: 3)]))
      })
    #expect(observationNotifies(reads) { store.apply(.remove(ids: ["a"])) })
    #expect(store.sessionWithoutActivity("a") == nil)
    #expect(observationNotifies(reads) { store.apply(.upsert(sessions: [row])) })
  }

  @Test("a view asking only whether there are several sessions hears of the second, not of rows")
  func severalVisibleNotifiesWhenItFlips() {
    let store = SessionListStore()
    let several = { _ = store.hasSeveralVisible }
    #expect(!store.hasSeveralVisible)
    #expect(
      !observationNotifies(several) {
        store.apply(.reset(sessions: [self.summary("a", updatedAt: 1)]))
      })
    #expect(!store.hasSeveralVisible)
    #expect(
      observationNotifies(several) {
        store.apply(.upsert(sessions: [self.summary("b", updatedAt: 2)]))
      })
    #expect(store.hasSeveralVisible)
    // A row that changes, and a third session, leave the answer as it is.
    #expect(
      !observationNotifies(several) {
        store.apply(.upsert(sessions: [self.summary("a", updatedAt: 3)]))
      })
    #expect(
      !observationNotifies(several) {
        store.apply(.upsert(sessions: [self.summary("c", updatedAt: 4)]))
      })
    #expect(observationNotifies(several) { store.apply(.remove(ids: ["b", "c"])) })
    #expect(!store.hasSeveralVisible)
  }

  @Test("the sessions needing the user are kept, and notify only when they change")
  func needsResponseIsStored() {
    let store = SessionListStore()
    store.apply(
      .reset(sessions: [
        summary("a", updatedAt: 1, status: .needsResponse, requests: 1),
        summary("b", updatedAt: 2),
      ]))
    #expect(store.needsResponse.map(\.id) == ["a"])
    let notified = Mutex(false)
    withObservationTracking {
      _ = store.needsResponse
    } onChange: {
      notified.withLock { $0 = true }
    }
    // Another session's row changes; the sessions needing the user do not.
    store.apply(.upsert(sessions: [summary("b", updatedAt: 3, status: .running)]))
    #expect(!notified.withLock { $0 })
    store.apply(
      .upsert(sessions: [summary("c", updatedAt: 4, status: .needsResponse, requests: 2)]))
    #expect(notified.withLock { $0 })
    #expect(store.needsResponse.map(\.id) == ["c", "a"])
  }
}

// MARK: - SessionListWriteAndPagingTests

/// Optimistic sidebar edits rollback and saved folder restoration on SessionListStore.
@MainActor
@Suite("Sidebar edits and folder state", .timeLimit(.minutes(1)))
struct SessionListWriteAndPagingTests {
  private static let ids = ["conv_a", "conv_b", "conv_c"]

  private static func row(_ id: String, _ fields: String = "") -> String {
    #"{"id":"\#(id)","title":"Title of \#(id)","status":"idle","created_at":1,"# + fields
      + #""permission_level":4}"#
  }

  private func connected(_ server: RouteServer) async throws -> ConnectionStore {
    let rows = Self.ids.map { Self.row($0) }.joined(separator: ",")
    server.route("/v1/sessions", .json(#"{"object":"list","data":[\#(rows)],"has_more":false}"#))
    for id in Self.ids { server.route("/v1/sessions/\(id)", method: "GET", .json(Self.row(id))) }
    let store = try await connectedStore(server)
    let list = store.sessionList
    try await eventually("the list") { list.isLoaded && list.visible.count == Self.ids.count }
    return store
  }

  @Test("A rename shows while the server holds it, and only its own row's readers hear of it")
  func heldRename() async throws {
    let server = RouteServer()
    let gate = server.hold("/v1/sessions/conv_a", method: "PATCH")
    server.route(
      "/v1/sessions/conv_a", method: "PATCH", .json(Self.row("conv_a", #""title":"Renamed","#)))
    let store = try await connected(server)
    let list = store.sessionList
    let otherHeard = Mutex(false)
    withObservationTracking {
      _ = (list.session("conv_b"), list.attention(of: "conv_b"))
    } onChange: {
      otherHeard.withLock { $0 = true }
    }
    let ownHeard = Mutex(false)
    withObservationTracking {
      _ = list.session("conv_a")
    } onChange: {
      ownHeard.withLock { $0 = true }
    }

    let renaming = Task { await list.rename("conv_a", to: "Renamed") }
    try await eventually("the new title") { list.session("conv_a")?.title == "Renamed" }
    try await eventually("the write") { gate.arrivals == 1 }
    #expect(list.editError == nil)
    gate.release()
    #expect(await renaming.value)
    #expect(list.session("conv_a")?.title == "Renamed")
    #expect(ownHeard.withLock { $0 })
    #expect(!otherHeard.withLock { $0 }, "a reader of another session is not notified")
  }

  @Test("A refused rename puts the old title back and offers the rename again")
  func refusedRename() async throws {
    let server = RouteServer()
    let gate = server.hold("/v1/sessions/conv_a", method: "PATCH")
    server.fail("/v1/sessions/conv_a", method: "PATCH", status: 409, detail: "Not yours")
    let store = try await connected(server)
    let list = store.sessionList

    let renaming = Task { await list.rename("conv_a", to: "Renamed") }
    try await eventually("the new title") { list.session("conv_a")?.title == "Renamed" }
    gate.release()
    #expect(await !renaming.value)
    try await eventually("the old title") { list.session("conv_a")?.title == "Title of conv_a" }
    #expect(list.editError?.message.contains("Not yours") == true)
  }

  @Test("Archiving several sends every write at once and reports the ones refused")
  func batchArchive() async throws {
    let server = RouteServer()
    let gates = Self.ids.map { server.hold("/v1/sessions/\($0)", method: "PATCH") }
    server.route(
      "/v1/sessions/conv_a", method: "PATCH", .json(Self.row("conv_a", #""archived":true,"#)))
    server.fail("/v1/sessions/conv_b", method: "PATCH", status: 409, detail: "Not yours")
    server.route(
      "/v1/sessions/conv_c", method: "PATCH", .json(Self.row("conv_c", #""archived":true,"#)))
    let store = try await connected(server)
    let list = store.sessionList

    let archiving = Task { await list.setArchived(Self.ids, true) }
    try await eventually("the rows to leave") { list.visible.isEmpty }
    #expect(list.departing == Set(Self.ids))
    try await eventually("every write, none waiting for another") {
      gates.allSatisfy { $0.arrivals == 1 }
    }
    for gate in gates { gate.release() }
    #expect(await archiving.value == ["conv_b"])
    #expect(list.departing.isEmpty)
    #expect(list.editError?.message.contains("Not yours") == true)
    try await eventually("the refused row") { list.visible.map(\.id) == ["conv_b"] }
  }

  @Test("a saved account restores its folder subscriptions before rows arrive")
  func restoredFolderSubscription() throws {
    let store = try disconnectedStore(RouteServer())
    let paging = store.sessionList.paging
    let url = "https://example.test"
    let account = "\(url)\nviewer"
    paging.savedOpenFolders = { $0 == account ? ["runs"] : [] }
    store.apply(.savedListShown(serverUrl: url, viewerId: nil))
    #expect(store.sessionListAccountID == nil)
    store.apply(.savedListShown(serverUrl: url, viewerId: "viewer"))
    #expect(paging.openFolderIDs == ["runs"])
    paging.setOpenFolders(["work"])
    let server = ConnectedServer(
      baseUrl: url, serverName: nil, userId: "viewer", accountId: account, mode: .accounts)
    store.apply(.connectionChanged(phase: .connected(server: server)))
    #expect(paging.openFolderIDs == ["work"], "the live list confirms the cached owner")
    store.apply(.savedListShown(serverUrl: nil, viewerId: nil))
    store.apply(.connectionChanged(phase: .disconnected))
    #expect(paging.openFolderIDs.isEmpty)
  }
}
