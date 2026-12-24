import AppKit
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

@MainActor private final class DocumentPanel: NativeSlot {
  private let tab = NativeValue.local(InspectorTab.files)
  private let changes = NativeObservation()
  init(workspace: WorkspaceBrowserModel, composer: ComposerStore?) {
    super.init(frame: .zero)
    let slots = WorkspacePanelSlots(
      workspace: workspace, panel: nil, terminals: nil, tabRoutes: nil,
      terminalNames: .names([]), permissionLevel: 4, composer: composer)
    changes.observe { [weak self] in
      guard let self else { return }
      let panel = WorkspaceInspector(
        state: ConversationViewState(header: .init(id: "conv", title: "")),
        actions: ConversationActions(), slots: slots.slots, tab: tab)
      var ctx = NativeViewContext()
      ctx.presentationAnchor = self
      if let content { panel.update(content, in: ctx) } else { content = panel.makeView(in: ctx) }
    }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

@MainActor @Suite("Workspace panel", .serialized, .timeLimit(.minutes(1)))
struct WorkspacePanelTests {
  init() {
    SystemSideEffects.install()
    SystemSideEffects.reset()
    UserDefaults.standard.removeObject(forKey: "workspace.fileViewMode")
    UserDefaults.standard.removeObject(forKey: "workspace.showsComments")
  }

  @Test func documentTabsContextMenuAndAsk() async throws {
    let store = try await ConversationFixtures.store()
    let workspace = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await workspace.open(.file(path: "src/main.rs", line: nil))
    await workspace.open(.diff(path: "src/lib.rs"))
    let screen = OffscreenWindow(
      DocumentPanel(workspace: workspace, composer: store.composer), width: 760, height: 520)
    defer { screen.close() }
    func tap(_ id: String, until desc: String, _ cond: () -> Bool) async throws {
      await pause(screen)
      try screen.click(center(of: id, in: screen))
      await eventually(desc, cond)
    }
    await pause(screen)
    #expect(workspace.document?.tabID == "diff:src/lib.rs")
    let fileID = "inspector-document-file:src/main.rs"
    try await tap(fileID, until: "file tab") { workspace.document?.tabID == "file:src/main.rs" }
    try await tap("inspector-close-document-diff:src/lib.rs", until: "diff close") {
      workspace.openDocuments.count == 1
    }
    try await tap("inspector-tab-files", until: "panel shown") { workspace.document == nil }
    let showsFiles = try screen.shows("Files")
    #expect(workspace.openDocuments.map(\.tabID) == ["file:src/main.rs"] && showsFiles)
    await workspace.open(.diff(path: "src/lib.rs"))
    func choose(_ title: String, until desc: String, _ cond: () -> Bool) async throws {
      await pause(screen)
      let menu = try #require(try screen.contextMenu(at: try center(of: fileID, in: screen)))
      try screen.choose(title, in: menu)
      await eventually(desc, cond)
    }
    try await choose("Close Other Tabs", until: "kept") {
      workspace.openDocuments.count == 1 && workspace.document?.path == "src/main.rs"
    }
    try await choose("Close All Tabs", until: "all closed") {
      workspace.openDocuments.isEmpty && workspace.document == nil
    }
    await workspace.open(.file(path: "src/main.rs", line: nil))
    await pause(screen)
    let linePoint = try center(of: "workspace.code.line.1", in: screen)
    let event = try #require(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: screen.host.convert(linePoint, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: screen.window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    let lineMenu = try #require(
      screen.drawnViews.reversed().lazy.compactMap { view -> NSMenu? in
        guard view.convert(view.bounds, to: screen.host).contains(linePoint),
          let cand = view.menu(for: event), menuTitles(cand).contains("Ask About This")
        else { return nil }
        return cand
      }.first)
    try screen.choose("Ask About This", in: lineMenu)
    #expect(store.composer.quotes.map(\.text) == ["fn main() {"])
    #expect(store.composer.mentions == ["src/main.rs:1-1"])
  }

  @Test func bulkEditsSlotsOpenNewMarkdownAndExport() async throws {
    let source = SampleWorkspaceDataSource()
    let workspace = WorkspaceBrowserModel(source: source)
    let paths = [WorkspaceSamples.mainFile.path, WorkspaceSamples.libFile.path]
    for path in paths {
      await workspace.open(.file(path: path, line: nil))
      let editor = try #require(workspace.editors[path])
      editor.autosaveDelay = nil
      editor.text += "\nEdited"
    }
    let keep = WorkspaceDocument.diff(path: WorkspaceSamples.mainDiff.path)
    await workspace.open(keep)
    await workspace.closeDocuments(except: keep.tabID)
    #expect(workspace.pendingClose != nil && workspace.openDocuments.count == 3)
    workspace.pendingClose = nil
    source.failures["#save"] = WorkspaceFailure(.forbidden, message: "Read only")
    await workspace.closeDocuments(except: keep.tabID)
    await workspace.finishPendingClose(saving: true)
    #expect(workspace.openDocuments.count == 3 && Set(workspace.unsavedPaths) == Set(paths))
    await workspace.closeDocuments(except: keep.tabID)
    await workspace.finishPendingClose(saving: false)
    #expect(workspace.openDocuments == [keep] && workspace.document == keep)
    #expect(workspace.unsavedPaths.isEmpty)
    let session = try await signedInSession(threeSessionServer())
    session.open("conv_a")
    let terms = try #require(session.terminalStores["conv_a"])
    let termRes = ConversationFixtures.terminal("terminal_a", label: "zsh 1")
    terms.terminals.apply(
      terminals: [TerminalRow(terminal: termRes, status: .idle)],
      harness: .ready(terminal: termRes))
    var opened: [String] = []
    var routes = ConversationTabRoutes(
      openHarness: { opened.append("harness") }, openTerminal: { opened.append("terminal \($0)") },
      openSideChat: { _, _ in }, openSession: { _ in })
    routes.newTerminal = { opened.append("new \($0 ?? "")") }
    routes.openBrowser = { opened.append("browser") }
    var slots = WorkspacePanelSlots(
      workspace: nil, panel: nil, terminals: terms, tabRoutes: routes,
      terminalNames: .names(["zsh"]), permissionLevel: 4, composer: nil)
    slots.newSideChat = { opened.append("side chat") }
    let openNew = try #require(slots.slots.openNew)
    let menu = openNew()
    for item in menu.flatMap(\.items) { item.action() }
    #expect(menu.map(\.id) == ["chat", "new", "running", "browser"])
    #expect(opened == ["side chat", "harness", "new zsh", "terminal terminal_a", "browser"])
    let docWS = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await docWS.open(.file(path: "README.md", line: nil))
    let docs = WorkspacePanelSlots.documents(docWS, actions: .none)
    docs.select("nothing")
    docs.close("nothing")
    let mdScreen = OffscreenWindow(docs.content, width: 700, height: 500)
    defer { mdScreen.close() }
    await pause(mdScreen, .milliseconds(100))
    let previewText = try mdScreen.shownText()
    docs.showPanel()
    #expect(!previewText.isEmpty && docWS.document == nil && docWS.openDocuments.count == 1)
    try withTempDir("WorkspaceFileExportTests") { dir in
      let export = WorkspaceFileExport(directory: dir)
      let bytes = Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF])
      let file = try export.write(WorkspaceFileContents(path: "docs/report.pdf", data: bytes))
      let readBytes = try Data(contentsOf: file)
      let first = try export.write(WorkspaceFileContents(path: "a.txt", data: Data("a".utf8)))
      let second = try export.write(WorkspaceFileContents(path: "a.txt", data: Data("b".utf8)))
      let secondText = try String(contentsOf: second, encoding: .utf8)
      #expect(file.lastPathComponent == "report.pdf" && readBytes == bytes && first != second)
      #expect(!FileManager.default.fileExists(atPath: first.path(percentEncoded: false)))
      #expect(secondText == "b" && WorkspaceFileExport.fileName(of: "src/main.rs") == "main.rs")
      #expect(WorkspaceFileExport.fileName(of: "") == "file")
      #expect(throws: WorkspaceFileExport.Failure.truncated(name: "big.bin")) {
        try export.write(WorkspaceFileContents(path: "big.bin", data: Data([1]), truncated: true))
      }
    }
  }
}

