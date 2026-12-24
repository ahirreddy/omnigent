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

nonisolated let localBase = "http://127.0.0.1:6767"
nonisolated func testURL(_ raw: String) throws -> URL { try #require(URL(string: raw)) }

@MainActor final class Opened {
  var urls: [URL] = []
  var sessions: [String] = []
  var files: [String] = []
  var reports: [String] = []
  var succeeds = true
  var opener: ExternalURLOpener {
    ExternalURLOpener { [self] url in
      urls.append(url)
      return succeeds
    }
  }
}

@MainActor @Observable final class WindowSelection {
  var page: SidebarDestination?
  init(_ page: SidebarDestination? = nil) { self.page = page }
  var binding: NativeValue<SidebarDestination?> {
    .init(get: { self.page }, set: { self.page = $0 })
  }
}

@MainActor func connectedDemo() async throws -> ServerSession {
  SystemSideEffects.install()
  let session = try ServerSession.demo()
  await session.connection.connect(serverURL: ServerSession.demoServerURL)
  #expect(session.isSignedIn, "phase: \(session.connection.phase)")
  await eventually("demo sessions") { session.connection.sessionList.isLoaded }
  return session
}
nonisolated func threeSessionServer() -> AppServer {
  let srv = newSessionServer()
  let ids = ["conv_a", "conv_b", "conv_c"]
  let rows = ids.enumerated().map {
    sessionRow($1, host: "mac", workspace: "/work/\($1)", updatedAt: Int64(30 - $0))
  }
  srv.json(
    "/v1/sessions", "GET",
    #"{"object":"list","data":[\#(rows.joined(separator: ","))],"has_more":false}"#)
  for (idx, id) in ids.enumerated() { srv.json("/v1/sessions/\(id)", rows[idx]) }
  return srv
}
@MainActor func sendHeartbeat(to opened: OpenedEventStream) {
  opened.sink.response(
    status: 200, headers: [.init(name: "Content-Type", value: "text/event-stream")])
  opened.sink.chunk(
    bytes: Data(#"event: session.heartbeat\#ndata: {"type":"session.heartbeat"}\#n\#n"#.utf8))
}
@MainActor func signedInSession(_ srv: AppServer) async throws -> ServerSession {
  SystemSideEffects.install()
  return ServerSession(
    connection: try await signedInStore(srv, listLoaded: true),
    opener: ExternalURLOpener { _ in true })
}
@MainActor func connectedView(
  _ session: ServerSession, _ sel: WindowSelection
) -> ConnectedServerView {
  ConnectedServerView(
    session: session, selection: sel.binding, sidebar: SidebarModel(),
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
  func route(_ path: String, method: String? = nil, _ response: HttpResponse) {
    store.lock.withLock { $0.0[(method.map { "\($0) " } ?? "") + path] = response }
  }
  func json(_ path: String, _ body: String, _ code: Int = 200) {
    route(path, method: nil, .json(body, status: UInt16(code)))
  }
  func json(_ path: String, _ method: String?, _ body: String, _ code: Int = 200) {
    route(path, method: method, .json(body, status: UInt16(code)))
  }
  func post(_ path: String, _ body: String, _ code: Int = 200) { json(path, "POST", body, code) }
  func patch(_ path: String, _ body: String, _ code: Int = 200) { json(path, "PATCH", body, code) }
  func routeGet(_ map: [String: String]) { for (path, body) in map { json(path, body) } }
  func routePost(_ map: [String: String]) { for (path, body) in map { post(path, body) } }
  func routeAll(_ entries: [(String, String?, String)]) {
    for (path, method, body) in entries { json(path, method, body) }
  }
  func hold(_ path: String, method: String? = nil) -> RouteGate {
    let gate = RouteGate()
    store.lock.withLock { $0.1[(method.map { "\($0) " } ?? "") + path] = gate }
    return gate
  }
  func requests(_ method: String, _ path: String) -> [HttpRequest] {
    http.requests.filter { $0.method == method && URLComponents(string: $0.url)?.path == path }
  }
  func has(_ method: String, _ path: String) -> Bool { !requests(method, path).isEmpty }
  func count(_ method: String, _ path: String) -> Int { requests(method, path).count }
  private func bodies(_ method: String, _ path: String) throws -> [[String: Any]] {
    try requests(method, path).map {
      let data = try #require($0.body)
      return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
  }
  func patched(_ path: String) throws -> [[String: Any]] { try bodies("PATCH", path) }
  func posted(_ path: String) throws -> [[String: Any]] { try bodies("POST", path) }
}

@MainActor func makeClientCore(
  http: any HttpTransport, streams: FakeEventStreamTransport = FakeEventStreamTransport(),
  scheduler: any Scheduler = TaskScheduler(),
  secureStore: InMemorySecureStore = InMemorySecureStore(),
  config: HostConfig = HostConfig(urlPolicy: .development, oidcRedirect: .none)
) throws -> ClientCore {
  try ClientCore(
    http: http, streams: streams, sockets: FakeWebSocketTransport(), clock: SystemClock(),
    scheduler: scheduler, secureStore: secureStore, entropy: FixedEntropySource(), config: config)
}
@MainActor func signedInStore(
  _ srv: AppServer, url: String = localBase,
  streams: FakeEventStreamTransport = FakeEventStreamTransport(), listLoaded: Bool = false
) async throws -> ConnectionStore {
  let store = ConnectionStore(core: try makeClientCore(http: srv.http, streams: streams))
  await store.connect(serverURL: url)
  #expect(store.isSignedIn, "phase: \(store.phase)")
  if let pages = store.pages {
    await eventually("offered") { pages.offered != nil || pages.offeredError != nil }
  }
  if listLoaded { await eventually("list") { store.sessionList.isLoaded } }
  return store
}
@MainActor func eventually(_ desc: String, timeout: Duration = .seconds(5), _ cond: () -> Bool)
  async
{ if await !MainLoop.waitUntil(timeout: timeout, cond) { Issue.record("timed out: \(desc)") } }
@MainActor func settle<Content>(
  _ screen: OffscreenWindow<Content>, until desc: String, timeout: Duration = .seconds(5),
  _ cond: () -> Bool
) async {
  if await !screen.waitUntil(timeout: timeout, cond) { Issue.record("timed out: \(desc)") }
}
@MainActor func settle<Content>(
  _ screen: OffscreenWindow<Content>, untilShowing text: String, contains: Bool = false,
  timeout: Duration = .seconds(5)
) async throws {
  let ok = try await screen.waitUntil(timeout: timeout, idleRecheck: .milliseconds(50)) {
    contains ? try screen.shownText().contains { $0.contains(text) } : try screen.shows(text)
  }
  if !ok { Issue.record("missing \(text) in \(try screen.shownText().prefix(60))") }
}
@MainActor func pause<Content>(
  _ screen: OffscreenWindow<Content>, _ time: Duration = .milliseconds(60)
) async { await screen.settleTasks(limit: time) }
@MainActor func menuTitles(_ menu: NSMenu) -> [String] {
  menu.items.flatMap { [$0.title] + ($0.submenu.map(menuTitles) ?? []) }
}
@MainActor func menu<Content>(
  _ screen: OffscreenWindow<Content>, at point: CGPoint, offering title: String
) async throws -> NSMenu {
  let deadline = ContinuousClock.now + .seconds(5)
  while true {
    do {
      let opened = try screen.openMenu(point)
      if menuTitles(opened).contains(title) { return opened }
      throw OffscreenWindowError.notFound(title)
    } catch let err as OffscreenWindowError {
      guard ContinuousClock.now < deadline else { throw err }
    }
    await pause(screen)
  }
}

@MainActor private func findAXCenter<Content>(
  in screen: OffscreenWindow<Content>, matchID: String? = nil, matchAny: String? = nil
) throws -> CGPoint {
  let win = screen.activeWindow
  let root = try #require(win.contentView)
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
@MainActor func center<Content>(
  of id: String, in screen: OffscreenWindow<Content>
) throws -> CGPoint {
  let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
  _ = unsafe NSApp.perform(setter, with: true, with: "AXEnhancedUserInterface")
  defer { _ = unsafe NSApp.perform(setter, with: false, with: "AXEnhancedUserInterface") }
  screen.settle(0.2)
  let deadline = Date().addingTimeInterval(2)
  var point = try findAXCenter(in: screen, matchID: id)
  while Date() < deadline {
    screen.settle(0.03)
    let latest = try findAXCenter(in: screen, matchID: id)
    if latest == point { break }
    point = latest
  }
  return point
}
@MainActor func click<Content>(_ name: String, in screen: OffscreenWindow<Content>) throws {
  try screen.click(try findAXCenter(in: screen, matchAny: name))
}

@MainActor enum ConversationFixtures {
  static func store(
    header: SessionHeader? = nil, rows: [OmnigentCoreFFI.Row] = []
  ) async throws -> ConversationStore {
    let conn = try await signedInStore(AppServer())
    let store = ConversationStore(sessionID: "conv", core: try #require(conn.core))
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
  static func section(
    _ id: String, summary: String = "", details: [(String, String)] = []
  ) -> EventSection {
    let items = details.map { DetailSection(id: $0.0, title: $0.0, text: $0.1, isCode: false) }
    return .init(id: id, title: id, summary: summary, details: items, sessionId: nil)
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
  ) -> OmnigentCoreFFI.SessionSummary {
    .init(
      id: id, title: title, preview: "", status: .idle, pendingRequests: 0, isReadOnly: false,
      updatedAt: updatedAt, workspace: workspace, agentName: agentName, isPinned: false,
      isArchived: false, permissionLevel: permission, failureMessage: nil, canRename: editable,
      canPin: editable, canArchive: editable, configuration: configuration, terminalFirst: false,
      createdAt: createdAt ?? 0, owner: owner, projectId: projectID, projectLabel: nil,
      commentsCount: 0, canStop: false)
  }
  static func terminal(
    _ id: String, isAgent: Bool = false, label: String? = nil
  ) -> TerminalResource {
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
  let agents =
    #"{"data":[{"id":"ag_claude","name":"Claude","harness":"claude-native"},{"id":"ag_codex","name":"Codex","harness":"codex-native"}],"has_more":false}"#
  srv.routeGet(["/v1/hosts": #"{"hosts":[\#(hosts)]}"#, "/v1/agents": agents])
  for host in ["mac", "box"] {
    for har in ["claude-native", "codex-native"] {
      srv.json(
        "/v1/hosts/\(host)/harnesses/\(har)/model-options",
        #"{"models":[{"id":"\#(har)-fast","model":"\#(har)-fast"}]}"#)
    }
    srv.json(
      "/v1/hosts/\(host)/filesystem",
      #"{"data":[{"name":"src","path":"/home/\#(host)/src","type":"directory"}],"has_more":false}"#)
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
  return try #require(UserDefaults(suiteName: name))
}
nonisolated private func tempURL(_ prefix: String) -> URL {
  FileManager.default.temporaryDirectory.appending(
    path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
}
nonisolated private func cleanTempDir(_ folder: URL) {
  do { try FileManager.default.removeItem(at: folder) } catch CocoaError.fileNoSuchFile {} catch {
    Issue.record(error, "could not remove \(folder.path)")
  }
}
nonisolated func withTempDir(_ prefix: String = "omnigent", _ body: (URL) throws -> Void) throws {
  let dir = tempURL(prefix)
  defer { cleanTempDir(dir) }
  try body(dir)
}
@MainActor func withTempDir(
  _ prefix: String = "omnigent", _ body: (URL) async throws -> Void
) async throws {
  let dir = tempURL(prefix)
  defer { cleanTempDir(dir) }
  try await body(dir)
}
