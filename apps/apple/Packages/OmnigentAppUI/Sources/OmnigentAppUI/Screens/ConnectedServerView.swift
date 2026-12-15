import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentStores
public import OmnigentUIComponents

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The signed-in server's adaptive sidebar, detail and inspector.
///
/// Each selected session restores its tabs (``SessionTabGroups``). Session-less pages fill the
/// detail without a strip. Recent sessions stay open, and the visible chat is reported to the
/// core for notifications and the badge.
public struct ConnectedServerView {
  let session: ServerSession
  @NativeValue private var selection: SidebarDestination?
  let isWindowFocused: Bool
  private let opener: ExternalURLOpener
  let openInNewWindow: (@MainActor (String) -> Void)?
  private let tabContext: TabWindowContext
  let serverSwitching: ServerSwitching?
  var context = NativeViewContext()
  var sidebar = SidebarModel()
  var sidebarMemo = SidebarStateMemo()
  weak var tabEffects: WindowTabEffects?
  var failure = NativeValue<String?>.local(nil)
  var tabFailure: String? {
    get { failure.value }
    nonmutating set { failure.value = newValue }
  }
  private var openLinksInApp: Bool {
    context.settingsDefaults.bool(forKey: InterfacePreferences.openLinksInAppKey)
  }
  private var openSubagentsApart: Bool {
    context.settingsDefaults.bool(forKey: InterfacePreferences.openSubagentsInPanelKey)
  }

  /// Creates the connected workspace for a window and its sidebar selection.
  public init(
    session: ServerSession, selection: NativeValue<SidebarDestination?>,
    isWindowFocused: Bool = true, opener: ExternalURLOpener = .system,
    openInNewWindow: (@MainActor (String) -> Void)? = nil,
    tabContext: TabWindowContext = TabWindowContext(),
    serverSwitching: ServerSwitching? = nil
  ) {
    self.session = session
    _selection = selection
    self.isWindowFocused = isWindowFocused
    self.opener = opener
    self.openInNewWindow = openInNewWindow
    self.tabContext = tabContext
    self.serverSwitching = serverSwitching
  }

  /// A view whose sidebar state the caller holds.
  init(
    session: ServerSession, selection: NativeValue<SidebarDestination?>, sidebar: SidebarModel,
    opener: ExternalURLOpener, openInNewWindow: (@MainActor (String) -> Void)?,
    serverSwitching: ServerSwitching?
  ) {
    self.init(
      session: session, selection: selection, opener: opener, openInNewWindow: openInNewWindow,
      serverSwitching: serverSwitching)
    self.sidebar = sidebar
  }

  var connection: ConnectionStore { session.connection }
  /// The sidebar's display options, undo and fork sheet.
  var sidebarModel: SidebarModel { sidebar }
  /// What the detail shows.
  var selectionBinding: NativeValue<SidebarDestination?> { $selection }

