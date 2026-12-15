import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

extension PullRequestPanelTests {
  @Test func anUnreachableHostOffersAnExplicitRetry() throws {
    var extras = PullRequestPanelExtras()
    extras.detail = .hostRecovery(
      title: "Can’t reach this session’s machine", message: nil, retry: true)
    extras.actions.refresh = {}
    let view = PullRequestsPanel(state: .loading, extras: extras, open: nil, refresh: nil)
    let shown = OffscreenWindow(view.makeView(in: .init()), width: 600, height: 400)
    defer { shown.close() }
    #expect(try shown.shows("Check again"))
  }

  func servePendingReview(on server: AppServer, detail: String, queueMethods: Bool = false) {
    let queue = queueMethods ? #","GetMergeQueue","EnqueuePullRequest","DequeuePullRequest""# : ""
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    server.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true,"features":{"workspace_sidebar_v2":true,"pull_requests_v2":true,"workspace_api_server_access":true}}"#
      ))
    server.route(
      prefix + "GetCapabilities", method: "POST",
      .json(
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","GetPendingReview","SubmitPendingReview","DiscardPendingReview","SetPullRequestDraft","SetPullRequestState","GetPullRequestNativeStack","GetPullRequestStack"\#(queue)]}"#
      ))
    server.route(
      prefix + "GetPullRequestNativeStack", method: "POST",
      .json(#"{"payload":{"object":"pull_request_native_stack","supported":false}}"#))
    server.route(prefix + "GetPullRequest", method: "POST", .json("{\"payload\":\(detail)}"))
    server.route(
      prefix + "GetPendingReview", method: "POST",
      .json(
        #"{"payload":{"object":"session.github.pr_pending_review","head_sha":"abc","review":{"id":"review-a","body":"","commit_oid":"abc","comment_count":4,"read_count":0},"threads":[],"unplaced":[],"complete":false}}"#
      ))
  }
  @Test func hostMergeQueueBindsTheHeadAndReconcilesLostWritesWithoutReplayingThem() async throws {
    let server = AppServer()
    let url = "https://example.org/o/r/pull/7"
    let info =
      #"{"object":"session.github.info","available":true,"auth":{"authenticated":true},"pr":{"number":7,"title":"Fix","state":"OPEN","url":"\#(url)","head_sha":"abc","merge_state_status":"CLEAN"}}"#
    servePendingReview(on: server, detail: info, queueMethods: true)
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    func membership(_ queued: Bool, head: String = "abc") -> String {
      #"{"payload":{"object":"session.github.merge_queue","pr_url":"\#(url)","enabled":true,"queued":\#(queued),"position":2,"state":"AWAITING_CHECKS","head_sha":"\#(head)"}}"#
    }
    server.route(prefix + "GetMergeQueue", method: "POST", .json(membership(false)))
    server.route(prefix + "EnqueuePullRequest", method: "POST", .json("{}", status: 500))
    let connection = try await signedInStore(server)
    let initial = try #require(connection.makePanelStore("conv_a"))
    let suite = "MergeQueue-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let panel = SessionPanelStore(
      sessionID: "conv_a", core: initial.core, preferences: defaults,
      writeHolds: PullRequestWriteHolds(defaults: defaults))
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "reader") }
    await panel.showPullRequest(url)
    #expect(panel.replacesDirectMerge && panel.enqueueHead == "abc")
    #expect(await panel.mergePullRequest(.squash) == false)
    #expect(await panel.changeMergeQueue(on: url, addingHead: "older") == false)
    #expect(await panel.changeMergeQueue(on: url, addingHead: "abc") == false)
    #expect(panel.hasUnconfirmedPullRequestWrite)
    server.route(prefix + "GetMergeQueue", method: "POST", .json(membership(true, head: "other")))
    await panel.refreshMergeQueue()
    #expect(panel.hasUnconfirmedPullRequestWrite)
    server.route(prefix + "GetMergeQueue", method: "POST", .json(membership(true)))
    await panel.refreshMergeQueue()
    #expect(!panel.hasUnconfirmedPullRequestWrite && panel.canLeaveMergeQueue)
    #expect(server.requests("POST", prefix + "EnqueuePullRequest").count == 1)
    let readOnly = PullRequestMergeQueueControl(panel: panel, canEdit: false)
    let shown = OffscreenWindow(readOnly.makeView(in: .init()), width: 500, height: 150)
    defer { shown.close() }
    #expect(try shown.shows("In the merge queue · Position 2 · Awaiting Checks"))
    #expect(try !shown.shows("Remove from Queue"))
    server.route(prefix + "DequeuePullRequest", method: "POST", .json(membership(false)))
    #expect(await panel.changeMergeQueue(on: url, addingHead: nil))
    #expect(panel.enqueueHead == "abc" && !panel.canLeaveMergeQueue)
    #expect(server.requests("POST", prefix + "MergePullRequest").isEmpty)
  }

  func checkLifecycle(server: AppServer, url: String, info: String) async throws {
    servePendingReview(on: server, detail: info)
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    server.route(
      prefix + "GetPullRequestNativeStack", method: "POST",
      .json(#"{"payload":{"object":"pull_request_native_stack","supported":false}}"#))
    server.route(
      prefix + "GetPullRequestStack", method: "POST",
      .json(
        #"{"payload":{"object":"session.github.pr_stack","pr_url":"\#(url)","truncated":true,"members":[{"pr_url":"\#(url)","number":7,"title":"Current","state":"OPEN","is_draft":false}]}}"#
      ))
    server.route(prefix + "SetPullRequestDraft", method: "POST", .json("{}", status: 500))
    let connection = try await signedInStore(server)
    let initial = try #require(connection.makePanelStore("conv_a"))
    let suite = "Lifecycle-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let panel = SessionPanelStore(
      sessionID: "conv_a", core: initial.core,
      preferences: defaults, writeHolds: PullRequestWriteHolds(defaults: defaults))
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "owner") }
    await panel.showPullRequest(url)
    #expect(panel.offeredLifecycleChanges == [.makeDraft, .close])
    #expect(await panel.changeLifecycle(.reopen, on: url) == false)
    await panel.refreshPullRequestStack()
    let loaded = try #require(panel.pullRequestStack.value)
    let stack = try #require(loaded)
    #expect(!stack.native && stack.partial && stack.members.map(\.url) == [url])
    #expect(await panel.changeLifecycle(.makeDraft, on: url) == false)
    #expect(panel.hasUnconfirmedPullRequestWrite)
    #expect(await panel.changeLifecycle(.close, on: url) == false)
    #expect(server.requests("POST", prefix + "SetPullRequestState").isEmpty)
    let applied = info.replacingOccurrences(
      of: #""head_sha":"abc""#, with: #""is_draft":true,"head_sha":"abc""#)
    server.route(prefix + "GetPullRequest", method: "POST", .json("{\"payload\":\(applied)}"))
    await panel.reloadDetail()
    #expect(!panel.hasUnconfirmedPullRequestWrite)
    #expect(panel.offeredLifecycleChanges == [.markReady, .close])
    #expect(server.requests("POST", prefix + "SetPullRequestDraft").count == 1)
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "other") }
    #expect(panel.pullRequestStack == .idle)
  }

}
