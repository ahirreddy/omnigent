public import Foundation
import OmnigentCoreFFI
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentTerminalStores
public import OmnigentUIComponents

/// What a window gives its tabs: its id, where tabs are saved, and the browser.
public struct TabWindowContext {
  /// The window's stable id (on the Mac, `ServerWindowID.instance`).
  public var window: UUID
  /// Saves and restores the sessions' tabs and the window's page; `nil` keeps them in memory.
  public var persistence: TabPersistence?
  /// The browser for browser tabs; `nil` offers no Browser.
  public var browser: (any BrowserTabHosting)?

  /// Publishes this window's tab commands to the desktop menu while the titlebar has focus.
  public var reportCommands: (@MainActor (TabCommandActions?) -> Void)?

  /// Creates a context.
  /// - Parameters:
  ///   - window: The window id.
  ///   - persistence: Tab saving.
  ///   - browser: The browser host.
  ///   - reportCommands: Receives command changes and clears them when the content leaves.
  public init(
    window: UUID = UUID(), persistence: TabPersistence? = nil,
    browser: (any BrowserTabHosting)? = nil,
    reportCommands: (@MainActor (TabCommandActions?) -> Void)? = nil
  ) {
    self.window = window
    self.persistence = persistence
    self.browser = browser
    self.reportCommands = reportCommands
  }
}

/// The tab strip, overview, new-tab page and menu commands of one connected window, over the
/// shown session's ``TabStore`` in ``SessionTabGroups``.
struct WindowTabs {
  let session: ServerSession
  let context: TabWindowContext
  /// Called when the overview should show (Show All Tabs).
  let showAll: @MainActor () -> Void
  /// Reports a failure to the window (a terminal that could not start).
  let fail: @MainActor (String) -> Void
  /// The window is wide enough to split (not a compact width).
  var supportsSplit = true
  /// Opens a session in another window, where the platform has windows.
  var openInNewWindow: (@MainActor (String) -> Void)?
  /// Presents the session chooser when a page has no tab strip of its own.
  var chooseNewTabSession: (@MainActor () -> Void)?
  /// Where the remembered terminal (``PreferredTerminal``) is read.
  var preferences = UserDefaults.standard

  var groups: SessionTabGroups { session.tabs }
  /// The shown session's tabs; `nil` on a session-less page.
  var store: TabStore? { groups.current }
  var browser: (any BrowserTabHosting)? { context.browser }

  /// The strip's state and actions, for the shown session; `nil` on a session-less page.
  var strip: (state: TabsState, actions: TabActions)? {
    guard let store else { return nil }
    return (state(store), actions(store))
  }

  /// The strip's state.
  func state(_ store: TabStore) -> TabsState {
    TabAdapter.state(
      store, session: session, browser: browser,
      issue: context.persistence?.issue?.description)
  }

  /// The strip's actions.
  func actions(_ store: TabStore) -> TabActions {
    var actions = TabActions(
      select: { store.select($0) },
      close: { store.requestClose($0) },
      newTab: { store.open(.newTab) },
      move: { store.move($0, to: $1) },
      setPinned: { store.setPinned($0, $1) },
      duplicate: { duplicate($0, in: store) },
      closeOthers: { store.closeOthers($0) },
      closeToRight: { store.closeToRight($0) })
    let closable = store.bulkClosableIDs
    actions.closeAll = { store.closeAll() }
    actions.canCloseGroup = { keep in closable.contains { $0 != keep } }
    if !store.closed.isEmpty {
      actions.reopenClosed = { store.reopenClosed() }
      actions.reopenTab = { store.reopenClosed($0) }
    }
    if openInNewWindow != nil {
      actions.moveToNewWindow = { moveToNewWindow($0, from: store)?() }
    }
    // The chat tab's switch: the session's Chat or Terminal, brought on screen with it.
    let groups = groups
    actions.setViewMode = { tabID, mode in
      if let sessionID = store.tab(tabID)?.content.sessionID {
        groups.chrome(sessionID).mode = mode
      }
    }
    if supportsSplit && store.tilingEnabled {
      actions.focusedTabID = store.selectedID
      actions.splitPane = { store.splitPane($0, axis: $1) }
      actions.arrangePanes = store.arrangePanes
      actions.showTabInPane = store.showTab
      actions.hidePane = store.hidePane
      actions.movePane = { store.movePane($0, beside: $1, edge: $2) }
      actions.resizePane = { store.resizePane(at: $0, to: $1) }
    } else if supportsSplit {
      actions.toggleSplit = { store.toggleSplit() }
    }
    if supportsSplit {
      actions.showInPane = { store.show($0, in: $1) }
      actions.focusPane = { store.focus($0) }
      actions.setSplitFraction = { store.setSplitFraction($0) }
    }
    // What the New Tab page offers, each in a new tab; read when + draws, not with the strip.
    actions.newTabMenu = {
      NewTabOptions(state: newTabState, actions: newTabActions(replacing: nil))
    }
    return actions
  }

