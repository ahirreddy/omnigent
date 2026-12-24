import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentStores

/// Where each event from the core lands, including events for sessions no longer open.
@MainActor
@Suite("Connection events", .timeLimit(.minutes(1)))
struct ConnectionStoreEventTests {
  private let expired = CoreError.Auth(
    kind: .credentialExpired, failure: .expired, message: "Sign in again", detail: nil)

  @Test("An expired sign-in leaves connected with the reason and clears a pending browser login")
  func authExpiry() async throws {
    let store = try await connectedStore(RouteServer())
    let login = BrowserLoginInfo(loginUrl: "https://x", userCode: "ABCD", expiresAtMs: 9)
    store.apply(.connectionChanged(phase: .awaitingBrowserLogin(baseUrl: "b", login: login)))
    #expect(store.browserLogin == login)
    #expect(!store.isSignedIn)

    store.apply(
      .connectionChanged(
        phase: .signInRequired(
          baseUrl: "b", serverName: nil, mode: .localSingleUser, methods: [], reason: expired)))
    #expect(store.browserLogin == nil)
    #expect(!store.isSignedIn)
    #expect(store.connectedServer == nil)
    #expect(expired.requiresSignIn)
  }

  @Test("A renewed credential counts up and keeps the new expiry, with no reconnect")
  func credentialRotation() async throws {
    let store = try await connectedStore(RouteServer())
    store.apply(.credentialRotated(expiresAtMs: 1234))
    store.apply(.credentialRotated(expiresAtMs: nil))
    #expect(store.credentialRotations == 2)
    #expect(store.credentialExpiresAtMs == nil)
    #expect(store.isSignedIn)
  }

  @Test("Events for a session that isn't open are dropped, not reopened")
  func closedSessionEvents() async throws {
    let store = try await connectedStore(RouteServer())
    let events: [CoreEvent] = [
      .sessionLinkChanged(sessionId: "gone", state: .live),
      .sessionHydrated(sessionId: "gone"),
      .historyPagingChanged(sessionId: "gone", hasOlder: true, isLoading: false),
      .transcriptReset(
        sessionId: "gone", revision: 1, rows: [], header: nil, sections: [], decisions: []),
      .transcriptChanged(
        sessionId: "gone", revision: 2,
        change: TranscriptChange(rows: [], header: nil, sections: nil)),
      .decisionsChanged(sessionId: "gone", decisions: []),
      .sessionFailure(sessionId: "gone", message: "x"),
      .sessionClosed(sessionId: "gone"),
      .sessionSuperseded(sessionId: "gone", targetSessionId: "other"),
    ]
    let before = store.eventsApplied
    for event in events { store.apply(event) }
    #expect(store.eventsApplied == before + events.count)
    #expect(store.conversations.isEmpty)
    #expect(store.issues.isEmpty)
  }

  @Test("Events for an open session reach its store")
  func openSessionEvents() async throws {
    let store = try await connectedStore(RouteServer())
    let conversation = try #require(store.conversation("conv_a"))
    store.apply(
      .transcriptReset(
        sessionId: "conv_a", revision: 7, rows: [transcriptRow("a")], header: sessionHeader(),
        sections: [], decisions: []))
    #expect(conversation.revision == 7)
    store.apply(
      .transcriptChanged(
        sessionId: "conv_a", revision: 8,
        change: TranscriptChange(
          rows: [.insert(index: 1, row: transcriptRow("b"))], header: nil, sections: nil)))
    #expect(conversation.rows.map(\.id) == ["a", "b"])
    store.apply(.sessionLinkChanged(sessionId: "conv_a", state: .connecting))
    #expect(conversation.link == .connecting)
    store.apply(.sessionHydrated(sessionId: "conv_a"))
    #expect(conversation.isHydrated)
    store.apply(.historyPagingChanged(sessionId: "conv_a", hasOlder: true, isLoading: false))
    #expect(conversation.hasOlderHistory)
    store.apply(.decisionsChanged(sessionId: "conv_a", decisions: []))
    store.apply(.sessionFailure(sessionId: "conv_a", message: "bad"))
    #expect(conversation.lastFailure == "bad")
    store.apply(.sessionSuperseded(sessionId: "conv_a", targetSessionId: "conv_b"))
    #expect(conversation.supersededBy == "conv_b")
    store.apply(.sessionClosed(sessionId: "conv_a"))
    #expect(conversation.isClosed)
  }

