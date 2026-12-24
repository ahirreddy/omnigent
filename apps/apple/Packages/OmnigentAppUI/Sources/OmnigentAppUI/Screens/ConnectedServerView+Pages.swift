import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentTerminalStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Tab Pages

extension ConnectedServerView {
  func browserHandoffBanner(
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
    func resolveButton(_ title: String, _ response: OmnigentUIComponents.DecisionResponse)
      -> NativeView
    {
      ContentAction(title, in: context) {
        Task {
          handBack()
          await decisions.resolve(card, with: response)
        }
      }
    }
    body.append(
      NativeStack(
        .horizontal, spacing: 8,
        views: [resolveButton("Done", .approve), resolveButton("I can’t", .decline)]))
    if let error = decisions.errors[card.id] {
      body.append(context.formDetail(error.localizedDescription, color: .systemRed))
    }
    return body.named("browser.agent.handoff")
  }

  func newSessionPage(
    nestedBeside destination: SidebarDestination?, notify: @escaping @MainActor (String) -> Void
  ) -> NewSessionContainer {
    let selection = selectionBinding
    let open: @MainActor (String) -> Void = { selection.wrappedValue = .session($0) }
    if case .nestedSession(let sourceID) = destination {
      // A kept composer comes back as it was left.
      return NewSessionContainer(
        connection: connection, form: session.nestedComposerDrafts.form(for: sourceID),
        nestedSourceID: sourceID, open: open,
        openWithNotice: {
          open($0)
          notify($1)
        },
        continueInNewSession: { selection.wrappedValue = .newSession },
        nestedDrafts: session.nestedComposerDrafts)
    }
    return NewSessionContainer(
      connection: connection, open: open,
      openWorkflow: { [connection] id in
        connection.workflows?.requestedWorkflowID = id
        selection.wrappedValue = .workflows
      })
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

  func strip(of tabs: WindowTabs) -> ShellTabs {
    ShellTabs(
      isShown: { tabs.groups.currentSessionID != nil && tabs.groups.currentGrid == nil },
      content: {
        guard let store = tabs.groups.lastShown else { return (TabsState(), TabActions()) }
        return (tabs.state(store), renamable(tabs.actions(store)))
      })
  }

  func renamable(_ actions: TabActions) -> TabActions {
    var actions = actions
    actions.renameSession = renameSessionOfTab
    return actions
  }

  var renameSessionOfTab: @MainActor (String) -> Void {
    let (model, tabs, list) = (sidebarModel, session.tabs, connection.sessionList)
    return { model.askToRename(tabID: $0, tabs: tabs, list: list) }
  }

  func newTabPage(_ tab: AppTab, routes: WindowTabs) -> any PageContent {
    guard routes.store?.openingRemoteBrowsers[tab.id] == nil else {
      return WaitingPage(
        title: "Starting the remote browser…", identifier: "newtab-remote-browser-opening")
    }
    return NewTabPage(state: routes.newTabState, actions: routes.newTabActions(replacing: tab.id))
  }

  func localBrowser(
    _ tab: AppTab, browserID: UUID, routes: WindowTabs, host: (any BrowserTabHosting)?
  ) -> BrowserTabContainer {
    let tabs = session.tabs
    return BrowserTabContainer(
      host: host, tab: tab, browserID: browserID,
      navigation: BrowserTabNavigation(
        showSessions: { selectionBinding.wrappedValue = nil },
        tabsButton: { tabsButton(routes).makeView(in: $0) }),
      changed: { tabs.tab(tab.id).flatMap { tabs.groups[$0.sessionID] }?.contentChanged() })
  }

  func remoteBrowser(
    _ tab: AppTab, sessionID: String, tabID: String, routes: WindowTabs
  ) -> RemoteBrowserTabContainer {
    RemoteBrowserTabContainer(
      session: session, tab: tab, sessionID: sessionID, tabID: tabID,
      reopen: reopenRemoteBrowser(tab, sessionID: sessionID, routes: routes),
      showSessions: { selectionBinding.wrappedValue = nil },
      tabsButton: { tabsButton(routes) })
  }

  func banner(for tab: AppTab, in context: NativeViewContext) -> NativeView? {
    switch tab.content {
    case .browser(let id):
      guard let sessionID = session.tabs.tab(tab.id)?.sessionID else { return nil }
      return browserHandoffBanner(sessionID: sessionID, tabID: tab.id, remote: false, in: context) {
        windowTabs.context.browser?.finishHandoff(on: id)
      }
    case .remoteBrowser(let sessionID, let tabID):
      return browserHandoffBanner(sessionID: sessionID, tabID: tabID, remote: true, in: context) {
        if let store = session.remoteBrowsers?.existingStore(sessionID: sessionID, tabID: tabID),
          store.canSendInput
        {
          store.releaseControl()
        }
      }
    case .newTab:
      guard let group = windowTabs.store, let message = group.remoteBrowserLaunchErrors[tab.id]
      else { return nil }
      return TabFailureBanner(message: message) {
        group.remoteBrowserLaunchErrors.removeValue(forKey: tab.id)
      }.makeView(in: context)
    default: return nil
    }
  }

  func reopenRemoteBrowser(
    _ tab: AppTab, sessionID: String, routes: WindowTabs
  ) -> @MainActor (String, RemoteBrowserTabRecord) -> Void {
    { url, record in
      Task {
        await routes.openRemoteBrowser(
          in: sessionID, profile: record.profile, url: url, replacing: tab.id,
          requiring: tab.content)
      }
    }
  }

  func tabsButton(_ routes: WindowTabs) -> TabSwitcherButton {
    let strip = routes.strip
    return TabSwitcherButton(
      state: strip?.state ?? TabsState(), actions: strip?.actions ?? TabActions())
  }

  func keptAlive(page: AppTab?, isCompact: Bool) -> [AppTab] {
    let tabs = session.tabs
    // A board's quick view builds its session's chat itself.
    let kept = tabs.keptAlive().filter { tab in
      tabs.quickViewSessionID.map { tab.content.conversationID != $0 } ?? true
    }
    guard isCompact else { return kept + (page.map { [$0] } ?? []) }
    return (tabs.selected ?? page).map { [$0] } ?? []
  }

  static func pageTab(_ destination: SidebarDestination) -> AppTab {
    AppTab(id: "page", content: AppTabContent(destination))
  }
}

final class NewTabOptionsLoading {
  private let watch = NativeObservation()
  private var task: Task<Void, Never>?