  /// The connected server’s sidebar and selected destination.
  /// Creates the window's retained native workspace.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let mount = NativeSlot(frame: .zero)
    update(mount, in: context)
    return mount
  }

  /// Updates presentation and routing without remounting tabs.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let mount = view as? NativeSlot else { return }
    if let window = mount.content as? ConnectedWindow, window.session === session {
      window.apply(self, in: context)
    } else {
      mount.content = ConnectedWindow(self, in: context)
    }
  }

  var shell: AppShell {
    AppShell(
      sidebar: { sidebarState }, selection: selectionBinding, searchText: { searchBinding },
      actions: sidebarActions, tabs: strip(of: windowTabs),
      sidebarVisibility: context.windowSidebarVisibility,
      updateDetail: { view, local in (view as? ConnectedDetail)?.apply(self, in: local) },
      detail: { local in ConnectedDetail(self, in: local) })
  }

  var sidebarState: SidebarViewState {
    var state = sidebarMemo.state(
      list: connection.sessionList,
      display: sidebarGroupingEnabled
        ? sidebar.display : SessionDisplayOptions(show: sidebar.display.show),
      savedFilters: savedFilters,
      sorts: sidebar.groupSorts.sorts(for: groupSortAccount), server: connection.connectedServer,
      servers: serverSwitching?.choices ?? [],
      hasProjectDirectory: context.hingePosture != .unavailable)
    applyGrids(to: &state)
    state.undo = sidebar.undo?.banner ?? savedViewUndo
    state.disclosureAccount = disclosureAccount ?? ""
    state.collapsedFamilies = collapsedFamilies
    state = SidebarNestedDraftRows.applied(
      to: state, creation: connection.creationStore, list: connection.sessionList)
    SidebarAdapter.applyOfferedPages(connection, to: &state)
    state.projectRunChoices = newProjectRunChoices
    state.pagesFailure = SidebarAdapter.pagesFailure(connection)
    state.projectSort = connection.sessionList.projectSortMode.map {
      $0 == .manual ? .manual : .alphabetical
    }
    state.account = signOutAccount
    state.savedListNotice = SidebarAdapter.savedListNotice(connection)
    applySidebarFilters(to: &state)
    return state
  }

  /// Links from the chat `id` in `ownerID`'s tabs: server links in the app, others in a browser
  /// tab of that strip or outside.
  func linkOpener(from source: WindowTabs.LinkSource, in ownerID: String)
    -> ExternalURLOpener
  {
    serverLinkOpener(
      windowTabs.linkOpener(opener, inApp: openLinksInApp, from: source, in: ownerID),
      openSettings: context.openSettingsAt)
  }

  /// A destination's content. A side chat or sub-agent shows in a tab of `ownerID`, the session
  /// it runs under; `sideChatOf` names the session a side chat was forked from.
  private func detail(
    _ destination: SidebarDestination?, in ownerID: String? = nil,
    sideChatOf source: String? = nil
  ) -> any PageContent {
    switch destination {
    case .session(let id):
      if let chat = chat(id, in: ownerID, sideChatOf: source) {
        return sessionChat(chat, ownerID: ownerID ?? id, sideChatOf: source)
      } else {
        return WaitingPage(title: "Opening the session\u{2026}")
      }
    case .newSession, .nestedSession:
      return newSessionPage(nestedBeside: destination) { tabFailure = $0 }
    case .inbox:
      return InboxTriageAdapter(
        connection: connection, open: { selection = .session($0) },
        startSession: { startSession(drafting: $0) }, openAutomation: { openAutomation($0) },
        openURL: { url in Task { _ = await opener.open(url) } },
        openFile: { session.openFile($0, at: $1, in: $2) })
    case .canvas:
      return canvasPage
    case .automations:
      return automationsPage
    case .workflows:
      return workflowsPage
    case .usage, .extensionPage, .grid:
      return pageOfItsOwn(destination)
    case .project(let id):
      return projectBoard(id)
    case nil:
      return UnavailablePage(
        title: "No Session Selected", symbol: "bubble.left.and.text.bubble.right",
        message: "Choose a session in the sidebar, or start a new one.")
    }
  }

  func chat(
    _ id: String, in ownerID: String? = nil, sideChatOf source: String? = nil
  ) -> ConversationContainer? {
    guard let conversation = connection.openConversation(id) else { return nil }
    let summary = connection.sessionList.sessionWithoutActivity(id)
    let hostsPanel = SessionChromeState.isWindowHosted
    return ConversationContainer(
      conversation: conversation, summary: summary,
      terminals: session.terminals(of: id), workspace: session.workspace(of: id),
      panel: session.panel(of: id), tasks: session.tasks(of: id), workflows: workflowsReach,
      transcriptFocus: session.transcriptFocus,
      changedFilesRevision: { connection.fileChanges(in: id) },
      navigation: navigation(from: ownerID ?? id),
      opener: linkOpener(from: .conversation(id), in: ownerID ?? id),
      openSession: { selection = .session($0) },
      retry: { session.reconnect() }, server: connection.connectedServer,
      connectionHealth: connection.health,
      hostEnvironment: { connection.sessionList.hostEnvironments[$0] },
      sessionTitle: { connection.sessionList.sessionWithoutActivity($0)?.title },
      nameRequesters: { KnownChildren.nameRequesters(&$0, in: id, connection: connection) },
      answerSessions: AnswerSessionDirectory(list: connection.sessionList, current: id),
      tabRoutes: windowTabs.routes(for: id, in: ownerID, subagentsApart: openSubagentsApart),
      terminalNames: session.declaredTerminalNames(in: id),
      sessionActions: sidebarActions.sessions,
      makeForkStore: { connection.makeForkStore() }, forkRequests: session.forkRequests,
      recoverySourceStore: { connection.creation() },
      menuContext: ConversationContainer.menuContext(
        connection.sessionList, session: summary, sideChatOf: source),
      makeShareStore: { connection.share(sessionID: id) },
      offersShare: source == nil && ShareAdapter.offered(connection.pages?.offered),
      shareUnavailableReason: ShareAdapter.unavailableReason(connection.pages?.offered),
      openAutomationSharing: openAutomationSharing,
      offersTerminalSplit: connection.pages?.offered?.splittableTerminalView == true,
      linkedWorkspace: ownerID.flatMap { hostsPanel ? session.workspace(of: $0) : nil },
      designOutbox: session.designOutbox)
  }

}

