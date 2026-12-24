import Foundation
import OSLog
import Observation
import OmnigentCoreFFI
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
public import OmnigentUIComponents

enum TabRestoration {
  static func state(
    _ tabs: SessionTabGroups, session: ServerSession, browser: (any BrowserTabHosting)?
  ) throws -> TabWindowState {
    let groups = try tabs.groups.mapValues { group in
      TabGroupState(
        snapshot: group.changedAt == nil
          ? group.snapshot : try snapshot(group, session: session, browser: browser),
        changedAt: group.changedAt)
    }
    return TabWindowState(page: tabs.page, groups: groups)
  }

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
      } else if case .remoteBrowser(let sessionID, let tabID) = tab.content,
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
      do { try await remoteBrowsers.close(sessionID: sessionID, tabID: tabID) } catch {
        persistence?.reportIssue("The remote browser tab could not be closed: \(error)")
      }
    }
    return tab
  }

  static func closePage(
    of tab: AppTab, in browser: (any BrowserTabHosting)?, persistence: TabPersistence?
  ) -> AppTab {
    guard case .browser(let id) = tab.content, let browser else { return tab }
    var tab = tab
    do {
      if let state = try browser.close(id) { tab.browserState = state }
    } catch {
      persistence?.reportIssue("A closed page's history could not be kept: \(error)")
    }
    return tab
  }
}

// MARK: - Restoration Binding

struct TabRestorationBinding {
  let session: ServerSession
  let context: TabWindowContext
  let restored: @MainActor (SidebarDestination?) -> Void

