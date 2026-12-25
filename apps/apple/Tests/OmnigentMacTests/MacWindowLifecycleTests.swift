import AppKit
import Observation
import OmnigentAppBrowser
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import Testing

@testable import OmnigentDesktop

private typealias Row = OmnigentUIComponents.Row

#if OMNIGENT_CHROMIUM
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

@MainActor @Observable final class WindowBinding {
  var id: ServerWindowID
  init(_ id: ServerWindowID) { self.id = id }
  func view(services: AppServices) -> ServerWorkspaceView {
    ServerWindowRoot(id: NativeValue.constant(self).id, services: services).makeView()
  }
}

@MainActor @Suite(.enabled(if: HostedOffscreen.isAllowed), .serialized)
struct ServerWindowRootTests {
  private let demoURL = URL(string: ServerSession.demoServerURL)
  private func open(
    _ url: URL?, _ scratch: TestScratch, width: CGFloat = 1200, height: CGFloat = 800,
    style: NSWindow.StyleMask = [.borderless]
  ) -> (OffscreenWindow<NSView>, WindowBinding) {
    let bind = WindowBinding(ServerWindowID(serverURL: url))
    return (
      OffscreenWindow(
        bind.view(services: scratch.services), width: width, height: height, styleMask: style),
      bind
    )
  }
  private func waitReq(_ cond: () throws -> Bool) async throws {
    try #require(try await waitUntil(cond))
  }
  private func arrange(_ tabs: TabStore) throws {
    let second = tabs.open(.newTab)
    tabs.show(second.id, in: .trailing)
    tabs.setSplitFraction(0.61)
    tabs.focus(.leading)
    try #require(tabs.splitState != nil)
    if InterfacePreferences.read(InterfacePreferences.tabTilingKey) {
      tabs.splitPane(second.id, axis: .rows)
      tabs.resizePane(at: [], to: 0.57)
      try #require(tabs.layout?.keys.count == 3)
    }
  }