  /// Profile names, the default first, once each.
  private static func profileNames(_ names: [String]) -> [String] {
    Array(Set(names)).sorted { $0 == "default" || ($1 != "default" && $0 < $1) }
  }
}

extension WindowTabs {
  /// The menu commands: the shown session's tabs, or New Tab going to New Session on a
  /// session-less page.
  var commands: TabCommandActions {
    let groups = groups
    guard let store, let sessionID = groups.currentSessionID else {
      var commands = TabCommandActions(
        newTab: chooseNewTabSession ?? { groups.show(.newSession) },
        selectTab: { _ in }, showAllTabs: nil, count: 0)
      addHistory(to: &commands, selected: nil)
      return commands
    }
    let selected = store.selected
    var commands = TabCommandActions(
      newTab: { store.open(.newTab) },
      selectTab: { store.select(position: $0) },
      showAllTabs: showAll,
      count: store.tabs.count)
    if groups.currentGrid != nil, let chooseNewTabSession { commands.newTab = chooseNewTabSession }
    addHistory(to: &commands, selected: selected)
    if let selected {
      // A primary chat leaves only with its session, so Close Tab is disabled on it.
      if store.canClose(selected.id) {
        commands.closeTab = { store.requestClose(selected.id) }
      }
      commands.togglePinned = { store.setPinned(selected.id, !selected.isPinned) }
      if TabAdapter.item(selected, session: session, browser: nil).canDuplicate {
        commands.duplicateTab = { duplicate(selected.id, in: store) }
      }
      commands.moveTabToNewWindow = moveToNewWindow(selected.id, from: store)
      if supportsSplit {
        commands.moveTabToOtherPane = {
          if let next = store.adjacentPane(to: selected.id, toward: .trailing) {
            store.showTab(selected.id, inPane: next)
          } else {
            store.show(selected.id, in: store.pane(of: selected.id)?.other ?? .trailing)
          }
        }
      }
    }
    if supportsSplit {
      commands.supportsSplit = true
      commands.isSplit = store.split != nil || store.layout != nil
      commands.hasNumberedLayout = store.layout != nil
      if store.tilingEnabled, let selected {
        commands.splitPane = { store.splitPane(selected.id, axis: $0) }
      }
      commands.toggleSplit = { store.toggleSplit() }
      if commands.isSplit {
        commands.focusPane = { direction in
          if let id = store.selectedID, let next = store.adjacentPane(to: id, toward: direction) {
            store.select(next)
          } else {
            store.focus(direction)
          }
        }
      }
    }
    if !store.closed.isEmpty {
      commands.reopenClosedTab = { store.reopenClosed() }
    }
    if store.tabs.count > 1 {
      commands.selectNextTab = { store.selectNext() }
      commands.selectPreviousTab = { store.selectPrevious() }
    }
    if browser != nil {
      commands.openBrowser = { openBrowser(in: sessionID) }
    }
    if let selected, Self.offersTerminal(selected.content) {
      commands.toggleTerminal = { toggleTerminal(sessionID) }
    }
    commands.newShell = { Task { await newTerminal(in: sessionID, named: nil, replacing: nil) } }
    return commands
  }

