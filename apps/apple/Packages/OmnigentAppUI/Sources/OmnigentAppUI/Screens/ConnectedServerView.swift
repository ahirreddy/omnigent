import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentStores
public import OmnigentUIComponents
public import SwiftUI

/// The signed-in app for one server: the web's two-column shell (`AppShell`: sidebar and detail,
/// with the session's right panel as the detail's inspector), collapsing to a stack on iPhone.
///
/// Tabs are scoped per session (``SessionTabGroups``): selecting a session in the sidebar shows its
/// tabs (primary chat, side chats, terminals, browser pages) in the strip, as it left them, and a
/// session-less page (New Session, Inbox, Canvas, Automations, Usage) at full size without a
/// strip. The recently shown sessions' conversations, terminals and workspaces stay open; the
/// core is told which session's chat is visible for notifications and the badge.
public struct ConnectedServerView: View {
  let session: ServerSession
  /// What the detail shows. The window's body never reads it: a body that does runs again each
  /// time a session or a page is chosen.
  @Binding private var selection: SidebarDestination?
  let isWindowFocused: Bool
  private let opener: ExternalURLOpener
  let openInNewWindow: (@MainActor (String) -> Void)?
  private let tabContext: TabWindowContext
  let serverSwitching: ServerSwitching?

  @State private var sidebar = SidebarModel()
  @State private var sidebarMemo = SidebarStateMemo()
  /// UI tests and screenshots pass `-OmnigentShowTabOverview` to open it at launch.
  @State private var showsTabOverview = ProcessInfo.processInfo.arguments.contains(
    "-OmnigentShowTabOverview")
  @State private var overviewPresenter = TabOverviewPresenter()
  @State private var tabFailure: String?
  @State private var showsNewTabSessions = false
  @State private var tabCommandRelay = FocusedActionsRelay<TabCommandActions>()
  #if os(macOS)
    @State private var chromeWiring = SessionChromeWiring()
  #endif
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.openSettingsAt) private var openSettingsAt
  @AppStorage(InterfacePreferences.tabTilingKey) private var tabTiling = false
  @AppStorage(InterfacePreferences.openLinksInAppKey) private var openLinksInApp = false
  @AppStorage(InterfacePreferences.openSubagentsInPanelKey) private var openSubagentsApart = false

  /// Creates the view.
  /// - Parameters:
  ///   - session: The signed-in connection.
  ///   - selection: What the detail shows; the host keeps it so deep links can set it.
  ///   - isWindowFocused: Whether the window is key, for notification suppression.
  ///   - opener: Opens pages in the system browser.
  ///   - openInNewWindow: Opens a session in a new window, where the platform has windows.
  ///   - tabContext: Where the window's tabs are saved, the browser, and tear-off.
  ///   - serverSwitching: Other servers the sidebar's switcher offers, where windows can switch.
  public init(
    session: ServerSession, selection: Binding<SidebarDestination?>,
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
    session: ServerSession, selection: Binding<SidebarDestination?>, sidebar: SidebarModel,
    opener: ExternalURLOpener, openInNewWindow: (@MainActor (String) -> Void)?,
    serverSwitching: ServerSwitching?
  ) {
    self.init(
      session: session, selection: selection, opener: opener, openInNewWindow: openInNewWindow,
      serverSwitching: serverSwitching)
    _sidebar = State(initialValue: sidebar)
  }

  var connection: ConnectionStore { session.connection }
  /// The sidebar's display options, undo and fork sheet.
  var sidebarModel: SidebarModel { sidebar }
  /// What the detail shows.
  var selectionBinding: Binding<SidebarDestination?> { $selection }

  /// The connected server’s sidebar and selected destination.
  public var body: some View {
    let tabs = windowTabs
    let pages = WorkspaceTabPages { tabContent($0, routes: tabs) }
    // The sidebar, strip and detail each read their own state. The tab pages share the window's
    // routing inputs until the window itself changes.
    AppShell(
      sidebar: { sidebarState }, selection: selectionBinding, searchText: { searchBinding },
      actions: sidebarActions, tabs: strip(of: tabs),
      detail: {
        ObservationScope("detail") {
          tabDetail(pages)
            .modifier(SessionlessNewTab(tabs: tabs, isPresented: $showsNewTabSessions))
            .safeAreaInset(edge: .top, spacing: 0) {
              VStack(spacing: 0) {
                ConnectionIssuesBanner(connection: connection) { session.reconnect() }
                if let tabFailure {
                  TabFailureBanner(message: tabFailure) { self.tabFailure = nil }
                }
              }
            }
        }
      }
    )
    .countsRenders("window")
    .environment(\.tabStatusDetails, TabAdapter.statusDetails(session))
    .environment(\.tabOverviewPresenter, overviewPresenter)
    .onChange(of: tabTiling, initial: true) { _, enabled in session.tabs.setTilingEnabled(enabled) }
    .onAppear { overviewPresenter.open = { showsTabOverview = true } }
    .sessionPaletteActions(state: { sidebarState }, actions: sidebarActions, row: paletteRow)
    .modifier(
      PaletteAdapter(
        session: session, selection: $selection, sessionMatches: sidebar.paletteMatches,
        savedViews: savedViewAccount.map(sidebar.savedViews.views) ?? [],
        savedViewActions: savedViewActions, windowTabs: tabs)
    )
    .modifier(SidebarSavedViewPrompt(model: sidebar, account: savedViewAccount))
    .background { SidebarSessionShortcuts(open: openNumberedSession) }
    .modifier(recentSessionsSwitching)
    .modifier(groupSortPruning)
    .copyConfirmations()
    .environment(\.transcriptFocus, session.transcriptFocus)
    .environment(\.offersSessionOverview, connection.pages?.offered?.sessionOverview == true)
    .modifier(TabCommandsPublishing(tabs: tabs, relay: tabCommandRelay))
    .modifier(TabRestoration(session: session, context: tabContext) { restore($0) })
    .modifier(SessionTabsLifecycle(session: session))
    .modifier(GadgetsPresentation(connection: connection))
    .modifier(GridAvailability(connection: connection, tabs: session.tabs))
    .modifier(NewTabOptionsLoading(session: session))
    .modifier(CloseShellConfirmation(session: session) { tabFailure = $0 })
    .modifier(SelectedPageShown(selection: selectionBinding, tabs: session.tabs))
    .modifier(ShownPageReport(tabs: session.tabs) { pageChanged($0) })
    .modifier(viewedSessionReport)
    .modifier(BusyTabsReport(tabs: tabs))
    .modifier(NestedDraftRetirement(connection: connection))
    .modifier(DesignOutboxRestoring(session: session))
    .modifier(InboxFeedsPolling(connection: connection))
    .modifier(
      WindowTabOverview(
        tabs: tabs, isPresented: $showsTabOverview, renameSession: renameSessionOfTab)
    )
    .alert(
      connection.sessionList.editRetry?.title ?? "Could Not Update the Session",
      isPresented: editErrorPresented,
      actions: {
        Button("OK") { connection.sessionList.dismissEditError() }
        if let retry = connection.sessionList.editRetry { Button("Retry", action: retry.run) }
      },
      message: { Text(connection.sessionList.editError?.message ?? "") }
    )
    .modifier(ForkPresentation(window: self))
    .sheet(isPresented: sidebarSharePresented) { sidebarShareSheet }
    .sheet(item: $sidebar.projectSettings) { flow in projectSettingsSheet(flow) }
    .sheet(item: $sidebar.nestPicker) { flow in nestPickerSheet(flow) }
    .modifier(RunningWorkPrompts(view: self))
    .archiveWorktreePrompt($sidebar.archiveRequest) { request, delete, remember in
      archiveAnswered(request, delete: delete, remember: remember)
    }
    .sessionRenamePrompt($sidebar.renamingFromTab, text: $sidebar.renameText) { summary, title in
      rename(summary.id, to: title)
    }
  }

  var sidebarState: SidebarViewState {
    var state = sidebarMemo.state(
      list: connection.sessionList,
      display: sidebarGroupingEnabled
        ? sidebar.display : SessionDisplayOptions(show: sidebar.display.show),
      savedFilters: savedFilters,
      sorts: sidebar.groupSorts.sorts(for: groupSortAccount), server: connection.connectedServer,
      servers: serverSwitching?.choices ?? [])
    applyGrids(to: &state)
    state.undo = sidebar.undo?.banner ?? savedViewUndo
    state.collapsedFamilies = sidebar.collapsedFamilies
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

  private var editErrorPresented: Binding<Bool> {
    let list = connection.sessionList
    return Binding(
      get: { list.editError != nil }, set: { if !$0 { list.dismissEditError() } })
  }

  /// Links from the chat `id` in `ownerID`'s tabs: server links in the app, others in a browser
  /// tab of that strip or outside.
  func linkOpener(from source: WindowTabs.LinkSource, in ownerID: String)
    -> ExternalURLOpener
  {
    serverLinkOpener(
      windowTabs.linkOpener(opener, inApp: openLinksInApp, from: source, in: ownerID),
      openSettings: openSettingsAt)
  }

  /// A destination's content. A side chat or sub-agent shows in a tab of `ownerID`, the session
  /// it runs under; `sideChatOf` names the session a side chat was forked from.
  @ViewBuilder private func detail(
    _ destination: SidebarDestination?, in ownerID: String? = nil,
    sideChatOf source: String? = nil
  ) -> some View {
    switch destination {
    case .session(let id):
      if let chat = chat(id, in: ownerID, sideChatOf: source) {
        sessionChat(chat, ownerID: ownerID ?? id, sideChatOf: source)
      } else {
        LoadingCaption(title: "Opening the session\u{2026}")
      }
    case .newSession, .nestedSession:
      newSessionPage(nestedBeside: destination) { tabFailure = $0 }
    case .inbox:
      InboxTriageAdapter(
        connection: connection, open: { selection = .session($0) },
        startSession: { startSession(drafting: $0) }, openAutomation: { openAutomation($0) },
        openURL: { url in Task { _ = await opener.open(url) } },
        openFile: { session.openFile($0, at: $1, in: $2) })
    case .canvas:
      canvasPage
    case .automations:
      automationsPage
    case .workflows:
      workflowsPage
    case .usage, .extensionPage, .grid:
      pageOfItsOwn(destination)
    case .project(let id):
      projectBoard(id)
    case nil:
      ContentUnavailableView {
        Label("No Session Selected", systemImage: "bubble.left.and.text.bubble.right")
      } description: {
        Text("Choose a session in the sidebar, or start a new one.")
      }
    }
  }

  /// A session's chat, once its conversation is open. A side chat or sub-agent shows in a tab
  /// of `ownerID`, whose workspace the window's right panel shows.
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

  #if os(macOS)
    /// The shown session's toolbar controls and right panel around the tabs, read from the
    /// chats as this render builds them.
    private var sessionChrome: SessionChromeContainer {
      chromeWiring.chat = { chat($0) }
      return SessionChromeContainer(session: session, wiring: chromeWiring)
    }
  #endif
}