extension ConnectedServerView {
  var windowTabs: WindowTabs {
    WindowTabs(
      session: session, context: tabContext, showAll: { tabEffects?.showOverview() },
      fail: { tabFailure = $0 }, supportsSplit: context.layoutWidth != .compact,
      openInNewWindow: openInNewWindow, chooseNewTabSession: { tabEffects?.chooseNewTabSession() })
  }

  fileprivate func tabDetail() -> any PageContent {
    #if DEBUG
      FrameMonitor.count("detail")
    #endif
    let tabs = session.tabs
    if case .grid(let id) = tabs.page { return gridPage(id) }
    let routes = windowTabs
    let store = tabs.current
    let page = store == nil ? tabs.page.map(Self.pageTab) : nil
    let kept = keptAlive(page: page, isCompact: context.layoutWidth == .compact)
    let shownID = store?.selectedID ?? page?.id ?? ""
    func pane(_ tab: AppTab) -> WorkspacePane {
      func show(_ view: NativeView, in local: NativeViewContext) {
        var values = local
        values.transcriptReadingPlace = tabs.readingPlace(for: tab)
        if case .pullRequest = tab.content { values.reviewTabID = tab.id }
        (view as? WindowPage)?.apply(
          in: values, notice: { banner(for: tab, in: values) },
          page: { tabContent(tab, routes: routes) })
      }
      return WorkspacePane(
        tab: tab, store: store, session: session, browser: tabContext.browser,
        updateContent: show
      ) { local in
        let content = WindowPage(frame: .zero)
        show(content, in: local)
        return content
      }
    }
    return ConnectedTabs(
      split: TabSplitView(
        kept, shownID: shownID, split: store?.splitState, layout: store?.layout,
        actions: store.map(routes.actions) ?? TabActions(),
        updateContent: { view, tab, local in pane(tab).update(view, in: local) },
        content: { tab, local in pane(tab).makeView(in: local) }),
      empty: store == nil && page == nil ? detail(tabs.page) : nil)
  }

