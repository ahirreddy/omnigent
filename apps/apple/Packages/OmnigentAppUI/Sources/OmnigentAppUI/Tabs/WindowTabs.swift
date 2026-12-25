import CoreGraphics
public import Foundation
public import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
public import OmnigentUIComponents
import OmnigentWorkspaceUI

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
  public init(
    window: UUID = UUID(), persistence: TabPersistence? = nil,
    browser: (any BrowserTabHosting)? = nil,
    reportCommands: (@MainActor (TabCommandActions?) -> Void)? = nil
  ) {
    (self.window, self.persistence, self.browser) = (window, persistence, browser)
    self.reportCommands = reportCommands
  }
}
struct WindowTabs {
  let session: ServerSession
  let context: TabWindowContext
  let showAll: VoidAction
  let fail: IDAction
  var supportsSplit = true
  var openInNewWindow: IDAction?
  var chooseNewTabSession: VoidAction?
  var preferences = UserDefaults.standard
  var groups: SessionTabGroups { session.tabs }
  var store: TabStore? { groups.current }
  var browser: BrowserHost? { context.browser }
  var strip: (state: TabsState, actions: TabActions)? { store.map { (state($0), actions($0)) } }
  func state(_ store: TabStore) -> TabsState {
    TabAdapter.state(
      store, session: session, browser: browser, issue: context.persistence?.issue?.description)
  }
  func actions(_ store: TabStore) -> TabActions {
    var actions = TabActions(
      select: { store.select($0) }, close: store.requestClose, newTab: { store.open(.newTab) },
      move: store.move, setPinned: store.setPinned, duplicate: { duplicate($0, in: store) },
      closeOthers: store.closeOthers, closeToRight: store.closeToRight)
    let closable = store.bulkClosableIDs
    actions.closeAll = store.closeAll
    actions.canCloseGroup = { keep in closable.contains { $0 != keep } }
    if !store.closed.isEmpty {
      actions.reopenClosed = { store.reopenClosed() }
      actions.reopenTab = { store.reopenClosed($0) }
    }
    if openInNewWindow != nil { actions.moveToNewWindow = { moveToNewWindow($0, from: store)?() } }
    let groups = groups
    actions.setViewMode = { tabID, mode in
      if let sessionID = store.tab(tabID)?.content.sessionID {
        groups.chrome(sessionID).mode = mode
      }
    }
    if supportsSplit {
      if store.tilingEnabled {
        (actions.focusedTabID, actions.splitPane) = (store.selectedID, store.splitPane)
        (actions.arrangePanes, actions.showTabInPane) = (store.arrangePanes, store.showTab)
        (actions.hidePane, actions.movePane) = (store.hidePane, store.movePane)
        actions.resizePane = store.resizePane
      } else {
        actions.toggleSplit = store.toggleSplit
      }
      (actions.showInPane, actions.focusPane) = (store.show, store.focus)
      actions.setSplitFraction = store.setSplitFraction
    }
    actions.newTabMenu = {
      NewTabOptions(state: newTabState, actions: newTabActions(replacing: nil))
    }
    return actions
  }
  var commands: TabCommandActions {
    let groups = groups
    guard let store, let sessionID = groups.currentSessionID else {
      var commands = TabCommandActions(
        newTab: chooseNewTabSession ?? { groups.show(.newSession) }, selectTab: { _ in },
        showAllTabs: nil, count: 0)
      addHistory(to: &commands, selected: nil)
      return commands
    }
    let selected = store.selected
    var commands = TabCommandActions(
      newTab: { store.open(.newTab) }, selectTab: { store.select(position: $0) },
      showAllTabs: showAll, count: store.tabs.count)
    if groups.currentGrid != nil, let chooseNewTabSession { commands.newTab = chooseNewTabSession }
    addHistory(to: &commands, selected: selected)
    if let selected {
      if store.canClose(selected.id) { commands.closeTab = { store.requestClose(selected.id) } }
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
      (commands.supportsSplit, commands.hasNumberedLayout) = (true, store.layout != nil)
      commands.isSplit = store.split != nil || store.layout != nil
      if store.tilingEnabled, let selected {
        commands.splitPane = { store.splitPane(selected.id, axis: $0) }
      }
      commands.toggleSplit = store.toggleSplit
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
    if !store.closed.isEmpty { commands.reopenClosedTab = { store.reopenClosed() } }
    if store.tabs.count > 1 {
      (commands.selectNextTab, commands.selectPreviousTab) = (
        { store.cycle(by: 1) }, { store.cycle(by: -1) }
      )
    }
    if browser != nil { commands.openBrowser = { openBrowser(in: sessionID) } }
    if let selected, Self.offersTerminal(selected.content) {
      commands.toggleTerminal = { toggleTerminal(sessionID) }
    }
    commands.newShell = asyncAction { await newTerminal(in: sessionID, named: nil, replacing: nil) }
    return commands
  }
  private func addHistory(to commands: inout TabCommandActions, selected: AppTab?) {
    if let page = selected?.content.browserID, let browser {
      if browser.canStep(page, by: -1) { commands.goBack = { browser.step(page, by: -1) } }
      if browser.canStep(page, by: 1) { commands.goForward = { browser.step(page, by: 1) } }
      return
    }
    if groups.history.canGoBack { commands.goBack = groups.goBack }
    if groups.history.canGoForward { commands.goForward = groups.goForward }
  }
  var newTabState: NewTabPageState {
    guard let current = groups.currentSessionID else { return NewTabPageState() }
    let terminals: NewTabTerminals =
      if case .names(let declared) = session.declaredTerminalNames(in: current) {
        .declared(declared)
      } else { .unknown }
    let chrome = session.chromeTabID(in: current) != nil
    let profiles = chrome ? [] : session.remoteBrowsers?.profiles[current] ?? []
    return NewTabPageState(
      sessionTitle: session.connection.sessionList.title(of: current),
      canOpenBrowser: browser != nil, terminals: terminals,
      remoteBrowserProfiles: Array(Set(profiles.map(\.name))).sorted {
        $0 == "default" || ($1 != "default" && $0 < $1)
      }, usesRemoteChrome: chrome, remoteBrowserIssue: session.remoteBrowserLaunchIssue(in: current)
    )
  }
  func newTabActions(replacing id: String?) -> NewTabPageActions {
    var actions = NewTabPageActions()
    guard let current = groups.currentSessionID else { return actions }
    let conversation = session.connection.openConversation(current)
    if session.usesTabbedWebWorkspace(in: preferences) {
      let openTab: (AppTabContent) -> VoidAction = { content in
        { self.openWorkspaceTab(content, in: current, replacing: id) }
      }
      if session.canBrowseFiles(in: current) {
        actions.openFiles = openTab(.workspaceFiles(sessionID: current))
        actions.openChanges = openTab(.workspaceChanges(sessionID: current))
        actions.openSearch = openTab(.workspaceSearch(sessionID: current))
      }
      actions.openAgents = openTab(.workspaceAgents(sessionID: current))
      actions.openTasks = openTab(.workspaceTasks(sessionID: current))
    }
    actions.openPullRequests = pullRequestLauncher(replacing: id)
    if let conversation, SessionToolsAdapter.offersSideChat(conversation) {
      actions.newSideChat = {
        let start = OmnigentCoreFFI.sideChatStart(
          harness: conversation.header?.settings?.harness, quote: nil)
        openPendingSideChat(current, draft: start.draft, sendNow: false, replacing: id)
      }
    }
    actions.newTerminal = asyncAction { await newTerminal(in: current, named: $0, replacing: id) }
    if let browser {
      actions.openBrowser = {
        let page = browser.makePage(url: session.connectedURL)
        show(.browser(browserID: page.id), in: current, replacing: id, browserState: page.state)
      }
    }
    if session.chromeTabID(in: current) != nil,
      session.remoteBrowserTarget(in: current, chrome: true)?.mode == .view
    {
      return actions
    }
    let launch: IDAction = { profile in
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
    case .offline: actions.recoverRemoteBrowser = session.reconnect
    case .missingConnector: break
    }
    return actions
  }
  @discardableResult func show(
    _ content: AppTabContent, in sessionID: String, replacing id: String?, browserState: Data? = nil
  ) -> AppTab? {
    let tab = groups.group(sessionID).open(content, replacing: id, browserState: browserState)
    groups.show(.session(sessionID))
    return tab
  }
  func openBrowser(url: URL? = nil, in sessionID: String, nestedSessionID: String? = nil) {
    guard let browser else { return }
    let page = browser.makePage(url: url ?? session.connectedURL)
    groups.group(sessionID).open(
      .browser(browserID: page.id), browserState: page.state, browserLinkSessionID: nestedSessionID)
    groups.show(.session(sessionID))
  }
  func open(_ content: AppTabContent, title: String? = nil) { groups.open(content, title: title) }
  static func offersTerminal(_ content: AppTabContent) -> Bool {
    if case .chat = content { true } else if case .terminal = content { true } else { false }
  }
  func toggleTerminal(_ sessionID: String) {
    if case .terminal = groups.group(sessionID).selected?.content {
      open(.chat(sessionID: sessionID))
      return
    }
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
  func newTerminal(
    in sessionID: String, named name: String?, replacing id: String?, shownIn ownerID: String? = nil
  ) async {
    session.open(sessionID)
    guard let terminals = session.terminals(of: sessionID)?.terminals else {
      fail("The session's terminals are not available.")
      return
    }
    await session.loadDeclaredTerminalNames([sessionID])
    let choices = session.declaredTerminalNames(in: sessionID).choices
    guard
      let chosen = name
        ?? PreferredTerminal.resolve(choices, preferred: PreferredTerminal.stored(in: preferences))
    else {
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
  private func duplicate(_ id: String, in store: TabStore) {
    guard let tab = store.tab(id) else { return }
    if case .browser(let pageID) = tab.content {
      guard let browser else { return }
      store.duplicate(id, browser: browser.makePage(url: browser.status(of: pageID)?.url))
    } else {
      store.duplicate(id)
    }
  }
  enum LinkSource {
    case conversation(String)
    case tab(String)
    func conversationID(in store: TabStore) -> String? {
      switch self {
      case .conversation(let id): id
      case .tab(let id): store.tab(id)?.content.conversationID ?? store.tab(id)?.content.sessionID
      }
    }
    func tabID(in store: TabStore) -> String? {
      switch self {
      case .conversation(let id): store.tabs.first { $0.content.conversationID == id }?.id
      case .tab(let id): store.tab(id)?.id
      }
    }
  }
  func linkOpener(
    _ fallback: ExternalURLOpener, inApp: Bool, from source: LinkSource? = nil, in sessionID: String
  ) -> ExternalURLOpener {
    fallback.preferringInApp(inApp && browser != nil) {
      openLinkBeside($0, from: source, in: sessionID)
    }
  }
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
  private static func webPageKey(_ url: URL) -> String? {
    guard ExternalURLOpener.opensInApp(url),
      var parts = URLComponents(url: url.standardized, resolvingAgainstBaseURL: true),
      let host = parts.host, !host.isEmpty
    else { return nil }
    (parts.scheme, parts.host) = (parts.scheme?.lowercased(), host.lowercased())
    if (parts.scheme == "http" && parts.port == 80)
      || (parts.scheme == "https" && parts.port == 443)
    {
      parts.port = nil
    }
    if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
    return parts.string
  }
  func routes(for sessionID: String, in ownerID: String? = nil, subagentsApart: Bool)
    -> ConversationTabRoutes
  {
    var routes = routes(
      for: sessionID, in: ownerID, childrenApart: subagentsApart ? openInNewWindow : nil)
    let choice = groups.viewChoice(sessionID)
    routes.applyDefaultView = {
      if choice.mode == nil {
        choice.mode = TranscriptViewDefault.stored() == .terminal ? .terminal : .chat
      }
    }
    return routes
  }
  func routes(for sessionID: String, in ownerID: String? = nil, childrenApart: IDAction? = nil)
    -> ConversationTabRoutes
  {
    let (groups, ownerID) = (groups, ownerID ?? sessionID)
    let openChildTab: IDAction = {
      openChild($0, from: sessionID, in: ownerID, apart: childrenApart)
    }
    var routes = ConversationTabRoutes(
      openHarness: { groups.setViewMode(.terminal, for: sessionID) },
      openTerminal: { open(.terminal(sessionID: sessionID, terminalID: $0), in: ownerID) },
      openSideChat: { open(.sideChat(sessionID: sessionID, rowID: $0), in: ownerID, title: $1) },
      openSession: { openSession($0, from: sessionID, in: ownerID, openChild: openChildTab) })
    let forks = session.forkedSideChats
    routes.openBrowserHandoff = { openHandoffTab(in: $0, tabID: $1, remote: $2) }
    routes.openPullRequest = { openPullRequest(in: sessionID, url: $0) }
    routes.openPullRequestCommit = { openPullRequest(in: sessionID, url: $0, commit: $1) }
    (routes.openChild, routes.viewChoice) = (openChildTab, groups.viewChoice(sessionID))
    routes.awaitForkedSideChat = {
      awaitForkedSideChat(of: sessionID, in: ownerID).map { wait in
        { @MainActor in forks.cancel(wait, of: sessionID) }
      }
    }
    routes.openNewSideChat = { openPendingSideChat(sessionID, draft: $0, sendNow: $1) }
    routes.newTerminal = asyncAction {
      await newTerminal(in: sessionID, named: $0, replacing: nil, shownIn: ownerID)
    }
    if SessionChromeState.isWindowHosted {
      routes.windowPanel = windowPanel(of: ownerID, isSessionChat: sessionID == ownerID)
    }
    if browser != nil {
      routes.openBrowser = {
        openBrowser(in: ownerID, nestedSessionID: sessionID == ownerID ? nil : sessionID)
      }
    }
    return routes
  }
  func openWorkspaceTab(
    _ content: AppTabContent, in sessionID: String, replacing id: String? = nil,
    beside: Bool = false
  ) {
    if id == nil, beside {
      groups.openWorkspaceBeside(content, in: sessionID, supportsSplit: supportsSplit)
    } else {
      show(content, in: sessionID, replacing: id)
    }
  }
  func windowPanel(of sessionID: String, isSessionChat: Bool) -> WindowPanelRoute {
    let (chrome, session, groups, supportsSplit) = (
      groups.chrome(sessionID), session, groups, supportsSplit
    )
    let showNative: @MainActor (InspectorTab) -> Void = { tab in
      session.workspace(of: sessionID)?.hideDocument()
      chrome.show(tab)
    }
    guard session.usesTabbedWebWorkspace(in: preferences) else {
      return WindowPanelRoute(chrome: chrome, isSessionChat: isSessionChat, show: showNative)
    }
    return WindowPanelRoute(
      chrome: chrome, isSessionChat: isSessionChat,
      show: { tab in
        let content: AppTabContent? =
          switch tab {
          case .files: .workspaceFiles(sessionID: sessionID)
          case .changes: .workspaceChanges(sessionID: sessionID)
          case .pullRequests: .pullRequest(sessionID: sessionID, url: nil)
          case .tasks: .workspaceTasks(sessionID: sessionID)
          case .agents: .workspaceAgents(sessionID: sessionID)
          case .search: .workspaceSearch(sessionID: sessionID)
          case .info: nil
          }
        if let content {
          groups.openWorkspaceBeside(content, in: sessionID, supportsSplit: supportsSplit)
        } else {
          showNative(tab)
        }
      },
      toggle: { groups.toggleWorkspacePane(in: sessionID, supportsSplit: supportsSplit) })
  }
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
  func openRemoteBrowserFromPicker(in sessionID: String) {
    groups.show(.session(sessionID))
    let actions = newTabActions(replacing: groups.group(sessionID).open(.newTab).id)
    if let open = actions.openRemoteBrowser {
      open(newTabState.remoteBrowserProfile)
    } else {
      actions.recoverRemoteBrowser?()
    }
  }
  func openRemoteBrowser(
    in sessionID: String, profile: String, url: String? = nil, replacing requestedID: String?,
    requiring content: AppTabContent? = nil,
    encode: (RemoteBrowserTabRecord) throws -> Data = { try $0.encoded() }
  ) async {
    guard let remote = session.remoteBrowsers else { return }
    let group = groups.group(sessionID)
    let original = requestedID.flatMap(group.tab)
    let (id, launch) = (original?.id, UUID())
    guard content == nil || original?.content == content,
      group.beginRemoteBrowserLaunch(launch, for: id)
    else { return }
    defer { group.finishRemoteBrowserLaunch(id, matching: launch) }
    func report(_ message: String) {
      if let pageID = content == .newTab ? id : nil {
        group.remoteBrowserLaunchErrors[pageID] = message
      } else {
        fail(message)
      }
    }
    let server = session.connection.connectedServer
    if content == .newTab, let issue = session.remoteBrowserLaunchIssue(in: sessionID) {
      let error: String? =
        if issue == .unconfirmed || issue == .serverDisabled || issue == .sandboxUnavailable {
          switch await session.refreshRemoteBrowserOffer() {
          case .available: session.remoteBrowserLaunchIssue(in: sessionID)?.detail
          case .disabled: RemoteBrowserLaunchIssue.serverDisabled.detail
          case .unknown: "Couldn’t check remote browser availability. Try Remote Browser again."
          }
        } else { issue.detail }
      guard session.connection.connectedServer == server,
        group.ownsRemoteBrowserLaunch(launch, replacing: original)
      else { return }
      if let error { return report(error) }
    }
    if let chromeID = session.chromeTabID(in: sessionID) {
      guard session.remoteBrowserTarget(in: sessionID, chrome: true)?.mode == .control else {
        return report("Only the session owner can open Chrome.")
      }
      group.open(
        .remoteBrowser(sessionID: sessionID, tabID: chromeID), replacing: id, browserState: nil)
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
        group.open(
          .remoteBrowser(sessionID: sessionID, tabID: opened.tab.id), replacing: id,
          browserState: try encode(opened.record))
        return
      } catch { report("The remote browser tab could not be saved: \(error)") }
    }
    do { try await remote.close(sessionID: sessionID, tabID: opened.tab.id) } catch {
      fail("The unused remote browser tab could not be closed: \(error)")
    }
  }
  func pullRequestLauncher(replacing id: String? = nil) -> VoidAction? {
    guard let current = groups.currentSessionID else { return nil }
    guard
      session.panel(of: current)?.usesHostPullRequests == true
        || (session.usesTabbedWebWorkspace(in: preferences) && session.canBrowseFiles(in: current))
    else { return nil }
    return { openPullRequest(in: current, url: nil, replacing: id) }
  }
  func openPullRequest(
    in sessionID: String, url: String?, commit: String? = nil, replacing id: String? = nil
  ) {
    let content = AppTabContent.pullRequest(sessionID: sessionID, url: url, commit: commit)
    if id == nil, supportsSplit, InterfacePreferences.useTabbedWorkspace(in: preferences) {
      groups.openWorkspaceBeside(content, in: sessionID, supportsSplit: true)
    } else {
      show(content, in: sessionID, replacing: id)
    }
  }
}
extension AppTabContent {
  var browserID: UUID? { if case .browser(let id) = self { id } else { nil } }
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
struct ConversationTabRoutes {
  var openHarness: VoidAction
  var openTerminal: IDAction
  var openSideChat: @MainActor (String, String?) -> Void
  var openNewSideChat: (@MainActor (String, Bool) -> Void)?
  var openSession: IDAction
  var openChild: IDAction?
  var awaitForkedSideChat: (@MainActor () -> ForkedSideChats.Withdraw?)?
  var newTerminal, openPullRequest: (@MainActor (String?) -> Void)?
  var openPullRequestCommit: (@MainActor (_ url: String, _ sha: String) -> Void)?
  var openBrowser: VoidAction?
  var openBrowserHandoff:
    (@MainActor (_ sessionID: String, _ tabID: String, _ remote: Bool) -> Void)?
  var applyDefaultView: VoidAction?
  var viewChoice: SessionViewChoice?
  var windowPanel: WindowPanelRoute?
}
struct WindowPanelRoute {
  let chrome: SessionChromeState
  let isSessionChat: Bool
  let show: @MainActor (InspectorTab) -> Void
  var toggle: VoidAction?
}
extension PullRequestsPanel: PageContent {}
extension TabOverviewPresentation: PageContent {}
struct PullRequestTabPage: PageAdapter {
  let session: ServerSession
  let sessionID: String
  let url, commit: String?
  let opener: ExternalURLOpener
  let open: @MainActor (String?) -> Void
  let openCommit: IDAction
  var local = Local()
  final class Local {
    let panel = NativeValue<PanelStore?>.local(nil)
    var openedCommit = false
  }
  var identity: AnyHashable {
    [ObjectIdentifier(session), sessionID, url, commit] as [AnyHashable]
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
    let canEdit = session.connection.conversation(sessionID)?.header?.readOnly == false
    var extras = PullRequestPanelSlots.extras(
      panel, canEdit: canEdit, openCommitInTab: openCommit, openStackMember: { open($0) },
      in: page.context)
    (extras.actions.select, extras.actions.showList) = ({ open($0) }, { open(nil) })
    page.show(
      PullRequestsPanel(
        state: PullRequestAdapter.state(panel), extras: extras, open: asyncAction(opener.open),
        refresh: asyncAction(panel.reloadPullRequests), autoSelectSingle: false))
  }
}
final class WindowTabEffects: NSObject {
  let anchor: NativeStack
  private let (overview, picker, presenter, relay) = (
    Slot(), Slot(), TabOverviewPresenter(), FocusedActionsRelay<TabCommandActions>()
  )
  private let (showingOverview, choosingSession) = (
    NativeValue.local(ProcessInfo.processInfo.arguments.contains("-OmnigentShowTabOverview")),
    NativeValue.local(false)
  )
  private let (commands, viewed, navigation, closing) = (Watch(), Watch(), Watch(), Watch())
  private var published: TabCommandActions?
  private var reportCommands: (@MainActor (TabCommandActions?) -> Void)?
  private var previousViewed: (sessionID: String?, focused: Bool)?
  private var previousPages: WindowPages?
  private var closeTarget: TabPageOwner?
  private var closeTask, restoration: Task<Void, Never>?
  private weak var owner: ServerSession?
  struct Actions {
    let restored: @MainActor (NavTarget?) -> Void
    let report: VoidAction
    let rename: IDAction
  }
  override init() {
    anchor = NativeStack(views: [overview, picker])
    super.init()
    presenter.open = { [weak self] in self?.showOverview() }
    observeMemoryWarning(self, action: #selector(memoryWarning))
  }
  deinit {
    closeTask?.cancel()
    restoration?.cancel()
    NotificationCenter.default.removeObserver(self)
  }
  func showOverview() { showingOverview.value = true }
  func chooseNewTabSession() { choosingSession.value = true }
  func newTabButton(in context: ViewContext) -> NativeView {
    let button = ContentAction("New Tab", symbol: "plus", iconOnly: true, in: context) {
      [weak self] in self?.chooseNewTabSession()
    }
    button.explain("New tab (Command-T)")
    return button.named("tab-new-without-session")
  }
  func update(
    tabs: WindowTabs, selection: NativeValue<NavTarget?>, focused: Bool, context: inout ViewContext,
    actions: Actions
  ) {
    if owner != nil, owner !== tabs.session { stop() }
    owner = tabs.session
    let owned = context.windowRestoresTabs
    if owned {
      navigation.cancel()
      restoration?.cancel()
      (previousPages, restoration) = (nil, nil)
    } else {
      navigation.bind(
        { WindowPages(selected: selection.value, shown: tabs.groups.page) },
        update: { [weak self] current in
          guard let self else { return }
          let prior = previousPages
          previousPages = current
          guard let prior, prior != current else { return }
          current.reconcile(from: prior, tabs: tabs.groups) { destination in
            selection.value = destination
            // A second tab change can arrive before the selection observer runs again.
            previousPages = WindowPages(selected: selection.value, shown: current.shown)
          }
          if current.shown == tabs.groups.page, current.shown != prior.shown { actions.report() }
        })
      if restoration == nil {
        let binding = TabRestorationBinding(
          session: tabs.session, context: tabs.context, restored: actions.restored)
        restoration = Task { await binding.observe() }
      }
    }
    viewed.observe { [weak self] in
      guard let self else { return }
      let current = (tabs.groups.viewedSessionID, focused)
      guard previousViewed.map({ $0 != current }) ?? true else { return }
      let shouldReport = owned || previousViewed != nil
      previousViewed = current
      if shouldReport { tabs.session.connection.setView(sessionID: current.0, focused: current.1) }
    }
    reportCommands = tabs.context.reportCommands
    commands.observe { [weak self] in
      guard let self else { return }
      let fresh = relay.publish(tabs.commands)
      if published?.menuSignature != fresh?.menuSignature {
        published = fresh
        reportCommands?(fresh)
      }
    }
    (context.tabCommands, context.tabOverviewPresenter) = (published, presenter)
    configureTabPreviewCapture(&context, previews: tabs.groups.previews)
    let values = context
    closing.observe { [weak self] in
      guard let self else { return }
      if let failure = tabs.groups.sideChatStopFailure {
        tabs.groups.sideChatStopFailure = nil
        tabs.fail(failure)
      }
      let target = tabs.store?.closingShell.map { TabPageOwner(tabs.store, "", $0) }
      guard target != closeTarget else { return }
      closeTask?.cancel()
      closeTarget = target
      guard target != nil, let group = tabs.store else { return }
      let (session, fail) = (tabs.session, tabs.fail)
      let prompt = ShellClosePrompt(
        pending: NativeValue(
          get: { session.tabs.current === group ? group.closingShell : nil },
          set: { group.closingShell = $0 }),
        targets: { id in
          group.requestedTabs(id).compactMap { tab -> ShellCloseTarget?? in
            guard case .terminal(let sessionID, let terminalID) = tab.content else { return nil }
            return session.terminals(of: sessionID).map {
              ShellCloseTarget(store: $0, terminalID: terminalID, name: tab.title)
            }
          }
        },
        close: { id in
          guard let current = session.tabs.current, current === group, current.closingShell == id
          else { return }
          for tab in current.requestedTabs(id) {
            guard let shell = current.closeShell(tab.id),
              let terminals = session.terminals(of: shell.sessionID)?.terminals
            else { continue }
            Task {
              await terminals.delete(shell.terminalID)
              if let error = terminals.lastError {
                fail("The shell could not be closed: \(error.message)")
              }
            }
          }
          current.closingShell = nil
        })
      closeTask = Task { await prompt.present(in: values) }
    }
    overview.mount(
      OverviewAdapter(tabs: tabs, isPresented: showingOverview, renameSession: actions.rename),
      in: values)
    picker.mount(SessionlessNewTab(tabs: tabs, isPresented: choosingSession), in: values)
  }
  func stop() {
    cancelAll(commands, closing, viewed, navigation)
    _ = relay.publish(nil)
    reportCommands?(nil)
    closeTask?.cancel()
    restoration?.cancel()
    if !showingOverview.value { owner?.tabs.previews.clear() }
    (published, reportCommands, closeTask, closeTarget) = (nil, nil, nil, nil)
    (previousViewed, previousPages, restoration, owner) = (nil, nil, nil, nil)
    (overview.content, picker.content) = (nil, nil)
    (showingOverview.value, choosingSession.value) = (false, false)
  }
  @objc private func memoryWarning() { owner?.tabs.previews.removePictures() }
  private struct OverviewAdapter: PageAdapter {
    let tabs: WindowTabs
    let isPresented: NativeValue<Bool>
    let renameSession: IDAction
    var identity: AnyHashable { ObjectIdentifier(tabs.groups) }
    func render(in page: PageAdapterContent<Self>) {
      let strip = isPresented.value ? tabs.strip : nil
      var actions = strip?.actions ?? TabActions()
      actions.renameSession = {
        isPresented.value = false
        renameSession($0)
      }
      page.show(
        TabOverviewPresentation(
          isPresented: isPresented, state: strip?.state ?? TabsState(), actions: actions))
    }
  }
}
extension SessionTabGroups {
  var viewedSessionID: String? {
    if currentGrid != nil { return currentSessionID }
    guard let tabs = current else { return nil }
    return tabs.visibleIDs.compactMap(tabs.tab).lazy.compactMap {
      if case .chat(let id) = $0.content { id } else { nil }
    }.first
  }
  func chrome(_ sessionID: String) -> SessionChromeState {
    if let chrome = chromes[sessionID] { return chrome }
    let chrome = SessionChromeState(viewChoice: viewChoice(sessionID)) { [weak self] in
      self?.revealChat(sessionID)
    }
    chromes[sessionID] = chrome
    return chrome
  }
  var shownPanel: NativeValue<Bool> {
    currentSessionID.map { chrome($0).panelIsShown } ?? .constant(false)
  }
  /// Opens or focuses `content` in the trailing split pane beside chat (or as a tab when unsplit).
  func openWorkspaceBeside(_ content: AppTabContent, in sessionID: String, supportsSplit: Bool) {
    let store = group(sessionID)
    if let existing = store.tabs.first(where: { $0.content == content }) {
      if supportsSplit, store.split == nil, store.layout == nil, !existing.content.isPrimaryChat {
        if store.tilingEnabled, let anchor = store.selectedID, anchor != existing.id {
          store.movePane(existing.id, beside: anchor, edge: .right)
        } else {
          store.show(existing.id, in: .trailing)
        }
      } else {
        store.select(existing.id)
      }
      show(.session(sessionID))
      return
    }
    let tab = store.open(content, placement: .endOfStrip, select: !supportsSplit)
    if supportsSplit {
      if store.tilingEnabled, let anchor = store.layout?.keys.last {
        store.showTab(tab.id, inPane: anchor)
      } else if store.tilingEnabled, store.split == nil, let anchor = store.selectedID {
        store.movePane(tab.id, beside: anchor, edge: .right)
      } else {
        store.show(tab.id, in: .trailing)
      }
    }
    show(.session(sessionID))
  }
  /// Whether the trailing split pane is currently showing an open New Tab launcher.
  func isWorkspaceLauncherShown(in sessionID: String) -> Bool {
    guard let store = groups[sessionID] else { return false }
    if let layout = store.layout { return layout.keys.last.flatMap(store.tab)?.content == .newTab }
    guard store.split != nil else { return false }
    return store.activeID(.trailing).flatMap(store.tab)?.content == .newTab
  }
  /// Opens a new tab with the launcher of all options in the trailing split pane,
  /// or dismisses it when the trailing split pane is already showing an empty launcher.
  func toggleWorkspacePane(in sessionID: String, supportsSplit: Bool) {
    let store = group(sessionID)
    guard supportsSplit else {
      if let selected = store.selected, selected.content == .newTab {
        store.close(selected.id)
      } else {
        store.open(.newTab)
      }
      show(.session(sessionID))
      return
    }
    if let trailingID = store.layout?.keys.last {
      if store.tab(trailingID)?.content == .newTab {
        store.close(trailingID)
      } else {
        let tab = store.open(.newTab, placement: .endOfStrip, select: false)
        store.showTab(tab.id, inPane: trailingID)
      }
      show(.session(sessionID))
      return
    }
    if store.split != nil {
      if let trailingID = store.activeID(.trailing), store.tab(trailingID)?.content == .newTab {
        store.close(trailingID)
      } else {
        let tab = store.open(.newTab, placement: .endOfStrip, select: false)
        store.select(tab.id)
      }
      show(.session(sessionID))
      return
    }
    if store.tilingEnabled, let anchor = store.selectedID {
      if store.tab(anchor)?.content == .newTab,
        let chat = store.tabs.first(where: \.content.isPrimaryChat)
      {
        store.select(chat.id)
        store.movePane(anchor, beside: chat.id, edge: .right)
      } else {
        store.splitPane(anchor, axis: .columns)
      }
    } else if let selected = store.selected, selected.content == .newTab {
      store.show(selected.id, in: .trailing)
    } else {
      let tab = store.open(.newTab, placement: .endOfStrip, select: false)
      store.show(tab.id, in: .trailing)
    }
    show(.session(sessionID))
  }
  func revealChat(_ sessionID: String) {
    if currentGrid?.sessions.contains(sessionID) == true {
      focusGridCell(sessionID)
      return
    }
    let chat = AppTabContent.chat(sessionID: sessionID)
    if groups[sessionID]?.shownTabs.contains(where: { $0.content == chat }) != true {
      showChat(sessionID)
    }
  }
}
@Observable final class SessionChromeState {
  static let isWindowHosted = AppPlatform.isMac
  let panel: ConversationPanelRoute
  let views = WorkspacePanelViews()
  let panelIsShown: NativeValue<Bool>
  let panelWidth: NativeValue<CGFloat?>
  let panelChoice: NativeValue<WorkspacePanelDefault?>
  var linkedFileSessionID: String?
  var inspectorTab = DefaultWorkspaceTab.stored().inspectorTab
  let forkFlow = ForkFlow()
  let failures = ConversationFailures()
  var export: TranscriptExport?
  var shareStore: ShareStore?
  @ObservationIgnored var hasReadPullRequests = false
  private let viewChoice: SessionViewChoice
  private let revealChat: VoidAction
  init(viewChoice: SessionViewChoice, revealChat: @escaping VoidAction) {
    (self.viewChoice, self.revealChat) = (viewChoice, revealChat)
    let panel = ConversationPanelRoute()
    panel.startsShown(WorkspacePanelDefault.stored().showsPanel(isSheet: false))
    self.panel = panel
    (panelIsShown, panelWidth) = (.bind(panel, \.isShown), .bind(panel, \.preferredWidth))
    panelChoice = .bind(panel, \.choice)
  }
  var mode: SessionViewMode {
    get { viewChoice.mode ?? .chat }
    set {
      if viewChoice.mode != newValue { viewChoice.mode = newValue }
      revealChat()
    }
  }
  func show(_ tab: InspectorTab) {
    if inspectorTab != tab { inspectorTab = tab }
    panel.isShown = true
  }
}
extension NativeViewContext {
  /// Set by a window that owns tab restoration for its whole lifetime.
  public var windowRestoresTabs: Bool {
    get { self[WindowRestorationKey.self] }
    set { self[WindowRestorationKey.self] = newValue }
  }
  private enum WindowRestorationKey: NativeContextKey { static let defaultValue = false }
}
/// The host's selection survives a change of server or replacement of the content view.
@Observable public final class WindowPageSelection {
  /// The destination chosen by the sidebar, a command or a deep link.
  public var selection: SidebarDestination?
  func reconcile(with tabs: SessionTabGroups, previous: inout WindowPages?) {
    let current = WindowPages(selected: selection, shown: tabs.page)
    if let previous, previous != current {
      current.reconcile(from: previous, tabs: tabs) { selection = $0 }
    }
    previous = WindowPages(selected: selection, shown: tabs.page)
  }
}
struct WindowPages: Equatable {
  let selected, shown: NavTarget?
  func reconcile(from previous: Self, tabs: SessionTabGroups, select: (NavTarget?) -> Void) {
    guard selected != shown else { return }
    // Explicit navigation wins over a tab change in the same turn.
    if selected != previous.selected { tabs.show(selected) } else { select(shown) }
  }
}
/// Tracks tab restoration and live sessions for the lifetime of one window or scene.
public final class WindowTabRestoration {
  /// Shared by the native window and any hosted controls.
  public let navigation = WindowPageSelection()
  private weak var session: ServerSession?
  private var task: Task<Void, Never>?
  /// Creates a window's restoration owner.
  public init() {}
  deinit { task?.cancel() }
  /// Starts observing a session once, independently of connected content mounting or focus.
  public func start(session: ServerSession, context: TabWindowContext) {
    guard self.session !== session else { return }
    stop()
    self.session = session
    let navigation = navigation
    let binding = TabRestorationBinding(session: session, context: context) { saved in
      session.restoreTabPage(saved, current: navigation.selection) { navigation.selection = $0 }
    }
    task = Task { await binding.observe(navigation: navigation) }
  }
  /// Stops before the window releases its persisted page and browser registrations.
  public func stop() {
    task?.cancel()
    (task, session) = (nil, nil)
  }
}
struct ShellCloseTarget {
  let store: TerminalStore
  let terminalID: String
  let name: String?
  var lastInput: ContinuousClock.Instant? {
    (store.controllers[terminalID]?.connection as? CoreTerminalConnection)?.lastInput
  }
}
struct ShellClosePrompt {
  let pending: NativeValue<String?>
  let targets: @MainActor (String) -> [ShellCloseTarget?]
  let close: IDAction
  func present(in context: ViewContext) async {
    guard let id = pending.value, !Task.isCancelled else { return }
    let (targets, started) = (targets(id), ContinuousClock.now)
    var finished = false
    let reader = Task {
      let tasks = targets.map { target in
        Task {
          if let target {
            await target.store.terminals.shellActivity(target.terminalID)
          } else {
            ShellActivity.unknown
          }
        }
      }
      var readings: [ShellActivity] = []
      await withTaskCancellationHandler {
        for task in tasks { readings.append(await task.value) }
      } onCancel: {
        for task in tasks { task.cancel() }
      }
      guard !Task.isCancelled, pending.value == id else { return }
      finished = true
      let fresh =
        started.duration(to: .now) < .milliseconds(500)
        && targets.allSatisfy { $0?.lastInput.map { $0 < started } ?? true }
      let idle =
        !readings.isEmpty && readings.allSatisfy { if case .idle = $0 { true } else { false } }
      if fresh && idle {
        close(id)
      } else {
        confirm(id, message: Self.message(targets, readings: fresh ? readings : []), in: context)
      }
    }
    await withTaskCancellationHandler {
      guard (try? await Task.sleep(for: .milliseconds(500))) != nil, !finished, !reader.isCancelled,
        pending.value == id
      else { return }
      reader.cancel()
      confirm(id, message: Self.message(targets, readings: []), in: context)
    } onCancel: {
      reader.cancel()
    }
  }
  private func confirm(_ id: String, message: String, in context: ViewContext) {
    let asked = context.confirm(
      "Close shell?", message: message, accept: "Close Shell", destructive: true,
      onCancel: { if pending.value == id { pending.value = nil } },
      action: { if pending.value == id { close(id) } })
    if !asked, pending.value == id { pending.value = nil }
  }
  static func message(_ targets: [ShellCloseTarget?], readings: [ShellActivity]) -> String {
    targets.count == 1
      ? message(targets.first.flatMap { $0 }?.name, activity: readings.first ?? .unknown)
      : "This terminates \(targets.count) shells and ends any processes running in them."
  }
  static func message(_ name: String?, activity: ShellActivity) -> String {
    let shell = name ?? "the shell"
    if case .busy(let command, let jobs) = activity {
      let background = jobs.flatMap { $0 == 0 ? nil : "\($0) background job\($0 == 1 ? "" : "s")" }
      let processes = [command, background].compactMap(\.self).joined(separator: " and ")
      if !processes.isEmpty { return "Closing \(shell) will stop \(processes)." }
    }
    return "This terminates \(shell) and ends any process running in it. This can’t be undone."
  }
}