  init(session: ServerSession) { self.session = session }

  isolated deinit { task?.cancel() }

  func stop() {
    watch.cancel()
    task?.cancel()
    task = nil
  }
  let session: ServerSession

  private struct Load: Equatable {
    let sessionID: String?
    let accountID: String?
    let reconnections: Int
  }

  func start() {
    watch.bind { [session] in
      Load(
        sessionID: session.tabs.currentSessionID,
        accountID: session.connection.connectedServer?.accountId,
        reconnections: session.connection.health.reconnections)
    } update: { [weak self, session] load in
      self?.task?.cancel()
      self?.task = Task { await session.loadRemoteBrowserProfiles(load.sessionID) }
    }
  }
}

// MARK: - Grids

extension ConnectedServerView {
  func applyGrids(to state: inout SidebarViewState) {
    let tabs = session.tabs
    state.gridAccount = tabs.gridAccount
    state.gridSessions = Set(tabs.currentGrid?.sessions ?? [])
    state.grids = tabs.savedGrids.map { grid in
      SidebarGrid(id: grid.id, title: grid.title(sessionTitle))
    }
  }

  func configureGridMenu(_ actions: inout SessionListActions) {
    let tabs = session.tabs
    guard tabs.gridAccount != nil else { return }
    actions.gridTargetsForMenu = {
      guard let active = tabs.currentSessionID else { return [] }
      let cells = tabs.currentGrid?.sessions ?? [active]
      guard cells.count < 4 else { return [] }
      return cells.map { SidebarGrid(id: $0, title: sessionTitle($0) ?? $0) }
    }
    actions.openInGrid = tabs.gridSplit
  }

  func sessionTitle(_ id: String) -> String? { connection.sessionList.title(of: id) }

  func sessionChat(_ chat: ConversationContainer, ownerID: String, sideChatOf source: String?)
    -> any PageContent
  {
    SessionChatPage(chat: chat, session: session, ownerID: ownerID, source: source)
  }

