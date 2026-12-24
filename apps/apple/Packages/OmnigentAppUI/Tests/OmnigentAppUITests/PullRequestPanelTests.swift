import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTerminalStores
import OmnigentTestSupport
import OmnigentViewTesting
import OmnigentViewTextReading
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores
@testable import OmnigentUIComponents

private let pullRequestURL = "https://github.com/o/r/pull/7"
private let githubPath = "/v1/sessions/conv_a/resources/github"
private let githubInfo = #"""
  {"object":"session.github.info","available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},
   "auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true},
   "selected_pr_url":"https://github.com/o/r/pull/7","tracking_available":true,
   "prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r",
           "number":7,"relationship":"created","state":"OPEN"}],
   "pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7",
         "head_sha":"abc","checks":{"failing":1,"total":1},"labels":[],"merge_state_status":"CLEAN"}}
  """#
private let githubDiff = #"""
  {"object":"session.github.pr_diff","patch":"diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-old\n+new\n"}
  """#
private let githubChanges = #"""
  {"object":"list","data":[{"path":"a.txt","name":"a.txt","status":"modified","lines_added":1,
   "lines_removed":1}],"has_more":false}
  """#

/// The Pull Requests tab: choices read from the host and each edit going out.
@MainActor
@Suite("Pull request panel", .serialized, .timeLimit(.minutes(1)))
struct PullRequestPanelTests {
  private func server() -> AppServer {
    let server = AppServer()
    server.route(
      "/v1/info",
      .json(#"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#))
    server.route(
      "/v1/sessions/conv_a/pull-requests",
      .json(#"{"object":"list","data":[],"has_more":false,"synced":true}"#))
    server.route(githubPath, .json(githubInfo))
    server.route("\(githubPath)/prs", method: "POST", .json(githubInfo))
    server.route("\(githubPath)/diff", .json(githubDiff))
    server.route("\(githubPath)/changes", .json(githubChanges))
    server.route(
      "\(githubPath)/labels", method: "GET",
      .json(#"{"data":[{"name":"bug","color":"d73a4a"}],"has_more":false}"#))
    server.route(
      "\(githubPath)/labels", method: "POST",
      .json(#"{"labels":[{"name":"bug","color":"d73a4a"}]}"#))
    server.route(
      "\(githubPath)/reviewers", method: "GET",
      .json(
        #"{"data":[{"login":"ann","kind":"user","name":"Ann"},{"login":"core","kind":"team"}]}"#))
    server.route(
      "\(githubPath)/reviewers", method: "POST",
      .json(#"{"reviewers":[{"login":"ann","kind":"user","state":"PENDING"}]}"#))
    server.route(
      "\(githubPath)/merge-options",
      .json(#"{"methods":["squash","merge"],"default":"merge"}"#))
    server.route("\(githubPath)/merge", method: "POST", .json("{}"))
    server.route(
      "\(githubPath)/comments", method: "POST",
      .json(#"{"comment":{"author":"me","body":"hi","url":"c"}}"#))
    return server
  }

  private func panel(_ server: AppServer) async throws -> SessionPanelStore {
    let connection = try await signedInStore(server)
    return try #require(connection.makePanelStore("conv_a"))
  }

  @Test func hostLifecycleAndStack() async throws {
    try await checkLifecycle(server: server(), url: pullRequestURL, info: githubInfo)
  }

  private func servePendingReview(
    on server: AppServer, detail: String, queueMethods: Bool = false
  ) {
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

  private func checkLifecycle(server: AppServer, url: String, info: String) async throws {
    servePendingReview(on: server, detail: info)
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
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
    let applied = info.replacingOccurrences(
      of: #""head_sha":"abc""#, with: #""is_draft":true,"head_sha":"abc""#)
    server.route(prefix + "GetPullRequest", method: "POST", .json("{\"payload\":\(applied)}"))
    await panel.reloadDetail()
    #expect(!panel.hasUnconfirmedPullRequestWrite)
    #expect(panel.offeredLifecycleChanges == [.markReady, .close])
  }

  @Test(
    "The host review control shows its authoritative total even when only some drafts were read")
  func pendingReviewCount() async throws {
    let server = server()
    servePendingReview(on: server, detail: githubInfo)
    let panel = try await panel(server)
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "viewer") }
    await panel.showPullRequest(pullRequestURL)
    let control = try #require(PullRequestPanelSlots.extras(panel, canEdit: true).pendingReview)
    let shown = OffscreenWindow(control, width: 350, height: 100)
    defer { shown.close() }
    #expect(try shown.shows("Finish review · 4"))
    let review = try #require(panel.pendingReview.value?.review)
    #expect(panel.canSubmitReview(review, event: .comment, body: ""))
    #expect(!panel.canSubmitReview(review, event: .requestChanges, body: ""))
  }

  @Test("Unlink, Turn Off Auto-Merge and dismissing a failed edit reach the panel")
  func smallerEdits() async throws {
    let server = server()
    // The server unlinks a PR it stores, host or not.
    server.route(
      "/v1/sessions/conv_a/pull-requests", method: "DELETE",
      .json(#"{"detail":"refused"}"#, status: 422))
    server.route("\(githubPath)/disable-auto-merge", method: "POST", .json("{}"))
    let panel = try await panel(server)
    let actions = PullRequestPanelSlots.extras(panel, canEdit: true).actions
    actions.unlink?(pullRequestURL)
    try await eventually("the refused unlink") { panel.editError != nil }
    actions.dismissError?()
    #expect(panel.editError == nil)

    actions.select?(pullRequestURL)
    try await eventually("the detail") { panel.openPullRequest != nil }
    actions.disableAutoMerge?()
    try await eventually("the auto-merge edit") {
      !server.requests("POST", "\(githubPath)/disable-auto-merge").isEmpty
    }
  }

  @Test("The tab watches its pull requests for every viewer, until it goes away")
  func watches() async throws {
    let panel = try await panel(server())
    let watch = try #require(PullRequestPanelSlots.extras(panel, canEdit: false).actions.watch)
    let watching = Task { await watch(false) }
    try await eventually("the watch") { panel.watchers[.panel] == 1 }
    watching.cancel()
    try await eventually("the end of the watch") { panel.watchers.isEmpty }
  }

  @Test("Opening a pull request shows its files, and the list and Refresh read again")
  func openAndRefresh() async throws {
    let server = server()
    let panel = try await panel(server)
    let actions = PullRequestPanelSlots.extras(panel, canEdit: true).actions
    actions.select?(pullRequestURL)
    try await eventually("the detail") { panel.files.value != nil }
    let changes = try #require(PullRequestPanelSlots.extras(panel, canEdit: true).changes)
    let shown = OffscreenWindow(changes(nil, .init()), width: 600, height: 400)
    defer { shown.close() }
    #expect(try shown.shownText().contains { $0.contains("a.txt") })

    let before = server.requests("GET", githubPath).count
    actions.refresh?()
    try await eventually("the reload") { server.requests("GET", githubPath).count > before }
    actions.showList?()
    #expect(panel.openPullRequest == nil)
    #expect(PullRequestPanelSlots.extras(panel, canEdit: true).changes == nil)
  }

  @Test("Changes say when they can't load, are unavailable, or there are none")
  func changesStates() async throws {
    let server = server()
    server.route(
      "\(githubPath)/diff", .json(#"{"detail":"The host could not read the diff"}"#, status: 500))
    let panel = try await panel(server)
    await panel.showPullRequest(pullRequestURL)
    var view = try #require(PullRequestPanelSlots.extras(panel, canEdit: true).changes)
    var shown = OffscreenWindow(view(nil, .init()), width: 600, height: 400)
    #expect(try shown.shows("The host could not read the diff"))
    shown.close()

    server.route(
      "\(githubPath)/diff",
      .json(
        #"{"object":"session.github.pr_diff","patch":"","unavailable_reason":"pr_outside_workspace"}"#
      ))
    await panel.reloadDetail()
    view = try #require(PullRequestPanelSlots.extras(panel, canEdit: true).changes)
    shown = OffscreenWindow(view(nil, .init()), width: 600, height: 400)
    #expect(try shown.shownText().contains { $0.contains("outside this workspace") })
    shown.close()

    server.route("\(githubPath)/diff", .json(#"{"object":"session.github.pr_diff","patch":""}"#))
    server.route("\(githubPath)/changes", .json(#"{"object":"list","data":[],"has_more":false}"#))
    await panel.reloadDetail()
    view = try #require(PullRequestPanelSlots.extras(panel, canEdit: true).changes)
    shown = OffscreenWindow(view(nil, .init()), width: 600, height: 400)
    defer { shown.close() }
    #expect(try shown.shows("No changes vs base."))
  }

  @Test("Labels, reviewers and merge methods read as chips, the repository's default first")
  func choices() async throws {
    let panel = try await panel(server())
    await panel.showPullRequest(pullRequestURL)
    let actions = PullRequestPanelSlots.extras(panel, canEdit: true).actions
    actions.loadLabels?()
    actions.loadReviewers?()
    actions.loadMergeMethods?()
    try await eventually("the choices") {
      panel.repositoryLabels.value != nil && panel.reviewCandidates.value != nil
        && panel.mergeOptions.value != nil
    }
    let extras = PullRequestPanelSlots.extras(panel, canEdit: true)
    guard case .loaded(let labels) = extras.labelChoices,
      case .loaded(let reviewers) = extras.reviewerChoices,
      case .loaded(let methods) = extras.mergeMethods
    else {
      Issue.record("all three choices are read")
      return
    }
    #expect(labels.map(\.title) == ["bug"])
    #expect(reviewers.map(\.title) == ["ann", "core"])
    #expect(reviewers.map(\.detail) == ["Ann", nil])
    #expect(reviewers.map(\.systemImage) == ["person", "person.2"])
    #expect(methods.map(\.id) == ["merge", "squash"])
  }

  @Test("Each edit goes to the host, and a read-only viewer has none of them")
  func edits() async throws {
    let server = server()
    let panel = try await panel(server)
    await panel.showPullRequest(pullRequestURL)
    let actions = PullRequestPanelSlots.extras(panel, canEdit: true).actions
    actions.setLabel?("bug", true)
    try await eventually("the label") {
      !server.requests("POST", "\(githubPath)/labels").isEmpty
    }
    actions.setReviewer?("no such reviewer", true)
    actions.setReviewer?(PullRequestDetailAdapter.reviewerID(login: "ann", kind: .user), true)
    try await eventually("the reviewer") {
      !server.requests("POST", "\(githubPath)/reviewers").isEmpty
    }
    #expect(server.requests("POST", "\(githubPath)/reviewers").count == 1)

    final class Finished { var results: [Bool] = [] }
    let finished = Finished()
    actions.comment?("hi") { finished.results.append($0) }
    try await eventually("the comment") { finished.results == [true] }
    actions.merge?("no such method")
    actions.merge?("squash")
    try await eventually("the merge") {
      !server.requests("POST", "\(githubPath)/merge").isEmpty
    }
    #expect(server.requests("POST", "\(githubPath)/merge").count == 1)
    actions.link?(pullRequestURL) { finished.results.append($0) }
    try await eventually("the link") { finished.results.count == 2 }

    let readOnly = PullRequestPanelSlots.extras(panel, canEdit: false).actions
    #expect(readOnly.merge == nil)
    #expect(readOnly.comment == nil)
    #expect(readOnly.select != nil)
  }
}

/// The right panel's menus and tabs, and turning decisions from the core into cards.
@MainActor
@Suite("Workspace panel slots", .serialized, .timeLimit(.minutes(1)))
struct WorkspacePanelSlotsWiringTests {
  private func routes(_ opened: OpenedItems) -> ConversationTabRoutes {
    var routes = ConversationTabRoutes(
      openHarness: { opened.items.append("harness") },
      openTerminal: { opened.items.append("terminal \($0)") },
      openSideChat: { _, _ in },
      openSession: { _ in })
    routes.newTerminal = { opened.items.append("new \($0 ?? "")") }
    routes.openBrowser = { opened.items.append("browser") }
    return routes
  }

  private func shell(_ id: String) -> TerminalRow {
    TerminalRow(
      terminal: TerminalResource(
        id: id, sessionId: "conv_a", terminalName: "zsh", sessionKey: "1", running: true,
        environment: nil, directAttachUrl: nil, isAgentTerminal: false, displayLabel: "zsh 1"),
      status: .idle)
  }

  @Test("Open New lists the agent's terminal, its shells, running shells and the browser")
  func openNewMenu() async throws {
    let session = try await signedInSession(threeSessionServer())
    session.open("conv_a")
    let terminals = try #require(session.terminalStores["conv_a"])
    let row = shell("terminal_a")
    terminals.terminals.apply(terminals: [row], harness: .ready(terminal: row.terminal))
    let opened = OpenedItems()
    var slots = WorkspacePanelSlots(
      workspace: nil, panel: nil, terminals: terminals, tabRoutes: routes(opened),
      terminalNames: .names(["zsh"]), permissionLevel: 4, composer: nil)
    slots.newSideChat = { opened.items.append("side chat") }
    let openNew = try #require(slots.slots.openNew)
    let menu = openNew()
    #expect(menu.map(\.id) == ["chat", "new", "running", "browser"])
    for item in menu.flatMap(\.items) { item.action() }
    #expect(
      opened.items == [
        "side chat", "harness", "new zsh", "terminal terminal_a", "browser",
      ])
  }

  @Test("Selecting and closing a panel tab act on the document it names")
  func documentTabs() async throws {
    let workspace = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await workspace.open(.file(path: "README.md", line: nil))
    await workspace.open(.diff(path: "src/lib.rs"))
    let documents = WorkspacePanelSlots.documents(workspace, actions: .none)
    documents.select("nothing")
    documents.select("file:README.md")
    try await eventually("the selection") { workspace.document?.tabID == "file:README.md" }
    documents.close("nothing")
    #expect(workspace.openDocuments.count == 2)
    documents.close("diff:src/lib.rs")
    try await eventually("the close") { workspace.openDocuments.count == 1 }
  }

  @Test("A README preview renders through the transcript's Markdown")
  func markdownPreview() async throws {
    let workspace = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await workspace.open(.file(path: "README.md", line: nil))
    let documents = WorkspacePanelSlots.documents(workspace, actions: .none)
    let screen = OffscreenWindow(documents.content, width: 700, height: 500)
    defer { screen.close() }
    try await pause(screen, .milliseconds(100))
    #expect(try !screen.shownText().isEmpty)
  }
}

/// What a panel's menu opened, in order.
@MainActor
private final class OpenedItems {
  var items: [String] = []
}

// MARK: - Discovery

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

// MARK: - Images

extension PullRequestPanelTests {
  private func envelope(_ flags: UInt8, _ json: String) throws -> Data {
    let bytes = Data(json.utf8)
    let size = try #require(UInt8(exactly: bytes.count))
    return Data([flags, 0, 0, 0, size]) + bytes
  }

  private func imageResponse() throws -> (Data, HttpResponse) {
    let base64 =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    let pixel = try #require(Data(base64Encoded: base64))
    let response =
      try envelope(
        0, #"{"metadata":{"contentType":"image/png","size":"\#(pixel.count)"},"data":"\#(base64)"}"#
      ) + envelope(2, "{}")
    return (
      pixel,
      HttpResponse(
        status: 200, headers: [HttpHeader(name: "Content-Type", value: "application/connect+json")],
        body: response)
    )
  }

  @Test(
    "The PR description reads private images through its owner and discards an in-flight read after switching identity"
  )
  func protectedDescriptionImage() async throws {
    let server = AppServer()
    let url = "https://github.com/o/r/pull/7"
    let image = "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"
    let detail =
      #"{"available":true,"auth":{"authenticated":true},"pr":{"number":7,"title":"Fixture","state":"OPEN","url":"\#(url)","body":"![Chart](\#(image))"}}"#
    servePendingReview(on: server, detail: detail)
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    let path = prefix + "ReadPullRequestImage"
    server.route(
      prefix + "GetCapabilities", method: "POST",
      .json(
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","ReadPullRequestImage"]}"#
      ))
    let (pixel, response) = try imageResponse()
    server.route(path, method: "POST", response)
    let connection = try await signedInStore(server)
    let panel = try #require(connection.makePanelStore("conv_a"))
    let owner = PullRequestViewedScope(server: "https://example.org", user: "owner")
    panel.viewedScope = { owner }
    await panel.showPullRequest(url)
    let scope = try #require(panel.imageScope(for: url))
    #expect(scope == owner)
    #expect(try await panel.readPullRequestImage(image, on: url, scope: scope) == pixel)
    let extras = PullRequestPanelSlots.extras(panel, canEdit: false)
    let screen = OffscreenWindow(
      PullRequestsPanel(state: .loading, extras: extras, open: nil, refresh: nil).makeView(),
      width: 700,
      height: 850)
    defer { screen.close() }
    try await eventually("the PR description's image request") {
      server.requests("POST", path).count == 2
    }
    let gate = server.hold(path, method: "POST")
    defer { gate.release() }
    let pending = Task { try await panel.readPullRequestImage(image, on: url, scope: scope) }
    try await eventually("the pending image read") { gate.arrivals == 1 }
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "viewer") }
    gate.release()
    await #expect(throws: CancellationError.self) { try await pending.value }
    await #expect(throws: CoreError.self) {
      try await panel.readPullRequestImage(image, on: url, scope: scope)
    }
    #expect(server.requests("POST", path).count == 3)
    panel.hostPullRequestMethods = .loaded([])
    #expect(panel.imageScope(for: url) == nil)
    #expect(PullRequestPanelSlots.extras(panel, canEdit: true).imageReader != nil)
  }
}
