public import OmnigentPlatform

/// What the key window's conversation can do from the menu bar. A `nil` action disables its item.
public struct SessionCommandActions {
  /// Send the draft (Return, or Command-Return).
  public var send: (@MainActor () -> Void)?
  /// Stop the running turn (Esc, or Command-Period).
  public var interrupt: (@MainActor () -> Void)?
  /// Scroll to the newest message (Command-Down Arrow).
  public var jumpToLatest: (@MainActor () -> Void)?
  /// Focus the composer (Control-Shift-L).
  public var focusComposer: (@MainActor () -> Void)?
  /// Show or hide the right panel (Option-Command-I).
  public var toggleInspector: (@MainActor () -> Void)?
  /// Select the previous session (Command-[).
  public var previousSession: (@MainActor () -> Void)?
  /// Select the next session (Command-]).
  public var nextSession: (@MainActor () -> Void)?
  /// Switch between chat and the harness terminal (Option-Command-\\).
  public var toggleViewMode: (@MainActor () -> Void)?
  /// The session's Terminal view splits (`splittable_terminal_view_ui`), so the menu lists its
  /// split items.
  public var offersTerminalSplit = false
  /// Split the focused terminal pane right with the default shell (Option-Shift-Command-\\).
  public var splitTerminalRight: (@MainActor () -> Void)?
  /// Split the focused terminal pane down with the default shell (Option-Command-Minus).
  public var splitTerminalDown: (@MainActor () -> Void)?
  /// Close the focused shell pane.
  public var closeTerminalPane: (@MainActor () -> Void)?
  /// Focus the next terminal pane (Option-Shift-Command-]).
  public var nextTerminalPane: (@MainActor () -> Void)?
  /// Focus the previous terminal pane (Option-Shift-Command-[).
  public var previousTerminalPane: (@MainActor () -> Void)?

  /// Open the Changes tab in the right panel.
  public var openChanges: (@MainActor () -> Void)?
  /// Rename the session (Option-Command-R).
  public var rename: (@MainActor () -> Void)?
  /// Mark the session unread, or read again (Option-Command-U).
  public var toggleUnread: (@MainActor () -> Void)?
  /// Pin or unpin the session (Option-Command-P).
  public var togglePin: (@MainActor () -> Void)?
  /// Archive the session (Shift-Command-A).
  public var archive: (@MainActor () -> Void)?
  /// Fork the session (Option-Command-F).
  public var fork: (@MainActor () -> Void)?
  /// Open the Add nested agent composer beside the session (Option-Command-A).
  public var addNestedAgent: (@MainActor () -> Void)?
  /// Open the model picker (Control-Shift-M).
  public var chooseModel: (@MainActor () -> Void)?
  /// Switch to the next model (Control-Option-M).
  public var cycleModel: (@MainActor () -> Void)?
  /// Switch to the next reasoning effort (Control-Option-E).
  public var cycleEffort: (@MainActor () -> Void)?
  /// A pending request's Approve owns Command-Return, so Send Message shows no shortcut.
  public var approveOwnsCommandReturn = false

  /// Creates command actions.
  /// - Parameters:
  ///   - send: Send.
  ///   - interrupt: Stop.
  ///   - jumpToLatest: Scroll to latest.
  ///   - focusComposer: Focus the composer.
  ///   - toggleInspector: Toggle the inspector.
  ///   - previousSession: Previous session.
  ///   - nextSession: Next session.
  ///   - toggleViewMode: Switch chat and terminal.
  ///   - openChanges: Open the Changes tab.
  public init(
    send: (@MainActor () -> Void)? = nil, interrupt: (@MainActor () -> Void)? = nil,
    jumpToLatest: (@MainActor () -> Void)? = nil, focusComposer: (@MainActor () -> Void)? = nil,
    toggleInspector: (@MainActor () -> Void)? = nil,
    previousSession: (@MainActor () -> Void)? = nil,
    nextSession: (@MainActor () -> Void)? = nil, toggleViewMode: (@MainActor () -> Void)? = nil,
    openChanges: (@MainActor () -> Void)? = nil
  ) {
    self.send = send
    self.interrupt = interrupt
    self.jumpToLatest = jumpToLatest
    self.focusComposer = focusComposer
    self.toggleInspector = toggleInspector
    self.previousSession = previousSession
    self.nextSession = nextSession
    self.toggleViewMode = toggleViewMode
    self.openChanges = openChanges
  }
}

