import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@MainActor
@Suite("Conversation events, decisions, and list state", .timeLimit(.minutes(1)))
struct ConversationStoreEventTests {
  private func change(_ ops: [RowOp], header: SessionHeader? = nil) -> TranscriptChange {
    TranscriptChange(rows: ops, header: header, sections: nil)
  }

  @Test func resetsChangesMisfitsLinkAndRunner() async throws {
    let store = try await connectedStore(RouteServer())
    let conv = try #require(store.conversation("conv_a"))
    let row = { transcriptRow($0) }
    let reset: (UInt64, [Row], SessionHeader) -> Void = { rev, rows, hdr in
      conv.reset(revision: rev, rows: rows, header: hdr, sections: [], decisions: [])
    }
    reset(3, [row("a")], sessionHeader(placeholder: true))
    #expect(conv.header == nil && conv.revision == 3)
    reset(4, [row("a")], sessionHeader())
    #expect(conv.rows.map(\.id) == ["a"] && conv.header?.id == "conv_a")
    let ops: [RowOp] = [.insert(index: 1, row: row("b")), .remove(id: "a")]
    conv.apply(revision: 5, change: change(ops, header: sessionHeader(placeholder: true)))
    #expect(conv.rows.map(\.id) == ["b"] && conv.revision == 5 && conv.header?.id == "conv_a")
    #expect(conv.errors.isEmpty)
    let misfits: [RowOp] = [
      .update(index: 0, row: row("other")), .update(index: 9, row: row("b")),
      .remove(id: "missing"), .insert(index: 9, row: row("late")),
    ]
    for misfit in misfits {
      reset(5, [row("b")], sessionHeader())
      conv.apply(revision: 6, change: change([misfit]))
      #expect(conv.revision == 5)
      guard case .RowOps = conv.errors.last else {
        Issue.record("errors: \(conv.errors)")
        return
      }
    }
    conv.dismissErrors()
    conv.hydrated()
    let dropped = CoreError.InvalidState(message: "dropped")
    conv.linkChanged(.reconnecting(reason: dropped, failures: 1, delayMs: 100))
    #expect(!conv.isHydrated && conv.errors.isEmpty)
    conv.linkChanged(.live)
    #expect(conv.link == .live && !conv.isHydrated)
    conv.hydrated()
    let fatal = CoreError.InvalidState(message: "gone")
    conv.linkChanged(.failed(error: fatal))
    #expect(conv.isHydrated && conv.errors.last == fatal)
    conv.linkChanged(.connecting)
    #expect(conv.errors == [fatal])
    conv.dismissErrors()
    #expect(conv.errors.isEmpty)
    let asleep = CoreError.Terminal(
      kind: .runnerUnavailable, message: "asleep", requiresSignIn: false)
    conv.record(asleep)
    conv.record(asleep)
    #expect(conv.runnerUnavailable == asleep && conv.errors.isEmpty)
    reset(6, [], sessionHeader())
    #expect(conv.runnerUnavailable == asleep)
    conv.apply(revision: 7, change: change([], header: sessionHeader(status: .running)))
    #expect(conv.runnerUnavailable == nil && conv.isRunning)
  }

