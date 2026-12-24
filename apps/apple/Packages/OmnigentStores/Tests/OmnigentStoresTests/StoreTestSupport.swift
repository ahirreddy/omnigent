import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentStores

nonisolated let defaultServerURL = "http://127.0.0.1:6767"
nonisolated let sessionPath = "/v1/sessions/conv_a"
nonisolated let eventsPath = "/v1/sessions/conv_a/events"

nonisolated final class RouteServer: Sendable {
  private let routes = Mutex<[String: @Sendable (HttpRequest) -> HttpResponse]>([:])
  private let gates = Mutex<[String: RouteGate]>([:])
  private let failures = Mutex<[String: TransportError]>([:])
  private let received = Mutex<[HttpRequest]>([])
  init() {
    route("/.well-known/omnigent.json", .json(ManifestFixtures.localNoAuth))
    route("/v1/info", .json(#"{"single_user":true,"accounts_enabled":false}"#))
    route("/v1/me", .json(#"{"user_id":"local"}"#))
    route("/v1/sessions", .json(#"{"object":"list","data":[],"has_more":false}"#))
  }
  func route(
    _ path: String, method: String? = nil,
    handle: @escaping @Sendable (HttpRequest) -> HttpResponse
  ) { routes.withLock { $0[Self.key(path, method)] = handle } }
  func route(_ path: String, method: String? = nil, _ response: HttpResponse) {
    route(path, method: method) { _ in response }
  }
  func route(_ path: String, method: String, replies: [HttpResponse]) {
    let box = Mutex(replies)
    route(path, method: method) { _ in box.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } }
  }
  func fail(_ path: String, method: String? = nil, status: UInt16 = 500, detail: String = "boom") {
    route(path, method: method, .json(#"{"detail":"\#(detail)"}"#, status: status))
  }
  func dropConnection(_ path: String, method: String? = nil) {
    failures.withLock { $0[Self.key(path, method)] = .Other(message: "connection lost") }
  }
  func hold(_ path: String, method: String? = nil) -> RouteGate {
    let gate = RouteGate()
    gates.withLock { $0[Self.key(path, method)] = gate }
    return gate
  }
  func requests(to path: String? = nil, method: String? = nil) -> [HttpRequest] {
    received.withLock { $0 }.filter { req in
      let okPath = path == nil || URLComponents(string: req.url)?.path == path
      return okPath && (method == nil || req.method == method)
    }
  }
  func body(of request: HttpRequest) throws -> [String: Any] {
    let data = try #require(request.body)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }
  func answer(_ request: HttpRequest) async throws(TransportError) -> HttpResponse {
    received.withLock { $0.append(request) }
    let path = URLComponents(string: request.url)?.path ?? ""
    let exact = "\(request.method) \(path)"
    if let gate = gates.withLock({ $0[exact] ?? $0[path] }) { await gate.pass() }
    if let failure = failures.withLock({ $0[exact] ?? $0[path] }) { throw failure }
    let handler = routes.withLock { $0[exact] ?? $0[path] }
    return handler?(request) ?? .json(#"{"detail":"not found"}"#, status: 404)
  }
  private static func key(_ path: String, _ method: String?) -> String {
    (method.map { "\($0) " } ?? "") + path
  }
}

@MainActor
func makeCore(
  http: FakeHttpTransport, streams: FakeEventStreamTransport = FakeEventStreamTransport(),
  sockets: FakeWebSocketTransport = FakeWebSocketTransport(),
  databricks: DatabricksOAuthSettings? = nil, cache: URL? = nil
) throws -> ClientCore {
  let cfg = HostConfig(
    urlPolicy: .development, oidcRedirect: .none, databricks: databricks,
    cacheDirectory: cache?.path(percentEncoded: false))
  return try ClientCore(
    http: http, streams: streams, sockets: sockets, clock: SystemClock(),
    scheduler: TaskScheduler(), secureStore: InMemorySecureStore(), entropy: FixedEntropySource(),
    config: cfg)
}
@MainActor
func disconnectedStore(
  _ server: RouteServer, streams: FakeEventStreamTransport = FakeEventStreamTransport(),
  sockets: FakeWebSocketTransport = FakeWebSocketTransport(), cache: URL? = nil
) throws -> ConnectionStore {
  let http = FakeHttpTransport { req throws(TransportError) in try await server.answer(req) }
  let core = try makeCore(http: http, streams: streams, sockets: sockets, cache: cache)
  return ConnectionStore(core: core, uploadTransport: http)
}
@MainActor
func connectedStore(
  _ server: RouteServer, streams: FakeEventStreamTransport = FakeEventStreamTransport()
) async throws -> ConnectionStore {
  let store = try disconnectedStore(server, streams: streams)
  await store.connect(serverURL: defaultServerURL)
  #expect(store.isSignedIn, "phase: \(store.phase)")
  return store
}
@MainActor
func eventually(
  _ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ cond: () -> Bool
) async throws {
  let deadline = ContinuousClock.now + .seconds(10)
  while !cond() {
    guard ContinuousClock.now < deadline else {
      Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
      return
    }
    try await Task.sleep(for: .milliseconds(5))
  }
}
@MainActor
@discardableResult
func whileHeld<T: Sendable>(
  _ server: RouteServer, path: String = sessionPath, method: String = "PATCH",
  action: @escaping () async -> T, during: () async throws -> Void
) async throws -> T {
  let gate = server.hold(path, method: method)
  let task = Task { await action() }
  try await eventually(method) { gate.arrivals > 0 }
  try await during()
  gate.release()
  return await task.value
}
@MainActor
func demoSession() async throws -> (ConnectionStore, String, ConversationStore) {
  let store = try await PreviewData.connectedDemoStore()
  try await eventually("demo list") { !store.sessionList.sessionsByID.isEmpty }
  let id = try #require(store.sessionList.sessionsByID.keys.min())
  let conv = try #require(store.conversation(id))
  try await eventually("demo session") { conv.isHydrated && !conv.rows.isEmpty }
  return (store, id, conv)
}
func withDefaults(_ body: (UserDefaults) async throws -> Void) async throws {
  let suite = "OmnigentTest-\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  try await body(defaults)
}
nonisolated private let fixtureRoot = (0..<7).reduce(URL(fileURLWithPath: #filePath)) { url, _ in
  url.deletingLastPathComponent()
}.appending(path: "client-core/fixtures")
nonisolated func recorded(_ path: String) throws -> String {
  let data = try Data(contentsOf: fixtureRoot.appending(path: path))
  let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  let encoded = try JSONSerialization.data(withJSONObject: try #require(obj["response"]))
  return try #require(String(data: encoded, encoding: .utf8))
}
nonisolated func sseEvent(_ name: String, _ json: String) -> Data {
  Data("event: \(name)\ndata: \(json)\n\n".utf8)
}
func hydrate(_ sink: ByteSink) {
  let hdrs = [HttpHeader(name: "Content-Type", value: "text/event-stream")]
  sink.response(status: 200, headers: hdrs)
  sink.chunk(bytes: sseEvent("session.heartbeat", #"{"type":"session.heartbeat"}"#))
}
func makeTempDir(_ prefix: String = "omnigent-test") -> URL {
  FileManager.default.temporaryDirectory.appending(
    path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
}
nonisolated func transcriptRow(
  _ id: String, role: RowRole = .assistant, text: String = "", activityOnly: Bool = false,
  interrupted: Bool = false
) -> Row {
  Row(
    id: id, role: role, text: text, isStreaming: false, activity: nil, attachments: [],
    callId: nil, responseId: nil, interrupted: interrupted, author: nil, agent: nil,
    createdAt: nil, isEphemeral: false, isActivityOnly: activityOnly)
}
func sessionHeader(
  _ id: String = "conv_a", status: TurnStatus = .idle, placeholder: Bool = false
) -> SessionHeader {
  SessionHeader(
    id: id, title: id, status: status, readOnly: false, archived: false, permissionLevel: 4,
    failureMessage: nil, settings: nil, isPlaceholder: placeholder)
}
func makeConfig(
  agentID: String? = nil, harness: String? = nil, wrapper: String? = nil, host: String? = nil,
  online: Bool = false, approvalMode: String? = nil
) -> SessionConfiguration {
  SessionConfiguration(
    agentId: agentID, harness: harness, wrapper: wrapper, modelOverride: nil, baseModel: nil,
    effort: nil, modelReported: agentID != nil ? true : nil,
    effortReported: agentID != nil ? true : nil, models: [], hostId: host,
    hostOnline: online ? true : nil, runnerOnline: online ? true : nil,
    runnerBound: online ? true : nil, hostResumable: nil, parentId: nil, routingMode: nil,
    approvalMode: approvalMode)
}
func makeSummary(
  _ id: String, _ updatedAt: Int64 = 0, title: String? = nil, status: SessionListStatus = .idle,
  requests: UInt32 = 0, pinned: Bool = false, readOnly: Bool = false, archived: Bool = false,
  workspace: String = "", failure: String? = nil, configuration: SessionConfiguration? = nil
) -> SessionSummary {
  SessionSummary(
    id: id, title: title ?? id, preview: "", status: requests > 0 ? .needsResponse : status,
    pendingRequests: requests, isReadOnly: readOnly, updatedAt: updatedAt, workspace: workspace,
    agentName: "", isPinned: pinned, isArchived: archived, permissionLevel: readOnly ? 1 : 4,
    failureMessage: failure, canRename: true, canPin: true, canArchive: true,
    configuration: configuration)
}
let codexFields =
  #""harness":"codex-native","agent_id":"clone","labels":{"omnigent.wrapper":"codex-native-ui"},"#
  + #""reasoning_effort":"high","model_override":"sample-balanced","host_id":"demo-host","#
  + #""host_online":true,"runner_online":true,"model_options":["#
  + #"{"id":"sample-balanced","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"high"},{"reasoningEffort":"low"}]},"#
  + #"{"id":"sample-fast","supportedReasoningEfforts":[{"reasoningEffort":"high"},{"reasoningEffort":"low"}]}]"#
func snapshot(_ fields: String) -> HttpResponse {
  .json(#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,\#(fields)}"#)
}
func claudeFields(_ mode: String) -> String {
  #""harness":"claude-native","agent_id":"claude","host_id":"demo-host","host_online":true,"#
    + #""runner_online":true,"labels":{"omnigent.wrapper":"claude-code-native-ui","#
    + #""omnigent.claude_native.permission_mode":"\#(mode)"}"#
}
func offerHarnesses(_ server: RouteServer) {
  let host =
    #"{"host_id":"demo-host","name":"Host","status":"online","configured_harnesses":{"claude-native":true}}"#
  let agent = #"{"id":"target","name":"Claude","harness":"claude-native","builtin":true}"#
  server.route("/v1/hosts", .json(#"{"hosts":[\#(host)]}"#))
  server.route("/v1/agents", .json(#"{"data":[\#(agent)],"has_more":false}"#))
}

@MainActor
struct LiveComposer {
  let server: RouteServer
  let store: ConnectionStore
  let conversation: ConversationStore
  let stream: ByteSink
  var composer: ComposerStore { conversation.composer }
  init(
    server: RouteServer = RouteServer(), fields: String = "",
    streams: FakeEventStreamTransport = FakeEventStreamTransport()
  ) async throws {
    self.server = server
    let extra = fields.isEmpty ? "" : ",\(fields)"
    let snap = #"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4\#(extra)}"#
    server.route(sessionPath, method: "GET", .json(snap))
    server.route("\(sessionPath)/items", .json(#"{"data":[],"has_more":false}"#))
    store = try await connectedStore(server, streams: streams)
    conversation = try #require(store.conversation("conv_a"))
    let opened = await streams.waitForOpenedStream()
    stream = opened.sink
    hydrate(opened.sink)
    let conv = conversation
    try await eventually("hydrate") { conv.isHydrated }
  }
  func settle() async throws {
    var last = -1
    var stable = 0
    while stable < 3 {
      try await Task.sleep(for: .milliseconds(15))
      stable = store.eventsApplied == last ? stable + 1 : 0
      last = store.eventsApplied
    }
  }
  func acceptMessages() { server.route(eventsPath, method: "POST", .json(#"{"queued":true}"#)) }
  func holdPost() -> RouteGate { server.hold(eventsPath, method: "POST") }
  func dropPost() { server.dropConnection(eventsPath, method: "POST") }
  func failPost(_ status: UInt16 = 400, detail: String = "no") {
    server.fail(eventsPath, method: "POST", status: status, detail: detail)
  }
  func hostIsOffline() {
    let err = #"{"error":{"code":"host_offline","message":"The host is offline."}}"#
    server.route(eventsPath, method: "POST", .json(err, status: 503))
  }
  func whileSending(_ text: String? = nil, during: () async throws -> Void) async throws {
    let comp = composer
    if let text { comp.text = text }
    try await whileHeld(server, path: eventsPath, method: "POST") {
      _ = await comp.send()
    } during: {
      try await during()
    }
  }
  func attachUploadedFile() async throws {
    let reply = HttpResponse.json(#"{"id":"file_1","session_id":"conv_a"}"#, status: 201)
    server.route("\(sessionPath)/resources/files", method: "POST", reply)
    composer.addAttachment(filename: "a.txt", mediaType: "text/plain", data: Data("hi".utf8))
    await composer.upload(try #require(composer.attachments.items.first).id)
  }
  func postBodies() throws -> [[String: Any]] {
    try server.requests(to: eventsPath, method: "POST").map { try server.body(of: $0) }
  }
  var postedTexts: [String] {
    server.requests(to: eventsPath, method: "POST").compactMap { req in
      guard let body = try? server.body(of: req), let data = body["data"] as? [String: Any],
        let content = data["content"] as? [[String: Any]]
      else { return nil }
      return content.compactMap { $0["text"] as? String }.joined()
    }
  }
}
