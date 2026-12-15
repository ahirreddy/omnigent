#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Foundation
  import OmnigentViewTesting
  import Observation
  import Synchronization
  import Testing

  @testable import OmnigentDesktop

  /// The scenes and menus the app declares, read without running them as an app.
  @MainActor
  @Suite("Scene declarations", .serialized)
  struct SceneBodyTests {
    init() { DesktopSideEffects.reset() }

    @Test("a server window uses the shared style, minimum and the supplied server")
    func serverWindow() throws {
      let id = ServerWindowID.newWindow(serverURL: try url("https://team.test"))
      let window = ServerWindowScene.makeWindow(id)
      defer { window.close() }
      #expect(window.toolbarStyle == .unified)
      #expect(window.contentMinSize == ServerWindowMetrics.minimumSize)
      #expect(window.identifier?.rawValue == id.instance.uuidString)
      let root = WindowMinimumSize(ServerWindowMetrics.minimumSize) {
        NSTextField(labelWithString: id.serverURL?.host() ?? "no server")
      }
      window.contentView = root
      #expect((root.subviews.first as? NSTextField)?.stringValue == "team.test")
      #expect(root.intrinsicContentSize.height >= ServerWindowMetrics.minimumSize.height)
    }

    @Test("Server Logs loads the manager's native logs pane on demand")
    func logsWindow() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let controller = LocalServerLogsWindow(
        manager: fixture.manager, router: fixture.desktop.router)
      #expect(controller.window == nil)
      controller.loadWindow()
      let window = try #require(controller.window)
      defer { window.close() }
      #expect(window.identifier?.rawValue == "omnigent.local-server.logs")
      #expect(window.contentView is LocalServerLogsView)
    }

    @Test("the menu bar icon starts from the server and the sessions needing the user")
    func menuBarExtra() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let sessions = FakeMenuBarSessionSource(unreadCount: 3)
      let label = OmnigentMenuBarLabel.state(for: fixture.desktop, sessions: sessions)
      #expect(label == MenuBarLabelState(isServerRunning: false, unreadCount: 3))
      #expect(OmnigentMenuBarLabel.state(for: fixture.desktop, sessions: nil).unreadCount == 0)
    }

    @Test("the status item's constant write-backs don't disturb the preference's observers")
    func menuBarVisibility() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let preferences = fixture.desktop.localServerPreferences
      let isInserted = OmnigentMenuBarExtra.isInserted(preferences)
      #expect(isInserted.wrappedValue == preferences.showsMenuBarExtra)

      let changes = Mutex(0)
      withObservationTracking {
        _ = preferences.showsMenuBarExtra
      } onChange: {
        changes.withLock { $0 += 1 }
      }
      isInserted.wrappedValue = preferences.showsMenuBarExtra
      #expect(changes.withLock { $0 } == 0)
      let other = !preferences.showsMenuBarExtra
      isInserted.wrappedValue = other
      #expect(changes.withLock { $0 } == 1)
      #expect(preferences.showsMenuBarExtra == other)
    }

    @Test("the menu bar lists every menu, with the local server in Server")
    func commands() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let commands = OmnigentDesktopCommands(
        actions: DesktopCommandActions(
          defaultServerURL: { nil }, checkForUpdates: {}, localServer: fixture.manager))
      let menu = commands.mainMenu()
      #expect(
        menu.items.map(\.title) == ["Omnigent", "File", "Edit", "View", "Server", "Window", "Help"])
      let server = try #require(menu.item(withTitle: "Server")?.submenu)
      #expect(server.item(withTitle: "Start Server on This Mac") != nil)
      #expect(server.item(withTitle: "Change Server…")?.isEnabled == false)
      #expect(menu.item(withTitle: "File")?.submenu?.item(withTitle: "New Window") != nil)
      #expect(menu.item(withTitle: "View")?.submenu?.item(withTitle: "Reconnect") != nil)
      #expect(menu.items.first?.submenu?.item(withTitle: "Check for Updates…") != nil)
    }

    private func hostedMenu(of items: some DesktopMenuSection) throws -> (
      OffscreenWindow<NSView>, NSMenu
    ) {
      let screen = OffscreenWindow(MenuHost { items }, width: 200, height: 80)
      return (screen, try #require(try screen.contextMenu(at: CGPoint(x: 10, y: 10))))
    }

    @Test("Check for Updates\u{2026} runs the app's update check, and is not listed without one")
    func checkForUpdates() throws {
      var checks = 0
      let updating = DesktopCommandActions(
        defaultServerURL: { nil }, checkForUpdates: { checks += 1 })
      let (screen, menu) = try hostedMenu(of: UpdateMenuItems(actions: updating))
      defer { screen.close() }
      #expect(menu.items.map(\.title).filter { !$0.isEmpty } == ["Check for Updates\u{2026}"])
      #expect(checks == 0)
      try screen.choose("Check for Updates\u{2026}", in: menu)
      #expect(checks == 1)

      let fixed = DesktopCommandActions(defaultServerURL: { nil })
      let without = OmnigentDesktopCommands(actions: fixed).mainMenu()
      #expect(without.items.first?.submenu?.item(withTitle: "About Omnigent") != nil)
      #expect(without.items.first?.submenu?.item(withTitle: "Check for Updates…") == nil)
    }
  }
#endif
