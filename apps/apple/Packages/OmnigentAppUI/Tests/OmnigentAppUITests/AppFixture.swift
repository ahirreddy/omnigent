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
import OmnigentWorkspaceUI
import Synchronization
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

#if os(iOS)
  import UIKit
#endif

/// What the host keeps for a window: the page it shows.
@MainActor
@Observable
final class WindowSelection {
  var page: SidebarDestination?

  init(_ page: SidebarDestination? = nil) { self.page = page }

  var binding: NativeValue<SidebarDestination?> {
    NativeValue(get: { self.page }, set: { self.page = $0 })
  }
}

/// The same root as a host window, with isolated preferences when the test needs them.
@MainActor
struct AppWindowRoot {
  let session: ServerSession
  let selection: WindowSelection
  var tabContext = TabWindowContext()
  var serverSwitching: ServerSwitching?
  var openInNewWindow: (@MainActor (String) -> Void)?
  var preferences = UserDefaults.standard

  func makeView(in context: NativeViewContext = .init()) -> NSView {
    var values = context
    values.settingsDefaults = preferences
    return ServerRootView(
      session: session, selection: selection.binding, openInNewWindow: openInNewWindow,
      tabContext: tabContext, serverSwitching: serverSwitching
    ).makeView(in: values)
  }
}

/// The core's offline demo server, connected: sample sessions, with replies on a timer.
@MainActor
func connectedDemo() async throws -> ServerSession {
  SystemSideEffects.install()
  let session = try ServerSession.demo()
  await session.connection.connect(serverURL: ServerSession.demoServerURL)
  #expect(session.isSignedIn, "phase: \(session.connection.phase)")
  try await eventually("the demo's sessions") { session.connection.sessionList.isLoaded }
  return session
}

