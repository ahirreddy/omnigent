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

#if OMNIGENT_CHROMIUM
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

/// A real server window on the core's offline demo server: lifecycle, routing, restoration,
/// frame persistence, and per-window tab preservation.
@MainActor
@Suite(.enabled(if: HostedOffscreen.isAllowed), .serialized)
struct ServerWindowRootTests {
  @MainActor @Observable
  final class WindowBinding {
    var id: ServerWindowID
    init(_ id: ServerWindowID) { self.id = id }

    func view(services: AppServices) -> ServerWorkspaceView {
      ServerWindowRoot(id: NativeValue.constant(self).id, services: services).makeView()
    }
  }

  private let demoURL = URL(string: ServerSession.demoServerURL)

  func waitFor(_ condition: () -> Bool, seconds: Double = 10) async throws -> Bool {
    let deadline = Date(timeIntervalSinceNow: seconds)
    while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    return condition()
  }

  private func open(on url: URL?, scratch: TestScratch) -> (
    OffscreenWindow<NSView>, WindowBinding
  ) {
    let binding = WindowBinding(ServerWindowID(serverURL: url))
    let screen = OffscreenWindow(
      binding.view(services: scratch.services), width: 1200, height: 800)
    return (screen, binding)
  }

  private func state(of instance: UUID, in registry: ServerWindowRegistry) -> Comment {
    let pending = registry.pendingRoute(for: instance)
    return
      "entry \(String(describing: registry.entry(instance))), pending \(String(describing: pending))"
  }

  private func demoScratch() throws -> TestScratch {
    try TestScratch(launchArguments: ["-OmnigentDemo"])
  }

  @Test func aWindowOnTheDemoServerBecomesReady() async throws {
    let scratch = try demoScratch()
    defer { scratch.remove() }
    let (screen, binding) = open(on: demoURL, scratch: scratch)
    defer { screen.close() }
    let registry = scratch.desktop.registry
    #expect(try await waitFor { registry.entry(binding.id.instance)?.isReady == true })
    #expect(registry.entry(binding.id.instance)?.id.serverURL == demoURL)
  }

  @Test func aLinkToAConversationShowsIt() async throws {
    let scratch = try demoScratch()
    defer { scratch.remove() }
    let (screen, binding) = open(on: demoURL, scratch: scratch)
    defer { screen.close() }
    let registry = scratch.desktop.registry
    let instance = binding.id.instance
    #expect(try await waitFor { registry.entry(instance)?.isReady == true })

    registry.deliver(.conversation(sessionID: "demo-notes"), to: instance)
    #expect(try await waitFor { registry.entry(instance)?.viewedSessionID == "demo-notes" })

    registry.deliver(.message(sessionID: "demo-design", messageID: "m1"), to: instance)
    #expect(
      try await waitFor { registry.entry(instance)?.viewedSessionID == "demo-design" },
      state(of: instance, in: registry))

