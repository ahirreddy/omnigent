import AppKit
import Observation
import OmnigentDesktop
import OmnigentPlatform

// A runnable sanity check for the desktop shell: `swift run OmnigentDesktopExample`.
// `--self-test` prints the menu bar, routes a deep link into a second window, prints the window
// registry and quits. Notifications need an app bundle, so they report as unavailable here.
// `--screenshots=<dir>` starts a real local server in an isolated directory, writes PNGs of the
// Local Server settings, the Server Logs window and the menu bar extra, stops it and quits.

@main
enum OmnigentDesktopExampleApp {
  static func main() {
    let app = NSApplication.shared
    let delegate = ExampleAppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
  }
}

final class ExampleAppDelegate: OmnigentDesktopAppDelegate {
  private var windows: [UUID: ExampleWindow] = [:]
  private var settings: NSWindow?
  private var status: OmnigentMenuBarExtra?

  init() {
    super.init(desktop: Screenshots.isolatedDesktop() ?? DesktopController())
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    desktop.router.knownServers = { ExampleWindow.knownServers }
    let open: (ServerWindowID) -> Void = { [weak self] in self?.open($0) }
    let showSettings = { [weak self] in self?.showSettings() ?? () }
    desktop.router.primaryWindowOpener = open
    let defaultServerURL = { [desktop] in
      desktop.router.requestedServerURL ?? desktop.preferences.defaultServerURL
    }
    OmnigentDesktopCommands(
      actions: DesktopCommandActions(
        defaultServerURL: defaultServerURL, openServerWindow: open,
        helpURL: URL(string: "https://github.com/omnigent-ai/omnigent"),
        checkForUpdates: { print("check for updates") }, showSettings: showSettings,
        localServer: desktop.localServer, showServerLogs: desktop.showServerLogs)
    ).install()
    status = OmnigentMenuBarExtra(
      desktop: desktop, sessions: ExampleSessions.source,
      openWorkspace: open, showSettings: showSettings)
    if windows.isEmpty { open(.newWindow(serverURL: defaultServerURL())) }
    Task {
      await SelfTest.runIfRequested(desktop: desktop, openSettings: showSettings)
    }
    Task { await Screenshots.runIfRequested(desktop: desktop) }
  }

  private func open(_ id: ServerWindowID) {
    let controller = ExampleWindow(id: id, desktop: desktop)
    controller.closed = { [weak self] in self?.windows[id.instance] = nil }
    windows[id.instance] = controller
    controller.showWindow(nil)
  }

  private func showSettings() {
    if let settings {
      settings.makeKeyAndOrderFront(nil)
      return
    }
    let pane = OmnigentSettingsView(desktop: desktop, recentServers: ExampleWindow.knownServers)
      .makeView()
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: pane.intrinsicContentSize),
      styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: true)
    window.title = "Settings"
    window.isReleasedWhenClosed = false
    window.contentView = pane
    window.center()
    window.makeKeyAndOrderFront(nil)
    settings = window
  }
}

/// Sample sessions for the menu bar extra until the stores provide real ones.
enum ExampleSessions {
  static let source = ExampleWindow.knownServers.first.map {
    FakeMenuBarSessionSource.sample(serverURL: $0)
  }
}

@Observable private final class ExampleState {
  var id: ServerWindowID
  var route: DeepLinkRoute = .home

  init(id: ServerWindowID) { self.id = id }

  var viewedSessionID: String? {
    guard case .conversation(let sessionID) = route else { return nil }
    return sessionID
  }

  var status: ServerWindowStatus {
    ServerWindowStatus(
      isReady: id.serverURL != nil,
      viewedSessionID: viewedSessionID, unreadCount: 2,
      actions: ServerWindowActions(
        newSession: { [weak self] in self?.route = .home },
        changeServer: { [weak self] in
          guard let self else { return }
          id = id.rebound(to: nil)
        },
        signOut: id.serverURL == nil ? nil : { print("sign out") },
        reconnect: { print("reconnect") },
        zoom: .init(reset: {}, zoomIn: {}, zoomOut: {})))
  }
}

final class ExampleWindow: NSWindowController, NSWindowDelegate, MacWorkspaceCommandProvider {
  static let knownServers = [URL(string: "http://localhost:8000")].compactMap(\.self)
  private let state: ExampleState
  private let desktop: DesktopController
  private let observation = NativeObservation()
  private let pane: ServerWindowContent
  var closed: (() -> Void)?

  var workspaceCommandValues: NativeViewContext? {
    var context = NativeViewContext(view: pane)
    context.serverWindow = pane.focusedServerWindow
    return context
  }