  func gridPage(_ id: String) -> any PageContent {
    let tabs = session.tabs
    guard let grid = tabs.currentGrid, grid.id == id else {
      return UnavailablePage(
        title: "Grid Unavailable", symbol: "square.grid.2x2",
        message: "Choose a saved grid or a session in the sidebar.",
        showSessions: { selectionBinding.value = nil })
    }
    let cells = grid.sessions.map { SidebarGrid(id: $0, title: sessionTitle($0) ?? $0) }
    let terminal = Set(grid.sessions.filter { tabs.viewMode($0) == .terminal })
    return SessionGridPage(
      window: self, grid: grid, cells: cells, focused: tabs.currentSessionID ?? grid.lastActive,
      terminal: terminal, panel: tabs.shownPanel.value)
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

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = SessionGridSurface(frame: .zero)
    view.show(self, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SessionGridSurface)?.show(self, in: context)
  }

  var title: String { grid.title(window.sessionTitle) }

  var arranger: PaneArrangerButton {
    PaneArrangerButton(
      layout: grid.layout, focused: focused,
      title: { window.sessionTitle($0) ?? $0 }, select: tabs.focusGridCell,
      apply: { tabs.arrangeGrid(grid.id, layout: $0, focus: $1) },
      closeTitle: "Remove from Grid", closeTab: tabs.removeGridCell)
  }

  var actions: TabActions {
    var actions = TabActions(select: tabs.focusGridCell)
    actions.resizePane = { path, ratio in
      guard let account = tabs.gridAccount else { return }
      tabs.gridLibrary.update(grid.id, in: account) {
        $0.layout = $0.layout.resizing(at: path, to: ratio)
      }
    }
    return actions
  }

  func persistChoices() {
    guard let account = tabs.gridAccount,
      grid.terminalSessions != terminal || grid.showsWorkspace != panel
    else { return }
    tabs.gridLibrary.update(grid.id, in: account) {
      $0.terminalSessions = terminal
      $0.showsWorkspace = panel
    }
  }
}

private final class SessionGridSurface: NativeSlot {
  private let title = NativeSlot(frame: .zero)
  private let arranger = NativeSlot(frame: .zero)
  private let panel = NativeSlot(frame: .zero)
  private let panes = NativeSlot(frame: .zero)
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
    page.persistChoices()
    context.sessionTitle?(page.title, "")
    let control = ContentAction(page.title, in: context) { page.rename(in: context) }
    control.identify("session-grid-name")
    let renameItem = [NativeMenuItem(title: "Rename Grid") { page.rename(in: context) }]
    #if os(macOS)
      control.font = context.font(.headline)
      control.cell?.lineBreakMode = .byTruncatingTail
      control.attachContextMenu { renameItem }
    #else
      control.menu = NativeMenu.makeUIMenu(renameItem)
    #endif
    title.content = control
    arranger.mount(page.arranger, in: context)
    let toggle = ContentAction("Workspace", symbol: "sidebar.right", iconOnly: true, in: context) {
      page.tabs.shownPanel.value.toggle()
    }
    toggle.explain("Toggle Workspace")
    panel.content = toggle
    let requests = keyboardFocusRequests
    let layout = TabSplitView(
      page.cells, shownID: page.focused, split: nil, layout: page.grid.layout,
      actions: page.actions,
      updateContent: { view, cell, local in
        page.show(cell, in: view, context: local, focus: requests[cell.id] ?? 0)
      },
      content: { cell, local in
        let view = WindowPage(frame: .zero)
        page.show(cell, in: view, context: local, focus: requests[cell.id] ?? 0)
        return view
      })
    panes.mount(layout, in: context)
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

extension SessionGridPage {
  fileprivate func show(
    _ cell: SidebarGrid, in view: NativeView, context: NativeViewContext, focus: Int
  ) {
    var values = context
    values.gridComposerFocusRequest = focus
    (view as? WindowPage)?.apply(in: values) {
      guard let chat = window.chat(cell.id) else {
        return WaitingPage(title: "Loading conversation…")
      }
      let terminalAvailable =
        chat.terminals.map { TerminalAdapter.status($0.terminals.harness) != .none } == true
      return GridCellPage(cell: cell, page: self, chat: chat, terminalAvailable: terminalAvailable)
    }
  }