    registry.deliver(.home, to: instance)
    #expect(
      try await waitFor { registry.entry(instance)?.viewedSessionID == nil },
      state(of: instance, in: registry))
  }

  @Test func aWindowWithNoServerShowsTheConnectScreenAndIsNotReady() async throws {
    let scratch = try demoScratch()
    defer { scratch.remove() }
    let (screen, binding) = open(on: nil, scratch: scratch)
    defer { screen.close() }
    let registry = scratch.desktop.registry
    #expect(try await waitFor { registry.entry(binding.id.instance) != nil })
    #expect(registry.entry(binding.id.instance)?.isReady == false)
    #expect(binding.id.serverURL == nil)
    #expect(!screen.controlFrames.isEmpty)
  }

  @Test func closingTheWindowLeavesTheRegistry() async throws {
    let scratch = try demoScratch()
    defer { scratch.remove() }
    let (screen, binding) = open(on: demoURL, scratch: scratch)
    let registry = scratch.desktop.registry
    #expect(try await waitFor { registry.entry(binding.id.instance) != nil })
    screen.window.close()
    #expect(try await waitFor { registry.entry(binding.id.instance) == nil })
  }

  @Test func titleAndReadinessFollowOnlyTheBoundServer() async throws {
    let store = try await PreviewData.connectedDemoStore()
    let session = ServerSession(connection: store)
    #expect(ServerWindowRoot.title(session, boundTo: nil) == "Omnigent")
    #expect(ServerWindowRoot.title(session, boundTo: demoURL) == "This Mac")
    #expect(
      ServerWindowRoot.title(session, boundTo: URL(string: "https://omnigent.example.com"))
        .contains("omnigent.example.com"))
    #expect(ServerWindowRoot.isReady(session, boundTo: demoURL))
    #expect(!ServerWindowRoot.isReady(session, boundTo: nil))
    #expect(!ServerWindowRoot.isReady(session, boundTo: URL(string: "https://other.example.com")))
    #expect(
      try !ServerWindowRoot.isConnecting(
        session, to: #require(URL(string: "https://other.example.com"))))
    #expect(ServerWindowRoot.sameServer(demoURL, URL(string: ServerSession.demoServerURL + "/")))
    #expect(!ServerWindowRoot.sameServer(nil, demoURL))
  }

  @Test func aWindowBackOnTheConnectScreenIsNotReady() async throws {
    let scratch = try demoScratch()
    defer { scratch.remove() }
    let (screen, binding) = open(on: demoURL, scratch: scratch)
    defer { screen.close() }
    let registry = scratch.desktop.registry
    let instance = binding.id.instance
    #expect(try await waitFor { registry.entry(instance)?.isReady == true })
    binding.id = binding.id.rebound(to: nil)
    #expect(try await waitFor { registry.entry(instance)?.isReady == false })
  }

  @Test func appKitConnectsAndNavigatesWithoutMountedContent() async throws {
    let scratch = try demoScratch()
    defer { scratch.remove() }
    let id = ServerWindowID(serverURL: demoURL)
    let workspace = scratch.services.workspace(for: id.instance)
    let owner = PrimaryWorkspaceWindowController(
      id: id, registry: scratch.desktop.registry, restoring: false
    ) {
      ServerWindowRoot(id: $0, services: scratch.services)
    }
    defer { owner.close() }
    let window = try #require(owner.window)
    window.contentViewController = nil
    #expect(try await waitFor { workspace.session?.isSignedIn == true })
    let session = try #require(workspace.session)
    workspace.selection = .session("demo-notes")
    #expect(try await waitFor { session.tabs.page == workspace.selection })
    #expect(session.openSessionIDs.contains("demo-notes"))
    #expect(!window.isVisible)
  }

  @Test func appKitRestoresSeparateWindowsOnTheSameServerAndTheConnectScreen() throws {
    let scratch = try demoScratch()
    defer { scratch.remove() }
    let ids = [
      ServerWindowID(serverURL: demoURL), ServerWindowID(serverURL: demoURL),
      ServerWindowID(serverURL: nil),
    ]
    var owners: [PrimaryWorkspaceWindowController] = []
    defer { for owner in owners { owner.close() } }
    scratch.desktop.router.requestWindow = {}
    scratch.desktop.router.showSettings()
    for id in ids {
      let workspace = scratch.services.workspace(for: id.instance)
      workspace.sidebarVisibility.restore(isHidden: id == ids[0])
      workspace.transcriptStyle = id == ids[0] ? "cli" : id == ids[1] ? "chat" : ""
      let owner = PrimaryWorkspaceWindowController(
        id: id, registry: scratch.desktop.registry, restoring: true
      ) {
        ServerWindowRoot(id: $0, services: scratch.services)
      }
      owners.append(owner)
      let window = try #require(owner.window)
      #expect(!window.isVisible && window.delegate === owner && owner.windowShouldClose(window))
      #expect(workspace.settings.isPresented == (id == ids[0]))
      #expect(scratch.desktop.registry.entry(id.instance)?.id == id)
      #expect(scratch.desktop.registry.commandWindow(for: window) == id.instance)
      #expect(window.isRestorable && window.restorationClass === PrimaryWorkspaceWindowController.self)
    }
    var restored: [ServerWindowID] = []
    for owner in owners.reversed() {
      let window = try #require(owner.window)
      let identifier = try #require(window.identifier)
      let archive = NSKeyedArchiver(requiringSecureCoding: true)
      owner.window(window, willEncodeRestorableState: archive)
      archive.finishEncoding()
      let state = try NSKeyedUnarchiver(forReadingFrom: archive.encodedData)
      defer { state.finishDecoding() }
      #expect(PrimaryWorkspaceWindowController.restoredID(.init("utility"), state: state) == nil)
      let decoded = try #require(
        PrimaryWorkspaceWindowController.restoredID(identifier, state: state))
      restored.append(decoded)
      checkPreferences(in: state, id: decoded, ids: ids, defaults: scratch.defaults)
    }
    #expect(restored == Array(ids.reversed()))
  }

  @Test func aSurvivingWorkspaceKeepsItsFrameAndSavesTheNextLaunch() async throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let name = "WindowFrame-\(UUID().uuidString)"
    defer { NSWindow.removeFrame(usingName: name) }
    let registry = scratch.desktop.registry
    registry.frameAutosaveName = name
    func workspace() -> OffscreenWindow<NSView> {
      let id = WindowBinding(ServerWindowID(serverURL: nil))
      return OffscreenWindow(
        id.view(services: scratch.services), styleMask: [.titled, .resizable])
    }
    let first = workspace()
    let second = workspace()
    defer {
      first.close()
      second.close()
    }
    try #require(try await waitFor { registry.frameOwner?.window === first.window })
    #expect(registry.frameOwner?.window !== second.window)
    let visible = try #require(NSScreen.main).visibleFrame
    let firstFrame = visible.insetBy(dx: 64, dy: 64)
    first.window.setFrame(firstFrame, display: false)
    let otherFrame = firstFrame.offsetBy(dx: 28, dy: 32)
    second.window.setFrame(otherFrame, display: false)
    let before = second.window.frame
    first.host.subviews = []
    await first.settleTasks()
    first.window.close()
    try #require(try await waitFor { registry.frameOwner?.window === second.window })
    #expect(second.window.frame == before)
    let last = otherFrame.insetBy(dx: 9, dy: 7)
    second.window.setFrame(last, display: false)
    let expected = second.window.frame
    second.window.close()

    let reopened = workspace()
    defer { reopened.close() }
    try #require(try await waitFor { reopened.window.frame == expected })
    #expect(reopened.window.frame == expected)
  }

  @Test func replacingContentPreservesTheWorkspaceUntilTheWindowCloses() async throws {
    var sessions: [ServerSession] = []
    let scratch = try TestScratch(
      launchArguments: ["-OmnigentDemo"],
      makeDemoSession: {
        let session = try ServerSession.demo()
        sessions.append(session)
        return session
      })
    defer { scratch.remove() }
    let registry = scratch.desktop.registry
    let binding = WindowBinding(ServerWindowID(serverURL: demoURL))
    let instance = binding.id.instance
    let root = { binding.view(services: scratch.services) }
    let screen = OffscreenWindow(root(), width: 1080, height: 720)
    defer { screen.close() }
    try #require(try await waitFor { registry.entry(instance)?.isReady == true })
    let first = try #require(sessions.first)
    registry.deliver(.conversation(sessionID: "demo-notes"), to: instance)
    try #require(try await waitFor { registry.entry(instance)?.viewedSessionID == "demo-notes" })
    let tabs = try #require(first.tabs.current)
    let chat = try #require(first.connection.conversation("demo-notes"))
    chat.composer.text = "Unsent draft"
    try arrange(tabs)
    let saved = tabs.snapshot

    screen.host.subviews = []
    await screen.settleTasks()
    #expect(registry.entry(instance)?.isReady == false)
    mount(root(), in: screen.host)
    try #require(try await waitFor { registry.entry(instance)?.isReady == true })
    #expect(sessions.count == 1)
    #expect(first.tabs.current === tabs)
    #expect(first.tabs.page == .session("demo-notes"))
    #expect(tabs.snapshot == saved)
    #expect(first.connection.conversation("demo-notes")?.composer.text == "Unsent draft")

    // A link delivered while detached is applied on remount, and closing frees the workspace.
    screen.host.subviews = []
    await screen.settleTasks()
    registry.deliver(.conversation(sessionID: "demo-design"), to: instance)
    #expect(registry.pendingRoute(for: instance) == .conversation(sessionID: "demo-design"))
    mount(root(), in: screen.host)
    #expect(try await waitFor { registry.entry(instance)?.viewedSessionID == "demo-design" })
    #expect(registry.pendingRoute(for: instance) == nil)
    let workspace = scratch.services.workspace(for: instance)
    screen.host.subviews = []
    await screen.settleTasks()
    screen.window.close()
    #expect(registry.entry(instance) == nil)
    #expect(scratch.services.workspace(for: instance) !== workspace)
  }

  @Test func quittingRestoresEachWindowsOwnTabs() async throws {
    let scratch = try demoScratch()
    defer { scratch.remove() }
    let first = WindowBinding(ServerWindowID(serverURL: demoURL))
    let second = WindowBinding(ServerWindowID(serverURL: demoURL))
    let notes = OffscreenWindow(first.view(services: scratch.services))
    let design = OffscreenWindow(second.view(services: scratch.services))
    defer {
      notes.close()
      design.close()
    }
    let registry = scratch.desktop.registry
    registry.deliver(.conversation(sessionID: "demo-notes"), to: first.id.instance)
    registry.deliver(.conversation(sessionID: "demo-design"), to: second.id.instance)
    try #require(
      try await waitFor { registry.entry(first.id.instance)?.viewedSessionID == "demo-notes" })
    try #require(
      try await waitFor { registry.entry(second.id.instance)?.viewedSessionID == "demo-design" })
    let old = try #require(scratch.services.workspace(for: first.id.instance).session?.tabs.current)
    try arrange(old)
    let snapshot = old.snapshot
    scratch.services.willTerminate()
    notes.window.close()
    design.window.close()

    let desktop = scratch.isolation.makeDesktop()
    let reopened = scratch.isolation.makeServices(
      desktop: desktop, launchArguments: ["-OmnigentDemo"])
    let other = OffscreenWindow(second.view(services: reopened))
    defer { other.close() }
    let original = OffscreenWindow(first.view(services: reopened))
    defer { original.close() }
    let restored = desktop.registry
    try #require(
      try await waitFor { restored.entry(first.id.instance)?.viewedSessionID == "demo-notes" })
    try #require(
      try await waitFor { restored.entry(second.id.instance)?.viewedSessionID == "demo-design" })
    let tabs = try #require(reopened.workspace(for: first.id.instance).session?.tabs.current)
    #expect(tabs.splitState == old.splitState)
    #expect(tabs.snapshot.tabs.map(\.id) == snapshot.tabs.map(\.id))
  }

  private func checkPreferences(
    in state: NSCoder, id: ServerWindowID?, ids: [ServerWindowID], defaults: UserDefaults
  ) {
    let hidden = id == ids[0]
    let workspace = ServerWindowWorkspace(defaults: defaults)
    workspace.sidebarVisibility.restore(isHidden: !hidden)
    PrimaryWorkspaceWindowController.restorePreferences(workspace, from: state)
    #expect(workspace.sidebarVisibility.isHidden == hidden)
    #expect(workspace.transcriptStyle == (hidden ? "cli" : id == ids[1] ? "chat" : ""))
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

  private func mount(_ view: NSView, in container: NSView) {
    view.frame = container.bounds
    view.autoresizingMask = [.width, .height]
    container.addSubview(view)
  }
}

