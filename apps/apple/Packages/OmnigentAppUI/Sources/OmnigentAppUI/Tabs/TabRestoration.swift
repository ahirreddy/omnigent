import Foundation
import OSLog
import Observation
import OmnigentCoreFFI
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
public import OmnigentUIComponents

/// Persistence and cleanup shared by standalone pages and window-owned tab restoration.
enum TabRestoration {
  /// Saves each window's view, refreshing cached titles and browser states for edited groups.
  static func state(
    _ tabs: SessionTabGroups, session: ServerSession, browser: (any BrowserTabHosting)?
  ) throws -> TabWindowState {
    var groups: [String: TabGroupState] = [:]
    for (sessionID, group) in tabs.groups {
      groups[sessionID] = TabGroupState(
        snapshot: group.changedAt == nil
          ? group.snapshot : try snapshot(group, session: session, browser: browser),
        changedAt: group.changedAt)
    }
    return TabWindowState(page: tabs.page, groups: groups)
  }

  /// One session's tabs for another window that shows the session for the first time. A page
  /// whose state does not encode keeps its last saved state.
  static func groupState(
    _ sessionID: String, of tabs: SessionTabGroups, session: ServerSession,
    browser: (any BrowserTabHosting)?
  ) -> TabGroupState? {
    guard let group = tabs.groups[sessionID] else { return nil }
    do {
      return TabGroupState(
        snapshot: try snapshot(group, session: session, browser: browser),
        changedAt: group.changedAt)
    } catch {
      Logger(subsystem: "ai.omnigent.app", category: "tabs").error(
        "A session's pages did not encode: \(String(describing: error), privacy: .public)")
      return TabGroupState(snapshot: group.snapshot, changedAt: group.changedAt)
    }
  }

  /// A group's tabs to save, with fresh titles and browser states.
  static func snapshot(
    _ tabs: TabStore, session: ServerSession, browser: (any BrowserTabHosting)?
  ) throws -> TabWindowSnapshot {
    var snapshot = tabs.snapshot
    snapshot.tabs = try snapshot.tabs.map { tab in
      var tab = tab
      if case .remoteBrowser(_, let id) = tab.content, RemoteBrowserTabs.isChromeTab(id) {
        tab.title = "Remote Chrome"
        tab.browserState = nil
        return tab
      }
      if let title = TabAdapter.cachedTitle(tab, session: session, browser: browser) {
        tab.title = title
      }
      if case .browser(let id) = tab.content, let state = try browser?.snapshot(of: id) {
        tab.browserState = state
      }
      if case .remoteBrowser(let sessionID, let tabID) = tab.content,
        let store = session.remoteBrowsers?.existingStore(sessionID: sessionID, tabID: tabID)
      {
        tab.browserState = try RemoteBrowserTabRecord(
          url: store.lastURL, profile: store.profile
        ).encoded()
      }
      return tab
    }
    return snapshot
  }

  /// Closes the remote tab behind a closing remote browser tab, keeping its last URL so Reopen
  /// Closed Tab can offer to open it again.
  static func closeRemoteTab(
    _ tab: AppTab, in remoteBrowsers: RemoteBrowserTabs?, persistence: TabPersistence?,
    encode: (RemoteBrowserTabRecord) throws -> Data = { try $0.encoded() }
  ) -> AppTab {
    guard case .remoteBrowser(let sessionID, let tabID) = tab.content, let remoteBrowsers else {
      return tab
    }
    if RemoteBrowserTabs.isChromeTab(tabID) {
      remoteBrowsers.detach(sessionID: sessionID, tabID: tabID)
      return tab
    }
    var tab = tab
    if let store = remoteBrowsers.existingStore(sessionID: sessionID, tabID: tabID) {
      do {
        tab.browserState = try encode(
          RemoteBrowserTabRecord(url: store.lastURL, profile: store.profile))
      } catch {
        persistence?.reportIssue("A closed remote tab's address could not be kept: \(error)")
      }
    }
    Task {
      do {
        try await remoteBrowsers.close(sessionID: sessionID, tabID: tabID)
      } catch {
        persistence?.reportIssue("The remote browser tab could not be closed: \(error)")
      }
    }
    return tab
  }

