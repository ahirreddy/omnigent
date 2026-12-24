import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI
@testable import OmnigentAuthUI
@testable import OmnigentServices

#if os(iOS)
  import OmnigentPlatform
#endif

nonisolated private let accountsRoutes: [String: HttpResponse] = [
  "/.well-known/omnigent.json": .json(#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#),
  "/v1/info": .json(#"{"single_user":false,"accounts_enabled":true,"login_url":"/login"}"#),
  "/auth/login": .json(#"{"token":"tok-loop","expires_in":3600,"user":{"id":"u1"}}"#),
  "/v1/me": .json(#"{"user_id":"u1"}"#),
  "/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
]
nonisolated private let accountsURL = "http://127.0.0.1:6797"

private func accountsStore(
  _ secure: InMemorySecureStore, routes: [String: HttpResponse] = accountsRoutes
) throws -> ConnectionStore {
  ConnectionStore(
    core: try makeClientCore(http: FakeHttpTransport(routes: routes), secureStore: secure))
}
private func launchAccounts(
  _ secure: InMemorySecureStore, defaults: UserDefaults,
  routes: [String: HttpResponse] = accountsRoutes
) throws -> SignInController {
  try SignInController(store: accountsStore(secure, routes: routes), defaults: defaults)
}
private func waitTen(_ desc: String, _ cond: () -> Bool) async {
  await eventually(desc, timeout: .seconds(10), cond)
}
private func isSignInRequired(_ phase: ConnectionPhase) -> Bool {
  if case .signInRequired = phase { return true }
  return false
}

@Suite("Sign-in controller", .timeLimit(.minutes(1)))
struct SignInControllerTests {
  @Test func passwordSignInRestoreReportingAndRevocation() async throws {
    let defaults = try scratchDefaults()
    let secure = InMemorySecureStore()
    let first = try launchAccounts(secure, defaults: defaults)
    #expect(first.state.screen == .serverPicker(banner: nil))
    var reports: [String] = []
    first.onSignedIn = { reports.append($0.baseUrl) }
    var seenScreen: AuthScreen?
    withObservationTracking {
      _ = first.lastServerUrl
    } onChange: {
      MainActor.assumeIsolated { seenScreen = first.state.screen }
    }
    await first.connectNow(accountsURL)
    #expect(seenScreen == .discovering(serverUrl: accountsURL) && reports.isEmpty)
    guard case .password = first.state.screen else {
      Issue.record("expected password form")
      return
    }
    first.actions.submitCredentials(AccountCredentials(username: "ada", password: "pw"))
    await waitTen("sign-in") { first.store.isSignedIn && first.method == nil && !reports.isEmpty }
    #expect(first.flowError == nil && reports.count == 1)
    #expect(RememberedAccounts(defaults: defaults).user(for: accountsURL) == "u1")
    let second = try launchAccounts(secure, defaults: defaults)
    var restored: [String] = []
    second.onSignedIn = { restored.append($0.baseUrl) }
    await second.connectNow(accountsURL)
    await waitTen("restore") { second.store.isSignedIn }
    #expect(restored.count == 1 && second.store.connectedServer?.userId == "u1")
    #expect(second.flowError == nil)
    var revoked = accountsRoutes
    revoked["/v1/me"] = .json(#"{"detail":"Token revoked"}"#, status: 401)
    let third = try launchAccounts(secure, defaults: defaults, routes: revoked)
    await third.connectNow(accountsURL)
    await waitTen("password form") { isSignInRequired(third.store.phase) }
    #expect(third.flowError != nil && !third.store.isSignedIn)
  }
}

#if os(macOS)
  nonisolated private let workspaceRoutes: [String: HttpResponse] = [
    "/oidc/.well-known/openid-configuration": .json(TestWorkspace.discovery),
    "/oidc/v1/token": .json(
      #"{"access_token":"access-1","refresh_token":"refresh-1","token_type":"Bearer","expires_in":3600}"#
    ),
    "/api/2.0/omnigent/v1/info": .json(#"{"single_user":false,"accounts_enabled":false}"#),
    "/api/2.0/omnigent/v1/me": .json(#"{"user_id":"ada"}"#),
    "/api/2.0/omnigent/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
  ]

  @MainActor private final class FakeBrowser {
    private(set) var opened: [URL] = []
    private(set) var redirectError: (any Error)?
    func open(_ url: URL) -> Bool {
      opened.append(url)
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      guard let redirect = items.first(where: { $0.name == "redirect_uri" })?.value,
        let state = items.first(where: { $0.name == "state" })?.value,
        let callback = URL(string: "\(redirect)/?code=abc&state=\(state)")
      else { return false }
      Task {
        do {
          let session = URLSession(configuration: .ephemeral)
          defer { session.finishTasksAndInvalidate() }
          _ = try await session.data(from: callback)
        } catch { redirectError = error }
      }
      return true
    }
  }

  extension SignInControllerTests {
    private func workspaceController(
      _ opener: @escaping @MainActor @Sendable (URL) -> Bool
    ) async throws -> SignInController {
      let config = HostConfig(
        urlPolicy: .development, oidcRedirect: .none,
        databricks: DatabricksOAuthSettings(clientId: "omnigent", redirectUrl: "http://localhost"))
      let core = try makeClientCore(
        http: FakeHttpTransport(routes: workspaceRoutes), config: config)
      let ctrl = SignInController(
        store: ConnectionStore(core: core), opener: ExternalURLOpener(open: opener),
        defaults: try scratchDefaults())
      await ctrl.connectNow(TestWorkspace.url)
      await waitTen("workspace sign-in") { isSignInRequired(ctrl.store.phase) }
      return ctrl
    }

    @Test func databricksLoopbackRefusalAndCancel() async throws {
      let method = SignInOption.databricksWorkspace(workspaceHost: TestWorkspace.host)
      let browser = FakeBrowser()
      let ctrl = try await workspaceController { browser.open($0) }
      ctrl.actions.startBrowserSignIn(method)
      await waitTen("databricks sign-in") { ctrl.store.isSignedIn && ctrl.method == nil }
      let opened = try #require(browser.opened.first)
      let redirect = URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "redirect_uri" }?.value
      #expect(ctrl.flowError == nil && browser.redirectError == nil)
      #expect(ctrl.store.connectedServer?.userId == "ada" && opened.host() == TestWorkspace.host)
      #expect(opened.path() == "/oidc/v1/authorize")
      #expect(redirect?.hasPrefix("http://localhost:") == true)
      let refused = try await workspaceController { _ in false }
      refused.actions.startBrowserSignIn(method)
      await waitTen("refusal") { refused.flowError != nil }
      #expect(!refused.store.isSignedIn)
      let cancelled = try await workspaceController { _ in true }
      cancelled.actions.startBrowserSignIn(method)
      await waitTen("started") { cancelled.method != nil }
      try await Task.sleep(for: .milliseconds(100))
      cancelled.actions.cancel()
      await waitTen("cancelled") {
        isSignInRequired(cancelled.store.phase) && cancelled.method == nil
      }
      #expect(cancelled.flowError == nil)
    }
  }
#endif

#if os(iOS)
  @MainActor @Suite("Phone relay pairing", .timeLimit(.minutes(1)))
  struct PhoneRelayPairingTests {
    @Test func localFailureConfirmedWorkspaceAndForgetAcrossScenes() async throws {
      let signIn = try launchAccounts(InMemorySecureStore(), defaults: scratchDefaults())
      let message = "The connection to your Mac timed out."
      signIn.pairedConnect = { _ in throw CoreError.Transport(kind: .offline, message: message) }
      await signIn.connectNow("https://team.example.com")
      #expect(signIn.flowError == SignInError(category: .transport, message: message))
      let routes = try PhoneRelayRoutes(defaults: scratchDefaults())
      let session = try ServerSession(connection: accountsStore(InMemorySecureStore()))
      var saved: URL? = URL(string: "https://previous.example")
      await session.signIn.connectNow("https://previous.example")
      session.signIn.onServerChange = { saved = $0 }
      let ctrl = PhoneRelayPairingController(routes: routes)
      var opened: PhoneRelayLink?
      let controls = ctrl.actions(for: session) { opened = $0 }
      let origin = "https://team.example.com"
      let server = try testURL(origin)
      let link = try PhoneRelayLink(
        serverURL: server, host: "desk.local", port: 443, key: PhoneRelayLink.generateKey(),
        sharesAccount: true)
      let offer = try #require(try controls.readCameraCode(link.qrText))
      #expect(opened == nil)
      try offer.connect()
      let first = try #require(ctrl.pairing(for: server))
      #expect(opened == link && ctrl.pairing(for: server.appending(path: "other")) == nil)
      try offer.connect()
      let rescanned = try #require(ctrl.pairing(for: server))
      #expect(rescanned.id != first.id && rescanned.link == first.link && saved == nil)
      #expect(session.signIn.lastServerUrl == nil && routes.isPaired(serverURL: server))
      func scene(_ target: String) async throws -> ServerSession {
        let store = try accountsStore(InMemorySecureStore())
        await store.connect(serverURL: target)
        _ = try #require(await store.signIn(username: "user", password: "test"))
        await waitTen("sign in") { store.isSignedIn }
        return ServerSession(connection: store)
      }
      let firstScene = try await scene(origin)
      let secondScene = try await scene(origin)
      let otherScene = try await scene("https://other.example.com")
      for item in [firstScene, secondScene, otherScene] { _ = ctrl.actions(for: item) { _ in } }
      controls.forget(origin)
      await waitTen("disconnect") {
        !firstScene.connection.isSignedIn && !secondScene.connection.isSignedIn
      }
      #expect(otherScene.connection.isSignedIn && !routes.isPaired(serverURL: server))
    }
  }
#endif

@MainActor @Suite("Browser sign-in", .serialized, .timeLimit(.minutes(1)))
struct SignInBrowserTests {
  private let tokPath = "/auth/native-token"
  private let pollPath = "/auth/cli-poll"
  private func oidcServer() -> AppServer {
    let srv = AppServer()
    srv.routeGet([
      "/.well-known/omnigent.json": ManifestFixtures.oidc,
      "/v1/info": #"{"single_user":false,"accounts_enabled":false}"#,
    ])
    srv.json("/v1/me", #"{"detail":"sign in"}"#, 401)
    return srv
  }
  private func controller(_ srv: AppServer) throws -> (SignInController, Opened) {
    let core = try makeClientCore(http: srv.http, scheduler: TestScheduler(sleepScale: 0.01))
    let browser = Opened()
    let ctrl = SignInController(
      store: ConnectionStore(core: core), opener: browser.opener, defaults: try scratchDefaults())
    return (ctrl, browser)
  }
  private func reason(_ ctrl: SignInController) -> String? {
    switch ctrl.state.phase {
    case .signInRequired(_, _, _, _, let reason): reason?.message
    case .failed(_, let error): error.message
    default: nil
    }
  }

  @Test func loopbackRefusalCancelForgedAndSuccess() async throws {
    let srv = oidcServer()
    let (ctrl, browser) = try controller(srv)
    let method = SignInOption.loopbackBrowser(path: "/callback")
    await ctrl.connectNow(localBase)
    browser.succeeds = false
    ctrl.actions.startBrowserSignIn(method)
    await eventually("open failure") { reason(ctrl) != nil }
    #expect(reason(ctrl)?.hasPrefix("Could not open the sign-in page in your browser") == true)
    browser.succeeds = true
    func startLoopback() async throws -> URLComponents {
      let before = browser.urls.count
      ctrl.actions.startBrowserSignIn(method)
      await eventually("loopback page") {
        if browser.urls.count > before, case .signingIn = ctrl.state.phase { return true }
        return false
      }
      let lastURL = try #require(browser.urls.last)
      return try #require(URLComponents(url: lastURL, resolvingAgainstBaseURL: false))
    }
    func answer(_ page: URLComponents, state: String? = nil) async throws {
      let query = page.queryItems ?? []
      let redirect = try #require(query.first { $0.name == "native_redirect_uri" }?.value)
      var callback = try #require(URLComponents(string: redirect))
      let chosen = state ?? query.first { $0.name == "native_state" }?.value
      callback.queryItems = [
        URLQueryItem(name: "code", value: "abc"), URLQueryItem(name: "state", value: chosen),
      ].filter { $0.value != nil }
      _ = try await URLSession.shared.data(from: try #require(callback.url))
    }
    _ = try await startLoopback()
    ctrl.actions.cancel()
    await eventually("cancel") { isSignInRequired(ctrl.store.phase) }
    #expect(ctrl.state.notice == "Sign-in was cancelled.")
    try await answer(try await startLoopback(), state: "someone-elses")
    await eventually("forged") { reason(ctrl) != nil }
    #expect(!srv.has("POST", tokPath))
    srv.json(tokPath, #"{"detail":"bad code"}"#, 400)
    try await answer(try await startLoopback())
    await eventually("bad code") { reason(ctrl) != nil }
    #expect(ctrl.state.notice == nil && srv.count("POST", tokPath) == 1)
    srv.json(tokPath, #"{"token":"session-1","refresh_token":"r1","user_id":"u1"}"#)
    let good = try await startLoopback()
    if case .signingIn(_, let active) = ctrl.state.phase {
      #expect(active == method)
    } else {
      Issue.record("expected signing in")
    }
    var signedIn: [ConnectedServer] = []
    ctrl.onSignedIn = { signedIn.append($0) }
    srv.json("/v1/me", #"{"user_id":"u1"}"#)
    try await answer(good)
    await eventually("sign in") { !signedIn.isEmpty }
    #expect(signedIn.first?.userId == "u1" && ctrl.state.notice == nil)
    #expect(srv.count("POST", tokPath) == 2)
    let tickSrv = oidcServer()
    tickSrv.post(
      "/auth/cli-login",
      #"{"ticket":"t1","login_url":"/auth/login?ticket=t1&reauth=1","user_code":"ABCD","expires_in":60}"#
    )
    tickSrv.json(pollPath, "{}", 202)
    let (tickCtrl, tickBrowser) = try controller(tickSrv)
    await tickCtrl.connectNow(localBase)
    tickCtrl.actions.startBrowserSignIn(.browserTicket)
    await eventually("page") { tickBrowser.urls.count == 1 }
    tickSrv.json(pollPath, #"{"detail":"expired"}"#, 410)
    await eventually("expired") { reason(tickCtrl) != nil }
    #expect(tickCtrl.method == nil)
    tickSrv.json(pollPath, "{}", 202)
    var left: [URL?] = []
    tickCtrl.onServerChange = { left.append($0) }
    tickCtrl.actions.startBrowserSignIn(.browserTicket)
    await eventually("cancel page") { tickBrowser.urls.count == 2 }
    tickCtrl.actions.cancel()
    await eventually("disconnected") { tickCtrl.store.phase == .disconnected }
    #expect(left == [nil])
    await tickCtrl.connectNow(localBase)
    tickSrv.json(pollPath, #"{"token":"session-1","user_id":"u1","expires_in":60}"#, 200)
    tickSrv.json("/v1/me", #"{"user_id":"u1"}"#)
    var tickSignedIn: [ConnectedServer] = []
    tickCtrl.onSignedIn = { tickSignedIn.append($0) }
    tickCtrl.actions.startBrowserSignIn(.browserTicket)
    await eventually("ticket sign in") { !tickSignedIn.isEmpty }
    #expect(tickBrowser.urls.last?.query?.contains("ticket=t1") == true)
    #expect(tickSignedIn.first?.userId == "u1")
    let (outCtrl, _) = try controller(AppServer())
    await outCtrl.connectNow(localBase)
    outCtrl.actions.signOut()
    await eventually("notice") { outCtrl.state.notice != nil }
    #expect(outCtrl.state.notice?.contains("signed out") == true)
  }
}

@MainActor @Suite("Fork flow")
struct ForkFlowTests {
  private let forkPath = "/v1/sessions/conv_src/fork"
  private let fsPath = "/v1/hosts/host_a/filesystem"
  private let runPath = "/v1/hosts/host_a/runners"
  private let forked: HttpResponse = .json(
    #"{"id":"conv_fork","status":"idle","created_at":5,"permission_level":4}"#, status: 201)

  private func beginFlow(
    fork: HttpResponse, launch: HttpResponse = .json("{}"), kind: ForkViewState.Kind = .session,
    upTo: String? = nil, hostID: String? = "host_a", requests: ForkRequests? = nil
  ) async throws -> (AppServer, ForkStore, ForkFlow, ForkContext) {
    let srv = AppServer()
    srv.routeGet([
      "/v1/hosts": #"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#,
      "/v1/agents": #"{"data":[],"has_more":false}"#,
      fsPath:
        #"{"data":[{"name":"repo","path":"/home/user/repo","type":"directory"}],"has_more":false}"#,
      "\(fsPath)/home/user/repo": #"{"data":[],"has_more":false}"#,
      "\(fsPath)/work/project": #"{"data":[],"has_more":false}"#,
    ])
    srv.route(forkPath, fork)
    srv.route(runPath, launch)
    let conn = try await signedInStore(srv)
    let store = try #require(conn.makeForkStore())
    let flow = ForkFlow()
    let cfg = ConversationFixtures.configuration(
      agentID: "ag_clone", harness: "codex-native", hostID: hostID, unreported: true)
    let src = ConversationFixtures.summary(
      "conv_src", title: "Plan", updatedAt: 1, workspace: "/work/project",
      agentName: "codex-native-ui", permission: 4, editable: true, configuration: cfg)
    let ctx = ForkContext(source: src, upToResponseID: upTo, kind: kind)
    await flow.begin(ctx, requests: requests) { store }
    return (srv, store, flow, ctx)
  }
  private func runFork(_ flow: ForkFlow, dir: String = "", start: Bool = false, shown: Opened) async
  {
    await flow.fork(
      agentID: "ag_clone", directory: dir, start: start,
      open: { shown.sessions.append($0) }, report: { shown.reports.append($0) })
  }
  private func holdFork(
    _ srv: AppServer, _ flow: ForkFlow, dir: String = "", start: Bool = false,
    holdPath: String? = nil
  ) async -> (RouteGate, Opened, Task<Void, Never>) {
    let gate = srv.hold(holdPath ?? forkPath)
    let shown = Opened()
    let task = Task { await runFork(flow, dir: dir, start: start, shown: shown) }
    await eventually("gate") { gate.arrivals == 1 }
    return (gate, shown, task)
  }

  @Test(arguments: [true, false])
  func detachedOutcomeAndReattach(succeeds: Bool) async throws {
    let resp = succeeds ? forked : .json(#"{"detail":"Missing response"}"#, status: 400)
    let (srv, _, flow, _) = try await beginFlow(fork: resp)
    let (gate, shown, task) = await holdFork(srv, flow)
    defer { gate.release() }
    let reqs = flow.requests
    flow.sheet = nil
    #expect(reqs.notice?.kind == .creating)
    gate.release()
    await task.value
    #expect(shown.sessions.isEmpty && shown.reports.isEmpty)
    let notice = try #require(reqs.notice)
    if succeeds {
      #expect(notice.banner.message == "Session created" && notice.banner.actionTitle == "Open")
      for _ in 0..<2 { reqs.open(notice.banner) { shown.sessions.append($0) } }
      #expect(shown.sessions == ["conv_fork"])
    } else {
      #expect(notice.kind == .failed && notice.banner.message.contains("Missing response"))
      #expect(notice.banner.actionTitle == nil)
      reqs.dismiss(notice.banner)
    }
    #expect(reqs.notice == nil)
    let reResp = succeeds ? forked : .json(#"{"detail":"No such response"}"#, status: 400)
    let (reSrv, _, orig, ctx) = try await beginFlow(
      fork: reResp, kind: .fromMessage(rowID: "row_a"), upTo: "resp_a")
    let (reGate, old, opTask) = await holdFork(reSrv, orig)
    defer { reGate.release() }
    let disappeared = orig.actions(open: { _ in }, report: { _ in }).disappeared
    disappeared?()
    #expect(orig.context == nil)
    let fresh = Opened()
    let other = ForkFlow()
    let route = ForkResultRoute(
      open: { fresh.sessions.append($0) }, report: { fresh.reports.append($0) })
    await other.begin(ctx, requests: orig.requests, route: route) {
      Issue.record("duplicate store")
      return nil
    }
    #expect(other.viewState?.isForking == true && orig.requests.notice == nil)
    await runFork(other, shown: Opened())
    disappeared?()
    reGate.release()
    await opTask.value
    #expect(reGate.arrivals == 1 && old.sessions.isEmpty && orig.requests.notice == nil)
    if succeeds {
      #expect(fresh.sessions == ["conv_fork"] && other.viewState == nil)
    } else {
      #expect(fresh.sessions.isEmpty && other.viewState?.errorMessage == "No such response")
    }
  }

  @Test func uncertainReceiptRefusalOpenAndLaunchBanner() async throws {
    let (srv, store, flow, ctx) = try await beginFlow(fork: .json("{}", status: 502))
    let (gate, sentOpened, sent) = await holdFork(srv, flow)
    defer { gate.release() }
    flow.cancel()
    gate.release()
    await sent.value
    let warning = try #require(store.errorMessage)
    #expect(sentOpened.sessions.isEmpty && flow.requests.notice?.banner.message == warning)
    await flow.begin(ctx) {
      Issue.record("lost warning")
      return nil
    }
    #expect(flow.viewState?.errorMessage == warning && !store.canFork)
    flow.cancel()
    #expect(store.canFork && gate.arrivals == 1)
    let (msgSrv, _, msgFlow, _) = try await beginFlow(
      fork: .json(#"{"error":{"message":"No such response"}}"#, status: 400),
      launch: .json("{}", status: 404), kind: .fromMessage(rowID: "item_a"), upTo: "resp_2")
    let shown = Opened()
    await runFork(msgFlow, dir: "/work/project", shown: shown)
    #expect(msgFlow.viewState?.title == "Fork from this response" && shown.sessions.isEmpty)
    #expect(msgFlow.viewState?.errorMessage == "No such response")
    msgSrv.route(forkPath, forked)
    await runFork(msgFlow, dir: "/work/project", shown: shown)
    #expect(shown.sessions == ["conv_fork"] && shown.reports.isEmpty && msgFlow.viewState == nil)
    let reqs = ForkRequests(presentsBanners: true)
    let (launchSrv, _, launchFlow, _) = try await beginFlow(
      fork: forked, launch: .json(#"{"detail":"Host busy"}"#, status: 409), requests: reqs)
    let (launchGate, launched, opTask) = await holdFork(
      launchSrv, launchFlow, dir: "/work/project", start: true, holdPath: runPath)
    defer { launchGate.release() }
    #expect(launched.sessions == ["conv_fork"] && launchFlow.viewState == nil && reqs.notice == nil)
    launchGate.release()
    await opTask.value
    let notice = try #require(reqs.notice)
    #expect(launched.sessions == ["conv_fork"] && notice.kind == .failed)
    #expect(notice.destination == "conv_fork" && notice.banner.message.contains("Host busy"))
    #expect(launchSrv.count("POST", forkPath) == 1)
  }

  @Test func directoryValidationAndCancelledProbe() async throws {
    let okRun: HttpResponse = .json(#"{"runner_id":"runner_a"}"#)
    func hasPost(_ srv: AppServer) -> Bool { srv.http.requests.contains { $0.method == "POST" } }
    func runBody(_ srv: AppServer) throws -> String? {
      let req = try #require(srv.http.requests.last { $0.url.hasSuffix("/runners") })
      return String(data: req.body ?? Data(), encoding: .utf8)
    }
    let (srv, _, flow, _) = try await beginFlow(fork: forked, launch: okRun)
    let shown = Opened()
    await runFork(flow, dir: "relative", start: true, shown: shown)
    #expect(!srv.http.requests.contains { $0.url.contains("/filesystem") })
    await runFork(flow, dir: "/missing", start: true, shown: shown)
    #expect(flow.viewState?.rejectedDirectory == "/missing" && !hasPost(srv))
    await runFork(flow, dir: "~/repo/", start: true, shown: shown)
    let probes = srv.http.requests.filter { $0.url.contains("/filesystem") }
    let body = try runBody(srv)
    #expect(shown.sessions == ["conv_fork"] && probes.count == 3)
    #expect(probes.allSatisfy { $0.url.contains("limit=1") })
    #expect(body?.contains("/home/user/repo") == true)
    let (recSrv, _, recFlow, _) = try await beginFlow(
      fork: forked, launch: okRun, kind: .anotherDirectory, hostID: nil)
    let rec = Opened()
    func recover(_ path: String, host: String?, sandbox: Bool = false) async {
      var choice = ForkChoices(agentID: "ag_clone", directory: path, start: false, hostID: host)
      choice.isSandbox = sandbox
      await recFlow.fork(
        choice, open: { rec.sessions.append($0) }, report: { rec.reports.append($0) })
    }
    await recover("/path", host: nil)
    #expect(recFlow.viewState?.errorMessage?.contains("no host") == true)
    for (path, host, sandbox) in [
      ("/path", "host_a", true), ("", "host_a", false), ("/path", "removed", false),
    ] {
      await recover(path, host: host, sandbox: sandbox)
    }
    #expect(!recSrv.http.requests.contains { $0.url.contains("/filesystem") })
    await recover("/missing", host: "host_a")
    #expect(recFlow.viewState?.errorMessage?.contains("/missing") == true && !hasPost(recSrv))
    await recover("~/repo", host: "host_a")
    let recBody = try runBody(recSrv)
    #expect(rec.sessions == ["conv_fork"] && recBody?.contains("/home/user/repo") == true)
    for kind in [ForkViewState.Kind.anotherDirectory, .session] {
      let (cancelSrv, cancelStore, cancelFlow, ctx) = try await beginFlow(fork: forked, kind: kind)
      let (gate, none, first) = await holdFork(
        cancelSrv, cancelFlow, dir: "/home/user/repo", start: true,
        holdPath: "\(fsPath)/home/user/repo")
      defer { gate.release() }
      await runFork(cancelFlow, dir: "/home/user/repo", start: true, shown: none)
      #expect(gate.arrivals == 1)
      cancelFlow.cancel()
      await cancelFlow.begin(ctx) { cancelStore }
      gate.release()
      await first.value
      #expect(cancelFlow.context == ctx && none.sessions.isEmpty && !hasPost(cancelSrv))
    }
  }
}