/// A window's actions, sign-in callbacks, and Settings page wiring without a window on screen.
@MainActor
struct ServerWindowActionsTests {
  private typealias WindowBinding = ServerWindowRootTests.WindowBinding

  private let demoURL = URL(string: ServerSession.demoServerURL)
  private let otherURL = URL(string: "https://other.example.com")

  private func root(_ binding: WindowBinding, _ scratch: TestScratch) -> ServerWindowRoot {
    ServerWindowRoot(id: NativeValue.constant(binding).id, services: scratch.services)
  }

  @Test func anUnboundWindowHasNoServerActions() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let binding = WindowBinding(ServerWindowID(serverURL: nil))
    let actions = root(binding, scratch).actions(try ServerSession.demo())
    #expect(actions.newSession == nil && actions.changeServer == nil)
    #expect(actions.reconnect == nil && actions.signOut == nil)
    #expect(actions.find == nil && actions.zoom == nil)
  }

  @Test func changeServerAndServerSwitchingRebindTheWindow() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let binding = WindowBinding(ServerWindowID(serverURL: demoURL))
    let instance = binding.id.instance
    let session = try ServerSession.demo()
    let changeServer = try #require(root(binding, scratch).actions(session).changeServer)
    changeServer()
    #expect(binding.id.serverURL == nil && binding.id.instance == instance)

    binding.id = binding.id.rebound(to: demoURL)
    let switching = root(binding, scratch).serverSwitching(
      session, openSettingsAt: OpenSettingsDestinationAction { _ in })
    let same = try #require(URL(string: ServerSession.demoServerURL + "/"))
    let other = try #require(otherURL)
    switching.switchTo(same)
    #expect(binding.id.serverURL == demoURL)
    switching.switchTo(other)
    #expect(binding.id.serverURL == other)
    switching.addServer()
    #expect(binding.id.serverURL == nil)
  }

  @Test func signInAndForgetServerFollowTheWindow() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let binding = WindowBinding(ServerWindowID(serverURL: demoURL))
    let session = try ServerSession.demo()
    let other = try #require(otherURL)
    scratch.services.recentServers.record(other)
    root(binding, scratch).configure(session)

    session.signIn.onServerChange(other)
    #expect(binding.id.serverURL == other)
    session.signIn.onServerChange(nil)
    #expect(binding.id.serverURL == nil)
    #expect(session.signIn.directory.recentServers == [other.absoluteString])
    session.signIn.forgetServer(other.absoluteString)
    #expect(scratch.services.recentServers.urls.isEmpty)
    #expect(session.signIn.directory.recentServers.isEmpty)
  }

  @Test func findAndZoomFollowTheSelectedBrowserTab() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let session = try ServerSession.demo()
    let window = root(WindowBinding(ServerWindowID(serverURL: demoURL)), scratch)
    #expect(window.actions(session).zoom == nil)
    let url = try #require(URL(string: "https://example.com"))
    let pageID = scratch.services.browserTabs.makePage(url: url).id
    let page = try #require(scratch.services.browserTabs.page(pageID))
    session.tabs.show(.session("session"))
    session.tabs.open(.browser(browserID: pageID))

    let actions = window.actions(session)
    let zoom = try #require(actions.zoom)
    zoom.zoomIn()
    #expect(page.zoomFactor > 1)
    zoom.zoomOut()
    zoom.zoomOut()
    #expect(page.zoomFactor < 1)
    zoom.reset()
    #expect(page.zoomFactor == 1)
    let find = try #require(actions.find)
    #expect(!page.find.isVisible)
    find.show()
    #expect(page.find.isVisible)
    find.next()
    find.previous()
    try #require(find.useSelection)()
    #expect(try scratch.services.browserTabs.close(pageID) != nil)
  }

  @Test func settingsPageWiringFollowsNavigatorAndFrontWindow() throws {
    let navigator = SettingsNavigator()
    let page = ServerWindowRoot.windowPage(navigator)
    #expect(!page.isShown())
    page.setShown(true)
    #expect(navigator.isPresented && page.isShown())
    page.setShown(false)
    #expect(!navigator.isPresented)

    #expect(!ServerWindowRoot.leavesSettings(.settings(section: nil)))
    #expect(ServerWindowRoot.leavesSettings(.home))
    #expect(ServerWindowRoot.leavesSettings(.conversation(sessionID: "demo-notes")))

    let scratch = try TestScratch()
    defer { scratch.remove() }
    let id = ServerWindowID(serverURL: nil)
    scratch.desktop.registry.setSettingsPage(
      for: id.instance, ServerWindowRoot.windowPage(navigator))
    let toggle = OmnigentMacApp.showSettings(desktop: scratch.desktop, toggling: true)
    let show = OmnigentMacApp.showSettings(desktop: scratch.desktop, toggling: false)
    toggle()
    #expect(navigator.isPresented)
    toggle()
    #expect(!navigator.isPresented)
    show()
    show()
    #expect(navigator.isPresented)
  }
}

