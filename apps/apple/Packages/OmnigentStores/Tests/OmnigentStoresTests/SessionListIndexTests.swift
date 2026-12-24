import Observation
import OmnigentCoreFFI
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentStores

private nonisolated final class BoolFlag: Sendable {
  let lock = Mutex(false)
}

@MainActor
@Suite("Session list index, notifications, and writes", .timeLimit(.minutes(1)))
struct SessionListIndexTests {
  private static let writeIDs = ["conv_a", "conv_b", "conv_c"]
  private func row(
    _ id: String, _ time: Int64, status: SessionListStatus = .idle, requests: UInt32 = 0,
    pinned: Bool = false, archived: Bool = false
  ) -> SessionSummary {
    makeSummary(
      id, time, title: "Session \(id)", status: status, requests: requests, pinned: pinned,
      archived: archived)
  }
  private func notifies(_ read: () -> Void, _ change: () -> Void) -> Bool {
    observationNotifies(read, when: change)
  }
  private func expectMatchesCore(_ store: SessionListStore, _ step: String) {
    let all = Array(store.sessionsByID.values)
    let visible = filterSessions(sessions: all, text: store.searchText, filter: store.filter)
    let totals = attentionTotals(sessions: all, unreadIds: Array(store.unreadIDs))
    let attn = Dictionary(
      uniqueKeysWithValues: all.map {
        ($0.id, sessionAttention(session: $0, isUnread: store.unreadIDs.contains($0.id)))
      })
    let needing = all.filter { attn[$0.id]?.state == .needsYou }
    let needsResp = filterSessions(sessions: needing, text: "", filter: .needsResponse)
    #expect(store.archivedByID == store.sessionsByID.mapValues(\.isArchived), "\(step)")
    #expect(store.visible == visible && store.hasSeveralVisible == (visible.count > 1), "\(step)")
    #expect(store.attentionTotals == totals && store.attentionByID == attn, "\(step)")
    #expect(store.needsResponse == needsResp && store.contents.visible == visible, "\(step)")
    #expect(store.contents.attention == attn && store.contents.totals == totals, "\(step)")
  }

  @Test func keptValuesMatchTheCore() {
    let store = SessionListStore()
    let put: (SessionSummary...) -> Void = { store.apply(.upsert(sessions: $0)) }
    let initRows = [
      row("a", 1), row("b", 2, status: .running), row("c", 3, requests: 2),
      row("d", 4, archived: true),
    ]
    let reload = [row("b", 2), row("f", 7, status: .running)]
    let steps: [(String, () -> Void)] = [
      ("init", { store.apply(.reset(sessions: initRows)) }),
      ("in place", { put(self.row("c", 3)) }), ("move", { put(self.row("a", 9)) }),
      ("asking", { put(self.row("b", 2, requests: 1), self.row("e", 5, requests: 3)) }),
      ("answered", { put(self.row("e", 5, requests: 1)) }),
      ("expected", { store.expect(.running, for: "b") }),
      ("unread", { store.unreadIDs = ["a", "d", "gone"] }),
      ("pin", { put(self.row("c", 3, pinned: true)) }),
      ("search", { store.searchText = "session b" }), ("filter", { store.filter = .archived }),
      ("archive", { put(self.row("b", 2, archived: true)) }),
      ("filtered", { put(self.row("d", 8, archived: true)) }),
      ("unsearch", { store.searchText = "" }), ("all", { store.filter = .all }),
      ("remove", { store.apply(.remove(ids: ["a", "unknown"])) }),
      ("reload", { store.apply(.reset(sessions: reload)) }),
      ("same", { store.apply(.reset(sessions: reload)) }), ("clear", { store.clear() }),
    ]
    for (step, change) in steps {
      change()
      expectMatchesCore(store, step)
    }
    #expect(store.visible.isEmpty && store.contents.unreadIDs.isEmpty)
  }