  @Test func historyInterruptDivergenceAndDigest() async throws {
    let srv = RouteServer()
    srv.fail(eventsPath, method: "POST")
    let store = try await connectedStore(srv)
    let conv = try #require(store.conversation("conv_a"))
    let reads = srv.requests(to: "\(sessionPath)/items").count
    conv.loadOlderHistory()
    conv.historyPagingChanged(hasOlder: true, isLoading: true)
    #expect(conv.hasOlderHistory && conv.isLoadingOlderHistory)
    conv.loadOlderHistory()
    #expect(srv.requests(to: "\(sessionPath)/items").count == reads && conv.olderHistoryReads == 0)
    conv.historyPagingChanged(hasOlder: false, isLoading: false)
    #expect(!conv.hasOlderHistory && conv.olderHistoryReads == 1)
    conv.historyPagingChanged(hasOlder: true, isLoading: false)
    #expect(conv.olderHistoryReads == 1)
    try await eventually("list") { store.sessionList.isLoaded }
    store.sessionList.apply(.reset(sessions: [makeSummary("conv_a", 1, status: .running)]))
    await conv.interrupt()
    #expect(store.sessionList.session("conv_a")?.status == .running && !conv.errors.isEmpty)
    let (demo, demoID, demoConv) = try await demoSession()
    defer { demo.closeConversation(demoID) }
    let expected = demoConv.rows
    demoConv.apply(revision: demoConv.revision + 1, change: change([.remove(id: "not a row")]))
    #expect(demoConv.errors.count == 1)
    try await eventually("reset") { demoConv.rows == expected }
    let orig = transcriptRow("answer", text: "first token")
    let affectCases: [(RowOp, [Row], Bool)] = [
      (.update(index: 0, row: transcriptRow("answer", text: "next")), [orig], false),
      (.update(index: 0, row: transcriptRow("answer", interrupted: true)), [orig], true),
      (.insert(index: 0, row: orig), [], true),
    ]
    for (rowOp, rows, affected) in affectCases {
      #expect(TranscriptDigest.isAffected(by: [rowOp], in: rows) == affected)
    }
    let hidden = transcriptRow("a", activityOnly: true, interrupted: true)
    let hiddenDigest = TranscriptDigest(rows: [hidden])
    #expect(
      TranscriptDigest(rows: []).isEmpty && hiddenDigest.isEmpty && !hiddenDigest.lastInterrupted)
    let active = transcriptRow("accepted", role: .user, text: "working")
    var queued = transcriptRow("waiting", role: .user, text: "next")
    queued.isEphemeral = true
    #expect(TranscriptDigest(rows: [active, queued, hidden]).lastConsumedPrompt == "working")
    var consumed = queued
    consumed.isEphemeral = false
    let affected = TranscriptDigest.isAffected(
      by: [.update(index: 1, row: consumed)], in: [active, queued])
    #expect(affected && TranscriptDigest(rows: [active, consumed]).lastConsumedPrompt == "next")
    let digest = TranscriptDigest(rows: [
      transcriptRow("a"), transcriptRow("b", interrupted: true), hidden,
    ])
    #expect(digest.lastInterrupted && digest.activityTitle == nil)
  }

  @Test func openConversationObservationAndRowWatches() async throws {
    let store = try await connectedStore(RouteServer())
    let notifies: (() -> Void, () -> Void) -> Bool = { observationNotifies($0, when: $1) }
    let readsA = { _ = store.openConversation("conv_a") }
    let readsAll = { _ = store.conversations }
    #expect(!notifies(readsA, { _ = store.conversation("conv_b") }))
    #expect(
      !notifies(readsA, { store.closeConversation("conv_b") })
        && store.openConversation("conv_a") == nil)
    #expect(notifies(readsA, { _ = store.conversation("conv_a") }))
    #expect(store.openConversation("conv_a") === store.conversations["conv_a"])
    #expect(
      notifies(readsA, { store.closeConversation("conv_a") })
        && store.openConversation("conv_a") == nil)
    #expect(notifies(readsAll, { _ = store.conversation("conv_b") }))
    #expect(notifies(readsAll, { store.closeConversation("conv_b") }))
    let conv = try #require(store.conversation("s1"))
    let row: (String, String) -> Row = { transcriptRow($0, text: $1) }
    let applyOp: (UInt64, RowOp) -> Void = { conv.apply(revision: $0, change: change([$1])) }
    conv.reset(
      revision: 1, rows: [row("q", ""), row("a", "")], header: nil, sections: [], decisions: [])
    let watch = conv.watchRow("q")
    let readRow = { _ = watch.row }
    #expect(watch.row == row("q", "") && conv.watchRow("q") === watch)
    #expect(!notifies(readRow, { applyOp(2, .update(index: 1, row: row("a", "stream"))) }))
    #expect(
      notifies(readRow, { applyOp(3, .update(index: 0, row: row("q", "done"))) })
        && watch.row?.text == "done")
    conv.reset(revision: 4, rows: [row("a", "")], header: nil, sections: [], decisions: [])
    #expect(
      !notifies({ _ = conv.watchRow("q") }, { applyOp(5, .insert(index: 1, row: row("q", ""))) }))
    #expect(conv.watchRow("q").row == row("q", ""))
    applyOp(6, .remove(id: "q"))
    #expect(conv.watchRow("q").row == nil)
    conv.reset(revision: 7, rows: [row("q", "back")], header: nil, sections: [], decisions: [])
    #expect(conv.watchRow("q").row?.text == "back")
  }

  @Test func missingSessionsAndOptimisticSends() async throws {
    let streams = FakeEventStreamTransport()
    let live = try await LiveComposer(streams: streams)
    let stale = try #require(live.store.conversation("gone"))
    defer { live.store.closeConversation("gone") }
    var opened = await streams.waitForOpen()
    while !opened.0.url.hasSuffix("/v1/sessions/gone/stream") {
      opened = await streams.waitForOpen()
    }
    opened.1.response(status: 404, headers: [])
    try await eventually("404") { stale.answeredNotFoundBeforeLoading }
    #expect(stale.errors.isEmpty && !stale.isClosed)
    let notFound = CoreError.Link(kind: .notFound, message: "HTTP 404", requiresSignIn: false)
    live.conversation.linkChanged(.reconnecting(reason: notFound, failures: 1, delayMs: 1_000))
    #expect(!live.conversation.answeredNotFoundBeforeLoading && !live.conversation.isClosed)
    live.conversation.linkChanged(.failed(error: notFound))
    #expect(live.conversation.isClosed)
    let userRow: (String, String) -> Row = { transcriptRow($0, role: .user, text: $1) }
    var pending = PendingMessages()
    let added = pending.add(text: "hello", attachments: [], transcript: [])
    let byID = try #require(added)
    pending.acknowledge(byID, itemID: "item_1")
    pending.retireEchoes(in: [userRow("item_2", "hello")])
    #expect(pending.rows.map(\.id) == [byID])
    pending.retireEchoes(in: [userRow("item_1", "reworded")])
    #expect(pending.rows.isEmpty)
    let shown = [userRow("old", "yes")]
    _ = pending.add(text: "yes", attachments: [], transcript: shown)
    _ = pending.add(text: "yes", attachments: [], transcript: shown)
    pending.retireEchoes(in: [userRow("older", "yes")] + shown)
    #expect(pending.rows.count == 2)
    let firstEcho = userRow("new_1", "yes")
    pending.retireEchoes(in: shown + [firstEcho])
    #expect(pending.rows.count == 1)
    pending.retireEchoes(in: shown + [firstEcho, userRow("new_2", "yes")])
    #expect(pending.rows.isEmpty)
    let active = try await LiveComposer()
    let conv = active.conversation
    active.failPost()
    try await active.whileSending("Ship it") { #expect(conv.displayRows.count == 1) }
    #expect(
      conv.displayRows.isEmpty && active.composer.lastError != nil
        && active.composer.text == "Ship it")
    try await eventually("idle") { !conv.isRunning }
    let item =
      #"{"id":"item_1","type":"message","role":"user","status":"completed","content":[{"type":"input_text","text":"Ship it"}],"created_at":1}"#
    active.server.route(eventsPath, method: "POST", .json(#"{"queued":true,"item_id":"item_1"}"#))
    let rev = conv.displayRevision
    try await active.whileSending {
      #expect(conv.displayRows.map(\.text) == ["Ship it"])
      #expect(conv.displayRows.first?.isEphemeral == true && conv.displayRevision != rev)
      try await eventually("working") { conv.isRunning }
      active.server.route(
        "\(sessionPath)/items", .json(#"{"object":"list","data":[\#(item)],"has_more":false}"#))
    }
    try await eventually("echo") { conv.rows.count == 1 }
    #expect(
      conv.displayRows.map(\.id) == ["item_1"] && conv.sendCount == 1
        && active.composer.text.isEmpty)
  }

  @Test func rowOpsAndSessionListExpectations() async throws {
    let retained = (200..<400).map { transcriptRow("m\($0)") }
    var prepended = retained
    var pageOps = (0..<200).map { RowOp.insert(index: UInt32($0), row: transcriptRow("m\($0)")) }
    pageOps.append(.update(index: 201, row: transcriptRow("m201", text: "edited")))
    pageOps.append(.remove(id: "m50"))
    try applyRowOps(pageOps, to: &prepended)
    let pageRef = try OmnigentCoreFFI.applyRowOps(rows: retained, ops: pageOps)
    #expect(prepended == pageRef)
    let seqOps: [RowOp] = [
      .insert(index: 0, row: transcriptRow("a")), .insert(index: 1, row: transcriptRow("b")),
      .update(index: 0, row: transcriptRow("a", text: "edited")), .remove(id: "b"),
      .insert(index: 0, row: transcriptRow("c")),
    ]
    var seqRows: [Row] = []
    try applyRowOps(seqOps, to: &seqRows)
    let seqRef = try OmnigentCoreFFI.applyRowOps(rows: [], ops: seqOps)
    #expect(seqRows == seqRef && seqRows.map(\.id) == ["c", "a"])
    var invalid = [transcriptRow("a")]
    for badOp in [RowOp.update(index: 0, row: transcriptRow("z")), .remove(id: "missing")] {
      #expect(throws: RowOpMismatch.self) { try applyRowOps([badOp], to: &invalid) }
    }
    let store = SessionListStore()
    store.apply(.reset(sessions: [makeSummary("a", 1, requests: 2)]))
    #expect(
      store.needsResponse.map(\.id) == ["a"]
        && store.attention(of: "a") == SessionAttention(state: .needsYou, requests: 2))
    _ = try #require(store.expect(.running, for: "a"))
    #expect(store.session("a")?.status == .running && store.needsResponse.isEmpty)
    #expect(
      store.attention(of: "a") == SessionAttention(state: .working, requests: 0)
        && store.attentionTotals.sessionsNeedingYou == 0)
    store.apply(.upsert(sessions: [makeSummary("a", 2, requests: 1)]))
    #expect(
      store.session("a")?.status == .needsResponse && store.attention(of: "a").state == .needsYou)
    store.apply(.reset(sessions: [makeSummary("a", 1, status: .running)]))
    #expect(store.expect(.idle, for: "missing") == nil && store.session("missing") == nil)
    let firstTok = try #require(store.expect(.idle, for: "a"))
    let secondTok = try #require(store.expect(.idle, for: "a"))
    store.withdrawExpectation(firstTok, for: "a")
    #expect(store.session("a")?.status == .idle)
    store.withdrawExpectation(secondTok, for: "a")
    #expect(store.session("a")?.status == .running)
    store.expectationLifetime = .milliseconds(20)
    _ = try #require(store.expect(.idle, for: "a"))
    #expect(store.session("a")?.status == .idle)
    try await eventually("expires") { store.session("a")?.status == .running }
    let mix = [
      makeSummary("current", 9, status: .running, requests: 7),
      makeSummary("other", 8, requests: 2), makeSummary("archived", 7, requests: 1, archived: true),
      makeSummary("shared", 6, requests: 3, readOnly: true),
      makeSummary("busy", 5, status: .running),
      makeSummary("failed", 4, failure: "Invalid API key"),
      makeSummary("seen", 3), makeSummary("fresh", 2),
    ]
    store.apply(.reset(sessions: mix))
    store.unreadIDs = ["fresh", "other"]
    #expect(store.attention(of: "current") == SessionAttention(state: .needsYou, requests: 7))
    #expect(store.attention(of: "shared") == SessionAttention(state: .working, requests: 0))
    let states: [(String, AttentionState)] = [
      ("failed", .failed), ("busy", .working), ("fresh", .unread), ("seen", .idle),
      ("unknown", .idle),
    ]
    for (id, state) in states { #expect(store.attention(of: id).state == state) }
    let totals = AttentionTotals(
      sessionsNeedingYou: 3, requests: 10, working: 2, failed: 1, unread: 1)
    #expect(
      store.attentionTotals == totals
        && store.needsResponse.map(\.id) == ["current", "other", "archived"])
    let running = filterSessions(
      sessions: Array(store.sessionsByID.values), text: "", filter: .running)
    #expect(running.map(\.id) == ["shared", "busy"])
  }

  @Test func decisionAnswersAndUnconfirmedDelivery() async throws {
    let resolvePath = "\(sessionPath)/elicitations/ask1/resolve"
    let waiting =
      #""pending_elicitations":[{"elicitation_id":"ask1","params":{"message":"Approve?"}}]"#
    let live = try await LiveComposer(fields: waiting)
    let dec = live.conversation.decisions
    try await eventually("card") { dec.pending.count == 1 }
    let card = try #require(dec.pending.first)
    live.server.fail(resolvePath, method: "POST")
    await dec.resolve(card, with: .approve)
    #expect(dec.answers.isEmpty && dec.pending.map(\.id) == ["ask1"] && dec.errors["ask1"] != nil)
    try await live.settle()
    #expect(live.server.requests(to: resolvePath, method: "POST").count == 1)
    live.server.route(resolvePath, method: "POST", .json("{}"))
    let reread = live.server.hold(sessionPath, method: "GET")
    try await whileHeld(live.server, path: resolvePath, method: "POST") {
      await dec.resolve(card, with: .decline)
    } during: {
      #expect(dec.answers == ["ask1": .decline] && dec.pending.isEmpty && dec.errors.isEmpty)
      await dec.resolve(card, with: .approve)
      #expect(dec.answers == ["ask1": .decline])
    }
    try await eventually("reread") { reread.arrivals > 0 }
    #expect(dec.answers == ["ask1": .decline] && dec.cards.map(\.id) == ["ask1"])
    #expect(dec.pending.isEmpty && dec.errors.isEmpty)
    live.server.route(sessionPath, method: "GET", snapshot(#""pending_elicitations":[]"#))
    reread.release()
    try await eventually("retires") { dec.cards.isEmpty }
    #expect(dec.answers.isEmpty && live.server.requests(to: resolvePath, method: "POST").count == 2)
    let request: (String, String) -> String = { state, attempt in
      #"{"elicitation_id":"ask1","params":{"message":"Approve?","policy_name":"kiro_native_permission","native_delivery":{"state":"\#(state)","attempt":"\#(attempt)","action":"accept"}}}"#
    }
    let pending: (String, String) -> String = { #""pending_elicitations":[\#(request($0, $1))]"# }
    let retryLive = try await LiveComposer(fields: pending("ready", "first"))
    let retryDec = retryLive.conversation.decisions
    try await eventually("retry card") { retryDec.pending.count == 1 }
    let retryCard = try #require(retryDec.pending.first)
    retryLive.server.route(resolvePath, method: "POST", .json("{}"))
    try await whileHeld(retryLive.server, path: resolvePath, method: "POST") {
      await retryDec.resolve(retryCard, with: .approve)
    } during: {
      retryLive.server.route(sessionPath, method: "GET", snapshot(pending("sending", "first")))
    }
    try await retryLive.settle()
    #expect(retryDec.pending.isEmpty)
    retryLive.server.route(sessionPath, method: "GET", snapshot(pending("unconfirmed", "second")))
    let event =
      #"{"type":"response.elicitation_request",\#(request("unconfirmed", "second").dropFirst())"#
    retryLive.stream.chunk(bytes: sseEvent("response.elicitation_request", event))
    try await eventually("reopens") { retryDec.pending.count == 1 }
    #expect(retryDec.answers.isEmpty)
    await retryDec.resolve(try #require(retryDec.pending.first), with: .approve)
    let sent = try retryLive.server.requests(to: resolvePath, method: "POST").map {
      try retryLive.server.body(of: $0)["_meta"] as? [String: String]
    }
    #expect(sent == [["native_delivery_attempt": "first"], ["native_delivery_attempt": "second"]])
  }
}
