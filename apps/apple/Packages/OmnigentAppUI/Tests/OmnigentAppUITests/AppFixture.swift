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
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

typealias Screen = OffscreenWindow<NSView>
typealias Dest = SidebarDestination
typealias Disp = SessionDisplayOptions
typealias Groups = SessionTabGroups
typealias UIRow = OmnigentUIComponents.Row
typealias Fix = CoreFix

nonisolated let localBase = TestJSON.localBase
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
  var (urls, sessions, reports, succeeds) = ([URL](), [String](), [String](), true)
  var opener: OmnigentAppUI.ExternalURLOpener {
    .init { [self] url in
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
nonisolated func threeSessionServer() -> ScriptedServer {
  let (srv, ids) = (newSessionServer(), ["conv_a", "conv_b", "conv_c"])
  let rows = ids.enumerated().map {
    sessionRow($1, host: "mac", workspace: "/work/\($1)", updatedAt: Int64(30 - $0))
  }
  srv.list("/v1/sessions", rows)
  for (idx, id) in ids.enumerated() { srv.json("/v1/sessions/\(id)", rows[idx]) }
  return srv
}
func signedInSession(_ srv: ScriptedServer) async throws -> ServerSession {
  ServerSession(
    connection: try await signedInStore(srv, listLoaded: true),
    opener: OmnigentAppUI.ExternalURLOpener { _ in true })
}
func connectedView(_ sess: ServerSession, _ sel: WindowSelection) -> ConnectedServerView {
  ConnectedServerView(
    session: sess, selection: sel.binding, sidebar: SidebarModel(),
    opener: OmnigentAppUI.ExternalURLOpener { _ in true }, openInNewWindow: nil,
    serverSwitching: nil)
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
  _ srv: ScriptedServer, url: String = localBase,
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
    for text in texts
    where try await !waitUntil(
      timeout: timeout, idleRecheck: .milliseconds(50), { try shows(text) })
    { Issue.record("missing \(text) in \(try shownText().prefix(60))") }
    return self
  }
  @discardableResult func pause(_ time: Duration = .milliseconds(60)) async -> Self {
    await settleTasks(limit: time)
    return self
  }
  func view<ViewType: NSView>(visible: Bool = true, _ match: (ViewType) -> Bool = { _ in true })
    -> ViewType?
  {
    allViews.compactMap { $0 as? ViewType }.first {
      (!visible || !$0.isHiddenOrHasHiddenAncestor) && match($0)
    }
  }
  @discardableResult func pick(_ title: String, from id: String) async throws -> Self {
    let (point, deadline) = (try center(of: id), ContinuousClock.now + .seconds(5))
    while true {
      do {
        let opened = try openMenu(point)
        if menuTitles(opened).contains(title) {
          try choose(title, in: opened)
          return self
        }
        throw OffscreenWindowError.notFound(title)
      } catch let err as OffscreenWindowError {
        guard ContinuousClock.now < deadline else { throw err }
      }
      await pause()
    }
  }
  func center(of target: String, idOnly: Bool = true) throws -> CGPoint {
    let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
    if idOnly { _ = unsafe NSApp.perform(setter, with: true, with: "AXEnhancedUserInterface") }
    defer {
      if idOnly { _ = unsafe NSApp.perform(setter, with: false, with: "AXEnhancedUserInterface") }
    }
    func find() throws -> CGPoint {
      let (win, root) = (activeWindow, try req(activeWindow.contentView))
      var (pending, seen): ([Any], Set<ObjectIdentifier>) = (
        idOnly ? [root] : Array(allViews.reversed()), []
      )
      while let next = pending.popLast() {
        guard let obj = next as? NSObject, seen.insert(ObjectIdentifier(obj)).inserted else {
          continue
        }
        var frame: CGRect?
        if idOnly {
          let attr: (String) -> Any? = {
            obj.responds(to: NSSelectorFromString($0)) ? obj.value(forKey: $0) : nil
          }
          if attr("accessibilityIdentifier") as? String == target {
            frame = (attr("accessibilityFrame") as? NSValue)?.rectValue
          }
          pending.append(contentsOf: attr("accessibilityChildren") as? [Any] ?? [])
        } else if let elem = obj as? any NSAccessibilityProtocol & NSObject {
          let vals = [
            elem.accessibilityIdentifier() ?? "", elem.accessibilityLabel() ?? "",
            elem.accessibilityValue().map { "\($0)" } ?? "",
          ]
          if vals.contains(target) { frame = elem.accessibilityFrame() }
          pending.append(contentsOf: (elem.accessibilityChildren() ?? []).reversed())
        }
        if let rect = frame.map({ root.convert(win.convertFromScreen($0), from: nil) }),
          idOnly || !rect.isEmpty
        {
          return CGPoint(x: rect.midX, y: rect.midY)
        }
      }
      throw OffscreenWindowError.notFound(target)
    }
    if !idOnly { return try find() }
    settle(0.2)
    let deadline = Date().addingTimeInterval(2)
    var point = try find()
    while Date() < deadline {
      settle(0.03)
      let latest = try find()
      if latest == point { break }
      point = latest
    }
    return point
  }
}

extension CoreFix {
  static func store(header: SessionHeader? = nil, rows: [OmnigentCoreFFI.Row] = []) async throws
    -> ConversationStore
  {
    let conn = try await signedInStore(ScriptedServer())
    let store = ConversationStore(sessionID: "conv", core: try req(conn.core))
    let ops = rows.enumerated().map { RowOp.insert(index: UInt32($0.offset), row: $0.element) }
    store.apply(revision: 1, change: .init(rows: ops, header: header, sections: []))
    store.hydrated()
    return store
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

nonisolated func newSessionServer(offline: Set<String> = []) -> ScriptedServer {
  let srv = ScriptedServer()
  let hosts = ["mac", "box"].map {
    #"{"host_id":"\#($0)","name":"\#($0)","status":"\#(offline.contains($0) ? "offline" : "online")","configured_harnesses":{"claude-native":true,"codex-native":true}}"#
  }.joined(separator: ",")
  srv.routeAll([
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
  TestJSON.session(
    id,
    #""updated_at":\#(updatedAt),"host_id":"\#(host)","workspace":"\#(workspace)","archived":\#(archived)"#
  )
}
