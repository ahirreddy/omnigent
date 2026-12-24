public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentTerminalStores
public import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
    let chrome = session.chromeTabID(in: current) != nil
    let profiles = chrome ? [] : session.remoteBrowsers?.profiles[current] ?? []
    return NewTabPageState(
      sessionTitle: session.connection.sessionList.sessionWithoutActivity(current)?.title,
      canOpenBrowser: browser != nil, terminals: terminals,
      remoteBrowserProfiles: Self.profileNames(profiles.map(\.name)),
      usesRemoteChrome: chrome,
      remoteBrowserIssue: session.remoteBrowserLaunchIssue(in: current))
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
    if session.chromeTabID(in: current) != nil,
      session.remoteBrowserTarget(in: current, chrome: true)?.mode == .view
    {
      return actions
    }
    let launch: @MainActor (String) -> Void = { profile in
      let target = id ?? groups.group(current).open(.newTab).id
      Task {
        await openRemoteBrowser(
          in: current, profile: profile, replacing: target, requiring: .newTab)
      }
    }
    switch session.remoteBrowserLaunchIssue(in: current) {
    case nil: actions.openRemoteBrowser = launch
    case .unconfirmed, .serverDisabled, .sandboxUnavailable:
      actions.recoverRemoteBrowser = { launch("default") }
    case .offline: actions.recoverRemoteBrowser = { session.reconnect() }
    case .missingConnector: break
    }
    return actions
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

// MARK: - Preferences

// Settings › General › Links and Sessions: in-app links and sub-agents in their own window.
extension WindowTabs {
  enum LinkSource {
    case conversation(String)
    case tab(String)

    func conversationID(in store: TabStore) -> String? {
      switch self {
      case .conversation(let id): return id
      case .tab(let id):
        let content = store.tab(id)?.content
        return content?.conversationID ?? content?.sessionID
      }
    }

    func tabID(in store: TabStore) -> String? {
      switch self {
      case .conversation(let id): store.tabs.first { $0.content.conversationID == id }?.id
      case .tab(let id): store.tab(id)?.id
      }
    }
  }

  /// Routes web links beside the source tab when the window offers an in-app browser.
  func linkOpener(
    _ fallback: ExternalURLOpener, inApp: Bool, from source: LinkSource? = nil,
    in sessionID: String
  ) -> ExternalURLOpener {
    fallback.preferringInApp(inApp && browser != nil) { url in
      openLinkBeside(url, from: source, in: sessionID)
    }
  }

  /// Focuses a matching live page, or opens one beside the link's source.
  func openLinkBeside(_ url: URL, from source: LinkSource? = nil, in sessionID: String) {
    guard let browser else { return }
    let store = groups.group(sessionID)
    let sourceID = (source ?? .conversation(sessionID)).tabID(in: store) ?? store.selectedID
    let conversationID = source?.conversationID(in: store)
    let nestedSessionID = conversationID == sessionID ? nil : conversationID
    if let key = Self.webPageKey(url),
      let tab = store.tabs.first(where: {
        guard $0.browserLinkSessionID == nestedSessionID, case .browser(let id) = $0.content,
          let current = browser.reusableLinkURL(of: id)
        else { return false }
        return Self.webPageKey(current) == key
      })
    {
      store.select(tab.id)
      groups.show(.session(sessionID))
      return
    }
    let page = browser.makePage(url: url)
    let tab = store.open(
      .browser(browserID: page.id), placement: .endOfStrip, select: !supportsSplit,
      browserState: page.state, browserLinkSessionID: nestedSessionID)
    if supportsSplit {
      if store.tilingEnabled, let sourceID,
        store.layout?.keys.contains(sourceID) == true || store.splitState?.trailingID == sourceID
      {
        store.movePane(tab.id, beside: sourceID, edge: .right)
      } else {
        store.show(tab.id, in: .trailing)
      }
    }
    groups.show(.session(sessionID))
  }

