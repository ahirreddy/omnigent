public import Foundation
import OSLog
import Observation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// The servers a window's sidebar switcher offers, and what switching does. The host owns the
/// windows, so it decides how a window moves to another server.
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
  /// - Parameters:
  ///   - servers: Known servers.
  ///   - organizationServers: Those the organization provides ("Provided by your organization").
  ///   - switchTo: Moves the window.
  ///   - addServer: Connects another server.
  ///   - openSettings: Opens server settings.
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

  /// The switcher's rows, one per server, ids normalized so the current server matches.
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
  /// A server's id: its URL, lowercased, without a trailing slash.
  static func normalizedID(_ url: String) -> String {
    var text = url.lowercased()
    while text.hasSuffix("/") { text.removeLast() }
    return text
  }
}

/// The sidebar's state that outlives a view update: display options, the undo banner, and the
/// fork, share and archive-worktree dialogs.
@Observable
final class SidebarModel {
  let paletteMatches = PaletteSessionMatches()
  var display = SidebarDisplayDefaults.load()
  var savedViews = SidebarSavedViewStore.shared
  var savedViewName = ""
  var namingViewFor: String?
  var deletedView: DeletedSidebarView?
  /// How Pinned and each project sort their sessions, per server.
  let groupSorts: SidebarGroupSortStore
  var undo: SidebarUndo?
  /// The open Project settings sheet.
  var projectSettings: ProjectSettingsFlow?
  let fork = ForkFlow()
  /// The session a row's Share opened.
  var share: ShareStore?
  /// An archive waiting on whether to delete worktrees.
  var archiveRequest: ArchiveWorktreeRequest?
  /// An archive waiting on a confirmation that working agents stop.
  var archiveRunningRequest: ArchiveRunningRequest?
  /// A project delete waiting on a confirmation that working agents stop.
  var projectDeleteRunning: ProjectDeleteRunningRequest?
  /// The session a chat tab's menu is renaming.
  var renamingFromTab: OmnigentUIComponents.SessionSummary?
  var renameText = ""
  /// Family disclosures shared by windows showing the same account.
  let families: SidebarFamilyDisclosures
  /// The open Nests picker's search.
  var nestPicker: NestPickerFlow?

  init(
    groupSorts: SidebarGroupSortStore = SidebarGroupSortStore(),
    families: SidebarFamilyDisclosures = .shared
  ) {
    self.groupSorts = groupSorts
    self.families = families
  }

  /// Asks for a new title for a chat tab's session, as the session menu does.
  func askToRename(tabID: String, tabs: SessionTabGroups, list: SessionListStore) {
    guard let id = tabs.tab(tabID)?.sessionID, let summary = list.session(id) else { return }
    renameText = summary.title
    renamingFromTab = OmnigentUIComponents.SessionSummary(summary)
  }
}

// MARK: Actions

extension ConnectedServerView {
  /// The connected account when it can sign out: the sidebar's footer and Sign Out show only then.
  var signOutAccount: SignedInAccount? {
    guard case .connected(server: let account) = session.signIn.state.phase, account.canSignOut
    else { return nil }
    return account
  }

