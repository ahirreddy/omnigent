import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTerminalUI
import OmnigentTestSupport
import OmnigentViewTesting
import Testing

@testable import OmnigentStores
@testable import OmnigentTerminalStores

private typealias Conn = CoreTerminalConnection
private typealias TState = TerminalConnectionState
private func chk(_ flags: Bool..., sourceLocation: SourceLocation = #_sourceLocation) {
  for flag in flags { #expect(flag, sourceLocation: sourceLocation) }
}
@MainActor private func connectedStore(sockets: FakeWebSocketTransport) async throws
  -> ConnectionStore
{
  let core = try ClientCore(
    http: FakeHttpTransport(routes: [
      "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth),
      "/v1/info": .json(#"{"single_user":true,"accounts_enabled":false}"#),
      "/v1/me": .json(#"{"user_id":"local"}"#),
      "/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
    ]), streams: FakeEventStreamTransport(), sockets: sockets, clock: SystemClock(),
    scheduler: TaskScheduler(), secureStore: InMemorySecureStore(), entropy: FixedEntropySource(),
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
  let end = ContinuousClock.now + .seconds(10)
  while !cond(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
  #expect(cond())
}
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalConnectionStateTests {
  @Test func stateMappingAndErrors() throws {
    let reason = CoreError.InvalidState(message: "dropped")
    let (map, cls) = (Conn.state, TState.closed)
    let (src, rec) = (TerminalAttachState.closed, TState.reconnecting)
    let mapped: [(TerminalAttachState, TState)] = [
      (.idle, .idle), (.connecting, .connecting),
      (.attached(readOnly: true), .attached(readOnly: true)), (.stopped, cls(.stopped)),
      (src(.terminalEnded(reason: "exit")), cls(.terminalEnded(reason: "exit"))),
      (src(.detached(reason: "d")), cls(.detached(reason: "d"))),
      (src(.serverClosed(code: 4500, reason: "s")), cls(.serverClosed(code: 4500, reason: "s"))),
      (.reconnecting(reason: reason, failures: 3, delayMs: 250), rec(3, 250, "dropped")),
      (
        .reconnecting(reason: reason, failures: .max, delayMs: .max),
        rec(Int(UInt32.max), Int.max, "dropped")
      ),
    ]
    func fail(_ raw: TerminalAttachState) throws -> TerminalFailure {
      try #require({ if case .failed(let val) = map(raw) { val } else { nil } }())
    }
    let bud = try fail(
      .failed(
        failure: .reconnectBudgetExhausted(last: reason, attempts: 15),
        message: "socket disconnected", requiresSignIn: false))
    let guidance =
      "Can’t reconnect to this terminal. Check the connection to the session’s host and try again."
    chk(mapped.allSatisfy { map($0.0) == $0.1 }, bud.message == guidance)
    for (failure, signIn, offersRO) in [
      (TerminalAttachFailure.accessDenied(detail: "owner only", readOnly: false), false, true),
      (.accessDenied(detail: "x", readOnly: false), true, true),
      (.accessDenied(detail: "x", readOnly: true), true, false),
      (.authenticationRequired(detail: "x"), true, false), (.serverError(reason: "x"), true, false),
      (.wrongReplica, true, false),
    ] {
      let got = try fail(
        .failed(failure: failure, message: "denied: owner only", requiresSignIn: signIn))
      chk(
        got.readOnlyMayWork == offersRO, got.requiresSignIn == signIn,
        got.message.contains("owner only"))
    }
  }
  @Test func readOnlyWritableResizeReconnectAndCloses() async throws {
    var stores: [ConnectionStore] = []
    defer { _ = stores }
    func makeConn(_ sockets: FakeWebSocketTransport, perm: Int64 = 4) async throws -> Conn {
      let store = try await connectedStore(sockets: sockets)
      stores.append(store)
      return Conn(
        attach: try #require(store.terminals("conv_a")).attach(
          terminalID: "terminal_zsh_u-1", permissionLevel: perm, hostID: nil))
    }
    func openTerm(_ sockets: FakeWebSocketTransport) async throws -> (Conn, OpenedWebSocket) {
      let conn = try await makeConn(sockets)
      #expect(conn.state == .idle)
      conn.start()
      let sock = await attachSocket(sockets)
      sock.sink.opened()
      try await waitFor { conn.state == .attached(readOnly: false) }
      return (conn, sock)
    }
    let (roSockets, sockets) = (FakeWebSocketTransport(), FakeWebSocketTransport())
    let roConn = try await makeConn(roSockets, perm: 2)
    var (states, output) = (roConn.states.makeAsyncIterator(), roConn.output.makeAsyncIterator())
    let idleRO = await states.next() == .idle
    roConn.start()
    let (connRO, opened) = await (states.next() == .connecting, attachSocket(roSockets))
    opened.sink.opened()
    let attached = await states.next()
    roConn.send([1, 2, 3])
    try await waitFor { roConn.droppedInputBytes == 3 }
    opened.sink.message(message: .binary(bytes: Data("seed".utf8)))
    let seed = await output.next()
    opened.sink.ended(end: .closed(code: 4405, reason: "detached"))
    let detached = await states.next()
    let (conn, socket) = try await openTerm(sockets)
    conn.send([104, 105])
    try await waitFor { socket.handle.sentBinaries.contains(Data([104, 105])) }
    conn.resize(try #require(TerminalGridSize(columns: 80, rows: 24)))
    let clean = conn.state.acceptsInput && conn.droppedInputBytes == 0 && conn.notices.isEmpty
    let huge = try #require(TerminalGridSize(columns: 1_000_000, rows: 1_000_000))
    for _ in 0..<60 { conn.resize(huge) }
    let capped = conn.notices.count == 50 && conn.notices.last?.contains("Could not resize") == true
    conn.dismissNotices()
    let dismissed = conn.notices.isEmpty
    socket.sink.ended(end: .failed(failure: .offline(message: "connection lost")))
    try await waitFor { if case .reconnecting = conn.state { true } else { false } }
    conn.foreground()
    let next = await attachSocket(sockets)
    next.sink.opened()
    try await waitFor { conn.state == .attached(readOnly: false) }
    next.sink.message(message: .binary(bytes: Data("back".utf8)))
    var got = false
    for await item in conn.output where item == .bytes(Array("back".utf8)) {
      got = true
      break
    }
    next.sink.ended(end: .closed(code: 4404, reason: "gone"))
    try await waitFor { if case .closed(.terminalEnded) = conn.state { true } else { false } }
    let (stopConn, _) = try await openTerm(FakeWebSocketTransport())
    stopConn.stop()
    try await waitFor { stopConn.state == .closed(.stopped) }
    chk(
      idleRO, connRO, opened.request.url.contains("read_only=true"),
      attached == .attached(readOnly: true), !roConn.state.acceptsInput,
      opened.handle.sentBinaries.isEmpty, seed == .bytes(Array("seed".utf8)),
      detached == .closed(.detached(reason: "detached")), clean, capped, dismissed,
      conn.sessionID == "conv_a", conn.terminalID == "terminal_zsh_u-1", got)
  }
  @Test func surfaceLifetimeFailureAndHarness() async throws {
    _ = (SystemSideEffects.install(), SystemSideEffects.reset())
    let conn = try await connectedStore(sockets: FakeWebSocketTransport())
    var failure: GhosttyError? = .appCreationFailed
    let store = TerminalStore(terminals: try #require(conn.terminals("conv_a"))) {
      term throws(GhosttyError) in
      if let failure { throw failure }
      return try TerminalSurfaceController(connection: term)
    }
    let ctrl = { store.controller(for: $0, permissionLevel: 4, hostID: nil) }
    let hCtl = { store.harnessController(permissionLevel: 4, hostID: nil) }
    let initFail =
      store.sessionID == "conv_a" && ctrl("t1") == nil && store.controllers.isEmpty
      && store.lastError == .appCreationFailed
    failure = nil
    let (first, second) = (try #require(ctrl("t1")), try #require(ctrl("t2")))
    let cached =
      store.lastError == nil && ctrl("t1") === first && second !== first
      && store.controllers.count == 2
    _ = (store.foreground(), store.close("t1"))
    let closed = store.controllers["t1"] == nil && store.controllers.count == 1
    store.close("never opened")
    let reopened = ctrl("t1") !== first && hCtl() == nil
    store.terminals.apply(terminals: [], harness: .startingUp)
    let startingNil = hCtl() == nil
    let harness = TerminalResource(
      id: "terminal_agent", sessionId: "conv_a", terminalName: "agent", sessionKey: "key",
      running: true, environment: nil, directAttachUrl: nil, isAgentTerminal: true,
      displayLabel: "Agent")
    store.terminals.apply(terminals: [], harness: .ready(terminal: harness))
    let surface = try #require(hCtl())
    chk(
      initFail, cached, closed, reopened, startingNil,
      store.controllers["terminal_agent"] === surface, hCtl() === surface)
  }
}