  /// Closes a closing browser tab's page and keeps its final state for Reopen Closed Tab.
  static func closePage(
    of tab: AppTab, in browser: (any BrowserTabHosting)?, persistence: TabPersistence?
  ) -> AppTab {
    guard case .browser(let id) = tab.content, let browser else { return tab }
    var tab = tab
    do {
      if let state = try browser.close(id) { tab.browserState = state }
    } catch {
      // The page is closed either way; Reopen Closed Tab falls back to the last saved state.
      persistence?.reportIssue("A closed page's history could not be kept: \(error)")
    }
    return tab
  }
}

// MARK: - Restoration Binding

/// Restores one window's tabs when its authenticated account changes.
struct TabRestorationBinding {
  let session: ServerSession
  let context: TabWindowContext
  let restored: @MainActor (SidebarDestination?) -> Void

  struct Scope: Equatable {
    var server: String
    var viewerID: String
    var confirmedSingleUser: Bool
  }

  /// The connected server, or the one whose saved sessions show offline.
  var scope: Scope? { Self.scope(for: session) }

  static func scope(for session: ServerSession) -> Scope? {
    let connection = session.connection
    if let server = connection.connectedServer {
      return Scope(
        server: server.baseUrl, viewerID: server.userId,
        confirmedSingleUser: server.mode == .localSingleUser)
    }
    guard let server = connection.savedListServerURL, server == connection.shownServerURL,
      let viewer = connection.savedListViewerID
    else { return nil }
    return Scope(server: server, viewerID: viewer, confirmedSingleUser: false)
  }

  /// The lifetime of the workspace, independent of selection, layout and view replacement.
  func observe(navigation: WindowPageSelection? = nil) async {
    guard !Task.isCancelled else { return }
    async let activity: Void = observeActivity()
    var bound: Scope?
    let lifecycle = SessionTabsLifecycle(session: session)
    var known = SessionPresence()
    var live = session.openSessionIDs
    var previousMissing: Set<String> = []
    var previousPages: WindowPages?
    let changes = Observations {
      (
        scope, session.connection.showsSessions, lifecycle.presence,
        lifecycle.missingSessions, session.tabs.liveSessionIDs,
        navigation?.selection, session.tabs.page
      )
    }
    for await (_, _, latest, missing, _, _, _) in changes {
      guard !Task.isCancelled else { return }
      bind(&bound)
      if bound != nil { navigation?.reconcile(with: session.tabs, previous: &previousPages) }
      if latest != known { lifecycle.reconcile(latest, known: &known) }
      if missing != previousMissing {
        lifecycle.suspendMissing(missing)
        previousMissing = missing
      }
      // Reopen restored streams in this turn, before the next server event can arrive.
      let wanted = session.tabs.liveSessionIDs
      if live != wanted {
        live = wanted
        session.keepOpen(wanted)
      }
    }
    await activity
  }

  /// Keep status updates independent of the tab strip's visibility and rendering.
  private func observeActivity() async {
    let changes = Observations {
      session.tabs.current.map { store in
        (store, store.busyIDs(session: session, browser: context.browser))
      }
    }
    for await change in changes {
      guard !Task.isCancelled else { return }
      if let (store, busy) = change { store.noteBusy(busy) }
    }
  }

  func bind(_ bound: inout Scope?) {
    // Offline and then connected to the same server keeps its tabs.
    guard let scope else {
      if session.connection.showsSessions {
        unbind()
        bound = nil
      }
      return
    }
    guard scope != bound else { return }
    let server = scope.server
    let viewer = scope.viewerID
    let tabs = session.tabs
    let browser = context.browser
    let window = context.window
    let persistence = context.persistence
    let remoteBrowsers = session.remoteBrowsers
    let adopted = persistence?.adoptSingleUserHistory(
      server: server, viewerID: viewer, confirmed: scope.confirmedSingleUser)
    if let old = bound, old.server == server, old.viewerID == viewer {
      if adopted == true { tabs.restoreUntouchedGroups() }
      bound = scope
      return
    }
    if let old = tabs.savedTabAccount, old.server != server || old.viewer != viewer {
      unbind()
    }
    tabs.savedTabAccount = (server, viewer)
    tabs.willClose = { tab in
      TabRestoration.closeRemoteTab(
        TabRestoration.closePage(of: tab, in: browser, persistence: persistence),
        in: remoteBrowsers, persistence: persistence)
    }
    tabs.pageInUse = { [weak browser] id in browser?.isPageShown(id, outside: window) ?? false }
    browser?.attach(window: window, tabs: tabs)
    browser?.attachDesignRequests(window: window, outbox: session.designOutbox)
    bound = scope
    restored(persistence.flatMap { register($0, for: scope) })
  }

