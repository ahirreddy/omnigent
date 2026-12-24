import CoreGraphics
public import Foundation
import OSLog
import Observation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// The servers a window's sidebar switcher offers, and what switching does.
public struct ServerSwitching {
  /// Known servers (default, recent and the organization's), the current one included or not.
  public var servers: [URL]
  /// Moves this window to `url`.
  public var switchTo: @MainActor (URL) -> Void
  /// Connects another server.
  public var addServer: @MainActor () -> Void
  /// Opens server settings.
  public var openSettings: (@MainActor () -> Void)?
  /// The servers among `servers` that the user's organization provides.
  public var organizationServers: [URL]

  /// Creates the switcher.
  public init(
    servers: [URL], organizationServers: [URL] = [], switchTo: @escaping @MainActor (URL) -> Void,
    addServer: @escaping @MainActor () -> Void, openSettings: (@MainActor () -> Void)? = nil
  ) {
    self.servers = servers
    self.organizationServers = organizationServers
    self.switchTo = switchTo
    self.addServer = addServer
    self.openSettings = openSettings
  }

  var choices: [ServerChoice] {
    let organization = Set(organizationServers.map { ServerChoice.normalizedID($0.absoluteString) })
    var seen = Set<String>()
    return servers.compactMap { url in
      let id = ServerChoice.normalizedID(url.absoluteString)
      guard seen.insert(id).inserted else { return nil }
      return ServerChoice(
        id: id,
        name: ExecutionContext.serverDisplayName(name: nil, baseURL: url.absoluteString),
        url: url.absoluteString, isConnected: false, isOrganization: organization.contains(id))
    }
  }
}

extension ServerChoice {
  nonisolated static func normalizedID(_ url: String) -> String { normalizedServerURL(url) }
}

@Observable
final class SidebarModel {
  let paletteMatches = PaletteSessionMatches()
  var display = SidebarDisplayDefaults.load()
  var savedViews = SidebarSavedViewStore.shared
  var savedViewName = ""
  var namingViewFor: String?
  var deletedView: DeletedSidebarView?
  let groupSorts: SidebarGroupSortStore
  var undo: SidebarUndo?
  var projectSettings: ProjectSettingsFlow?
  let fork = ForkFlow()
  var share: ShareStore?
  var archiveRequest: ArchiveWorktreeRequest?
  var archiveRunningRequest: ArchiveRunningRequest?
  var projectDeleteRunning: ProjectDeleteRunningRequest?
  var renamingFromTab: OmnigentUIComponents.SessionSummary?
  var renameText = ""
  let families: SidebarFamilyDisclosures
  var nestPicker: NestPickerFlow?

  init(
    groupSorts: SidebarGroupSortStore = SidebarGroupSortStore(),
    families: SidebarFamilyDisclosures = .shared
  ) {
    self.groupSorts = groupSorts
    self.families = families
  }

  func askToRename(tabID: String, tabs: SessionTabGroups, list: SessionListStore) {
    guard let id = tabs.tab(tabID)?.sessionID, let summary = list.session(id) else { return }
    renameText = summary.title
    renamingFromTab = OmnigentUIComponents.SessionSummary(summary)
  }
}

// MARK: Actions

extension ConnectedServerView {
  var signOutAccount: SignedInAccount? {
    guard case .connected(server: let account) = session.signIn.state.phase, account.canSignOut
    else { return nil }
    return account
  }

  var searchBinding: NativeValue<String> {
    let list = connection.sessionList
    return NativeValue(get: { list.searchText }, set: { list.searchText = $0 })
  }

  var sidebarGroupingEnabled: Bool { connection.pages?.sidebarGroupingEnabled != false }

