import AppKit
import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentServices
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI

/// Flows through the mounted window: starting from its page, splitting, the sidebar's sheets.
@MainActor
@Suite("Connected window flows", .serialized, .timeLimit(.minutes(1)))
struct ConnectedWindowFlowTests {
  struct Mounted {
    let view: ConnectedServerView
    let screen: OffscreenWindow<NSView>
    let session: ServerSession
    let selection: WindowSelection
    let model: SidebarModel
  }

  func mounted(
    _ server: AppServer = threeSessionServer(), page: SidebarDestination? = .session("conv_a")
  ) async throws -> Mounted {
    let session = try await signedInSession(server)
    let selection = WindowSelection(page)
    let model = SidebarModel()
    let view = ConnectedServerView(
      session: session, selection: selection.binding, sidebar: model,
      opener: ExternalURLOpener { _ in true }, openInNewWindow: nil, serverSwitching: nil)
    let screen = OffscreenWindow(view.makeView(in: .init()), width: 1200, height: 800)
    try await pause(screen, .milliseconds(200))
    return Mounted(view: view, screen: screen, session: session, selection: selection, model: model)
  }

  @Test("A session started on the window's page opens in place of the form")
  func startingOpensTheSession() async throws {
    let server = threeSessionServer()
    server.route(
      "/v1/sessions/conv_new",
      .json(
        #"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_claude","host_id":"mac","permission_level":4}"#
      ))
    server.route(
      "/v1/sessions/conv_new/events", method: "POST", .json(#"{"queued":false}"#, status: 202))
    let mounted = try await mounted(server, page: .newSession)
    defer { mounted.screen.close() }
    try await settle(mounted.screen, until: "the folder listing") {
      !server.requests("GET", "/v1/hosts/mac/filesystem").isEmpty
    }
    try await pause(mounted.screen, .milliseconds(150))
    let composer = try #require(
      mounted.screen.allViews.first { ($0 as? NSTextView)?.isEditable == true })
    try mounted.screen.click(composer)
    try mounted.screen.type("hello")
    try mounted.screen.press(keyCode: 36, characters: "\r")
    try await settle(mounted.screen, until: "the session") {
      mounted.selection.page == .session("conv_new")
    }
    let list = mounted.session.connection.sessionList
    // Until the server names it, the session goes by its first message.
    try await settle(mounted.screen, until: "the name") {
      list.sessionsByID["conv_new"]?.title == "hello"
    }
    // A list the server built before the session existed must not take the window off it.
    let reads = server.requests("GET", "/v1/sessions").count
    mounted.session.connection.refreshSessions()
    try await settle(mounted.screen, until: "the reload") {
      server.requests("GET", "/v1/sessions").count > reads
    }
    try await Task.sleep(for: .milliseconds(300))
    #expect(mounted.selection.page == .session("conv_new"))
    #expect(list.sessionsByID["conv_new"]?.title == "hello")
  }

  @Test("A split window shows each pane's tab, and closing one goes back to one pane")
  func splitting() async throws {
    let mounted = try await mounted()
    defer { mounted.screen.close() }
    let store = try #require(mounted.session.tabs.current)
    let inbox = store.open(.inbox)
    store.show(inbox.id, in: .trailing)
    try await settle(mounted.screen, untilShowing: "Inbox")
    #expect(store.splitState != nil)
    #expect(try mounted.screen.shows("Inbox"))
    store.close(inbox.id)
    try await settle(mounted.screen, until: "the split to close") { store.splitState == nil }
    #expect(store.splitState == nil)
  }

  @Test("Archiving a session with a worktree asks, then archives it")
  func archivePrompt() async throws {
    SystemSideEffects.install()
    let server = threeSessionServer()
    server.route(
      "/v1/sessions/conv_b", method: "PATCH",
      .json(#"{"id":"conv_b","status":"idle","created_at":1,"archived":true}"#))
    let mounted = try await mounted(server)
    defer { mounted.screen.close() }
    mounted.model.archiveRequest = ArchiveWorktreeRequest(
      sessionIDs: ["conv_b"], worktreeSessionIDs: ["conv_b"])
    try await settle(mounted.screen, until: "the archive") {
      !server.requests("PATCH", "/v1/sessions/conv_b").isEmpty
        || !server.requests("POST", "/v1/sessions/conv_b/archive").isEmpty
    }
  }

  /// One forkable session, the sheet open on it.
  private func forkSheet(_ server: AppServer) async throws -> Mounted {
    let row = sessionRow("conv_a", host: "mac", workspace: "/w", updatedAt: 9)
      .replacingOccurrences(of: "\"host_id\"", with: "\"agent_id\":\"ag_claude\",\"host_id\"")
    server.route(
      "/v1/sessions", method: "GET", .json(#"{"object":"list","data":[\#(row)],"has_more":false}"#))
    server.route("/v1/sessions/conv_a", .json(row))
    let mounted = try await mounted(server)
    mounted.view.beginSidebarFork("conv_a")
    try await settle(mounted.screen, until: "the sheet") {
      mounted.view.sidebarForkPresented.wrappedValue
    }
    try await settle(mounted.screen, until: "the sheet's choices") {
      mounted.view.sidebarModel.fork.store?.catalog.value != nil
    }
    return mounted
  }

  @Test("Closing a running clone keeps the current chat and offers Open in the window")
  func backgroundForkBanner() async throws {
    let server = threeSessionServer()
    let path = "/v1/sessions/conv_a/fork"
    server.route(
      path, method: "POST",
      .json(#"{"id":"conv_f","status":"idle","created_at":5,"permission_level":4}"#, status: 201))
    let gate = server.hold(path, method: "POST")
    let mounted = try await forkSheet(server)
    defer { mounted.screen.close() }
    mounted.view.sidebarForkActions.forkWith(
      ForkChoices(agentID: "ag_claude", directory: "/w", start: false, hostID: "mac"))
    try await settle(mounted.screen, until: "the submission") { gate.arrivals == 1 }
    mounted.view.sidebarForkPresented.wrappedValue = false
    gate.release()
    try await settle(mounted.screen, untilShowing: "Session created")
    #expect(mounted.session.forkRequests.notice?.destination == "conv_f")
    #expect(mounted.session.tabs.page == .session("conv_a"))
    #expect(try mounted.screen.shows("Open"))
  }

  @Test("A fork refused by the server stays in its sheet")
  func aRefusedFork() async throws {
    let server = threeSessionServer()
    server.route(
      "/v1/sessions/conv_a/fork", method: "POST", .json(#"{"detail":"no"}"#, status: 500))
    let mounted = try await forkSheet(server)
    defer { mounted.screen.close() }
    mounted.view.sidebarForkActions.forkWith(
      ForkChoices(agentID: "ag_claude", directory: "/w", start: false, hostID: "mac"))
    try await settle(mounted.screen, until: "the request") {
      !server.requests("POST", "/v1/sessions/conv_a/fork").isEmpty
    }
    try await Task.sleep(for: .milliseconds(60))
    #expect(mounted.view.sidebarForkPresented.wrappedValue)
  }

  @Test("A fork that was created but didn't start opens it and says so")
  func aForkThatDidNotStart() async throws {
    let server = threeSessionServer()
    server.route(
      "/v1/sessions/conv_a/fork", method: "POST",
      .json(#"{"id":"conv_f","status":"idle","created_at":5,"permission_level":4}"#, status: 201))
    server.route("/v1/hosts/mac/filesystem/w", .json(#"{"data":[],"has_more":false}"#))
    server.route("/v1/hosts/mac/runners", method: "POST", .json(#"{"detail":"no"}"#, status: 500))
    let runner = server.hold("/v1/hosts/mac/runners", method: "POST")
    defer { runner.release() }
    let mounted = try await forkSheet(server)
    defer { mounted.screen.close() }
    func cloneButton() -> NSButton? {
      mounted.screen.drawnViews.first { $0.accessibilityIdentifier() == "fork-clone" } as? NSButton
    }
    try await settle(mounted.screen, until: "Clone & start") {
      guard let models = mounted.view.sidebarModel.fork.store?.models else { return false }
      return models != .idle && models != .loading && cloneButton()?.isEnabled == true
    }
    try mounted.screen.click(#require(cloneButton()))
    try await settle(mounted.screen, until: "the copy, before the runner replies") {
      runner.arrivals == 1 && mounted.session.tabs.page == .session("conv_f")
    }
    runner.release()
    try await settle(mounted.screen, untilShowing: "did not start", contains: true)
    let notice = try #require(mounted.session.forkRequests.notice)
    #expect(notice.destination == "conv_f")
    #expect(notice.banner.message.contains("did not start"))
    #expect(mounted.session.tabs.page == .session("conv_f"))
    #expect(server.requests("POST", "/v1/sessions/conv_a/fork").count == 1)
  }

  @Test("A signed-in account sits at the sidebar's foot, not in the toolbar, and signs out there")
  func signingOut() async throws {
    let local = try await titledWindow(try await signedInSession(AppServer()))
    defer { local.close() }
    #expect(try !local.shows("Local user"), "a single-user server has no account to show")
    let localItems = local.window.toolbar?.items.count ?? 0

    let session = try await accountSession()
    let screen = try await titledWindow(session)
    defer { screen.close() }
    #expect(try screen.shows("u1"))
    #expect(
      screen.window.toolbar?.items.count ?? 0 == localItems, "the toolbar has no account item")
    let footer = try #require(screen.controlFrames.last { $0.maxX < 330 })
    #expect(footer.minX < 20 && footer.maxY > 580, "the sidebar's bottom left: \(footer)")
    try screen.choose("Sign Out", in: try screen.openMenu(CGPoint(x: footer.midX, y: footer.midY)))
    try await settle(screen, until: "the sign-out") { !session.connection.isSignedIn }
    // The window goes back to the sign-in flow, which says who was signed out.
    try await settle(screen, untilShowing: "signed out of", contains: true)
  }

  /// A window's session signed in to an OIDC account as `u1`.
  private func accountSession() async throws -> ServerSession {
    SystemSideEffects.install()
    let server = AppServer()
    server.route("/.well-known/omnigent.json", .json(ManifestFixtures.oidc))
    server.route("/v1/info", .json(#"{"single_user":false,"accounts_enabled":false}"#))
    server.route("/v1/me", .json(#"{"detail":"sign in"}"#, status: 401))
    server.route(
      "/auth/native-token", .json(#"{"token":"session-1","refresh_token":"r1","user_id":"u1"}"#))
    server.route("/v1/sessions", .json(#"{"object":"list","data":[],"has_more":false}"#))
    let connection = ConnectionStore(core: try signInCore(server))
    let session = ServerSession(connection: connection, opener: ExternalURLOpener { _ in true })
    session.signIn.authenticateInSheet = { url, _ throws(WebAuthenticationError) in
      let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "native_state" }?.value
      guard let answer = URL(string: "ai.omnigent.ios:/oauth/callback?code=c&state=\(state ?? "")")
      else { throw .cancelled }
      server.route("/v1/me", .json(#"{"user_id":"u1"}"#))
      return answer
    }
    await session.signIn.connectNow("http://127.0.0.1:6767")
    session.signIn.actions.startBrowserSignIn(
      .browser(redirectUri: "ai.omnigent.ios:/oauth/callback"))
    try await eventually("signing in") {
      if connection.isSignedIn { return true }
      if case .signInRequired(_, _, _, _, let reason?) = session.signIn.state.phase {
        Issue.record("sign-in refused: \(reason.message)")
        return true
      }
      return false
    }
    return session
  }

  private func signInCore(_ server: AppServer) throws -> ClientCore {
    try ClientCore(
      http: server.http, streams: FakeEventStreamTransport(), sockets: FakeWebSocketTransport(),
      clock: SystemClock(), scheduler: TestScheduler(sleepScale: 0.01),
      secureStore: InMemorySecureStore(), entropy: FixedEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
  }
}

/// The window over `session` with a titlebar, so the shell's toolbar and title have somewhere to go.
@MainActor
func titledWindow(
  _ session: ServerSession, selection: WindowSelection = WindowSelection(),
  tabContext: TabWindowContext = TabWindowContext(), preferences: UserDefaults = .standard
) async throws -> OffscreenWindow<NSView> {
  let root = AppWindowRoot(
    session: session, selection: selection, tabContext: tabContext, preferences: preferences)
  return try await titled(root.makeView(), width: 900, height: 600)
}

/// A window with a titlebar over `root`, so its toolbar and title have somewhere to go.
@MainActor
func titled(_ root: NSView, width: CGFloat, height: CGFloat) async throws
  -> OffscreenWindow<NSView>
{
  let screen = OffscreenWindow(root, width: width, height: height)
  let frame = screen.window.frame
  screen.window.contentView = nil
  screen.window.styleMask = [.titled, .resizable, .fullSizeContentView]
  screen.window.setFrame(frame, display: false)
  screen.window.contentView = screen.host
  await screen.settleTasks(limit: .milliseconds(300))
  return screen
}
