import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

extension PullRequestPanelTests {
  @Test func discoveringAWorkspaceBranchKeepsUserChoicesAndProviderSearchScoped() async throws {
    let server = AppServer()
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    let first = "https://example.org/o/r/pull/7"
    let second = "https://example.org/o/r/pull/8"
    let info =
      #"{"available":true,"provider":"github","branch":"topic","repo":{"name_with_owner":"o/r"},"auth":{"authenticated":true},"pr":{"number":7,"url":"\#(first)","title":"First","state":"OPEN","head_sha":"abc"}}"#
    servePendingReview(on: server, detail: info)
    func answer(_ method: String, _ payload: String) {
      server.route(prefix + method, method: "POST", .json("{\"payload\":\(payload)}"))
    }
    let methods = [
      "GetPullRequest", "ListPullRequestFiles", "GetPullRequestDiff", "ListPullRequestCommits",
      "ListReviewThreads", "ListReviewThreadComments", "ListBranchPullRequests",
      "GetPullRequestListStats", "LookupPullRequest", "SearchReviewers",
    ]
    let grants = try #require(String(data: JSONEncoder().encode(methods), encoding: .utf8))
    server.route(prefix + "GetCapabilities", method: "POST", .json("{\"capabilities\":\(grants)}"))
    server.route(
      "/v1/sessions/conv_a/pull-requests",
      .json(
        #"{"object":"list","data":[{"url":"\#(first)","host":"example.org","repository":"o/r","number":7,"relationship":"attached","state":"OPEN"}],"synced":true}"#
      ))
    let rows =
      #"[{"url":"\#(first)","number":7,"title":"First","state":"OPEN","is_draft":false},{"url":"\#(second)","number":8,"title":"Second","state":"CLOSED","is_draft":false}]"#
    answer("ListBranchPullRequests", #"{"object":"list","data":\#(rows),"has_more":false}"#)
    answer(
      "GetPullRequestListStats",
      #"{"object":"list","data":[{"url":"\#(first)","additions":14,"deletions":3,"changed_files":2,"updated_at":"2026-01-15T09:00:00Z"}]}"#
    )
    let connection = try await signedInStore(server)
    let panel = try #require(connection.makePanelStore("conv_a"))
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "reader") }
    await panel.reloadPullRequests()
    checkBranchChoice(panel, first: first, second: second)
    answer(
      "LookupPullRequest",
      #"{"object":"session.github.pull_request_lookup","url":"\#(second)","number":8,"title":"Second","state":"CLOSED"}"#
    )
    #expect(try await panel.findPullRequest(second).number == 8)
    await panel.showPullRequest(first)
    answer(
      "SearchReviewers",
      #"{"object":"list","data":[{"login":"reviewers","name":"Core reviewers","kind":"team"}],"has_more":false}"#
    )
    await panel.searchReviewers("core")
    #expect(panel.availableReviewerChoices.value?.candidates.first?.login == "reviewers")
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "other") }
    #expect(panel.listStats.isEmpty && panel.branchCandidates == .idle)
    #expect(panel.availableReviewerChoices.value?.candidates.isEmpty != false)
  }
  private func checkBranchChoice(_ panel: SessionPanelStore, first: String, second: String) {
    #expect(panel.branchCandidates.value?.candidates.map(\.number) == [7, 8])
    #expect(panel.chosenBranchPullRequest == nil && panel.listStats[first]?.additions == 14)
    panel.chooseBranchPullRequest(second)
    #expect(panel.displayedPullRequests.value?.pullRequests.map(\.url) == [second, first])
    panel.listOrder = .diff
    #expect(panel.displayedPullRequests.value?.pullRequests.map(\.url) == [first, second])
    panel.chooseBranchPullRequest(nil)
    #expect(
      panel.declinedBranchCandidates
        && panel.displayedPullRequests.value?.pullRequests.map(\.url) == [first])
    panel.forgetBranchChoice()
    #expect(!panel.declinedBranchCandidates && panel.chosenBranchPullRequest == nil)
  }

}
