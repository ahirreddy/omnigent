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
  "/v1/me": .json(#"{"user_id":"u1"}"#), "/v1/sessions": TestJSON.list([]),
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
    var (reports, seenScreen, restored) = ([String](), nil as AuthScreen?, [String]())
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
    await second.connectNow(accountsURL)
    await waitTen("restore") { second.store.isSignedIn }
    let third = try launchAccounts(
      secure, defaults: defs,
      routes: modifying(accountsRoutes) {
        $0["/v1/me"] = .json(#"{"detail":"Token revoked"}"#, status: 401)
      })
    await third.connectNow(accountsURL)
    await waitTen("password form") { isSignInRequired(third.store.phase) }
    chk(
      first.flowError == nil, reports.count == 1,
      RememberedAccounts(defaults: defs).user(for: accountsURL) == "u1", restored.count == 1,
      second.store.connectedServer?.userId == "u1", third.flowError != nil, !third.store.isSignedIn)
  }
}

#if os(macOS)
  extension SignInControllerTests {
    @Test func databricksLoopbackRefusalAndCancel() async throws {
      func wsCtrl(_ open: @escaping @MainActor @Sendable (URL) -> Bool) async throws
        -> SignInController
      {
        let cfg = HostConfig(
          urlPolicy: .development, oidcRedirect: .none,
          databricks: DatabricksOAuthSettings(clientId: "omnigent", redirectUrl: "http://localhost")
        )
        let ctrl = SignInController(
          store: ConnectionStore(
            core: try makeClientCore(
              http: FakeHttpTransport(routes: TestWorkspace.routes), config: cfg)),
          opener: OmnigentAppUI.ExternalURLOpener(open: open), defaults: try scratchDefaults())
        await ctrl.connectNow(TestWorkspace.url)
        await waitTen("ws") { isSignInRequired(ctrl.store.phase) }
        return ctrl
      }
      var (openedURLs, redirectErr) = ([URL](), nil as (any Error)?)
      let method = SignInOption.databricksWorkspace(workspaceHost: TestWorkspace.host)
      let ctrl = try await wsCtrl { url in
        openedURLs.append(url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let redir = items.first(where: { $0.name == "redirect_uri" })?.value,
          let state = items.first(where: { $0.name == "state" })?.value,
          let callback = URL(string: "\(redir)/?code=abc&state=\(state)")
        else { return false }
        Task {
          do {
            let sess = URLSession(configuration: .ephemeral)
            defer { sess.finishTasksAndInvalidate() }
            _ = try await sess.data(from: callback)
          } catch { redirectErr = error }
        }
        return true
      }
      ctrl.actions.startBrowserSignIn(method)
      await waitTen("databricks") { ctrl.store.isSignedIn && ctrl.method == nil }
      let opened = try req(openedURLs.first)
      let redirect = URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems?.first {
        $0.name == "redirect_uri"
      }?.value
      let (refused, cancelled) = try await (wsCtrl { _ in false }, wsCtrl { _ in true })
      refused.actions.startBrowserSignIn(method)
      await waitTen("refusal") { refused.flowError != nil }
      cancelled.actions.startBrowserSignIn(method)
      await waitTen("started") { cancelled.method != nil }
      try await Task.sleep(for: .milliseconds(100))
      cancelled.actions.cancel()
      await waitTen("cancelled") {
        isSignInRequired(cancelled.store.phase) && cancelled.method == nil
      }
      chk(
        ctrl.flowError == nil, redirectErr == nil, ctrl.store.connectedServer?.userId == "ada",
        opened.host() == TestWorkspace.host, opened.path() == "/oidc/v1/authorize",
        redirect?.hasPrefix("http://localhost:") == true, !refused.store.isSignedIn,
        cancelled.flowError == nil)
    }
  }
#endif

#if os(iOS)
  @Suite("Phone relay pairing", .timeLimit(.minutes(1))) struct PhoneRelayPairingTests {
    @Test func localFailureConfirmedWorkspaceAndForgetAcrossScenes() async throws {
      let (signIn, msg) = (
        try launchAccounts(InMemorySecureStore(), defaults: scratchDefaults()),
        "The connection to your Mac timed out."
      )
      signIn.pairedConnect = { _ in throw CoreError.Transport(kind: .offline, message: msg) }
      await signIn.connectNow("https://team.example.com")
      let (routes, session) = try (
        PhoneRelayRoutes(defaults: scratchDefaults()),
        ServerSession(connection: accountsStore(InMemorySecureStore()))
      )
      var (saved, opened) = (URL(string: "https://previous.example"), nil as PhoneRelayLink?)
      await session.signIn.connectNow("https://previous.example")
      session.signIn.onServerChange = { saved = $0 }
      let ctrl = PhoneRelayPairingController(routes: routes)
      let controls = ctrl.actions(for: session) { opened = $0 }
      let (origin, server) = ("https://team.example.com", try reqURL("https://team.example.com"))
      let link = try PhoneRelayLink(
        serverURL: server, host: "desk.local", port: 443, key: PhoneRelayLink.generateKey(),
        sharesAccount: true)
      let offer = try req(try controls.readCameraCode(link.qrText))
      let beforeOpen = opened == nil
      try offer.connect()
      let first = try req(ctrl.pairing(for: server))
      try offer.connect()
      let rescanned = try req(ctrl.pairing(for: server))
      chk(
        signIn.flowError == SignInError(category: .transport, message: msg), beforeOpen,
        opened == link, ctrl.pairing(for: server.appending(path: "other")) == nil,
        rescanned.id != first.id, saved == nil, session.signIn.lastServerUrl == nil,
        routes.isPaired(serverURL: server))
      func scene(_ target: String) async throws -> ServerSession {
        let store = try accountsStore(InMemorySecureStore())
        await store.connect(serverURL: target)
        _ = try req(await store.signIn(username: "user", password: "test"))
        await waitTen("sign in") { store.isSignedIn }
        return ServerSession(connection: store)
      }
      let (firstScene, secondScene, other) = try await (
        scene(origin), scene(origin), scene("https://other.example.com")
      )
      for item in [firstScene, secondScene, other] { _ = ctrl.actions(for: item) { _ in } }
      controls.forget(origin)
      await waitTen("disconnect") {
        !firstScene.connection.isSignedIn && !secondScene.connection.isSignedIn
      }
      chk(other.connection.isSignedIn, !routes.isPaired(serverURL: server))
    }
  }
#endif

@Suite("Browser sign-in", .serialized, .timeLimit(.minutes(1))) struct SignInBrowserTests {
  private let tokPath = "/auth/native-token"
  private let pollPath = "/auth/cli-poll"
  private func oidcServer() -> ScriptedServer {
    applying(ScriptedServer()) {
      $0.routeAll([
        "/.well-known/omnigent.json": ManifestFixtures.oidc,
        "/v1/info": #"{"single_user":false,"accounts_enabled":false}"#,
      ])
      $0.fail("/v1/me", status: 401, detail: "sign in")
    }
  }
  private func controller(_ srv: ScriptedServer) throws -> (SignInController, Opened) {
    let browser = Opened()
    return (
      SignInController(
        store: ConnectionStore(
          core: try makeClientCore(http: srv.http, scheduler: TestScheduler(sleepScale: 0.01))),
        opener: browser.opener, defaults: try scratchDefaults()), browser
    )
  }
  private func reason(_ ctrl: SignInController) -> String? {
    switch ctrl.state.phase {
    case .signInRequired(_, _, _, _, let why): why?.message
    case .failed(_, let err): err.message
    default: nil
    }
  }
  @Test func loopbackAndTicketSignInFlows() async throws {
    let (srv, method) = (oidcServer(), SignInOption.loopbackBrowser(path: "/callback"))
    let (ctrl, browser) = try controller(srv)
    await ctrl.connectNow(localBase)
    browser.succeeds = false
    ctrl.actions.startBrowserSignIn(method)
    await wait { reason(ctrl) != nil }
    #expect(reason(ctrl)?.hasPrefix("Could not open the sign-in page in your browser") == true)
    browser.succeeds = true
    func startLoop() async throws -> URLComponents {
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
      callback.queryItems = [
        URLQueryItem(name: "code", value: "abc"),
        URLQueryItem(
          name: "state", value: state ?? query.first { $0.name == "native_state" }?.value),
      ].filter { $0.value != nil }
      _ = try await URLSession.shared.data(from: try req(callback.url))
    }
    _ = try await startLoop()
    ctrl.actions.cancel()
    await wait { isSignInRequired(ctrl.store.phase) }
    let cancelNotice = ctrl.state.notice
    try await answer(try await startLoop(), state: "forged")
    await wait { reason(ctrl) != nil }
    let forgedSent = srv.has("POST", tokPath)
    srv.fail(tokPath, status: 400, detail: "bad code")
    try await answer(try await startLoop())
    await wait { reason(ctrl) != nil }
    srv.json(tokPath, #"{"token":"session-1","refresh_token":"r1","user_id":"u1"}"#)
    let good = try await startLoop()
    var (signedIn, left, tickSignedIn) = ([ConnectedServer](), [URL?](), [ConnectedServer]())
    ctrl.onSignedIn = { signedIn.append($0) }
    srv.json("/v1/me", #"{"user_id":"u1"}"#)
    try await answer(good)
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
    tickSrv.fail(pollPath, status: 410, detail: "expired")
    await wait { reason(tickCtrl) != nil }
    let expiredNil = tickCtrl.method == nil
    tickSrv.json(pollPath, "{}", 202)
    tickCtrl.onServerChange = { left.append($0) }
    tickCtrl.actions.startBrowserSignIn(.browserTicket)
    await wait { tickBrowser.urls.count == 2 }
    tickCtrl.actions.cancel()
    await wait { tickCtrl.store.phase == .disconnected }
    await tickCtrl.connectNow(localBase)
    tickSrv.routeAll([
      pollPath: #"{"token":"session-1","user_id":"u1","expires_in":60}"#,
      "/v1/me": #"{"user_id":"u1"}"#,
    ])
    tickCtrl.onSignedIn = { tickSignedIn.append($0) }
    tickCtrl.actions.startBrowserSignIn(.browserTicket)
    await wait { !tickSignedIn.isEmpty }
    let (outCtrl, _) = try controller(ScriptedServer())
    await outCtrl.connectNow(localBase)
    outCtrl.actions.signOut()
    await wait { outCtrl.state.notice != nil }
    chk(
      cancelNotice == "Sign-in was cancelled.", !forgedSent, srv.hits(tokPath, "POST") == 2,
      signedIn.first?.userId == "u1", expiredNil, left == [nil],
      tickBrowser.urls.last?.query?.contains("ticket=t1") == true,
      tickSignedIn.first?.userId == "u1", outCtrl.state.notice?.contains("signed out") == true)
  }
}

@Suite("Fork flow") struct ForkFlowTests {
  private let forkPath = "/v1/sessions/conv_src/fork"
  private let fsPath = "/v1/hosts/host_a/filesystem"
  private let runPath = "/v1/hosts/host_a/runners"
  private let forked: HttpResponse = .json(
    #"{"id":"conv_fork","status":"idle","created_at":5,"permission_level":4}"#, status: 201)
  private struct FlowEnv {
    let srv: ScriptedServer
    let store: ForkStore
    let flow: ForkFlow
    let ctx: ForkContext
  }
  private struct HeldFork {
    let gate: RouteGate
    let shown: Opened
    let task: Task<Void, Never>
  }
  private func beginFlow(
    fork: HttpResponse, launch: HttpResponse = .json("{}"), kind: ForkViewState.Kind = .session,
    upTo: String? = nil, hostID: String? = "host_a", requests: ForkRequests? = nil
  ) async throws -> FlowEnv {
    let srv = ScriptedServer()
    srv.routeAll([
      "/v1/hosts": #"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#,
      "/v1/agents": #"{"data":[],"has_more":false}"#,
      fsPath:
        #"{"data":[{"name":"repo","path":"/home/user/repo","type":"directory"}],"has_more":false}"#,
      "\(fsPath)/home/user/repo": #"{"data":[],"has_more":false}"#,
      "\(fsPath)/work/project": #"{"data":[],"has_more":false}"#,
    ])
    srv.route(forkPath, fork)
    srv.route(runPath, launch)
    let (store, flow) = (try req(try await signedInStore(srv).makeForkStore()), ForkFlow())
    let src = Fix.summary(
      "conv_src", title: "Plan", updatedAt: 1, workspace: "/work/project",
      agentName: "codex-native-ui", permission: 4, editable: true,
      config: Fix.config(
        agentID: "ag_clone", harness: "codex-native", hostID: hostID, unreported: true))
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
    _ srv: ScriptedServer, _ flow: ForkFlow, dir: String = "", start: Bool = false,
    holdPath: String? = nil
  ) async -> HeldFork {
    let (gate, shown) = (srv.hold(holdPath ?? forkPath), Opened())
    let task = Task { await runFork(flow, dir: dir, start: start, shown: shown) }
    await wait { gate.arrivals == 1 }
    return HeldFork(gate: gate, shown: shown, task: task)
  }
  @Test func detachedOutcomeReattachErrorsAndValidation() async throws {
    let env = try await beginFlow(fork: forked)
    let held = await holdFork(env.srv, env.flow)
    defer { held.gate.release() }
    env.flow.sheet = nil
    let creating = env.flow.requests.notice?.kind == .creating
    held.gate.release()
    await held.task.value
    let okNotice = try req(env.flow.requests.notice)
    for _ in 0..<2 { env.flow.requests.open(okNotice.banner) { held.shown.sessions.append($0) } }
    chk(
      creating, okNotice.banner.actionTitle == "Open", held.shown.sessions == ["conv_fork"],
      env.flow.requests.notice == nil)
    let failEnv = try await beginFlow(fork: .json(#"{"detail":"Missing response"}"#, status: 400))
    let fHeld = await holdFork(failEnv.srv, failEnv.flow)
    defer { fHeld.gate.release() }
    failEnv.flow.sheet = nil
    fHeld.gate.release()
    await fHeld.task.value
    let failNotice = try req(failEnv.flow.requests.notice)
    failEnv.flow.requests.dismiss(failNotice.banner)
    chk(
      failNotice.kind == .failed, failNotice.banner.message.contains("Missing response"),
      failEnv.flow.requests.notice == nil)
    let reEnv = try await beginFlow(
      fork: forked, kind: .fromMessage(rowID: "row_a"), upTo: "resp_a")
    let reHeld = await holdFork(reEnv.srv, reEnv.flow)
    defer { reHeld.gate.release() }
    reEnv.flow.actions(open: { _ in }, report: { _ in }).disappeared?()
    let (fresh, other) = (Opened(), ForkFlow())
    await other.begin(
      reEnv.ctx, requests: reEnv.flow.requests,
      route: ForkResultRoute(
        open: { fresh.sessions.append($0) }, report: { fresh.reports.append($0) })
    ) {
      Issue.record("duplicate store")
      return nil
    }
    let reattached = reEnv.flow.context == nil && other.viewState?.isForking == true
    await runFork(other, shown: Opened())
    reHeld.gate.release()
    await reHeld.task.value
    chk(
      reattached, reHeld.gate.arrivals == 1, fresh.sessions == ["conv_fork"], other.viewState == nil
    )
    let uEnv = try await beginFlow(fork: .json("{}", status: 502))
    let sent = await holdFork(uEnv.srv, uEnv.flow)
    defer { sent.gate.release() }
    uEnv.flow.cancel()
    sent.gate.release()
    await sent.task.value
    let warn = try req(uEnv.store.errorMessage)
    await uEnv.flow.begin(uEnv.ctx) {
      Issue.record("lost warning")
      return nil
    }
    let blockedOK = uEnv.flow.viewState?.errorMessage == warn && !uEnv.store.canFork
    uEnv.flow.cancel()
    let reqs = ForkRequests(presentsBanners: true)
    let lEnv = try await beginFlow(
      fork: forked, launch: .json(#"{"detail":"Host busy"}"#, status: 409), requests: reqs)
    let lHeld = await holdFork(
      lEnv.srv, lEnv.flow, dir: "/work/project", start: true, holdPath: runPath)
    defer { lHeld.gate.release() }
    let midOK = lHeld.shown.sessions == ["conv_fork"] && lEnv.flow.viewState == nil
    lHeld.gate.release()
    await lHeld.task.value
    chk(
      uEnv.flow.requests.notice?.banner.message == warn, blockedOK, uEnv.store.canFork, midOK,
      reqs.notice?.kind == .failed, reqs.notice?.destination == "conv_fork",
      reqs.notice?.banner.message.contains("Host busy") == true)
    let okRun: HttpResponse = .json(#"{"runner_id":"runner_a"}"#)
    let hasPost: (ScriptedServer) -> Bool = { $0.http.requests.contains { $0.method == "POST" } }
    let runBody: (ScriptedServer) throws -> String? = {
      String(
        data: try req($0.http.requests.last { $0.url.hasSuffix("/runners") }).body ?? Data(),
        encoding: .utf8)
    }
    let (vEnv, shown) = (try await beginFlow(fork: forked, launch: okRun), Opened())
    await runFork(vEnv.flow, dir: "relative", start: true, shown: shown)
    let relProbed = vEnv.srv.http.requests.contains { $0.url.contains("/filesystem") }
    await runFork(vEnv.flow, dir: "/missing", start: true, shown: shown)
    let (rejDir, missPosted) = (vEnv.flow.viewState?.rejectedDirectory, hasPost(vEnv.srv))
    await runFork(vEnv.flow, dir: "~/repo/", start: true, shown: shown)
    let probes = vEnv.srv.http.requests.filter { $0.url.contains("/filesystem") }
    let (recEnv, rec) = (
      try await beginFlow(fork: forked, launch: okRun, kind: .anotherDirectory, hostID: nil),
      Opened()
    )
    func recover(_ path: String, host: String?, sandbox: Bool = false) async {
      await recEnv.flow.fork(
        modifying(ForkChoices(agentID: "ag_clone", directory: path, start: false, hostID: host)) {
          $0.isSandbox = sandbox
        }, open: { rec.sessions.append($0) }, report: { rec.reports.append($0) })
    }
    await recover("/path", host: nil)
    let noHostErr = recEnv.flow.viewState?.errorMessage
    for (path, host, sandbox) in [
      ("/path", "host_a", true), ("", "host_a", false), ("/path", "removed", false),
    ] { await recover(path, host: host, sandbox: sandbox) }
    let skipProbed = recEnv.srv.http.requests.contains { $0.url.contains("/filesystem") }
    await recover("~/repo", host: "host_a")
    let cEnv = try await beginFlow(fork: forked, kind: .anotherDirectory)
    let cHeld = await holdFork(
      cEnv.srv, cEnv.flow, dir: "/home/user/repo", start: true, holdPath: "\(fsPath)/home/user/repo"
    )
    defer { cHeld.gate.release() }
    await runFork(cEnv.flow, dir: "/home/user/repo", start: true, shown: cHeld.shown)
    let arrivals = cHeld.gate.arrivals
    cEnv.flow.cancel()
    await cEnv.flow.begin(cEnv.ctx) { cEnv.store }
    cHeld.gate.release()
    await cHeld.task.value
    chk(
      !relProbed, rejDir == "/missing", !missPosted, shown.sessions == ["conv_fork"],
      probes.allSatisfy { $0.url.contains("limit=1") },
      try runBody(vEnv.srv)?.contains("/home/user/repo") == true,
      noHostErr?.contains("no host") == true, !skipProbed, rec.sessions == ["conv_fork"],
      try runBody(recEnv.srv)?.contains("/home/user/repo") == true, arrivals == 1,
      cEnv.flow.context == cEnv.ctx, !hasPost(cEnv.srv))
  }
}