  private func tabContent(_ tab: AppTab, routes: WindowTabs) -> any PageContent {
    let tabs = session.tabs
    switch tab.content {
    case .chat, .harness, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows,
      .usage,
      .grid,
      .extensionPage, .project:
      return detail(
        tab.content.destination ?? tab.content.sessionID.map(SidebarDestination.session))
    case .newTab:
      return newTabPage(tab, routes: routes)
    case .terminal(let sessionID, let terminalID):
      return terminalTab(tab.id, sessionID: sessionID, terminalID: terminalID, routes: routes)
    case .sideChat(let sessionID, let rowID):
      return SideChatTabContainer(
        session: session, sessionID: sessionID, rowID: rowID,
        showChat: { routes.showConversation(sessionID, fromTab: tab.id) })
    case .sideChatSession(let parentID, let childID):
      return sideChat(tab, parentID: parentID, childID: childID, routes: routes)
    case .subagent(let parentID, let childID):
      return detail(.session(childID), in: parentID)
    case .browser(let browserID):
      return localBrowser(tab, browserID: browserID, routes: routes, host: tabContext.browser)
    case .agentBrowser(let sessionID):
      return AgentBrowserTabContainer(
        host: tabContext.browser, sessionID: sessionID, showChat: { tabs.showChat(sessionID) })
    case .pullRequest(let sessionID, let url, let commit):
      return PullRequestTabPage(
        session: session, sessionID: sessionID, url: url, commit: commit,
        opener: linkOpener(from: .tab(tab.id), in: sessionID),
        open: { routes.openPullRequest(in: sessionID, url: $0) },
        openCommit: { routes.openPullRequest(in: sessionID, url: url, commit: $0) }
      )

    case .remoteBrowser(let sessionID, let tabID):
      return remoteBrowser(tab, sessionID: sessionID, tabID: tabID, routes: routes)
    }
  }

  private func sideChat(
    _ tab: AppTab, parentID: String, childID: String?, routes: WindowTabs
  ) -> any PageContent {
    if let childID {
      return detail(.session(childID), in: parentID, sideChatOf: parentID)
    } else {
      return PendingSideChatTab(
        session: session, tabID: tab.id, parentID: parentID, fail: routes.fail)
    }
  }
}

/// Keep the tab strip's mounted pages while the user has no selection.
private struct ConnectedTabs: PageContent {
  let split: TabSplitView<AppTab>
  let empty: (any PageContent)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let host = NativeLayoutView(frame: .zero)
    host.addSubview(split.makeView(in: context))
    let slot = NativeSlot(content: empty?.makeView(in: context))
    slot.isHidden = empty == nil
    host.addSubview(slot)
    return host
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let tabs = view.subviews.first, let slot = view.subviews.last as? NativeSlot else {
      return
    }
    split.update(tabs, in: context)
    slot.content = empty?.makeView(in: context)
    slot.isHidden = empty == nil
  }
}

private final class ConnectedDetail: NativeLayoutView {
  private let issues = NativeSlot(frame: .zero)
  private let failure = NativeSlot(frame: .zero)
  private let detail = WindowPage(frame: .zero)
  #if os(macOS)
    private let wiring = SessionChromeWiring()
    private var chrome: SessionChromeContainer?
  #endif

  init(_ window: ConnectedServerView, in context: NativeViewContext) {
    super.init(frame: .zero)
    let stack = NativeStack(views: [issues, failure])
    #if os(macOS)
      let chrome = SessionChromeContainer(session: window.session, wiring: wiring, content: detail)
      self.chrome = chrome
      stack.append(chrome, share: 1)
    #else
      stack.append(detail, share: 1)
    #endif
    addSubview(stack)
    apply(window, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ window: ConnectedServerView, in context: NativeViewContext) {
    let session = window.session
    issues.content = ConnectionIssuesBanner(connection: session.connection) {
      session.reconnect()
    }.makeView(in: context)
    failure.content = ObservedContent {
      window.tabFailure
    } render: { message in
      guard let message else { return nil }
      return TabFailureBanner(message: message) { window.tabFailure = nil }.makeView(in: context)
    }
    let render: @MainActor (NativeViewContext) -> Void = { [weak detail] values in
      var view = window
      view.context = values
      detail?.apply(in: values, page: view.tabDetail)
    }
    #if os(macOS)
      wiring.chat = { window.chat($0) }
      chrome?.update(in: context, onContextChanged: render)
    #else
      render(context)
    #endif
  }
}
