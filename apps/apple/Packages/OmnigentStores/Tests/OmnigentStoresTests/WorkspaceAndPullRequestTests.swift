import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentWorkspaceUI
import Synchronization
import Testing

@testable import OmnigentStores

nonisolated private let prURL = "https://github.com/o/r/pull/7"
nonisolated private let githubPath = "\(sessionPath)/resources/github"
nonisolated private let wsPrefix =
  "\(sessionPath)/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
nonisolated private let prInfo =
  #"{"object":"session.github.info","available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},"#
  + #""auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true},"#
  + #""selected_pr_url":"https://github.com/o/r/pull/7","tracking_available":true,"#
  + #""prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"relationship":"created","state":"OPEN"}],"#
  + #""pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","head_sha":"abc","checks":{"failing":1,"total":1},"labels":[],"reviewers":[],"comments":[],"merge_state_status":"CLEAN"}}"#
nonisolated private let prPatch =
  #"{"object":"session.github.pr_diff","patch":"diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ a/a.txt\n@@ -1 +1 @@\n-old\n+new\n"}"#

@MainActor
@Suite("Workspace and pull request stores", .timeLimit(.minutes(1)))
struct WorkspaceAndPullRequestTests {
  private let envBase = "\(sessionPath)/resources/environments/default"
  private func failure(_ call: () async throws -> Void) async -> WorkspaceFailure? {
    do {
      try await call()
      return nil
    } catch { return error as? WorkspaceFailure }
  }
  private func hostServer(servesReview: Bool = false) -> RouteServer {
    let srv = RouteServer()
    let info =
      #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true,"features":{"workspace_sidebar_v2":true,"pull_requests_v2":true,"workspace_api_server_access":true}}"#
    let entry =
      #"{"url":"\#(prURL)","host":"github.com","repository":"o/r","number":7,"title":"Fix","relationship":"created","state":"OPEN"}"#
    let extra =
      servesReview
      ? #","GetPendingReview","StartPendingReview","AddPendingReviewComment","SubmitPendingReview","DiscardPendingReview""#
      : ""
    let caps =
      #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","UpdateLabels"\#(extra)]}"#
    let prList = #"{"object":"list","data":[\#(entry)],"has_more":false,"synced":true}"#
    srv.route("/v1/info", .json(info))
    srv.route("\(sessionPath)/pull-requests", .json(prList))
    srv.route(wsPrefix + "GetCapabilities", .json(caps))
    srv.route(wsPrefix + "GetPullRequest", .json("{\"payload\":\(prInfo)}"))
    srv.route(wsPrefix + "ListPullRequestFiles", .json(#"{"payload":{"files":[]}}"#))
    srv.route(wsPrefix + "GetPullRequestDiff", .json("{\"payload\":\(prPatch)}"))
    srv.route(wsPrefix + "UpdateLabels", .json(#"{"code":"internal"}"#, status: 500))
    return srv
  }
  private func count(_ srv: RouteServer, _ name: String) -> Int {
    srv.requests(to: wsPrefix + name, method: "POST").count
  }

  @Test func workspaceEnvironmentBrowseSavesAndComments() async throws {
    let srv = RouteServer()
    let available = HttpResponse.json(try recorded("workspace/recorded-environment-default.json"))
    let noRoot = HttpResponse.json(
      #"{"id":"default","type":"environment","name":"workspace","metadata":{}}"#)
    let transient = HttpResponse.json(#"{"error":{"code":"runner_unavailable"}}"#, status: 503)
    let gitFail = HttpResponse.json(#"{"error":{"code":"git_status_failed"}}"#, status: 500)
    srv.route(
      envBase, method: "GET",
      replies: [
        transient, available, gitFail, noRoot, transient, available, .json("{}", status: 404),
        available,
      ])
    let conn = try await connectedStore(srv)
    let workspace = try #require(conn.workspace("conv_a"))
    defer { _ = conn }
    await workspace.checkPanelEnvironment(reconnections: 0)
    #expect(!workspace.environmentIsAbsent && workspace.lastError != nil)
    await workspace.checkPanelEnvironment(reconnections: 0)
    await workspace.checkPanelEnvironment(reconnections: 0)
    #expect(srv.requests(to: envBase).count == 2)
    await workspace.checkPanelEnvironment(reconnections: 1)
    #expect(!workspace.environmentIsAbsent && workspace.environment?.root != nil)
    await workspace.checkPanelEnvironment(reconnections: 1)
    #expect(workspace.environmentIsAbsent)
    for (absent, nilEnv) in [(true, false), (false, false), (true, true), (false, false)] {
      await workspace.loadEnvironment()
      #expect(workspace.environmentIsAbsent == absent)
      if nilEnv { #expect(workspace.environment == nil) }
    }
    let file = "\(envBase)/filesystem/notes.md"
    srv.route(file, method: "GET", .json(try recorded("workspace/recorded-file-text.json")))
    srv.route(file, method: "PUT", .json(#"{"created":false}"#))
    let comment: (String, String?) -> String = { id, author in
      let creator = author.map { #","created_by":"\#($0)""# } ?? ""
      return
        #"{"id":"\#(id)","conversation_id":"conv_a","path":"a.rs","body":"look","status":"draft","start_index":0,"anchor_content":"let","created_at":100\#(creator)}"#
    }
    srv.route(
      "\(sessionPath)/comments",
      .json("[\(comment("c1", "ada")),\(comment("c2", "bob")),\(comment("c3", nil))]"))
    let firstSave = try await workspace.save("notes.md", text: "new", base: nil)
    #expect(firstSave == .saved)
    let conflict = try await workspace.save("notes.md", text: "mine", base: "not what is there")
    guard case .conflict(let latest) = conflict else {
      Issue.record("result: \(conflict)")
      return
    }
    #expect(latest?.isEmpty == false && srv.requests(to: file, method: "PUT").count == 1)
    workspace.viewerID = { "ada" }
    let rows = try await workspace.comments(on: "a.rs", text: "let x = 1")
    let moved = try await workspace.comments(on: "a.rs", text: "🍏\nlet x = 1")
    let otherRows = try await workspace.comments(on: "other.rs", text: "")
    #expect(rows.map(\.id) == ["c1", "c2", "c3"] && rows.map(\.canModify) == [true, false, true])
    #expect(rows.first?.createdAt == Date(timeIntervalSince1970: 100) && rows.first?.isOpen == true)
    #expect(
      rows.first?.sourceRange == 0..<3 && moved.first?.sourceRange == 2..<5 && otherRows.isEmpty)
    workspace.changedFilesInvalidated(environmentID: "other", update: .unavailable(message: "m"))
    #expect(workspace.changesRevision == 0 && workspace.lastChangedFiles == nil)
    workspace.changedFilesInvalidated(environmentID: "default", update: .unavailable(message: "m"))
    #expect(
      workspace.changesRevision == 1 && workspace.lastChangedFiles == .unavailable(message: "m"))
  }

  @Test func workspaceOwnerHostBrowsing() async throws {
    let srv = RouteServer()
    let dir = "\(envBase)/filesystem/outer"
    let file = "\(dir)/note.txt"
    srv.route(dir, .json(#"{"object":"list","data":[{"path":"note.txt","type":"file"}]}"#))
    srv.route(file, .json(#"{"object":"file_content","encoding":"utf-8","content":"hello"}"#))
    srv.route(file, method: "PUT", .json(#"{"created":false}"#))
    let row =
      #"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2,"workspace":"/work/repo"}"#
    srv.route("/v1/sessions", .json(#"{"object":"list","data":[\#(row)],"has_more":false}"#))
    let conn = try await connectedStore(srv)
    try await eventually("viewer") { conn.sessionList.session("conv_a") != nil }
    let store = try #require(conn.workspace("conv_a"))
    #expect(!store.canBrowseHost && store.workingFolder == "/work/repo")
    let viewerErr = await failure { _ = try await store.listDirectory("/outer", after: nil) }
    #expect(viewerErr?.kind == .forbidden && srv.requests(to: dir).isEmpty)
    var owner = try #require(conn.sessionList.session("conv_a"))
    owner.permissionLevel = 4
    conn.sessionList.apply(.upsert(sessions: [owner]))
    let page = try await store.listDirectory("/outer", after: nil)
    let bytes = try await store.fileContents("/outer/note.txt")
    #expect(page.entries.map(\.path) == ["/outer/note.txt"] && bytes.path == "/outer/note.txt")
    #expect(String(data: bytes.data, encoding: .utf8) == "hello")
    let conflict = try await store.save("/outer/note.txt", text: "new", base: "changed")
    #expect(conflict == .conflict(latest: "hello") && srv.requests(to: file, method: "PUT").isEmpty)
    let saved = try await store.save("/outer/note.txt", text: "new", base: "hello")
    #expect(saved == .saved && store.absoluteLocation(of: "/outer/note.txt") == "/outer/note.txt")
    #expect(
      (srv.requests(to: dir) + srv.requests(to: file)).allSatisfy { $0.url.contains("base=host") })
    srv.route(dir, .json(#"{"error":{"message":"Outside the environment"}}"#, status: 403))
    let outsideErr = await failure { _ = try await store.listDirectory("/outer", after: nil) }
    #expect(outsideErr?.kind == .forbidden)
    let prev = try store.core.workspaceBrowseLocation(
      sessionId: "conv_a", environmentId: "default", path: "/outer/note.txt", allowHost: true)
    let sent = srv.requests(to: file).count
    try await store.core.signOut()
    await #expect(throws: CoreError.self) { try await prev.bytes() }
    #expect(srv.requests(to: file).count == sent)
  }

  @Test func uncertainHostWriteAndStartedReviewRecovery() async throws {
    let srv = hostServer()
    let conn = try await connectedStore(srv)
    let initial = try #require(conn.makePanelStore("conv_a"))
    try await withDefaults { defaults in
      let scope = PullRequestViewedScope(server: "http://127.0.0.1", user: "reader")
      let reopen = { () -> SessionPanelStore in
        let holds = PullRequestWriteHolds(defaults: defaults)
        let store = SessionPanelStore(sessionID: "conv_a", core: initial.core, writeHolds: holds)
        store.viewedScope = { scope }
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
      #expect(count(srv, "UpdateLabels") == 1)
      srv.route(wsPrefix + "GetPullRequest", .json("{}", status: 503))
      await next.reloadDetail()
      #expect(next.detail.value?.pullRequest?.title == "Fix" && next.hasUnconfirmedPullRequestWrite)
      #expect(next.detailRefreshError?.isHostOffline == true)
      let applied = prInfo.replacingOccurrences(
        of: #""labels":[]"#, with: #""labels":[{"name":"bug"}]"#)
      srv.route(wsPrefix + "GetPullRequest", .json("{\"payload\":\(applied)}"))
      await next.reloadDetail()
      #expect(!next.hasUnconfirmedPullRequestWrite && next.detailRefreshError == nil)
      #expect(count(srv, "UpdateLabels") == 1)
    }

    let revSrv = hostServer(servesReview: true)
    let started = Mutex(false)
    revSrv.route(wsPrefix + "GetPendingReview") { _ in
      let rev =
        started.withLock { $0 }
        ? #"{"id":"review-a","body":"","commit_oid":"abc","comment_count":0,"read_count":0}"#
        : "null"
      let body =
        #"{"payload":{"object":"session.github.pr_pending_review","head_sha":"abc","review":\#(rev),"threads":[],"unplaced":[],"complete":true}}"#
      return .json(body)
    }
    revSrv.route(wsPrefix + "StartPendingReview") { _ in
      started.withLock { $0 = true }
      return .json(#"{"payload":{"pr_url":"\#(prURL)","review_id":"review-a","commit_oid":"abc"}}"#)
    }
    revSrv.route(
      wsPrefix + "AddPendingReviewComment", .json(#"{"message":"Thread changed."}"#, status: 400))
    let revConn = try await connectedStore(revSrv)
    let revInit = try #require(revConn.makePanelStore("conv_a"))
    try await withDefaults { defaults in
      let open: (String) async -> SessionPanelStore = { user in
        let holds = PullRequestWriteHolds(defaults: defaults)
        let store = SessionPanelStore(
          sessionID: "conv_a", core: revInit.core, preferences: defaults, writeHolds: holds)
        store.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: user) }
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
      let restored = await open("reader")
      let didRestore = restored.restorePendingDraft()
      #expect(restored.recoveredDraftBody == "Please explain." && didRestore)
      #expect(
        count(revSrv, "StartPendingReview") == 1 && count(revSrv, "AddPendingReviewComment") == 1)
      let added =
        #"{"payload":{"pr_url":"\#(prURL)","review_id":"review-a","thread_id":"thread-a","comment":{"id":"draft-a","body":"Please explain."}}}"#
      revSrv.route(wsPrefix + "AddPendingReviewComment", .json(added))
      #expect(await restored.addPendingReviewDraft(thread: "thread-a") == true)
      #expect(restored.recoveredDraftBody == nil && restored.reviewReplies["thread-a"] == nil)
      #expect(
        count(revSrv, "StartPendingReview") == 1 && count(revSrv, "AddPendingReviewComment") == 2)
    }
  }

  @Test func draftReconciliationAndHostRecovery() async throws {
    let draft = PendingReviewDraft(
      id: "draft-a", body: "Revised", path: "notes.md", line: 3, canUpdate: true, canDelete: true)
    let summary = PendingReviewSummary(
      id: "review-a", body: "", commitOid: "head-a", commentCount: 1, readCount: 1)
    var page = PendingReviewPage(
      headSha: "head-a", review: summary, drafts: [draft], complete: true)
    let digest = PullRequestWriteEvidence.digest("Revised")
    let edited = PullRequestWriteEvidence.editedDraft(
      review: "review-a", comment: "draft-a", bodyDigest: digest, account: "reader")
    let deleted = PullRequestWriteEvidence.deletedDraft(
      review: "review-a", comment: "draft-a", account: "reader")
    #expect(
      edited.confirmed(by: page, account: "reader") && !edited.confirmed(by: page, account: "other")
    )
    #expect(!deleted.confirmed(by: page, account: "reader"))
    page.drafts = []
    page.complete = false
    #expect(!deleted.confirmed(by: page, account: "reader"))
    page.complete = true
    #expect(deleted.confirmed(by: page, account: "reader"))
    page.review = nil
    #expect(!deleted.confirmed(by: page, account: "reader"))
    #expect(!PullRequestWriteEvidence.checkProvider.confirmed(by: page, account: "reader"))

    let hostSrv = hostServer()
    let hostConn = try await connectedStore(hostSrv)
    let hostStore = try #require(hostConn.makePanelStore("conv_a"))
    let detailPath = wsPrefix + "GetPullRequest"
    let setDetail: (HttpResponse) -> Void = { hostSrv.route(detailPath, $0) }
    setDetail(.json("{}", status: 503))
    await hostStore.showPullRequest(prURL)
    #expect(hostStore.hostRecovery == .waiting)
    for expected in [PullRequestHostRecovery.reconnecting, .unreachable(returned: false)] {
      await hostStore.reloadDetail()
      #expect(hostStore.hostRecovery == expected)
    }
    let availCases: [(SessionHostAvailability, Bool)] = [
      (.offline, false), (.online, true), (.online, false),
    ]
    for (avail, expected) in availCases {
      #expect(hostStore.observeHostAvailability(avail) == expected)
    }
    #expect(hostStore.hostRecovery == .unreachable(returned: true))
    let checking =
      #"{"object":"session.github.info","available":true,"auth":{"authenticated":false,"accounts":[{"login":"reader","state":"timeout"}]}}"#
    let authErr = checking.replacingOccurrences(of: "timeout", with: "error")
    for (json, expected) in [(checking, PullRequestHostRecovery.repository), (authErr, nil)] {
      setDetail(.json("{\"payload\":\(json)}"))
      await hostStore.reloadDetail()
      #expect(hostStore.hostRecovery == expected)
    }
    setDetail(.json("{\"payload\":\(prInfo)}"))
    await hostStore.reloadDetail()
    setDetail(.json("{}", status: 503))
    await hostStore.reloadDetail()
    #expect(
      !hostStore.showsLastLoadedHostDetail && hostStore.detail.value?.pullRequest?.title == "Fix")
    await hostStore.reloadDetail()
    #expect(hostStore.showsLastLoadedHostDetail)
    setDetail(.json("{\"payload\":\(prInfo)}"))
    await hostStore.reloadDetail()
    #expect(!hostStore.showsLastLoadedHostDetail)
  }

  @Test func editConcurrencyAndStaleReads() async throws {
    let srv = RouteServer()
    srv.route(
      "/v1/info",
      .json(#"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#))
    srv.route(
      "\(sessionPath)/pull-requests",
      .json(#"{"object":"list","data":[],"has_more":false,"synced":true}"#))
    srv.route(githubPath, .json(prInfo))
    srv.route("\(githubPath)/diff", .json(#"{"object":"session.github.pr_diff","patch":""}"#))
    let conn = try await connectedStore(srv)
    let store = try #require(conn.makePanelStore("conv_a"))
    await store.showPullRequest(prURL)
    #expect(store.openPullRequest == prURL)
    let gates = ["labels", "reviewers", "merge-options"].map {
      srv.hold("\(githubPath)/\($0)", method: "GET")
    }
    async let labelRead: Void = store.loadRepositoryLabels()
    async let candRead: Void = store.loadReviewCandidates()
    async let optRead: Void = store.loadMergeOptions()
    try await eventually("pickers") { gates.allSatisfy { $0.arrivals > 0 } }
    store.showPullRequestList()
    srv.route(
      "\(githubPath)/labels", method: "GET", .json(#"{"data":[{"name":"stale"}],"has_more":false}"#)
    )
    srv.route(
      "\(githubPath)/reviewers", method: "GET",
      .json(#"{"data":[{"login":"stale","kind":"user"}],"has_more":false}"#))
    srv.route(
      "\(githubPath)/merge-options", method: "GET",
      .json(#"{"methods":["merge"],"default":"merge"}"#))
    for gate in gates { gate.release() }
    _ = await (labelRead, candRead, optRead)
    #expect(store.repositoryLabels.value == nil && store.reviewCandidates.value == nil)
    #expect(store.mergeOptions.value == nil)
    await store.showPullRequest(prURL)
    try await whileHeld(srv, path: "\(githubPath)/labels", method: "POST") {
      await store.setLabel("bug", added: true)
    } during: {
      let blocked = await store.postComment("too soon")
      #expect(
        store.pendingEdit == .labels && !blocked
          && srv.requests(to: "\(githubPath)/comments").isEmpty)
      srv.route("\(githubPath)/labels", method: "POST", .json(#"{"labels":[]}"#))
    }
    #expect(store.pendingEdit == nil)
    try await whileHeld(srv, path: "\(githubPath)/labels", method: "POST") {
      await store.setLabel("bug", added: true)
    } during: {
      store.showPullRequestList()
      srv.route("\(githubPath)/labels", method: "POST", .json(#"{"labels":[{"name":"bug"}]}"#))
    }
    #expect(store.detail == .idle)
    await store.showPullRequest(prURL)
    let posted = try await whileHeld(srv, path: "\(githubPath)/comments", method: "POST") {
      await store.postComment("hi")
    } during: {
      store.showPullRequestList()
      srv.route(
        "\(githubPath)/comments", method: "POST",
        .json(#"{"comment":{"author":"me","body":"hi","url":"c"}}"#))
    }
    #expect(posted && store.detail == .idle)
  }
}
