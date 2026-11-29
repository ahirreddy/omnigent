import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

extension PullRequestPanelTests {
  @Test func stackDiffFollowsOnlyTheCurrentVerifiedParentAndRevision() async throws {
    let fixture = StackDiffExample()
    let server = fixture.server
    configureStackDiff(fixture)
    let connection = try await signedInStore(server)
    let original = try #require(connection.makePanelStore("conv_a"))
    let suite = "StackDiff-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let panel = SessionPanelStore(sessionID: "conv_a", core: original.core, preferences: defaults)
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "reader") }
    await panel.showPullRequest(fixture.url)
    await panel.refreshPullRequestStack()
    let basis = try #require(panel.stackDiffBasis)
    #expect(basis.parentHead == fixture.parent && panel.desiredStackDiff == nil)
    panel.automaticStackDiff = { true }
    #expect(panel.desiredStackDiff == basis)
    panel.automaticStackDiff = { false }
    let menu = StackDiffMenuCommand(panel: panel, basis: basis, selected: .automatic)
    #expect(
      menu.entries.map(\.target) == [.pullRequestCommand("previous"), .pullRequestCommand("all")])
    menu.perform("previous")
    await panel.loadStackDiff()
    #expect(!panel.isReviewing && panel.listedFiles.map(\.path) == ["only.swift"])
    #expect(panel.activeStackPatch?.value?.files.first?.path == "only.swift")
    let body = try #require(
      server.requests("POST", fixture.prefix + "ComparePullRequestRange").last?.body)
    let posted = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
    #expect(
      posted == ["pr_url": fixture.url, "head_sha": fixture.head, "from_sha": fixture.parent])
    fixture.stack(parentSha: fixture.nextParent)
    await panel.refreshPullRequestStack()
    #expect(panel.staleStackDiff && panel.listedFiles.isEmpty)
    await panel.loadStackDiff()
    #expect(server.requests("POST", fixture.prefix + "ComparePullRequestRange").count == 1)
    await panel.loadStackDiff(reload: true)
    #expect(!panel.staleStackDiff && panel.listedFiles.map(\.path) == ["only.swift"])
    fixture.stack(parentSha: fixture.nextParent, state: "CLOSED")
    await panel.refreshPullRequestStack()
    #expect(panel.activeStackPatch == nil && panel.isReviewing)
    #expect(panel.stackDiffNotice?.contains("closed") == true)
    fixture.stack(parentSha: fixture.nextParent, partial: true)
    await panel.refreshPullRequestStack()
    #expect(panel.stackDiffBasis == nil)
    menu.perform("all")
    #expect(panel.stackDiffChoice == .previous)
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "other") }
    #expect(panel.stackDiffChoice == .automatic && panel.stackDiffBasis == nil)
  }
  private func configureStackDiff(_ fixture: StackDiffExample) {
    let detail =
      #"{"available":true,"provider":"github","auth":{"authenticated":true},"repo":{"name_with_owner":"o/r"},"pr":{"url":"\#(fixture.url)","number":7,"title":"Second","state":"OPEN","head_sha":"\#(fixture.head)","base_sha":"\#(fixture.base)","base_ref":"main"}}"#
    servePendingReview(on: fixture.server, detail: detail)
    fixture.server.route(
      fixture.prefix + "GetCapabilities", method: "POST",
      .json(
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","GetPullRequestNativeStack","ComparePullRequestRange"]}"#
      ))
    fixture.stack(parentSha: fixture.parent)
    let patch =
      #"{"payload":{"object":"session.github.pr_diff","patch":"diff --git a/only.swift b/only.swift\n--- a/only.swift\n+++ b/only.swift\n@@ -1 +1 @@\n-before\n+after\n"}}"#
    fixture.server.route(fixture.prefix + "ComparePullRequestRange", method: "POST", .json(patch))
  }
}

private struct StackDiffExample {
  let server = AppServer()
  let url = "https://example.org/o/r/pull/7"
  let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
  let head = String(repeating: "a", count: 40)
  let base = String(repeating: "b", count: 40)
  let parent = String(repeating: "c", count: 40)
  let nextParent = String(repeating: "d", count: 40)
  func stack(parentSha: String, state: String = "OPEN", partial: Bool = false) {
    let rows =
      #"{"position":1,"pullRequest":{"url":"https://example.org/o/r/pull/6","number":6,"state":"\#(state)","title":"First","is_draft":false,"head_ref":"first","head_sha":"\#(parentSha)","head_repository":"o/r"}},{"position":2,"pullRequest":{"url":"\#(url)","number":7,"title":"Second","state":"OPEN","is_draft":false,"head_sha":"\#(head)"}}"#
    server.route(
      prefix + "GetPullRequestNativeStack", method: "POST",
      .json(
        #"{"payload":{"object":"pull_request_native_stack","supported":true,"native_stack":{"stack":{"size":2,"entries":{"hasNextPage":\#(partial),"nodes":[\#(rows)]}}}}}"#
      ))
  }
}
