import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Security
import Testing

@testable import OmnigentServices
@testable import OmnigentStores

nonisolated private let workspaceRoutes: [String: HttpResponse] = [
  "/oidc/.well-known/openid-configuration": .json(TestWorkspace.discovery),
  "/oidc/v1/token": .json(
    #"{"access_token":"access-1","refresh_token":"refresh-1","token_type":"Bearer","expires_in":3600}"#
  ),
  "/api/2.0/omnigent/v1/info": .json(#"{"single_user":false,"accounts_enabled":false}"#),
  "/api/2.0/omnigent/v1/me": .json(#"{"user_id":"ada"}"#),
  "/api/2.0/omnigent/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
]

@MainActor
@Suite("Connection lifecycle, events, and recovery", .timeLimit(.minutes(1)))
struct ConnectionStoreTests {
  private let manifestPath = "/.well-known/omnigent.json"
  private let expired = CoreError.Auth(
    kind: .credentialExpired, failure: .expired, message: "Sign in again", detail: nil)
  private let lost = CoreError.Link(
    kind: .connection, message: "connection lost", requiresSignIn: false)
  private let unreachable = CoreError.Transport(kind: .offline, message: "refused")
  private var outage: ReachabilitySignal { .disrupted(.reconnecting(reason: lost, failures: 2)) }

  private func serverWithSession() -> RouteServer {
    let srv = RouteServer()
    let row = #"{"id":"conv_a","title":"Private","status":"idle","created_at":1,"updated_at":2}"#
    srv.route("/v1/sessions", .json(#"{"object":"list","has_more":false,"data":[\#(row)]}"#))
    return srv
  }
  private func accountsServer(needsSetup: Bool = false, withSession: Bool = false) -> RouteServer {
    let srv = withSession ? serverWithSession() : RouteServer()
    srv.route(manifestPath, .json(#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#))
    let info = #"{"single_user":false,"accounts_enabled":true,"needs_setup":\#(needsSetup)}"#
    srv.route("/v1/info", .json(info))
    return srv
  }
  private func token(_ user: String = "admin") -> HttpResponse {
    .json(#"{"token":"tok-\#(user)","expires_in":3600,"user":{"id":"\#(user)"}}"#)
  }
  private func account(_ user: String) -> ConnectedServer {
    ConnectedServer(
      baseUrl: defaultServerURL, serverName: nil, userId: user, accountId: user, mode: .accounts)
  }
  private func waitSignInRequired(_ store: ConnectionStore) async throws {
    try await eventually("sign-in required") {
      if case .signInRequired = store.phase { return true }
      return false
    }
  }
  private func expectClearedList(_ store: ConnectionStore) {
    let list = store.sessionList
    #expect(list.visible.isEmpty && list.sessionsByID.isEmpty && list.needsResponse.isEmpty)
    #expect(!list.isLoaded && list.viewerID == nil && list.unreadIDs.isEmpty)
    #expect(list.draftSessionIDs.isEmpty)
  }
  private func sessionEvents(for sid: String) -> [CoreEvent] {
    let ins = TranscriptChange(
      rows: [.insert(index: 1, row: transcriptRow("b"))], header: nil, sections: nil)
    return [
      .transcriptReset(
        sessionId: sid, revision: 7, rows: [transcriptRow("a")], header: sessionHeader(sid),
        sections: [], decisions: []),
      .transcriptChanged(sessionId: sid, revision: 8, change: ins),
      .sessionLinkChanged(sessionId: sid, state: .connecting), .sessionHydrated(sessionId: sid),
      .historyPagingChanged(sessionId: sid, hasOlder: true, isLoading: false),
      .decisionsChanged(sessionId: sid, decisions: []),
      .sessionFailure(sessionId: sid, message: "bad"),
      .sessionSuperseded(sessionId: sid, targetSessionId: "conv_b"),
      .sessionClosed(sessionId: sid),
    ]
  }

  @Test func discoveryFailureStartupAndAccounts() async throws {
    let store = try disconnectedStore(RouteServer())
    #expect(store.state.serverURL == nil && !store.isConnected && store.discovery == nil)
    await store.discover(serverURL: "  \(defaultServerURL)\n")
    #expect(store.isConnected && store.state.serverURL == store.discovery?.baseUrl)
    #expect(store.errorMessage == nil && !store.isLoading)
    let failSrv = RouteServer()
    failSrv.fail(manifestPath)
    let failStore = try disconnectedStore(failSrv)
    await failStore.connect(serverURL: defaultServerURL)
    #expect(failStore.errorMessage != nil && failStore.state.serverURL == defaultServerURL)
    #expect(!failStore.isConnected && !failStore.isSignedIn && failStore.connectedServer == nil)
    #expect(failSrv.requests(to: "/v1/me").isEmpty)
    let holdSrv = RouteServer()
    let holdStore = try disconnectedStore(holdSrv)
    try await whileHeld(holdSrv, path: manifestPath, method: "GET") {
      await holdStore.discover(serverURL: defaultServerURL)
    } during: {
      #expect(holdStore.isLoading && holdStore.state.serverURL == defaultServerURL)
      holdStore.reset()
      #expect(holdStore.state == .idle)
    }
    #expect(holdStore.state == .idle)
    let dropSrv = RouteServer()
    dropSrv.dropConnection("/v1/info")
    let dropStore = try disconnectedStore(dropSrv)
    await dropStore.connect(serverURL: defaultServerURL)
    #expect(!dropStore.isSignedIn && dropStore.issues.count == 1)
    #expect(dropStore.issues.first?.scope == .connection)
    dropStore.dismissIssues()
    #expect(dropStore.issues.isEmpty)
    let live = HostServices.live()
    let broken = ConnectionStore(
      services: HostServices(
        http: live.http, eventStreams: live.eventStreams, webSockets: live.webSockets,
        clock: live.clock, scheduler: live.scheduler, secureStore: InMemorySecureStore(),
        entropy: SystemEntropySource(fill: { _ in errSecNotAvailable }),
        settings: live.settings, managedPreferences: live.managedPreferences))
    #expect(broken.core == nil && broken.conversation("conv_a") == nil)
    let issue = try #require(broken.issues.last)
    guard case .failed(let serverURL, let error) = broken.phase else {
      Issue.record("phase: \(broken.phase)")
      return
    }
    #expect(serverURL.isEmpty && error.message == issue.error.message)
    await broken.discover(serverURL: " \(defaultServerURL) ")
    #expect(broken.state == .failed(serverURL: defaultServerURL, message: error.message))
    let setupSrv = accountsServer(needsSetup: true)
    setupSrv.route("/auth/setup", token())
    setupSrv.route("/v1/me", .json(#"{"user_id":"admin"}"#))
    let acctStore = try disconnectedStore(setupSrv)
    await acctStore.connect(serverURL: defaultServerURL)
    let created = await acctStore.createAccount(invite: nil, username: "admin", password: "pw")
    #expect(created?.userId == "admin" && acctStore.issues.isEmpty)
    #expect(setupSrv.requests(to: "/auth/setup", method: "POST").count == 1)
    try await eventually("signed in") { acctStore.isSignedIn }
    let first = try #require(acctStore.conversation("conv_a"))
    let wsStore = try #require(acctStore.workspace("conv_a"))
    let terms = try #require(acctStore.terminals("conv_a"))
    #expect(acctStore.conversation("conv_a") === first && acctStore.workspace("conv_a") === wsStore)
    #expect(acctStore.workspace("conv_a", environmentID: "other") !== wsStore)
    #expect(acctStore.terminals("conv_a") === terms)
    acctStore.closeConversation("conv_a")
    #expect(acctStore.conversations["conv_a"] == nil && acctStore.workspaceStores["conv_a"] == nil)
    #expect(acctStore.terminalStores["conv_a"] == nil && acctStore.conversation("conv_a") !== first)
  }

  @Test func databricksSignInExpirySignOutAndAccountSwitch() async throws {
    let oauth = DatabricksOAuthSettings(clientId: "omnigent", redirectUrl: "http://localhost")
    let core = try makeCore(http: FakeHttpTransport(routes: workspaceRoutes), databricks: oauth)
    let dbStore = ConnectionStore(core: core)
    await dbStore.connect(serverURL: TestWorkspace.url)
    try await waitSignInRequired(dbStore)
    let begin = { try #require(dbStore.beginDatabricksSignIn(loopbackPort: 8123)) }
    let redirect: (DatabricksChallenge) throws -> URL = { challenge in
      let comps = try #require(URLComponents(string: challenge.authorizeUrl))
      let state = comps.queryItems?.first { $0.name == "state" }?.value ?? ""
      return try #require(
        URL(string: "http://localhost:8123\(challenge.callbackPath)?code=abc&state=\(state)"))
    }
    let older = try begin()
    let newer = try begin()
    #expect(older.attemptId != newer.attemptId)
    dbStore.cancelDatabricksSignIn(older)
    #expect(dbStore.databricksChallenge == newer)
    dbStore.cancelDatabricksSignIn(newer)
    #expect(dbStore.databricksChallenge == nil)
    dbStore.dismissIssues()
    let cancelledURL = try redirect(newer)
    #expect(await dbStore.completeDatabricksSignIn(newer, callbackURL: cancelledURL) == nil)
    #expect(!dbStore.isSignedIn)
    let bad = try begin()
    dbStore.dismissIssues()
    let forged = try #require(
      URL(string: "http://localhost:8123\(bad.callbackPath)?code=abc&state=forged"))
    #expect(await dbStore.completeDatabricksSignIn(bad, callbackURL: forged) == nil)
    #expect(dbStore.issues.count == 1 && dbStore.databricksChallenge == nil && !dbStore.isSignedIn)
    let valid = try begin()
    #expect(dbStore.databricksChallenge == valid)
    let validURL = try redirect(valid)
    let signed = await dbStore.completeDatabricksSignIn(valid, callbackURL: validURL)
    #expect(signed?.userId == "ada" && dbStore.databricksChallenge == nil)

    let srv = accountsServer(needsSetup: false, withSession: true)
    srv.route("/auth/login", .json(#"{"error":"bad credentials"}"#, status: 401))
    let streams = FakeEventStreamTransport()
    let store = try disconnectedStore(srv, streams: streams)
    await store.connect(serverURL: defaultServerURL)
    #expect(await store.signIn(username: "bob", password: "wrong") == nil)
    #expect(store.issues.last?.scope == .connection && !store.isSignedIn)
    srv.route("/auth/login", token("local"))
    #expect(await store.signIn(username: "bob", password: "pw")?.userId == "local")
    try await eventually("list") { store.isSignedIn && store.sessionList.session("conv_a") != nil }
    let conv = try #require(store.conversation("conv_a"))
    #expect(store.workspace("conv_a") != nil && store.terminals("conv_a") != nil)
    let form = try #require(store.creation())
    form.stageAttachment(PendingAttachment(filename: "a", mediaType: nil, data: Data()))
    store.apply(.unreadChanged(sessionIds: ["conv_a"]))
    store.sessionList.setDraft("conv_a", true)
    _ = await streams.waitForOpenedStream()
    srv.route("/v1/sessions", .json(#"{"detail":"expired"}"#, status: 401))
    store.refreshSessions()
    try await waitSignInRequired(store)
    guard case .signInRequired(_, _, _, _, let reason) = store.phase else { return }
    #expect(reason?.requiresSignIn == true && store.sessionList.session("conv_a") != nil)
    srv.route("/v1/sessions", .json(#"{"object":"list","has_more":false,"data":[]}"#))
    #expect(await store.signIn(username: "bob", password: "pw") != nil)
    try await eventually("re-signed in") { store.isSignedIn }
    #expect(store.conversation("conv_a") === conv)
    try await eventually("stream reopens") { streams.openedStreams.count == 2 }
    await store.signOut()
    try await waitSignInRequired(store)
    expectClearedList(store)
    #expect(!store.isSignedIn && store.connectedServer == nil)
    #expect(store.conversations.isEmpty && store.workspaceStores.isEmpty)
    #expect(store.terminalStores.isEmpty && store.creation()?.attachments.isEmpty == true)
  }

  @Test func disconnectAccountSwitchAndEventRouting() async throws {
    let streams = FakeEventStreamTransport()
    let swStore = try await connectedStore(serverWithSession(), streams: streams)
    try await eventually("list") { swStore.sessionList.session("conv_a") != nil }
    let swConv = try #require(swStore.conversation("conv_a"))
    _ = await streams.waitForOpenedStream()
    swStore.apply(.connectionChanged(phase: .connecting(baseUrl: defaultServerURL)))
    swStore.apply(.connectionChanged(phase: .connected(server: account("local"))))
    #expect(
      swStore.sessionList.session("conv_a") != nil && swStore.conversation("conv_a") === swConv)
    swStore.disconnect()
    try await eventually("disconnected") { swStore.phase == .disconnected }
    expectClearedList(swStore)
    #expect(swStore.conversation("conv_a") === swConv)
    await swStore.connect(serverURL: defaultServerURL)
    try await eventually("relisted") { swStore.sessionList.session("conv_a") != nil }
    #expect(swStore.sessionList.viewerID == "local" && swStore.conversation("conv_a") === swConv)
    try await eventually("stream reopens") { streams.openedStreams.count == 2 }
    swStore.apply(.connectionChanged(phase: .connected(server: account("someone-else"))))
    #expect(swStore.sessionList.session("conv_a") == nil && swStore.conversations.isEmpty)
    #expect(swStore.sessionList.viewerID == "someone-else" && swStore.conversation("conv_a") != nil)
    swStore.disconnect()
    try await eventually("disconnected again") { swStore.phase == .disconnected }
    swStore.apply(.connectionChanged(phase: .connected(server: account("third-user"))))
    #expect(swStore.conversations.isEmpty)

    let srv = RouteServer()
    let store = try await connectedStore(srv)
    try await eventually("hosts") { !srv.requests(to: "/v1/hosts").isEmpty }
    let hostReads = srv.requests(to: "/v1/hosts").count
    store.apply(.hostsChanged)
    #expect(store.hostsRevision == 1)
    try await eventually("hosts reload") { srv.requests(to: "/v1/hosts").count > hostReads }
    let projReads = srv.requests(to: "/v1/sessions/projects").count
    store.apply(.projectsChanged)
    let projSame = srv.requests(to: "/v1/sessions/projects").count == projReads
    #expect(store.projectsRevision == 1 && projSame)
    store.apply(.credentialRotated(expiresAtMs: 1_234))
    store.apply(.credentialRotated(expiresAtMs: nil))
    #expect(
      store.credentialRotations == 2 && store.credentialExpiresAtMs == nil && store.isSignedIn)
    let closed = sessionEvents(for: "gone")
    let before = store.eventsApplied
    for event in closed { store.apply(event) }
    #expect(store.eventsApplied == before + closed.count)
    #expect(store.conversations.isEmpty && store.issues.isEmpty)
    let conv = try #require(store.conversation("conv_a"))
    for event in sessionEvents(for: "conv_a") { store.apply(event) }
    #expect(conv.revision == 8 && conv.rows.map(\.id) == ["a", "b"] && conv.link == .connecting)
    #expect(conv.isHydrated && conv.hasOlderHistory && conv.lastFailure == "bad")
    #expect(conv.supersededBy == "conv_b" && conv.isClosed)
    let err = CoreError.InvalidState(message: "x")
    store.apply(.error(scope: .session(sessionId: "conv_a"), error: err))
    #expect(conv.errors == [err] && store.issues.isEmpty)
    store.apply(.error(scope: .session(sessionId: "closed"), error: err))
    #expect(store.issues.last?.scope == .session(sessionId: "closed"))
    store.apply(.error(scope: .sessionList, error: err))
    #expect(store.issues.last?.scope == .sessionList && store.sessionList.lastError == err)
    let login = BrowserLoginInfo(loginUrl: "https://example.com", userCode: "ABCD", expiresAtMs: 9)
    store.apply(.connectionChanged(phase: .awaitingBrowserLogin(baseUrl: "b", login: login)))
    #expect(store.browserLogin == login && !store.isSignedIn)
    let signIn = ConnectionPhase.signInRequired(
      baseUrl: "b", serverName: nil, mode: .localSingleUser, methods: [], reason: expired)
    store.apply(.connectionChanged(phase: signIn))
    #expect(store.browserLogin == nil && !store.isSignedIn && store.connectedServer == nil)
    #expect(expired.requiresSignIn)
    store.apply(.offlineChanged(serverUrl: defaultServerURL))
    #expect(store.isOffline && store.showsSessions && store.shownServerURL == defaultServerURL)
    store.apply(.sessionOfflineChanged(sessionId: "conv_a", offline: true))
    #expect(conv.isOffline)
    store.apply(.sessionOfflineChanged(sessionId: "gone", offline: true))
    store.apply(.sessionOfflineChanged(sessionId: "conv_a", offline: false))
    store.apply(.offlineChanged(serverUrl: nil))
    #expect(
      !conv.isOffline && !store.isOffline && !store.showsSessions && store.shownServerURL == nil)
  }

  @Test func recoveryHealthStaleSignInAndOutageReturn() async throws {
    let srv = defaultServerURL
    let recon = ConnectionReachability.reconnecting(reason: lost, failures: 2)
    let same: [([ReachabilitySignal], [Bool], ConnectionReachability)] = [
      ([.unsettled, .reachable, .unsettled, .reachable], [false, false, false, false], .online),
      ([.reachable, outage, .unsettled], [false, false, false], recon),
      (
        [.reachable, outage, .unsettled, .reachable, .reachable],
        [false, false, false, true, false], .online
      ),
    ]
    for (signals, exp, finalState) in same {
      var rec = ConnectionRecovery()
      #expect(
        signals.map { rec.observe(server: srv, signal: $0) } == exp
          && rec.reachability == finalState)
    }
    let cross: [[(String?, ReachabilitySignal)]] = [
      [(srv, outage), ("https://other.example.com", .reachable)],
      [(srv, outage), (nil, .unsettled), (srv, .reachable)],
    ]
    for steps in cross {
      var rec = ConnectionRecovery()
      #expect(steps.map { rec.observe(server: $0.0, signal: $0.1) }.allSatisfy { !$0 })
      #expect(rec.reachability == .online)
    }
    let health = ConnectionHealth()
    let obs: (ReachabilitySignal) -> Bool = { health.observe(server: srv, signal: $0) }
    health.warningDelay = .milliseconds(20)
    _ = obs(outage)
    #expect(health.visibleDisruption == nil && obs(.reachable) == true)
    #expect(!health.showsReconnected && health.reconnections == 1)
    health.noticeDuration = .milliseconds(50)
    _ = obs(outage)
    try await eventually("sustained outage") { health.visibleDisruption != nil }
    _ = obs(.reachable)
    #expect(health.visibleDisruption == nil && health.showsReconnected && health.reconnections == 2)
    try await eventually("notice expires") { !health.showsReconnected }
    health.warningDelay = .zero
    health.noticeDuration = .seconds(30)
    _ = obs(outage)
    _ = obs(.reachable)
    #expect(health.showsReconnected)
    _ = obs(outage)
    #expect(!health.showsReconnected && health.reconnections == 3)

    let sockets = FakeWebSocketTransport()
    let store = try disconnectedStore(RouteServer(), sockets: sockets)
    let fail: (ErrorScope, CoreError) -> Void = { store.apply(.error(scope: $0, error: $1)) }
    let sessErr = CoreError.Session(
      kind: .notConnected, message: "not connected", detail: nil, requiresSignIn: true,
      deliveryUncertain: false)
    let authErr = CoreError.Auth(
      kind: .notConnected, failure: .signInRequired, message: "not connected", detail: nil)
    for err in [sessErr, authErr] { fail(.sessionList, err) }
    fail(.connection, expired)
    #expect(store.sessionList.lastError == authErr)
    await store.connect(serverURL: defaultServerURL)
    #expect(store.isSignedIn && store.sessionList.lastError == nil)
    for err in [authErr, sessErr] {
      fail(.sessionList, err)
      #expect(store.sessionList.lastError == nil && !store.issues.contains { $0.error == err })
    }
    #expect(store.issues.contains { $0.error == expired })
    fail(.sessionList, expired)
    #expect(store.sessionList.lastError == expired && store.health.reconnections == 0)
    let openLive = { () async -> OpenedWebSocket in
      let opened = await sockets.waitForOpenedSocket()
      opened.sink.opened()
      opened.sink.message(message: .text(text: #"{"type":"snapshot","items":[]}"#))
      return opened
    }
    store.health.warningDelay = .zero
    store.health.noticeDuration = .seconds(30)
    let conv = try #require(store.conversation("conv_a"))
    #expect(store.workspace("conv_a") != nil)
    let first = await openLive()
    try await eventually("socket live") { store.updatesLink == .live }
    #expect(!store.health.showsReconnected)
    fail(.sessionList, unreachable)
    fail(.session(sessionId: "conv_a"), unreachable)
    sockets.failConnects(with: .Offline(message: "refused"))
    first.sink.ended(end: .failed(failure: .offline(message: "connection lost")))
    try await eventually("disrupted") { store.health.reachability.isDisrupted }
    #expect(!store.health.showsReconnected)
    sockets.failConnects(with: nil)
    _ = await openLive()
    try await eventually("reconnected") { store.health.showsReconnected }
    #expect(store.health.reachability == .online && store.health.reconnections == 1)
    #expect(store.issues.contains { $0.error == expired })
    #expect(!store.issues.contains { $0.error.isConnectivityProblem })
    #expect(store.sessionList.lastError == nil && !conv.errors.contains(unreachable))
    #expect(store.fileChanges(in: "conv_a") == 1)
  }

  @Test func fileChangesRelayHostWatchAndOfflineRelaunch() async throws {
    let store = try disconnectedStore(RouteServer())
    let specs: [(String, String, String)] = [
      ("changed", "/work/repo", "mac"), ("same", "/work/repo/", "mac"),
      ("inside", "/work/repo/packages/app", "mac"), ("around", "/work", "mac"),
      ("sibling", "/work/repository", "mac"), ("elsewhere", "/home/me", "mac"),
      ("other-host", "/work/repo", "box"), ("closed", "/work/repo", "mac"),
    ]
    let rows = specs.map {
      makeSummary($0.0, workspace: $0.1, configuration: makeConfig(host: $0.2))
    }
    store.sessionList.apply(.reset(sessions: rows))
    for spec in specs.dropLast() { #expect(store.workspace(spec.0) != nil) }
    let notify: (String) -> Void = {
      store.apply(
        .changedFiles(sessionId: $0, environmentId: "default", update: .loaded(files: [])))
    }
    notify("changed")
    #expect(["changed", "same", "inside", "around"].map(store.fileChanges(in:)) == [1, 1, 1, 1])
    #expect(
      ["sibling", "elsewhere", "other-host", "closed"].map(store.fileChanges(in:)) == [0, 0, 0, 0])
    #expect(store.workspaceStores["changed"]?.changesRevision == 1)
    #expect(store.workspaceStores["same"]?.changesRevision == 0)
    let readsElse = { _ = store.fileChanges(in: "elsewhere") }
    #expect(
      !observationNotifies(readsElse) { notify("sibling") } && store.fileChanges(in: "sibling") == 1
    )
    #expect(
      observationNotifies(readsElse) { notify("elsewhere") }
        && store.fileChanges(in: "elsewhere") == 1)
    let relay = CoreEventRelay()
    let batch: [CoreEvent] = [
      .sessionListLoaded, .unreadChanged(sessionIds: ["a"]), .offlineChanged(serverUrl: nil),
    ]
    for event in batch { relay.onEvent(event: event) }
    var wakes = relay.wakes.makeAsyncIterator()
    let firstWake: Void? = await wakes.next()
    let kinds = relay.drain().map { SidebarLoadSignposts.kind(of: $0) }
    #expect(relay.eventsSent == 3 && firstWake != nil)
    #expect(kinds == ["loaded", "unread 1", "offline false"] && relay.drain().isEmpty)
    relay.onEvent(event: .sessionListLoaded)
    let secondWake: Void? = await wakes.next()
    #expect(
      secondWake != nil && relay.drain().map { SidebarLoadSignposts.kind(of: $0) } == ["loaded"])
    relay.finish()
    #expect(await wakes.next() == nil)
    let host: (String, String, String?) -> CreationHost = {
      CreationHost(
        hostId: $0, name: "Host \($0)", status: $1, sandboxProvider: $2, configuredHarnesses: nil)
    }
    var watch = HostOfflineWatch()
    let one = watch.observe([
      host("a", "offline", nil), host("b", "online", nil), host("s", "online", "modal"),
    ])
    let two = watch.observe([
      host("a", "offline", nil), host("b", "offline", nil), host("s", "offline", "modal"),
    ])
    let three = watch.observe([host("b", "offline", nil)])
    #expect(one.isEmpty && two == [HostWentOffline(hostID: "b", name: "Host b")] && three.isEmpty)

    let sid = "facbcc05b00f4321b98b1929d217abc5"
    let cache = makeTempDir("omnigent-offline")
    defer { try? FileManager.default.removeItem(at: cache) }
    let srv = RouteServer()
    let sess = #"{"id":"\#(sid)","title":"Saved","status":"idle","created_at":1,"updated_at":2}"#
    let msgA = #"{"id":"msg_1","type":"message","role":"user","content":"A question"}"#
    let msgB = #"{"id":"msg_2","type":"message","role":"assistant","content":"The answer"}"#
    let snap =
      #"{"id":"\#(sid)","status":"idle","created_at":1,"permission_level":4,"title":"Saved"}"#
    srv.route("/v1/sessions", .json(#"{"object":"list","has_more":false,"data":[\#(sess)]}"#))
    srv.route("/v1/sessions/\(sid)", .json(snap))
    srv.route(
      "/v1/sessions/\(sid)/items",
      .json(#"{"object":"list","has_more":false,"data":[\#(msgB),\#(msgA)]}"#))
    srv.route(
      "/v1/sessions/\(sid)/resources/environments/default/changes", .json(#"{"entries":[]}"#))
    let streams = FakeEventStreamTransport()
    let online = try disconnectedStore(srv, streams: streams, cache: cache)
    await online.connect(serverURL: defaultServerURL)
    #expect(online.isSignedIn)
    try await eventually("list") { online.sessionList.session(sid) != nil }
    let conv = try #require(online.conversation(sid))
    hydrate((await streams.waitForOpen()).1)
    try await eventually("transcript") { conv.isHydrated && conv.rows.count == 2 }
    #expect(!conv.isOffline)
    try await eventually("saved copy") {
      let all = FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil)?
        .allObjects.compactMap { $0 as? URL }
      return all?.count { $0.pathExtension == "json" } == 4
    }
    let failHTTP = FakeHttpTransport { _ throws(TransportError) in throw .Offline(message: "off") }
    let offlineCore = try makeCore(http: failHTTP, cache: cache)
    let offline = ConnectionStore(core: offlineCore)
    await #expect(throws: CoreError.self) {
      _ = try await offlineCore.connect(serverUrl: defaultServerURL, expectedUserId: nil)
    }
    await offline.eventsSentSoFarApplied()
    #expect(offline.isOffline && !offline.isSignedIn && offline.showsSessions)
    #expect(
      offline.shownServerURL == defaultServerURL
        && offline.sessionList.session(sid)?.title == "Saved")
    let saved = try #require(offline.conversation(sid))
    try await eventually("saved transcript") { saved.isOffline && saved.rows.count == 2 }
    #expect(saved.rows.map(\.text) == ["A question", "The answer"] && saved.errors.isEmpty)
  }
}