  fileprivate func rename(in context: NativeViewContext) {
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
    let header = SessionGridPaneBar(
      cell: cell, number: page.grid.layout.paneNumbers[cell.id], grid: page.grid.id,
      account: tabs.gridAccount, focused: cell.id == page.focused,
      mode: terminalAvailable ? mode : nil, select: { tabs.focusGridCell(cell.id) },
      switchMode: { mode in
        tabs.focusGridCell(cell.id)
        tabs.setViewMode(mode, for: cell.id)
      }, expand: { tabs.showChat(cell.id) }, remove: { tabs.removeGridCell(cell.id) })
    column.bar.mount(header, in: context)
    if let view = column.main.content, column.conversation === chat.conversation {
      chat.update(view, in: context)
    } else {
      column.conversation = chat.conversation
      column.main.content = chat.makeView(in: context)
    }
    drop.configure(
      account: tabs.gridAccount, grid: page.grid.id, acceptsSessions: page.cells.count < 4,
      move: { tabs.moveGridCell($0, beside: cell.id, edge: $1) },
      split: { tabs.gridSplit($0, beside: cell.id, edge: $1) })
  }

  private final class GridCellSurface: NativeSlot {
    let bar = NativeSlot(frame: .zero)
    let main = NativeSlot(frame: .zero)
    weak var conversation: ConversationStore?

    override init(frame: CGRect) {
      super.init(frame: frame)
      let column = NativeStack(views: [bar])
      column.append(main, share: 1)
      content = column
    }
  }
}

// MARK: - Projects

extension ConnectedServerView {
  func withProjectActions(_ actions: SidebarActions) -> SidebarActions {
    var actions = actions
    let (list, model) = (connection.sessionList, sidebarModel)
    actions.repositoryProjects = repositoryProjectActions()
    actions.createProject = { name, icon, moving in
      Task {
        guard let project = await list.createProject(named: name, icon: icon), let moving else {
          return
        }
        await list.move(moving.id, to: project)
      }
    }
    actions.renameProject = { project, name, icon in
      Task { await list.editProject(ProjectSummary(project), name: name, icon: icon) }
    }
    if connection.pages?.offered?.projectMute == true {
      actions.setProjectMuted = { project, muted in
        Task { await list.setProjectMuted(ProjectSummary(project), muted) }
      }
    }
    actions.deleteProject = { project in
      // As the web, a project whose agents are working asks again before it is deleted.
      Task {
        let summary = ProjectSummary(project)
        guard let working = await list.workingSessions(in: summary) else { return }
        if working > 0 {
          model.projectDeleteRunning = ProjectDeleteRunningRequest(
            project: project, runningCount: working)
        } else {
          await list.deleteProject(summary)
        }
      }
    }
    actions.reorderProjects = { projects in
      Task { await list.saveProjectOrder(projects.map(ProjectSummary.init)) }
    }
    actions.setProjectSort = { sort in
      Task {
        await list.setProjectSortMode(
          sort == .manual ? .manual : .alphabetical, projects: list.projects)
      }
    }
    actions.newSessionInProject = newSession(in:)
    actions.openProjectSettings = openProjectSettings
    return actions
  }

  func newSession(in project: SessionProject) {
    connection.creation()?.pendingProject = ProjectSummary(project)
    selectionBinding.wrappedValue = .newSession
  }

  func openProjectSettings(_ project: SessionProject) {
    guard let store = connection.projectSettings(ProjectSummary(project)) else { return }
    sidebarModel.projectSettings = ProjectSettingsFlow(
      store: store,
      alwaysUseWorktree: UserDefaults.standard.bool(forKey: GitPreferences.alwaysUseWorktreeKey))
  }

  func projectSettingsSheet(_ flow: ProjectSettingsFlow) -> ProjectSettingsPage {
    let (model, list) = (sidebarModel, connection.sessionList)
    return ProjectSettingsPage(flow: flow) {
      ProjectSettingsSheet(
        state: flow.state, draft: flow.draftBinding,
        actions: ProjectSettingsActions(
          save: {
            Task {
              guard await flow.save() else { return }
              await list.loadProjects()
              model.projectSettings = nil
            }
          },
          cancel: { model.projectSettings = nil }, browse: browseProjectFolders))
    }
  }

