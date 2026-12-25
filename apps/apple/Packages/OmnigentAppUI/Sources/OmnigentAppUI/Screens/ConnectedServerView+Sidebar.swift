import CoreGraphics
public import Foundation
import OSLog
import Observation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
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
    (self.servers, self.organizationServers, self.switchTo, self.addServer, self.openSettings) = (
      servers, organizationServers, switchTo, addServer, openSettings
    )
  }
  var choices: [ServerChoice] {
    let org = Set(organizationServers.map { ServerChoice.normalizedID($0.absoluteString) })
    var seen: Set<String> = []
    return servers.compactMap { url in
      let id = ServerChoice.normalizedID(url.absoluteString)
      guard seen.insert(id).inserted else { return nil }
      return ServerChoice(
        id: id, name: ExecutionContext.serverDisplayName(name: nil, baseURL: url.absoluteString),
        url: url.absoluteString, isConnected: false, isOrganization: org.contains(id))
    }
  }
}
extension ServerChoice {
  nonisolated static func normalizedID(_ url: String) -> String { normalizedServerURL(url) }
}
@Observable final class SidebarModel {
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
  ) { (self.groupSorts, self.families) = (groupSorts, families) }
  func askToRename(tabID: String, tabs: SessionTabGroups, list: SessionListStore) {
    guard let id = tabs.tab(tabID)?.sessionID, let summary = list.session(id) else { return }
    (renameText, renamingFromTab) = (summary.title, OmnigentUIComponents.SessionSummary(summary))
  }
  func binding<Value>(_ field: ReferenceWritableKeyPath<SidebarModel, Value>) -> NativeValue<Value>
  { NativeValue.bind(self, field) }
}
extension ConnectedServerView {
  var signOutAccount: SignedInAccount? {
    if case .connected(server: let account) = session.signIn.state.phase, account.canSignOut {
      return account
    }
    return nil
  }
  var searchBinding: NativeValue<String> { NativeValue.bind(connection.sessionList, \.searchText) }
  var sidebarGroupingEnabled: Bool { connection.pages?.sidebarGroupingEnabled != false }
  var sidebarActions: SidebarActions {
    let (model, list) = (sidebarModel, connection.sessionList)
    var actions = SidebarActions(
      sessions: sessionListActions, setDisplay: { setDisplay($0) },
      setQuickFilter: { setQuickFilter($0) },
      undo: { banner in
        if case .deletedView = banner.kind, let deleted = model.deletedView,
          savedViewAccount == deleted.account
        {
          if !model.savedViews.save(deleted.view, in: deleted.account, at: deleted.index) {
            let problem =
              model.savedViews.problem(deleted.view.name, in: deleted.account)
              ?? "Couldn’t restore this view."
            list.reportFailure(.InvalidState(message: problem))
          }
          model.deletedView = nil
          return
        }
        guard let undo = model.undo else { return }
        model.undo = nil
        edit(undo.inverse, recordUndo: false)
        if let warning = undo.lostWorktreeWarning(now: .now) {
          list.reportFailure(.InvalidState(message: warning))
        }
      }, dismissUndo: { (model.undo, model.deletedView) = (nil, nil) },
      viewArchived: { setDisplay(model.display.with(show: .archived)) })
    actions.savedViews = savedViewActions
    if let serverSwitching {
      actions.switchServer = { if let url = URL(string: $0.url) { serverSwitching.switchTo(url) } }
      (actions.addServer, actions.openServerSettings) = (
        serverSwitching.addServer, serverSwitching.openSettings
      )
    }
    if signOutAccount != nil {
      let signIn = session.signIn.actions
      actions.signOut = { signIn.signOut() }
    }
    actions.setArchivedMany = { requestArchive($0.map(\.id), archived: $1) }
    actions.moveMany = { move($0.map(\.id), to: $1.map(ProjectSummary.init)) }
    actions.canMoveTogether = {
      sessionsCanMoveTogether(sessions: $0.compactMap { list.session($0.id) })
    }
    actions.setFamilyCollapsed = { key, collapsed in
      let account = disclosureAccount
      if collapsed {
        model.families[account].insert(key)
      } else {
        model.families[account].remove(key)
      }
    }
    (actions.creatorLookup, actions.dropSession, actions.retryPages, actions.live) = (
      SidebarAdapter.creatorLookup(connection), drop, connection.reloadOfferedPages,
      SidebarAdapter.live(list, pages: connection.pages)
    )
    let paging = list.paging
    (actions.loadMoreSessions, actions.setOpenProjects, actions.deleteGrid) = (
      paging.loadMore, paging.setOpenFolders, session.tabs.deleteGrid
    )
    actions.loadProjectPage = { paging.loadProject(ProjectSummary($0)) }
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
    let (server, selection, offered, matches) = (
      connection.connectedServer, selectionBinding, connection.pages?.offered,
      sidebarModel.paletteMatches
    )
    let deleteSession: @MainActor (OmnigentUIComponents.SessionSummary, Bool) -> Void = {
      summary, deleteBranch in
      let automation = offered?.automations == true ? summary.automationSourceID : nil
      removeSession(summary.id) {
        await list.delete($0, deleteBranch: deleteBranch, automation: automation)
      }
    }
    let openWindow: (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)? =
      if let open = openInNewWindow { { open($0.id) } } else { nil }
    var actions = SessionListActions(
      setPinned: { edit(.pin($0.id, $1)) }, setArchived: { requestArchive([$0.id], archived: $1) },
      rename: { rename($0.id, to: $1) }, setUnread: asyncAction { await list.setUnread($0.id, $1) },
      share: shareAction, fork: { beginSidebarFork($0.id) },
      moveToProject: { move($0.id, to: $1.map(ProjectSummary.init)) },
      stop: asyncAction { await list.stop($0.id) }, delete: { deleteSession($0, false) },
      leave: { removeSession($0.id) { await list.leave($0) } }, openInNewWindow: openWindow,
      webURL: { SidebarAdapter.webURL(server: server, sessionID: $0.id) },
      newSession: { selection.wrappedValue = .newSession },
      retry: {
        if connection.isOffline { session.reconnect() } else { connection.refreshSessions() }
      })
    (actions.deleteWithBranch, actions.deletesSourceAutomations, actions.isUnread) = (
      deleteSession, offered?.automations == true, list.isUnread
    )
    actions.hasUnseenWhileMuted = { [connection] in connection.mutedUnseenIDs.contains($0) }
    if offered?.sessionMute == true { actions.setMuted = { setMuted($0.id, $1) } }
    let nested = NestedAgentGate.offered(connection)
    if nested { actions.addNestedAgent = { addNestedAgent(beside: $0.id) } }
    actions.deleteNestedDraft = { deleteNestedDraft(rowID: $0.id) }
    if offered?.sessionNestMoves == true {
      actions.moveToNest = { moveToNest($0.id, destination: $1?.id) }
      (actions.canJoinNests, actions.searchNests) = (nested, openNestPicker(for:))
    }
    actions.shareUnavailableReason = ShareAdapter.unavailableReason(offered)
    actions.createAutomation = AutomationsAdapter.createFromSession(connection, matches: matches) {
      selection.wrappedValue = .automations
    }
    actions.offersCreateAutomation = {
      AutomationsAdapter.offersAutomation(
        from: matches.record($0.id, connection: connection, includingActivity: false))
    }
    actions.forkUnavailableReason = {
      matches.record($0.id, connection: connection, includingActivity: false).flatMap(
        forkUnavailableReason(source:))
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
    if sidebarModel.display.show == .archived { setDisplay(sidebarModel.display.with(show: .all)) }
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
  var sidebarForkActions: ForkActions {
    let (flow, tabs, list) = (sidebarModel.fork, session.tabs, connection.sessionList)
    return flow.actions(
      open: { tabs.showChat($0) }, report: { list.reportFailure(.InvalidState(message: $0)) })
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
  private func runWithRetry(
    _ title: String, operation: @escaping @MainActor () async -> Bool,
    retry: @escaping @MainActor () -> Void
  ) {
    let list = connection.sessionList
    Task { if !(await operation()) { list.offerRetry(title, retry) } }
  }
  func drop(_ session: OmnigentUIComponents.SessionSummary, _ action: SidebarDropAction) {
    let list = connection.sessionList
    let title =
      switch action {
      case .move, .ungroup, .none: "Could Not Move the Session"
      case .pin: "Could Not Pin the Session"
      case .unpin: "Could Not Unpin the Session"
      }
    runWithRetry(title) {
      switch action {
      case .move(let project, let unpin):
        guard await list.move(session.id, to: ProjectSummary(project)) else { return false }
        return unpin ? await list.setPinned(session.id, false) : true
      case .ungroup(let unpin):
        guard await list.move(session.id, to: nil) else { return false }
        return unpin ? await list.setPinned(session.id, false) : true
      case .pin(let target?): return await list.movePin(session.id, slotOf: target)
      case .pin(nil): return await list.setPinned(session.id, true)
      case .unpin: return await list.setPinned(session.id, false)
      case .none: return true
      }
    } retry: {
      drop(session, action)
    }
  }
  private func removeSession(
    _ sessionID: String, _ operation: @escaping @MainActor (String) async -> Bool
  ) {
    let tabs = session.tabs
    Task { if await operation(sessionID) { tabs.removeSessions([sessionID]) } }
  }
  private func rename(_ sessionID: String, to title: String) {
    runWithRetry(
      "Could Not Rename the Session",
      operation: { await connection.sessionList.rename(sessionID, to: title) },
      retry: { rename(sessionID, to: title) })
  }
  private func setMuted(_ sessionID: String, _ muted: Bool) {
    runWithRetry(
      muted ? "Could Not Mute the Session" : "Could Not Unmute the Session",
      operation: { await connection.sessionList.setMuted(sessionID, muted) },
      retry: { setMuted(sessionID, muted) })
  }
  private func move(_ sessionID: String, to project: ProjectSummary?) {
    runWithRetry(
      "Could Not Move the Session",
      operation: { await connection.sessionList.move(sessionID, to: project) },
      retry: { move(sessionID, to: project) })
  }
  func moveToNest(_ sessionID: String, destination: String?) {
    if let destination {
      collapsedFamilies = SidebarNavigationOrder.reveal(destination, in: sidebarState)
    }
    runWithRetry(
      "Could Not Move the Session",
      operation: { await connection.sessionList.moveToNest(sessionID, destinationID: destination) },
      retry: { moveToNest(sessionID, destination: destination) })
  }
  private func move(_ sessionIDs: [String], to project: ProjectSummary?) {
    runWithRetry(
      "Could Not Move the Sessions",
      operation: { await connection.sessionList.move(sessionIDs, to: project).isEmpty },
      retry: { move(sessionIDs, to: project) })
  }
  func edit(
    _ change: SidebarUndo.Change, recordUndo: Bool = true, deletingWorktrees: Set<String> = []
  ) {
    let (list, model) = (connection.sessionList, sidebarModel)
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
  private func archive(_ ids: [String], _ archived: Bool, deletingWorktrees: Set<String>) async
    -> [String]
  {
    let (list, tabs) = (connection.sessionList, session.tabs)
    let (shown, left, landed) = (tabs.page, archived && tabs.showAway(from: Set(ids)), tabs.page)
    let refused = await list.setArchived(ids, archived, deletingWorktrees: deletingWorktrees)
    if archived {
      let gone = ids.filter { !refused.contains($0) && list.session($0)?.isArchived != false }
      tabs.removeSessions(Set(gone))
    }
    if left, tabs.page == landed, let shownID = shown?.sessionID, refused.contains(shownID) {
      tabs.show(shown)
    }
    return ids.filter(refused.contains)
  }
  func presentSidebarAlerts(in context: NativeViewContext) {
    let model = sidebarModel
    let handled =
      context.archiveRunningPrompt(model.binding(\.archiveRunningRequest)) {
        requestArchive($0.sessionIDs, archived: true, confirmedRunning: true)
      }
      || context.projectDeleteRunningPrompt(
        model.binding(\.projectDeleteRunning),
        delete: asyncAction { await connection.sessionList.deleteProject(ProjectSummary($0)) })
      || context.archiveWorktreePrompt(model.binding(\.archiveRequest)) { req, delete, remember in
        archiveAnswered(req, delete: delete, remember: remember)
      }
    if !handled {
      context.sessionRenamePrompt(
        model.binding(\.renamingFromTab), text: model.binding(\.renameText)
      ) { rename($0.id, to: $1) }
    }
  }
  func archiveAnswered(_ req: ArchiveWorktreeRequest, delete: Bool, remember: Bool) {
    if remember {
      UserDefaults.standard.set(
        delete ? "true" : "false", forKey: GitPreferences.deleteWorktreesOnArchiveKey)
    }
    edit(
      .archive(req.sessionIDs, true), deletingWorktrees: delete ? req.worktreeSessionIDs : [])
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
    switch ArchiveWorktreeDecision.resolve(
      worktreeSessionIDs: worktrees,
      cleanupSupported: connection.pages?.offered?.archiveWorktreeCleanup == true,
      preference: UserDefaults.standard.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey))
    {
    case .archive(let deleting): edit(.archive(sessionIDs, true), deletingWorktrees: deleting)
    case .ask(let worktreeIDs):
      sidebarModel.archiveRequest = ArchiveWorktreeRequest(
        sessionIDs: sessionIDs, worktreeSessionIDs: worktreeIDs)
    }
  }
  private static func isWorking(_ session: OmnigentCoreFFI.SessionSummary) -> Bool {
    session.status == .running || session.status == .needsResponse || session.pendingRequests > 0
      || session.backgroundWorkRunning
  }
  private var shareAction: (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)? {
    guard ShareAdapter.offered(connection.pages?.offered) else { return nil }
    let (connection, model) = (connection, sidebarModel)
    return { summary in
      guard let store = connection.share(sessionID: summary.id) else { return }
      model.share = store
      Task { await store.load() }
    }
  }
  func sidebarShareSheet(_ store: ShareStore) -> ShareSheet {
    ShareSheet(
      state: ShareAdapter.state(
        store,
        link: SidebarAdapter.webURL(server: connection.connectedServer, sessionID: store.sessionID)),
      actions: ShareAdapter.actions(store, openAutomation: openAutomationSharing)
    ) { sidebarModel.share = nil }
  }
}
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
      (model, connection) = (source, window.connection)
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
    (groupAccount, savedAccount, model, connection) = (nil, nil, nil, nil)
  }
  private func showForm(from window: ConnectedServerView, in context: NativeViewContext) {
    let (source, account) = (window.sidebarModel, window.savedViewAccount)
    if savedAccount != account {
      (source.namingViewFor, source.deletedView, savedAccount) = (nil, nil, account)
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
        SidebarSavedViewPrompt(model: source, account: account), id: account, "Save Sidebar View",
        360, 154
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
        window.sidebarShareSheet(share), id: ObjectIdentifier(share), "Share this session", 550, 570
      ) { if source.share === share { source.share = nil } }
    } else {
      presentation.dismiss()
    }
  }
}
enum DefaultsJSON {
  static func load<Value: Decodable>(
    forKey key: String, from defaults: UserDefaults, fallback: @autoclosure () -> Value
  ) -> Value {
    guard let data = defaults.data(forKey: key) else { return fallback() }
    do { return try JSONDecoder().decode(Value.self, from: data) } catch {
      defaults.removeObject(forKey: key)
      return fallback()
    }
  }
  static func save<Value>(
    _ value: Value, forKey key: String, to defaults: UserDefaults, label: String,
    encode: (Value) throws -> Data
  ) {
    do { defaults.set(try encode(value), forKey: key) } catch {
      Logger(subsystem: "ai.omnigent.app", category: "sidebar").error(
        "Could not encode \(label, privacy: .public): \(String(describing: error), privacy: .public)"
      )
    }
  }
}
@Observable final class SidebarSavedViewStore {
  static let shared = SidebarSavedViewStore()
  let defaults: UserDefaults
  private var revision = 0
  @ObservationIgnored private var loaded: [String: [SidebarSavedView]] = [:]
  @ObservationIgnored private var choices: [String: SidebarSessionFilters] = [:]
  init(defaults: UserDefaults = .standard) { self.defaults = defaults }
  func views(_ account: String) -> [SidebarSavedView] {
    _ = revision
    if let saved = loaded[account] { return saved }
    let saved = (try? records(account).compactMap(decode)) ?? []
    loaded[account] = saved
    return saved
  }
  func filters(_ account: String) -> SidebarSessionFilters {
    _ = revision
    if let current = choices[account] { return current }
    let current = DefaultsJSON.load(
      forKey: filterKey(account), from: defaults, fallback: SidebarSessionFilters())
    choices[account] = current
    return current
  }
  func choose(_ filters: SidebarSessionFilters, in account: String) {
    guard self.filters(account) != filters, let data = try? JSONEncoder().encode(filters) else {
      return
    }
    defaults.set(data, forKey: filterKey(account))
    choices[account] = filters
    revision += 1
  }
  func problem(_ name: String, in account: String) -> String? {
    let name = name.trimmedText
    guard !name.isEmpty else { return "Enter a name for this view." }
    guard name.count <= 40 else { return "Use a name with 40 characters or fewer." }
    guard let records = try? records(account) else {
      return "The saved views on this device couldn’t be read."
    }
    guard records.count < 20 else { return "This account already has 20 saved views." }
    return views(account).contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
      ? "A view with that name already exists." : nil
  }
  @discardableResult
  func save(_ view: SidebarSavedView, in account: String, at index: Int? = nil) -> Bool {
    guard problem(view.name, in: account) == nil, var records = try? records(account) else {
      return false
    }
    var view = view
    view.name = view.name.trimmedText
    guard let data = try? JSONEncoder().encode(view) else { return false }
    records.insert(data, at: min(index ?? records.count, records.count))
    write(records, in: account)
    return true
  }
  func delete(_ id: String, in account: String) -> Int? {
    guard var records = try? records(account),
      let index = records.firstIndex(where: { decode($0)?.id == id })
    else { return nil }
    records.remove(at: index)
    write(records, in: account)
    return index
  }
  private func decode(_ data: Data) -> SidebarSavedView? {
    try? JSONDecoder().decode(SidebarSavedView.self, from: data)
  }
  private func key(_ account: String) -> String { "OmnigentSidebarSavedViews.\(account)" }
  private func filterKey(_ account: String) -> String { "OmnigentSidebarFilters.\(account)" }
  private func records(_ account: String) throws -> [Data] {
    guard let raw = defaults.object(forKey: key(account)) else { return [] }
    guard let rows = raw as? [Data] else { throw CocoaError(.coderReadCorrupt) }
    return rows
  }
  private func write(_ records: [Data], in account: String) {
    defaults.set(records, forKey: key(account))
    loaded[account] = records.compactMap(decode)
    revision += 1
  }
}
struct DeletedSidebarView {
  let account: String
  let view: SidebarSavedView
  let index: Int
}
extension ConnectedServerView {
  var savedViewUndo: UndoBanner? {
    sidebarModel.deletedView.flatMap {
      $0.account == savedViewAccount
        ? UndoBanner(id: $0.view.id, kind: .deletedView($0.view.name)) : nil
    }
  }
  var savedViewAccount: String? {
    connection.pages?.offered?.sidebarSavedViews == true
      ? connection.connectedServer?.accountId : nil
  }
  var savedFilters: SidebarSessionFilters {
    savedViewAccount.map(sidebarModel.savedViews.filters) ?? SidebarSessionFilters()
  }
  func applySidebarFilters(to state: inout SidebarViewState) {
    guard let account = savedViewAccount else { return }
    let store = sidebarModel.savedViews
    (state.savedViews, state.savedFilters) = (store.views(account), store.filters(account))
    guard state.savedFilters != SidebarSessionFilters() else { return }
    state.list.sessions = state.savedFilters.matching(state, keeping: session.tabs.currentSessionID)
  }
  var savedViewActions: SidebarSavedViewActions? {
    guard let account = savedViewAccount else { return nil }
    let (model, store) = (sidebarModel, sidebarModel.savedViews)
    return SidebarSavedViewActions(
      choose: { if savedViewAccount == account { store.choose($0, in: account) } },
      save: {
        if savedViewAccount == account {
          (model.savedViewName, model.namingViewFor) = ("", account)
        }
      },
      apply: { id in
        guard savedViewAccount == account,
          let view = store.views(account).first(where: { $0.id == id })
        else { return }
        store.choose(view.filters, in: account)
        setDisplay(view.display)
      },
      delete: { id in
        guard savedViewAccount == account,
          let view = store.views(account).first(where: { $0.id == id }),
          let index = store.delete(id, in: account)
        else { return }
        (model.undo, model.deletedView) = (
          nil, DeletedSidebarView(account: account, view: view, index: index)
        )
      })
  }
  var groupSortAccount: String? { connection.connectedServer?.accountId }
  func withGroupSortActions(_ actions: SidebarActions) -> SidebarActions {
    var actions = actions
    actions.setGroupSort = { setGroupSort($0, $1) }
    actions.reorderGroup = { reorderGroup($0, $1) }
    return actions
  }
  func setGroupSort(_ group: SessionGroup, _ sort: SessionGroupSort) {
    let shown = SidebarNavigationOrder.groupIDs(group, in: sidebarState)
    sidebarModel.groupSorts.update(groupSortAccount) { $0.choose(sort, for: group, shown: shown) }
  }
  func reorderGroup(_ group: SessionGroup, _ ids: [String]) {
    sidebarModel.groupSorts.update(groupSortAccount) { $0.reorder(group, shown: ids) }
    guard group == .pinned else { return }
    let list = connection.sessionList
    runWithRetry(
      "Could Not Reorder the Pinned Sessions", operation: { await list.setPinOrder(ids) },
      retry: { reorderGroup(group, ids) })
  }
  var groupSortPruning: GroupSortPruning {
    let list = connection.sessionList
    return GroupSortPruning(store: sidebarModel.groupSorts, account: groupSortAccount) {
      (sidebarState, !list.searchText.isEmpty)
    }
  }
  var disclosureAccount: String? { connection.sessionListAccountID ?? connection.shownServerURL }
  var collapsedFamilies: Set<String> {
    get { sidebarModel.families[disclosureAccount] }
    nonmutating set { sidebarModel.families[disclosureAccount] = newValue }
  }
}
struct SidebarSavedViewPrompt: PageContent {
  let model: SidebarModel
  let account: String
  func makeView(in context: NativeViewContext) -> NativeView {
    let form = NamePromptForm(
      placeholder: "View name", text: model.binding(\.savedViewName),
      fieldID: "sidebar-saved-view-name", saveID: "sidebar-saved-view-confirm",
      cancel: { model.namingViewFor = nil }, save: save, in: context)
    update(form, in: context)
    return form
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let form = view as? NamePromptForm else { return }
    let problem = model.savedViews.problem(model.savedViewName, in: account)
    form.save.isEnabled = context.isEnabled && problem == nil
    form.message.content =
      model.savedViewName.isEmpty
      ? nil : problem.map { contentLabel($0, font: context.font(.caption1), color: .secondaryText) }
  }
  fileprivate func save() {
    guard model.namingViewFor == account else { return }
    let settings = SidebarSavedView(
      name: model.savedViewName, display: model.display, filters: model.savedViews.filters(account))
    if model.savedViews.save(settings, in: account) { model.namingViewFor = nil }
  }
}
final class NamePromptForm: NativeSlot {
  let message = NativeSlot(content: nil)
  let save: ContentAction
  init(
    placeholder: String, text: NativeValue<String>, fieldID: String, saveID: String? = nil,
    buttonSpacing: CGFloat = 8, cancel: @escaping @MainActor () -> Void,
    save performSave: @escaping @MainActor () -> Void, in context: NativeViewContext
  ) {
    save = ContentAction("Save", in: context, action: performSave)
    super.init(frame: .zero)
    let field = ContentField(placeholder, text: text, in: context)
    field.onSubmit = performSave
    field.field.identify(fieldID)
    if let saveID { save.identify(saveID) }
    let body = NativeStack(spacing: 12, insets: .init(16), views: [field, message])
    body.appendSpace()
    body.append(
      NativeStack.dialogButtonBar(
        cancel: ContentAction("Cancel", in: context, action: cancel), save: save,
        spacing: buttonSpacing))
    content = body
    attachmentDidChange = { [weak field] attached in
      if attached { Task { @MainActor [weak field] in field?.focus() } }
    }
  }
}
enum SidebarDisplayDefaults {
  static let key = "omnigent:sidebar-view"
  static func load(_ defaults: UserDefaults = .standard) -> SessionDisplayOptions {
    DefaultsJSON.load(forKey: key, from: defaults, fallback: SessionDisplayOptions())
  }
  static func save(
    _ options: SessionDisplayOptions, _ defaults: UserDefaults = .standard,
    encode: (SessionDisplayOptions) throws -> Data = { try JSONEncoder().encode($0) }
  ) {
    DefaultsJSON.save(
      options, forKey: key, to: defaults, label: "the sidebar display options", encode: encode)
  }
}
extension SessionDisplayOptions {
  func with(show: SessionShowScope) -> Self {
    var copy = self
    copy.show = show
    return copy
  }
}
@Observable final class SidebarGroupSortStore {
  private var revision = 0
  @ObservationIgnored private var loaded: [String: SessionGroupSorts] = [:]
  @ObservationIgnored private let defaults: UserDefaults
  init(defaults: UserDefaults = .standard) { self.defaults = defaults }
  private func key(_ account: String) -> String { "omnigent:sidebar-group-sorts:\(account)" }
  func sorts(for account: String?) -> SessionGroupSorts {
    _ = revision
    guard let account else { return SessionGroupSorts() }
    if let sorts = loaded[account] { return sorts }
    let sorts = DefaultsJSON.load(
      forKey: key(account), from: defaults, fallback: SessionGroupSorts())
    loaded[account] = sorts
    return sorts
  }
  func update(_ account: String?, _ change: (inout SessionGroupSorts) -> Void) {
    guard let account else { return }
    var sorts = sorts(for: account)
    change(&sorts)
    guard sorts != loaded[account] else { return }
    loaded[account] = sorts
    let key = key(account)
    if sorts == SessionGroupSorts() {
      defaults.removeObject(forKey: key)
    } else {
      DefaultsJSON.save(
        sorts, forKey: key, to: defaults, label: "the sidebar group sorts",
        encode: { try JSONEncoder().encode($0) })
    }
    revision += 1
  }
}
struct GroupSortPruning {
  let store: SidebarGroupSortStore
  let account: String?
  let shown: () -> (state: SidebarViewState, isSearching: Bool)
  func observe(_ changes: NativeObservation) {
    changes.bind {
      let shown = shown()
      var sorts = store.sorts(for: account)
      sorts.prune(to: shown.state, isSearching: shown.isSearching)
      return sorts
    } update: { pruned in
      store.update(account) { $0 = pruned }
    }
  }
}
struct SidebarUndo: Identifiable {
  enum Change {
    case pin(String, Bool)
    case archive([String], Bool)
    func failureTitle(refused: Int) -> String {
      let sessions = refused == 1 ? "the Session" : "\(refused) Sessions"
      return switch self {
      case .pin(_, true): "Could Not Pin the Session"
      case .pin(_, false): "Could Not Unpin the Session"
      case .archive(_, true): "Could Not Archive \(sessions)"
      case .archive(_, false): "Could Not Unarchive \(sessions)"
      }
    }
    func limited(to sessionIDs: [String]) -> Self {
      if case .archive(_, let archived) = self { .archive(sessionIDs, archived) } else { self }
    }
  }
  static let worktreeGrace: TimeInterval = 5
  let id = UUID().uuidString
  let change: Change
  var removesWorktrees = false
  var createdAt: Date = .now
  var banner: UndoBanner? {
    switch change {
    case .pin(_, let pinned): UndoBanner(id: id, kind: pinned ? .pinned : .unpinned)
    case .archive(let ids, true):
      UndoBanner(
        id: id, kind: .archived(count: ids.count),
        note: removesWorktrees
          ? "Worktrees are removed in a few seconds; Undo after that restores only the session."
          : nil)
    case .archive(_, false): nil
    }
  }
  func lostWorktreeWarning(now: Date) -> String? {
    guard removesWorktrees, now.timeIntervalSince(createdAt) >= Self.worktreeGrace else {
      return nil
    }
    return "Restored, but its worktree was already removed. The branch is kept: start a new "
      + "session in that branch's worktree to keep working on it."
  }
  var inverse: Change {
    switch change {
    case .pin(let id, let pinned): .pin(id, !pinned)
    case .archive(let ids, let archived): .archive(ids, !archived)
    }
  }
}
struct SidebarSessionShortcuts {
  static let keys = (0..<10).map { AppShortcuts.sidebarSession($0) }
  let open: @MainActor (Int) -> Void
  func perform(_ shortcut: AppShortcut) -> Bool {
    guard let index = Self.keys.firstIndex(of: shortcut) else { return false }
    open(index)
    return true
  }
}
#if os(macOS)
  final class SidebarSessionKeyView: NSView {
    var numbered: SidebarSessionShortcuts?
    var step: ((Int) -> Bool)?
    var resign: (() -> Void)?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let notifications = NotificationCenter.default
      notifications.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
      if let window = unsafe window {
        notifications.addObserver(
          self, selector: #selector(cancelSwitch), name: NSWindow.didResignKeyNotification,
          object: window)
      } else {
        cancelSwitch()
      }
    }
    @objc private func cancelSwitch() { resign?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      let input = event.charactersIgnoringModifiers
      if flags == .control, input == "[" || input == "]", step?(input == "]" ? 1 : -1) == true {
        return true
      }
      if flags == [.command, .control], let key = input?.first, input?.count == 1,
        numbered?.perform(AppShortcut(ShortcutKey(key), modifiers: flags)) == true
      {
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }
#endif
@MainActor @Observable
final class SidebarFamilyDisclosures {
  static let shared = SidebarFamilyDisclosures()
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var loaded: [String: Set<String>] = [:]
  private var revision = 0
  init(defaults: UserDefaults = .standard) { self.defaults = defaults }
  subscript(account: String?) -> Set<String> {
    get {
      _ = revision
      guard let account else { return [] }
      if let saved = loaded[account] { return saved }
      let saved = Set(
        (defaults.stringArray(forKey: key(account)) ?? []).map(SidebarFamilyScope.restoredKey))
      loaded[account] = saved
      return saved
    }
    set {
      guard let account, self[account] != newValue else { return }
      loaded[account] = newValue
      defaults.set(newValue.sorted(), forKey: key(account))
      revision += 1
    }
  }
  private func key(_ account: String) -> String { "omnigent:sidebar-collapsed-families:\(account)" }
}
