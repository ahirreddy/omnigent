import Darwin
import OSLog
public import OmnigentCoreFFI
import Synchronization
public import os

extension ConnectionStore {
  func apply(_ event: CoreEvent) {
    eventsApplied += 1
    defer { if !eventWaiters.isEmpty { resumeEventWaiters() } }
    logSavedCopyFailure(event)
    guard SidebarLoadSignposts.isEnabled, let kind = SidebarLoadSignposts.kind(of: event) else {
      applyEvent(event)
      return
    }
    SidebarLoadSignposts.measure("list event", detail: { _ in kind }, { applyEvent(event) })
  }

  private func applyEvent(_ event: CoreEvent) {
    switch event {
    case .connectionChanged(let phase):
      connectionChanged(phase)
      observeReachability()
    case .updatesLinkChanged(let state):
      if state != updatesLink { updatesLink = state }
      observeReachability()
    case .sessionListChanged(let change):
      sessionList.apply(change)
    case .sessionListLoaded:
      sessionList.loaded()
    case .offlineChanged(let serverURL):
      offlineChanged(serverURL)
      observeReachability()
    case .savedListShown(let serverURL, let viewerID):
      savedListShown(serverURL, viewerID: viewerID)
    case .sessionOfflineChanged(let id, let offline):
      conversations[id]?.offlineChanged(offline)
    default:
      applySessionEvent(event)
    }
  }

  /// Discovers `serverURL`, then connects: a saved credential is used when there is one,
  /// otherwise ``phase`` becomes `signInRequired` with the methods to offer.
  /// - Parameters:
  ///   - serverURL: The server URL as typed.
  ///   - expectedUserID: The account to restore on an accounts server.
  public func connect(serverURL: String, expectedUserID: String? = nil) async {
    await discover(serverURL: serverURL)
    guard let core, discovery != nil else { return }
    core.setAdminView(enabled: AdminViewPreference.isOn(for: serverURL))
    do {
      let connected = try await core.connect(serverUrl: serverURL, expectedUserId: expectedUserID)
      // The phases the core passed through are still on their way here: applied after its
      // answer, one of them would show the connection as not made until the last arrives.
      await eventsSentSoFarApplied()
      phase = connected
      observeReachability()
    } catch {
      record(scope: .connection, coreError(error))
    }
  }

  /// Returns once every event the core has sent by now is applied. The core changes a row
  /// before it answers a call, and the answer can overtake that event on its way here.
  public func eventsSentSoFarApplied() async {
    let target = relay.eventsSent
    guard eventsApplied < target else { return }
    await withCheckedContinuation { eventWaiters.append((target, $0)) }
  }

  private func resumeEventWaiters() {
    let reached = eventWaiters.filter { $0.target <= eventsApplied }
    eventWaiters.removeAll { $0.target <= eventsApplied }
    for waiter in reached { waiter.resume.resume() }
  }

  private func connectionChanged(_ phase: ConnectionPhase) {
    if phase != self.phase { self.phase = phase }
    if case .awaitingBrowserLogin(_, let login) = phase {
      browserLogin = login
    } else if browserLogin != nil {
      browserLogin = nil
    }
    // A routine reconnect passes through other phases; this one means the connection ended.
    // Open conversations stay: the core reopens them on the next connect.
    if phase == .disconnected { sessionList.clear() }
    if case .connected(let server) = phase {
      clearConnectivityErrors()
      accountConnected(server.userId)
      sessionList.viewerID = server.userId
      markSavedDrafts()
      loadServerLists(server)
      reloadOfferedPages()
    }
  }