  @Test func placementMovesAndLiveness() {
    let store = SessionListStore()
    let put: (SessionSummary) -> Void = { store.apply(.upsert(sessions: [$0])) }
    var liveRow = row("a", 1)
    liveRow.configuration = makeConfig(agentID: "agent", harness: "claude-sdk", host: "host")
    store.apply(.reset(sessions: [liveRow]))
    let livenessRev = store.placementRevision
    liveRow.configuration = makeConfig(
      agentID: "agent", harness: "claude-sdk", host: "host", online: true)
    put(liveRow)
    #expect(
      store.placementRevision == livenessRev
        && store.session("a")?.configuration?.runnerOnline == true)
    store.apply(.reset(sessions: [row("a", 1), row("b", 2), row("c", 3)]))
    #expect(store.visible.map(\.id) == ["c", "b", "a"])
    var rev = store.placementRevision
    let step: (Bool, String, () -> Void) -> Void = { moved, label, change in
      change()
      #expect(store.placementRevision == (moved ? rev + 1 : rev), "\(label)")
      rev = store.placementRevision
    }
    var first = row("c", 6, status: .running)
    first.title = "Renamed"
    first.preview = "A new message"
    first.canStop = true
    first.backgroundWorkRunning = true
    first.blockedOn = "permission prompt"
    step(false, "text") { put(first) }
    #expect(store.visible.first == first)
    step(false, "same") { put(first) }
    step(false, "unread") { store.unreadIDs = ["a"] }
    step(false, "draft") { store.setDraft("a", true) }
    step(false, "expected") { store.expect(.needsResponse, for: "b") }
    #expect(store.visible[1].status == .needsResponse)
    var asked = row("b", 2, requests: 1)
    step(false, "request") { put(asked) }
    asked.preview = "Approve?"
    step(false, "waiting") { put(asked) }
    #expect(store.needsResponse == [asked])
    var pinned = row("a", 9)
    step(true, "order") { put(pinned) }
    #expect(store.visible.map(\.id) == ["a", "c", "b"])
    pinned.isPinned = true
    step(true, "pin") { put(pinned) }
    pinned.workspace = "/work/a"
    step(true, "workspace") { put(pinned) }
    step(true, "search") { store.searchText = "renamed" }
    #expect(store.visible.map(\.id) == ["c"])
    step(false, "same search") { store.searchText = "Renamed" }
    step(true, "filter") { store.filter = .archived }
    step(true, "arrive") { put(self.row("d", 4, archived: true)) }
    step(true, "leave") { store.apply(.remove(ids: ["d"])) }
    step(false, "hidden") { put(self.row("b", 3)) }
  }

  private final class Follower: SessionListFollower {
    var told = 0
    func sessionListChanged(_ list: SessionListStore) { told += 1 }
  }

  @Test func marksContentsFollowersAndTabMembership() {
    let store = SessionListStore()
    let put: (SessionSummary) -> Void = { store.apply(.upsert(sessions: [$0])) }
    let arch = { _ = store.archivedByID }
    let archSteps: [(Bool, () -> Void)] = [
      (true, { store.apply(.reset(sessions: [self.row("a", 1)])) }),
      (false, { put(self.row("a", 2, status: .running)) }),
      (true, { put(self.row("a", 3, archived: true)) }),
      (true, { store.apply(.remove(ids: ["a"])) }),
    ]
    for (fired, change) in archSteps { #expect(notifies(arch, change) == fired) }
    store.apply(.reset(sessions: [row("a", 1), row("b", 2)]))
    let unreadA = { _ = store.isUnread("a") }
    #expect(!notifies(unreadA) { store.unreadIDs = ["b"] } && !store.isUnread("a"))
    #expect(notifies(unreadA) { store.unreadIDs = ["a", "b"] } && store.isUnread("a"))
    #expect(notifies(unreadA) { store.unreadIDs = ["b"] })
    let draftA = { _ = store.hasDraft("a") }
    #expect(!notifies(draftA) { store.setDraft("b", true) } && !store.hasDraft("a"))
    #expect(notifies(draftA) { store.setDraft("a", true) } && store.hasDraft("a"))
    #expect(store.contents.draftSessionIDs == ["a", "b"])
    #expect(notifies(draftA) { store.clear() } && !store.hasDraft("a"))
    store.apply(.reset(sessions: [row("a", 1), row("b", 2)]))
    let contents = { _ = (store.contents, store.placementRevision) }
    #expect(
      !notifies(contents) { put(row("b", 3)) } && store.contents.visible.first?.updatedAt == 3)
    #expect(!notifies(contents) { store.unreadIDs = ["a"] } && store.contents.unreadIDs == ["a"])
    #expect(notifies(contents) { put(row("a", 4)) })
    let followed = SessionListStore()
    let follower = Follower()
    followed.follow(follower)
    followed.follow(follower)
    followed.apply(.reset(sessions: [row("a", 1), row("b", 2)]))
    followed.apply(.upsert(sessions: [row("a", 1)]))
    #expect(follower.told == 1)
    followed.unreadIDs = ["a"]
    followed.setDraft("b", true)
    followed.searchText = "a"
    #expect(follower.told == 4)
    var dropped: Follower? = Follower()
    weak let held = dropped
    if let dropped { followed.follow(dropped) }
    dropped = nil
    #expect(held == nil)
    followed.filter = .archived
    #expect(follower.told == 5)
  }

  @Test func targetedRowAndAggregateNotifications() {
    let store = SessionListStore()
    let put: (SessionSummary) -> Void = { store.apply(.upsert(sessions: [$0])) }
    let rem: ([String]) -> Void = { store.apply(.remove(ids: $0)) }
    let initial = [makeSummary("a", 1), makeSummary("b", 2, status: .running)]
    store.apply(.reset(sessions: initial))
    store.unreadIDs = ["a"]
    let all = {
      _ = (store.sessionsByID, store.visible, store.attentionByID, store.attentionTotals)
    }
    let noop = {
      put(initial[1])
      store.unreadIDs = ["a"]
      store.searchText = ""
    }
    #expect(!notifies(all, noop) && notifies(all) { put(makeSummary("b", 3)) })
    #expect(store.attention(of: "b").state == .idle && store.attention(of: "a").state == .unread)
    store.apply(.reset(sessions: [makeSummary("a", 1), makeSummary("b", 2)]))
    let readsA = { _ = (store.session("a"), store.attention(of: "a"), store.parent(of: "a")) }
    let quietA: [() -> Void] = [
      { put(makeSummary("b", 3)) }, { put(makeSummary("c", 4)) },
      { rem(["c"]) }, { store.unreadIDs = ["b"] },
    ]
    for action in quietA { #expect(!notifies(readsA, action)) }
    #expect(notifies(readsA) { put(makeSummary("a", 5)) } && store.session("a")?.updatedAt == 5)
    #expect(notifies({ _ = store.attention(of: "a") }, { store.unreadIDs = ["a", "b"] }))
    #expect(store.attention(of: "a").state == .unread)
    #expect(!notifies({ _ = store.attention(of: "b") }, { put(makeSummary("b", 6)) }))
    #expect(notifies(readsA) { rem(["a"]) } && store.session("a") == nil)
    #expect(notifies({ _ = store.session("d") }, { put(makeSummary("d", 7)) }))
    store.apply(.reset(sessions: [makeSummary("a", 1), makeSummary("b", 2)]))
    let noAct = { _ = store.sessionWithoutActivity("a") }
    var changed = makeSummary("a", 9)
    changed.preview = "A new message"
    #expect(!notifies(noAct) { put(changed) } && store.session("a")?.preview == "A new message")
    #expect(
      store.sessionWithoutActivity("a")?.preview.isEmpty == true
        && store.sessionWithoutActivity("a")?.updatedAt == 0)
    changed.title = "Renamed"
    #expect(
      notifies(noAct) { put(changed) } && store.sessionWithoutActivity("a")?.title == "Renamed")
    #expect(!notifies(noAct) { put(makeSummary("b", 3)) })
    #expect(notifies(noAct) { rem(["a"]) } && store.sessionWithoutActivity("a") == nil)
    #expect(notifies(noAct) { put(changed) })
    store.clear()
    let sev = { _ = store.hasSeveralVisible }
    let sevSteps: [(Bool, Bool, () -> Void)] = [
      (false, false, { store.apply(.reset(sessions: [makeSummary("a", 1)])) }),
      (true, true, { put(makeSummary("b", 2)) }), (false, true, { put(makeSummary("a", 3)) }),
      (false, true, { put(makeSummary("c", 4)) }), (true, false, { rem(["b", "c"]) }),
    ]
    #expect(!store.hasSeveralVisible)
    for (fired, multi, change) in sevSteps {
      #expect(notifies(sev, change) == fired && store.hasSeveralVisible == multi)
    }
    store.apply(.reset(sessions: [makeSummary("a", 1, requests: 1), makeSummary("b", 2)]))
    let needs = { _ = store.needsResponse }
    #expect(store.needsResponse.map(\.id) == ["a"])
    #expect(!notifies(needs) { put(makeSummary("b", 3, status: .running)) })
    #expect(notifies(needs) { put(makeSummary("c", 4, requests: 2)) })
    #expect(store.needsResponse.map(\.id) == ["c", "a"])
  }

  @Test func optimisticWritesBatchArchiveAndSavedFolders() async throws {
    let rowJSON: (String, String) -> String = { id, fields in
      #"{"id":"\#(id)","title":"Title of \#(id)","status":"idle","created_at":1,\#(fields)"permission_level":4}"#
    }
    let srv = RouteServer()
    let listJSON = Self.writeIDs.map { rowJSON($0, "") }.joined(separator: ",")
    srv.route("/v1/sessions", .json(#"{"object":"list","data":[\#(listJSON)],"has_more":false}"#))
    for id in Self.writeIDs {
      srv.route("/v1/sessions/\(id)", method: "GET", .json(rowJSON(id, "")))
    }
    let store = try await connectedStore(srv)
    let list = store.sessionList
    try await eventually("loaded") { list.isLoaded && list.visible.count == Self.writeIDs.count }
    srv.fail(sessionPath, method: "PATCH", status: 409, detail: "Not yours")
    let refused = try await whileHeld(srv) {
      await list.rename("conv_a", to: "Renamed")
    } during: {
      try await eventually("optimistic") { list.session("conv_a")?.title == "Renamed" }
    }
    #expect(!refused)
    try await eventually("reverted") { list.session("conv_a")?.title == "Title of conv_a" }
    #expect(list.editError?.message.contains("Not yours") == true)
    list.dismissEditError()
    let watch: (() -> Void) -> () -> Bool = { read in
      let flag = BoolFlag()
      withObservationTracking(read) { flag.lock.withLock { $0 = true } }
      return { flag.lock.withLock { $0 } }
    }
    srv.route(sessionPath, method: "PATCH", .json(rowJSON("conv_a", #""title":"Renamed","#)))
    let otherHeard = watch { _ = (list.session("conv_b"), list.attention(of: "conv_b")) }
    let ownHeard = watch { _ = list.session("conv_a") }
    let renamed = try await whileHeld(srv) {
      await list.rename("conv_a", to: "Renamed")
    } during: {
      try await eventually("held") { list.session("conv_a")?.title == "Renamed" }
      #expect(list.editError == nil)
    }
    #expect(renamed && list.session("conv_a")?.title == "Renamed")
    #expect(ownHeard() && !otherHeard())
    let gates = Self.writeIDs.map { srv.hold("/v1/sessions/\($0)", method: "PATCH") }
    srv.route(sessionPath, method: "PATCH", .json(rowJSON("conv_a", #""archived":true,"#)))
    srv.fail("/v1/sessions/conv_b", method: "PATCH", status: 409, detail: "Not yours")
    srv.route(
      "/v1/sessions/conv_c", method: "PATCH", .json(rowJSON("conv_c", #""archived":true,"#)))
    let archiving = Task { await list.setArchived(Self.writeIDs, true) }
    try await eventually("departing") {
      list.visible.isEmpty && gates.allSatisfy { $0.arrivals == 1 }
    }
    #expect(list.departing == Set(Self.writeIDs))
    for gate in gates { gate.release() }
    let failed = await archiving.value
    #expect(
      failed == ["conv_b"] && list.departing.isEmpty
        && list.editError?.message.contains("Not yours") == true)
    try await eventually("refused returns") { list.visible.map(\.id) == ["conv_b"] }
    let savedStore = try disconnectedStore(RouteServer())
    let paging = savedStore.sessionList.paging
    let url = "https://example.test"
    let acct = "\(url)\nviewer"
    paging.savedOpenFolders = { $0 == acct ? ["runs"] : [] }
    savedStore.apply(.savedListShown(serverUrl: url, viewerId: nil))
    #expect(savedStore.sessionListAccountID == nil)
    savedStore.apply(.savedListShown(serverUrl: url, viewerId: "viewer"))
    #expect(paging.openFolderIDs == ["runs"])
    paging.setOpenFolders(["work"])
    let conn = ConnectedServer(
      baseUrl: url, serverName: nil, userId: "viewer", accountId: acct, mode: .accounts)
    savedStore.apply(.connectionChanged(phase: .connected(server: conn)))
    #expect(paging.openFolderIDs == ["work"])
    savedStore.apply(.savedListShown(serverUrl: nil, viewerId: nil))
    savedStore.apply(.connectionChanged(phase: .disconnected))
    #expect(paging.openFolderIDs.isEmpty)
  }
}
