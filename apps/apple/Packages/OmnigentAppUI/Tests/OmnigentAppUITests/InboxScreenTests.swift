import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTerminalStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

@Suite("Server settings", .serialized, .timeLimit(.minutes(1))) struct ServerSettingsTests {
  private struct SettingsPage {
    let screen: Screen
    let nav: SettingsNavigator
    let conn: ConnectionStore
  }
  private struct RouteCase {
    let dest: SettingsDestination
    let scene: String?
    let url: String?
    let page: PhoneSettingsRoute.Page?
  }
  private static let (mcp, bob) = ("/v1/mcp-registry/services", "/auth/users/bob@example.com")
  private static let (pol, old) = ("/v1/policies", "/v1/sessions/conv_old")
  private static let info =
    #"{"single_user":false,"accounts_enabled":true,"login_url":"/auth/login","enabled_connections":["mcp","github"],"archive_worktree_cleanup":true,"agent_install":true,"agent_detail":true,"agent_config_edit":true}"#
  private func server() -> AppServer {
    let srv = AppServer()
    let row = sessionRow("conv_old", host: "h1", workspace: "/w", updatedAt: 5, archived: true)
    let share =
      #"{"object":"sharing","sharing_mode":"on","editable":true,"options":["on","off"],"public_sharing_enabled":false,"public_sharing_editable":true,"default_public_sessions":"off","default_public_sessions_editable":true,"default_public_sessions_options":["off","all"]}"#
    srv.routeGet([
      "/auth/users":
        #"{"users":[{"id":"bob@example.com","is_admin":false,"created_at":1700000000.5}]}"#,
      "/v1/policy-registry":
        #"{"object":"list","data":[{"handler":"a.b","kind":"factory","name":"Ask","description":"Asks","params_schema":{"type":"object","properties":{}}}],"has_more":false}"#,
      Self.mcp:
        #"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false},{"id":"empty","title":"Empty","auth":"bearer","connected":true},{"id":"bad","title":"Bad","auth":"bearer","connected":true}],"has_more":false}"#,
      "/v1/connections/github/status": #"{"enabled":true,"connected":true,"login":"octocat"}"#,
      "/v1/hosts": #"{"hosts":[{"host_id":"h1","name":"Mac","status":"online"}]}"#,
      "/v1/harnesses": #"{"data":[{"id":"claude-native","label":"Claude"}]}"#,
      "/v1/agents": #"{"data":[],"has_more":false}"#,
      "/v1/sessions": #"{"object":"list","data":[\#(row)],"has_more":false}"#, Self.old: row,
      "/v1/sharing": share,
      Self.pol:
        #"{"object":"list","data":[{"id":"p1","name":"Ask","handler":"a.b","enabled":true}],"has_more":false}"#,
    ])
    srv.routePost([
      "\(Self.bob)/reset": #"{"id":"bob@example.com","new_password":"fresh"}"#,
      "/auth/users/me/password": "{}",
      Self.pol: #"{"id":"p2","name":"New","handler":"a.b","enabled":true}"#,
      "\(Self.mcp)/docs/test": #"{"tools":["read","write"]}"#,
      "\(Self.mcp)/empty/test": #"{"tools":[]}"#,
    ])
    srv.routeAll([
      "DELETE \(Self.bob)": "{}",
      "PATCH \(Self.pol)/p1": #"{"id":"p1","name":"Ask","handler":"a.b","enabled":false}"#,
      "DELETE \(Self.pol)/p1": "{}", "PUT /v1/sharing": share,
      "PUT \(Self.mcp)/docs/connection": #"{"connected":true}"#,
      "DELETE \(Self.mcp)/docs/connection": #"{"connected":false}"#,
      "DELETE \(Self.old)": "{}", "PATCH \(Self.old)": "{}",
    ])
    srv.err("\(Self.mcp)/bad/test", method: "POST", "no", 500)
    return srv
  }
  private func openPage(_ srv: AppServer, also other: ConnectionStore? = nil) async throws
    -> SettingsPage
  {
    let conn = try await signedInStore(srv)
    srv.routeGet(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":true}"#])
    let nav = SettingsNavigator()
    let cont = ServerSettingsContainer(
      connections: { [conn] + (other.map { [$0] } ?? []) }, opener: ExternalURLOpener { _ in true },
      navigator: nav, openSession: { _, _ in })
    let screen = openWin(cont.makeView())
    await screen.pause(.milliseconds(100))
    return SettingsPage(screen: screen, nav: nav, conn: conn)
  }
  private func show(
    _ pane: ServerSettingsPane, url: String? = nil, nav: SettingsNavigator, screen: Screen
  ) async { _ = await (nav.show(.server(url: url, pane: pane)), screen.pause(.milliseconds(150))) }
  @Test func coldSearchAndAllPanesWiring() async throws {
    let srv = server()
    srv.post(
      "/auth/invite",
      #"{"token":"tok","register_url":"http://x/register?invite=tok","expires_at":1700000000,"is_admin":true}"#
    )
    let (conn, otherSrv) = (try await signedInStore(srv), server())
    let other = try await signedInStore(otherSrv)
    srv.routeGet(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":true}"#])
    let (otherReads, nav) = (otherSrv.count("GET", "/v1/me"), SettingsNavigator())
    func panes(_ list: [ConnectionStore]) -> [ServerSettingsPane] {
      ServerSettingsContainer.searchablePanes(navigator: nav, connections: list)
    }
    chk(panes([conn]).contains(.archived), !panes([conn]).contains(.members))
    await ServerSettingsContainer.loadSearchPanes(navigator: nav, connections: [conn, other])
    chk(
      panes([conn]).contains(.members), otherSrv.count("GET", "/v1/me") == otherReads,
      !panes([other]).contains(.members), panes([]).isEmpty)
    srv.json("/v1/me", #"{"user_id":"ada","is_admin":false}"#)
    await ServerSettingsContainer.loadSearchPanes(navigator: nav, connections: [conn])
    #expect(!panes([conn]).contains(.members))
    srv.json("/v1/me", #"{"user_id":"ada","is_admin":true}"#)
    let store = try req(conn.serverSettings())
    var (web, signedOut, opened) = ([] as [ServerSettingsPane], 0, [] as [String])
    let acts = ServerSettingsWiring(
      store: store, connection: conn, openSession: { opened.append($0) },
      openWebSettings: { web.append($0) }, signOut: { _ in signedOut += 1 }
    ).actions()
    await store.loadInfo()
    for pane in ServerSettingsPane.allCases { acts.load?(pane) }
    await wait {
      store.mcpServices.value != nil && store.connections.value != nil
        && store.importHosts.value != nil && store.members.value != nil
        && store.policies.value != nil && store.policyRegistry.value != nil
        && store.sharing.value != nil && store.archived.value != nil
    }
    let shown = ServerSettingsAdapter.state(store, servers: [])
    let docs = try req(shown.mcpServices.first { $0.id == "docs" })
    #expect(await acts.connectMCP?(docs, "secret") == true)
    for (svcID, exp) in [
      ("docs", "Tools: read, write"), ("empty", "Connected; no tools listed."),
      ("bad", "Test failed: "),
    ] {
      let svc = try req(shown.mcpServices.first { $0.id == svcID })
      #expect(await acts.testMCP?(svc)?.hasPrefix(exp) == true)
    }
    _ = (acts.disconnectMCP?(docs), acts.openInBrowser?(.mcp))
    let pwOK = await acts.changePassword?("old-password", "new-password-1")
    let signOut = try req(acts.signOut)
    _ = (signOut(), acts.openSession?("conv_old"))
    let bob = try req(shown.members.first)
    let resetPW = await acts.resetPassword?(bob)
    acts.removeMember?(bob)
    let inviteLink = await acts.invite?(true)
    let entry = try req(store.policyRegistry.value?.first)
    let addedOK = await acts.addPolicy?(entry, "New", [:])
    let added = try srv.lastPost(Self.pol)
    let gone = PolicyTemplate(id: "gone", name: "Gone", detail: "", suggestedName: "", params: [])
    let goneOK = await acts.addPolicy?(gone, "x", [:])
    let polRow = try req(shown.policies.first)
    acts.setPolicyEnabled?(polRow, false)
    await wait { srv.has("PATCH", "\(Self.pol)/p1") }
    let toggled = try srv.lastPatch("\(Self.pol)/p1")
    _ = (acts.deletePolicy?(polRow), acts.changeSharing?(.publicSharing(true)))
    _ = (acts.unarchive?(["conv_old"]), acts.loadMoreArchived?(), acts.delete?(["conv_old"]))
    await wait {
      srv.has("DELETE", "\(Self.mcp)/docs/connection") && srv.has("DELETE", Self.bob)
        && srv.has("DELETE", "\(Self.pol)/p1") && srv.has("PUT", "/v1/sharing")
        && srv.has("PATCH", Self.old) && srv.has("DELETE", Self.old)
    }
    chk(
      shown.errorMessage == nil, shown.mcpServices.map(\.id) == ["docs", "empty", "bad"],
      shown.members.map(\.id) == ["bob@example.com"], shown.policies.map(\.id) == ["p1"],
      shown.connections.first?.id == "github", shown.importHosts.map(\.id) == ["h1"],
      shown.sharing?.mode == "on", shown.archived.map(\.id) == ["conv_old"],
      srv.count("PUT", "\(Self.mcp)/docs/connection") == 1, pwOK == true,
      srv.count("POST", "/auth/users/me/password") == 1, web == [.mcp], signedOut == 1,
      opened == ["conv_old"], resetPW == "fresh", inviteLink != nil,
      srv.count("POST", "/auth/invite") == 1, addedOK == true, added["name"] as? String == "New",
      goneOK == false, toggled["enabled"] as? Bool == false)
  }
  @Test func containerSidebarRequestsMultiServerAndSignOut() async throws {
    let srv = server()
    let page = try await openPage(srv)
    let (screen, nav, conn) = (page.screen, page.nav, page.conn)
    defer { screen.close() }
    try await screen.expectShows("Signed in as")
    #expect(!srv.has("GET", Self.mcp))
    func rowPoint(_ title: String) async throws -> CGPoint {
      func row() -> (NSTableView, Int)? {
        guard let list: NSTableView = screen.view(visible: false) else { return nil }
        return (0..<list.numberOfRows).first {
          list.rowView(atRow: $0, makeIfNecessary: false).map {
            (try? screen.shownText(under: $0).contains(title)) == true
          } ?? false
        }.map { (list, $0) }
      }
      await screen.wait(title) { row() != nil }
      let (list, idx) = try req(row())
      let frame = list.convert(list.rect(ofRow: idx), to: screen.activeWindow.contentView)
      return CGPoint(x: frame.midX, y: frame.midY)
    }
    try screen.click(try await rowPoint(ServerSettingsPane.mcp.title))
    try await screen.expectShows("Docs").check("Signed in as", false)
    #expect(srv.has("GET", Self.mcp))
    for (pane, path) in [
      (ServerSettingsPane.harnesses, "/v1/harnesses"), (.customAgents, "/v1/agents"),
    ] {
      await show(pane, nav: nav, screen: screen)
      await screen.wait { srv.has("GET", path) }
    }
    await show(.account, nav: nav, screen: screen)
    #expect(nav.serverRequest == nil)
    try await screen.expectShows("Signed in as")
    SystemSideEffects.answer(alert: .alertSecondButtonReturn, for: screen.window)
    let signOut = try req(
      screen.drawnViews.lazy.compactMap { $0 as? NSButton }.first {
        !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled
          && [$0.accessibilityIdentifier(), $0.accessibilityLabel(), $0.title].contains("Sign Out…")
      })
    _ = (signOut.scrollToVisible(signOut.bounds), screen.settle(0.02))
    try screen.click(signOut)
    await screen.wait("sign out", timeout: .seconds(15)) { !conn.isSignedIn }
    let otherSrv = server()
    let other = try await signedInStore(otherSrv, url: "http://127.0.0.1:7777")
    otherSrv.routeGet(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":false}"#])
    let multi = try await openPage(server(), also: other)
    defer { multi.screen.close() }
    func hasMembers() -> Bool {
      ServerSettingsContainer.searchablePanes(
        navigator: multi.nav, connections: [multi.conn, other]
      ).contains(.members)
    }
    await multi.screen.wait("members", hasMembers)
    #expect(!otherSrv.has("GET", Self.mcp))
    await show(.mcp, url: "HTTP://127.0.0.1:7777/", nav: multi.nav, screen: multi.screen)
    await multi.screen.wait { otherSrv.has("GET", Self.mcp) }
    let foundURL = ServerSettingsContainer.searchServerURL(
      navigator: multi.nav, connections: [multi.conn, other])
    chk(foundURL == other.connectedServer?.baseUrl, !hasMembers())
  }
  @Test func navigatorAndPhoneSettingsRouter() throws {
    typealias Nav = SettingsNavigator
    let nav = Nav()
    let takenReq = run(nav) {
      $0.show(.server(url: "https://a.example.com", pane: .importSessions))
    }.takeServerRequest()
    chk(
      Nav().tab == Nav.generalTab, nav.tab == Nav.serversTab,
      takenReq?.url == "https://a.example.com", takenReq?.pane == .importSessions,
      nav.takeServerRequest() == nil,
      run(nav) { $0.show(.tab(Nav.terminalTab)) }.tab == Nav.terminalTab, nav.serverRequest == nil)
    for item in [
      RouteCase(
        dest: .tab(Nav.appearanceTab), scene: localBase, url: localBase, page: .app(.appearance)),
      RouteCase(
        dest: .tab(Nav.notificationsTab), scene: localBase, url: localBase,
        page: .app(.notifications)),
      RouteCase(
        dest: .tab(Nav.terminalTab), scene: localBase, url: localBase, page: .app(.terminal)),
      RouteCase(dest: .tab(Nav.generalTab), scene: localBase, url: localBase, page: nil),
      RouteCase(dest: .tab(Nav.serversTab), scene: localBase, url: localBase, page: nil),
      RouteCase(dest: .tab("Phone"), scene: localBase, url: localBase, page: nil),
      RouteCase(
        dest: .server(url: "https://b.example.com", pane: .importSessions), scene: localBase,
        url: "https://b.example.com", page: .server(.importSessions)),
      RouteCase(dest: .server(url: nil, pane: nil), scene: localBase, url: localBase, page: nil),
      RouteCase(dest: .server(url: nil, pane: .git), scene: nil, url: nil, page: .server(.git)),
    ] {
      let route = PhoneSettingsRoute(item.dest, sceneServer: item.scene)
      chk(route.serverURL == item.url, route.page == item.page)
    }
    let router = PhoneSettingsRouter()
    router.sceneServer = { localBase }
    let openAt = try req(router.openAt)
    openAt(.server(url: nil, pane: .archived))
    chk(router.isPresented, router.path.isEmpty)
    for _ in 0..<2 { router.screenAppeared() }
    let taken = router.navigator.takeServerRequest()
    chk(
      router.path == [.server(.archived)], taken?.url == localBase, taken?.pane == nil,
      run(router) { $0.appearance.open?() }.isPresented, router.path == [.app(.appearance)],
      run(router) { $0.screen.open?() }.path.isEmpty,
      run(router) { $0.notifications.open?() }.path == [.app(.notifications)],
      router.navigator.takeServerRequest()?.url == localBase)
  }
}

private final class DocumentPanel: NativeSlot {
  private let (tab, changes) = (NativeValue.local(InspectorTab.files), NativeObservation())
  init(workspace: WorkspaceBrowserModel, composer: ComposerStore?) {
    super.init(frame: .zero)
    let slots = WorkspacePanelSlots(
      workspace: workspace, panel: nil, terminals: nil, tabRoutes: nil, terminalNames: .names([]),
      permissionLevel: 4, composer: composer)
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

@Suite("Workspace panel", .serialized, .timeLimit(.minutes(1))) struct WorkspacePanelTests {
  init() {
    _ = (SystemSideEffects.install(), SystemSideEffects.reset())
    for key in ["workspace.fileViewMode", "workspace.showsComments"] {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }
  @Test func documentTabsContextMenuAndAsk() async throws {
    let store = try await Fix.store()
    let workspace = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await workspace.open(.file(path: "src/main.rs", line: nil))
    await workspace.open(.diff(path: "src/lib.rs"))
    let screen = openWin(DocumentPanel(workspace: workspace, composer: store.composer), 760, 520)
    defer { screen.close() }
    await screen.pause()
    #expect(workspace.document?.tabID == "diff:src/lib.rs")
    let fileID = "inspector-document-file:src/main.rs"
    try await screen.clickID(fileID).wait { workspace.document?.tabID == "file:src/main.rs" }
      .pause().clickID("inspector-close-document-diff:src/lib.rs").wait {
        workspace.openDocuments.count == 1
      }.pause().clickID("inspector-tab-files").wait { workspace.document == nil }.check("Files")
    #expect(workspace.openDocuments.map(\.tabID) == ["file:src/main.rs"])
    await workspace.open(.diff(path: "src/lib.rs"))
    func choose(_ title: String, _ cond: () -> Bool) async throws {
      await screen.pause()
      try screen.choose(
        title, in: try req(try screen.contextMenu(at: try screen.center(of: fileID))))
      await wait(title, cond)
    }
    try await choose("Close Other Tabs") {
      workspace.openDocuments.count == 1 && workspace.document?.path == "src/main.rs"
    }
    try await choose("Close All Tabs") {
      workspace.openDocuments.isEmpty && workspace.document == nil
    }
    _ = await (workspace.open(.file(path: "src/main.rs", line: nil)), screen.pause())
    let linePoint = try screen.center(of: "workspace.code.line.1")
    let event = try req(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: screen.host.convert(linePoint, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: screen.window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    let lineMenu = try req(
      screen.drawnViews.reversed().lazy.compactMap { view -> NSMenu? in
        guard view.convert(view.bounds, to: screen.host).contains(linePoint),
          let cand = view.menu(for: event), menuTitles(cand).contains("Ask About This")
        else { return nil }
        return cand
      }.first)
    try screen.choose("Ask About This", in: lineMenu)
    chk(
      store.composer.quotes.map(\.text) == ["fn main() {"],
      store.composer.mentions == ["src/main.rs:1-1"])
  }
  @Test func bulkEditsSlotsOpenNewMarkdownAndExport() async throws {
    let source = SampleWorkspaceDataSource()
    let workspace = WorkspaceBrowserModel(source: source)
    let paths = [WorkspaceSamples.mainFile.path, WorkspaceSamples.libFile.path]
    for path in paths {
      await workspace.open(.file(path: path, line: nil))
      let editor = try req(workspace.editors[path])
      (editor.autosaveDelay, editor.text) = (nil, editor.text + "\nEdited")
    }
    let keep = WorkspaceDocument.diff(path: WorkspaceSamples.mainDiff.path)
    _ = await (workspace.open(keep), workspace.closeDocuments(except: keep.tabID))
    chk(workspace.pendingClose != nil, workspace.openDocuments.count == 3)
    workspace.pendingClose = nil
    source.failures["#save"] = WorkspaceFailure(.forbidden, message: "Read only")
    await workspace.closeDocuments(except: keep.tabID)
    await workspace.finishPendingClose(saving: true)
    chk(workspace.openDocuments.count == 3, Set(workspace.unsavedPaths) == Set(paths))
    await workspace.closeDocuments(except: keep.tabID)
    await workspace.finishPendingClose(saving: false)
    chk(
      workspace.openDocuments == [keep], workspace.document == keep, workspace.unsavedPaths.isEmpty)
    let sess = try await signedInSession(threeSessionServer())
    sess.open("conv_a")
    let terms = try req(sess.terminalStores["conv_a"])
    let termRes = Fix.terminal("terminal_a", label: "zsh 1")
    terms.terminals.apply(
      terminals: [TerminalRow(terminal: termRes, status: .idle)], harness: .ready(terminal: termRes)
    )
    var opened: [String] = []
    var routes = ConversationTabRoutes(
      openHarness: { opened.append("harness") }, openTerminal: { opened.append("terminal \($0)") },
      openSideChat: { _, _ in }, openSession: { _ in })
    (routes.newTerminal, routes.openBrowser) = (
      { opened.append("new \($0 ?? "")") }, { opened.append("browser") }
    )
    var slots = WorkspacePanelSlots(
      workspace: nil, panel: nil, terminals: terms, tabRoutes: routes,
      terminalNames: .names(["zsh"]), permissionLevel: 4, composer: nil)
    slots.newSideChat = { opened.append("side chat") }
    let openNew = try req(slots.slots.openNew)
    let menu = openNew()
    for item in menu.flatMap(\.items) { item.action() }
    let docWS = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await docWS.open(.file(path: "README.md", line: nil))
    let docs = WorkspacePanelSlots.documents(docWS, actions: .none)
    _ = (docs.select("nothing"), docs.close("nothing"))
    let mdScreen = openWin(docs.content, 700, 500)
    defer { mdScreen.close() }
    await mdScreen.pause(.milliseconds(100))
    let previewText = try mdScreen.shownText()
    docs.showPanel()
    chk(
      menu.map(\.id) == ["chat", "new", "running", "browser"],
      opened == ["side chat", "harness", "new zsh", "terminal terminal_a", "browser"],
      !previewText.isEmpty, docWS.document == nil, docWS.openDocuments.count == 1)
    try withTempDir("WorkspaceFileExportTests") { dir in
      let export = WorkspaceFileExport(directory: dir)
      let bytes = Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF])
      let file = try export.write(WorkspaceFileContents(path: "docs/report.pdf", data: bytes))
      let first = try export.write(WorkspaceFileContents(path: "a.txt", data: Data("a".utf8)))
      let second = try export.write(WorkspaceFileContents(path: "a.txt", data: Data("b".utf8)))
      try chk(
        file.lastPathComponent == "report.pdf", Data(contentsOf: file) == bytes, first != second,
        !FileManager.default.fileExists(atPath: first.path(percentEncoded: false)),
        String(contentsOf: second, encoding: .utf8) == "b",
        WorkspaceFileExport.fileName(of: "src/main.rs") == "main.rs",
        WorkspaceFileExport.fileName(of: "") == "file")
      #expect(throws: WorkspaceFileExport.Failure.truncated(name: "big.bin")) {
        try export.write(WorkspaceFileContents(path: "big.bin", data: Data([1]), truncated: true))
      }
    }
  }
  #if os(macOS)
    @Test func workspaceDownloadSaveCancelFailureAndRemoteHost() async throws {
      defer { SystemSideEffects.reset() }
      try await withTempDir("WorkspaceDownload") { folder in
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picked = folder.appending(path: "picked.rs")
        SystemSideEffects.answer(panel: .OK, panelURL: picked)
        var reports: [String] = []
        let (source, path) = (SampleWorkspaceDataSource(), WorkspaceSamples.mainFile.path)
        await WorkspaceFileSaver.save(path, from: source) { reports.append($0) }
        let expected = try await source.download(path).data
        chk(
          reports.isEmpty, SystemSideEffects.record.panelCount == 1,
          FileManager.default.contents(atPath: picked.path) == expected)
        SystemSideEffects.reset()
        let never = folder.appending(path: "never.rs")
        SystemSideEffects.answer(panel: .cancel, panelURL: never)
        let failing = SampleWorkspaceDataSource(failures: [
          "a/file": WorkspaceFailure(.unavailable, message: "")
        ])
        await WorkspaceFileSaver.save("a/file", from: failing) { reports.append($0) }
        chk(!FileManager.default.fileExists(atPath: never.path), reports.isEmpty)
        await WorkspaceFileSaver.download("a/file", from: failing, to: never) { reports.append($0) }
        let remote = WorkspaceActionsAdapter.actions(
          WorkspaceBrowserModel(source: failing), mention: nil, report: { _ in })
        chk(
          reports.count == 1, reports.first?.hasPrefix("file could not be downloaded") == true,
          !FileManager.default.fileExists(atPath: never.path), remote.download != nil,
          remote.reveal == nil)
      }
    }
  #endif
}

@Suite("Pull request panel", .serialized, .timeLimit(.minutes(1))) struct PullRequestPanelTests {
  private struct V2Srv {
    let srv: AppServer
    let pixel: Data
    let imgPath: String
  }
  private static let (prURL, ghPath) = (
    "https://github.com/o/r/pull/7", "/v1/sessions/conv_a/resources/github"
  )
  private static let imgURL =
    "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"
  private static let wsPrefix =
    "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
  private static let ghInfo =
    #"{"object":"session.github.info","available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},"auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true},"selected_pr_url":"https://github.com/o/r/pull/7","tracking_available":true,"prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"relationship":"created","state":"OPEN"}],"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","body":"![Chart](https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc)","head_sha":"abc","checks":{"failing":1,"total":1},"labels":[],"merge_state_status":"CLEAN"}}"#
  private func prServer() -> AppServer {
    let (srv, base) = (AppServer(), Self.ghPath)
    srv.routeGet([
      "/v1/info": #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#,
      "/v1/sessions/conv_a/pull-requests":
        #"{"object":"list","data":[],"has_more":false,"synced":true}"#, base: Self.ghInfo,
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
    srv.err("/v1/sessions/conv_a/pull-requests", method: "DELETE", "refused", 422)
    return srv
  }
  private func v2Server() throws -> V2Srv {
    let (srv, pfx) = (prServer(), Self.wsPrefix)
    srv.json(
      "/v1/info",
      #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true,"features":{"workspace_sidebar_v2":true,"pull_requests_v2":true,"workspace_api_server_access":true}}"#
    )
    srv.routePost([
      pfx + "GetCapabilities":
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","GetPendingReview","SubmitPendingReview","DiscardPendingReview","SetPullRequestDraft","SetPullRequestState","GetPullRequestNativeStack","GetPullRequestStack","SearchCompletions","ReadPullRequestImage"]}"#,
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
    let pixel = try req(Data(base64Encoded: b64))
    func env(_ flg: UInt8, _ str: String) throws -> Data {
      let bytes = Data(str.utf8)
      return Data([flg, 0, 0, 0, try req(UInt8(exactly: bytes.count))]) + bytes
    }
    let imgPath = pfx + "ReadPullRequestImage"
    let meta =
      #"{"metadata":{"contentType":"image/png","size":"\#(pixel.count)"},"data":"\#(b64)"}"#
    let hdr = [HttpHeader(name: "Content-Type", value: "application/connect+json")]
    srv.route(
      imgPath, method: "POST",
      HttpResponse(status: 200, headers: hdr, body: try env(0, meta) + env(2, "{}")))
    return V2Srv(srv: srv, pixel: pixel, imgPath: imgPath)
  }
  private func panel(_ srv: AppServer) async throws -> SessionPanelStore {
    try req(try await signedInStore(srv).makePanelStore("conv_a"))
  }
  private func extras(
    _ store: SessionPanelStore, edit: Bool = true, sandbox: PullRequestSandbox = .awake
  ) -> PullRequestPanelExtras {
    PullRequestPanelSlots.extras(store, canEdit: edit, sandbox: sandbox)
  }
  @Test func watchOpenChangesChoicesAndEdits() async throws {
    let srv = prServer()
    let store = try await panel(srv)
    let watch = try req(extras(store, edit: false).actions.watch)
    let watching = Task { await watch(false) }
    await wait { store.watchers[.panel] == 1 }
    watching.cancel()
    await wait { store.watchers.isEmpty }
    let acts = extras(store).actions
    acts.unlink?(Self.prURL)
    await wait { store.editError != nil }
    acts.dismissError?()
    #expect(store.editError == nil)
    acts.select?(Self.prURL)
    await wait { store.files.value != nil }
    func diffText() throws -> [String] {
      let changes = try req(extras(store).changes)
      let win = openWin(changes(nil, .init()), 600, 400)
      defer { win.close() }
      return try win.shownText()
    }
    #expect(try diffText().contains { $0.contains("a.txt") })
    let (base, before) = (Self.ghPath, srv.count("GET", Self.ghPath))
    acts.refresh?()
    await wait { srv.count("GET", base) > before }
    _ = (acts.loadLabels?(), acts.loadReviewers?(), acts.loadMergeMethods?())
    await wait {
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
    _ = (acts.setLabel?("bug", true), acts.setReviewer?("no such reviewer", true))
    acts.setReviewer?(PullRequestDetailAdapter.reviewerID(login: "ann", kind: .user), true)
    var results: [Bool] = []
    _ = (acts.comment?("hi") { results.append($0) }, acts.merge?("no such method"))
    _ = (acts.merge?("squash"), acts.link?(Self.prURL) { results.append($0) })
    acts.disableAutoMerge?()
    await wait {
      srv.has("POST", "\(base)/labels") && srv.has("POST", "\(base)/reviewers")
        && srv.has("POST", "\(base)/merge") && srv.has("POST", "\(base)/disable-auto-merge")
        && results.count == 2
    }
    let roActs = extras(store, edit: false).actions
    acts.showList?()
    chk(
      labels.map(\.title) == ["bug"], reviewers.map(\.title) == ["ann", "core"],
      reviewers.map(\.detail) == ["Ann", nil], methods.map(\.id) == ["merge", "squash"],
      reviewers.map(\.systemImage) == ["person", "person.2"], results.first == true,
      srv.count("POST", "\(base)/reviewers") == 1, srv.count("POST", "\(base)/merge") == 1,
      roActs.merge == nil, roActs.comment == nil, roActs.select != nil,
      store.openPullRequest == nil, extras(store).changes == nil)
    for (body, status, empty, exp) in [
      (
        #"{"detail":"The host could not read the diff"}"#, 500, false,
        "The host could not read the diff"
      ),
      (
        #"{"object":"session.github.pr_diff","patch":"","unavailable_reason":"pr_outside_workspace"}"#,
        200, false, "outside this workspace"
      ), (#"{"object":"session.github.pr_diff","patch":""}"#, 200, true, "No changes vs base."),
    ] {
      srv.json("\(base)/diff", body, status)
      if empty { srv.list("\(base)/changes", []) }
      if store.openPullRequest == nil {
        await store.showPullRequest(Self.prURL)
      } else {
        await store.reloadDetail()
      }
      #expect(try diffText().contains { $0.contains(exp) })
    }
  }
  @Test func hostV2ReviewsCompletionsLifecycleImagesAndBaseRemotes() async throws {
    let v2Srv = try v2Server()
    let (srv, pixel, imgPath) = (v2Srv.srv, v2Srv.pixel, v2Srv.imgPath)
    let (initial, defs) = (try await panel(srv), try scratchDefaults())
    let store = SessionPanelStore(
      sessionID: "conv_a", core: initial.core, preferences: defs,
      writeHolds: PullRequestWriteHolds(defaults: defs))
    let owner = PullRequestViewedScope(server: "https://example.org", user: "owner")
    store.viewedScope = { owner }
    await store.showPullRequest(Self.prURL)
    let reviewWin = openWin(try req(extras(store).pendingReview), 350, 100)
    defer { reviewWin.close() }
    let showsCount = try reviewWin.shows("Finish review · 4")
    let review = try req(store.pendingReview.value?.review)
    let search = try req(extras(store).markdownSearch)
    let searchRes = await search.search(true, "note").map(\.insert)
    let reopenOK = await store.changeLifecycle(.reopen, on: Self.prURL)
    await store.refreshPullRequestStack()
    let stack = try req(try req(store.pullRequestStack.value))
    let draftOK = await store.changeLifecycle(.makeDraft, on: Self.prURL)
    chk(
      showsCount, store.canSubmitReview(review, event: .comment, body: ""),
      !store.canSubmitReview(review, event: .requestChanges, body: ""), searchRes == ["#7"],
      extras(store, edit: false).markdownSearch == nil,
      store.offeredLifecycleChanges == [.makeDraft, .close], !reopenOK, !stack.native,
      stack.partial, stack.members.map(\.url) == [Self.prURL], !draftOK,
      store.hasUnconfirmedPullRequestWrite)
    let draftInfo = Self.ghInfo.replacingOccurrences(
      of: #""head_sha":"abc""#, with: #""is_draft":true,"head_sha":"abc""#)
    srv.post(Self.wsPrefix + "GetPullRequest", "{\"payload\":\(draftInfo)}")
    await store.reloadDetail()
    let scope = try req(store.imageScope(for: Self.prURL))
    func readImg() async throws -> Data {
      try await store.readPullRequestImage(Self.imgURL, on: Self.prURL, scope: scope)
    }
    let loaded = try await readImg()
    chk(
      !store.hasUnconfirmedPullRequestWrite, store.offeredLifecycleChanges == [.markReady, .close],
      scope == owner, loaded == pixel)
    let prView = PullRequestsPanel(
      state: .loading, extras: extras(store, edit: false), open: nil, refresh: nil
    ).makeView()
    let panelWin = openWin(prView, 700, 850)
    defer { panelWin.close() }
    await wait { srv.count("POST", imgPath) == 2 }
    let gate = srv.hold(imgPath, method: "POST")
    defer { gate.release() }
    let pending = Task { try await readImg() }
    await wait { gate.arrivals == 1 }
    store.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "viewer") }
    gate.release()
    await #expect(throws: CancellationError.self) { try await pending.value }
    await #expect(throws: CoreError.self) { try await readImg() }
    store.hostPullRequestMethods = .loaded([])
    store.showPullRequestList()
    let searchHits = await search.search(true, "note")
    chk(
      srv.count("POST", imgPath) == 3, store.imageScope(for: Self.prURL) == nil,
      extras(store).imageReader != nil, searchHits.isEmpty,
      srv.count("POST", Self.wsPrefix + "SearchCompletions") == 1)
    let offered =
      #"{"available":true,"provider":"github","capabilities":{"base_remote_selection":true},"workspace_base_remotes":[{"name":"origin","repository":"example/fork","selected":false},{"name":"upstream","repository":"example/app","selected":true}]}"#
    let remSrv = prServer()
    remSrv.json(Self.ghPath, offered)
    let remStore = try await panel(remSrv)
    remStore.viewedScope = { owner }
    await remStore.reloadPullRequests()
    let origin = try req(remStore.workspaceBaseRemotes.first)
    let applied = offered.replacingOccurrences(of: #""selected":true"#, with: #""selected":false"#)
      .replacingOccurrences(
        of: #"example/fork","selected":false"#, with: #"example/fork","selected":true"#)
    remSrv.post(Self.ghPath + "/preferences", applied)
    await remStore.setBaseRemote(origin)
    let pref = try remSrv.lastPost(Self.ghPath + "/preferences") as? [String: String]
    _ = await (remSrv.json(Self.ghPath, applied), remStore.reloadPullRequests())
    chk(
      extras(remStore).baseRemotes.map(\.id) == ["origin", "upstream"],
      extras(remStore, edit: false).baseRemotes.isEmpty,
      extras(remStore, sandbox: .asleep).baseRemotes.isEmpty, remStore.editError == nil,
      pref == ["remote": "origin"],
      remStore.workspaceBaseRemotes.filter(\.selected).map(\.name) == ["origin"])
    remStore.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "other") }
    #expect(remStore.workspaceBaseRemotes.isEmpty)
    await remStore.setBaseRemote(origin)
    #expect(remSrv.count("POST", Self.ghPath + "/preferences") == 1)
  }
}