  @Test("A failure lands on its open session, else in the issues; a list failure tells the list")
  func errorRouting() async throws {
    let store = try await connectedStore(RouteServer())
    let conversation = try #require(store.conversation("conv_a"))
    let failure = CoreError.InvalidState(message: "x")
    store.apply(.error(scope: .session(sessionId: "conv_a"), error: failure))
    #expect(conversation.errors == [failure])
    #expect(store.issues.isEmpty)

    store.apply(.error(scope: .session(sessionId: "closed"), error: failure))
    #expect(store.issues.last?.scope == .session(sessionId: "closed"))

    store.apply(.error(scope: .sessionList, error: failure))
    #expect(store.issues.last?.scope == .sessionList)
    #expect(store.sessionList.lastError == failure)
  }

  @Test("Host and project changes bump their revisions; the hosts are read again here")
  func serverLists() async throws {
    let server = RouteServer()
    let store = try await connectedStore(server)
    try await eventually("the first read") { !server.requests(to: "/v1/hosts").isEmpty }
    let hostReads = server.requests(to: "/v1/hosts").count
    store.apply(.hostsChanged)
    #expect(store.hostsRevision == 1)
    try await eventually("the hosts to reload") {
      server.requests(to: "/v1/hosts").count > hostReads
    }
    // The core reads the projects itself on the socket's frame; this event only counts.
    let projectReads = server.requests(to: "/v1/sessions/projects").count
    store.apply(.projectsChanged)
    #expect(store.projectsRevision == 1)
    #expect(server.requests(to: "/v1/sessions/projects").count == projectReads)
  }
}

// MARK: - ConnectionRecoveryTests

/// When the connection's warnings show and clear, and when "Reconnected" says it is back: only
/// after a disruption the user could see, never at launch, after a healthy socket recycle or
/// after a switch to another server.
@MainActor
@Suite("Connection recovery", .timeLimit(.minutes(1)))
struct ConnectionRecoveryTests {
  private let server = "http://127.0.0.1:6767"
  private let lost = CoreError.Link(
    kind: .connection, message: "connection lost", requiresSignIn: false)
  private let unreachable = CoreError.Transport(kind: .offline, message: "refused")
  private let expired = CoreError.Auth(
    kind: .credentialExpired, failure: .expired, message: "Sign in again", detail: nil)

  private var outage: ReachabilitySignal {
    .disrupted(.reconnecting(reason: lost, failures: 2))
  }

  /// Applies each step in order: which ended a disruption, and the warning left.
  private func observe(_ steps: [(server: String?, signal: ReachabilitySignal)]) -> (
    returns: [Bool], left: ConnectionReachability
  ) {
    var recovery = ConnectionRecovery()
    let returns = steps.map { recovery.observe(server: $0.server, signal: $0.signal) }
    return (returns, recovery.reachability)
  }

  @Test("The first connect and a healthy socket recycle are not returns")
  func noFalseReturn() {
    let seen = observe([
      (server, .unsettled), (server, .reachable), (server, .unsettled), (server, .reachable),
    ])
    #expect(seen.returns == [false, false, false, false])
    #expect(seen.left == .online)
  }

  @Test("An outage shows until the link is live again, and its end is a return once")
  func outageReturnsOnce() {
    let shown = observe([(server, .reachable), (server, outage), (server, .unsettled)])
    #expect(shown.left == .reconnecting(reason: lost, failures: 2), "a new attempt is no return")
    let seen = observe([
      (server, .reachable), (server, outage), (server, .unsettled), (server, .reachable),
      (server, .reachable),
    ])
    #expect(seen.returns == [false, false, false, true, false], "said once")
    #expect(seen.left == .online)
  }

