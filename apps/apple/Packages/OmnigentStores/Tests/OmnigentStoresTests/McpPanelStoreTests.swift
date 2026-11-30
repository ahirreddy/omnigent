import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@MainActor
private func connectedPanel(_ server: RouteServer) async throws -> McpPanelStore {
  server.route(
    "/v1/sessions/conv_a/live-mcp-servers",
    .json(#"{"live":true,"servers":[{"name":"docs","status":"failed","error":"exit 1"}]}"#))
  let connection = try await connectedStore(server)
  let store = try McpPanelStore(sessionID: "conv_a", core: #require(connection.core))
  var session = McpPanelStore.Session()
  session.harness = "claude-sdk"
  store.updateSession(session)
  return store
}

@MainActor
@Suite("The /mcp panel's store", .timeLimit(.minutes(1)))
struct McpPanelStoreTests {
  @Test func changingHostDiscardsPreviousRowsActionsAndSignInFailures() async throws {
    let server = RouteServer()
    let store = try await connectedPanel(server)
    await store.watch()
    #expect(store.panel?.rows.first?.name == "docs")
    await store.signIn { false }
    #expect(store.signInFailed)
    let original = store.scopeID
    let gate = server.hold("/v1/sessions/conv_a/live-mcp-servers")
    let prior = Task { await store.watch() }
    try await eventually("old inventory read") { gate.arrivals == 1 }
    var next = McpPanelStore.Session()
    next.harness = "codex-native"
    next.hostID = "host_b"
    store.updateSession(next)
    #expect(store.scopeID != original && store.panel == nil && !store.signInFailed)
    await store.watch()
    gate.release()
    await prior.value
    #expect(store.panel?.rows.isEmpty == true)
    #expect(store.panel?.status?.contains("host") == true)
    let current = store.scopeID
    store.updateSession(next)
    #expect(store.scopeID == current, "unrelated session updates do not restart the panel")
    await store.signIn {
      var moved = next
      moved.hostID = "host_c"
      store.updateSession(moved)
      return false
    }
    #expect(!store.signInFailed && store.panel == nil)
  }

  @Test func aSettledPanelIsReadOnceAndAReconnectSaysWhyItFailed() async throws {
    let server = RouteServer()
    server.route(
      "/v1/sessions/conv_a/live-mcp-servers/reconnect", method: "POST",
      replies: [
        .json(#"{"live":true,"servers":[],"reconnect_error":"token expired"}"#),
        .json(#"{"error":{"message":"This session's agent isn't running yet."}}"#, status: 409),
      ])
    let store = try await connectedPanel(server)

    await store.watch()
    #expect(store.panel?.rows.map(\.name) == ["docs"])
    #expect(store.panel?.rows.first?.live?.error == "exit 1")

    await store.reconnect("docs")
    #expect(store.reconnectFailure?.message == "token expired")
    #expect(store.reconnecting == nil)
    await store.reconnect("docs")
    #expect(store.reconnectFailure?.message.contains("running yet") == true)
  }
}
