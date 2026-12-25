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
  await wait(desc, timeout: .seconds(10), cond)
}
private func isSignInRequired(_ phase: ConnectionPhase) -> Bool {
  if case .signInRequired = phase { true } else { false }
}

@Suite("Sign-in controller", .timeLimit(.minutes(1))) struct SignInControllerTests {
  @Test func passwordSignInRestoreReportingAndRevocation() async throws {
    let (defs, secure) = (try scratchDefaults(), InMemorySecureStore())
    let first = try launchAccounts(secure, defaults: defs)
    #expect(first.state.screen == .serverPicker(banner: nil))
    var (reports, seenScreen, restored) = ([] as [String], nil as AuthScreen?, [] as [String])
    first.onSignedIn = { reports.append($0.baseUrl) }
    withObservationTracking {
      _ = first.lastServerUrl
    } onChange: {
      MainActor.assumeIsolated { seenScreen = first.state.screen }
    }
    await first.connectNow(accountsURL)
    chk(seenScreen == .discovering(serverUrl: accountsURL), reports.isEmpty)
    guard case .password = first.state.screen else {
      Issue.record("expected password form")
      return
    }
    first.actions.submitCredentials(AccountCredentials(username: "ada", password: "pw"))
    await waitTen("sign-in") { first.store.isSignedIn && first.method == nil && !reports.isEmpty }
    let second = try launchAccounts(secure, defaults: defs)
    second.onSignedIn = { restored.append($0.baseUrl) }
    _ = await (second.connectNow(accountsURL), waitTen("restore") { second.store.isSignedIn })
    let revoked = mod(accountsRoutes) {
      $0["/v1/me"] = .json(#"{"detail":"Token revoked"}"#, status: 401)
    }
    let third = try launchAccounts(secure, defaults: defs, routes: revoked)
    await third.connectNow(accountsURL)
    await waitTen("password form") { isSignInRequired(third.store.phase) }
    chk(
      first.flowError == nil, reports.count == 1,
      RememberedAccounts(defaults: defs).user(for: accountsURL) == "u1", restored.count == 1,
      second.store.connectedServer?.userId == "u1", second.flowError == nil, third.flowError != nil,
      !third.store.isSignedIn)
  }
}

#if os(macOS)
  nonisolated private let workspaceRoutes: [String: HttpResponse] = [
    "/oidc/.well-known/openid-configuration": .json(TestWorkspace.discovery),
    "/oidc/v1/token": .json(
      #"{"access_token":"access-1","refresh_token":"refresh-1","token_type":"Bearer","expires_in":3600}"#
    ), "/api/2.0/omnigent/v1/info": .json(#"{"single_user":false,"accounts_enabled":false}"#),
    "/api/2.0/omnigent/v1/me": .json(#"{"user_id":"ada"}"#),
    "/api/2.0/omnigent/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
  ]
  private final class FakeBrowser {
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
    private func workspaceController(_ opener: @escaping @MainActor @Sendable (URL) -> Bool)
      async throws -> SignInController
    {
      let cfg = HostConfig(
        urlPolicy: .development, oidcRedirect: .none,
        databricks: DatabricksOAuthSettings(clientId: "omnigent", redirectUrl: "http://localhost"))
      let ctrl = SignInController(
        store: ConnectionStore(
          core: try makeClientCore(http: FakeHttpTransport(routes: workspaceRoutes), config: cfg)),
        opener: ExternalURLOpener(open: opener), defaults: try scratchDefaults())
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
      let opened = try req(browser.opened.first)
      let redirect = URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems?.first {
        $0.name == "redirect_uri"
      }?.value
      let refused = try await workspaceController { _ in false }
      refused.actions.startBrowserSignIn(method)
      await waitTen("refusal") { refused.flowError != nil }
      let cancelled = try await workspaceController { _ in true }
      cancelled.actions.startBrowserSignIn(method)
      await waitTen("started") { cancelled.method != nil }
      _ = try await (Task.sleep(for: .milliseconds(100)), cancelled.actions.cancel())
      await waitTen("cancelled") {
        isSignInRequired(cancelled.store.phase) && cancelled.method == nil
      }
      chk(
        ctrl.flowError == nil, browser.redirectError == nil,
        ctrl.store.connectedServer?.userId == "ada", opened.host() == TestWorkspace.host,
        opened.path() == "/oidc/v1/authorize", redirect?.hasPrefix("http://localhost:") == true,
        !refused.store.isSignedIn, cancelled.flowError == nil)
    }
  }
#endif

#if os(iOS)
  @Suite("Phone relay pairing", .timeLimit(.minutes(1))) struct PhoneRelayPairingTests {
    @Test func localFailureConfirmedWorkspaceAndForgetAcrossScenes() async throws {
      let signIn = try launchAccounts(InMemorySecureStore(), defaults: scratchDefaults())
      let msg = "The connection to your Mac timed out."
      signIn.pairedConnect = { _ in throw CoreError.Transport(kind: .offline, message: msg) }
      await signIn.connectNow("https://team.example.com")
      let routes = try PhoneRelayRoutes(defaults: scratchDefaults())
      let session = try ServerSession(connection: accountsStore(InMemorySecureStore()))
      var (saved, opened) = (URL(string: "https://previous.example"), nil as PhoneRelayLink?)
      await session.signIn.connectNow("https://previous.example")
      session.signIn.onServerChange = { saved = $0 }
      let ctrl = PhoneRelayPairingController(routes: routes)
      let controls = ctrl.actions(for: session) { opened = $0 }
      let (origin, server) = ("https://team.example.com", try testURL("https://team.example.com"))
      let link = try PhoneRelayLink(
        serverURL: server, host: "desk.local", port: 443, key: PhoneRelayLink.generateKey(),
        sharesAccount: true)
      let offer = try req(try controls.readCameraCode(link.qrText))
      let beforeOpen = opened == nil
      try offer.connect()
      let first = try req(ctrl.pairing(for: server))
      let otherMiss = ctrl.pairing(for: server.appending(path: "other")) == nil
      try offer.connect()
      let rescanned = try req(ctrl.pairing(for: server))
      chk(
        signIn.flowError == SignInError(category: .transport, message: msg), beforeOpen,
        opened == link, otherMiss, rescanned.id != first.id, rescanned.link == first.link,
        saved == nil, session.signIn.lastServerUrl == nil, routes.isPaired(serverURL: server))
      func scene(_ target: String) async throws -> ServerSession {
        let store = try accountsStore(InMemorySecureStore())
        await store.connect(serverURL: target)
        _ = try req(await store.signIn(username: "user", password: "test"))
        await waitTen("sign in") { store.isSignedIn }
        return ServerSession(connection: store)
      }
      let (firstScene, secondScene) = try await (scene(origin), scene(origin))
      let otherScene = try await scene("https://other.example.com")
      for item in [firstScene, secondScene, otherScene] { _ = ctrl.actions(for: item) { _ in } }
      controls.forget(origin)
      await waitTen("disconnect") {
        !firstScene.connection.isSignedIn && !secondScene.connection.isSignedIn
      }
      chk(otherScene.connection.isSignedIn, !routes.isPaired(serverURL: server))
    }
  }
#endif

@Suite("Browser sign-in", .serialized, .timeLimit(.minutes(1))) struct SignInBrowserTests {
  private let tokPath = "/auth/native-token"
  private let pollPath = "/auth/cli-poll"
  private func oidcServer() -> AppServer {
    run(AppServer()) {
      $0.routeGet([
        "/.well-known/omnigent.json": ManifestFixtures.oidc,
        "/v1/info": #"{"single_user":false,"accounts_enabled":false}"#,
      ])
      $0.err("/v1/me", "sign in", 401)
    }
  }
  private func controller(_ srv: AppServer) throws -> (SignInController, Opened) {
    let core = try makeClientCore(http: srv.http, scheduler: TestScheduler(sleepScale: 0.01))
    let browser = Opened()
    return (
      SignInController(
        store: ConnectionStore(core: core), opener: browser.opener, defaults: try scratchDefaults()),
      browser
    )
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
    await wait { reason(ctrl) != nil }
    #expect(reason(ctrl)?.hasPrefix("Could not open the sign-in page in your browser") == true)
    browser.succeeds = true
    func startLoopback() async throws -> URLComponents {
      let before = browser.urls.count
      ctrl.actions.startBrowserSignIn(method)
      await wait {
        if browser.urls.count > before, case .signingIn = ctrl.state.phase { return true }
        return false
      }
      return try req(URLComponents(url: try req(browser.urls.last), resolvingAgainstBaseURL: false))
    }
    func answer(_ page: URLComponents, state: String? = nil) async throws {
      let query = page.queryItems ?? []
      var callback = try req(
        URLComponents(string: try req(query.first { $0.name == "native_redirect_uri" }?.value)))
      let chosen = state ?? query.first { $0.name == "native_state" }?.value
      callback.queryItems = [
        URLQueryItem(name: "code", value: "abc"), URLQueryItem(name: "state", value: chosen),
      ].filter { $0.value != nil }
      _ = try await URLSession.shared.data(from: try req(callback.url))
    }
    _ = try await startLoopback()
    ctrl.actions.cancel()
    await wait { isSignInRequired(ctrl.store.phase) }
    let cancelNotice = ctrl.state.notice
    try await answer(try await startLoopback(), state: "someone-elses")
    await wait { reason(ctrl) != nil }
    let forgedSent = srv.has("POST", tokPath)
    srv.err(tokPath, "bad code", 400)
    try await answer(try await startLoopback())
    await wait { reason(ctrl) != nil }
    chk(
      cancelNotice == "Sign-in was cancelled.", !forgedSent, ctrl.state.notice == nil,
      srv.count("POST", tokPath) == 1)
    srv.json(tokPath, #"{"token":"session-1","refresh_token":"r1","user_id":"u1"}"#)
    let good = try await startLoopback()
    if case .signingIn(_, let active) = ctrl.state.phase {
      #expect(active == method)
    } else {
      Issue.record("expected signing in")
    }
    var signedIn: [ConnectedServer] = []
    var (left, tickSignedIn): ([URL?], [ConnectedServer]) = ([], [])
    ctrl.onSignedIn = { signedIn.append($0) }
    _ = try await (srv.json("/v1/me", #"{"user_id":"u1"}"#), answer(good))
    await wait { !signedIn.isEmpty }
    let tickSrv = oidcServer()
    tickSrv.post(
      "/auth/cli-login",
      #"{"ticket":"t1","login_url":"/auth/login?ticket=t1&reauth=1","user_code":"ABCD","expires_in":60}"#
    )
    tickSrv.json(pollPath, "{}", 202)
    let (tickCtrl, tickBrowser) = try controller(tickSrv)
    await tickCtrl.connectNow(localBase)
    tickCtrl.actions.startBrowserSignIn(.browserTicket)
    await wait { tickBrowser.urls.count == 1 }
    tickSrv.err(pollPath, "expired", 410)
    await wait { reason(tickCtrl) != nil }
    let expiredNil = tickCtrl.method == nil
    tickSrv.json(pollPath, "{}", 202)
    tickCtrl.onServerChange = { left.append($0) }
    tickCtrl.actions.startBrowserSignIn(.browserTicket)
    await wait { tickBrowser.urls.count == 2 }
    tickCtrl.actions.cancel()
    await wait { tickCtrl.store.phase == .disconnected }
    await tickCtrl.connectNow(localBase)
    tickSrv.json(pollPath, #"{"token":"session-1","user_id":"u1","expires_in":60}"#, 200)
    tickSrv.json("/v1/me", #"{"user_id":"u1"}"#)
    tickCtrl.onSignedIn = { tickSignedIn.append($0) }
    tickCtrl.actions.startBrowserSignIn(.browserTicket)
    await wait { !tickSignedIn.isEmpty }
    let (outCtrl, _) = try controller(AppServer())
    _ = await (outCtrl.connectNow(localBase), outCtrl.actions.signOut())
    await wait { outCtrl.state.notice != nil }
    chk(
      signedIn.first?.userId == "u1", ctrl.state.notice == nil, srv.count("POST", tokPath) == 2,
      expiredNil, left == [nil], tickBrowser.urls.last?.query?.contains("ticket=t1") == true,
      tickSignedIn.first?.userId == "u1", outCtrl.state.notice?.contains("signed out") == true)
  }
}

@Suite("Fork flow") struct ForkFlowTests {
  private struct FlowEnv {
    let srv: AppServer
    let store: ForkStore
    let flow: ForkFlow
    let ctx: ForkContext
  }
  private struct HeldFork {
    let gate: RouteGate
    let shown: Opened
    let task: Task<Void, Never>
  }
  private let forkPath = "/v1/sessions/conv_src/fork"
  private let fsPath = "/v1/hosts/host_a/filesystem"
  private let runPath = "/v1/hosts/host_a/runners"
  private let forked: HttpResponse = .json(
    #"{"id":"conv_fork","status":"idle","created_at":5,"permission_level":4}"#, status: 201)
  private func beginFlow(
    fork: HttpResponse, launch: HttpResponse = .json("{}"), kind: ForkViewState.Kind = .session,
    upTo: String? = nil, hostID: String? = "host_a", requests: ForkRequests? = nil
  ) async throws -> FlowEnv {
    let srv = AppServer()
    srv.routeGet([
      "/v1/hosts": #"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#,
      "/v1/agents": #"{"data":[],"has_more":false}"#,
      fsPath:
        #"{"data":[{"name":"repo","path":"/home/user/repo","type":"directory"}],"has_more":false}"#,
      "\(fsPath)/home/user/repo": #"{"data":[],"has_more":false}"#,
      "\(fsPath)/work/project": #"{"data":[],"has_more":false}"#,
    ])
    _ = (srv.route(forkPath, fork), srv.route(runPath, launch))
    let conn = try await signedInStore(srv)
    let (store, flow) = (try req(conn.makeForkStore()), ForkFlow())
    let cfg = Fix.configuration(
      agentID: "ag_clone", harness: "codex-native", hostID: hostID, unreported: true)
    let src = Fix.summary(
      "conv_src", title: "Plan", updatedAt: 1, workspace: "/work/project",
      agentName: "codex-native-ui", permission: 4, editable: true, configuration: cfg)
    let ctx = ForkContext(source: src, upToResponseID: upTo, kind: kind)
    await flow.begin(ctx, requests: requests) { store }
    return FlowEnv(srv: srv, store: store, flow: flow, ctx: ctx)
  }
  private func runFork(_ flow: ForkFlow, dir: String = "", start: Bool = false, shown: Opened) async
  {
    await flow.fork(
      agentID: "ag_clone", directory: dir, start: start, open: { shown.sessions.append($0) },
      report: { shown.reports.append($0) })
  }
  private func holdFork(
    _ srv: AppServer, _ flow: ForkFlow, dir: String = "", start: Bool = false,
    holdPath: String? = nil
  ) async -> HeldFork {
    let (gate, shown) = (srv.hold(holdPath ?? forkPath), Opened())
    let task = Task { await runFork(flow, dir: dir, start: start, shown: shown) }
    await wait { gate.arrivals == 1 }
    return HeldFork(gate: gate, shown: shown, task: task)
  }
  @Test func detachedOutcomeAndReattach() async throws {
    for succeeds in [true, false] {
      let env = try await beginFlow(
        fork: succeeds ? forked : .json(#"{"detail":"Missing response"}"#, status: 400))
      let held = await holdFork(env.srv, env.flow)
      defer { held.gate.release() }
      let reqs = env.flow.requests
      env.flow.sheet = nil
      let creating = reqs.notice?.kind == .creating
      held.gate.release()
      await held.task.value
      let notice = try req(reqs.notice)
      chk(creating, held.shown.sessions.isEmpty, held.shown.reports.isEmpty)
      if succeeds {
        for _ in 0..<2 { reqs.open(notice.banner) { held.shown.sessions.append($0) } }
        chk(
          notice.banner.message == "Session created", notice.banner.actionTitle == "Open",
          held.shown.sessions == ["conv_fork"])
      } else {
        chk(
          notice.kind == .failed, notice.banner.message.contains("Missing response"),
          notice.banner.actionTitle == nil)
        reqs.dismiss(notice.banner)
      }
      #expect(reqs.notice == nil)
      let reEnv = try await beginFlow(
        fork: succeeds ? forked : .json(#"{"detail":"No such response"}"#, status: 400),
        kind: .fromMessage(rowID: "row_a"), upTo: "resp_a")
      let reHeld = await holdFork(reEnv.srv, reEnv.flow)
      defer { reHeld.gate.release() }
      let disappeared = reEnv.flow.actions(open: { _ in }, report: { _ in }).disappeared
      disappeared?()
      let (fresh, other) = (Opened(), ForkFlow())
      let route = ForkResultRoute(
        open: { fresh.sessions.append($0) }, report: { fresh.reports.append($0) })
      await other.begin(reEnv.ctx, requests: reEnv.flow.requests, route: route) {
        Issue.record("duplicate store")
        return nil
      }
      let reattached =
        reEnv.flow.context == nil && other.viewState?.isForking == true
        && reEnv.flow.requests.notice == nil
      await runFork(other, shown: Opened())
      _ = (disappeared?(), reHeld.gate.release())
      await reHeld.task.value
      chk(
        reattached, reHeld.gate.arrivals == 1, reHeld.shown.sessions.isEmpty,
        reEnv.flow.requests.notice == nil,
        succeeds ? fresh.sessions == ["conv_fork"] : fresh.sessions.isEmpty,
        succeeds ? other.viewState == nil : other.viewState?.errorMessage == "No such response")
    }
  }
  @Test func uncertainReceiptRefusalOpenAndLaunchBanner() async throws {
    let env = try await beginFlow(fork: .json("{}", status: 502))
    let sent = await holdFork(env.srv, env.flow)
    defer { sent.gate.release() }
    _ = (env.flow.cancel(), sent.gate.release())
    await sent.task.value
    let warning = try req(env.store.errorMessage)
    let lostNotice = env.flow.requests.notice?.banner.message
    await env.flow.begin(env.ctx) {
      Issue.record("lost warning")
      return nil
    }
    let blockedOK = env.flow.viewState?.errorMessage == warning && !env.store.canFork
    env.flow.cancel()
    let msgEnv = try await beginFlow(
      fork: .json(#"{"error":{"message":"No such response"}}"#, status: 400),
      launch: .json("{}", status: 404), kind: .fromMessage(rowID: "item_a"), upTo: "resp_2")
    let shown = Opened()
    await runFork(msgEnv.flow, dir: "/work/project", shown: shown)
    let refusedOK =
      msgEnv.flow.viewState?.title == "Fork from this response"
      && msgEnv.flow.viewState?.errorMessage == "No such response" && shown.sessions.isEmpty
    msgEnv.srv.route(forkPath, forked)
    await runFork(msgEnv.flow, dir: "/work/project", shown: shown)
    let reqs = ForkRequests(presentsBanners: true)
    let lEnv = try await beginFlow(
      fork: forked, launch: .json(#"{"detail":"Host busy"}"#, status: 409), requests: reqs)
    let lHeld = await holdFork(
      lEnv.srv, lEnv.flow, dir: "/work/project", start: true, holdPath: runPath)
    defer { lHeld.gate.release() }
    let midOK =
      lHeld.shown.sessions == ["conv_fork"] && lEnv.flow.viewState == nil && reqs.notice == nil
    lHeld.gate.release()
    await lHeld.task.value
    let notice = try req(reqs.notice)
    chk(
      sent.shown.sessions.isEmpty, lostNotice == warning, blockedOK, env.store.canFork,
      sent.gate.arrivals == 1, refusedOK, shown.sessions == ["conv_fork"], shown.reports.isEmpty,
      msgEnv.flow.viewState == nil, midOK, lHeld.shown.sessions == ["conv_fork"],
      notice.kind == .failed, notice.destination == "conv_fork",
      notice.banner.message.contains("Host busy"), lEnv.srv.count("POST", forkPath) == 1)
  }
  @Test func directoryValidationAndCancelledProbe() async throws {
    let okRun: HttpResponse = .json(#"{"runner_id":"runner_a"}"#)
    func hasPost(_ srv: AppServer) -> Bool { srv.http.requests.contains { $0.method == "POST" } }
    func runBody(_ srv: AppServer) throws -> String? {
      String(
        data: try req(srv.http.requests.last { $0.url.hasSuffix("/runners") }).body ?? Data(),
        encoding: .utf8)
    }
    let (env, shown) = (try await beginFlow(fork: forked, launch: okRun), Opened())
    await runFork(env.flow, dir: "relative", start: true, shown: shown)
    let relProbed = env.srv.http.requests.contains { $0.url.contains("/filesystem") }
    await runFork(env.flow, dir: "/missing", start: true, shown: shown)
    let (rejDir, missPosted) = (env.flow.viewState?.rejectedDirectory, hasPost(env.srv))
    await runFork(env.flow, dir: "~/repo/", start: true, shown: shown)
    let probes = env.srv.http.requests.filter { $0.url.contains("/filesystem") }
    chk(
      !relProbed, rejDir == "/missing", !missPosted, shown.sessions == ["conv_fork"],
      probes.count == 3, probes.allSatisfy { $0.url.contains("limit=1") },
      try runBody(env.srv)?.contains("/home/user/repo") == true)
    let recEnv = try await beginFlow(
      fork: forked, launch: okRun, kind: .anotherDirectory, hostID: nil)
    let rec = Opened()
    func recover(_ path: String, host: String?, sandbox: Bool = false) async {
      let choice = mod(
        ForkChoices(agentID: "ag_clone", directory: path, start: false, hostID: host)
      ) { $0.isSandbox = sandbox }
      await recEnv.flow.fork(
        choice, open: { rec.sessions.append($0) }, report: { rec.reports.append($0) })
    }
    await recover("/path", host: nil)
    let noHostErr = recEnv.flow.viewState?.errorMessage
    for (path, host, sandbox) in [
      ("/path", "host_a", true), ("", "host_a", false), ("/path", "removed", false),
    ] { await recover(path, host: host, sandbox: sandbox) }
    let skipProbed = recEnv.srv.http.requests.contains { $0.url.contains("/filesystem") }
    await recover("/missing", host: "host_a")
    let (recMissErr, recMissPost) = (recEnv.flow.viewState?.errorMessage, hasPost(recEnv.srv))
    await recover("~/repo", host: "host_a")
    chk(
      noHostErr?.contains("no host") == true, !skipProbed, recMissErr?.contains("/missing") == true,
      !recMissPost, rec.sessions == ["conv_fork"],
      try runBody(recEnv.srv)?.contains("/home/user/repo") == true)
    for kind in [ForkViewState.Kind.anotherDirectory, .session] {
      let cEnv = try await beginFlow(fork: forked, kind: kind)
      let held = await holdFork(
        cEnv.srv, cEnv.flow, dir: "/home/user/repo", start: true,
        holdPath: "\(fsPath)/home/user/repo")
      defer { held.gate.release() }
      await runFork(cEnv.flow, dir: "/home/user/repo", start: true, shown: held.shown)
      let arrivals = held.gate.arrivals
      _ = await (cEnv.flow.cancel(), cEnv.flow.begin(cEnv.ctx) { cEnv.store })
      held.gate.release()
      await held.task.value
      chk(
        arrivals == 1, cEnv.flow.context == cEnv.ctx, held.shown.sessions.isEmpty,
        !hasPost(cEnv.srv))
    }
  }
}
