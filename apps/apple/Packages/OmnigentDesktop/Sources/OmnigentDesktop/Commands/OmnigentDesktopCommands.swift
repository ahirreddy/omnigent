public import AppKit
import OmnigentPlatform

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
  /// Adds the local server and host items to the Server menu; hidden when `nil` or when the
  /// edition cannot spawn processes. Normally `desktop.localServer`.
  public var localServer: LocalServerManager?

  /// Opens the local server and host logs.
  public var showServerLogs: (() -> Void)?

  /// Creates app actions.
  /// - Parameters:
  ///   - defaultServerURL: Server for new windows.
  ///   - openServerWindow: Creates a workspace for the supplied window identity.
  ///   - helpURL: Documentation URL.
  ///   - checkForUpdates: Update check.
  ///   - showSettings: Shows Settings in the front window.
  ///   - localServer: The local server manager for the Server menu.
  ///   - showServerLogs: Shows the logs window.
  public init(
    defaultServerURL: @escaping () -> URL?,
    openServerWindow: ((ServerWindowID) -> Void)? = nil,
    helpURL: URL? = nil,
    checkForUpdates: (() -> Void)? = nil,
    showSettings: (() -> Void)? = nil,
    localServer: LocalServerManager? = nil, showServerLogs: (() -> Void)? = nil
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
    if let manager = actions.localServer, actions.showServerLogs == nil {
      logs = LocalServerLogsWindow(manager: manager)
    } else {
      logs = nil
    }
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
    bar.addSubmenu(applicationMenu())
    bar.addSubmenu(fileMenu(extra))
    bar.addSubmenu(editMenu(extra))
    bar.addSubmenu(viewMenu(extra))
    bar.addSubmenu(
      DesktopMenu("Server") { menu in
        ServerMenuItems(window: focused, localServer: actions.localServer) {
          if let show = actions.showServerLogs { show() } else { logs?.present() }
        }.append(to: menu)
      })
    for menu in extra.menus { bar.addSubmenu(menu) }
    bar.addSubmenu(windowMenu())
    let help = NSMenu(title: "Help")
    HelpMenuItems(actions: actions).append(to: help)
    bar.addSubmenu(help)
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
    UpdateMenuItems(actions: actions).append(to: menu)
    if let show = actions.showSettings {
      menu.addItem(.separator())
      SettingsMenuItem(showSettings: show).append(to: menu)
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
      NewWindowMenuItems(
        window: focused, defaultServerURL: actions.defaultServerURL,
        openServerWindow: actions.openServerWindow
      ).append(to: menu)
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
      ViewMenuItems(window: focused?.actions).append(to: menu)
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

  private func windowMenu() -> NSMenu {
    let menu = NSMenu(title: "Window")
    menu.standard("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m")
    menu.standard("Zoom", #selector(NSWindow.performZoom(_:)))
    menu.addItem(.separator())
    menu.standard("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
    return menu
  }
}
