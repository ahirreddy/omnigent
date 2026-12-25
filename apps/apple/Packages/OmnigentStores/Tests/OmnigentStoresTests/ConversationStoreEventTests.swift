import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@Suite("Conversation events, decisions, and list state", .timeLimit(.minutes(1)))
struct ConversationStoreEventTests {
  @Test func resetsChangesMisfitsLinkAndRunner() async throws {
    let conv = try (try await liveStore(Server())).conv()
    conv.resetRows(3, [tRow("a")], hdr: sHdr(holder: true))
    #expect(conv.header == nil && conv.revision == 3)
    conv.resetRows(4, [tRow("a")], hdr: sHdr())
    #expect(conv.rows.map(\.id) == ["a"] && conv.header?.id == "conv_a")
    conv.applyRows(
      5, [.insert(index: 1, row: tRow("b")), .remove(id: "a")], hdr: sHdr(holder: true))
    #expect(
      conv.rows.map(\.id) == ["b"] && conv.revision == 5 && conv.header?.id == "conv_a"
        && conv.errors.isEmpty)
    for bad: RowOp in [
      .update(index: 0, row: tRow("other")), .update(index: 9, row: tRow("b")),
      .remove(id: "missing"), .insert(index: 9, row: tRow("late")),
    ] {
      conv.resetRows(5, [tRow("b")], hdr: sHdr())
      conv.applyRows(6, [bad])
      #expect(conv.revision == 5)
      if case .RowOps = conv.errors.last {} else { Issue.record("errors: \(conv.errors)") }
    }
    let (drop, fatal) = (
      CoreError.InvalidState(message: "dropped"), CoreError.InvalidState(message: "gone")
    )
    conv.dismissErrors()
    conv.hydrated()
    for (link, preHydr, expHydr, expErrs) in [
      (
        LinkState.reconnecting(reason: drop, failures: 1, delayMs: 100), false, false,
        [] as [CoreError]
      ),
      (.live, false, false, []), (.failed(error: fatal), true, true, [fatal]),
      (.connecting, false, true, [fatal]),
    ] {
      if preHydr { conv.hydrated() }
      conv.linkChanged(link)
      #expect(conv.link == link && conv.isHydrated == expHydr && conv.errors == expErrs)
    }
    conv.dismissErrors()
    let asleep = CoreError.Terminal(
      kind: .runnerUnavailable, message: "asleep", requiresSignIn: false)
    for _ in 0..<2 { conv.record(asleep) }
    #expect(conv.runnerUnavailable == asleep && conv.errors.isEmpty)
    conv.resetRows(6, [], hdr: sHdr())
    #expect(conv.runnerUnavailable == asleep)
    conv.applyRows(7, [], hdr: sHdr(status: .running))
    #expect(conv.runnerUnavailable == nil && conv.isRunning)
  }
  @Test func historyInterruptDivergenceAndDigest() async throws {
    let srv = Server()
    srv.fail(evPath, "POST")
    let store = try await liveStore(srv)
    let (conv, reads) = (try store.conv(), srv.hits("\(convA)/items"))
    conv.loadOlderHistory()
    conv.historyPagingChanged(hasOlder: true, isLoading: true)
    #expect(conv.hasOlderHistory && conv.isLoadingOlderHistory)
    conv.loadOlderHistory()
    #expect(srv.hits("\(convA)/items") == reads && conv.olderHistoryReads == 0)
    for older in [false, true] {
      conv.historyPagingChanged(hasOlder: older, isLoading: false)
      #expect(conv.hasOlderHistory == older && conv.olderHistoryReads == 1)
    }
    try await waitFor { store.sessionList.isLoaded }
    store.sessionList.reset([rowSum("conv_a", 1, status: .running)])
    await conv.interrupt()
    #expect(store.sess()?.status == .running && !conv.errors.isEmpty)
    let (demo, demoID, demoConv) = try await demoSession()
    defer { demo.closeConversation(demoID) }
    let exp = demoConv.rows
    demoConv.applyRows(demoConv.revision + 1, [.remove(id: "not a row")])
    #expect(demoConv.errors.count == 1)
    try await waitFor { demoConv.rows == exp }
    let orig = tRow("answer", text: "first token")
    for (rowOp, rows, hit) in [
      (RowOp.update(index: 0, row: tRow("answer", text: "next")), [orig], false),
      (.update(index: 0, row: tRow("answer", intr: true)), [orig], true),
      (.insert(index: 0, row: orig), [], true),
    ] { #expect(TranscriptDigest.isAffected(by: [rowOp], in: rows) == hit) }
    let hidden = tRow("a", act: true, intr: true)
    let hDig = TranscriptDigest(rows: [hidden])
    #expect(TranscriptDigest(rows: []).isEmpty && hDig.isEmpty && !hDig.lastInterrupted)
    let active = tRow("accepted", role: .user, text: "working")
    var queued = tRow("waiting", role: .user, text: "next")
    queued.isEphemeral = true
    #expect(TranscriptDigest(rows: [active, queued, hidden]).lastConsumedPrompt == "working")
    var done = queued
    done.isEphemeral = false
    let hit = TranscriptDigest.isAffected(by: [.update(index: 1, row: done)], in: [active, queued])
    let dig = TranscriptDigest(rows: [tRow("a"), tRow("b", intr: true), hidden])
    #expect(hit && TranscriptDigest(rows: [active, done]).lastConsumedPrompt == "next")
    #expect(dig.lastInterrupted && dig.activityTitle == nil)
  }
  @Test func openConversationObservationAndRowWatches() async throws {
    let store = try await liveStore(Server())
    let obs: (() -> Void, () -> Void) -> Bool = { observationNotifies($0, when: $1) }
    let (readsA, readsAll) = ({ _ = store.openConversation("conv_a") }, { _ = store.conversations })
    for (read, fired, act, chk) in [
      (readsA, false, { _ = store.conversation("conv_b") }, { true }),
      (
        readsA, false, { store.closeConversation("conv_b") },
        { store.openConversation("conv_a") == nil }
      ),
      (
        readsA, true, { _ = store.conversation("conv_a") },
        { store.openConversation("conv_a") === store.conversations["conv_a"] }
      ),
      (
        readsA, true, { store.closeConversation("conv_a") },
        { store.openConversation("conv_a") == nil }
      ),
      (readsAll, true, { _ = store.conversation("conv_b") }, { true }),
      (readsAll, true, { store.closeConversation("conv_b") }, { true }),
    ] { #expect(obs(read, act) == fired && chk()) }
    let conv = try store.conv("s1")
    conv.resetRows(1, [tRow("q"), tRow("a")])
    let watch = conv.watchRow("q")
    let readRow = { _ = watch.row }
    #expect(watch.row == tRow("q") && conv.watchRow("q") === watch)
    #expect(
      !obs(readRow, { conv.applyRows(2, [.update(index: 1, row: tRow("a", text: "stream"))]) }))
    #expect(
      obs(readRow, { conv.applyRows(3, [.update(index: 0, row: tRow("q", text: "done"))]) })
        && watch.row?.text == "done")
    conv.resetRows(4, [tRow("a")])
    #expect(
      !obs({ _ = conv.watchRow("q") }, { conv.applyRows(5, [.insert(index: 1, row: tRow("q"))]) }))
    #expect(conv.watchRow("q").row == tRow("q"))
    conv.applyRows(6, [.remove(id: "q")])
    #expect(conv.watchRow("q").row == nil)
    conv.resetRows(7, [tRow("q", text: "back")])
    #expect(conv.watchRow("q").row?.text == "back")
  }
  @Test func missingSessionsAndOptimisticSends() async throws {
    let streams = FakeEventStreamTransport()
    let live = try await Live(streams: streams)
    let stale = try live.store.conv("gone")
    defer { live.store.closeConversation("gone") }
    var opened = await streams.waitForOpen()
    while !opened.0.url.hasSuffix("/v1/sessions/gone/stream") {
      opened = await streams.waitForOpen()
    }
    opened.1.response(status: 404, headers: [])
    try await waitFor { stale.answeredNotFoundBeforeLoading }
    #expect(stale.errors.isEmpty && !stale.isClosed)
    let nfErr = CoreError.Link(kind: .notFound, message: "HTTP 404", requiresSignIn: false)
    live.conv.linkChanged(.reconnecting(reason: nfErr, failures: 1, delayMs: 1_000))
    #expect(!live.conv.answeredNotFoundBeforeLoading && !live.conv.isClosed)
    live.conv.linkChanged(.failed(error: nfErr))
    #expect(live.conv.isClosed)
    let uRow: (String, String) -> Row = { tRow($0, role: .user, text: $1) }
    var pend = PendingMessages()
    let addedID = pend.add(text: "hello", attachments: [], transcript: [])
    let byID = try #require(addedID)
    pend.acknowledge(byID, itemID: "item_1")
    pend.retireEchoes(in: [uRow("item_2", "hello")])
    #expect(pend.rows.map(\.id) == [byID])
    pend.retireEchoes(in: [uRow("item_1", "reworded")])
    #expect(pend.rows.isEmpty)
    let shown = [uRow("old", "yes")]
    for _ in 0..<2 { _ = pend.add(text: "yes", attachments: [], transcript: shown) }
    let echo = uRow("new_1", "yes")
    for (rows, exp) in [
      ([uRow("older", "yes")] + shown, 2), (shown + [echo], 1),
      (shown + [echo, uRow("new_2", "yes")], 0),
    ] {
      pend.retireEchoes(in: rows)
      #expect(pend.rows.count == exp)
    }
    let act = try await Live()
    act.failPost()
    try await act.whileSending("Ship it") { #expect(act.conv.displayRows.count == 1) }
    #expect(act.conv.displayRows.isEmpty && act.comp.lastError != nil && act.comp.text == "Ship it")
    try await waitFor { !act.conv.isRunning }
    let item =
      #"{"id":"item_1","type":"message","role":"user","status":"completed","content":[{"type":"input_text","text":"Ship it"}],"created_at":1}"#
    act.srv.post(evPath, .json(#"{"queued":true,"item_id":"item_1"}"#))
    let rev = act.conv.displayRevision
    try await act.whileSending {
      #expect(
        act.conv.displayRows.map(\.text) == ["Ship it"]
          && act.conv.displayRows.first?.isEphemeral == true)
      #expect(act.conv.displayRevision != rev)
      try await waitFor { act.conv.isRunning }
      act.srv.list("\(convA)/items", item)
    }
    try await waitFor { act.conv.rows.count == 1 }
    #expect(
      act.conv.displayRows.map(\.id) == ["item_1"] && act.conv.sendCount == 1
        && act.comp.text.isEmpty)
  }
  @Test func rowOpsAndSessionListExpectations() async throws {
    let retained = (200..<400).map { tRow("m\($0)") }
    var prep = retained
    let pageOps =
      (0..<200).map { RowOp.insert(index: UInt32($0), row: tRow("m\($0)")) }
      + [.update(index: 201, row: tRow("m201", text: "edited")), .remove(id: "m50")]
    try applyRowOps(pageOps, to: &prep)
    let seqOps: [RowOp] = [
      .insert(index: 0, row: tRow("a")), .insert(index: 1, row: tRow("b")),
      .update(index: 0, row: tRow("a", text: "edited")), .remove(id: "b"),
      .insert(index: 0, row: tRow("c")),
    ]
    var seqRows: [Row] = []
    try applyRowOps(seqOps, to: &seqRows)
    let pageRef = try OmnigentCoreFFI.applyRowOps(rows: retained, ops: pageOps)
    let seqRef = try OmnigentCoreFFI.applyRowOps(rows: [], ops: seqOps)
    #expect(prep == pageRef && seqRows == seqRef && seqRows.map(\.id) == ["c", "a"])
    var inv = [tRow("a")]
    for bad in [RowOp.update(index: 0, row: tRow("z")), .remove(id: "missing")] {
      #expect(throws: RowOpMismatch.self) { try applyRowOps([bad], to: &inv) }
    }
    let store = SessionListStore()
    store.reset([rowSum("a", 1, reqs: 2)])
    #expect(
      store.needsResponse.map(\.id) == ["a"]
        && store.attention(of: "a") == .init(state: .needsYou, requests: 2))
    _ = try #require(store.expect(.running, for: "a"))
    #expect(store.session("a")?.status == .running && store.needsResponse.isEmpty)
    #expect(
      store.attention(of: "a") == .init(state: .working, requests: 0)
        && store.attentionTotals.sessionsNeedingYou == 0)
    store.put(rowSum("a", 2, reqs: 1))
    #expect(
      store.session("a")?.status == .needsResponse && store.attention(of: "a").state == .needsYou)
    store.reset([rowSum("a", 1, status: .running)])
    #expect(store.expect(.idle, for: "missing") == nil && store.session("missing") == nil)
    let (tok1, tok2) = (
      try #require(store.expect(.idle, for: "a")), try #require(store.expect(.idle, for: "a"))
    )
    store.withdrawExpectation(tok1, for: "a")
    #expect(store.session("a")?.status == .idle)
    store.withdrawExpectation(tok2, for: "a")
    #expect(store.session("a")?.status == .running)
    store.expectationLifetime = .milliseconds(20)
    _ = try #require(store.expect(.idle, for: "a"))
    #expect(store.session("a")?.status == .idle)
    try await waitFor { store.session("a")?.status == .running }
    store.reset([
      rowSum("current", 9, status: .running, reqs: 7), rowSum("other", 8, reqs: 2),
      rowSum("archived", 7, reqs: 1, arch: true), rowSum("shared", 6, reqs: 3, readOnly: true),
      rowSum("busy", 5, status: .running), rowSum("failed", 4, fail: "Invalid API key"),
      rowSum("seen", 3), rowSum("fresh", 2),
    ])
    store.unreadIDs = ["fresh", "other"]
    #expect(store.attention(of: "current") == .init(state: .needsYou, requests: 7))
    #expect(store.attention(of: "shared") == .init(state: .working, requests: 0))
    for (id, state) in [
      ("failed", AttentionState.failed), ("busy", .working), ("fresh", .unread), ("seen", .idle),
      ("unknown", .idle),
    ] { #expect(store.attention(of: id).state == state) }
    let totals = AttentionTotals(
      sessionsNeedingYou: 3, requests: 10, working: 2, failed: 1, unread: 1)
    let run = filterSessions(sessions: Array(store.sessionsByID.values), text: "", filter: .running)
    #expect(
      store.attentionTotals == totals
        && store.needsResponse.map(\.id) == ["current", "other", "archived"])
    #expect(run.map(\.id) == ["shared", "busy"])
  }
  @Test func decisionAnswersAndUnconfirmedDelivery() async throws {
    let path = "\(convA)/elicitations/ask1/resolve"
    let live = try await Live(
      fields: #""pending_elicitations":[{"elicitation_id":"ask1","params":{"message":"Approve?"}}]"#
    )
    let dec = live.conv.decisions
    try await waitFor { dec.pending.count == 1 }
    let card = try #require(dec.pending.first)
    live.srv.fail(path, "POST")
    await dec.resolve(card, with: .approve)
    #expect(dec.answers.isEmpty && dec.pending.map(\.id) == ["ask1"] && dec.errors["ask1"] != nil)
    try await live.settle()
    #expect(live.srv.hits(path, "POST") == 1)
    live.srv.post(path, .json("{}"))
    let reread = live.srv.hold(convA, "GET")
    try await held(
      live.srv, path, "POST", { await dec.resolve(card, with: .decline) },
      {
        #expect(dec.answers == ["ask1": .decline] && dec.pending.isEmpty && dec.errors.isEmpty)
        await dec.resolve(card, with: .approve)
        #expect(dec.answers == ["ask1": .decline])
      })
    try await waitFor { reread.arrivals > 0 }
    #expect(
      dec.answers == ["ask1": .decline] && dec.cards.map(\.id) == ["ask1"] && dec.pending.isEmpty
        && dec.errors.isEmpty)
    live.srv.get(convA, snap(#""pending_elicitations":[]"#))
    reread.release()
    try await waitFor { dec.cards.isEmpty }
    #expect(dec.answers.isEmpty && live.srv.hits(path, "POST") == 2)
    let req: (String, String) -> String = {
      #"{"elicitation_id":"ask1","params":{"message":"Approve?","policy_name":"kiro_native_permission","native_delivery":{"state":"\#($0)","attempt":"\#($1)","action":"accept"}}}"#
    }
    let pend: (String, String) -> String = { #""pending_elicitations":[\#(req($0, $1))]"# }
    let rLive = try await Live(fields: pend("ready", "first"))
    let rDec = rLive.conv.decisions
    try await waitFor { rDec.pending.count == 1 }
    let rCard = try #require(rDec.pending.first)
    rLive.srv.post(path, .json("{}"))
    try await held(
      rLive.srv, path, "POST", { await rDec.resolve(rCard, with: .approve) },
      { rLive.srv.get(convA, snap(pend("sending", "first"))) })
    try await rLive.settle()
    #expect(rDec.pending.isEmpty)
    rLive.srv.get(convA, snap(pend("unconfirmed", "second")))
    let evt =
      #"{"type":"response.elicitation_request",\#(req("unconfirmed", "second").dropFirst())"#
    rLive.stream.chunk(bytes: sseEvent("response.elicitation_request", evt))
    try await waitFor { rDec.pending.count == 1 }
    #expect(rDec.answers.isEmpty)
    await rDec.resolve(try #require(rDec.pending.first), with: .approve)
    let sent = try rLive.srv.reqs(path, "POST").map {
      try rLive.srv.body($0)["_meta"] as? [String: String]
    }
    #expect(sent == [["native_delivery_attempt": "first"], ["native_delivery_attempt": "second"]])
  }
}
