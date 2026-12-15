import AppKit

/// A menu section built from the current window and server state.
protocol DesktopMenuSection {
  func append(to menu: NSMenu)
}

struct UpdateMenuItems: DesktopMenuSection {
  let actions: DesktopCommandActions
  func append(to menu: NSMenu) {
    if let check = actions.checkForUpdates {
      menu.desktopAction("Check for Updates…", perform: check)
    }
  }
}

struct SettingsMenuItem: DesktopMenuSection {
  let showSettings: () -> Void
  func append(to menu: NSMenu) {
    menu.desktopAction("Settings…", key: ",", perform: showSettings)
  }
}

struct NewWindowMenuItems: DesktopMenuSection {
  let window: FocusedServerWindow?
  let defaultServerURL: () -> URL?
  let openServerWindow: ((ServerWindowID) -> Void)?

  func append(to menu: NSMenu) {
    menu.desktopAction("New Session", key: "n", perform: window?.actions.newSession)
    let open: (@MainActor () -> Void)?
    let other: (@MainActor () -> Void)?
    if let openServerWindow {
      open = {
        let server = window.map(\.id.serverURL) ?? defaultServerURL()
        openServerWindow(ServerWindowID.newWindow(serverURL: server))
      }
      other = { openServerWindow(ServerWindowID.newWindow(serverURL: nil)) }
    } else {
      open = nil
      other = nil
    }
    menu.desktopAction("New Window", key: "n", modifiers: [.command, .shift], perform: open)
    menu.desktopAction("New Window on Different Server…", perform: other)
  }
}

struct ServerMenuItems: DesktopMenuSection {
  let window: FocusedServerWindow?
  let localServer: LocalServerManager?
  let showLogs: @MainActor () -> Void

  func append(to menu: NSMenu) {
    menu.desktopAction("Change Server…", perform: window?.actions.changeServer)
    menu.desktopAction("Sign Out of Server", perform: window?.actions.signOut)
    guard let manager = localServer, manager.capability.isAvailable else { return }
    let fallback = window?.id.serverURL
    menu.addItem(.separator())
    menu.localAction("Start Server on This Mac", enabled: manager.server.canStart) {
      LocalServerActions.startServer(manager)
    }
    menu.localAction("Stop Server", enabled: manager.server.canStop) {
      LocalServerActions.stopServer(manager)
    }
    menu.addItem(.separator())
    let canHost = manager.host.canStart && (manager.server.endpoint != nil || fallback != nil)
    menu.localAction("Start Host on This Mac…", enabled: canHost) {
      LocalServerActions.startHost(manager, fallback: fallback)
    }
    menu.localAction("Stop Host", enabled: manager.host.canStop) {
      LocalServerActions.stopHost(manager)
    }
    menu.addItem(.separator())
    menu.desktopAction("Show Server Logs", perform: showLogs)
  }
}

extension NSMenu {
  @MainActor fileprivate func localAction(
    _ title: String, enabled: Bool, perform: @escaping () -> Void
  ) {
    desktopAction(title, perform: enabled ? perform : nil)
  }
}

struct ViewMenuItems: DesktopMenuSection {
  let window: ServerWindowActions?

  func append(to menu: NSMenu) {
    menu.desktopAction(
      "Reconnect", key: "r", modifiers: [.command, .option, .shift], perform: window?.reconnect)
    menu.addItem(.separator())
    menu.desktopAction("Actual Size", key: "0", perform: window?.zoom?.reset)
    menu.desktopAction(
      "Zoom In", key: window?.zoom == nil ? "" : "+", perform: window?.zoom?.zoomIn)
    menu.desktopAction(
      "Zoom Out", key: window?.zoom == nil ? "" : "-", perform: window?.zoom?.zoomOut)
  }
}

struct HelpMenuItems: DesktopMenuSection {
  let actions: DesktopCommandActions

  func append(to menu: NSMenu) {
    if let url = actions.helpURL {
      menu.desktopAction("Omnigent Help") { NSWorkspace.shared.open(url) }
    }
  }
}

/// Without a window’s Find actions, text views retain their own standard find bar.
struct FindMenu: DesktopMenuSection {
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
    menu.desktopAction("Use Selection for Find", key: "e", perform: selectionAction)
  }

  private var selectionAction: (() -> Void)? {
    if let find { return find.useSelection }
    return { Self.sendTextFinderAction(.setSearchString) }
  }

  /// Longest selection that seeds the query; longer ones leave it unchanged.
  static let maxSeedLength = 1000

  /// Whether Find should take `responder`'s selection as its query: a text view's (not a find
  /// field's own editor) single trimmed line of at most ``maxSeedLength`` characters.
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

  /// `performTextFinderAction(_:)` reads the action from the sender's `tag`.
  static func sendTextFinderAction(_ action: NSTextFinder.Action) {
    let sender = NSMenuItem()
    sender.tag = action.rawValue
    let handled = NSApplication.shared.sendAction(
      #selector(NSResponder.performTextFinderAction(_:)), to: nil, from: sender)
    if !handled { NSSound.beep() }
  }
}

extension ServerWindowActions.Find {
  /// A selected line in the key window that can seed an in-app find bar.
  @MainActor public static var selectedText: String? {
    FindMenu.selection(from: NSApp.keyWindow?.firstResponder)
  }
}