  var sidebarActions: SidebarActions {
    let model = sidebarModel
    var actions = SidebarActions(
      sessions: sessionListActions,
      setDisplay: { setDisplay($0) },
      setQuickFilter: { setQuickFilter($0) },
      undo: { banner in
        if case .deletedView = banner.kind, let deleted = model.deletedView,
          savedViewAccount == deleted.account
        {
          if !model.savedViews.save(deleted.view, in: deleted.account, at: deleted.index) {
            let problem =
              model.savedViews.problem(deleted.view.name, in: deleted.account)
              ?? "Couldn’t restore this view."
            connection.sessionList.reportFailure(.InvalidState(message: problem))
          }
          model.deletedView = nil
          return
        }
        guard let undo = model.undo else { return }
        model.undo = nil
        edit(undo.inverse, recordUndo: false)
        if let warning = undo.lostWorktreeWarning(now: .now) {
          connection.sessionList.reportFailure(.InvalidState(message: warning))
        }
      },
      dismissUndo: {
        model.undo = nil
        model.deletedView = nil
      },
      viewArchived: { setDisplay(model.display.with(show: .archived)) })
    actions.savedViews = savedViewActions
    if let serverSwitching {
      actions.switchServer = { choice in
        if let url = URL(string: choice.url) { serverSwitching.switchTo(url) }
      }
      actions.addServer = serverSwitching.addServer
      actions.openServerSettings = serverSwitching.openSettings
    }
    if signOutAccount != nil {
      let signIn = session.signIn.actions
      actions.signOut = { signIn.signOut() }
    }
    actions.setArchivedMany = { sessions, archived in
      requestArchive(sessions.map(\.id), archived: archived)
    }
    let list = connection.sessionList
    actions.moveMany = { sessions, project in
      move(sessions.map(\.id), to: project.map(ProjectSummary.init))
    }
    actions.canMoveTogether = { sessions in
      sessionsCanMoveTogether(sessions: sessions.compactMap { list.session($0.id) })
    }
    actions.setFamilyCollapsed = { key, collapsed in
      // This action can outlive the first snapshot of a reconnecting sidebar.
      let account = disclosureAccount
      if collapsed {
        model.families[account].insert(key)
      } else {
        model.families[account].remove(key)
      }
    }
    actions.creatorLookup = SidebarAdapter.creatorLookup(connection)
    actions.dropSession = drop
    actions.retryPages = connection.reloadOfferedPages
    actions.live = SidebarAdapter.live(connection.sessionList, pages: connection.pages)
    let paging = connection.sessionList.paging
    actions.loadMoreSessions = paging.loadMore
    actions.loadProjectPage = { paging.loadProject(ProjectSummary($0)) }
    actions.setOpenProjects = paging.setOpenFolders
    actions.deleteGrid = session.tabs.deleteGrid
    actions = withProjectActions(actions)
    if sidebarGroupingEnabled { return withGroupSortActions(actions) }
    actions.setDisplay = nil
    return actions
  }

  func paletteRow(_ id: String) -> SidebarRowContent? {
    sidebarModel.paletteMatches.row(id, connection: connection)
  }

  var sessionListActions: SessionListActions {
    let (list, connection, session) = (connection.sessionList, connection, session)
    let (server, selection) = (connection.connectedServer, selectionBinding)
    let deleteSession: @MainActor (OmnigentUIComponents.SessionSummary, Bool) -> Void = {
      summary, deleteBranch in
      let automation = deletedAutomation(summary)
      removeSession(summary.id) {
        await list.delete($0, deleteBranch: deleteBranch, automation: automation)
      }
    }
    let openNewWindow: (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)? =
      if let open = openInNewWindow { { open($0.id) } } else { nil }
    var actions = SessionListActions(
      setPinned: { edit(.pin($0.id, $1)) },
      setArchived: { requestArchive([$0.id], archived: $1) },
      rename: { rename($0.id, to: $1) },
      setUnread: { summary, unread in Task { await list.setUnread(summary.id, unread) } },
      share: shareAction, fork: { beginSidebarFork($0.id) },
      moveToProject: { move($0.id, to: $1.map(ProjectSummary.init)) },
      stop: { summary in Task { await list.stop(summary.id) } },
      delete: { deleteSession($0, false) },
      leave: { removeSession($0.id) { await list.leave($0) } },
      openInNewWindow: openNewWindow,
      webURL: { SidebarAdapter.webURL(server: server, sessionID: $0.id) },
      newSession: { selection.wrappedValue = .newSession },
      retry: {
        if connection.isOffline { session.reconnect() } else { connection.refreshSessions() }
      })
    actions.deleteWithBranch = deleteSession
    let offered = connection.pages?.offered
    actions.deletesSourceAutomations = offered?.automations == true
    actions.isUnread = list.isUnread
    actions.hasUnseenWhileMuted = { [connection] in connection.mutedUnseenIDs.contains($0) }
    // An older server would show the mute to every collaborator, so it is offered only where
    // the server keeps it per viewer.
    if offered?.sessionMute == true { actions.setMuted = { setMuted($0.id, $1) } }
    let nested = NestedAgentGate.offered(connection)
    if nested { actions.addNestedAgent = { addNestedAgent(beside: $0.id) } }
    actions.deleteNestedDraft = { deleteNestedDraft(rowID: $0.id) }
    if offered?.sessionNestMoves == true {
      actions.moveToNest = { moveToNest($0.id, destination: $1?.id) }
      actions.canJoinNests = nested
      actions.searchNests = openNestPicker(for:)
    }
    // Split view holds two tabs of one session; another session goes beside it in a window
    // (Open in New Window), so the rows offer no Open in Split View.
    actions.shareUnavailableReason = shareUnavailableReason
    actions.createAutomation = AutomationsAdapter.createFromSession(
      connection, matches: sidebarModel.paletteMatches
    ) { selection.wrappedValue = .automations }
    let matches = sidebarModel.paletteMatches
    actions.offersCreateAutomation = {
      AutomationsAdapter.offersAutomation(
        from: matches.record($0.id, connection: connection, includingActivity: false))
    }
    actions.forkUnavailableReason = {
      matches.record($0.id, connection: connection, includingActivity: false)
        .flatMap(forkUnavailableReason(source:))
    }
    configureGridMenu(&actions)
    return actions
  }

