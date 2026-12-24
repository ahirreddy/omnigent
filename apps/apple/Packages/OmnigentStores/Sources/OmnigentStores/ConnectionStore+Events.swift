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
    case .sessionListChanged(let change): sessionList.apply(change)
    case .sessionListLoaded: sessionList.loaded()
    case .offlineChanged(let serverURL):
      offlineChanged(serverURL)
      observeReachability()
    case .savedListShown(let serverURL, let viewerID):
      savedListShown(serverURL, viewerID: viewerID)
    case .sessionOfflineChanged(let id, let offline): conversations[id]?.offlineChanged(offline)
    default: applySessionEvent(event)
    }
  }

  /// Discovers `serverURL`, then connects.
  public func connect(serverURL: String, expectedUserID: String? = nil) async {
    await discover(serverURL: serverURL)
    guard let core, discovery != nil else { return }
    core.setAdminView(enabled: AdminViewPreference.isOn(for: serverURL))
    do {
      let connected = try await core.connect(serverUrl: serverURL, expectedUserId: expectedUserID)
      await eventsSentSoFarApplied()
      phase = connected
      observeReachability()
    } catch {
      record(scope: .connection, coreError(error))
    }
  }

  /// Returns once every event the core has sent by now is applied.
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
    case .sessionHydrated(let id): conversations[id]?.hydrated()
    case .historyPagingChanged(let id, let hasOlder, let isLoading):
      conversations[id]?.historyPagingChanged(hasOlder: hasOlder, isLoading: isLoading)
    case .transcriptReset(let id, let revision, let rows, let header, let sections, let decisions):
      conversations[id]?.reset(
        revision: revision, rows: rows, header: header, sections: sections, decisions: decisions)
    case .transcriptChanged(let id, let revision, let change):
      conversations[id]?.apply(revision: revision, change: change)
    case .decisionsChanged(let id, let decisions): conversations[id]?.decisions.replace(decisions)
    case .sessionFailure(let id, let message): conversations[id]?.failure(message)
    case .sessionClosed(let id): conversations[id]?.closed()
    case .sessionSuperseded(let id, let target): conversations[id]?.superseded(by: target)
    default: applyOtherEvent(event)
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
    default: applyServerEvent(event)
    }
  }

  private func applyListPagesEvent(_ event: CoreEvent) {
    switch event {
    case .sessionListPagingChanged(let hasMore, let isLoading):
      sessionList.paging.pagingChanged(hasMore: hasMore, isLoading: isLoading)
    case .projectsLoaded(let projects, let sortMode):
      sessionList.projectsLoaded(projects, sortMode: sortMode)
    case .projectsFailed(let error): sessionList.projectsError = error
    case .projectFoldersChanged(let folders): sessionList.paging.foldersChanged(folders)
    case .projectFolderFailed(let folderID, let error):
      sessionList.paging.folderFailed(folderID, error)
    default: break
    }
  }

  private func loadServerLists(_ server: ConnectedServer) {
    let list = sessionList
    let offlineHosts = notifications?.offlineHosts
    Task {
      let hosts = await list.loadHosts(serverURL: server.baseUrl)
      offlineHosts?.observe(hosts)
    }
  }

  func reloadHosts() { if let server = connectedServer { loadServerLists(server) } }

  private func applyServerEvent(_ event: CoreEvent) {
    switch event {
    case .notification(let notification): notifications?.notify(notification)
    case .badgeChanged(let ids): notifications?.badge(ids)
    case .hostsChanged:
      hostsRevision += 1
      reloadHosts()
    case .projectsChanged: projectsRevision += 1
    case .unknownUpdate(let frameType):
      unknownUpdates.append(frameType)
      if unknownUpdates.count > 20 { unknownUpdates.removeFirst() }
    case .error(let scope, let error): applyReadFailure(scope: scope, error: error)
    default: applyTasksEvent(event)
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

  private func applyTasksEvent(_ event: CoreEvent) {
    switch event {
    case .sessionJournalAppended(let id, let entry): tasksStores[id]?.journalAppended(entry)
    case .mutedUnseenChanged(let ids):
      let unseen = Set(ids)
      if unseen != mutedUnseenIDs { mutedUnseenIDs = unseen }
    default: break
    }
  }

  // MARK: - Recovery

  /// Clears ``issues`` after the user has seen them.
  public func dismissIssues() { issues = [] }

  private var reachabilitySignal: ReachabilitySignal {
    if isOffline { return .disrupted(.offline) }
    if case .failed(_, let error) = phase, error.isConnectivityProblem {
      return .disrupted(.unreachable(error))
    }
    guard isSignedIn else { return .unsettled }
    switch updatesLink {
    case .live: return .reachable
    case .reconnecting(let reason, let failures, _):
      return failures > 0
        ? .disrupted(.reconnecting(reason: reason, failures: failures)) : .unsettled
    case .failed(let error):
      return error.requiresSignIn ? .unsettled : .disrupted(.unreachable(error))
    case .idle, .connecting, .closed, .stopped: return .unsettled
    }
  }

  private var reachabilityServer: String? {
    if let offlineServerURL { return offlineServerURL }
    switch phase {
    case .discovering(let serverURL), .failed(let serverURL, _): return serverURL
    case .connecting(let baseURL): return baseURL
    case .connected(let server): return server.baseUrl
    case .disconnected, .signInRequired, .signingIn, .awaitingBrowserLogin: return nil
    }
  }

  private func observeReachability() {
    if health.observe(server: reachabilityServer, signal: reachabilitySignal) {
      connectionRecovered()
    }
  }

  private func clearConnectivityErrors() {
    issues.removeAll { $0.error.isConnectivityProblem }
    if let id = offeredPagesIssueID, !issues.contains(where: { $0.id == id }) {
      offeredPagesIssueID = nil
    }
    sessionList.connectionRecovered()
    for conversation in conversations.values { conversation.connectionRecovered() }
  }

  func connectionRecovered() {
    clearConnectivityErrors()
    for open in workspaceStores.keys {
      withMutation(keyPath: \.[fileChangesIn: open]) { fileChangeCounts[open, default: 0] += 1 }
    }
    foreground()
  }

  // MARK: - Offline

  private static let savedCopyLogger = Logger(subsystem: "ai.omnigent", category: "message-cache")

  /// Whether the sidebar and open sessions show what this device saved.
  public var isOffline: Bool { offlineServerURL != nil }

  /// Whether the sidebar shows what this device saved while the app connects.
  public var isShowingSavedList: Bool { savedListServerURL != nil }

  /// Whether to show the server's sessions.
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
      offlineListAccountID = serverURL == savedListServerURL ? savedListAccountID : nil
      offlineServerURL = serverURL
      sessionList.paging.restoreOpenFolders(for: sessionListAccountID)
    }
    if serverURL == nil, !showsSessions { sessionList.clear() }
  }

  func savedListShown(_ serverURL: String?, viewerID: String?) {
    if serverURL != savedListServerURL { savedListServerURL = serverURL }
    let savedViewer = serverURL == nil ? nil : viewerID
    if savedViewer != savedListViewerID { savedListViewerID = savedViewer }
    sessionList.paging.restoreOpenFolders(for: sessionListAccountID)
    if serverURL != nil, let viewerID, !isSignedIn, sessionList.viewerID != viewerID {
      sessionList.viewerID = viewerID
    }
    if serverURL == nil, !showsSessions { sessionList.clear() }
  }

  /// Deletes this device's saved copy of `serverURL`'s sessions, for every account.
  public func forgetSavedServer(_ serverURL: String) {
    core?.forgetSavedServer(serverUrl: serverURL)
  }

  private func logSavedCopyFailure(_ event: CoreEvent) {
    guard case .error(_, let error) = event, case .MessageCache = error else { return }
    Self.savedCopyLogger.error("\(error.message, privacy: .public)")
  }

  // MARK: - Offered Pages

  private static let quietOfferedPagesRetries = 2

  /// Reads the offered pages again now.
  public func reloadOfferedPages() {
    panelFeatureRevision &+= 1
    guard let pages, case .connected(let server) = phase else { return }
    let owner = "\(server.baseUrl)\n\(server.userId)"
    pages.offeredBelong(to: owner)
    workflows?.belong(to: owner)
    if let extensions {
      extensions.belong(to: owner)
      Task { await extensions.reload() }
    }
    offeredPagesReload?.cancel()
    offeredPagesReload = Task { [weak self] in
      var failures = 0
      while let delay = await self?.readOfferedPages(pages, failuresBefore: failures) {
        failures += 1
        guard await sleepIfNotCancelled(for: delay) else { return }
      }
    }
  }

  private func readOfferedPages(_ pages: PagesStore, failuresBefore: Int) async -> Duration? {
    let read = await pages.readOffered()
    guard !Task.isCancelled else { return nil }
    switch read {
    case .read:
      clearOfferedPagesIssue()
      return nil
    case .superseded: return nil
    case .failed(let error):
      guard isSignedIn else { return nil }
      let failures = failuresBefore + 1
      if pages.offered == nil || failures > Self.quietOfferedPagesRetries {
        recordOfferedPagesIssue(error)
      }
      return offeredPagesRetryDelay(failures)
    }
  }

  private func recordOfferedPagesIssue(_ error: CoreError) {
    guard let id = offeredPagesIssueID else {
      offeredPagesIssueID = record(scope: .connection, error)
      return
    }
    if let index = issues.firstIndex(where: { $0.id == id }) {
      issues[index] = CoreIssue(id: id, scope: .connection, error: error)
    }
  }

  private func clearOfferedPagesIssue() {
    guard let id = offeredPagesIssueID else { return }
    offeredPagesIssueID = nil
    issues.removeAll { $0.id == id }
  }

  nonisolated static func offeredPagesBackoff(_ failures: Int) -> Duration {
    .seconds(min(60, 1 << min(max(failures - 1, 0), 6)))
  }

  // MARK: - File Changes

  /// How many file changes reached the workspace of `sessionID`.
  public func fileChanges(in sessionID: String) -> Int {
    access(keyPath: \.[fileChangesIn: sessionID])
    return self[fileChangesIn: sessionID]
  }

  subscript(fileChangesIn sessionID: String) -> Int { fileChangeCounts[sessionID, default: 0] }

  private func countFileChange(in sessionID: String) {
    let changed = sessionList.session(sessionID)
    for open in workspaceStores.keys
    where open == sessionID || Self.sharesWorkspace(changed, sessionList.session(open)) {
      withMutation(keyPath: \.[fileChangesIn: open]) { fileChangeCounts[open, default: 0] += 1 }
    }
  }

  private nonisolated static func sharesWorkspace(
    _ first: SessionSummary?, _ second: SessionSummary?
  ) -> Bool {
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

  private nonisolated static func directories(_ workspace: String) -> [Substring] {
    workspace.split { $0 == "/" || $0 == "\\" }
  }

  // MARK: - Plan Stops

  /// Stops `run`'s plan from its row; its session's Tasks tab shows "Stopping…" at once too.
  @discardableResult
  public func stopWorkflowRun(
    _ run: WorkflowRun, planName: String?, workflowID: String?
  ) async -> Bool {
    guard let workflows else { return false }
    let tasks = tasksStores[run.sessionId]
    let stop = tasks?.beginPlanStop(latest: conversations[run.sessionId]?.latestRequest)
    let sent = await workflows.stop(run, planName: planName, workflowID: workflowID)
    if let stop { tasks?.planStopDelivered(stop, taken: sent) }
    return sent
  }

  /// The runs stopping.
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

extension CoreError {
  var isAwaitingConnection: Bool {
    switch self {
    case .Session(.notConnected, _, _, _, false), .Auth(.notConnected, _, _, _): true
    default: false
    }
  }

  /// Whether this failure only says the server could not be reached, which reconnecting fixes.
  public var isConnectivityProblem: Bool {
    if isAwaitingConnection { return true }
    switch self {
    case .Transport(let kind, _): return kind != .cancelled
    case .HttpStatus(let status, _): return (502...504).contains(status)
    case .Link(let kind, _, let requiresSignIn): return !requiresSignIn && kind != .notFound
    case .Session(let kind, _, _, let requiresSignIn, let deliveryUncertain):
      return !requiresSignIn && !deliveryUncertain
        && [SessionErrorKind.transport, .offline].contains(kind)
    case .Auth(_, let failure, _, _), .Oidc(_, let failure, _): return failure == .transport
    default: return false
    }
  }
}

// MARK: - CoreEventRelay

nonisolated final class CoreEventRelay: CoreListener, Sendable {
  let wakes: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation
  private let state = Mutex(Pending())

  private struct Pending {
    var events: [CoreEvent] = []
    var sent = 0
  }

  var eventsSent: Int { state.withLock { $0.sent } }

  init() { (wakes, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1)) }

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

  func drain() -> [CoreEvent] {
    state.withLock { pending in
      let events = pending.events
      pending.events = []
      return events
    }
  }

  func finish() { continuation.finish() }
}

// MARK: - SidebarLoadSignposts

/// Signposts that time the sidebar's loading, from launch to every list event and sidebar build.
nonisolated public enum SidebarLoadSignposts {
  /// The sidebar's signposter.
  public static let signposter = OSSignposter(
    subsystem: "ai.omnigent.performance", category: "sidebar")

  /// Whether something records them.
  public static var isEnabled: Bool { signposter.isEnabled }

  /// Marks a moment of the load: `name` with `detail`, and the thread's CPU time so far.
  public static func mark(_ name: StaticString, _ detail: @autoclosure () -> String = "") {
    guard signposter.isEnabled else { return }
    let cpu = threadCPUMilliseconds()
    let text = detail()
    signposter.emitEvent(name, "\(text, privacy: .public) cpu=\(cpu)")
  }

  /// Runs `body` inside an interval named `name`, its end carrying `detail` and the CPU time.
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

  static func threadCPUMilliseconds() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1_000_000
  }
}

extension ConnectionPhase {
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
