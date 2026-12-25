import Foundation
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
  #"{"object":"session.github.info","available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},"#
  + #""auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true},"#
  + #""selected_pr_url":"https://github.com/o/r/pull/7","tracking_available":true,"#
  + #""prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"relationship":"created","state":"OPEN"}],"#
  + #""pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","head_sha":"abc","checks":{"failing":1,"total":1},"labels":[],"reviewers":[],"comments":[],"merge_state_status":"CLEAN"}}"#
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
        ],
        extra: #","synced":true"#),
      wsPfx + "GetCapabilities": .json(
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","UpdateLabels"\#(rev)]}"#
      ), wsPfx + "GetPullRequest": .json("{\"payload\":\(prInfo)}"),
      wsPfx + "ListPullRequestFiles": .json(#"{"payload":{"files":[]}}"#),
      wsPfx + "GetPullRequestDiff": .json("{\"payload\":\(prPatch)}"),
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
    let wks = try #require(conn.workspace("conv_a"))
    defer { _ = conn }
    await wks.checkPanelEnvironment(reconnections: 0)
    #expect(!wks.environmentIsAbsent && wks.lastError != nil)
    for _ in 0..<2 { await wks.checkPanelEnvironment(reconnections: 0) }
    #expect(srv.hits(envBase) == 2)
    await wks.checkPanelEnvironment(reconnections: 1)
    #expect(!wks.environmentIsAbsent && wks.environment?.root != nil)
    await wks.checkPanelEnvironment(reconnections: 1)
    #expect(wks.environmentIsAbsent)
    for (abs, nilEnv) in [(true, false), (false, false), (true, true), (false, false)] {
      await wks.loadEnvironment()
      #expect(wks.environmentIsAbsent == abs && (!nilEnv || wks.environment == nil))
    }
    let file = "\(envBase)/filesystem/notes.md"
    srv.get(file, .json(try recorded("workspace/recorded-file-text.json")))
    srv.route(file, "PUT", .json(#"{"created":false}"#))
    let cmt: (String, String?) -> String = { id, who in
      let author = who.map { #","created_by":"\#($0)""# } ?? ""
      return
        #"{"id":"\#(id)","conversation_id":"conv_a","path":"a.rs","body":"look","status":"draft","start_index":0,"anchor_content":"let","created_at":100\#(author)}"#
    }
    srv.route(
      "\(convA)/comments", .json("[\(cmt("c1", "ada")),\(cmt("c2", "bob")),\(cmt("c3", nil))]"))
    #expect(try await wks.save("notes.md", text: "new", base: nil) == .saved)
    let conf = try await wks.save("notes.md", text: "mine", base: "not what is there")
    if case .conflict(let latest) = conf {
      #expect(latest?.isEmpty == false && srv.hits(file, "PUT") == 1)
    } else {
      Issue.record("result: \(conf)")
    }
    wks.viewerID = { "ada" }
    let (rows, moved, other) = (
      try await wks.comments(on: "a.rs", text: "let x = 1"),
      try await wks.comments(on: "a.rs", text: "🍏\nlet x = 1"),
      try await wks.comments(on: "other.rs", text: "")
    )
    #expect(rows.map(\.id) == ["c1", "c2", "c3"] && rows.map(\.canModify) == [true, false, true])
    #expect(rows.first?.createdAt == Date(timeIntervalSince1970: 100) && rows.first?.isOpen == true)
    #expect(rows.first?.sourceRange == 0..<3 && moved.first?.sourceRange == 2..<5 && other.isEmpty)
    wks.changedFilesInvalidated(environmentID: "other", update: .unavailable(message: "m"))
    #expect(wks.changesRevision == 0 && wks.lastChangedFiles == nil)
    wks.changedFilesInvalidated(environmentID: "default", update: .unavailable(message: "m"))
    #expect(wks.changesRevision == 1 && wks.lastChangedFiles == .unavailable(message: "m"))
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
    let store = try #require(conn.workspace("conv_a"))
    let err = await failure { _ = try await store.listDirectory("/outer", after: nil) }
    #expect(
      !store.canBrowseHost && store.workingFolder == "/work/repo" && err?.kind == .forbidden
        && srv.hits(dir) == 0)
    var owner = try #require(conn.sess())
    owner.permissionLevel = 4
    conn.sessionList.put(owner)
    let (page, bytes) = (
      try await store.listDirectory("/outer", after: nil),
      try await store.fileContents("/outer/note.txt")
    )
    #expect(page.entries.map(\.path) == ["/outer/note.txt"] && bytes.path == "/outer/note.txt")
    #expect(String(data: bytes.data, encoding: .utf8) == "hello")
    #expect(
      try await store.save("/outer/note.txt", text: "new", base: "changed")
        == .conflict(latest: "hello"))
    #expect(srv.hits(file, "PUT") == 0)
    #expect(try await store.save("/outer/note.txt", text: "new", base: "hello") == .saved)
    #expect(store.absoluteLocation(of: "/outer/note.txt") == "/outer/note.txt")
    #expect((srv.reqs(dir) + srv.reqs(file)).allSatisfy { $0.url.contains("base=host") })
    srv.route(dir, .json(#"{"error":{"message":"Outside the environment"}}"#, status: 403))
    #expect(
      await failure { _ = try await store.listDirectory("/outer", after: nil) }?.kind == .forbidden)
    let prev = try store.core.workspaceBrowseLocation(
      sessionId: "conv_a", environmentId: "default", path: "/outer/note.txt", allowHost: true)
    let sent = srv.hits(file)
    try await store.core.signOut()
    await #expect(throws: CoreError.self) { try await prev.bytes() }
    #expect(srv.hits(file) == sent)
  }
  @Test func uncertainHostWriteAndStartedReviewRecovery() async throws {
    let srv = hostSrv()
    let initSt = try #require((try await liveStore(srv)).makePanelStore("conv_a"))
    try await withDefaults { defs in
      let reopen = { () -> SessionPanelStore in
        let store = SessionPanelStore(
          sessionID: "conv_a", core: initSt.core, writeHolds: PullRequestWriteHolds(defaults: defs))
        store.viewedScope = { .init(server: "http://127.0.0.1", user: "reader") }
        return store
      }
      let first = reopen()
      await first.showPullRequest(prURL)
      #expect(first.usesHostPullRequests && !first.servesPullRequestMethod("MergePullRequest"))
      await first.setLabel("bug", added: true)
      #expect(first.hasUnconfirmedPullRequestWrite)
      let next = reopen()
      await next.showPullRequest(prURL)
      #expect(next.hasUnconfirmedPullRequestWrite)
      await next.setLabel("bug", added: true)
      #expect(cnt(srv, "UpdateLabels") == 1)
      srv.route(wsPfx + "GetPullRequest", .json("{}", status: 503))
      await next.reloadDetail()
      #expect(
        next.detail.value?.pullRequest?.title == "Fix" && next.hasUnconfirmedPullRequestWrite
          && next.detailRefreshError?.isHostOffline == true)
      let applied = prInfo.replacingOccurrences(
        of: #""labels":[]"#, with: #""labels":[{"name":"bug"}]"#)
      srv.route(wsPfx + "GetPullRequest", .json("{\"payload\":\(applied)}"))
      await next.reloadDetail()
      #expect(
        !next.hasUnconfirmedPullRequestWrite && next.detailRefreshError == nil
          && cnt(srv, "UpdateLabels") == 1)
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
    let rInit = try #require((try await liveStore(rSrv)).makePanelStore("conv_a"))
    try await withDefaults { defs in
      let open: (String) async -> SessionPanelStore = { user in
        let store = SessionPanelStore(
          sessionID: "conv_a", core: rInit.core, preferences: defs,
          writeHolds: PullRequestWriteHolds(defaults: defs))
        store.viewedScope = { .init(server: "https://example.org", user: user) }
        await store.showPullRequest(prURL)
        return store
      }
      let first = await open("reader")
      first.setReviewReply("Please explain.", for: "thread-a")
      #expect(first.canAddPendingReviewDraft)
      #expect(await first.addPendingReviewDraft(thread: "thread-a") == false)
      #expect(first.recoveredDraftReviewIsCurrent && !first.canPublishReviewComment)
      #expect(await first.replyToReviewThread("thread-a") == false)
      #expect(first.reviewReplies["thread-a"] == "Please explain.")
      #expect(await open("other").recoveredDraftBody == nil)
      let rest = await open("reader")
      #expect(rest.restorePendingDraft() && rest.recoveredDraftBody == "Please explain.")
      #expect(cnt(rSrv, "StartPendingReview") == 1 && cnt(rSrv, "AddPendingReviewComment") == 1)
      rSrv.route(
        wsPfx + "AddPendingReviewComment",
        .json(
          #"{"payload":{"pr_url":"\#(prURL)","review_id":"review-a","thread_id":"thread-a","comment":{"id":"draft-a","body":"Please explain."}}}"#
        ))
      #expect(await rest.addPendingReviewDraft(thread: "thread-a") == true)
      #expect(rest.recoveredDraftBody == nil && rest.reviewReplies["thread-a"] == nil)
      #expect(cnt(rSrv, "StartPendingReview") == 1 && cnt(rSrv, "AddPendingReviewComment") == 2)
    }
  }
  @Test func draftReconciliationAndHostRecovery() async throws {
    typealias Evid = PullRequestWriteEvidence
    let draft = PendingReviewDraft(
      id: "draft-a", body: "Revised", path: "notes.md", line: 3, canUpdate: true, canDelete: true)
    let sum = PendingReviewSummary(
      id: "review-a", body: "", commitOid: "head-a", commentCount: 1, readCount: 1)
    var page = PendingReviewPage(headSha: "head-a", review: sum, drafts: [draft], complete: true)
    let edEv = Evid.editedDraft(
      review: "review-a", comment: "draft-a", bodyDigest: Evid.digest("Revised"), account: "reader")
    let delEv = Evid.deletedDraft(review: "review-a", comment: "draft-a", account: "reader")
    #expect(
      edEv.confirmed(by: page, account: "reader") && !edEv.confirmed(by: page, account: "other"))
    #expect(!delEv.confirmed(by: page, account: "reader"))
    (page.drafts, page.complete) = ([], false)
    #expect(!delEv.confirmed(by: page, account: "reader"))
    page.complete = true
    #expect(delEv.confirmed(by: page, account: "reader"))
    page.review = nil
    #expect(
      !delEv.confirmed(by: page, account: "reader")
        && !Evid.checkProvider.confirmed(by: page, account: "reader"))
    let hSrv = hostSrv()
    let hSt = try #require((try await liveStore(hSrv)).makePanelStore("conv_a"))
    let setDet: (HttpRes) -> Void = { hSrv.route(wsPfx + "GetPullRequest", $0) }
    setDet(.json("{}", status: 503))
    await hSt.showPullRequest(prURL)
    #expect(hSt.hostRecovery == .waiting)
    for exp in [PullRequestHostRecovery.reconnecting, .unreachable(returned: false)] {
      await hSt.reloadDetail()
      #expect(hSt.hostRecovery == exp)
    }
    for (avail, exp) in [
      (SessionHostAvailability.offline, false), (.online, true), (.online, false),
    ] {
      #expect(hSt.observeHostAvailability(avail) == exp)
    }
    #expect(hSt.hostRecovery == .unreachable(returned: true))
    let chk =
      #"{"object":"session.github.info","available":true,"auth":{"authenticated":false,"accounts":[{"login":"reader","state":"timeout"}]}}"#
    for (json, exp) in [
      (chk, PullRequestHostRecovery.repository),
      (chk.replacingOccurrences(of: "timeout", with: "error"), nil),
    ] {
      setDet(.json("{\"payload\":\(json)}"))
      await hSt.reloadDetail()
      #expect(hSt.hostRecovery == exp)
    }
    for (res, shows) in [
      (HttpRes.json("{\"payload\":\(prInfo)}"), false), (.json("{}", status: 503), false),
      (.json("{}", status: 503), true), (.json("{\"payload\":\(prInfo)}"), false),
    ] {
      setDet(res)
      await hSt.reloadDetail()
      #expect(
        hSt.showsLastLoadedHostDetail == shows && hSt.detail.value?.pullRequest?.title == "Fix")
    }
  }
  @Test func editConcurrencyAndStaleReads() async throws {
    let srv = Server()
    srv.routes([
      "/v1/info": .json(
        #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#),
      "\(convA)/pull-requests": listJSON([], extra: #","synced":true"#), ghPath: .json(prInfo),
      "\(ghPath)/diff": .json(#"{"object":"session.github.pr_diff","patch":""}"#),
    ])
    let store = try #require((try await liveStore(srv)).makePanelStore("conv_a"))
    await store.showPullRequest(prURL)
    #expect(store.openPullRequest == prURL)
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
    #expect(
      store.repositoryLabels.value == nil && store.reviewCandidates.value == nil
        && store.mergeOptions.value == nil)
    await store.showPullRequest(prURL)
    try await held(
      srv, "\(ghPath)/labels", "POST", { await store.setLabel("bug", added: true) },
      {
        let blocked = await store.postComment("too soon")
        #expect(store.pendingEdit == .labels && !blocked && srv.hits("\(ghPath)/comments") == 0)
        srv.post("\(ghPath)/labels", .json(#"{"labels":[]}"#))
      })
    #expect(store.pendingEdit == nil)
    try await held(
      srv, "\(ghPath)/labels", "POST", { await store.setLabel("bug", added: true) },
      {
        store.showPullRequestList()
        srv.post("\(ghPath)/labels", .json(#"{"labels":[{"name":"bug"}]}"#))
      })
    #expect(store.detail == .idle)
    await store.showPullRequest(prURL)
    let posted = try await held(
      srv, "\(ghPath)/comments", "POST", { await store.postComment("hi") },
      {
        store.showPullRequestList()
        srv.post("\(ghPath)/comments", .json(#"{"comment":{"author":"me","body":"hi","url":"c"}}"#))
      })
    #expect(posted && store.detail == .idle)
  }
}
