import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTerminalUI
import OmnigentTestSupport
import OmnigentViewTesting
import Testing

@testable import OmnigentStores
@testable import OmnigentTerminalStores

@MainActor
private func connectedStore(sockets: FakeWebSocketTransport) async throws -> ConnectionStore {
  let routes: [String: HttpResponse] = [
    "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth),
    "/v1/info": .json(#"{"single_user":true,"accounts_enabled":false}"#),
    "/v1/me": .json(#"{"user_id":"local"}"#),
    "/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
  ]
  let core = try ClientCore(
    http: FakeHttpTransport(routes: routes), streams: FakeEventStreamTransport(),
    sockets: sockets, clock: SystemClock(), scheduler: TaskScheduler(),
    secureStore: InMemorySecureStore(), entropy: FixedEntropySource(),
    config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
  let store = ConnectionStore(core: core)
  await store.connect(serverURL: "http://127.0.0.1:6767")
  #expect(store.isSignedIn, "phase: \(store.phase)")
  return store
}
private func attachSocket(_ sockets: FakeWebSocketTransport) async -> OpenedWebSocket {
  while true {
    let opened = await sockets.waitForOpenedSocket()
    if opened.request.url.contains("/attach") { return opened }
  }
}
private func waitFor(_ cond: () -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(10)
  while !cond() {
    guard ContinuousClock.now < deadline else {
      Issue.record("timed out")
      return
    }
    try await Task.sleep(for: .milliseconds(5))
  }
}
@MainActor
private func openTerminal(permissionLevel: Int64 = 4) async throws -> (
  ConnectionStore, CoreTerminalConnection, OpenedWebSocket, FakeWebSocketTransport
) {
  let sockets = FakeWebSocketTransport()
  let store = try await connectedStore(sockets: sockets)
  let terms = try #require(store.terminals("conv_a"))
  let attach = terms.attach(
    terminalID: "terminal_zsh_u-1", permissionLevel: permissionLevel, hostID: nil)
  let conn = CoreTerminalConnection(attach: attach)
  #expect(conn.state == .idle)
  conn.start()
  let socket = await attachSocket(sockets)
  socket.sink.opened()
  try await waitFor { conn.state == .attached(readOnly: permissionLevel < 4) }
  return (store, conn, socket, sockets)
}

@MainActor
@Suite("Terminal connection state", .timeLimit(.minutes(1)))
struct TerminalConnectionStateTests {
  private let reason = CoreError.InvalidState(message: "dropped")

  @Test func stateMappingAndErrors() {
    let map = CoreTerminalConnection.state
    let srvClosed = TerminalConnectionState.closed(.serverClosed(code: 4500, reason: "s"))
    let recon = TerminalConnectionState.reconnecting(
      failures: 3, retryInMilliseconds: 250, reason: "dropped")
    let mappings: [(TerminalAttachState, TerminalConnectionState)] = [
      (.idle, .idle), (.connecting, .connecting),
      (.attached(readOnly: true), .attached(readOnly: true)),
      (.stopped, .closed(.stopped)),
      (.closed(reason: .terminalEnded(reason: "exit")), .closed(.terminalEnded(reason: "exit"))),
      (.closed(reason: .detached(reason: "d")), .closed(.detached(reason: "d"))),
      (.closed(reason: .serverClosed(code: 4500, reason: "s")), srvClosed),
      (.reconnecting(reason: reason, failures: 3, delayMs: 250), recon),
    ]
    for (source, expected) in mappings { #expect(map(source) == expected) }
    let budgetFail = TerminalAttachFailure.reconnectBudgetExhausted(last: reason, attempts: 15)
    let exhausted = map(
      .failed(failure: budgetFail, message: "socket disconnected", requiresSignIn: false))
    guard case .failed(let exhaustedFail) = exhausted else {
      Issue.record("state: \(exhausted)")
      return
    }
    let guidance =
      "Can’t reconnect to this terminal. Check the connection to the session’s host and try again."
    #expect(exhaustedFail.message == guidance)
    let huge = map(.reconnecting(reason: reason, failures: .max, delayMs: .max))
    guard case .reconnecting(let failures, let delay, _) = huge else {
      Issue.record("state: \(huge)")
      return
    }
    #expect(failures == Int(UInt32.max) && delay == Int.max)
    let failureCases: [(TerminalAttachFailure, Bool, Bool)] = [
      (.accessDenied(detail: "owner only", readOnly: false), false, true),
      (.accessDenied(detail: "x", readOnly: false), true, true),
      (.accessDenied(detail: "x", readOnly: true), true, false),
      (.authenticationRequired(detail: "x"), true, false),
      (.serverError(reason: "x"), true, false), (.wrongReplica, true, false),
    ]
    for (failure, requiresSignIn, offersReadOnly) in failureCases {
      let state = map(
        .failed(failure: failure, message: "denied: owner only", requiresSignIn: requiresSignIn))
      guard case .failed(let mapped) = state else {
        Issue.record("state: \(state)")
        return
      }
      #expect(mapped.readOnlyMayWork == offersReadOnly && mapped.requiresSignIn == requiresSignIn)
      #expect(mapped.message.contains("owner only"))
    }
  }

  @Test func readOnlyWritableResizeReconnectAndCloses() async throws {
    let roSockets = FakeWebSocketTransport()
    let roStore = try await connectedStore(sockets: roSockets)
    let roTerms = try #require(roStore.terminals("conv_a"))
    let roConn = CoreTerminalConnection(
      attach: roTerms.attach(terminalID: "terminal_zsh_u-1", permissionLevel: 2, hostID: nil))
    var states = roConn.states.makeAsyncIterator()
    var output = roConn.output.makeAsyncIterator()
    #expect(await states.next() == .idle)
    roConn.start()
    #expect(await states.next() == .connecting)
    let opened = await attachSocket(roSockets)
    #expect(opened.request.url.contains("read_only=true"))
    opened.sink.opened()
    let attached = await states.next()
    #expect(attached == .attached(readOnly: true) && !roConn.state.acceptsInput)
    roConn.send([1, 2, 3])
    try await waitFor { roConn.droppedInputBytes == 3 }
    #expect(opened.handle.sentBinaries.isEmpty)
    opened.sink.message(message: .binary(bytes: Data("seed".utf8)))
    #expect(await output.next() == .bytes(Array("seed".utf8)))
    opened.sink.ended(end: .closed(code: 4405, reason: "detached"))
    #expect(await states.next() == .closed(.detached(reason: "detached")))

    let (store, conn, socket, sockets) = try await openTerminal()
    defer { _ = store }
    #expect(conn.state.acceptsInput)
    conn.send([104, 105])
    try await waitFor { socket.handle.sentBinaries.contains(Data([104, 105])) }
    #expect(conn.droppedInputBytes == 0)
    conn.resize(try #require(TerminalGridSize(columns: 80, rows: 24)))
    #expect(conn.notices.isEmpty)
    let huge = try #require(TerminalGridSize(columns: 1_000_000, rows: 1_000_000))
    for _ in 0..<60 { conn.resize(huge) }
    #expect(conn.notices.count == 50 && conn.notices.last?.contains("Could not resize") == true)
    conn.dismissNotices()
    #expect(
      conn.notices.isEmpty && conn.sessionID == "conv_a" && conn.terminalID == "terminal_zsh_u-1")
    socket.sink.ended(end: .failed(failure: .offline(message: "connection lost")))
    try await waitFor {
      if case .reconnecting = conn.state { return true }
      return false
    }
    conn.foreground()
    let next = await attachSocket(sockets)
    next.sink.opened()
    try await waitFor { conn.state == .attached(readOnly: false) }
    next.sink.message(message: .binary(bytes: Data("back".utf8)))
    var sawBack = false
    for await frame in conn.output where frame == .bytes(Array("back".utf8)) {
      sawBack = true
      break
    }
    #expect(sawBack)
    next.sink.ended(end: .closed(code: 4404, reason: "gone"))
    try await waitFor {
      if case .closed(.terminalEnded) = conn.state { return true }
      return false
    }
    let (stopStore, stopConn, _, _) = try await openTerminal()
    defer { _ = stopStore }
    stopConn.stop()
    try await waitFor { stopConn.state == .closed(.stopped) }
  }
}

@MainActor
@Suite("Terminal surfaces per session", .serialized, .timeLimit(.minutes(1)))
struct TerminalStoreTests {
  init() {
    SystemSideEffects.install()
    SystemSideEffects.reset()
  }

  @Test func surfaceLifetimeFailureAndHarness() async throws {
    let conn = try await connectedStore(sockets: FakeWebSocketTransport())
    var failure: GhosttyError? = .appCreationFailed
    let store = TerminalStore(terminals: try #require(conn.terminals("conv_a"))) {
      terminal throws(GhosttyError) in
      if let failure { throw failure }
      return try TerminalSurfaceController(connection: terminal)
    }
    let ctrl: (String) -> TerminalSurfaceController? = {
      store.controller(for: $0, permissionLevel: 4, hostID: nil)
    }
    #expect(store.sessionID == "conv_a" && ctrl("t1") == nil)
    #expect(store.lastError == .appCreationFailed && store.controllers.isEmpty)
    failure = nil
    let first = try #require(ctrl("t1"))
    let second = try #require(ctrl("t2"))
    #expect(
      store.lastError == nil && ctrl("t1") === first && second !== first
        && store.controllers.count == 2)
    store.foreground()
    store.close("t1")
    #expect(store.controllers["t1"] == nil && store.controllers.count == 1)
    store.close("never opened")
    #expect(ctrl("t1") !== first && store.harnessController(permissionLevel: 4, hostID: nil) == nil)
    store.terminals.apply(terminals: [], harness: .startingUp)
    #expect(store.harnessController(permissionLevel: 4, hostID: nil) == nil)
    let harness = TerminalResource(
      id: "terminal_agent", sessionId: "conv_a", terminalName: "agent", sessionKey: "key",
      running: true, environment: nil, directAttachUrl: nil, isAgentTerminal: true,
      displayLabel: "Agent")
    store.terminals.apply(terminals: [], harness: .ready(terminal: harness))
    let surface = try #require(store.harnessController(permissionLevel: 4, hostID: nil))
    #expect(store.controllers["terminal_agent"] === surface)
    #expect(store.harnessController(permissionLevel: 4, hostID: nil) === surface)
  }
}
