import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  /// Event flags used by AppKit for menu key equivalents.
  public typealias ShortcutModifiers = NSEvent.ModifierFlags
#else
  public import UIKit
  /// Modifier flags used by UIKit keyboard commands.
  public typealias ShortcutModifiers = UIKeyModifierFlags
  extension UIKeyModifierFlags {
    /// The Option key, named Alt on some keyboards.
    public static var option: Self { .alternate }
  }
#endif
/// Result returned by a native responder before falling back to system editing.
nonisolated public enum ShortcutResult: Sendable { case handled, ignored }
nonisolated enum AdjustmentStep { case increment, decrement }
/// A physical navigation key or a printable menu key.
nonisolated public struct ShortcutKey: Hashable, Sendable,
  ExpressibleByExtendedGraphemeClusterLiteral
{
  /// The character or special key represented by this value.
  public let character: Character
  /// Creates a shortcut key from a single character.
  public init(_ character: Character) { self.character = character }
  /// Accepts a single grapheme as a shortcut key literal.
  public init(extendedGraphemeClusterLiteral value: Character) { self.init(value) }
  /// Return key.
  public static let `return`: Self = "\r"
  /// Tab key.
  public static let tab: Self = "\t"
  /// Escape key.
  public static let escape: Self = "\u{1b}"
  /// Space bar.
  public static let space: Self = " "
  /// Backward Delete key.
  public static let delete: Self = "\u{7f}"
  /// Up Arrow key.
  public static let upArrow: Self = "\u{f700}"
  /// Down Arrow key.
  public static let downArrow: Self = "\u{f701}"
  /// Left Arrow key.
  public static let leftArrow: Self = "\u{f702}"
  /// Right Arrow key.
  public static let rightArrow: Self = "\u{f703}"
  /// Platform key equivalent string for this key.
  @MainActor public var input: String {
    #if os(iOS)
      switch self {
      case .upArrow: return UIKeyCommand.inputUpArrow
      case .downArrow: return UIKeyCommand.inputDownArrow
      case .leftArrow: return UIKeyCommand.inputLeftArrow
      case .rightArrow: return UIKeyCommand.inputRightArrow
      case .escape: return UIKeyCommand.inputEscape
      case .delete: return UIKeyCommand.inputDelete
      default: break
      }
    #endif
    return String(character)
  }
}
/// Key chord shared by validation, shortcut hints, and system menus.
nonisolated public struct AppShortcut: Hashable, Sendable {
  /// The printable or navigation key that triggers the command.
  public let key: ShortcutKey
  /// Modifier keys held with the shortcut key.
  public let modifiers: ShortcutModifiers
  /// Creates a shortcut with Command as the default modifier.
  public init(_ key: ShortcutKey, modifiers: ShortcutModifiers = .command) {
    (self.key, self.modifiers) = (key, modifiers)
  }
  /// Includes the key and the platform's modifier bit mask.
  public func hash(into hasher: inout Hasher) {
    hasher.combine(key)
    hasher.combine(modifiers.rawValue)
  }
  #if os(macOS)
    /// Applies this shortcut to a menu item.
    @MainActor public func apply(to item: NSMenuItem) {
      (item.keyEquivalent, item.keyEquivalentModifierMask) = (key.input, modifiers)
    }
  #else
    /// Builds a UIKit key command for this shortcut.
    @MainActor public func command(_ title: String, action: Selector) -> UIKeyCommand {
      UIKeyCommand(title: title, action: action, input: key.input, modifierFlags: modifiers)
    }
  #endif
}
/// Canonical keyboard shortcuts shared across menus, buttons, and the shortcut guide.
public enum AppShortcuts {
  /// Command palette.
  public static let commandPalette = AppShortcut("k", modifiers: .command)
  /// Session-scoped command palette.
  public static let findSession = AppShortcut("s", modifiers: [.command, .option])
  /// Keyboard shortcuts guide.
  public static let keyboardShortcuts = AppShortcut("/", modifiers: .command)
  /// Navigate back.
  public static let goBack = AppShortcut("[", modifiers: .command)
  /// Navigate forward.
  public static let goForward = AppShortcut("]", modifiers: .command)
  /// Recent-sessions switcher forward.
  public static let recentSessions = AppShortcut(.tab, modifiers: .control)
  /// Recent-sessions switcher backward.
  public static let recentSessionsBack = AppShortcut(.tab, modifiers: [.control, .shift])
  /// Previous session in the sidebar.
  public static let previousSession = AppShortcut(.upArrow, modifiers: [.command, .control])
  /// Next session in the sidebar.
  public static let nextSession = AppShortcut(.downArrow, modifiers: [.command, .control])
  /// Sidebar session at 0-based `index` (0–9, with 9 mapping to key 0).
  public static func sidebarSession(_ index: Int) -> AppShortcut {
    AppShortcut(ShortcutKey(Character("\((index + 1) % 10)")), modifiers: [.command, .control])
  }
  /// Send message.
  public static let send = AppShortcut(.return, modifiers: .command)
  /// Send now or queue while the agent works.
  public static let sendAlternative = AppShortcut(.return, modifiers: [.command, .option])
  /// Stop the running turn.
  public static let stopAgent = AppShortcut(".", modifiers: .command)
  /// Rename the session.
  public static let renameSession = AppShortcut("r", modifiers: [.command, .option])
  /// Toggle read/unread on the open session.
  public static let toggleUnread = AppShortcut("u", modifiers: [.command, .option])
  /// Pin or unpin the open session.
  public static let togglePin = AppShortcut("p", modifiers: [.command, .option])
  /// Archive the open session.
  public static let archiveSession = AppShortcut("a", modifiers: [.command, .shift])
  /// Fork the open session.
  public static let forkSession = AppShortcut("f", modifiers: [.command, .option])
  /// Add a nested agent beside the session.
  public static let addNestedAgent = AppShortcut("a", modifiers: [.command, .option])
  /// Focus the composer.
  public static let focusComposer = AppShortcut("l", modifiers: [.control, .shift])
  /// Scroll to the newest message.
  public static let jumpToLatest = AppShortcut(.downArrow, modifiers: .command)
  /// Previous user message in the transcript.
  public static let previousMessage = AppShortcut(.upArrow, modifiers: [.command, .option])
  /// Next user message in the transcript.
  public static let nextMessage = AppShortcut(.downArrow, modifiers: [.command, .option])
  /// Toggle dictation into the composer.
  public static let dictate = AppShortcut("v", modifiers: [.command, .option])
  /// Expand or collapse the composer editor.
  public static let expandEditor = AppShortcut("e", modifiers: [.command, .shift])
  /// Open the model picker.
  public static let chooseModel = AppShortcut("m", modifiers: [.control, .shift])
  /// Cycle to the next model.
  public static let cycleModel = AppShortcut("m", modifiers: [.control, .option])
  /// Cycle to the next reasoning effort.
  public static let cycleEffort = AppShortcut("e", modifiers: [.control, .option])
  /// Toggle chat and harness terminal view.
  public static let toggleViewMode = AppShortcut("\\", modifiers: [.command, .option])
  /// Split the focused terminal pane right.
  public static let splitTerminalRight = AppShortcut("|", modifiers: [.command, .option])
  /// Split the focused terminal pane down.
  public static let splitTerminalDown = AppShortcut("-", modifiers: [.command, .option])
  /// Toggle the right panel from the menu bar.
  public static let toggleInspector = AppShortcut("i", modifiers: [.command, .option])
  /// Toggle the right panel from the session header.
  public static let rightPanel = AppShortcut("]", modifiers: [.command, .option])
  /// Toggle the sessions sidebar.
  public static let toggleSidebar = AppShortcut("s", modifiers: [.command, .control])
  /// Toggle the sessions sidebar (web key alias).
  public static let toggleSidebarAlias = AppShortcut("[", modifiers: [.command, .option])
  /// Focus workspace content search.
  public static let searchWorkspace = AppShortcut("f", modifiers: [.command, .shift])
  /// Right panel tab at 0-based `index`.
  public static func rightPanelTab(_ index: Int) -> AppShortcut {
    AppShortcut(ShortcutKey(Character("\(index + 1)")), modifiers: [.command, .option])
  }
  /// New tab.
  public static let newTab = AppShortcut("t", modifiers: .command)
  /// Close the selected tab.
  public static let closeTab = AppShortcut("w", modifiers: .command)
  /// Reopen the last closed tab.
  public static let reopenClosedTab = AppShortcut("t", modifiers: [.command, .shift])
  /// Select the next tab.
  public static let nextTab = AppShortcut("}", modifiers: .command)
  /// Select the previous tab.
  public static let previousTab = AppShortcut("{", modifiers: .command)
  /// Show all tabs.
  public static let showAllTabs = AppShortcut("\\", modifiers: [.command, .shift])
  /// Toggle between session terminal and chat.
  public static let showTerminal = AppShortcut("`", modifiers: .control)
  /// Open a new shell in the selected session.
  public static let newShell = AppShortcut("t", modifiers: [.command, .option])
  /// Open a browser tab.
  public static let openBrowser = AppShortcut("b", modifiers: [.command, .option])
  /// Toggle split workspace view.
  public static let toggleSplit = AppShortcut("\\", modifiers: .command)
  /// Focus the left pane.
  public static let focusLeftPane = AppShortcut(.leftArrow, modifiers: [.command, .option])
  /// Focus the right pane.
  public static let focusRightPane = AppShortcut(.rightArrow, modifiers: [.command, .option])
  /// Focus the previous pane of a split terminal view.
  public static let previousPane = AppShortcut("{", modifiers: [.command, .option])
  /// Focus the next pane of a split terminal view.
  public static let nextPane = AppShortcut("}", modifiers: [.command, .option])
  /// Select the tab at 0-based `index` (8 selects the last tab).
  public static func selectTab(_ index: Int) -> AppShortcut {
    AppShortcut(ShortcutKey(Character("\(index + 1)")), modifiers: .command)
  }
  /// New session.
  public static let newSession = AppShortcut("n", modifiers: .command)
  /// New window.
  public static let newWindow = AppShortcut("n", modifiers: [.command, .shift])
  /// Close window.
  public static let closeWindow = AppShortcut("w", modifiers: [.command, .shift])
  /// Open Settings.
  public static let settings = AppShortcut(",", modifiers: .command)
  /// Reconnect the window's server.
  public static let reconnect = AppShortcut("r", modifiers: [.command, .option, .shift])
  /// Find.
  public static let find = AppShortcut("f", modifiers: .command)
  /// Find next.
  public static let findNext = AppShortcut("g", modifiers: .command)
  /// Find previous.
  public static let findPrevious = AppShortcut("g", modifiers: [.command, .shift])
  /// Use selection for Find.
  public static let useSelectionForFind = AppShortcut("e", modifiers: .command)
  /// Undo the last sidebar action.
  public static let undo = AppShortcut("z", modifiers: .command)
  private static let shiftedKeys: [Character: String] = ["{": "[", "}": "]", "|": "\\"]
  /// Formats a shortcut in system modifier order followed by its key glyph.
  public static func text(_ shortcut: AppShortcut) -> String {
    let (unshifted, modifiers) = (shiftedKeys[shortcut.key.character], shortcut.modifiers)
    let prefix =
      (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
      + (modifiers.contains(.shift) || unshifted != nil ? "⇧" : "")
      + (modifiers.contains(.command) ? "⌘" : "")
    return prefix + (unshifted ?? keyName(shortcut.key))
  }
  /// Returns the key's display name or glyph.
  public static func keyName(_ key: ShortcutKey) -> String {
    switch key {
    case .return: "Return"
    case .tab: "Tab"
    case .escape: "Esc"
    case .space: "Space"
    case .delete: "Delete"
    case .upArrow: "↑"
    case .downArrow: "↓"
    case .leftArrow: "←"
    case .rightArrow: "→"
    default: String(key.character).uppercased()
    }
  }
}
@MainActor
struct WindowMenuCommand {
  let title: String
  let shortcut: AppShortcut?
  let run: (@MainActor () -> Void)?
  let symbol: String?
  init(
    _ title: String, _ shortcut: AppShortcut?, _ run: (@MainActor () -> Void)?,
    symbol: String? = nil
  ) { (self.title, self.shortcut, self.run, self.symbol) = (title, shortcut, run, symbol) }
  static var divider: Self { Self("", nil, nil) }
  var isDivider: Bool { title.isEmpty }
}
/// Shared menu and keyboard commands. Both platforms resolve the active pane again on invocation.
@MainActor
public struct OmnigentCommands {
  /// Groups that the app inserts alongside its own native commands.
  public enum Group: String, CaseIterable {
    case newSession, settings, reconnect, server, newTab, close, tabs, split, navigate
    case conversation, sessionList, aliases
  }
  let context: @MainActor () -> NativeViewContext?
  let closeWindow: (@MainActor () -> Void)?
  /// Creates a command source for the active Mac window or an individual mobile scene.
  public init(
    context: @escaping @MainActor () -> NativeViewContext?,
    closeWindow: (@MainActor () -> Void)? = nil
  ) { (self.context, self.closeWindow) = (context, closeWindow) }
  private typealias K = AppShortcuts
  func items(_ group: Group, in ctx: NativeViewContext?) -> [WindowMenuCommand] {
    let (srv, tab) = (ctx?.serverCommands, ctx?.tabCommands)
    return switch group {
    case .newSession:
      [
        .init("New Session", K.newSession, srv?.newSession),
        .init("New Window", K.newWindow, srv?.newWindow),
      ]
    case .settings: [.init("Settings…", K.settings, ctx?.openSettingsScreen?.callAsFunction)]
    case .reconnect: [.init("Reconnect", K.reconnect, srv?.reconnect)]
    case .server:
      [
        .init("Change Server…", nil, srv?.changeServer),
        .init("Sign Out of Server", nil, srv?.signOut),
      ]
    case .newTab: [.init("New Tab", K.newTab, tab?.newTab)]
    case .close: close(tab)
    case .tabs: Self.tabs(tab)
    case .split: Self.split(tab)
    case .navigate: Self.navigation(ctx)
    case .conversation: Self.conversation(ctx?.sessionCommands)
    case .aliases: Self.aliases(ctx)
    case .sessionList: []
    }
  }
  private static func aliases(_ ctx: NativeViewContext?) -> [WindowMenuCommand] {
    var items = [WindowMenuCommand]()
    if let toggle = ctx?.paletteToggleSidebar {
      items.append(.init("Toggle Sidebar", K.toggleSidebarAlias, toggle))
    }
    if ctx?.sessionCommands?.offersTerminalSplit != true, let focus = ctx?.tabCommands?.focusPane {
      items += [
        .init("Focus Previous Pane", K.previousPane) { focus(.leading) },
        .init("Focus Next Pane", K.nextPane) { focus(.trailing) },
      ]
    }
    return items
  }
}
/// Menu actions that a ``FocusedActionsRelay`` can publish as a focused value.
@MainActor
public protocol FocusedActions {
  associatedtype MenuSignature: Hashable
  var menuSignature: MenuSignature { get }
  func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self
}
/// Publishes closure structs with stable identity across updates until ``FocusedActions/menuSignature`` changes.
@MainActor
public final class FocusedActionsRelay<Actions: FocusedActions> {
  private var (latest, published): (Actions?, Actions?) = (nil, nil)
  private var signature: Actions.MenuSignature?
  private(set) var publications = 0
  /// Creates a relay.
  public init() {}
  /// Returns the published value for `actions`, reusing the last while the menus match.
  public func publish(_ actions: Actions?) -> Actions? {
    latest = actions
    guard let actions else {
      (published, signature) = (nil, nil)
      return nil
    }
    let current = actions.menuSignature
    if published == nil || signature != current {
      (published, signature, publications) = (
        actions.forwarding { [weak self] in self?.latest }, current, publications + 1
      )
    }
    return published
  }
}
extension FocusedActions {
  static func forward(
    _ action: (@MainActor () -> Void)?, _ path: KeyPath<Self, (@MainActor () -> Void)?>,
    to latest: @escaping @MainActor () -> Self?
  ) -> (@MainActor () -> Void)? {
    guard action != nil else { return nil }
    return { latest()?[keyPath: path]?() }
  }
  func enabledFlags(_ paths: [WritableKeyPath<Self, (@MainActor () -> Void)?>]) -> [Bool] {
    paths.map { self[keyPath: $0] != nil }
  }
  func forward(
    _ paths: [WritableKeyPath<Self, (@MainActor () -> Void)?>], into copy: inout Self,
    to latest: @escaping @MainActor () -> Self?
  ) {
    for path in paths { copy[keyPath: path] = Self.forward(self[keyPath: path], path, to: latest) }
  }
}
extension SessionCommandActions: FocusedActions {
  private static let actionPaths: [WritableKeyPath<Self, (@MainActor () -> Void)?>] = [
    \.send, \.interrupt, \.jumpToLatest, \.focusComposer, \.toggleInspector, \.previousSession,
    \.nextSession, \.toggleViewMode, \.openChanges, \.rename, \.chooseModel, \.cycleModel,
    \.cycleEffort, \.addNestedAgent, \.toggleUnread, \.togglePin, \.archive, \.fork,
    \.splitTerminalRight, \.splitTerminalDown, \.closeTerminalPane, \.nextTerminalPane,
    \.previousTerminalPane,
  ]
  /// Which commands are enabled, and whether Approve owns Command-Return.
  public var menuSignature: [Bool] {
    enabledFlags(Self.actionPaths) + [approveOwnsCommandReturn, offersTerminalSplit]
  }
  /// A copy whose commands call `latest`'s.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self()
    forward(Self.actionPaths, into: &copy, to: latest)
    copy.offersTerminalSplit = offersTerminalSplit
    copy.approveOwnsCommandReturn = approveOwnsCommandReturn
    return copy
  }
}
extension PaletteCommandActions: FocusedActions {
  /// Every action always exists.
  public var menuSignature: Bool { true }
  /// A copy whose actions call `latest`'s.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    Self(
      openPalette: { latest()?.openPalette() }, openShortcuts: { latest()?.openShortcuts() },
      findSession: { latest()?.findSession() })
  }
}
extension TabCommandActions: FocusedActions {
  private static let actionPaths: [WritableKeyPath<Self, (@MainActor () -> Void)?>] = [
    \.closeTab, \.reopenClosedTab, \.selectNextTab, \.selectPreviousTab, \.togglePinned,
    \.duplicateTab, \.moveTabToNewWindow, \.showAllTabs, \.openBrowser, \.toggleTerminal,
    \.toggleSplit, \.moveTabToOtherPane, \.newShell, \.goBack, \.goForward,
  ]
  /// The tab menus' state: which items are enabled, the tab count, and split state.
  nonisolated public struct MenuSignature: Hashable {
    let enabled: [Bool]
    let count: Int
    let supportsSplit: Bool
    let isSplit: Bool
    let hasNumberedLayout: Bool
  }
  /// Which tab commands are enabled, the tab count, and the split state.
  public var menuSignature: MenuSignature {
    MenuSignature(
      enabled: enabledFlags(Self.actionPaths) + [splitPane != nil, focusPane != nil], count: count,
      supportsSplit: supportsSplit, isSplit: isSplit, hasNumberedLayout: hasNumberedLayout)
  }
  /// A copy whose commands call `latest`'s.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self(
      newTab: { latest()?.newTab() }, selectTab: { latest()?.selectTab($0) }, count: count)
    forward(Self.actionPaths, into: &copy, to: latest)
    (copy.supportsSplit, copy.isSplit, copy.hasNumberedLayout) = (
      supportsSplit, isSplit, hasNumberedLayout
    )
    if splitPane != nil { copy.splitPane = { latest()?.splitPane?($0) } }
    if focusPane != nil { copy.focusPane = { latest()?.focusPane?($0) } }
    return copy
  }
}
/// Server-level menu actions for the focused scene.
public struct ServerCommandActions {
  /// Reconnect the scene's server.
  public var reconnect: (@MainActor () -> Void)?
  /// Leave the server for the server list.
  public var changeServer: (@MainActor () -> Void)?
  /// Sign out of a server with accounts.
  public var signOut: (@MainActor () -> Void)?
  /// Start a new session.
  public var newSession: (@MainActor () -> Void)?
  /// Open another window on this server.
  public var newWindow: (@MainActor () -> Void)?
  /// Creates server command actions.
  public init(
    reconnect: (@MainActor () -> Void)? = nil, changeServer: (@MainActor () -> Void)? = nil,
    signOut: (@MainActor () -> Void)? = nil
  ) { (self.reconnect, self.changeServer, self.signOut) = (reconnect, changeServer, signOut) }
}
extension ServerCommandActions: FocusedActions {
  private static let actionPaths: [WritableKeyPath<Self, (@MainActor () -> Void)?>] = [
    \.reconnect, \.changeServer, \.signOut, \.newSession, \.newWindow,
  ]
  /// Which commands are enabled.
  public var menuSignature: [Bool] { enabledFlags(Self.actionPaths) }
  /// A copy whose commands call `latest`'s.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self()
    forward(Self.actionPaths, into: &copy, to: latest)
    return copy
  }
}
extension NativeViewContext {
  /// The focused scene's server commands.
  public var serverCommands: ServerCommandActions? {
    get { self[ServerCommandsOption.self] }
    set { self[ServerCommandsOption.self] = newValue }
  }
  var paletteToggleSidebar: (@MainActor () -> Void)? {
    get { self[SidebarAlias.self] }
    set { self[SidebarAlias.self] = newValue }
  }
  private enum ServerCommandsOption: NativeContextKey {
    static let defaultValue: ServerCommandActions? = nil
  }
  private enum SidebarAlias: NativeContextKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
  }
}
#if os(macOS)
  extension OmnigentCommands {
    /// Makes a menu that follows the active window as the user changes focus.
    public func menu(_ title: String, groups: [Group]) -> NSMenu {
      WorkspaceMenu(title: title, source: self, groups: groups)
    }
    /// Appends a group to a File or View menu that the desktop also populates.
    public func append(_ group: Group, to menu: NSMenu) {
      let values = context()
      if group == .sessionList {
        let item = menu.addItem(withTitle: "Session List", action: nil, keyEquivalent: "")
        if let commands = values?.sessionListCommands {
          let current = commands.forwarding { context()?.sessionListCommands }
          item.submenu = current.menu(locale: values?.locale ?? .current)
        } else {
          item.isEnabled = false
        }
        return
      }
      for command in items(group, in: values) {
        guard !command.isDivider else {
          menu.addItem(.separator())
          continue
        }
        let (title, shortcut) = (command.title, command.shortcut)
        let item = WorkspaceMenuItem(command) {
          items(group, in: context()).first { $0.title == title && $0.shortcut == shortcut }?.run?()
        }
        if group == .aliases {
          (item.isHidden, item.allowsKeyEquivalentWhenHidden) = (true, true)
        }
        menu.addItem(item)
      }
    }
  }
  nonisolated private final class WorkspaceMenu: NSMenu, NSMenuDelegate {
    private let source: OmnigentCommands
    private let groups: [OmnigentCommands.Group]
    @MainActor init(title: String, source: OmnigentCommands, groups: [OmnigentCommands.Group]) {
      (self.source, self.groups) = (source, groups)
      super.init(title: title)
      (delegate, autoenablesItems) = (self, false)
      menuNeedsUpdate(self)
    }
    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    @MainActor func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      for group in groups { source.append(group, to: menu) }
    }
  }
  nonisolated private final class WorkspaceMenuItem: NSMenuItem, NSMenuItemValidation {
    private let available: Bool
    private let run: @MainActor () -> Void
    @MainActor init(_ command: WindowMenuCommand, run: @escaping @MainActor () -> Void) {
      (self.run, available) = (run, command.run != nil)
      super.init(title: command.title, action: #selector(invoke), keyEquivalent: "")
      (target, isEnabled, keyEquivalentModifierMask) = (self, available, [])
      command.shortcut?.apply(to: self)
      if let symbol = command.symbol {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      }
    }
    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    @MainActor func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { available }
    @MainActor @objc private func invoke() { if isEnabled { run() } }
  }
#else
  /// The scene’s menu bar and hardware-keyboard responder. All actions stay in the current scene.
  open class OmnigentCommandController: UIViewController {
    /// Resolves the active pane at validation and dispatch time.
    public var commandContext: @MainActor () -> NativeViewContext? = { nil } {
      didSet { UIMenuSystem.main.setNeedsRebuild() }
    }
    private var commands: OmnigentCommands { OmnigentCommands(context: commandContext) }
    open override var keyCommands: [UIKeyCommand] {
      guard let context = commandContext() else { return super.keyCommands ?? [] }
      let keys = OmnigentCommands.Group.allCases.flatMap { group in
        commands.items(group, in: context).compactMap { item -> UIKeyCommand? in
          guard item.run != nil, let shortcut = item.shortcut else { return nil }
          return shortcut.command(item.title, action: #selector(performWorkspaceCommand(_:)))
        }
      }
      return (super.keyCommands ?? []) + keys
    }
    open override func buildMenu(with builder: any UIMenuBuilder) {
      super.buildMenu(with: builder)
      guard builder.system === UIMenuSystem.main else { return }
      let context = commandContext()
      let sections: [(OmnigentCommands.Group, UIMenu.Identifier)] = [
        (.newSession, .file), (.newTab, .file), (.close, .file), (.settings, .application),
        (.reconnect, .view), (.split, .view),
      ]
      for (group, parent) in sections {
        let children = elements(group, context)
        guard !children.isEmpty else { continue }
        builder.insertChild(
          UIMenu(options: .displayInline, children: children), atEndOfMenu: parent)
      }
      let menus: [(OmnigentCommands.Group, String)] = [
        (.server, "Server"), (.tabs, "Tab"), (.navigate, "Navigate"),
        (.conversation, "Conversation"),
      ]
      for (group, title) in menus.reversed() {
        builder.insertSibling(
          UIMenu(title: title, children: elements(group, context)), afterMenu: .view)
      }
      if let display = context?.sessionListCommands {
        let current = display.forwarding { [weak self] in
          self?.commandContext()?.sessionListCommands
        }
        let choices = current.menu(locale: context?.locale ?? .current)
        builder.insertChild(
          UIMenu(title: "Session List", children: choices.elements { true }), atEndOfMenu: .view)
      }
    }
    open override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
      guard action == #selector(performWorkspaceCommand(_:)), let command = sender as? UICommand
      else { return super.canPerformAction(action, withSender: sender) }
      return currentAction(command) != nil
    }
    @objc private func performWorkspaceCommand(_ command: UICommand) { currentAction(command)?() }
    private func currentAction(_ command: UICommand) -> (@MainActor () -> Void)? {
      guard let context = commandContext() else { return nil }
      for group in OmnigentCommands.Group.allCases {
        for item in commands.items(group, in: context) where item.title == command.title {
          if let key = command as? UIKeyCommand {
            guard let shortcut = item.shortcut, key.input == shortcut.key.input,
              key.modifierFlags == shortcut.modifiers
            else { continue }
          }
          return item.run
        }
      }
      return nil
    }
    private func elements(_ group: OmnigentCommands.Group, _ context: NativeViewContext?)
      -> [UIMenuElement]
    {
      commands.items(group, in: context).split(whereSeparator: \.isDivider).map { section in
        let children = section.map { item -> UICommand in
          let action = #selector(performWorkspaceCommand(_:))
          let command =
            item.shortcut?.command(item.title, action: action)
            ?? UICommand(
              title: item.title, image: item.symbol.flatMap { UIImage(systemName: $0) },
              action: action, propertyList: nil)
          if item.run == nil { command.attributes.insert(.disabled) }
          return command
        }
        return UIMenu(options: .displayInline, children: children)
      }
    }
  }
#endif
/// Palette presentation actions for the focused window or iPad scene.
public struct PaletteCommandActions {
  /// Open the command palette.
  public var openPalette: @MainActor () -> Void
  /// Open grouped keyboard help.
  public var openShortcuts: @MainActor () -> Void
  /// Open the palette scoped to sessions, searching by name (Option-Command-S).
  public var findSession: @MainActor () -> Void
  /// Creates scene-local presentation actions.
  public init(
    openPalette: @escaping @MainActor () -> Void, openShortcuts: @escaping @MainActor () -> Void,
    findSession: @escaping @MainActor () -> Void
  ) {
    (self.openPalette, self.openShortcuts, self.findSession) = (
      openPalette, openShortcuts, findSession
    )
  }
}
/// Opens the window's command palette while keeping value equality across updates.
public struct OpenCommandPaletteAction: Equatable {
  let presenter: PalettePresenter
  /// Opens the command palette with an empty query.
  @MainActor public func callAsFunction() { presenter.open?("") }
  /// Opens the command palette pre-filled with a session search query.
  @MainActor public func searchSessions(_ query: String) { presenter.open?(query) }
  /// Equal for the same window's presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}
@MainActor
final class PalettePresenter {
  var open: (@MainActor (String) -> Void)?
}
/// Owns the palette and guide for one window. Commands are captured before presenting the sheet.
@MainActor
public final class PalettePresentation {
  private let (pageCommands, presenter) = (PagePaletteSources(), PalettePresenter())
  private var capturedCommands = SessionCommandActions()
  private var (pendingTarget, sheet): (PaletteTarget?, NativeSheet?) = (nil, nil)
  private var context = NativeViewContext()
  private var state: (@MainActor () -> PaletteViewState)?
  private var actions: PaletteActions?
  private var initiallyPresented = false
  private var recentSwitch: RecentSessionsAction? { context.paletteRecentSessions }
  #if DEBUG
    private lazy var hooks = PerformanceHooks(["palette", "palette.close"]) { [weak self] hook in
      if hook == "palette" { self?.open(.all) } else { self?.sheet?.dismiss() }
    }
  #endif
  /// Creates a palette presenter ready to receive the window's commands.
  public init() {}
  /// Captures actions from the focused pane when opening the palette.
  public func updateWorkspace(_ workspace: NativeViewContext?) {
    context.sessionCommands = workspace?.sessionCommands
  }
  /// Supplies native commands to the window. The session list is collected only when needed.
  public func update(
    context: inout NativeViewContext, state: @escaping @MainActor () -> PaletteViewState,
    actions: PaletteActions, initiallyPresented: Bool = false
  ) {
    (self.state, self.actions) = (state, actions)
    presenter.open = { [weak self] in self?.open(.all, query: $0) }
    context.openCommandPalette = OpenCommandPaletteAction(presenter: presenter)
    context.pagePaletteSources = pageCommands
    context.paletteCommands = PaletteCommandActions(
      openPalette: { [weak self] in self?.open(.all) },
      openShortcuts: { [weak self] in self?.help() },
      findSession: { [weak self] in self?.open(.sessions) })
    context.paletteToggleSidebar = { [weak self] in self?.actions?.perform(.toggleSidebar) }
    self.context = context
    #if DEBUG
      if hooks.contentParent !== context.presentationAnchor {
        hooks.removeFromSuperview()
        context.presentationAnchor?.addSubview(hooks)
      }
    #endif
    if initiallyPresented && !self.initiallyPresented {
      Task { @MainActor [weak self] in
        if self?.initiallyPresented == true { self?.open(.all) }
      }
    }
    self.initiallyPresented = initiallyPresented
  }
  private func help() {
    guard let state = state?() else { return }
    KeyboardShortcutsSheet(
      nestedAgents: state.offersNestedAgents, terminalSplit: state.offersTerminalSplit,
      quickPick: state.quickPickAvailable && state.usesFuzzySearch
    ).present(in: context)
  }
  private func recentEntry(_ state: PaletteViewState) -> [PaletteEntry] {
    guard state.quickPickAvailable, state.usesFuzzySearch, recentSwitch?.canChoose() == true
    else { return [] }
    return [
      PaletteEntry(
        id: "switch-to-recent", title: "Switch to recent session",
        symbol: "clock.arrow.circlepath", shortcut: "⌃]",
        keywords: ["previous", "visited", "switcher"],
        target: .recentSessions(holdingDirection: nil))
    ]
  }
  private func open(_ scope: PaletteScope, query: String = "") {
    guard sheet == nil, let state = state?(), let actions else { return }
    capturedCommands = context.sessionCommands ?? SessionCommandActions()
    if recentSwitch?.canStepSidebar() == true, let step = recentSwitch?.stepSidebar {
      if capturedCommands.previousSession == nil { capturedCommands.previousSession = { step(-1) } }
      if capturedCommands.nextSession == nil { capturedCommands.nextSession = { step(1) } }
    }
    sheet = context.presentSheet(
      "Command Palette", size: CGSize(width: 620, height: 480),
      onDismiss: { [weak self] in
        self?.sheet = nil
        self?.executePending()
      },
      content: { environment in
        let hasSessionActions =
          state.quickPickAvailable && state.usesFuzzySearch
          && pageCommands.visible.contains { $0.sessionActions != nil }
        var choices: (@MainActor (String) -> [PaletteEntry])?
        if hasSessionActions {
          choices = { [pageCommands] in pageCommands.sessionEntries($0, state: state) }
        }
        return CommandPalette(
          state: state,
          commands: PaletteCatalog.entries(state: state, commands: capturedCommands)
            + pageCommands.entries(for: state) + recentEntry(state),
          findsSessions: scope == .sessions, initialQuery: query, search: actions.search,
          recent: actions.recent, sessionActions: choices, context: environment
        ) { [weak self] target in
          self?.pendingTarget = target
          environment.dismiss()
        }
      })
  }
  private func executePending() {
    defer { capturedCommands = SessionCommandActions() }
    guard let target = pendingTarget, let state, let actions else { return }
    pendingTarget = nil
    switch target {
    case .recentSessions(let direction): recentSwitch?.open(holdingDirection: direction)
    case .sessionCommand(let source, let session, let id):
      pageCommands.perform(source: source, id: id, state: state(), session: session)
    case .pageCommand(let source, let id):
      pageCommands.perform(source: source, id: id, state: state())
    case .focusedCommand(let id): FocusedPaletteCommand.perform(id, in: capturedCommands)
    case .composer: capturedCommands.focusComposer?()
    case .toggleTerminal: capturedCommands.toggleViewMode?()
    case .changes: capturedCommands.openChanges?()
    case .toggleInspector: capturedCommands.toggleInspector?()
    default: actions.perform(target)
    }
  }
}
/// Menu bar actions for the key window's active conversation.
public struct SessionCommandActions {
  /// Send the draft.
  public var send: (@MainActor () -> Void)?
  /// Stop the running turn.
  public var interrupt: (@MainActor () -> Void)?
  /// Scroll to the newest message.
  public var jumpToLatest: (@MainActor () -> Void)?
  /// Focus the composer.
  public var focusComposer: (@MainActor () -> Void)?
  /// Show or hide the right panel.
  public var toggleInspector: (@MainActor () -> Void)?
  /// Select the previous session.
  public var previousSession: (@MainActor () -> Void)?
  /// Select the next session.
  public var nextSession: (@MainActor () -> Void)?
  /// Switch between chat and harness terminal.
  public var toggleViewMode: (@MainActor () -> Void)?
  /// Whether the session's Terminal view offers split items.
  public var offersTerminalSplit = false
  /// Split the focused terminal pane right.
  public var splitTerminalRight: (@MainActor () -> Void)?
  /// Split the focused terminal pane down.
  public var splitTerminalDown: (@MainActor () -> Void)?
  /// Close the focused shell pane.
  public var closeTerminalPane: (@MainActor () -> Void)?
  /// Focus the next terminal pane.
  public var nextTerminalPane: (@MainActor () -> Void)?
  /// Focus the previous terminal pane.
  public var previousTerminalPane: (@MainActor () -> Void)?
  /// Open the Changes tab in the right panel.
  public var openChanges: (@MainActor () -> Void)?
  /// Rename the session.
  public var rename: (@MainActor () -> Void)?
  /// Mark the session unread or read.
  public var toggleUnread: (@MainActor () -> Void)?
  /// Pin or unpin the session.
  public var togglePin: (@MainActor () -> Void)?
  /// Archive the session.
  public var archive: (@MainActor () -> Void)?
  /// Fork the session.
  public var fork: (@MainActor () -> Void)?
  /// Open the Add nested agent composer.
  public var addNestedAgent: (@MainActor () -> Void)?
  /// Open the model picker.
  public var chooseModel: (@MainActor () -> Void)?
  /// Switch to the next model.
  public var cycleModel: (@MainActor () -> Void)?
  /// Switch to the next reasoning effort.
  public var cycleEffort: (@MainActor () -> Void)?
  /// Whether a pending request's Approve owns Command-Return.
  public var approveOwnsCommandReturn = false
  /// Creates conversation command actions.
  public init(
    send: (@MainActor () -> Void)? = nil, interrupt: (@MainActor () -> Void)? = nil,
    jumpToLatest: (@MainActor () -> Void)? = nil, focusComposer: (@MainActor () -> Void)? = nil,
    toggleInspector: (@MainActor () -> Void)? = nil,
    previousSession: (@MainActor () -> Void)? = nil,
    nextSession: (@MainActor () -> Void)? = nil, toggleViewMode: (@MainActor () -> Void)? = nil,
    openChanges: (@MainActor () -> Void)? = nil
  ) {
    (self.send, self.interrupt, self.jumpToLatest) = (send, interrupt, jumpToLatest)
    (self.focusComposer, self.toggleInspector) = (focusComposer, toggleInspector)
    (self.previousSession, self.nextSession) = (previousSession, nextSession)
    (self.toggleViewMode, self.openChanges) = (toggleViewMode, openChanges)
  }
}
extension NativeViewContext {
  /// The focused scene's palette and shortcut help.
  public var paletteCommands: PaletteCommandActions? {
    get { self[PaletteCommandsOption.self] }
    set { self[PaletteCommandsOption.self] = newValue }
  }
  /// Opens the command palette; `nil` outside a window with one.
  public var openCommandPalette: OpenCommandPaletteAction? {
    get { self[OpenCommandPaletteOption.self] }
    set { self[OpenCommandPaletteOption.self] = newValue }
  }
  /// The key window's conversation commands.
  public var sessionCommands: SessionCommandActions? {
    get { self[SessionCommandsOption.self] }
    set { self[SessionCommandsOption.self] = newValue }
  }
  var sessionListCommands: SessionListCommandActions? {
    get { self[SessionListCommandsOption.self] }
    set { self[SessionListCommandsOption.self] = newValue }
  }
  /// Updates the window’s View > Session List submenu, including saved views and group ordering.
  public mutating func setSessionListCommands(_ state: SidebarViewState, actions: SidebarActions) {
    sessionListCommands = actions.setDisplay.map { setDisplay in
      SessionListCommandActions(
        options: state.display, showsShared: state.showsSharedScope,
        groups: actions.setGroupSort == nil ? [] : GroupSortChoice.choices(state),
        saved: actions.savedViews.map { _ in SidebarSavedMenuState(state) },
        savedActions: actions.savedViews, set: setDisplay, setGroupSort: actions.setGroupSort)
    }
  }
  private enum PaletteCommandsOption: NativeContextKey {
    static let defaultValue: PaletteCommandActions? = nil
  }
  private enum OpenCommandPaletteOption: NativeContextKey {
    static let defaultValue: OpenCommandPaletteAction? = nil
  }
  private enum SessionCommandsOption: NativeContextKey {
    static let defaultValue: SessionCommandActions? = nil
  }
  private enum SessionListCommandsOption: NativeContextKey {
    static let defaultValue: SessionListCommandActions? = nil
  }
}
extension OmnigentCommands {
  static func navigation(_ ctx: NativeViewContext?) -> [WindowMenuCommand] {
    let (tabs, pal) = (ctx?.tabCommands, ctx?.paletteCommands)
    let recent: [WindowMenuCommand] =
      ctx?.recentSessions.map { r in
        [
          .init("Next Recent Session", K.recentSessions) { r.step(1) },
          .init("Previous Recent Session", K.recentSessionsBack) { r.step(-1) },
        ]
      } ?? []
    return [
      .init("Back", K.goBack, ctx?.pageBack?.perform ?? tabs?.goBack),
      .init("Forward", K.goForward, tabs?.goForward),
    ] + recent + [
      .divider, .init("Command Palette…", K.commandPalette, pal?.openPalette),
      .init("Find Session by Name…", K.findSession, pal?.findSession),
      .init("Keyboard Shortcuts…", K.keyboardShortcuts, pal?.openShortcuts),
    ]
  }
  static func conversation(_ a: SessionCommandActions?) -> [WindowMenuCommand] {
    let send = a?.approveOwnsCommandReturn == true ? nil : K.send
    let split: [WindowMenuCommand] =
      a?.offersTerminalSplit == true
      ? [
        .init("Split Terminal Right", K.splitTerminalRight, a?.splitTerminalRight),
        .init("Split Terminal Down", K.splitTerminalDown, a?.splitTerminalDown),
        .init("Close Terminal Pane…", nil, a?.closeTerminalPane),
        .init("Next Terminal Pane", K.nextPane, a?.nextTerminalPane),
        .init("Previous Terminal Pane", K.previousPane, a?.previousTerminalPane),
      ] : []
    return [
      .init("Send Message", send, a?.send), .init("Stop Agent", K.stopAgent, a?.interrupt),
      .divider, .init("Rename Session…", K.renameSession, a?.rename),
      .init("Mark Unread or Read", K.toggleUnread, a?.toggleUnread),
      .init("Pin or Unpin Session", K.togglePin, a?.togglePin),
      .init("Fork Session", K.forkSession, a?.fork),
      .init("Archive Session", K.archiveSession, a?.archive),
      .init("Add Nested Agent", K.addNestedAgent, a?.addNestedAgent),
      .init("Focus Composer", K.focusComposer, a?.focusComposer),
      .init("Jump to Latest", K.jumpToLatest, a?.jumpToLatest), .divider,
      .init("Choose Model…", K.chooseModel, a?.chooseModel),
      .init("Next Model", K.cycleModel, a?.cycleModel),
      .init("Next Reasoning Effort", K.cycleEffort, a?.cycleEffort), .divider,
      .init("Toggle Chat and Terminal", K.toggleViewMode, a?.toggleViewMode),
    ] + split + [
      .init("Toggle Right Panel", K.toggleInspector, a?.toggleInspector), .divider,
      .init("Previous Session", K.previousSession, a?.previousSession),
      .init("Next Session", K.nextSession, a?.nextSession),
    ]
  }
}
struct SessionListCommandActions: FocusedActions {
  nonisolated struct MenuSignature: Hashable {
    let options: SessionDisplayOptions
    let showsShared: Bool
    let groups: [GroupSortChoice]
    let saved: SidebarSavedMenuState?
  }
  var options: SessionDisplayOptions
  var showsShared: Bool
  var groups: [GroupSortChoice] = []
  var saved: SidebarSavedMenuState?
  var savedActions: SidebarSavedViewActions?
  var set: @MainActor (SessionDisplayOptions) -> Void
  var setGroupSort: (@MainActor (SessionGroup, SessionGroupSort) -> Void)?
  var menuSignature: MenuSignature {
    MenuSignature(options: options, showsShared: showsShared, groups: groups, saved: saved)
  }
  func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self(
      options: options, showsShared: showsShared, groups: groups, saved: saved,
      set: { latest()?.set($0) })
    if savedActions != nil {
      copy.savedActions = SidebarSavedViewActions(
        choose: { latest()?.savedActions?.choose($0) }, save: { latest()?.savedActions?.save() },
        apply: { latest()?.savedActions?.apply($0) }, delete: { latest()?.savedActions?.delete($0) }
      )
    }
    if setGroupSort != nil { copy.setGroupSort = { latest()?.setGroupSort?($0, $1) } }
    return copy
  }
  func menu(locale: Locale) -> SidebarHeadingMenu {
    let savedViews = saved.flatMap { state in
      savedActions.map { SidebarSavedViewMenu(state: state, actions: $0) }
    }
    let menu = DisplayMenu(
      options: options, showsShared: showsShared, savedViews: savedViews, set: set
    ).sectionMenu(locale: locale)
    guard let setGroupSort, !groups.isEmpty else { return menu }
    #if os(macOS)
      menu.addItem(.separator())
    #endif
    var projects: SidebarHeadingMenu?
    for choice in groups {
      let submenu: SidebarHeadingMenu
      if choice.group == .pinned {
        submenu = menu.sidebarSubmenu(String(localized: "Sort Pinned Sessions By", locale: locale))
      } else {
        let projectMenu =
          projects
          ?? menu.sidebarSubmenu(String(localized: "Sort Project Sessions By", locale: locale))
        projects = projectMenu
        submenu = projectMenu.sidebarSubmenu(choice.title)
      }
      let picker = GroupSortPicker(sort: choice.sort) { setGroupSort(choice.group, $0) }
      submenu.addSidebarChoices(
        SessionGroupSort.allCases.map { ($0, $0.title) }, selection: picker.selection)
    }
    return menu
  }
}