  private func applySessionEvent(_ event: CoreEvent) {
    switch event {
    case .sessionLinkChanged(let id, let state):
      conversations[id]?.linkChanged(state)
      tasksStores[id]?.linkChanged(state)
    case .sessionHydrated(let id):
      conversations[id]?.hydrated()
    case .historyPagingChanged(let id, let hasOlder, let isLoading):
      conversations[id]?.historyPagingChanged(hasOlder: hasOlder, isLoading: isLoading)
    case .transcriptReset(let id, let revision, let rows, let header, let sections, let decisions):
      conversations[id]?.reset(
        revision: revision, rows: rows, header: header, sections: sections,
        decisions: decisions)
    case .transcriptChanged(let id, let revision, let change):
      conversations[id]?.apply(revision: revision, change: change)
    case .decisionsChanged(let id, let decisions):
      conversations[id]?.decisions.replace(decisions)
    case .sessionFailure(let id, let message):
      conversations[id]?.failure(message)
    case .sessionClosed(let id):
      conversations[id]?.closed()
    case .sessionSuperseded(let id, let target):
      conversations[id]?.superseded(by: target)
    default:
      applyOtherEvent(event)
    }
  }

  private func applyOtherEvent(_ event: CoreEvent) {
    switch event {
    case .changedFiles(let id, let environment, let update):
      workspaceStores[id]?.changedFilesInvalidated(environmentID: environment, update: update)
      countFileChange(in: id)
    case .credentialRotated(let expiresAt):
      credentialExpiresAtMs = expiresAt
      credentialRotations += 1
      reloadOfferedPages()
    case .unreadChanged(let ids):
      let unread = Set(ids)
      if unread != sessionList.unreadIDs { sessionList.unreadIDs = unread }
    case .sessionListPagingChanged, .projectsLoaded, .projectsFailed, .projectFoldersChanged,
      .projectFolderFailed:
      applyListPagesEvent(event)
    case .terminalsChanged(let id, let rows, let harness):
      terminals(id)?.apply(terminals: rows, harness: harness)
    case .browserActionRequested(let id, let actionID, let action, let args):
      if let browserActions {
        let request = BrowserActionRequest(
          sessionId: id, actionId: actionID, action: action, argsJson: args)
        Task { await browserActions.handle(request) }
      }
    default:
      applyServerEvent(event)
    }
  }

  /// The list's pages, the projects and their folders, as the core read them.
  private func applyListPagesEvent(_ event: CoreEvent) {
    switch event {
    case .sessionListPagingChanged(let hasMore, let isLoading):
      sessionList.paging.pagingChanged(hasMore: hasMore, isLoading: isLoading)
    case .projectsLoaded(let projects, let sortMode):
      sessionList.projectsLoaded(projects, sortMode: sortMode)
    case .projectsFailed(let error):
      sessionList.projectsError = error
    case .projectFoldersChanged(let folders):
      sessionList.paging.foldersChanged(folders)
    case .projectFolderFailed(let folderID, let error):
      sessionList.paging.folderFailed(folderID, error)
    default:
      break
    }
  }

  /// Reads the hosts of a server just connected to; the core reads its projects.
  private func loadServerLists(_ server: ConnectedServer) {
    let list = sessionList
    let offlineHosts = notifications?.offlineHosts
    Task {
      let hosts = await list.loadHosts(serverURL: server.baseUrl)
      offlineHosts?.observe(hosts)
    }
  }

  /// Re-reads the hosts, for the sidebar's Environment detail and host-offline notifications.
  func reloadHosts() {
    guard let server = connectedServer else { return }
    let list = sessionList
    let offlineHosts = notifications?.offlineHosts
    Task {
      let hosts = await list.loadHosts(serverURL: server.baseUrl)
      offlineHosts?.observe(hosts)
    }
  }

  private func applyServerEvent(_ event: CoreEvent) {
    switch event {
    case .notification(let notification):
      notifications?.notify(notification)
    case .badgeChanged(let ids):
      notifications?.badge(ids)
    case .hostsChanged:
      hostsRevision += 1
      reloadHosts()
    case .projectsChanged:
      // The core reads the projects again; `projectsLoaded` brings them.
      projectsRevision += 1
    case .unknownUpdate(let frameType):
      unknownUpdates.append(frameType)
      if unknownUpdates.count > 20 { unknownUpdates.removeFirst() }
    case .error(let scope, let error):
      applyReadFailure(scope: scope, error: error)
    default:
      applyTasksEvent(event)
    }
  }

