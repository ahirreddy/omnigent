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
  private static let (mcp, bob, pol, old) = (
    "/v1/mcp-registry/services", "/auth/users/bob@example.com", "/v1/policies",
    "/v1/sessions/conv_old"
  )
  private static let info =
    #"{"single_user":false,"accounts_enabled":true,"login_url":"/auth/login","enabled_connections":["mcp","github"],"archive_worktree_cleanup":true,"agent_install":true,"agent_detail":true,"agent_config_edit":true}"#
  private func server() -> ScriptedServer {
    let srv = ScriptedServer()
    let row = sessionRow("conv_old", host: "h1", workspace: "/w", updatedAt: 5, archived: true)
    let share =
      #"{"object":"sharing","sharing_mode":"on","editable":true,"options":["on","off"],"public_sharing_enabled":false,"public_sharing_editable":true,"default_public_sessions":"off","default_public_sessions_editable":true,"default_public_sessions_options":["off","all"]}"#
    srv.routeAll([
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
      "POST \(Self.bob)/reset": #"{"id":"bob@example.com","new_password":"fresh"}"#,
      "POST /auth/users/me/password": "{}",
      "POST \(Self.pol)": #"{"id":"p2","name":"New","handler":"a.b","enabled":true}"#,
      "POST \(Self.mcp)/docs/test": #"{"tools":["read","write"]}"#,
      "POST \(Self.mcp)/empty/test": #"{"tools":[]}"#, "DELETE \(Self.bob)": "{}",
      "PATCH \(Self.pol)/p1": #"{"id":"p1","name":"Ask","handler":"a.b","enabled":false}"#,
      "DELETE \(Self.pol)/p1": "{}", "PUT /v1/sharing": share,
      "PUT \(Self.mcp)/docs/connection": #"{"connected":true}"#,
      "DELETE \(Self.mcp)/docs/connection": #"{"connected":false}"#, "DELETE \(Self.old)": "{}",
      "PATCH \(Self.old)": "{}",
    ])
    srv.fail("\(Self.mcp)/bad/test", method: "POST", status: 500, detail: "no")
    return srv
  }
  private struct SettingsPage {
    let screen: Screen
    let nav: SettingsNavigator
    let conn: ConnectionStore
  }
  private struct RouteExpect {
    let dest: SettingsDestination
    let scene: String?
    let url: String?
    let page: PhoneSettingsRoute.Page?
  }
  private func openPage(_ srv: ScriptedServer, also other: ConnectionStore? = nil) async throws
    -> SettingsPage
  {
    let conn = try await signedInStore(srv)
    srv.routeAll(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":true}"#])
    let nav = SettingsNavigator()
    let screen = openWin(
      ServerSettingsContainer(
        connections: { [conn] + (other.map { [$0] } ?? []) },
        opener: OmnigentAppUI.ExternalURLOpener { _ in true }, navigator: nav,
        openSession: { _, _ in }
      ).makeView())
    await screen.pause(.milliseconds(100))
    return SettingsPage(screen: screen, nav: nav, conn: conn)
  }
  @Test func coldSearchPanesWiringContainerAndRouting() async throws {
    let (srv, otherSrv) = (server(), server())
    srv.post(
      "/auth/invite",
      #"{"token":"tok","register_url":"http://x/register?invite=tok","expires_at":1700000000,"is_admin":true}"#
    )
    let (conn, other) = try await (signedInStore(srv), signedInStore(otherSrv))
    srv.routeAll(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":true}"#])
    let (otherReads, nav) = (otherSrv.hits("/v1/me", "GET"), SettingsNavigator())
    let panes: ([ConnectionStore]) -> [ServerSettingsPane] = {
      ServerSettingsContainer.searchablePanes(navigator: nav, connections: $0)
    }
    chk(panes([conn]).contains(.archived), !panes([conn]).contains(.members))
    await ServerSettingsContainer.loadSearchPanes(navigator: nav, connections: [conn, other])
    chk(
      panes([conn]).contains(.members), otherSrv.hits("/v1/me", "GET") == otherReads,
      !panes([other]).contains(.members), panes([]).isEmpty)
    srv.json("/v1/me", #"{"user_id":"ada","is_admin":false}"#)
    await ServerSettingsContainer.loadSearchPanes(navigator: nav, connections: [conn])
    #expect(!panes([conn]).contains(.members))
    srv.json("/v1/me", #"{"user_id":"ada","is_admin":true}"#)
    let store = try req(conn.serverSettings())
    var (web, signedOut, opened) = ([ServerSettingsPane](), 0, [String]())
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
      #expect(
        await acts.testMCP?(try req(shown.mcpServices.first { $0.id == svcID }))?.hasPrefix(exp)
          == true)
    }
    acts.disconnectMCP?(docs)
    acts.openInBrowser?(.mcp)
    let (pwOK, bob) = (
      await acts.changePassword?("old-password", "new-password-1"), try req(shown.members.first)
    )
    try req(acts.signOut)()
    acts.openSession?("conv_old")
    let (resetPW, _, inviteLink, addedOK, goneOK) = await (
      acts.resetPassword?(bob), acts.removeMember?(bob), acts.invite?(true),
      acts.addPolicy?(try req(store.policyRegistry.value?.first), "New", [:]),
      acts.addPolicy?(
        PolicyTemplate(id: "gone", name: "Gone", detail: "", suggestedName: "", params: []), "x",
        [:])
    )
    let polRow = try req(shown.policies.first)
    acts.setPolicyEnabled?(polRow, false)
    await wait { srv.has("PATCH", "\(Self.pol)/p1") }
    let (added, toggled) = try (
      srv.lastBody("POST", Self.pol), srv.lastBody("PATCH", "\(Self.pol)/p1")
    )
    acts.deletePolicy?(polRow)
    acts.changeSharing?(.publicSharing(true))
    acts.unarchive?(["conv_old"])
    acts.loadMoreArchived?()
    acts.delete?(["conv_old"])
    await wait {
      [
        ("DELETE", "\(Self.mcp)/docs/connection"), ("DELETE", Self.bob),
        ("DELETE", "\(Self.pol)/p1"), ("PUT", "/v1/sharing"), ("PATCH", Self.old),
        ("DELETE", Self.old),
      ].allSatisfy { srv.has($0.0, $0.1) }
    }
    chk(
      shown.errorMessage == nil, shown.mcpServices.map(\.id) == ["docs", "empty", "bad"],
      shown.members.map(\.id) == ["bob@example.com"], shown.policies.map(\.id) == ["p1"],
      shown.connections.first?.id == "github", shown.importHosts.map(\.id) == ["h1"],
      shown.sharing?.mode == "on", shown.archived.map(\.id) == ["conv_old"], pwOK == true,
      web == [.mcp], signedOut == 1, opened == ["conv_old"], resetPW == "fresh", inviteLink != nil,
      addedOK == true, added["name"] as? String == "New", goneOK == false,
      toggled["enabled"] as? Bool == false)
  }
  @Test func containerSidebarRequestsMultiServerAndRouting() async throws {
    let pageSrv = server()
    let page = try await openPage(pageSrv)
    let (screen, pageNav, pageConn) = (page.screen, page.nav, page.conn)
    defer { screen.close() }
    try await screen.expectShows("Signed in as")
    #expect(!pageSrv.has("GET", Self.mcp))
    func mcpRow() -> (NSTableView, Int)? {
      guard let list: NSTableView = screen.view(visible: false) else { return nil }
      return (0..<list.numberOfRows).first {
        list.rowView(atRow: $0, makeIfNecessary: false).map {
          (try? screen.shownText(under: $0).contains(ServerSettingsPane.mcp.title)) == true
        } ?? false
      }.map { (list, $0) }
    }
    await screen.wait("mcp row") { mcpRow() != nil }
    let (list, idx) = try req(mcpRow())
    let rect = list.convert(list.rect(ofRow: idx), to: screen.activeWindow.contentView)
    try screen.click(CGPoint(x: rect.midX, y: rect.midY))
    try await screen.expectShows("Docs")
    try chk(!screen.shows("Signed in as"))
    for (pane, path) in [
      (ServerSettingsPane.harnesses, "/v1/harnesses"), (.customAgents, "/v1/agents"),
    ] {
      pageNav.show(.server(url: nil, pane: pane))
      await screen.wait { pageSrv.has("GET", path) }
    }
    pageNav.show(.server(url: nil, pane: .account))
    await screen.pause(.milliseconds(150))
    try await screen.expectShows("Signed in as")
    SystemSideEffects.answer(alert: .alertSecondButtonReturn, for: screen.window)
    let signOut = try req(
      screen.drawnViews.lazy.compactMap { $0 as? NSButton }.first {
        !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled
          && [$0.accessibilityIdentifier(), $0.accessibilityLabel(), $0.title].contains("Sign Out…")
      })
    signOut.scrollToVisible(signOut.bounds)
    try screen.click(signOut)
    await screen.wait("sign out", timeout: .seconds(15)) { !pageConn.isSignedIn }
    let mSrv = server()
    let mOther = try await signedInStore(mSrv, url: "http://127.0.0.1:7777")
    mSrv.routeAll(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":false}"#])
    let multi = try await openPage(server(), also: mOther)
    defer { multi.screen.close() }
    let hasMem = {
      ServerSettingsContainer.searchablePanes(
        navigator: multi.nav, connections: [multi.conn, mOther]
      ).contains(.members)
    }
    await multi.screen.wait("members", hasMem)
    multi.nav.show(.server(url: "HTTP://127.0.0.1:7777/", pane: .mcp))
    await multi.screen.wait { mSrv.has("GET", Self.mcp) }
    chk(
      ServerSettingsContainer.searchServerURL(
        navigator: multi.nav, connections: [multi.conn, mOther])
        == mOther.connectedServer?.baseUrl, !hasMem())
    typealias Nav = SettingsNavigator
    let nav2 = Nav()
    let takenReq = run(nav2) {
      $0.show(.server(url: "https://a.example.com", pane: .importSessions))
    }.takeServerRequest()
    chk(
      Nav().tab == Nav.generalTab, nav2.tab == Nav.serversTab,
      takenReq?.url == "https://a.example.com", takenReq?.pane == .importSessions,
      nav2.takeServerRequest() == nil,
      run(nav2) { $0.show(.tab(Nav.terminalTab)) }.tab == Nav.terminalTab)
    for item in [
      RouteExpect(
        dest: .tab(Nav.appearanceTab), scene: localBase, url: localBase, page: .app(.appearance)),
      RouteExpect(dest: .tab(Nav.generalTab), scene: localBase, url: localBase, page: nil),
      RouteExpect(
        dest: .server(url: "https://b.example.com", pane: .importSessions), scene: localBase,
        url: "https://b.example.com", page: .server(.importSessions)),
      RouteExpect(dest: .server(url: nil, pane: nil), scene: localBase, url: localBase, page: nil),
      RouteExpect(dest: .server(url: nil, pane: .git), scene: nil, url: nil, page: .server(.git)),
    ] {
      let route = PhoneSettingsRoute(item.dest, sceneServer: item.scene)
      chk(route.serverURL == item.url, route.page == item.page)
    }
    let router = PhoneSettingsRouter()
    router.sceneServer = { localBase }
    try req(router.openAt)(.server(url: nil, pane: .archived))
    chk(router.isPresented, router.path.isEmpty)
    for _ in 0..<2 { router.screenAppeared() }
    chk(
      router.path == [.server(.archived)], router.navigator.takeServerRequest()?.url == localBase,
      run(router) { $0.appearance.open?() }.path == [.app(.appearance)],
      run(router) { $0.screen.open?() }.path.isEmpty,
      run(router) { $0.notifications.open?() }.path == [.app(.notifications)])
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
      let ctx = mod(NativeViewContext()) { $0.presentationAnchor = self }
      if let content { panel.update(content, in: ctx) } else { content = panel.makeView(in: ctx) }
    }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

@Suite("Workspace panel", .serialized, .timeLimit(.minutes(1))) struct WorkspacePanelTests {
  init() {
    SystemSideEffects.install()
    SystemSideEffects.reset()
    for key in ["workspace.fileViewMode", "workspace.showsComments"] {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }
  @Test func documentTabsContextMenuAskSlotsExportAndDownload() async throws {
    let (store, workspace) = (
      try await Fix.store(), WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    )
    await workspace.open(.file(path: "src/main.rs", line: nil))
    await workspace.open(.diff(path: "src/lib.rs"))
    let screen = openWin(DocumentPanel(workspace: workspace, composer: store.composer), 760, 520)
    defer { screen.close() }
    await screen.pause()
    let fileID = "inspector-document-file:src/main.rs"
    try screen.click(try screen.center(of: fileID))
    await screen.wait { workspace.document?.tabID == "file:src/main.rs" }.pause()
    try screen.click(try screen.center(of: "inspector-close-document-diff:src/lib.rs"))
    await screen.wait { workspace.openDocuments.count == 1 }.pause()
    try screen.click(try screen.center(of: "inspector-tab-files"))
    await screen.wait { workspace.document == nil }
    try chk(screen.shows("Files"))
    await workspace.open(.diff(path: "src/lib.rs"))
    for (title, check): (String, () -> Bool) in [
      ("Close Other Tabs", { workspace.openDocuments.count == 1 }),
      ("Close All Tabs", { workspace.openDocuments.isEmpty && workspace.document == nil }),
    ] {
      await screen.pause()
      try screen.choose(
        title, in: try req(try screen.contextMenu(at: try screen.center(of: fileID))))
      await wait(title, check)
    }
    await workspace.open(.file(path: "src/main.rs", line: nil))
    await screen.pause()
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
  @Test func bulkEditsSlotsExportAndDownload() async throws {
    let source = SampleWorkspaceDataSource()
    let (dirty, paths) = (
      WorkspaceBrowserModel(source: source),
      [WorkspaceSamples.mainFile.path, WorkspaceSamples.libFile.path]
    )
    for path in paths {
      await dirty.open(.file(path: path, line: nil))
      let editor = try req(dirty.editors[path])
      (editor.autosaveDelay, editor.text) = (nil, editor.text + "\nEdited")
    }
    let keep = WorkspaceDocument.diff(path: WorkspaceSamples.mainDiff.path)
    await dirty.open(keep)
    source.failures["#save"] = WorkspaceFailure(.forbidden, message: "Read only")
    await dirty.closeDocuments(except: keep.tabID)
    chk(dirty.pendingClose != nil)
    await dirty.finishPendingClose(saving: true)
    chk(dirty.openDocuments.count == 3, Set(dirty.unsavedPaths) == Set(paths))
    await dirty.closeDocuments(except: keep.tabID)
    await dirty.finishPendingClose(saving: false)
    let sess = try await signedInSession(threeSessionServer())
    sess.open("conv_a")
    let (terms, termRes) = (
      try req(sess.terminalStores["conv_a"]), Fix.terminal("terminal_a", label: "zsh 1")
    )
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
    let menu = try req(slots.slots.openNew)()
    for item in menu.flatMap(\.items) { item.action() }
    let docWS = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await docWS.open(.file(path: "README.md", line: nil))
    let docs = WorkspacePanelSlots.documents(docWS, actions: .none)
    let mdScreen = openWin(docs.content, 700, 500)
    defer { mdScreen.close() }
    await mdScreen.pause(.milliseconds(100))
    let previewText = try mdScreen.shownText()
    docs.showPanel()
    chk(
      dirty.openDocuments == [keep], dirty.unsavedPaths.isEmpty,
      menu.map(\.id) == ["chat", "new", "running", "browser"],
      opened == ["side chat", "harness", "new zsh", "terminal terminal_a", "browser"],
      !previewText.isEmpty, docWS.document == nil)
    try await withTempDir("WorkspaceExportDownload") { dir in
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let export = WorkspaceFileExport(directory: dir)
      let first = try export.write(WorkspaceFileContents(path: "a.txt", data: Data("a".utf8)))
      let second = try export.write(WorkspaceFileContents(path: "a.txt", data: Data("b".utf8)))
      try chk(
        first != second, !FileManager.default.fileExists(atPath: first.path(percentEncoded: false)),
        String(contentsOf: second, encoding: .utf8) == "b",
        WorkspaceFileExport.fileName(of: "src/main.rs") == "main.rs",
        WorkspaceFileExport.fileName(of: "") == "file")
      #expect(throws: WorkspaceFileExport.Failure.truncated(name: "big.bin")) {
        try export.write(WorkspaceFileContents(path: "big.bin", data: Data([1]), truncated: true))
      }
      #if os(macOS)
        defer { SystemSideEffects.reset() }
        let (picked, never) = (dir.appending(path: "picked.rs"), dir.appending(path: "never.rs"))
        SystemSideEffects.answer(panel: .OK, panelURL: picked)
        var reports: [String] = []
        let dlSource = SampleWorkspaceDataSource()
        await WorkspaceFileSaver.save(WorkspaceSamples.mainFile.path, from: dlSource) {
          reports.append($0)
        }
        chk(
          reports.isEmpty, SystemSideEffects.record.panelCount == 1,
          FileManager.default.contents(atPath: picked.path)
            == (try await dlSource.download(WorkspaceSamples.mainFile.path).data))
        SystemSideEffects.reset()
        SystemSideEffects.answer(panel: .cancel, panelURL: never)
        let failing = SampleWorkspaceDataSource(failures: [
          "a/file": WorkspaceFailure(.unavailable, message: "")
        ])
        await WorkspaceFileSaver.save("a/file", from: failing) { reports.append($0) }
        await WorkspaceFileSaver.download("a/file", from: failing, to: never) { reports.append($0) }
        let remote = WorkspaceActionsAdapter.actions(
          WorkspaceBrowserModel(source: failing), mention: nil, report: { _ in })
        chk(
          reports.count == 1, !FileManager.default.fileExists(atPath: never.path),
          remote.download != nil, remote.reveal == nil)
      #endif
    }
  }
}

@Suite("Pull request panel", .serialized, .timeLimit(.minutes(1))) struct PullRequestPanelTests {
  private static let (prURL, ghPath, wsPrefix) = (
    TestJSON.prURL, TestJSON.ghPath, TestJSON.wsPrefix
  )
  private static let imgURL =
    "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"
  private func prServer() -> ScriptedServer {
    let srv = ScriptedServer()
    srv.routeAll([
      "/v1/info": #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true}"#,
      "/v1/sessions/conv_a/pull-requests":
        #"{"object":"list","data":[],"has_more":false,"synced":true}"#,
      Self.ghPath: TestJSON.prInfo, "\(Self.ghPath)/diff": TestJSON.prPatch,
      "\(Self.ghPath)/changes":
        #"{"object":"list","data":[{"path":"a.txt","name":"a.txt","status":"modified","lines_added":1,"lines_removed":1}],"has_more":false}"#,
      "\(Self.ghPath)/merge-options": #"{"methods":["squash","merge"],"default":"merge"}"#,
      "\(Self.ghPath)/labels": #"{"data":[{"name":"bug","color":"d73a4a"}],"has_more":false}"#,
      "\(Self.ghPath)/reviewers":
        #"{"data":[{"login":"ann","kind":"user","name":"Ann"},{"login":"core","kind":"team"}]}"#,
      "POST \(Self.ghPath)/prs": TestJSON.prInfo,
      "POST \(Self.ghPath)/labels": #"{"labels":[{"name":"bug","color":"d73a4a"}]}"#,
      "POST \(Self.ghPath)/reviewers":
        #"{"reviewers":[{"login":"ann","kind":"user","state":"PENDING"}]}"#,
      "POST \(Self.ghPath)/merge": "{}", "POST \(Self.ghPath)/disable-auto-merge": "{}",
      "POST \(Self.ghPath)/comments": #"{"comment":{"author":"me","body":"hi","url":"c"}}"#,
    ])
    srv.fail("/v1/sessions/conv_a/pull-requests", method: "DELETE", status: 422, detail: "refused")
    return srv
  }
  private func panel(_ srv: ScriptedServer) async throws -> SessionPanelStore {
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
    let watching = Task { await (try? req(extras(store, edit: false).actions.watch))?(false) }
    await wait { store.watchers[.panel] == 1 }
    watching.cancel()
    await wait { store.watchers.isEmpty }
    let acts = extras(store).actions
    acts.unlink?(Self.prURL)
    await wait { store.editError != nil }
    acts.dismissError?()
    acts.select?(Self.prURL)
    await wait { store.files.value != nil }
    func diffText() throws -> [String] {
      let win = openWin(try req(extras(store).changes)(nil, .init()), 600, 400)
      defer { win.close() }
      return try win.shownText()
    }
    #expect(try diffText().contains { $0.contains("a.txt") })
    let before = srv.hits(Self.ghPath, "GET")
    acts.refresh?()
    await wait { srv.hits(Self.ghPath, "GET") > before }
    acts.loadLabels?()
    acts.loadReviewers?()
    acts.loadMergeMethods?()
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
    var results: [Bool] = []
    acts.setLabel?("bug", true)
    acts.setReviewer?("no such reviewer", true)
    acts.setReviewer?(PullRequestDetailAdapter.reviewerID(login: "ann", kind: .user), true)
    acts.comment?("hi") { results.append($0) }
    acts.merge?("no such method")
    acts.merge?("squash")
    acts.link?(Self.prURL) { results.append($0) }
    acts.disableAutoMerge?()
    await wait {
      ["labels", "reviewers", "merge", "disable-auto-merge"].allSatisfy {
        srv.has("POST", "\(Self.ghPath)/\($0)")
      } && results.count == 2
    }
    let roActs = extras(store, edit: false).actions
    acts.showList?()
    chk(
      labels.map(\.title) == ["bug"], reviewers.map(\.title) == ["ann", "core"],
      reviewers.map(\.systemImage) == ["person", "person.2"],
      methods.map(\.id) == ["merge", "squash"], results.first == true,
      srv.hits("\(Self.ghPath)/reviewers", "POST") == 1,
      srv.hits("\(Self.ghPath)/merge", "POST") == 1, roActs.merge == nil, roActs.comment == nil,
      roActs.select != nil, store.openPullRequest == nil, extras(store).changes == nil)
    for (body, status, empty, exp) in [
      (#"{"detail":"The host could not read the diff"}"#, 500 as UInt16, false, "could not read"),
      (
        #"{"object":"session.github.pr_diff","patch":"","unavailable_reason":"pr_outside_workspace"}"#,
        200, false, "outside this workspace"
      ),
      (#"{"object":"session.github.pr_diff","patch":""}"#, 200, true, "No changes vs base."),
    ] {
      srv.json("\(Self.ghPath)/diff", body, status)
      if empty { srv.list("\(Self.ghPath)/changes", []) }
      if store.openPullRequest == nil {
        await store.showPullRequest(Self.prURL)
      } else {
        await store.reloadDetail()
      }
      #expect(try diffText().contains { $0.contains(exp) })
    }
  }
  @Test func hostV2ReviewsCompletionsLifecycleImagesAndBaseRemotes() async throws {
    let v2Srv = prServer()
    v2Srv.json(
      "/v1/info",
      #"{"single_user":true,"accounts_enabled":false,"session_pull_requests":true,"features":{"workspace_sidebar_v2":true,"pull_requests_v2":true,"workspace_api_server_access":true}}"#
    )
    v2Srv.routeAll(
      [
        Self.wsPrefix + "GetCapabilities":
          #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","GetPendingReview","SubmitPendingReview","DiscardPendingReview","SetPullRequestDraft","SetPullRequestState","GetPullRequestNativeStack","GetPullRequestStack","SearchCompletions","ReadPullRequestImage"]}"#,
        Self.wsPrefix + "GetPullRequestNativeStack":
          #"{"payload":{"object":"pull_request_native_stack","supported":false}}"#,
        Self.wsPrefix + "GetPullRequest": "{\"payload\":\(TestJSON.prInfo)}",
        Self.wsPrefix + "GetPendingReview":
          #"{"payload":{"object":"session.github.pr_pending_review","head_sha":"abc","review":{"id":"review-a","body":"","commit_oid":"abc","comment_count":4,"read_count":0},"threads":[],"unplaced":[],"complete":false}}"#,
        Self.wsPrefix + "GetPullRequestStack":
          #"{"payload":{"object":"session.github.pr_stack","pr_url":"\#(Self.prURL)","truncated":true,"members":[{"pr_url":"\#(Self.prURL)","number":7,"title":"Current","state":"OPEN","is_draft":false}]}}"#,
        Self.wsPrefix + "SearchCompletions":
          #"{"payload":{"kind":"reference","pull_requests":[{"url":"\#(Self.prURL)","number":7,"title":"Notes","state":"OPEN"}]}}"#,
      ], method: "POST")
    v2Srv.post(Self.wsPrefix + "SetPullRequestDraft", "{}", 500)
    let b64 =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    let pixel = try req(Data(base64Encoded: b64))
    func env(_ flg: UInt8, _ str: String) throws -> Data {
      let bytes = Data(str.utf8)
      return Data([flg, 0, 0, 0, try req(UInt8(exactly: bytes.count))]) + bytes
    }
    let imgPath = Self.wsPrefix + "ReadPullRequestImage"
    v2Srv.route(
      imgPath, method: "POST",
      HttpResponse(
        status: 200, headers: [HttpHeader(name: "Content-Type", value: "application/connect+json")],
        body: try env(
          0, #"{"metadata":{"contentType":"image/png","size":"\#(pixel.count)"},"data":"\#(b64)"}"#
        ) + env(2, "{}")))
    let (initial, defs) = (try await panel(v2Srv), try scratchDefaults())
    let v2Store = SessionPanelStore(
      sessionID: "conv_a", core: initial.core, preferences: defs,
      writeHolds: PullRequestWriteHolds(defaults: defs))
    let owner = PullRequestViewedScope(server: "https://example.org", user: "owner")
    v2Store.viewedScope = { owner }
    await v2Store.showPullRequest(Self.prURL)
    let reviewWin = openWin(try req(extras(v2Store).pendingReview), 350, 100)
    defer { reviewWin.close() }
    let (showsCount, review, search) = (
      try reviewWin.shows("Finish review · 4"), try req(v2Store.pendingReview.value?.review),
      try req(extras(v2Store).markdownSearch)
    )
    let (searchRes, reopenOK) = await (
      search.search(true, "note").map(\.insert), v2Store.changeLifecycle(.reopen, on: Self.prURL)
    )
    await v2Store.refreshPullRequestStack()
    let (stack, draftOK) = try await (
      req(try req(v2Store.pullRequestStack.value)),
      v2Store.changeLifecycle(.makeDraft, on: Self.prURL)
    )
    chk(
      showsCount, v2Store.canSubmitReview(review, event: .comment, body: ""),
      !v2Store.canSubmitReview(review, event: .requestChanges, body: ""), searchRes == ["#7"],
      extras(v2Store, edit: false).markdownSearch == nil,
      v2Store.offeredLifecycleChanges == [.makeDraft, .close], !reopenOK, !stack.native,
      stack.partial, !draftOK, v2Store.hasUnconfirmedPullRequestWrite)
    v2Srv.post(
      Self.wsPrefix + "GetPullRequest",
      "{\"payload\":\(TestJSON.prInfo.replacingOccurrences(of: #""head_sha":"abc""#, with: #""is_draft":true,"head_sha":"abc""#))}"
    )
    await v2Store.reloadDetail()
    let scope = try req(v2Store.imageScope(for: Self.prURL))
    let readImg = {
      try await v2Store.readPullRequestImage(Self.imgURL, on: Self.prURL, scope: scope)
    }
    let loadedImg = try await readImg()
    let panelWin = openWin(
      PullRequestsPanel(
        state: .loading, extras: extras(v2Store, edit: false), open: nil, refresh: nil
      ).makeView(), 700, 850)
    defer { panelWin.close() }
    await wait { v2Srv.hits(imgPath, "POST") == 2 }
    let gate = v2Srv.hold(imgPath, method: "POST")
    defer { gate.release() }
    let pending = Task { try await readImg() }
    await wait { gate.arrivals == 1 }
    v2Store.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "viewer") }
    gate.release()
    await #expect(throws: CancellationError.self) { try await pending.value }
    await #expect(throws: CoreError.self) { try await readImg() }
    v2Store.hostPullRequestMethods = .loaded([])
    v2Store.showPullRequestList()
    let offered =
      #"{"available":true,"provider":"github","capabilities":{"base_remote_selection":true},"workspace_base_remotes":[{"name":"origin","repository":"example/fork","selected":false},{"name":"upstream","repository":"example/app","selected":true}]}"#
    let remSrv = prServer()
    remSrv.json(Self.ghPath, offered)
    let rem = try await panel(remSrv)
    rem.viewedScope = { owner }
    await rem.reloadPullRequests()
    let origin = try req(rem.workspaceBaseRemotes.first)
    let applied = offered.replacingOccurrences(of: #""selected":true"#, with: #""selected":false"#)
      .replacingOccurrences(
        of: #"example/fork","selected":false"#, with: #"example/fork","selected":true"#)
    remSrv.post(Self.ghPath + "/preferences", applied)
    await rem.setBaseRemote(origin)
    let pref = try remSrv.lastBody("POST", Self.ghPath + "/preferences") as? [String: String]
    remSrv.json(Self.ghPath, applied)
    await rem.reloadPullRequests()
    chk(
      !v2Store.hasUnconfirmedPullRequestWrite,
      v2Store.offeredLifecycleChanges == [.markReady, .close], loadedImg == pixel,
      await search.search(true, "note").isEmpty,
      extras(rem).baseRemotes.map(\.id) == ["origin", "upstream"],
      extras(rem, edit: false).baseRemotes.isEmpty,
      extras(rem, sandbox: .asleep).baseRemotes.isEmpty, pref == ["remote": "origin"],
      rem.workspaceBaseRemotes.filter(\.selected).map(\.name) == ["origin"])
    rem.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "other") }
    await rem.setBaseRemote(origin)
    chk(rem.workspaceBaseRemotes.isEmpty, remSrv.hits(Self.ghPath + "/preferences", "POST") == 1)
  }
}
