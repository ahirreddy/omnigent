import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores
@testable import OmnigentUIComponents

extension PullRequestPanelTests {
  @Test func workspaceBaseChoicesRequireAnAvailableOwnedCheckout() async throws {
    let server = AppServer()
    server.route(
      "/v1/info",
      .json(#"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#))
    server.route("/v1/sessions/conv_a/pull-requests", .json(#"{"data":[],"synced":true}"#))
    let path = "/v1/sessions/conv_a/resources/github"
    let offered =
      #"{"available":true,"provider":"github","capabilities":{"base_remote_selection":true},"workspace_base_remotes":[{"name":"origin","repository":"example/fork","selected":false},{"name":"upstream","repository":"example/app","selected":true}]}"#
    server.route(path, .json(offered))
    let connection = try await signedInStore(server)
    let panel = try #require(connection.makePanelStore("conv_a"))
    await panel.reloadPullRequests()
    #expect(
      PullRequestPanelSlots.extras(panel, canEdit: true).baseRemotes.map(\.id) == [
        "origin", "upstream",
      ])
    #expect(PullRequestPanelSlots.extras(panel, canEdit: false).baseRemotes.isEmpty)
    #expect(
      PullRequestPanelSlots.extras(panel, canEdit: true, sandbox: .asleep).baseRemotes.isEmpty)
    let origin = try #require(panel.workspaceBaseRemotes.first)
    let applied = offered.replacingOccurrences(of: #""selected":true"#, with: #""selected":false"#)
      .replacingOccurrences(
        of: #"example/fork","selected":false"#, with: #"example/fork","selected":true"#)
    server.route(path + "/preferences", method: "POST", .json(applied))
    await panel.setBaseRemote(origin)
    #expect(panel.editError == nil)
    #expect(
      try server.posted(path + "/preferences").first as? [String: String] == ["remote": "origin"])
    server.route(path, .json(applied))
    await panel.reloadPullRequests()
    #expect(panel.workspaceBaseRemotes.filter(\.selected).map(\.name) == ["origin"])
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "another") }
    #expect(panel.workspaceBaseRemotes.isEmpty)
    await panel.setBaseRemote(origin)
    #expect(server.requests("POST", path + "/preferences").count == 1)
  }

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
    let choices = BranchPullRequestMenuCommand(panel)
    #expect(
      choices?.entries.map(\.target) == [
        .pullRequestCommand(first), .pullRequestCommand(second), .pullRequestCommand("none"),
      ])
    choices?.perform(second)
    #expect(panel.displayedPullRequests.value?.pullRequests.map(\.url) == [second, first])
    panel.listOrder = .diff
    #expect(panel.displayedPullRequests.value?.pullRequests.map(\.url) == [first, second])
    panel.chooseBranchPullRequest(nil)
    #expect(
      panel.declinedBranchCandidates
        && panel.displayedPullRequests.value?.pullRequests.map(\.url) == [first])
    choices?.perform(first)
    #expect(panel.declinedBranchCandidates)
    BranchPullRequestMenuCommand(panel)?.perform("again")
    #expect(!panel.declinedBranchCandidates && panel.chosenBranchPullRequest == nil)
  }

}

extension PullRequestPanelTests {
  @Test func markdownCompletionsRemainBoundToTheOpenPullRequest() async throws {
    let server = AppServer()
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    let url = "https://example.org/o/r/pull/7"
    servePendingReview(
      on: server,
      detail:
        #"{"available":true,"provider":"github","auth":{"authenticated":true},"pr":{"url":"\#(url)","number":7,"title":"Notes","head_sha":"abc","state":"OPEN"}}"#
    )
    server.route(
      prefix + "GetCapabilities", method: "POST",
      .json(
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","SearchCompletions"]}"#
      ))
    server.route(
      prefix + "SearchCompletions", method: "POST",
      .json(
        #"{"payload":{"kind":"reference","pull_requests":[{"url":"\#(url)","number":7,"title":"Notes","state":"OPEN"}]}}"#
      ))
    let connection = try await signedInStore(server)
    let panel = try #require(connection.makePanelStore("conv_a"))
    await panel.showPullRequest(url)
    let search = try #require(PullRequestPanelSlots.extras(panel, canEdit: true).markdownSearch)
    #expect(await search.search(true, "note").map(\.insert) == ["#7"])
    #expect(PullRequestPanelSlots.extras(panel, canEdit: false).markdownSearch == nil)
    panel.showPullRequestList()
    #expect(await search.search(true, "note").isEmpty)
    #expect(server.requests("POST", prefix + "SearchCompletions").count == 1)
  }
}

extension PullRequestPanelTests {
  @Test func editorTokenHonorsMarkdownAndSpacing() throws {
    for example in [
      "reader@example", "see `@reader", "    #12", "@-reader", "[notes](#12", "#12/34",
    ] {
      #expect(PullRequestCompletionToken.read(example, caret: example.endIndex) == nil)
    }
    let text = "🌿 See #12 now"
    let middle = try #require(text.firstIndex(of: "2"))
    #expect(PullRequestCompletionToken.read(text, caret: middle) == nil)
    let token = try #require(
      PullRequestCompletionToken.read(text, caret: text.index(after: middle)))
    #expect(token.references && token.query == "12")
    let edit = token.inserting("#123", in: text)
    #expect(edit.text == "🌿 See #123 now" && edit.text[edit.caret...] == "now")
    let mention = "Review @org/te"
    let team = try #require(PullRequestCompletionToken.read(mention, caret: mention.endIndex))
    #expect(!team.references && team.query == "org/te")
    #expect(team.inserting("@org/team", in: mention).text == "Review @org/team ")
  }
}
