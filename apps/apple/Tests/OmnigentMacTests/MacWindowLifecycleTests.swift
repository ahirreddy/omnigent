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
    let binding = WindowBinding(ServerWindowID(serverURL: url))
    return (
      OffscreenWindow(
        binding.view(services: scratch.services), width: width, height: height, styleMask: style),
      binding
    )
  }
  private func requireUntil(_ condition: () throws -> Bool) async throws {
    let ok = try await waitUntil(condition)
    try #require(ok)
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
    let (unbound, unboundBinding) = open(nil, scratch)
    defer { unbound.close() }
    try await requireUntil { reg.entry(unboundBinding.id.instance) != nil }
    #expect(
      reg.entry(unboundBinding.id.instance)?.isReady == false && !unbound.controlFrames.isEmpty)
    let (screen, binding) = open(demoURL, scratch)
    let id = binding.id.instance
    try await requireUntil { reg.entry(id)?.isReady == true }
    #expect(reg.entry(id)?.id.serverURL == demoURL)
    for (route, expectedSession) in [
      (.conversation(sessionID: "demo-notes"), "demo-notes"),
      (.message(sessionID: "demo-design", messageID: "m1"), "demo-design"), (.home, nil),
    ] as [(AppRoute, String?)] {
      reg.deliver(route, to: id)
      try await requireUntil { reg.entry(id)?.viewedSessionID == expectedSession }
    }
    binding.id = binding.id.rebound(to: nil)
    try await requireUntil { reg.entry(id)?.isReady == false }
    screen.window.close()
    try await requireUntil { reg.entry(id) == nil }
    let (session, other) = (
      ServerSession(connection: try await PreviewData.connectedDemoStore()),
      try reqURL("https://other.example.com")
    )
    #expect(
      ServerWindowRoot.title(session, boundTo: nil) == "Omnigent"
        && ServerWindowRoot.title(session, boundTo: demoURL) == "This Mac"
        && ServerWindowRoot.title(session, boundTo: other).contains("other.example.com")
        && ServerWindowRoot.isReady(session, boundTo: demoURL)
        && !ServerWindowRoot.isReady(session, boundTo: nil)
        && !ServerWindowRoot.isReady(session, boundTo: other)
        && !ServerWindowRoot.isConnecting(session, to: other)
        && ServerWindowRoot.sameServer(demoURL, URL(string: ServerSession.demoServerURL + "/"))
        && !ServerWindowRoot.sameServer(nil, demoURL))
  }

  @Test func appKitHeadlessConnectRestorationAndFramePersistence() async throws {
    let scratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { scratch.remove() }
    let headlessID = ServerWindowID(serverURL: demoURL)
    let workspace = scratch.services.workspace(for: headlessID.instance)
    let headless = PrimaryWorkspaceWindowController(
      id: headlessID, registry: scratch.desktop.registry, restoring: false
    ) { ServerWindowRoot(id: $0, services: scratch.services) }
    defer { headless.close() }
    let hWin = try #require(headless.window)
    hWin.contentViewController = nil
    try await requireUntil { workspace.session?.isSignedIn == true }
    let session = try #require(workspace.session)
    workspace.selection = .session("demo-notes")
    try await requireUntil { session.tabs.page == workspace.selection }
    #expect(session.openSessionIDs.contains("demo-notes") && !hWin.isVisible)
    let ids = [
      ServerWindowID(serverURL: demoURL), ServerWindowID(serverURL: demoURL),
      ServerWindowID(serverURL: nil),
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
      #expect(
        !win.isVisible && win.delegate === owner && owner.windowShouldClose(win)
          && itemWS.settings.isPresented == (id == ids[0])
          && scratch.desktop.registry.commandWindow(for: win) == id.instance && win.isRestorable
          && win.restorationClass === PrimaryWorkspaceWindowController.self)
    }
    var restored: [ServerWindowID] = []
    for owner in owners.reversed() {
      let win = try #require(owner.window)
      let archive = NSKeyedArchiver(requiringSecureCoding: true)
      owner.window(win, willEncodeRestorableState: archive)
      archive.finishEncoding()
      let state = try NSKeyedUnarchiver(forReadingFrom: archive.encodedData)
      defer { state.finishDecoding() }
      let winID = try #require(win.identifier)
      let decoded = try #require(
        PrimaryWorkspaceWindowController.restoredID(winID, state: state))
      restored.append(decoded)
      let (hidden, checkWS) = (decoded == ids[0], ServerWindowWorkspace(defaults: scratch.defaults))
      checkWS.sidebarVisibility.restore(isHidden: !hidden)
      PrimaryWorkspaceWindowController.restorePreferences(checkWS, from: state)
      #expect(
        PrimaryWorkspaceWindowController.restoredID(.init("utility"), state: state) == nil
          && checkWS.sidebarVisibility.isHidden == hidden
          && checkWS.transcriptStyle == (hidden ? "cli" : decoded == ids[1] ? "chat" : ""))
    }
    #expect(restored == Array(ids.reversed()))
    let frameScratch = try TestScratch()
    defer { frameScratch.remove() }
    let frameName = "WindowFrame-\(UUID().uuidString)"
    defer { NSWindow.removeFrame(usingName: frameName) }
    let frameReg = frameScratch.desktop.registry
    frameReg.frameAutosaveName = frameName
    func frameWin() -> OffscreenWindow<NSView> {
      open(nil, frameScratch, width: 700, height: 600, style: [.titled, .resizable]).0
    }
    let (first, second) = (frameWin(), frameWin())
    defer { for win in [first, second] { win.close() } }
    try await requireUntil { frameReg.frameOwner?.window === first.window }
    let firstFrame = try #require(NSScreen.main).visibleFrame.insetBy(dx: 64, dy: 64)
    let otherFrame = firstFrame.offsetBy(dx: 28, dy: 32)
    first.window.setFrame(firstFrame, display: false)
    second.window.setFrame(otherFrame, display: false)
    let before = second.window.frame
    first.host.subviews = []
    await first.settleTasks()
    first.window.close()
    try await requireUntil { frameReg.frameOwner?.window === second.window }
    #expect(second.window.frame == before)
    second.window.setFrame(otherFrame.insetBy(dx: 9, dy: 7), display: false)
    let expected = second.window.frame
    second.window.close()
    let reopened = frameWin()
    defer { reopened.close() }
    try await requireUntil { reopened.window.frame == expected }
  }

  @Test func replacingContentAndQuittingPreservePerWindowTabs() async throws {
    var sessions: [ServerSession] = []
    let scratch = try TestScratch(
      launchArguments: ["-OmnigentDemo"],
      makeDemoSession: {
        let session = try ServerSession.demo()
        sessions.append(session)
        return session
      })
    defer { scratch.remove() }
    let reg = scratch.desktop.registry
    let binding = WindowBinding(ServerWindowID(serverURL: demoURL))
    let (id, root) = (binding.id.instance, { binding.view(services: scratch.services) })
    let screen = OffscreenWindow(root(), width: 1080, height: 720)
    defer { screen.close() }
    try await requireUntil { reg.entry(id)?.isReady == true }
    let first = try #require(sessions.first)
    reg.deliver(.conversation(sessionID: "demo-notes"), to: id)
    try await requireUntil { reg.entry(id)?.viewedSessionID == "demo-notes" }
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
    let detachedReady = reg.entry(id)?.isReady
    remount()
    try await requireUntil { reg.entry(id)?.isReady == true }
    let keptDraft =
      sessions.count == 1 && first.tabs.current === tabs && tabs.snapshot == saved
      && first.connection.conversation("demo-notes")?.composer.text == "Unsent draft"
    await unmount()
    reg.deliver(.conversation(sessionID: "demo-design"), to: id)
    let pending = reg.pendingRoute(for: id)
    remount()
    let routedDesign = try await waitUntil { reg.entry(id)?.viewedSessionID == "demo-design" }
    let workspace = scratch.services.workspace(for: id)
    await unmount()
    screen.window.close()
    #expect(
      detachedReady == false && keptDraft && pending == .conversation(sessionID: "demo-design")
        && routedDesign && reg.entry(id) == nil && scratch.services.workspace(for: id) !== workspace
    )
    let quitScratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { quitScratch.remove() }
    let (bindingA, bindingB) = (
      WindowBinding(ServerWindowID(serverURL: demoURL)),
      WindowBinding(ServerWindowID(serverURL: demoURL))
    )
    let (windowA, windowB) = (
      OffscreenWindow(bindingA.view(services: quitScratch.services)),
      OffscreenWindow(bindingB.view(services: quitScratch.services))
    )
    defer { for win in [windowA, windowB] { win.close() } }
    let qReg = quitScratch.desktop.registry
    qReg.deliver(.conversation(sessionID: "demo-notes"), to: bindingA.id.instance)
    qReg.deliver(.conversation(sessionID: "demo-design"), to: bindingB.id.instance)
    try await requireUntil {
      qReg.entry(bindingA.id.instance)?.viewedSessionID == "demo-notes"
        && qReg.entry(bindingB.id.instance)?.viewedSessionID == "demo-design"
    }
    let oldTabs = try #require(
      quitScratch.services.workspace(for: bindingA.id.instance).session?.tabs.current)
    try arrange(oldTabs)
    let snapshot = oldTabs.snapshot
    quitScratch.services.willTerminate()
    for win in [windowA, windowB] { win.window.close() }
    let desktop = quitScratch.isolation.makeDesktop()
    let reopened = quitScratch.isolation.makeServices(
      desktop: desktop, launchArguments: ["-OmnigentDemo"])
    let (reopenB, reopenA) = (
      OffscreenWindow(bindingB.view(services: reopened)),
      OffscreenWindow(bindingA.view(services: reopened))
    )
    defer { for win in [reopenB, reopenA] { win.close() } }
    try await requireUntil {
      desktop.registry.entry(bindingA.id.instance)?.viewedSessionID == "demo-notes"
        && desktop.registry.entry(bindingB.id.instance)?.viewedSessionID == "demo-design"
    }
    let newTabs = try #require(reopened.workspace(for: bindingA.id.instance).session?.tabs.current)
    #expect(
      newTabs.splitState == oldTabs.splitState
        && newTabs.snapshot.tabs.map(\.id) == snapshot.tabs.map(\.id))
  }

  @Test func failingServerWakeRetryLinksNewWindowAndHostConfirmation() async throws {
    let (failURL, http) = (
      try reqURL("https://failing-\(UUID().uuidString).example.com"),
      FakeHttpTransport(failingWith: .Other(message: "refused"))
    )
    let failScratch = try TestScratch(
      launchArguments: ["-OmnigentDemo"],
      makeDemoSession: { try FakeServerSession.make(http: http) })
    defer { failScratch.remove() }
    let (failWin, failBinding) = open(failURL, failScratch)
    defer { failWin.close() }
    let message = "Could not connect to \(failURL.absoluteString)"
    let logged = try await AppLog.waitFor(message)
    let beforeCount = try AppLog.messages(containing: message).count
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
    let retried = try await AppLog.waitFor(message, count: beforeCount + 1)
    #expect(
      logged && retried && !http.requests.isEmpty && failBinding.id.serverURL == failURL
        && failScratch.desktop.registry.entry(failBinding.id.instance)?.isReady == false
        && failScratch.services.recentServers.urls.isEmpty)
    let scratch = try TestScratch(localServerCapability: .available)
    defer { scratch.remove() }
    var (openedWindows, openedSettings, asked): ([ServerWindowID], [SettingsDestination], [URL]) = (
      [], [], []
    )
    scratch.desktop.router.requestWindow = {}
    scratch.desktop.router.attachWindowOpener { openedWindows.append($0) }
    let binding = WindowBinding(ServerWindowID(serverURL: nil))
    let root = ServerWindowRoot(
      id: NativeValue(get: { binding.id }, set: { binding.id = $0 }), services: scratch.services)
    let spy = OpenSettingsDestinationAction { openedSettings.append($0) }
    let session = ServerSession(connection: try await PreviewData.connectedDemoStore())
    let server = try #require(session.connection.supervisedServerURL)
    root.apply(.settings(section: "mcp"), in: session, openSettingsAt: spy)
    try #require(root.serverSwitching(session, openSettingsAt: spy).openSettings)()
    root.openNewWindow(on: "session")
    try await Task.sleep(for: .milliseconds(50))
    let (unboundEmpty, url) = (openedWindows.isEmpty, try reqURL("https://omnigent.example.com"))
    binding.id = binding.id.rebound(to: url)
    root.openNewWindow(on: "session")
    let openedNew = try await waitUntil { !openedWindows.isEmpty }
    let unavailable = try TestScratch()
    defer { unavailable.remove() }
    let noHostNil =
      ServerWindowRoot(
        id: NativeValue(get: { binding.id }, set: { binding.id = $0 }),
        services: unavailable.services
      ).useThisMachine == nil
    let manager = scratch.desktop.localServer
    manager.confirmHostMode = { hostURL in
      await Task.yield()
      asked.append(hostURL)
      return false
    }
    let status = await (try #require(root.useThisMachine))(url)
    #expect(
      openedSettings == [
        DeepLinkDestinations.settings(section: "mcp", server: server),
        .server(url: server, pane: nil),
      ] && unboundEmpty && openedNew && openedWindows.map(\.serverURL) == [url] && noHostNil
        && asked == [url] && status == manager.host.summary
        && manager.hostLog.text.contains("was not allowed"))
  }
}