  /// The sidebar's search field, which the core matches.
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
    actions.dropSession = { session, action in drop(session, action) }
    actions.retryPages = { connection.reloadOfferedPages() }
    actions.live = SidebarAdapter.live(connection.sessionList, pages: connection.pages)
    let paging = connection.sessionList.paging
    actions.loadMoreSessions = { paging.loadMore() }
    actions.loadProjectPage = { project in paging.loadProject(ProjectSummary(project)) }
    actions.setOpenProjects = { folderIDs in paging.setOpenFolders(folderIDs) }
    actions.deleteGrid = { [tabs = session.tabs] in tabs.deleteGrid($0) }
    actions = withProjectActions(actions)
    if sidebarGroupingEnabled { return withGroupSortActions(actions) }
    actions.setDisplay = nil
    return actions
  }

  func paletteRow(_ id: String) -> SidebarRowContent? {
    sidebarModel.paletteMatches.row(id, connection: connection)
  }

  var sessionListActions: SessionListActions {
    let list = connection.sessionList
    let connection = connection
    let session = session
    let server = connection.connectedServer
    let selection = selectionBinding
    var openInWindow: (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)?
    if let open = openInNewWindow {
      openInWindow = { summary in open(summary.id) }
    }
    var actions = SessionListActions(
      setPinned: { summary, pinned in edit(.pin(summary.id, pinned)) },
      setArchived: { summary, archived in requestArchive([summary.id], archived: archived) },
      rename: { summary, title in rename(summary.id, to: title) },
      setUnread: { summary, unread in Task { await list.setUnread(summary.id, unread) } },
      share: shareAction,
      fork: { summary in beginSidebarFork(summary.id) },
      moveToProject: { summary, project in
        move(summary.id, to: project.map(ProjectSummary.init))
      },
      stop: { summary in Task { await list.stop(summary.id) } },
      delete: { summary in
        let automation = deletedAutomation(summary)
        removeSession(summary.id) { await list.delete($0, automation: automation) }
      },
      leave: { summary in removeSession(summary.id) { await list.leave($0) } },
      openInNewWindow: openInWindow,
      webURL: { SidebarAdapter.webURL(server: server, sessionID: $0.id) },
      newSession: { selection.wrappedValue = .newSession },
      retry: {
        if connection.isOffline { session.reconnect() } else { connection.refreshSessions() }
      })
    actions.deleteWithBranch = { summary, deleteBranch in
      let automation = deletedAutomation(summary)
      removeSession(summary.id) {
        await list.delete($0, deleteBranch: deleteBranch, automation: automation)
      }
    }
    actions.deletesSourceAutomations = connection.pages?.offered?.automations == true
    actions.isUnread = { list.isUnread($0) }
    actions.hasUnseenWhileMuted = { [connection] in connection.mutedUnseenIDs.contains($0) }
    // An older server would show the mute to every collaborator, so it is offered only where
    // the server keeps it per viewer.
    if connection.pages?.offered?.sessionMute == true {
      actions.setMuted = { summary, muted in setMuted(summary.id, muted) }
    }
    if NestedAgentGate.offered(connection) {
      actions.addNestedAgent = { addNestedAgent(beside: $0.id) }
    }
    actions.deleteNestedDraft = { deleteNestedDraft(rowID: $0.id) }
    if connection.pages?.offered?.sessionNestMoves == true {
      actions.moveToNest = { summary, destination in
        moveToNest(summary.id, destination: destination?.id)
      }
      actions.canJoinNests = NestedAgentGate.offered(connection)
      actions.searchNests = { openNestPicker(for: $0) }
    }
    // Split view holds two tabs of one session; another session goes beside it in a window
    // (Open in New Window), so the rows offer no Open in Split View.
    actions.shareUnavailableReason = shareUnavailableReason
    actions.createAutomation = AutomationsAdapter.createFromSession(
      connection, matches: sidebarModel.paletteMatches
    ) {
      selection.wrappedValue = .automations
    }
    let matches = sidebarModel.paletteMatches
    actions.offersCreateAutomation = { summary in
      AutomationsAdapter.offersAutomation(
        from: matches.record(summary.id, connection: connection, includingActivity: false))
    }
    actions.forkUnavailableReason = { summary in
      matches.record(summary.id, connection: connection, includingActivity: false).flatMap {
        forkUnavailableReason(source: $0)
      }
    }
    configureGridMenu(&actions)
    return actions
  }

  /// Saves the display options; Show > Archived is the archived list.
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

  /// A quick filter leaves the archived list.
  func setQuickFilter(_ filter: OmnigentUIComponents.SessionFilter?) {
    let model = sidebarModel
    if model.display.show == .archived { setDisplay(model.display.with(show: .all)) }
    connection.sessionList.filter = filter ?? .all
  }

  /// Previous and Next Session, and the pinned-session shortcuts, show the session's tabs.
  func showInPlace(_ sessionID: String) {
    selectionBinding.wrappedValue = .session(sessionID)
  }

  /// Previous and next session in the sidebar's order, wrapping at the ends as on the web. The
  /// order is read when the key is pressed, so a list update doesn't republish the menus.
  func navigation(from id: String) -> SessionCommandActions {
    guard connection.sessionList.hasSeveralVisible else { return SessionCommandActions() }
    var actions = SessionCommandActions()
    actions.previousSession = { stepSession(from: id, by: -1) }
    actions.nextSession = { stepSession(from: id, by: 1) }
    return actions
  }

  private func stepSession(from id: String, by offset: Int) {
    let order = SidebarNavigationOrder.sessionIDs(sidebarState)
    if let target = SidebarNavigationOrder.step(from: id, by: offset, in: order) {
      showInPlace(target)
    }
  }

  /// Control-Tab's recent-sessions switcher, opening its choice in place.
  var recentSessionsSwitching: RecentSessionsSwitching {
    // The open session is read when Control-Tab is pressed, so a page change doesn't render
    // the window again.
    let tabs = session.tabs
    return RecentSessionsSwitching(
      connection: connection, active: { tabs.currentSessionID }, visited: { tabs.recentSessions },
      sidebarOrder: { SidebarNavigationOrder.sessionIDs(sidebarState) }, open: showInPlace)
  }

  /// Control-Command-digit: the session at `index` among the sidebar's rows on screen.
  func openNumberedSession(_ index: Int) {
    let numbered = SidebarNavigationOrder.numberedIDs(sidebarState)
    guard numbered.indices.contains(index) else { return }
    showInPlace(numbered[index])
  }

  func report() {
    connection.setView(sessionID: session.tabs.viewedSessionID, focused: isWindowFocused)
  }
}

