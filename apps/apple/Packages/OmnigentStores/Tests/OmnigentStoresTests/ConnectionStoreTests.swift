import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Security
import Testing

@testable import OmnigentServices
@testable import OmnigentStores

nonisolated private let workspaceRoutes: [String: HttpRes] = [
  "/oidc/.well-known/openid-configuration": .json(TestWorkspace.discovery),
  "/oidc/v1/token": .json(
    #"{"access_token":"access-1","refresh_token":"refresh-1","token_type":"Bearer","expires_in":3600}"#
  ), "/api/2.0/omnigent/v1/info": .json(#"{"single_user":false,"accounts_enabled":false}"#),
  "/api/2.0/omnigent/v1/me": .json(#"{"user_id":"ada"}"#),
  "/api/2.0/omnigent/v1/sessions": listJSON([]),
]

@Suite("Connection lifecycle, events, and recovery", .timeLimit(.minutes(1)))
struct ConnectionStoreTests {
  private let manifest = "/.well-known/omnigent.json"
  private let expired = CoreError.Auth(
    kind: .credentialExpired, failure: .expired, message: "Sign in again", detail: nil)
  private let lost = CoreError.Link(
    kind: .connection, message: "connection lost", requiresSignIn: false)
  private let unreachable = CoreError.Transport(kind: .offline, message: "refused")
  private var outage: ReachabilitySignal { .disrupted(.reconnecting(reason: lost, failures: 2)) }
  private func withSess() -> Server {
    let srv = Server()
    srv.list(
      "/v1/sessions",
      #"{"id":"conv_a","title":"Private","status":"idle","created_at":1,"updated_at":2}"#)
    return srv
  }
  private func acctSrv(setup: Bool = false, sess: Bool = false) -> Server {
    let srv = sess ? withSess() : Server()
    srv.routes([
      manifest: .json(#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#),
      "/v1/info": .json(#"{"single_user":false,"accounts_enabled":true,"needs_setup":\#(setup)}"#),
    ])
    return srv
  }
  private func connect(_ setup: (Server) -> Void = { _ in }) async throws -> (
    Server, ConnectionStore
  ) {
    let srv = Server()
    setup(srv)
    let store = try offlineStore(srv)
    await store.connect(serverURL: baseURL)
    return (srv, store)
  }
  private func tok(_ user: String = "admin") -> HttpRes {
    .json(#"{"token":"tok-\#(user)","expires_in":3600,"user":{"id":"\#(user)"}}"#)
  }
  private func acct(_ user: String) -> ConnectedServer {
    .init(baseUrl: baseURL, serverName: nil, userId: user, accountId: user, mode: .accounts)
  }
  private func waitSignIn(_ store: ConnectionStore) async throws {
    try await waitFor { if case .signInRequired = store.phase { true } else { false } }
  }
  private func expectCleared(_ store: ConnectionStore) {
    let list = store.sessionList
    #expect(list.visible.isEmpty && list.sessionsByID.isEmpty && list.needsResponse.isEmpty)
    #expect(
      !list.isLoaded && list.viewerID == nil && list.unreadIDs.isEmpty
        && list.draftSessionIDs.isEmpty)
  }
  private func sessEvts(_ sid: String) -> [CoreEvent] {
    [
      .transcriptReset(
        sessionId: sid, revision: 7, rows: [tRow("a")], header: sHdr(sid), sections: [],
        decisions: []),
      .transcriptChanged(
        sessionId: sid, revision: 8,
        change: .init(rows: [.insert(index: 1, row: tRow("b"))], header: nil, sections: nil)),
      .sessionLinkChanged(sessionId: sid, state: .connecting), .sessionHydrated(sessionId: sid),
      .historyPagingChanged(sessionId: sid, hasOlder: true, isLoading: false),
      .decisionsChanged(sessionId: sid, decisions: []),
      .sessionFailure(sessionId: sid, message: "bad"),
      .sessionSuperseded(sessionId: sid, targetSessionId: "conv_b"), .sessionClosed(sessionId: sid),
    ]
  }
  @Test func discoveryFailureStartupAndAccounts() async throws {
    let store = try offlineStore(Server())
    #expect(store.state.serverURL == nil && !store.isConnected && store.discovery == nil)
    await store.discover(serverURL: "  \(baseURL)\n")
    #expect(store.isConnected && store.state.serverURL == store.discovery?.baseUrl)
    #expect(store.errorMessage == nil && !store.isLoading)
    let (failSrv, failSt) = try await connect { $0.fail(manifest) }
    #expect(failSt.errorMessage != nil && failSt.state.serverURL == baseURL && !failSt.isConnected)
    #expect(!failSt.isSignedIn && failSt.connectedServer == nil && failSrv.hits("/v1/me") == 0)
    let holdSrv = Server()
    let holdSt = try offlineStore(holdSrv)
    try await held(
      holdSrv, manifest, "GET", { await holdSt.discover(serverURL: baseURL) },
      {
        #expect(holdSt.isLoading && holdSt.state.serverURL == baseURL)
        holdSt.reset()
        #expect(holdSt.state == .idle)
      })
    #expect(holdSt.state == .idle)
    let (_, dropSt) = try await connect { $0.drop("/v1/info") }
    #expect(!dropSt.isSignedIn && dropSt.issues.map(\.scope) == [.connection])
    dropSt.dismissIssues()
    #expect(dropSt.issues.isEmpty)
    let live = HostServices.live()
    let broken = ConnectionStore(
      services: HostServices(
        http: live.http, eventStreams: live.eventStreams, webSockets: live.webSockets,
        clock: live.clock, scheduler: live.scheduler, secureStore: InMemorySecureStore(),
        entropy: SystemEntropySource(fill: { _ in errSecNotAvailable }), settings: live.settings,
        managedPreferences: live.managedPreferences))
    let err = try #require(broken.issues.last?.error)
    #expect(broken.core == nil && broken.conversation("conv_a") == nil)
    #expect(broken.phase == .failed(serverUrl: "", error: err))
    await broken.discover(serverURL: " \(baseURL) ")
    #expect(broken.state == .failed(serverURL: baseURL, message: err.message))
    let setSrv = acctSrv(setup: true)
    setSrv.routes(["/auth/setup": tok(), "/v1/me": .json(#"{"user_id":"admin"}"#)])
    let aSt = try offlineStore(setSrv)
    await aSt.connect(serverURL: baseURL)
    let created = await aSt.createAccount(invite: nil, username: "admin", password: "pw")
    #expect(
      created?.userId == "admin" && aSt.issues.isEmpty && setSrv.hits("/auth/setup", "POST") == 1)
    try await waitFor { aSt.isSignedIn }
    let (first, wSt, terms) = (
      try aSt.conv(), try #require(aSt.workspace("conv_a")), try #require(aSt.terminals("conv_a"))
    )
    #expect(aSt.conversation("conv_a") === first && aSt.workspace("conv_a") === wSt)
    #expect(
      aSt.workspace("conv_a", environmentID: "other") !== wSt && aSt.terminals("conv_a") === terms)
    aSt.closeConversation("conv_a")
    #expect(aSt.conversations["conv_a"] == nil && aSt.workspaceStores["conv_a"] == nil)
    #expect(aSt.terminalStores["conv_a"] == nil && aSt.conversation("conv_a") !== first)
  }
  @Test func databricksSignInExpirySignOutAndAccountSwitch() async throws {
    let oauth = DatabricksOAuthSettings(clientId: "omnigent", redirectUrl: "http://localhost")
    let dbSt = ConnectionStore(
      core: try makeCore(http: FakeHttpTransport(routes: workspaceRoutes), databricks: oauth))
    await dbSt.connect(serverURL: TestWorkspace.url)
    try await waitSignIn(dbSt)
    let begin = { try #require(dbSt.beginDatabricksSignIn(loopbackPort: 8123)) }
    func redir(_ chal: DatabricksChallenge, _ custom: String? = nil) throws -> URL {
      let state =
        custom
        ?? URLComponents(string: chal.authorizeUrl)?.queryItems?.first { $0.name == "state" }?.value
        ?? ""
      return try #require(
        URL(string: "http://localhost:8123\(chal.callbackPath)?code=abc&state=\(state)"))
    }
    let (older, newer) = (try begin(), try begin())
    #expect(older.attemptId != newer.attemptId)
    dbSt.cancelDatabricksSignIn(older)
    #expect(dbSt.databricksChallenge == newer)
    dbSt.cancelDatabricksSignIn(newer)
    #expect(dbSt.databricksChallenge == nil)
    dbSt.dismissIssues()
    let canceledRes = await dbSt.completeDatabricksSignIn(newer, callbackURL: try redir(newer))
    #expect(canceledRes == nil && !dbSt.isSignedIn)
    let bad = try begin()
    dbSt.dismissIssues()
    #expect(await dbSt.completeDatabricksSignIn(bad, callbackURL: try redir(bad, "forged")) == nil)
    #expect(dbSt.issues.count == 1 && dbSt.databricksChallenge == nil && !dbSt.isSignedIn)
    let valid = try begin()
    #expect(dbSt.databricksChallenge == valid)
    let signed = await dbSt.completeDatabricksSignIn(valid, callbackURL: try redir(valid))
    #expect(signed?.userId == "ada" && dbSt.databricksChallenge == nil)
    let (srv, streams) = (acctSrv(sess: true), FakeEventStreamTransport())
    srv.route("/auth/login", .json(#"{"error":"bad credentials"}"#, status: 401))
    let store = try offlineStore(srv, streams: streams)
    await store.connect(serverURL: baseURL)
    #expect(await store.signIn(username: "bob", password: "wrong") == nil)
    #expect(store.issues.last?.scope == .connection && !store.isSignedIn)
    srv.route("/auth/login", tok("local"))
    #expect(await store.signIn(username: "bob", password: "pw")?.userId == "local")
    try await waitFor { store.isSignedIn && store.sess() != nil }
    let conv = try store.conv()
    #expect(store.workspace("conv_a") != nil && store.terminals("conv_a") != nil)
    try #require(store.creation()).stageAttachment(
      .init(filename: "a", mediaType: nil, data: Data()))
    store.apply(.unreadChanged(sessionIds: ["conv_a"]))
    store.sessionList.setDraft("conv_a", true)
    _ = await streams.waitForOpenedStream()
    srv.route("/v1/sessions", .json(#"{"detail":"expired"}"#, status: 401))
    store.refreshSessions()
    try await waitSignIn(store)
    if case .signInRequired(_, _, _, _, let reason) = store.phase {
      #expect(reason?.requiresSignIn == true && store.sess() != nil)
    } else {
      Issue.record("expected signInRequired")
    }
    srv.list("/v1/sessions")
    #expect(await store.signIn(username: "bob", password: "pw") != nil)
    try await waitFor { store.isSignedIn && streams.openedStreams.count == 2 }
    #expect(store.conversation("conv_a") === conv)
    await store.signOut()
    try await waitSignIn(store)
    expectCleared(store)
    #expect(!store.isSignedIn && store.connectedServer == nil && store.conversations.isEmpty)
    #expect(store.workspaceStores.isEmpty && store.terminalStores.isEmpty)
    #expect(store.creation()?.attachments.isEmpty == true)
  }
  @Test func disconnectAccountSwitchAndEventRouting() async throws {
    let streams = FakeEventStreamTransport()
    let swSt = try await liveStore(withSess(), streams: streams)
    try await waitFor { swSt.sess() != nil }
    let swConv = try swSt.conv()
    _ = await streams.waitForOpenedStream()
    swSt.setPhase(.connecting(baseUrl: baseURL))
    swSt.setPhase(.connected(server: acct("local")))
    #expect(swSt.sess() != nil && swSt.conversation("conv_a") === swConv)
    swSt.disconnect()
    try await waitFor { swSt.phase == .disconnected }
    expectCleared(swSt)
    #expect(swSt.conversation("conv_a") === swConv)
    await swSt.connect(serverURL: baseURL)
    try await waitFor { swSt.sess() != nil && streams.openedStreams.count == 2 }
    #expect(swSt.sessionList.viewerID == "local" && swSt.conversation("conv_a") === swConv)
    swSt.setPhase(.connected(server: acct("someone-else")))
    #expect(swSt.sess() == nil && swSt.conversations.isEmpty)
    #expect(swSt.sessionList.viewerID == "someone-else" && swSt.conversation("conv_a") != nil)
    swSt.disconnect()
    try await waitFor { swSt.phase == .disconnected }
    swSt.setPhase(.connected(server: acct("third-user")))
    #expect(swSt.conversations.isEmpty)
    let srv = Server()
    let store = try await liveStore(srv)
    try await waitFor { srv.hits("/v1/hosts") > 0 }
    let (hReads, pReads) = (srv.hits("/v1/hosts"), srv.hits("/v1/sessions/projects"))
    store.applyAll(
      .hostsChanged, .projectsChanged, .credentialRotated(expiresAtMs: 1_234),
      .credentialRotated(expiresAtMs: nil))
    #expect(store.hostsRevision == 1 && store.projectsRevision == 1)
    try await waitFor { srv.hits("/v1/hosts") > hReads }
    #expect(srv.hits("/v1/sessions/projects") == pReads && store.credentialRotations == 2)
    #expect(store.credentialExpiresAtMs == nil && store.isSignedIn)
    let (closed, before) = (sessEvts("gone"), store.eventsApplied)
    for evt in closed { store.apply(evt) }
    #expect(
      store.eventsApplied == before + closed.count && store.conversations.isEmpty
        && store.issues.isEmpty)
    let conv = try store.conv()
    for evt in sessEvts("conv_a") { store.apply(evt) }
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
    store.setPhase(.awaitingBrowserLogin(baseUrl: "b", login: login))
    #expect(store.browserLogin == login && !store.isSignedIn)
    store.setPhase(
      .signInRequired(
        baseUrl: "b", serverName: nil, mode: .localSingleUser, methods: [], reason: expired))
    #expect(
      store.browserLogin == nil && !store.isSignedIn && store.connectedServer == nil
        && expired.requiresSignIn)
    store.applyAll(
      .offlineChanged(serverUrl: baseURL),
      .sessionOfflineChanged(sessionId: "conv_a", offline: true))
    #expect(
      store.isOffline && store.showsSessions && store.shownServerURL == baseURL && conv.isOffline)
    store.applyAll(
      .sessionOfflineChanged(sessionId: "gone", offline: true),
      .sessionOfflineChanged(sessionId: "conv_a", offline: false), .offlineChanged(serverUrl: nil))
    #expect(
      !conv.isOffline && !store.isOffline && !store.showsSessions && store.shownServerURL == nil)
  }
  @Test func recoveryHealthStaleSignInAndOutageReturn() async throws {
    let recon = ConnectionReachability.reconnecting(reason: lost, failures: 2)
    for (sigs, exp, end) in [
      (
        [ReachabilitySignal.unsettled, .reachable, .unsettled, .reachable],
        [false, false, false, false], ConnectionReachability.online
      ),
      ([.reachable, outage, .unsettled], [false, false, false], recon),
      (
        [.reachable, outage, .unsettled, .reachable, .reachable],
        [false, false, false, true, false], .online
      ),
    ] {
      var rec = ConnectionRecovery()
      #expect(
        sigs.map { rec.observe(server: baseURL, signal: $0) } == exp && rec.reachability == end)
    }
    for steps in [
      [(baseURL as String?, outage), ("https://other.example.com", .reachable)],
      [(baseURL, outage), (nil, .unsettled), (baseURL, .reachable)],
    ] {
      var rec = ConnectionRecovery()
      #expect(
        steps.map { rec.observe(server: $0.0, signal: $0.1) }.allSatisfy { !$0 }
          && rec.reachability == .online)
    }
    let health = ConnectionHealth()
    let obs: (ReachabilitySignal) -> Bool = { health.observe(server: baseURL, signal: $0) }
    health.warningDelay = .milliseconds(20)
    _ = obs(outage)
    #expect(
      health.visibleDisruption == nil && obs(.reachable) && !health.showsReconnected
        && health.reconnections == 1)
    health.noticeDuration = .milliseconds(50)
    _ = obs(outage)
    try await waitFor { health.visibleDisruption != nil }
    _ = obs(.reachable)
    #expect(health.visibleDisruption == nil && health.showsReconnected && health.reconnections == 2)
    try await waitFor { !health.showsReconnected }
    (health.warningDelay, health.noticeDuration) = (.zero, .seconds(30))
    _ = (obs(outage), obs(.reachable))
    #expect(health.showsReconnected)
    _ = obs(outage)
    #expect(!health.showsReconnected && health.reconnections == 3)
    let sockets = FakeWebSocketTransport()
    let store = try offlineStore(Server(), sockets: sockets)
    let fail: (ErrorScope, CoreError) -> Void = { store.apply(.error(scope: $0, error: $1)) }
    let sErr = CoreError.Session(
      kind: .notConnected, message: "not connected", detail: nil, requiresSignIn: true,
      deliveryUncertain: false)
    let aErr = CoreError.Auth(
      kind: .notConnected, failure: .signInRequired, message: "not connected", detail: nil)
    for err in [sErr, aErr] { fail(.sessionList, err) }
    fail(.connection, expired)
    #expect(store.sessionList.lastError == aErr)
    await store.connect(serverURL: baseURL)
    #expect(store.isSignedIn && store.sessionList.lastError == nil)
    for err in [aErr, sErr] {
      fail(.sessionList, err)
      #expect(store.sessionList.lastError == nil && !store.issues.contains { $0.error == err })
    }
    fail(.sessionList, expired)
    #expect(
      store.issues.contains { $0.error == expired } && store.sessionList.lastError == expired
        && store.health.reconnections == 0)
    let openLive = { () async -> OpenedWebSocket in
      let opened = await sockets.waitForOpenedSocket()
      opened.sink.opened()
      opened.sink.message(message: .text(text: #"{"type":"snapshot","items":[]}"#))
      return opened
    }
    (store.health.warningDelay, store.health.noticeDuration) = (.zero, .seconds(30))
    let conv = try store.conv()
    #expect(store.workspace("conv_a") != nil)
    let first = await openLive()
    try await waitFor { store.updatesLink == .live }
    #expect(!store.health.showsReconnected)
    fail(.sessionList, unreachable)
    fail(.session(sessionId: "conv_a"), unreachable)
    sockets.failConnects(with: .Offline(message: "refused"))
    first.sink.ended(end: .failed(failure: .offline(message: "connection lost")))
    try await waitFor { store.health.reachability.isDisrupted }
    #expect(!store.health.showsReconnected)
    sockets.failConnects(with: nil)
    _ = await openLive()
    try await waitFor { store.health.showsReconnected }
    #expect(store.health.reachability == .online && store.health.reconnections == 1)
    #expect(
      store.issues.contains { $0.error == expired }
        && !store.issues.contains { $0.error.isConnectivityProblem })
    #expect(
      store.sessionList.lastError == nil && !conv.errors.contains(unreachable)
        && store.fileChanges(in: "conv_a") == 1)
  }
  @Test func fileChangesRelayHostWatchAndOfflineRelaunch() async throws {
    let store = try offlineStore(Server())
    let specs: [(String, String, String)] = [
      ("changed", "/work/repo", "mac"), ("same", "/work/repo/", "mac"),
      ("inside", "/work/repo/packages/app", "mac"), ("around", "/work", "mac"),
      ("sibling", "/work/repository", "mac"), ("elsewhere", "/home/me", "mac"),
      ("other-host", "/work/repo", "box"), ("closed", "/work/repo", "mac"),
    ]
    store.sessionList.reset(specs.map { rowSum($0.0, dir: $0.1, cfg: makeConfig(host: $0.2)) })
    for spec in specs.dropLast() { #expect(store.workspace(spec.0) != nil) }
    let notify: (String) -> Void = {
      store.apply(
        .changedFiles(sessionId: $0, environmentId: "default", update: .loaded(files: [])))
    }
    notify("changed")
    #expect(["changed", "same", "inside", "around"].map(store.fileChanges(in:)) == [1, 1, 1, 1])
    #expect(
      ["sibling", "elsewhere", "other-host", "closed"].map(store.fileChanges(in:)) == [0, 0, 0, 0])
    #expect(
      store.workspaceStores["changed"]?.changesRevision == 1
        && store.workspaceStores["same"]?.changesRevision == 0)
    let readsElse = { _ = store.fileChanges(in: "elsewhere") }
    #expect(
      !observationNotifies(readsElse) { notify("sibling") } && store.fileChanges(in: "sibling") == 1
    )
    #expect(
      observationNotifies(readsElse) { notify("elsewhere") }
        && store.fileChanges(in: "elsewhere") == 1)
    let relay = CoreEventRelay()
    for evt: CoreEvent in [
      .sessionListLoaded, .unreadChanged(sessionIds: ["a"]), .offlineChanged(serverUrl: nil),
    ] {
      relay.onEvent(event: evt)
    }
    var wakes = relay.wakes.makeAsyncIterator()
    let wake1: Void? = await wakes.next()
    let kinds = relay.drain().map(SidebarLoadSignposts.kind)
    #expect(
      relay.eventsSent == 3 && wake1 != nil && kinds == ["loaded", "unread 1", "offline false"]
        && relay.drain().isEmpty)
    relay.onEvent(event: .sessionListLoaded)
    let wake2: Void? = await wakes.next()
    #expect(wake2 != nil && relay.drain().map(SidebarLoadSignposts.kind) == ["loaded"])
    relay.finish()
    #expect(await wakes.next() == nil)
    let host: (String, String, String?) -> CreationHost = {
      .init(
        hostId: $0, name: "Host \($0)", status: $1, sandboxProvider: $2, configuredHarnesses: nil)
    }
    var watch = HostOfflineWatch()
    let one = watch.observe([
      host("a", "offline", nil), host("b", "online", nil), host("s", "online", "modal"),
    ])
    let two = watch.observe([
      host("a", "offline", nil), host("b", "offline", nil), host("s", "offline", "modal"),
    ])
    #expect(
      one.isEmpty && two == [HostWentOffline(hostID: "b", name: "Host b")]
        && watch.observe([host("b", "offline", nil)]).isEmpty)
    let (sid, cache, srv) = (
      "facbcc05b00f4321b98b1929d217abc5", makeTempDir("omnigent-offline"), Server()
    )
    defer { rmDir(cache) }
    srv.routes([
      "/v1/sessions": listJSON([
        #"{"id":"\#(sid)","title":"Saved","status":"idle","created_at":1,"updated_at":2}"#
      ]),
      "/v1/sessions/\(sid)": .json(
        #"{"id":"\#(sid)","status":"idle","created_at":1,"permission_level":4,"title":"Saved"}"#),
      "/v1/sessions/\(sid)/items": listJSON([
        #"{"id":"msg_2","type":"message","role":"assistant","content":"The answer"}"#,
        #"{"id":"msg_1","type":"message","role":"user","content":"A question"}"#,
      ]),
      "/v1/sessions/\(sid)/resources/environments/default/changes": .json(#"{"entries":[]}"#),
    ])
    let streams = FakeEventStreamTransport()
    let online = try offlineStore(srv, streams: streams, cache: cache)
    await online.connect(serverURL: baseURL)
    #expect(online.isSignedIn)
    try await waitFor { online.sess(sid) != nil }
    let conv = try online.conv(sid)
    hydrate((await streams.waitForOpen()).1)
    try await waitFor { conv.isHydrated && conv.rows.count == 2 }
    #expect(!conv.isOffline)
    try await waitFor {
      FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil)?.allObjects
        .compactMap { $0 as? URL }.count { $0.pathExtension == "json" } == 4
    }
    let offCore = try makeCore(
      http: FakeHttpTransport { _ throws(TransportError) in throw .Offline(message: "off") },
      cache: cache)
    let off = ConnectionStore(core: offCore)
    await #expect(throws: CoreError.self) {
      _ = try await offCore.connect(serverUrl: baseURL, expectedUserId: nil)
    }
    await off.eventsSentSoFarApplied()
    #expect(
      off.isOffline && !off.isSignedIn && off.showsSessions && off.shownServerURL == baseURL
        && off.sess(sid)?.title == "Saved")
    let saved = try off.conv(sid)
    try await waitFor { saved.isOffline && saved.rows.count == 2 }
    #expect(saved.rows.map(\.text) == ["A question", "The answer"] && saved.errors.isEmpty)
  }
}