extension ConnectedServerView {
  var windowTabs: WindowTabs {
    WindowTabs(
      session: session, context: tabContext, showAll: { showsTabOverview = true },
      fail: { tabFailure = $0 }, supportsSplit: sizeClass != .compact,
      openInNewWindow: openInNewWindow, chooseNewTabSession: { showsNewTabSessions = true })
  }

  /// Keeps session tabs mounted beneath session-less pages and split panes.
  @ViewBuilder private func tabDetail<Page: View>(_ pages: WorkspaceTabPages<Page>) -> some View {
    let tabs = session.tabs
    let routes = windowTabs
    let store = tabs.current
    let page = store == nil ? tabs.page.map(Self.pageTab) : nil
    // Read here, not in a tab's content: the split view would follow the selection as well,
    // and render the shown tab a second time for each switch.
    let kept = keptAlive(page: page, isCompact: sizeClass == .compact)
    let shownID = store?.selectedID ?? page?.id ?? ""
    ZStack {
      if case .grid(let id) = tabs.page {
        gridPage(id)
      } else {
        TabSplitView(
          kept, shownID: shownID, split: store?.splitState, layout: store?.layout,
          actions: store.map(routes.actions) ?? TabActions()
        ) { tab in
          WorkspacePane(tab: tab, store: store, session: session, browser: tabContext.browser) {
            pages.page(tab)
          }
        }
        if store == nil, page == nil { detail(tabs.page).zIndex(1) }
      }
    }
    #if os(macOS)
      .modifier(sessionChrome)
    #endif
  }

