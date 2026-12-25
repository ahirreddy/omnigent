import Foundation
import OmnigentCoreFFI
import OmnigentDeepLinks
public import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
public import OmnigentUIComponents

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// The signed-in server's adaptive sidebar, detail and inspector.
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
    InterfacePreferences.openLinksInApp(in: context.settingsDefaults)
  }
  private var openSubagentsApart: Bool {
    context.settingsDefaults.bool(forKey: InterfacePreferences.openSubagentsInPanelKey)
  }
  /// Creates the connected workspace for a window and its sidebar selection.
  public init(
    session: ServerSession, selection: NativeValue<SidebarDestination?>,
    isWindowFocused: Bool = true, opener: ExternalURLOpener = .system,
    openInNewWindow: (@MainActor (String) -> Void)? = nil,
    tabContext: TabWindowContext = TabWindowContext(), serverSwitching: ServerSwitching? = nil
  ) {
    (self.session, _selection, self.isWindowFocused) = (session, selection, isWindowFocused)
    (self.opener, self.openInNewWindow, self.tabContext, self.serverSwitching) = (
      opener, openInNewWindow, tabContext, serverSwitching
    )
  }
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
  var sidebarModel: SidebarModel { sidebar }
  var selectionBinding: NativeValue<SidebarDestination?> { $selection }
  /// The connected server’s sidebar and selected destination.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let mount = NativeSlot(content: nil)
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
    let tabs = windowTabs
    return AppShell(
      sidebar: { sidebarState }, selection: selectionBinding, searchText: { searchBinding },
      actions: sidebarActions,
      tabs: ShellTabs(
        isShown: { tabs.groups.currentSessionID != nil && tabs.groups.currentGrid == nil },
        content: {
          guard let store = tabs.groups.lastShown else { return (TabsState(), TabActions()) }
          var actions = tabs.actions(store)
          actions.renameSession = renameSessionOfTab
          return (tabs.state(store), actions)
        }), sidebarVisibility: context.windowSidebarVisibility,
      updateDetail: { view, local in (view as? ConnectedDetail)?.apply(self, in: local) },
      detail: { local in ConnectedDetail(self, in: local) })
  }
  var sidebarState: SidebarViewState {
    var state = sidebarMemo.state(
      list: connection.sessionList,
      display: sidebarGroupingEnabled
        ? sidebar.display : SessionDisplayOptions(show: sidebar.display.show),
      savedFilters: savedFilters, sorts: sidebar.groupSorts.sorts(for: groupSortAccount),
      server: connection.connectedServer, servers: serverSwitching?.choices ?? [],
      hasProjectDirectory: context.hingePosture != .unavailable)
    let tabs = session.tabs
    (state.gridAccount, state.gridSessions, state.grids) = (
      tabs.gridAccount, Set(tabs.currentGrid?.sessions ?? []),
      tabs.savedGrids.map { SidebarGrid(id: $0.id, title: $0.title(sessionTitle)) }
    )
    (state.undo, state.disclosureAccount, state.collapsedFamilies) = (
      sidebar.undo?.banner ?? savedViewUndo, disclosureAccount ?? "", collapsedFamilies
    )
    state = SidebarNestedDraftRows.applied(
      to: state, creation: connection.creationStore, list: connection.sessionList)
    SidebarAdapter.applyOfferedPages(connection, to: &state)
    (state.projectRunChoices, state.pagesFailure, state.account, state.savedListNotice) = (
      newProjectRunChoices, SidebarAdapter.pagesFailure(connection), signOutAccount,
      SidebarAdapter.savedListNotice(connection)
    )
    state.projectSort = connection.sessionList.projectSortMode.map {
      $0 == .manual ? .manual : .alphabetical
    }
    applySidebarFilters(to: &state)
    return state
  }
  func linkOpener(from source: WindowTabs.LinkSource, in ownerID: String) -> ExternalURLOpener {
    serverLinkOpener(
      windowTabs.linkOpener(opener, inApp: openLinksInApp, from: source, in: ownerID),
      openSettings: context.openSettingsAt)
  }
  private func detail(
    _ destination: SidebarDestination?, in ownerID: String? = nil, sideChatOf source: String? = nil
  ) -> any PageContent {
    switch destination {
    case .session(let id):
      if let chat = chat(id, in: ownerID, sideChatOf: source) {
        return SessionChatPage(chat: chat, session: session, ownerID: ownerID ?? id, source: source)
      }
      return WaitingPage(title: "Opening the session\u{2026}")
    case .newSession, .nestedSession:
      let selection = selectionBinding
      let open: @MainActor (String) -> Void = { selection.wrappedValue = .session($0) }
      if case .nestedSession(let sourceID) = destination {
        return NewSessionContainer(
          connection: connection, form: session.nestedComposerDrafts.form(for: sourceID),
          nestedSourceID: sourceID, open: open,
          openWithNotice: {
            open($0)
            tabFailure = $1
          }, continueInNewSession: { selection.wrappedValue = .newSession },
          nestedDrafts: session.nestedComposerDrafts)
      }
      return NewSessionContainer(
        connection: connection, open: open,
        openWorkflow: { [connection] id in
          connection.workflows?.requestedWorkflowID = id
          selection.wrappedValue = .workflows
        })
    case .inbox:
      return InboxTriageAdapter(
        connection: connection, open: { selection = .session($0) },
        startSession: {
          connection.creation()?.composerDrafts[""] = $0
          selectionBinding.value = .newSession
        }, openAutomation: { openAutomation($0) }, openURL: asyncAction(opener.open),
        openFile: { session.openFile($0, at: $1, in: $2) })
    case .canvas:
      return CanvasAdapter(
        connection: connection, open: showInPlace,
        newSession: { project in
          if let project {
            newSession(in: project)
          } else {
            selectionBinding.wrappedValue = .newSession
          }
        }, tabs: session.tabs, chat: { id in QuickViewConversation(context: context) { chat(id) } },
        projectActions: sidebarActions)
    case .automations:
      return AutomationsAdapter(
        connection: connection, open: showInPlace,
        openWorkflow: { [connection, selectionBinding] id in
          connection.workflows?.requestedWorkflowID = id
          selectionBinding.wrappedValue = .workflows
        })
    case .workflows:
      let (selection, connection, tabs) = (selectionBinding, connection, session.tabs)
      func target(_ workflow: SavedWorkflow) -> WorkflowLaunchTarget {
        WorkflowLaunchTarget(
          id: workflow.id, name: workflow.name, description: workflow.description)
      }
      return WorkflowsAdapter(
        connection: connection,
        routes: WorkflowRoutes(
          openSession: showInPlace,
          openTask: { sessionID, stepID in
            connection.tasks(sessionID)?.taskToShow = stepID
            selection.wrappedValue = .session(sessionID)
          }, openAutomation: openAutomation,
          run: {
            connection.creation()?.workflowLaunch = .run(target($0))
            selection.wrappedValue = .newSession
          },
          createAutomation: {
            connection.workflows?.pendingAutomation = $0
            selection.wrappedValue = .automations
          },
          plan: { detail in
            connection.creation()?.workflowLaunch = .plan(
              target(detail.workflow), prompt: editWorkflowPlanPrompt(workflow: detail))
            selection.wrappedValue = .newSession
          },
          chat: { id in
            let host = NativeSlot(content: nil)
            host.content =
              chat(id)?.makeView(in: context) ?? LoadingCaptionView(title: "Opening the session…")
            host.attachmentDidChange = { attached in
              if attached {
                tabs.quickViewSessionID = id
              } else if tabs.quickViewSessionID == id {
                tabs.quickViewSessionID = nil
              }
            }
            return host
          }))
    case .grid(let id): return gridPage(id)
    case .extensionPage(let extensionID, let route):
      return ExtensionPageAdapter(
        connection: connection, extensionID: extensionID, route: route,
        show: { [selectionBinding] in selectionBinding.wrappedValue = $0 },
        newSession: { [connection, selectionBinding] project in
          if let project { connection.creation()?.pendingProject = project }
          selectionBinding.wrappedValue = .newSession
        })
    case .usage: return UsageAdapter(connection: connection, open: showInPlace)
    case .project(let id):
      return ProjectBoardContainer(
        session: session, folderID: id, sidebarActions: sidebarActions,
        details: sidebarModel.display.details, open: showInPlace, newSession: newSession(in:),
        chat: { id in QuickViewConversation(context: context) { chat(id) } })
    case nil:
      return UnavailablePage(
        title: "No Session Selected", symbol: "bubble.left.and.text.bubble.right",
        message: "Choose a session in the sidebar, or start a new one.")
    }
  }
  func chat(_ id: String, in ownerID: String? = nil, sideChatOf source: String? = nil)
    -> ConversationContainer?
  {
    guard let conversation = connection.openConversation(id) else { return nil }
    let summary = connection.sessionList.sessionWithoutActivity(id)
    let hostsPanel = SessionChromeState.isWindowHosted
    let offered = connection.pages?.offered
    let workflows: TasksAdapter.Workflows? =
      if offered?.workflows == true, let store = connection.workflows {
        TasksAdapter.Workflows(
          store: store, sharing: offered?.workflowSharing == true,
          openSession: { [selectionBinding] in selectionBinding.wrappedValue = .session($0) })
      } else { nil }
    return ConversationContainer(
      conversation: conversation, summary: summary, terminals: session.terminals(of: id),
      workspace: session.workspace(of: id), panel: session.panel(of: id),
      tasks: session.tasks(of: id), workflows: workflows, transcriptFocus: session.transcriptFocus,
      changedFilesRevision: { connection.fileChanges(in: id) },
      navigation: navigation(from: ownerID ?? id),
      opener: linkOpener(from: .conversation(id), in: ownerID ?? id),
      openSession: { selection = .session($0) }, retry: { session.reconnect() },
      server: connection.connectedServer, connectionHealth: connection.health,
      hostEnvironment: { connection.sessionList.hostEnvironments[$0] },
      sessionTitle: { connection.sessionList.sessionWithoutActivity($0)?.title },
      nameRequesters: { KnownChildren.nameRequesters(&$0, in: id, connection: connection) },
      answerSessions: AnswerSessionDirectory(list: connection.sessionList, current: id),
      tabRoutes: windowTabs.routes(for: id, in: ownerID, subagentsApart: openSubagentsApart),
      terminalNames: session.declaredTerminalNames(in: id), sessionActions: sidebarActions.sessions,
      makeForkStore: { connection.makeForkStore() }, forkRequests: session.forkRequests,
      recoverySourceStore: { connection.creation() },
      menuContext: ConversationContainer.menuContext(
        connection.sessionList, session: summary, sideChatOf: source),
      makeShareStore: { connection.share(sessionID: id) },
      offersShare: source == nil && ShareAdapter.offered(offered),
      shareUnavailableReason: ShareAdapter.unavailableReason(offered),
      openAutomationSharing: openAutomationSharing,
      offersTerminalSplit: offered?.splittableTerminalView == true,
      linkedWorkspace: ownerID.flatMap { hostsPanel ? session.workspace(of: $0) : nil },
      designOutbox: session.designOutbox)
  }
  var windowTabs: WindowTabs {
    WindowTabs(
      session: session, context: tabContext, showAll: { tabEffects?.showOverview() },
      fail: { tabFailure = $0 }, supportsSplit: context.layoutWidth != .compact,
      openInNewWindow: openInNewWindow, chooseNewTabSession: { tabEffects?.chooseNewTabSession() })
  }
  var renameSessionOfTab: @MainActor (String) -> Void {
    let (model, tabs, list) = (sidebarModel, session.tabs, connection.sessionList)
    return { model.askToRename(tabID: $0, tabs: tabs, list: list) }
  }
  func restore(_ saved: SidebarDestination?) {
    let selection = selectionBinding
    session.restoreTabPage(saved, current: selection.wrappedValue) { selection.wrappedValue = $0 }
  }
  func openAutomation(_ automationID: String) {
    connection.pages?.requestedAutomationID = automationID
    selectionBinding.value = .automations
  }
  func openAutomationSharing(_ automationID: String) {
    connection.pages?.requestedAutomationShare = true
    openAutomation(automationID)
  }
  func sessionTitle(_ id: String) -> String? { connection.sessionList.title(of: id) }
  fileprivate func tabDetail() -> any PageContent {
    #if DEBUG
      FrameMonitor.count("detail")
    #endif
    let tabs = session.tabs
    if case .grid(let id) = tabs.page { return gridPage(id) }
    let (routes, store) = (windowTabs, tabs.current)
    let page = store == nil ? tabs.page.map { AppTab(id: "page", content: AppTabContent($0)) } : nil
    let kept: [AppTab] =
      if context.layoutWidth == .compact {
        (tabs.selected ?? page).map { [$0] } ?? []
      } else {
        tabs.keptAlive().filter { tab in
          tabs.quickViewSessionID.map { tab.content.conversationID != $0 } ?? true
        } + (page.map { [$0] } ?? [])
      }
    let shownID = store?.selectedID ?? page?.id ?? ""
    func pane(_ tab: AppTab) -> WorkspacePane {
      func show(_ view: NativeView, in local: NativeViewContext) {
        var values = local
        values.transcriptReadingPlace = tabs.readingPlace(for: tab)
        if case .pullRequest = tab.content { values.reviewTabID = tab.id }
        (view as? WindowPage)?.apply(
          in: values,
          notice: {
            switch tab.content {
            case .browser(let id):
              guard let sessionID = session.tabs.tab(tab.id)?.sessionID else { return nil }
              return browserHandoffBanner(
                sessionID: sessionID, tabID: tab.id, remote: false, in: values
              ) { windowTabs.context.browser?.finishHandoff(on: id) }
            case .remoteBrowser(let sessionID, let tabID):
              return browserHandoffBanner(
                sessionID: sessionID, tabID: tabID, remote: true, in: values
              ) {
                if let store = session.remoteBrowsers?.existingStore(
                  sessionID: sessionID, tabID: tabID), store.canSendInput
                {
                  store.releaseControl()
                }
              }
            case .newTab:
              guard let group = windowTabs.store,
                let message = group.remoteBrowserLaunchErrors[tab.id]
              else { return nil }
              return TabFailureBanner(message: message) {
                group.remoteBrowserLaunchErrors.removeValue(forKey: tab.id)
              }.makeView(in: values)
            default: return nil
            }
          },
          page: {
            switch tab.content {
            case .chat, .harness, .newSession, .nestedSession, .inbox, .canvas, .automations,
              .workflows, .usage, .grid, .extensionPage, .project:
              detail(
                tab.content.destination ?? tab.content.sessionID.map(SidebarDestination.session))
            case .newTab:
              if routes.store?.openingRemoteBrowsers[tab.id] != nil {
                WaitingPage(
                  title: "Starting the remote browser…", identifier: "newtab-remote-browser-opening"
                )
              } else {
                NewTabPage(
                  state: routes.newTabState, actions: routes.newTabActions(replacing: tab.id))
              }
            case .terminal(let sessionID, let terminalID):
              TerminalTabView(
                session: session, sessionID: sessionID, terminalID: terminalID,
                showChat: { routes.showConversation(sessionID, fromTab: tab.id) },
                opener: TerminalLinkOpener(
                  linkOpener(
                    from: .tab(tab.id), in: session.tabs.tab(tab.id)?.sessionID ?? sessionID
                  ).open))
            case .sideChat(let sessionID, let rowID):
              SideChatTabContainer(
                session: session, sessionID: sessionID, rowID: rowID,
                showChat: { routes.showConversation(sessionID, fromTab: tab.id) })
            case .sideChatSession(let parentID, let childID):
              childID.map { detail(.session($0), in: parentID, sideChatOf: parentID) }
                ?? PendingSideChatTab(
                  session: session, tabID: tab.id, parentID: parentID, fail: routes.fail)
            case .subagent(let parentID, let childID): detail(.session(childID), in: parentID)
            case .browser(let browserID):
              BrowserTabContainer(
                host: tabContext.browser, tab: tab, browserID: browserID,
                navigation: BrowserTabNavigation(
                  showSessions: { selectionBinding.wrappedValue = nil },
                  tabsButton: { tabsButton(routes).makeView(in: $0) }),
                changed: { [tabs = session.tabs] in
                  tabs.tab(tab.id).flatMap { tabs.groups[$0.sessionID] }?.contentChanged()
                })
            case .agentBrowser(let sessionID):
              AgentBrowserTabContainer(
                host: tabContext.browser, sessionID: sessionID,
                showChat: { session.tabs.showChat(sessionID) })
            case .pullRequest(let sessionID, let url, let commit):
              PullRequestTabPage(
                session: session, sessionID: sessionID, url: url, commit: commit,
                opener: linkOpener(from: .tab(tab.id), in: sessionID),
                open: { routes.openPullRequest(in: sessionID, url: $0) },
                openCommit: { routes.openPullRequest(in: sessionID, url: url, commit: $0) })
            case .remoteBrowser(let sessionID, let tabID):
              RemoteBrowserTabContainer(
                session: session, tab: tab, sessionID: sessionID, tabID: tabID,
                reopen: asyncAction { url, record in
                  await routes.openRemoteBrowser(
                    in: sessionID, profile: record.profile, url: url, replacing: tab.id,
                    requiring: tab.content)
                }, showSessions: { selectionBinding.wrappedValue = nil },
                tabsButton: { tabsButton(routes) })
            }
          })
      }
      return WorkspacePane(
        tab: tab, store: store, session: session, browser: tabContext.browser, updateContent: show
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
  private func tabsButton(_ routes: WindowTabs) -> TabSwitcherButton {
    let strip = routes.strip
    return TabSwitcherButton(
      state: strip?.state ?? TabsState(), actions: strip?.actions ?? TabActions())
  }
  private func browserHandoffBanner(
    sessionID: String, tabID: String, remote: Bool, in context: NativeViewContext,
    handBack: @escaping @MainActor () -> Void
  ) -> NativeView? {
    guard let decisions = connection.conversation(sessionID)?.decisions,
      let card = decisions.browserHandoff(remote: remote, tabID: tabID)
    else { return nil }
    let body = NativeStack(spacing: 4, insets: .init(8))
    body.backdrop = ThemeBackdrop(.bar, in: context)
    body.append(
      contentLabel(card.message ?? card.title, font: context.font(.callout), selectable: true))
    func button(_ title: String, _ response: OmnigentUIComponents.DecisionResponse) -> NativeView {
      ContentAction(
        title, in: context,
        action: asyncAction {
          handBack()
          await decisions.resolve(card, with: response)
        })
    }
    body.append(
      NativeStack(
        .horizontal, spacing: 8, views: [button("Done", .approve), button("I can’t", .decline)]))
    if let error = decisions.errors[card.id] {
      body.append(context.formDetail(error.localizedDescription, color: .errorRed))
    }
    return body.named("browser.agent.handoff")
  }
  func addNestedAgent(beside sourceID: String) {
    collapsedFamilies = SidebarNavigationOrder.reveal(sourceID, in: sidebarState)
    selectionBinding.wrappedValue = .nestedSession(sourceID: sourceID)
  }
  func deleteNestedDraft(rowID: String) {
    guard let creation = connection.creationStore,
      let draft = creation.nestedDrafts.first(where: { $0.id == rowID }),
      draft.createdSessionID == nil
    else { return }
    let sourceID = draft.source.id
    if selectionBinding.wrappedValue == .nestedSession(sourceID: sourceID) {
      selectionBinding.wrappedValue = .session(sourceID)
    }
    creation.closeNestedDraft(key: draft.key)
    creation.composerDrafts[sourceID] = nil
    session.nestedComposerDrafts.discard(sourceID)
  }
  func configureGridMenu(_ actions: inout SessionListActions) {
    let tabs = session.tabs
    guard tabs.gridAccount != nil else { return }
    actions.gridTargetsForMenu = {
      guard let active = tabs.currentSessionID else { return [] }
      let cells = tabs.currentGrid?.sessions ?? [active]
      return cells.count < 4 ? cells.map { SidebarGrid(id: $0, title: sessionTitle($0) ?? $0) } : []
    }
    actions.openInGrid = tabs.gridSplit
  }
  private func gridPage(_ id: String) -> any PageContent {
    let tabs = session.tabs
    guard let grid = tabs.currentGrid, grid.id == id else {
      return UnavailablePage(
        title: "Grid Unavailable", symbol: "square.grid.2x2",
        message: "Choose a saved grid or a session in the sidebar.",
        showSessions: { selectionBinding.value = nil })
    }
    return SessionGridPage(
      window: self, grid: grid,
      cells: grid.sessions.map { SidebarGrid(id: $0, title: sessionTitle($0) ?? $0) },
      focused: tabs.currentSessionID ?? grid.lastActive,
      terminal: Set(grid.sessions.filter { tabs.viewMode($0) == .terminal }),
      panel: tabs.shownPanel.value)
  }
  // swiftlint:disable cyclomatic_complexity
  func serverLinkOpener(
    _ fallback: ExternalURLOpener, openSettings: OpenSettingsDestinationAction?
  ) -> ExternalURLOpener {
    let (account, baseURL) = (
      connection.connectedServer?.accountId, connection.connectedServer?.baseUrl
    )
    let (server, settingsServer) = (
      baseURL.flatMap(URL.init(string:)), AppPlatform.isMac ? baseURL : nil
    )
    let (selection, session) = (selectionBinding, session)
    return ExternalURLOpener { url in
      guard let server, let route = DeepLinkRoute(webURL: url, server: server) else {
        return await fallback.open(url)
      }
      if let destination = session.applyImmediateRoute(route) {
        selection.wrappedValue = destination
        return true
      }
      switch route {
      case .home, .register: selection.wrappedValue = nil
      case .conversation(let sessionID):
        selection.wrappedValue = await session.showLinkedSession(sessionID)
      case .file(let sessionID, let path, let commentID):
        guard session.connection.connectedServer?.accountId == account,
          let destination = await session.showLinkedFile(path, commentID: commentID, in: sessionID)
        else { return false }
        selection.wrappedValue = destination
      case .message(let sessionID, let messageID):
        session.transcriptFocus.focus(messageID, in: sessionID)
        selection.wrappedValue = await session.showLinkedSession(sessionID)
      case .settings(let section):
        guard let openSettings else { return await fallback.open(url) }
        openSettings(DeepLinkDestinations.settings(section: section, server: settingsServer))
      case .approval: session.approvalLink = ApprovalLinkRequest(route)
      case .page, .automation, .workflow, .canvas, .extensionPage: break
      }
      return true
    }
  }
  // swiftlint:enable cyclomatic_complexity
  func openNestPicker(for session: OmnigentUIComponents.SessionSummary) {
    let list = connection.sessionList
    sidebarModel.nestPicker = NestPickerFlow(
      session: session,
      search: { query, after throws(CoreError) in try await list.searchTitles(query, after: after)
      }, isOwned: list.isOwned)
  }
  func nestPickerSheet(_ flow: NestPickerFlow) -> NestPickerSheet {
    let state = sidebarState
    let close: @MainActor () -> Void = { [model = sidebarModel] in
      flow.close()
      model.nestPicker = nil
    }
    let move: @MainActor (String?) -> Void = {
      close()
      moveToNest(flow.session.id, destination: $0)
    }
    return NestPickerSheet(
      session: flow.session, local: state.list.sessions,
      isShared: { state.rowInfo[$0]?.isShared == true }, results: flow.results,
      query: NativeValue.bind(flow, \.query),
      actions: NestPickerActions(
        join: { move($0.id) },
        leave: flow.session.family != nil ? { @MainActor in move(nil) } : nil,
        more: flow.more, dismiss: close))
  }
  func withProjectActions(_ actions: SidebarActions) -> SidebarActions {
    var actions = actions
    let (list, model) = (connection.sessionList, sidebarModel)
    (actions.repositoryProjects, actions.newSessionInProject) = (
      repositoryProjectActions(), newSession(in:)
    )
    actions.createProject = asyncAction { name, icon, moving in
      if let project = await list.createProject(named: name, icon: icon), let moving {
        await list.move(moving.id, to: project)
      }
    }
    actions.renameProject = asyncAction {
      await list.editProject(ProjectSummary($0), name: $1, icon: $2)
    }
    actions.reorderProjects = asyncAction {
      await list.saveProjectOrder($0.map(ProjectSummary.init))
    }
    actions.setProjectSort = asyncAction {
      await list.setProjectSortMode(
        $0 == .manual ? .manual : .alphabetical, projects: list.projects)
    }
    if connection.pages?.offered?.projectMute == true {
      actions.setProjectMuted = asyncAction { await list.setProjectMuted(ProjectSummary($0), $1) }
    }
    actions.deleteProject = asyncAction { project in
      let summary = ProjectSummary(project)
      guard let working = await list.workingSessions(in: summary) else { return }
      if working > 0 {
        model.projectDeleteRunning = ProjectDeleteRunningRequest(
          project: project, runningCount: working)
      } else {
        await list.deleteProject(summary)
      }
    }
    actions.openProjectSettings = { project in
      if let store = connection.projectSettings(ProjectSummary(project)) {
        model.projectSettings = ProjectSettingsFlow(
          store: store,
          alwaysUseWorktree: UserDefaults.standard.bool(forKey: GitPreferences.alwaysUseWorktreeKey)
        )
      }
    }
    return actions
  }
  func newSession(in project: SessionProject) {
    connection.creation()?.pendingProject = ProjectSummary(project)
    selectionBinding.wrappedValue = .newSession
  }
  func projectSettingsSheet(_ flow: ProjectSettingsFlow) -> ProjectSettingsPage {
    let (model, list) = (sidebarModel, connection.sessionList)
    return ProjectSettingsPage(flow: flow) {
      ProjectSettingsSheet(
        state: flow.state, draft: flow.draftBinding,
        actions: ProjectSettingsActions(
          save: asyncAction {
            guard await flow.save() else { return }
            await list.loadProjects()
            model.projectSettings = nil
          }, cancel: { model.projectSettings = nil }, browse: browseProjectFolders))
    }
  }
  private static let sandboxChoicePrefix = "__sandbox__:"
  var newProjectRunChoices: [ProjectRunChoice] {
    guard let pages = connection.pages?.offered, pages.projectRepositoryCreation,
      let catalog = connection.creationStore?.catalog.value
    else { return [] }
    var choices = catalog.hosts.filter { $0.isAvailable && $0.sandboxProvider == nil }.map {
      ProjectRunChoice(id: $0.hostId, title: $0.name)
    }
    if pages.managedSandboxes {
      choices += sandboxProviderOptions(catalog: catalog).map {
        ProjectRunChoice(
          id: Self.sandboxChoicePrefix + ($0.provider ?? ""), title: $0.label, isSandbox: true)
      }
    }
    return choices
  }
  func repositoryProjectActions() -> ProjectCreationActions {
    var actions = ProjectCreationActions()
    guard connection.pages?.offered?.projectRepositoryCreation == true else { return actions }
    let (connection, sandboxes) = (connection, connection.sandboxes())
    actions.create = { name, icon, draft in
      guard let targetID = draft.targetID else { return "Choose where to run the repository." }
      let target: ProjectRunTarget =
        targetID.strippingPrefix(Self.sandboxChoicePrefix).map {
          .sandbox(provider: $0.trimmedNonEmpty)
        } ?? .host(hostId: targetID)
      return await connection.sessionList.createRepositoryProject(
        RepositoryProjectRequest(
          name: name, icon: icon, target: target, url: draft.url, branch: draft.branch,
          destination: draft.destination)
      ).errorMessage
    }
    actions.createFolderProject = { name, icon, draft in
      await connection.sessionList.createFolderProject(
        FolderProjectRequest(
          name: name, icon: icon, hostId: draft.namesHost ? draft.targetID : nil,
          workspace: draft.workspace.isEmpty ? nil : draft.workspace)
      ).errorMessage
    }
    (
      actions.createFolder, actions.browse, actions.problem, actions.repositoryPickerActions,
      actions.cloneDestination
    ) = (
      {
        await connection.sessionList.createProjectFolder(hostID: $0, name: $1).mapError(
          FolderBrowseError.init)
      }, browseProjectFolders, { projectRepositoryProblem(url: $0, branch: $1) },
      { SandboxChoices.repositoryActions(sandboxes, set: $0) }, { defaultCloneDestination(url: $0) }
    )
    actions.repositoryPicker = { repos in
      var choices = SandboxChoices()
      choices.repos = repos
      var state = choices.repositoriesState(
        connection.creationStore?.catalog.value, sandboxes: sandboxes)
      state.maxRepos = 1
      return state
    }
    actions.loadChoices = asyncAction {
      if let creation = connection.creation(), creation.catalog.value == nil {
        await creation.loadCatalog()
      }
      if let sandboxes, connection.creationStore?.catalog.value?.githubConnection == true {
        await sandboxes.loadGithubRepos()
      }
    }
    return actions
  }
  private func browseProjectFolders(hostID: String, path: String?) async -> Result<
    FolderListing, FolderBrowseError
  > {
    guard let creation = connection.creation() else {
      return .failure(FolderBrowseError(message: "Connect to a server first."))
    }
    return await creation.directory(hostID: hostID, path: path).mapError(FolderBrowseError.init)
  }
}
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
    (slot.content, slot.isHidden) = (empty?.makeView(in: context), empty == nil)
  }
}
private final class ConnectedDetail: NativeSlot {
  private let issues = NativeSlot(content: nil)
  private let failure = NativeSlot(content: nil)
  private let detail = WindowPage(frame: .zero)
  private var chrome: (wiring: SessionChromeWiring, container: SessionChromeContainer)?
  init(_ window: ConnectedServerView, in context: NativeViewContext) {
    super.init(frame: .zero)
    let stack = NativeStack(views: [issues, failure])
    if SessionChromeState.isWindowHosted {
      let wiring = SessionChromeWiring()
      let container = SessionChromeContainer(
        session: window.session, wiring: wiring, content: detail)
      chrome = (wiring, container)
      stack.append(container, share: 1)
    } else {
      stack.append(detail, share: 1)
    }
    content = stack
    apply(window, in: context)
  }
  func apply(_ window: ConnectedServerView, in context: NativeViewContext) {
    let session = window.session
    issues.content = ConnectionIssuesBanner(connection: session.connection) {
      session.reconnect()
    }.makeView(in: context)
    failure.content = ObservedContent {
      window.tabFailure
    } render: {
      $0.map { TabFailureBanner(message: $0) { window.tabFailure = nil }.makeView(in: context) }
    }
    let render: @MainActor (NativeViewContext) -> Void = { [weak detail] values in
      var view = window
      view.context = values
      detail?.apply(in: values, page: view.tabDetail)
    }
    if let chrome {
      chrome.wiring.chat = { window.chat($0) }
      chrome.container.update(in: context, onContextChanged: render)
    } else {
      render(context)
    }
  }
}
private final class QuickViewConversation: NativeSlot {
  private let observation = NativeObservation()
  init(context: NativeViewContext, chat: @escaping () -> ConversationContainer?) {
    super.init(frame: .zero)
    var context = context
    context.presentationAnchor = self
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      guard attached else {
        observation.cancel()
        return
      }
      observation.observe { [weak self] in
        guard let self else { return }
        guard let model = chat() else {
          if !(content is LoadingCaptionView) {
            content = LoadingCaptionView(title: "Opening the session\u{2026}")
          }
          return
        }
        if content is LoadingCaptionView { content = nil }
        mount(model, in: context)
      }
    }
  }
}
private struct SessionGridPage: PageContent {
  let window: ConnectedServerView
  let grid: SessionGrid
  let cells: [SidebarGrid]
  let focused: String
  let terminal: Set<String>
  let panel: Bool
  var tabs: SessionTabGroups { window.session.tabs }
  var title: String { grid.title(window.sessionTitle) }
  func makeView(in context: NativeViewContext) -> NativeView {
    let view = SessionGridSurface(frame: .zero)
    view.show(self, in: context)
    return view
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SessionGridSurface)?.show(self, in: context)
  }
  func show(_ cell: SidebarGrid, in view: NativeView, context: NativeViewContext, focus: Int) {
    var values = context
    values.gridComposerFocusRequest = focus
    (view as? WindowPage)?.apply(in: values) {
      guard let chat = window.chat(cell.id) else {
        return WaitingPage(title: "Loading conversation…")
      }
      let hasTerminal =
        chat.terminals.map { TerminalAdapter.status($0.terminals.harness) != .none } == true
      return GridCellPage(cell: cell, page: self, chat: chat, terminalAvailable: hasTerminal)
    }
  }
  func rename(in context: NativeViewContext) {
    let value = NativeValue.local(grid.name ?? title)
    context.presentSheet("Rename Grid", size: CGSize(width: 340, height: 118), showsDone: false) {
      sheet in
      NamePromptForm(
        placeholder: "Grid name", text: value, fieldID: "session-grid-rename", buttonSpacing: 10,
        cancel: sheet.dismiss,
        save: {
          tabs.renameGrid(grid.id, to: value.value)
          sheet.dismiss()
        }, in: sheet)
    }
  }
}
private final class SessionGridSurface: NativeSlot {
  private let title = NativeSlot(content: nil)
  private let arranger = NativeSlot(content: nil)
  private let panel = NativeSlot(content: nil)
  private let panes = NativeSlot(content: nil)
  private var page: SessionGridPage?
  private var keyboardFocusRequests: [String: Int] = [:]
  override init(frame: CGRect) {
    super.init(frame: frame)
    let bar = NativeStack(
      .horizontal, spacing: 8, insets: .init(horizontal: 16, vertical: 6), alignment: .center)
    bar.append(title)
    bar.appendSpace()
    bar.append(arranger)
    bar.append(panel)
    let column = NativeStack(views: [bar, contentDivider()])
    column.append(panes, share: 1)
    content = column
  }
  func show(_ page: SessionGridPage, in context: NativeViewContext) {
    if self.page?.grid.id != page.grid.id { keyboardFocusRequests.removeAll() }
    self.page = page
    let tabs = page.tabs
    if let account = tabs.gridAccount,
      page.grid.terminalSessions != page.terminal || page.grid.showsWorkspace != page.panel
    {
      tabs.gridLibrary.update(page.grid.id, in: account) {
        ($0.terminalSessions, $0.showsWorkspace) = (page.terminal, page.panel)
      }
    }
    context.sessionTitle?(page.title, "")
    let control = ContentAction(page.title, in: context) { page.rename(in: context) }
    control.identify("session-grid-name")
    let rename = [NativeMenuItem(title: "Rename Grid") { page.rename(in: context) }]
    #if os(macOS)
      control.font = context.font(.headline)
      control.cell?.lineBreakMode = .byTruncatingTail
      control.attachContextMenu { rename }
    #else
      control.menu = NativeMenu.makeUIMenu(rename)
    #endif
    title.content = control
    arranger.mount(
      PaneArrangerButton(
        layout: page.grid.layout, focused: page.focused,
        title: { page.window.sessionTitle($0) ?? $0 }, select: tabs.focusGridCell,
        apply: { tabs.arrangeGrid(page.grid.id, layout: $0, focus: $1) },
        closeTitle: "Remove from Grid", closeTab: tabs.removeGridCell), in: context)
    let toggle = ContentAction("Workspace", symbol: "sidebar.right", iconOnly: true, in: context) {
      tabs.shownPanel.value.toggle()
    }
    toggle.explain("Toggle Workspace")
    panel.content = toggle
    var actions = TabActions(select: tabs.focusGridCell)
    actions.resizePane = { path, ratio in
      if let account = tabs.gridAccount {
        tabs.gridLibrary.update(page.grid.id, in: account) {
          $0.layout = $0.layout.resizing(at: path, to: ratio)
        }
      }
    }
    let requests = keyboardFocusRequests
    panes.mount(
      TabSplitView(
        page.cells, shownID: page.focused, split: nil, layout: page.grid.layout, actions: actions,
        updateContent: { view, cell, local in
          page.show(cell, in: view, context: local, focus: requests[cell.id] ?? 0)
        },
        content: { cell, local in
          let view = WindowPage(frame: .zero)
          page.show(cell, in: view, context: local, focus: requests[cell.id] ?? 0)
          return view
        }), in: context)
  }
  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      guard let page, flags == [.command, .option, .shift],
        event.keyCode == 30 || event.keyCode == 33
      else { return super.performKeyEquivalent(with: event) }
      page.tabs.stepGridCell(event.keyCode == 30 ? 1 : -1)
      if let id = page.tabs.currentSessionID { keyboardFocusRequests[id, default: 0] += 1 }
      return true
    }
  #endif
}
private struct GridCellPage: PageContent {
  let cell: SidebarGrid
  let page: SessionGridPage
  let chat: ConversationContainer
  let terminalAvailable: Bool
  func makeView(in context: NativeViewContext) -> NativeView {
    let view = SessionGridDropView(content: GridCellSurface(frame: .zero))
    update(view, in: context)
    return view
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let drop = view as? SessionGridDropView, let column = drop.content as? GridCellSurface
    else { return }
    let tabs = page.tabs
    let mode = page.terminal.contains(cell.id) ? SessionViewMode.terminal : .chat
    column.bar.mount(
      SessionGridPaneBar(
        cell: cell, number: page.grid.layout.paneNumbers[cell.id], grid: page.grid.id,
        account: tabs.gridAccount, focused: cell.id == page.focused,
        mode: terminalAvailable ? mode : nil, select: { tabs.focusGridCell(cell.id) },
        switchMode: {
          tabs.focusGridCell(cell.id)
          tabs.setViewMode($0, for: cell.id)
        }, expand: { tabs.showChat(cell.id) }, remove: { tabs.removeGridCell(cell.id) }),
      in: context)
    if column.conversation !== chat.conversation {
      (column.conversation, column.main.content) = (chat.conversation, nil)
    }
    column.main.mount(chat, in: context)
    drop.configure(
      account: tabs.gridAccount, grid: page.grid.id, acceptsSessions: page.cells.count < 4,
      move: { tabs.moveGridCell($0, beside: cell.id, edge: $1) },
      split: { tabs.gridSplit($0, beside: cell.id, edge: $1) })
  }
  private final class GridCellSurface: NativeSlot {
    let bar = NativeSlot(content: nil)
    let main = NativeSlot(content: nil)
    weak var conversation: ConversationStore?
    override init(frame: CGRect) {
      super.init(frame: frame)
      let column = NativeStack(views: [bar])
      column.append(main, share: 1)
      content = column
    }
  }
}
extension ProjectSettingsSheet: PageContent {}
struct ProjectSettingsPage: PageAdapter {
  let flow: ProjectSettingsFlow
  let makeSheet: () -> ProjectSettingsSheet
  var identity: AnyHashable { flow.id }
  func render(in page: PageAdapterContent<Self>) {
    page.load("settings", key: flow.id) { await flow.load() }
    page.show(makeSheet())
  }
}
