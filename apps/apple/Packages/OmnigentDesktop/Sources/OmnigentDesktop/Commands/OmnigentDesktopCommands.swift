public import AppKit
public import OmnigentPlatform

/// App-wide menu actions that do not depend on the key window.
public struct DesktopCommandActions {
  /// The server for a new window when no server window is key.
  public var defaultServerURL: () -> URL?
  /// Opens a new primary window with its own server binding.
  public var openServerWindow: ((ServerWindowID) -> Void)?
  /// Opened by Help > Omnigent Help; the item is hidden when `nil`.
  public var helpURL: URL?
  /// Omnigent > Check for Updates...; hidden when `nil`. Bind to Sparkle's updater.
  public var checkForUpdates: (() -> Void)?
  /// Shows the Settings page in the front window (Command-comma).
  public var showSettings: (() -> Void)?
  /// Adds the local server and host items to the Server menu.
  public var localServer: LocalServerManager?
  /// Opens the local server and host logs.
  public var showServerLogs: (() -> Void)?

  /// Creates app actions.
  public init(
    defaultServerURL: @escaping () -> URL?,
    openServerWindow: ((ServerWindowID) -> Void)? = nil,
    helpURL: URL? = nil,
    checkForUpdates: (() -> Void)? = nil,
    showSettings: (() -> Void)? = nil,
    localServer: LocalServerManager? = nil,
    showServerLogs: (() -> Void)? = nil
  ) {
    self.defaultServerURL = defaultServerURL
    self.openServerWindow = openServerWindow
    self.helpURL = helpURL
    self.checkForUpdates = checkForUpdates
    self.showSettings = showSettings
    self.localServer = localServer
    self.showServerLogs = showServerLogs
  }
}

/// The menu bar shared by the app and the desktop example.
public struct OmnigentDesktopCommands {
  @WindowCommandValue(\.serverWindow) private var focused
  private let actions: DesktopCommandActions
  private let find: @MainActor () -> ServerWindowActions.Find?
  private let logs: LocalServerLogsWindow?

  /// Creates the commands. A focused table or transcript may supply a more specific Find action.
  public init(
    actions: DesktopCommandActions,
    find: @escaping @MainActor () -> ServerWindowActions.Find? = { nil }
  ) {
    self.actions = actions
    self.find = find
    logs =
      actions.showServerLogs == nil
      ? actions.localServer.map { LocalServerLogsWindow(manager: $0) } : nil
  }

  /// App-specific menu sections. Callbacks run again when a menu is opened.
  public struct Additions {
    /// Adds document commands to the File menu.
    public var file: ((NSMenu) -> Void)?
    /// Adds editing commands to the Edit menu.
    public var edit: ((NSMenu) -> Void)?
    /// Adds display commands to the View menu.
    public var view: ((NSMenu) -> Void)?
    /// Additional menus inserted between Server and Window.
    public var menus: [NSMenu] = []
    /// Starts with the standard desktop menus.
    public init() {}
  }

  /// Creates the app, document, edit, server and system menus.
  public func mainMenu(including extra: Additions = .init()) -> NSMenu {
    let bar = NSMenu()
    let menus =
      [applicationMenu(), fileMenu(extra), editMenu(extra), viewMenu(extra), serverMenu()]
      + extra.menus + [windowMenu(), helpMenu()]
    for menu in menus { bar.addSubmenu(menu) }
    return bar
  }

  /// Installs the native menu bar and hands the system its Services, Window and Help menus.
  public func install(including extra: Additions = .init()) {
    let bar = mainMenu(including: extra)
    NSApp.mainMenu = bar
    NSApp.servicesMenu = bar.items.first?.submenu?.item(withTitle: "Services")?.submenu
    NSApp.windowsMenu = bar.item(withTitle: "Window")?.submenu
    NSApp.helpMenu = bar.item(withTitle: "Help")?.submenu
  }