#if os(macOS)
  extension WorkspacePanelTests {
    @Test func workspaceDownloadSaveCancelFailureAndRemoteHost() async throws {
      defer { SystemSideEffects.reset() }
      try await withTempDir("WorkspaceDownload") { folder in
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picked = folder.appending(path: "picked.rs")
        SystemSideEffects.answer(panel: .OK, panelURL: picked)
        var reports: [String] = []
        let source = SampleWorkspaceDataSource()
        let path = WorkspaceSamples.mainFile.path
        await WorkspaceFileSaver.save(path, from: source) { reports.append($0) }
        let expected = try await source.download(path).data
        #expect(reports.isEmpty && SystemSideEffects.record.panelCount == 1)
        #expect(FileManager.default.contents(atPath: picked.path) == expected)
        SystemSideEffects.reset()
        let never = folder.appending(path: "never.rs")
        SystemSideEffects.answer(panel: .cancel, panelURL: never)
        let failing = SampleWorkspaceDataSource(
          failures: ["a/file": WorkspaceFailure(.unavailable, message: "")])
        await WorkspaceFileSaver.save("a/file", from: failing) { reports.append($0) }
        #expect(!FileManager.default.fileExists(atPath: never.path) && reports.isEmpty)
        await WorkspaceFileSaver.download("a/file", from: failing, to: never) { reports.append($0) }
        let remote = WorkspaceActionsAdapter.actions(
          WorkspaceBrowserModel(source: failing), mention: nil, report: { _ in })
        #expect(reports.count == 1)
        #expect(reports.first?.hasPrefix("file could not be downloaded") == true)
        #expect(!FileManager.default.fileExists(atPath: never.path))
        #expect(remote.download != nil && remote.reveal == nil)
      }
    }
  }