  private func applyReadFailure(scope: ErrorScope, error: CoreError) {
    if isSignedIn && error.isAwaitingConnection { return }
    if case .session(let id) = scope, let conversation = conversations[id] {
      conversation.recordStreamFailure(error)
    } else {
      record(scope: scope, error)
    }
    if scope == .sessionList { sessionList.failed(error) }
  }

  /// An entry pushed to an open session's journal goes to its Tasks tab; the muted sessions
  /// with unseen activity go to the list, for their menus' Mark as read.
  private func applyTasksEvent(_ event: CoreEvent) {
    switch event {
    case .sessionJournalAppended(let id, let entry):
      tasksStores[id]?.journalAppended(entry)
    case .mutedUnseenChanged(let ids):
      let unseen = Set(ids)
      if unseen != mutedUnseenIDs { mutedUnseenIDs = unseen }
    default:
      break
    }
  }
}

// MARK: - Recovery

/// The connection's one reachability state, and what its return clears and reads again.
extension ConnectionStore {
  /// Clears ``issues`` after the user has seen them.
  public func dismissIssues() {
    issues = []
  }

  /// What the connection says now. The updates socket proves the server reachable; a socket
  /// that recycles after a healthy run (no failed attempt yet) is not a disruption.
  private var reachabilitySignal: ReachabilitySignal {
    if isOffline { return .disrupted(.offline) }
    if case .failed(_, let error) = phase, error.isConnectivityProblem {
      return .disrupted(.unreachable(error))
    }
    guard isSignedIn else { return .unsettled }
    switch updatesLink {
    case .live:
      return .reachable
    case .reconnecting(let reason, let failures, _):
      return failures > 0
        ? .disrupted(.reconnecting(reason: reason, failures: failures)) : .unsettled
    case .failed(let error):
      // A sign-in failure leaves for the sign-in screen, which says so itself.
      return error.requiresSignIn ? .unsettled : .disrupted(.unreachable(error))
    case .idle, .connecting, .closed, .stopped:
      return .unsettled
    }
  }

  /// The server the connection is about, through a reconnect's discovery and connect, so a return
  /// is told from a switch; `nil` while signed out or signing in, which start over.
  private var reachabilityServer: String? {
    if let offlineServerURL { return offlineServerURL }
    switch phase {
    case .discovering(let serverURL), .failed(let serverURL, _): return serverURL
    case .connecting(let baseURL): return baseURL
    case .connected(let server): return server.baseUrl
    case .disconnected, .signInRequired, .signingIn, .awaitingBrowserLogin: return nil
    }
  }

  /// Follows the connection after an event that may change it; its return clears what it left.
  private func observeReachability() {
    guard health.observe(server: reachabilityServer, signal: reachabilitySignal) else { return }
    connectionRecovered()
  }

  /// Discards read failures resolved by an authenticated connection.
  private func clearConnectivityErrors() {
    issues.removeAll { $0.error.isConnectivityProblem }
    if let id = offeredPagesIssueID, !issues.contains(where: { $0.id == id }) {
      offeredPagesIssueID = nil
    }
    sessionList.connectionRecovered()
    for conversation in conversations.values { conversation.connectionRecovered() }
  }

  /// Reconcile changes missed during a disruption.
  func connectionRecovered() {
    clearConnectivityErrors()
    // File changes pushed while away are not replayed: each open workspace reads its files again.
    for open in workspaceStores.keys {
      withMutation(keyPath: \.[fileChangesIn: open]) { fileChangeCounts[open, default: 0] += 1 }
    }
    // The core reads the list, the projects and the hosts again as its socket resumes; session
    // streams still waiting out their backoff redial now, and the offered pages are read again.
    foreground()
  }
}

extension CoreError {
  /// A read started without a connection or outlived the one it used.
  var isAwaitingConnection: Bool {
    switch self {
    case .Session(.notConnected, _, _, _, false), .Auth(.notConnected, _, _, _): true
    default: false
    }
  }