  @Test func demoWindowReadinessRoutingRebindAndClose() async throws {
    let scratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { scratch.remove() }
    let reg = scratch.desktop.registry
    let (unbound, unboundBind) = open(nil, scratch)
    defer { unbound.close() }
    try await waitReq { reg.entry(unboundBind.id.instance) != nil }
    let (screen, bind) = open(demoURL, scratch)
    let id = bind.id.instance
    try await waitReq { reg.entry(id)?.isReady == true }
    let boundURL = reg.entry(id)?.id.serverURL
    for (route, want): (AppRoute, String?) in [
      (.conversation(sessionID: "demo-notes"), "demo-notes"),
      (.message(sessionID: "demo-design", messageID: "m1"), "demo-design"), (.home, nil),
    ] {
      reg.deliver(route, to: id)
      try await waitReq { reg.entry(id)?.viewedSessionID == want }
    }
    bind.id = bind.id.rebound(to: nil)
    try await waitReq { reg.entry(id)?.isReady == false }
    screen.window.close()
    try await waitReq { reg.entry(id) == nil }
    let (sess, other) = (
      ServerSession(connection: try await PreviewData.connectedDemoStore()),
      try reqURL("https://other.example.com")
    )
    #expect(
      reg.entry(unboundBind.id.instance)?.isReady == false && !unbound.controlFrames.isEmpty
        && boundURL == demoURL && ServerWindowRoot.title(sess, boundTo: nil) == "Omnigent"
        && ServerWindowRoot.title(sess, boundTo: demoURL) == "This Mac"
        && ServerWindowRoot.title(sess, boundTo: other).contains("other.example.com")
        && ServerWindowRoot.isReady(sess, boundTo: demoURL)
        && !ServerWindowRoot.isReady(sess, boundTo: nil)
        && !ServerWindowRoot.isReady(sess, boundTo: other)
        && !ServerWindowRoot.isConnecting(sess, to: other)
        && ServerWindowRoot.sameServer(demoURL, URL(string: ServerSession.demoServerURL + "/"))
        && !ServerWindowRoot.sameServer(nil, demoURL))
  }

  @Test func appKitHeadlessConnectRestorationAndFramePersistence() async throws {
    let scratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { scratch.remove() }
    let headID = ServerWindowID(serverURL: demoURL)
    let headWS = scratch.services.workspace(for: headID.instance)
    let head = PrimaryWorkspaceWindowController(
      id: headID, registry: scratch.desktop.registry, restoring: false
    ) { ServerWindowRoot(id: $0, services: scratch.services) }
    defer { head.close() }
    let hWin = try #require(head.window)
    hWin.contentViewController = nil
    try await waitReq { headWS.session?.isSignedIn == true }
    let sess = try #require(headWS.session)
    headWS.selection = .session("demo-notes")
    try await waitReq { sess.tabs.page == headWS.selection }
    var checks = sess.openSessionIDs.contains("demo-notes") && !hWin.isVisible
    let ids = [
      ServerWindowID(serverURL: demoURL), .init(serverURL: demoURL), .init(serverURL: nil),
    ]
    var owners: [PrimaryWorkspaceWindowController] = []
    defer { for owner in owners { owner.close() } }
    scratch.desktop.router.requestWindow = {}
    scratch.desktop.router.showSettings()
    for id in ids {
      let itemWS = scratch.services.workspace(for: id.instance)
      itemWS.sidebarVisibility.restore(isHidden: id == ids[0])
      itemWS.transcriptStyle = id == ids[0] ? "cli" : id == ids[1] ? "chat" : ""
      let owner = PrimaryWorkspaceWindowController(
        id: id, registry: scratch.desktop.registry, restoring: true
      ) { ServerWindowRoot(id: $0, services: scratch.services) }
      owners.append(owner)
      let win = try #require(owner.window)
      checks =
        checks && !win.isVisible && win.delegate === owner && owner.windowShouldClose(win)
        && itemWS.settings.isPresented == (id == ids[0])
        && scratch.desktop.registry.commandWindow(for: win) == id.instance && win.isRestorable
        && win.restorationClass === PrimaryWorkspaceWindowController.self
    }
    var restored: [ServerWindowID] = []
    for owner in owners.reversed() {
      let win = try #require(owner.window)
      let arc = NSKeyedArchiver(requiringSecureCoding: true)
      owner.window(win, willEncodeRestorableState: arc)
      arc.finishEncoding()
      let state = try NSKeyedUnarchiver(forReadingFrom: arc.encodedData)
      defer { state.finishDecoding() }
      let winID = try #require(win.identifier)
      let decoded = try #require(PrimaryWorkspaceWindowController.restoredID(winID, state: state))
      restored.append(decoded)
      let (hidden, checkWS) = (decoded == ids[0], ServerWindowWorkspace(defaults: scratch.defaults))
      checkWS.sidebarVisibility.restore(isHidden: !hidden)
      PrimaryWorkspaceWindowController.restorePreferences(checkWS, from: state)
      checks =
        checks && PrimaryWorkspaceWindowController.restoredID(.init("utility"), state: state) == nil
        && checkWS.sidebarVisibility.isHidden == hidden
        && checkWS.transcriptStyle == (hidden ? "cli" : decoded == ids[1] ? "chat" : "")
    }
    let frameScratch = try TestScratch()
    defer { frameScratch.remove() }
    let frameName = "WindowFrame-\(UUID())"
    defer { NSWindow.removeFrame(usingName: frameName) }
    let frameReg = frameScratch.desktop.registry
    frameReg.frameAutosaveName = frameName
    func frameWin() -> OffscreenWindow<NSView> {
      open(nil, frameScratch, width: 700, height: 600, style: [.titled, .resizable]).0
    }
    let (first, second) = (frameWin(), frameWin())
    defer { for win in [first, second] { win.close() } }
    try await waitReq { frameReg.frameOwner?.window === first.window }
    let firstFrame = try #require(NSScreen.main).visibleFrame.insetBy(dx: 64, dy: 64)
    let otherFrame = firstFrame.offsetBy(dx: 28, dy: 32)
    first.window.setFrame(firstFrame, display: false)
    second.window.setFrame(otherFrame, display: false)
    let before = second.window.frame
    first.host.subviews = []
    await first.settleTasks()
    first.window.close()
    try await waitReq { frameReg.frameOwner?.window === second.window }
    checks = checks && restored == Array(ids.reversed()) && second.window.frame == before
    second.window.setFrame(otherFrame.insetBy(dx: 9, dy: 7), display: false)
    let expected = second.window.frame
    second.window.close()
    let reopened = frameWin()
    defer { reopened.close() }
    try await waitReq { reopened.window.frame == expected }
    #expect(checks)
  }

  @Test func replacingContentAndQuittingPreservePerWindowTabs() async throws {
    var sessions: [ServerSession] = []
    let scratch = try TestScratch(
      launchArguments: ["-OmnigentDemo"],
      makeDemoSession: {
        let sess = try ServerSession.demo()
        sessions.append(sess)
        return sess
      })
    defer { scratch.remove() }
    let reg = scratch.desktop.registry
    let bind = WindowBinding(ServerWindowID(serverURL: demoURL))
    let (id, root) = (bind.id.instance, { bind.view(services: scratch.services) })
    let screen = OffscreenWindow(root(), width: 1080, height: 720)
    defer { screen.close() }
    try await waitReq { reg.entry(id)?.isReady == true }
    let first = try #require(sessions.first)
    reg.deliver(.conversation(sessionID: "demo-notes"), to: id)
    try await waitReq { reg.entry(id)?.viewedSessionID == "demo-notes" }
    let tabs = try #require(first.tabs.current)
    first.connection.conversation("demo-notes")?.composer.text = "Unsent draft"
    try arrange(tabs)
    let saved = tabs.snapshot
    func remount() {
      let view = root()
      (view.frame, view.autoresizingMask) = (screen.host.bounds, [.width, .height])
      screen.host.addSubview(view)
    }
    func unmount() async {
      screen.host.subviews = []
      await screen.settleTasks()
    }
    await unmount()
    var checks = reg.entry(id)?.isReady == false
    remount()
    try await waitReq { reg.entry(id)?.isReady == true }
    checks =
      checks && sessions.count == 1 && first.tabs.current === tabs && tabs.snapshot == saved
      && first.connection.conversation("demo-notes")?.composer.text == "Unsent draft"
    await unmount()
    reg.deliver(.conversation(sessionID: "demo-design"), to: id)
    checks = checks && reg.pendingRoute(for: id) == .conversation(sessionID: "demo-design")
    remount()
    let routedDesign = try await waitUntil { reg.entry(id)?.viewedSessionID == "demo-design" }
    let wsBefore = scratch.services.workspace(for: id)
    await unmount()
    screen.window.close()
    checks =
      checks && routedDesign && reg.entry(id) == nil
      && scratch.services.workspace(for: id) !== wsBefore
    let quitScratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { quitScratch.remove() }
    let (bindA, bindB) = (
      WindowBinding(ServerWindowID(serverURL: demoURL)),
      WindowBinding(ServerWindowID(serverURL: demoURL))
    )
    let (winA, winB) = (
      OffscreenWindow(bindA.view(services: quitScratch.services)),
      OffscreenWindow(bindB.view(services: quitScratch.services))
    )
    defer { for win in [winA, winB] { win.close() } }
    let qReg = quitScratch.desktop.registry
    qReg.deliver(.conversation(sessionID: "demo-notes"), to: bindA.id.instance)
    qReg.deliver(.conversation(sessionID: "demo-design"), to: bindB.id.instance)
    try await waitReq {
      qReg.entry(bindA.id.instance)?.viewedSessionID == "demo-notes"
        && qReg.entry(bindB.id.instance)?.viewedSessionID == "demo-design"
    }
    let oldTabs = try #require(
      quitScratch.services.workspace(for: bindA.id.instance).session?.tabs.current)
    try arrange(oldTabs)
    let snap = oldTabs.snapshot
    quitScratch.services.willTerminate()
    for win in [winA, winB] { win.window.close() }
    let desktop = quitScratch.isolation.makeDesktop()
    let reopened = quitScratch.isolation.makeServices(
      desktop: desktop, launchArguments: ["-OmnigentDemo"])
    let (reopenB, reopenA) = (
      OffscreenWindow(bindB.view(services: reopened)),
      OffscreenWindow(bindA.view(services: reopened))
    )
    defer { for win in [reopenB, reopenA] { win.close() } }
    try await waitReq {
      desktop.registry.entry(bindA.id.instance)?.viewedSessionID == "demo-notes"
        && desktop.registry.entry(bindB.id.instance)?.viewedSessionID == "demo-design"
    }
    let newTabs = try #require(reopened.workspace(for: bindA.id.instance).session?.tabs.current)
    #expect(
      checks && newTabs.splitState == oldTabs.splitState
        && newTabs.snapshot.tabs.map(\.id) == snap.tabs.map(\.id))
  }

  @Test func failingServerWakeRetryLinksNewWindowAndHostConfirmation() async throws {
    let (failURL, http) = (
      try reqURL("https://failing-\(UUID()).example.com"),
      FakeHttpTransport(failingWith: .Other(message: "refused"))
    )
    let failScratch = try TestScratch(
      launchArguments: ["-OmnigentDemo"],
      makeDemoSession: { try FakeServerSession.make(http: http) })
    defer { failScratch.remove() }
    let (failWin, failBind) = open(failURL, failScratch)
    defer { failWin.close() }
    let msg = "Could not connect to \(failURL.absoluteString)"
    let logged = try await AppLog.waitFor(msg)
    let beforeCount = try AppLog.messages(containing: msg).count
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
    let retried = try await AppLog.waitFor(msg, count: beforeCount + 1)
    let scratch = try TestScratch(localServerCapability: .available)
    defer { scratch.remove() }
    var (openedWins, openedSet, asked): ([ServerWindowID], [SettingsDestination], [URL]) = (
      [], [], []
    )
    scratch.desktop.router.requestWindow = {}
    scratch.desktop.router.attachWindowOpener { openedWins.append($0) }
    let bind = WindowBinding(ServerWindowID(serverURL: nil))
    let root = ServerWindowRoot(
      id: NativeValue(get: { bind.id }, set: { bind.id = $0 }), services: scratch.services)
    let spy = OpenSettingsDestinationAction { openedSet.append($0) }
    let sess = ServerSession(connection: try await PreviewData.connectedDemoStore())
    let srv = try #require(sess.connection.supervisedServerURL)
    root.apply(.settings(section: "mcp"), in: sess, openSettingsAt: spy)
    try #require(root.serverSwitching(sess, openSettingsAt: spy).openSettings)()
    root.openNewWindow(on: "session")
    try await Task.sleep(for: .milliseconds(50))
    let (unboundEmpty, url) = (openedWins.isEmpty, try reqURL("https://omnigent.example.com"))
    bind.id = bind.id.rebound(to: url)
    root.openNewWindow(on: "session")
    let openedNew = try await waitUntil { !openedWins.isEmpty }
    let unavailable = try TestScratch()
    defer { unavailable.remove() }
    let noHostNil =
      ServerWindowRoot(
        id: NativeValue(get: { bind.id }, set: { bind.id = $0 }), services: unavailable.services
      )
      .useThisMachine == nil
    let mgr = scratch.desktop.localServer
    mgr.confirmHostMode = { hostURL in
      await Task.yield()
      asked.append(hostURL)
      return false
    }
    let status = await (try #require(root.useThisMachine))(url)
    #expect(
      logged && retried && !http.requests.isEmpty && failBind.id.serverURL == failURL
        && failScratch.desktop.registry.entry(failBind.id.instance)?.isReady == false
        && failScratch.services.recentServers.urls.isEmpty
        && openedSet == [
          DeepLinkDestinations.settings(section: "mcp", server: srv), .server(url: srv, pane: nil),
        ]
        && unboundEmpty && openedNew && openedWins.map(\.serverURL) == [url] && noHostNil
        && asked == [url] && status == mgr.host.summary
        && mgr.hostLog.text.contains("was not allowed"))
  }
}

