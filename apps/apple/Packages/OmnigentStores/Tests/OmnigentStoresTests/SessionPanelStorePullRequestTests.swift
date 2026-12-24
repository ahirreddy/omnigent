import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import OmnigentWorkspaceUI
import Synchronization
import Testing

@testable import OmnigentStores

nonisolated private let prURL = "https://github.com/o/r/pull/7"
nonisolated private let githubPath = "/v1/sessions/conv_a/resources/github"

nonisolated private let linkedList = #"""
  {"object":"list","data":[{"url":"https://github.com/o/r/pull/7","host":"github.com",
   "repository":"o/r","number":7,"title":"Fix","relationship":"created","state":"OPEN"}],
   "has_more":false,"synced":true}
  """#

nonisolated private let info = #"""
  {"object":"session.github.info","available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},
   "auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true},
   "selected_pr_url":"https://github.com/o/r/pull/7","tracking_available":true,
   "prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r",
           "number":7,"relationship":"created","state":"OPEN"}],
   "pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7",
         "head_sha":"abc","checks":{"failing":1,"total":1},"labels":[],"merge_state_status":"CLEAN"}}
  """#

nonisolated private let patch = #"""
  {"object":"session.github.pr_diff","patch":"diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-old\n+new\n"}
  """#

/// A loopback server for the pull request routes; records each request's method, path and body.
nonisolated private struct Recorded: Sendable {
  let method: String
  let path: String
  let body: String
}

nonisolated private final class PullRequestServer: Sendable {
  let requests = Mutex<[Recorded]>([])
  let mergeAnswer: HttpResponse
  let hostPage: Bool
  let workspaceDetail = Mutex<HttpResponse?>(nil)
  let reviewStarted = Mutex(false)
  let acceptDraft = Mutex(false)
  let servesReview: Bool

  init(mergeAnswer: HttpResponse = .json("{}"), hostPage: Bool = false, servesReview: Bool = false)
  {
    self.servesReview = servesReview
    self.hostPage = hostPage
    self.mergeAnswer = mergeAnswer
  }

  func respond(_ request: HttpRequest) -> HttpResponse {
    let path = URLComponents(string: request.url)?.path ?? ""
    let body = request.body.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
    requests.withLock { $0.append(Recorded(method: request.method, path: path, body: body)) }
    if hostPage, let reply = workspaceReply(path: path) { return reply }
    return legacyReply(request.method, path: path)
  }

  private func workspaceReply(path: String) -> HttpResponse? {
    if path == "/v1/info" {
      return .json(
        #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true,"features":{"workspace_sidebar_v2":true,"pull_requests_v2":true,"workspace_api_server_access":true}}"#
      )
    }
    if path.contains("/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/") {
      let method = String(path.split(separator: "/").last ?? "")
      if servesReview, let response = reviewReply(method) { return response }
      switch method {
      case "GetCapabilities":
        var methods = [
          "GetPullRequest", "ListPullRequestFiles", "GetPullRequestDiff", "ListPullRequestCommits",
          "ListReviewThreads", "ListReviewThreadComments", "UpdateLabels",
        ]
        if servesReview {
          methods += [
            "GetPendingReview", "StartPendingReview", "AddPendingReviewComment",
            "SubmitPendingReview", "DiscardPendingReview",
          ]
        }
        return .json(
          "{\"capabilities\":[" + methods.map { "\"\($0)\"" }.joined(separator: ",") + "]}")
      case "GetPullRequest":
        return workspaceDetail.withLock { $0 } ?? .json("{\"payload\":\(info)}")
      case "ListPullRequestFiles": return .json(#"{"payload":{"files":[]}}"#)
      case "GetPullRequestDiff": return .json("{\"payload\":\(patch)}")
      case "UpdateLabels": return .json(#"{"code":"internal"}"#, status: 500)
      default: return .json("{}", status: 404)
      }
    }
    return nil
  }

  private func reviewReply(_ method: String) -> HttpResponse? {
    switch method {
    case "GetPendingReview":
      let review =
        reviewStarted.withLock { $0 }
        ? #"{"id":"review-a","body":"","commit_oid":"abc","comment_count":0,"read_count":0}"#
        : "null"
      return .json(
        #"{"payload":{"object":"session.github.pr_pending_review","head_sha":"abc","review":\#(review),"threads":[],"unplaced":[],"complete":true}}"#
      )
    case "StartPendingReview":
      reviewStarted.withLock { $0 = true }
      return .json(#"{"payload":{"pr_url":"\#(prURL)","review_id":"review-a","commit_oid":"abc"}}"#)
    case "AddPendingReviewComment":
      guard acceptDraft.withLock({ $0 }) else {
        return .json(#"{"message":"Thread changed."}"#, status: 400)
      }
      return .json(
        #"{"payload":{"pr_url":"\#(prURL)","review_id":"review-a","thread_id":"thread-a","comment":{"id":"draft-a","body":"Please explain."}}}"#
      )
    default: return nil
    }
  }

  private func legacyReply(_ method: String, path: String) -> HttpResponse {
    switch (method, path) {
    case (_, "/.well-known/omnigent.json"): return .json(ManifestFixtures.localNoAuth)
    case (_, "/v1/info"):
      return .json(#"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#)
    case (_, "/v1/me"): return .json(#"{"user_id":"local"}"#)
    case (_, "/v1/sessions"): return .json(#"{"data":[],"has_more":false}"#)
    case (_, "/v1/sessions/conv_a/pull-requests"): return .json(linkedList)
    case ("GET", githubPath), ("POST", "\(githubPath)/prs"): return .json(info)
    case ("GET", "\(githubPath)/diff"): return .json(patch)
    case ("POST", "\(githubPath)/labels"):
      return .json(#"{"labels":[{"name":"bug","color":"d73a4a"}]}"#)
    case ("POST", "\(githubPath)/merge"): return mergeAnswer
    default: return .json(#"{"detail":"not found"}"#, status: 404)
    }
  }

  func bodies(_ method: String, _ path: String) -> [String] {
    requests.withLock { $0.filter { $0.method == method && $0.path == path }.map(\.body) }
  }
}

@MainActor
private func connectedStore(_ server: PullRequestServer) async throws -> SessionPanelStore {
  let http = FakeHttpTransport { request throws(TransportError) in server.respond(request) }
  let core = try ClientCore(
    http: http, streams: FakeEventStreamTransport(), sockets: FakeWebSocketTransport(),
    clock: SystemClock(), scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
    entropy: FixedEntropySource(), config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
  let connection = ConnectionStore(core: core)
  await connection.connect(serverURL: "http://127.0.0.1:6767")
  #expect(connection.isSignedIn, "phase: \(connection.phase)")
  return try #require(connection.makePanelStore("conv_a"))
}

@MainActor
struct SessionPanelStorePullRequestTests {
  @Test func uncertainHostWriteSurvivesReopeningAndReconcilesWithoutSendingAgain() async throws {
    let server = PullRequestServer(hostPage: true)
    let initial = try await connectedStore(server)
    let suite = "Review-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let scope = PullRequestViewedScope(server: "http://127.0.0.1", user: "reader")
    func reopened() -> SessionPanelStore {
      let store = SessionPanelStore(
        sessionID: "conv_a", core: initial.core,
        writeHolds: PullRequestWriteHolds(defaults: defaults))
      store.viewedScope = { scope }
      return store
    }
    let first = reopened()
    await first.showPullRequest(prURL)
    #expect(first.usesHostPullRequests)
    #expect(!first.servesPullRequestMethod("MergePullRequest"))
    await first.setLabel("bug", added: true)
    #expect(first.hasUnconfirmedPullRequestWrite)
    let next = reopened()
    await next.showPullRequest(prURL)
    #expect(next.hasUnconfirmedPullRequestWrite)
    await next.setLabel("bug", added: true)
    let writePath =
      "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/UpdateLabels"
    #expect(server.bodies("POST", writePath).count == 1)
    server.workspaceDetail.withLock { $0 = .json("{}", status: 503) }
    await next.reloadDetail()
    #expect(next.detail.value?.pullRequest?.title == "Fix")
    #expect(next.detailRefreshError?.isHostOffline == true)
    #expect(next.hasUnconfirmedPullRequestWrite)
    let applied = info.replacingOccurrences(
      of: #""labels":[]"#, with: #""labels":[{"name":"bug"}]"#)
    server.workspaceDetail.withLock { $0 = .json("{\"payload\":\(applied)}") }
    await next.reloadDetail()
    #expect(!next.hasUnconfirmedPullRequestWrite)
    #expect(next.detailRefreshError == nil)
    #expect(server.bodies("POST", writePath).count == 1)
  }

  @Test func startedReviewRecoversItsFailedCommentWithoutRepeatingEitherWrite() async throws {
    let server = PullRequestServer(hostPage: true, servesReview: true)
    let initial = try await connectedStore(server)
    let suite = "Review-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    func open(_ user: String) async -> SessionPanelStore {
      let store = SessionPanelStore(
        sessionID: "conv_a", core: initial.core, preferences: defaults,
        writeHolds: PullRequestWriteHolds(defaults: defaults))
      store.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: user) }
      await store.showPullRequest(prURL)
      return store
    }
    let first = await open("reader")
    first.setReviewReply("Please explain.", for: "thread-a")
    #expect(first.canAddPendingReviewDraft)
    #expect(await first.addPendingReviewDraft(thread: "thread-a") == false)
    #expect(first.recoveredDraftReviewIsCurrent)
    #expect(!first.canPublishReviewComment)
    #expect(await first.replyToReviewThread("thread-a") == false)
    #expect(first.reviewReplies["thread-a"] == "Please explain.")
    let other = await open("other")
    #expect(other.recoveredDraftBody == nil)
    let restored = await open("reader")
    #expect(restored.recoveredDraftBody == "Please explain.")
    #expect(restored.restorePendingDraft())
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    #expect(server.bodies("POST", prefix + "StartPendingReview").count == 1)
    #expect(server.bodies("POST", prefix + "AddPendingReviewComment").count == 1)
    server.acceptDraft.withLock { $0 = true }
    #expect(await restored.addPendingReviewDraft(thread: "thread-a"))
    #expect(restored.recoveredDraftBody == nil && restored.reviewReplies["thread-a"] == nil)
    #expect(server.bodies("POST", prefix + "StartPendingReview").count == 1)
    #expect(server.bodies("POST", prefix + "AddPendingReviewComment").count == 2)
  }

  @Test func draftReconciliationRequiresTheSameAccountReviewAndACompleteDeletionRead() {
    let draft = PendingReviewDraft(
      id: "draft-a", body: "Revised", path: "notes.md", line: 3,
      canUpdate: true, canDelete: true)
    let summary = PendingReviewSummary(
      id: "review-a", body: "", commitOid: "head-a", commentCount: 1, readCount: 1)
    var page = PendingReviewPage(
      headSha: "head-a", review: summary, drafts: [draft], complete: true)
    let edited = PullRequestWriteEvidence.editedDraft(
      review: "review-a", comment: "draft-a",
      bodyDigest: PullRequestWriteEvidence.digest("Revised"), account: "reader")
    #expect(edited.confirmed(by: page, account: "reader"))
    #expect(!edited.confirmed(by: page, account: "different"))
    let deleted = PullRequestWriteEvidence.deletedDraft(
      review: "review-a", comment: "draft-a", account: "reader")
    #expect(!deleted.confirmed(by: page, account: "reader"))
    page.drafts = []
    page.complete = false
    #expect(!deleted.confirmed(by: page, account: "reader"))
    page.complete = true
    #expect(deleted.confirmed(by: page, account: "reader"))
    page.review = nil
    #expect(!deleted.confirmed(by: page, account: "reader"))
    #expect(!PullRequestWriteEvidence.checkProvider.confirmed(by: page, account: "reader"))
  }

  @Test func aBriefHostBlipIsQuietAndAColdHostRecoversWithoutConfusingAccountErrors() async throws {
    let server = PullRequestServer(hostPage: true)
    let store = try await connectedStore(server)
    server.workspaceDetail.withLock { $0 = .json("{}", status: 503) }
    await store.showPullRequest(prURL)
    #expect(store.hostRecovery == .waiting)
    await store.reloadDetail()
    #expect(store.hostRecovery == .reconnecting)
    await store.reloadDetail()
    #expect(store.hostRecovery == .unreachable(returned: false))
    #expect(!store.observeHostAvailability(.offline))
    #expect(store.observeHostAvailability(.online))
    #expect(!store.observeHostAvailability(.online))
    #expect(store.hostRecovery == .unreachable(returned: true))
    let checking =
      #"{"object":"session.github.info","available":true,"auth":{"authenticated":false,"accounts":[{"login":"reader","state":"timeout"}]}}"#
    server.workspaceDetail.withLock { $0 = .json("{\"payload\":\(checking)}") }
    await store.reloadDetail()
    #expect(store.hostRecovery == .repository)
    server.workspaceDetail.withLock {
      $0 = .json("{\"payload\":\(checking.replacingOccurrences(of: "timeout", with: "error"))}")
    }
    await store.reloadDetail()
    #expect(store.hostRecovery == nil)
    server.workspaceDetail.withLock { $0 = nil }
    await store.reloadDetail()
    server.workspaceDetail.withLock { $0 = .json("{}", status: 503) }
    await store.reloadDetail()
    #expect(!store.showsLastLoadedHostDetail && store.detail.value?.pullRequest?.title == "Fix")
    await store.reloadDetail()
    #expect(store.showsLastLoadedHostDetail)
    server.workspaceDetail.withLock { $0 = nil }
    await store.reloadDetail()
    #expect(!store.showsLastLoadedHostDetail)
  }

}

// MARK: - PullRequestEditTests

/// Race guards and single-flight edit locking on SessionPanelStore.
@MainActor
@Suite("Pull request edit concurrency", .timeLimit(.minutes(1)))
struct PullRequestEditTests {
  nonisolated private let prURL = "https://github.com/o/r/pull/7"
  nonisolated private let github = "/v1/sessions/conv_a/resources/github"

  nonisolated private let info = #"""
    {"object":"session.github.info","available":true,"branch":"fix",
     "repo":{"name_with_owner":"o/r"},"auth":{"authenticated":true},
     "capabilities":{"label_editing":true,"merging":true},"selected_pr_url":"https://github.com/o/r/pull/7",
     "tracking_available":true,"prs":[],
     "pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7",
           "head_sha":"abc","labels":[],"reviewers":[],"comments":[],"merge_state_status":"CLEAN"}}
    """#

  @MainActor
  private func opened() async throws -> (RouteServer, SessionPanelStore) {
    let server = RouteServer()
    server.route(
      "/v1/info",
      .json(#"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#))
    server.route(
      "/v1/sessions/conv_a/pull-requests",
      .json(#"{"object":"list","data":[],"has_more":false,"synced":true}"#))
    server.route(github, .json(info))
    server.route("\(github)/diff", .json(#"{"object":"session.github.pr_diff","patch":""}"#))
    let connection = try await connectedStore(server)
    let store = try #require(connection.makePanelStore("conv_a"))
    await store.showPullRequest(prURL)
    #expect(store.openPullRequest == prURL)
    return (server, store)
  }

  private func arrived(_ gate: RouteGate) async throws {
    try await eventually("the request") { gate.arrivals > 0 }
  }

  @Test("A picker read that returns after another pull request opened is dropped")
  func stalePickerRead() async throws {
    let (server, store) = try await opened()
    let labels = server.hold("\(github)/labels", method: "GET")
    let candidates = server.hold("\(github)/reviewers", method: "GET")
    let options = server.hold("\(github)/merge-options", method: "GET")
    async let labelRead: Void = store.loadRepositoryLabels()
    async let candidateRead: Void = store.loadReviewCandidates()
    async let optionsRead: Void = store.loadMergeOptions()
    try await arrived(labels)
    try await arrived(candidates)
    try await arrived(options)

    store.showPullRequestList()
    server.route(
      "\(github)/labels", method: "GET", .json(#"{"data":[{"name":"stale"}],"has_more":false}"#))
    server.route(
      "\(github)/reviewers", method: "GET",
      .json(#"{"data":[{"login":"stale","kind":"user"}],"has_more":false}"#))
    server.route(
      "\(github)/merge-options", method: "GET", .json(#"{"methods":["merge"],"default":"merge"}"#))
    labels.release()
    candidates.release()
    options.release()
    _ = await (labelRead, candidateRead, optionsRead)

    #expect(store.repositoryLabels.value == nil)
    #expect(store.reviewCandidates.value == nil)
    #expect(store.mergeOptions.value == nil)
  }

  @Test("A change that returns after another pull request opened doesn't touch its detail")
  func staleChange() async throws {
    let (server, store) = try await opened()
    let labels = server.hold("\(github)/labels", method: "POST")
    async let change: Void = store.setLabel("bug", added: true)
    try await arrived(labels)
    store.showPullRequestList()
    server.route("\(github)/labels", method: "POST", .json(#"{"labels":[{"name":"bug"}]}"#))
    labels.release()
    await change
    #expect(store.detail == .idle)
  }

  @Test("Only one change runs at a time")
  func oneChangeAtATime() async throws {
    let (server, store) = try await opened()
    let labels = server.hold("\(github)/labels", method: "POST")
    async let first: Void = store.setLabel("bug", added: true)
    try await arrived(labels)
    #expect(store.pendingEdit == .labels)
    #expect(await !store.postComment("too soon"))
    #expect(server.requests(to: "\(github)/comments").isEmpty)
    server.route("\(github)/labels", method: "POST", .json(#"{"labels":[]}"#))
    labels.release()
    await first
    #expect(store.pendingEdit == nil)
  }

  @Test("A comment posted before another pull request opened isn't added to its thread")
  func staleComment() async throws {
    let (server, store) = try await opened()
    let comments = server.hold("\(github)/comments", method: "POST")
    async let posted = store.postComment("hi")
    try await arrived(comments)
    store.showPullRequestList()
    server.route(
      "\(github)/comments", method: "POST",
      .json(#"{"comment":{"author":"me","body":"hi","url":"c"}}"#))
    comments.release()
    #expect(await posted, "the comment was still posted")
    #expect(store.detail == .idle)
  }
}