  /// Normalizes the origin and path while retaining the entire query and fragment.
  private static func webPageKey(_ url: URL) -> String? {
    guard ExternalURLOpener.opensInApp(url),
      var parts = URLComponents(url: url.standardized, resolvingAgainstBaseURL: true),
      let host = parts.host, !host.isEmpty
    else { return nil }
    parts.scheme = parts.scheme?.lowercased()
    parts.host = host.lowercased()
    if (parts.scheme == "http" && parts.port == 80)
      || (parts.scheme == "https" && parts.port == 443)
    {
      parts.port = nil
    }
    if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
    return parts.string
  }

  /// The routes for `sessionID`'s conversation, shown in `ownerID`'s tabs (its own when `nil`).
  /// A sub-agent opens in a tab of that strip; with `subagentsApart`, in a window of its own
  /// where the platform has windows.
  func routes(for sessionID: String, in ownerID: String? = nil, subagentsApart: Bool)
    -> ConversationTabRoutes
  {
    var routes = routes(
      for: sessionID, in: ownerID, childrenApart: subagentsApart ? openInNewWindow : nil)
    // Settings › Default transcript view: Terminal shows the agent's TUI the first time the
    // session's chat shows in this window; after that the choice is the user's.
    let choice = groups.viewChoice(sessionID)
    routes.applyDefaultView = {
      guard choice.mode == nil else { return }
      choice.mode = TranscriptViewDefault.stored() == .terminal ? .terminal : .chat
    }
    return routes
  }
}

// MARK: - Remote Browser

extension WindowTabs {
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

  /// A direct launch may add a tab; a UI action requires its original page.
  func openRemoteBrowser(
    in sessionID: String, profile: String, url: String? = nil, replacing requestedID: String?,
    requiring content: AppTabContent? = nil,
    encode: (RemoteBrowserTabRecord) throws -> Data = { try $0.encoded() }
  ) async {
    guard let remote = session.remoteBrowsers else { return }
    let group = groups.group(sessionID)
    let original = requestedID.flatMap(group.tab)
    let id = original?.id
    let launch = UUID()
    guard content == nil || original?.content == content,
      group.beginRemoteBrowserLaunch(launch, for: id)
    else { return }
    defer { group.finishRemoteBrowserLaunch(id, matching: launch) }
    func report(_ message: String) {
      reportRemoteBrowserError(message, in: group, pageID: content == .newTab ? id : nil)
    }
    let server = session.connection.connectedServer
    if content == .newTab, let issue = session.remoteBrowserLaunchIssue(in: sessionID) {
      let error = await remoteBrowserAvailabilityError(issue, in: sessionID)
      guard session.connection.connectedServer == server,
        group.ownsRemoteBrowserLaunch(launch, replacing: original)
      else { return }
      if let error {
        report(error)
        return
      }
    }
    if let chromeID = session.chromeTabID(in: sessionID) {
      openChrome(chromeID, in: sessionID, replacing: id, report: report)
      return
    }
    let opened = await remote.open(sessionID: sessionID, url: url, profile: profile)
    let canShow =
      session.connection.connectedServer == server
      && group.ownsRemoteBrowserLaunch(launch, replacing: original)
    guard let opened else {
      if canShow { report(remote.lastError ?? "The remote browser tab could not be created.") }
      return
    }
    if canShow {
      do {
        let state = try encode(opened.record)
        let content = AppTabContent.remoteBrowser(sessionID: sessionID, tabID: opened.tab.id)
        group.open(content, replacing: id, browserState: state)
        return
      } catch {
        report("The remote browser tab could not be saved: \(error)")
      }
    }
    await discardRemoteBrowser(sessionID: sessionID, tabID: opened.tab.id)
  }

  private func openChrome(
    _ chromeID: String, in sessionID: String, replacing id: String?,
    report: (String) -> Void
  ) {
    guard session.remoteBrowserTarget(in: sessionID, chrome: true)?.mode == .control else {
      report("Only the session owner can open Chrome.")
      return
    }
    let content = AppTabContent.remoteBrowser(
      sessionID: sessionID, tabID: chromeID)
    groups.group(sessionID).open(content, replacing: id, browserState: nil)
  }

