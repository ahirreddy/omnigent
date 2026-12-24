import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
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
    self.openPalette = openPalette
    self.openShortcuts = openShortcuts
    self.findSession = findSession
  }
}

extension NativeViewContext {
  /// The focused scene's palette and shortcut help.
  public var paletteCommands: PaletteCommandActions? {
    get { self[PaletteCommandsOption.self] }
    set { self[PaletteCommandsOption.self] = newValue }
  }

  private enum PaletteCommandsOption: NativeContextKey {
    static let defaultValue: PaletteCommandActions? = nil
  }
}

/// Opens the window's command palette (the sidebar's Search). It holds no closure, so it stays
/// equal across updates.
public struct OpenCommandPaletteAction: Equatable {
  let presenter: PalettePresenter

  /// Opens the palette.
  @MainActor public func callAsFunction() { presenter.open?("") }

  /// Opens session search with a query from the sidebar.
  @MainActor public func searchSessions(_ query: String) {
    presenter.open?(query)
  }

  /// Equal for the same window's presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}

/// Presents a window's palette; the window refreshes ``open`` on each update.
@MainActor
final class PalettePresenter {
  var open: (@MainActor (String) -> Void)?
}

extension NativeViewContext {
  /// Opens the command palette; `nil` outside a window with one.
  public var openCommandPalette: OpenCommandPaletteAction? {
    get { self[OpenCommandPaletteOption.self] }
    set { self[OpenCommandPaletteOption.self] = newValue }
  }

  private enum OpenCommandPaletteOption: NativeContextKey {
    static let defaultValue: OpenCommandPaletteAction? = nil
  }
}

/// Owns the palette and guide for one window. Commands are captured before presenting the sheet.
@MainActor
public final class PalettePresentation {
  private let pageCommands = PagePaletteSources()
  private let presenter = PalettePresenter()
  private var capturedCommands = SessionCommandActions()
  private var pendingTarget: PaletteTarget?
  private var sheet: NativeSheet?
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
    self.state = state
    self.actions = actions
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
      installHooks(on: context.presentationAnchor)
    #endif
    if initiallyPresented && !self.initiallyPresented {
      Task { @MainActor [weak self] in
        if self?.initiallyPresented == true { self?.open(.all) }
      }
    }
    self.initiallyPresented = initiallyPresented
  }

  #if DEBUG
    private func installHooks(on view: NativeView?) {
      #if os(macOS)
        let previous = unsafe hooks.superview
      #else
        let previous = hooks.superview
      #endif
      guard previous !== view else { return }
      hooks.removeFromSuperview()
      view?.addSubview(hooks)
    }
  #endif

  private func help() {
    guard let state = state?() else { return }
    KeyboardShortcutsSheet(
      nestedAgents: state.offersNestedAgents, terminalSplit: state.offersTerminalSplit,
      quickPick: state.quickPickAvailable && state.usesFuzzySearch
    ).present(in: context)
  }

  private func recentEntry(_ state: PaletteViewState) -> [PaletteEntry] {
    guard state.quickPickAvailable, state.usesFuzzySearch, recentSwitch?.canChoose() == true else {
      return []
    }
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
    if recentSwitch?.canStepSidebar() == true,
      let step = recentSwitch?.stepSidebar
    {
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
        let choices: (@MainActor (String) -> [PaletteEntry])?
        if state.quickPickAvailable, state.usesFuzzySearch,
          pageCommands.visible.contains(where: { $0.sessionActions != nil })
        {
          choices = { [pageCommands] id in pageCommands.sessionEntries(id, state: state) }
        } else {
          choices = nil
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

/// The session list's display options and each group's sort as the menu bar shows and sets
/// them. The sidebar supplies the actions to its window.
struct SessionListCommandActions {
  /// What the menu shows: a new value is published only when this changes.
  nonisolated struct MenuSignature: Hashable {
    let options: SessionDisplayOptions
    let showsShared: Bool
    let groups: [GroupSortChoice]
    let saved: SidebarSavedMenuState?
  }

  /// The options in effect.
  var options: SessionDisplayOptions
  /// Whether the server shares sessions, which offers the Shared scope.
  var showsShared: Bool
  /// Pinned and each project with its sort; empty where the sidebar cannot sort them.
  var groups: [GroupSortChoice] = []
  var saved: SidebarSavedMenuState?
  var savedActions: SidebarSavedViewActions?
  /// Writes new options.
  var set: @MainActor (SessionDisplayOptions) -> Void
  /// Chooses a group's sort; `nil` where the sidebar cannot sort them.
  var setGroupSort: (@MainActor (SessionGroup, SessionGroupSort) -> Void)?
}

extension SessionListCommandActions: FocusedActions {
  var menuSignature: MenuSignature {
    MenuSignature(options: options, showsShared: showsShared, groups: groups, saved: saved)
  }

  func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self(
      options: options, showsShared: showsShared, groups: groups, set: { latest()?.set($0) })
    copy.saved = saved
    if savedActions != nil {
      copy.savedActions = SidebarSavedViewActions(
        choose: { latest()?.savedActions?.choose($0) }, save: { latest()?.savedActions?.save() },
        apply: { latest()?.savedActions?.apply($0) }, delete: { latest()?.savedActions?.delete($0) }
      )
    }
    if setGroupSort != nil { copy.setGroupSort = { latest()?.setGroupSort?($0, $1) } }
    return copy
  }
}

extension NativeViewContext {
  /// The key window's session list display options.
  var sessionListCommands: SessionListCommandActions? {
    get { self[SessionListCommandsOption.self] }
    set { self[SessionListCommandsOption.self] = newValue }
  }

  private enum SessionListCommandsOption: NativeContextKey {
    static let defaultValue: SessionListCommandActions? = nil
  }
}

extension NativeViewContext {
  /// Updates the window’s View > Session List submenu, including saved views and group ordering.
  public mutating func setSessionListCommands(_ state: SidebarViewState, actions: SidebarActions) {
    sessionListCommands = actions.setDisplay.map { setDisplay in
      SessionListCommandActions(
        options: state.display, showsShared: state.showsSharedScope,
        groups: actions.setGroupSort == nil ? [] : GroupSortChoice.choices(state),
        saved: actions.savedViews.map { _ in SidebarSavedMenuState(state) },
        savedActions: actions.savedViews,
        set: setDisplay, setGroupSort: actions.setGroupSort)
    }
  }
}

extension SessionListCommandActions {
  func menu(locale: Locale) -> SidebarHeadingMenu {
    let savedViews: SidebarSavedViewMenu?
    if let saved, let savedActions {
      savedViews = SidebarSavedViewMenu(state: saved, actions: savedActions)
    } else {
      savedViews = nil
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
          ?? menu.sidebarSubmenu(
            String(localized: "Sort Project Sessions By", locale: locale))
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