  func setDisplay(_ options: SessionDisplayOptions) {
    let list = connection.sessionList
    if options.show == .archived {
      list.filter = .archived
    } else if sidebarModel.display.show == .archived {
      list.filter = .all
    }
    sidebarModel.display = options
    SidebarDisplayDefaults.save(options)
  }

  func setQuickFilter(_ filter: OmnigentUIComponents.SessionFilter?) {
    let model = sidebarModel
    if model.display.show == .archived { setDisplay(model.display.with(show: .all)) }
    connection.sessionList.filter = filter ?? .all
  }

  func showInPlace(_ sessionID: String) { selectionBinding.wrappedValue = .session(sessionID) }

  func navigation(from id: String) -> SessionCommandActions {
    guard connection.sessionList.hasSeveralVisible else { return SessionCommandActions() }
    var actions = SessionCommandActions()
    actions.previousSession = { stepSession(from: id, by: -1) }
    actions.nextSession = { stepSession(from: id, by: 1) }
    return actions
  }

  private func stepSession(from id: String, by offset: Int) {
    if let target = SidebarNavigationOrder.step(
      from: id, by: offset, in: SidebarNavigationOrder.sessionIDs(sidebarState))
    {
      showInPlace(target)
    }
  }

  var recentSessionsSwitching: RecentSessionsSwitching {
    // The open session is read when Control-Tab is pressed, so a page change doesn't render
    // the window again.
    let tabs = session.tabs
    return RecentSessionsSwitching(
      connection: connection, active: { tabs.currentSessionID }, visited: { tabs.recentSessions },
      sidebarOrder: { SidebarNavigationOrder.sessionIDs(sidebarState) }, open: showInPlace)
  }

  func openNumberedSession(_ index: Int) {
    let numbered = SidebarNavigationOrder.numberedIDs(sidebarState)
    if numbered.indices.contains(index) { showInPlace(numbered[index]) }
  }

  func report() {
    connection.setView(sessionID: session.tabs.viewedSessionID, focused: isWindowFocused)
  }

  // MARK: Fork from the sidebar

  var sidebarForkPresented: NativeValue<Bool> {
    let flow = sidebarModel.fork
    return NativeValue(get: { flow.viewState != nil }, set: { if !$0 { flow.cancel() } })
  }

  var sidebarForkActions: ForkActions {
    let (flow, tabs, list) = (sidebarModel.fork, session.tabs, connection.sessionList)
    return flow.actions(
      open: { tabs.showChat($0) },
      report: { list.reportFailure(.InvalidState(message: $0)) })
  }