/// A server window over fake transports for connection failure, wake retry, and window routing.
@MainActor
@Suite(.enabled(if: HostedOffscreen.isAllowed), .serialized)
struct ServerWindowFailureTests {
  typealias WindowBinding = ServerWindowRootTests.WindowBinding

  @MainActor
  struct OpenWindow {
    let screen: OffscreenWindow<NSView>
    let binding: WindowBinding
    let scratch: TestScratch
    let http: FakeHttpTransport

    func close() {
      screen.close()
      scratch.remove()
    }
  }

  private func waitFor(_ condition: () -> Bool, seconds: Double = 10) async throws -> Bool {
    let deadline = Date(timeIntervalSinceNow: seconds)
    while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    return condition()
  }

  private func openFailingWindow(on url: URL) throws -> OpenWindow {
    let http = FakeHttpTransport(failingWith: .Other(message: "refused"))
    let scratch = try TestScratch(
      launchArguments: ["-OmnigentDemo"],
      makeDemoSession: { try FakeServerSession.make(http: http) })
    let binding = WindowBinding(ServerWindowID(serverURL: url))
    let screen = OffscreenWindow(
      binding.view(services: scratch.services), width: 1200, height: 800)
    return OpenWindow(screen: screen, binding: binding, scratch: scratch, http: http)
  }

