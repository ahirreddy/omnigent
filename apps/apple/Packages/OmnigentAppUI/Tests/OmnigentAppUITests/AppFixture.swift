import AppKit
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentServices
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Synchronization
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

typealias ExternalURLOpener = OmnigentAppUI.ExternalURLOpener
typealias Screen = OffscreenWindow<NSView>
typealias Dest = SidebarDestination
typealias Disp = SessionDisplayOptions
typealias Groups = SessionTabGroups
typealias UIRow = OmnigentUIComponents.Row
typealias UISummary = OmnigentUIComponents.SessionSummary
typealias CoreSummary = OmnigentCoreFFI.SessionSummary

nonisolated let localBase = "http://127.0.0.1:6767"
nonisolated func req<Val>(_ val: Val?, sourceLocation: SourceLocation = #_sourceLocation) throws
  -> Val
{ try #require(val, sourceLocation: sourceLocation) }
nonisolated func testURL(_ raw: String) throws -> URL { try req(URL(string: raw)) }
func chat(_ sid: String = "s1") -> AppTabContent { .chat(sessionID: sid) }
func term(_ sid: String = "s1", _ tid: String = "t1") -> AppTabContent {
  .terminal(sessionID: sid, terminalID: tid)
}
func side(_ sid: String = "s1", _ row: String = "r") -> AppTabContent {
  .sideChat(sessionID: sid, rowID: row)
}
func web() -> AppTabContent { .browser(browserID: UUID()) }
func chk(_ flags: Bool..., sourceLocation: SourceLocation = #_sourceLocation) {
  for ok in flags { #expect(ok, sourceLocation: sourceLocation) }
}
@discardableResult func run<Val>(_ val: Val, _ act: (Val) throws -> Void) rethrows -> Val {
  try act(val)
  return val
}
func mod<Val>(_ val: Val, _ edit: (inout Val) throws -> Void) rethrows -> Val {
  var copy = val
  try edit(&copy)
  return copy
}

final class Opened {
  var (urls, sessions) = ([] as [URL], [] as [String])
  var (files, reports, succeeds) = ([] as [String], [] as [String], true)
  var opener: ExternalURLOpener {
    ExternalURLOpener { [self] url in
      urls.append(url)
      return succeeds
    }
  }
}

@Observable final class WindowSelection {
  var page: Dest?
  init(_ page: Dest? = nil) { self.page = page }
  var binding: NativeValue<Dest?> { .init(get: { self.page }, set: { self.page = $0 }) }
}

func connectedDemo() async throws -> ServerSession {
  SystemSideEffects.install()
  let sess = try ServerSession.demo()
  await sess.connection.connect(serverURL: ServerSession.demoServerURL)
  #expect(sess.isSignedIn, "phase: \(sess.connection.phase)")
  await wait("demo") { sess.connection.sessionList.isLoaded }
  return sess
}
nonisolated func threeSessionServer() -> AppServer {
  let (srv, ids) = (newSessionServer(), ["conv_a", "conv_b", "conv_c"])
  let rows = ids.enumerated().map {
    sessionRow($1, host: "mac", workspace: "/work/\($1)", updatedAt: Int64(30 - $0))
  }
  srv.list("/v1/sessions", rows)
  for (idx, id) in ids.enumerated() { srv.json("/v1/sessions/\(id)", rows[idx]) }
  return srv
}
func sendHeartbeat(to opened: OpenedEventStream) {
  opened.sink.response(
    status: 200, headers: [.init(name: "Content-Type", value: "text/event-stream")])
  opened.sink.chunk(
    bytes: Data("event: session.heartbeat\ndata: {\"type\":\"session.heartbeat\"}\n\n".utf8))
}
func signedInSession(_ srv: AppServer) async throws -> ServerSession {
  ServerSession(
    connection: try await signedInStore(srv, listLoaded: true),
    opener: ExternalURLOpener { _ in true })
}
func connectedView(_ sess: ServerSession, _ sel: WindowSelection) -> ConnectedServerView {
  ConnectedServerView(
    session: sess, selection: sel.binding, sidebar: SidebarModel(),
    opener: ExternalURLOpener { _ in true }, openInNewWindow: nil, serverSwitching: nil)
}

nonisolated final class AppServer: Sendable {
  private final class Store: Sendable {
    let lock = Mutex<([String: HttpResponse], [String: RouteGate])>(([:], [:]))
  }
  private let store = Store()
  let http: FakeHttpTransport
  init() {
    let store = store
    http = FakeHttpTransport { req throws(TransportError) in
      let path = URLComponents(string: req.url)?.path ?? ""
      let key = "\(req.method) \(path)"
      if let gate = store.lock.withLock({ $0.1[key] ?? $0.1[path] }) { await gate.pass() }
      return store.lock.withLock { $0.0[key] ?? $0.0[path] }
        ?? .json(#"{"detail":"not found"}"#, status: 404)
    }
    routeGet([
      "/.well-known/omnigent.json": ManifestFixtures.localNoAuth,
      "/v1/info": #"{"single_user":true,"accounts_enabled":false}"#,
      "/v1/me": #"{"user_id":"local"}"#,
      "/v1/sessions": #"{"object":"list","data":[],"has_more":false}"#,
    ])
  }
  private func key(_ url: String, _ verb: String?) -> String { (verb.map { "\($0) " } ?? "") + url }
  func route(_ url: String, method: String? = nil, _ res: HttpResponse) {
    store.lock.withLock { $0.0[key(url, method)] = res }
  }
  func json(_ url: String, _ raw: String, _ num: Int = 200) { json(url, nil, raw, num) }
  func json(_ url: String, _ verb: String?, _ raw: String, _ num: Int = 200) {
    route(url, method: verb, .json(raw, status: UInt16(num)))
  }
  func post(_ url: String, _ raw: String = "{}", _ num: Int = 200) { json(url, "POST", raw, num) }
  func patch(_ url: String, _ raw: String = "{}", _ num: Int = 200) { json(url, "PATCH", raw, num) }
  func put(_ url: String, _ raw: String = "{}", _ num: Int = 200) { json(url, "PUT", raw, num) }
  func del(_ url: String, _ raw: String = "{}", _ num: Int = 200) { json(url, "DELETE", raw, num) }
  func err(_ url: String, method: String? = nil, _ msg: String = "nope", _ num: Int = 422) {
    json(url, method, #"{"detail":"\#(msg)"}"#, num)
  }
  func info(_ extra: String) {
    json(
      "/v1/info",
      #"{"single_user":true,"accounts_enabled":false\#(extra.isEmpty ? "" : "," + extra)}"#)
  }
  func list(_ url: String, _ items: [String], extra: String = "") {
    json(
      url, #"{"object":"list","data":[\#(items.joined(separator: ","))],"has_more":false\#(extra)}"#
    )
  }
  func data(_ url: String, _ items: [String]) {
    json(url, #"{"data":[\#(items.joined(separator: ","))],"has_more":false}"#)
  }
  func routeGet(_ map: [String: String]) { for (url, raw) in map { json(url, raw) } }
  func routePost(_ map: [String: String]) { for (url, raw) in map { post(url, raw) } }
  func routeAll(_ map: [String: String]) {
    for (spec, raw) in map {
      let parts = spec.split(separator: " ", maxSplits: 1)
      if parts.count == 2 {
        json(String(parts[1]), String(parts[0]), raw)
      } else {
        json(spec, nil, raw)
      }
    }
  }
  func hold(_ path: String, method: String? = nil) -> RouteGate {
    let gate = RouteGate()
    store.lock.withLock { $0.1[key(path, method)] = gate }
    return gate
  }
  func requests(_ verb: String, _ path: String) -> [HttpRequest] {
    http.requests.filter { $0.method == verb && URLComponents(string: $0.url)?.path == path }
  }
  func has(_ verb: String, _ path: String) -> Bool { !requests(verb, path).isEmpty }
  func count(_ verb: String, _ path: String) -> Int { requests(verb, path).count }
  private func bodies(_ verb: String, _ path: String) throws -> [[String: Any]] {
    try requests(verb, path).map {
      try req(try JSONSerialization.jsonObject(with: try req($0.body)) as? [String: Any])
    }
  }
  func patched(_ path: String) throws -> [[String: Any]] { try bodies("PATCH", path) }
  func posted(_ path: String) throws -> [[String: Any]] { try bodies("POST", path) }
  func lastPost(_ path: String) throws -> [String: Any] { try req(try posted(path).last) }
  func lastPatch(_ path: String) throws -> [String: Any] { try req(try patched(path).last) }
}

func makeClientCore(
  http: any HttpTransport, streams: FakeEventStreamTransport = FakeEventStreamTransport(),
  scheduler: any Scheduler = TaskScheduler(),
  secureStore: InMemorySecureStore = InMemorySecureStore(),
  config: HostConfig = HostConfig(urlPolicy: .development, oidcRedirect: .none)
) throws -> ClientCore {
  try ClientCore(
    http: http, streams: streams, sockets: FakeWebSocketTransport(), clock: SystemClock(),
    scheduler: scheduler, secureStore: secureStore, entropy: FixedEntropySource(), config: config)
}
func signedInStore(
  _ srv: AppServer, url: String = localBase,
  streams: FakeEventStreamTransport = FakeEventStreamTransport(), listLoaded: Bool = false
) async throws -> ConnectionStore {
  SystemSideEffects.install()
  let store = ConnectionStore(core: try makeClientCore(http: srv.http, streams: streams))
  await store.connect(serverURL: url)
  #expect(store.isSignedIn, "phase: \(store.phase)")
  if let pages = store.pages {
    await wait("offered") { pages.offered != nil || pages.offeredError != nil }
  }
  if listLoaded { await wait("list") { store.sessionList.isLoaded } }
  return store
}
func wait(_ desc: String = "", timeout: Duration = .seconds(5), _ cond: () -> Bool) async {
  if await !MainLoop.waitUntil(timeout: timeout, cond) { Issue.record("timed out: \(desc)") }
}
func notifies(_ read: () -> Void, _ edit: () -> Void) -> Bool {
  observationNotifies(read, when: edit)
}
func openWin(_ view: NSView, _ wid: CGFloat = 1000, _ hgt: CGFloat = 800) -> Screen {
  OffscreenWindow(view, width: wid, height: hgt)
}
func menuTitles(_ menu: NSMenu) -> [String] {
  menu.items.flatMap { [$0.title] + ($0.submenu.map(menuTitles) ?? []) }
}

private func findAXCenter<Content>(
  in screen: OffscreenWindow<Content>, matchID: String? = nil, matchAny: String? = nil
) throws -> CGPoint {
  let (win, root) = (screen.activeWindow, try req(screen.activeWindow.contentView))
  var pending: [Any] = matchID != nil ? [root] : Array(screen.allViews.reversed())
  var seen = Set<ObjectIdentifier>()
  while let next = pending.popLast() {
    guard let obj = next as? NSObject, seen.insert(ObjectIdentifier(obj)).inserted else { continue }
    func attr(_ key: String) -> Any? {
      obj.responds(to: NSSelectorFromString(key)) ? obj.value(forKey: key) : nil
    }
    var found: CGRect?
    if let matchID {
      if attr("accessibilityIdentifier") as? String == matchID {
        found = (attr("accessibilityFrame") as? NSValue)?.rectValue
      }
      pending.append(contentsOf: attr("accessibilityChildren") as? [Any] ?? [])
    } else if let matchAny, let elem = obj as? any NSAccessibilityProtocol & NSObject {
      let vals = [
        elem.accessibilityIdentifier() ?? "", elem.accessibilityLabel() ?? "",
        elem.accessibilityValue().map { "\($0)" } ?? "",
      ]
      if vals.contains(matchAny) { found = elem.accessibilityFrame() }
      pending.append(contentsOf: (elem.accessibilityChildren() ?? []).reversed())
    }
    if let screenRect = found {
      let rect = root.convert(win.convertFromScreen(screenRect), from: nil)
      if matchID != nil || !rect.isEmpty { return CGPoint(x: rect.midX, y: rect.midY) }
    }
  }
  throw OffscreenWindowError.notFound(matchID ?? matchAny ?? "")
}

extension OffscreenWindow {
  @discardableResult func wait(
    _ desc: String = "", timeout: Duration = .seconds(5), _ cond: () -> Bool
  ) async -> Self {
    if await !waitUntil(timeout: timeout, cond) { Issue.record("timed out: \(desc)") }
    return self
  }
  @discardableResult func expectShows(_ texts: String..., timeout: Duration = .seconds(5))
    async throws -> Self
  {
    for text in texts {
      if try await !waitUntil(timeout: timeout, idleRecheck: .milliseconds(50), { try shows(text) })
      {
        Issue.record("missing \(text) in \(try shownText().prefix(60))")
      }
    }
    return self
  }
  @discardableResult func waitHidden(_ text: String, timeout: Duration = .seconds(5)) async -> Self
  { await wait("hide \(text)", timeout: timeout) { (try? shows(text)) == false } }
  @discardableResult func pause(_ time: Duration = .milliseconds(60)) async -> Self {
    await settleTasks(limit: time)
    return self
  }
  @discardableResult func ret() throws -> Self {
    try OmnigentAppUITests.run(self) { try $0.press(keyCode: 36, characters: "\r") }
  }
  @discardableResult func send(_ txt: String) throws -> Self {
    try OmnigentAppUITests.run(self) { try $0.type(txt) }
  }
  @discardableResult func tapCtrl(_ idx: Int) throws -> Self {
    try OmnigentAppUITests.run(self) { try $0.clickControl(at: idx) }
  }
  @discardableResult func check(_ txt: String, _ want: Bool = true) throws -> Self {
    try OmnigentAppUITests.run(self) {
      let ok = try $0.shows(txt)
      #expect(ok == want)
    }
  }
  func view<ViewType: NSView>(visible: Bool = true, _ match: (ViewType) -> Bool = { _ in true })
    -> ViewType?
  {
    allViews.compactMap { $0 as? ViewType }.first {
      (!visible || !$0.isHiddenOrHasHiddenAncestor) && match($0)
    }
  }
  func menu(at point: CGPoint, offering title: String) async throws -> NSMenu {
    let deadline = ContinuousClock.now + .seconds(5)
    while true {
      do {
        let opened = try openMenu(point)
        if menuTitles(opened).contains(title) { return opened }
        throw OffscreenWindowError.notFound(title)
      } catch let err as OffscreenWindowError {
        guard ContinuousClock.now < deadline else { throw err }
      }
      await pause()
    }
  }
  @discardableResult func pick(_ title: String, at point: CGPoint) async throws -> Self {
    try choose(title, in: try await menu(at: point, offering: title))
    return self
  }
  @discardableResult func pick(_ title: String, from id: String) async throws -> Self {
    try await pick(title, at: try center(of: id))
  }
  func center(of id: String) throws -> CGPoint {
    let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
    _ = unsafe NSApp.perform(setter, with: true, with: "AXEnhancedUserInterface")
    defer { _ = unsafe NSApp.perform(setter, with: false, with: "AXEnhancedUserInterface") }
    settle(0.2)
    let deadline = Date().addingTimeInterval(2)
    var point = try findAXCenter(in: self, matchID: id)
    while Date() < deadline {
      settle(0.03)
      let latest = try findAXCenter(in: self, matchID: id)
      if latest == point { break }
      point = latest
    }
    return point
  }
  @discardableResult func clickID(_ id: String) throws -> Self {
    try OmnigentAppUITests.run(self) { try $0.click(try $0.center(of: id)) }
  }
  @discardableResult func clickText(_ name: String) throws -> Self {
    try OmnigentAppUITests.run(self) { try $0.click(try findAXCenter(in: $0, matchAny: name)) }
  }
  func lastControl() throws -> CGPoint {
    let box = try req(controlFrames.last)
    return CGPoint(x: box.midX, y: box.midY)
  }
}

extension TabStore {
  func pick(_ id: String) -> Self { run(self) { $0.select(id) } }
  func drop(_ id: String) -> Self { run(self) { $0.close(id) } }
  func put(_ id: String, _ side: TabPane) -> Self { run(self) { $0.show(id, in: side) } }
  func pin(_ id: String, _ flag: Bool = true) -> Self { run(self) { $0.setPinned(id, flag) } }
  func shift(_ id: String, _ pos: Int) -> Self { run(self) { $0.move(id, to: pos) } }
  func split(_ id: String, _ axis: TerminalSplitAxis) -> Self {
    run(self) { $0.splitPane(id, axis: axis) }
  }
  func tile(_ flag: Bool) -> Self { run(self) { $0.setTilingEnabled(flag) } }
  func tog() -> Self { run(self) { $0.toggleSplit() } }
  func foc(_ side: TabPane) -> Self { run(self) { $0.focus(side) } }
  func req(_ id: String) -> Self { run(self) { $0.requestClosePane(id) } }
}

extension SessionTabGroups {
  func visit(_ dest: Dest) -> Self { run(self) { $0.show(dest) } }
  func back() -> Self { run(self) { $0.goBack() } }
  func fwd() -> Self { run(self) { $0.goForward() } }
  func drop(_ ids: Set<String>) -> Self { run(self) { $0.removeSessions(ids) } }
  func grid(_ sid: String, _ ref: String, _ edge: TabPaneEdge) -> Self {
    run(self) { $0.gridSplit(sid, beside: ref, edge: edge) }
  }
  func focus(_ sid: String) -> Self { run(self) { $0.focusGridCell(sid) } }
  func dropCell(_ sid: String) -> Self { run(self) { $0.removeGridCell(sid) } }
  func moveCell(_ sid: String, _ ref: String, _ edge: TabPaneEdge? = nil) -> Self {
    run(self) { $0.moveGridCell(sid, beside: ref, edge: edge) }
  }
}

extension ConversationStore {
  @discardableResult func setHeader(_ hdr: SessionHeader, rev: UInt64? = nil) -> Self {
    apply(revision: rev ?? revision + 1, change: .init(rows: [], header: hdr, sections: nil))
    return self
  }
  @discardableResult func setSections(_ secs: [EventSection], rev: UInt64? = nil) -> Self {
    apply(revision: rev ?? revision + 1, change: .init(rows: [], header: nil, sections: secs))
    return self
  }
  @discardableResult func patch(_ ops: RowOp...) -> Self { patch(ops) }
  @discardableResult func patch(_ ops: [RowOp]) -> Self {
    apply(revision: revision + 1, change: .init(rows: ops, header: nil, sections: nil))
    return self
  }
}

enum Fix {
  static func store(header: SessionHeader? = nil, rows: [OmnigentCoreFFI.Row] = []) async throws
    -> ConversationStore
  {
    let conn = try await signedInStore(AppServer())
    let store = ConversationStore(sessionID: "conv", core: try req(conn.core))
    let ops = rows.enumerated().map { RowOp.insert(index: UInt32($0.offset), row: $0.element) }
    store.apply(revision: 1, change: .init(rows: ops, header: header, sections: []))
    store.hydrated()
    return store
  }
  static func settings(
    agentID: String = "agent", harness: String? = "claude-sdk", wrapper: String? = nil,
    hostID: String? = "host", hostOnline: Bool = true, runnerBound: Bool = true
  ) -> SessionSettings {
    .init(
      agentId: agentID, harness: harness, wrapper: wrapper, modelOverride: .notReported,
      baseModel: nil, reasoningEffort: .notReported, modelOptions: [], hostId: hostID,
      hostOnline: hostOnline, runnerOnline: hostOnline, runnerBound: runnerBound,
      hostResumable: nil, parentId: nil, sideChatSourceId: nil, routingMode: nil)
  }
  static func header(
    id: String = "conv", settings: SessionSettings? = nil, status: TurnStatus = .idle,
    permission: Int64? = nil
  ) -> SessionHeader {
    .init(
      id: id, title: "", status: status, readOnly: false, archived: false,
      workspaceFilesAllowed: true, permissionLevel: permission, failureMessage: nil,
      settings: settings)
  }
  static func section(_ id: String, summary: String = "", details: [(String, String)] = [])
    -> EventSection
  {
    .init(
      id: id, title: id, summary: summary,
      details: details.map { DetailSection(id: $0.0, title: $0.0, text: $0.1, isCode: false) },
      sessionId: nil)
  }
  static func row(
    _ id: String, _ text: String, role: RowRole = .user, activity: Activity? = nil,
    createdAt: Int64? = nil
  ) -> OmnigentCoreFFI.Row {
    .init(
      id: id, role: role, text: text, isStreaming: false, activity: activity, attachments: [],
      callId: nil, responseId: nil, interrupted: false, author: nil, agent: nil,
      createdAt: createdAt, isEphemeral: false, isActivityOnly: false)
  }
  static func configuration(
    agentID: String = "agent", harness: String? = "claude-sdk", wrapper: String? = nil,
    hostID: String? = "host", unreported: Bool = false
  ) -> SessionConfiguration {
    .init(
      agentId: agentID, harness: harness, wrapper: wrapper, modelOverride: nil, baseModel: nil,
      effort: nil, modelReported: unreported ? nil : true, effortReported: unreported ? nil : true,
      models: [], hostId: hostID, hostOnline: true, runnerOnline: true, runnerBound: true,
      hostResumable: nil, parentId: nil, routingMode: nil)
  }
  static func summary(
    _ id: String, title: String = "", updatedAt: Int64 = 0, workspace: String = "",
    agentName: String = "", permission: Int64? = nil, editable: Bool = false,
    configuration: SessionConfiguration? = nil, createdAt: Int64? = nil, owner: String? = nil,
    projectID: String? = nil
  ) -> CoreSummary {
    .init(
      id: id, title: title, preview: "", status: .idle, pendingRequests: 0, isReadOnly: false,
      updatedAt: updatedAt, workspace: workspace, agentName: agentName, isPinned: false,
      isArchived: false, permissionLevel: permission, failureMessage: nil, canRename: editable,
      canPin: editable, canArchive: editable, configuration: configuration, terminalFirst: false,
      createdAt: createdAt ?? 0, owner: owner, projectId: projectID, projectLabel: nil,
      commentsCount: 0, canStop: false)
  }
  static func terminal(_ id: String, isAgent: Bool = false, label: String? = nil)
    -> TerminalResource
  {
    .init(
      id: id, sessionId: "conv_a", terminalName: isAgent ? "agent" : "zsh", sessionKey: id,
      running: true, environment: nil, directAttachUrl: nil, isAgentTerminal: isAgent,
      displayLabel: label ?? (isAgent ? "Agent" : "zsh"))
  }
}

nonisolated func newSessionServer(offline: Set<String> = []) -> AppServer {
  let srv = AppServer()
  let hosts = ["mac", "box"].map {
    #"{"host_id":"\#($0)","name":"\#($0)","status":"\#(offline.contains($0) ? "offline" : "online")","configured_harnesses":{"claude-native":true,"codex-native":true}}"#
  }.joined(separator: ",")
  srv.routeGet([
    "/v1/hosts": #"{"hosts":[\#(hosts)]}"#,
    "/v1/agents":
      #"{"data":[{"id":"ag_claude","name":"Claude","harness":"claude-native"},{"id":"ag_codex","name":"Codex","harness":"codex-native"}],"has_more":false}"#,
  ])
  for host in ["mac", "box"] {
    for har in ["claude-native", "codex-native"] {
      srv.json(
        "/v1/hosts/\(host)/harnesses/\(har)/model-options",
        #"{"models":[{"id":"\#(har)-fast","model":"\#(har)-fast"}]}"#)
    }
    srv.data(
      "/v1/hosts/\(host)/filesystem",
      [#"{"name":"src","path":"/home/\#(host)/src","type":"directory"}"#])
  }
  srv.post(
    "/v1/sessions",
    #"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_claude","host_id":"mac","permission_level":4}"#,
    201)
  return srv
}
nonisolated func sessionRow(
  _ id: String, host: String, workspace: String, updatedAt: Int64, archived: Bool = false
) -> String {
  #"{"id":"\#(id)","status":"idle","created_at":1,"updated_at":\#(updatedAt),"host_id":"\#(host)","workspace":"\#(workspace)","permission_level":4,"archived":\#(archived)}"#
}

nonisolated private let scratchSuites = Mutex<[String]>([])
nonisolated private let scratchCleanup: Void = {
  atexit {
    for name in scratchSuites.withLock({ $0 }) {
      UserDefaults.standard.removePersistentDomain(forName: name)
    }
  }
}()
nonisolated func scratchDefaults() throws -> UserDefaults {
  _ = scratchCleanup
  let name = "omnigent-tests-\(UUID().uuidString)"
  scratchSuites.withLock { $0.append(name) }
  return try req(UserDefaults(suiteName: name))
}
nonisolated private func tempDir(_ prefix: String) -> URL {
  FileManager.default.temporaryDirectory.appending(
    path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
}
nonisolated private func cleanDir(_ folder: URL) {
  do { try FileManager.default.removeItem(at: folder) } catch CocoaError.fileNoSuchFile {} catch {
    Issue.record(error, "could not remove \(folder.path)")
  }
}
nonisolated func withTempDir(_ prefix: String = "omnigent", _ body: (URL) throws -> Void) throws {
  let dir = tempDir(prefix)
  defer { cleanDir(dir) }
  try body(dir)
}
func withTempDir(_ prefix: String = "omnigent", _ body: (URL) async throws -> Void) async throws {
  let dir = tempDir(prefix)
  defer { cleanDir(dir) }
  try await body(dir)
}
