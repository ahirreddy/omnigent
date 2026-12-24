import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentStores

/// A loopback single-user server answering by method and path, then by path.
nonisolated final class RouteServer: Sendable {
  private let routes = Mutex<[String: [HttpResponse]]>([:])
  private let gates = Mutex<[String: RouteGate]>([:])
  private let transportFailures = Mutex<[String: TransportError]>([:])
  private let received = Mutex<[HttpRequest]>([])

  init() {
    route("/.well-known/omnigent.json", .json(ManifestFixtures.localNoAuth))
    route("/v1/info", .json(#"{"single_user":true,"accounts_enabled":false}"#))
    route("/v1/me", .json(#"{"user_id":"local"}"#))
    route("/v1/sessions", .json(#"{"object":"list","data":[],"has_more":false}"#))
  }

  func route(_ path: String, method: String? = nil, _ response: HttpResponse) {
    routes.withLock { $0[Self.key(path, method)] = [response] }
  }

  /// Answers successive requests in order, retaining the last reply.
  func route(_ path: String, method: String, replies: [HttpResponse]) {
    routes.withLock { $0[Self.key(path, method)] = replies }
  }

  /// Answers `path` with a JSON error body and `status`.
  func fail(_ path: String, method: String? = nil, status: UInt16 = 500, detail: String = "boom") {
    route(path, method: method, .json(#"{"detail":"\#(detail)"}"#, status: status))
  }

  /// Fails `path` below HTTP, as a dropped connection does.
  func dropConnection(_ path: String, method: String? = nil) {
    transportFailures.withLock {
      $0[Self.key(path, method)] = .Other(message: "connection lost")
    }
  }

  /// Holds requests to `path` until the returned gate is released.
  func hold(_ path: String, method: String? = nil) -> RouteGate {
    let gate = RouteGate()
    gates.withLock { $0[Self.key(path, method)] = gate }
    return gate
  }

  /// Every request so far whose path is `path`, or every request.
  func requests(to path: String? = nil, method: String? = nil) -> [HttpRequest] {
    received.withLock { $0 }.filter { request in
      (path == nil || URLComponents(string: request.url)?.path == path)
        && (method == nil || request.method == method)
    }
  }

  /// The JSON object a request carried.
  func body(of request: HttpRequest) throws -> [String: Any] {
    let data = try #require(request.body)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  func respond(_ request: HttpRequest) -> HttpResponse {
    let path = URLComponents(string: request.url)?.path ?? ""
    return routes.withLock { table in
      let exact = Self.key(path, request.method)
      let key = table[exact] == nil ? path : exact
      if let count = table[key]?.count, count > 1 { return table[key]?.removeFirst() }
      return table[key]?.first
    }
      ?? .json(#"{"detail":"not found"}"#, status: 404)
  }

  func answer(_ request: HttpRequest) async throws(TransportError) -> HttpResponse {
    received.withLock { $0.append(request) }
    let path = URLComponents(string: request.url)?.path ?? ""
    let exact = "\(request.method) \(path)"
    let gate = gates.withLock { $0[exact] ?? $0[path] }
    if let gate { await gate.pass() }
    let failure = transportFailures.withLock { $0[exact] ?? $0[path] }
    if let failure { throw failure }
    return respond(request)
  }

  private static func key(_ path: String, _ method: String?) -> String {
    (method.map { "\($0) " } ?? "") + path
  }
}

/// A store over `server`, not yet connected.
@MainActor
func disconnectedStore(
  _ server: RouteServer, streams: FakeEventStreamTransport = FakeEventStreamTransport(),
  sockets: FakeWebSocketTransport = FakeWebSocketTransport(),
  secureStore: InMemorySecureStore = InMemorySecureStore()
) throws -> ConnectionStore {
  let http = FakeHttpTransport { request throws(TransportError) in try await server.answer(request)
  }
  let core = try ClientCore(
    http: http, streams: streams, sockets: sockets, clock: SystemClock(),
    scheduler: TaskScheduler(), secureStore: secureStore,
    entropy: FixedEntropySource(), config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
  return ConnectionStore(core: core, uploadTransport: http)
}

/// A store signed in to `server`.
@MainActor
func connectedStore(
  _ server: RouteServer, streams: FakeEventStreamTransport = FakeEventStreamTransport(),
  sockets: FakeWebSocketTransport = FakeWebSocketTransport()
) async throws -> ConnectionStore {
  let store = try disconnectedStore(server, streams: streams, sockets: sockets)
  await store.connect(serverURL: "http://127.0.0.1:6767")
  #expect(store.isSignedIn, "phase: \(store.phase)")
  return store
}

/// Waits for an asynchronous effect a store has no completion for.
@MainActor
func eventually(
  _ description: String, sourceLocation: SourceLocation = #_sourceLocation,
  _ condition: () -> Bool
) async throws {
  let deadline = ContinuousClock.now + .seconds(10)
  while !condition() {
    guard ContinuousClock.now < deadline else {
      Issue.record("timed out waiting for \(description)", sourceLocation: sourceLocation)
      return
    }
    try await Task.sleep(for: .milliseconds(5))
  }
}

/// `client-core/fixtures`, found from this file's path.
nonisolated private let fixtureRoot = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .appending(path: "client-core/fixtures")

/// The `response` of a recorded `{request, status, response}` envelope, as JSON text.
nonisolated func recorded(_ path: String) throws -> String {
  let data = try Data(contentsOf: fixtureRoot.appending(path: path))
  let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  let response = try #require(object["response"])
  let encoded = try JSONSerialization.data(withJSONObject: response)
  return try #require(String(data: encoded, encoding: .utf8))
}

// MARK: - LiveConversationFixture

/// The recorded session the fixture's server knows.
nonisolated let liveSessionID = "facbcc05b00f4321b98b1929d217abc5"

/// Holds a POST to a session's events until the test answers it.
final class EventsGate: Sendable {
  private let answer = Mutex<CheckedContinuation<HttpResponse, Never>?>(nil)
  private let items = Mutex(#"{"object":"list","data":[],"has_more":false}"#)

  var isWaiting: Bool { answer.withLock { $0 != nil } }

  func setItems(_ json: String) { items.withLock { $0 = json } }

  func respond(_ request: HttpRequest, routes: [String: HttpResponse]) async -> HttpResponse {
    let path = URLComponents(string: request.url)?.path ?? ""
    if request.method == "POST", path == "/v1/sessions/\(liveSessionID)/events" {
      return await withCheckedContinuation { continuation in
        answer.withLock { $0 = continuation }
      }
    }
    if path == "/v1/sessions/\(liveSessionID)/items" { return .json(items.withLock { $0 }) }
    return routes[path] ?? .json(#"{"detail":"not found"}"#, status: 404)
  }

  func release(_ response: HttpResponse) {
    let waiting = answer.withLock { state in
      defer { state = nil }
      return state
    }
    waiting?.resume(returning: response)
  }
}

/// A connected store with one conversation live against an ``EventsGate``.
@MainActor
enum LiveConversationFixture {
  static func fixtureResponse(_ path: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "client-core/fixtures/\(path)")
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let data = try JSONSerialization.data(withJSONObject: try #require(object["response"]))
    return try #require(String(data: data, encoding: .utf8))
  }

  static func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
      guard ContinuousClock.now < deadline else {
        Issue.record("timed out waiting for \(what)")
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  static func connected(
    _ gate: EventsGate, streams: FakeEventStreamTransport = FakeEventStreamTransport()
  ) async throws -> (ConnectionStore, ConversationStore) {
    let routes: [String: HttpResponse] = [
      "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth),
      "/v1/info": .json(#"{"single_user":true,"accounts_enabled":false}"#),
      "/v1/me": .json(#"{"user_id":"local"}"#),
      "/v1/sessions": .json(try fixtureResponse("sessions/recorded-sessions-list.json")),
      "/v1/sessions/\(liveSessionID)": .json(
        try fixtureResponse("sessions/recorded-session-get-no-items.json")),
      "/v1/sessions/\(liveSessionID)/resources/environments/default/changes": .json(
        #"{"entries":[]}"#),
    ]
    let http = FakeHttpTransport { request throws(TransportError) in
      await gate.respond(request, routes: routes)
    }
    let core = try ClientCore(
      http: http, streams: streams, sockets: FakeWebSocketTransport(), clock: SystemClock(),
      scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
      entropy: FixedEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
    let connection = ConnectionStore(core: core)
    await connection.connect(serverURL: "http://127.0.0.1:6767")
    let conversation = try #require(connection.conversation(liveSessionID))
    // The connection's own update stream may open first.
    var opened = await streams.waitForOpen()
    while !opened.0.url.hasSuffix("/v1/sessions/\(liveSessionID)/stream") {
      opened = await streams.waitForOpen()
    }
    opened.1.response(
      status: 200, headers: [HttpHeader(name: "Content-Type", value: "text/event-stream")])
    let heartbeat = #"{"sequence_number": null, "type": "session.heartbeat", "server_time": null}"#
    opened.1.chunk(bytes: Data("event: session.heartbeat\ndata: \(heartbeat)\n\n".utf8))
    try await waitUntil("the session to accept messages") { conversation.isHydrated }
    return (connection, conversation)
  }
}

// MARK: - ComposerTestSupport

/// A Codex session offering two models, both with two efforts.
let codexFields = #"""
  "harness":"codex-native","agent_id":"clone","labels":{"omnigent.wrapper":"codex-native-ui"},
  "reasoning_effort":"high","model_override":"sample-balanced","host_id":"demo-host",
  "host_online":true,"runner_online":true,"model_options":[
  {"id":"sample-balanced","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"high"},{"reasoningEffort":"low"}]},
  {"id":"sample-fast","supportedReasoningEfforts":[{"reasoningEffort":"high"},{"reasoningEffort":"low"}]}]
  """#

/// The snapshot of a session, with `fields`.
func snapshot(_ fields: String) -> HttpResponse {
  .json(#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,\#(fields)}"#)
}

/// A Claude session in approval mode `mode`.
func claudeFields(_ mode: String) -> String {
  #"""
  "harness":"claude-native","agent_id":"claude","host_id":"demo-host","host_online":true,
  "runner_online":true,"labels":{"omnigent.wrapper":"claude-code-native-ui",
  "omnigent.claude_native.permission_mode":"\#(mode)"}
  """#
}

/// A session the composer can send to: writable, and its live stream hydrated.
@MainActor
struct LiveComposer {
  let server: RouteServer
  let store: ConnectionStore
  let conversation: ConversationStore
  /// The session's live stream, to send it events.
  let stream: ByteSink
  var composer: ComposerStore { conversation.composer }

  // `fields` are JSON fields added to the session's snapshot, `""` for none.
  init(
    server: RouteServer = RouteServer(), fields: String = "",
    streams: FakeEventStreamTransport = FakeEventStreamTransport()
  ) async throws {
    self.server = server
    let extra = fields.isEmpty ? "" : ",\(fields)"
    server.route(
      "/v1/sessions/conv_a", method: "GET",
      .json(#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4\#(extra)}"#))
    server.route("/v1/sessions/conv_a/items", .json(#"{"data":[],"has_more":false}"#))
    store = try await connectedStore(server, streams: streams)
    conversation = try #require(store.conversation("conv_a"))
    let opened = await streams.waitForOpenedStream()
    stream = opened.sink
    opened.sink.response(
      status: 200, headers: [HttpHeader(name: "Content-Type", value: "text/event-stream")])
    // The first frame on the stream makes the core read the session's history.
    let heartbeat = #"event: session.heartbeat\#ndata: {"type":"session.heartbeat"}\#n\#n"#
    opened.sink.chunk(bytes: Data(heartbeat.utf8))
    let conversation = self.conversation
    try await eventually("the session to hydrate") { conversation.isHydrated }
  }

  /// Waits out the rereads a write triggers: one that crosses a settings read would look like
  /// the settings changing elsewhere.
  func settle() async throws {
    var last = -1
    var stable = 0
    while stable < 3 {
      try await Task.sleep(for: .milliseconds(15))
      stable = store.eventsApplied == last ? stable + 1 : 0
      last = store.eventsApplied
    }
  }

  /// Answers message posts as accepted from now on.
  func acceptMessages() {
    server.route("/v1/sessions/conv_a/events", method: "POST", .json(#"{"queued":true}"#))
  }

  /// Refuses message posts because the session's host is offline.
  func hostIsOffline() {
    server.route(
      "/v1/sessions/conv_a/events", method: "POST",
      .json(#"{"error":{"code":"host_offline","message":"The host is offline."}}"#, status: 503))
  }

  /// Stages a file in the draft and uploads it, so a send or the queue can take it.
  func attachUploadedFile() async throws {
    server.route(
      "/v1/sessions/conv_a/resources/files", method: "POST",
      .json(#"{"id":"file_1","session_id":"conv_a"}"#, status: 201))
    composer.addAttachment(filename: "a.txt", mediaType: "text/plain", data: Data("hi".utf8))
    let item = try #require(composer.attachments.items.first)
    await composer.upload(item.id)
  }

  /// Every message text posted so far, in order.
  var postedTexts: [String] {
    server.requests(to: "/v1/sessions/conv_a/events", method: "POST").compactMap { request in
      guard let body = try? server.body(of: request), let data = body["data"] as? [String: Any],
        let content = data["content"] as? [[String: Any]]
      else { return nil }
      return content.compactMap { $0["text"] as? String }.joined()
    }
  }
}