  private func unbind() {
    let tabs = session.tabs
    guard let old = tabs.savedTabAccount else { return }
    tabs.onChange = nil
    tabs.shareTabs = nil
    tabs.loadSaved = nil
    tabs.onUnavailable = nil
    tabs.onListed = nil
    tabs.onRemove = nil
    context.persistence?.unregister(
      window: context.window, server: old.server, keepRecord: true, viewerID: old.viewer)
    tabs.reset()
    tabs.savedTabAccount = nil
  }

  private func register(_ persistence: TabPersistence, for scope: Scope) -> SidebarDestination? {
    let server = scope.server
    let viewer = scope.viewerID
    let tabs = session.tabs
    let browser = context.browser
    let window = context.window
    let remoteBrowsers = session.remoteBrowsers
    let saved = persistence.claim(window: window, server: server, viewerID: viewer)
    let connection = session.connection
    if let connected = connection.connectedServer, connected.baseUrl == server,
      connected.userId == viewer,
      connection.sessionList.isLoaded, !connection.isShowingSavedList, !connection.isOffline
    {
      persistence.reconcileUnavailable(
        connection.sessionList.archivedByID, server: server,
        viewerID: viewer)
    }
    tabs.loadSaved = {
      persistence.savedTabs(session: $0, server: server, for: window, viewerID: viewer)
    }
    tabs.onUnavailable = {
      persistence.suspendSessions($0, window: window, server: server, viewerID: viewer)
    }
    tabs.onListed = { persistence.reconcileUnavailable($0, server: server, viewerID: viewer) }
    tabs.onRemove = { persistence.removeSessions($0, server: server, viewerID: viewer) }
    let session = session
    persistence.register(
      window: window, server: server, viewerID: viewer,
      snapshot: { try TabRestoration.state(tabs, session: session, browser: browser) },
      group: { sessionID in
        TabRestoration.groupState(sessionID, of: tabs, session: session, browser: browser)
      })
    let release: @MainActor (AppTab) -> Void = { [weak persistence] tab in
      if case .remoteBrowser(let sessionID, let tabID) = tab.content {
        remoteBrowsers?.detach(sessionID: sessionID, tabID: tabID)
      } else {
        _ = TabRestoration.closePage(of: tab, in: browser, persistence: persistence)
      }
    }
    persistence.connectTabs(
      tabs, window: window, server: server, viewerID: viewer, release: release)
    tabs.restoreUntouchedGroups()
    return saved
  }

}

extension ServerSession {
  /// Restores the saved tab page when navigation hasn't already selected a destination.
  public func restoreTabPage(
    _ saved: SidebarDestination?, current: SidebarDestination?, select: (SidebarDestination) -> Void
  ) {
    if current == nil, let saved { select(saved) }
    tabs.show(current ?? saved)
  }
}

// MARK: - Tab Adapter

/// Builds the strip's state from the window's tabs and the stores behind them: session titles
/// and attention from the session list, terminal names and activity from the terminal stores,
/// page titles and loading from the browser host.
enum TabAdapter {
  /// The strip's state.
  /// - Parameters:
  ///   - tabs: The window's tabs.
  ///   - session: The connection and its stores.
  ///   - browser: The browser host, if this build has one.
  ///   - issue: A save or restore problem.
  /// - Returns: The state.
  static func state(
    _ tabs: TabStore, session: ServerSession, browser: (any BrowserTabHosting)?, issue: String?
  ) -> TabsState {
    let sideChats = SideChatNumbers(tabs.tabs)
    let layout = tabs.currentLayout
    let paneNumbers = layout?.paneNumbers ?? [:]
    return TabsState(
      tabs: tabs.tabs.map {
        var entry = item($0, session: session, browser: browser, sideChats: sideChats)
        entry.pane = tabs.pane(of: $0.id)
        entry.paneNumber = paneNumbers[$0.id]
        entry.status = status(entry.status, isUnread: tabs.unread.contains($0.id))
        return entry
      },
      selectedID: tabs.selectedID,
      recentlyClosed: tabs.closed.reversed().map { item($0, session: session, browser: nil) },
      issue: issue, split: tabs.splitState, paneLayout: layout)
  }

