import Foundation
import OmnigentCoreFFI
import OmnigentDeepLinks
public import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentStores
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

  func linkOpener(from source: WindowTabs.LinkSource, in ownerID: String)
    -> ExternalURLOpener
  {
    serverLinkOpener(
      windowTabs.linkOpener(opener, inApp: openLinksInApp, from: source, in: ownerID),
      openSettings: context.openSettingsAt)
  }

  private func detail(
    _ destination: SidebarDestination?, in ownerID: String? = nil,
    sideChatOf source: String? = nil
  ) -> any PageContent {
    switch destination {
    case .session(let id):
      chat(id, in: ownerID, sideChatOf: source).map {
        sessionChat($0, ownerID: ownerID ?? id, sideChatOf: source)
      } ?? WaitingPage(title: "Opening the session\u{2026}")
    case .newSession, .nestedSession:
      newSessionPage(nestedBeside: destination) { tabFailure = $0 }
    case .inbox:
      InboxTriageAdapter(
        connection: connection, open: { selection = .session($0) },
        startSession: { startSession(drafting: $0) }, openAutomation: { openAutomation($0) },
        openURL: { url in Task { _ = await opener.open(url) } },
        openFile: { session.openFile($0, at: $1, in: $2) })
    case .canvas: canvasPage
    case .automations: automationsPage
    case .workflows: workflowsPage
    case .usage, .extensionPage, .grid: pageOfItsOwn(destination)
    case .project(let id): projectBoard(id)
    case nil:
      UnavailablePage(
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
    switch tab.content {
    case .chat, .harness, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows,
      .usage, .grid, .extensionPage, .project:
      detail(tab.content.destination ?? tab.content.sessionID.map(SidebarDestination.session))
    case .newTab: newTabPage(tab, routes: routes)
    case .terminal(let sessionID, let terminalID):
      terminalTab(tab.id, sessionID: sessionID, terminalID: terminalID, routes: routes)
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
      localBrowser(tab, browserID: browserID, routes: routes, host: tabContext.browser)
    case .agentBrowser(let sessionID):
      AgentBrowserTabContainer(
        host: tabContext.browser, sessionID: sessionID,
        showChat: { session.tabs.showChat(sessionID) }
      )
    case .pullRequest(let sessionID, let url, let commit):
      PullRequestTabPage(
        session: session, sessionID: sessionID, url: url, commit: commit,
        opener: linkOpener(from: .tab(tab.id), in: sessionID),
        open: { routes.openPullRequest(in: sessionID, url: $0) },
        openCommit: { routes.openPullRequest(in: sessionID, url: url, commit: $0) })
    case .remoteBrowser(let sessionID, let tabID):
      remoteBrowser(tab, sessionID: sessionID, tabID: tabID, routes: routes)
    }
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
    slot.content = empty?.makeView(in: context)
    slot.isHidden = empty == nil
  }
}

private final class ConnectedDetail: NativeLayoutView {
  private let issues = NativeSlot(frame: .zero)
  private let failure = NativeSlot(frame: .zero)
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
    addSubview(stack)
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

// MARK: - Links

// Clicked links to this server's web app open where the app shows them. The opener has one
// case per route, so a new route fails to compile here instead of opening the browser.
// swiftlint:disable cyclomatic_complexity
extension ConnectedServerView {
  func terminalTab(_ id: String, sessionID: String, terminalID: String, routes: WindowTabs)
    -> TerminalTabView
  {
    let owner = session.tabs.tab(id)?.sessionID ?? sessionID
    let opener = linkOpener(from: .tab(id), in: owner)
    return TerminalTabView(
      session: session, sessionID: sessionID, terminalID: terminalID,
      showChat: { routes.showConversation(sessionID, fromTab: id) },
      opener: TerminalLinkOpener(opener.open)
    )
  }

  func serverLinkOpener(
    _ fallback: ExternalURLOpener, openSettings: OpenSettingsDestinationAction?
  ) -> ExternalURLOpener {
    let account = connection.connectedServer?.accountId
    let baseURL = connection.connectedServer?.baseUrl
    let server = baseURL.flatMap(URL.init(string:))
    // iPhone and iPad Settings show the scene's own server.
    let settingsServer = AppPlatform.isMac ? baseURL : nil
    let selection = selectionBinding
    let session = session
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
      case .approval:
        session.approvalLink = ApprovalLinkRequest(route)
      case .page, .automation, .workflow, .canvas, .extensionPage:
        break
      }
      return true
    }
  }
}
// swiftlint:enable cyclomatic_complexity

// MARK: - Pages, Workflows, Board & Nest Picker

extension ConnectedServerView {
  func pageOfItsOwn(_ destination: SidebarDestination?) -> any PageContent {
    switch destination {
    case .grid(let id): gridPage(id)
    case .extensionPage(let extensionID, let route): extensionPage(extensionID, route: route)
    default: UsageAdapter(connection: connection) { selectionBinding.wrappedValue = .session($0) }
    }
  }