@MainActor struct ServerWindowActionsTests {
  @Test func actionsRebindingSignInBrowserTabFindZoomAndSettingsWiring() throws {
    let (scratch, sess) = (try TestScratch(), try ServerSession.demo())
    defer { scratch.remove() }
    let (demoURL, other) = (
      URL(string: ServerSession.demoServerURL), try reqURL("https://other.example.com")
    )
    func root(_ bind: WindowBinding) -> ServerWindowRoot {
      ServerWindowRoot(id: NativeValue.constant(bind).id, services: scratch.services)
    }
    let unbound = root(WindowBinding(ServerWindowID(serverURL: nil))).actions(sess)
    let bind = WindowBinding(ServerWindowID(serverURL: demoURL))
    let inst = bind.id.instance
    try #require(root(bind).actions(sess).changeServer)()
    var checks =
      unbound.newSession == nil && unbound.changeServer == nil && unbound.reconnect == nil
      && unbound.signOut == nil && unbound.find == nil && unbound.zoom == nil
      && bind.id.serverURL == nil && bind.id.instance == inst
    bind.id = bind.id.rebound(to: demoURL)
    let switching = root(bind).serverSwitching(sess, openSettingsAt: .init { _ in })
    switching.switchTo(try reqURL(ServerSession.demoServerURL + "/"))
    checks = checks && bind.id.serverURL == demoURL
    switching.switchTo(other)
    checks = checks && bind.id.serverURL == other
    switching.addServer()
    checks = checks && bind.id.serverURL == nil
    bind.id = bind.id.rebound(to: demoURL)
    scratch.services.recentServers.record(other)
    root(bind).configure(sess)
    sess.signIn.onServerChange(other)
    checks = checks && bind.id.serverURL == other
    sess.signIn.onServerChange(nil)
    checks =
      checks && bind.id.serverURL == nil
      && sess.signIn.directory.recentServers == [other.absoluteString]
    sess.signIn.forgetServer(other.absoluteString)
    let boundRoot = root(WindowBinding(ServerWindowID(serverURL: demoURL)))
    checks = checks && boundRoot.actions(sess).zoom == nil
    let pageID = scratch.services.browserTabs.makePage(url: try reqURL("https://example.com")).id
    let page = try #require(scratch.services.browserTabs.page(pageID))
    sess.tabs.show(.session("session"))
    sess.tabs.open(.browser(browserID: pageID))
    let acts = boundRoot.actions(sess)
    let (zoom, find) = (try #require(acts.zoom), try #require(acts.find))
    zoom.zoomIn()
    checks = checks && page.zoomFactor > 1
    for _ in 0..<2 { zoom.zoomOut() }
    checks = checks && page.zoomFactor < 1
    zoom.reset()
    find.show()
    find.next()
    find.previous()
    try #require(find.useSelection)()
    let closedTab = try scratch.services.browserTabs.close(pageID) != nil
    let nav = SettingsNavigator()
    let winPage = ServerWindowRoot.windowPage(nav)
    checks = checks && !winPage.isShown()
    winPage.setShown(true)
    checks = checks && nav.isPresented && winPage.isShown()
    winPage.setShown(false)
    scratch.desktop.registry.setSettingsPage(for: ServerWindowID(serverURL: nil).instance, winPage)
    let (toggle, show) = (
      OmnigentMacApp.showSettings(desktop: scratch.desktop, toggling: true),
      OmnigentMacApp.showSettings(desktop: scratch.desktop, toggling: false)
    )
    for want in [true, false] {
      toggle()
      checks = checks && nav.isPresented == want
    }
    show()
    show()
    #expect(
      checks && scratch.services.recentServers.urls.isEmpty
        && sess.signIn.directory.recentServers.isEmpty && page.zoomFactor == 1
        && page.find.isVisible && closedTab
        && !ServerWindowRoot.leavesSettings(.settings(section: nil))
        && ServerWindowRoot.leavesSettings(.home)
        && ServerWindowRoot.leavesSettings(.conversation(sessionID: "demo-notes"))
        && nav.isPresented)
  }
}