#endif

@MainActor @Suite("Pull request panel", .serialized, .timeLimit(.minutes(1)))
struct PullRequestPanelTests {
  private static let prURL = "https://github.com/o/r/pull/7"
  private static let ghPath = "/v1/sessions/conv_a/resources/github"
  private static let imgURL =
    "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"
  private static let wsPrefix =
    "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
  private static let ghInfo =
    #"{"object":"session.github.info","available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},"auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true},"selected_pr_url":"https://github.com/o/r/pull/7","tracking_available":true,"prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"relationship":"created","state":"OPEN"}],"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","body":"![Chart](https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc)","head_sha":"abc","checks":{"failing":1,"total":1},"labels":[],"merge_state_status":"CLEAN"}}"#

  private func prServer() -> AppServer {
    let srv = AppServer()
    let base = Self.ghPath
    srv.routeGet([
      "/v1/info": #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#,
      "/v1/sessions/conv_a/pull-requests":
        #"{"object":"list","data":[],"has_more":false,"synced":true}"#,
      base: Self.ghInfo,
      "\(base)/diff":
        #"{"object":"session.github.pr_diff","patch":"diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ a/a.txt\n@@ -1 +1 @@\n-old\n+new\n"}"#,
      "\(base)/changes":
        #"{"object":"list","data":[{"path":"a.txt","name":"a.txt","status":"modified","lines_added":1,"lines_removed":1}],"has_more":false}"#,
      "\(base)/merge-options": #"{"methods":["squash","merge"],"default":"merge"}"#,
      "\(base)/labels": #"{"data":[{"name":"bug","color":"d73a4a"}],"has_more":false}"#,
      "\(base)/reviewers":
        #"{"data":[{"login":"ann","kind":"user","name":"Ann"},{"login":"core","kind":"team"}]}"#,
    ])
    srv.routePost([
      "\(base)/prs": Self.ghInfo,
      "\(base)/labels": #"{"labels":[{"name":"bug","color":"d73a4a"}]}"#,
      "\(base)/reviewers": #"{"reviewers":[{"login":"ann","kind":"user","state":"PENDING"}]}"#,
      "\(base)/merge": "{}", "\(base)/disable-auto-merge": "{}",
      "\(base)/comments": #"{"comment":{"author":"me","body":"hi","url":"c"}}"#,
    ])
    srv.json("/v1/sessions/conv_a/pull-requests", "DELETE", #"{"detail":"refused"}"#, 422)
    return srv
  }
  private func v2Server() throws -> (AppServer, Data, String) {
    let srv = prServer()
    let pfx = Self.wsPrefix
    let caps =
      #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","GetPendingReview","SubmitPendingReview","DiscardPendingReview","SetPullRequestDraft","SetPullRequestState","GetPullRequestNativeStack","GetPullRequestStack","SearchCompletions","ReadPullRequestImage"]}"#
    srv.json(
      "/v1/info",
      #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true,"features":{"workspace_sidebar_v2":true,"pull_requests_v2":true,"workspace_api_server_access":true}}"#
    )
    srv.routePost([
      pfx + "GetCapabilities": caps,
      pfx + "GetPullRequestNativeStack":
        #"{"payload":{"object":"pull_request_native_stack","supported":false}}"#,
      pfx + "GetPullRequest": "{\"payload\":\(Self.ghInfo)}",
      pfx + "GetPendingReview":
        #"{"payload":{"object":"session.github.pr_pending_review","head_sha":"abc","review":{"id":"review-a","body":"","commit_oid":"abc","comment_count":4,"read_count":0},"threads":[],"unplaced":[],"complete":false}}"#,
      pfx + "GetPullRequestStack":
        #"{"payload":{"object":"session.github.pr_stack","pr_url":"\#(Self.prURL)","truncated":true,"members":[{"pr_url":"\#(Self.prURL)","number":7,"title":"Current","state":"OPEN","is_draft":false}]}}"#,
      pfx + "SearchCompletions":
        #"{"payload":{"kind":"reference","pull_requests":[{"url":"\#(Self.prURL)","number":7,"title":"Notes","state":"OPEN"}]}}"#,
    ])
    srv.post(pfx + "SetPullRequestDraft", "{}", 500)
    let b64 =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    let pixel = try #require(Data(base64Encoded: b64))
    func env(_ flags: UInt8, _ json: String) throws -> Data {
      let bytes = Data(json.utf8)
      return Data([flags, 0, 0, 0, try #require(UInt8(exactly: bytes.count))]) + bytes
    }
    let imgPath = pfx + "ReadPullRequestImage"
    let meta =
      #"{"metadata":{"contentType":"image/png","size":"\#(pixel.count)"},"data":"\#(b64)"}"#
    let imgBody = try env(0, meta) + env(2, "{}")
    let hdr = [HttpHeader(name: "Content-Type", value: "application/connect+json")]
    srv.route(imgPath, method: "POST", HttpResponse(status: 200, headers: hdr, body: imgBody))
    return (srv, pixel, imgPath)
  }
  private func panel(_ srv: AppServer) async throws -> SessionPanelStore {
    try #require(try await signedInStore(srv).makePanelStore("conv_a"))
  }
  private func extras(
    _ store: SessionPanelStore, edit: Bool = true, sandbox: PullRequestSandbox = .awake
  ) -> PullRequestPanelExtras {
    PullRequestPanelSlots.extras(store, canEdit: edit, sandbox: sandbox)
  }

  @Test func watchOpenChangesChoicesAndEdits() async throws {
    let srv = prServer()
    let store = try await panel(srv)
    let watch = try #require(extras(store, edit: false).actions.watch)
    let watching = Task { await watch(false) }
    await eventually("watch") { store.watchers[.panel] == 1 }
    watching.cancel()
    await eventually("unwatch") { store.watchers.isEmpty }
    let acts = extras(store).actions
    acts.unlink?(Self.prURL)
    await eventually("unlink") { store.editError != nil }
    acts.dismissError?()
    #expect(store.editError == nil)
    acts.select?(Self.prURL)
    await eventually("files") { store.files.value != nil }
    func diffText() throws -> [String] {
      let changes = try #require(extras(store).changes)
      let win = OffscreenWindow(changes(nil, .init()), width: 600, height: 400)
      defer { win.close() }
      return try win.shownText()
    }
    let initial = try diffText()
    #expect(initial.contains { $0.contains("a.txt") })
    let base = Self.ghPath
    let before = srv.count("GET", base)
    acts.refresh?()
    await eventually("reload") { srv.count("GET", base) > before }
    acts.loadLabels?()
    acts.loadReviewers?()
    acts.loadMergeMethods?()
    await eventually("choices") {
      store.repositoryLabels.value != nil && store.reviewCandidates.value != nil
        && store.mergeOptions.value != nil
    }
    let loaded = extras(store)
    guard case .loaded(let labels) = loaded.labelChoices,
      case .loaded(let reviewers) = loaded.reviewerChoices,
      case .loaded(let methods) = loaded.mergeMethods
    else {
      Issue.record("choices missing")
      return
    }
    #expect(labels.map(\.title) == ["bug"] && reviewers.map(\.title) == ["ann", "core"])
    #expect(reviewers.map(\.detail) == ["Ann", nil] && methods.map(\.id) == ["merge", "squash"])
    #expect(reviewers.map(\.systemImage) == ["person", "person.2"])
    acts.setLabel?("bug", true)
    acts.setReviewer?("no such reviewer", true)
    acts.setReviewer?(PullRequestDetailAdapter.reviewerID(login: "ann", kind: .user), true)
    var results: [Bool] = []
    acts.comment?("hi") { results.append($0) }
    acts.merge?("no such method")
    acts.merge?("squash")
    acts.link?(Self.prURL) { results.append($0) }
    acts.disableAutoMerge?()
    await eventually("edits") {
      srv.has("POST", "\(base)/labels") && srv.has("POST", "\(base)/reviewers")
        && srv.has("POST", "\(base)/merge") && srv.has("POST", "\(base)/disable-auto-merge")
        && results.count == 2
    }
    let roActs = extras(store, edit: false).actions
    #expect(results.first == true && srv.count("POST", "\(base)/reviewers") == 1)
    #expect(srv.count("POST", "\(base)/merge") == 1 && roActs.merge == nil)
    #expect(roActs.comment == nil && roActs.select != nil)
    acts.showList?()
    #expect(store.openPullRequest == nil && extras(store).changes == nil)
    let errDiff = #"{"detail":"The host could not read the diff"}"#
    let outDiff =
      #"{"object":"session.github.pr_diff","patch":"","unavailable_reason":"pr_outside_workspace"}"#
    let emptyDiff = #"{"object":"session.github.pr_diff","patch":""}"#
    for (body, status, empty, exp) in [
      (errDiff, 500, false, "The host could not read the diff"),
      (outDiff, 200, false, "outside this workspace"),
      (emptyDiff, 200, true, "No changes vs base."),
    ] {
      srv.json("\(base)/diff", body, status)
      if empty { srv.json("\(base)/changes", #"{"object":"list","data":[],"has_more":false}"#) }
      if store.openPullRequest == nil {
        await store.showPullRequest(Self.prURL)
      } else {
        await store.reloadDetail()
      }
      let shown = try diffText()
      #expect(shown.contains { $0.contains(exp) })
    }
  }

  @Test func hostV2ReviewsCompletionsLifecycleImagesAndBaseRemotes() async throws {
    let (srv, pixel, imgPath) = try v2Server()
    let initial = try await panel(srv)
    let defaults = try scratchDefaults()
    let store = SessionPanelStore(
      sessionID: "conv_a", core: initial.core, preferences: defaults,
      writeHolds: PullRequestWriteHolds(defaults: defaults))
    let owner = PullRequestViewedScope(server: "https://example.org", user: "owner")
    store.viewedScope = { owner }
    await store.showPullRequest(Self.prURL)
    let reviewWin = OffscreenWindow(
      try #require(extras(store).pendingReview), width: 350, height: 100)
    defer { reviewWin.close() }
    let showsCount = try reviewWin.shows("Finish review · 4")
    let review = try #require(store.pendingReview.value?.review)
    let search = try #require(extras(store).markdownSearch)
    #expect(showsCount && store.canSubmitReview(review, event: .comment, body: ""))
    #expect(!store.canSubmitReview(review, event: .requestChanges, body: ""))
    #expect(await search.search(true, "note").map(\.insert) == ["#7"])
    #expect(extras(store, edit: false).markdownSearch == nil)
    #expect(store.offeredLifecycleChanges == [.makeDraft, .close])
    #expect(await store.changeLifecycle(.reopen, on: Self.prURL) == false)
    await store.refreshPullRequestStack()
    let stackVal = try #require(store.pullRequestStack.value)
    let stack = try #require(stackVal)
    #expect(!stack.native && stack.partial && stack.members.map(\.url) == [Self.prURL])
    #expect(await store.changeLifecycle(.makeDraft, on: Self.prURL) == false)
    #expect(store.hasUnconfirmedPullRequestWrite)
    let draftInfo = Self.ghInfo.replacingOccurrences(
      of: #""head_sha":"abc""#, with: #""is_draft":true,"head_sha":"abc""#)
    srv.post(Self.wsPrefix + "GetPullRequest", "{\"payload\":\(draftInfo)}")
    await store.reloadDetail()
    #expect(!store.hasUnconfirmedPullRequestWrite)
    #expect(store.offeredLifecycleChanges == [.markReady, .close])
    let scope = try #require(store.imageScope(for: Self.prURL))
    func readImg() async throws -> Data {
      try await store.readPullRequestImage(Self.imgURL, on: Self.prURL, scope: scope)
    }
    let loaded = try await readImg()
    #expect(scope == owner && loaded == pixel)
    let prView = PullRequestsPanel(
      state: .loading, extras: extras(store, edit: false), open: nil, refresh: nil
    ).makeView()
    let panelWin = OffscreenWindow(prView, width: 700, height: 850)
    defer { panelWin.close() }
    await eventually("img req") { srv.count("POST", imgPath) == 2 }
    let gate = srv.hold(imgPath, method: "POST")
    defer { gate.release() }
    let pending = Task { try await readImg() }
    await eventually("pending img") { gate.arrivals == 1 }
    store.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "viewer") }
    gate.release()
    await #expect(throws: CancellationError.self) { try await pending.value }
    await #expect(throws: CoreError.self) { try await readImg() }
    store.hostPullRequestMethods = .loaded([])
    store.showPullRequestList()
    #expect(srv.count("POST", imgPath) == 3 && store.imageScope(for: Self.prURL) == nil)
    let searchHits = await search.search(true, "note")
    #expect(extras(store).imageReader != nil && searchHits.isEmpty)
    #expect(srv.count("POST", Self.wsPrefix + "SearchCompletions") == 1)
    let offered =
      #"{"available":true,"provider":"github","capabilities":{"base_remote_selection":true},"workspace_base_remotes":[{"name":"origin","repository":"example/fork","selected":false},{"name":"upstream","repository":"example/app","selected":true}]}"#
    let remSrv = prServer()
    remSrv.json(Self.ghPath, offered)
    let remStore = try await panel(remSrv)
    await remStore.reloadPullRequests()
    #expect(extras(remStore).baseRemotes.map(\.id) == ["origin", "upstream"])
    #expect(extras(remStore, edit: false).baseRemotes.isEmpty)
    #expect(extras(remStore, sandbox: .asleep).baseRemotes.isEmpty)
    let origin = try #require(remStore.workspaceBaseRemotes.first)
    let applied = offered.replacingOccurrences(of: #""selected":true"#, with: #""selected":false"#)
      .replacingOccurrences(
        of: #"example/fork","selected":false"#, with: #"example/fork","selected":true"#)
    remSrv.post(Self.ghPath + "/preferences", applied)
    await remStore.setBaseRemote(origin)
    let pref = try remSrv.posted(Self.ghPath + "/preferences").first as? [String: String]
    #expect(remStore.editError == nil && pref == ["remote": "origin"])
    remSrv.json(Self.ghPath, applied)
    await remStore.reloadPullRequests()
    #expect(remStore.workspaceBaseRemotes.filter(\.selected).map(\.name) == ["origin"])
    remStore.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "other") }
    #expect(remStore.workspaceBaseRemotes.isEmpty)
    await remStore.setBaseRemote(origin)
    #expect(remSrv.count("POST", Self.ghPath + "/preferences") == 1)
  }
}
