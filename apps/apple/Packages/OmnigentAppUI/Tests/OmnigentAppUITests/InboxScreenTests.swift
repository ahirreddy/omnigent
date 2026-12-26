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
  private static let titles = "/v1/settings/session-title-instructions"
  private static let advisor = "/v1/proactive-agent/settings"
  private static let info =
    #"{"single_user":false,"accounts_enabled":true,"login_url":"/auth/login","enabled_connections":["mcp","github"],"archive_worktree_cleanup":true,"agent_install":true,"session_title_instructions":true,"proactive_agent_available":true}"#
  private func server() -> ScriptedServer {
    let srv = ScriptedServer()
    srv.routeAll([
      Self.titles: #"{"instructions":"Use French.","max_chars":4000}"#,
      "PUT \(Self.titles)": #"{"instructions":"Use English.","max_chars":4000}"#,
      Self.advisor: #"{"workspace_enabled":true,"user_enabled":true,"enabled":true}"#,
      "PUT \(Self.advisor)/me": #"{"workspace_enabled":true,"user_enabled":false,"enabled":false}"#,
      "POST /auth/users/me/password": "{}",
    ])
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
    await store.loadInfo()
    var signedOut = 0
    let acts = ServerSettingsWiring(
      store: store, connection: conn, signOut: { _ in signedOut += 1 }
    ).actions()
    for pane in ServerSettingsPane.allCases { acts.load?(pane) }
    await wait {
      store.titleInstructions.value != nil && conn.pages?.feeds.advisor.settings.value != nil
    }
    let shown = ServerSettingsAdapter.state(
      store, servers: [], advisor: conn.pages?.feeds.advisor)
    let pwOK = await acts.changePassword?("old-password", "new-password-1")
    let savedTitle = await acts.saveTitleInstructions?("Use English.")
    acts.advisor.setEnabled?(false)
    try req(acts.signOut)()
    await wait { srv.has("PUT", "\(Self.advisor)/me") }
    let serverPanes = ServerSettingsAdapter.panes(store.info.value)
    chk(
      shown.errorMessage == nil, serverPanes.contains(.members), serverPanes.contains(.sessions),
      shown.titleInstructions == .ready(saved: "Use French.", maxChars: 4000), pwOK == true,
      savedTitle == true, signedOut == 1,
      ServerSettingsContainer.embeddedWebPath(
        for: .harnesses, focus: HarnessSettingsFocus(harness: "codex", hostID: "h1"))
        == "/settings/harnesses/codex?host=h1",
      ServerSettingsContainer.embeddedWebPath(for: .mcp) == "/settings/mcp",
      ServerSettingsContainer.embeddedWebPath(for: .account) == nil,
      ServerSettingsContainer.embeddedWebPath(for: .sessions) == nil,
      ServerSettingsContainer.embeddedWebPath(for: .advisor) == nil,
      ServerSettingsContainer.embeddedWebPath(for: .git) == nil)
  }
  @Test func containerSidebarRequestsMultiServerAndRouting() async throws {
    let pageSrv = server()
    let page = try await openPage(pageSrv)
    let (screen, pageNav, pageConn) = (page.screen, page.nav, page.conn)
    defer { screen.close() }
    try await screen.expectShows("Signed in as")
    #expect(!pageSrv.has("GET", Self.titles))
    func sessionsRow() -> (NSTableView, Int)? {
      guard let list: NSTableView = screen.view(visible: false) else { return nil }
      return (0..<list.numberOfRows).first {
        list.rowView(atRow: $0, makeIfNecessary: false).map {
          (try? screen.shownText(under: $0).contains(ServerSettingsPane.sessions.title)) == true
        } ?? false
      }.map { (list, $0) }
    }
    await screen.wait("sessions row") { sessionsRow() != nil }
    let (list, idx) = try req(sessionsRow())
    let rect = list.convert(list.rect(ofRow: idx), to: screen.activeWindow.contentView)
    try screen.click(CGPoint(x: rect.midX, y: rect.midY))
    try await screen.expectShows("11 / 4000 characters")
    try chk(!screen.shows("Signed in as"))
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
    multi.nav.show(.server(url: "HTTP://127.0.0.1:7777/", pane: .sessions))
    await multi.screen.wait { mSrv.has("GET", Self.titles) }
    chk(
      ServerSettingsContainer.searchServerURL(
        navigator: multi.nav, connections: [multi.conn, mOther])
        == mOther.connectedServer?.baseUrl, !hasMem())
    typealias Nav = SettingsNavigator
    let nav2 = Nav()
    let takenReq = applying(nav2) {
      $0.show(.server(url: "https://a.example.com", pane: .importSessions))
    }.takeServerRequest()
    chk(
      Nav().tab == Nav.generalTab, nav2.tab == Nav.serversTab,
      takenReq?.url == "https://a.example.com", takenReq?.pane == .importSessions,
      nav2.takeServerRequest() == nil,
      applying(nav2) { $0.show(.tab(Nav.terminalTab)) }.tab == Nav.terminalTab)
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
      applying(router) { $0.appearance.open?() }.path == [.app(.appearance)],
      applying(router) { $0.screen.open?() }.path.isEmpty,
      applying(router) { $0.notifications.open?() }.path == [.app(.notifications)])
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