@MainActor
@Suite("Live server streaming", .enabled(if: LiveServer.current != nil), .serialized)
struct LiveServerStreamingTests {
  @Test func aReplyStreamsAndStopEndsASlowOne() async throws {
    let (live, conn) = (try #require(LiveServer.current), ConnectionStore())
    await conn.connect(serverURL: live.url)
    guard conn.isSignedIn else { throw LiveServerError("not connected: \(conn.phase)") }
    let conv = try #require(conn.conversation(live.sessionID))
    defer { conn.closeConversation(live.sessionID) }
    func reply(_ marker: String) -> Row? { conv.transcriptRows.last { $0.text.contains(marker) } }
    func status(_ marker: String) -> String {
      let row = reply(marker)
      return "status \(String(describing: conv.header?.status)), link \(conv.link), "
        + "reply \(row.map { "\($0.id) streaming=\($0.isStreaming) interrupted=\($0.interrupted)" } ?? "none"), "
        + "errors \(conv.errors), last failure \(conv.lastFailure ?? "none")"
    }
    func sendAndWait(_ text: String, marker: String) async throws {
      conv.composer.text = text
      await conv.composer.send()
      if let err = conv.composer.lastError {
        throw LiveServerError("sending \(text) failed: \(err)")
      }
      guard try await waitUntil({ reply(marker) != nil }, seconds: 60, stepMs: 50) else {
        throw LiveServerError("no reply \(marker): \(status(marker))")
      }
    }
    let hydrated = try await waitUntil({ conv.isHydrated }, seconds: 30, stepMs: 50)
    let (hello, slow) = ("[\(live.tag)-hello]", "[\(live.tag)-slow]")
    try await sendAndWait("Say hello, please. \(live.tag)-step1", marker: hello)
    let finished = try await waitUntil(
      { !conv.isRunning && reply(hello)?.isStreaming == false }, seconds: 60, stepMs: 50)
    try await sendAndWait("Now take your time. \(live.tag)-step2", marker: slow)
    await conv.interrupt()
    let interrupted = try await waitUntil(
      { reply(slow)?.interrupted == true }, seconds: 30, stepMs: 50)
    #expect(
      hydrated && finished && conv.errors.isEmpty && interrupted
        && !(reply(slow)?.text ?? "").contains("word120 word1 word2"),
      "errors=\(conv.errors) state=\(status(slow))")
  }
}

nonisolated struct LiveServer: Sendable {
  let (url, sessionID, tag): (String, String, String)
  static let current: Self? = {
    let env = ProcessInfo.processInfo.environment
    guard let url = env["OMNIGENT_E2E_SERVER_URL"], let id = env["OMNIGENT_E2E_SESSION_ID"] else {
      return nil
    }
    return Self(url: url, sessionID: id, tag: env["OMNIGENT_E2E_TAG"] ?? "run")
  }()
}

struct LiveServerError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}