  // MARK: New Project

  static let sandboxChoicePrefix = "__sandbox__:"

  var newProjectRunChoices: [ProjectRunChoice] {
    guard let pages = connection.pages?.offered, pages.projectRepositoryCreation,
      let catalog = connection.creationStore?.catalog.value
    else { return [] }
    var choices = catalog.hosts.filter { $0.isAvailable && $0.sandboxProvider == nil }
      .map { ProjectRunChoice(id: $0.hostId, title: $0.name) }
    if pages.managedSandboxes {
      choices += sandboxProviderOptions(catalog: catalog).map {
        ProjectRunChoice(
          id: Self.sandboxChoicePrefix + ($0.provider ?? ""), title: $0.label, isSandbox: true)
      }
    }
    return choices
  }

  static func runTarget(_ choiceID: String) -> ProjectRunTarget {
    guard choiceID.hasPrefix(sandboxChoicePrefix) else { return .host(hostId: choiceID) }
    let provider = String(choiceID.dropFirst(sandboxChoicePrefix.count))
    return .sandbox(provider: provider.isEmpty ? nil : provider)
  }

  func repositoryProjectActions() -> ProjectCreationActions {
    var actions = ProjectCreationActions()
    guard connection.pages?.offered?.projectRepositoryCreation == true else { return actions }
    let (connection, sandboxes) = (connection, connection.sandboxes())
    actions.create = { name, icon, draft in
      guard let target = draft.targetID else { return "Choose where to run the repository." }
      let made = await connection.sessionList.createRepositoryProject(
        RepositoryProjectRequest(
          name: name, icon: icon, target: Self.runTarget(target), url: draft.url,
          branch: draft.branch, destination: draft.destination))
      return if case .failure(let error) = made { error.message } else { nil }
    }
    actions.createFolderProject = { name, icon, draft in
      let made = await connection.sessionList.createFolderProject(
        FolderProjectRequest(
          name: name, icon: icon, hostId: draft.namesHost ? draft.targetID : nil,
          workspace: draft.workspace.isEmpty ? nil : draft.workspace))
      return if case .failure(let error) = made { error.message } else { nil }
    }
    actions.createFolder = { hostID, name in
      await connection.sessionList.createProjectFolder(hostID: hostID, name: name)
        .mapError(FolderBrowseError.init)
    }
    actions.browse = browseProjectFolders
    actions.problem = { projectRepositoryProblem(url: $0, branch: $1) }
    actions.repositoryPicker = { repos in
      var choices = SandboxChoices()
      choices.repos = repos
      var state = choices.repositoriesState(
        connection.creationStore?.catalog.value, sandboxes: sandboxes)
      state.maxRepos = 1
      return state
    }
    actions.repositoryPickerActions = { SandboxChoices.repositoryActions(sandboxes, set: $0) }
    actions.cloneDestination = { defaultCloneDestination(url: $0) }
    actions.loadChoices = {
      Task {
        if let creation = connection.creation(), creation.catalog.value == nil {
          await creation.loadCatalog()
        }
        if let sandboxes, connection.creationStore?.catalog.value?.githubConnection == true {
          await sandboxes.loadGithubRepos()
        }
      }
    }
    return actions
  }

  func browseProjectFolders(hostID: String, path: String?) async
    -> Result<FolderListing, FolderBrowseError>
  {
    guard let creation = connection.creation() else {
      return .failure(FolderBrowseError(message: "Connect to a server first."))
    }
    return await creation.directory(hostID: hostID, path: path).mapError(FolderBrowseError.init)
  }
}

extension ProjectSettingsSheet: PageContent {}

struct ProjectSettingsPage: PageAdapter {
  let flow: ProjectSettingsFlow
  let makeSheet: () -> ProjectSettingsSheet
  var local: Void = ()
  var identity: AnyHashable { flow.id }

  func render(in page: PageAdapterContent<Self>) {
    page.load("settings", key: flow.id) { await flow.load() }
    page.show(makeSheet())
  }
}