  @Test func aServerThatFailsIsLoggedAndWakeTriesItAgain() async throws {
    let url = try #require(URL(string: "https://failing-\(UUID().uuidString).example.com"))
    let window = try openFailingWindow(on: url)
    defer { window.close() }
    let message = "Could not connect to \(url.absoluteString)"
    #expect(try await AppLog.waitFor(message))
    #expect(!window.http.requests.isEmpty)
    #expect(window.binding.id.serverURL == url)
    let registry = window.scratch.desktop.registry
    #expect(registry.entry(window.binding.id.instance)?.isReady == false)
    #expect(window.scratch.services.recentServers.urls.isEmpty)

    let failures = try AppLog.messages(containing: message).count
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
    #expect(try await AppLog.waitFor(message, count: failures + 1))
  }

  @Test func aLinkToSettingsAndOpenInNewWindowUseThisWindowsServer() async throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    var openedWindows: [ServerWindowID] = []
    scratch.desktop.router.requestWindow = {}
    scratch.desktop.router.attachWindowOpener { openedWindows.append($0) }
    let binding = WindowBinding(ServerWindowID(serverURL: nil))
    let root = ServerWindowRoot(
      id: NativeValue(get: { binding.id }, set: { binding.id = $0 }), services: scratch.services)

    var openedSettings: [SettingsDestination] = []
    let spy = OpenSettingsDestinationAction { openedSettings.append($0) }
    let session = ServerSession(connection: try await PreviewData.connectedDemoStore())
    let server = try #require(session.connection.supervisedServerURL)
    root.apply(.settings(section: "mcp"), in: session, openSettingsAt: spy)
    #expect(openedSettings == [DeepLinkDestinations.settings(section: "mcp", server: server)])
    try #require(root.serverSwitching(session, openSettingsAt: spy).openSettings)()
    #expect(openedSettings.last == .server(url: server, pane: nil))

