import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI

// MARK: - Screen Wiring

/// What a server with every settings page says about itself. Read after connecting, since the
/// default fake is a local server and these accounts would change how it signs in.
let everyPageInfo =
  #"{"single_user":false,"accounts_enabled":true,"login_url":"/auth/login","enabled_connections":["mcp","github"],"archive_worktree_cleanup":true}"#

/// A server with every settings page on it, as an administrator.
func settingsServer() -> AppServer {
  let server = AppServer()
  server.route(
    "/auth/users",
    .json(#"{"users":[{"id":"bob@example.com","is_admin":false,"created_at":1700000000.5}]}"#))
  server.route("/auth/users/bob@example.com", method: "DELETE", .json("{}"))
  server.route(
    "/auth/users/bob@example.com/reset", method: "POST",
    .json(#"{"id":"bob@example.com","new_password":"fresh"}"#))
  server.route("/auth/users/me/password", method: "POST", .json("{}"))
  server.route(
    "/v1/policies", method: "GET",
    .json(#"{"object":"list","data":[{"id":"p1","name":"Ask","handler":"a.b","enabled":true}]}"#))
  server.route(
    "/v1/policies/p1", method: "PATCH",
    .json(#"{"id":"p1","name":"Ask","handler":"a.b","enabled":false}"#))
  server.route("/v1/policies/p1", method: "DELETE", .json("{}"))
  server.route(
    "/v1/policies", method: "POST",
    .json(#"{"id":"p2","name":"New","handler":"a.b","enabled":true}"#))
  server.route(
    "/v1/policy-registry",
    .json(
      #"{"object":"list","data":[{"handler":"a.b","kind":"factory","name":"Ask","description":"Asks","params_schema":{"type":"object","properties":{}}}]}"#
    ))
  routeServicesAndArchive(server)
  return server
}

/// Sharing, MCP, integrations, import and archived sessions.
private func routeServicesAndArchive(_ server: AppServer) {
  let sharing =
    #"{"object":"sharing","sharing_mode":"on","editable":true,"options":["on","off"],"public_sharing_enabled":false,"public_sharing_editable":true,"default_public_sessions":"off","default_public_sessions_editable":true,"default_public_sessions_options":["off","all"]}"#
  server.route("/v1/sharing", method: "GET", .json(sharing))
  server.route("/v1/sharing", method: "PUT", .json(sharing))
  server.route(
    "/v1/mcp-registry/services",
    .json(
      #"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false},{"id":"empty","title":"Empty","auth":"bearer","connected":true},{"id":"bad","title":"Bad","auth":"bearer","connected":true}],"has_more":false}"#
    ))
  server.route(
    "/v1/mcp-registry/services/docs/connection", method: "PUT", .json(#"{"connected":true}"#))
  server.route(
    "/v1/mcp-registry/services/docs/connection", method: "DELETE", .json(#"{"connected":false}"#))
  server.route(
    "/v1/mcp-registry/services/docs/test", method: "POST", .json(#"{"tools":["read","write"]}"#))
  server.route("/v1/mcp-registry/services/empty/test", method: "POST", .json(#"{"tools":[]}"#))
  server.route(
    "/v1/mcp-registry/services/bad/test", method: "POST", .json(#"{"detail":"no"}"#, status: 500))
  server.route(
    "/v1/connections/github/status", .json(#"{"enabled":true,"connected":true,"login":"octocat"}"#))
  server.route("/v1/connections/github/disconnect", method: "POST", .json("{}"))
  server.route(
    "/v1/hosts", .json(#"{"hosts":[{"host_id":"h1","name":"Mac","status":"online"}]}"#))
  server.route(
    "/v1/imports/local", method: "POST",
    .json(#"{"imported":2,"already_imported":1,"failed":0,"sessions":[]}"#))
  server.route(
    "/v1/sessions",
    .json(
      #"{"object":"list","data":[\#(sessionRow("conv_old", host: "h1", workspace: "/w", updatedAt: 5, archived: true))],"has_more":false}"#
    ))
  server.route("/v1/sessions/conv_old", method: "DELETE", .json("{}"))
  server.route("/v1/sessions/conv_old", method: "PATCH", .json("{}"))
  server.route(
    "/v1/sessions/conv_old", method: "GET",
    .json(sessionRow("conv_old", host: "h1", workspace: "/w", updatedAt: 5, archived: true)))
}

/// Each control in a server's settings reaches the server.
@MainActor
@Suite("Server settings wiring", .timeLimit(.minutes(1)))
struct ServerSettingsWiringTests {
  private final class Calls {
    var web: [ServerSettingsPane] = []
    var signedOut = 0
    var opened: [String] = []
  }

  private func wired(_ server: AppServer = settingsServer(), info: String = everyPageInfo)
    async throws -> (ServerSettingsWiring, Calls)
  {
    let connection = try await signedInStore(server)
    server.route("/v1/info", .json(info))
    server.route("/v1/me", .json(#"{"user_id":"ada","is_admin":true}"#))
    let store = try #require(connection.serverSettings())
    let calls = Calls()
    let wiring = ServerSettingsWiring(
      store: store, connection: connection, openSession: { calls.opened.append($0) },
      openWebSettings: { calls.web.append($0) }, signOut: { _ in calls.signedOut += 1 })
    await store.loadInfo()
    return (wiring, calls)
  }

  private func state(_ wiring: ServerSettingsWiring) -> ServerSettingsViewState {
    ServerSettingsAdapter.state(wiring.store, servers: [])
  }

  @Test(
    "Cold Settings search reads only the selected account and drops results for a replaced connection"
  )
  func searchBeforeOpeningServers() async throws {
    let server = settingsServer()
    let connection = try await signedInStore(server)
    let other = settingsServer()
    let replacement = try await signedInStore(other)
    server.route("/v1/info", .json(everyPageInfo))
    server.route("/v1/me", .json(#"{"user_id":"ada","is_admin":true}"#))
    let otherReads = other.requests("GET", "/v1/me").count
    let navigator = SettingsNavigator()
    func panes(_ connections: [ConnectionStore]) -> [ServerSettingsPane] {
      ServerSettingsContainer.searchablePanes(navigator: navigator, connections: connections)
    }
    #expect(panes([connection]).contains(.archived))
    #expect(!panes([connection]).contains(.members))
    await ServerSettingsContainer.loadSearchPanes(
      navigator: navigator, connections: [connection, replacement])
    #expect(panes([connection]).contains(.members))
    #expect(other.requests("GET", "/v1/me").count == otherReads)
    #expect(!panes([replacement]).contains(.members))
    #expect(panes([]).isEmpty)
    server.route("/v1/me", .json(#"{"user_id":"ada","is_admin":false}"#))
    await ServerSettingsContainer.loadSearchPanes(navigator: navigator, connections: [connection])
    #expect(!panes([connection]).contains(.members))
  }

  @Test("Each pane reads what it shows")
  func panesLoad() async throws {
    let (wiring, _) = try await wired()
    let actions = wiring.actions()
    for pane in ServerSettingsPane.allCases { actions.load?(pane) }
    try await eventually("every pane") {
      let store = wiring.store
      return store.mcpServices.value != nil && store.connections.value != nil
        && store.importHosts.value != nil && store.members.value != nil
        && store.policies.value != nil && store.policyRegistry.value != nil
        && store.sharing.value != nil && store.archived.value != nil
    }
    let shown = state(wiring)
    #expect(shown.errorMessage == nil)
    #expect(shown.mcpServices.map(\.id) == ["docs", "empty", "bad"])
    #expect(shown.members.map(\.id) == ["bob@example.com"])
    #expect(shown.policies.map(\.id) == ["p1"])
    #expect(shown.connections.first?.id == "github")
    #expect(shown.importHosts.map(\.id) == ["h1"])
    #expect(shown.sharing?.mode == "on")
    #expect(shown.archived.map(\.id) == ["conv_old"])
  }

  @Test("MCP: connect sends the token, test reports its tools, disconnect removes it")
  func mcpControls() async throws {
    let server = settingsServer()
    let (wiring, calls) = try await wired(server)
    await wiring.load(.mcp)
    let actions = wiring.actions()
    let rows = state(wiring).mcpServices
    let docs = try #require(rows.first { $0.id == "docs" })
    #expect(await actions.connectMCP?(docs, "secret") == true)
    #expect(server.requests("PUT", "/v1/mcp-registry/services/docs/connection").count == 1)
    #expect(await actions.testMCP?(docs) == "Tools: read, write")
    let empty = try #require(rows.first { $0.id == "empty" })
    #expect(await actions.testMCP?(empty) == "Connected; no tools listed.")
    let bad = try #require(rows.first { $0.id == "bad" })
    #expect(await actions.testMCP?(bad)?.hasPrefix("Test failed: ") == true)
    actions.disconnectMCP?(docs)
    try await eventually("the disconnect") {
      !server.requests("DELETE", "/v1/mcp-registry/services/docs/connection").isEmpty
    }
    actions.openInBrowser?(.mcp)
    #expect(calls.web == [.mcp])
  }

  @Test("Account: a password change goes through; sign out appears for a login session")
  func account() async throws {
    let server = settingsServer()
    let (wiring, calls) = try await wired(server)
    let actions = wiring.actions()
    #expect(await actions.changePassword?("old-password", "new-password-1") == true)
    #expect(server.requests("POST", "/auth/users/me/password").count == 1)
    let signOut = try #require(actions.signOut, "this server has a login session")
    signOut()
    #expect(calls.signedOut == 1)
    actions.openSession?("conv_old")
    #expect(calls.opened == ["conv_old"])
  }

  @Test("Members: reset gives the new password, remove reaches the server, invite needs accounts")
  func members() async throws {
    let server = settingsServer()
    server.route(
      "/auth/invite", method: "POST",
      .json(
        #"{"token":"tok","register_url":"http://x/register?invite=tok","expires_at":1700000000,"is_admin":true}"#
      ))
    let (wiring, _) = try await wired(server)
    await wiring.load(.members)
    let actions = wiring.actions()
    let bob = try #require(state(wiring).members.first)
    #expect(await actions.resetPassword?(bob) == "fresh")
    actions.removeMember?(bob)
    try await eventually("the removal") {
      !server.requests("DELETE", "/auth/users/bob@example.com").isEmpty
    }
    let invite = await actions.invite?(true)
    #expect(server.requests("POST", "/auth/invite").count == 1)
    #expect(invite != nil)
  }

  @Test("Policies: add from the registry, toggle and delete")
  func policies() async throws {
    let server = settingsServer()
    let (wiring, _) = try await wired(server)
    await wiring.load(.policies)
    let actions = wiring.actions()
    let entry = try #require(wiring.store.policyRegistry.value?.first)
    #expect(await actions.addPolicy?(entry, "New", [:]) == true)
    #expect(try server.posted("/v1/policies").first?["name"] as? String == "New")
    let unknown = PolicyTemplate(
      id: "gone", name: "Gone", detail: "", suggestedName: "", params: [])
    #expect(await actions.addPolicy?(unknown, "x", [:]) == false, "not in the registry any more")
    let row = try #require(state(wiring).policies.first)
    actions.setPolicyEnabled?(row, false)
    try await eventually("the toggle") { !server.requests("PATCH", "/v1/policies/p1").isEmpty }
    #expect(try server.patched("/v1/policies/p1").first?["enabled"] as? Bool == false)
    actions.deletePolicy?(row)
    try await eventually("the delete") { !server.requests("DELETE", "/v1/policies/p1").isEmpty }
  }

  @Test("Sharing sends only what changed; archived sessions unarchive and delete")
  func sharingAndArchived() async throws {
    let server = settingsServer()
    let (wiring, _) = try await wired(server)
    await wiring.load(.sharing)
    await wiring.load(.archived)
    let actions = wiring.actions()
    actions.changeSharing?(.publicSharing(true))
    try await eventually("the sharing change") { !server.requests("PUT", "/v1/sharing").isEmpty }
    actions.unarchive?(["conv_old"])
    try await eventually("the unarchive") {
      !server.requests("PATCH", "/v1/sessions/conv_old").isEmpty
    }
    actions.loadMoreArchived?()
    actions.delete?(["conv_old"])
    try await eventually("the delete") {
      !server.requests("DELETE", "/v1/sessions/conv_old").isEmpty
    }
  }
}

// MARK: - Container

/// Settings > Servers: which server and pane it shows, and what leaves the window.
@MainActor
@Suite("Server settings window", .serialized, .timeLimit(.minutes(1)))
struct ServerSettingsContainerTests {
  private final class Opened {
    var urls: [URL] = []
    var sessions: [String] = []
    var succeeds = true
  }

  private struct Page {
    let screen: OffscreenWindow<NSView>
    let navigator: SettingsNavigator
    let opened: Opened
    let connection: ConnectionStore
  }

  private func page(
    _ server: AppServer = settingsServer(), info: String = everyPageInfo,
    also other: ConnectionStore? = nil
  ) async throws -> Page {
    SystemSideEffects.install()
    let connection = try await signedInStore(server)
    server.route("/v1/info", .json(info))
    server.route("/v1/me", .json(#"{"user_id":"ada","is_admin":true}"#))
    let navigator = SettingsNavigator()
    let opened = Opened()
    let container = ServerSettingsContainer(
      connections: { [connection] + (other.map { [$0] } ?? []) },
      opener: ExternalURLOpener { url in
        opened.urls.append(url)
        return opened.succeeds
      },
      navigator: navigator,
      openSession: { _, id in opened.sessions.append(id) })
    let screen = OffscreenWindow(container.makeView(), width: 1000, height: 800)
    try await pause(screen, .milliseconds(100))
    return Page(screen: screen, navigator: navigator, opened: opened, connection: connection)
  }

  private func show(_ pane: ServerSettingsPane, url: String? = nil, on page: Page) async throws {
    page.navigator.show(.server(url: url, pane: pane))
    try await pause(page.screen, .milliseconds(150))
  }

  @Test("It opens on the first signed-in server, and a request moves it to a pane")
  func showsARequest() async throws {
    let page = try await page()
    defer { page.screen.close() }
    #expect(try page.screen.shows("Signed in as"))
    try await show(.mcp, on: page)
    #expect(page.navigator.serverRequest == nil, "the request was taken")
    try await settle(page.screen, untilShowing: "Docs")
    #expect(try !page.screen.shows("Signed in as"))
  }

  /// The middle of the sidebar row that draws `title`, once the sidebar has drawn it.
  private func rowPoint(titled title: String, on page: Page) async throws -> CGPoint {
    let screen = page.screen
    func row() -> (list: NSTableView, row: Int)? {
      guard let list = screen.allViews.lazy.compactMap({ $0 as? NSTableView }).first else {
        return nil
      }
      let row = (0..<list.numberOfRows).first { row in
        guard let view = list.rowView(atRow: row, makeIfNecessary: false) else { return false }
        return (try? screen.shownText(under: view).contains(title)) == true
      }
      return row.map { (list, $0) }
    }
    // A busy machine can draw the sidebar's rows a moment after the page.
    try await settle(screen, until: "a row titled \(title)") { row() != nil }
    let found = try #require(row(), "no row titled \(title)")
    let frame = found.list.convert(
      found.list.rect(ofRow: found.row), to: screen.activeWindow.contentView)
    return CGPoint(x: frame.midX, y: frame.midY)
  }

  @Test("Clicking a pane in the sidebar shows it and reads its data from the server")
  func clickingAPane() async throws {
    let server = settingsServer()
    let page = try await page(server)
    defer { page.screen.close() }
    try await settle(page.screen, untilShowing: "Signed in as")
    #expect(server.requests("GET", "/v1/mcp-registry/services").isEmpty)
    try page.screen.click(try await rowPoint(titled: ServerSettingsPane.mcp.title, on: page))
    try await settle(page.screen, untilShowing: "Docs")
    #expect(!server.requests("GET", "/v1/mcp-registry/services").isEmpty)
    #expect(try !page.screen.shows("Signed in as"))
  }

  @Test("A request can name another signed-in server, however its address is spelled")
  func anotherServer() async throws {
    let otherServer = settingsServer()
    let other = try await signedInStore(otherServer, url: "http://127.0.0.1:7777")
    otherServer.route("/v1/info", .json(everyPageInfo))
    otherServer.route("/v1/me", .json(#"{"user_id":"ada","is_admin":false}"#))
    let page = try await page(also: other)
    defer { page.screen.close() }
    func offersMembers() -> Bool {
      ServerSettingsContainer.searchablePanes(
        navigator: page.navigator, connections: [page.connection, other]
      ).contains(.members)
    }
    try await settle(page.screen, until: "the first server's Members result", offersMembers)
    #expect(otherServer.requests("GET", "/v1/mcp-registry/services").isEmpty)
    try await show(.mcp, url: "HTTP://127.0.0.1:7777/", on: page)
    try await settle(page.screen, until: "the other server's services") {
      !otherServer.requests("GET", "/v1/mcp-registry/services").isEmpty
    }
    #expect(
      ServerSettingsContainer.searchServerURL(
        navigator: page.navigator, connections: [page.connection, other])
        == other.connectedServer?.baseUrl)
    #expect(!offersMembers())
  }

  @Test("Sign Out signs the server out, and the page lets it go")
  func signingOut() async throws {
    let page = try await page()
    defer { page.screen.close() }
    // The pane reads the server as it opens; Sign Out is clicked where it rests.
    try await settle(page.screen, untilShowing: "Signed in as", contains: true)
    SystemSideEffects.answer(alert: .alertSecondButtonReturn, for: page.screen.window)
    try page.screen.clickSetting("Sign Out…")
    // The confirmation and the sign-out request can take seconds on a busy machine.
    try await settle(page.screen, until: "the sign out", timeout: .seconds(15)) {
      !page.connection.isSignedIn
    }
  }

  @Test("Harnesses and Custom Agents show over the server's own stores")
  func hostedPanes() async throws {
    let server = settingsServer()
    server.route("/v1/harnesses", .json(#"{"data":[{"id":"claude-native","label":"Claude"}]}"#))
    server.route("/v1/agents", .json(#"{"data":[],"has_more":false}"#))
    let page = try await page(
      server,
      info:
        #"{"single_user":true,"agent_install":true,"agent_detail":true,"agent_config_edit":true}"#

    )
    defer { page.screen.close() }
    try await show(.harnesses, on: page)
    try await settle(page.screen, until: "the harnesses") {
      !server.requests("GET", "/v1/harnesses").isEmpty
    }
    try await show(.customAgents, on: page)
    try await settle(page.screen, until: "the agents") {
      !server.requests("GET", "/v1/agents").isEmpty
    }
    #expect(page.navigator.serverRequest == nil)
  }
}

// MARK: - Adapter

@Suite("Settings navigation")
@MainActor
struct SettingsNavigatorTests {
  @Test("a server destination selects the Servers tab and leaves one request to take")
  func serverDestination() {
    let navigator = SettingsNavigator()
    #expect(navigator.tab == SettingsNavigator.generalTab)
    navigator.show(.server(url: "https://a.example.com", pane: .importSessions))
    #expect(navigator.tab == SettingsNavigator.serversTab)
    let request = navigator.takeServerRequest()
    #expect(request?.url == "https://a.example.com" && request?.pane == .importSessions)
    #expect(navigator.takeServerRequest() == nil)
    navigator.show(.tab(SettingsNavigator.terminalTab))
    #expect(navigator.tab == SettingsNavigator.terminalTab && navigator.serverRequest == nil)
  }
}

// MARK: - Phone Settings Router

@Suite("iPhone and iPad Settings routing")
@MainActor
struct PhoneSettingsRouterTests {
  private let scene = "http://127.0.0.1:6767"

  @Test("tabs push their page on the scene's server; General and Servers open the root")
  func tabs() {
    let cases: [(String, PhoneSettingsRoute.Page?)] = [
      (SettingsNavigator.appearanceTab, .app(.appearance)),
      (SettingsNavigator.notificationsTab, .app(.notifications)),
      (SettingsNavigator.terminalTab, .app(.terminal)),
      (SettingsNavigator.generalTab, nil),
      (SettingsNavigator.serversTab, nil),
      ("Phone", nil),
    ]
    for (tab, page) in cases {
      let route = PhoneSettingsRoute(.tab(tab), sceneServer: scene)
      #expect(route.serverURL == scene && route.page == page, "\(tab)")
    }
  }

  @Test("a server destination pushes its pane on its server, else the scene's")
  func serverPanes() {
    let other = PhoneSettingsRoute(
      .server(url: "https://b.example.com", pane: .importSessions), sceneServer: scene)
    #expect(other.serverURL == "https://b.example.com" && other.page == .server(.importSessions))
    let current = PhoneSettingsRoute(.server(url: nil, pane: nil), sceneServer: scene)
    #expect(current.serverURL == scene && current.page == nil)
    let signedOut = PhoneSettingsRoute(.server(url: nil, pane: .git), sceneServer: nil)
    #expect(signedOut.serverURL == nil && signedOut.page == .server(.git))
  }

  @Test("opening presents the screen, replaces the path and asks for the server")
  func open() throws {
    let router = PhoneSettingsRouter()
    router.sceneServer = { [scene] in scene }
    let openAt = try #require(router.openAt)
    openAt(.server(url: nil, pane: .archived))
    // The page waits for the root list to show, then pushes once.
    #expect(router.isPresented && router.path.isEmpty)
    router.screenAppeared()
    #expect(router.path == [.server(.archived)])
    router.screenAppeared()
    #expect(router.path == [.server(.archived)])
    let request = router.navigator.takeServerRequest()
    #expect(request?.url == scene && request?.pane == nil)

    // While presented, a destination replaces the path at once.
    router.appearance.open?()
    #expect(router.isPresented && router.path == [.app(.appearance)])
    router.screen.open?()
    #expect(router.path.isEmpty)
    router.notifications.open?()
    #expect(router.path == [.app(.notifications)])
    #expect(router.navigator.takeServerRequest()?.url == scene)
  }
}