  /// The content of a workspace tab.
  private func tabContent(_ tab: AppTab, routes: WindowTabs) -> some View {
    let tabs = session.tabs
    return Group {
      switch tab.content {
      case .chat, .harness, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows,
        .usage,
        .grid,
        .extensionPage, .project:
        detail(tab.content.destination ?? tab.content.sessionID.map(SidebarDestination.session))
      case .newTab:
        newTabPage(tab, routes: routes)
      case .terminal(let sessionID, let terminalID):
        terminalTab(tab.id, sessionID: sessionID, terminalID: terminalID, routes: routes)
      case .sideChat(let sessionID, let rowID):
        SideChatTabContainer(
          session: session, sessionID: sessionID, rowID: rowID,
          showChat: { routes.showConversation(sessionID, fromTab: tab.id) })
      case .sideChatSession(let parentID, let childID):
        sideChat(tab, parentID: parentID, childID: childID, routes: routes)
      case .subagent(let parentID, let childID):
        detail(.session(childID), in: parentID)
      case .browser(let browserID):
        localBrowser(tab, browserID: browserID, routes: routes, host: tabContext.browser)
      case .agentBrowser(let sessionID):
        AgentBrowserTabContainer(
          host: tabContext.browser, sessionID: sessionID, showChat: { tabs.showChat(sessionID) })
      case .pullRequest(let sessionID, let url, let commit):
        PullRequestTabPage(
          session: session, sessionID: sessionID, url: url, commit: commit,
          opener: linkOpener(from: .tab(tab.id), in: sessionID),
          open: { routes.openPullRequest(in: sessionID, url: $0) },
          openCommit: { routes.openPullRequest(in: sessionID, url: url, commit: $0) }
        )
        .environment(\.reviewTabID, tab.id)
      case .remoteBrowser(let sessionID, let tabID):
        remoteBrowser(tab, sessionID: sessionID, tabID: tabID, routes: routes)
      }
    }
    .id(tab.id)
    .environment(\.transcriptReadingPlace, tabs.readingPlace(for: tab))
    .tabOverviewSource(for: tab, in: tabs)
  }

  /// A side chat's tab: its session once its first message created it, else the unsent one.
  @ViewBuilder private func sideChat(
    _ tab: AppTab, parentID: String, childID: String?, routes: WindowTabs
  ) -> some View {
    if let childID {
      detail(.session(childID), in: parentID, sideChatOf: parentID)
    } else {
      PendingSideChatTab(session: session, tabID: tab.id, parentID: parentID, fail: routes.fail)
    }
  }

  /// The page changed from the model (a removed session, a tab opened in another session).
  private func pageChanged(_ page: SidebarDestination?) {
    if selection != page { selection = page }
    report()
  }
}