  /// Whether this failure only says the server could not be reached, which reconnecting fixes:
  /// the core's unreachable failures, and live links lost for any reason but sign-in. A write
  /// whose delivery is uncertain is not one; the user must review it.
  public var isConnectivityProblem: Bool {
    if isAwaitingConnection { return true }
    switch self {
    case .Transport(let kind, _):
      return kind != .cancelled
    case .HttpStatus(let status, _):
      return (502...504).contains(status)
    case .Link(let kind, _, let requiresSignIn):
      // A 404 may mean the session is gone, which reconnecting does not fix.
      return !requiresSignIn && kind != .notFound
    case .Session(let kind, _, _, let requiresSignIn, let deliveryUncertain):
      return !requiresSignIn && !deliveryUncertain
        && [SessionErrorKind.transport, .offline].contains(kind)
    case .Auth(_, let failure, _, _), .Oidc(_, let failure, _):
      return failure == .transport
    default:
      return false
    }
  }
}

extension ConnectionStore {
  // MARK: - Offline

  // This device's saved copy of sessions, which the core shows when the server cannot be reached.
  private static let savedCopyLogger = Logger(subsystem: "ai.omnigent", category: "message-cache")

  /// Whether the sidebar and open sessions show what this device saved, because the server
  /// could not be reached. The app shows its sessions then rather than the sign-in screen.
  public var isOffline: Bool { offlineServerURL != nil }

  /// Whether the sidebar shows what this device saved while the app connects, before the
  /// server's own list replaces it.
  public var isShowingSavedList: Bool { savedListServerURL != nil }

  /// Whether to show the server's sessions: signed in, offline with a saved copy, or connecting
  /// with one.
  public var showsSessions: Bool { isSignedIn || isOffline || isShowingSavedList }

  /// The server whose sessions show: the connected one, or the one whose saved copy shows.
  public var shownServerURL: String? {
    connectedServer?.baseUrl ?? offlineServerURL ?? savedListServerURL
  }

  /// The connected account or the verified owner of the saved list currently on screen.
  public var sessionListAccountID: String? {
    if let connectedServer { return connectedServer.accountId }
    if offlineServerURL != nil { return offlineListAccountID }
    return savedListAccountID
  }

  private var savedListAccountID: String? {
    guard let server = savedListServerURL, let viewer = savedListViewerID else { return nil }
    return "\(server)\n\(viewer)"
  }

  func offlineChanged(_ serverURL: String?) {
    if serverURL != offlineServerURL {
      // OfflineChanged comes before SavedListShown(nil) when the same cached rows stay visible.
      offlineListAccountID = serverURL == savedListServerURL ? savedListAccountID : nil
      offlineServerURL = serverURL
      sessionList.paging.restoreOpenFolders(for: sessionListAccountID)
    }
    // The saved list belonged to the offline view; a sign-in screen starts without it.
    if serverURL == nil, !showsSessions { sessionList.clear() }
  }

  func savedListShown(_ serverURL: String?, viewerID: String?) {
    if serverURL != savedListServerURL { savedListServerURL = serverURL }
    let savedViewer = serverURL == nil ? nil : viewerID
    if savedViewer != savedListViewerID { savedListViewerID = savedViewer }
    sessionList.paging.restoreOpenFolders(for: sessionListAccountID)
    // The account the list was saved for owns its folders' rows until a connect confirms one.
    if serverURL != nil, let viewerID, !isSignedIn, sessionList.viewerID != viewerID {
      sessionList.viewerID = viewerID
    }
    // A connect that ended in a sign-in screen or a disconnect starts it without the list.
    if serverURL == nil, !showsSessions { sessionList.clear() }
  }

  /// Deletes this device's saved copy of `serverURL`'s sessions, for every account, as removing
  /// the server from the app should. A failure is recorded in ``issues``.
  /// - Parameter serverURL: The server, as typed or canonical.
  public func forgetSavedServer(_ serverURL: String) {
    core?.forgetSavedServer(serverUrl: serverURL)
  }

