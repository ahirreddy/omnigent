public import Foundation
import OSLog
import Observation
public import OmnigentCoreFFI
import OmnigentPlatform
public import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
public import OmnigentUIComponents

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
  private func observeActivity() async {
    for await change in Observations({
      session.tabs.current.map { ($0, $0.busyIDs(session: session, browser: context.browser)) }
    }) {
      guard !Task.isCancelled else { return }
      if let (store, busy) = change { store.noteBusy(busy) }
    }
  }
  func observe(navigation: WindowPageSelection? = nil) async {
    guard !Task.isCancelled else { return }
    async let activity: Void = observeActivity()
    var bound: Scope?
    let lifecycle = SessionTabsLifecycle(session: session)
    var (known, live, previousMissing) = (SessionPresence(), session.openSessionIDs, Set<String>())
    var previousPages: WindowPages?
    for await (_, _, latest, missing, _, _, _) in Observations({
      (
        scope, session.connection.showsSessions, lifecycle.presence, lifecycle.missingSessions,
        session.tabs.liveSessionIDs, navigation?.selection, session.tabs.page
      )
    }) {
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
  func bind(_ bound: inout Scope?) {
    guard let scope else {
      if session.connection.showsSessions {
        unbind()
        bound = nil
      }
      return
    }
    guard scope != bound else { return }
    let (server, viewer) = (scope.server, scope.viewerID)
    let (tabs, browser, window) = (session.tabs, context.browser, context.window)
    let (persistence, remoteBrowsers) = (context.persistence, session.remoteBrowsers)
    let adopted = persistence?.adoptSingleUserHistory(
      server: server, viewerID: viewer, confirmed: scope.confirmedSingleUser)
    if let old = bound, old.server == server, old.viewerID == viewer {
      if adopted == true { tabs.restoreUntouchedGroups() }
      bound = scope
      return
    }
    if let old = tabs.savedTabAccount, old.server != server || old.viewer != viewer { unbind() }
    tabs.savedTabAccount = (server, viewer)
    tabs.willClose = {
      Self.closeRemoteTab(
        Self.closePage(of: $0, in: browser, persistence: persistence), in: remoteBrowsers,
        persistence: persistence)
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
    (tabs.onChange, tabs.shareTabs, tabs.loadSaved) = (nil, nil, nil)
    (tabs.onUnavailable, tabs.onListed, tabs.onRemove) = (nil, nil, nil)
    context.persistence?.unregister(
      window: context.window, server: old.server, keepRecord: true, viewerID: old.viewer)
    tabs.reset()
    tabs.savedTabAccount = nil
  }
  private func register(_ persistence: TabPersistence, for scope: Scope) -> SidebarDestination? {
    let (server, viewer) = (scope.server, scope.viewerID)
    let (tabs, browser, window) = (session.tabs, context.browser, context.window)
    let (remoteBrowsers, connection) = (session.remoteBrowsers, session.connection)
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
      snapshot: {
        TabWindowState(
          page: tabs.page,
          groups: try tabs.groups.mapValues {
            TabGroupState(
              snapshot: $0.changedAt == nil
                ? $0.snapshot : try Self.snapshot($0, session: session, browser: browser),
              changedAt: $0.changedAt)
          })
      },
      group: { id in
        guard let group = tabs.groups[id] else { return nil }
        do {
          return TabGroupState(
            snapshot: try Self.snapshot(group, session: session, browser: browser),
            changedAt: group.changedAt)
        } catch {
          Logger(subsystem: "ai.omnigent.app", category: "tabs").error(
            "A session's pages did not encode: \(String(describing: error), privacy: .public)")
          return TabGroupState(snapshot: group.snapshot, changedAt: group.changedAt)
        }
      })
    persistence.connectTabs(tabs, window: window, server: server, viewerID: viewer) {
      [weak persistence] tab in
      if case .remoteBrowser(let sessionID, let tabID) = tab.content {
        remoteBrowsers?.detach(sessionID: sessionID, tabID: tabID)
      } else {
        _ = Self.closePage(of: tab, in: browser, persistence: persistence)
      }
    }
    tabs.restoreUntouchedGroups()
    return saved
  }
  private static func snapshot(
    _ tabs: TabStore, session: ServerSession, browser: (any BrowserTabHosting)?
  ) throws -> TabWindowSnapshot {
    var snapshot = tabs.snapshot
    snapshot.tabs = try snapshot.tabs.map { tab in
      var tab = tab
      if case .remoteBrowser(_, let id) = tab.content, RemoteBrowserTabs.isChromeTab(id) {
        (tab.title, tab.browserState) = ("Remote Chrome", nil)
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
        tab.browserState = try RemoteBrowserTabRecord(url: store.lastURL, profile: store.profile)
          .encoded()
      }
      return tab
    }
    return snapshot
  }
  private static func closeRemoteTab(
    _ tab: AppTab, in remoteBrowsers: RemoteBrowserTabs?, persistence: TabPersistence?
  ) -> AppTab {
    guard case .remoteBrowser(let sessionID, let tabID) = tab.content, let remoteBrowsers
    else { return tab }
    if RemoteBrowserTabs.isChromeTab(tabID) {
      remoteBrowsers.detach(sessionID: sessionID, tabID: tabID)
      return tab
    }
    var tab = tab
    if let store = remoteBrowsers.existingStore(sessionID: sessionID, tabID: tabID) {
      do {
        tab.browserState = try RemoteBrowserTabRecord(url: store.lastURL, profile: store.profile)
          .encoded()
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
  private static func closePage(
    of tab: AppTab, in browser: (any BrowserTabHosting)?, persistence: TabPersistence?
  ) -> AppTab {
    guard case .browser(let id) = tab.content, let browser else { return tab }
    var tab = tab
    do { if let state = try browser.close(id) { tab.browserState = state } } catch {
      persistence?.reportIssue("A closed page's history could not be kept: \(error)")
    }
    return tab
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
enum TabAdapter {
  static func state(
    _ tabs: TabStore, session: ServerSession, browser: (any BrowserTabHosting)?, issue: String?
  ) -> TabsState {
    let (sideChats, layout) = (SideChatNumbers(tabs.tabs), tabs.currentLayout)
    let paneNumbers = layout?.paneNumbers ?? [:]
    return TabsState(
      tabs: tabs.tabs.map {
        var entry = item($0, session: session, browser: browser, sideChats: sideChats)
        (entry.pane, entry.paneNumber, entry.status) = (
          tabs.pane(of: $0.id), paneNumbers[$0.id],
          status(entry.status, isUnread: tabs.unread.contains($0.id))
        )
        return entry
      }, selectedID: tabs.selectedID,
      recentlyClosed: tabs.closed.reversed().map { item($0, session: session, browser: nil) },
      issue: issue, split: tabs.splitState, paneLayout: layout)
  }
  static func item(
    _ tab: AppTab, session: ServerSession, browser: (any BrowserTabHosting)?,
    sideChats: SideChatNumbers? = nil
  ) -> TabItemState {
    var item = TabItemState(
      id: tab.id, kind: tab.content.kind, title: tab.title ?? "", isPinned: tab.isPinned)
    populateItem(&item, tab: tab, session: session, browser: browser, sideChats: sideChats)
    (item.groupID, item.leadsGroup, item.canMoveToNewWindow) = (
      tab.content.sessionID, tab.content.isPrimaryChat, tab.content.ownWindowSessionID != nil
    )
    if hasBrowserHandoff(tab, session: session) { item.agentControl = .needsYou }
    item.isClosable = !item.leadsGroup
    if item.leadsGroup { item.canDuplicate = false }
    return item
  }
  private static func populateItem(
    _ item: inout TabItemState, tab: AppTab, session: ServerSession,
    browser: (any BrowserTabHosting)?, sideChats: SideChatNumbers?
  ) {
    switch tab.content {
    case .newTab, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows, .usage,
      .project, .grid:
      (item.title, item.canDuplicate) = (
        tab.content.kind == .newTab ? "New Tab" : tab.content.kind.label.capitalized, false
      )
    case .extensionPage(let extensionID, let route):
      let page = session.connection.extensions?.page(extensionID: extensionID, route: route)
      (item.title, item.canDuplicate) = (
        page?.1.title ?? tab.title ?? TabKind.extensionPage.label, false
      )
    case .chat, .harness, .agentBrowser, .sideChat, .sideChatSession, .subagent:
      sessionItem(&item, tab: tab, session: session)
      if let title = sideChats?[tab.id] { item.title = title }
    case .terminal(let sessionID, let terminalID):
      let store = session.terminals(of: sessionID)
      let row = store?.terminals.rows.first { $0.terminal.id == terminalID }
      (item.title, item.subtitle, item.status, item.canDuplicate) = (
        store?.controllers[terminalID]?.title ?? row?.terminal.displayLabel ?? tab.title
          ?? "Terminal", session.connection.sessionList.title(of: sessionID),
        row.map(terminalStatus) ?? .none, false
      )
    case .pullRequest(let sessionID, let url, let commit):
      pullRequestItem(
        &item, tab: tab, session: session, sessionID: sessionID, url: url, commit: commit)
    case .remoteBrowser(let sessionID, let tabID):
      remoteItem(&item, tab: tab, session: session, sessionID: sessionID, tabID: tabID)
    case .browser(let browserID):
      browserItem(&item, tab: tab, browser: browser, browserID: browserID)
    }
  }
  private static func pullRequestItem(
    _ item: inout TabItemState, tab: AppTab, session: ServerSession, sessionID: String,
    url: String?, commit: String?
  ) {
    if let url, let address = URL(string: url) {
      let title = "PR #" + address.lastPathComponent
      (item.title, item.link) = (
        tab.title ?? (commit.map { title + " · " + $0.prefix(7) } ?? title), address
      )
    } else {
      item.title = TabKind.pullRequest.label
    }
    (item.subtitle, item.canDuplicate) = (
      session.connection.sessionList.title(of: sessionID), false
    )
  }
  private static func browserItem(
    _ item: inout TabItemState, tab: AppTab, browser: (any BrowserTabHosting)?, browserID: UUID
  ) {
    guard let status = browser?.status(of: browserID) else {
      item.title = tab.title ?? "Browser"
      return
    }
    (item.title, item.link, item.isPlayingAudio, item.favicon, item.profileColor) = (
      pageTitle(status.title, url: status.url), status.url, status.isAudible, status.favicon,
      status.profileColor
    )
    (item.agentControl, item.status) = (
      status.agentControl, status.hasError ? .failed : (status.isLoading ? .loading : .none)
    )
  }
  static func remoteAgentControl(_ control: RemoteBrowserControl?) -> TabAgentControl? {
    guard let control else { return nil }
    if control.handoff != nil { return .needsYou }
    if control.owner == .user { return .user }
    return switch control.agent {
    case .active: .active
    case .idle: .idle
    case nil: nil
    }
  }
  private static func remoteItem(
    _ item: inout TabItemState, tab: AppTab, session: ServerSession, sessionID: String,
    tabID: String
  ) {
    (item.subtitle, item.canDuplicate) = (
      session.connection.sessionList.title(of: sessionID), false
    )
    guard let store = session.remoteBrowsers?.existingStore(sessionID: sessionID, tabID: tabID)
    else {
      item.title =
        tab.title ?? (RemoteBrowserTabs.isChromeTab(tabID) ? "Remote Chrome" : "Remote Browser")
      return
    }
    let navigation = store.navigation
    let url = URL(string: navigation.url)
    (item.title, item.link) = (pageTitle(navigation.title, url: url), url)
    if store.isChrome {
      if navigation.title.isEmpty && url?.host == nil { item.title = "Remote Chrome" }
    } else {
      item.agentControl = remoteAgentControl(store.snapshot.control)
    }
    item.status =
      if store.isEnded { .exited } else if case .failed = store.snapshot.connection {
        .failed
      } else if navigation.loading { .loading } else { .none }
  }
  private static func sessionItem(_ item: inout TabItemState, tab: AppTab, session: ServerSession) {
    let (connection, list) = (session.connection, session.connection.sessionList)
    guard let id = tab.content.sessionID else { return }
    let summary = list.sessionWithoutActivity(id)
    let attention = status(list.attention(of: id).state, known: summary != nil)
    switch tab.content {
    case .chat:
      (item.title, item.subtitle, item.status) = (
        summary?.title ?? tab.title ?? "Session", summary.flatMap(context), attention
      )
      (item.isReadOnly, item.canRenameSession, item.link) = (
        summary?.isReadOnly ?? false, summary?.canRename == true,
        SidebarAdapter.webURL(server: connection.connectedServer, sessionID: id)
      )
      if SessionChromeState.isWindowHosted,
        let harness = session.terminals(of: id)?.terminals.harness, harness != .notTerminalFirst
      {
        item.viewMode = session.tabs.viewMode(id)
      }
    case .harness:
      (item.title, item.subtitle, item.status, item.canDuplicate) = (
        summary.map { "\($0.title) (agent)" } ?? tab.title ?? "Agent Terminal",
        summary.flatMap(context), attention, false
      )
    case .sideChat(_, let rowID):
      let activity = connection.openConversation(id)?.watchRow(rowID).row?.activity
      (item.title, item.subtitle) = (
        activity.map { SideChatTabContainer.detail("question", in: $0) ?? $0.summary } ?? tab.title
          ?? "Side Chat", summary?.title
      )
    case .sideChatSession(_, let childID):
      (item.title, item.subtitle, item.canDuplicate) = (
        TabKind.sideChat.label, summary?.title, false
      )
      let child = childID.flatMap(connection.openConversation)
      if child?.header?.settings?.closed == true {
        (item.status, item.isReadOnly) = (.exited, true)
      } else if child?.isRunning == true {
        item.status = .running
      }
    case .subagent(_, let childID):
      (item.title, item.subtitle, item.canDuplicate) = (
        [tab.title, list.title(of: childID), connection.openConversation(childID)?.header?.title]
          .lazy.compactMap(\.self).first { !$0.isEmpty } ?? "Sub-agent", summary?.title, false
      )
      if connection.openConversation(childID)?.isRunning == true { item.status = .running }
    default:
      (item.title, item.subtitle, item.isReadOnly, item.canDuplicate) = (
        "Agent Browser", summary?.title, true, false
      )
    }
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
  static func cachedTitle(_ tab: AppTab, session: ServerSession, browser: (any BrowserTabHosting)?)
    -> String?
  {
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
    guard trimmed.contains(where: { $0 == "_" || $0 == "-" }), !trimmed.contains(" ")
    else { return trimmed }
    let words = trimmed.split(whereSeparator: { $0 == "_" || $0 == "-" }).joined(separator: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
  }
  static func status(_ status: TabStatus, isUnread: Bool) -> TabStatus {
    isUnread && (status == .none || status == .exited) ? .unread : status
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
struct TabPageOwner: Hashable {
  let owner: ObjectIdentifier?
  let sessionID: String
  let pageID: String
  init(_ owner: AnyObject?, _ sessionID: String, _ pageID: String) {
    (self.owner, self.sessionID, self.pageID) = (
      owner.map(ObjectIdentifier.init), sessionID, pageID
    )
  }
}
struct TerminalTabView: PageAdapter {
  let session: ServerSession
  let sessionID: String
  let terminalID: String
  let showChat: @MainActor () -> Void
  var opener: TerminalLinkOpener?
  var local = MountedTerminal()
  var identity: AnyHashable { TabPageOwner(session, sessionID, terminalID) }
  final class MountedTerminal {
    var view: SessionTerminalView?
    var attempt: Attempt?
    private let body = NativeSlot(content: nil)
    private let actions = NativeSlot(content: nil)
    private lazy var column: NativeStack = {
      let stack = NativeStack(views: [actions])
      stack.append(body, share: 1)
      return stack
    }()
    func chatButton(in context: NativeViewContext, showChat: @escaping @MainActor () -> Void)
      -> NativeView
    {
      let back = ContentAction(
        "Show Chat", symbol: TabKind.chat.systemImage, in: context, action: showChat)
      back.explain("Show this session's chat")
      return back.named("terminal-tab-chat")
    }
    func present(
      _ content: NativeView, showChat: @escaping @MainActor () -> Void,
      in page: PageAdapterContent<TerminalTabView>
    ) {
      guard !AppPlatform.isMac else {
        page.show(content)
        return
      }
      if page.context.isActiveTabPane {
        let line = NativeStack(.horizontal, spacing: 8, insets: .init(horizontal: 12, vertical: 6))
        line.appendSpace()
        line.append(chatButton(in: page.context, showChat: showChat))
        actions.content = line
      } else {
        actions.content = nil
      }
      body.content = content
      page.show(column)
    }
  }
  struct Attempt: Equatable {
    let store: ObjectIdentifier
    let permission: Int64?
    let hostID: String?
  }
  private var store: TerminalStore? { session.terminals(of: sessionID) }
  private var row: TerminalRow? { store?.terminals.rows.first { $0.terminal.id == terminalID } }
  func render(in page: PageAdapterContent<Self>) {
    let context = page.context
    page.identify("terminal-tab")
    if page.isVisible {
      if let store {
        page.load("terminals", key: ObjectIdentifier(store)) { store.terminals.refresh() }
      }
      attach()
      if context.isActiveTabPane {
        context.sessionTitle?(
          row?.terminal.displayLabel ?? "Terminal",
          session.connection.sessionList.title(of: sessionID) ?? "")
      }
    }
    if let view = local.view {
      (view.openTerminalURL, view.isEnabled) = (opener, context.isEnabled)
      local.present(view, showChat: showChat, in: page)
      view.updateFocus(isShown: page.isVisible, isActive: context.isActiveTabPane)
    } else {
      let actions =
        !AppPlatform.isMac && context.isActiveTabPane
        ? [local.chatButton(in: context, showChat: showChat)] : []
      if let error = store?.lastError {
        page.unavailable(
          "Terminal Unavailable", symbol: "exclamationmark.triangle",
          message: String(describing: error), actions: actions)
      } else if store?.terminals.rows.isEmpty == false, row == nil {
        page.unavailable(
          "Terminal Closed", symbol: "terminal",
          message: "This terminal is no longer running in the session.", actions: actions)
      } else {
        local.present(
          LoadingCaptionView(title: "Attaching the terminal\u{2026}"), showChat: showChat, in: page)
      }
    }
  }
  func stop() { local.view?.updateFocus(isShown: false, isActive: false) }
  private func attach() {
    guard local.view == nil, let store,
      let header = session.connection.openConversation(sessionID)?.header
    else { return }
    let attempt = Attempt(
      store: ObjectIdentifier(store), permission: header.permissionLevel,
      hostID: header.settings?.hostId)
    guard local.attempt != attempt else { return }
    local.attempt = attempt
    if let controller = store.controller(
      for: terminalID, permissionLevel: attempt.permission, hostID: attempt.hostID)
    {
      local.view = SessionTerminalView(controller: controller, opener: opener)
    }
  }
}
struct SideChatTabContainer: PageAdapter {
  let session: ServerSession
  let sessionID: String
  let rowID: String
  let showChat: @MainActor () -> Void
  var identity: AnyHashable { TabPageOwner(session, sessionID, rowID) }
  func render(in page: PageAdapterContent<Self>) {
    let (panel, viewState) = (session.panel(of: sessionID), state)
    page.show(
      SideChatTabView(state: viewState, openConversation: showChat),
      in: page.context.setting(\.chatPullRequestScope, PullRequestAdapter.chatReferences(panel)))
    if case .loaded(_, let answer) = viewState.phase, answer?.contains("#") == true {
      page.load("references", key: viewState.phase) { await panel?.loadChatReferenceInfo() }
    }
  }
  private var state: SideChatTabState {
    let title = session.connection.sessionList.title(of: sessionID) ?? "the conversation"
    guard let conversation = session.connection.openConversation(sessionID) else {
      return SideChatTabState(phase: .loading, sessionTitle: title)
    }
    // The watched row alone: reading `rows` would re-render this tab for every streamed delta.
    guard let activity = conversation.watchRow(rowID).row?.activity else {
      return SideChatTabState(
        phase: conversation.header == nil ? .loading : .unavailable, sessionTitle: title)
    }
    return SideChatTabState(
      phase: .loaded(
        question: Self.detail("question", in: activity) ?? activity.summary,
        answer: Self.detail("answer", in: activity)), sessionTitle: title)
  }
  static func detail(_ id: String, in activity: OmnigentCoreFFI.Activity) -> String? {
    activity.details.first { $0.id == id }?.text
  }
}
final class MountedBrowser {
  private(set) var view: NativeView?
  private var context: NativeViewContext?
  func show(in context: NativeViewContext, host: any BrowserTabHosting, make: () -> NativeView?) {
    self.context = context
    if let view { host.update(view, in: context) } else { view = make() }
  }
  func hide(host: (any BrowserTabHosting)?) {
    guard let view, var context else { return }
    (context.isTabContentHidden, context.isActiveTabPane) = (true, false)
    host?.update(view, in: context)
    self.context = nil
  }
}
struct BrowserTabContainer: PageAdapter {
  let host: (any BrowserTabHosting)?
  let tab: AppTab
  let browserID: UUID
  let navigation: BrowserTabNavigation
  let changed: @MainActor () -> Void
  var identity: AnyHashable { TabPageOwner(host, "", browserID.uuidString) }
  var local = MountedBrowser()
  func render(in page: PageAdapterContent<Self>) {
    guard let host else {
      page.unavailable(
        "Browser Unavailable", symbol: "globe", message: "This build of the app has no browser.")
      return
    }
    if page.isVisible {
      local.show(in: page.context, host: host) {
        host.content(
          for: browserID, restoring: tab.browserState, navigation: navigation, in: page.context,
          onChange: changed)
      }
    }
    if let view = local.view { page.show(view) }
  }
  func stop() { local.hide(host: host) }
}
struct AgentBrowserTabContainer: PageAdapter {
  let host: (any BrowserTabHosting)?
  let sessionID: String
  let showChat: @MainActor () -> Void
  var identity: AnyHashable { TabPageOwner(host, sessionID, "agent") }
  var local = MountedBrowser()
  func render(in page: PageAdapterContent<Self>) {
    if page.isVisible, let host {
      local.show(in: page.context, host: host) {
        host.agentContent(for: sessionID, in: page.context)
      }
    }
    if let view = local.view {
      page.show(view)
    } else {
      page.unavailable(
        "No Agent Browser", symbol: TabKind.agentBrowser.systemImage,
        message: "Pages the agent opens for this session appear here while it browses.",
        actions: [ContentAction("Show Chat", in: page.context, action: showChat)])
    }
  }
  func stop() { local.hide(host: host) }
}
private let remoteBrowserLogger = Logger(subsystem: "ai.omnigent.remote-browser", category: "tabs")
/// Which remote browser connector this build uses, and whether the new-tab menus offer remote tabs.
public enum RemoteBrowserAvailability {
  /// The user default that offers remote browser tabs whatever the server says.
  public static let enabledDefault = "OmnigentRemoteBrowser"
  /// The user default that turns on the fixture host.
  public static let fixtureDefault = "OmnigentRemoteBrowserFixture"
  /// The connector for a connection: the fixture host when its default is on, else the core's.
  public static func connector(
    core: ClientCore?, sandbox: (any SandboxChromeTransport)? = nil,
    defaults: UserDefaults = .standard
  ) -> (any RemoteBrowserConnecting)? {
    if defaults.bool(forKey: fixtureDefault) { return FixtureRemoteBrowser.shared }
    return core.map { CoreRemoteBrowserConnector(core: $0, sandbox: sandbox) }
  }
  /// Whether a development default offers remote tabs without asking the server.
  public static func forced(defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: enabledDefault) || defaults.bool(forKey: fixtureDefault)
  }
}
enum RemoteBrowserOffer { case available, disabled, unknown }
extension ServerSession {
  func loadRemoteBrowserProfiles(_ sessionID: String?) async {
    _ = await refreshRemoteBrowserOffer()
    guard !Task.isCancelled, let sessionID, remoteBrowsers?.backend == .hostedTab,
      remoteBrowserLaunchIssue == nil
    else { return }
    await remoteBrowsers?.loadProfiles(sessionID: sessionID)
  }
  func refreshRemoteBrowserOffer() async -> RemoteBrowserOffer {
    guard let remoteBrowsers else { return .disabled }
    if remoteBrowsersForced { return remoteBrowsers.offered ? .available : .disabled }
    guard let core = connection.core, let server = connection.connectedServer else {
      return .unknown
    }
    let generation = connection.signedInGeneration
    func isCurrent() -> Bool {
      !Task.isCancelled && connection.connectedServer == server
        && connection.signedInGeneration == generation
    }
    do {
      let backend = try await core.remoteBrowserBackend()
      guard isCurrent() else { return .unknown }
      let hosts: Set<String> =
        if backend == nil, let sandboxChromeProvider {
          Set(try await core.sandboxChromeHostIds(provider: sandboxChromeProvider))
        } else { [] }
      guard isCurrent() else { return .unknown }
      (sandboxChromeHosts, remoteBrowserOfferAccount) = (hosts, server.accountId)
      (remoteBrowsers.backend, remoteBrowserUnavailable) = (backend, backend == nil)
      return backend == nil && hosts.isEmpty ? .disabled : .available
    } catch {
      remoteBrowserLogger.error(
        "Reading remote browser availability failed: \(String(describing: error), privacy: .public)"
      )
      return .unknown
    }
  }
  var remoteBrowserLaunchIssue: RemoteBrowserLaunchIssue? {
    guard let remoteBrowsers else { return .missingConnector }
    if connection.isOffline || connection.health.visibleDisruption != nil { return .offline }
    if let remoteBrowserOfferAccount,
      remoteBrowserOfferAccount != connection.connectedServer?.accountId
    {
      return .unconfirmed
    }
    if remoteBrowsers.offered || (sandboxChromeProvider != nil && !sandboxChromeHosts.isEmpty) {
      return nil
    }
    return remoteBrowserUnavailable ? .serverDisabled : .unconfirmed
  }
  func chromeTabID(in sessionID: String) -> String? {
    if remoteBrowsers?.backend == .chrome { return RemoteBrowserTabs.chromeTabID }
    guard remoteBrowsers?.backend == nil, sandboxChromeProvider != nil,
      remoteBrowserOfferAccount == connection.connectedServer?.accountId,
      let target = remoteBrowserTarget(in: sessionID, chrome: true), target.mode == .control,
      let hostID = target.hostID, sandboxChromeHosts.contains(hostID)
    else { return nil }
    return RemoteBrowserTabs.sandboxTabID
  }
  func remoteBrowserLaunchIssue(in sessionID: String) -> RemoteBrowserLaunchIssue? {
    remoteBrowserLaunchIssue
      ?? (remoteBrowsers?.backend == nil && chromeTabID(in: sessionID) == nil
        ? .sandboxUnavailable : nil)
  }
  func remoteBrowserTarget(in sessionID: String, chrome: Bool) -> (
    mode: RemoteBrowserMode, hostID: String?
  )? {
    let summary = connection.sessionList.sessionWithoutActivity(sessionID)
    if let header = connection.openConversation(sessionID)?.header {
      return (
        remoteBrowserMode(permissionLevel: header.permissionLevel),
        header.settings?.hostId ?? summary?.configuration?.hostId
      )
    }
    return chrome
      ? (
        remoteBrowserMode(permissionLevel: summary?.permissionLevel), summary?.configuration?.hostId
      ) : nil
  }
}
struct RemoteBrowserTabContainer: PageAdapter {
  let session: ServerSession
  let tab: AppTab
  let sessionID: String
  let tabID: String
  let reopen: @MainActor (String, RemoteBrowserTabRecord) -> Void
  let showSessions: @MainActor () -> Void
  let tabsButton: @MainActor () -> TabSwitcherButton
  var local = AttachedBrowser()
  var identity: AnyHashable { TabPageOwner(session, sessionID, tabID) }
  final class AttachedBrowser {
    weak var view: BoundControl<RemoteTabContent>?
    var store: RemoteBrowserStore?
  }
  func render(in page: PageAdapterContent<Self>) {
    page.identify("remote-browser-tab/\(sessionID)/\(tabID)")
    if page.isVisible { attach() }
    func unavailable(_ title: String, _ message: String) {
      page.unavailable(title, symbol: TabKind.remoteBrowser.systemImage, message: message)
    }
    if session.remoteBrowsers == nil {
      unavailable("Remote Browser Unavailable", "Remote browser tabs are turned off in this build.")
    } else if let store = local.store {
      let screen = RemoteTabContent(
        store: store, reopen: reopen, showSessions: showSessions, switcher: tabsButton())
      if let view = local.view {
        view.apply(screen, in: page.context)
      } else {
        let view = screen.makeView(in: page.context)
        local.view = view
        page.show(view)
      }
    } else if RemoteBrowserTabs.isChromeTab(tabID),
      session.remoteBrowserTarget(in: sessionID, chrome: true)?.mode == .view
    {
      unavailable("Chrome Unavailable", "Only the session owner can open Chrome.")
    } else if tabID == RemoteBrowserTabs.chromeTabID, session.remoteBrowsers?.backend == .hostedTab
    {
      unavailable(
        "Chrome Unavailable",
        "This server no longer offers session Chrome. Open a new Remote Browser tab.")
    } else if tabID == RemoteBrowserTabs.sandboxTabID, session.remoteBrowserOfferAccount != nil {
      unavailable(
        "Sandbox Chrome Unavailable",
        "Check that your sandbox is running and its CLI is installed on the Mac, then reopen Remote Chrome."
      )
    } else if session.remoteBrowserUnavailable {
      unavailable("Remote Browser Unavailable", "This server doesn't offer remote browser tabs.")
    } else {
      page.show(LoadingCaptionView(title: "Opening the remote browser\u{2026}"))
    }
  }
  func stop() { local.view?.control.isTabVisible = false }
  private func attach() {
    guard local.store == nil, let remote = session.remoteBrowsers else { return }
    if let existing = remote.existingStore(sessionID: sessionID, tabID: tabID) {
      local.store = existing
      return
    }
    let chrome = RemoteBrowserTabs.isChromeTab(tabID)
    guard chrome ? session.chromeTabID(in: sessionID) == tabID : remote.offered,
      let target = session.remoteBrowserTarget(in: sessionID, chrome: chrome),
      !chrome || target.mode == .control
    else { return }
    let store = remote.store(sessionID: sessionID, tabID: tabID, record: Self.record(tab))
    remote.attach(store, mode: target.mode, hostID: target.hostID)
    local.store = store
  }
  static func record(_ tab: AppTab) -> RemoteBrowserTabRecord? {
    guard let data = tab.browserState else { return nil }
    do { return try RemoteBrowserTabRecord(decoding: data) } catch {
      remoteBrowserLogger.error(
        "Unreadable remote tab record: \(String(describing: error), privacy: .public)")
      return nil
    }
  }
}
struct RemoteTabContent: NativeControlConfiguration {
  typealias Control = RemoteBrowserTabController
  typealias Coordinator = Navigation
  let store: RemoteBrowserStore
  let reopen: @MainActor (String, RemoteBrowserTabRecord) -> Void
  let showSessions: @MainActor () -> Void
  let switcher: TabSwitcherButton
  final class Navigation {
    weak var tabs: NativeView?
    var reopen: (@MainActor (String, RemoteBrowserTabRecord) -> Void)?
    var showSessions: (@MainActor () -> Void)?
  }
  func makeCoordinator() -> Navigation { Navigation() }
  func makeControl(context: Context) -> RemoteBrowserTabController {
    let navigation = context.coordinator
    let button = switcher.makeView(in: context.environment)
    navigation.tabs = button
    return RemoteBrowserTabController(
      store: store,
      reopen: { [store] url in
        navigation.reopen?(url, RemoteBrowserTabRecord(url: url, profile: store.profile))
      }, showSessions: { navigation.showSessions?() }, tabsButton: button)
  }
  func refresh(_ control: RemoteBrowserTabController, context: Context) {
    control.isTabVisible = !context.environment.isTabContentHidden
    let navigation = context.coordinator
    (navigation.reopen, navigation.showSessions) = (reopen, showSessions)
    if let button = navigation.tabs { switcher.update(button, in: context.environment) }
  }
}