// MARK: Fork from the sidebar

extension ConnectedServerView {
  var sidebarForkPresented: NativeValue<Bool> {
    let flow = sidebarModel.fork
    return NativeValue(get: { flow.viewState != nil }, set: { if !$0 { flow.cancel() } })
  }

  /// The fork shows in the window, with its chat.
  var sidebarForkActions: ForkActions {
    let flow = sidebarModel.fork
    let tabs = session.tabs
    let list = connection.sessionList
    return flow.actions(
      open: { tabs.showChat($0) },
      report: { list.reportFailure(.InvalidState(message: $0)) })
  }

  /// Opens the fork sheet for a whole session, when this app can fork it.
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
}

// MARK: - Sidebar Edits

/// The sidebar's edits of a session: a drop, a rename, a move, a pin, an archive, a delete. Each
/// shows at the click; one the server refuses is taken back and shows in the list's alert.
extension ConnectedServerView {
  /// Carries out a sidebar drag: pins into a slot, or files into or out of a project, unpinning
  /// a pin so it shows where it was dropped (the web's `handleDragEnd`). A refused drop shows in
  /// the list's alert, which offers it again.
  func drop(_ session: OmnigentUIComponents.SessionSummary, _ action: SidebarDropAction) {
    let list = connection.sessionList
    Task {
      if await !carryOut(action, on: session.id) {
        list.offerRetry(Self.failureTitle(of: action)) { drop(session, action) }
      }
    }
  }

  /// Makes the writes of a drop, stopping at the first the server refuses.
  /// - Returns: Whether every write was saved.
  private func carryOut(_ action: SidebarDropAction, on sessionID: String) async -> Bool {
    let list = connection.sessionList
    switch action {
    case .move(let project, let unpin):
      guard await list.move(sessionID, to: ProjectSummary(project)) else { return false }
      return unpin ? await list.setPinned(sessionID, false) : true
    case .ungroup(let unpin):
      guard await list.move(sessionID, to: nil) else { return false }
      return unpin ? await list.setPinned(sessionID, false) : true
    case .pin(let target?):
      return await list.movePin(sessionID, slotOf: target)
    case .pin(nil):
      return await list.setPinned(sessionID, true)
    case .unpin:
      return await list.setPinned(sessionID, false)
    case .none:
      return true
    }
  }

  /// The alert's title for a drop the server refused.
  static func failureTitle(of action: SidebarDropAction) -> String {
    switch action {
    case .move, .ungroup, .none: "Could Not Move the Session"
    case .pin: "Could Not Pin the Session"
    case .unpin: "Could Not Unpin the Session"
    }
  }

  /// Deletes or leaves a session; its tabs close once it is gone.
  /// The automation deleting `summary` also deletes; none where automations are off, which
  /// leaves the automation to fail its next run and pause, as on the web.
  func deletedAutomation(_ summary: OmnigentUIComponents.SessionSummary) -> String? {
    connection.pages?.offered?.automations == true ? summary.automationSourceID : nil
  }

  func removeSession(
    _ sessionID: String, _ operation: @escaping @MainActor (String) async -> Bool
  ) {
    let tabs = session.tabs
    Task {
      if await operation(sessionID) { tabs.removeSessions([sessionID]) }
    }
  }

  /// Renames through the session list. The row shows the title at once; a refusal puts the old
  /// one back and shows in the list's alert, which offers the rename again.
  func rename(_ sessionID: String, to title: String) {
    let list = connection.sessionList
    Task {
      if await !list.rename(sessionID, to: title) {
        list.offerRetry("Could Not Rename the Session") { rename(sessionID, to: title) }
      }
    }
  }

