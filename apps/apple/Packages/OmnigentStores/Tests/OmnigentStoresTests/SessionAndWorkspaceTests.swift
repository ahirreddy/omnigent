import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentWorkspaceUI
import Synchronization
import Testing

@testable import OmnigentStores

@Suite("Workspace and pull request stores", .timeLimit(.minutes(1)))
struct WorkspaceAndPullRequestTests {
  private let envBase = "\(convA)/resources/environments/default"
  private func failure(_ call: () async throws -> Void) async -> WorkspaceFailure? {
    do {
      try await call()
      return nil
    } catch { return error as? WorkspaceFailure }
  }
  private func pay(_ body: String) -> HttpRes { .json("{\"payload\":\(body)}") }
  private func cnt(_ srv: Server, _ name: String) -> Int {
    srv.hits(TestJSON.wsPrefix + name, "POST")
  }
  @Test func workspaceEnvironmentSavesCommentsAndHostBrowsing() async throws {
    let (srv, dir) = (Server(), "\(envBase)/filesystem/outer")
    let (file, hFile) = ("\(envBase)/filesystem/notes.md", "\(dir)/note.txt")
    let avail = HttpRes.json(try recorded("workspace/recorded-environment-default.json"))
    let noRoot = HttpRes.json(
      #"{"id":"default","type":"environment","name":"workspace","metadata":{}}"#)
    let trans = HttpRes.json(#"{"error":{"code":"runner_unavailable"}}"#, status: 503)
    let box = Mutex([trans, avail, noRoot, .json("{}", status: 404), avail])
    srv.route(envBase, "GET") { _ in box.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } }
    let cmt: (String, String?) -> String = { id, who in
      #"{"id":"\#(id)","conversation_id":"conv_a","path":"a.rs","body":"look","status":"draft","start_index":0,"anchor_content":"let","created_at":100\#(who.map { #","created_by":"\#($0)""# } ?? "")}"#
    }
    srv.routes([
      file: .json(try recorded("workspace/recorded-file-text.json")),
      "\(convA)/comments": .json("[\(cmt("c1", "ada")),\(cmt("c2", "bob")),\(cmt("c3", nil))]"),
      dir: .json(#"{"object":"list","data":[{"path":"note.txt","type":"file"}]}"#),
      hFile: .json(#"{"object":"file_content","encoding":"utf-8","content":"hello"}"#),
      "/v1/sessions": TestJSON.list([
        #"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2,"workspace":"/work/repo"}"#
      ]),
    ])
    srv.route(file, method: "PUT", .json(#"{"created":false}"#))
    srv.route(hFile, method: "PUT", .json(#"{"created":false}"#))
    let conn = try await liveStore(srv)
    try await waitFor { conn.sess() != nil }
    let wks = try req(conn.workspace("conv_a"))
    defer { _ = conn }
    await wks.checkPanelEnvironment(reconnections: 0)
    chk(!wks.environmentIsAbsent, wks.lastError != nil)
    for _ in 0..<2 { await wks.checkPanelEnvironment(reconnections: 0) }
    chk(srv.hits(envBase) == 2, wks.environment?.root != nil)
    for (abs, nilEnv) in [(true, false), (true, true), (false, false)] {
      await wks.loadEnvironment()
      chk(wks.environmentIsAbsent == abs, !nilEnv || wks.environment == nil)
    }
    let (saved, conf) = try await (
      wks.save("notes.md", text: "new", base: nil),
      wks.save("notes.md", text: "mine", base: "not what is there")
    )
    if case .conflict(let latest) = conf {
      chk(saved == .saved, latest?.isEmpty == false, srv.hits(file, "PUT") == 1)
    } else {
      Issue.record("result: \(conf)")
    }
    wks.viewerID = { "ada" }
    let (rows, moved) = try await (
      wks.comments(on: "a.rs", text: "let x = 1"), wks.comments(on: "a.rs", text: "🍏\nlet x = 1")
    )
    wks.changedFilesInvalidated(environmentID: "other", update: .unavailable(message: "m"))
    chk(
      rows.map(\.id) == ["c1", "c2", "c3"], rows.map(\.canModify) == [true, false, true],
      rows.first?.sourceRange == 0..<3, moved.first?.sourceRange == 2..<5, wks.changesRevision == 0)
    wks.changedFilesInvalidated(environmentID: "default", update: .unavailable(message: "m"))
    let err = await failure { _ = try await wks.listDirectory("/outer", after: nil) }
    chk(
      wks.changesRevision == 1, !wks.canBrowseHost, wks.workingFolder == "/work/repo",
      err?.kind == .forbidden)
    var owner = try req(conn.sess())
    owner.permissionLevel = 4
    conn.sessionList.put(owner)
    let (page, bytes, hConf) = try await (
      wks.listDirectory("/outer", after: nil), wks.fileContents("/outer/note.txt"),
      wks.save("/outer/note.txt", text: "new", base: "changed")
    )
    let okSave = try await wks.save("/outer/note.txt", text: "new", base: "hello")
    srv.json(dir, #"{"error":{"message":"Outside"}}"#, 403)
    let forb = await failure { _ = try await wks.listDirectory("/outer", after: nil) }
    let prev = try wks.core.workspaceBrowseLocation(
      sessionId: "conv_a", environmentId: "default", path: "/outer/note.txt", allowHost: true)
    try await wks.core.signOut()
    await #expect(throws: CoreError.self) { _ = try await prev.bytes() }
    chk(
      page.entries.map(\.path) == ["/outer/note.txt"],
      String(data: bytes.data, encoding: .utf8) == "hello",
      hConf == .conflict(latest: "hello"), okSave == .saved, forb?.kind == .forbidden,
      (srv.reqs(dir) + srv.reqs(hFile)).allSatisfy { $0.url.contains("base=host") })
  }
  @Test func uncertainHostWriteReviewRecoveryAndConcurrency() async throws {
    let (srv, ghPath) = (Server(), TestJSON.ghPath)
    let started = Mutex(false)
    srv.routes([
      "/v1/info": .json(
        #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true,"features":{"workspace_sidebar_v2":true,"pull_requests_v2":true,"workspace_api_server_access":true}}"#
      ),
      "\(convA)/pull-requests": TestJSON.list(
        [
          #"{"url":"\#(TestJSON.prURL)","host":"github.com","repository":"o/r","number":7,"title":"Fix","relationship":"created","state":"OPEN"}"#
        ], extra: #","synced":true"#),
      TestJSON.wsPrefix + "GetCapabilities": .json(
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","UpdateLabels","GetPendingReview","StartPendingReview","AddPendingReviewComment","SubmitPendingReview","DiscardPendingReview"]}"#
      ), TestJSON.wsPrefix + "GetPullRequest": pay(TestJSON.prInfo),
      TestJSON.wsPrefix + "ListPullRequestFiles": .json(#"{"payload":{"files":[]}}"#),
      TestJSON.wsPrefix + "GetPullRequestDiff": pay(TestJSON.prPatch),
      TestJSON.wsPrefix + "UpdateLabels": .json(#"{"code":"internal"}"#, status: 500),
      ghPath: .json(TestJSON.prInfo),
      "\(ghPath)/diff": .json(#"{"object":"session.github.pr_diff","patch":""}"#),
    ])
    srv.route(TestJSON.wsPrefix + "GetPendingReview") { _ in
      let rev =
        started.withLock { $0 }
        ? #"{"id":"review-a","body":"","commit_oid":"abc","comment_count":0,"read_count":0}"#
        : "null"
      return .json(
        #"{"payload":{"object":"session.github.pr_pending_review","head_sha":"abc","review":\#(rev),"threads":[],"unplaced":[],"complete":true}}"#
      )
    }
    srv.route(TestJSON.wsPrefix + "StartPendingReview") { _ in
      started.withLock { $0 = true }
      return .json(
        #"{"payload":{"pr_url":"\#(TestJSON.prURL)","review_id":"review-a","commit_oid":"abc"}}"#)
    }
    srv.json(TestJSON.wsPrefix + "AddPendingReviewComment", #"{"message":"Thread changed."}"#, 400)
    let (initSt, defs) = (
      try req((try await liveStore(srv)).makePanelStore("conv_a")), try scratchDefaults()
    )
    let open: (String) async -> SessionPanelStore = { usr in
      let store = SessionPanelStore(
        sessionID: "conv_a", core: initSt.core, preferences: defs,
        writeHolds: PullRequestWriteHolds(defaults: defs))
      store.viewedScope = { .init(server: "https://example.org", user: usr) }
      await store.showPullRequest(TestJSON.prURL)
      return store
    }
    let first = await open("reader")
    chk(first.usesHostPullRequests, !first.servesPullRequestMethod("MergePullRequest"))
    await first.setLabel("bug", added: true)
    let next = await open("reader")
    chk(
      first.hasUnconfirmedPullRequestWrite, next.hasUnconfirmedPullRequestWrite,
      await aok({ await next.setLabel("bug", added: true) }, cnt(srv, "UpdateLabels") == 1))
    srv.json(TestJSON.wsPrefix + "GetPullRequest", "{}", 503)
    await next.reloadDetail()
    chk(
      next.detail.value?.pullRequest?.title == "Fix", next.detailRefreshError?.isHostOffline == true
    )
    srv.route(
      TestJSON.wsPrefix + "GetPullRequest",
      pay(
        TestJSON.prInfo.replacingOccurrences(
          of: #""labels":[]"#, with: #""labels":[{"name":"bug"}]"#)))
    await next.reloadDetail()
    chk(!next.hasUnconfirmedPullRequestWrite, next.detailRefreshError == nil)
    next.setReviewReply("Please explain.", for: "thread-a")
    chk(
      next.canAddPendingReviewDraft, !(await next.addPendingReviewDraft(thread: "thread-a")),
      next.recoveredDraftReviewIsCurrent, !next.canPublishReviewComment,
      !(await next.replyToReviewThread("thread-a")))
    let (otherBody, rest) = await (open("other").recoveredDraftBody, open("reader"))
    chk(
      otherBody == nil, rest.restorePendingDraft(), rest.recoveredDraftBody == "Please explain.",
      cnt(srv, "StartPendingReview") == 1)
    srv.json(
      TestJSON.wsPrefix + "AddPendingReviewComment",
      #"{"payload":{"pr_url":"\#(TestJSON.prURL)","review_id":"review-a","thread_id":"thread-a","comment":{"id":"draft-a","body":"Please explain."}}}"#
    )
    chk(
      await rest.addPendingReviewDraft(thread: "thread-a"), rest.recoveredDraftBody == nil,
      cnt(srv, "AddPendingReviewComment") == 2)
  }
  @Test func draftReconciliationHostRecoveryAndConcurrency() async throws {
    typealias Evid = PullRequestWriteEvidence
    let draft = PendingReviewDraft(
      id: "draft-a", body: "Revised", path: "notes.md", line: 3, canUpdate: true, canDelete: true)
    var page = PendingReviewPage(
      headSha: "head-a",
      review: PendingReviewSummary(
        id: "review-a", body: "", commitOid: "head-a", commentCount: 1, readCount: 1),
      drafts: [draft], complete: true)
    let edEv = Evid.editedDraft(
      review: "review-a", comment: "draft-a", bodyDigest: Evid.digest("Revised"), account: "reader")
    let delEv = Evid.deletedDraft(review: "review-a", comment: "draft-a", account: "reader")
    chk(
      edEv.confirmed(by: page, account: "reader"), !edEv.confirmed(by: page, account: "other"),
      !delEv.confirmed(by: page, account: "reader"),
      ok(
        { (page.drafts, page.complete) = ([], false) },
        !delEv.confirmed(by: page, account: "reader")),
      ok({ page.complete = true }, delEv.confirmed(by: page, account: "reader")),
      ok({ page.review = nil }, !delEv.confirmed(by: page, account: "reader")))
    let (srv, ghPath) = (Server(), TestJSON.ghPath)
    srv.routes([
      "/v1/info": .json(
        #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true,"features":{"workspace_sidebar_v2":true,"pull_requests_v2":true,"workspace_api_server_access":true}}"#
      ),
      "\(convA)/pull-requests": TestJSON.list([], extra: #","synced":true"#),
      TestJSON.wsPrefix + "GetCapabilities": .json(#"{"capabilities":["GetPullRequest"]}"#),
      TestJSON.wsPrefix + "GetPullRequest": .json("{}", status: 503),
      ghPath: .json(TestJSON.prInfo),
      "\(ghPath)/diff": .json(#"{"object":"session.github.pr_diff","patch":""}"#),
    ])
    let hSt = try req((try await liveStore(srv)).makePanelStore("conv_a"))
    let setDet: (HttpRes) -> Void = { srv.route(TestJSON.wsPrefix + "GetPullRequest", $0) }
    chk(await aok({ await hSt.showPullRequest(TestJSON.prURL) }, hSt.hostRecovery == .waiting))
    for exp in [PullRequestHostRecovery.reconnecting, .unreachable(returned: false)] {
      chk(await aok({ await hSt.reloadDetail() }, hSt.hostRecovery == exp))
    }
    chk(
      !hSt.observeHostAvailability(.offline), hSt.observeHostAvailability(.online),
      hSt.hostRecovery == .unreachable(returned: true))
    let tmout =
      #"{"object":"session.github.info","available":true,"auth":{"authenticated":false,"accounts":[{"login":"reader","state":"timeout"}]}}"#
    setDet(pay(tmout))
    chk(await aok({ await hSt.reloadDetail() }, hSt.hostRecovery == .repository))
    setDet(pay(tmout.replacingOccurrences(of: "timeout", with: "error")))
    chk(await aok({ await hSt.reloadDetail() }, hSt.hostRecovery == nil))
    for (res, shows) in [
      (pay(TestJSON.prInfo), false), (.json("{}", status: 503), false),
      (.json("{}", status: 503), true), (pay(TestJSON.prInfo), false),
    ] {
      setDet(res)
      chk(await aok({ await hSt.reloadDetail() }, hSt.showsLastLoadedHostDetail == shows))
    }
    srv.json(
      "/v1/info", #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#)
    let store = try req((try await liveStore(srv)).makePanelStore("conv_a"))
    await store.showPullRequest(TestJSON.prURL)
    let gates = ["labels", "reviewers", "merge-options"].map {
      srv.hold("\(ghPath)/\($0)", method: "GET")
    }
    async let lblRead: Void = store.loadRepositoryLabels()
    async let revRead: Void = store.loadReviewCandidates()
    async let optRead: Void = store.loadMergeOptions()
    try await waitFor { gates.allSatisfy { $0.arrivals > 0 } }
    store.showPullRequestList()
    srv.routes([
      "\(ghPath)/labels": TestJSON.list([#"{"name":"stale"}"#]),
      "\(ghPath)/reviewers": TestJSON.list([#"{"login":"stale","kind":"user"}"#]),
      "\(ghPath)/merge-options": .json(#"{"methods":["merge"],"default":"merge"}"#),
    ])
    for gate in gates { gate.release() }
    _ = await (lblRead, revRead, optRead)
    chk(
      store.repositoryLabels.value == nil, store.reviewCandidates.value == nil,
      store.mergeOptions.value == nil)
    await store.showPullRequest(TestJSON.prURL)
    try await held(
      srv, "\(ghPath)/labels", "POST", { await store.setLabel("bug", added: true) },
      {
        chk(store.pendingEdit == .labels, !(await store.postComment("too soon")))
        store.showPullRequestList()
        srv.post("\(ghPath)/labels", .json(#"{"labels":[{"name":"bug"}]}"#))
      })
    chk(store.pendingEdit == nil, store.detail == .idle)
  }
}

@Suite("Conversation events, decisions, and list state", .timeLimit(.minutes(1)))
struct ConversationStoreEventTests {
  private func hdr(_ status: TurnStatus = .idle, holder: Bool = false) -> SessionHeader {
    CoreFix.header(id: "conv_a", title: "conv_a", status: status, permission: 4, holder: holder)
  }
  @Test func resetsMisfitsLinkRunnerHistoryAndWatches() async throws {
    let srv = Server()
    srv.fail(evPath, method: "POST")
    let store = try await liveStore(srv)
    let conv = try store.conv()
    chk(
      ok({ conv.resetRows(3, [tRow("a")], hdr: hdr(holder: true)) }, conv.header == nil),
      ok({ conv.resetRows(4, [tRow("a")], hdr: hdr()) }, conv.header?.id == "conv_a"))
    conv.applyRows(
      5, [.insert(index: 1, row: tRow("b")), .remove(id: "a")], hdr: hdr(holder: true))
    chk(conv.rows.map(\.id) == ["b"], conv.header?.id == "conv_a")
    for badOp: RowOp in [
      .update(index: 0, row: tRow("other")), .update(index: 9, row: tRow("b")),
      .remove(id: "missing"), .insert(index: 9, row: tRow("late")),
    ] {
      conv.resetRows(5, [tRow("b")], hdr: hdr())
      conv.applyRows(6, [badOp])
      chk(conv.revision == 5, { if case .RowOps = conv.errors.last { true } else { false } }())
    }
    let (drop, fatal) = (
      CoreError.InvalidState(message: "drop"), CoreError.InvalidState(message: "gone")
    )
    conv.dismissErrors()
    conv.hydrated()
    for (link, pre, hydr, errs) in [
      (
        LinkState.reconnecting(reason: drop, failures: 1, delayMs: 100), false, false,
        [] as [CoreError]
      ),
      (.failed(error: fatal), true, true, [fatal]), (.connecting, false, true, [fatal]),
    ] {
      if pre { conv.hydrated() }
      conv.linkChanged(link)
      chk(conv.isHydrated == hydr, conv.errors == errs)
    }
    conv.dismissErrors()
    let asleep = CoreError.Terminal(
      kind: .runnerUnavailable, message: "asleep", requiresSignIn: false)
    conv.record(asleep)
    chk(
      conv.runnerUnavailable == asleep, conv.errors.isEmpty,
      ok({ conv.applyRows(7, [], hdr: hdr(.running)) }, conv.runnerUnavailable == nil),
      conv.isRunning)
    let reads = srv.hits("\(convA)/items")
    conv.loadOlderHistory()
    conv.historyPagingChanged(hasOlder: true, isLoading: true)
    conv.loadOlderHistory()
    conv.historyPagingChanged(hasOlder: false, isLoading: false)
    chk(srv.hits("\(convA)/items") == reads, conv.olderHistoryReads == 1, !conv.hasOlderHistory)
    try await waitFor { store.sessionList.isLoaded }
    store.sessionList.reset([rowSum("conv_a", 1, status: .running)])
    chk(
      await aok({ await conv.interrupt() }, store.sess()?.status == .running), !conv.errors.isEmpty)
    let demo = try await demoSession()
    defer { demo.store.closeConversation(demo.id) }
    let exp = demo.conv.rows
    demo.conv.applyRows(demo.conv.revision + 1, [.remove(id: "not a row")])
    try await waitFor { demo.conv.rows == exp }
    let (orig, hidden, active) = (
      tRow("ans", text: "hi"), tRow("a", act: true, intr: true),
      tRow("u", role: .user, text: "work")
    )
    var queued = tRow("w", role: .user, text: "next")
    queued.isEphemeral = true
    var done = queued
    done.isEphemeral = false
    chk(
      !TranscriptDigest.isAffected(
        by: [.update(index: 0, row: tRow("ans", text: "x"))], in: [orig]),
      TranscriptDigest.isAffected(
        by: [.update(index: 0, row: tRow("ans", intr: true))], in: [orig]),
      TranscriptDigest(rows: [hidden]).isEmpty,
      TranscriptDigest(rows: [active, queued, hidden]).lastConsumedPrompt == "work",
      TranscriptDigest(rows: [active, done]).lastConsumedPrompt == "next",
      TranscriptDigest(rows: [tRow("b", intr: true), hidden]).lastInterrupted)
    let obs: (() -> Void, () -> Void) -> Bool = { observationNotifies($0, when: $1) }
    let readsA = { _ = store.openConversation("conv_a") }
    chk(
      !obs(readsA, { _ = store.conversation("conv_b") }),
      obs(readsA, { store.closeConversation("conv_a") }),
      obs(readsA, { _ = store.conversation("conv_a") }))
    let wConv = try store.conv("s1")
    wConv.resetRows(1, [tRow("q"), tRow("a")])
    let watch = wConv.watchRow("q")
    chk(
      wConv.watchRow("q") === watch,
      !obs(
        { _ = watch.row }, { wConv.applyRows(2, [.update(index: 1, row: tRow("a", text: "s"))]) }),
      obs(
        { _ = watch.row }, { wConv.applyRows(3, [.update(index: 0, row: tRow("q", text: "d"))]) }),
      ok({ wConv.applyRows(4, [.remove(id: "q")]) }, watch.row == nil))
  }
  @Test func pendingSendsRowOpsExpectationsAndDecisionDelivery() async throws {
    let uRow: (String, String) -> Row = { tRow($0, role: .user, text: $1) }
    var pend = PendingMessages()
    let byID = try req(pend.add(text: "hello", attachments: [], transcript: []))
    pend.acknowledge(byID, itemID: "item_1")
    chk(
      ok({ pend.retireEchoes(in: [uRow("item_2", "hello")]) }, pend.rows.map(\.id) == [byID]),
      ok({ pend.retireEchoes(in: [uRow("item_1", "reworded")]) }, pend.rows.isEmpty))
    let shown = [uRow("old", "yes")]
    for _ in 0..<2 { _ = pend.add(text: "yes", attachments: [], transcript: shown) }
    chk(ok({ pend.retireEchoes(in: shown + [uRow("new_1", "yes")]) }, pend.rows.count == 1))
    let ops: [RowOp] = [
      .insert(index: 0, row: tRow("a")), .insert(index: 1, row: tRow("b")),
      .update(index: 0, row: tRow("a", text: "ed")), .remove(id: "b"),
      .insert(index: 0, row: tRow("c")),
    ]
    var seqRows: [Row] = []
    try applyRowOps(ops, to: &seqRows)
    chk(seqRows == (try OmnigentCoreFFI.applyRowOps(rows: [], ops: ops)))
    #expect(throws: RowOpMismatch.self) { try applyRowOps([.remove(id: "missing")], to: &seqRows) }
    let store = SessionListStore()
    store.reset([rowSum("a", 1, reqs: 2)])
    _ = try req(store.expect(.running, for: "a"))
    chk(
      store.stat("a") == .running, store.needsResponse.isEmpty,
      ok({ store.put(rowSum("a", 2, reqs: 1)) }, store.stat("a") == .needsResponse))
    store.reset([rowSum("a", 1, status: .running)])
    let (tok1, tok2) = (
      try req(store.expect(.idle, for: "a")), try req(store.expect(.idle, for: "a"))
    )
    chk(
      ok({ store.withdrawExpectation(tok1, for: "a") }, store.stat("a") == .idle),
      ok({ store.withdrawExpectation(tok2, for: "a") }, store.stat("a") == .running))
    store.expectationLifetime = .milliseconds(20)
    _ = try req(store.expect(.idle, for: "a"))
    try await waitFor { store.stat("a") == .running }
    store.reset([
      rowSum("cur", 9, status: .running, reqs: 7), rowSum("other", 8, reqs: 2),
      rowSum("shared", 6, reqs: 3, readOnly: true), rowSum("busy", 5, status: .running),
      rowSum("failed", 4, fail: "err"), rowSum("fresh", 2),
    ])
    store.unreadIDs = ["fresh", "other"]
    chk(
      store.attn("failed").state == .failed, store.attn("fresh").state == .unread,
      store.attn("shared") == .init(state: .working, requests: 0),
      store.attentionTotals
        == AttentionTotals(sessionsNeedingYou: 2, requests: 9, working: 2, failed: 1, unread: 1),
      filterSessions(sessions: Array(store.sessionsByID.values), text: "", filter: .running).map(
        \.id)
        == ["shared", "busy"])
    let (path, streams) = ("\(convA)/elicitations/ask1/resolve", FakeEventStreamTransport())
    let reqJSON: (String, String) -> String = {
      #"{"elicitation_id":"ask1","params":{"message":"Approve?","policy_name":"kiro_native_permission","native_delivery":{"state":"\#($0)","attempt":"\#($1)","action":"accept"}}}"#
    }
    let pendF: (String, String) -> String = { #""pending_elicitations":[\#(reqJSON($0, $1))]"# }
    let live = try await Live(fields: pendF("ready", "first"), streams: streams)
    let stale = try live.store.conv("gone")
    defer { live.store.closeConversation("gone") }
    var opened = await streams.waitForOpen()
    while !opened.0.url.hasSuffix("/v1/sessions/gone/stream") {
      opened = await streams.waitForOpen()
    }
    opened.1.response(status: 404, headers: [])
    try await waitFor { stale.answeredNotFoundBeforeLoading }
    let dec = live.conv.decisions
    try await waitFor { dec.pending.count == 1 }
    let card = try req(dec.pending.first)
    live.srv.fail(path, method: "POST")
    await dec.resolve(card, with: .approve)
    chk(dec.answers.isEmpty, dec.errors["ask1"] != nil)
    live.srv.post(path, .json("{}"))
    try await held(
      live.srv, path, "POST", { await dec.resolve(card, with: .approve) },
      {
        chk(dec.answers == ["ask1": .approve], dec.pending.isEmpty)
        await dec.resolve(card, with: .decline)
        chk(dec.answers == ["ask1": .approve])
        live.srv.get(convA, snap(pendF("sending", "first")))
      })
    try await live.settle()
    chk(dec.pending.isEmpty)
    live.srv.get(convA, snap(pendF("unconfirmed", "second")))
    live.stream.chunk(
      bytes: TestJSON.sse(
        "response.elicitation_request",
        #"{"type":"response.elicitation_request",\#(reqJSON("unconfirmed", "second").dropFirst())"#)
    )
    try await waitFor { dec.pending.count == 1 }
    await dec.resolve(try req(dec.pending.first), with: .approve)
    live.srv.get(convA, snap(#""pending_elicitations":[]"#))
    let sent = try live.srv.bodies("POST", path).map { $0["_meta"] as? [String: String] }
    live.failPost()
    try await live.whileSending("Ship it") { chk(live.conv.displayRows.count == 1) }
    chk(live.conv.displayRows.isEmpty, live.comp.text == "Ship it")
    try await waitFor { !live.conv.isRunning }
    let item =
      #"{"id":"item_1","type":"message","role":"user","status":"completed","content":[{"type":"input_text","text":"Ship it"}],"created_at":1}"#
    live.srv.post(evPath, .json(#"{"queued":true,"item_id":"item_1"}"#))
    try await live.whileSending {
      chk(live.conv.displayRows.first?.isEphemeral == true)
      live.srv.list("\(convA)/items", [item])
    }
    try await waitFor { live.conv.rows.count == 1 }
    let nfErr = CoreError.Link(kind: .notFound, message: "HTTP 404", requiresSignIn: false)
    chk(
      stale.errors.isEmpty, !stale.isClosed,
      sent.suffix(2) == [
        ["native_delivery_attempt": "first"], ["native_delivery_attempt": "second"],
      ],
      live.conv.displayRows.map(\.id) == ["item_1"], live.conv.sendCount == 1,
      ok({ live.conv.linkChanged(.failed(error: nfErr)) }, live.conv.isClosed))
  }
}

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
  private func expectMatchesCore(_ store: SessionListStore) {
    let all = Array(store.sessionsByID.values)
    let vis = filterSessions(sessions: all, text: store.searchText, filter: store.filter)
    let tot = attentionTotals(sessions: all, unreadIds: Array(store.unreadIDs))
    let attn = Dictionary(
      uniqueKeysWithValues: all.map {
        ($0.id, sessionAttention(session: $0, isUnread: store.unreadIDs.contains($0.id)))
      })
    chk(
      store.archivedByID == store.sessionsByID.mapValues(\.isArchived), store.visible == vis,
      store.attentionTotals == tot, store.attentionByID == attn, store.contents.visible == vis)
  }
  private final class Follower: SessionListFollower {
    var told = 0
    func sessionListChanged(_ list: SessionListStore) { told += 1 }
  }
  @Test func keptValuesPlacementLivenessNotificationsAndWrites() throws {
    let store = SessionListStore()
    let initRows = [
      row("a", 1), row("b", 2, status: .running), row("c", 3, reqs: 2), row("d", 4, arch: true),
    ]
    for change: () -> Void in [
      { store.reset(initRows) }, { store.put(self.row("a", 9), self.row("b", 2, reqs: 1)) },
      {
        store.expect(.running, for: "b")
        store.unreadIDs = ["a", "d"]
      },
      {
        store.put(self.row("c", 3, pin: true))
        store.searchText = "session b"
      },
      {
        store.filter = .archived
        store.put(self.row("b", 2, arch: true))
      },
      {
        store.searchText = ""
        store.filter = .all
        store.drop("a")
        store.clear()
      },
    ] {
      change()
      expectMatchesCore(store)
    }
    func mut(_ base: SessionSummary, _ edit: (inout SessionSummary) -> Void) -> SessionSummary {
      var copy = base
      edit(&copy)
      return copy
    }
    store.reset([
      mut(row("a", 1)) { $0.configuration = CoreFix.config(online: false) }, row("b", 2),
      row("c", 3),
    ])
    var rev = store.placementRevision
    for (moved, act): (Bool, () -> Void) in [
      (
        false,
        { store.put(mut(self.row("a", 1)) { $0.configuration = CoreFix.config(online: true) }) }
      ),
      (
        false,
        {
          store.unreadIDs = ["a"]
          store.setDraft("a", true)
        }
      ),
      (true, { store.put(self.row("a", 9, pin: true)) }),
      (true, { store.put(mut(self.row("a", 9, pin: true)) { $0.workspace = "/work/a" }) }),
      (true, { store.searchText = "session b" }), (false, { store.searchText = "Session B" }),
      (true, { store.filter = .archived }), (true, { store.put(self.row("d", 4, arch: true)) }),
    ] {
      act()
      chk(store.placementRevision == (moved ? rev + 1 : rev))
      rev = store.placementRevision
    }
    (store.filter, store.searchText) = (.all, "")
    let (arch, unreadA, draftA, contents) = (
      { _ = store.archivedByID }, { _ = store.isUnread("a") }, { _ = store.hasDraft("a") },
      { _ = (store.contents, store.placementRevision) }
    )
    let (readsA, noAct) = (
      { _ = (store.session("a"), store.attn("a"), store.parent(of: "a")) },
      { _ = store.sessionWithoutActivity("a") }
    )
    func checkObs(_ read: () -> Void, _ fired: Bool, _ act: () -> Void) {
      chk(obs(read, act) == fired)
    }
    checkObs(arch, false) { store.put(self.row("a", 2, status: .running)) }
    checkObs(arch, true) { store.put(self.row("a", 3, arch: true)) }
    checkObs(unreadA, false) { store.unreadIDs = ["b"] }
    checkObs(unreadA, true) { store.unreadIDs = ["a", "b"] }
    checkObs(draftA, false) { store.setDraft("b", true) }
    checkObs(draftA, true) { store.setDraft("a", true) }
    store.reset([row("a", 1), row("b", 2)])
    chk(
      !obs(contents) { store.put(row("b", 3)) }, !obs(contents) { store.unreadIDs = ["a"] },
      obs(contents) { store.put(row("a", 4)) })
    let (followed, follower) = (SessionListStore(), Follower())
    for _ in 0..<2 { followed.follow(follower) }
    followed.reset([row("a", 1)])
    (followed.unreadIDs, followed.searchText) = (["a"], "a")
    var dropped: Follower? = Follower()
    weak let heldObj = dropped
    if let dropped { followed.follow(dropped) }
    dropped = nil
    chk(ok({ followed.filter = .archived }, heldObj == nil), follower.told == 4)
    let chg = mut(rowSum("a", 9)) { $0.preview = "new" }
    let ren = mut(chg) { $0.title = "Renamed" }
    checkObs(readsA, false) { store.put(rowSum("b", 3)) }
    checkObs(readsA, true) { store.put(rowSum("a", 5)) }
    checkObs(noAct, false) { store.put(chg) }
    checkObs(noAct, true) { store.put(ren) }
    checkObs(readsA, true) { store.drop("a") }
    store.clear()
    let sev = { _ = store.hasSeveralVisible }
    chk(
      !obs(sev, { store.reset([rowSum("a", 1, reqs: 1)]) }),
      obs(sev, { store.put(rowSum("b", 2)) }),
      !obs({ _ = store.needsResponse }, { store.put(rowSum("b", 3, status: .running)) }),
      obs({ _ = store.needsResponse }, { store.put(rowSum("c", 4, reqs: 2)) }))
  }
  @Test func optimisticWritesBatchArchiveAndSavedFolders() async throws {
    let rowJSON: (String, String) -> String = { id, add in
      #"{"id":"\#(id)","title":"Title of \#(id)","status":"idle","created_at":1,\#(add)"permission_level":4}"#
    }
    let srv = Server()
    srv.route("/v1/sessions", TestJSON.list(Self.writeIDs.map { rowJSON($0, "") }))
    for id in Self.writeIDs { srv.get("/v1/sessions/\(id)", .json(rowJSON(id, ""))) }
    let list = (try await liveStore(srv)).sessionList
    try await waitFor { list.isLoaded && list.visible.count == Self.writeIDs.count }
    srv.fail(convA, method: "PATCH", status: 409, detail: "Not yours")
    let refused = try await held(
      srv, convA, "PATCH", { await list.rename("conv_a", to: "Renamed") },
      { try await waitFor { list.session("conv_a")?.title == "Renamed" } })
    try await waitFor { list.session("conv_a")?.title == "Title of conv_a" }
    chk(!refused, list.editError?.message.contains("Not yours") == true)
    list.dismissEditError()
    srv.patch(convA, .json(rowJSON("conv_a", #""title":"Renamed","#)))
    let otherFlag = Mutex(false)
    let ownFlag = Mutex(false)
    withObservationTracking {
      _ = (list.session("conv_b"), list.attn("conv_b"))
    } onChange: {
      otherFlag.withLock { $0 = true }
    }
    withObservationTracking {
      _ = list.session("conv_a")
    } onChange: {
      ownFlag.withLock { $0 = true }
    }
    let renamed = try await held(
      srv, convA, "PATCH", { await list.rename("conv_a", to: "Renamed") },
      { try await waitFor { list.session("conv_a")?.title == "Renamed" } })
    chk(renamed, ownFlag.withLock { $0 }, !otherFlag.withLock { $0 })
    let gates = Self.writeIDs.map { srv.hold("/v1/sessions/\($0)", method: "PATCH") }
    srv.patch(convA, .json(rowJSON("conv_a", #""archived":true,"#)))
    srv.fail("/v1/sessions/conv_b", method: "PATCH", status: 409, detail: "Not yours")
    srv.patch("/v1/sessions/conv_c", .json(rowJSON("conv_c", #""archived":true,"#)))
    let archTask = Task { await list.setArchived(Self.writeIDs, true) }
    try await waitFor { list.visible.isEmpty && gates.allSatisfy { $0.arrivals == 1 } }
    chk(list.departing == Set(Self.writeIDs))
    for gate in gates { gate.release() }
    let failed = await archTask.value
    try await waitFor { list.visIDs == ["conv_b"] }
    let saved = try offlineStore(Server())
    let (paging, url) = (saved.sessionList.paging, "https://example.test")
    let acct = "\(url)\nviewer"
    paging.savedOpenFolders = { $0 == acct ? ["runs"] : [] }
    chk(
      failed == ["conv_b"], list.departing.isEmpty,
      ok(
        { saved.apply(.savedListShown(serverUrl: url, viewerId: nil)) },
        saved.sessionListAccountID == nil),
      ok(
        { saved.apply(.savedListShown(serverUrl: url, viewerId: "viewer")) },
        paging.openFolderIDs == ["runs"]))
    paging.setOpenFolders(["work"])
    saved.setPhase(
      .connected(
        server: .init(
          baseUrl: url, serverName: nil, userId: "viewer", accountId: acct, mode: .accounts)))
    chk(paging.openFolderIDs == ["work"])
    saved.applyAll(
      .savedListShown(serverUrl: nil, viewerId: nil), .connectionChanged(phase: .disconnected))
    chk(paging.openFolderIDs.isEmpty)
  }
}