  private func applicationMenu() -> NSMenu {
    let menu = NSMenu(title: "Omnigent")
    menu.standard("About Omnigent", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
    if let check = actions.checkForUpdates {
      menu.desktopAction("Check for Updates…", perform: check)
    }
    if let show = actions.showSettings {
      menu.addItem(.separator())
      menu.desktopAction("Settings…", key: ",", perform: show)
    }
    menu.addItem(.separator())
    menu.addSubmenu(NSMenu(title: "Services"))
    menu.addItem(.separator())
    menu.standard("Hide Omnigent", #selector(NSApplication.hide(_:)), key: "h")
    menu.standard(
      "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h",
      modifiers: [.command, .option])
    menu.standard("Show All", #selector(NSApplication.unhideAllApplications(_:)))
    menu.addItem(.separator())
    menu.standard("Quit Omnigent", #selector(NSApplication.terminate(_:)), key: "q")
    return menu
  }

  private func fileMenu(_ extra: Additions) -> NSMenu {
    DesktopMenu("File") { menu in
      menu.desktopAction("New Session", key: "n", perform: focused?.actions.newSession)
      let open: (() -> Void)? =
        actions.openServerWindow.map { openServerWindow in
          {
            let server = focused.map(\.id.serverURL) ?? actions.defaultServerURL()
            openServerWindow(ServerWindowID.newWindow(serverURL: server))
          }
        }
      let other: (() -> Void)? =
        actions.openServerWindow.map { openServerWindow in
          { openServerWindow(ServerWindowID.newWindow(serverURL: nil)) }
        }
      menu.desktopAction("New Window", key: "n", modifiers: [.command, .shift], perform: open)
      menu.desktopAction("New Window on Different Server…", perform: other)
      if let fill = extra.file {
        fill(menu)
      } else {
        menu.addItem(.separator())
        menu.standard("Close Window", #selector(NSWindow.performClose(_:)), key: "w")
      }
      menu.desktopAction("Close All", key: "w", modifiers: [.command, .option]) {
        for window in NSApp.windows where window.isVisible || window.isMiniaturized {
          guard window.canBecomeMain, window.styleMask.contains(.closable) else { continue }
          window.performClose(nil)
        }
      }
    }
  }

  private func editMenu(_ extra: Additions) -> NSMenu {
    let menu = NSMenu(title: "Edit")
    menu.standard("Undo", Selector(("undo:")), key: "z")
    menu.standard("Redo", Selector(("redo:")), key: "z", modifiers: [.command, .shift])
    menu.addItem(.separator())
    menu.standard("Cut", #selector(NSText.cut(_:)), key: "x")
    menu.standard("Copy", #selector(NSText.copy(_:)), key: "c")
    menu.standard("Paste", #selector(NSText.paste(_:)), key: "v")
    menu.standard(
      "Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), key: "v",
      modifiers: [.command, .option, .shift])
    menu.standard("Delete", #selector(NSText.delete(_:)))
    menu.standard("Select All", #selector(NSText.selectAll(_:)), key: "a")
    menu.addItem(.separator())
    menu.addSubmenu(
      DesktopMenu("Find") { submenu in
        FindMenu(find: find() ?? focused?.actions.find).append(to: submenu)
      })
    extra.edit?(menu)
    return menu
  }

  private func viewMenu(_ extra: Additions) -> NSMenu {
    DesktopMenu("View") { menu in
      let window = focused?.actions
      menu.desktopAction(
        "Reconnect", key: "r", modifiers: [.command, .option, .shift], perform: window?.reconnect)
      menu.addItem(.separator())
      menu.desktopAction("Actual Size", key: "0", perform: window?.zoom?.reset)
      menu.desktopAction(
        "Zoom In", key: window?.zoom == nil ? "" : "+", perform: window?.zoom?.zoomIn)
      menu.desktopAction(
        "Zoom Out", key: window?.zoom == nil ? "" : "-", perform: window?.zoom?.zoomOut)
      extra.view?(menu)
      menu.addItem(.separator())
      menu.standard("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)))
      menu.standard("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:)))
      menu.addItem(.separator())
      menu.standard(
        "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f",
        modifiers: [.command, .control])
    }
  }

  private func serverMenu() -> NSMenu {
    DesktopMenu("Server") { menu in
      menu.desktopAction("Change Server…", perform: focused?.actions.changeServer)
      menu.desktopAction("Sign Out of Server", perform: focused?.actions.signOut)
      guard let manager = actions.localServer, manager.capability.isAvailable else { return }
      let fallback = focused?.id.serverURL
      menu.addItem(.separator())
      let startServer: (() -> Void)? =
        manager.server.canStart ? { LocalServerActions.startServer(manager) } : nil
      let stopServer: (() -> Void)? =
        manager.server.canStop ? { LocalServerActions.stopServer(manager) } : nil
      menu.desktopAction("Start Server on This Mac", perform: startServer)
      menu.desktopAction("Stop Server", perform: stopServer)
      menu.addItem(.separator())
      let canHost = manager.host.canStart && (manager.server.endpoint != nil || fallback != nil)
      let startHost: (() -> Void)? =
        canHost ? { LocalServerActions.startHost(manager, fallback: fallback) } : nil
      let stopHost: (() -> Void)? =
        manager.host.canStop ? { LocalServerActions.stopHost(manager) } : nil
      menu.desktopAction("Start Host on This Mac…", perform: startHost)
      menu.desktopAction("Stop Host", perform: stopHost)
      menu.addItem(.separator())
      menu.desktopAction("Show Server Logs") {
        if let show = actions.showServerLogs { show() } else { logs?.present() }
      }
    }
  }

  private func windowMenu() -> NSMenu {
    let menu = NSMenu(title: "Window")
    menu.standard("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m")
    menu.standard("Zoom", #selector(NSWindow.performZoom(_:)))
    menu.addItem(.separator())
    menu.standard("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
    return menu
  }

  private func helpMenu() -> NSMenu {
    let menu = NSMenu(title: "Help")
    if let url = actions.helpURL {
      menu.desktopAction("Omnigent Help") { NSWorkspace.shared.open(url) }
    }
    return menu
  }
}

/// A menu whose items depend on the focused pane or local service state.
nonisolated public final class DesktopMenu: NSMenu, NSMenuDelegate {
  private let populate: @MainActor (NSMenu) -> Void

  /// Builds the menu immediately for shortcuts and again when AppKit asks to validate it.
  @MainActor public init(_ title: String, populate: @escaping @MainActor (NSMenu) -> Void) {
    self.populate = populate
    super.init(title: title)
    delegate = self
    menuNeedsUpdate(self)
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  /// Rebuilds the menu using the current window’s actions.
  @MainActor public func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    populate(menu)
  }
}

nonisolated private final class DesktopMenuItem: NSMenuItem, NSMenuItemValidation {
  @MainActor private var perform: (() -> Void)?

  @MainActor init(_ title: String, key: String, perform: (() -> Void)?) {
    self.perform = perform
    super.init(title: title, action: #selector(invoke), keyEquivalent: key)
    target = self
    isEnabled = perform != nil
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  @MainActor func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { perform != nil }
  @MainActor @objc private func invoke() { perform?() }
}

extension NSMenu {
  /// Appends an action with the matching shortcut, disabled when the window lacks the action.
  @MainActor public func desktopAction(
    _ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
    perform: (() -> Void)?
  ) {
    let item = DesktopMenuItem(title, key: key, perform: perform)
    item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
    addItem(item)
  }

  @MainActor func addSubmenu(_ menu: NSMenu) {
    addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
  }

  @MainActor @discardableResult func standard(
    _ title: String, _ selector: Selector, key: String = "",
    modifiers: NSEvent.ModifierFlags = .command
  ) -> NSMenuItem {
    let item = addItem(withTitle: title, action: selector, keyEquivalent: key)
    item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
    return item
  }
}

struct FindMenu {
  let find: ServerWindowActions.Find?

  func append(to menu: NSMenu) {
    menu.desktopAction("Find…", key: "f") {
      if let find {
        find.show()
      } else {
        if Self.seedsFind(from: NSApplication.shared.keyWindow?.firstResponder) {
          Self.sendTextFinderAction(.setSearchString)
        }
        Self.sendTextFinderAction(.showFindInterface)
      }
    }
    menu.desktopAction("Find Next", key: "g") {
      if let find { find.next() } else { Self.sendTextFinderAction(.nextMatch) }
    }
    menu.desktopAction("Find Previous", key: "g", modifiers: [.command, .shift]) {
      if let find { find.previous() } else { Self.sendTextFinderAction(.previousMatch) }
    }
    menu.desktopAction(
      "Use Selection for Find", key: "e",
      perform: find != nil ? find?.useSelection : { Self.sendTextFinderAction(.setSearchString) })
  }

  static let maxSeedLength = 1000

  static func seedsFind(from responder: NSResponder?) -> Bool {
    selection(from: responder) != nil
  }

  static func selection(from responder: NSResponder?) -> String? {
    guard let textView = responder as? NSTextView, !textView.isFieldEditor else { return nil }
    let range = textView.selectedRange()
    let text = textView.string
    guard range.length > 0, range.length <= maxSeedLength * 4,
      let selected = Range(range, in: text)
    else { return nil }
    let line = text[selected].trimmingCharacters(in: .whitespacesAndNewlines)
    guard !line.isEmpty, !line.contains(where: \.isNewline), line.count <= maxSeedLength else {
      return nil
    }
    return line
  }

  static func sendTextFinderAction(_ action: NSTextFinder.Action) {
    let sender = NSMenuItem()
    sender.tag = action.rawValue
    if !NSApplication.shared.sendAction(
      #selector(NSResponder.performTextFinderAction(_:)), to: nil, from: sender)
    {
      NSSound.beep()
    }
  }
}

extension ServerWindowActions.Find {
  /// A selected line in the key window that can seed an in-app find bar.
  @MainActor public static var selectedText: String? {
    FindMenu.selection(from: NSApp.keyWindow?.firstResponder)
  }
}

/// Menu actions the key window supports.
public struct ServerWindowActions {
  /// Find actions; `nil` falls back to the first responder's text finder.
  public struct Find {
    /// Show the find bar (Find..., Command-F).
    public var show: () -> Void
    /// Next match (Command-G).
    public var next: () -> Void
    /// Previous match (Shift-Command-G).
    public var previous: () -> Void
    /// Search for the selection (Command-E).
    public var useSelection: (() -> Void)?

    /// Creates find actions.
    public init(
      show: @escaping () -> Void, next: @escaping () -> Void,
      previous: @escaping () -> Void, useSelection: (() -> Void)? = nil
    ) {
      self.show = show
      self.next = next
      self.previous = previous
      self.useSelection = useSelection
    }
  }

  /// Content zoom (View menu).
  public struct Zoom {
    /// Actual Size (Command-0).
    public var reset: () -> Void
    /// Zoom In (Command-+).
    public var zoomIn: () -> Void
    /// Zoom Out (Command-minus).
    public var zoomOut: () -> Void

    /// Creates zoom actions.
    public init(
      reset: @escaping () -> Void, zoomIn: @escaping () -> Void, zoomOut: @escaping () -> Void
    ) {
      self.reset = reset
      self.zoomIn = zoomIn
      self.zoomOut = zoomOut
    }
  }

  /// Start a conversation on this window's server (Command-N).
  public var newSession: (() -> Void)?
  /// Return this window to the connect screen.
  public var changeServer: (() -> Void)?
  /// Sign out of this window's server. `nil` while signed out or for no-auth servers.
  public var signOut: (() -> Void)?
  /// Reconnect streams now (Shift-Option-Command-R).
  public var reconnect: (() -> Void)?
  /// Find in the transcript or browser pane.
  public var find: Find?
  /// Content zoom.
  public var zoom: Zoom?

  /// Creates window actions.
  public init(
    newSession: (() -> Void)? = nil,
    changeServer: (() -> Void)? = nil,
    signOut: (() -> Void)? = nil,
    reconnect: (() -> Void)? = nil,
    find: Find? = nil,
    zoom: Zoom? = nil
  ) {
    self.newSession = newSession
    self.changeServer = changeServer
    self.signOut = signOut
    self.reconnect = reconnect
    self.find = find
    self.zoom = zoom
  }
}

/// The key server window as seen by menu commands.
public struct FocusedServerWindow {
  /// The window's value.
  public var id: ServerWindowID
  /// What it supports.
  public var actions: ServerWindowActions
}

extension NativeViewContext {
  /// The server and actions of the key window.
  public var serverWindow: FocusedServerWindow? {
    get { self[FocusedServerKey.self] }
    set { self[FocusedServerKey.self] = newValue }
  }

  private enum FocusedServerKey: NativeContextKey {
    static let defaultValue: FocusedServerWindow? = nil
  }
}
