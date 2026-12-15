public import OmnigentPlatform

/// One menu entry, resolved for the current pane. A missing action keeps the entry disabled.
@MainActor
struct WindowMenuCommand {
  let title: String
  let shortcut: AppShortcut?
  let run: (@MainActor () -> Void)?
  let symbol: String?

  init(
    _ title: String, _ shortcut: AppShortcut?, _ run: (@MainActor () -> Void)?,
    symbol: String? = nil
  ) {
    self.title = title
    self.shortcut = shortcut
    self.run = run
    self.symbol = symbol
  }

  static var divider: Self { Self("", nil, nil) }
  var isDivider: Bool { title.isEmpty }
}

/// Shared menu and keyboard commands. Both platforms resolve the active pane again on invocation.
@MainActor
public struct OmnigentCommands {
  /// Groups that the app inserts alongside its own native commands.
  public enum Group: String, CaseIterable {
    case newSession, settings, reconnect, server
    case newTab, close, tabs, split
    case navigate, conversation, sessionList, aliases
  }

  let context: @MainActor () -> NativeViewContext?
  let closeWindow: (@MainActor () -> Void)?

  /// Creates a command source for the active Mac window or an individual mobile scene.
  public init(
    context: @escaping @MainActor () -> NativeViewContext?,
    closeWindow: (@MainActor () -> Void)? = nil
  ) {
    self.context = context
    self.closeWindow = closeWindow
  }

  func items(_ group: Group, in context: NativeViewContext?) -> [WindowMenuCommand] {
    switch group {
    case .newSession, .settings, .reconnect, .server:
      return serverItems(group, in: context)
    case .newTab:
      return [.init("New Tab", AppShortcuts.newTab, context?.tabCommands?.newTab)]
    case .close:
      return close(context?.tabCommands)
    case .tabs:
      return Self.tabs(context?.tabCommands)
    case .split:
      return Self.split(context?.tabCommands)
    case .navigate:
      return Self.navigation(context)
    case .conversation:
      return Self.conversation(context?.sessionCommands)
    case .aliases:
      return Self.aliases(context)
    case .sessionList:
      return []
    }
  }

  private func serverItems(_ group: Group, in context: NativeViewContext?) -> [WindowMenuCommand] {
    switch group {
    case .newSession:
      return Self.newSession(context?.serverCommands)
    case .settings:
      return [
        .init("Settings…", AppShortcuts.settings, context?.openSettingsScreen?.callAsFunction)
      ]
    case .reconnect:
      return [.init("Reconnect", AppShortcuts.reconnect, context?.serverCommands?.reconnect)]
    case .server:
      return Self.server(context?.serverCommands)
    default:
      return []
    }
  }

  private static func aliases(_ context: NativeViewContext?) -> [WindowMenuCommand] {
    var items = [WindowMenuCommand]()
    if let toggle = context?.paletteToggleSidebar {
      items.append(.init("Toggle Sidebar", AppShortcuts.toggleSidebarAlias, toggle))
    }
    if context?.sessionCommands?.offersTerminalSplit != true,
      let focus = context?.tabCommands?.focusPane
    {
      items.append(.init("Focus Previous Pane", AppShortcuts.previousPane) { focus(.leading) })
      items.append(.init("Focus Next Pane", AppShortcuts.nextPane) { focus(.trailing) })
    }
    return items
  }
}

extension NativeViewContext {
  var paletteToggleSidebar: (@MainActor () -> Void)? {
    get { self[SidebarAlias.self] }
    set { self[SidebarAlias.self] = newValue }
  }

  private enum SidebarAlias: NativeContextKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
  }
}
