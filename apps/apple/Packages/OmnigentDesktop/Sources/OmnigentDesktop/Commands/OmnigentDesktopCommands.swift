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
    defaultServerURL: @escaping () -> URL?, openServerWindow: ((ServerWindowID) -> Void)? = nil,
    helpURL: URL? = nil, checkForUpdates: (() -> Void)? = nil, showSettings: (() -> Void)? = nil,
    localServer: LocalServerManager? = nil, showServerLogs: (() -> Void)? = nil
  ) {
    (self.defaultServerURL, self.openServerWindow, self.helpURL) =
      (defaultServerURL, openServerWindow, helpURL)
    (self.checkForUpdates, self.showSettings, self.localServer, self.showServerLogs) =
      (checkForUpdates, showSettings, localServer, showServerLogs)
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
    (self.actions, self.find) = (actions, find)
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
    let app = staticMenu("Omnigent") { menu in
      menu.std("About Omnigent", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
      if let check = actions.checkForUpdates { menu.act("Check for Updates…", perform: check) }
      if let show = actions.showSettings { menu.act("Settings…", ",", sep: true, perform: show) }
      menu.addSubmenu(NSMenu(title: "Services"), sep: true)
      menu.std("Hide Omnigent", #selector(NSApplication.hide(_:)), "h", sep: true)
      menu.std(
        "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
      menu.std("Show All", #selector(NSApplication.unhideAllApplications(_:)))
      menu.std("Quit Omnigent", #selector(NSApplication.terminate(_:)), "q", sep: true)
    }
    let edit = staticMenu("Edit") { menu in
      menu.std("Undo", Selector(("undo:")), "z")
      menu.std("Redo", Selector(("redo:")), "z", [.command, .shift])
      menu.std("Cut", #selector(NSText.cut(_:)), "x", sep: true)
      menu.std("Copy", #selector(NSText.copy(_:)), "c")
      menu.std("Paste", #selector(NSText.paste(_:)), "v")
      menu.std(
        "Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v",
        [.command, .option, .shift])
      menu.std("Delete", #selector(NSText.delete(_:)))
      menu.std("Select All", #selector(NSText.selectAll(_:)), "a")
      menu.addSubmenu(
        DesktopMenu("Find") { FindMenu(find: find() ?? focused?.actions.find).append(to: $0) },
        sep: true)
      extra.edit?(menu)
    }
    let window = staticMenu("Window") { menu in
      menu.std("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
      menu.std("Zoom", #selector(NSWindow.performZoom(_:)))
      menu.std("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), sep: true)
    }
    let help = staticMenu("Help") { menu in
      if let url = actions.helpURL { menu.act("Omnigent Help") { NSWorkspace.shared.open(url) } }
    }
    for menu in [app, fileMenu(extra), edit, viewMenu(extra), serverMenu()] + extra.menus
      + [window, help]
    { bar.addSubmenu(menu) }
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
  private func staticMenu(_ title: String, _ fill: (NSMenu) -> Void) -> NSMenu {
    let menu = NSMenu(title: title)
    fill(menu)
    return menu
  }
  private func fileMenu(_ extra: Additions) -> NSMenu {
    DesktopMenu("File") { menu in
      menu.act("New Session", "n", perform: focused?.actions.newSession)
      let opener = actions.openServerWindow
      let open: (() -> Void)? = opener.map { fn in
        { fn(.newWindow(serverURL: focused.map(\.id.serverURL) ?? actions.defaultServerURL())) }
      }
      menu.act("New Window", "n", [.command, .shift], perform: open)
      menu.act(
        "New Window on Different Server…",
        perform: opener.map { fn in { fn(.newWindow(serverURL: nil)) } })
      if let fill = extra.file {
        fill(menu)
      } else {
        menu.std("Close Window", #selector(NSWindow.performClose(_:)), "w", sep: true)
      }
      menu.act("Close All", "w", [.command, .option]) {
        for win in NSApp.windows
        where (win.isVisible || win.isMiniaturized) && win.canBecomeMain
          && win.styleMask.contains(.closable)
        { win.performClose(nil) }
      }
    }
  }
  private func viewMenu(_ extra: Additions) -> NSMenu {
    DesktopMenu("View") { menu in
      let win = focused?.actions
      menu.act("Reconnect", "r", [.command, .option, .shift], perform: win?.reconnect)
      menu.act("Actual Size", "0", sep: true, perform: win?.zoom?.reset)
      menu.act("Zoom In", win?.zoom == nil ? "" : "+", perform: win?.zoom?.zoomIn)
      menu.act("Zoom Out", win?.zoom == nil ? "" : "-", perform: win?.zoom?.zoomOut)
      extra.view?(menu)
      menu.std("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), sep: true)
      menu.std("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:)))
      menu.std(
        "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control],
        sep: true)
    }
  }
  private func serverMenu() -> NSMenu {
    DesktopMenu("Server") { menu in
      menu.act("Change Server…", perform: focused?.actions.changeServer)
      menu.act("Sign Out of Server", perform: focused?.actions.signOut)
      guard let mgr = actions.localServer, mgr.capability.isAvailable else { return }
      let fallback = focused?.id.serverURL
      let when: (Bool, @escaping () -> Void) -> (() -> Void)? = { $0 ? $1 : nil }
      menu.act(
        "Start Server on This Mac", sep: true,
        perform: when(mgr.server.canStart) { LocalServerActions.startServer(mgr) })
      menu.act(
        "Stop Server", perform: when(mgr.server.canStop) { LocalServerActions.stopServer(mgr) })
      let canHost = mgr.host.canStart && (mgr.server.endpoint != nil || fallback != nil)
      menu.act(
        "Start Host on This Mac…", sep: true,
        perform: when(canHost) { LocalServerActions.startHost(mgr, fallback: fallback) })
      menu.act("Stop Host", perform: when(mgr.host.canStop) { LocalServerActions.stopHost(mgr) })
      menu.act("Show Server Logs", sep: true) {
        if let show = actions.showServerLogs { show() } else { logs?.present() }
      }
    }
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
  @available(*, unavailable) required init(coder: NSCoder) {
    fatalError("init(coder:) is unavailable")
  }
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
    (target, isEnabled) = (self, perform != nil)
  }
  @available(*, unavailable) required init(coder: NSCoder) {
    fatalError("init(coder:) is unavailable")
  }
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
  @MainActor func act(
    _ title: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command,
    sep: Bool = false, perform: (() -> Void)?
  ) {
    if sep { addItem(.separator()) }
    desktopAction(title, key: key, modifiers: mods, perform: perform)
  }
  @MainActor func addSubmenu(_ menu: NSMenu, sep: Bool = false) {
    if sep { addItem(.separator()) }
    addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
  }
  @MainActor func std(
    _ title: String, _ sel: Selector, _ key: String = "",
    _ mods: NSEvent.ModifierFlags = .command, sep: Bool = false
  ) {
    if sep { addItem(.separator()) }
    let item = addItem(withTitle: title, action: sel, keyEquivalent: key)
    item.keyEquivalentModifierMask = key.isEmpty ? [] : mods
  }
}

struct FindMenu {
  static let maxSeedLength = 1000
  let find: ServerWindowActions.Find?
  func append(to menu: NSMenu) {
    menu.act("Find…", "f") {
      if let find { return find.show() }
      if Self.seedsFind(from: NSApplication.shared.keyWindow?.firstResponder) {
        Self.sendTextFinderAction(.setSearchString)
      }
      Self.sendTextFinderAction(.showFindInterface)
    }
    menu.act("Find Next", "g") {
      if let find { find.next() } else { Self.sendTextFinderAction(.nextMatch) }
    }
    menu.act("Find Previous", "g", [.command, .shift]) {
      if let find { find.previous() } else { Self.sendTextFinderAction(.previousMatch) }
    }
    menu.act(
      "Use Selection for Find", "e",
      perform: find != nil ? find?.useSelection : { Self.sendTextFinderAction(.setSearchString) })
  }
  static func seedsFind(from responder: NSResponder?) -> Bool { selection(from: responder) != nil }
  static func selection(from responder: NSResponder?) -> String? {
    guard let view = responder as? NSTextView, !view.isFieldEditor else { return nil }
    let (range, text) = (view.selectedRange(), view.string)
    guard range.length > 0, range.length <= maxSeedLength * 4, let sel = Range(range, in: text)
    else { return nil }
    let line = text[sel].trimmingCharacters(in: .whitespacesAndNewlines)
    return !line.isEmpty && !line.contains(where: \.isNewline) && line.count <= maxSeedLength
      ? line : nil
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
      show: @escaping () -> Void, next: @escaping () -> Void, previous: @escaping () -> Void,
      useSelection: (() -> Void)? = nil
    ) {
      (self.show, self.next, self.previous, self.useSelection) = (
        show, next, previous, useSelection
      )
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
    ) { (self.reset, self.zoomIn, self.zoomOut) = (reset, zoomIn, zoomOut) }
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
    newSession: (() -> Void)? = nil, changeServer: (() -> Void)? = nil,
    signOut: (() -> Void)? = nil, reconnect: (() -> Void)? = nil, find: Find? = nil,
    zoom: Zoom? = nil
  ) {
    (self.newSession, self.changeServer, self.signOut, self.reconnect, self.find, self.zoom) =
      (newSession, changeServer, signOut, reconnect, find, zoom)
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