  /// One tab.
  /// - Parameters:
  ///   - tab: The tab.
  ///   - session: The connection and its stores.
  ///   - browser: The browser host.
  ///   - sideChats: Side chat numbers in the open tab strip.
  /// - Returns: The strip's tab.
  static func item(
    _ tab: AppTab, session: ServerSession, browser: (any BrowserTabHosting)?,
    sideChats: SideChatNumbers? = nil
  ) -> TabItemState {
    var item = TabItemState(
      id: tab.id, kind: tab.content.kind, title: tab.title ?? "", isPinned: tab.isPinned)
    switch tab.content {
    case .newTab, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows, .usage,
      .project, .grid:
      item.title = tab.content.kind == .newTab ? "New Tab" : tab.content.kind.label.capitalized
      item.canDuplicate = false
    case .extensionPage(let extensionID, let route):
      let page = session.connection.extensions?.page(extensionID: extensionID, route: route)
      item.title = page?.1.title ?? tab.title ?? TabKind.extensionPage.label
      item.canDuplicate = false
    case .chat, .harness, .agentBrowser, .sideChat, .sideChatSession, .subagent:
      sessionItem(&item, tab: tab, session: session)
      if let title = sideChats?[tab.id] { item.title = title }
    case .terminal(let sessionID, let terminalID):
      let store = session.terminals(of: sessionID)
      let row = store?.terminals.rows.first { $0.terminal.id == terminalID }
      item.title =
        store?.controllers[terminalID]?.title ?? row?.terminal.displayLabel ?? tab.title
        ?? "Terminal"
      item.subtitle = session.connection.sessionList.sessionWithoutActivity(sessionID)?.title
      item.status = row.map(terminalStatus) ?? .none
      item.canDuplicate = false
    case .pullRequest, .remoteBrowser:
      resourceItem(&item, tab: tab, session: session)
    case .browser(let browserID):
      if let status = browser?.status(of: browserID) {
        item.title = pageTitle(status.title, url: status.url)
        item.link = status.url
        item.isPlayingAudio = status.isAudible
        item.favicon = status.favicon
        item.profileColor = status.profileColor
        item.agentControl = status.agentControl
        item.status = status.hasError ? .failed : (status.isLoading ? .loading : .none)
      } else {
        item.title = tab.title ?? "Browser"
      }
    }
    // A session's tabs follow its primary chat, which only leaves with the session.
    item.groupID = tab.content.sessionID
    item.leadsGroup = tab.content.isPrimaryChat
    if hasBrowserHandoff(tab, session: session) { item.agentControl = .needsYou }
    item.isClosable = !item.leadsGroup
    item.canMoveToNewWindow = tab.content.ownWindowSessionID != nil
    if item.leadsGroup { item.canDuplicate = false }
    return item
  }

  /// A remote browser tab: its page title and loading state from its live store.
  /// The badge of a remote tab: the user's control first, else what the agent's DevTools proxy
  /// reports through the host's control state.
  static func remoteAgentControl(_ control: RemoteBrowserControl?) -> TabAgentControl? {
    guard let control else { return nil }
    if control.handoff != nil { return .needsYou }
    if control.owner == .user { return .user }
    switch control.agent {
    case .active: return .active
    case .idle: return .idle
    case nil: return nil
    }
  }

  private static func remoteItem(
    _ item: inout TabItemState, tab: AppTab, session: ServerSession, sessionID: String,
    tabID: String
  ) {
    item.subtitle = session.connection.sessionList.sessionWithoutActivity(sessionID)?.title
    item.canDuplicate = false
    guard let store = session.remoteBrowsers?.existingStore(sessionID: sessionID, tabID: tabID)
    else {
      item.title =
        tab.title ?? (RemoteBrowserTabs.isChromeTab(tabID) ? "Remote Chrome" : "Remote Browser")
      return
    }
    let navigation = store.navigation
    let url = URL(string: navigation.url)
    item.title = pageTitle(navigation.title, url: url)
    item.link = url
    if store.isChrome {
      if navigation.title.isEmpty && url?.host == nil { item.title = "Remote Chrome" }
    } else {
      item.agentControl = Self.remoteAgentControl(store.snapshot.control)
    }
    if store.isEnded {
      item.status = .exited
    } else if case .failed = store.snapshot.connection {
      item.status = .failed
    } else if navigation.loading {
      item.status = .loading
    }
  }