@MainActor struct ServerWindowActionsTests {
  @Test func actionsRebindingSignInBrowserTabFindZoomAndSettingsWiring() throws {
    let (scratch, session) = (try TestScratch(), try ServerSession.demo())
    defer { scratch.remove() }
    let (demoURL, other) = (
      URL(string: ServerSession.demoServerURL), try reqURL("https://other.example.com")
    )
    func root(_ bind: WindowBinding) -> ServerWindowRoot {
      ServerWindowRoot(id: NativeValue.constant(bind).id, services: scratch.services)
    }
    let unbound = root(WindowBinding(ServerWindowID(serverURL: nil))).actions(session)
    let binding = WindowBinding(ServerWindowID(serverURL: demoURL))
    let instance = binding.id.instance
    try #require(root(binding).actions(session).changeServer)()
    let cleared = binding.id.serverURL == nil && binding.id.instance == instance
    binding.id = binding.id.rebound(to: demoURL)
    let switching = root(binding).serverSwitching(session, openSettingsAt: .init { _ in })
    switching.switchTo(try reqURL(ServerSession.demoServerURL + "/"))
    let keptSame = binding.id.serverURL == demoURL
    switching.switchTo(other)
    let switchedOther = binding.id.serverURL == other
    switching.addServer()
    let addedNil = binding.id.serverURL == nil
    binding.id = binding.id.rebound(to: demoURL)
    scratch.services.recentServers.record(other)
    root(binding).configure(session)
    session.signIn.onServerChange(other)
    let signedOther = binding.id.serverURL == other
    session.signIn.onServerChange(nil)
    let recentsBefore = session.signIn.directory.recentServers
    session.signIn.forgetServer(other.absoluteString)
    let boundRoot = root(WindowBinding(ServerWindowID(serverURL: demoURL)))
    let noZoom = boundRoot.actions(session).zoom == nil
    let pageID = scratch.services.browserTabs.makePage(url: try reqURL("https://example.com")).id
    let page = try #require(scratch.services.browserTabs.page(pageID))
    session.tabs.show(.session("session"))
    session.tabs.open(.browser(browserID: pageID))
    let acts = boundRoot.actions(session)
    let (zoom, find) = (try #require(acts.zoom), try #require(acts.find))
    zoom.zoomIn()
    let zoomedIn = page.zoomFactor > 1
    for _ in 0..<2 { zoom.zoomOut() }
    let zoomedOut = page.zoomFactor < 1
    zoom.reset()
    find.show()
    find.next()
    find.previous()
    let useSelection = try #require(find.useSelection)
    useSelection()
    let closedTab = try scratch.services.browserTabs.close(pageID) != nil
    let nav = SettingsNavigator()
    let winPage = ServerWindowRoot.windowPage(nav)
    let initiallyHidden = !winPage.isShown()
    winPage.setShown(true)
    let shownNow = nav.isPresented && winPage.isShown()
    winPage.setShown(false)
    scratch.desktop.registry.setSettingsPage(for: ServerWindowID(serverURL: nil).instance, winPage)
    let (toggle, show) = (
      OmnigentMacApp.showSettings(desktop: scratch.desktop, toggling: true),
      OmnigentMacApp.showSettings(desktop: scratch.desktop, toggling: false)
    )
    toggle()
    let toggledOn = nav.isPresented
    toggle()
    let toggledOff = !nav.isPresented
    show()
    show()
    #expect(
      unbound.newSession == nil && unbound.changeServer == nil && unbound.reconnect == nil
        && unbound.signOut == nil && unbound.find == nil && unbound.zoom == nil && cleared
        && keptSame && switchedOther && addedNil && signedOther && binding.id.serverURL == nil
        && recentsBefore == [other.absoluteString] && scratch.services.recentServers.urls.isEmpty
        && session.signIn.directory.recentServers.isEmpty && noZoom && zoomedIn && zoomedOut
        && page.zoomFactor == 1 && page.find.isVisible && closedTab && initiallyHidden && shownNow
        && !ServerWindowRoot.leavesSettings(.settings(section: nil))
        && ServerWindowRoot.leavesSettings(.home)
        && ServerWindowRoot.leavesSettings(.conversation(sessionID: "demo-notes")) && toggledOn
        && toggledOff && nav.isPresented)
  }
}

