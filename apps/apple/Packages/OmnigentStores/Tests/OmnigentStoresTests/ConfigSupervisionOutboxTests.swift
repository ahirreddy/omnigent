import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentStores

typealias HttpRes = HttpResponse
typealias Loc = SourceLocation
typealias Server = ScriptedServer
nonisolated let baseURL = TestJSON.localBase
nonisolated let convA = "/v1/sessions/conv_a"
nonisolated let evPath = "\(convA)/events"
nonisolated func req<Val>(_ val: Val?, _ loc: Loc = #_sourceLocation) throws -> Val {
  try #require(val, sourceLocation: loc)
}
func chk(_ checks: Bool..., loc: Loc = #_sourceLocation) {
  for hit in checks { #expect(hit, sourceLocation: loc) }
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
  ConnectionStore(
    core: try makeCore(http: srv.http, streams: streams, sockets: sockets, cache: cache),
    uploadTransport: srv.http)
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
  let (gate, task) = (srv.hold(path, method: verb), Task { await act() })
  try await waitFor { gate.arrivals > 0 }
  try await mid()
  gate.release()
  return await task.value
}
struct DemoSession {
  let store: ConnectionStore
  let id: String
  let conv: ConversationStore
}
func demoSession() async throws -> DemoSession {
  let store = try await PreviewData.connectedDemoStore()
  try await waitFor { !store.sessionList.sessionsByID.isEmpty }
  let id = try req(store.sessionList.sessionsByID.keys.min())
  let conv = try store.conv(id)
  try await waitFor { conv.isHydrated && !conv.rows.isEmpty }
  return DemoSession(store: store, id: id, conv: conv)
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
func hydrate(_ sink: ByteSink) {
  sink.response(status: 200, headers: [.init(name: "Content-Type", value: "text/event-stream")])
  sink.chunk(bytes: TestJSON.sse("session.heartbeat", #"{"type":"session.heartbeat"}"#))
}
nonisolated func tRow(
  _ id: String, role: RowRole = .assistant, text: String = "", act: Bool = false, intr: Bool = false
) -> Row { CoreFix.row(id, text, role: role, act: act, intr: intr) }
func rowSum(
  _ id: String, _ updatedAt: Int64 = 0, title: String? = nil, status: SessionListStatus = .idle,
  reqs: UInt32 = 0, pin: Bool = false, readOnly: Bool = false, arch: Bool = false, dir: String = "",
  fail: String? = nil, cfg: SessionConfiguration? = nil
) -> SessionSummary {
  CoreFix.summary(
    id, title: title ?? id, updatedAt: updatedAt, status: status, reqs: reqs, pin: pin,
    readOnly: readOnly, arch: arch, workspace: dir, permission: readOnly ? 1 : 4, editable: true,
    fail: fail, config: cfg)
}
func codexFields(
  model: String = "sample-balanced", effort: String = "high", label: String = "", extra: String = ""
) -> String {
  let effs = #"[{"reasoningEffort":"high"},{"reasoningEffort":"low"}]"#
  let opts =
    #"[{"id":"sample-balanced","isDefault":true,"supportedReasoningEfforts":\#(effs)},{"id":"sample-fast","supportedReasoningEfforts":\#(effs)}]"#
  return
    #""harness":"codex-native","agent_id":"clone","host_id":"demo-host","host_online":true,"runner_online":true,"labels":{"omnigent.wrapper":"codex-native-ui"\#(label.isEmpty ? "" : ",\(label)")},"reasoning_effort":"\#(effort)","model_override":"\#(model)","model_options":\#(opts)\#(extra.isEmpty ? "" : ",\(extra)")"#
}
func snap(_ fields: String) -> HttpRes { .json(TestJSON.session("conv_a", fields)) }
func claudeFields(_ mode: String = "default", agent: String = "claude") -> String {
  #""harness":"claude-native","agent_id":"\#(agent)","host_id":"demo-host","host_online":true,"runner_online":true,"labels":{"omnigent.wrapper":"claude-code-native-ui","omnigent.claude_native.permission_mode":"\#(mode)"}"#
}

extension ComposerStore {
  var err: CoreError? { lastError }
  var blk: Bool { isBlocked }
  var modeSel: String? { approvalModeMenu?.selected }
  var fileID: UInt64? { attachments.items.first?.id }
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
}
extension SessionListStore {
  var visIDs: [String] { visible.map(\.id) }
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
  let srv: Server
  let store: ConnectionStore
  let conv: ConversationStore
  let stream: ByteSink
  var comp: ComposerStore { conv.composer }
  init(srv: Server = Server(), fields: String = "", streams: FakeEventStreamTransport = .init())
    async throws
  {
    self.srv = srv
    srv.get(convA, snap(fields))
    srv.list("\(convA)/items", [])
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
  func dropPost() { srv.drop(evPath, method: "POST") }
  func failPost(_ status: UInt16 = 400) {
    srv.fail(evPath, method: "POST", status: status, detail: "no")
  }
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
    comp.addAtt()
    await comp.upload(try req(comp.fileID))
  }
  func postBodies() throws -> [[String: Any]] { try srv.bodies("POST", evPath) }
  var sent: [String] {
    srv.reqs(evPath, "POST").compactMap { reqItem in
      ((try? srv.body(reqItem))?["data"] as? [String: Any]).flatMap {
        ($0["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
      }
    }
  }
}

@Suite("Composer configuration, drafts, and mentions", .timeLimit(.minutes(1)))
struct ComposerConfigAndDraftsTests {
  @Test func smartRoutingHarnessOptimisticAndApprovalRecovery() async throws {
    let live = try await Live(fields: codexFields())
    let (comp, srv) = (live.comp, live.srv)
    srv.routes([
      "/v1/hosts": .json(
        #"{"hosts":[{"host_id":"demo-host","name":"Host","status":"online","configured_harnesses":{"claude-native":true}}]}"#
      ),
      "/v1/agents": TestJSON.list([
        #"{"id":"target","name":"Claude","harness":"claude-native","builtin":true}"#
      ]),
    ])
    await comp.loadConfiguration()
    func applyPatch(
      _ res: HttpRes, _ act: @escaping () async -> Void, _ mid: () async throws -> Void
    )
      async throws
    {
      srv.patch(convA, res)
      try await held(srv, convA, "PATCH", act, mid)
      srv.get(convA, res)
      try await live.settle()
    }
    try await applyPatch(
      snap(codexFields(extra: #""cost_control_mode_override":"on""#)),
      { await comp.setSmartRouting(true) }, { chk(comp.isApplyingConfiguration) })
    try await applyPatch(
      snap(codexFields(model: "sample-fast", effort: "low")),
      { await comp.selectModel("sample-fast") },
      { chk(comp.configuration?.modelOverride == "sample-fast", comp.isSmartRoutingOn) })
    let cancelled = Task { await comp.selectEffort("high") }
    cancelled.cancel()
    await cancelled.value
    let writes = srv.hits(convA, "PATCH")
    srv.fail(convA, method: "PATCH")
    try await held(
      srv, convA, "PATCH", { await comp.selectModel("sample-balanced") },
      {
        chk(comp.configuration?.modelOverride == "sample-balanced")
        comp.harnessReported(mode: "plan")
      })
    chk(
      comp.configuration?.modelOverride == "sample-fast",
      comp.configuration?.approvalMode == "plan",
      comp.configurationError != nil, srv.hits(convA, "PATCH") == writes + 1,
      await aok(
        { await comp.switchHarness(to: "target") }, comp.configuration?.harness == "codex-native"))
    let (switched, swPath) = (snap(claudeFields(agent: "target-clone")), "\(convA)/switch-agent")
    srv.post(swPath, switched)
    try await held(
      srv, swPath, "POST", { await comp.switchHarness(to: "target") },
      {
        chk(comp.isApplyingConfiguration)
        srv.get(convA, switched)
      })
    chk(comp.configurationError == nil, comp.configuration?.harness == "claude-native")
    try await applyPatch(
      snap(claudeFields("acceptEdits", agent: "target-clone")),
      { await comp.selectApprovalMode("acceptEdits") }, { chk(comp.modeSel == "acceptEdits") })
    srv.fail(convA, method: "PATCH")
    let (refuse, retry) = (
      srv.hold(convA, method: "PATCH"), Task { await comp.selectApprovalMode("plan") }
    )
    try await waitFor { refuse.arrivals == 1 }
    let reread = srv.hold(convA, method: "GET")
    chk(comp.modeSel == "plan")
    refuse.release()
    try await waitFor { comp.configuration?.approvalMode == "acceptEdits" }
    reread.release()
    await retry.value
    chk(comp.modeSel == "acceptEdits", comp.configurationError != nil)
    try await held(
      srv, convA, "GET", { await comp.loadConfiguration() },
      {
        var hdr = try req(live.conv.header)
        hdr.settings?.harness = "codex-native"
        hdr.settings?.wrapper = "codex-native-ui"
        live.conv.applyRows(2, [], hdr: hdr)
      })
    chk(comp.configuration == nil, comp.approvalModeMenu == nil, comp.configurationRevision == 1)
    let bare = try await Live(
      fields: codexFields(label: #""omnigent.codex_native.approval_mode":"full-access""#))
    let sec: (String, String) -> EventSection = {
      CoreFix.section($0, summary: $1, details: [("mode", $1)])
    }
    bare.conv.apply(
      revision: 90,
      change: .init(rows: [], header: nil, sections: [sec("permission", "acceptEdits")]))
    let gate = bare.srv.hold(convA, method: "GET")
    let (one, two) = (
      Task { await bare.comp.loadConfiguration() }, Task { await bare.comp.loadConfiguration() }
    )
    try await waitFor { gate.arrivals > 0 }
    chk(gate.arrivals == 1)
    bare.srv.list(
      "/v1/sessions", [#"{"id":"conv_a","title":"Cross","status":"running","created_at":1}"#])
    bare.store.refreshSessions()
    try await waitFor { bare.store.sessionList.sessionWithoutActivity("conv_a")?.title == "Cross" }
    gate.release()
    _ = await (one.value, two.value)
    chk(bare.comp.configurationError == nil, bare.comp.modeSel == "full-access")
    var cfg = CoreFix.config(
      agentID: "agent", harness: "codex-native", wrapper: "codex-native-ui", hostID: "host")
    bare.comp.configuration = cfg
    bare.conv.apply(
      revision: 91,
      change: .init(rows: [], header: nil, sections: [sec("approval", "approve-for-me")]))
    chk(bare.comp.modeSel == "approve-for-me")
    cfg.approvalMode = "full-access"
    bare.comp.configuration = cfg
    bare.conv.apply(
      revision: 92,
      change: .init(rows: [], header: nil, sections: [sec("approval", "approve-for-me")]))
    chk(bare.comp.modeSel == "full-access")
  }
  @Test func slashCommandsMentionsQuotesAndDraftArchive() async throws {
    let demo = try await demoSession()
    let (store, comp) = (demo.store, demo.conv.composer)
    defer { store.closeConversation(demo.id) }
    await comp.loadConfiguration()
    chk(
      Set(["help", "new"]).isSubset(of: comp.slashCommands.map(\.name)),
      await comp.sendText("/help") == .handled, comp.commandNotice?.contains("/new") == true,
      ok({ comp.dismissCommandNotice() }, comp.commandNotice == nil),
      await comp.sendText("/new") == .newSession, comp.text.isEmpty,
      await comp.sendText("/new now") == .handled)
    var searched: [String] = []
    comp.searchMentions = { qry in
      searched.append(qry)
      if qry == "bad" { throw CoreError.InvalidState(message: "offline") }
      return ["src/\(qry).swift"]
    }
    (comp.text, comp.text) = ("see @old", "see @ma")
    try await waitFor { comp.mentionCandidates == ["src/ma.swift"] }
    comp.text = "see @bad"
    try await waitFor { comp.mentionProblem != nil }
    chk(searched == ["ma", "bad"], comp.mentionCandidates.isEmpty)
    (comp.text, comp.text) = ("see ", "About this:")
    comp.quote("line one\nline two")
    comp.text = "Why?"
    let exp = "About this:\n\n> line one\n> line two\n\nWhy?"
    chk(
      comp.mentionProblem == nil, comp.draftMessage == exp,
      ok({ comp.queueDraft() }, comp.qItems.last?.text == exp), comp.quotes.isEmpty,
      ok({ comp.quote("x") }, ok({ comp.removeQuote(at: 0) }, comp.quotes.isEmpty)))
    for (inp, res): (String, String?) in [
      ("@", ""), ("look at @src/Ma", "src/Ma"), ("mail me@example", nil),
      ("@old\u{2003}@新/🪴", "新/🪴"), ("@src/@nested", nil),
    ] { chk(ComposerStore.mentionQuery(in: inp) == res) }
    let ent: (String, Bool) -> MentionEntry = { .init(path: $0, isDirectory: $1) }
    let list = [ent("src/z.swift", false), ent("src/model", true), ent("src/main.swift", false)]
    chk(
      ComposerStore.mentionRows(query: "src/", listing: list) == [
        "src/model/", "src/main.swift", "src/z.swift",
      ],
      ComposerStore.mentionRows(
        query: "src/ma", listing: list,
        matches: [ent("src/main.swift", false), ent("docs/main.md", false)]) == ["src/main.swift"])
    try await withTempDir("draft-archive") { dir in
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let (acct, file) = (try req(store.connectedServer?.accountId), dir.appending(path: "d.json"))
      try Data(#"{"\#(acct)":{"conv_old":"plain"}}"#.utf8).write(to: file)
      let arch = ComposerDraftArchive(fileURL: file)
      let draft = SavedDraft(
        text: "reply", quotes: [.init(before: "", text: "a quote")], mentions: ["docs/"])
      for (sid, val) in [
        ("conv_new", draft),
        ("conv_q", SavedDraft(text: " ", quotes: [.init(before: "", text: "q")])),
        ("conv_old", SavedDraft(text: "  ")),
      ] { arch.record(val, account: acct, session: sid) }
      arch.flush()
      let rep = ComposerDraftArchive(fileURL: file)
      store.draftArchive = rep
      let blk = dir.appending(path: "blocker")
      try Data().write(to: blk)
      let broken = ComposerDraftArchive(
        fileURL: blk.appending(path: "d.json"), saveDelay: .milliseconds(1))
      var reported: [String] = []
      broken.record(SavedDraft(text: "hello"), account: "a", session: "s") { reported.append($0) }
      try await waitFor { broken.lastError != nil }
      chk(
        arch.lastError == nil, rep.draft(account: acct, session: "conv_new") == draft,
        rep.sessions(account: acct) == ["conv_new", "conv_q"],
        draft.message == "> a quote\n\nreply",
        reported.count == 1, try store.conv("conv_new").composer.text == "reply")
      store.closeConversation("conv_new")
      try req(store.core).updateComposer(sessionId: "conv_new", text: "typed since")
      chk(try store.conv("conv_new").composer.text != "reply")
      let wFile = dir.appending(path: "w.json")
      let ((started, signal), resume) = (
        AsyncStream<Bool>.makeStream(), DispatchSemaphore(value: 0)
      )
      let wArch = ComposerDraftArchive(fileURL: wFile, saveDelay: .milliseconds(1)) { drafts, url in
        if drafts["a"]?["s"]?.text == "first" {
          signal.yield(Thread.isMainThread)
          guard resume.wait(timeout: .now() + 5) == .success else { return "timeout" }
          return "superseded"
        }
        return ComposerDraftArchive.writeFile(drafts, to: url)
      }
      var errs: [String] = []
      wArch.record(SavedDraft(text: "first"), account: "a", session: "s") { errs.append($0) }
      var iter = started.makeAsyncIterator()
      chk(await iter.next() == false)
      let last = SavedDraft(text: "last", quotes: [.init(before: "r", text: "q")], mentions: ["d/"])
      wArch.record(last, account: "a", session: "s")
      resume.signal()
      wArch.flush()
      wArch.record(SavedDraft(text: "next"), account: "a", session: "other")
      try await waitFor {
        ComposerDraftArchive(fileURL: wFile).draft(account: "a", session: "other")?.text == "next"
      }
      chk(
        ComposerDraftArchive(fileURL: wFile).draft(account: "a", session: "s") == last, errs.isEmpty
      )
    }
  }
}

private let supSrv = "https://omnigent.example.com/api/2.0/omnigent"
private func makeCard(
  _ id: String, kind: DecisionKind = .approval, feedback: Bool = false, done: Bool = false
) -> DecisionCard {
  .init(
    id: id, carryingSessionId: "parent", targetSessionId: "parent",
    title: "Run `rm -rf /Users/me/build`?", detail: "Bash in /Users/me", message: "secret plan",
    toolInput: #"Bash({"command":"rm -rf /Users/me/build"})"#, kind: kind,
    permissions: PermissionOptions(
      allowAllEdits: false, allowAutoMode: false, permissionDirectories: ["/Users/me"],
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
// swiftlint:disable async_without_await
private final class FakeDecisionSource: SupervisionDecisionSource {
  var supervisedServerURL: String? = supSrv
  var pending: [String: [DecisionCard]] = [:]
  var resolved: [(String, DecisionResponse)] = []
  func pendingDecisions(sessionID: String) async throws(SupervisionError) -> [DecisionCard] {
    pending[sessionID] ?? []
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
  private func pay(sid: String = "parent", dec: String? = "d1") -> Pay {
    .init(
      serverURL: supSrv, sessionID: sid, openSessionID: "parent", decisionID: dec, kind: .approval)
  }
  @Test func contentPrivacyPayloadsRoutingAndLedger() async throws {
    let dec: (DecisionCard, String) -> SupervisionContent = {
      .decision($0, serverURL: supSrv, sessionID: $1, openSessionID: "parent", sessionTitle: "Auth")
    }
    let (reqCard, two) = (makeCard("d1"), dec(makeCard("d2", kind: choice(["x"])), "child-b"))
    let (content, via) = (dec(reqCard, "child-a"), dec(reqCard, "parent"))
    let turn = SupervisionContent.turnEnded(
      .completed, serverURL: supSrv, sessionID: "parent", sessionTitle: "Auth")
    let shown = content.title + content.body
    let vals = (content.payload.userInfo["omnigent"] as? [String: any Sendable]) ?? [:]
    chk(
      content.title == "Auth",
      ["secret plan", "/Users", "rm -rf"].allSatisfy { !shown.contains($0) },
      !vals.values.contains { "\($0)".contains("rm -rf") || "\($0)".contains("/Users") },
      content.threadIdentifier == two.threadIdentifier,
      content.threadIdentifier == turn.threadIdentifier, content.identifier != two.identifier,
      via.identifier == content.identifier, two.payload.kind == .question,
      SupervisionCategory.update.actions.isEmpty)
    for (card, exp) in [
      (makeCard("a"), SupervisionCategory.approval),
      (makeCard("a", feedback: true), .approvalWithReply),
      (makeCard("a", kind: choice([])), .question),
      (makeCard("a", kind: .form(fields: [makeField("why")])), .question),
      (makeCard("a", kind: .form(fields: [makeField("a"), makeField("b")])), .update),
      (makeCard("a", kind: .form(fields: [makeField("pw", secret: true)])), .update),
      (makeCard("a", kind: .unsupported(reason: "", externalUrl: nil)), .update),
    ] { chk(SupervisionCategory.of(card) == exp) }
    let (orig, noDec) = (pay(), pay(sid: "child", dec: nil))
    chk(
      try Pay(userInfo: orig.userInfo) == orig, try Pay(context: orig.context) == orig,
      noDec.context["decision_id"] == nil, try Pay(context: noDec.context) == noDec)
    for (key, val) in [("version", 2 as Any?), ("session_id", "../etc"), ("server_url", nil)] {
      var map = orig.userInfo["omnigent"] as? [String: Any] ?? [:]
      map[key] = val
      #expect(throws: SupervisionError.self) { _ = try Pay(userInfo: ["omnigent": map]) }
    }
    let (chCard, fCard) = (
      makeCard("c", kind: choice(["Sessions", "Approvals first"])),
      makeCard("f", kind: .form(fields: [makeField("why")]))
    )
    for (card, txt, exp) in [
      (
        makeCard("a", feedback: true), " Use tests ",
        DecisionResponse.declineWithFeedback(feedback: "Use tests")
      ),
      (chCard, "approvals FIRST", .answer(value: "Approvals first")),
      (chCard, "1", .answer(value: "Sessions")),
      (fCard, "because", .form(values: ["why": .text(value: "because")])),
    ] { chk(try SupervisionReply.response(for: card, text: txt) == exp) }
    for (card, txt, exp) in [
      (chCard, "3", SupervisionError.replyDoesNotMatch), (fCard, "  ", .emptyReply),
      (makeCard("a"), "no", .actionNotOffered),
    ] { #expect(throws: exp) { _ = try SupervisionReply.response(for: card, text: txt) } }
    let src = FakeDecisionSource()
    src.pending["parent"] = [makeCard("d1"), makeCard("d2")]
    let runAct: (SupervisionAction, String?) async throws -> DecisionResponse = {
      try await Router.perform($0, text: nil, payload: self.pay(dec: $1), source: src)
    }
    chk(try await runAct(.approve, "d1") == .approve, try await runAct(.deny, "d2") == .decline)
    src.resolved = []
    for (cards, decID, url, exp) in [
      (
        [makeCard("d1", done: true)], "d1" as String?, supSrv as String?,
        SupervisionError.requestGone
      ),
      ([makeCard("d1", kind: choice(["a"]))], "d1", supSrv, .actionNotOffered),
      ([makeCard("d1")], "d1", "https://other.example.com", .notConnected),
    ] {
      (src.pending["parent"], src.supervisedServerURL) = (cards, url)
      await #expect(throws: exp) { _ = try await runAct(.approve, decID) }
    }
    src.supervisedServerURL = supSrv + "/"
    chk(try await runAct(.approve, "d1") == .approve, src.resolved.count == 1)
    let prefs = SupervisionPreferences(defaults: try scratchDefaults())
    src.pending["child"] = [
      makeCard("d1"), makeCard("q1", kind: choice(["a"])), makeCard("done", done: true),
    ]
    let fetch: (String, any SupervisionDecisionSource) async throws -> [SupervisionContent] = {
      try await SupervisionNotifier.decisions(
        in: $0, openSessionID: $0, sessionTitle: nil, source: $1, isEnabled: prefs.isEnabled)
    }
    let items = try await fetch("child", src)
    var ledger = SupervisionLedger()
    let (first, second) = (items.filter { ledger.admit($0) }, items.filter { ledger.admit($0) })
    ledger.forget(items[0])
    prefs.set(.question, enabled: false)
    let filt = try await fetch("child", src)
    prefs.set(.question, enabled: true)
    let store = try await PreviewData.connectedDemoStore()
    let demoApp = try req(try await fetch("demo-design", store).first)
    try await Router.perform(.approve, text: nil, payload: demoApp.payload, source: store)
    await #expect(throws: SupervisionError.requestGone) {
      try await Router.perform(.approve, text: nil, payload: demoApp.payload, source: store)
    }
    let ques = try req(try await fetch("demo-question", store).first)
    chk(
      items.map(\.payload.decisionID) == ["d1", "q1"], first.count == 2, second.isEmpty,
      ledger.admit(items[0]), filt.map(\.payload.decisionID) == ["d1"],
      try await Router.perform(.reply, text: "2", payload: ques.payload, source: store)
        == .answer(value: "Approvals first"))
  }
}

@Suite("Design request outbox") struct DesignRequestOutboxTests {
  private typealias Copy = DesignRequestOutbox.Copy
  final class Sender {
    var (running, sent, hangs) = (Set<String>(), [String](), false)
    var fails: [any Error] = []
    var signedIn: DesignOutboxOwner? = DesignRequestOutboxTests.ada
    func outbox(storage: DesignOutboxStorage? = nil, now: @escaping () -> Date = Date.init)
      -> DesignRequestOutbox
    {
      var timing = DesignRequestOutbox.Timing(poll: .milliseconds(5), turnStart: .milliseconds(30))
      (timing.slow, timing.stalled) = (.milliseconds(20), .milliseconds(80))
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
    out: @escaping (DesignOutboxOutcome) -> Void = { _ in }
  ) -> UUID {
    box.queue(
      .init(tool: .annotate, label: text, text: text, files: [Self.shot]), to: sid, outcome: out)
  }
  @Test func queueOrderingFailuresStallUploadAndPersistence() async throws {
    let snd = Sender()
    snd.running = ["conv_a"]
    let box = snd.outbox()
    var outs: [DesignOutboxOutcome] = []
    queue(box, "Bigger") { outs.append($0) }
    try await Task.sleep(for: .milliseconds(30))
    chk(snd.sent.isEmpty, box.requests(in: "conv_a").first?.status == .waiting)
    snd.running = []
    try await waitFor { outs == [.sent] }
    for (txt, sid) in [("First", "conv_a"), ("Second", "conv_a"), ("Elsewhere", "conv_b")] {
      queue(box, txt, sid: sid)
    }
    try await waitFor { snd.sent.count == 4 }
    chk(try req(snd.sent.firstIndex(of: "Second")) > (try req(snd.sent.firstIndex(of: "First"))))
    func checkFail(
      _ txt: String, _ copy: String, retry: Bool = true, after: () -> Void = {},
      beforeRetry: () -> Void = {}
    ) async throws {
      var res: [DesignOutboxOutcome] = []
      let id = queue(box, txt) { res.append($0) }
      after()
      try await waitFor { !res.isEmpty }
      chk(res == [.failed(copy)])
      if retry {
        beforeRetry()
        box.retry(id)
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
      "ForAda", Copy.accountChanged, after: { (snd.signedIn, snd.running) = (Self.grace, []) },
      beforeRetry: { snd.signedIn = Self.ada })
    snd.hangs = true
    var sOuts: [DesignOutboxOutcome] = []
    let first = queue(box, "Stall1") { sOuts.append($0) }
    queue(box, "Stall2")
    try await waitFor { box.requests.first?.isSlow == true }
    try await waitFor { sOuts == [.failed(Copy.stalled)] }
    snd.hangs = false
    try await waitFor { snd.sent.last == "Stall2" && box.requests.count == 1 }
    box.remove(first)
    let live = try await Live()
    live.accept()
    live.allowUpload()
    live.comp.text = "my own draft"
    var coreOut: [DesignOutboxOutcome] = []
    queue(DesignRequestOutbox(connection: live.store), "Make it red") { coreOut.append($0) }
    try await waitFor { coreOut == [.sent] }
    chk(live.sent == ["Make it red"], live.comp.text == "my own draft")
    try await withTempDir("design-outbox") { dir in
      var now = Date(timeIntervalSince1970: 1_800_000_000)
      let stor = DesignOutboxStorage(folder: dir) { now }
      snd.running = ["conv_a"]
      queue(snd.outbox(storage: stor, now: { now }), "Rounder")
      let after = snd.outbox(storage: stor, now: { now })
      after.restoreSaved()
      let rest = try req(after.requests.first)
      snd.running = []
      try await Task.sleep(for: .milliseconds(20))
      chk(rest.status == .failed(Copy.restored, canRetry: true), snd.sent.last != "Rounder")
      after.retry(rest.id)
      try await waitFor { snd.sent.last == "Rounder" && after.requests.isEmpty }
      snd.running = ["conv_a"]
      let other = DesignOutboxOwner(server: "https://other.example.org", account: "ada")
      for (owner, shift, label) in [(Self.ada, 0.0, "Old"), (other, 3_600.0, "Elsewhere")] {
        (now, snd.signedIn) = (now + shift, owner)
        queue(snd.outbox(storage: stor, now: { now }), label)
      }
      now += DesignOutboxStorage.lifetime
      let restoreAs: (DesignOutboxOwner) -> [String] = { owner in
        snd.signedIn = owner
        let rBox = snd.outbox(storage: stor, now: { now })
        rBox.restoreSaved()
        return rBox.requests.map(\.text)
      }
      chk(restoreAs(Self.ada).isEmpty, restoreAs(other) == ["Elsewhere"])
    }
  }
}