  private func reportRemoteBrowserError(_ message: String, in group: TabStore, pageID: String?) {
    if let pageID {
      group.remoteBrowserLaunchErrors[pageID] = message
    } else {
      fail(message)
    }
  }

  private func remoteBrowserAvailabilityError(
    _ issue: RemoteBrowserLaunchIssue, in sessionID: String
  ) async -> String? {
    guard issue == .unconfirmed || issue == .serverDisabled || issue == .sandboxUnavailable else {
      return issue.detail
    }
    switch await session.refreshRemoteBrowserOffer() {
    case .available: return session.remoteBrowserLaunchIssue(in: sessionID)?.detail
    case .disabled: return RemoteBrowserLaunchIssue.serverDisabled.detail
    case .unknown: return "Couldn’t check remote browser availability. Try Remote Browser again."
    }
  }

  private func discardRemoteBrowser(sessionID: String, tabID: String) async {
    do {
      try await session.remoteBrowsers?.close(sessionID: sessionID, tabID: tabID)
    } catch {
      fail("The unused remote browser tab could not be closed: \(error)")
    }
  }
}

extension TabStore {
  func beginRemoteBrowserLaunch(_ launch: UUID, for id: String?) -> Bool {
    guard let id else { return true }
    guard openingRemoteBrowsers[id] == nil else { return false }
    clearRemoteBrowserLaunchError(id)
    openingRemoteBrowsers[id] = launch
    return true
  }

  func ownsRemoteBrowserLaunch(_ launch: UUID, replacing original: AppTab?) -> Bool {
    guard let original else { return true }
    return openingRemoteBrowsers[original.id] == launch
      && tab(original.id)?.content == original.content
  }

  func finishRemoteBrowserLaunch(_ id: String?, matching launch: UUID? = nil) {
    guard let id, let current = openingRemoteBrowsers[id], launch == nil || launch == current else {
      return
    }
    openingRemoteBrowsers.removeValue(forKey: id)
  }

  func clearRemoteBrowserLaunchError(_ id: String) {
    if remoteBrowserLaunchErrors[id] != nil { remoteBrowserLaunchErrors.removeValue(forKey: id) }
  }
}

// MARK: - Conversation Tab Routes

/// How a conversation opens its session's other tabs.
struct ConversationTabRoutes {
  /// The agent's TUI: the chat's Terminal view.
  var openHarness: @MainActor () -> Void
  /// A terminal by id.
  var openTerminal: @MainActor (String) -> Void
  /// A side question by transcript row id, with the question as its title.
  var openSideChat: @MainActor (String, String?) -> Void
  /// A new side chat with a draft, sent at once when the flag is set; `nil` where side chats
  /// open as plain sessions.
  var openNewSideChat: (@MainActor (String, Bool) -> Void)?
  /// Another session. One that runs under this chat's session opens as ``openChild`` does, that
  /// session itself shows its chat, and any other (a parent, a fork) shows with its own tabs.
  var openSession: @MainActor (String) -> Void
  /// A sub-agent's or forked side chat's chat: a tab of this chat's session, or a window of
  /// its own (Settings).
  var openChild: (@MainActor (String) -> Void)?
  /// A typed `/side` is going to an agent that forks the side chat itself: the fork opens in a
  /// tab when the session reports it. Returns what withdraws the wait when it was not sent.
  var awaitForkedSideChat: (@MainActor () -> ForkedSideChats.Withdraw?)?
  /// Starts a terminal (a declared name, or the default) and opens it in a tab.
  var newTerminal: (@MainActor (String?) -> Void)?
  /// Opens the linked pull requests for this session or one request by URL.
  var openPullRequest: (@MainActor (String?) -> Void)?
  /// Opens a commit in a separate PR tab while preserving the original tab.
  var openPullRequestCommit: (@MainActor (_ url: String, _ sha: String) -> Void)?
  /// Opens a browser tab; `nil` when the window has no browser.
  var openBrowser: (@MainActor () -> Void)?
  /// Opens the existing tab identified by a pending browser request.
  var openBrowserHandoff:
    (@MainActor (_ sessionID: String, _ tabID: String, _ remote: Bool) -> Void)?
  /// A terminal-backed chat showed: shows its terminal the first time, per Settings.
  var applyDefaultView: (@MainActor () -> Void)?
  /// The chat's Chat or Terminal choice, kept by the window; `nil` keeps it in the chat's view.
  var viewChoice: SessionViewChoice?
  /// The right panel of the window, where the window shows its session's beside every tab;
  /// `nil` where the chat shows a panel of its own.
  var windowPanel: WindowPanelRoute?
}

