public import Foundation
public import OmnigentCoreFFI
@_exported public import OmnigentTestPrimitives
import Synchronization

/// The repository root, derived from this source file's location under `apps/apple/Packages/`.
public let repoRoot: URL = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in
  url.deletingLastPathComponent()
}
/// Builds a `ClientCore` wired to test doubles by default; override any host trait as needed.
public func makeTestCore(
  http: any HttpTransport,
  streams: any EventStreamTransport = FakeEventStreamTransport(),
  sockets: any WebSocketTransport = FakeWebSocketTransport(),
  clock: any Clock = TestClock(),
  scheduler: any Scheduler = TestScheduler(),
  secureStore: any SecureStore = InMemorySecureStore(),
  entropy: any EntropySource = FixedEntropySource(),
  config: HostConfig = HostConfig(urlPolicy: .development, oidcRedirect: .none)
) throws -> ClientCore {
  try ClientCore(
    http: http, streams: streams, sockets: sockets, clock: clock, scheduler: scheduler,
    secureStore: secureStore, entropy: entropy, config: config)
}
/// Creates a ``ScriptedServer`` preconfigured with local unauthenticated bootstrap routes.
public func localBootstrapServer(
  info: String? = nil, extra: [String: HttpResponse] = [:]
) -> ScriptedServer {
  let server = ScriptedServer()
  if let info { server.json("/v1/info", info) }
  server.routes(extra)
  return server
}
/// Shared JSON fixtures and builders for store and app tests.
public enum TestJSON {
  /// Default local test server base URL.
  public static let localBase = "http://127.0.0.1:6767"
  /// Default JSON response bodies for a local unauthenticated server bootstrap.
  public static let localBootstrapBodies: [String: String] = [
    "/.well-known/omnigent.json": ManifestFixtures.localNoAuth,
    "/v1/info": #"{"single_user":true,"accounts_enabled":false}"#,
    "/v1/me": #"{"user_id":"local"}"#,
    "/v1/sessions": #"{"object":"list","data":[],"has_more":false}"#,
  ]
  /// Encodes a list response JSON envelope.
  public static func list(_ items: [String], extra: String = "") -> HttpResponse {
    .json(#"{"object":"list","data":[\#(items.joined(separator: ","))],"has_more":false\#(extra)}"#)
  }
  /// Encodes a minimal session JSON object.
  public static func session(_ id: String = "conv_a", _ extra: String = "") -> String {
    #"{"id":"\#(id)","status":"idle","created_at":1,"permission_level":4\#(extra.isEmpty ? "" : ",\(extra)")}"#
  }
  /// Encodes one SSE event frame.
  public static func sse(_ name: String, _ json: String) -> Data {
    Data("event: \(name)\ndata: \(json)\n\n".utf8)
  }
}
/// Mutable scripted HTTP server built on ``FakeHttpTransport`` and ``RouteGate``.
public final class ScriptedServer: Sendable {
  private struct Store: Sendable {
    var routes: [String: @Sendable (HttpRequest) -> HttpResponse] = [:]
    var gates: [String: RouteGate] = [:]
    var fails: [String: TransportError] = [:]
  }
  private final class StoreBox: Sendable {
    private let lock = Mutex(Store())
    func with<Out: Sendable>(_ body: (inout Store) throws -> Out) rethrows -> Out {
      try lock.withLock { try body(&$0) }
    }
  }
  private let store = StoreBox()
  /// The backing transport recording all requests.
  public let http: FakeHttpTransport
  /// Creates a server preconfigured with local single-user discovery and empty session list.
  public init() {
    let store = store
    http = FakeHttpTransport { req throws(TransportError) in
      let path = URLComponents(string: req.url)?.path ?? ""
      let key = "\(req.method) \(path)"
      let (gate, err, handler) = store.with {
        (
          $0.gates[key] ?? $0.gates[path], $0.fails[key] ?? $0.fails[path],
          $0.routes[key] ?? $0.routes[path]
        )
      }
      if let gate { await gate.pass() }
      if let err { throw err }
      return handler?(req) ?? .json(#"{"detail":"not found"}"#, status: 404)
    }
    routes(TestJSON.localBootstrapBodies.mapValues { .json($0) })
  }
  private func key(_ path: String, _ verb: String?) -> String {
    verb.map { "\($0) \(path)" } ?? path
  }
  /// Registers a dynamic handler for `path`.
  public func route(
    _ path: String, _ verb: String? = nil, handle: @escaping @Sendable (HttpRequest) -> HttpResponse
  ) { store.with { $0.routes[key(path, verb)] = handle } }
  /// Registers a fixed response for `path`.
  public func route(_ path: String, method: String? = nil, _ res: HttpResponse) {
    route(path, method) { _ in res }
  }
  /// Registers multiple fixed responses.
  public func routes(_ map: [String: HttpResponse]) { for (path, res) in map { route(path, res) } }
  /// Registers a JSON response string.
  public func json(_ path: String, method: String? = nil, _ raw: String, _ status: UInt16 = 200) {
    route(path, method: method, .json(raw, status: status))
  }
  /// Registers a GET response.
  public func get(_ path: String, _ res: HttpResponse) { route(path, method: "GET", res) }
  /// Registers a POST response.
  public func post(_ path: String, _ res: HttpResponse) { route(path, method: "POST", res) }
  /// Registers a POST JSON response.
  public func post(_ path: String, _ raw: String = "{}", _ status: UInt16 = 200) {
    json(path, method: "POST", raw, status)
  }
  /// Registers a PATCH response.
  public func patch(_ path: String, _ res: HttpResponse) { route(path, method: "PATCH", res) }
  /// Registers a PATCH JSON response.
  public func patch(_ path: String, _ raw: String = "{}", _ status: UInt16 = 200) {
    json(path, method: "PATCH", raw, status)
  }
  /// Registers a DELETE JSON response.
  public func del(_ path: String, _ raw: String = "{}", _ status: UInt16 = 200) {
    json(path, method: "DELETE", raw, status)
  }
  /// Registers JSON routes using `"METHOD /path"` or `"/path"` keys.
  public func routeAll(_ map: [String: String], method: String? = nil) {
    for (spec, raw) in map {
      let parts = method == nil ? spec.split(separator: " ", maxSplits: 1) : []
      if parts.count == 2 {
        json(String(parts[1]), method: String(parts[0]), raw)
      } else {
        json(spec, method: method, raw)
      }
    }
  }
  /// Registers a list JSON response for `path`.
  public func list(_ path: String, _ items: [String], extra: String = "") {
    route(path, TestJSON.list(items, extra: extra))
  }
  /// Registers an error JSON response.
  public func fail(
    _ path: String, method: String? = nil, status: UInt16 = 500, detail: String = "boom"
  ) { json(path, method: method, #"{"detail":"\#(detail)"}"#, status) }
  /// Makes matching requests throw a transport error.
  public func drop(_ path: String, method: String? = nil) {
    store.with { $0.fails[key(path, method)] = .Other(message: "connection lost") }
  }
  /// Installs and returns a ``RouteGate`` holding matching requests.
  public func hold(_ path: String, method: String? = nil) -> RouteGate {
    let gate = RouteGate()
    store.with { $0.gates[key(path, method)] = gate }
    return gate
  }
  /// Returns recorded requests matching optional `path` and HTTP `verb`.
  public func reqs(_ path: String? = nil, _ verb: String? = nil) -> [HttpRequest] {
    http.requests.filter {
      (path == nil || URLComponents(string: $0.url)?.path == path)
        && (verb == nil || $0.method == verb)
    }
  }
  /// Number of recorded requests matching `path` and `verb`.
  public func hits(_ path: String? = nil, _ verb: String? = nil) -> Int { reqs(path, verb).count }
  /// Whether any recorded request matches `verb` and `path`.
  public func has(_ verb: String, _ path: String) -> Bool { hits(path, verb) > 0 }
  /// Parses a request's JSON object body.
  public func body(_ req: HttpRequest) throws -> [String: Any] {
    guard let data = req.body,
      let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw TestServerError.sendFailed("missing JSON object body") }
    return obj
  }
  /// Parses JSON object bodies for all matching requests.
  public func bodies(_ verb: String, _ path: String) throws -> [[String: Any]] {
    try reqs(path, verb).map(body)
  }
  /// Parses the last matching request's JSON object body.
  public func lastBody(_ verb: String, _ path: String) throws -> [String: Any] {
    guard let last = reqs(path, verb).last else {
      throw TestServerError.sendFailed("no \(verb) \(path) request")
    }
    return try body(last)
  }
}
/// Factories for `OmnigentCoreFFI` test values.
public enum CoreFix {
  /// Creates a transcript `Row`.
  public static func row(
    _ id: String, _ text: String = "", role: RowRole = .user, activity: Activity? = nil,
    createdAt: Int64? = nil, act: Bool = false, intr: Bool = false
  ) -> Row {
    Row(
      id: id, role: role, text: text, isStreaming: false, activity: activity, attachments: [],
      callId: nil, responseId: nil, interrupted: intr, author: nil, agent: nil,
      createdAt: createdAt, isEphemeral: false, isActivityOnly: act)
  }
  /// Creates a `SessionSettings`.
  public static func settings(
    agentID: String = "agent", harness: String? = "claude-sdk", wrapper: String? = nil,
    hostID: String? = "host", hostOnline: Bool = true, runnerBound: Bool = true
  ) -> SessionSettings {
    SessionSettings(
      agentId: agentID, harness: harness, wrapper: wrapper, modelOverride: .notReported,
      baseModel: nil, reasoningEffort: .notReported, modelOptions: [], hostId: hostID,
      hostOnline: hostOnline, runnerOnline: hostOnline, runnerBound: runnerBound,
      hostResumable: nil, parentId: nil, sideChatSourceId: nil, routingMode: nil)
  }
  /// Creates a `SessionHeader`.
  public static func header(
    id: String = "conv", title: String = "", settings: SessionSettings? = nil,
    status: TurnStatus = .idle, permission: Int64? = nil, holder: Bool = false
  ) -> SessionHeader {
    SessionHeader(
      id: id, title: title, status: status, readOnly: false, archived: false,
      workspaceFilesAllowed: true, permissionLevel: permission, failureMessage: nil,
      settings: settings, isPlaceholder: holder)
  }
  /// Creates a `SessionConfiguration`.
  public static func config(
    agentID: String? = "agent", harness: String? = "claude-sdk", wrapper: String? = nil,
    hostID: String? = "host", online: Bool = true, unreported: Bool = false
  ) -> SessionConfiguration {
    let rep = unreported || agentID == nil ? nil : true
    let live = online ? true : nil
    return SessionConfiguration(
      agentId: agentID, harness: harness, wrapper: wrapper, modelOverride: nil, baseModel: nil,
      effort: nil, modelReported: rep, effortReported: rep, models: [], hostId: hostID,
      hostOnline: live, runnerOnline: live, runnerBound: live, hostResumable: nil, parentId: nil,
      routingMode: nil, approvalMode: nil)
  }
  /// Creates a `SessionSummary`.
  public static func summary(
    _ id: String, title: String = "", updatedAt: Int64 = 0, status: SessionListStatus = .idle,
    reqs: UInt32 = 0, pin: Bool = false, readOnly: Bool = false, arch: Bool = false,
    workspace: String = "", agentName: String = "", permission: Int64? = nil,
    editable: Bool = false, fail: String? = nil, config: SessionConfiguration? = nil,
    createdAt: Int64? = nil, owner: String? = nil, projectID: String? = nil
  ) -> SessionSummary {
    SessionSummary(
      id: id, title: title, preview: "", status: reqs > 0 ? .needsResponse : status,
      pendingRequests: reqs, isReadOnly: readOnly, updatedAt: updatedAt, workspace: workspace,
      agentName: agentName, isPinned: pin, isArchived: arch,
      permissionLevel: permission ?? (readOnly ? 1 : nil), failureMessage: fail,
      canRename: editable, canPin: editable, canArchive: editable, configuration: config,
      terminalFirst: false, createdAt: createdAt ?? 0, owner: owner, projectId: projectID,
      projectLabel: nil, commentsCount: 0, canStop: false)
  }
  /// Creates an `EventSection`.
  public static func section(_ id: String, summary: String = "", details: [(String, String)] = [])
    -> EventSection
  {
    EventSection(
      id: id, title: id, summary: summary,
      details: details.map { DetailSection(id: $0.0, title: $0.0, text: $0.1, isCode: false) },
      sessionId: nil)
  }
}