  /// Back and Forward: a selected browser tab steps its own pages, as a browser does; otherwise
  /// the window steps through the pages it showed.
  private func addHistory(to commands: inout TabCommandActions, selected: AppTab?) {
    if let page = selected?.content.browserID, let browser {
      if browser.canStep(page, by: -1) { commands.goBack = { browser.step(page, by: -1) } }
      if browser.canStep(page, by: 1) { commands.goForward = { browser.step(page, by: 1) } }
      return
    }
    let groups = groups
    if groups.history.canGoBack { commands.goBack = { groups.goBack() } }
    if groups.history.canGoForward { commands.goForward = { groups.goForward() } }
  }

  /// The new-tab page's and the + menu's state: what the shown session offers.
  var newTabState: NewTabPageState {
    guard let current = groups.currentSessionID else { return NewTabPageState() }
    let terminals: NewTabTerminals =
      switch session.declaredTerminalNames(in: current) {
      case .unknown: .unknown
      case .names(let declared): .declared(declared)
      }
    let profiles = session.remoteBrowsers?.profiles[current] ?? []
    return NewTabPageState(
      sessionTitle: session.connection.sessionList.sessionWithoutActivity(current)?.title,
      canOpenBrowser: browser != nil, terminals: terminals,
      remoteBrowserProfiles: Self.profileNames(profiles.map(\.name)),
      remoteBrowserIssue: session.remoteBrowserLaunchIssue)
  }

  /// The new-tab page's actions. Each replaces the page's tab `id` (or opens one when `nil`)
  /// in the shown session.
  /// - Parameter id: The new-tab page's tab.
  /// - Returns: The actions.
  func newTabActions(replacing id: String?) -> NewTabPageActions {
    var actions = NewTabPageActions()
    guard let current = groups.currentSessionID else { return actions }
    actions.openPullRequests = pullRequestLauncher(replacing: id)
    if let conversation = session.connection.openConversation(current),
      SessionToolsAdapter.offersSideChat(conversation)
    {
      // The new side chat takes the page's tab, whatever the harness.
      actions.newSideChat = {
        let harness = conversation.header?.settings?.harness
        let start = OmnigentCoreFFI.sideChatStart(harness: harness, quote: nil)
        openPendingSideChat(current, draft: start.draft, sendNow: false, replacing: id)
      }
    }
    actions.newTerminal = { name in
      Task { await newTerminal(in: current, named: name, replacing: id) }
    }
    if let browser {
      actions.openBrowser = {
        let page = browser.makePage(url: session.connectedURL)
        show(
          .browser(browserID: page.id), in: current, replacing: id, browserState: page.state)
      }
    }
    let launch: @MainActor (String) -> Void = { profile in
      let target = id ?? groups.group(current).open(.newTab).id
      Task {
        await openRemoteBrowser(
          in: current, profile: profile, replacing: target, requiring: .newTab)
      }
    }
    switch session.remoteBrowserLaunchIssue {
    case nil: actions.openRemoteBrowser = launch
    case .unconfirmed, .serverDisabled: actions.recoverRemoteBrowser = { launch("default") }
    case .offline: actions.recoverRemoteBrowser = { session.reconnect() }
    case .missingConnector: break
    }
    return actions
  }

  /// The picker explicitly supplies the owning session, even if another was last on screen.
  func openRemoteBrowserFromPicker(in sessionID: String) {
    groups.show(.session(sessionID))
    let id = groups.group(sessionID).open(.newTab).id
    let actions = newTabActions(replacing: id)
    if let open = actions.openRemoteBrowser {
      open(newTabState.remoteBrowserProfile)
    } else {
      actions.recoverRemoteBrowser?()
    }
  }

