import OmnigentPlatform
public import SwiftUI

/// What the key window's conversation can do from the menu bar. Published by
/// ``ConversationScreen`` with `focusedSceneValue`; a `nil` action disables its item.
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

extension FocusedValues {
  /// The key window's conversation commands.
  @Entry public var sessionCommands: SessionCommandActions?
}

/// A Conversation menu for the menu bar: send, stop, jump to latest, focus the composer, the
/// inspector and session navigation. Add it with `.commands { OmnigentSessionCommands() }`.
public struct OmnigentSessionCommands: Commands {
  @WindowCommandValue(\.sessionCommands) private var actions
  @WindowCommandValue(\.paletteCommands) private var palette
  @WindowCommandValue(\.sessionListCommands) private var sessionList
  @WindowCommandValue(\.tabCommands) private var tabs
  @WindowCommandValue(\.pageBack) private var pageBack
  @WindowCommandValue(\.recentSessions) private var recent

  /// Creates the commands.
  public init() {}

  /// The menu.
  public var body: some Commands {
    CommandGroup(after: .sidebar) {
      SessionListMenuItems(display: sessionList)
    }
    CommandMenu("Navigate") {
      NavigateMenuItems(palette: palette, tabs: tabs, pageBack: pageBack, recent: recent)
    }
    CommandMenu("Conversation") {
      ConversationMenuItems(actions: actions)
    }
  }
}

/// The Navigate menu: Back and Forward through the pages the window showed, then the palette.
struct NavigateMenuItems: View {
  let palette: PaletteCommandActions?
  var tabs: TabCommandActions?
  /// A page's own Back, which goes before the window's history.
  var pageBack: PageBackAction?
  /// The recent-sessions switcher, where the window has one (the Mac).
  var recent: RecentSessionsAction?

  var body: some View {
    Button("Back") {
      if let pageBack { pageBack.perform() } else { tabs?.goBack?() }
    }
    .keyboardShortcut(AppShortcuts.goBack)
    .disabled(pageBack == nil && tabs?.goBack == nil)
    Button("Forward") { tabs?.goForward?() }
      .keyboardShortcut(AppShortcuts.goForward)
      .disabled(tabs?.goForward == nil)
    if let recent {
      Button("Next Recent Session") { recent.step(1) }
        .keyboardShortcut(AppShortcuts.recentSessions)
      Button("Previous Recent Session") { recent.step(-1) }
        .keyboardShortcut(AppShortcuts.recentSessionsBack)
    }
    Divider()
    Button("Command Palette…") { palette?.openPalette() }
      .keyboardShortcut(AppShortcuts.commandPalette)
      .disabled(palette == nil)
    Button("Find Session by Name…") { palette?.findSession() }
      .keyboardShortcut(AppShortcuts.findSession)
      .disabled(palette == nil)
    Button("Keyboard Shortcuts…") { palette?.openShortcuts() }
      .keyboardShortcut(AppShortcuts.keyboardShortcuts)
      .disabled(palette == nil)
  }
}

/// The Conversation menu.
struct ConversationMenuItems: View {
  let actions: SessionCommandActions?

  var body: some View {
    Button("Send Message") { actions?.send?() }
      .keyboardShortcut(actions?.approveOwnsCommandReturn == true ? nil : AppShortcuts.send)
      .disabled(actions?.send == nil)
    Button("Stop Agent") { actions?.interrupt?() }
      .keyboardShortcut(AppShortcuts.stopAgent)
      .disabled(actions?.interrupt == nil)
    Divider()
    Button("Rename Session\u{2026}") { actions?.rename?() }
      .keyboardShortcut(AppShortcuts.renameSession)
      .disabled(actions?.rename == nil)
    Button("Mark Unread or Read") { actions?.toggleUnread?() }
      .keyboardShortcut(AppShortcuts.toggleUnread)
      .disabled(actions?.toggleUnread == nil)
    Button("Pin or Unpin Session") { actions?.togglePin?() }
      .keyboardShortcut(AppShortcuts.togglePin)
      .disabled(actions?.togglePin == nil)
    Button("Fork Session") { actions?.fork?() }
      .keyboardShortcut(AppShortcuts.forkSession)
      .disabled(actions?.fork == nil)
    Button("Archive Session") { actions?.archive?() }
      .keyboardShortcut(AppShortcuts.archiveSession)
      .disabled(actions?.archive == nil)
    Button("Add Nested Agent") { actions?.addNestedAgent?() }
      .keyboardShortcut(AppShortcuts.addNestedAgent)
      .disabled(actions?.addNestedAgent == nil)
    Button("Focus Composer") { actions?.focusComposer?() }
      .keyboardShortcut(AppShortcuts.focusComposer)
      .disabled(actions?.focusComposer == nil)
    Button("Jump to Latest") { actions?.jumpToLatest?() }
      .keyboardShortcut(AppShortcuts.jumpToLatest)
      .disabled(actions?.jumpToLatest == nil)
    Divider()
    Button("Choose Model\u{2026}") { actions?.chooseModel?() }
      .keyboardShortcut("m", modifiers: [.control, .shift])
      .disabled(actions?.chooseModel == nil)
    Button("Next Model") { actions?.cycleModel?() }
      .keyboardShortcut("m", modifiers: [.control, .option])
      .disabled(actions?.cycleModel == nil)
    Button("Next Reasoning Effort") { actions?.cycleEffort?() }
      .keyboardShortcut("e", modifiers: [.control, .option])
      .disabled(actions?.cycleEffort == nil)
    Divider()
    Button("Toggle Chat and Terminal") { actions?.toggleViewMode?() }
      .keyboardShortcut(AppShortcuts.toggleViewMode)
      .disabled(actions?.toggleViewMode == nil)
    if actions?.offersTerminalSplit == true {
      TerminalSplitMenuItems(actions: actions)
    }
    Button("Toggle Right Panel") { actions?.toggleInspector?() }
      .keyboardShortcut(AppShortcuts.toggleInspector)
      .disabled(actions?.toggleInspector == nil)
    Divider()
    Button("Previous Session") { actions?.previousSession?() }
      .keyboardShortcut(AppShortcuts.previousSession)
      .disabled(actions?.previousSession == nil)
    Button("Next Session") { actions?.nextSession?() }
      .keyboardShortcut(AppShortcuts.nextSession)
      .disabled(actions?.nextSession == nil)
  }
}

/// The Conversation menu's terminal split items, while the session's Terminal view splits.
struct TerminalSplitMenuItems: View {
  let actions: SessionCommandActions?

  var body: some View {
    Button("Split Terminal Right") { actions?.splitTerminalRight?() }
      .keyboardShortcut(AppShortcuts.splitTerminalRight)
      .disabled(actions?.splitTerminalRight == nil)
    Button("Split Terminal Down") { actions?.splitTerminalDown?() }
      .keyboardShortcut(AppShortcuts.splitTerminalDown)
      .disabled(actions?.splitTerminalDown == nil)
    Button("Close Terminal Pane\u{2026}") { actions?.closeTerminalPane?() }
      .disabled(actions?.closeTerminalPane == nil)
    Button("Next Terminal Pane") { actions?.nextTerminalPane?() }
      .keyboardShortcut(AppShortcuts.nextPane)
      .disabled(actions?.nextTerminalPane == nil)
    Button("Previous Terminal Pane") { actions?.previousTerminalPane?() }
      .keyboardShortcut(AppShortcuts.previousPane)
      .disabled(actions?.previousTerminalPane == nil)
  }
}
