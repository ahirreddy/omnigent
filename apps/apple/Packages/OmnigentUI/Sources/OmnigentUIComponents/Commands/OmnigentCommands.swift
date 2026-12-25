import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
    case .newSession: Self.newSession(context?.serverCommands)
    case .settings:
      [.init("Settings…", AppShortcuts.settings, context?.openSettingsScreen?.callAsFunction)]
    case .reconnect:
      [.init("Reconnect", AppShortcuts.reconnect, context?.serverCommands?.reconnect)]
    case .server: Self.server(context?.serverCommands)
    case .newTab: [.init("New Tab", AppShortcuts.newTab, context?.tabCommands?.newTab)]
    case .close: close(context?.tabCommands)
    case .tabs: Self.tabs(context?.tabCommands)
    case .split: Self.split(context?.tabCommands)
    case .navigate: Self.navigation(context)
    case .conversation: Self.conversation(context?.sessionCommands)
    case .aliases: Self.aliases(context)
    case .sessionList: []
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

/// Menu actions that a ``FocusedActionsRelay`` can publish as a focused value.
@MainActor
public protocol FocusedActions {
  /// Signature describing menu-visible state for change detection.
  associatedtype MenuSignature: Hashable
  /// Current signature; the relay republishes only when this changes.
  var menuSignature: MenuSignature { get }
  /// Returns a copy whose closures forward to `latest`.
  func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self
}

/// Publishes closure structs with stable identity across updates until ``FocusedActions/menuSignature`` changes.
@MainActor
public final class FocusedActionsRelay<Actions: FocusedActions> {
  private var latest: Actions?
  private var published: Actions?
  private var signature: Actions.MenuSignature?
  private(set) var publications = 0

  /// Creates a relay.
  public init() {}

  /// Returns the published value for `actions`, reusing the last while the menus match.
  public func publish(_ actions: Actions?) -> Actions? {
    latest = actions
    guard let actions else {
      published = nil
      signature = nil
      return nil
    }
    let current = actions.menuSignature
    if published == nil || signature != current {
      published = actions.forwarding { [weak self] in self?.latest }
      signature = current
      publications += 1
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
    for path in paths {
      copy[keyPath: path] = Self.forward(self[keyPath: path], path, to: latest)
    }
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
    copy.supportsSplit = supportsSplit
    copy.isSplit = isSplit
    copy.hasNumberedLayout = hasNumberedLayout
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
  ) {
    self.reconnect = reconnect
    self.changeServer = changeServer
    self.signOut = signOut
  }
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

  private enum ServerCommandsOption: NativeContextKey {
    static let defaultValue: ServerCommandActions? = nil
  }
}

extension OmnigentCommands {
  static func server(_ actions: ServerCommandActions?) -> [WindowMenuCommand] {
    [
      .init("Change Server…", nil, actions?.changeServer),
      .init("Sign Out of Server", nil, actions?.signOut),
    ]
  }

  static func newSession(_ actions: ServerCommandActions?) -> [WindowMenuCommand] {
    [
      .init("New Session", AppShortcuts.newSession, actions?.newSession),
      .init("New Window", AppShortcuts.newWindow, actions?.newWindow),
    ]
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
        let title = command.title
        let shortcut = command.shortcut
        let item = WorkspaceMenuItem(command) {
          items(group, in: context()).first { $0.title == title && $0.shortcut == shortcut }?.run?()
        }
        if group == .aliases {
          item.isHidden = true
          item.allowsKeyEquivalentWhenHidden = true
        }
        menu.addItem(item)
      }
    }
  }

  nonisolated private final class WorkspaceMenu: NSMenu, NSMenuDelegate {
    private let source: OmnigentCommands
    private let groups: [OmnigentCommands.Group]

    @MainActor init(title: String, source: OmnigentCommands, groups: [OmnigentCommands.Group]) {
      self.source = source
      self.groups = groups
      super.init(title: title)
      delegate = self
      autoenablesItems = false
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
      self.run = run
      available = command.run != nil
      super.init(title: command.title, action: #selector(invoke), keyEquivalent: "")
      target = self
      isEnabled = available
      keyEquivalentModifierMask = []
      command.shortcut?.apply(to: self)
      if let symbol = command.symbol {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @MainActor func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { available }

    @MainActor @objc private func invoke() {
      if isEnabled { run() }
    }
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
      let items = commands.items(group, in: context)
      return items.split(whereSeparator: \.isDivider).map { section in
        let children = section.map { item -> UICommand in
          let action = #selector(performWorkspaceCommand(_:))
          let command: UICommand
          if let shortcut = item.shortcut {
            command = shortcut.command(item.title, action: action)
          } else {
            command = UICommand(
              title: item.title, image: item.symbol.flatMap { UIImage(systemName: $0) },
              action: action, propertyList: nil)
          }
          if item.run == nil { command.attributes.insert(.disabled) }
          return command
        }
        return UIMenu(options: .displayInline, children: children)
      }
    }
  }
#endif