  /// Logs why the saved copy could not be read or written, when `event` says so; the store then
  /// shows it as any failure. The message names the file's role and the cause, never what the
  /// file holds.
  private func logSavedCopyFailure(_ event: CoreEvent) {
    guard case .error(_, let error) = event, case .MessageCache = error else { return }
    Self.savedCopyLogger.error("\(error.message, privacy: .public)")
  }

  // MARK: - Offered Pages

  // Which top-level pages the server offers (Automations, Usage, Canvas, sharing). They are read
  // for each connection the core makes, not when a view appears: a read racing a reconnect fails,
  // and the reconnect's own read replaces it.
  /// Failed refreshes retried without an issue while pages already show; after a wake the
  /// network can take a moment to return.
  private static let quietOfferedPagesRetries = 2

  /// Reads the offered pages again now: each connect, a return to the foreground, a renewed
  /// credential and Retry call it. While signed in, a failed read is tried again after a
  /// backoff, and the pages last read keep showing.
  public func reloadOfferedPages() {
    panelFeatureRevision &+= 1
    guard let pages, case .connected(let server) = phase else { return }
    pages.offeredBelong(to: "\(server.baseUrl)\n\(server.userId)")
    workflows?.belong(to: "\(server.baseUrl)\n\(server.userId)")
    if let extensions {
      extensions.belong(to: "\(server.baseUrl)\n\(server.userId)")
      Task { await extensions.reload() }
    }
    offeredPagesReload?.cancel()
    offeredPagesReload = Task { [weak self] in
      var failures = 0
      while let delay = await self?.readOfferedPages(pages, failuresBefore: failures) {
        failures += 1
        await sleepUnlessCancelled(for: delay)
        if Task.isCancelled { return }
      }
    }
  }

  /// One read of the offered pages.
  /// - Parameters:
  ///   - pages: The store that keeps them.
  ///   - failuresBefore: The failed reads in a row before this one.
  /// - Returns: How long to wait before the next try, or `nil` when there is none to make.
  private func readOfferedPages(_ pages: PagesStore, failuresBefore: Int) async -> Duration? {
    let read = await pages.readOffered()
    guard !Task.isCancelled else { return nil }
    switch read {
    case .read:
      clearOfferedPagesIssue()
      return nil
    case .superseded:
      return nil
    case .failed(let error):
      // The connection ended under the read: the next connect reads them again.
      guard isSignedIn else { return nil }
      let failures = failuresBefore + 1
      if pages.offered == nil || failures > Self.quietOfferedPagesRetries {
        recordOfferedPagesIssue(error)
      }
      return offeredPagesRetryDelay(failures)
    }
  }

  /// Records the failure once per run of failures, updating it while the user keeps it.
  private func recordOfferedPagesIssue(_ error: CoreError) {
    guard let id = offeredPagesIssueID else {
      offeredPagesIssueID = record(scope: .connection, error)
      return
    }
    // Dismissed: it stays away until a read works and a later one fails.
    guard let index = issues.firstIndex(where: { $0.id == id }) else { return }
    issues[index] = CoreIssue(id: id, scope: .connection, error: error)
  }

  private func clearOfferedPagesIssue() {
    guard let id = offeredPagesIssueID else { return }
    offeredPagesIssueID = nil
    issues.removeAll { $0.id == id }
  }

  /// The wait before the next read after `failures` failed ones: 1, 2, 4… seconds, at most a
  /// minute.
  nonisolated static func offeredPagesBackoff(_ failures: Int) -> Duration {
    .seconds(min(60, 1 << min(max(failures - 1, 0), 6)))
  }

  // MARK: - File Changes

  /// How many file changes reached the workspace of `sessionID`: its own agent's, and those of
  /// the open sessions that work in the same directory. A reader is told of this session's alone.
  /// - Parameter sessionID: The session.
  /// - Returns: The count; it only ever grows.
  public func fileChanges(in sessionID: String) -> Int {
    access(keyPath: \.[fileChangesIn: sessionID])
    return self[fileChangesIn: sessionID]
  }

