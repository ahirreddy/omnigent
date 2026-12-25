import Observation
import OmnigentCoreFFI
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentStores

private nonisolated final class BoolFlag: Sendable { let lock = Mutex(false) }

@Suite("Session list index, notifications, and writes", .timeLimit(.minutes(1)))
struct SessionListIndexTests {
  private static let writeIDs = ["conv_a", "conv_b", "conv_c"]
  private func row(
    _ id: String, _ time: Int64, status: SessionListStatus = .idle, reqs: UInt32 = 0,
    pin: Bool = false, arch: Bool = false
  ) -> SessionSummary {
    rowSum(id, time, title: "Session \(id)", status: status, reqs: reqs, pin: pin, arch: arch)
  }
  private func obs(_ read: () -> Void, _ change: () -> Void) -> Bool {
    observationNotifies(read, when: change)
  }
  private func expectMatchesCore(_ store: SessionListStore, _ step: String) {
    let all = Array(store.sessionsByID.values)
    let vis = filterSessions(sessions: all, text: store.searchText, filter: store.filter)
    let tot = attentionTotals(sessions: all, unreadIds: Array(store.unreadIDs))
    let attn = Dictionary(
      uniqueKeysWithValues: all.map {
        ($0.id, sessionAttention(session: $0, isUnread: store.unreadIDs.contains($0.id)))
      })
    let need = filterSessions(
      sessions: all.filter { attn[$0.id]?.state == .needsYou }, text: "", filter: .needsResponse)
    #expect(
      store.archivedByID == store.sessionsByID.mapValues(\.isArchived) && store.visible == vis,
      "\(step)")
    #expect(store.hasSeveralVisible == (vis.count > 1) && store.attentionTotals == tot, "\(step)")
    #expect(store.attentionByID == attn && store.needsResponse == need, "\(step)")
    #expect(
      store.contents.visible == vis && store.contents.attention == attn
        && store.contents.totals == tot, "\(step)")
  }
  @Test func keptValuesMatchTheCore() {
    let (store, reload) = (SessionListStore(), [row("b", 2), row("f", 7, status: .running)])
    let initRows = [
      row("a", 1), row("b", 2, status: .running), row("c", 3, reqs: 2), row("d", 4, arch: true),
    ]
    let steps: [(String, () -> Void)] = [
      ("init", { store.reset(initRows) }), ("in place", { store.put(self.row("c", 3)) }),
      ("move", { store.put(self.row("a", 9)) }),
      ("asking", { store.put(self.row("b", 2, reqs: 1), self.row("e", 5, reqs: 3)) }),
      ("answered", { store.put(self.row("e", 5, reqs: 1)) }),
      ("expected", { store.expect(.running, for: "b") }),
      ("unread", { store.unreadIDs = ["a", "d", "gone"] }),
      ("pin", { store.put(self.row("c", 3, pin: true)) }),
      ("search", { store.searchText = "session b" }), ("filter", { store.filter = .archived }),
      ("archive", { store.put(self.row("b", 2, arch: true)) }),
      ("filtered", { store.put(self.row("d", 8, arch: true)) }),
      ("unsearch", { store.searchText = "" }), ("all", { store.filter = .all }),
      ("remove", { store.drop("a", "unknown") }), ("reload", { store.reset(reload) }),
      ("same", { store.reset(reload) }), ("clear", { store.clear() }),
    ]
    for (step, change) in steps {
      change()
      expectMatchesCore(store, step)
    }
    #expect(store.visible.isEmpty && store.contents.unreadIDs.isEmpty)
  }
  @Test func placementMovesAndLiveness() {
    let store = SessionListStore()
    func mut(_ base: SessionSummary, _ edit: (inout SessionSummary) -> Void) -> SessionSummary {
      var copy = base
      edit(&copy)
      return copy
    }
    let cfg = { makeConfig(agent: "agent", harness: "claude-sdk", host: "host", online: $0) }
    store.reset([mut(row("a", 1)) { $0.configuration = cfg(false) }])
    let lRev = store.placementRevision
    store.put(mut(row("a", 1)) { $0.configuration = cfg(true) })
    #expect(
      store.placementRevision == lRev && store.session("a")?.configuration?.runnerOnline == true)
    store.reset([row("a", 1), row("b", 2), row("c", 3)])
    #expect(store.visible.map(\.id) == ["c", "b", "a"])
    var rev = store.placementRevision
    let first = mut(row("c", 6, status: .running)) {
      ($0.title, $0.preview, $0.canStop) = ("Renamed", "A new message", true)
      ($0.backgroundWorkRunning, $0.blockedOn) = (true, "permission prompt")
    }
    let (asked, pin) = (row("b", 2, reqs: 1), row("a", 9))
    let asked2 = mut(asked) { $0.preview = "Approve?" }
    let pin2 = mut(pin) { $0.isPinned = true }
    let steps: [(Bool, String, () -> Void, () -> Bool)] = [
      (false, "text", { store.put(first) }, { store.visible.first == first }),
      (false, "same", { store.put(first) }, { true }),
      (false, "unread", { store.unreadIDs = ["a"] }, { true }),
      (false, "draft", { store.setDraft("a", true) }, { true }),
      (
        false, "expected", { store.expect(.needsResponse, for: "b") },
        { store.visible[1].status == .needsResponse }
      ),
      (false, "request", { store.put(asked) }, { true }),
      (false, "waiting", { store.put(asked2) }, { store.needsResponse == [asked2] }),
      (true, "order", { store.put(pin) }, { store.visible.map(\.id) == ["a", "c", "b"] }),
      (true, "pin", { store.put(pin2) }, { true }),
      (true, "workspace", { store.put(mut(pin2) { $0.workspace = "/work/a" }) }, { true }),
      (true, "search", { store.searchText = "renamed" }, { store.visible.map(\.id) == ["c"] }),
      (false, "same search", { store.searchText = "Renamed" }, { true }),
      (true, "filter", { store.filter = .archived }, { true }),
      (true, "arrive", { store.put(self.row("d", 4, arch: true)) }, { true }),
      (true, "leave", { store.drop("d") }, { true }),
      (false, "hidden", { store.put(self.row("b", 3)) }, { true }),
    ]
    for (moved, label, act, chk) in steps {
      act()
      #expect(store.placementRevision == (moved ? rev + 1 : rev) && chk(), "\(label)")
      rev = store.placementRevision
    }
  }
  private final class Follower: SessionListFollower {
    var told = 0
    func sessionListChanged(_ list: SessionListStore) { told += 1 }
  }
  @Test func marksContentsFollowersAndTabMembership() {
    let store = SessionListStore()
    let (arch, unreadA, draftA, contents) = (
      { _ = store.archivedByID }, { _ = store.isUnread("a") }, { _ = store.hasDraft("a") },
      { _ = (store.contents, store.placementRevision) }
    )
    for (read, fired, chg, chk) in [
      (arch, true, { store.reset([self.row("a", 1)]) }, { true }),
      (arch, false, { store.put(self.row("a", 2, status: .running)) }, { true }),
      (arch, true, { store.put(self.row("a", 3, arch: true)) }, { true }),
      (arch, true, { store.drop("a") }, { true }),
      (arch, true, { store.reset([self.row("a", 1), self.row("b", 2)]) }, { true }),
      (unreadA, false, { store.unreadIDs = ["b"] }, { !store.isUnread("a") }),
      (unreadA, true, { store.unreadIDs = ["a", "b"] }, { store.isUnread("a") }),
      (unreadA, true, { store.unreadIDs = ["b"] }, { true }),
      (draftA, false, { store.setDraft("b", true) }, { !store.hasDraft("a") }),
      (
        draftA, true, { store.setDraft("a", true) },
        { store.hasDraft("a") && store.contents.draftSessionIDs == ["a", "b"] }
      ),
      (draftA, true, { store.clear() }, { !store.hasDraft("a") }),
    ] { #expect(obs(read, chg) == fired && chk()) }
    store.reset([row("a", 1), row("b", 2)])
    #expect(
      !obs(contents) { store.put(row("b", 3)) } && store.contents.visible.first?.updatedAt == 3)
    #expect(!obs(contents) { store.unreadIDs = ["a"] } && store.contents.unreadIDs == ["a"])
    #expect(obs(contents) { store.put(row("a", 4)) })
    let (followed, follower) = (SessionListStore(), Follower())
    for _ in 0..<2 { followed.follow(follower) }
    followed.reset([row("a", 1), row("b", 2)])
    followed.put(row("a", 1))
    #expect(follower.told == 1)
    (followed.unreadIDs, followed.searchText) = (["a"], "a")
    followed.setDraft("b", true)
    #expect(follower.told == 4)
    var dropped: Follower? = Follower()
    weak let held = dropped
    if let dropped { followed.follow(dropped) }
    dropped = nil
    followed.filter = .archived
    #expect(held == nil && follower.told == 5)
  }
  @Test func targetedRowAndAggregateNotifications() {
    let (store, initRows) = (
      SessionListStore(), [rowSum("a", 1), rowSum("b", 2, status: .running)]
    )
    store.reset(initRows)
    store.unreadIDs = ["a"]
    let all = {
      _ = (store.sessionsByID, store.visible, store.attentionByID, store.attentionTotals)
    }
    #expect(
      !obs(
        all,
        {
          store.put(initRows[1])
          (store.unreadIDs, store.searchText) = (["a"], "")
        }))
    #expect(obs(all) { store.put(rowSum("b", 3)) })
    #expect(store.attention(of: "b").state == .idle && store.attention(of: "a").state == .unread)
    store.reset([rowSum("a", 1), rowSum("b", 2)])
    let readsA = { _ = (store.session("a"), store.attention(of: "a"), store.parent(of: "a")) }
    let (attnA, attnB, noAct, sev, needs) = (
      { _ = store.attention(of: "a") }, { _ = store.attention(of: "b") },
      { _ = store.sessionWithoutActivity("a") }, { _ = store.hasSeveralVisible },
      { _ = store.needsResponse }
    )
    var chg = rowSum("a", 9)
    chg.preview = "A new message"
    var ren = chg
    ren.title = "Renamed"
    for (read, fired, act, chk) in [
      (readsA, false, { store.put(rowSum("b", 3)) }, { true }),
      (readsA, false, { store.put(rowSum("c", 4)) }, { true }),
      (readsA, false, { store.drop("c") }, { true }),
      (readsA, false, { store.unreadIDs = ["b"] }, { true }),
      (readsA, true, { store.put(rowSum("a", 5)) }, { store.session("a")?.updatedAt == 5 }),
      (
        attnA, true, { store.unreadIDs = ["a", "b"] }, { store.attention(of: "a").state == .unread }
      ),
      (attnB, false, { store.put(rowSum("b", 6)) }, { true }),
      (readsA, true, { store.drop("a") }, { store.session("a") == nil }),
      ({ _ = store.session("d") }, true, { store.put(rowSum("d", 7)) }, { true }),
    ] { #expect(obs(read, act) == fired && chk()) }
    store.reset([rowSum("a", 1), rowSum("b", 2)])
    for (read, fired, act, chk) in [
      (noAct, false, { store.put(chg) }, { store.session("a")?.preview == "A new message" }),
      (noAct, true, { store.put(ren) }, { store.sessionWithoutActivity("a")?.title == "Renamed" }),
      (noAct, false, { store.put(rowSum("b", 3)) }, { true }),
      (noAct, true, { store.drop("a") }, { store.sessionWithoutActivity("a") == nil }),
      (noAct, true, { store.put(ren) }, { true }),
    ] { #expect(obs(read, act) == fired && chk()) }
    let snapA = store.sessionWithoutActivity("a")
    #expect(snapA?.preview.isEmpty == true && snapA?.updatedAt == 0)
    store.clear()
    #expect(!store.hasSeveralVisible)
    for (fired, multi, act) in [
      (false, false, { store.reset([rowSum("a", 1)]) }),
      (true, true, { store.put(rowSum("b", 2)) }),
      (false, true, { store.put(rowSum("a", 3)) }), (false, true, { store.put(rowSum("c", 4)) }),
      (true, false, { store.drop("b", "c") }),
    ] { #expect(obs(sev, act) == fired && store.hasSeveralVisible == multi) }
    store.reset([rowSum("a", 1, reqs: 1), rowSum("b", 2)])
    #expect(
      store.needsResponse.map(\.id) == ["a"]
        && !obs(needs) { store.put(rowSum("b", 3, status: .running)) })
    #expect(
      obs(needs) { store.put(rowSum("c", 4, reqs: 2)) }
        && store.needsResponse.map(\.id) == ["c", "a"])
  }
  @Test func optimisticWritesBatchArchiveAndSavedFolders() async throws {
    let rowJSON: (String, String) -> String = { id, add in
      #"{"id":"\#(id)","title":"Title of \#(id)","status":"idle","created_at":1,\#(add)"permission_level":4}"#
    }
    let srv = Server()
    srv.route("/v1/sessions", listJSON(Self.writeIDs.map { rowJSON($0, "") }))
    for id in Self.writeIDs { srv.get("/v1/sessions/\(id)", .json(rowJSON(id, ""))) }
    let list = (try await liveStore(srv)).sessionList
    try await waitFor { list.isLoaded && list.visible.count == Self.writeIDs.count }
    srv.fail(convA, "PATCH", status: 409, detail: "Not yours")
    let refused = try await held(
      srv, { await list.rename("conv_a", to: "Renamed") },
      { try await waitFor { list.session("conv_a")?.title == "Renamed" } })
    #expect(!refused)
    try await waitFor { list.session("conv_a")?.title == "Title of conv_a" }
    #expect(list.editError?.message.contains("Not yours") == true)
    list.dismissEditError()
    let watch: (() -> Void) -> () -> Bool = { read in
      let flag = BoolFlag()
      withObservationTracking(read) { flag.lock.withLock { $0 = true } }
      return { flag.lock.withLock { $0 } }
    }
    srv.patch(convA, .json(rowJSON("conv_a", #""title":"Renamed","#)))
    let otherHeard = watch { _ = (list.session("conv_b"), list.attention(of: "conv_b")) }
    let ownHeard = watch { _ = list.session("conv_a") }
    let renamed = try await held(
      srv, { await list.rename("conv_a", to: "Renamed") },
      {
        try await waitFor { list.session("conv_a")?.title == "Renamed" }
        #expect(list.editError == nil)
      })
    #expect(renamed && list.session("conv_a")?.title == "Renamed" && ownHeard() && !otherHeard())
    let gates = Self.writeIDs.map { srv.hold("/v1/sessions/\($0)", "PATCH") }
    srv.patch(convA, .json(rowJSON("conv_a", #""archived":true,"#)))
    srv.fail("/v1/sessions/conv_b", "PATCH", status: 409, detail: "Not yours")
    srv.patch("/v1/sessions/conv_c", .json(rowJSON("conv_c", #""archived":true,"#)))
    let arch = Task { await list.setArchived(Self.writeIDs, true) }
    try await waitFor { list.visible.isEmpty && gates.allSatisfy { $0.arrivals == 1 } }
    #expect(list.departing == Set(Self.writeIDs))
    for gate in gates { gate.release() }
    let failed = await arch.value
    #expect(
      failed == ["conv_b"] && list.departing.isEmpty
        && list.editError?.message.contains("Not yours") == true)
    try await waitFor { list.visible.map(\.id) == ["conv_b"] }
    let saved = try offlineStore(Server())
    let (paging, url) = (saved.sessionList.paging, "https://example.test")
    let acct = "\(url)\nviewer"
    paging.savedOpenFolders = { $0 == acct ? ["runs"] : [] }
    saved.apply(.savedListShown(serverUrl: url, viewerId: nil))
    #expect(saved.sessionListAccountID == nil)
    saved.apply(.savedListShown(serverUrl: url, viewerId: "viewer"))
    #expect(paging.openFolderIDs == ["runs"])
    paging.setOpenFolders(["work"])
    saved.setPhase(
      .connected(
        server: .init(
          baseUrl: url, serverName: nil, userId: "viewer", accountId: acct, mode: .accounts)))
    #expect(paging.openFolderIDs == ["work"])
    saved.applyAll(
      .savedListShown(serverUrl: nil, viewerId: nil), .connectionChanged(phase: .disconnected))
    #expect(paging.openFolderIDs.isEmpty)
  }
}