/// The right panel a window shows for its session, as a conversation in one of its tabs
/// reaches it.
struct WindowPanelRoute {
  /// The session's toolbar and right-panel state.
  let chrome: SessionChromeState
  /// The conversation is the session's own chat, whose panel data the window loads.
  let isSessionChat: Bool
  /// Shows the panel on a tab, setting aside any open file or diff.
  let show: @MainActor (InspectorTab) -> Void
}

extension WindowTabs {
  /// The routes for `sessionID`'s conversation. Its tabs open in `ownerID`'s group: its own, or
  /// for a side chat or sub-agent shown in a tab, the session whose strip that tab is in.
  /// - Parameters:
  ///   - sessionID: The conversation's session.
  ///   - ownerID: The session whose tabs it shows in; its own when `nil`.
  ///   - childrenApart: Opens a sub-agent in a window of its own instead of a tab.
  /// - Returns: The routes.
  func routes(
    for sessionID: String, in ownerID: String? = nil,
    childrenApart: (@MainActor (String) -> Void)? = nil
  ) -> ConversationTabRoutes {
    let groups = groups
    let ownerID = ownerID ?? sessionID
    let openChildTab: @MainActor (String) -> Void = {
      openChild($0, from: sessionID, in: ownerID, apart: childrenApart)
    }
    var routes = ConversationTabRoutes(
      openHarness: { groups.setViewMode(.terminal, for: sessionID) },
      openTerminal: { open(.terminal(sessionID: sessionID, terminalID: $0), in: ownerID) },
      openSideChat: { open(.sideChat(sessionID: sessionID, rowID: $0), in: ownerID, title: $1) },
      openSession: { openSession($0, from: sessionID, in: ownerID, openChild: openChildTab) })
    routes.openBrowserHandoff = { target, tabID, remote in
      openHandoffTab(in: target, tabID: tabID, remote: remote)
    }
    routes.openPullRequest = { openPullRequest(in: sessionID, url: $0) }
    routes.openPullRequestCommit = { openPullRequest(in: sessionID, url: $0, commit: $1) }
    routes.openChild = openChildTab
    let forks = session.forkedSideChats
    routes.awaitForkedSideChat = {
      guard let wait = awaitForkedSideChat(of: sessionID, in: ownerID) else { return nil }
      let withdraw: ForkedSideChats.Withdraw = { forks.cancel(wait, of: sessionID) }
      return withdraw
    }
    routes.viewChoice = groups.viewChoice(sessionID)
    if SessionChromeState.isWindowHosted {
      routes.windowPanel = windowPanel(of: ownerID, isSessionChat: sessionID == ownerID)
    }
    routes.openNewSideChat = { openPendingSideChat(sessionID, draft: $0, sendNow: $1) }
    routes.newTerminal = { name in
      Task { await newTerminal(in: sessionID, named: name, replacing: nil, shownIn: ownerID) }
    }
    if browser != nil {
      routes.openBrowser = {
        openBrowser(in: ownerID, nestedSessionID: sessionID == ownerID ? nil : sessionID)
      }
    }
    return routes
  }
}

extension WindowTabs {
  /// The right panel the window shows for `sessionID`.
  /// - Parameters:
  ///   - sessionID: The session whose tabs the window shows.
  ///   - isSessionChat: The asking conversation is that session's own chat.
  /// - Returns: The route.
  func windowPanel(of sessionID: String, isSessionChat: Bool) -> WindowPanelRoute {
    let chrome = groups.chrome(sessionID)
    let session = session
    return WindowPanelRoute(chrome: chrome, isSessionChat: isSessionChat) { tab in
      session.workspace(of: sessionID)?.hideDocument()
      chrome.show(tab)
    }
  }
}

