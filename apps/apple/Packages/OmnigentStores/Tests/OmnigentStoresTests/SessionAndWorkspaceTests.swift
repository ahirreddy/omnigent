import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentWorkspaceUI
import Synchronization
import Testing

@testable import OmnigentStores

nonisolated private let prURL = "https://github.com/o/r/pull/7"
nonisolated private let ghPath = "\(convA)/resources/github"
nonisolated private let wsPfx =
  "\(convA)/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
nonisolated private let prInfo =
  #"{"object":"session.github.info","available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},"auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true},"selected_pr_url":"https://github.com/o/r/pull/7","tracking_available":true,"prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"relationship":"created","state":"OPEN"}],"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","head_sha":"abc","checks":{"failing":1,"total":1},"labels":[],"reviewers":[],"comments":[],"merge_state_status":"CLEAN"}}"#
nonisolated private let prPatch =
  #"{"object":"session.github.pr_diff","patch":"diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ a/a.txt\n@@ -1 +1 @@\n-old\n+new\n"}"#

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
  private func hostSrv(review: Bool = false) -> Server {
    let srv = Server()
    let rev =
      review
      ? #","GetPendingReview","StartPendingReview","AddPendingReviewComment","SubmitPendingReview","DiscardPendingReview""#
      : ""
    srv.routes([
      "/v1/info": .json(
        #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true,"features":{"workspace_sidebar_v2":true,"pull_requests_v2":true,"workspace_api_server_access":true}}"#
      ),
      "\(convA)/pull-requests": listJSON(
        [
          #"{"url":"\#(prURL)","host":"github.com","repository":"o/r","number":7,"title":"Fix","relationship":"created","state":"OPEN"}"#
        ], extra: #","synced":true"#),
      wsPfx + "GetCapabilities": .json(
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","UpdateLabels"\#(rev)]}"#
      ), wsPfx + "GetPullRequest": pay(prInfo),
      wsPfx + "ListPullRequestFiles": .json(#"{"payload":{"files":[]}}"#),
      wsPfx + "GetPullRequestDiff": pay(prPatch),
      wsPfx + "UpdateLabels": .json(#"{"code":"internal"}"#, status: 500),
    ])
    return srv
  }
  private func cnt(_ srv: Server, _ name: String) -> Int { srv.hits(wsPfx + name, "POST") }
  @Test func workspaceEnvironmentBrowseSavesAndComments() async throws {
    let srv = Server()
    let avail = HttpRes.json(try recorded("workspace/recorded-environment-default.json"))
    let noRoot = HttpRes.json(
      #"{"id":"default","type":"environment","name":"workspace","metadata":{}}"#)
    let trans = HttpRes.json(#"{"error":{"code":"runner_unavailable"}}"#, status: 503)
    let gitFail = HttpRes.json(#"{"error":{"code":"git_status_failed"}}"#, status: 500)
    let box = Mutex([trans, avail, gitFail, noRoot, trans, avail, .json("{}", status: 404), avail])
    srv.route(envBase, "GET") { _ in box.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } }
    let conn = try await liveStore(srv)
    let wks = try req(conn.workspace("conv_a"))
    defer { _ = conn }
    await wks.checkPanelEnvironment(reconnections: 0)
    chk(!wks.environmentIsAbsent, wks.lastError != nil)
    for _ in 0..<2 { await wks.checkPanelEnvironment(reconnections: 0) }
    chk(srv.hits(envBase) == 2)
    await wks.checkPanelEnvironment(reconnections: 1)
    chk(!wks.environmentIsAbsent, wks.environment?.root != nil)
    await wks.checkPanelEnvironment(reconnections: 1)
    chk(wks.environmentIsAbsent)
    for (abs, nilEnv) in [(true, false), (false, false), (true, true), (false, false)] {
      await wks.loadEnvironment()
      chk(wks.environmentIsAbsent == abs, !nilEnv || wks.environment == nil)
    }
    let file = "\(envBase)/filesystem/notes.md"
    srv.get(file, .json(try recorded("workspace/recorded-file-text.json")))
    srv.route(file, "PUT", .json(#"{"created":false}"#))
    let cmt: (String, String?) -> String = { id, who in
      #"{"id":"\#(id)","conversation_id":"conv_a","path":"a.rs","body":"look","status":"draft","start_index":0,"anchor_content":"let","created_at":100\#(who.map { #","created_by":"\#($0)""# } ?? "")}"#
    }
    srv.route(
      "\(convA)/comments", .json("[\(cmt("c1", "ada")),\(cmt("c2", "bob")),\(cmt("c3", nil))]"))
    let saved = try await wks.save("notes.md", text: "new", base: nil)
    let conf = try await wks.save("notes.md", text: "mine", base: "not what is there")
    if case .conflict(let latest) = conf {
      chk(saved == .saved, latest?.isEmpty == false, srv.hits(file, "PUT") == 1)
    } else {
      Issue.record("result: \(conf)")
    }
    wks.viewerID = { "ada" }
    let rows = try await wks.comments(on: "a.rs", text: "let x = 1")
    let moved = try await wks.comments(on: "a.rs", text: "🍏\nlet x = 1")
    let other = try await wks.comments(on: "other.rs", text: "")
    wks.changedFilesInvalidated(environmentID: "other", update: .unavailable(message: "m"))
    chk(
      rows.map(\.id) == ["c1", "c2", "c3"], rows.map(\.canModify) == [true, false, true],
      rows.first?.createdAt == Date(timeIntervalSince1970: 100), rows.first?.isOpen == true,
      rows.first?.sourceRange == 0..<3, moved.first?.sourceRange == 2..<5, other.isEmpty,
      wks.changesRevision == 0, wks.lastChangedFiles == nil)
    wks.changedFilesInvalidated(environmentID: "default", update: .unavailable(message: "m"))
    chk(wks.changesRevision == 1, wks.lastChangedFiles == .unavailable(message: "m"))
  }
  @Test func workspaceOwnerHostBrowsing() async throws {
    let (srv, dir) = (Server(), "\(envBase)/filesystem/outer")
    let file = "\(dir)/note.txt"
    srv.routes([
      dir: .json(#"{"object":"list","data":[{"path":"note.txt","type":"file"}]}"#),
      file: .json(#"{"object":"file_content","encoding":"utf-8","content":"hello"}"#),
      "/v1/sessions": listJSON([
        #"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2,"workspace":"/work/repo"}"#
      ]),
    ])
    srv.route(file, "PUT", .json(#"{"created":false}"#))
    let conn = try await liveStore(srv)
    try await waitFor { conn.sess() != nil }
    let store = try req(conn.workspace("conv_a"))
    let err = await failure { _ = try await store.listDirectory("/outer", after: nil) }
    chk(
      !store.canBrowseHost, store.workingFolder == "/work/repo", err?.kind == .forbidden,
      srv.hits(dir) == 0)
    var owner = try req(conn.sess())
    owner.permissionLevel = 4
    conn.sessionList.put(owner)
    let page = try await store.listDirectory("/outer", after: nil)
    let bytes = try await store.fileContents("/outer/note.txt")
    let conf = try await store.save("/outer/note.txt", text: "new", base: "changed")
    chk(
      page.entries.map(\.path) == ["/outer/note.txt"], bytes.path == "/outer/note.txt",
      String(data: bytes.data, encoding: .utf8) == "hello", conf == .conflict(latest: "hello"),
      srv.hits(file, "PUT") == 0)
    let okSave = try await store.save("/outer/note.txt", text: "new", base: "hello")
    srv.route(dir, .json(#"{"error":{"message":"Outside the environment"}}"#, status: 403))
    let forb = await failure { _ = try await store.listDirectory("/outer", after: nil) }
    chk(
      okSave == .saved, store.absoluteLocation(of: "/outer/note.txt") == "/outer/note.txt",
      (srv.reqs(dir) + srv.reqs(file)).allSatisfy { $0.url.contains("base=host") },
      forb?.kind == .forbidden)
    let prev = try store.core.workspaceBrowseLocation(
      sessionId: "conv_a", environmentId: "default", path: "/outer/note.txt", allowHost: true)
    let sent = srv.hits(file)
    try await store.core.signOut()
    await abad(CoreError.self) { try await prev.bytes() }
    chk(srv.hits(file) == sent)
  }
  @Test func uncertainHostWriteAndStartedReviewRecovery() async throws {
    let srv = hostSrv()
    let initSt = try req((try await liveStore(srv)).makePanelStore("conv_a"))
    try await withDefaults { defs in
      let reopen = { () -> SessionPanelStore in
        let store = SessionPanelStore(
          sessionID: "conv_a", core: initSt.core, writeHolds: PullRequestWriteHolds(defaults: defs))
        store.viewedScope = { .init(server: "http://127.0.0.1", user: "reader") }
        return store
      }
      let first = reopen()
      await first.showPullRequest(prURL)
      chk(first.usesHostPullRequests, !first.servesPullRequestMethod("MergePullRequest"))
      await first.setLabel("bug", added: true)
      let next = reopen()
      await next.showPullRequest(prURL)
      chk(
        first.hasUnconfirmedPullRequestWrite, next.hasUnconfirmedPullRequestWrite,
        await aok({ await next.setLabel("bug", added: true) }, cnt(srv, "UpdateLabels") == 1))
      srv.route(wsPfx + "GetPullRequest", .json("{}", status: 503))
      await next.reloadDetail()
      chk(
        next.detail.value?.pullRequest?.title == "Fix", next.hasUnconfirmedPullRequestWrite,
        next.detailRefreshError?.isHostOffline == true)
      srv.route(
        wsPfx + "GetPullRequest",
        pay(prInfo.replacingOccurrences(of: #""labels":[]"#, with: #""labels":[{"name":"bug"}]"#)))
      await next.reloadDetail()
      chk(
        !next.hasUnconfirmedPullRequestWrite, next.detailRefreshError == nil,
        cnt(srv, "UpdateLabels") == 1)
    }
    let rSrv = hostSrv(review: true)
    let started = Mutex(false)
    rSrv.route(wsPfx + "GetPendingReview") { _ in
      let rev =
        started.withLock { $0 }
        ? #"{"id":"review-a","body":"","commit_oid":"abc","comment_count":0,"read_count":0}"#
        : "null"
      return .json(
        #"{"payload":{"object":"session.github.pr_pending_review","head_sha":"abc","review":\#(rev),"threads":[],"unplaced":[],"complete":true}}"#
      )
    }
    rSrv.route(wsPfx + "StartPendingReview") { _ in
      started.withLock { $0 = true }
      return .json(#"{"payload":{"pr_url":"\#(prURL)","review_id":"review-a","commit_oid":"abc"}}"#)
    }
    rSrv.route(
      wsPfx + "AddPendingReviewComment", .json(#"{"message":"Thread changed."}"#, status: 400))
    let rInit = try req((try await liveStore(rSrv)).makePanelStore("conv_a"))
    try await withDefaults { defs in
      let open: (String) async -> SessionPanelStore = { usr in
        let store = SessionPanelStore(
          sessionID: "conv_a", core: rInit.core, preferences: defs,
          writeHolds: PullRequestWriteHolds(defaults: defs))
        store.viewedScope = { .init(server: "https://example.org", user: usr) }
        await store.showPullRequest(prURL)
        return store
      }
      let first = await open("reader")
      chk(
        ok(
          { first.setReviewReply("Please explain.", for: "thread-a") },
          first.canAddPendingReviewDraft))
      let addFail = await first.addPendingReviewDraft(thread: "thread-a")
      let repFail = await first.replyToReviewThread("thread-a")
      let (otherBody, rest) = await (open("other").recoveredDraftBody, open("reader"))
      chk(
        !addFail, first.recoveredDraftReviewIsCurrent, !first.canPublishReviewComment, !repFail,
        first.reviewReplies["thread-a"] == "Please explain.", otherBody == nil,
        rest.restorePendingDraft(), rest.recoveredDraftBody == "Please explain.",
        cnt(rSrv, "StartPendingReview") == 1, cnt(rSrv, "AddPendingReviewComment") == 1)
      rSrv.route(
        wsPfx + "AddPendingReviewComment",
        .json(
          #"{"payload":{"pr_url":"\#(prURL)","review_id":"review-a","thread_id":"thread-a","comment":{"id":"draft-a","body":"Please explain."}}}"#
        ))
      let addOK = await rest.addPendingReviewDraft(thread: "thread-a")
      chk(
        addOK, rest.recoveredDraftBody == nil, rest.reviewReplies["thread-a"] == nil,
        cnt(rSrv, "StartPendingReview") == 1, cnt(rSrv, "AddPendingReviewComment") == 2)
    }
  }
  @Test func draftReconciliationHostRecoveryAndEditConcurrency() async throws {
    typealias Evid = PullRequestWriteEvidence
    let draft = PendingReviewDraft(
      id: "draft-a", body: "Revised", path: "notes.md", line: 3, canUpdate: true, canDelete: true)
    let sum = PendingReviewSummary(
      id: "review-a", body: "", commitOid: "head-a", commentCount: 1, readCount: 1)
    var page = PendingReviewPage(headSha: "head-a", review: sum, drafts: [draft], complete: true)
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
      ok({ page.review = nil }, !delEv.confirmed(by: page, account: "reader")),
      !Evid.checkProvider.confirmed(by: page, account: "reader"))
    let hSrv = hostSrv()
    let hSt = try req((try await liveStore(hSrv)).makePanelStore("conv_a"))
    let setDet: (HttpRes) -> Void = { hSrv.route(wsPfx + "GetPullRequest", $0) }
    setDet(.json("{}", status: 503))
    chk(await aok({ await hSt.showPullRequest(prURL) }, hSt.hostRecovery == .waiting))
    for exp in [PullRequestHostRecovery.reconnecting, .unreachable(returned: false)] {
      chk(await aok({ await hSt.reloadDetail() }, hSt.hostRecovery == exp))
    }
    for (avail, exp) in [
      (SessionHostAvailability.offline, false), (.online, true), (.online, false),
    ] { chk(hSt.observeHostAvailability(avail) == exp) }
    chk(hSt.hostRecovery == .unreachable(returned: true))
    let tmout =
      #"{"object":"session.github.info","available":true,"auth":{"authenticated":false,"accounts":[{"login":"reader","state":"timeout"}]}}"#
    for (json, exp) in [
      (tmout, PullRequestHostRecovery.repository),
      (tmout.replacingOccurrences(of: "timeout", with: "error"), nil),
    ] {
      setDet(pay(json))
      chk(await aok({ await hSt.reloadDetail() }, hSt.hostRecovery == exp))
    }
    for (res, shows) in [
      (pay(prInfo), false), (.json("{}", status: 503), false), (.json("{}", status: 503), true),
      (pay(prInfo), false),
    ] {
      setDet(res)
      chk(
        await aok({ await hSt.reloadDetail() }, hSt.showsLastLoadedHostDetail == shows),
        hSt.detail.value?.pullRequest?.title == "Fix")
    }
    let srv = Server()
    srv.routes([
      "/v1/info": .json(
        #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#),
      "\(convA)/pull-requests": listJSON([], extra: #","synced":true"#), ghPath: .json(prInfo),
      "\(ghPath)/diff": .json(#"{"object":"session.github.pr_diff","patch":""}"#),
    ])
    let store = try req((try await liveStore(srv)).makePanelStore("conv_a"))
    chk(await aok({ await store.showPullRequest(prURL) }, store.openPullRequest == prURL))
    let gates = ["labels", "reviewers", "merge-options"].map { srv.hold("\(ghPath)/\($0)", "GET") }
    async let lblRead: Void = store.loadRepositoryLabels()
    async let revRead: Void = store.loadReviewCandidates()
    async let optRead: Void = store.loadMergeOptions()
    try await waitFor { gates.allSatisfy { $0.arrivals > 0 } }
    store.showPullRequestList()
    srv.routes([
      "\(ghPath)/labels": listJSON([#"{"name":"stale"}"#]),
      "\(ghPath)/reviewers": listJSON([#"{"login":"stale","kind":"user"}"#]),
      "\(ghPath)/merge-options": .json(#"{"methods":["merge"],"default":"merge"}"#),
    ])
    for gate in gates { gate.release() }
    _ = await (lblRead, revRead, optRead)
    chk(
      store.repositoryLabels.value == nil, store.reviewCandidates.value == nil,
      store.mergeOptions.value == nil)
    await store.showPullRequest(prURL)
    try await held(
      srv, "\(ghPath)/labels", "POST", { await store.setLabel("bug", added: true) },
      {
        let blocked = await store.postComment("too soon")
        chk(store.pendingEdit == .labels, !blocked, srv.hits("\(ghPath)/comments") == 0)
        srv.post("\(ghPath)/labels", .json(#"{"labels":[]}"#))
      })
    chk(store.pendingEdit == nil)
    try await held(
      srv, "\(ghPath)/labels", "POST", { await store.setLabel("bug", added: true) },
      {
        store.showPullRequestList()
        srv.post("\(ghPath)/labels", .json(#"{"labels":[{"name":"bug"}]}"#))
      })
    chk(store.detail == .idle)
    await store.showPullRequest(prURL)
    let posted = try await held(
      srv, "\(ghPath)/comments", "POST", { await store.postComment("hi") },
      {
        store.showPullRequestList()
        srv.post("\(ghPath)/comments", .json(#"{"comment":{"author":"me","body":"hi","url":"c"}}"#))
      })
    chk(posted, store.detail == .idle)
  }
}

@Suite("Conversation events, decisions, and list state", .timeLimit(.minutes(1)))
struct ConversationStoreEventTests {
  @Test func resetsChangesMisfitsLinkRunnerAndHistory() async throws {
    let srv = Server()
    srv.fail(evPath, "POST")
    let store = try await liveStore(srv)
    let conv = try store.conv()
    chk(
      ok({ conv.resetRows(3, [tRow("a")], hdr: sHdr(holder: true)) }, conv.header == nil),
      conv.revision == 3,
      ok({ conv.resetRows(4, [tRow("a")], hdr: sHdr()) }, conv.rows.map(\.id) == ["a"]),
      conv.header?.id == "conv_a")
    conv.applyRows(
      5, [.insert(index: 1, row: tRow("b")), .remove(id: "a")], hdr: sHdr(holder: true))
    chk(
      conv.rows.map(\.id) == ["b"], conv.revision == 5, conv.header?.id == "conv_a",
      conv.errors.isEmpty)
    for badOp: RowOp in [
      .update(index: 0, row: tRow("other")), .update(index: 9, row: tRow("b")),
      .remove(id: "missing"), .insert(index: 9, row: tRow("late")),
    ] {
      _ = (conv.resetRows(5, [tRow("b")], hdr: sHdr()), conv.applyRows(6, [badOp]))
      let isRowOp = if case .RowOps = conv.errors.last { true } else { false }
      chk(conv.revision == 5, isRowOp)
    }
    let drop = CoreError.InvalidState(message: "dropped")
    let fatal = CoreError.InvalidState(message: "gone")
    _ = (conv.dismissErrors(), conv.hydrated())
    for (link, preHydr, expHydr, expErrs) in [
      (
        LinkState.reconnecting(reason: drop, failures: 1, delayMs: 100), false, false,
        [] as [CoreError]
      ), (.live, false, false, []), (.failed(error: fatal), true, true, [fatal]),
      (.connecting, false, true, [fatal]),
    ] {
      if preHydr { conv.hydrated() }
      conv.linkChanged(link)
      chk(conv.link == link, conv.isHydrated == expHydr, conv.errors == expErrs)
    }
    conv.dismissErrors()
    let asleep = CoreError.Terminal(
      kind: .runnerUnavailable, message: "asleep", requiresSignIn: false)
    for _ in 0..<2 { conv.record(asleep) }
    chk(
      conv.runnerUnavailable == asleep, conv.errors.isEmpty,
      ok({ conv.resetRows(6, [], hdr: sHdr()) }, conv.runnerUnavailable == asleep),
      ok({ conv.applyRows(7, [], hdr: sHdr(status: .running)) }, conv.runnerUnavailable == nil),
      conv.isRunning)
    let reads = srv.hits("\(convA)/items")
    conv.loadOlderHistory()
    chk(
      ok({ conv.historyPagingChanged(hasOlder: true, isLoading: true) }, conv.hasOlderHistory),
      conv.isLoadingOlderHistory,
      ok({ conv.loadOlderHistory() }, srv.hits("\(convA)/items") == reads),
      conv.olderHistoryReads == 0)
    for older in [false, true] {
      chk(
        ok(
          { conv.historyPagingChanged(hasOlder: older, isLoading: false) },
          conv.hasOlderHistory == older), conv.olderHistoryReads == 1)
    }
    try await waitFor { store.sessionList.isLoaded }
    store.sessionList.reset([rowSum("conv_a", 1, status: .running)])
    chk(
      await aok({ await conv.interrupt() }, store.sess()?.status == .running), !conv.errors.isEmpty)
    let ses = try await demoSession()
    let (demo, demoID, demoConv) = (ses.store, ses.id, ses.conv)
    defer { demo.closeConversation(demoID) }
    let exp = demoConv.rows
    chk(
      ok(
        { demoConv.applyRows(demoConv.revision + 1, [.remove(id: "not a row")]) },
        demoConv.errors.count == 1))
    try await waitFor { demoConv.rows == exp }
    let orig = tRow("answer", text: "first token")
    for (rowOp, rows, hit) in [
      (RowOp.update(index: 0, row: tRow("answer", text: "next")), [orig], false),
      (.update(index: 0, row: tRow("answer", intr: true)), [orig], true),
      (.insert(index: 0, row: orig), [], true),
    ] { chk(TranscriptDigest.isAffected(by: [rowOp], in: rows) == hit) }
    let hidden = tRow("a", act: true, intr: true)
    let hDig = TranscriptDigest(rows: [hidden])
    let active = tRow("accepted", role: .user, text: "working")
    var queued = tRow("waiting", role: .user, text: "next")
    queued.isEphemeral = true
    var done = queued
    done.isEphemeral = false
    let dig = TranscriptDigest(rows: [tRow("a"), tRow("b", intr: true), hidden])
    chk(
      TranscriptDigest(rows: []).isEmpty, hDig.isEmpty, !hDig.lastInterrupted,
      TranscriptDigest(rows: [active, queued, hidden]).lastConsumedPrompt == "working",
      TranscriptDigest.isAffected(by: [.update(index: 1, row: done)], in: [active, queued]),
      TranscriptDigest(rows: [active, done]).lastConsumedPrompt == "next", dig.lastInterrupted,
      dig.activityTitle == nil)
  }
  @Test func openConversationWatchesMissingAndOptimisticSends() async throws {
    let store = try await liveStore(Server())
    let obs: (() -> Void, () -> Void) -> Bool = { observationNotifies($0, when: $1) }
    let (readsA, readsAll) = ({ _ = store.openConversation("conv_a") }, { _ = store.conversations })
    for (read, fired, act, pass) in [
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
      ), (readsAll, true, { _ = store.conversation("conv_b") }, { true }),
      (readsAll, true, { store.closeConversation("conv_b") }, { true }),
    ] { chk(obs(read, act) == fired, pass()) }
    let conv = try store.conv("s1")
    conv.resetRows(1, [tRow("q"), tRow("a")])
    let watch = conv.watchRow("q")
    let readRow = { _ = watch.row }
    chk(
      watch.row == tRow("q"), conv.watchRow("q") === watch,
      !obs(readRow, { conv.applyRows(2, [.update(index: 1, row: tRow("a", text: "stream"))]) }),
      obs(readRow, { conv.applyRows(3, [.update(index: 0, row: tRow("q", text: "done"))]) }),
      watch.row?.text == "done")
    conv.resetRows(4, [tRow("a")])
    chk(
      !obs({ _ = conv.watchRow("q") }, { conv.applyRows(5, [.insert(index: 1, row: tRow("q"))]) }),
      conv.watchRow("q").row == tRow("q"),
      ok({ conv.applyRows(6, [.remove(id: "q")]) }, conv.watchRow("q").row == nil),
      ok({ conv.resetRows(7, [tRow("q", text: "back")]) }, conv.watchRow("q").row?.text == "back"))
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
    let nfErr = CoreError.Link(kind: .notFound, message: "HTTP 404", requiresSignIn: false)
    live.conv.linkChanged(.reconnecting(reason: nfErr, failures: 1, delayMs: 1_000))
    chk(
      stale.errors.isEmpty, !stale.isClosed, !live.conv.answeredNotFoundBeforeLoading,
      !live.conv.isClosed, ok({ live.conv.linkChanged(.failed(error: nfErr)) }, live.conv.isClosed))
    let uRow: (String, String) -> Row = { tRow($0, role: .user, text: $1) }
    var pend = PendingMessages()
    let byID = try req(pend.add(text: "hello", attachments: [], transcript: []))
    pend.acknowledge(byID, itemID: "item_1")
    chk(
      ok({ pend.retireEchoes(in: [uRow("item_2", "hello")]) }, pend.rows.map(\.id) == [byID]),
      ok({ pend.retireEchoes(in: [uRow("item_1", "reworded")]) }, pend.rows.isEmpty))
    let shown = [uRow("old", "yes")]
    for _ in 0..<2 { _ = pend.add(text: "yes", attachments: [], transcript: shown) }
    let echo = uRow("new_1", "yes")
    for (rows, exp) in [
      ([uRow("older", "yes")] + shown, 2), (shown + [echo], 1),
      (shown + [echo, uRow("new_2", "yes")], 0),
    ] { chk(ok({ pend.retireEchoes(in: rows) }, pend.rows.count == exp)) }
    let act = try await Live()
    act.failPost()
    try await act.whileSending("Ship it") { chk(act.conv.displayRows.count == 1) }
    chk(act.conv.displayRows.isEmpty, act.comp.err != nil, act.comp.text == "Ship it")
    try await waitFor { !act.conv.isRunning }
    let item =
      #"{"id":"item_1","type":"message","role":"user","status":"completed","content":[{"type":"input_text","text":"Ship it"}],"created_at":1}"#
    act.srv.post(evPath, .json(#"{"queued":true,"item_id":"item_1"}"#))
    let rev = act.conv.displayRevision
    try await act.whileSending {
      chk(
        act.conv.displayRows.map(\.text) == ["Ship it"],
        act.conv.displayRows.first?.isEphemeral == true, act.conv.displayRevision != rev)
      try await waitFor { act.conv.isRunning }
      act.srv.list("\(convA)/items", item)
    }
    try await waitFor { act.conv.rows.count == 1 }
    chk(
      act.conv.displayRows.map(\.id) == ["item_1"], act.conv.sendCount == 1, act.comp.text.isEmpty)
  }
  @Test func rowOpsAndSessionListExpectations() async throws {
    let retained = (200..<400).map { tRow("m\($0)") }
    var prep = retained
    let pageOps =
      (0..<200).map { RowOp.insert(index: UInt32($0), row: tRow("m\($0)")) } + [
        .update(index: 201, row: tRow("m201", text: "edited")), .remove(id: "m50"),
      ]
    try applyRowOps(pageOps, to: &prep)
    let seqOps: [RowOp] = [
      .insert(index: 0, row: tRow("a")), .insert(index: 1, row: tRow("b")),
      .update(index: 0, row: tRow("a", text: "edited")), .remove(id: "b"),
      .insert(index: 0, row: tRow("c")),
    ]
    var seqRows: [Row] = []
    try applyRowOps(seqOps, to: &seqRows)
    chk(
      prep == (try OmnigentCoreFFI.applyRowOps(rows: retained, ops: pageOps)),
      seqRows.map(\.id) == ["c", "a"],
      seqRows == (try OmnigentCoreFFI.applyRowOps(rows: [], ops: seqOps)))
    var inv = [tRow("a")]
    for badOp in [RowOp.update(index: 0, row: tRow("z")), .remove(id: "missing")] {
      bad(RowOpMismatch.self) { try applyRowOps([badOp], to: &inv) }
    }
    let store = SessionListStore()
    store.reset([rowSum("a", 1, reqs: 2)])
    chk(store.needIDs == ["a"], store.attn("a") == .init(state: .needsYou, requests: 2))
    _ = try req(store.expect(.running, for: "a"))
    chk(
      store.stat("a") == .running, store.needsResponse.isEmpty,
      store.attentionTotals.sessionsNeedingYou == 0,
      store.attn("a") == .init(state: .working, requests: 0),
      ok({ store.put(rowSum("a", 2, reqs: 1)) }, store.stat("a") == .needsResponse),
      store.attn("a").state == .needsYou,
      ok(
        { store.reset([rowSum("a", 1, status: .running)]) },
        store.expect(.idle, for: "missing") == nil),
      store.session("missing") == nil)
    let tok1 = try req(store.expect(.idle, for: "a"))
    let tok2 = try req(store.expect(.idle, for: "a"))
    chk(
      ok({ store.withdrawExpectation(tok1, for: "a") }, store.stat("a") == .idle),
      ok({ store.withdrawExpectation(tok2, for: "a") }, store.stat("a") == .running))
    store.expectationLifetime = .milliseconds(20)
    chk(try ok({ try req(store.expect(.idle, for: "a")) }, store.stat("a") == .idle))
    try await waitFor { store.stat("a") == .running }
    store.reset([
      rowSum("current", 9, status: .running, reqs: 7), rowSum("other", 8, reqs: 2),
      rowSum("archived", 7, reqs: 1, arch: true), rowSum("shared", 6, reqs: 3, readOnly: true),
      rowSum("busy", 5, status: .running), rowSum("failed", 4, fail: "Invalid API key"),
      rowSum("seen", 3), rowSum("fresh", 2),
    ])
    store.unreadIDs = ["fresh", "other"]
    for (id, state) in [
      ("failed", AttentionState.failed), ("busy", .working), ("fresh", .unread), ("seen", .idle),
      ("unknown", .idle),
    ] { chk(store.attn(id).state == state) }
    let totals = AttentionTotals(
      sessionsNeedingYou: 3, requests: 10, working: 2, failed: 1, unread: 1)
    let run = filterSessions(sessions: Array(store.sessionsByID.values), text: "", filter: .running)
    chk(
      store.attn("current") == .init(state: .needsYou, requests: 7),
      store.attn("shared") == .init(state: .working, requests: 0), store.attentionTotals == totals,
      store.needIDs == ["current", "other", "archived"], run.map(\.id) == ["shared", "busy"])
  }
  @Test func decisionAnswersAndUnconfirmedDelivery() async throws {
    let path = "\(convA)/elicitations/ask1/resolve"
    let live = try await Live(
      fields: #""pending_elicitations":[{"elicitation_id":"ask1","params":{"message":"Approve?"}}]"#
    )
    let dec = live.conv.decisions
    try await waitFor { dec.pending.count == 1 }
    let card = try req(dec.pending.first)
    _ = await (live.srv.fail(path, "POST"), dec.resolve(card, with: .approve))
    chk(
      dec.answers.isEmpty, dec.pending.map(\.id) == ["ask1"], dec.errors["ask1"] != nil,
      try await aok({ try await live.settle() }, live.srv.hits(path, "POST") == 1))
    live.srv.post(path, .json("{}"))
    let reread = live.srv.hold(convA, "GET")
    try await held(
      live.srv, path, "POST", { await dec.resolve(card, with: .decline) },
      {
        chk(
          dec.answers == ["ask1": .decline], dec.pending.isEmpty, dec.errors.isEmpty,
          await aok({ await dec.resolve(card, with: .approve) }, dec.answers == ["ask1": .decline]))
      })
    try await waitFor { reread.arrivals > 0 }
    chk(
      dec.answers == ["ask1": .decline], dec.cards.map(\.id) == ["ask1"], dec.pending.isEmpty,
      dec.errors.isEmpty)
    _ = (live.srv.get(convA, snap(#""pending_elicitations":[]"#)), reread.release())
    try await waitFor { dec.cards.isEmpty }
    chk(dec.answers.isEmpty, live.srv.hits(path, "POST") == 2)
    let reqJSON: (String, String) -> String = {
      #"{"elicitation_id":"ask1","params":{"message":"Approve?","policy_name":"kiro_native_permission","native_delivery":{"state":"\#($0)","attempt":"\#($1)","action":"accept"}}}"#
    }
    let pend: (String, String) -> String = { #""pending_elicitations":[\#(reqJSON($0, $1))]"# }
    let rLive = try await Live(fields: pend("ready", "first"))
    let rDec = rLive.conv.decisions
    try await waitFor { rDec.pending.count == 1 }
    let rCard = try req(rDec.pending.first)
    rLive.srv.post(path, .json("{}"))
    try await held(
      rLive.srv, path, "POST", { await rDec.resolve(rCard, with: .approve) },
      { rLive.srv.get(convA, snap(pend("sending", "first"))) })
    chk(try await aok({ try await rLive.settle() }, rDec.pending.isEmpty))
    rLive.srv.get(convA, snap(pend("unconfirmed", "second")))
    rLive.stream.chunk(
      bytes: sseEvent(
        "response.elicitation_request",
        #"{"type":"response.elicitation_request",\#(reqJSON("unconfirmed", "second").dropFirst())"#)
    )
    try await waitFor { rDec.pending.count == 1 }
    chk(rDec.answers.isEmpty)
    await rDec.resolve(try req(rDec.pending.first), with: .approve)
    let sent = try rLive.srv.reqs(path, "POST").map {
      try rLive.srv.body($0)["_meta"] as? [String: String]
    }
    chk(sent == [["native_delivery_attempt": "first"], ["native_delivery_attempt": "second"]])
  }
}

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
    chk(
      step, store.archivedByID == store.sessionsByID.mapValues(\.isArchived), store.visible == vis,
      store.hasSeveralVisible == (vis.count > 1), store.attentionTotals == tot,
      store.attentionByID == attn, store.needsResponse == need, store.contents.visible == vis,
      store.contents.attention == attn, store.contents.totals == tot)
  }
  private final class Follower: SessionListFollower {
    var told = 0
    func sessionListChanged(_ list: SessionListStore) { told += 1 }
  }
  @Test func keptValuesPlacementAndLiveness() {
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
    for (name, change) in steps { _ = (change(), expectMatchesCore(store, name)) }
    chk(store.visible.isEmpty, store.contents.unreadIDs.isEmpty)
    func mut(_ base: SessionSummary, _ edit: (inout SessionSummary) -> Void) -> SessionSummary {
      var copy = base
      edit(&copy)
      return copy
    }
    let cfg = { makeConfig(agent: "agent", harness: "claude-sdk", host: "host", online: $0) }
    store.reset([mut(row("a", 1)) { $0.configuration = cfg(false) }])
    let lRev = store.placementRevision
    store.put(mut(row("a", 1)) { $0.configuration = cfg(true) })
    chk(
      store.placementRevision == lRev, store.session("a")?.configuration?.runnerOnline == true,
      ok(
        { store.reset([row("a", 1), row("b", 2), row("c", 3)]) }, store.visIDs == ["c", "b", "a"]))
    var rev = store.placementRevision
    let first = mut(row("c", 6, status: .running)) {
      ($0.title, $0.preview, $0.canStop) = ("Renamed", "A new message", true)
      ($0.backgroundWorkRunning, $0.blockedOn) = (true, "permission prompt")
    }
    let (asked, pin) = (row("b", 2, reqs: 1), row("a", 9))
    let (asked2, pin2) = (mut(asked) { $0.preview = "Approve?" }, mut(pin) { $0.isPinned = true })
    let moves: [(Bool, String, () -> Void, () -> Bool)] = [
      (false, "text", { store.put(first) }, { store.visible.first == first }),
      (false, "same", { store.put(first) }, { true }),
      (false, "unread", { store.unreadIDs = ["a"] }, { true }),
      (false, "draft", { store.setDraft("a", true) }, { true }),
      (
        false, "expected", { store.expect(.needsResponse, for: "b") },
        { store.visible[1].status == .needsResponse }
      ), (false, "request", { store.put(asked) }, { true }),
      (false, "waiting", { store.put(asked2) }, { store.needsResponse == [asked2] }),
      (true, "order", { store.put(pin) }, { store.visIDs == ["a", "c", "b"] }),
      (true, "pin", { store.put(pin2) }, { true }),
      (true, "workspace", { store.put(mut(pin2) { $0.workspace = "/work/a" }) }, { true }),
      (true, "search", { store.searchText = "renamed" }, { store.visIDs == ["c"] }),
      (false, "same search", { store.searchText = "Renamed" }, { true }),
      (true, "filter", { store.filter = .archived }, { true }),
      (true, "arrive", { store.put(self.row("d", 4, arch: true)) }, { true }),
      (true, "leave", { store.drop("d") }, { true }),
      (false, "hidden", { store.put(self.row("b", 3)) }, { true }),
    ]
    for (moved, label, act, pass) in moves {
      act()
      chk(label, store.placementRevision == (moved ? rev + 1 : rev), pass())
      rev = store.placementRevision
    }
  }
  @Test func marksFollowersAndTargetedNotifications() {
    let store = SessionListStore()
    let (arch, unreadA) = ({ _ = store.archivedByID }, { _ = store.isUnread("a") })
    let draftA = { _ = store.hasDraft("a") }
    let contents = { _ = (store.contents, store.placementRevision) }
    for (read, fired, chg, pass) in [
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
      ), (draftA, true, { store.clear() }, { !store.hasDraft("a") }),
    ] { chk(obs(read, chg) == fired, pass()) }
    store.reset([row("a", 1), row("b", 2)])
    chk(
      !obs(contents) { store.put(row("b", 3)) }, store.contents.visible.first?.updatedAt == 3,
      !obs(contents) { store.unreadIDs = ["a"] }, store.contents.unreadIDs == ["a"],
      obs(contents) { store.put(row("a", 4)) })
    let (followed, follower) = (SessionListStore(), Follower())
    for _ in 0..<2 { followed.follow(follower) }
    followed.reset([row("a", 1), row("b", 2)])
    chk(ok({ followed.put(row("a", 1)) }, follower.told == 1))
    (followed.unreadIDs, followed.searchText) = (["a"], "a")
    chk(ok({ followed.setDraft("b", true) }, follower.told == 4))
    var dropped: Follower? = Follower()
    weak let held = dropped
    if let dropped { followed.follow(dropped) }
    dropped = nil
    chk(ok({ followed.filter = .archived }, held == nil), follower.told == 5)
    let initRows = [rowSum("a", 1), rowSum("b", 2, status: .running)]
    store.reset(initRows)
    store.unreadIDs = ["a"]
    let all = {
      _ = (store.sessionsByID, store.visible, store.attentionByID, store.attentionTotals)
    }
    chk(
      !obs(
        all,
        {
          store.put(initRows[1])
          (store.unreadIDs, store.searchText) = (["a"], "")
        }),
      obs(all) { store.put(rowSum("b", 3)) }, store.attn("b").state == .idle,
      store.attn("a").state == .unread)
    store.reset([rowSum("a", 1), rowSum("b", 2)])
    let readsA = { _ = (store.session("a"), store.attn("a"), store.parent(of: "a")) }
    let (attnA, attnB) = ({ _ = store.attn("a") }, { _ = store.attn("b") })
    let noAct = { _ = store.sessionWithoutActivity("a") }
    let (sev, needs) = ({ _ = store.hasSeveralVisible }, { _ = store.needsResponse })
    var chg = rowSum("a", 9)
    chg.preview = "A new message"
    var ren = chg
    ren.title = "Renamed"
    for (read, fired, act, pass) in [
      (readsA, false, { store.put(rowSum("b", 3)) }, { true }),
      (readsA, false, { store.put(rowSum("c", 4)) }, { true }),
      (readsA, false, { store.drop("c") }, { true }),
      (readsA, false, { store.unreadIDs = ["b"] }, { true }),
      (readsA, true, { store.put(rowSum("a", 5)) }, { store.session("a")?.updatedAt == 5 }),
      (attnA, true, { store.unreadIDs = ["a", "b"] }, { store.attn("a").state == .unread }),
      (attnB, false, { store.put(rowSum("b", 6)) }, { true }),
      (readsA, true, { store.drop("a") }, { store.session("a") == nil }),
      ({ _ = store.session("d") }, true, { store.put(rowSum("d", 7)) }, { true }),
    ] { chk(obs(read, act) == fired, pass()) }
    store.reset([rowSum("a", 1), rowSum("b", 2)])
    for (read, fired, act, pass) in [
      (noAct, false, { store.put(chg) }, { store.session("a")?.preview == "A new message" }),
      (noAct, true, { store.put(ren) }, { store.sessionWithoutActivity("a")?.title == "Renamed" }),
      (noAct, false, { store.put(rowSum("b", 3)) }, { true }),
      (noAct, true, { store.drop("a") }, { store.sessionWithoutActivity("a") == nil }),
      (noAct, true, { store.put(ren) }, { true }),
    ] { chk(obs(read, act) == fired, pass()) }
    let snapA = store.sessionWithoutActivity("a")
    chk(
      ok({ store.clear() }, snapA?.preview.isEmpty == true), snapA?.updatedAt == 0,
      !store.hasSeveralVisible)
    for (fired, multi, act) in [
      (false, false, { store.reset([rowSum("a", 1)]) }),
      (true, true, { store.put(rowSum("b", 2)) }), (false, true, { store.put(rowSum("a", 3)) }),
      (false, true, { store.put(rowSum("c", 4)) }), (true, false, { store.drop("b", "c") }),
    ] { chk(obs(sev, act) == fired, store.hasSeveralVisible == multi) }
    store.reset([rowSum("a", 1, reqs: 1), rowSum("b", 2)])
    chk(
      store.needIDs == ["a"], !obs(needs) { store.put(rowSum("b", 3, status: .running)) },
      obs(needs) { store.put(rowSum("c", 4, reqs: 2)) }, store.needIDs == ["c", "a"])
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
      srv, convA, "PATCH", { await list.rename("conv_a", to: "Renamed") },
      { try await waitFor { list.session("conv_a")?.title == "Renamed" } })
    try await waitFor { list.session("conv_a")?.title == "Title of conv_a" }
    chk(!refused, list.editError?.message.contains("Not yours") == true)
    list.dismissEditError()
    let watch: (() -> Void) -> () -> Bool = { read in
      let flag = BoolFlag()
      withObservationTracking(read) { flag.lock.withLock { $0 = true } }
      return { flag.lock.withLock { $0 } }
    }
    srv.patch(convA, .json(rowJSON("conv_a", #""title":"Renamed","#)))
    let otherHeard = watch { _ = (list.session("conv_b"), list.attn("conv_b")) }
    let ownHeard = watch { _ = list.session("conv_a") }
    let renamed = try await held(
      srv, convA, "PATCH", { await list.rename("conv_a", to: "Renamed") },
      {
        try await waitFor { list.session("conv_a")?.title == "Renamed" }
        chk(list.editError == nil)
      })
    chk(renamed, list.session("conv_a")?.title == "Renamed", ownHeard(), !otherHeard())
    let gates = Self.writeIDs.map { srv.hold("/v1/sessions/\($0)", "PATCH") }
    srv.patch(convA, .json(rowJSON("conv_a", #""archived":true,"#)))
    srv.fail("/v1/sessions/conv_b", "PATCH", status: 409, detail: "Not yours")
    srv.patch("/v1/sessions/conv_c", .json(rowJSON("conv_c", #""archived":true,"#)))
    let arch = Task { await list.setArchived(Self.writeIDs, true) }
    try await waitFor { list.visible.isEmpty && gates.allSatisfy { $0.arrivals == 1 } }
    chk(list.departing == Set(Self.writeIDs))
    for gate in gates { gate.release() }
    let failed = await arch.value
    try await waitFor { list.visIDs == ["conv_b"] }
    chk(
      failed == ["conv_b"], list.departing.isEmpty,
      list.editError?.message.contains("Not yours") == true)
    let saved = try offlineStore(Server())
    let (paging, url) = (saved.sessionList.paging, "https://example.test")
    let acct = "\(url)\nviewer"
    paging.savedOpenFolders = { $0 == acct ? ["runs"] : [] }
    chk(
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