  subscript(fileChangesIn sessionID: String) -> Int { fileChangeCounts[sessionID, default: 0] }

  /// Counts a file change by the agent of `sessionID` for each open session that can show it.
  private func countFileChange(in sessionID: String) {
    let changed = sessionList.session(sessionID)
    for open in workspaceStores.keys
    where open == sessionID || Self.sharesWorkspace(changed, sessionList.session(open)) {
      withMutation(keyPath: \.[fileChangesIn: open]) { fileChangeCounts[open, default: 0] += 1 }
    }
  }

  /// Whether a file one session changes can show in the other's workspace: the same host, and
  /// one's directory the other's or inside it. What the list does not know counts as shared, so
  /// no workspace is left showing old files.
  private nonisolated static func sharesWorkspace(_ first: SessionSummary?, _ second: SessionSummary?)
    -> Bool
  {
    guard let first, let second else { return true }
    if let firstHost = first.configuration?.hostId, let secondHost = second.configuration?.hostId,
      firstHost != secondHost
    {
      return false
    }
    let firstPath = directories(first.workspace)
    let secondPath = directories(second.workspace)
    return firstPath.starts(with: secondPath) || secondPath.starts(with: firstPath)
  }

  /// A workspace path's directory names, on a host of either kind; none for an unknown path.
  private nonisolated static func directories(_ workspace: String) -> [Substring] {
    workspace.split { $0 == "/" || $0 == "\\" }
  }

  // MARK: - Plan Stops

  // A plan's Stop seen alike from a workflow run's row and its session's Tasks tab (the web's
  // `planStops`, kept by session).
  /// Stops `run`'s plan from its row; its session's Tasks tab shows "Stopping…" at once too.
  /// - Parameters:
  ///   - run: The run.
  ///   - planName: The plan's name, which the stop message names.
  ///   - workflowID: The workflow whose page lists the run; `nil` for an automation's run.
  /// - Returns: Whether the session took the stop message.
  @discardableResult
  public func stopWorkflowRun(_ run: WorkflowRun, planName: String?, workflowID: String?) async
    -> Bool
  {
    guard let workflows else { return false }
    let tasks = tasksStores[run.sessionId]
    let stop = tasks?.beginPlanStop(latest: conversations[run.sessionId]?.latestRequest)
    let sent = await workflows.stop(run, planName: planName, workflowID: workflowID)
    if let stop { tasks?.planStopDelivered(stop, taken: sent) }
    return sent
  }

  /// The runs stopping: those whose row took Stop, and those whose session's Tasks tab took one
  /// that hasn't settled.
  /// - Parameter runs: The runs a page shows.
  /// - Returns: Their ids.
  public func stoppingRuns(_ runs: [WorkflowRun]) -> Set<String> {
    var stopping = workflows?.stoppingRuns ?? []
    for run in runs {
      guard let tasks = tasksStores[run.sessionId] else { continue }
      let latest = conversations[run.sessionId]?.latestRequest
      if tasks.isPlanStopping(working: isWorkflowRunWorking(run: run), latest: latest) {
        stopping.insert(run.id)
      }
    }
    return stopping
  }
}

// MARK: - CoreEventRelay

