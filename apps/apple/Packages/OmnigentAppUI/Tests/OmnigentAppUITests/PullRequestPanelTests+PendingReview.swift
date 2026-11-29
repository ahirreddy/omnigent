import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport

@testable import OmnigentAppUI

extension PullRequestPanelTests {
  func servePendingReview(on server: AppServer, detail: String) {
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    server.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true,"features":{"workspace_sidebar_v2":true,"pull_requests_v2":true,"workspace_api_server_access":true}}"#
      ))
    server.route(
      prefix + "GetCapabilities", method: "POST",
      .json(
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","GetPendingReview","SubmitPendingReview","DiscardPendingReview"]}"#
      ))
    server.route(prefix + "GetPullRequest", method: "POST", .json("{\"payload\":\(detail)}"))
    server.route(
      prefix + "GetPendingReview", method: "POST",
      .json(
        #"{"payload":{"object":"session.github.pr_pending_review","head_sha":"abc","review":{"id":"review-a","body":"","commit_oid":"abc","comment_count":4,"read_count":0},"threads":[],"unplaced":[],"complete":false}}"#
      ))
  }
}