@MainActor
@Suite("Live server streaming", .enabled(if: LiveServer.current != nil), .serialized)
struct LiveServerStreamingTests {
  @Test func aReplyStreamsAndStopEndsASlowOne() async throws {
    let (live, connection) = (try #require(LiveServer.current), ConnectionStore())
    await connection.connect(serverURL: live.url)
    guard connection.isSignedIn else { throw LiveServerError("not connected: \(connection.phase)") }
    let conversation = try #require(connection.conversation(live.sessionID))
    defer { connection.closeConversation(live.sessionID) }
    func reply(_ marker: String) -> Row? {
      conversation.transcriptRows.last { $0.text.contains(marker) }
    }
    func status(_ marker: String) -> String {
      let row = reply(marker)
      return
        "status \(String(describing: conversation.header?.status)), link \(conversation.link), "
        + "reply \(row.map { "\($0.id) streaming=\($0.isStreaming) interrupted=\($0.interrupted)" } ?? "none"), "
        + "errors \(conversation.errors), last failure \(conversation.lastFailure ?? "none")"
    }
    func sendAndWait(_ text: String, marker: String) async throws {
      conversation.composer.text = text
      await conversation.composer.send()
      if let error = conversation.composer.lastError {
        throw LiveServerError("sending \(text) failed: \(error)")
      }
      guard try await waitUntil({ reply(marker) != nil }, seconds: 60, stepMs: 50) else {
        throw LiveServerError("no reply \(marker): \(status(marker))")
      }
    }
    let hydrated = try await waitUntil({ conversation.isHydrated }, seconds: 30, stepMs: 50)
    let (hello, slow) = ("[\(live.tag)-hello]", "[\(live.tag)-slow]")
    try await sendAndWait("Say hello, please. \(live.tag)-step1", marker: hello)
    let finished = try await waitUntil(
      { !conversation.isRunning && reply(hello)?.isStreaming == false }, seconds: 60, stepMs: 50)
    try await sendAndWait("Now take your time. \(live.tag)-step2", marker: slow)
    await conversation.interrupt()
    let interrupted = try await waitUntil(
      { reply(slow)?.interrupted == true }, seconds: 30, stepMs: 50)
    #expect(
      hydrated && finished && conversation.errors.isEmpty && interrupted
        && !(reply(slow)?.text ?? "").contains("word120 word1 word2"),
      "errors=\(conversation.errors) state=\(status(slow))")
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
