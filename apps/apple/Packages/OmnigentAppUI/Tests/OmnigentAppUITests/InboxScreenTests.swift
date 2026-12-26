import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTerminalStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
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
  @Test func workspaceFileExportWritesAndReplacesCleanly() throws {
    try withTempDir("WorkspaceExportDownload") { dir in
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let export = WorkspaceFileExport(directory: dir)
      let first = try export.write(Data("a".utf8), path: "a.txt")
      let second = try export.write(Data("b".utf8), path: "a.txt")
      try chk(
        first != second, !FileManager.default.fileExists(atPath: first.path(percentEncoded: false)),
        String(contentsOf: second, encoding: .utf8) == "b",
        WorkspaceFileExport.fileName(of: "src/main.rs") == "main.rs",
        WorkspaceFileExport.fileName(of: "") == "file")
    }
  }
}