  func beginSidebarFork(_ sessionID: String) {
    let connection = connection
    guard let source = sidebarModel.paletteMatches.record(sessionID, connection: connection) else {
      return
    }
    if let reason = forkUnavailableReason(source: source) {
      connection.sessionList.reportFailure(.InvalidState(message: reason))
      return
    }
    let flow = sidebarModel.fork
    Task {
      await flow.begin(
        ForkContext(source: source, upToResponseID: nil, kind: .session),
        requests: session.forkRequests,
        route: ForkResultRoute(
          open: { [tabs = session.tabs] in tabs.showChat($0) },
          report: { connection.sessionList.reportFailure(.InvalidState(message: $0)) }),
        makeStore: { connection.makeForkStore() })
    }
  }

  // MARK: Sidebar Edits

  func runWithRetry(
    _ title: String, operation: @escaping @MainActor () async -> Bool,
    retry: @escaping @MainActor () -> Void
  ) {
    let list = connection.sessionList
    Task { if !(await operation()) { list.offerRetry(title, retry) } }
  }

  func drop(_ session: OmnigentUIComponents.SessionSummary, _ action: SidebarDropAction) {
    runWithRetry(
      Self.failureTitle(of: action), operation: { await carryOut(action, on: session.id) },
      retry: { drop(session, action) })
  }

  private func carryOut(_ action: SidebarDropAction, on sessionID: String) async -> Bool {
    let list = connection.sessionList
    switch action {
    case .move(let project, let unpin):
      guard await list.move(sessionID, to: ProjectSummary(project)) else { return false }
      return unpin ? await list.setPinned(sessionID, false) : true
    case .ungroup(let unpin):
      guard await list.move(sessionID, to: nil) else { return false }
      return unpin ? await list.setPinned(sessionID, false) : true
    case .pin(let target?): return await list.movePin(sessionID, slotOf: target)
    case .pin(nil): return await list.setPinned(sessionID, true)
    case .unpin: return await list.setPinned(sessionID, false)
    case .none: return true
    }
  }

  static func failureTitle(of action: SidebarDropAction) -> String {
    switch action {
    case .move, .ungroup, .none: "Could Not Move the Session"
    case .pin: "Could Not Pin the Session"
    case .unpin: "Could Not Unpin the Session"
    }
  }

  func deletedAutomation(_ summary: OmnigentUIComponents.SessionSummary) -> String? {
    connection.pages?.offered?.automations == true ? summary.automationSourceID : nil
  }

  func removeSession(
    _ sessionID: String, _ operation: @escaping @MainActor (String) async -> Bool
  ) {
    let tabs = session.tabs
    Task { if await operation(sessionID) { tabs.removeSessions([sessionID]) } }
  }

  func rename(_ sessionID: String, to title: String) {
    let list = connection.sessionList
    runWithRetry(
      "Could Not Rename the Session", operation: { await list.rename(sessionID, to: title) },
      retry: { rename(sessionID, to: title) })
  }

  func setMuted(_ sessionID: String, _ muted: Bool) {
    let list = connection.sessionList
    runWithRetry(
      muted ? "Could Not Mute the Session" : "Could Not Unmute the Session",
      operation: { await list.setMuted(sessionID, muted) },
      retry: { setMuted(sessionID, muted) })
  }

  func move(_ sessionID: String, to project: ProjectSummary?) {
    let list = connection.sessionList
    runWithRetry(
      "Could Not Move the Session", operation: { await list.move(sessionID, to: project) },
      retry: { move(sessionID, to: project) })
  }

  func moveToNest(_ sessionID: String, destination: String?) {
    let list = connection.sessionList
    if let destination {
      collapsedFamilies = SidebarNavigationOrder.reveal(destination, in: sidebarState)
    }
    runWithRetry(
      "Could Not Move the Session",
      operation: { await list.moveToNest(sessionID, destinationID: destination) },
      retry: { moveToNest(sessionID, destination: destination) })
  }

  func move(_ sessionIDs: [String], to project: ProjectSummary?) {
    let list = connection.sessionList
    runWithRetry(
      "Could Not Move the Sessions",
      operation: { await list.move(sessionIDs, to: project).isEmpty },
      retry: { move(sessionIDs, to: project) })
  }