/// Forwards core events, in order, from the core's background thread to the stores on the main
/// actor. The events sent while the main actor is busy are taken together (``drain()``), so a
/// burst of them is applied in one turn and the views draw once for it, not once per event.
nonisolated final class CoreEventRelay: CoreListener, Sendable {
  /// Wakes the consumer; one waiting wake stands for every event sent since the last drain.
  let wakes: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation
  private let state = Mutex(Pending())

  private struct Pending {
    var events: [CoreEvent] = []
    var sent = 0
  }

  /// How many events the core has sent so far.
  var eventsSent: Int { state.withLock { $0.sent } }

  init() {
    (wakes, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  func onEvent(event: CoreEvent) {
    if SidebarLoadSignposts.isEnabled, let kind = SidebarLoadSignposts.kind(of: event) {
      SidebarLoadSignposts.mark("core event", kind)
    }
    state.withLock { pending in
      pending.events.append(event)
      pending.sent += 1
    }
    continuation.yield()
  }

  /// The events sent since the last drain, in order.
  func drain() -> [CoreEvent] {
    state.withLock { pending in
      let events = pending.events
      pending.events = []
      return events
    }
  }

  func finish() {
    continuation.finish()
  }
}

// MARK: - SidebarLoadSignposts

/// Signposts that time the sidebar's loading, from launch to every list event and sidebar build,
/// for Instruments or `Tools/perf/sidebar-load.sh` (`log stream --signpost`, subsystem
/// `ai.omnigent.performance`, category `sidebar`). They cost next to nothing while unrecorded.
/// Each carries the CPU time its thread has used, which on the main thread is the app's.
nonisolated public enum SidebarLoadSignposts {
  /// The sidebar's signposter.
  public static let signposter = OSSignposter(
    subsystem: "ai.omnigent.performance", category: "sidebar")

  /// Whether something records them.
  public static var isEnabled: Bool { signposter.isEnabled }

  /// Marks a moment of the load: `name` with `detail`, and the thread's CPU time so far.
  /// - Parameters:
  ///   - name: The moment, a literal.
  ///   - detail: Counts and kinds, never what a session says.
  public static func mark(_ name: StaticString, _ detail: @autoclosure () -> String = "") {
    guard signposter.isEnabled else { return }
    let cpu = threadCPUMilliseconds()
    let text = detail()
    signposter.emitEvent(name, "\(text, privacy: .public) cpu=\(cpu)")
  }

  /// Runs `body` inside an interval named `name`, its end carrying `detail` and the CPU time.
  /// - Parameters:
  ///   - name: The interval, a literal.
  ///   - detail: Counts and kinds, read after `body`.
  ///   - body: The work.
  /// - Returns: What `body` returns.
  public static func measure<Result>(
    _ name: StaticString, detail: (Result) -> String = { _ in "" }, _ body: () throws -> Result
  ) rethrows -> Result {
    guard signposter.isEnabled else { return try body() }
    let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
    let result = try body()
    let cpu = threadCPUMilliseconds()
    let text = detail(result)
    signposter.endInterval(name, state, "\(text, privacy: .public) cpu=\(cpu)")
    return result
  }

  /// What a sidebar event is, with its rows; `nil` for other events.
  /// - Parameter event: The core's event.
  /// - Returns: Its kind and counts.
  public static func kind(of event: CoreEvent) -> String? {
    switch event {
    case .connectionChanged(let phase): "phase \(phase.signpostName)"
    case .sessionListChanged(let change): kind(of: change)
    case .sessionListLoaded: "loaded"
    case .offlineChanged(let url): "offline \(url != nil)"
    case .savedListShown(let url, _): "saved list \(url != nil)"
    case .projectsLoaded(let projects, _): "projects \(projects.count)"
    case .projectFoldersChanged(let folders): "folders \(folders.count)"
    case .sessionListPagingChanged(let hasMore, let isLoading): "paging \(hasMore) \(isLoading)"
    case .unreadChanged(let ids): "unread \(ids.count)"
    default: nil
    }
  }

  private static func kind(of change: SessionListChange) -> String {
    switch change {
    case .reset(let sessions): "reset \(sessions.count)"
    case .upsert(let sessions): "upsert \(sessions.count)"
    case .remove(let ids): "remove \(ids.count)"
    }
  }

  /// The calling thread's CPU time in milliseconds.
  static func threadCPUMilliseconds() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1_000_000
  }
}

extension ConnectionPhase {
  /// The phase's name for a signpost, without what it carries.
  nonisolated var signpostName: String {
    switch self {
    case .disconnected: "disconnected"
    case .discovering: "discovering"
    case .signInRequired: "signInRequired"
    case .signingIn: "signingIn"
    case .awaitingBrowserLogin: "awaitingBrowserLogin"
    case .connecting: "connecting"
    case .connected: "connected"
    case .failed: "failed"
    }
  }
}