  /// Chat or Terminal for a session's chat tab, where the window's tabs carry that switch and
  /// the session's agent has a terminal; `nil` shows no switch.
  private static func viewMode(of sessionID: String, in session: ServerSession) -> SessionViewMode?
  {
    guard SessionChromeState.isWindowHosted,
      let harness = session.terminals(of: sessionID)?.terminals.harness,
      harness != .notTerminalFirst
    else { return nil }
    return session.tabs.viewMode(sessionID)
  }

  /// Chat, agent terminal, agent browser and side chat tabs: titled from their session.
  private static func sessionItem(_ item: inout TabItemState, tab: AppTab, session: ServerSession) {
    let connection = session.connection
    let list = connection.sessionList
    guard let id = tab.content.sessionID else { return }
    let summary = list.sessionWithoutActivity(id)
    let attention = status(list.attention(of: id).state, known: summary != nil)
    switch tab.content {
    case .chat:
      item.title = summary?.title ?? tab.title ?? "Session"
      item.subtitle = summary.flatMap(context)
      item.status = attention
      item.isReadOnly = summary?.isReadOnly ?? false
      item.canRenameSession = summary?.canRename == true
      item.link = SidebarAdapter.webURL(server: connection.connectedServer, sessionID: id)
      item.viewMode = viewMode(of: id, in: session)
    case .harness:
      item.title = summary.map { "\($0.title) (agent)" } ?? tab.title ?? "Agent Terminal"
      item.subtitle = summary.flatMap(context)
      item.status = attention
      item.canDuplicate = false
    case .sideChat(_, let rowID):
      let activity = connection.openConversation(id)?.watchRow(rowID).row?.activity
      item.title =
        activity.map { SideChatTabContainer.detail("question", in: $0) ?? $0.summary }
        ?? tab.title ?? "Side Chat"
      item.subtitle = summary?.title
    case .sideChatSession(_, let childID):
      item.title = TabKind.sideChat.label
      item.subtitle = summary?.title
      item.canDuplicate = false
      let child = childID.flatMap(connection.openConversation)
      if child?.header?.settings?.closed == true {
        // A side chat that has ended reads as ended, not live.
        item.status = .exited
        item.isReadOnly = true
      } else if child?.isRunning == true {
        item.status = .running
      }
    case .subagent(_, let childID):
      // The name it was opened under (the agent list's), else its own session's title.
      item.title = subagentTitle(tab.title, childID: childID, connection: connection)
      item.subtitle = summary?.title
      item.canDuplicate = false
      if connection.openConversation(childID)?.isRunning == true { item.status = .running }
    default:
      item.title = "Agent Browser"
      item.subtitle = summary?.title
      item.isReadOnly = true
      item.canDuplicate = false
    }
  }

  /// A sub-agent tab's title, never the parent chat's: what it was opened as, else its session's
  /// title, else "Sub-agent" (the web's fallback).
  private static func subagentTitle(
    _ opened: String?, childID: String, connection: ConnectionStore
  ) -> String {
    let titles = [
      opened, connection.sessionList.sessionWithoutActivity(childID)?.title,
      connection.openConversation(childID)?.header?.title,
    ]
    return titles.lazy.compactMap(\.self).first { !$0.isEmpty } ?? "Sub-agent"
  }

  /// Reads a chat tab's status line for its tooltip, in the tab's own body: the shell building
  /// the strip's state then does not redraw for the session's header, decisions and sections.
  /// - Parameter session: The connection and its stores.
  /// - Returns: The reader.
  static func statusDetails(_ session: ServerSession) -> TabStatusDetails {
    TabStatusDetails(owner: session) { tabID in
      guard case .chat(let id) = session.tabs.tab(tabID)?.tab.content,
        let conversation = session.connection.openConversation(id)
      else { return nil }
      let summary = session.connection.sessionList.sessionWithoutActivity(id)
      return ConversationAdapter.statusLine(conversation, summary: summary).text
    }
  }

  /// The title worth saving for a tab, so a restored strip shows it before content loads.
  /// - Parameters:
  ///   - tab: The tab.
  ///   - session: The stores.
  ///   - browser: The browser host.
  /// - Returns: The title, or `nil` when there is nothing better than the kind's name.
  static func cachedTitle(
    _ tab: AppTab, session: ServerSession, browser: (any BrowserTabHosting)?
  ) -> String? {
    switch tab.content {
    case .grid: tab.title
    case .newTab, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows, .usage,
      .project,
      .agentBrowser:
      nil
    case .chat, .terminal, .harness, .sideChat, .sideChatSession, .subagent, .browser,
      .remoteBrowser, .pullRequest, .extensionPage:
      item(tab, session: session, browser: browser).title
    }
  }

