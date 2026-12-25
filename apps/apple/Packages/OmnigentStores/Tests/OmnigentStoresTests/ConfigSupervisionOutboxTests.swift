import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentStores

typealias HttpRes = HttpResponse
typealias Loc = SourceLocation
nonisolated let baseURL = "http://127.0.0.1:6767"
nonisolated let convA = "/v1/sessions/conv_a"
nonisolated let evPath = "/v1/sessions/conv_a/events"
nonisolated func listJSON(_ items: [String], extra: String = "") -> HttpRes {
  .json(#"{"object":"list","data":[\#(items.joined(separator: ","))],"has_more":false\#(extra)}"#)
}
nonisolated func sesJSON(_ id: String = "conv_a", _ extra: String = "") -> String {
  #"{"id":"\#(id)","status":"idle","created_at":1,"permission_level":4\#(extra.isEmpty ? "" : ",\(extra)")}"#
}
nonisolated func req<Val>(_ val: Val?, _ loc: Loc = #_sourceLocation) throws -> Val {
  try #require(val, sourceLocation: loc)
}
func chk(_ checks: Bool..., loc: Loc = #_sourceLocation) {
  for hit in checks { #expect(hit, sourceLocation: loc) }
}
func chk(_ msg: String, _ checks: Bool..., loc: Loc = #_sourceLocation) {
  for hit in checks { #expect(hit, "\(msg)", sourceLocation: loc) }
}
func ok<Out>(_ act: () throws -> Out, _ res: @autoclosure () throws -> Bool) rethrows -> Bool {
  _ = try act()
  return try res()
}
func aok<Out>(_ act: () async throws -> Out, _ res: @autoclosure () throws -> Bool) async rethrows
  -> Bool
{
  _ = try await act()
  return try res()
}
func bad<Err: Error, Out>(_ err: Err.Type, _ loc: Loc = #_sourceLocation, _ act: () throws -> Out) {
  #expect(throws: err, sourceLocation: loc) { _ = try act() }
}
func bad<Err: Error & Equatable, Out>(
  _ err: Err, _ loc: Loc = #_sourceLocation, _ act: () throws -> Out
) { #expect(throws: err, sourceLocation: loc) { _ = try act() } }
func abad<Err: Error, Out>(
  _ err: Err.Type, _ loc: Loc = #_sourceLocation, _ act: () async throws -> Out
) async { await #expect(throws: err, sourceLocation: loc) { _ = try await act() } }
func abad<Err: Error & Equatable, Out>(
  _ err: Err, _ loc: Loc = #_sourceLocation, _ act: () async throws -> Out
) async { await #expect(throws: err, sourceLocation: loc) { _ = try await act() } }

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
  ) { routes.withLock { $0[key(path, verb)] = handle } }
  func route(_ path: String, _ verb: String?, _ res: HttpRes) { route(path, verb) { _ in res } }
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
  func body(_ request: HttpRequest) throws -> [String: Any] {
    try req(try JSONSerialization.jsonObject(with: try req(request.body)) as? [String: Any])
  }
  func answer(_ request: HttpRequest) async throws(TransportError) -> HttpRes {
    log.withLock { $0.append(request) }
    let path = URLComponents(string: request.url)?.path ?? ""
    let exact = "\(request.method) \(path)"
    if let gate = gates.withLock({ $0[exact] ?? $0[path] }) { await gate.pass() }
    if let err = fails.withLock({ $0[exact] ?? $0[path] }) { throw err }
    return routes.withLock { $0[exact] ?? $0[path] }?(request)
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
  let http = FakeHttpTransport { request throws(TransportError) in try await srv.answer(request) }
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
func waitFor(_ loc: Loc = #_sourceLocation, _ cond: () -> Bool) async throws {
  let end = ContinuousClock.now + .seconds(10)
  while !cond() {
    if ContinuousClock.now >= end {
      Issue.record("timed out", sourceLocation: loc)
      return
    }
    try await Task.sleep(for: .milliseconds(5))
  }
}
@discardableResult func held<T: Sendable>(
  _ srv: Server, _ path: String = convA, _ verb: String = "PATCH", _ act: @escaping () async -> T,
  _ mid: () async throws -> Void
) async throws -> T {
  let (gate, task) = (srv.hold(path, verb), Task { await act() })
  try await waitFor { gate.arrivals > 0 }
  try await mid()
  gate.release()
  return await task.value
}
struct DemoSess {
  let store: ConnectionStore
  let (id, conv): (String, ConversationStore)
}
func demoSession() async throws -> DemoSess {
  let store = try await PreviewData.connectedDemoStore()
  try await waitFor { !store.sessionList.sessionsByID.isEmpty }
  let id = try req(store.sessionList.sessionsByID.keys.min())
  let conv = try store.conv(id)
  try await waitFor { conv.isHydrated && !conv.rows.isEmpty }
  return DemoSess(store: store, id: id, conv: conv)
}
func withDefaults(_ body: (UserDefaults) async throws -> Void) async throws {
  let suite = "OmnigentTest-\(UUID().uuidString)"
  let defs = try req(UserDefaults(suiteName: suite))
  defer { defs.removePersistentDomain(forName: suite) }
  try await body(defs)
}
nonisolated private let fixtureRoot = (0..<7).reduce(URL(fileURLWithPath: #filePath)) { url, _ in
  url.deletingLastPathComponent()
}.appending(path: "client-core/fixtures")
nonisolated func recorded(_ path: String) throws -> String {
  let obj = try req(
    try JSONSerialization.jsonObject(with: try Data(contentsOf: fixtureRoot.appending(path: path)))
      as? [String: Any])
  return try req(
    String(
      data: try JSONSerialization.data(withJSONObject: try req(obj["response"])), encoding: .utf8))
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
  let (rep, live) = (agent != nil ? true : nil, online ? true : nil)
  return .init(
    agentId: agent, harness: harness, wrapper: wrapper, modelOverride: nil, baseModel: nil,
    effort: nil, modelReported: rep, effortReported: rep, models: [], hostId: host,
    hostOnline: live, runnerOnline: live, runnerBound: live, hostResumable: nil, parentId: nil,
    routingMode: nil, approvalMode: nil)
}
func rowSum(
  _ id: String, _ updatedAt: Int64 = 0, title: String? = nil, status: SessionListStatus = .idle,
  reqs: UInt32 = 0, pin: Bool = false, readOnly: Bool = false, arch: Bool = false, dir: String = "",
  fail: String? = nil, cfg: SessionConfiguration? = nil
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
    #"[{"id":"sample-balanced","isDefault":true,"supportedReasoningEfforts":\#(effs)},{"id":"sample-fast","supportedReasoningEfforts":\#(effs)}]"#
  return
    #""harness":"codex-native","agent_id":"clone","host_id":"demo-host","host_online":true,"runner_online":true,"labels":{"omnigent.wrapper":"codex-native-ui"\#(lbl)},"reasoning_effort":"\#(effort)","model_override":"\#(model)","model_options":\#(opts)\#(add)"#
}
func snap(_ fields: String) -> HttpRes { .json(sesJSON("conv_a", fields)) }
func claudeFields(_ mode: String = "default", agent: String = "claude") -> String {
  #""harness":"claude-native","agent_id":"\#(agent)","host_id":"demo-host","host_online":true,"runner_online":true,"labels":{"omnigent.wrapper":"claude-code-native-ui","omnigent.claude_native.permission_mode":"\#(mode)"}"#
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
  var err: CoreError? { lastError }
  var blk: Bool { isBlocked }
  var applying: Bool { isApplyingConfiguration }
  var modeSel: String? { approvalModeMenu?.selected }
  var fileID: UInt64? { attachments.items.first?.id }
  var attCnt: Int { attachments.items.count }
  var attNames: [String] { attachments.items.map(\.filename) }
  var offers: [String] { unsentOffers.map(\.draft.text) }
  var qItems: [MessageQueue.Item] { queue.items }
  var qTexts: [String] { queue.items.map(\.text) }
  func addAtt(_ name: String = "a.txt", _ mime: String? = "text/plain", _ txt: String = "hi") {
    addAttachment(filename: name, mediaType: mime, data: Data(txt.utf8))
  }
  func sub(_ queued: Bool) -> Bool { submitDraftToHarness(queueAfterTurn: queued) }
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
  var visIDs: [String] { visible.map(\.id) }
  var needIDs: [String] { needsResponse.map(\.id) }
  func stat(_ id: String) -> SessionListStatus? { session(id)?.status }
  func attn(_ id: String) -> SessionAttention { attention(of: id) }
  func reset(_ rows: [SessionSummary]) { apply(.reset(sessions: rows)) }
  func put(_ rows: SessionSummary...) { apply(.upsert(sessions: rows)) }
  func drop(_ ids: String...) { apply(.remove(ids: ids)) }
}
extension ConnectionStore {
  func sess(_ id: String = "conv_a") -> SessionSummary? { sessionList.session(id) }
  func conv(_ id: String = "conv_a") throws -> ConversationStore { try req(conversation(id)) }
  func setPhase(_ phase: ConnectionPhase) { apply(.connectionChanged(phase: phase)) }
  func applyAll(_ evts: CoreEvent...) { for evt in evts { apply(evt) } }
}

struct Live {
  let (srv, store): (Server, ConnectionStore)
  let (conv, stream): (ConversationStore, ByteSink)
  var comp: ComposerStore { conv.composer }
  init(srv: Server = Server(), fields: String = "", streams: FakeEventStreamTransport = .init())
    async throws
  {
    self.srv = srv
    _ = (srv.get(convA, snap(fields)), srv.list("\(convA)/items"))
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
    _ = (allowUpload(), comp.addAtt())
    await comp.upload(try req(comp.fileID))
  }
  func postBodies() throws -> [[String: Any]] { try srv.reqs(evPath, "POST").map(srv.body) }
  var sent: [String] {
    srv.reqs(evPath, "POST").compactMap { request in
      guard let data = (try? srv.body(request))?["data"] as? [String: Any],
        let parts = data["content"] as? [[String: Any]]
      else { return nil }
      return parts.compactMap { $0["text"] as? String }.joined()
    }
  }
}

@Suite("Composer configuration, drafts, and mentions", .timeLimit(.minutes(1)))
struct ComposerConfigAndDraftsTests {
  private func loaded(_ fields: String = codexFields()) async throws -> Live {
    let live = try await Live(fields: fields)
    _ = await (offerHarnesses(live.srv), live.comp.loadConfiguration())
    return live
  }
  private func crossRead(_ live: Live, _ upd: Int) async throws {
    let (title, status) = ("List update \(upd)", upd.isMultiple(of: 2) ? "running" : "idle")
    live.srv.list(
      "/v1/sessions", #"{"id":"conv_a","title":"\#(title)","status":"\#(status)","created_at":1}"#)
    live.store.refreshSessions()
    try await waitFor { live.store.sessionList.sessionWithoutActivity("conv_a")?.title == title }
  }
  private func applyHeld(
    _ live: Live, _ res: HttpRes, _ act: @escaping () async -> Void, _ mid: () async throws -> Void
  ) async throws {
    _ = try await (live.srv.patch(convA, res), held(live.srv, convA, "PATCH", act, mid))
    _ = try await (live.srv.get(convA, res), live.settle())
  }
  @Test func smartRoutingHarnessAndOptimisticChoices() async throws {
    let live = try await loaded()
    let (comp, srv) = (live.comp, live.srv)
    let routed = snap(codexFields(extra: #""cost_control_mode_override":"on""#))
    srv.patch(convA, routed)
    chk(await aok({ await comp.setSmartRouting(true) }, comp.isSmartRoutingOn))
    _ = try await (srv.get(convA, routed), live.settle(), srv.fail(convA, "PATCH"))
    let base = srv.hits(convA, "PATCH")
    chk(
      await aok({ await comp.selectModel("sample-fast") }, comp.cfgErr != nil),
      srv.hits(convA, "PATCH") == base + 1)
    try await live.settle()
    chk(
      await aok({ await comp.selectEffort("low") }, srv.hits(convA, "PATCH") == base + 2),
      comp.isSmartRoutingOn,
      await aok({ await comp.switchHarness(to: "target") }, comp.cfgErr != nil),
      comp.cfg?.harness == "codex-native")
    try await live.settle()
    let (switched, path) = (snap(claudeFields(agent: "target-clone")), "\(convA)/switch-agent")
    srv.post(path, switched)
    try await held(
      srv, path, "POST", { await comp.switchHarness(to: "target") },
      {
        chk(comp.applying)
        srv.get(convA, switched)
      })
    chk(comp.cfgErr == nil, !comp.applying, comp.cfg?.harness == "claude-native")
    let opt = try await loaded()
    let (oComp, oSrv) = (opt.comp, opt.srv)
    try await applyHeld(
      opt, snap(codexFields(model: "sample-fast")), { await oComp.selectModel("sample-fast") },
      {
        chk(oComp.cfg?.modelOverride == "sample-fast", oComp.cfg?.effort == "high", oComp.applying)
      })
    chk(oComp.cfg?.modelOverride == "sample-fast", oComp.cfgErr == nil)
    try await applyHeld(
      opt, snap(codexFields(model: "sample-fast", effort: "low")),
      { await oComp.selectEffort("low") }, { chk(oComp.cfg?.effort == "low") })
    chk(
      oComp.cfg?.effort == "low", oComp.cfg?.modelOverride == "sample-fast", oComp.cfgErr == nil,
      !oComp.applying)
    let cancelled = Task { await oComp.selectEffort("high") }
    cancelled.cancel()
    chk(await aok({ await cancelled.value }, !oComp.applying))
    try await opt.settle()
    let writes = oSrv.hits(convA, "PATCH")
    oSrv.fail(convA, "PATCH")
    try await held(
      oSrv, convA, "PATCH", { await oComp.selectModel("sample-balanced") },
      {
        chk(oComp.cfg?.modelOverride == "sample-balanced")
        oComp.harnessReported(mode: "plan")
      })
    chk(
      oComp.cfg?.modelOverride == "sample-fast", oComp.cfg?.effort == "low",
      oComp.cfg?.approvalMode == "plan", oComp.cfgErr != nil, !oComp.applying,
      try await aok({ try await opt.settle() }, oSrv.hits(convA, "PATCH") == writes + 1),
      await aok({ await oComp.selectEffort("high") }, oComp.cfg?.effort == "low"),
      oComp.cfgErr != nil)
    try await held(
      oSrv, convA, "GET", { await oComp.loadConfiguration() },
      {
        var hdr = try req(opt.conv.header)
        hdr.settings?.harness = "claude-native"
        hdr.settings?.wrapper = "claude-code-native-ui"
        opt.conv.applyRows(2, [], hdr: hdr)
      })
    chk(oComp.cfg == nil, oComp.approvalModeMenu == nil, oComp.configurationRevision == 1)
  }
  @Test func approvalModeReportedChipAndSnapshotRecovery() async throws {
    let claude = try await loaded(claudeFields())
    let (comp, srv) = (claude.comp, claude.srv)
    try await applyHeld(
      claude, snap(claudeFields("acceptEdits")), { await comp.selectApprovalMode("acceptEdits") },
      { chk(comp.cfg?.approvalMode == "acceptEdits", comp.modeSel == "acceptEdits") })
    chk(comp.cfg?.approvalMode == "acceptEdits", comp.cfgErr == nil)
    srv.fail(convA, "PATCH")
    let refuse = srv.hold(convA, "PATCH")
    let retry = Task { await comp.selectApprovalMode("plan") }
    try await waitFor { refuse.arrivals == 1 }
    chk(comp.modeSel == "plan")
    let reread = srv.hold(convA, "GET")
    refuse.release()
    try await waitFor { comp.cfg?.approvalMode == "acceptEdits" }
    chk(comp.applying)
    reread.release()
    chk(
      await aok({ await retry.value }, comp.modeSel == "acceptEdits"), comp.cfgErr != nil,
      srv.hits(convA, "PATCH") == 2)
    let bare = try await Live()
    let bcomp = bare.comp
    let sec: (String, String) -> EventSection = {
      EventSection(
        id: $0, title: $0, summary: $1,
        details: [DetailSection(id: "mode", title: "Mode", text: $1, isCode: false)], sessionId: nil
      )
    }
    chk(
      ok({ bare.conv.applySec(90, [sec("permission", "acceptEdits")]) }, bcomp.cfg == nil),
      await aok({ await bcomp.loadConfiguration() }, bcomp.cfg?.approvalMode == "acceptEdits"))
    var cCfg = makeConfig(
      agent: "agent", harness: "codex-native", wrapper: "codex-native-ui", host: "host",
      online: true)
    let rep = sec("approval", "approve-for-me")
    chk(
      ok({ bcomp.configuration = cCfg }, bcomp.modeSel == nil),
      ok({ bare.conv.applySec(91, [rep]) }, bcomp.modeSel == "approve-for-me"))
    cCfg.approvalMode = "full-access"
    bcomp.configuration = cCfg
    bare.conv.applySec(
      92, [rep, EventSection(id: "status", title: "S", summary: "s", details: [], sessionId: nil)])
    chk(bcomp.modeSel == "full-access")
    let cold = try await Live(fields: claudeFields("plan"))
    offerHarnesses(cold.srv)
    try await held(
      cold.srv, convA, "GET", { await cold.comp.loadConfiguration() },
      { try await crossRead(cold, 0) })
    chk(cold.comp.cfgErr == nil, cold.comp.modeSel == "plan")
    let shared = try await Live(
      fields: codexFields(label: #""omnigent.codex_native.approval_mode":"full-access""#))
    offerHarnesses(shared.srv)
    var gate = shared.srv.hold(convA, "GET")
    let one = Task { await shared.comp.loadConfiguration() }
    let two = Task { await shared.comp.loadConfiguration() }
    for upd in 0..<4 {
      try await waitFor { gate.arrivals > 0 }
      chk(gate.arrivals == 1)
      if upd != 2 { try await crossRead(shared, min(upd, 2)) }
      let next = shared.srv.hold(convA, "GET")
      gate.release()
      gate = next
    }
    gate.release()
    _ = await (one.value, two.value)
    chk(
      shared.comp.cfgErr == nil, !shared.comp.harnessOptions.isEmpty,
      shared.comp.modeSel == "full-access", shared.srv.hits(convA, "PATCH") == 0)
  }
  @Test func slashCommandsMentionsQuotesAndDraftArchive() async throws {
    let demo = try await demoSession()
    let (store, id, conv) = (demo.store, demo.id, demo.conv)
    defer { store.closeConversation(id) }
    let comp = conv.composer
    await comp.loadConfiguration()
    let help = await comp.sendText("/help")
    chk(
      comp.cfg != nil, Set(["help", "new"]).isSubset(of: comp.slashCommands.map(\.name)),
      help == .handled, comp.commandNotice?.contains("/new") == true, comp.text == "/help",
      comp.err == nil)
    comp.dismissCommandNotice()
    let fresh = await comp.sendText("/new")
    chk(comp.commandNotice == nil, fresh == .newSession, comp.text.isEmpty)
    let argOut = await comp.sendText("/new now")
    chk(argOut == .handled, comp.commandNotice == "/new does not accept arguments")
    var searched: [String] = []
    comp.searchMentions = { qry in
      searched.append(qry)
      if qry == "bad" { throw CoreError.InvalidState(message: "offline") }
      return ["src/\(qry).swift"]
    }
    (comp.text, comp.text) = ("see @old", "see @ma")
    try await waitFor { comp.mentionCandidates == ["src/ma.swift"] }
    chk(searched == ["ma"])
    comp.text = "see @bad"
    try await waitFor { comp.mentionProblem != nil }
    chk(
      comp.mentionCandidates.isEmpty, comp.mentionProblem?.contains("offline") == true,
      ok({ (comp.text, comp.text) = ("see ", "About this:") }, comp.mentionProblem == nil))
    comp.quote("line one\nline two")
    let exp = "About this:\n\n> line one\n> line two\n\nWhy?"
    chk(
      comp.quotes == [ReplyQuote(before: "About this:", text: "line one\nline two")],
      comp.text.isEmpty, ok({ comp.text = "Why?" }, comp.draftMessage == exp),
      ok({ comp.queueDraft() }, comp.qItems.last?.text == exp), comp.quotes.isEmpty,
      comp.text.isEmpty,
      ok({ _ = (comp.quote("again"), comp.removeQuote(at: 0)) }, comp.quotes.isEmpty))
    for (inp, res): (String, String?) in [
      ("@", ""), ("look at @src/Ma", "src/Ma"), ("mail me@example", nil),
      ("@src/main.swift and", nil), ("no mention", nil), ("@old\u{2003}@新/🪴", "新/🪴"),
      ("@old\r\nnext", nil), ("@src/@nested", nil), ("@src/@\u{301}", "src/@\u{301}"),
    ] { chk(ComposerStore.mentionQuery(in: inp) == res) }
    let ent: (String, Bool) -> MentionEntry = { .init(path: $0, isDirectory: $1) }
    let list = [ent("src/zeta.swift", false), ent("src/model", true), ent("src/main.swift", false)]
    let hits = [
      ent("src/main.swift", false), ent("src/model/main_view.swift", false),
      ent("docs/main.md", false),
    ]
    chk(
      ComposerStore.mentionRows(query: "src/", listing: list) == [
        "src/model/", "src/main.swift", "src/zeta.swift",
      ],
      ComposerStore.mentionRows(query: "src/ma", listing: list, matches: hits) == [
        "src/main.swift", "src/model/main_view.swift",
      ])
    let dir = makeTempDir("draft-archive")
    defer { rmDir(dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let (acct, file) = ("server|alice", dir.appending(path: "drafts.json"))
    try Data(#"{"server|alice":{"conv_old":"plain text"}}"#.utf8).write(to: file)
    let arch = ComposerDraftArchive(fileURL: file)
    chk(arch.lastError == nil, arch.draft(account: acct, session: "conv_old")?.text == "plain text")
    let draft = SavedDraft(
      text: "reply", quotes: [.init(before: "", text: "a quote")], mentions: ["docs/"])
    let quoteOnly = SavedDraft(text: " ", quotes: [.init(before: "", text: "q")])
    for (sid, val) in [
      ("conv_new", draft), ("conv_quote", quoteOnly), ("conv_old", SavedDraft(text: "  ")),
    ] { arch.record(val, account: acct, session: sid) }
    arch.flush()
    let rep = ComposerDraftArchive(fileURL: file)
    chk(
      arch.lastError == nil, rep.draft(account: acct, session: "conv_new") == draft,
      rep.draft(account: acct, session: "conv_quote") == quoteOnly,
      rep.sessions(account: acct) == ["conv_new", "conv_quote"],
      draft.message == "> a quote\n\nreply")
    let blk = dir.appending(path: "blocker")
    try Data().write(to: blk)
    let broken = ComposerDraftArchive(
      fileURL: blk.appending(path: "d.json"), saveDelay: .milliseconds(1))
    var reported: [String] = []
    broken.record(SavedDraft(text: "hello"), account: "a", session: "s") { reported.append($0) }
    try await waitFor { broken.lastError != nil }
    let liveSt = try await liveStore(Server())
    let mem = ComposerDraftArchive(fileURL: dir.appending(path: "m.json"), saveDelay: .seconds(60))
    mem.record(
      SavedDraft(text: "saved"), account: try req(liveSt.connectedServer?.accountId),
      session: "conv_a"
    ) { _ in }
    liveSt.draftArchive = mem
    chk(
      reported.count == 1, reported.first?.contains("could not be saved") == true,
      broken.draft(account: "a", session: "s")?.text == "hello",
      try liveSt.conv().composer.text == "saved")
    liveSt.closeConversation("conv_a")
    try req(liveSt.core).updateComposer(sessionId: "conv_a", text: "typed since")
    chk(try liveSt.conv().composer.text != "saved")
  }
  @Test func editDuringWrite() async throws {
    for flush in [false, true] {
      let dir = makeTempDir("draft-write")
      let file = dir.appending(path: "composer-drafts.json")
      defer { rmDir(dir) }
      let ((started, signal), resume) = (
        AsyncStream<Bool>.makeStream(), DispatchSemaphore(value: 0)
      )
      let arch = ComposerDraftArchive(fileURL: file, saveDelay: .milliseconds(1)) { drafts, url in
        if drafts["a"]?["s"]?.text == "first" {
          signal.yield(Thread.isMainThread)
          guard resume.wait(timeout: .now() + 5) == .success else { return "Writer timed out" }
          if flush { return "Superseded write failed" }
        }
        return ComposerDraftArchive.writeFile(drafts, to: url)
      }
      var errs: [String] = []
      arch.record(SavedDraft(text: "first"), account: "a", session: "s") { errs.append($0) }
      var iter = started.makeAsyncIterator()
      chk(await iter.next() == false)
      let last = SavedDraft(
        text: "last", quotes: [.init(before: "reply", text: "quoted")], mentions: ["docs/"])
      arch.record(SavedDraft(text: "second"), account: "a", session: "s")
      _ = (arch.record(last, account: "a", session: "s"), resume.signal())
      let disk: (String) -> SavedDraft? = {
        ComposerDraftArchive(fileURL: file).draft(account: "a", session: $0)
      }
      if flush {
        chk(ok({ arch.flush() }, disk("s") == last))
        let next = SavedDraft(text: "after flush")
        arch.record(next, account: "a", session: "another-session")
        try await waitFor { disk("another-session") == next }
      }
      try await waitFor { disk("s") == last }
      chk(arch.lastError == nil, errs.isEmpty)
    }
  }
}

private let supSrv = "https://omnigent.example.com/api/2.0/omnigent"
private func makeCard(
  _ id: String, kind: DecisionKind = .approval, feedback: Bool = false, done: Bool = false
) -> DecisionCard {
  .init(
    id: id, carryingSessionId: "parent", targetSessionId: "parent",
    title: "Run `rm -rf /Users/me/project/build`?",
    detail: "Claude wants to call Bash in /Users/me/project", message: "secret plan",
    toolInput: "Bash({\"command\": \"rm -rf /Users/me/project/build\"})", kind: kind,
    permissions: PermissionOptions(
      allowAllEdits: false, allowAutoMode: false, permissionDirectories: ["/Users/me/project"],
      rememberLabel: nil, plan: nil, command: nil, execPolicyAmendment: nil, persistModes: [],
      antigravity: nil, fileChanges: []), phase: nil, policyName: nil, acceptsFeedback: feedback,
    answered: done)
}
private func makeField(_ key: String, secret: Bool = false) -> FormField {
  .init(
    key: key, title: key, detail: "", kind: .text, required: true, options: [], allowsCustom: false,
    isSecret: secret, minimum: nil, maximum: nil, minLength: nil, maxLength: nil, minItems: nil,
    maxItems: nil)
}
private func makePay(
  url: String = supSrv, sid: String = "parent", dec: String? = "d1",
  kind: SupervisionKind = .approval
) -> SupervisionPayload {
  .init(serverURL: url, sessionID: sid, openSessionID: "parent", decisionID: dec, kind: kind)
}
// swiftlint:disable async_without_await
private final class FakeDecisionSource: SupervisionDecisionSource {
  var (supervisedServerURL, reads): (String?, [String]) = (supSrv, [])
  var pending: [String: [DecisionCard]] = [:]
  var resolved: [(decision: String, response: DecisionResponse)] = []
  func pendingDecisions(sessionID: String) async throws(SupervisionError) -> [DecisionCard] {
    reads.append(sessionID)
    return pending[sessionID] ?? []
  }
  func resolve(sessionID: String, decisionID: String, response: DecisionResponse)
    async throws(SupervisionError)
  {
    resolved.append((decisionID, response))
    pending[sessionID]?.removeAll { $0.id == decisionID }
  }
}
// swiftlint:enable async_without_await

@Suite("Supervision", .timeLimit(.minutes(1))) struct SupervisionTests {
  private typealias Router = SupervisionActionRouter
  private typealias Pay = SupervisionPayload
  private func choice(_ opts: [String]) -> DecisionKind { .choice(answerKey: "k", options: opts) }
  private func run(_ act: SupervisionAction, dec: String? = "d1", src: FakeDecisionSource)
    async throws -> DecisionResponse
  { try await Router.perform(act, text: nil, payload: makePay(dec: dec), source: src) }
  private func fetch(
    _ sid: String, open: String? = nil, title: String? = nil, src: any SupervisionDecisionSource,
    enabled: (SupervisionKind) -> Bool
  ) async throws -> [SupervisionContent] {
    try await SupervisionNotifier.decisions(
      in: sid, openSessionID: open ?? sid, sessionTitle: title, source: src, isEnabled: enabled)
  }
  @Test func contentPrivacyCategoriesPayloadsAndRouting() async throws {
    let dec: (DecisionCard, String, String) -> SupervisionContent = {
      .decision($0, serverURL: supSrv, sessionID: $1, openSessionID: "parent", sessionTitle: $2)
    }
    let reqCard = makeCard("d1")
    let content = dec(reqCard, "child", "Refactor auth")
    let shown = content.title + content.body
    let vals = (content.payload.userInfo["omnigent"] as? [String: any Sendable]) ?? [:]
    let keys: Set<String> = [
      "version", "server_url", "session_id", "open_session_id", "kind", "decision_id",
    ]
    let one = dec(makeCard("d1"), "child-a", "Parent")
    let via = dec(makeCard("d1"), "parent", "Parent")
    let two = dec(makeCard("d2", kind: choice(["x"])), "child-b", "Parent")
    let turn = SupervisionContent.turnEnded(
      .completed, serverURL: supSrv, sessionID: "parent", sessionTitle: "Parent")
    chk(
      content.title == "Refactor auth", content.body == "Waiting for your approval",
      [
        reqCard.title, reqCard.detail, reqCard.message ?? "", reqCard.toolInput ?? "", "/Users",
        "rm -rf",
      ].allSatisfy { !shown.contains($0) }, Set(vals.keys) == keys,
      !vals.values.contains { "\($0)".contains("rm -rf") || "\($0)".contains("/Users") },
      one.threadIdentifier == two.threadIdentifier, one.threadIdentifier == turn.threadIdentifier,
      one.identifier != two.identifier, via.identifier == one.identifier,
      one.payload.openSessionID == "parent", one.payload.sessionID == "child-a",
      two.payload.kind == .question, SupervisionCategory.update.actions.isEmpty)
    for (card, exp) in [
      (makeCard("a"), SupervisionCategory.approval),
      (makeCard("a", feedback: true), .approvalWithReply),
      (makeCard("a", kind: choice([])), .question),
      (makeCard("a", kind: .form(fields: [makeField("why")])), .question),
      (makeCard("a", kind: .form(fields: [makeField("a"), makeField("b")])), .update),
      (makeCard("a", kind: .form(fields: [makeField("pw", secret: true)])), .update),
      (makeCard("a", kind: .unsupported(reason: "", externalUrl: nil)), .update),
    ] { chk(SupervisionCategory.of(card) == exp) }
    let orig = makePay()
    let upd = Pay(serverURL: supSrv, sessionID: "s", decisionID: nil, kind: .completed)
    for pay in [orig, upd] { chk(try Pay(userInfo: pay.userInfo) == pay) }
    for (key, val) in [
      ("version", 2 as Any?), ("kind", "delete"), ("session_id", "../etc"), ("decision_id", "a/b"),
      ("session_id", String(repeating: "a", count: 300)), ("server_url", nil),
    ] {
      var map = orig.userInfo["omnigent"] as? [String: Any] ?? [:]
      map[key] = val
      bad(SupervisionError.self) { try Pay(userInfo: ["omnigent": map]) }
    }
    bad(SupervisionError.self) { try Pay(userInfo: [:]) }
    let mac = makePay(url: "https://omnigent.example.com", sid: "child")
    let noDec = makePay(url: "https://omnigent.example.com", sid: "child", dec: nil)
    chk(
      noDec.context["decision_id"] == nil, try Pay(context: mac.context) == mac,
      try Pay(context: noDec.context) == noDec)
    let chCard = makeCard("c", kind: choice(["Sessions", "Approvals first"]))
    let fCard = makeCard("f", kind: .form(fields: [makeField("why")]))
    for (card, txt, exp) in [
      (
        makeCard("a", feedback: true), " Use the tests ",
        DecisionResponse.declineWithFeedback(feedback: "Use the tests")
      ), (chCard, "approvals FIRST", .answer(value: "Approvals first")),
      (chCard, "1", .answer(value: "Sessions")),
      (fCard, "because", .form(values: ["why": .text(value: "because")])),
    ] { chk(try SupervisionReply.response(for: card, text: txt) == exp) }
    for (card, txt, exp) in [
      (chCard, "3", SupervisionError.replyDoesNotMatch), (fCard, "  ", .emptyReply),
      (makeCard("a"), "no", .actionNotOffered),
    ] { bad(exp) { try SupervisionReply.response(for: card, text: txt) } }
    let src = FakeDecisionSource()
    src.pending["parent"] = [makeCard("d1"), makeCard("d2")]
    let (app, den) = try await (run(.approve, src: src), run(.deny, dec: "d2", src: src))
    chk(
      app == .approve, den == .decline, src.reads == ["parent", "parent"],
      src.resolved.map(\.decision) == ["d1", "d2"])
    src.resolved = []
    let oneCh = makeCard("d1", kind: choice(["a"]))
    for (cards, decID, url, exp) in [
      ([makeCard("other")], "d1" as String?, supSrv as String?, SupervisionError.requestGone),
      ([makeCard("d1", done: true)], "d1", supSrv, .requestGone),
      ([oneCh], "d1", supSrv, .actionNotOffered), ([oneCh], nil, supSrv, .actionNotOffered),
      ([makeCard("d1")], "d1", "https://other.example.com", .notConnected),
      ([makeCard("d1")], "d1", nil, .notConnected),
    ] {
      (src.pending["parent"], src.supervisedServerURL) = (cards, url)
      await abad(exp) { try await run(.approve, dec: decID, src: src) }
    }
    src.supervisedServerURL = supSrv + "/"
    chk(try await run(.approve, src: src) == .approve, src.resolved.count == 1)
  }
  @Test func notifierLedgerPreferencesAndDemoCore() async throws {
    try await withDefaults { defs in
      let (prefs, src) = (SupervisionPreferences(defaults: defs), FakeDecisionSource())
      src.pending["child"] = [
        makeCard("d1"), makeCard("q1", kind: choice(["a"])), makeCard("done", done: true),
      ]
      let items = try await fetch(
        "child", open: "parent", title: "Parent", src: src, enabled: prefs.isEnabled)
      var ledger = SupervisionLedger()
      let (first, second) = (items.filter { ledger.admit($0) }, items.filter { ledger.admit($0) })
      ledger.forget(items[0])
      chk(
        items.map(\.payload.decisionID) == ["d1", "q1"], first.count == 2, second.isEmpty,
        ledger.admit(items[0]))
      prefs.set(.question, enabled: false)
      let filt = try await fetch("child", open: "parent", src: src, enabled: prefs.isEnabled)
      chk(
        !SupervisionPreferences(defaults: defs).isEnabled(.question),
        filt.map(\.payload.decisionID) == ["d1"])
      prefs.set(.question, enabled: true)
      let store = try await PreviewData.connectedDemoStore()
      let app = try req(try await fetch("demo-design", src: store, enabled: prefs.isEnabled).first)
      chk(app.category == .approval, app.payload.serverURL == store.supervisedServerURL)
      try await Router.perform(.approve, text: nil, payload: app.payload, source: store)
      await abad(SupervisionError.requestGone) {
        try await Router.perform(.approve, text: nil, payload: app.payload, source: store)
      }
      let ques = try req(
        try await fetch("demo-question", src: store, enabled: prefs.isEnabled).first)
      let ans = try await Router.perform(.reply, text: "2", payload: ques.payload, source: store)
      chk(ques.category == .question, ans == .answer(value: "Approvals first"))
    }
  }
}

@Suite("Design request outbox") struct DesignRequestOutboxTests {
  private typealias Copy = DesignRequestOutbox.Copy
  final class Sender {
    var (running, sent, hangs) = ([] as Set<String>, [] as [String], false)
    var fails: [any Error] = []
    var signedIn: DesignOutboxOwner? = DesignRequestOutboxTests.ada
    func outbox(
      storage: DesignOutboxStorage? = nil, now: @escaping () -> Date = Date.init,
      slow: Duration = .seconds(60), stalled: Duration = .seconds(180)
    ) -> DesignRequestOutbox {
      var timing = DesignRequestOutbox.Timing(poll: .milliseconds(5), turnStart: .milliseconds(30))
      (timing.slow, timing.stalled) = (slow, stalled)
      return .init(
        timing: timing, isRunning: { self.running.contains($0) }, owner: { self.signedIn },
        storage: storage, now: now,
        deliver: { item in
          while self.hangs { try await Task.sleep(for: .milliseconds(5)) }
          if !self.fails.isEmpty { throw self.fails.removeFirst() }
          self.sent.append(item.text)
        })
    }
  }
  static let ada = DesignOutboxOwner(server: "https://agents.example.com", account: "ada")
  static let grace = DesignOutboxOwner(server: "https://agents.example.com", account: "grace")
  private static let shot = DesignOutboxRequest.File(
    name: "design-element.png", mediaType: "image/png", data: Data([1, 2, 3]))
  @discardableResult private func queue(
    _ box: DesignRequestOutbox, _ text: String, sid: String = "conv_a",
    tool: DesignOutboxRequest.Tool = .annotate,
    out: @escaping (DesignOutboxOutcome) -> Void = { _ in }
  ) -> UUID {
    box.queue(
      .init(tool: tool, label: "Annotate \(text)", text: text, files: [Self.shot]), to: sid,
      outcome: out)
  }
  @Test func queueOrderingFailuresAndAccountGuard() async throws {
    let snd = Sender()
    snd.running = ["conv_a"]
    let box = snd.outbox()
    var outs: [DesignOutboxOutcome] = []
    _ = try await (queue(box, "Bigger") { outs.append($0) }, Task.sleep(for: .milliseconds(40)))
    chk(snd.sent.isEmpty, box.requests(in: "conv_a").first?.status == .waiting)
    snd.running = []
    try await waitFor { outs == [.sent] }
    chk(snd.sent == ["Bigger"], box.requests.isEmpty)
    for (txt, sid) in [("First", "conv_a"), ("Second", "conv_a"), ("Elsewhere", "conv_b")] {
      queue(box, txt, sid: sid)
    }
    try await waitFor { snd.sent.count == 4 }
    chk(try req(snd.sent.firstIndex(of: "Second")) > (try req(snd.sent.firstIndex(of: "First"))))
    func checkFail(
      _ txt: String, _ copy: String, retry: Bool = true, afterQueue: () -> Void = {},
      beforeRetry: () -> Void = {}
    ) async throws {
      var res: [DesignOutboxOutcome] = []
      let id = queue(box, txt) { res.append($0) }
      afterQueue()
      try await waitFor { !res.isEmpty }
      chk(
        res == [.failed(copy)], box.requests.first?.status == .failed(copy, canRetry: true),
        snd.sent.last != txt)
      if retry {
        _ = (beforeRetry(), box.retry(id))
        try await waitFor { res.count == 2 }
        chk(res.last == .sent, snd.sent.last == txt)
      } else {
        chk(ok({ box.remove(id) }, box.requests.isEmpty))
      }
    }
    snd.fails = [
      CoreError.Session(
        kind: .hostOffline, message: "offline", detail: nil, requiresSignIn: false,
        deliveryUncertain: false)
    ]
    try await checkFail("RetryMe", Copy.hostOffline)
    snd.fails = [CoreError.InvalidState(message: "nope")]
    try await checkFail("Other", "Couldn't send: nope", retry: false)
    snd.running = ["conv_a"]
    try await checkFail(
      "ForAda", Copy.accountChanged, afterQueue: { (snd.signedIn, snd.running) = (Self.grace, []) },
      beforeRetry: { snd.signedIn = Self.ada })
  }
  @Test func slowStalledCoreUploadAndPersistence() async throws {
    let snd = Sender()
    snd.hangs = true
    let box = snd.outbox(slow: .milliseconds(20), stalled: .milliseconds(80))
    var outs: [DesignOutboxOutcome] = []
    let first = queue(box, "First", tool: .draw) { outs.append($0) }
    queue(box, "Second", tool: .draw)
    try await waitFor { box.requests.first?.isSlow == true }
    chk(box.requests.first?.status == .sending)
    try await waitFor { !outs.isEmpty }
    chk(
      outs == [.failed(Copy.stalled)], box.requests.first?.isSlow == false,
      box.requests.first?.status == .failed(Copy.stalled, canRetry: true))
    snd.hangs = false
    try await waitFor { snd.sent == ["Second"] && box.requests.count == 1 }
    chk(ok({ box.remove(first) }, box.requests.isEmpty))
    let live = try await Live()
    _ = (live.accept(), live.allowUpload())
    live.comp.text = "my own draft"
    var coreOut: [DesignOutboxOutcome] = []
    queue(DesignRequestOutbox(connection: live.store), "Make it red") { coreOut.append($0) }
    try await waitFor { coreOut == [.sent] }
    chk(
      live.sent == ["Make it red"], live.comp.text == "my own draft",
      live.srv.hits("\(convA)/resources/files", "POST") == 1)
    let root = makeTempDir("design-outbox")
    defer { rmDir(root) }
    let (relDir, expDir) = (root.appending(path: "rel"), root.appending(path: "exp"))
    let (closed, afterSnd) = (Sender(), Sender())
    (closed.running, afterSnd.running) = (["conv_a"], ["conv_a"])
    queue(closed.outbox(storage: .init(folder: relDir)), "Rounder corners", tool: .draw)
    let after = afterSnd.outbox(storage: .init(folder: relDir))
    after.restoreSaved()
    let rest = try req(after.requests.first)
    chk(
      rest.text == "Rounder corners", rest.files == [Self.shot],
      rest.status == .failed(Copy.restored, canRetry: true))
    afterSnd.running = []
    try await Task.sleep(for: .milliseconds(40))
    chk(afterSnd.sent.isEmpty)
    after.retry(rest.id)
    try await waitFor { afterSnd.sent == ["Rounder corners"] && after.requests.isEmpty }
    let again = afterSnd.outbox(storage: .init(folder: relDir))
    chk(ok({ again.restoreSaved() }, again.requests.isEmpty))
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let expSnd = Sender()
    expSnd.running = ["conv_a"]
    let stor = DesignOutboxStorage(folder: expDir) { now }
    let other = DesignOutboxOwner(server: "https://other.example.org", account: "ada")
    for (owner, shift, label) in [
      (Self.ada, 0.0, "Old"), (Self.grace, 3_600.0, "Grace's"), (other, 0.0, "Elsewhere"),
    ] {
      (now, expSnd.signedIn) = (now + shift, owner)
      queue(expSnd.outbox(storage: stor, now: { now }), label, tool: .draw)
    }
    now += DesignOutboxStorage.lifetime
    let restoreAs: (DesignOutboxOwner) -> [String] = { owner in
      expSnd.signedIn = owner
      let rBox = expSnd.outbox(storage: .init(folder: expDir) { now }, now: { now })
      rBox.restoreSaved()
      return rBox.requests.map(\.text)
    }
    chk(
      restoreAs(Self.ada).isEmpty, restoreAs(other) == ["Elsewhere"], restoreAs(Self.grace).isEmpty)
  }
}