  @Test("A switch to another server, or a sign-out, drops the disruption with no return")
  func switchIsNoReturn() {
    let switched = observe([(server, outage), ("https://other.example.com", .reachable)])
    #expect(switched.returns == [false, false])
    #expect(switched.left == .online)
    let signedOut = observe([(server, outage), (nil, .unsettled), (server, .reachable)])
    #expect(signedOut.returns == [false, false, false])
    #expect(signedOut.left == .online)
  }

  @Test("A brief disruption recovers without flashing either connection notice")
  func quietBlip() async throws {
    let health = ConnectionHealth()
    health.warningDelay = .milliseconds(20)
    _ = health.observe(server: server, signal: outage)
    #expect(health.visibleDisruption == nil)
    #expect(health.observe(server: server, signal: .reachable))
    #expect(!health.showsReconnected && health.reconnections == 1)
    _ = health.observe(server: server, signal: outage)
    try await eventually("a sustained outage to show") { health.visibleDisruption != nil }
    _ = health.observe(server: server, signal: .reachable)
    #expect(health.visibleDisruption == nil && health.showsReconnected)
  }

  @Test("Reconnected shows for its moment, and a new disruption takes it down at once")
  func noticeLifetime() async throws {
    let health = ConnectionHealth()
    health.warningDelay = .zero
    health.noticeDuration = .milliseconds(50)
    _ = health.observe(server: server, signal: outage)
    #expect(health.observe(server: server, signal: .reachable))
    #expect(health.showsReconnected)
    #expect(health.reconnections == 1)
    try await eventually("the notice to go") { !health.showsReconnected }

    health.noticeDuration = .seconds(30)
    _ = health.observe(server: server, signal: outage)
    _ = health.observe(server: server, signal: .reachable)
    #expect(health.showsReconnected)
    _ = health.observe(server: server, signal: outage)
    #expect(!health.showsReconnected, "down again: the warning, not the notice")
    #expect(health.reconnections == 2)
  }