  /// Shows `content` in a session's group, in the tab `id` when it is still open there, else
  /// in a new tab, and shows the session.
  @discardableResult
  func show(
    _ content: AppTabContent, in sessionID: String, replacing id: String?,
    browserState: Data? = nil
  ) -> AppTab? {
    let tab = groups.group(sessionID).open(content, replacing: id, browserState: browserState)
    groups.show(.session(sessionID))
    return tab
  }

  /// Opens a browser tab at `url` (the server's web app by default) in a session's tabs.
  /// - Parameters:
  ///   - url: The page.
  ///   - sessionID: The session whose strip holds the page.
  ///   - nestedSessionID: The nested conversation opening the browser, when there is one.
  func openBrowser(url: URL? = nil, in sessionID: String, nestedSessionID: String? = nil) {
    guard let browser else { return }
    let page = browser.makePage(url: url ?? session.connectedURL)
    groups.group(sessionID).open(
      .browser(browserID: page.id), browserState: page.state, browserLinkSessionID: nestedSessionID)
    groups.show(.session(sessionID))
  }

  /// Opens a session's tab, focusing it when it is one per session.
  func open(_ content: AppTabContent, title: String? = nil) {
    groups.open(content, title: title)
  }

  /// Whether Show Terminal (Control-`) applies: from a session's primary chat to its terminal,
  /// and from a terminal back. Side chats and browsers have no terminal view.
  static func offersTerminal(_ content: AppTabContent) -> Bool {
    switch content {
    case .chat, .terminal: true
    default: false
    }
  }

  /// Control-`: from a session's chat to its terminal (the harness TUI in the chat's Terminal
  /// view, else its newest live shell, else a new one), and from a terminal back to the chat.
  func toggleTerminal(_ sessionID: String) {
    switch groups.group(sessionID).selected?.content {
    case .terminal:
      open(.chat(sessionID: sessionID))
    default:
      let terminals = session.terminals(of: sessionID)?.terminals
      if case .ready = terminals?.harness {
        groups.setViewMode(
          groups.viewMode(sessionID) == .terminal ? .chat : .terminal, for: sessionID)
      } else if let shell = terminals?.newestLiveShell {
        open(.terminal(sessionID: sessionID, terminalID: shell.terminal.id))
      } else {
        Task { await newTerminal(in: sessionID, named: nil, replacing: nil) }
      }
    }
  }

  /// Starts a terminal in a session and shows it in a tab: `name`, else the remembered one the
  /// agent declares, else its first (the host's login shell for a native harness), else the
  /// conventional "Shell" while the declared names are unknown. The tab opens in `ownerID`'s
  /// strip, for a side chat or sub-agent shown there.
  func newTerminal(
    in sessionID: String, named name: String?, replacing id: String?,
    shownIn ownerID: String? = nil
  ) async {
    session.open(sessionID)
    guard let terminals = session.terminals(of: sessionID)?.terminals else {
      fail("The session's terminals are not available.")
      return
    }
    await session.loadDeclaredTerminalNames([sessionID])
    let choices = session.declaredTerminalNames(in: sessionID).choices
    let preferred = PreferredTerminal.stored(in: preferences)
    guard let chosen = name ?? PreferredTerminal.resolve(choices, preferred: preferred) else {
      fail("This session's agent declares no terminals, so none can start here.")
      return
    }
    guard let created = await terminals.create(chosen) else {
      fail(terminals.lastError?.message ?? "The terminal could not start.")
      return
    }
    show(
      .terminal(sessionID: sessionID, terminalID: created.id), in: ownerID ?? sessionID,
      replacing: id)
  }
}

extension WindowTabs {
  private func duplicate(_ id: String, in store: TabStore) {
    guard let tab = store.tab(id) else { return }
    if case .browser(let pageID) = tab.content {
      guard let browser else { return }
      let page = browser.makePage(url: browser.status(of: pageID)?.url)
      store.duplicate(id, browser: page)
    } else {
      store.duplicate(id)
    }
  }
}

extension AppTabContent {
  /// The page id of a browser tab.
  var browserID: UUID? {
    if case .browser(let id) = self { return id }
    return nil
  }
}
