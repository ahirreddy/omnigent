import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Security
import Testing

@testable import OmnigentServices
@testable import OmnigentStores

@Suite("Connection lifecycle, events, and recovery", .timeLimit(.minutes(1)))
struct ConnectionStoreTests {
  private let manifest = "/.well-known/omnigent.json"
  private let expired = CoreError.Auth(
    kind: .credentialExpired, failure: .expired, message: "Sign in again", detail: nil)
  private let lost = CoreError.Link(
    kind: .connection, message: "connection lost", requiresSignIn: false)
  private var outage: ReachabilitySignal { .disrupted(.reconnecting(reason: lost, failures: 2)) }
  private func tok(_ usr: String = "admin") -> HttpRes {
    .json(#"{"token":"tok-\#(usr)","expires_in":3600,"user":{"id":"\#(usr)"}}"#)
  }
  private func waitSignIn(_ store: ConnectionStore) async throws {
    try await waitFor { if case .signInRequired = store.phase { true } else { false } }
  }
  private func expectCleared(_ store: ConnectionStore) {
    let lst = store.sessionList
    chk(lst.visible.isEmpty, lst.sessionsByID.isEmpty, !lst.isLoaded, lst.viewerID == nil)
  }
  private func sessEvts(_ sid: String) -> [CoreEvent] {
    [
      .transcriptReset(
        sessionId: sid, revision: 7, rows: [tRow("a")], header: CoreFix.header(id: sid, title: sid),
        sections: [], decisions: []),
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
  @Test func discoveryStartupAccountsAndDatabricks() async throws {
    let srv = Server()
    let store = try offlineStore(srv)
    chk(store.state.serverURL == nil, !store.isConnected)
    await store.discover(serverURL: "  \(baseURL)\n")
    chk(store.isConnected, store.state.serverURL == store.discovery?.baseUrl)
    try await held(
      srv, manifest, "GET", { await store.discover(serverURL: baseURL) },
      { chk(store.isLoading, ok({ store.reset() }, store.state == .idle)) })
    srv.fail(manifest)
    let failSt = try offlineStore(srv)
    await failSt.connect(serverURL: baseURL)
    let dropSrv = Server()
    dropSrv.drop("/v1/info")
    let dropSt = try offlineStore(dropSrv)
    await dropSt.connect(serverURL: baseURL)
    let live = HostServices.live()
    let broken = ConnectionStore(
      services: HostServices(
        http: live.http, eventStreams: live.eventStreams, webSockets: live.webSockets,
        clock: live.clock, scheduler: live.scheduler, secureStore: InMemorySecureStore(),
        entropy: SystemEntropySource(fill: { _ in errSecNotAvailable })))
    let err = try req(broken.issues.last?.error)
    await broken.discover(serverURL: " \(baseURL) ")
    let setSrv = Server()
    setSrv.routes([
      manifest: .json(#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#),
      "/v1/info": .json(#"{"single_user":false,"accounts_enabled":true,"needs_setup":true}"#),
      "/auth/setup": tok(), "/v1/me": .json(#"{"user_id":"admin"}"#),
    ])
    let aSt = try offlineStore(setSrv)
    await aSt.connect(serverURL: baseURL)
    let made = await aSt.createAccount(invite: nil, username: "admin", password: "pw")
    try await waitFor { aSt.isSignedIn }
    let (first, wSt, terms) = (
      try aSt.conv(), try req(aSt.workspace("conv_a")), try req(aSt.terminals("conv_a"))
    )
    chk(
      failSt.errorMessage != nil, !failSt.isSignedIn, !dropSt.isSignedIn,
      ok({ dropSt.dismissIssues() }, dropSt.issues.isEmpty), broken.core == nil,
      broken.state == .failed(serverURL: baseURL, message: err.message), made?.userId == "admin",
      aSt.conversation("conv_a") === first, aSt.workspace("conv_a") === wSt,
      aSt.workspace("conv_a", environmentID: "other") !== wSt, aSt.terminals("conv_a") === terms)
    aSt.closeConversation("conv_a")
    chk(
      aSt.conversations["conv_a"] == nil, aSt.workspaceStores["conv_a"] == nil,
      aSt.terminalStores["conv_a"] == nil)
    let oauth = DatabricksOAuthSettings(clientId: "omnigent", redirectUrl: "http://localhost")
    let dbSt = ConnectionStore(
      core: try makeCore(http: FakeHttpTransport(routes: TestWorkspace.routes), databricks: oauth))
    await dbSt.connect(serverURL: TestWorkspace.url)
    try await waitSignIn(dbSt)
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
    dbSt.dismissIssues()
    let canRes = await dbSt.completeDatabricksSignIn(newer, callbackURL: try redir(newer))
    let forged = try begin()
    dbSt.dismissIssues()
    let forgRes = await dbSt.completeDatabricksSignIn(
      forged, callbackURL: try redir(forged, "forged"))
    let valid = try begin()
    let signed = await dbSt.completeDatabricksSignIn(valid, callbackURL: try redir(valid))
    chk(canRes == nil, forgRes == nil, dbSt.issues.count == 1, signed?.userId == "ada")
  }
  @Test func expirySignOutAccountSwitchAndEventRouting() async throws {
    let (srv, streams) = (Server(), FakeEventStreamTransport())
    srv.routes([
      manifest: .json(#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#),
      "/v1/info": .json(#"{"single_user":false,"accounts_enabled":true,"needs_setup":false}"#),
      "/v1/sessions": TestJSON.list([
        #"{"id":"conv_a","title":"Private","status":"idle","created_at":1,"updated_at":2}"#
      ]), "/auth/login": .json(#"{"error":"bad credentials"}"#, status: 401),
    ])
    let store = try offlineStore(srv, streams: streams)
    await store.connect(serverURL: baseURL)
    chk(await store.signIn(username: "bob", password: "wrong") == nil, !store.isSignedIn)
    srv.route("/auth/login", tok("local"))
    chk((await store.signIn(username: "bob", password: "pw"))?.userId == "local")
    try await waitFor { store.isSignedIn && store.sess() != nil && srv.hits("/v1/hosts") > 0 }
    let (conv, hReads) = (try store.conv(), srv.hits("/v1/hosts"))
    try req(store.creation()).stageAttachment(.init(filename: "a", mediaType: nil, data: Data()))
    store.apply(.unreadChanged(sessionIds: ["conv_a"]))
    store.sessionList.setDraft("conv_a", true)
    _ = await streams.waitForOpenedStream()
    srv.route("/v1/sessions", .json(#"{"detail":"expired"}"#, status: 401))
    store.refreshSessions()
    try await waitSignIn(store)
    if case .signInRequired(_, _, _, _, let why) = store.phase {
      chk(why?.requiresSignIn == true, store.sess() != nil)
    } else {
      Issue.record("expected signInRequired")
    }
    srv.list(
      "/v1/sessions",
      [#"{"id":"conv_a","title":"Private","status":"idle","created_at":1,"updated_at":2}"#])
    let relog = await store.signIn(username: "bob", password: "pw")
    try await waitFor { store.isSignedIn && streams.openedStreams.count == 2 }
    chk(relog != nil, store.conversation("conv_a") === conv)
    store.disconnect()
    try await waitFor { store.phase == .disconnected }
    expectCleared(store)
    chk(store.conversation("conv_a") === conv)
    await store.connect(serverURL: baseURL)
    try await waitFor { store.sess() != nil && streams.openedStreams.count == 3 }
    let otherAcct = ConnectedServer(
      baseUrl: baseURL, serverName: nil, userId: "someone-else", accountId: "someone-else",
      mode: .accounts)
    store.setPhase(.connected(server: otherAcct))
    chk(
      store.sess() == nil, store.conversations.isEmpty, store.sessionList.viewerID == "someone-else"
    )
    store.applyAll(.hostsChanged, .projectsChanged, .credentialRotated(expiresAtMs: nil))
    try await waitFor { srv.hits("/v1/hosts") > hReads }
    for evt in sessEvts("gone") { store.apply(evt) }
    let evConv = try store.conv()
    for evt in sessEvts("conv_a") { store.apply(evt) }
    let err = CoreError.InvalidState(message: "x")
    store.applyAll(
      .error(scope: .session(sessionId: "conv_a"), error: err),
      .error(scope: .session(sessionId: "closed"), error: err),
      .error(scope: .sessionList, error: err))
    let login = BrowserLoginInfo(loginUrl: "https://example.com", userCode: "ABCD", expiresAtMs: 9)
    store.setPhase(.awaitingBrowserLogin(baseUrl: "b", login: login))
    let awaitingOK = store.browserLogin == login && !store.isSignedIn
    store.setPhase(
      .signInRequired(
        baseUrl: "b", serverName: nil, mode: .localSingleUser, methods: [], reason: expired))
    store.applyAll(
      .offlineChanged(serverUrl: baseURL),
      .sessionOfflineChanged(sessionId: "conv_a", offline: true))
    let offOK =
      store.isOffline && store.showsSessions && store.shownServerURL == baseURL && evConv.isOffline
    store.applyAll(
      .sessionOfflineChanged(sessionId: "conv_a", offline: false), .offlineChanged(serverUrl: nil))
    await store.signOut()
    try await waitSignIn(store)
    expectCleared(store)
    chk(
      store.hostsRevision == 1, store.projectsRevision == 1, store.credentialRotations == 1,
      evConv.revision == 8, evConv.rows.map(\.id) == ["a", "b"], evConv.link == .connecting,
      evConv.isHydrated, evConv.hasOlderHistory, evConv.lastFailure == "bad",
      evConv.supersededBy == "conv_b", evConv.isClosed, evConv.errors == [err],
      store.issues.map(\.scope) == [.session(sessionId: "closed"), .sessionList],
      awaitingOK, store.browserLogin == nil, offOK, !evConv.isOffline, !store.showsSessions,
      store.creation()?.attachments.isEmpty == true)
  }
  @Test func recoveryHealthFileChangesRelayAndOffline() async throws {
    for (steps, exp) in [
      (
        [
          (baseURL as String?, ReachabilitySignal.reachable), (baseURL, outage),
          (baseURL, .unsettled), (baseURL, .reachable), (baseURL, .reachable),
        ],
        [false, false, false, true, false]
      ),
      ([(baseURL, outage), ("https://other.example.com", .reachable)], [false, false]),
    ] {
      var rec = ConnectionRecovery()
      chk(steps.map { rec.observe(server: $0.0, signal: $0.1) } == exp, rec.reachability == .online)
    }
    let hlt = ConnectionHealth()
    let defaultDelay = hlt.warningDelay
    (hlt.warningDelay, hlt.noticeDuration) = (.milliseconds(20), .milliseconds(50))
    _ = hlt.observe(server: baseURL, signal: .reachable)
    _ = hlt.observe(server: baseURL, signal: .disrupted(.offline))
    let quietOffline = hlt.visibleDisruption == nil
    let quietRecover = hlt.observe(server: baseURL, signal: .reachable) && !hlt.showsReconnected
    _ = hlt.observe(server: baseURL, signal: outage)
    chk(defaultDelay == .seconds(10), quietOffline, quietRecover, hlt.visibleDisruption == nil)
    try await waitFor { hlt.visibleDisruption != nil }
    chk(
      hlt.observe(server: baseURL, signal: .reachable), hlt.showsReconnected, hlt.reconnections == 2
    )
    try await waitFor { !hlt.showsReconnected }
    let sockets = FakeWebSocketTransport()
    let store = try offlineStore(Server(), sockets: sockets)
    let fail: (ErrorScope, CoreError) -> Void = { store.apply(.error(scope: $0, error: $1)) }
    let stale = CoreError.Auth(
      kind: .notConnected, failure: .signInRequired, message: "not connected", detail: nil)
    let unreachable = CoreError.Transport(kind: .offline, message: "refused")
    await store.connect(serverURL: baseURL)
    fail(.sessionList, stale)
    chk(store.sessionList.lastError == nil)
    fail(.sessionList, expired)
    let openLive = { () async -> OpenedWebSocket in
      let opened = await sockets.waitForOpenedSocket()
      opened.sink.opened()
      opened.sink.message(message: .text(text: #"{"type":"snapshot","items":[]}"#))
      return opened
    }
    (store.health.warningDelay, store.health.noticeDuration) = (.zero, .seconds(30))
    let (conv, first) = (try store.conv(), await openLive())
    try await waitFor { store.updatesLink == .live }
    fail(.sessionList, unreachable)
    fail(.session(sessionId: "conv_a"), unreachable)
    sockets.failConnects(with: .Offline(message: "refused"))
    first.sink.ended(end: .failed(failure: .offline(message: "connection lost")))
    try await waitFor { store.health.reachability.isDisrupted }
    chk(store.workspace("conv_a") != nil, !store.health.showsReconnected)
    sockets.failConnects(with: nil)
    _ = await openLive()
    try await waitFor { store.health.showsReconnected }
    chk(
      store.health.reconnections == 1, store.issues.contains { $0.error == expired },
      !store.issues.contains { $0.error.isConnectivityProblem }, !conv.errors.contains(unreachable),
      store.fileChanges(in: "conv_a") == 1)
  }
  @Test func fileChangesRelayHostWatchAndOffline() async throws {
    let store = try offlineStore(Server())
    let specs = [
      ("changed", "/work/repo", "mac"), ("inside", "/work/repo/app", "mac"),
      ("sibling", "/work/repository", "mac"), ("other-host", "/work/repo", "box"),
      ("closed", "/work/repo", "mac"),
    ]
    store.sessionList.reset(
      specs.map {
        rowSum(
          $0.0, dir: $0.1,
          cfg: CoreFix.config(agentID: nil, harness: nil, hostID: $0.2, online: false))
      })
    for spec in specs.dropLast() { _ = store.workspace(spec.0) }
    let notify: (String) -> Void = {
      store.apply(
        .changedFiles(sessionId: $0, environmentId: "default", update: .loaded(files: [])))
    }
    notify("changed")
    let readsSib = { _ = store.fileChanges(in: "sibling") }
    chk(
      ["changed", "inside"].map(store.fileChanges(in:)) == [1, 1],
      ["sibling", "other-host", "closed"].map(store.fileChanges(in:)) == [0, 0, 0],
      !observationNotifies(readsSib) { notify("other-host") },
      observationNotifies(readsSib) { notify("sibling") })
    let relay = CoreEventRelay()
    relay.onEvent(event: .sessionListLoaded)
    relay.onEvent(event: .unreadChanged(sessionIds: ["a"]))
    var wakes = relay.wakes.makeAsyncIterator()
    let wake1: Void? = await wakes.next()
    let kinds = relay.drain().map(SidebarLoadSignposts.kind)
    relay.finish()
    let host: (String, String, String?) -> CreationHost = {
      .init(
        hostId: $0, name: "Host \($0)", status: $1, sandboxProvider: $2, configuredHarnesses: nil)
    }
    var watch = HostOfflineWatch()
    _ = watch.observe([
      host("a", "offline", nil), host("b", "online", nil), host("s", "online", "modal"),
    ])
    let gone = watch.observe([
      host("a", "offline", nil), host("b", "offline", nil), host("s", "offline", "modal"),
    ])
    chk(
      relay.eventsSent == 2, wake1 != nil, kinds == ["loaded", "unread 1"],
      await wakes.next() == nil, gone == [HostWentOffline(hostID: "b", name: "Host b")])
    try await withTempDir("omnigent-offline") { cache in
      let (sid, srv, streams) = (
        "facbcc05b00f4321b98b1929d217abc5", Server(), FakeEventStreamTransport()
      )
      srv.routes([
        "/v1/sessions": TestJSON.list([
          #"{"id":"\#(sid)","title":"Saved","status":"idle","created_at":1,"updated_at":2}"#
        ]), "/v1/sessions/\(sid)": .json(TestJSON.session(sid, #""title":"Saved""#)),
        "/v1/sessions/\(sid)/items": TestJSON.list([
          #"{"id":"msg_2","type":"message","role":"assistant","content":"The answer"}"#,
          #"{"id":"msg_1","type":"message","role":"user","content":"A question"}"#,
        ]), "/v1/sessions/\(sid)/resources/environments/default/changes": .json(#"{"entries":[]}"#),
      ])
      let online = try offlineStore(srv, streams: streams, cache: cache)
      await online.connect(serverURL: baseURL)
      try await waitFor { online.sess(sid) != nil }
      let oConv = try online.conv(sid)
      hydrate((await streams.waitForOpen()).1)
      try await waitFor { oConv.isHydrated && oConv.rows.count == 2 }
      try await waitFor {
        FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil)?.allObjects
          .compactMap { $0 as? URL }.count { $0.pathExtension == "json" } == 4
      }
      let offCore = try makeCore(
        http: FakeHttpTransport(failingWith: .Offline(message: "off")), cache: cache)
      let off = ConnectionStore(core: offCore)
      await #expect(throws: CoreError.self) {
        try await offCore.connect(serverUrl: baseURL, expectedUserId: nil)
      }
      await off.eventsSentSoFarApplied()
      let saved = try off.conv(sid)
      try await waitFor { saved.isOffline && saved.rows.count == 2 }
      chk(off.isOffline, off.showsSessions, saved.rows.map(\.text) == ["A question", "The answer"])
    }
  }
}

@Suite("Composer sending, commands, and queue", .timeLimit(.minutes(1)))
struct ComposerSendAndQueueTests {
  private let uncertain = "It may have been sent. Check the conversation before retrying."
  private func stableID(_ live: Live) throws -> String {
    try req((try live.postBodies().last?["data"] as? [String: Any])?["stable_id"] as? String)
  }
  @Test func sendAttachmentsLateReceiptOfflineSlashAndNativeModes() async throws {
    let streams = FakeEventStreamTransport()
    let live = try await Live(streams: streams)
    live.accept()
    let comp = live.comp
    chk(!comp.canSend, ok({ comp.text = "hello" }, comp.canSend))
    chk(await comp.send() == .handled, live.sent == ["hello"], comp.text.isEmpty, !comp.blk)
    try await live.whileSending("first") {
      chk(comp.isSending, !comp.canSend)
      comp.text = "typed meanwhile"
    }
    chk(comp.text == "typed meanwhile", !comp.isSending)
    comp.text = ""
    comp.addAtt()
    let firstID = try req(comp.fileID)
    chk(
      comp.canSend, await aok({ await comp.upload(firstID) }, comp.err != nil),
      ok({ comp.removeAttachment(firstID) }, comp.attachments.items.isEmpty),
      ok({ comp.removeAttachment(firstID) }, comp.err != nil))
    let (filesPath, srv) = ("\(convA)/resources/files", live.srv)
    live.allowUpload()
    let gate = srv.hold(filesPath, method: "POST")
    defer { gate.release() }
    comp.uploadHTTP = FakeHttpTransport { request throws(TransportError) in
      do {
        return try await withTaskCancellationHandler {
          try await srv.http.send(request: request)
        } onCancel: {
          gate.release()
        }
      } catch { throw error as? TransportError ?? .Other(message: String(describing: error)) }
    }
    comp.addAtt("b.txt", nil, "hello")
    let secID = try req(comp.fileID)
    let task = Task { await comp.upload(secID) }
    try await waitFor {
      if case .uploading = comp.attachments.items.first?.status { return gate.arrivals == 1 }
      return false
    }
    comp.removeAttachment(secID)
    try await waitFor { comp.attachments.items.isEmpty }
    await task.value
    chk(comp.err == nil, srv.hits(filesPath, "POST") == 1)
    live.dropPost()
    await comp.sendText("maybe")
    try #require(comp.blk)
    comp.text = "new draft"
    live.stream.chunk(
      bytes: TestJSON.sse(
        "session.input.consumed",
        #"{"type":"session.input.consumed","data":{"type":"message","item_id":"\#(try stableID(live))","data":{"role":"user","content":"maybe"}}}"#
      ))
    try await waitFor { !comp.blk }
    chk(comp.err == nil, comp.text == "new draft")
    try await live.whileSending("reopen") { live.store.closeConversation("conv_a") }
    try #require(comp.blk)
    live.srv.list(
      "\(convA)/items",
      [
        #"{"id":"\#(try stableID(live))","type":"message","data":{"role":"user","content":"reopen"}}"#
      ])
    let reopened = try live.store.conv()
    reopened.composer.text = "next thought"
    hydrate((await streams.waitForOpenedStream()).sink)
    try await waitFor { reopened.isHydrated && !reopened.composer.blk }
    chk(reopened.composer.text == "next thought")
  }
  @Test func offlineHostSlashAndNativeModes() async throws {
    let cSrv = Server()
    cSrv.json(
      "/v1/info",
      #"{"single_user":true,"accounts_enabled":false,"session_event_types":["message","clear"]}"#)
    let claude = try await Live(srv: cSrv, fields: claudeFields())
    let cComp = claude.comp
    let setOffline = {
      cSrv.post(
        evPath,
        .json(#"{"error":{"code":"host_offline","message":"The host is offline."}}"#, status: 503))
    }
    setOffline()
    await cComp.sendText("hello")
    chk(
      cComp.hostRecheck != nil, cComp.qTexts == ["hello"],
      cComp.qItems.first?.state == .waitingForHost)
    claude.accept()
    await cComp.releaseHeldMessages()
    await Task.yield()
    chk(cComp.hostRecheck == nil, cComp.qItems.isEmpty, claude.sent.count { $0 == "hello" } == 2)
    setOffline()
    await cComp.sendText("again")
    claude.accept()
    cComp.hostCameOnline()
    try await waitFor { cComp.qItems.isEmpty }
    let (modesPath, qPath) = ("\(convA)/native_submission_modes", "\(convA)/native_queue")
    cSrv.json(modesPath, #"{"acknowledged_by":"harness","modes":["queue","steer"]}"#)
    await cComp.loadConfiguration()
    claude.failPost()
    await cComp.sendText("/clear")
    chk(
      !cComp.forksSideChat("/side why?", extras: .init()), cComp.text == "/clear", cComp.err != nil)
    claude.accept()
    let sends = claude.conv.sendCount
    await cComp.send()
    chk(try claude.postBodies().last?["type"] as? String == "clear", claude.conv.sendCount == sends)
    claude.failPost()
    cComp.addMention("src/a.swift")
    await cComp.sendText("look")
    chk(cComp.mentions == ["src/a.swift"], cComp.text == "look")
    cComp.mentions = []
    cSrv.post(evPath, .json(#"{"queued":true,"acknowledged_by":"harness"}"#))
    let mGate = cSrv.hold(evPath, method: "POST")
    cComp.text = "wait"
    chk(cComp.supportsBusyQueue, cComp.supportsSteering, cComp.sub(true), cComp.text.isEmpty)
    try await waitFor { mGate.arrivals == 1 }
    cComp.text = "now"
    chk(cComp.sub(false), cComp.text == "now")
    mGate.release()
    try await waitFor { !cComp.isSending }
    chk(cComp.sub(false))
    try await waitFor { !cComp.isSending }
    let kinds = try claude.postBodies().suffix(2).map { $0["type"] as? String }
    cComp.text = "/help"
    chk(kinds == ["queue_message", "steer_message"], !cComp.sub(false))
    let action = String(repeating: "a", count: 64)
    let startPath = "\(qPath)/\(action)"
    let waitJSON =
      #"{"acknowledged_by":"harness","scope":"all","items":[{"id":"one","text":"follow up","action":"\#(action)"}]}"#
    cSrv.get(qPath, .json(waitJSON))
    cSrv.fail(startPath, method: "POST", status: 409)
    await cComp.refreshNativeQueue()
    try await held(
      cSrv, qPath, "GET", { await cComp.startNativeQueue(action) },
      { cSrv.fail(qPath, method: "GET", status: 409) })
    chk(cComp.nativeQueueIsStale, cComp.queueStartNotice == nil)
    cSrv.get(qPath, .json(waitJSON))
    chk(
      await aok({ await cComp.refreshNativeQueue() }, cComp.queueStartNotice != nil),
      cSrv.hits(startPath, "POST") == 1)
    cComp.commandNotice = "Other"
    cSrv.get(qPath, .json(#"{"acknowledged_by":"harness","scope":"all","items":[]}"#))
    await cComp.refreshNativeQueue()
    chk(cComp.queueStartNotice == nil, cComp.commandNotice == "Other")
  }
  @Test func compactSideChatEditQueueOffersAndQuitRecovery() async throws {
    let live = try await Live(fields: codexFields())
    let comp = live.comp
    live.failPost()
    await comp.loadConfiguration()
    await comp.sendText("/compact")
    try await live.whileSending { comp.text = "newer" }
    chk(
      try live.postBodies().last?["type"] as? String != "message",
      comp.unsentOffers.map(\.draft.text) == ["/compact"])
    live.accept()
    try await live.whileSending("first") {
      await comp.sendText("/compact")
      chk(comp.err?.message == "Wait for the current send to finish.")
      comp.text = ""
    }
    (comp.text, comp.quotes) = ("typed", [.init(before: "", text: "said")])
    comp.streamReady()
    chk(comp.quotes.count == 1)
    comp.setText(fromCore: "from core")
    chk(comp.text == "from core", comp.quotes.isEmpty)
    comp.text = ""
    var events: [String] = []
    comp.awaitSideChatFork = {
      events.append("await")
      return { events.append("withdraw") }
    }
    comp.enqueue("/side why?", "and then")
    await comp.drainQueue(isRunning: false)
    await comp.drainQueue(isRunning: false)
    live.srv.post(evPath, .json(#"{"queued":false}"#, status: 400))
    await comp.sendText("/side how?")
    chk(
      live.sent.suffix(3) == ["/side why?", "and then", "/side how?"],
      events == ["await", "await", "withdraw"])
    for (txt, extras, exp) in [
      ("/side", MessageQueue.Extras(), false), ("  /side why?", .init(), true),
      ("/side why?", .init(mentions: ["notes.md"]), false),
    ] { chk(comp.forksSideChat(txt, extras: extras) == exp) }
    comp.text = ""
    comp.editSentMessage("[Attached: src/a.rs]\n\nFix")
    chk(comp.text == "Fix", comp.mentions == ["src/a.rs"], comp.editLoads == 1)
    comp.text = "my draft"
    comp.addAtt()
    comp.editSentMessage("Second")
    chk(comp.pendingEdit == "Second", ok({ comp.keepDraftOverEdit() }, comp.pendingEdit == nil))
    comp.editSentMessage("Second")
    comp.replaceDraftWithEdit()
    chk(
      try comp.core.composerText(sessionId: "conv_a") == "Second", comp.attachments.items.isEmpty,
      ok({ comp.editSentMessage("  ") }, comp.editLoads == 2))
  }
  @Test func queueLifecycleOffersAndQuitRecovery() async throws {
    let live = try await Live()
    let comp = live.comp
    let qID = { try req(comp.qItems.first?.id) }
    comp.text = ""
    chk(
      comp.takeLastQueued() == nil,
      ok({ comp.queueDraft() }, comp.err?.message == "Type a message to queue."))
    comp.addMention("src/a.swift")
    try await live.attachFile()
    comp.enqueue("one")
    chk(
      comp.qItems.first?.extras.files.map(\.name) == ["a.txt"], comp.takeLastQueued() == "one",
      comp.mentions == ["src/a.swift"], comp.attachments.items.count == 1)
    comp.enqueue("with-file")
    chk(try ok({ comp.removeQueued(try qID()) }, comp.attachments.items.isEmpty))
    comp.enqueue("one", "two")
    let firstID = try qID()
    chk(
      ok({ comp.editQueued(firstID, text: "uno") }, comp.qTexts == ["uno", "two"]),
      ok(
        { comp.moveQueued(fromOffsets: IndexSet(integer: 1), toOffset: 0) },
        comp.qTexts == ["two", "uno"]),
      ok({ comp.removeQueued(firstID) }, comp.qTexts == ["two"]),
      ok({ comp.removeQueued(firstID) }, comp.err?.message == "That message is no longer queued."))
    comp.enqueue("three", "four")
    live.accept()
    let sentBefore = live.sent.count
    chk(await aok({ await comp.drainQueue(isRunning: true) }, live.sent.count == sentBefore))
    let twoID = try qID()
    try await held(
      live.srv, evPath, "POST", { await comp.sendQueuedNow(twoID) },
      {
        await comp.sendQueuedNow(twoID)
        chk(
          comp.takeLastQueued() == nil, comp.err?.message == "Wait for the current send to finish.")
      })
    await comp.drainQueue(isRunning: false)
    comp.enqueue("five")
    live.failPost()
    await comp.sendAllQueuedNow()
    let isFailed = if case .failed = comp.qItems.first?.state { true } else { false }
    chk(comp.qTexts == ["four", "five"], isFailed)
    live.accept()
    chk(
      await aok({ await comp.sendAllQueuedNow() }, comp.qTexts == ["four"]),
      live.sent.last == "five")
    comp.removeQueued(try qID())
    var queue = MessageQueue()
    let first = try queue.enqueue("  first  ")
    chk(
      queue.next(isRunning: true, isBlocked: false) == nil,
      queue.next(isRunning: false, isBlocked: true) == nil)
    _ = try queue.begin(first.id)
    #expect(throws: MessageQueue.Refusal.sending) { try queue.edit(first.id, text: "x") }
    #expect(throws: MessageQueue.Refusal.sending) { try queue.remove(first.id) }
    queue.waitForHost(first.id)
    chk(queue.items.first?.state == .waitingForHost)
    #expect(throws: MessageQueue.Refusal.empty) { _ = try queue.enqueue("\n") }
    live.failPost()
    try await live.attachFile()
    comp.text = "Look:"
    comp.quote("a line")
    comp.text = "reply"
    comp.addMention("src/")
    try await live.whileSending { chk(comp.attachments.items.isEmpty, comp.text.isEmpty) }
    chk(
      comp.text == "reply", comp.mentions == ["src/"], !comp.blk,
      comp.quotes == [.init(before: "Look:", text: "a line")],
      comp.attachments.items.map(\.filename) == ["a.txt"])
    (comp.quotes, comp.mentions) = ([], [])
    if let fid = comp.fileID { comp.removeAttachment(fid) }
    try await live.whileSending("hello") { comp.text = "newer" }
    chk(
      comp.unsentOffers.last?.draft.text == "hello",
      ok({ comp.restoreUnsent() }, comp.text.hasPrefix("newer\n\n")), comp.unsentOffers.isEmpty)
    try await live.whileSending("first") {
      await comp.sendText("second")
      chk(comp.qTexts == ["second"])
    }
    live.accept()
    await comp.send()
    chk(live.sent.suffix(3) == ["first", "first", "second"], comp.queue.isEmpty)
    try await withTempDir("quit-draft") { dir in
      let file = dir.appending(path: "drafts.json")
      let arch = ComposerDraftArchive(fileURL: file)
      live.store.draftArchive = arch
      let acct = try req(live.store.connectedServer?.accountId)
      try await live.whileSending("hello") {
        chk(arch.draft(account: acct, session: "conv_a") == SavedDraft(text: "hello"))
        arch.flush()
        let rel = try await liveStore(Server())
        rel.draftArchive = ComposerDraftArchive(fileURL: file)
        chk(try rel.conv().composer.text == "hello")
        rel.closeConversation("conv_a")
      }
      chk(arch.draft(account: acct, session: "conv_a") == nil)
    }
    live.dropPost()
    try await live.whileSending("dropped") { comp.text = "fresh" }
    chk(
      comp.err?.isDeliveryUncertain == true, comp.blk, comp.text == "fresh",
      comp.unsentOffers.first?.failure == uncertain,
      ok({ comp.acknowledgeUncertainSend() }, !comp.blk))
  }
}
