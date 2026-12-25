import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentStores

typealias HttpRes = HttpResponse
nonisolated let baseURL = "http://127.0.0.1:6767"
nonisolated let convA = "/v1/sessions/conv_a"
nonisolated let evPath = "/v1/sessions/conv_a/events"
nonisolated func listJSON(_ items: [String], extra: String = "") -> HttpRes {
  .json(#"{"object":"list","data":[\#(items.joined(separator: ","))],"has_more":false\#(extra)}"#)
}

nonisolated final class Server: Sendable {
  private let routes = Mutex<[String: @Sendable (HttpRequest) -> HttpRes]>([:])
  private let gates = Mutex<[String: RouteGate]>([:])
  private let fails = Mutex<[String: TransportError]>([:])
  private let log = Mutex<[HttpRequest]>([])
  init() {
    routes([
      "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth),
      "/v1/info": .json(#"{"single_user":true,"accounts_enabled":false}"#),
      "/v1/me": .json(#"{"user_id":"local"}"#), "/v1/sessions": listJSON([]),
    ])
  }
  private func key(_ path: String, _ verb: String?) -> String {
    verb.map { "\($0) \(path)" } ?? path
  }
  func route(
    _ path: String, _ verb: String? = nil, handle: @escaping @Sendable (HttpRequest) -> HttpRes
  ) {
    routes.withLock { $0[key(path, verb)] = handle }
  }
  func route(_ path: String, _ verb: String?, _ res: HttpRes) {
    route(path, verb) { _ in res }
  }
  func route(_ path: String, _ res: HttpRes) { route(path, nil, res) }
  func routes(_ map: [String: HttpRes]) { for (path, res) in map { route(path, res) } }
  func get(_ path: String, _ res: HttpRes) { route(path, "GET", res) }
  func post(_ path: String, _ res: HttpRes) { route(path, "POST", res) }
  func patch(_ path: String, _ res: HttpRes) { route(path, "PATCH", res) }
  func list(_ path: String, _ items: String..., extra: String = "") {
    route(path, listJSON(items, extra: extra))
  }
  func fail(_ path: String, _ verb: String? = nil, status: UInt16 = 500, detail: String = "boom") {
    route(path, verb, .json(#"{"detail":"\#(detail)"}"#, status: status))
  }
  func drop(_ path: String, _ verb: String? = nil) {
    fails.withLock { $0[key(path, verb)] = .Other(message: "connection lost") }
  }
  func hold(_ path: String, _ verb: String? = nil) -> RouteGate {
    let gate = RouteGate()
    gates.withLock { $0[key(path, verb)] = gate }
    return gate
  }
  func reqs(_ path: String? = nil, _ verb: String? = nil) -> [HttpRequest] {
    log.withLock { $0 }.filter {
      (path == nil || URLComponents(string: $0.url)?.path == path)
        && (verb == nil || $0.method == verb)
    }
  }
  func hits(_ path: String? = nil, _ verb: String? = nil) -> Int { reqs(path, verb).count }
  func body(_ req: HttpRequest) throws -> [String: Any] {
    let body = try #require(req.body)
    return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
  }
  func answer(_ req: HttpRequest) async throws(TransportError) -> HttpRes {
    log.withLock { $0.append(req) }
    let path = URLComponents(string: req.url)?.path ?? ""
    let exact = "\(req.method) \(path)"
    if let gate = gates.withLock({ $0[exact] ?? $0[path] }) { await gate.pass() }
    if let err = fails.withLock({ $0[exact] ?? $0[path] }) { throw err }
    return routes.withLock { $0[exact] ?? $0[path] }?(req)
      ?? .json(#"{"detail":"not found"}"#, status: 404)
  }
}

func makeCore(
  http: FakeHttpTransport, streams: FakeEventStreamTransport = .init(),
  sockets: FakeWebSocketTransport = .init(), databricks: DatabricksOAuthSettings? = nil,
  cache: URL? = nil
) throws -> ClientCore {
  try ClientCore(
    http: http, streams: streams, sockets: sockets, clock: SystemClock(),
    scheduler: TaskScheduler(), secureStore: InMemorySecureStore(), entropy: FixedEntropySource(),
    config: HostConfig(
      urlPolicy: .development, oidcRedirect: .none, databricks: databricks,
      cacheDirectory: cache?.path(percentEncoded: false)))
}
func offlineStore(
  _ srv: Server, streams: FakeEventStreamTransport = .init(),
  sockets: FakeWebSocketTransport = .init(), cache: URL? = nil
) throws -> ConnectionStore {
  let http = FakeHttpTransport { req throws(TransportError) in try await srv.answer(req) }
  return ConnectionStore(
    core: try makeCore(http: http, streams: streams, sockets: sockets, cache: cache),
    uploadTransport: http)
}
func liveStore(_ srv: Server, streams: FakeEventStreamTransport = .init()) async throws
  -> ConnectionStore
{
  let store = try offlineStore(srv, streams: streams)
  await store.connect(serverURL: baseURL)
  #expect(store.isSignedIn, "phase: \(store.phase)")
  return store
}
func waitFor(_ loc: SourceLocation = #_sourceLocation, _ cond: () -> Bool) async throws {
  let end = ContinuousClock.now + .seconds(10)
  while !cond() {
    if ContinuousClock.now >= end {
      Issue.record("timed out", sourceLocation: loc)
      return
    }
    try await Task.sleep(for: .milliseconds(5))
  }
}
@discardableResult
func held<T: Sendable>(
  _ srv: Server, _ path: String, _ verb: String,
  _ act: @escaping () async -> T, _ mid: () async throws -> Void
) async throws -> T {
  let gate = srv.hold(path, verb)
  let task = Task { await act() }
  try await waitFor { gate.arrivals > 0 }
  try await mid()
  gate.release()
  return await task.value
}
@discardableResult
func held<T: Sendable>(
  _ srv: Server, _ act: @escaping () async -> T, _ mid: () async throws -> Void
) async throws -> T { try await held(srv, convA, "PATCH", act, mid) }
func demoSession() async throws -> (ConnectionStore, String, ConversationStore) {
  let store = try await PreviewData.connectedDemoStore()
  try await waitFor { !store.sessionList.sessionsByID.isEmpty }
  let id = try #require(store.sessionList.sessionsByID.keys.min())
  let conv = try store.conv(id)
  try await waitFor { conv.isHydrated && !conv.rows.isEmpty }
  return (store, id, conv)
}
func withDefaults(_ body: (UserDefaults) async throws -> Void) async throws {
  let suite = "OmnigentTest-\(UUID().uuidString)"
  let defs = try #require(UserDefaults(suiteName: suite))
  defer { defs.removePersistentDomain(forName: suite) }
  try await body(defs)
}
nonisolated private let fixtureRoot = (0..<7).reduce(URL(fileURLWithPath: #filePath)) { url, _ in
  url.deletingLastPathComponent()
}.appending(path: "client-core/fixtures")
nonisolated func recorded(_ path: String) throws -> String {
  let raw = try Data(contentsOf: fixtureRoot.appending(path: path))
  let obj = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
  let enc = try JSONSerialization.data(withJSONObject: try #require(obj["response"]))
  return try #require(String(data: enc, encoding: .utf8))
}
nonisolated func sseEvent(_ name: String, _ json: String) -> Data {
  Data("event: \(name)\ndata: \(json)\n\n".utf8)
}
func hydrate(_ sink: ByteSink) {
  sink.response(status: 200, headers: [.init(name: "Content-Type", value: "text/event-stream")])
  sink.chunk(bytes: sseEvent("session.heartbeat", #"{"type":"session.heartbeat"}"#))
}
func makeTempDir(_ pfx: String = "omnigent-test") -> URL {
  FileManager.default.temporaryDirectory.appending(
    path: "\(pfx)-\(UUID().uuidString)", directoryHint: .isDirectory)
}
func rmDir(_ url: URL) { try? FileManager.default.removeItem(at: url) }
nonisolated func tRow(
  _ id: String, role: RowRole = .assistant, text: String = "", act: Bool = false, intr: Bool = false
) -> Row {
  .init(
    id: id, role: role, text: text, isStreaming: false, activity: nil, attachments: [], callId: nil,
    responseId: nil, interrupted: intr, author: nil, agent: nil, createdAt: nil, isEphemeral: false,
    isActivityOnly: act)
}
func sHdr(_ id: String = "conv_a", status: TurnStatus = .idle, holder: Bool = false)
  -> SessionHeader
{
  .init(
    id: id, title: id, status: status, readOnly: false, archived: false, permissionLevel: 4,
    failureMessage: nil, settings: nil, isPlaceholder: holder)
}
func makeConfig(
  agent: String? = nil, harness: String? = nil, wrapper: String? = nil, host: String? = nil,
  online: Bool = false
) -> SessionConfiguration {
  let rep = agent != nil ? true : nil
  let live = online ? true : nil
  return .init(
    agentId: agent, harness: harness, wrapper: wrapper, modelOverride: nil, baseModel: nil,
    effort: nil, modelReported: rep, effortReported: rep, models: [], hostId: host,
    hostOnline: live, runnerOnline: live, runnerBound: live, hostResumable: nil, parentId: nil,
    routingMode: nil, approvalMode: nil)
}
func rowSum(
  _ id: String, _ updatedAt: Int64 = 0, title: String? = nil, status: SessionListStatus = .idle,
  reqs: UInt32 = 0, pin: Bool = false, readOnly: Bool = false, arch: Bool = false,
  dir: String = "", fail: String? = nil, cfg: SessionConfiguration? = nil
) -> SessionSummary {
  .init(
    id: id, title: title ?? id, preview: "", status: reqs > 0 ? .needsResponse : status,
    pendingRequests: reqs, isReadOnly: readOnly, updatedAt: updatedAt, workspace: dir,
    agentName: "", isPinned: pin, isArchived: arch, permissionLevel: readOnly ? 1 : 4,
    failureMessage: fail, canRename: true, canPin: true, canArchive: true, configuration: cfg)
}
func codexFields(
  model: String = "sample-balanced", effort: String = "high", label: String = "", extra: String = ""
) -> String {
  let (lbl, add) = (label.isEmpty ? "" : ",\(label)", extra.isEmpty ? "" : ",\(extra)")
  let effs = #"[{"reasoningEffort":"high"},{"reasoningEffort":"low"}]"#
  let opts =
    #"[{"id":"sample-balanced","isDefault":true,"supportedReasoningEfforts":\#(effs)},"#
    + #"{"id":"sample-fast","supportedReasoningEfforts":\#(effs)}]"#
  return #""harness":"codex-native","agent_id":"clone","host_id":"demo-host","host_online":true,"#
    + #""runner_online":true,"labels":{"omnigent.wrapper":"codex-native-ui"\#(lbl)},"#
    + #""reasoning_effort":"\#(effort)","model_override":"\#(model)","model_options":\#(opts)\#(add)"#
}
func snap(_ fields: String) -> HttpRes {
  .json(#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,\#(fields)}"#)
}
func claudeFields(_ mode: String = "default", agent: String = "claude") -> String {
  #""harness":"claude-native","agent_id":"\#(agent)","host_id":"demo-host","host_online":true,"#
    + #""runner_online":true,"labels":{"omnigent.wrapper":"claude-code-native-ui","#
    + #""omnigent.claude_native.permission_mode":"\#(mode)"}"#
}
func offerHarnesses(_ srv: Server) {
  let host =
    #"{"host_id":"demo-host","name":"Host","status":"online","configured_harnesses":{"claude-native":true}}"#
  let agt = #"{"id":"target","name":"Claude","harness":"claude-native","builtin":true}"#
  srv.routes(["/v1/hosts": .json(#"{"hosts":[\#(host)]}"#), "/v1/agents": listJSON([agt])])
}

extension ComposerStore {
  var cfg: SessionConfiguration? { configuration }
  var cfgErr: CoreError? { configurationError }
  var applying: Bool { isApplyingConfiguration }
  var modeSel: String? { approvalModeMenu?.selected }
  var fileID: UInt64? { attachments.items.first?.id }
  var qItems: [MessageQueue.Item] { queue.items }
  var qTexts: [String] { queue.items.map(\.text) }
  @discardableResult func sendText(_ val: String) async -> ComposerSendOutcome {
    text = val
    return await send()
  }
  func enqueue(_ vals: String...) {
    for val in vals {
      text = val
      queueDraft()
    }
  }
}
extension ConversationStore {
  func resetRows(_ rev: UInt64, _ rows: [Row], hdr: SessionHeader? = nil) {
    reset(revision: rev, rows: rows, header: hdr, sections: [], decisions: [])
  }
  func applyRows(_ rev: UInt64, _ ops: [RowOp], hdr: SessionHeader? = nil) {
    apply(revision: rev, change: .init(rows: ops, header: hdr, sections: nil))
  }
  func applySec(_ rev: UInt64, _ sec: [EventSection]) {
    apply(revision: rev, change: .init(rows: [], header: nil, sections: sec))
  }
}
extension SessionListStore {
  func reset(_ rows: [SessionSummary]) { apply(.reset(sessions: rows)) }
  func put(_ rows: SessionSummary...) { apply(.upsert(sessions: rows)) }
  func drop(_ ids: String...) { apply(.remove(ids: ids)) }
}
extension ConnectionStore {
  func sess(_ id: String = "conv_a") -> SessionSummary? { sessionList.session(id) }
  func conv(_ id: String = "conv_a") throws -> ConversationStore { try #require(conversation(id)) }
  func setPhase(_ phase: ConnectionPhase) { apply(.connectionChanged(phase: phase)) }
  func applyAll(_ evts: CoreEvent...) { for evt in evts { apply(evt) } }
}

struct Live {
  let srv: Server
  let store: ConnectionStore
  let conv: ConversationStore
  let stream: ByteSink
  var comp: ComposerStore { conv.composer }
  init(srv: Server = Server(), fields: String = "", streams: FakeEventStreamTransport = .init())
    async throws
  {
    self.srv = srv
    let add = fields.isEmpty ? "" : ",\(fields)"
    srv.get(
      convA, .json(#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4\#(add)}"#))
    srv.list("\(convA)/items")
    store = try await liveStore(srv, streams: streams)
    conv = try store.conv()
    stream = (await streams.waitForOpenedStream()).sink
    hydrate(stream)
    let cur = conv
    try await waitFor { cur.isHydrated }
  }
  func settle() async throws {
    var (last, stable) = (-1, 0)
    while stable < 3 {
      try await Task.sleep(for: .milliseconds(15))
      (stable, last) = (store.eventsApplied == last ? stable + 1 : 0, store.eventsApplied)
    }
  }
  func accept() { srv.post(evPath, .json(#"{"queued":true}"#)) }
  func dropPost() { srv.drop(evPath, "POST") }
  func failPost(_ status: UInt16 = 400) { srv.fail(evPath, "POST", status: status, detail: "no") }
  func allowUpload() {
    srv.post(
      "\(convA)/resources/files", .json(#"{"id":"file_1","session_id":"conv_a"}"#, status: 201))
  }
  func whileSending(_ text: String? = nil, _ mid: () async throws -> Void) async throws {
    let cur = comp
    if let text { cur.text = text }
    try await held(srv, evPath, "POST", { _ = await cur.send() }, mid)
  }
  func attachFile() async throws {
    allowUpload()
    comp.addAttachment(filename: "a.txt", mediaType: "text/plain", data: Data("hi".utf8))
    await comp.upload(try #require(comp.fileID))
  }
  func postBodies() throws -> [[String: Any]] { try srv.reqs(evPath, "POST").map(srv.body) }
  var sent: [String] {
    srv.reqs(evPath, "POST").compactMap { req in
      guard let data = (try? srv.body(req))?["data"] as? [String: Any],
        let parts = data["content"] as? [[String: Any]]
      else { return nil }
      return parts.compactMap { $0["text"] as? String }.joined()
    }
  }
}