  /// A page's title, else its host (without `www.`), else "Browser"; never blank.
  /// - Parameters:
  ///   - title: The page's reported title.
  ///   - url: The page's URL.
  /// - Returns: The title to show.
  static func pageTitle(_ title: String, url: URL?) -> String {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { return trimmed }
    guard var host = url?.host(percentEncoded: false), !host.isEmpty else { return "Browser" }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    return host
  }

  /// A session tab's context line: the agent's display name and the project folder, for
  /// example `Claude Code · omnigent`; never the raw agent id.
  static func context(_ summary: OmnigentCoreFFI.SessionSummary) -> String? {
    // The workspace belongs to the session's host. Building its label must not resolve a local URL.
    let folder = String(summary.workspace.split(separator: "/").last ?? "")
    let shown = [agentDisplayName(summary.agentName), folder].filter { !$0.isEmpty && $0 != "/" }
    return shown.isEmpty ? nil : shown.joined(separator: " \u{00B7} ")
  }

  /// A readable agent name: a known harness's label ("codex-native" is "Codex"), else the name
  /// with its separators as spaces ("tabs_fixture_agent" is "Tabs fixture agent").
  static func agentDisplayName(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let harness = HarnessAppearance(harness: trimmed)
    if harness.identifier != "fallback" { return harness.label }
    // A name that already reads as words keeps its own capitals.
    guard trimmed.contains(where: { $0 == "_" || $0 == "-" }), !trimmed.contains(" ") else {
      return trimmed
    }
    let words = trimmed.split(whereSeparator: { $0 == "_" || $0 == "-" }).joined(separator: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
  }

  /// A tab's status with the window's unread mark: it shows when nothing more urgent does.
  static func status(_ status: TabStatus, isUnread: Bool) -> TabStatus {
    guard isUnread else { return status }
    return switch status {
    case .none, .exited: .unread
    default: status
    }
  }

  static func status(_ state: OmnigentCoreFFI.AttentionState, known: Bool) -> TabStatus {
    guard known else { return .none }
    return switch OmnigentUIComponents.SessionAttentionState(state) {
    case .needsYou: .needsYou
    case .failed: .failed
    case .working: .running
    case .unread: .unread
    case .idle: .none
    }
  }

  static func terminalStatus(_ row: TerminalRow) -> TabStatus {
    switch row.status {
    case .active: .terminalActivity
    case .exited: .exited
    case .idle, .unknown: .none
    }
  }
}

extension TabAdapter {
  /// Whether this exact session tab has a pending human task.
  static func hasBrowserHandoff(_ tab: AppTab, session: ServerSession) -> Bool {
    let tabID: String
    let remote: Bool
    switch tab.content {
    case .browser: (tabID, remote) = (tab.id, false)
    case .remoteBrowser(_, let id): (tabID, remote) = (id, true)
    default: return false
    }
    guard let sessionID = session.tabs.tab(tab.id)?.sessionID else { return false }
    return session.connection.openConversation(sessionID)?.decisions.browserHandoff(
      remote: remote, tabID: tabID) != nil
  }
}

extension TabAdapter {
  private static func resourceItem(_ item: inout TabItemState, tab: AppTab, session: ServerSession)
  {
    switch tab.content {
    case .pullRequest(let sessionID, let url, let commit):
      if let url, let address = URL(string: url) {
        let title = "PR #" + address.lastPathComponent
        item.title = tab.title ?? (commit.map { title + " · " + $0.prefix(7) } ?? title)
        item.link = address
      } else {
        item.title = TabKind.pullRequest.label
      }
      item.subtitle = session.connection.sessionList.sessionWithoutActivity(sessionID)?.title
      item.canDuplicate = false
    case .remoteBrowser(let sessionID, let tabID):
      remoteItem(&item, tab: tab, session: session, sessionID: sessionID, tabID: tabID)
    default: break
    }
  }
}

extension TabStore {
  /// Tracks work without observing pane focus or building the whole strip.
  func busyIDs(session: ServerSession, browser: (any BrowserTabHosting)?) -> Set<String> {
    Set(
      tabs.lazy.filter {
        TabAdapter.item($0, session: session, browser: browser).status.isBusy
      }.map(\.id))
  }
}