  func extensionPage(_ extensionID: String, route: String) -> ExtensionPageAdapter {
    let (selection, connection) = (selectionBinding, connection)
    return ExtensionPageAdapter(
      connection: connection, extensionID: extensionID, route: route,
      show: { selection.wrappedValue = $0 },
      newSession: { project in
        if let project { connection.creation()?.pendingProject = project }
        selection.wrappedValue = .newSession
      })
  }

  func restore(_ saved: SidebarDestination?) {
    let selection = selectionBinding
    session.restoreTabPage(saved, current: selection.wrappedValue) { selection.wrappedValue = $0 }
  }

  func startSession(drafting prompt: String) {
    connection.creation()?.composerDrafts[""] = prompt
    selectionBinding.value = .newSession
  }

  func openAutomation(_ automationID: String) {
    connection.pages?.requestedAutomationID = automationID
    selectionBinding.value = .automations
  }

  func openAutomationSharing(_ automationID: String) {
    connection.pages?.requestedAutomationShare = true
    openAutomation(automationID)
  }

  var workflowsPage: WorkflowsAdapter {
    WorkflowsAdapter(connection: connection, routes: workflowRoutes)
  }

  var automationsPage: AutomationsAdapter {
    let (selection, connection) = (selectionBinding, connection)
    return AutomationsAdapter(
      connection: connection, open: { selection.wrappedValue = .session($0) },
      openWorkflow: { id in
        connection.workflows?.requestedWorkflowID = id
        selection.wrappedValue = .workflows
      })
  }

  var workflowRoutes: WorkflowRoutes {
    let (selection, connection, tabs) = (selectionBinding, connection, session.tabs)
    return WorkflowRoutes(
      openSession: { selection.wrappedValue = .session($0) },
      openTask: { sessionID, stepID in
        connection.tasks(sessionID)?.taskToShow = stepID
        selection.wrappedValue = .session(sessionID)
      },
      openAutomation: openAutomation,
      run: { workflow in
        connection.creation()?.workflowLaunch = .run(
          WorkflowLaunchTarget(
            id: workflow.id, name: workflow.name, description: workflow.description))
        selection.wrappedValue = .newSession
      },
      createAutomation: { workflow in
        connection.workflows?.pendingAutomation = workflow
        selection.wrappedValue = .automations
      },
      plan: { detail in
        connection.creation()?.workflowLaunch = .plan(
          WorkflowLaunchTarget(
            id: detail.workflow.id, name: detail.workflow.name,
            description: detail.workflow.description),
          prompt: editWorkflowPlanPrompt(workflow: detail))
        selection.wrappedValue = .newSession
      },
      chat: { id in
        let host = NativeSlot(frame: .zero)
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
      })
  }

  var workflowsReach: TasksAdapter.Workflows? {
    let offered = connection.pages?.offered
    guard offered?.workflows == true, let store = connection.workflows else { return nil }
    let destination = selectionBinding
    return TasksAdapter.Workflows(
      store: store, sharing: offered?.workflowSharing == true,
      openSession: { destination.wrappedValue = .session($0) })
  }

  func openNestPicker(for session: OmnigentUIComponents.SessionSummary) {
    let list = connection.sessionList
    sidebarModel.nestPicker = NestPickerFlow(
      session: session,
      search: { query, after throws(CoreError) in try await list.searchTitles(query, after: after)
      },
      isOwned: list.isOwned)
  }

  func nestPickerSheet(_ flow: NestPickerFlow) -> NestPickerSheet {
    let state = sidebarState
    let close: @MainActor () -> Void = { [model = sidebarModel] in
      flow.close()
      model.nestPicker = nil
    }
    let move: @MainActor (String?) -> Void = { destination in
      close()
      moveToNest(flow.session.id, destination: destination)
    }
    let leave: (@MainActor () -> Void)? =
      flow.session.family != nil ? { @MainActor in move(nil) } : nil
    return NestPickerSheet(
      session: flow.session, local: state.list.sessions,
      isShared: { state.rowInfo[$0]?.isShared == true }, results: flow.results,
      query: NativeValue(get: { flow.query }, set: { flow.query = $0 }),
      actions: NestPickerActions(
        join: { move($0.id) }, leave: leave,
        more: flow.more, dismiss: close))
  }

  func projectBoard(_ folderID: String) -> ProjectBoardContainer {
    ProjectBoardContainer(
      session: session, folderID: folderID, sidebarActions: sidebarActions,
      details: sidebarModel.display.details, open: { selectionBinding.wrappedValue = .session($0) },
      newSession: newSession(in:), chat: quickViewChat)
  }

  var canvasPage: CanvasAdapter {
    CanvasAdapter(
      connection: connection, open: { selectionBinding.wrappedValue = .session($0) },
      newSession: { project in
        if let project {
          newSession(in: project)
        } else {
          selectionBinding.wrappedValue = .newSession
        }
      },
      tabs: session.tabs, chat: quickViewChat, projectActions: sidebarActions)
  }

  func quickViewChat(_ id: String) -> NativeView {
    QuickViewConversation(context: context) { chat(id) }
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
        if let content, !(content is LoadingCaptionView) {
          model.update(content, in: context)
        } else {
          content = model.makeView(in: context)
        }
      }
    }
  }
}