extension WindowTabs {
  /// Selects the requested tab, attaching to an existing remote resource on a newly opened Mac.
  func openHandoffTab(in sessionID: String, tabID: String, remote: Bool) {
    let group = groups.group(sessionID)
    if remote {
      let content = AppTabContent.remoteBrowser(sessionID: sessionID, tabID: tabID)
      if let existing = group.tabs.first(where: { $0.content == content }) {
        groups.select(existing.id)
      } else {
        show(content, in: sessionID, replacing: nil)
      }
    } else if let existing = group.tab(tabID), case .browser = existing.content {
      groups.select(existing.id)
    } else {
      fail("That browser tab is no longer open on this device.")
    }
  }
}

// MARK: - Pull Request Tab Page

extension WindowTabs {
  func pullRequestLauncher(replacing id: String? = nil) -> (@MainActor () -> Void)? {
    guard let current = groups.currentSessionID,
      session.panel(of: current)?.usesHostPullRequests == true
    else { return nil }
    return { openPullRequest(in: current, url: nil, replacing: id) }
  }

  /// Reuses the session's existing list or detail tab, including after restoring a window.
  func openPullRequest(
    in sessionID: String, url: String?, commit: String? = nil, replacing id: String? = nil
  ) {
    let content = AppTabContent.pullRequest(sessionID: sessionID, url: url, commit: commit)
    let group = groups.group(sessionID)
    if let existing = group.tabs.first(where: { $0.content == content }) {
      if let id, group.tab(id)?.content == .newTab { group.close(id) }
      groups.show(.session(sessionID))
      groups.select(existing.id)
    } else {
      show(content, in: sessionID, replacing: id)
    }
  }
}

/// Each tab keeps its own selected PR, diff, and polling state.
struct PullRequestTabPage: PageAdapter {
  let session: ServerSession
  let sessionID: String
  let url: String?
  let commit: String?
  let opener: ExternalURLOpener
  let open: @MainActor (String?) -> Void
  let openCommit: @MainActor (String) -> Void
  var local = Local()

  final class Local {
    let panel = NativeValue<SessionPanelStore?>.local(nil)
    var openedCommit = false
  }

  private struct Selection: Hashable {
    let owner: ObjectIdentifier
    let sessionID: String
    let url: String?
    let commit: String?
  }

  var identity: AnyHashable {
    Selection(owner: ObjectIdentifier(session), sessionID: sessionID, url: url, commit: commit)
  }

  func render(in page: PageAdapterContent<Self>) {
    page.identify("pull-request-tab")
    page.load("panel", key: identity) {
      let next = local.panel.value ?? session.connection.makePanelStore(sessionID)
      if local.panel.value == nil { local.panel.value = next }
      if let url, next?.openPullRequest != url { await next?.showPullRequest(url) }
    }
    guard let panel = local.panel.value else {
      page.show(LoadingCaptionView(title: "Loading pull requests…"))
      return
    }
    if !local.openedCommit, panel.commitsSupported, let commit {
      local.openedCommit = true
      panel.showPullRequestCommit(commit)
    }
    page.show(
      PullRequestsPanel(
        state: PullRequestAdapter.state(panel), extras: extras(panel, in: page.context),
        open: { address in Task { _ = await opener.open(address) } },
        refresh: { Task { await panel.reloadPullRequests() } }, autoSelectSingle: false))
  }

  private func extras(_ panel: SessionPanelStore, in context: NativeViewContext)
    -> PullRequestPanelExtras
  {
    let canEdit = session.connection.conversation(sessionID)?.header?.readOnly == false
    var extras = PullRequestPanelSlots.extras(
      panel, canEdit: canEdit, openCommitInTab: openCommit, openStackMember: { open($0) },
      in: context)
    extras.actions.select = { open($0) }
    extras.actions.showList = { open(nil) }
    return extras
  }
}

extension PullRequestsPanel: PageContent {}
