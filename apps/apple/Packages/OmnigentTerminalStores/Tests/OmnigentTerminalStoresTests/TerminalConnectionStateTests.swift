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
@MainActor private func connectedStore(sockets: FakeWebSocketTransport) async throws
  -> ConnectionStore
{
  let core = try makeTestCore(
    http: localBootstrapServer().http, sockets: sockets, clock: SystemClock(),
    scheduler: TaskScheduler())
  let store = ConnectionStore(core: core)
  await store.connect(serverURL: TestJSON.localBase)
  #expect(store.isSignedIn, "phase: \(store.phase)")
  return store
}
private func attachSocket(_ sockets: FakeWebSocketTransport) async -> OpenedWebSocket {
  while true {
    let opened = await sockets.waitForOpenedSocket()
    if opened.request.url.contains("/attach") { return opened }
  }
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
    for (failure, signIn) in [
      (TerminalAttachFailure.accessDenied(detail: "owner only", readOnly: false), false),
      (.accessDenied(detail: "x", readOnly: false), true),
      (.accessDenied(detail: "x", readOnly: true), true),
      (.authenticationRequired(detail: "x"), true), (.serverError(reason: "x"), true),
      (.wrongReplica, true),
    ] {
      let got = try fail(
        .failed(failure: failure, message: "denied: owner only", requiresSignIn: signIn))
      chk(got.requiresSignIn == signIn, got.message.contains("owner only"))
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
    opened.sink.message(message: .binary(bytes: Data("seed".utf8)))
    let seed = await output.next()
    opened.sink.ended(end: .closed(code: 4405, reason: "detached"))
    let detached = await states.next()
    let (conn, socket) = try await openTerm(sockets)
    conn.send([104, 105])
    try await waitFor { socket.handle.sentBinaries.contains(Data([104, 105])) }
    conn.resize(try #require(TerminalGridSize(columns: 80, rows: 24)))
    let clean = conn.state.acceptsInput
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
      detached == .closed(.detached(reason: "detached")), clean,
      conn.terminalID == "terminal_zsh_u-1", got)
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
      ctrl("t1") == nil && store.controllers.isEmpty && store.lastError == .appCreationFailed
    failure = nil
    let (first, second) = (try #require(ctrl("t1")), try #require(ctrl("t2")))
    let cached =
      store.lastError == nil && ctrl("t1") === first && second !== first
      && store.controllers.count == 2
    store.close("t1")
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
