import AppKit
import OmnigentAppUI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentViewTesting
import Testing

#if OMNIGENT_CHROMIUM
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

extension ServerWindowRootTests {
  @Test func workspaceCanvasFollowsTheWindowTheme() async throws {
    let scratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { scratch.remove() }
    let theme = scratch.services.theme
    theme.mode = .dark
    theme.paletteID = "nord"
    let binding = WindowBinding(ServerWindowID(serverURL: URL(string: ServerSession.demoServerURL)))
    let screen = OffscreenWindow(
      binding.view(services: scratch.services), width: 1200, height: 800, appearance: .aqua,
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
    screen.window.toolbarStyle = .unified
    defer { screen.close() }
    let registry = scratch.desktop.registry
    let instance = binding.id.instance
    try #require(try await waitFor { registry.entry(instance)?.isReady == true })
    await screen.settleTasks()
    registry.deliver(.conversation(sessionID: "demo-notes"), to: instance)
    try #require(try await waitFor { registry.entry(instance)?.viewedSessionID == "demo-notes" })
    await screen.settleTasks()
    #expect(screen.window.appearance?.name == .darkAqua)
    let canvas = try #require(
      screen.drawnViews.compactMap { $0 as? ThemeBackdrop }.first {
        $0.bounds.width > 700 && $0.bounds.height > 600
      })
    let dark = try #require(theme.theme.palette(for: .dark).canvas).resolved(
      in: NativeViewContext(view: canvas))
    #expect(canvas.layer?.backgroundColor == dark.cgColor)
    #expect(screen.window.titlebarAppearsTransparent)
    #expect(screen.window.backgroundColor == dark)
    try #require(
      try await waitFor {
        let visible = screen.window.toolbar?.visibleItems ?? []
        let ids = Set(visible.map(\.itemIdentifier.rawValue))
        return ids.isSuperset(of: ["workspace.tabs", "workspace.controls", "workspace.actions"])
      })
    theme.mode = .light
    await screen.settleTasks()
    #expect(screen.window.appearance?.name == .aqua)
    #expect(canvas.layer?.backgroundColor != dark.cgColor)
    #expect(screen.window.backgroundColor != dark)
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
    let binding = WindowBinding(ServerWindowID(serverURL: URL(string: ServerSession.demoServerURL)))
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
    first.tabs.agentHeldSessions = ["demo-design"]
    #expect(try await waitFor { first.openSessionIDs.contains("demo-design") })
    first.tabs.agentHeldSessions = []
    #expect(try await waitFor { !first.openSessionIDs.contains("demo-design") })
    #expect(first.tabs.current === tabs)
    mount(root(), in: screen.host)
    try #require(try await waitFor { registry.entry(instance)?.isReady == true })
    #expect(sessions.count == 1)
    #expect(first.tabs.current === tabs)
    #expect(first.tabs.page == .session("demo-notes"))
    #expect(tabs.snapshot == saved)
    #expect(first.connection.conversation("demo-notes")?.composer.text == "Unsent draft")

    try await checkDetachedLinkAndClose(screen, root: root, scratch: scratch, instance: instance)
  }

  @Test func quittingRestoresEachWindowsOwnTabs() async throws {
    let scratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { scratch.remove() }
    let url = URL(string: ServerSession.demoServerURL)
    let first = WindowBinding(ServerWindowID(serverURL: url))
    let second = WindowBinding(ServerWindowID(serverURL: url))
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

  private func checkDetachedLinkAndClose(
    _ screen: OffscreenWindow<NSView>, root: () -> NSView, scratch: TestScratch, instance: UUID
  ) async throws {
    let registry = scratch.desktop.registry
    screen.host.subviews = []
    await screen.settleTasks()
    let link = DeepLinkRoute.conversation(sessionID: "demo-design")
    registry.deliver(link, to: instance)
    #expect(registry.pendingRoute(for: instance) == link)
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
}