  /// Mutes or unmutes a session for the caller; a refusal offers it again.
  func setMuted(_ sessionID: String, _ muted: Bool) {
    let list = connection.sessionList
    Task {
      if await !list.setMuted(sessionID, muted) {
        let title = muted ? "Could Not Mute the Session" : "Could Not Unmute the Session"
        list.offerRetry(title) { setMuted(sessionID, muted) }
      }
    }
  }

  /// Files a session into `project`, or out of its project; a refusal offers the move again.
  func move(_ sessionID: String, to project: ProjectSummary?) {
    let list = connection.sessionList
    Task {
      if await !list.move(sessionID, to: project) {
        list.offerRetry("Could Not Move the Session") { move(sessionID, to: project) }
      }
    }
  }

  /// Moves a session into the nest of `destination`, or out of its own, showing the nest it
  /// joins open; a refusal offers the move again.
  func moveToNest(_ sessionID: String, destination: String?) {
    let list = connection.sessionList
    if let destination {
      collapsedFamilies = SidebarNavigationOrder.reveal(destination, in: sidebarState)
    }
    Task {
      if await !list.moveToNest(sessionID, destinationID: destination) {
        list.offerRetry("Could Not Move the Session") {
          moveToNest(sessionID, destination: destination)
        }
      }
    }
  }

  /// Files several sessions into `project`, or out of theirs, as one change (the bulk bar); a
  /// nested family member moves with its representative. A refusal offers the move again.
  func move(_ sessionIDs: [String], to project: ProjectSummary?) {
    let list = connection.sessionList
    Task {
      if await !list.move(sessionIDs, to: project).isEmpty {
        list.offerRetry("Could Not Move the Sessions") { move(sessionIDs, to: project) }
      }
    }
  }