  @Test("The server going away and coming back clears connection failures and keeps the rest")
  func outageAndReturn() async throws {
    let sockets = FakeWebSocketTransport()
    let store = try await connectedStore(RouteServer(), sockets: sockets)
    store.health.warningDelay = .zero
    store.health.noticeDuration = .seconds(30)
    let conversation = try #require(store.conversation("conv_a"))
    #expect(store.workspace("conv_a") != nil)
    let first = await sockets.waitForOpenedSocket()
    first.sink.opened()
    first.sink.message(message: .text(text: #"{"type":"snapshot","items":[]}"#))
    try await eventually("the socket to go live") { store.updatesLink == .live }
    #expect(!store.health.showsReconnected, "the first connect is no return")

    store.apply(.error(scope: .sessionList, error: unreachable))
    store.apply(.error(scope: .connection, error: expired))
    store.apply(.error(scope: .session(sessionId: "conv_a"), error: unreachable))
    sockets.failConnects(with: .Offline(message: "refused"))
    first.sink.ended(end: .failed(failure: .offline(message: "connection lost")))
    try await eventually("the warning") { store.health.reachability.isDisrupted }
    #expect(!store.health.showsReconnected)

    sockets.failConnects(with: nil)
    let next = await sockets.waitForOpenedSocket()
    next.sink.opened()
    next.sink.message(message: .text(text: #"{"type":"snapshot","items":[]}"#))
    try await eventually("the return") { store.health.showsReconnected }
    #expect(store.health.reachability == .online)
    #expect(store.health.reconnections == 1)
    #expect(
      store.issues.contains { $0.error == expired }, "a failure that is not the network stays")
    #expect(!store.issues.contains { $0.error.isConnectivityProblem })
    #expect(store.sessionList.lastError == nil)
    #expect(!conversation.errors.contains(unreachable))
    #expect(store.fileChanges(in: "conv_a") == 1, "changes pushed while away are read again")
  }

  @Test("The first authenticated connection clears stale reads and ignores late ones")
  func staleReadsAfterSignIn() async throws {
    let store = try disconnectedStore(RouteServer())
    let session = CoreError.Session(
      kind: .notConnected, message: "not connected", detail: nil, requiresSignIn: true,
      deliveryUncertain: false)
    let auth = CoreError.Auth(
      kind: .notConnected, failure: .signInRequired, message: "not connected", detail: nil)
    for error in [session, auth] {
      store.apply(.error(scope: .sessionList, error: error))
    }
    store.apply(.error(scope: .connection, error: expired))
    #expect(store.sessionList.lastError == auth)

    await store.connect(serverURL: server)
    #expect(store.isSignedIn)
    #expect(store.sessionList.lastError == nil)
    for error in [auth, session] {
      store.apply(.error(scope: .sessionList, error: error))
      #expect(store.sessionList.lastError == nil)
      #expect(!store.issues.contains { $0.error == error })
    }
    #expect(store.issues.contains { $0.error == expired })
    store.apply(.error(scope: .sessionList, error: expired))
    #expect(store.sessionList.lastError == expired)
    #expect(store.health.reconnections == 0)
  }
}

// MARK: - ConnectionFileChangeTests

/// A file an agent changes is counted for the open sessions whose workspace can show it, and a
/// reader of one session's count is told of that session's changes alone.
@MainActor
@Suite("Connection file changes", .timeLimit(.minutes(1)))
struct ConnectionFileChangeTests {
  private func summary(_ id: String, workspace: String, host: String? = "mac") -> SessionSummary {
    let configuration = SessionConfiguration(
      agentId: nil, harness: nil, wrapper: nil, modelOverride: nil, baseModel: nil, effort: nil,
      modelReported: nil, effortReported: nil, models: [], hostId: host, hostOnline: nil,
      runnerOnline: nil, runnerBound: nil, hostResumable: nil, parentId: nil, routingMode: nil,
      approvalMode: nil)
    return SessionSummary(
      id: id, title: id, preview: "", status: .idle, pendingRequests: 0, isReadOnly: false,
      updatedAt: 0, workspace: workspace, agentName: "", isPinned: false, isArchived: false,
      permissionLevel: 4, failureMessage: nil, canRename: true, canPin: true, canArchive: true,
      configuration: configuration)
  }

  private func change(_ store: ConnectionStore, in sessionID: String) {
    store.apply(
      .changedFiles(sessionId: sessionID, environmentId: "default", update: .loaded(files: [])))
  }

  /// A store with a workspace open for each of `sessions`.
  private func store(_ sessions: [SessionSummary], open: [String]) throws -> ConnectionStore {
    let store = try disconnectedStore(RouteServer())
    store.sessionList.apply(.reset(sessions: sessions))
    for sessionID in open { #expect(store.workspace(sessionID) != nil) }
    return store
  }

  @Test("A change counts for the session, the open ones in its directory, and no other")
  func countsForSharedWorkspaces() throws {
    let store = try store(
      [
        summary("changed", workspace: "/work/repo"),
        summary("same", workspace: "/work/repo/"),
        summary("inside", workspace: "/work/repo/packages/app"),
        summary("around", workspace: "/work"),
        summary("sibling", workspace: "/work/repository"),
        summary("elsewhere", workspace: "/home/me"),
        summary("other-host", workspace: "/work/repo", host: "box"),
        summary("closed", workspace: "/work/repo"),
      ],
      open: ["changed", "same", "inside", "around", "sibling", "elsewhere", "other-host"])
    change(store, in: "changed")
    let counts = ["changed", "same", "inside", "around"].map(store.fileChanges(in:))
    #expect(counts == [1, 1, 1, 1], "the sessions that can show the file")
    let others = ["sibling", "elsewhere", "other-host", "closed"].map(store.fileChanges(in:))
    #expect(others == [0, 0, 0, 0], "a directory beside it, another host, a session not open")
    #expect(store.workspaceStores["changed"]?.changesRevision == 1)
    #expect(store.workspaceStores["same"]?.changesRevision == 0, "its own store was not told")
  }

  @Test("A reader of one session's count is told of a change in its workspace, not another's")
  func readerIsToldOfItsOwn() throws {
    let store = try store(
      [summary("shown", workspace: "/work/a"), summary("other", workspace: "/work/b")],
      open: ["shown", "other"])
    let told = Mutex(false)
    withObservationTracking {
      _ = store.fileChanges(in: "shown")
    } onChange: {
      told.withLock { $0 = true }
    }
    change(store, in: "other")
    #expect(!told.withLock { $0 }, "another workspace's file")
    #expect(store.fileChanges(in: "other") == 1)
    change(store, in: "shown")
    #expect(told.withLock { $0 })
    #expect(store.fileChanges(in: "shown") == 1)
  }
}

// MARK: - CoreEventRelayTests

/// The relay hands the stores every event the core sent while they were busy, together and in
/// order, so a burst is applied in one main-actor turn and the views draw once for it.
@Suite("Core event relay")
struct CoreEventRelayTests {
  @Test("Events sent while the consumer is busy come out together, in order, once")
  func drainsABurstInOrder() async {
    let relay = CoreEventRelay()
    relay.onEvent(event: .sessionListLoaded)
    relay.onEvent(event: .unreadChanged(sessionIds: ["a"]))
    relay.onEvent(event: .offlineChanged(serverUrl: nil))
    #expect(relay.eventsSent == 3)
    var wakes = relay.wakes.makeAsyncIterator()
    #expect(await wakes.next() != nil)
    let burst = relay.drain().map { SidebarLoadSignposts.kind(of: $0) }
    #expect(burst == ["loaded", "unread 1", "offline false"])
    #expect(relay.drain().isEmpty)
    relay.onEvent(event: .sessionListLoaded)
    #expect(await wakes.next() != nil)
    #expect(relay.drain().map { SidebarLoadSignposts.kind(of: $0) } == ["loaded"])
    relay.finish()
    #expect(await wakes.next() == nil)
  }
}

// MARK: - OfflineSavedCopyTests

/// The saved copy of sessions that shows when the server cannot be reached.
@MainActor
@Suite("Offline from the saved copy", .serialized, .timeLimit(.minutes(1)))
struct OfflineSavedCopyTests {
  private let address = "http://127.0.0.1:6767"
  private let sessionID = "facbcc05b00f4321b98b1929d217abc5"

  /// A store over `http` whose core saves sessions under `cache`.
  private func store(
    _ http: FakeHttpTransport, streams: FakeEventStreamTransport = FakeEventStreamTransport(),
    cache: URL
  ) throws -> ConnectionStore {
    let core = try ClientCore(
      http: http, streams: streams, sockets: FakeWebSocketTransport(), clock: SystemClock(),
      scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
      entropy: FixedEntropySource(),
      config: HostConfig(
        urlPolicy: .development, oidcRedirect: .none, databricks: nil,
        cacheDirectory: cache.path(percentEncoded: false)))
    return ConnectionStore(core: core)
  }

  /// A server with one session, a question and its answer.
  private func server() -> RouteServer {
    let server = RouteServer()
    server.route(
      "/v1/sessions",
      .json(
        #"{"object":"list","has_more":false,"data":[{"id":"\#(sessionID)","title":"Saved","status":"idle","created_at":1,"updated_at":2}]}"#
      ))
    server.route(
      "/v1/sessions/\(sessionID)",
      .json(
        #"{"id":"\#(sessionID)","status":"idle","created_at":1,"permission_level":4,"title":"Saved"}"#
      ))
    server.route(
      "/v1/sessions/\(sessionID)/items",
      .json(
        #"{"object":"list","has_more":false,"data":[{"id":"msg_2","type":"message","role":"assistant","content":"The answer"},{"id":"msg_1","type":"message","role":"user","content":"A question"}]}"#
      ))
    server.route(
      "/v1/sessions/\(sessionID)/resources/environments/default/changes",
      .json(#"{"entries":[]}"#))
    return server
  }

  /// The files the core saved so far.
  private func savedFiles(_ cache: URL) -> Int {
    let found = FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil)
    return found?.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "json" }.count
      ?? 0
  }

  private func scratchFolder() -> URL {
    FileManager.default.temporaryDirectory.appending(
      path: "omnigent-offline-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func remove(_ folder: URL) {
    do {
      try FileManager.default.removeItem(at: folder)
    } catch {
      Issue.record("could not remove \(folder.path): \(error)")
    }
  }

  @Test("Offline events reach the connection and its open sessions")
  func offlineEvents() throws {
    let store = try disconnectedStore(RouteServer())
    let conversation = try #require(store.conversation("conv_a"))
    store.apply(.offlineChanged(serverUrl: address))
    #expect(store.isOffline)
    #expect(store.showsSessions)
    #expect(store.shownServerURL == address)
    store.apply(.sessionOfflineChanged(sessionId: "conv_a", offline: true))
    #expect(conversation.isOffline)
    store.apply(.sessionOfflineChanged(sessionId: "gone", offline: true))
    store.apply(.sessionOfflineChanged(sessionId: "conv_a", offline: false))
    #expect(!conversation.isOffline)
    store.apply(.offlineChanged(serverUrl: nil))
    #expect(!store.isOffline)
    #expect(!store.showsSessions)
    #expect(store.shownServerURL == nil)
  }

  @Test("A relaunch without network shows the saved sessions and transcript, marked offline")
  func offlineRelaunch() async throws {
    let cache = scratchFolder()
    defer { remove(cache) }
    let server = server()
    let streams = FakeEventStreamTransport()
    let online = try store(
      FakeHttpTransport { request throws(TransportError) in try await server.answer(request) },
      streams: streams, cache: cache)
    await online.connect(serverURL: address)
    #expect(online.isSignedIn)
    try await eventually("the list") { online.sessionList.session(sessionID) != nil }
    let conversation = try #require(online.conversation(sessionID))
    let (_, sink) = await streams.waitForOpen()
    sink.response(
      status: 200, headers: [HttpHeader(name: "Content-Type", value: "text/event-stream")])
    sink.chunk(bytes: Data("data: {\"type\":\"session.heartbeat\"}\n\n".utf8))
    try await eventually("the transcript") {
      conversation.isHydrated && conversation.rows.count == 2
    }
    #expect(!conversation.isOffline)
    // The list, the account, the server's API address and the session are written in the
    // background.
    try await eventually("the saved copy") { savedFiles(cache) == 4 }

    let offline = try store(
      FakeHttpTransport { _ throws(TransportError) in
        throw .Offline(message: "The Internet connection appears to be offline.")
      }, cache: cache)
    let core = try #require(offline.core)
    await #expect(throws: CoreError.self) {
      _ = try await core.connect(serverUrl: address, expectedUserId: nil)
    }
    await offline.eventsSentSoFarApplied()
    #expect(offline.isOffline)
    #expect(!offline.isSignedIn)
    #expect(offline.showsSessions)
    #expect(offline.shownServerURL == address)
    #expect(offline.sessionList.session(sessionID)?.title == "Saved")
    let saved = try #require(offline.conversation(sessionID))
    try await eventually("the saved transcript") { saved.isOffline && saved.rows.count == 2 }
    #expect(saved.rows.map(\.text) == ["A question", "The answer"])
    #expect(saved.errors.isEmpty, "\(saved.errors)")
  }
}

// MARK: - RunnerLivenessStoreTests

@Suite("Runner and host liveness")
struct RunnerLivenessStoreTests {
  private func host(_ id: String, _ status: String, sandbox: String? = nil) -> CreationHost {
    CreationHost(
      hostId: id, name: "Host \(id)", status: status, sandboxProvider: sandbox,
      configuredHarnesses: nil)
  }

  @Test("a host counts as offline only after it was seen online; sandboxes never count")
  func hostOfflineWatch() {
    var watch = HostOfflineWatch()
    let first = watch.observe([
      host("a", "offline"), host("b", "online"), host("s", "online", sandbox: "modal"),
    ])
    #expect(first.isEmpty)
    let offline = watch.observe([
      host("a", "offline"), host("b", "offline"), host("s", "offline", sandbox: "modal"),
    ])
    #expect(offline == [HostWentOffline(hostID: "b", name: "Host b")])
    #expect(watch.observe([host("b", "offline")]).isEmpty)
  }
}
