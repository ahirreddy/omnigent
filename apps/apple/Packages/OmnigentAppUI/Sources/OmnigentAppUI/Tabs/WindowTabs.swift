public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentTerminalStores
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
    self.window = window
    self.persistence = persistence
    self.browser = browser
    self.reportCommands = reportCommands
  }
}

struct WindowTabs {
  let session: ServerSession
  let context: TabWindowContext
  let showAll: @MainActor () -> Void
  let fail: @MainActor (String) -> Void
  var supportsSplit = true
  var openInNewWindow: (@MainActor (String) -> Void)?
  var chooseNewTabSession: (@MainActor () -> Void)?
  var preferences = UserDefaults.standard

  var groups: SessionTabGroups { session.tabs }
  var store: TabStore? { groups.current }
  var browser: (any BrowserTabHosting)? { context.browser }

  var strip: (state: TabsState, actions: TabActions)? {
    store.map { (state($0), actions($0)) }
  }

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
        actions.focusedTabID = store.selectedID
        actions.splitPane = store.splitPane
        actions.arrangePanes = store.arrangePanes
        actions.showTabInPane = store.showTab
        actions.hidePane = store.hidePane
        actions.movePane = store.movePane
        actions.resizePane = store.resizePane
      } else {
        actions.toggleSplit = store.toggleSplit
      }
      actions.showInPane = store.show
      actions.focusPane = store.focus
      actions.setSplitFraction = store.setSplitFraction
    }
    actions.newTabMenu = {
      NewTabOptions(state: newTabState, actions: newTabActions(replacing: nil))
    }
    return actions
  }

  private static func profileNames(_ names: [String]) -> [String] {
    Array(Set(names)).sorted { $0 == "default" || ($1 != "default" && $0 < $1) }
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
      commands.supportsSplit = true
      commands.isSplit = store.split != nil || store.layout != nil
      commands.hasNumberedLayout = store.layout != nil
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
      commands.selectNextTab = store.selectNext
      commands.selectPreviousTab = store.selectPrevious
    }
    if browser != nil { commands.openBrowser = { openBrowser(in: sessionID) } }
    if let selected, Self.offersTerminal(selected.content) {
      commands.toggleTerminal = { toggleTerminal(sessionID) }
    }
    commands.newShell = { Task { await newTerminal(in: sessionID, named: nil, replacing: nil) } }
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
      switch session.declaredTerminalNames(in: current) {
      case .unknown: .unknown
      case .names(let declared): .declared(declared)
      }
    let chrome = session.chromeTabID(in: current) != nil
    let profiles = chrome ? [] : session.remoteBrowsers?.profiles[current] ?? []
    return NewTabPageState(
      sessionTitle: session.connection.sessionList.title(of: current),
      canOpenBrowser: browser != nil, terminals: terminals,
      remoteBrowserProfiles: Self.profileNames(profiles.map(\.name)), usesRemoteChrome: chrome,
      remoteBrowserIssue: session.remoteBrowserLaunchIssue(in: current))
  }

  func newTabActions(replacing id: String?) -> NewTabPageActions {
    var actions = NewTabPageActions()
    guard let current = groups.currentSessionID else { return actions }
    actions.openPullRequests = pullRequestLauncher(replacing: id)
    if let conversation = session.connection.openConversation(current),
      SessionToolsAdapter.offersSideChat(conversation)
    {
      actions.newSideChat = {
        let start = OmnigentCoreFFI.sideChatStart(
          harness: conversation.header?.settings?.harness, quote: nil)
        openPendingSideChat(current, draft: start.draft, sendNow: false, replacing: id)
      }
    }
    actions.newTerminal = { name in
      Task { await newTerminal(in: current, named: name, replacing: id) }
    }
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
    case .offline: actions.recoverRemoteBrowser = session.reconnect
    case .missingConnector: break
    }
    return actions
  }

  @discardableResult
  func show(
    _ content: AppTabContent, in sessionID: String, replacing id: String?,
    browserState: Data? = nil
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
    switch content {
    case .chat, .terminal: true
    default: false
    }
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

  // MARK: Links, Routes & Remote Browser

  enum LinkSource {
    case conversation(String)
    case tab(String)

    func conversationID(in store: TabStore) -> String? {
      switch self {
      case .conversation(let id): id
      case .tab(let id):
        store.tab(id)?.content.conversationID ?? store.tab(id)?.content.sessionID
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
    routes.openBrowserHandoff = { openHandoffTab(in: $0, tabID: $1, remote: $2) }
    routes.openPullRequest = { openPullRequest(in: sessionID, url: $0) }
    routes.openPullRequestCommit = { openPullRequest(in: sessionID, url: $0, commit: $1) }
    routes.openChild = openChildTab
    let forks = session.forkedSideChats
    routes.awaitForkedSideChat = {
      guard let wait = awaitForkedSideChat(of: sessionID, in: ownerID) else { return nil }
      return { forks.cancel(wait, of: sessionID) }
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

  func windowPanel(of sessionID: String, isSessionChat: Bool) -> WindowPanelRoute {
    let (chrome, session) = (groups.chrome(sessionID), session)
    return WindowPanelRoute(chrome: chrome, isSessionChat: isSessionChat) { tab in
      session.workspace(of: sessionID)?.hideDocument()
      chrome.show(tab)
    }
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
    let id = original?.id
    let launch = UUID()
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
      guard session.remoteBrowserTarget(in: sessionID, chrome: true)?.mode == .control else {
        report("Only the session owner can open Chrome.")
        return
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
      } catch {
        report("The remote browser tab could not be saved: \(error)")
      }
    }
    do { try await remote.close(sessionID: sessionID, tabID: opened.tab.id) } catch {
      fail("The unused remote browser tab could not be closed: \(error)")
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

  func pullRequestLauncher(replacing id: String? = nil) -> (@MainActor () -> Void)? {
    guard let current = groups.currentSessionID,
      session.panel(of: current)?.usesHostPullRequests == true
    else { return nil }
    return { openPullRequest(in: current, url: nil, replacing: id) }
  }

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

// MARK: - Conversation Tab Routes & Pull Request Tab Page

struct ConversationTabRoutes {
  var openHarness: @MainActor () -> Void
  var openTerminal: @MainActor (String) -> Void
  var openSideChat: @MainActor (String, String?) -> Void
  var openNewSideChat: (@MainActor (String, Bool) -> Void)?
  var openSession: @MainActor (String) -> Void
  var openChild: (@MainActor (String) -> Void)?
  var awaitForkedSideChat: (@MainActor () -> ForkedSideChats.Withdraw?)?
  var newTerminal: (@MainActor (String?) -> Void)?
  var openPullRequest: (@MainActor (String?) -> Void)?
  var openPullRequestCommit: (@MainActor (_ url: String, _ sha: String) -> Void)?
  var openBrowser: (@MainActor () -> Void)?
  var openBrowserHandoff:
    (@MainActor (_ sessionID: String, _ tabID: String, _ remote: Bool) -> Void)?
  var applyDefaultView: (@MainActor () -> Void)?
  var viewChoice: SessionViewChoice?
  var windowPanel: WindowPanelRoute?
}

struct WindowPanelRoute {
  let chrome: SessionChromeState
  let isSessionChat: Bool
  let show: @MainActor (InspectorTab) -> Void
}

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