extension NativeViewContext {
  /// The key window's conversation commands.
  public var sessionCommands: SessionCommandActions? {
    get { self[SessionCommandsOption.self] }
    set { self[SessionCommandsOption.self] = newValue }
  }

  private enum SessionCommandsOption: NativeContextKey {
    static let defaultValue: SessionCommandActions? = nil
  }
}

extension OmnigentCommands {
  static func navigation(_ context: NativeViewContext?) -> [WindowMenuCommand] {
    let tabs = context?.tabCommands
    let palette = context?.paletteCommands
    var items = [
      WindowMenuCommand("Back", AppShortcuts.goBack, context?.pageBack?.perform ?? tabs?.goBack),
      WindowMenuCommand("Forward", AppShortcuts.goForward, tabs?.goForward),
    ]
    if let recent = context?.recentSessions {
      items.append(.init("Next Recent Session", AppShortcuts.recentSessions) { recent.step(1) })
      items.append(
        .init("Previous Recent Session", AppShortcuts.recentSessionsBack) { recent.step(-1) })
    }
    return items + [
      .divider,
      .init("Command Palette…", AppShortcuts.commandPalette, palette?.openPalette),
      .init("Find Session by Name…", AppShortcuts.findSession, palette?.findSession),
      .init("Keyboard Shortcuts…", AppShortcuts.keyboardShortcuts, palette?.openShortcuts),
    ]
  }

  static func conversation(_ actions: SessionCommandActions?) -> [WindowMenuCommand] {
    let send = actions?.approveOwnsCommandReturn == true ? nil : AppShortcuts.send
    var items: [WindowMenuCommand] = [
      .init("Send Message", send, actions?.send),
      .init("Stop Agent", AppShortcuts.stopAgent, actions?.interrupt),
      .divider,
      .init("Rename Session…", AppShortcuts.renameSession, actions?.rename),
      .init("Mark Unread or Read", AppShortcuts.toggleUnread, actions?.toggleUnread),
      .init("Pin or Unpin Session", AppShortcuts.togglePin, actions?.togglePin),
      .init("Fork Session", AppShortcuts.forkSession, actions?.fork),
      .init("Archive Session", AppShortcuts.archiveSession, actions?.archive),
      .init("Add Nested Agent", AppShortcuts.addNestedAgent, actions?.addNestedAgent),
      .init("Focus Composer", AppShortcuts.focusComposer, actions?.focusComposer),
      .init("Jump to Latest", AppShortcuts.jumpToLatest, actions?.jumpToLatest),
      .divider,
      .init("Choose Model…", AppShortcuts.chooseModel, actions?.chooseModel),
      .init("Next Model", AppShortcuts.cycleModel, actions?.cycleModel),
      .init("Next Reasoning Effort", AppShortcuts.cycleEffort, actions?.cycleEffort),
      .divider,
      .init("Toggle Chat and Terminal", AppShortcuts.toggleViewMode, actions?.toggleViewMode),
    ]
    if let actions, actions.offersTerminalSplit {
      items += [
        .init("Split Terminal Right", AppShortcuts.splitTerminalRight, actions.splitTerminalRight),
        .init("Split Terminal Down", AppShortcuts.splitTerminalDown, actions.splitTerminalDown),
        .init("Close Terminal Pane…", nil, actions.closeTerminalPane),
        .init("Next Terminal Pane", AppShortcuts.nextPane, actions.nextTerminalPane),
        .init("Previous Terminal Pane", AppShortcuts.previousPane, actions.previousTerminalPane),
      ]
    }
    return items + [
      .init("Toggle Right Panel", AppShortcuts.toggleInspector, actions?.toggleInspector),
      .divider,
      .init("Previous Session", AppShortcuts.previousSession, actions?.previousSession),
      .init("Next Session", AppShortcuts.nextSession, actions?.nextSession),
    ]
  }
}