  struct Scope: Equatable {
    var server: String
    var viewerID: String
    var confirmedSingleUser: Bool
  }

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
      let wanted = session.tabs.liveSessionIDs
      if live != wanted {
        live = wanted
        session.keepOpen(wanted)
      }
    }
    await activity
  }

  private func observeActivity() async {
    let changes = Observations {
      session.tabs.current.map { ($0, $0.busyIDs(session: session, browser: context.browser)) }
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
    let (server, viewer) = (scope.server, scope.viewerID)
    let (tabs, browser, window, persistence, remoteBrowsers) = (
      session.tabs, context.browser, context.window, context.persistence, session.remoteBrowsers
    )
    let adopted = persistence?.adoptSingleUserHistory(
      server: server, viewerID: viewer, confirmed: scope.confirmedSingleUser)
    if let old = bound, old.server == server, old.viewerID == viewer {
      if adopted == true { tabs.restoreUntouchedGroups() }
      bound = scope
      return
    }
    if let old = tabs.savedTabAccount, old.server != server || old.viewer != viewer { unbind() }
    tabs.savedTabAccount = (server, viewer)
    tabs.willClose = { tab in
      TabRestoration.closeRemoteTab(
        TabRestoration.closePage(of: tab, in: browser, persistence: persistence),
        in: remoteBrowsers, persistence: persistence)
    }
    tabs.pageInUse = { [weak browser] in browser?.isPageShown($0, outside: window) ?? false }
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
    let (server, viewer) = (scope.server, scope.viewerID)
    let (tabs, browser, window, remoteBrowsers, connection) = (
      session.tabs, context.browser, context.window, session.remoteBrowsers, session.connection
    )
    let saved = persistence.claim(window: window, server: server, viewerID: viewer)
    if let connected = connection.connectedServer, connected.baseUrl == server,
      connected.userId == viewer, connection.sessionList.isLoaded, !connection.isShowingSavedList,
      !connection.isOffline
    {
      persistence.reconcileUnavailable(
        connection.sessionList.archivedByID, server: server, viewerID: viewer)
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
      group: { TabRestoration.groupState($0, of: tabs, session: session, browser: browser) })
    persistence.connectTabs(tabs, window: window, server: server, viewerID: viewer) {
      [weak persistence] tab in
      if case .remoteBrowser(let sessionID, let tabID) = tab.content {
        remoteBrowsers?.detach(sessionID: sessionID, tabID: tabID)
      } else {
        _ = TabRestoration.closePage(of: tab, in: browser, persistence: persistence)
      }
    }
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

enum TabAdapter {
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
      item.subtitle = session.connection.sessionList.title(of: sessionID)
      item.status = row.map(terminalStatus) ?? .none
      item.canDuplicate = false
    case .pullRequest(let sessionID, let url, let commit):
      if let url, let address = URL(string: url) {
        let title = "PR #" + address.lastPathComponent
        item.title = tab.title ?? (commit.map { title + " · " + $0.prefix(7) } ?? title)
        item.link = address
      } else {
        item.title = TabKind.pullRequest.label
      }
      item.subtitle = session.connection.sessionList.title(of: sessionID)
      item.canDuplicate = false
    case .remoteBrowser(let sessionID, let tabID):
      remoteItem(&item, tab: tab, session: session, sessionID: sessionID, tabID: tabID)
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
    item.groupID = tab.content.sessionID
    item.leadsGroup = tab.content.isPrimaryChat
    if hasBrowserHandoff(tab, session: session) { item.agentControl = .needsYou }
    item.isClosable = !item.leadsGroup
    item.canMoveToNewWindow = tab.content.ownWindowSessionID != nil
    if item.leadsGroup { item.canDuplicate = false }
    return item
  }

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
    item.subtitle = session.connection.sessionList.title(of: sessionID)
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

  private static func viewMode(of sessionID: String, in session: ServerSession) -> SessionViewMode?
  {
    guard SessionChromeState.isWindowHosted,
      let harness = session.terminals(of: sessionID)?.terminals.harness,
      harness != .notTerminalFirst
    else { return nil }
    return session.tabs.viewMode(sessionID)
  }

  private static func sessionItem(_ item: inout TabItemState, tab: AppTab, session: ServerSession) {
    let (connection, list) = (session.connection, session.connection.sessionList)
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
        item.status = .exited
        item.isReadOnly = true
      } else if child?.isRunning == true {
        item.status = .running
      }
    case .subagent(_, let childID):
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

  private static func subagentTitle(
    _ opened: String?, childID: String, connection: ConnectionStore
  ) -> String {
    [
      opened, connection.sessionList.title(of: childID),
      connection.openConversation(childID)?.header?.title,
    ].lazy.compactMap(\.self).first { !$0.isEmpty } ?? "Sub-agent"
  }

  static func statusDetails(_ session: ServerSession) -> TabStatusDetails {
    TabStatusDetails(owner: session) { tabID in
      guard case .chat(let id) = session.tabs.tab(tabID)?.tab.content,
        let conversation = session.connection.openConversation(id)
      else { return nil }
      return ConversationAdapter.statusLine(
        conversation, summary: session.connection.sessionList.sessionWithoutActivity(id)
      ).text
    }
  }

  static func cachedTitle(
    _ tab: AppTab, session: ServerSession, browser: (any BrowserTabHosting)?
  ) -> String? {
    switch tab.content {
    case .grid: tab.title
    case .chat, .terminal, .harness, .sideChat, .sideChatSession, .subagent, .browser,
      .remoteBrowser, .pullRequest, .extensionPage:
      item(tab, session: session, browser: browser).title
    default: nil
    }
  }

  static func pageTitle(_ title: String, url: URL?) -> String {
    let trimmed = title.trimmedText
    if !trimmed.isEmpty { return trimmed }
    guard var host = url?.host(percentEncoded: false), !host.isEmpty else { return "Browser" }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    return host
  }

  static func context(_ summary: OmnigentCoreFFI.SessionSummary) -> String? {
    let folder = String(summary.workspace.split(separator: "/").last ?? "")
    let shown = [agentDisplayName(summary.agentName), folder].filter { !$0.isEmpty && $0 != "/" }
    return shown.isEmpty ? nil : shown.joined(separator: " \u{00B7} ")
  }

  static func agentDisplayName(_ raw: String) -> String {
    let trimmed = raw.trimmedText
    guard !trimmed.isEmpty else { return "" }
    let harness = HarnessAppearance(harness: trimmed)
    if harness.identifier != "fallback" { return harness.label }
    guard trimmed.contains(where: { $0 == "_" || $0 == "-" }), !trimmed.contains(" ") else {
      return trimmed
    }
    let words = trimmed.split(whereSeparator: { $0 == "_" || $0 == "-" }).joined(separator: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
  }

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

  static func hasBrowserHandoff(_ tab: AppTab, session: ServerSession) -> Bool {
    let (tabID, remote): (String, Bool) =
      switch tab.content {
      case .browser: (tab.id, false)
      case .remoteBrowser(_, let id): (id, true)
      default: ("", false)
      }
    guard !tabID.isEmpty, let sessionID = session.tabs.tab(tab.id)?.sessionID else { return false }
    return session.connection.openConversation(sessionID)?.decisions.browserHandoff(
      remote: remote, tabID: tabID) != nil
  }
}

extension TabStore {
  func busyIDs(session: ServerSession, browser: (any BrowserTabHosting)?) -> Set<String> {
    Set(
      tabs.lazy.filter {
        TabAdapter.item($0, session: session, browser: browser).status.isBusy
      }.map(\.id))
  }
}