  func edit(
    _ change: SidebarUndo.Change, recordUndo: Bool = true, deletingWorktrees: Set<String> = []
  ) {
    let (list, model) = (connection.sessionList, sidebarModel)
    // The worktree grace counts from the click, so the bar never outlasts the server's.
    let undo = SidebarUndo(change: change, removesWorktrees: !deletingWorktrees.isEmpty)
    if recordUndo { model.undo = undo }
    Task {
      let refused: [String] =
        switch change {
        case .pin(let id, let pinned): await list.setPinned(id, pinned) ? [] : [id]
        case .archive(let ids, let archived):
          await archive(ids, archived, deletingWorktrees: deletingWorktrees)
        }
      guard !refused.isEmpty else { return }
      if model.undo?.id == undo.id { model.undo = nil }
      list.offerRetry(change.failureTitle(refused: refused.count)) {
        edit(
          change.limited(to: refused), recordUndo: recordUndo,
          deletingWorktrees: deletingWorktrees.intersection(refused))
      }
    }
  }

  private func archive(
    _ ids: [String], _ archived: Bool, deletingWorktrees: Set<String>
  ) async -> [String] {
    let (list, tabs) = (connection.sessionList, session.tabs)
    let shown = tabs.page
    let left = archived && tabs.showAway(from: Set(ids))
    let landed = tabs.page
    let refused = await list.setArchived(ids, archived, deletingWorktrees: deletingWorktrees)
    if archived {
      // A refused session keeps its tabs, and so does one restored before its archive was sent.
      let gone = ids.filter { !refused.contains($0) && list.session($0)?.isArchived != false }
      tabs.removeSessions(Set(gone))
    }
    if left, tabs.page == landed, let shownID = shown?.sessionID, refused.contains(shownID) {
      tabs.show(shown)
    }
    return ids.filter(refused.contains)
  }

  // MARK: Row Actions

  func presentSidebarAlerts(in context: NativeViewContext) {
    let model = sidebarModel
    let handled =
      context.archiveRunningPrompt(model.binding(\.archiveRunningRequest)) {
        requestArchive($0.sessionIDs, archived: true, confirmedRunning: true)
      }
      || context.projectDeleteRunningPrompt(model.binding(\.projectDeleteRunning)) { project in
        Task { await connection.sessionList.deleteProject(ProjectSummary(project)) }
      }
      || context.archiveWorktreePrompt(model.binding(\.archiveRequest), choose: archiveAnswered)
    if !handled {
      context.sessionRenamePrompt(
        model.binding(\.renamingFromTab), text: model.binding(\.renameText)
      ) { rename($0.id, to: $1) }
    }
  }

  func requestArchive(_ sessionIDs: [String], archived: Bool, confirmedRunning: Bool = false) {
    guard archived else {
      edit(.archive(sessionIDs, false))
      return
    }
    let rows = sessionIDs.compactMap {
      sidebarModel.paletteMatches.record($0, connection: connection)
    }
    let running = rows.count(where: Self.isWorking)
    if running > 0, !confirmedRunning {
      sidebarModel.archiveRunningRequest = ArchiveRunningRequest(
        sessionIDs: sessionIDs, runningCount: running)
      return
    }
    let worktrees = Set(rows.filter { $0.configuration?.gitBranch != nil }.map(\.id))
    let decision = ArchiveWorktreeDecision.resolve(
      worktreeSessionIDs: worktrees,
      cleanupSupported: connection.pages?.offered?.archiveWorktreeCleanup == true,
      preference: UserDefaults.standard.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey))
    switch decision {
    case .archive(let deleting): edit(.archive(sessionIDs, true), deletingWorktrees: deleting)
    case .ask(let worktreeIDs):
      sidebarModel.archiveRequest = ArchiveWorktreeRequest(
        sessionIDs: sessionIDs, worktreeSessionIDs: worktreeIDs)
    }
  }

  static func isWorking(_ sessionID: String, list: SessionListStore) -> Bool {
    list.session(sessionID).map(isWorking) ?? false
  }

  private static func isWorking(_ session: OmnigentCoreFFI.SessionSummary) -> Bool {
    session.status == .running || session.status == .needsResponse
      || session.pendingRequests > 0 || session.backgroundWorkRunning
  }

  func archiveAnswered(_ request: ArchiveWorktreeRequest, delete: Bool, remember: Bool) {
    if remember {
      UserDefaults.standard.set(
        delete ? "true" : "false", forKey: GitPreferences.deleteWorktreesOnArchiveKey)
    }
    edit(
      .archive(request.sessionIDs, true),
      deletingWorktrees: delete ? request.worktreeSessionIDs : [])
  }

  var shareAction: (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)? {
    guard ShareAdapter.offered(connection.pages?.offered) else { return nil }
    let (connection, model) = (connection, sidebarModel)
    return { summary in
      guard let store = connection.share(sessionID: summary.id) else { return }
      model.share = store
      Task { await store.load() }
    }
  }

  var shareUnavailableReason: String? { ShareAdapter.unavailableReason(connection.pages?.offered) }

  func sidebarShareSheet(_ store: ShareStore) -> ShareSheet {
    ShareSheet(
      state: ShareAdapter.state(
        store,
        link: SidebarAdapter.webURL(
          server: connection.connectedServer, sessionID: store.sessionID)),
      actions: ShareAdapter.actions(store, openAutomation: openAutomationSharing)
    ) { sidebarModel.share = nil }
  }
}