/// A server with sessions `conv_a`, `conv_b` and `conv_c` on one online host.
nonisolated func threeSessionServer() -> AppServer {
  let server = newSessionServer()
  let ids = ["conv_a", "conv_b", "conv_c"]
  let rows = ids.enumerated().map { index, id in
    sessionRow(id, host: "mac", workspace: "/work/\(id)", updatedAt: Int64(30 - index))
  }
  server.route(
    "/v1/sessions", method: "GET",
    .json(#"{"object":"list","data":[\#(rows.joined(separator: ","))],"has_more":false}"#))
  for (index, id) in ids.enumerated() {
    server.route("/v1/sessions/\(id)", .json(rows[index]))
  }
  return server
}

/// Where `formRequestServer()` takes the answer to its request.
nonisolated let formRequestResolvePath = "/v1/sessions/conv_a/elicitations/req/resolve"

/// `threeSessionServer()` whose `conv_a` waits on the form `req`: a required Title of at most
/// five characters.
nonisolated func formRequestServer() -> AppServer {
  let server = threeSessionServer()
  server.route(
    "/v1/sessions/conv_a", method: "GET",
    .json(
      #"""
      {"id":"conv_a","status":"idle","created_at":1,"permission_level":4,
      "pending_elicitations":[{"elicitation_id":"req","params":{"mode":"form",
      "message":"Name the change","requestedSchema":{"type":"object","required":["title"],
      "properties":{"title":{"type":"string","title":"Title","maxLength":5}}}}}]}
      """#))
  server.route(formRequestResolvePath, method: "POST", .json("{}"))
  server.route("/v1/sessions/conv_a/items", .json(#"{"data":[],"has_more":false}"#))
  return server
}

/// A store signed in to `server` with `conv_a` open and its form request read.
@MainActor
func storeWithFormRequest(_ server: AppServer) async throws -> ConnectionStore {
  SystemSideEffects.install()
  let streams = FakeEventStreamTransport()
  let connection = try await signedInStore(server, streams: streams)
  try await eventually("the list") { connection.sessionList.session("conv_a") != nil }
  let conversation = try #require(connection.conversation("conv_a"))
  // The first frame on the stream makes the core read the session and its request.
  let opened = await streams.waitForOpenedStream()
  opened.sink.response(
    status: 200, headers: [HttpHeader(name: "Content-Type", value: "text/event-stream")])
  let heartbeat = #"event: session.heartbeat\#ndata: {"type":"session.heartbeat"}\#n\#n"#
  opened.sink.chunk(bytes: Data(heartbeat.utf8))
  try await eventually("the request") { conversation.decisions.cards.map(\.id) == ["req"] }
  return connection
}

/// Gives the keyboard to the editable field whose placeholder is `placeholder`, once it shows.
@MainActor
@discardableResult
func focusField(
  _ placeholder: String, in screen: OffscreenWindow<NSView>
) async throws -> NSTextField {
  func shown() -> NSTextField? {
    screen.allViews.compactMap { $0 as? NSTextField }
      .first { $0.isEditable && $0.placeholderString == placeholder }
  }
  try await settle(screen, until: "the \(placeholder) field") { shown() != nil }
  let field = try #require(shown())
  screen.activeWindow.makeFirstResponder(field)
  return field
}

/// Answers `formRequestServer()`'s form on `screen`: a title over the limit, then one within
/// it and Submit. The core's problem must show and keep Submit from being pressed, and only
/// the second title be sent.
@MainActor
func answerFormRequest(
  on screen: OffscreenWindow<NSView>, server: AppServer,
  submitID: String = "inbox-decision-form-submit-req"
) async throws {
  let problem = "Title allows at most 5 characters."
  var field = try await focusField("Title", in: screen)
  try screen.type("Too long")
  try await settle(screen, untilShowing: problem)
  func submit() -> NSButton? {
    screen.allViews.compactMap { $0 as? NSButton }
      .first { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier() == submitID }
  }
  #expect(try #require(submit()).isEnabled == false)
  #expect(server.requests("POST", formRequestResolvePath).isEmpty)

  field = try await focusField("Title", in: screen)
  field.currentEditor()?.selectAll(nil)
  try screen.type("Fix")
  try await settle(screen, until: "the problem to clear") {
    (try? screen.shows(problem)) == false
  }
  try await settle(screen, until: "Submit to be enabled") { submit()?.isEnabled == true }
  try screen.click(try #require(submit()))
  try await settle(screen, until: "the answer to reach the server") {
    !server.requests("POST", formRequestResolvePath).isEmpty
  }
  let answers = try server.posted(formRequestResolvePath)
  #expect(answers.count == 1, "the title over the limit was never sent: \(answers)")
  #expect("\(answers)".contains("Fix"))
}

/// A signed-in session over `server` whose links are only recorded.
@MainActor
func signedInSession(_ server: AppServer) async throws -> ServerSession {
  SystemSideEffects.install()
  let connection = try await signedInStore(server)
  try await eventually("the session list") { connection.sessionList.isLoaded }
  return ServerSession(connection: connection, opener: ExternalURLOpener { _ in true })
}

/// The connected view's actions, as its sidebar calls them, without a window.
@MainActor
func connectedView(
  _ session: ServerSession, _ selection: WindowSelection,
  opener: OmnigentAppUI.ExternalURLOpener = .init { _ in true },
  serverSwitching: ServerSwitching? = nil, openInNewWindow: (@MainActor (String) -> Void)? = nil,
  sidebar: SidebarModel = SidebarModel()
) -> ConnectedServerView {
  ConnectedServerView(
    session: session, selection: selection.binding, sidebar: sidebar, opener: opener,
    openInNewWindow: openInNewWindow, serverSwitching: serverSwitching)
}

/// Workspace data source whose operations all fail and whose root path can be set per test.
final class EndlessDirectory: WorkspaceDataSource {
  var root: String?
  private var failure: OmnigentWorkspaceUI.WorkspaceFailure {
    OmnigentWorkspaceUI.WorkspaceFailure(.unavailable, message: "")
  }

  func listDirectory(_ path: String, after cursor: String?)
    throws(OmnigentWorkspaceUI.WorkspaceFailure) -> OmnigentWorkspaceUI.DirectoryPage
  { throw failure }
  func readFile(_ path: String) throws(OmnigentWorkspaceUI.WorkspaceFailure)
    -> OmnigentWorkspaceUI.WorkspaceFile
  { throw failure }
  func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
    throws(OmnigentWorkspaceUI.WorkspaceFailure) -> OmnigentWorkspaceUI.PathSearchResult
  { throw failure }
  func searchContent(_ query: OmnigentWorkspaceUI.ContentSearchQuery)
    throws(OmnigentWorkspaceUI.WorkspaceFailure) -> OmnigentWorkspaceUI.ContentSearchResult
  { throw failure }
  func changes() throws(OmnigentWorkspaceUI.WorkspaceFailure) -> OmnigentWorkspaceUI.ChangesList {
    throw failure
  }
  func diff(_ path: String) throws(OmnigentWorkspaceUI.WorkspaceFailure)
    -> OmnigentWorkspaceUI.FileDiff
  { throw failure }
  func absoluteLocation(of path: String) -> String? { root }
  func save(_ path: String, text: String, base: String?)
    throws(OmnigentWorkspaceUI.WorkspaceFailure) -> OmnigentWorkspaceUI.FileSaveResult
  { throw failure }
  func comments(on path: String, text: String) throws(OmnigentWorkspaceUI.WorkspaceFailure)
    -> [OmnigentWorkspaceUI.FileCommentLine]
  { throw failure }
  func addComment(_ body: String, on span: OmnigentWorkspaceUI.FileTextSpan)
    throws(OmnigentWorkspaceUI.WorkspaceFailure)
  { throw failure }
  // swiftlint:disable:next discouraged_optional_boolean
  func updateComment(_ id: String, body: String?, open: Bool?)
    throws(OmnigentWorkspaceUI.WorkspaceFailure)
  { throw failure }
  func deleteComment(_ id: String) throws(OmnigentWorkspaceUI.WorkspaceFailure) { throw failure }
  func sendCommentsToAgent(_ ids: [String]) throws(OmnigentWorkspaceUI.WorkspaceFailure) {
    throw failure
  }
}

// MARK: - App Server

/// A loopback server by route, signed in with no auth, that keeps what each request sent.
nonisolated final class AppServer: Sendable {
  private final class Routes: Sendable {
    let table = Mutex<[String: HttpResponse]>([:])
    let gates = Mutex<[String: RouteGate]>([:])
  }

  private let routes = Routes()
  let http: FakeHttpTransport

  init() {
    let routes = routes
    http = FakeHttpTransport { request throws(TransportError) in
      let path = URLComponents(string: request.url)?.path ?? ""
      let gate = routes.gates.withLock { $0["\(request.method) \(path)"] ?? $0[path] }
      if let gate { await gate.pass() }
      return routes.table.withLock { $0["\(request.method) \(path)"] ?? $0[path] }
        ?? .json(#"{"detail":"not found"}"#, status: 404)
    }
    route("/.well-known/omnigent.json", .json(ManifestFixtures.localNoAuth))
    route("/v1/info", .json(#"{"single_user":true,"accounts_enabled":false}"#))
    route("/v1/me", .json(#"{"user_id":"local"}"#))
    route("/v1/sessions", .json(#"{"object":"list","data":[],"has_more":false}"#))
  }

  /// Answers `path`, for one method or for all of them.
  func route(_ path: String, method: String? = nil, _ response: HttpResponse) {
    routes.table.withLock { $0[(method.map { "\($0) " } ?? "") + path] = response }
  }

  /// Holds requests to `path` until the returned gate is released, to see the window while the
  /// server has not answered.
  func hold(_ path: String, method: String? = nil) -> RouteGate {
    let gate = RouteGate()
    routes.gates.withLock { $0[(method.map { "\($0) " } ?? "") + path] = gate }
    return gate
  }

  /// The requests sent to `path` with `method`.
  func requests(_ method: String, _ path: String) -> [HttpRequest] {
    http.requests.filter {
      $0.method == method && URLComponents(string: $0.url)?.path == path
    }
  }

  /// The JSON bodies patched to `path`.
  func patched(_ path: String) throws -> [[String: Any]] {
    try requests("PATCH", path).map { request in
      let body = try #require(request.body)
      return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
  }

  /// The JSON bodies posted to `path`.
  func posted(_ path: String) throws -> [[String: Any]] {
    try requests("POST", path).map { request in
      let body = try #require(request.body)
      return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
  }
}

/// A store signed in to `server`.
@MainActor
func signedInStore(
  _ server: AppServer, url: String = "http://127.0.0.1:6767",
  streams: FakeEventStreamTransport = FakeEventStreamTransport()
) async throws -> ConnectionStore {
  let core = try ClientCore(
    http: server.http, streams: streams, sockets: FakeWebSocketTransport(),
    clock: SystemClock(), scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
    entropy: FixedEntropySource(), config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
  let store = ConnectionStore(core: core)
  await store.connect(serverURL: url)
  #expect(store.isSignedIn, "phase: \(store.phase)")
  try await offeredPagesRead(store)
  return store
}

/// Waits for the connect's read of the offered pages to land or fail: started after a test's
/// own read, it would land in its place.
@MainActor
func offeredPagesRead(_ store: ConnectionStore) async throws {
  guard let pages = store.pages else { return }
  try await eventually("the connect's read of the offered pages") {
    pages.offered != nil || pages.offeredError != nil
  }
}

/// Waits for what a detached task or the core's events will do.
@MainActor
func eventually(
  _ description: String, timeout: Duration = .seconds(5), _ condition: () -> Bool
) async throws {
  if await !MainLoop.waitUntil(timeout: timeout, condition) {
    Issue.record("timed out waiting for \(description)")
  }
}

// MARK: - Fake Browser Host

/// A browser that keeps its pages in memory, so tab behavior can be tested without web views.
@MainActor
final class FakeBrowserHost: BrowserTabHosting {
  /// Thrown when a page's state can't be encoded.
  struct EncodingFailed: Error {}

  var madeURLs: [URL?] = []
  var statuses: [UUID: BrowserTabStatus] = [:]
  var closed: [UUID] = []
  var attached: [UUID] = []
  var detached: [UUID] = []
  var shownElsewhere: Set<UUID> = []
  var snapshotState: Data?
  var snapshotFails = false
  var closeFails = false
  var closeState: Data?

  func makePage(url: URL?) -> (id: UUID, state: Data?) {
    madeURLs.append(url)
    let id = UUID()
    statuses[id] = BrowserTabStatus(title: url?.host() ?? "", url: url)
    return (id, Data("state".utf8))
  }

  func content(
    for id: UUID, restoring state: Data?, navigation: BrowserTabNavigation?,
    in context: NativeViewContext, onChange: @escaping @MainActor () -> Void
  ) -> NativeView {
    contentLabel("Page \(statuses[id]?.title ?? "")", font: context.font(.body))
  }

  var visibility: [Bool] = []
  func update(_ view: NativeView, in context: NativeViewContext) {
    visibility.append(!context.isTabContentHidden)
  }

  func status(of id: UUID) -> BrowserTabStatus? { statuses[id] }

  func snapshot(of id: UUID) throws -> Data? {
    if snapshotFails { throw EncodingFailed() }
    return snapshotState
  }

  func close(_ id: UUID) throws -> Data? {
    closed.append(id)
    if closeFails { throw EncodingFailed() }
    return closeState
  }

  func agentContent(for sessionID: String, in context: NativeViewContext) -> NativeView? {
    sessionID == "conv_agent" ? contentLabel("Agent page", font: context.font(.body)) : nil
  }

  func attach(window: UUID, tabs: SessionTabGroups) { attached.append(window) }
  func isPageShown(_ id: UUID, outside window: UUID) -> Bool { shownElsewhere.contains(id) }
  func detach(window: UUID) { detached.append(window) }
}

// MARK: - Settings Action

extension OffscreenWindow where Content == NSView {
  /// Address a native settings button by stable identifier or its accessible name.
  func setting(_ name: String) -> NSButton? {
    drawnViews.lazy.compactMap { $0 as? NSButton }.first {
      !$0.isHiddenOrHasHiddenAncestor
        && ($0.accessibilityIdentifier() == name || $0.accessibilityLabel() == name
          || $0.title == name)
    }
  }

  func clickSetting(_ name: String) throws {
    guard let button = setting(name), button.isEnabled else {
      throw OffscreenWindowError.notFound(name)
    }
    button.scrollToVisible(button.bounds)
    settle(0.02)
    try click(button)
  }
}

// MARK: - Screen Helpers

@MainActor
func settle<Content>(
  _ screen: OffscreenWindow<Content>, until description: String,
  timeout: Duration = .seconds(5), _ condition: () -> Bool
) async throws {
  if await !screen.waitUntil(timeout: timeout, condition) {
    Issue.record("timed out waiting for \(description)")
  }
}

@MainActor
func settle<Content>(
  _ screen: OffscreenWindow<Content>, untilShowing text: String, contains: Bool = false,
  timeout: Duration = .seconds(5)
) async throws {
  func isShowing() throws -> Bool {
    contains ? try screen.shownText().contains { $0.contains(text) } : try screen.shows(text)
  }
  if try await !screen.waitUntil(timeout: timeout, idleRecheck: .milliseconds(50), isShowing) {
    Issue.record("timed out waiting to show \(text) in \(try screen.shownText().prefix(60))")
  }
}

@MainActor
func pause<Content>(_ screen: OffscreenWindow<Content>, _ time: Duration = .milliseconds(60))
  async throws
{
  await screen.settleTasks(limit: time)
}

@MainActor
func menuTitles(_ menu: NSMenu) -> [String] {
  menu.items.flatMap { item in
    [item.title] + (item.submenu.map(menuTitles) ?? [])
  }
}

@MainActor
func menu<Content>(
  _ screen: OffscreenWindow<Content>, at point: CGPoint, offering title: String
) throws -> NSMenu {
  let menu = try screen.openMenu(point)
  guard menuTitles(menu).contains(title) else {
    throw OffscreenWindowError.notFound("\(title) in \(menuTitles(menu))")
  }
  return menu
}

@MainActor
func menu<Content>(
  _ screen: OffscreenWindow<Content>, at point: CGPoint, onceOffering title: String,
  timeout: Duration = .seconds(5)
) async throws -> NSMenu {
  let deadline = ContinuousClock.now + timeout
  while true {
    do {
      return try menu(screen, at: point, offering: title)
    } catch let error as OffscreenWindowError {
      guard ContinuousClock.now < deadline else { throw error }
    }
    try await pause(screen)
  }
}

@MainActor
struct AccessibleElement {
  let object: AnyObject
  let role: String
  let label: String
  let value: String
  let identifier: String

  var text: String { [label, value].filter { !$0.isEmpty }.joined(separator: " ") }
}

@MainActor
func accessibleElements<Content>(_ screen: OffscreenWindow<Content>) -> [AccessibleElement] {
  var found: [AccessibleElement] = []
  var seen = Set<ObjectIdentifier>()
  func visit(_ node: Any) {
    guard let object = node as? NSObject, seen.insert(ObjectIdentifier(object)).inserted,
      let element = object as? any NSAccessibilityProtocol & NSObject
    else { return }
    let role = element.accessibilityRole()?.rawValue ?? ""
    let value = element.accessibilityValue().map { "\($0)" } ?? ""
    found.append(
      AccessibleElement(
        object: element, role: role, label: element.accessibilityLabel() ?? "",
        value: value, identifier: element.accessibilityIdentifier() ?? ""))
    for child in element.accessibilityChildren() ?? [] { visit(child) }
  }
  for view in screen.allViews { visit(view) }
  return found
}

@MainActor
func readableText<Content>(_ screen: OffscreenWindow<Content>) -> [String] {
  accessibleElements(screen).map(\.text).filter { !$0.isEmpty }
}

@MainActor
func location<Content>(
  of element: AccessibleElement, in screen: OffscreenWindow<Content>
) -> CGRect? {
  guard let source = element.object as? any NSAccessibilityProtocol else { return nil }
  let window = screen.activeWindow
  let inWindow = window.convertFromScreen(source.accessibilityFrame())
  guard let root = window.contentView else { return nil }
  return root.convert(inWindow, from: nil)
}

@MainActor
func center<Content>(
  of identifier: String, in screen: OffscreenWindow<Content>, timeout: TimeInterval = 2
) throws -> CGPoint {
  let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
  _ = unsafe NSApp.perform(setter, with: true, with: "AXEnhancedUserInterface")
  defer { _ = unsafe NSApp.perform(setter, with: false, with: "AXEnhancedUserInterface") }
  screen.settle(0.2)
  let deadline = Date().addingTimeInterval(timeout)
  var point = try accessibilityCenter(of: identifier, in: screen)
  while Date() < deadline {
    screen.settle(0.03)
    let latest = try accessibilityCenter(of: identifier, in: screen)
    if latest == point { break }
    point = latest
  }
  return point
}

@MainActor
private func accessibilityCenter<Content>(
  of identifier: String, in screen: OffscreenWindow<Content>
) throws -> CGPoint {
  func attribute(_ name: String, of element: NSObject) -> Any? {
    element.responds(to: NSSelectorFromString(name)) ? element.value(forKey: name) : nil
  }
  let window = screen.activeWindow
  let root = try #require(window.contentView)
  var pending: [Any] = [root]
  var seen = Set<ObjectIdentifier>()
  while let next = pending.popLast() {
    guard let element = next as? NSObject, seen.insert(ObjectIdentifier(element)).inserted
    else { continue }
    if attribute("accessibilityIdentifier", of: element) as? String == identifier,
      let onScreen = (attribute("accessibilityFrame", of: element) as? NSValue)?.rectValue
    {
      let frame = root.convert(window.convertFromScreen(onScreen), from: nil)
      return CGPoint(x: frame.midX, y: frame.midY)
    }
    pending.append(contentsOf: attribute("accessibilityChildren", of: element) as? [Any] ?? [])
  }
  throw OffscreenWindowError.notFound(identifier)
}

@MainActor
func click<Content>(_ name: String, in screen: OffscreenWindow<Content>) throws {
  let elements = accessibleElements(screen)
  let isNamed: (AccessibleElement) -> Bool = {
    $0.identifier == name || $0.label == name || $0.value == name
  }
  let matches = elements.filter(isNamed)
  let onScreen = matches.compactMap { location(of: $0, in: screen) }.first { !$0.isEmpty }
  guard let frame = onScreen else {
    throw OffscreenWindowError.notFound("\(name) in \(readableText(screen).prefix(80))")
  }
  try screen.click(CGPoint(x: frame.midX, y: frame.midY))
}

@MainActor
@discardableResult
func pressShortcut<Content>(
  _ screen: OffscreenWindow<Content>, keyCode: UInt16, characters: String,
  modifiers: NSEvent.ModifierFlags
) throws -> Bool {
  let window = screen.activeWindow
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: modifiers,
    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
    context: nil, characters: characters, charactersIgnoringModifiers: characters,
    isARepeat: false, keyCode: keyCode)
  let keyDown = try #require(event)
  let handled = window.performKeyEquivalent(with: keyDown)
  screen.settle(0.02)
  return handled
}

// MARK: - Conversation Fixtures

@MainActor
enum ConversationFixtures {
  static func connection(routes: [String: HttpResponse] = [:]) async throws -> ConnectionStore {
    let base: [String: HttpResponse] = [
      "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth),
      "/v1/info": .json(#"{"single_user":true,"accounts_enabled":false}"#),
      "/v1/me": .json(#"{"user_id":"local"}"#),
      "/v1/sessions": .json(#"{"data":[],"has_more":false}"#),
    ]
    let http = FakeHttpTransport(routes: base.merging(routes) { _, new in new })
    let core = try ClientCore(
      http: http, streams: FakeEventStreamTransport(), sockets: FakeWebSocketTransport(),
      clock: SystemClock(), scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
      entropy: FixedEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
    let connection = ConnectionStore(core: core)
    await connection.connect(serverURL: "http://127.0.0.1:6767")
    let deadline = ContinuousClock.now + .seconds(10)
    while !connection.sessionList.isLoaded, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(connection.sessionList.isLoaded)
    try await offeredPagesRead(connection)
    return connection
  }

  static func core(routes: [String: HttpResponse] = [:]) async throws -> ClientCore {
    try #require(try await connection(routes: routes).core)
  }

  static func store(
    header: SessionHeader? = nil, sections: [EventSection] = [], rows: [OmnigentCoreFFI.Row] = [],
    hydrated: Bool = true
  ) async throws -> ConversationStore {
    let store = ConversationStore(sessionID: "conv", core: try await core())
    let inserts = rows.enumerated().map { RowOp.insert(index: UInt32($0.offset), row: $0.element) }
    store.apply(
      revision: 1, change: TranscriptChange(rows: inserts, header: header, sections: sections))
    if hydrated { store.hydrated() }
    return store
  }

  static func settings(
    harness: String? = "claude-sdk", wrapper: String? = nil, agentID: String? = "agent",
    parentID: String? = nil, sideChatSourceID: String? = nil, routingMode: String? = nil,
    modelOverride: ReportedValue = .notReported, effort: ReportedValue = .notReported,
    // swiftlint:disable:next discouraged_optional_boolean
    hostOnline: Bool? = true
  ) -> SessionSettings {
    SessionSettings(
      agentId: agentID, harness: harness, wrapper: wrapper, modelOverride: modelOverride,
      baseModel: nil, reasoningEffort: effort, modelOptions: [], hostId: "host",
      hostOnline: hostOnline, runnerOnline: true, runnerBound: true, hostResumable: nil,
      parentId: parentID, sideChatSourceId: sideChatSourceID, routingMode: routingMode)
  }

  static func header(
    settings: SessionSettings? = nil, readOnly: Bool = false, archived: Bool = false,
    status: TurnStatus = .idle
  ) -> SessionHeader {
    SessionHeader(
      id: "conv", title: "", status: status, readOnly: readOnly, archived: archived,
      permissionLevel: nil, failureMessage: nil, settings: settings)
  }

  static func section(_ id: String, summary: String = "", details: [(String, String)] = [])
    -> EventSection
  {
    EventSection(
      id: id, title: id, summary: summary,
      details: details.map { DetailSection(id: $0.0, title: $0.0, text: $0.1, isCode: false) },
      sessionId: nil)
  }

  static func userRow(_ id: String, text: String, role: RowRole = .user) -> OmnigentCoreFFI.Row {
    OmnigentCoreFFI.Row(
      id: id, role: role, text: text, isStreaming: false, activity: nil, attachments: [],
      callId: nil, responseId: nil, interrupted: false, author: nil, agent: nil, createdAt: nil,
      isEphemeral: false, isActivityOnly: false)
  }

  static func configuration(
    harness: String? = "claude-sdk", wrapper: String? = nil, routingMode: String? = nil
  ) -> SessionConfiguration {
    SessionConfiguration(
      agentId: "agent", harness: harness, wrapper: wrapper, modelOverride: nil, baseModel: nil,
      effort: nil, modelReported: true, effortReported: true, models: [], hostId: "host",
      hostOnline: true, runnerOnline: true, runnerBound: true, hostResumable: nil, parentId: nil,
      routingMode: routingMode)
  }

  static func summary(
    _ id: String, status: SessionListStatus = .idle, updatedAt: Int64 = 0, title: String = "",
    preview: String = "", workspace: String = "", isArchived: Bool = false,
    isReadOnly: Bool = false, failureMessage: String? = nil, pendingRequests: UInt32 = 0,
    configuration: SessionConfiguration? = nil, commentsCount: UInt64 = 0
  ) -> OmnigentCoreFFI.SessionSummary {
    OmnigentCoreFFI.SessionSummary(
      id: id, title: title, preview: preview, status: status, pendingRequests: pendingRequests,
      isReadOnly: isReadOnly, updatedAt: updatedAt, workspace: workspace, agentName: "",
      isPinned: false, isArchived: isArchived, permissionLevel: nil,
      failureMessage: failureMessage, canRename: false, canPin: false, canArchive: false,
      configuration: configuration, commentsCount: commentsCount)
  }
}

// MARK: - New Session Fixture

nonisolated func newSessionServer(offline: Set<String> = []) -> AppServer {
  let server = AppServer()
  let hosts = ["mac", "box"].map { id in
    """
    {"host_id":"\(id)","name":"\(id)","status":"\(offline.contains(id) ? "offline" : "online")",\
    "configured_harnesses":{"claude-native":true,"codex-native":true}}
    """
  }
  server.route("/v1/hosts", .json(#"{"hosts":[\#(hosts.joined(separator: ","))]}"#))
  server.route(
    "/v1/agents",
    .json(
      #"{"data":[{"id":"ag_claude","name":"Claude","harness":"claude-native"},{"id":"ag_codex","name":"Codex","harness":"codex-native"}],"has_more":false}"#
    ))
  for host in ["mac", "box"] {
    for harness in ["claude-native", "codex-native"] {
      server.route(
        "/v1/hosts/\(host)/harnesses/\(harness)/model-options",
        .json(#"{"models":[{"id":"\#(harness)-fast","model":"\#(harness)-fast"}]}"#))
    }
    server.route(
      "/v1/hosts/\(host)/filesystem",
      .json(
        #"{"data":[{"name":"src","path":"/home/\#(host)/src","type":"directory"}],"has_more":false}"#
      ))
  }
  server.route(
    "/v1/sessions", method: "POST",
    .json(
      #"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_claude","host_id":"mac","permission_level":4}"#,
      status: 201))
  return server
}

nonisolated func sessionRow(
  _ id: String, host: String, workspace: String, updatedAt: Int64,
  status: String = "idle", archived: Bool = false
) -> String {
  """
  {"id":"\(id)","status":"\(status)","created_at":1,"updated_at":\(updatedAt),\
  "host_id":"\(host)","workspace":"\(workspace)","permission_level":4,\
  "archived":\(archived)}
  """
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

@MainActor
func isolatedForm() throws -> NewSessionForm {
  let form = NewSessionForm()
  form.preferences = try scratchDefaults()
  return form
}
