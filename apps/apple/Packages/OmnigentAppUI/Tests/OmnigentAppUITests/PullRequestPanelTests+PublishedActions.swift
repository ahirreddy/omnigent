import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

extension PullRequestPanelTests {
  @Test func publishedChangesRequireCurrentOwnerRightsAndAnExactHead() async throws {
    let url = "https://example.org/o/r/pull/7"
    let id = url + "#issuecomment-8"
    let server = AppServer()
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    servePendingReview(on: server, detail: "{}")
    func respond(_ method: String, _ body: String, status: UInt16 = 200) {
      server.route(prefix + method, method: "POST", .json("{\"payload\":\(body)}", status: status))
    }
    let methods = [
      "GetPullRequest", "ListPullRequestFiles", "GetPullRequestDiff", "ListPullRequestCommits",
      "ListReviewThreads", "ListReviewThreadComments", "GetMergeQueue", "GetMergeOptions",
      "EditComment", "DeleteComment", "AddReaction", "RemoveReaction", "SetReviewThreadResolved",
      "EnableAutoMerge", "SubmitReview", "SubmitReviewVerdict",
    ]
    let grants = try #require(String(data: JSONEncoder().encode(methods), encoding: .utf8))
    server.route(prefix + "GetCapabilities", method: "POST", .json("{\"capabilities\":\(grants)}"))
    respond("GetPullRequest", detail(body: "Before", author: false))
    respond(
      "GetMergeQueue",
      #"{"object":"session.github.merge_queue","pr_url":"\#(url)","enabled":false,"queued":false,"head_sha":"abc"}"#
    )
    respond("GetMergeOptions", #"{"methods":["squash","merge"],"default":"squash"}"#)
    let connection = try await signedInStore(server)
    let initial = try #require(connection.makePanelStore("conv_a"))
    let suite = "Published-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let panel = SessionPanelStore(
      sessionID: "conv_a", core: initial.core, preferences: defaults,
      writeHolds: PullRequestWriteHolds(defaults: defaults))
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "reader") }
    await panel.showPullRequest(url)
    try await checkPublishedComment(
      on: panel, server: server, url: url, id: id, respond: { respond($0, $1) })
    try await checkThreadAndReview(panel, url: url, respond: { respond($0, $1) })
    #expect(panel.offersEnableAutoMerge)
    await panel.loadMergeOptions()
    #expect(await panel.enableAutoMerge(.rebase, on: url, head: "abc") == false)
    respond(
      "EnableAutoMerge",
      #"{"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":"\#(url)","error":"The response was lost","unconfirmed":true}]}"#
    )
    #expect(await panel.enableAutoMerge(.squash, on: url, head: "abc") == false)
    #expect(panel.hasUnconfirmedPullRequestWrite)
    respond("GetPullRequest", detail(body: "After", author: true, auto: true))
    await panel.reloadDetail()
    #expect(!panel.hasUnconfirmedPullRequestWrite && !panel.offersEnableAutoMerge)
  }
  private func detail(body: String, author: Bool, auto: Bool = false) -> String {
    let url = "https://example.org/o/r/pull/7"
    let id = url + "#issuecomment-8"
    let automatic = auto ? #","auto_merge":{"merge_method":"SQUASH"}"# : ""
    return
      #"{"available":true,"auth":{"authenticated":true,"selected_account":"reader"},"capabilities":{"review_threads":true,"merging":true},"pr":{"number":7,"url":"\#(url)","author":"writer","title":"Fix","head_sha":"abc","state":"OPEN","merge_state_status":"BLOCKED","comments":[{"url":"\#(id)","body":"\#(body)","database_id":8,"viewer_did_author":\#(author),"can_update":true,"can_delete":true,"can_react":true,"reactions":[{"content":"HEART","count":2,"viewer_reacted":true}]}]\#(automatic)}}"#
  }

  private func checkPublishedComment(
    on panel: SessionPanelStore, server: AppServer, url: String, id: String,
    respond: (String, String) -> Void
  ) async throws {
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    let foreign = try #require(panel.publishedComment(thread: nil, id: id))
    #expect(!foreign.rights.canEdit && !foreign.rights.canDelete)
    #expect(await panel.deletePublishedComment(foreign, id: id) == false)
    #expect(panel.immediateReviewEvents == [.comment, .approve, .requestChanges])
    #expect(await panel.submitImmediateReview(.approve, on: url, head: "older", body: "") == false)
    respond("GetPullRequest", detail(body: "Before", author: true))
    await panel.reloadDetail()
    let own = try #require(panel.publishedComment(thread: nil, id: id))
    let shown = try #require(
      PublishedCommentControl.view(panel, canEdit: false, thread: nil, id: id))
    let window = OffscreenWindow(shown, width: 400, height: 150)
    defer { window.close() }
    #expect(try window.shows("❤️ 2"))
    #expect(try !window.shows("Edit"))
    server.route(prefix + "EditComment", method: "POST", .json("{}", status: 500))
    #expect(await panel.editPublishedComment(own, id: id, body: "After") == false)
    #expect(panel.hasUnconfirmedPullRequestWrite)
    respond("GetPullRequest", detail(body: "After", author: true))
    await panel.reloadDetail()
    #expect(!panel.hasUnconfirmedPullRequestWrite)
    #expect(server.requests("POST", prefix + "EditComment").count == 1)
    let updated = try #require(panel.publishedComment(thread: nil, id: id))
    #expect(
      await panel.reactToPublishedComment(updated, id: id, content: "HEART", add: true) == false)
    respond(
      "RemoveReaction",
      #"{"object":"session.github.reaction","pr_url":"\#(url)","comment_id":8,"content":"HEART","reacted":false}"#
    )
    #expect(await panel.reactToPublishedComment(updated, id: id, content: "HEART", add: false))
  }

  private func checkThreadAndReview(
    _ panel: SessionPanelStore, url: String, respond: (String, String) -> Void
  ) async throws {
    func threads(resolved: Bool) -> String {
      #"{"data":[{"id":"thread-a","path":"notes.md","resolved":\#(resolved),"can_resolve":true,"can_unresolve":true,"comments":{"data":[{"id":"inline-a","database_id":12,"body":"Line note","viewer_did_author":true,"can_delete":true}]}}],"head_sha":"abc","base_sha":"old","has_more":false}"#
    }
    respond("ListReviewThreads", threads(resolved: false))
    await panel.loadReviewThreads()
    let comment = try #require(panel.publishedComment(thread: "thread-a", id: "inline-a"))
    #expect(comment.rights.canDelete && !comment.rights.canEdit)
    #expect(panel.resolutionAction("thread-a") == .resolve)
    #expect(await panel.setThreadResolution(false, thread: "thread-a") == false)
    respond(
      "SetReviewThreadResolved",
      #"{"object":"session.github.review_thread_resolution","pr_url":"\#(url)","thread_id":"thread-a","resolved":true}"#
    )
    respond("ListReviewThreads", threads(resolved: true))
    #expect(await panel.setThreadResolution(true, thread: "thread-a"))
    #expect(panel.resolutionAction("thread-a") == .reopen)
    respond(
      "SubmitReviewVerdict",
      #"{"object":"session.github.pr_review","pr_url":"\#(url)","review":{"id":"approved","state":"APPROVED","body":"","commit_oid":"abc"}}"#
    )
    #expect(await panel.submitImmediateReview(.approve, on: url, head: "abc", body: ""))
  }

}
