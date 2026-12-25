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
  private func tok(_ usr: String = "admin") -> HttpRes {
    .json(#"{"token":"tok-\#(usr)","expires_in":3600,"user":{"id":"\#(usr)"}}"#)
  }
  private func acct(_ usr: String) -> ConnectedServer {
    .init(baseUrl: baseURL, serverName: nil, userId: usr, accountId: usr, mode: .accounts)
  }
  private func waitSignIn(_ store: ConnectionStore) async throws {
    try await waitFor { if case .signInRequired = store.phase { true } else { false } }
  }
  private func expectCleared(_ store: ConnectionStore) {
    let lst = store.sessionList
    chk(
      lst.visible.isEmpty, lst.sessionsByID.isEmpty, lst.needsResponse.isEmpty, !lst.isLoaded,
      lst.viewerID == nil, lst.unreadIDs.isEmpty, lst.draftSessionIDs.isEmpty)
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
    chk(store.state.serverURL == nil, !store.isConnected, store.discovery == nil)
    await store.discover(serverURL: "  \(baseURL)\n")
    let (failSrv, failSt) = try await connect { $0.fail(manifest) }
    chk(
      store.isConnected, store.state.serverURL == store.discovery?.baseUrl,
      store.errorMessage == nil, !store.isLoading, failSt.errorMessage != nil,
      failSt.state.serverURL == baseURL, !failSt.isConnected, !failSt.isSignedIn,
      failSt.connectedServer == nil, failSrv.hits("/v1/me") == 0)
    let holdSrv = Server()
    let hold2 = try offlineStore(holdSrv)
    try await held(
      holdSrv, manifest, "GET", { await hold2.discover(serverURL: baseURL) },
      {
        chk(
          hold2.isLoading, hold2.state.serverURL == baseURL,
          ok({ hold2.reset() }, hold2.state == .idle))
      })
    let (_, dropSt) = try await connect { $0.drop("/v1/info") }
    chk(
      hold2.state == .idle, !dropSt.isSignedIn, dropSt.issues.map(\.scope) == [.connection],
      ok({ dropSt.dismissIssues() }, dropSt.issues.isEmpty))
    let live = HostServices.live()
    let broken = ConnectionStore(
      services: HostServices(
        http: live.http, eventStreams: live.eventStreams, webSockets: live.webSockets,
        clock: live.clock, scheduler: live.scheduler, secureStore: InMemorySecureStore(),
        entropy: SystemEntropySource(fill: { _ in errSecNotAvailable }), settings: live.settings,
        managedPreferences: live.managedPreferences))
    let err = try req(broken.issues.last?.error)
    chk(
      broken.core == nil, broken.conversation("conv_a") == nil,
      broken.phase == .failed(serverUrl: "", error: err))
    await broken.discover(serverURL: " \(baseURL) ")
    let setSrv = acctSrv(setup: true)
    setSrv.routes(["/auth/setup": tok(), "/v1/me": .json(#"{"user_id":"admin"}"#)])
    let aSt = try offlineStore(setSrv)
    await aSt.connect(serverURL: baseURL)
    let made = await aSt.createAccount(invite: nil, username: "admin", password: "pw")
    chk(
      broken.state == .failed(serverURL: baseURL, message: err.message), made?.userId == "admin",
      aSt.issues.isEmpty, setSrv.hits("/auth/setup", "POST") == 1)
    try await waitFor { aSt.isSignedIn }
    let (first, wSt) = (try aSt.conv(), try req(aSt.workspace("conv_a")))
    let terms = try req(aSt.terminals("conv_a"))
    chk(
      aSt.conversation("conv_a") === first, aSt.workspace("conv_a") === wSt,
      aSt.workspace("conv_a", environmentID: "other") !== wSt, aSt.terminals("conv_a") === terms)
    aSt.closeConversation("conv_a")
    chk(
      aSt.conversations["conv_a"] == nil, aSt.workspaceStores["conv_a"] == nil,
      aSt.terminalStores["conv_a"] == nil, aSt.conversation("conv_a") !== first)
  }
  @Test func databricksSignInExpirySignOutAndAccountSwitch() async throws {
    let oauth = DatabricksOAuthSettings(clientId: "omnigent", redirectUrl: "http://localhost")
    let dbSt = ConnectionStore(
      core: try makeCore(http: FakeHttpTransport(routes: workspaceRoutes), databricks: oauth))
    _ = try await (dbSt.connect(serverURL: TestWorkspace.url), waitSignIn(dbSt))
    let begin = { try req(dbSt.beginDatabricksSignIn(loopbackPort: 8123)) }
    func redir(_ chal: DatabricksChallenge, _ custom: String? = nil) throws -> URL {
      let state =
        custom ?? URLComponents(string: chal.authorizeUrl)?.queryItems?.first {
          $0.name == "state"
        }?.value ?? ""
      return try req(
        URL(string: "http://localhost:8123\(chal.callbackPath)?code=abc&state=\(state)"))
    }
    let (older, newer) = (try begin(), try begin())
    dbSt.cancelDatabricksSignIn(older)
    chk(older.attemptId != newer.attemptId, dbSt.databricksChallenge == newer)
    dbSt.cancelDatabricksSignIn(newer)
    chk(dbSt.databricksChallenge == nil)
    dbSt.dismissIssues()
    let canRes = await dbSt.completeDatabricksSignIn(newer, callbackURL: try redir(newer))
    let forged = try begin()
    dbSt.dismissIssues()
    let forgRes = await dbSt.completeDatabricksSignIn(
      forged, callbackURL: try redir(forged, "forged"))
    chk(
      canRes == nil, forgRes == nil, dbSt.issues.count == 1, dbSt.databricksChallenge == nil,
      !dbSt.isSignedIn)
    let valid = try begin()
    chk(dbSt.databricksChallenge == valid)
    let signed = await dbSt.completeDatabricksSignIn(valid, callbackURL: try redir(valid))
    chk(signed?.userId == "ada", dbSt.databricksChallenge == nil)
    let (srv, streams) = (acctSrv(sess: true), FakeEventStreamTransport())
    srv.route("/auth/login", .json(#"{"error":"bad credentials"}"#, status: 401))
    let store = try offlineStore(srv, streams: streams)
    await store.connect(serverURL: baseURL)
    let badLog = await store.signIn(username: "bob", password: "wrong")
    chk(badLog == nil, store.issues.last?.scope == .connection, !store.isSignedIn)
    srv.route("/auth/login", tok("local"))
    let okLog = await store.signIn(username: "bob", password: "pw")
    chk(okLog?.userId == "local")
    try await waitFor { store.isSignedIn && store.sess() != nil }
    let conv = try store.conv()
    chk(store.workspace("conv_a") != nil, store.terminals("conv_a") != nil)
    try req(store.creation()).stageAttachment(.init(filename: "a", mediaType: nil, data: Data()))
    store.apply(.unreadChanged(sessionIds: ["conv_a"]))
    store.sessionList.setDraft("conv_a", true)
    _ = await streams.waitForOpenedStream()
    srv.route("/v1/sessions", .json(#"{"detail":"expired"}"#, status: 401))
    _ = try await (store.refreshSessions(), waitSignIn(store))
    if case .signInRequired(_, _, _, _, let why) = store.phase {
      chk(why?.requiresSignIn == true, store.sess() != nil)
    } else {
      Issue.record("expected signInRequired")
    }
    srv.list("/v1/sessions")
    let relog = await store.signIn(username: "bob", password: "pw")
    try await waitFor { store.isSignedIn && streams.openedStreams.count == 2 }
    chk(relog != nil, store.conversation("conv_a") === conv)
    _ = try await (store.signOut(), waitSignIn(store), expectCleared(store))
    chk(
      !store.isSignedIn, store.connectedServer == nil, store.conversations.isEmpty,
      store.workspaceStores.isEmpty, store.terminalStores.isEmpty,
      store.creation()?.attachments.isEmpty == true)
  }
  @Test func disconnectAccountSwitchAndEventRouting() async throws {
    let streams = FakeEventStreamTransport()
    let swSt = try await liveStore(withSess(), streams: streams)
    try await waitFor { swSt.sess() != nil }
    let swConv = try swSt.conv()
    _ = await streams.waitForOpenedStream()
    swSt.setPhase(.connecting(baseUrl: baseURL))
    swSt.setPhase(.connected(server: acct("local")))
    chk(swSt.sess() != nil, swSt.conversation("conv_a") === swConv)
    swSt.disconnect()
    try await waitFor { swSt.phase == .disconnected }
    expectCleared(swSt)
    chk(swSt.conversation("conv_a") === swConv)
    await swSt.connect(serverURL: baseURL)
    try await waitFor { swSt.sess() != nil && streams.openedStreams.count == 2 }
    chk(swSt.sessionList.viewerID == "local", swSt.conversation("conv_a") === swConv)
    swSt.setPhase(.connected(server: acct("someone-else")))
    chk(
      swSt.sess() == nil, swSt.conversations.isEmpty, swSt.sessionList.viewerID == "someone-else",
      swSt.conversation("conv_a") != nil)
    swSt.disconnect()
    try await waitFor { swSt.phase == .disconnected }
    swSt.setPhase(.connected(server: acct("third-user")))
    let srv = Server()
    let store = try await liveStore(srv)
    try await waitFor { srv.hits("/v1/hosts") > 0 }
    let (hReads, pReads) = (srv.hits("/v1/hosts"), srv.hits("/v1/sessions/projects"))
    store.applyAll(
      .hostsChanged, .projectsChanged, .credentialRotated(expiresAtMs: 1_234),
      .credentialRotated(expiresAtMs: nil))
    try await waitFor { srv.hits("/v1/hosts") > hReads }
    chk(
      swSt.conversations.isEmpty, store.hostsRevision == 1, store.projectsRevision == 1,
      srv.hits("/v1/sessions/projects") == pReads, store.credentialRotations == 2,
      store.credentialExpiresAtMs == nil, store.isSignedIn)
    let (closed, before) = (sessEvts("gone"), store.eventsApplied)
    for evt in closed { store.apply(evt) }
    chk(
      store.eventsApplied == before + closed.count, store.conversations.isEmpty,
      store.issues.isEmpty)
    let conv = try store.conv()
    for evt in sessEvts("conv_a") { store.apply(evt) }
    chk(
      conv.revision == 8, conv.rows.map(\.id) == ["a", "b"], conv.link == .connecting,
      conv.isHydrated, conv.hasOlderHistory, conv.lastFailure == "bad",
      conv.supersededBy == "conv_b", conv.isClosed)
    let err = CoreError.InvalidState(message: "x")
    store.apply(.error(scope: .session(sessionId: "conv_a"), error: err))
    chk(conv.errors == [err], store.issues.isEmpty)
    store.apply(.error(scope: .session(sessionId: "closed"), error: err))
    chk(store.issues.last?.scope == .session(sessionId: "closed"))
    store.apply(.error(scope: .sessionList, error: err))
    chk(store.issues.last?.scope == .sessionList, store.sessionList.lastError == err)
    let login = BrowserLoginInfo(loginUrl: "https://example.com", userCode: "ABCD", expiresAtMs: 9)
    store.setPhase(.awaitingBrowserLogin(baseUrl: "b", login: login))
    chk(store.browserLogin == login, !store.isSignedIn)
    store.setPhase(
      .signInRequired(
        baseUrl: "b", serverName: nil, mode: .localSingleUser, methods: [], reason: expired))
    chk(
      store.browserLogin == nil, !store.isSignedIn, store.connectedServer == nil,
      expired.requiresSignIn)
    store.applyAll(
      .offlineChanged(serverUrl: baseURL),
      .sessionOfflineChanged(sessionId: "conv_a", offline: true))
    chk(store.isOffline, store.showsSessions, store.shownServerURL == baseURL, conv.isOffline)
    store.applyAll(
      .sessionOfflineChanged(sessionId: "gone", offline: true),
      .sessionOfflineChanged(sessionId: "conv_a", offline: false), .offlineChanged(serverUrl: nil))
    chk(!conv.isOffline, !store.isOffline, !store.showsSessions, store.shownServerURL == nil)
  }
  @Test func recoveryHealthStaleSignInAndOutageReturn() async throws {
    let recon = ConnectionReachability.reconnecting(reason: lost, failures: 2)
    for (sigs, exp, end) in [
      (
        [ReachabilitySignal.unsettled, .reachable, .unsettled, .reachable],
        [false, false, false, false], ConnectionReachability.online
      ), ([.reachable, outage, .unsettled], [false, false, false], recon),
      (
        [.reachable, outage, .unsettled, .reachable, .reachable],
        [false, false, false, true, false], .online
      ),
    ] {
      var rec = ConnectionRecovery()
      chk(sigs.map { rec.observe(server: baseURL, signal: $0) } == exp, rec.reachability == end)
    }
    for steps in [
      [(baseURL as String?, outage), ("https://other.example.com", .reachable)],
      [(baseURL, outage), (nil, .unsettled), (baseURL, .reachable)],
    ] {
      var rec = ConnectionRecovery()
      chk(
        steps.map { rec.observe(server: $0.0, signal: $0.1) }.allSatisfy { !$0 },
        rec.reachability == .online)
    }
    let hlt = ConnectionHealth()
    let obs: (ReachabilitySignal) -> Bool = { hlt.observe(server: baseURL, signal: $0) }
    hlt.warningDelay = .milliseconds(20)
    chk(
      ok({ _ = obs(outage) }, hlt.visibleDisruption == nil), obs(.reachable), !hlt.showsReconnected,
      hlt.reconnections == 1)
    hlt.noticeDuration = .milliseconds(50)
    _ = obs(outage)
    try await waitFor { hlt.visibleDisruption != nil }
    chk(
      ok({ _ = obs(.reachable) }, hlt.visibleDisruption == nil), hlt.showsReconnected,
      hlt.reconnections == 2)
    try await waitFor { !hlt.showsReconnected }
    (hlt.warningDelay, hlt.noticeDuration) = (.zero, .seconds(30))
    chk(
      ok({ _ = (obs(outage), obs(.reachable)) }, hlt.showsReconnected),
      ok({ _ = obs(outage) }, !hlt.showsReconnected), hlt.reconnections == 3)
    let sockets = FakeWebSocketTransport()
    let store = try offlineStore(Server(), sockets: sockets)
    let fail: (ErrorScope, CoreError) -> Void = { store.apply(.error(scope: $0, error: $1)) }
    let sErr = CoreError.Session(
      kind: .notConnected, message: "not connected", detail: nil, requiresSignIn: true,
      deliveryUncertain: false)
    let aErr = CoreError.Auth(
      kind: .notConnected, failure: .signInRequired, message: "not connected", detail: nil)
    for err in [sErr, aErr] { fail(.sessionList, err) }
    chk(ok({ fail(.connection, expired) }, store.sessionList.lastError == aErr))
    await store.connect(serverURL: baseURL)
    chk(store.isSignedIn, store.sessionList.lastError == nil)
    for err in [aErr, sErr] {
      fail(.sessionList, err)
      chk(store.sessionList.lastError == nil, !store.issues.contains { $0.error == err })
    }
    fail(.sessionList, expired)
    chk(
      store.issues.contains { $0.error == expired }, store.sessionList.lastError == expired,
      store.health.reconnections == 0)
    let openLive = { () async -> OpenedWebSocket in
      let opened = await sockets.waitForOpenedSocket()
      opened.sink.opened()
      opened.sink.message(message: .text(text: #"{"type":"snapshot","items":[]}"#))
      return opened
    }
    (store.health.warningDelay, store.health.noticeDuration) = (.zero, .seconds(30))
    let (conv, first) = (try store.conv(), await openLive())
    try await waitFor { store.updatesLink == .live }
    chk(store.workspace("conv_a") != nil, !store.health.showsReconnected)
    _ = (fail(.sessionList, unreachable), fail(.session(sessionId: "conv_a"), unreachable))
    sockets.failConnects(with: .Offline(message: "refused"))
    first.sink.ended(end: .failed(failure: .offline(message: "connection lost")))
    try await waitFor { store.health.reachability.isDisrupted }
    chk(!store.health.showsReconnected)
    sockets.failConnects(with: nil)
    _ = await openLive()
    try await waitFor { store.health.showsReconnected }
    chk(
      store.health.reachability == .online, store.health.reconnections == 1,
      store.issues.contains { $0.error == expired },
      !store.issues.contains { $0.error.isConnectivityProblem }, store.sessionList.lastError == nil,
      !conv.errors.contains(unreachable), store.fileChanges(in: "conv_a") == 1)
  }
  @Test func fileChangesRelayHostWatchAndOfflineRelaunch() async throws {
    let store = try offlineStore(Server())
    let specs = [
      ("changed", "/work/repo", "mac"), ("same", "/work/repo/", "mac"),
      ("inside", "/work/repo/packages/app", "mac"), ("around", "/work", "mac"),
      ("sibling", "/work/repository", "mac"), ("elsewhere", "/home/me", "mac"),
      ("other-host", "/work/repo", "box"), ("closed", "/work/repo", "mac"),
    ]
    store.sessionList.reset(specs.map { rowSum($0.0, dir: $0.1, cfg: makeConfig(host: $0.2)) })
    for spec in specs.dropLast() { chk(store.workspace(spec.0) != nil) }
    let notify: (String) -> Void = {
      store.apply(
        .changedFiles(sessionId: $0, environmentId: "default", update: .loaded(files: [])))
    }
    notify("changed")
    let readsElse = { _ = store.fileChanges(in: "elsewhere") }
    chk(
      ["changed", "same", "inside", "around"].map(store.fileChanges(in:)) == [1, 1, 1, 1],
      ["sibling", "elsewhere", "other-host", "closed"].map(store.fileChanges(in:)) == [0, 0, 0, 0],
      store.workspaceStores["changed"]?.changesRevision == 1,
      store.workspaceStores["same"]?.changesRevision == 0,
      !observationNotifies(readsElse) { notify("sibling") }, store.fileChanges(in: "sibling") == 1,
      observationNotifies(readsElse) { notify("elsewhere") },
      store.fileChanges(in: "elsewhere") == 1)
    let relay = CoreEventRelay()
    for evt: CoreEvent in [
      .sessionListLoaded, .unreadChanged(sessionIds: ["a"]), .offlineChanged(serverUrl: nil),
    ] { relay.onEvent(event: evt) }
    var wakes = relay.wakes.makeAsyncIterator()
    let wake1: Void? = await wakes.next()
    chk(
      relay.eventsSent == 3, wake1 != nil,
      relay.drain().map(SidebarLoadSignposts.kind) == ["loaded", "unread 1", "offline false"],
      relay.drain().isEmpty)
    relay.onEvent(event: .sessionListLoaded)
    let wake2: Void? = await wakes.next()
    chk(wake2 != nil, relay.drain().map(SidebarLoadSignposts.kind) == ["loaded"])
    relay.finish()
    let wakeEnd: Void? = await wakes.next()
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
    chk(
      wakeEnd == nil, one.isEmpty, two == [HostWentOffline(hostID: "b", name: "Host b")],
      watch.observe([host("b", "offline", nil)]).isEmpty)
    let sid = "facbcc05b00f4321b98b1929d217abc5"
    let (cache, srv) = (makeTempDir("omnigent-offline"), Server())
    defer { rmDir(cache) }
    srv.routes([
      "/v1/sessions": listJSON([
        #"{"id":"\#(sid)","title":"Saved","status":"idle","created_at":1,"updated_at":2}"#
      ]), "/v1/sessions/\(sid)": .json(sesJSON(sid, #""title":"Saved""#)),
      "/v1/sessions/\(sid)/items": listJSON([
        #"{"id":"msg_2","type":"message","role":"assistant","content":"The answer"}"#,
        #"{"id":"msg_1","type":"message","role":"user","content":"A question"}"#,
      ]), "/v1/sessions/\(sid)/resources/environments/default/changes": .json(#"{"entries":[]}"#),
    ])
    let streams = FakeEventStreamTransport()
    let online = try offlineStore(srv, streams: streams, cache: cache)
    await online.connect(serverURL: baseURL)
    try await waitFor { online.sess(sid) != nil }
    let conv = try online.conv(sid)
    hydrate((await streams.waitForOpen()).1)
    try await waitFor { conv.isHydrated && conv.rows.count == 2 }
    try await waitFor {
      FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil)?.allObjects
        .compactMap { $0 as? URL }.count { $0.pathExtension == "json" } == 4
    }
    let offCore = try makeCore(
      http: FakeHttpTransport { _ throws(TransportError) in throw .Offline(message: "off") },
      cache: cache)
    let off = ConnectionStore(core: offCore)
    await abad(CoreError.self) {
      try await offCore.connect(serverUrl: baseURL, expectedUserId: nil)
    }
    await off.eventsSentSoFarApplied()
    let saved = try off.conv(sid)
    try await waitFor { saved.isOffline && saved.rows.count == 2 }
    chk(
      online.isSignedIn, !conv.isOffline, off.isOffline, !off.isSignedIn, off.showsSessions,
      off.shownServerURL == baseURL, off.sess(sid)?.title == "Saved", saved.errors.isEmpty,
      saved.rows.map(\.text) == ["A question", "The answer"])
  }
}

@Suite("Composer sending, commands, and queue", .timeLimit(.minutes(1)))
struct ComposerSendAndQueueTests {
  private let uncertain = "It may have been sent. Check the conversation before retrying."
  private func stableID(_ live: Live) throws -> String {
    let body = try req(try live.postBodies().first?["data"] as? [String: Any])
    return try req(body["stable_id"] as? String)
  }
  @Test func sendTypingUncertainAndAttachments() async throws {
    let live = try await Live()
    live.accept()
    let comp = live.comp
    chk(!comp.canSend, ok({ comp.text = "hello" }, comp.canSend))
    let res = await comp.send()
    chk(
      res == .handled, live.sent == ["hello"], comp.text.isEmpty, comp.err == nil, !comp.isSending,
      !comp.blk)
    try await live.whileSending("first") {
      chk(comp.isSending, comp.text.isEmpty, !comp.canSend)
      comp.text = "typed meanwhile"
    }
    chk(comp.text == "typed meanwhile", !comp.isSending, comp.err == nil)
    _ = await (live.dropPost(), comp.sendText("maybe"))
    let before = live.sent.count
    chk(
      comp.err?.isDeliveryUncertain == true, comp.blk, !comp.canSend, comp.text == "maybe",
      comp.offers.isEmpty, ok({ comp.acknowledgeUncertainSend() }, !comp.blk), comp.err == nil,
      live.sent.count == before)
    comp.text = ""
    comp.addAtt()
    let firstID = try req(comp.fileID)
    chk(
      comp.err == nil, comp.canSend, await aok({ await comp.upload(firstID) }, comp.err != nil),
      comp.attCnt == 1, ok({ comp.removeAttachment(firstID) }, comp.attCnt == 0),
      ok({ comp.removeAttachment(firstID) }, comp.err != nil),
      await aok({ await comp.upload(firstID) }, comp.err != nil))
    let (filesPath, srv) = ("\(convA)/resources/files", live.srv)
    live.allowUpload()
    let gate = srv.hold(filesPath, "POST")
    defer { gate.release() }
    comp.uploadHTTP = FakeHttpTransport { request throws(TransportError) in
      do {
        return try await withTaskCancellationHandler {
          try await srv.answer(request)
        } onCancel: {
          gate.release()
        }
      } catch { throw error as? TransportError ?? .Other(message: String(describing: error)) }
    }
    comp.addAtt("b.txt", nil, "hello")
    let secID = try req(comp.fileID)
    let task = Task { await comp.upload(secID) }
    try await waitFor {
      guard case .uploading = comp.attachments.items.first?.status else { return false }
      return gate.arrivals == 1
    }
    comp.removeAttachment(secID)
    try await waitFor { comp.attCnt == 0 }
    await task.value
    chk(comp.attCnt == 0, comp.err == nil, srv.hits(filesPath, "POST") == 1)
  }
  @Test func lateReceiptReopenAndOfflineHostSlash() async throws {
    for edited in [false, true] {
      let live = try await Live()
      _ = await (live.dropPost(), live.comp.sendText("hello"))
      try #require(live.comp.blk)
      if edited { live.comp.text = "new draft" }
      let evt =
        #"{"type":"session.input.consumed","data":{"type":"message","item_id":"\#(try stableID(live))","data":{"role":"user","content":"hello"}}}"#
      live.stream.chunk(bytes: sseEvent("session.input.consumed", evt))
      try await waitFor { !live.comp.blk }
      chk(
        live.comp.err == nil, live.comp.text == (edited ? "new draft" : ""), live.sent == ["hello"])
    }
    let streams = FakeEventStreamTransport()
    let live = try await Live(streams: streams)
    live.dropPost()
    try await live.whileSending("first") { live.store.closeConversation("conv_a") }
    try #require(live.comp.blk)
    live.srv.list(
      "\(convA)/items",
      #"{"id":"\#(try stableID(live))","type":"message","data":{"role":"user","content":"first"}}"#)
    let reopened = try live.store.conv()
    reopened.composer.text = "next thought"
    hydrate((await streams.waitForOpenedStream()).sink)
    try await waitFor { reopened.isHydrated && !reopened.composer.blk }
    chk(
      reopened.composer.err == nil, reopened.composer.text == "next thought", live.sent == ["first"]
    )
    let cSrv = Server()
    cSrv.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"accounts_enabled":false,"session_event_types":["message","clear"]}"#)
    )
    let claude = try await Live(srv: cSrv, fields: claudeFields())
    let cComp = claude.comp
    let setOffline = {
      cSrv.post(
        evPath,
        .json(#"{"error":{"code":"host_offline","message":"The host is offline."}}"#, status: 503))
    }
    _ = await (setOffline(), cComp.sendText("hello"))
    chk(
      cComp.text.isEmpty, cComp.err == nil, cComp.hostRecheck != nil,
      cComp.commandNotice == "The host is offline.", cComp.qTexts == ["hello"],
      cComp.qItems.first?.state == .waitingForHost, cComp.queue.isHoldingForHost)
    _ = await (claude.accept(), cComp.releaseHeldMessages(), Task.yield())
    chk(cComp.hostRecheck == nil, cComp.qItems.isEmpty, claude.sent.count { $0 == "hello" } == 2)
    _ = await (setOffline(), cComp.sendText("again"), claude.accept())
    cComp.hostCameOnline()
    try await waitFor { cComp.qItems.isEmpty }
    let posts = claude.sent.count
    _ = await (cComp.hostCameOnline(), cComp.releaseHeldMessages())
    chk(claude.sent.last == "again", claude.sent.count == posts)
    _ = await (cComp.loadConfiguration(), cComp.loadSkills(), claude.failPost())
    await cComp.sendText("/clear")
    chk(
      !cComp.forksSideChat("/side why?", extras: .init()), cComp.text == "/clear", cComp.err != nil)
    claude.accept()
    let sends = claude.conv.sendCount
    await cComp.send()
    chk(
      try claude.postBodies().last?["type"] as? String == "clear", cComp.text.isEmpty,
      claude.conv.sendCount == sends)
    _ = await (claude.failPost(), cComp.addMention("src/a.swift"), cComp.sendText("look"))
    chk(cComp.mentions == ["src/a.swift"], cComp.text == "look")
  }
  @Test func compactSideChatAndEditSent() async throws {
    let live = try await Live(fields: codexFields())
    let comp = live.comp
    _ = await (live.failPost(), comp.loadConfiguration(), comp.sendText("/compact"))
    chk(comp.text == "/compact", comp.err != nil)
    try await live.whileSending {
      chk(comp.text.isEmpty)
      comp.text = "newer"
    }
    chk(
      try live.postBodies().last?["type"] as? String != "message", comp.text == "newer",
      comp.offers == ["/compact"])
    live.accept()
    let before = live.srv.hits(evPath, "POST")
    try await live.whileSending("first") {
      await comp.sendText("/compact")
      chk(
        comp.text == "/compact", comp.queue.isEmpty,
        comp.err?.message == "Wait for the current send to finish.")
      comp.text = ""
    }
    chk(live.srv.hits(evPath, "POST") == before + 1, live.conv.sendCount == 1)
    (comp.text, comp.quotes) = ("typed", [.init(before: "", text: "said")])
    comp.streamReady()
    chk(comp.err == nil, comp.text == "typed", comp.quotes.count == 1)
    comp.setText(fromCore: "from the core")
    chk(comp.text == "from the core", comp.quotes.isEmpty)
    comp.text = ""
    final class Log { var events: [String] = [] }
    let (log, base) = (Log(), live.sent.count)
    comp.awaitSideChatFork = {
      log.events.append("await after \(live.sent.count - base)")
      return { log.events.append("withdraw") }
    }
    chk(ok({ comp.enqueue("/side why?", "and then") }, log.events.isEmpty))
    await comp.drainQueue(isRunning: false)
    chk(live.sent.last == "/side why?", log.events == ["await after 0"])
    await comp.drainQueue(isRunning: false)
    chk(live.sent.suffix(2) == ["/side why?", "and then"], log.events == ["await after 0"])
    live.srv.post(evPath, .json(#"{"queued":false}"#, status: 400))
    await comp.sendText("/side how?")
    chk(comp.err != nil, log.events == ["await after 0", "await after 2", "withdraw"])
    for (txt, extras, exp) in [
      ("/side", MessageQueue.Extras(), false), ("/side   ", .init(), false),
      ("/sidebar now", .init(), false), ("why /side this", .init(), false),
      ("  /side why?", .init(), true), ("/side why?", .init(mentions: ["notes.md"]), false),
    ] { chk(txt, comp.forksSideChat(txt, extras: extras) == exp) }
    comp.text = ""
    comp.editSentMessage("[Attached: src/a.rs]\n\nFix the parser")
    chk(
      comp.text == "Fix the parser", comp.mentions == ["src/a.rs"], comp.editLoads == 1,
      comp.pendingEdit == nil)
    comp.text = "my draft"
    _ = (comp.addAtt(), comp.editSentMessage("Second try"))
    chk(
      comp.pendingEdit == "Second try", comp.text == "my draft",
      ok({ comp.keepDraftOverEdit() }, comp.pendingEdit == nil), comp.text == "my draft")
    _ = (comp.editSentMessage("Second try"), comp.replaceDraftWithEdit())
    chk(
      try comp.core.composerText(sessionId: "conv_a") == "Second try", comp.text == "Second try",
      comp.mentions.isEmpty, comp.attCnt == 0,
      ok({ comp.editSentMessage("  ") }, comp.editLoads == 2), comp.pendingEdit == nil)
  }
  @Test func queueLifecycleEditsFilesDrainAndFailures() async throws {
    let live = try await Live()
    let (comp, qID) = (live.comp, { try req(live.comp.qItems.first?.id) })
    chk(
      comp.takeLastQueued() == nil,
      ok({ comp.queueDraft() }, comp.err?.message == "Type a message to queue."), comp.queue.isEmpty
    )
    _ = try await (comp.addMention("src/a.swift"), live.attachFile())
    try #require(comp.err == nil)
    comp.enqueue("one")
    chk(
      comp.text.isEmpty, comp.mentions.isEmpty, comp.attCnt == 0,
      comp.qItems.first?.extras.files.map(\.name) == ["a.txt"], comp.takeLastQueued() == "one",
      comp.mentions == ["src/a.swift"], comp.attCnt == 1, comp.queue.isEmpty)
    comp.enqueue("with-file")
    chk(try ok({ comp.removeQueued(try qID()) }, comp.attCnt == 0), comp.err == nil)
    comp.enqueue("one", "two")
    let firstID = try qID()
    chk(
      ok({ comp.editQueued(firstID, text: "uno") }, comp.qTexts == ["uno", "two"]),
      ok(
        { comp.moveQueued(fromOffsets: IndexSet(integer: 1), toOffset: 0) },
        comp.qTexts == ["two", "uno"]),
      ok({ comp.removeQueued(firstID) }, comp.qTexts == ["two"]))
    for act: () async -> Void in [
      { comp.removeQueued(firstID) }, { comp.editQueued(firstID, text: "gone") },
      { await comp.sendQueuedNow(firstID) },
    ] { chk(await aok(act, comp.err?.message == "That message is no longer queued.")) }
    _ = (comp.enqueue("three", "four"), live.accept())
    chk(await aok({ await comp.drainQueue(isRunning: true) }, live.sent.isEmpty))
    let twoID = try qID()
    try await held(
      live.srv, evPath, "POST", { await comp.sendQueuedNow(twoID) },
      {
        chk(comp.takeLastQueued() == nil)
        await comp.sendQueuedNow(twoID)
        chk(comp.err?.message == "Wait for the current send to finish.")
      })
    chk(live.sent == ["two"], comp.qTexts == ["three", "four"])
    await comp.drainQueue(isRunning: false)
    chk(live.sent == ["two", "three"], comp.qTexts == ["four"])
    _ = await (comp.enqueue("five"), live.failPost(), comp.sendAllQueuedNow())
    let isFailed = if case .failed = comp.qItems.first?.state { true } else { false }
    chk(
      live.sent == ["two", "three", "four"], comp.qTexts == ["four", "five"], comp.err != nil,
      isFailed)
    live.accept()
    chk(
      await aok({ await comp.sendAllQueuedNow() }, comp.qTexts == ["four"]),
      live.sent.last == "five")
    comp.removeQueued(try qID())
    _ = (comp.enqueue("six"), live.dropPost())
    await comp.sendQueuedNow(try qID())
    let count = live.sent.count
    chk(
      comp.qItems.first?.state == .failed(uncertain), comp.blk,
      await aok({ await comp.drainQueue(isRunning: false) }, live.sent.count == count))
  }
  @Test func nativeTimingAndUnconfirmedQueueStateMachine() async throws {
    for fields in [codexFields(), claudeFields()] {
      let live = try await Live(fields: fields)
      let (modesPath, comp) = ("\(convA)/native_submission_modes", live.comp)
      live.srv.route(modesPath, .json(#"{"acknowledged_by":"harness","modes":["queue","steer"]}"#))
      live.srv.post(evPath, .json(#"{"queued":true,"acknowledged_by":"harness"}"#))
      await comp.loadConfiguration()
      let read = live.srv.hold(modesPath, "GET")
      comp.nativeSubmissionModes = nil
      let refresh = Task { try await comp.loadNativeSubmissionModes() }
      try await waitFor { read.arrivals == 1 }
      comp.configuration?.effort = "medium"
      read.release()
      try await refresh.value
      let gate = live.srv.hold(evPath, "POST")
      comp.text = "wait"
      chk(comp.supportsBusyQueue, comp.supportsSteering, comp.sub(true), comp.text.isEmpty)
      try await waitFor { gate.arrivals == 1 }
      comp.text = "now"
      chk(comp.sub(false), comp.text == "now", comp.qItems.isEmpty)
      gate.release()
      try await waitFor { !comp.isSending }
      chk(comp.text == "now", comp.sub(false))
      try await waitFor { !comp.isSending }
      let kinds = try live.postBodies().map { $0["type"] as? String }
      await comp.drainQueue(isRunning: false)
      comp.text = "/help"
      let slashNo = !comp.sub(false) && comp.text == "/help"
      (comp.nativeSubmissionModes, comp.text) = (nil, "local")
      chk(
        kinds == ["queue_message", "steer_message"], live.sent == ["wait", "now"], slashNo,
        comp.sub(true), comp.qItems.isEmpty, comp.text == "local")
    }
    let live = try await Live(fields: claudeFields())
    let (comp, srv, qPath) = (live.comp, live.srv, "\(convA)/native_queue")
    let action = String(repeating: "a", count: 64)
    let startPath = "\(qPath)/\(action)"
    let waitJSON =
      #"{"acknowledged_by":"harness","scope":"all","items":[{"id":"one","text":"follow up","action":"\#(action)"}]}"#
    _ = (srv.get(qPath, .json(waitJSON)), srv.fail(startPath, "POST", status: 409))
    _ = await (comp.loadConfiguration(), comp.refreshNativeQueue())
    try await held(
      srv, qPath, "GET", { await comp.startNativeQueue(action) },
      {
        chk(comp.commandNotice == nil, comp.queueStartNotice == nil)
        srv.fail(qPath, "GET", status: 409)
      })
    chk(
      comp.nativeQueueIsStale, comp.queueStartNotice == nil,
      comp.nativeQueue?.items.first?.text == "follow up")
    srv.get(qPath, .json(waitJSON))
    chk(
      await aok({ await comp.refreshNativeQueue() }, comp.queueStartNotice != nil),
      srv.hits(startPath, "POST") == 1)
    comp.dismissCommandNotice()
    chk(
      await aok({ await comp.refreshNativeQueue() }, comp.queueStartNotice == nil),
      await aok({ await comp.startNativeQueue(action) }, comp.queueStartNotice != nil))
    comp.commandNotice = "Other command output"
    srv.get(qPath, .json(#"{"acknowledged_by":"harness","scope":"all","items":[]}"#))
    await comp.refreshNativeQueue()
    chk(
      comp.queueStartNotice == nil, comp.commandNotice == "Other command output",
      srv.hits(startPath, "POST") == 2, live.sent.isEmpty)
  }
  @Test func queueStateMachineRefusalOffersAndQuitRecovery() async throws {
    var queue = MessageQueue()
    let (first, sec) = (try queue.enqueue("  first  "), try queue.enqueue("second"))
    let next: (Bool, Bool) -> MessageQueue.Item? = { queue.next(isRunning: $0, isBlocked: $1) }
    chk(
      first.text == "first", next(true, false) == nil, next(false, true) == nil,
      next(false, false)?.id == first.id, try queue.begin(first.id).text == "first",
      queue.isSending, next(false, false) == nil)
    queue.finish(first.id, failure: "The host is offline.")
    chk(
      queue.items.first?.state == .failed("The host is offline."), next(false, false) == nil,
      try queue.begin(first.id).text == "first",
      ok({ queue.finish(first.id, failure: nil) }, queue.items.map(\.id) == [sec.id]),
      try ok({ try queue.edit(sec.id, text: "edited") }, queue.items.first?.text == "edited"))
    bad(MessageQueue.Refusal.empty) { try queue.edit(sec.id, text: "  ") }
    _ = try queue.begin(sec.id)
    bad(MessageQueue.Refusal.sending) { try queue.edit(sec.id, text: "x") }
    bad(MessageQueue.Refusal.sending) { try queue.remove(sec.id) }
    bad(MessageQueue.Refusal.sending) { try queue.begin(sec.id) }
    queue.finish(sec.id, failure: "Refused")
    chk(
      try ok({ try queue.edit(sec.id, text: "fixed") }, queue.items.first?.state == .queued),
      try ok({ try queue.remove(sec.id) }, queue.isEmpty))
    bad(MessageQueue.Refusal.missing) { try queue.remove(sec.id) }
    bad(MessageQueue.Refusal.empty) { try queue.enqueue("\n") }
    let queued = try queue.enqueue("queued")
    for txt in ["held first", " held second "] { queue.hold(txt) }
    chk(
      queue.items.map(\.text) == ["held first", "held second", "queued"], queue.isHoldingForHost,
      next(false, false) == nil,
      try ok(
        { try queue.edit(try req(queue.items.first).id, text: "edited") },
        queue.items.first?.state == .waitingForHost),
      ok({ queue.releaseHeld() }, !queue.isHoldingForHost), next(false, false)?.text == "edited")
    _ = try queue.begin(queued.id)
    chk(ok({ queue.waitForHost(queued.id) }, queue.items.last?.state == .waitingForHost))
    let live = try await Live()
    live.failPost()
    let comp = live.comp
    try await live.attachFile()
    comp.text = "Look:"
    comp.quote("a line")
    comp.text = "reply"
    comp.addMention("src/")
    try await live.whileSending { chk(comp.attCnt == 0, comp.text.isEmpty) }
    chk(
      comp.text == "reply", comp.mentions == ["src/"], !comp.blk, comp.canSend, comp.err != nil,
      comp.quotes == [.init(before: "Look:", text: "a line")], comp.attNames == ["a.txt"],
      comp.offers.isEmpty, live.conv.rows.isEmpty)
    (comp.quotes, comp.mentions) = ([], [])
    if let fid = comp.fileID { comp.removeAttachment(fid) }
    try await live.whileSending("hello") { comp.text = "newer" }
    let (err, before) = (try req(comp.err), live.sent.count)
    chk(
      comp.text == "newer", comp.offers == ["hello"],
      comp.unsentOffers.first?.failure == err.message,
      ok({ comp.restoreUnsent() }, comp.text == "newer\n\nhello"), comp.offers.isEmpty,
      comp.err == err, live.sent.count == before)
    let fBefore = live.sent.count
    try await live.whileSending("first") {
      await comp.sendText("second")
      chk(
        comp.text.isEmpty, comp.qTexts == ["second"], live.sent.count == fBefore + 1,
        await aok({ await comp.send() }, comp.err != nil))
    }
    chk(comp.text == "first", comp.qItems.map(\.state) == [.queued])
    _ = await (live.accept(), comp.send())
    chk(
      live.sent.suffix(3) == ["first", "first", "second"], comp.queue.isEmpty,
      comp.followUps.isEmpty)
    let dir = makeTempDir("quit-draft")
    defer { rmDir(dir) }
    let file = dir.appending(path: "drafts.json")
    let arch = ComposerDraftArchive(fileURL: file)
    live.store.draftArchive = arch
    let acct = try req(live.store.connectedServer?.accountId)
    let saved = { arch.draft(account: acct, session: "conv_a") }
    try await live.whileSending("hello") {
      chk(
        comp.text.isEmpty, saved() == SavedDraft(text: "hello"),
        ok({ comp.text = "newer" }, saved() == SavedDraft(text: "newer\n\nhello")))
      comp.text = ""
      arch.flush()
      let rel = try await liveStore(Server())
      rel.draftArchive = ComposerDraftArchive(fileURL: file)
      let res = try rel.conv()
      chk(res.composer.text == "hello", res.composer.queue.isEmpty)
      rel.closeConversation("conv_a")
    }
    chk(saved() == nil)
    live.dropPost()
    try await live.whileSending("dropped") { comp.text = "fresh" }
    let ackBefore = live.sent.count
    chk(
      comp.err?.isDeliveryUncertain == true, comp.blk, comp.text == "fresh",
      comp.unsentOffers.first?.failure == uncertain,
      ok({ comp.acknowledgeUncertainSend() }, !comp.blk), comp.offers.count == 1,
      live.sent.count == ackBefore)
  }
}