  /// Pins or archives through the session list and offers Undo for the change, both at once:
  /// the row and the Undo bar change before the server answers, and a refusal takes both back
  /// and shows in the list's alert, which offers the change again. Archiving also removes the
  /// worktrees of `deletingWorktrees` once the server's Undo grace passes.
  func edit(
    _ change: SidebarUndo.Change, recordUndo: Bool = true, deletingWorktrees: Set<String> = []
  ) {
    let list = connection.sessionList
    let model = sidebarModel
    // The worktree grace counts from the click, so the bar never outlasts the server's.
    let undo = SidebarUndo(change: change, removesWorktrees: !deletingWorktrees.isEmpty)
    if recordUndo { model.undo = undo }
    Task {
      let refused: [String]
      switch change {
      case .pin(let id, let pinned):
        refused = await list.setPinned(id, pinned) ? [] : [id]
      case .archive(let ids, let archived):
        refused = await archive(ids, archived, deletingWorktrees: deletingWorktrees)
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

  /// Archives or restores `ids` as one change of the list. A window showing a session being
  /// archived leaves it at once and comes back if the server refuses; the tabs of an archived
  /// session leave with the server's answer.
  /// - Returns: The sessions the server refused, in the order given.
  private func archive(
    _ ids: [String], _ archived: Bool, deletingWorktrees: Set<String>
  ) async -> [String] {
    let list = connection.sessionList
    let tabs = session.tabs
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
}

// MARK: - Row Actions

extension SidebarModel {
  /// Keeps the current value readable from a native sheet's callbacks.
  func binding<Value>(_ field: ReferenceWritableKeyPath<SidebarModel, Value>) -> NativeValue<Value>
  {
    NativeValue(get: { self[keyPath: field] }, set: { self[keyPath: field] = $0 })
  }
}

extension ConnectedServerView {
  /// The second prompt can follow confirmation that archiving will stop a running agent.
  func presentSidebarAlerts(in context: NativeViewContext) {
    let model = sidebarModel
    if context.archiveRunningPrompt(
      model.binding(\.archiveRunningRequest),
      archive: { request in
        requestArchive(request.sessionIDs, archived: true, confirmedRunning: true)
      })
    {
      return
    }
    if context.projectDeleteRunningPrompt(
      model.binding(\.projectDeleteRunning),
      delete: { project in
        Task { await connection.sessionList.deleteProject(ProjectSummary(project)) }
      })
    {
      return
    }
    if context.archiveWorktreePrompt(model.binding(\.archiveRequest), choose: archiveAnswered) {
      return
    }
    context.sessionRenamePrompt(
      model.binding(\.renamingFromTab), text: model.binding(\.renameText)
    ) { summary, title in
      rename(summary.id, to: title)
    }
  }
}

/// The sidebar and header row actions that open a dialog first: Archive, which may ask about
/// the sessions' git worktrees, and Share.
extension ConnectedServerView {
  /// Archives `sessionIDs` (or restores them): first confirming when agents are still working,
  /// as the web does, then asking whether to delete their worktrees as Settings › Git says.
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
    let worktrees = Set(
      rows.filter { $0.configuration?.gitBranch != nil }.map(\.id))
    let decision = ArchiveWorktreeDecision.resolve(
      worktreeSessionIDs: worktrees,
      cleanupSupported: connection.pages?.offered?.archiveWorktreeCleanup == true,
      preference: UserDefaults.standard.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey))
    switch decision {
    case .archive(let deleting):
      edit(.archive(sessionIDs, true), deletingWorktrees: deleting)
    case .ask(let worktreeIDs):
      sidebarModel.archiveRequest = ArchiveWorktreeRequest(
        sessionIDs: sessionIDs, worktreeSessionIDs: worktreeIDs)
    }
  }

  /// A session whose agent is still working, as the web's `isSessionWorking`: running, waiting
  /// on an approval, or with background work.
  static func isWorking(_ sessionID: String, list: SessionListStore) -> Bool {
    guard let session = list.session(sessionID) else { return false }
    return isWorking(session)
  }

  private static func isWorking(_ session: OmnigentCoreFFI.SessionSummary) -> Bool {
    return session.status == .running || session.status == .needsResponse
      || session.pendingRequests > 0 || session.backgroundWorkRunning
  }

  /// The answer to the worktree question; remembering saves it to Settings › Git.
  func archiveAnswered(_ request: ArchiveWorktreeRequest, delete: Bool, remember: Bool) {
    if remember {
      UserDefaults.standard.set(
        delete ? "true" : "false", forKey: GitPreferences.deleteWorktreesOnArchiveKey)
    }
    edit(
      .archive(request.sessionIDs, true),
      deletingWorktrees: delete ? request.worktreeSessionIDs : [])
  }

  /// Share for the viewer's own sessions on a server with sharing; `nil` hides it. A server that
  /// turned sharing off keeps it, disabled with ``shareUnavailableReason``, as the web does.
  var shareAction: (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)? {
    guard ShareAdapter.offered(connection.pages?.offered) else { return nil }
    let connection = connection
    let model = sidebarModel
    return { summary in
      guard let store = connection.share(sessionID: summary.id) else { return }
      model.share = store
      Task { await store.load() }
    }
  }

  /// Why Share shows disabled: the server's admin turned sharing off.
  var shareUnavailableReason: String? {
    ShareAdapter.unavailableReason(connection.pages?.offered)
  }

  /// The Share sheet a sidebar row opened.
  var sidebarSharePresented: NativeValue<Bool> {
    let model = sidebarModel
    return NativeValue(get: { model.share != nil }, set: { if !$0 { model.share = nil } })
  }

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

// MARK: - Sidebar Effects

extension NestPickerSheet: PageContent {}
extension ShareSheet: PageContent {}

/// One visible window owns the account's background reads, sidebar prompts and their lifetimes.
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
    groups.cancel()
    drafts.cancel()
    forms.cancel()
    alerts.cancel()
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
    if let account, account == source.namingViewFor {
      presentation.show(
        SidebarSavedViewPrompt(model: source, account: account), id: account,
        layout: ("Save Sidebar View", CGSize(width: 360, height: 154)), in: context
      ) {
        if source.namingViewFor == account { source.namingViewFor = nil }
      }
    } else if let flow = source.projectSettings {
      presentation.show(
        window.projectSettingsSheet(flow), id: flow.id,
        layout: ("Project Settings", CGSize(width: 540, height: 610)), in: context
      ) {
        if source.projectSettings === flow { source.projectSettings = nil }
      }
    } else if let flow = source.nestPicker {
      presentation.show(
        window.nestPickerSheet(flow), id: ObjectIdentifier(flow),
        layout: ("Move Session", CGSize(width: 450, height: 540)), in: context
      ) {
        flow.close()
        if source.nestPicker === flow { source.nestPicker = nil }
      }
    } else if let share = source.share {
      presentation.show(
        window.sidebarShareSheet(share), id: ObjectIdentifier(share),
        layout: ("Share this session", CGSize(width: 550, height: 570)), in: context
      ) {
        if source.share === share { source.share = nil }
      }
    } else {
      presentation.dismiss()
    }
  }
}
