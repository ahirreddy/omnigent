import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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

/// Menu actions that a ``FocusedActionsRelay`` can publish as a focused value.
@MainActor
public protocol FocusedActions {
  /// What the menus show from these actions: which ones exist, and any counts or titles.
  associatedtype MenuSignature: Hashable

  /// What the menus show; the relay publishes a new value only when this changes.
  var menuSignature: MenuSignature { get }

  /// A copy whose closures call the same closures of the actions `latest` returns.
  /// - Parameter latest: The newest actions.
  /// - Returns: The forwarding copy.
  func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self
}

/// Publishes a struct of closures as a focused value that keeps its identity across updates.
///
/// A view that builds its menu actions in `body` makes new closures on every update. Published
/// with `focusedSceneValue`, each new value rebuilds the menus, and on iOS that rebuild updates
/// the publishing view again: a busy loop at 100% CPU. The relay publishes one value for as long
/// as the ``FocusedActions/menuSignature`` is the same, and its closures call the latest actions.
/// Keep it in `@State`.
@MainActor
public final class FocusedActionsRelay<Actions: FocusedActions> {
  private var latest: Actions?
  private var published: Actions?
  private var signature: Actions.MenuSignature?
  /// How many times a new value was published, for tests.
  private(set) var publications = 0

  /// Creates a relay.
  public init() {}

  /// The value to publish for `actions`: the last one while the menus would look the same.
  /// - Parameter actions: The current actions, or `nil` for none.
  /// - Returns: The value for `focusedSceneValue`.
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
  /// `action`'s forwarding copy: `nil` stays `nil`, otherwise it calls `latest`'s action at
  /// `path`.
  static func forward(
    _ action: (@MainActor () -> Void)?, _ path: KeyPath<Self, (@MainActor () -> Void)?>,
    to latest: @escaping @MainActor () -> Self?
  ) -> (@MainActor () -> Void)? {
    guard action != nil else { return nil }
    return { latest()?[keyPath: path]?() }
  }
}

extension SessionCommandActions: FocusedActions {
  /// Which commands are enabled, and whether Approve owns Command-Return.
  public var menuSignature: [Bool] {
    [
      send != nil, interrupt != nil, jumpToLatest != nil, focusComposer != nil,
      toggleInspector != nil, previousSession != nil, nextSession != nil,
      toggleViewMode != nil, openChanges != nil, rename != nil, chooseModel != nil,
      cycleModel != nil, cycleEffort != nil, approveOwnsCommandReturn, addNestedAgent != nil,
      toggleUnread != nil, togglePin != nil, archive != nil, fork != nil,
      offersTerminalSplit, splitTerminalRight != nil, splitTerminalDown != nil,
      closeTerminalPane != nil, nextTerminalPane != nil, previousTerminalPane != nil,
    ]
  }

  /// A copy whose commands call `latest`'s.
  /// - Parameter latest: The newest commands.
  /// - Returns: The forwarding copy.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self(
      send: Self.forward(send, \.send, to: latest),
      interrupt: Self.forward(interrupt, \.interrupt, to: latest),
      jumpToLatest: Self.forward(jumpToLatest, \.jumpToLatest, to: latest),
      focusComposer: Self.forward(focusComposer, \.focusComposer, to: latest),
      toggleInspector: Self.forward(toggleInspector, \.toggleInspector, to: latest),
      previousSession: Self.forward(previousSession, \.previousSession, to: latest),
      nextSession: Self.forward(nextSession, \.nextSession, to: latest),
      toggleViewMode: Self.forward(toggleViewMode, \.toggleViewMode, to: latest),
      openChanges: Self.forward(openChanges, \.openChanges, to: latest))
    copy.rename = Self.forward(rename, \.rename, to: latest)
    copy.toggleUnread = Self.forward(toggleUnread, \.toggleUnread, to: latest)
    copy.togglePin = Self.forward(togglePin, \.togglePin, to: latest)
    copy.archive = Self.forward(archive, \.archive, to: latest)
    copy.fork = Self.forward(fork, \.fork, to: latest)
    copy.chooseModel = Self.forward(chooseModel, \.chooseModel, to: latest)
    copy.cycleModel = Self.forward(cycleModel, \.cycleModel, to: latest)
    copy.cycleEffort = Self.forward(cycleEffort, \.cycleEffort, to: latest)
    copy.addNestedAgent = Self.forward(addNestedAgent, \.addNestedAgent, to: latest)
    copy.offersTerminalSplit = offersTerminalSplit
    copy.splitTerminalRight = Self.forward(splitTerminalRight, \.splitTerminalRight, to: latest)
    copy.splitTerminalDown = Self.forward(splitTerminalDown, \.splitTerminalDown, to: latest)
    copy.closeTerminalPane = Self.forward(closeTerminalPane, \.closeTerminalPane, to: latest)
    copy.nextTerminalPane = Self.forward(nextTerminalPane, \.nextTerminalPane, to: latest)
    copy.previousTerminalPane = Self.forward(
      previousTerminalPane, \.previousTerminalPane, to: latest)
    copy.approveOwnsCommandReturn = approveOwnsCommandReturn
    return copy
  }
}

extension PaletteCommandActions: FocusedActions {
  /// Every action always exists.
  public var menuSignature: Bool { true }

