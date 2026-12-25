public import Foundation
public import OmnigentCoreFFI
import Synchronization

/// Shared JSON fixtures and builders for store and app tests.
public enum TestJSON {
  /// Default local test server base URL.
  public static let localBase = "http://127.0.0.1:6767"
  /// Sample PR URL used by PR panel and store tests.
  public static let prURL = "https://github.com/o/r/pull/7"
  /// Sample GitHub resource path for `conv_a`.
  public static let ghPath = "/v1/sessions/conv_a/resources/github"
  /// Sample WorkspaceService RPC prefix for `conv_a`.
  public static let wsPrefix =
    "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
  /// Sample GitHub PR info JSON.
  public static let prInfo =
    #"{"object":"session.github.info","available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},"auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true},"selected_pr_url":"https://github.com/o/r/pull/7","tracking_available":true,"prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"relationship":"created","state":"OPEN"}],"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","body":"![Chart](https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc)","head_sha":"abc","checks":{"failing":1,"total":1},"labels":[],"reviewers":[],"comments":[],"merge_state_status":"CLEAN"}}"#
  /// Sample GitHub PR diff JSON.
  public static let prPatch =
    #"{"object":"session.github.pr_diff","patch":"diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ a/a.txt\n@@ -1 +1 @@\n-old\n+new\n"}"#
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
  private struct Store {
    var routes: [String: @Sendable (HttpRequest) -> HttpResponse] = [:]
    var gates: [String: RouteGate] = [:]
    var fails: [String: TransportError] = [:]
  }
  private let store = Locked(Store())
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
    routes([
      "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth),
      "/v1/info": .json(#"{"single_user":true,"accounts_enabled":false}"#),
      "/v1/me": .json(#"{"user_id":"local"}"#), "/v1/sessions": TestJSON.list([]),
    ])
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
private let scratchSuites = Mutex<[String]>([])
private let scratchCleanup: Void = {
  atexit {
    for name in scratchSuites.withLock({ $0 }) {
      UserDefaults.standard.removePersistentDomain(forName: name)
    }
  }
}()
/// Returns an isolated `UserDefaults` suite cleaned up on process exit.
public func scratchDefaults() throws -> UserDefaults {
  _ = scratchCleanup
  let name = "omnigent-tests-\(UUID().uuidString)"
  scratchSuites.withLock { $0.append(name) }
  guard let defs = UserDefaults(suiteName: name) else {
    throw TestServerError.sendFailed("could not create defaults suite")
  }
  return defs
}
/// Runs `body` with a fresh temporary directory removed on exit.
public func withTempDir<Out>(_ prefix: String = "omnigent", _ body: (URL) throws -> Out) rethrows
  -> Out
{
  let dir = FileManager.default.temporaryDirectory.appending(
    path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: dir) }
  return try body(dir)
}
/// Async variant of ``withTempDir(_:_:)``.
public func withTempDir<Out>(_ prefix: String = "omnigent", _ body: (URL) async throws -> Out)
  async rethrows -> Out
{
  let dir = FileManager.default.temporaryDirectory.appending(
    path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: dir) }
  return try await body(dir)
}