  init(id: ServerWindowID, desktop: DesktopController) {
    self.desktop = desktop
    let state = ExampleState(id: id)
    self.state = state
    pane = ServerWindowContent(
      id: NativeValue.constant(state).id, desktop: desktop,
      status: { state.status }, onRoute: { state.route = $0 })
    let window = ServerWindowScene.makeWindow(id)
    super.init(window: window)
    window.delegate = self
    let server = NSTextField(labelWithString: "")
    let route = NSTextField(labelWithString: "")
    let windows = NSTextField(labelWithString: "")
    let link = NSButton(title: "Open deep link", target: self, action: #selector(openLink))
    let connect = NSButton(
      title: "Connect to localhost:8000", target: self, action: #selector(connectServer))
    let field = NSTextField(string: "Text views keep the standard find bar")
    field.placeholderString = "Find target"
    let stack = NSStackView(views: [
      server, route, windows, NSStackView(views: [connect, link]), field,
    ])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.distribution = .gravityAreas
    stack.spacing = 12
    stack.edgeInsets = NSEdgeInsets(top: 56, left: 24, bottom: 24, right: 24)
    pane.addSubview(stack)
    window.contentView = pane
    observation.observe { [weak window] in
      window?.title = state.id.serverURL?.host() ?? "Omnigent"
      server.stringValue = "Server   " + (state.id.serverURL?.absoluteString ?? "Connect screen")
      route.stringValue = "Route   " + state.route.path
      windows.stringValue = "Windows   \(desktop.registry.entries.count)"
    }
  }

  required init?(coder: NSCoder) { nil }

  @objc private func connectServer() { state.id = state.id.rebound(to: Self.knownServers.first) }
  @objc private func openLink() {
    desktop.router.open([URL(string: "omnigent://localhost:8000/c/conv_demo")].compactMap(\.self))
  }
  func windowWillClose(_ notification: Notification) { closed?() }
}

enum SelfTest {
  private static var started = false

  static func runIfRequested(desktop: DesktopController, openSettings: () -> Void) async {
    guard !started else { return }
    let argument = CommandLine.arguments.first { $0.hasPrefix("--report-after=") }
      .map { String($0.dropFirst("--report-after=".count)) }
    // `open -a <app> <url>` cannot pass arguments, so cold-start checks use the environment.
    let environment = ProcessInfo.processInfo.environment["OMNIGENT_EXAMPLE_REPORT_AFTER"]
    if let seconds = (argument ?? environment).flatMap(Double.init) {
      started = true
      await report(after: seconds, desktop: desktop)
      return
    }
    guard CommandLine.arguments.contains("--self-test") else { return }
    started = true
    do {
      NSApplication.shared.setActivationPolicy(.regular)
      NSApplication.shared.activate()
      try await Task.sleep(for: .seconds(1))
      print(
        "active: \(NSApplication.shared.isActive), key window: \(desktop.registry.keyWindow != nil)"
      )
      printMenus()
      desktop.router.open([URL(string: "omnigent://localhost:8000/c/conv_demo")].compactMap(\.self))
      try await Task.sleep(for: .seconds(2))
      for entry in desktop.registry.entries {
        print(
          "window \(entry.id.serverURL?.absoluteString ?? "connect-screen") ready=\(entry.isReady)"
            + " viewing=\(entry.viewedSessionID ?? "-") unread=\(entry.unreadCount)")
      }
      print("dock badge: \(NSApplication.shared.dockTile.badgeLabel ?? "none")")
      openSettings()
      try await Task.sleep(for: .seconds(1))
      let titles = NSApplication.shared.windows.filter(\.isVisible).map(\.title)
      print("visible windows: \(titles)")
    } catch {
      print("self-test interrupted: \(error)")
    }
    NSApplication.shared.terminate(nil)
  }

  /// Waits while URLs are opened from outside (`open -a`), then prints the windows and quits.
  private static func report(after seconds: Double, desktop: DesktopController) async {
    do {
      try await Task.sleep(for: .seconds(seconds))
    } catch {
      print("report interrupted: \(error)")
    }
    let visible = NSApplication.shared.windows.filter { $0.isVisible && $0.canBecomeMain }
    print("visible windows: \(visible.count)")
    for entry in desktop.registry.entries {
      print(
        "window \(entry.id.serverURL?.absoluteString ?? "connect-screen") ready=\(entry.isReady)"
          + " viewing=\(entry.viewedSessionID ?? "-")")
    }
    NSApplication.shared.terminate(nil)
  }

  private static func printMenus() {
    guard let mainMenu = NSApplication.shared.mainMenu else {
      print("no main menu")
      return
    }
    mainMenu.update()
    for top in mainMenu.items {
      print("[\(top.title)]")
      guard let submenu = top.submenu else { continue }
      submenu.delegate?.menuNeedsUpdate?(submenu)
      submenu.update()
      printItems(submenu, depth: 1)
    }
  }

  private static func printItems(_ menu: NSMenu, depth: Int) {
    for item in menu.items where !item.isHidden {
      let indent = String(repeating: "  ", count: depth)
      if item.isSeparatorItem {
        print("\(indent)---")
        continue
      }
      let shortcut = item.keyEquivalent.isEmpty ? "" : "  \(modifiers(item))\(item.keyEquivalent)"
      print("\(indent)\(item.title)\(shortcut)\(item.isEnabled ? "" : "  (disabled)")")
      if let submenu = item.submenu, depth < 2 { printItems(submenu, depth: depth + 1) }
    }
  }

  private static func modifiers(_ item: NSMenuItem) -> String {
    let mask = item.keyEquivalentModifierMask
    return (mask.contains(.control) ? "ctrl-" : "") + (mask.contains(.option) ? "opt-" : "")
      + (mask.contains(.shift) ? "shift-" : "") + (mask.contains(.command) ? "cmd-" : "")
  }
}