    root.openNewWindow(on: "session")
    try await Task.sleep(for: .milliseconds(50))
    #expect(openedWindows.isEmpty)
    let url = try #require(URL(string: "https://omnigent.example.com"))
    binding.id = binding.id.rebound(to: url)
    root.openNewWindow(on: "session")
    #expect(try await waitFor { !openedWindows.isEmpty })
    #expect(openedWindows.map(\.serverURL) == [url])
  }

  @Test func useThisMacAsksBeforeHostingForAnotherServer() async throws {
    let unavailable = try TestScratch()
    defer { unavailable.remove() }
    let binding = WindowBinding(ServerWindowID(serverURL: nil))
    let noHost = ServerWindowRoot(
      id: NativeValue(get: { binding.id }, set: { binding.id = $0 }),
      services: unavailable.services)
    #expect(noHost.useThisMachine == nil)

    let scratch = try TestScratch(localServerCapability: .available)
    defer { scratch.remove() }
    let manager = scratch.desktop.localServer
    var asked: [URL] = []
    manager.confirmHostMode = { url in
      await Task.yield()
      asked.append(url)
      return false
    }
    let root = ServerWindowRoot(
      id: NativeValue(get: { binding.id }, set: { binding.id = $0 }), services: scratch.services)
    let action = try #require(root.useThisMachine)
    let url = try #require(URL(string: "https://omnigent.example.com"))

    let status = await action(url)
    #expect(asked == [url])
    #expect(status == manager.host.summary)
    #expect(manager.hostLog.text.contains("was not allowed"))
  }
}