  /// A copy whose actions call `latest`'s.
  /// - Parameter latest: The newest actions.
  /// - Returns: The forwarding copy.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    Self(
      openPalette: { latest()?.openPalette() }, openShortcuts: { latest()?.openShortcuts() },
      findSession: { latest()?.findSession() })
  }
}

extension TabCommandActions: FocusedActions {
  /// The tab menus' state: which items are enabled, the tab count and the split state.
  nonisolated public struct MenuSignature: Hashable {
    let enabled: [Bool]
    let count: Int
    let supportsSplit: Bool
    let isSplit: Bool
    let hasNumberedLayout: Bool
  }

  /// Which tab commands are enabled, the tab count and the split state.
  public var menuSignature: MenuSignature {
    MenuSignature(
      enabled: [
        closeTab != nil, reopenClosedTab != nil, selectNextTab != nil,
        selectPreviousTab != nil, togglePinned != nil, duplicateTab != nil,
        moveTabToNewWindow != nil, showAllTabs != nil, openBrowser != nil,
        toggleTerminal != nil, toggleSplit != nil, splitPane != nil, focusPane != nil,
        moveTabToOtherPane != nil,
        newShell != nil, goBack != nil, goForward != nil,
      ], count: count, supportsSplit: supportsSplit, isSplit: isSplit,
      hasNumberedLayout: hasNumberedLayout)
  }

  /// A copy whose commands call `latest`'s.
  /// - Parameter latest: The newest commands.
  /// - Returns: The forwarding copy.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self(
      newTab: { latest()?.newTab() },
      closeTab: Self.forward(closeTab, \.closeTab, to: latest),
      reopenClosedTab: Self.forward(reopenClosedTab, \.reopenClosedTab, to: latest),
      selectTab: { latest()?.selectTab($0) },
      selectNextTab: Self.forward(selectNextTab, \.selectNextTab, to: latest),
      selectPreviousTab: Self.forward(selectPreviousTab, \.selectPreviousTab, to: latest),
      togglePinned: Self.forward(togglePinned, \.togglePinned, to: latest),
      duplicateTab: Self.forward(duplicateTab, \.duplicateTab, to: latest),
      moveTabToNewWindow: Self.forward(moveTabToNewWindow, \.moveTabToNewWindow, to: latest),
      showAllTabs: Self.forward(showAllTabs, \.showAllTabs, to: latest),
      openBrowser: Self.forward(openBrowser, \.openBrowser, to: latest),
      toggleTerminal: Self.forward(toggleTerminal, \.toggleTerminal, to: latest),
      count: count)
    copy.supportsSplit = supportsSplit
    copy.isSplit = isSplit
    copy.hasNumberedLayout = hasNumberedLayout
    if splitPane != nil { copy.splitPane = { latest()?.splitPane?($0) } }
    copy.toggleSplit = Self.forward(toggleSplit, \.toggleSplit, to: latest)
    if focusPane != nil {
      copy.focusPane = { latest()?.focusPane?($0) }
    }
    copy.moveTabToOtherPane = Self.forward(moveTabToOtherPane, \.moveTabToOtherPane, to: latest)
    copy.newShell = Self.forward(newShell, \.newShell, to: latest)
    copy.goBack = Self.forward(goBack, \.goBack, to: latest)
    copy.goForward = Self.forward(goForward, \.goForward, to: latest)
    return copy
  }
}

/// What the focused iPad scene's server can do from the hardware-keyboard menus. The Mac has
/// the same items in its desktop menus (`OmnigentDesktopCommands`); a `nil` action disables its
/// item.
public struct ServerCommandActions {
  /// Reconnect the scene's server (Option-Shift-Command-R).
  public var reconnect: (@MainActor () -> Void)?
  /// Leave the server for the server list.
  public var changeServer: (@MainActor () -> Void)?
  /// Sign out of a server with accounts.
  public var signOut: (@MainActor () -> Void)?
  /// Start a new session (Command-N).
  public var newSession: (@MainActor () -> Void)?
  /// Open another window on this server (Shift-Command-N), where the platform has windows.
  public var newWindow: (@MainActor () -> Void)?

  /// Creates the actions.
  /// - Parameters:
  ///   - reconnect: Reconnect.
  ///   - changeServer: Change server.
  ///   - signOut: Sign out.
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
  /// Which commands are enabled.
  public var menuSignature: [Bool] {
    [reconnect != nil, changeServer != nil, signOut != nil, newSession != nil, newWindow != nil]
  }

  /// A copy whose commands call `latest`'s.
  /// - Parameter latest: The newest actions.
  /// - Returns: The forwarding copy.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self(
      reconnect: Self.forward(reconnect, \.reconnect, to: latest),
      changeServer: Self.forward(changeServer, \.changeServer, to: latest),
      signOut: Self.forward(signOut, \.signOut, to: latest))
    copy.newSession = Self.forward(newSession, \.newSession, to: latest)
    copy.newWindow = Self.forward(newWindow, \.newWindow, to: latest)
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
#endif

#if os(iOS)
  /// The scene’s menu bar and hardware-keyboard responder. All actions stay in the current scene.
  open class OmnigentCommandController: UIViewController {
    /// Resolves the active pane at validation and dispatch time.
    public var commandContext: @MainActor () -> NativeViewContext? = { nil } {
      didSet {
        UIMenuSystem.main.setNeedsRebuild()
      }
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

    @objc private func performWorkspaceCommand(_ command: UICommand) {
      currentAction(command)?()
    }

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