extension SidebarModel {
  func binding<Value>(_ field: ReferenceWritableKeyPath<SidebarModel, Value>) -> NativeValue<Value>
  {
    NativeValue(get: { self[keyPath: field] }, set: { self[keyPath: field] = $0 })
  }
}

// MARK: - Sidebar Effects

extension NestPickerSheet: PageContent {}
extension ShareSheet: PageContent {}

final class ConnectedSidebarEffects {
  private var polling: InboxFeedsPolling?
  private let drafts = NativeObservation()
  private let groups = NativeObservation()
  private let forms = NativeObservation()
  private let alerts = NativeObservation()
  private let presentation = PageAdapterSheet()
  private weak var connection: ConnectionStore?
  private weak var model: SidebarModel?
  private var groupAccount: String?
  private var savedAccount: String?

  func update(_ window: ConnectedServerView) {
    let source = window.sidebarModel
    if source !== model || connection !== window.connection {
      stop()
      model = source
      connection = window.connection
      polling = InboxFeedsPolling(connection: window.connection)
      NestedDraftRetirement(connection: window.connection).observe(drafts)
      savedAccount = window.savedViewAccount
    }
    if groupAccount != window.groupSortAccount {
      groupAccount = window.groupSortAccount
      window.groupSortPruning.observe(groups)
    }
    let context = window.context
    forms.observe { [weak self] in self?.showForm(from: window, in: context) }
    alerts.observe { window.presentSidebarAlerts(in: context) }
  }

  func stop() {
    for observation in [groups, drafts, forms, alerts] { observation.cancel() }
    polling = nil
    presentation.dismiss()
    groupAccount = nil
    savedAccount = nil
    model = nil
    connection = nil
  }

  private func showForm(from window: ConnectedServerView, in context: NativeViewContext) {
    let source = window.sidebarModel
    let account = window.savedViewAccount
    if savedAccount != account {
      source.namingViewFor = nil
      source.deletedView = nil
      savedAccount = account
    }
    func present<Content: PageContent>(
      _ content: Content, id: AnyHashable, _ title: String, _ width: CGFloat, _ height: CGFloat,
      onDismiss: @escaping @MainActor () -> Void
    ) {
      presentation.show(
        content, id: id, layout: (title, CGSize(width: width, height: height)), in: context,
        onDismiss: onDismiss)
    }
    if let account, account == source.namingViewFor {
      present(
        SidebarSavedViewPrompt(model: source, account: account), id: account,
        "Save Sidebar View", 360, 154
      ) { if source.namingViewFor == account { source.namingViewFor = nil } }
    } else if let flow = source.projectSettings {
      present(window.projectSettingsSheet(flow), id: flow.id, "Project Settings", 540, 610) {
        if source.projectSettings === flow { source.projectSettings = nil }
      }
    } else if let flow = source.nestPicker {
      present(window.nestPickerSheet(flow), id: ObjectIdentifier(flow), "Move Session", 450, 540) {
        flow.close()
        if source.nestPicker === flow { source.nestPicker = nil }
      }
    } else if let share = source.share {
      present(
        window.sidebarShareSheet(share), id: ObjectIdentifier(share), "Share this session",
        550, 570
      ) { if source.share === share { source.share = nil } }
    } else {
      presentation.dismiss()
    }
  }
}
