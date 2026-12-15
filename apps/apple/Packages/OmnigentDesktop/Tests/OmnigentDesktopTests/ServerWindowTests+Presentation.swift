#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentDesktop

  extension ServerWindowTests {
    @Test("links and Settings target the existing window even after its server binding changes")
    func presentsExistingWindow() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let desktop = fixture.desktop
      let server = try url("https://workspace.example.com")
      let firstID = ServerWindowID.newWindow(serverURL: server)
      let secondID = ServerWindowID.newWindow(serverURL: nil)
      let rebound = secondID.rebound(to: server)
      var firstRoutes: [DeepLinkRoute] = []
      var secondRoutes: [DeepLinkRoute] = []
      let first = OffscreenWindow(
        makeContent(id: .constant(firstID), desktop: desktop, isReady: true) {
          firstRoutes.append($0)
        })
      let deliver: @MainActor (DeepLinkRoute) -> Void = { secondRoutes.append($0) }
      let current = makeContent(id: .constant(secondID), desktop: desktop, onRoute: deliver)
      let second = OffscreenWindow(current)
      defer {
        first.close()
        second.close()
      }
      await flush(first)
      current.update(
        id: .constant(rebound), status: { ServerWindowStatus(isReady: true) }, onRoute: deliver)
      await flush(second)
      var sceneRequests: [ServerWindowID] = []
      desktop.router.attachWindowOpener { sceneRequests.append($0) }
      let center = NotificationCenter.default
      center.post(name: NSWindow.didBecomeKeyNotification, object: second.window)
      center.post(name: NSWindow.didResignKeyNotification, object: first.window)
      #expect(desktop.registry.keyWindow == rebound.instance)
      #expect(desktop.registry.commandWindow(for: first.window) == firstID.instance)
      #expect(desktop.registry.commandWindow(for: second.window) == rebound.instance)
      desktop.router.open(.conversation(sessionID: "next"), onServer: server)
      await desktop.router.drainTask?.value
      #expect(secondRoutes == [.conversation(sessionID: "next")])
      #expect(firstRoutes.isEmpty)
      var showsSettings = false
      desktop.registry.setSettingsPage(
        for: firstID.instance,
        WindowSettingsPage(isShown: { showsSettings }, setShown: { showsSettings = $0 }))
      desktop.router.showSettings(in: firstID.instance)
      #expect(showsSettings)
      #expect(sceneRequests.isEmpty)
      second.window.close()
      #expect(desktop.registry.entry(rebound.instance) == nil)
      #expect(desktop.registry.commandWindow(for: second.window) == nil)
      desktop.router.open(.conversation(sessionID: "remaining"), onServer: server)
      await desktop.router.drainTask?.value
      #expect(firstRoutes == [.conversation(sessionID: "remaining")])
      #expect(sceneRequests.isEmpty)
    }

    @Test func replacingAWindowKeepsTheNewContentRegistered() {
      let registry = ServerWindowRegistry()
      let id = ServerWindowID.newWindow(serverURL: URL(string: "https://example.test"))
      let first = OffscreenWindow(NSView(), width: 240, height: 180)
      defer { first.close() }
      let second = OffscreenWindow(NSView(), width: 240, height: 180)
      defer { second.close() }
      let previous = UUID()
      var routes: [DeepLinkRoute] = []
      registry.attach(first.window, to: id.instance)
      registry.registerContent(previous, for: id.instance) { _ in Issue.record("Detached route") }
      registry.attach(second.window, to: id.instance)
      registry.registerContent(UUID(), for: id.instance) { routes.append($0) }
      registry.update(id, isReady: true, viewedSessionID: nil, unreadCount: 0)
      registry.suspendContent(previous, for: id.instance)
      first.window.close()
      #expect(registry.entry(id.instance)?.isReady == true)
      registry.deliver(.home, to: id.instance)
      #expect(routes == [.home])
      second.window.close()
      #expect(registry.entry(id.instance) == nil)
    }

    private final class MinimizedWindow: NSWindow {
      private(set) var restoreRequests = 0
      override var isMiniaturized: Bool { restoreRequests == 0 }
      override func deminiaturize(_ sender: Any?) { restoreRequests += 1 }
    }

    @Test("Dock reopen restores one remembered workspace and preserves other visible windows")
    func dockReopen() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let registry = fixture.desktop.registry
      let delegate = OmnigentDesktopAppDelegate(desktop: fixture.desktop)
      #expect(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
      let older = MinimizedWindow()
      let recent = MinimizedWindow()
      older.isReleasedWhenClosed = false
      recent.isReleasedWhenClosed = false
      defer {
        older.close()
        recent.close()
      }
      for window in [older, recent] {
        let id = ServerWindowID.newWindow(serverURL: nil)
        registry.attach(window, to: id.instance)
        registry.setKey(id.instance, isKey: true)
      }
      #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
      #expect(recent.restoreRequests == 1)
      #expect(older.restoreRequests == 0)
      #expect(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
      #expect(recent.restoreRequests == 1)
    }

    @Test("Settings restores its minimized AppKit window once")
    func minimizedWindow() {
      SystemSideEffects.install()
      let registry = ServerWindowRegistry()
      let router = DesktopRouter(registry: registry)
      let id = ServerWindowID.newWindow(serverURL: nil)
      registry.setSettingsPage(
        for: id.instance, WindowSettingsPage(isShown: { false }, setShown: { _ in }))
      let window = MinimizedWindow(
        contentRect: CGRect(x: 0, y: 0, width: 160, height: 80),
        styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
      let attachment = ServerWindowAttachment(frame: .zero)
      window.contentView = attachment
      attachment.onWindow = { registry.attach($0, to: id) }
      #expect(registry.entry(id.instance)?.id == id)
      router.showSettings(in: id.instance)
      router.showSettings(in: id.instance)
      #expect(window.restoreRequests == 1)
    }

    @Test("returning to a window preserves its editor and presents its attached sheet")
    func editorAndSheet() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let desktop = fixture.desktop
      let id = ServerWindowID.newWindow(serverURL: try url("https://workspace.example.com"))
      let content = makeContent(id: .constant(id), desktop: desktop, isReady: true) { _ in }
      let screen = OffscreenWindow(
        content, width: 320, height: 240, styleMask: [.titled, .miniaturizable])
      defer { screen.close() }
      await flush(screen)
      desktop.registry.setSettingsPage(
        for: id.instance, WindowSettingsPage(isShown: { false }, setShown: { _ in }))
      let editor = NSTextView(frame: CGRect(x: 0, y: 0, width: 140, height: 40))
      screen.host.addSubview(editor)
      editor.string = "Existing draft"
      #expect(screen.window.makeFirstResponder(editor))
      let selected = NSRange(location: 2, length: 6)
      editor.setSelectedRange(selected)
      desktop.router.showSettings(in: id.instance)
      #expect(screen.window.firstResponder === editor)
      #expect(editor.selectedRange() == selected)

      let sheet = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.titled],
        backing: .buffered, defer: false)
      sheet.title = "Window confirmation"
      screen.window.beginSheet(sheet) { _ in }
      defer { screen.window.endSheet(sheet) }
      let attached = await screen.waitUntil(timeout: .seconds(2)) {
        screen.window.attachedSheet === sheet
      }
      #expect(attached)
      #expect(sheet.sheetParent === screen.window)
      #expect(desktop.registry.commandWindow(for: sheet) == nil)
      #expect(desktop.registry.commandWindow(for: screen.window) == nil)
      let center = NotificationCenter.default
      center.post(name: NSWindow.didResignKeyNotification, object: screen.window)
      center.post(name: NSWindow.didBecomeKeyNotification, object: sheet)
      center.post(name: NSWindow.didResignKeyNotification, object: screen.window)
      #expect(desktop.registry.keyWindow == id.instance)
      desktop.router.showSettings(in: id.instance)
      #expect(sheet.isKeyWindow || SystemSideEffects.record.shownWindowTitles.contains(sheet.title))
      sheet.resignKey()
      #expect(!sheet.isKeyWindow)
      desktop.router.showSettings(in: id.instance)
      #expect(SystemSideEffects.record.shownWindowTitles.contains(sheet.title))

    }
  }
#endif
