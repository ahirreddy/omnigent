import Darwin
public import Foundation
import OSLog
public import Observation
public import OmnigentCoreFFI
public import OmnigentServices
import Synchronization
public import os

/// Connection to one Omnigent server.
@Observable public final class ConnectionStore {
  /// Where discovery stands.
  public enum State: Equatable {
    case idle
    case loading(serverURL: String)
    case connected(ServerDiscovery)
    case failed(serverURL: String, message: String)
    /// The server URL being or last discovered, `nil` while idle.
    public var serverURL: String? {
      switch self {
      case .idle: nil
      case .loading(let serverURL), .failed(let serverURL, _): serverURL
      case .connected(let discovery): discovery.baseUrl
      }
    }
  }
  /// The current discovery state.
  public internal(set) var state: State = .idle
  /// The connection and sign-in phase, as the core reports it.
  public internal(set) var phase: ConnectionPhase = .disconnected {
    didSet {
      sessionList.paging.restoreOpenFolders(for: sessionListAccountID)
      if case .connected(let previous) = oldValue, oldValue != phase {
        if case .connected(let current) = phase, previous.accountId == current.accountId { return }
        signedInGeneration &+= 1
      }
    }
  }
  /// Identifies this uninterrupted sign-in, including when the same user signs back in.
  public private(set) var signedInGeneration: UInt64 = 0
  @ObservationIgnored private var sharedConversationIDs: Set<String> = []
  @ObservationIgnored private var sharedOnlyIDs: Set<String> = []
  /// The session-updates socket's state.
  public internal(set) var updatesLink: LinkState = .idle
  /// Whether the server can be reached, which every connection warning shows, and "Reconnected".
  public let health = ConnectionHealth()
  /// Failures outside an open conversation, newest last.
  public internal(set) var issues: [CoreIssue] = []
  /// A browser-ticket sign-in waiting for approval.
  public internal(set) var browserLogin: BrowserLoginInfo?
  /// The server whose saved sessions show because it could not be reached.
  public internal(set) var offlineServerURL: String?
  /// The server whose saved sessions show while the app connects to it.
  public internal(set) var savedListServerURL: String?
  /// The owner reported by the displayed saved list. Older caches may omit it.
  public internal(set) var savedListViewerID: String?
  var offlineListAccountID: String?
  /// Bumped when the server's host inventory changes.
  public internal(set) var hostsRevision = 0
  /// Bumped when the server's project list changes.
  public internal(set) var projectsRevision = 0
  @ObservationIgnored var fileChangeCounts: [String: Int] = [:]
  /// Bumped when the bearer was renewed in place (no reconnect).
  public internal(set) var credentialRotations = 0
  /// When the current credential expires, in ms since the Unix epoch, after a renewal.
  public internal(set) var credentialExpiresAtMs: UInt64?
  /// A Databricks sign-in waiting for the sign-in sheet's callback.
  public internal(set) var databricksChallenge: DatabricksChallenge?
  /// Update frame types this client did not know, newest last.
  public internal(set) var unknownUpdates: [String] = []
  /// Muted sessions with activity the user has not seen (`mutedUnseenChanged`).
  public internal(set) var mutedUnseenIDs: Set<String> = []
  /// Events applied so far.
  public internal(set) var eventsApplied = 0
  /// The session list.
  public let sessionList = SessionListStore()
  /// Notifications and the badge.
  public let notifications: NotificationsStore?
  /// Agent browser actions; install its `performer` to run them.
  public let browserActions: BrowserActionStore?
  /// Open conversations, by session id; ``openConversation(_:)`` reads one session's.
  public private(set) var conversations: [String: ConversationStore] = [:]
  @ObservationIgnored private var pendingComposers: [String: ComposerStore] = [:]
  /// Workspace stores of open sessions, by session id.
  public internal(set) var workspaceStores: [String: WorkspaceStore] = [:]
  /// Terminal lists of open sessions, by session id.
  public internal(set) var terminalStores: [String: SessionTerminalsStore] = [:]
  /// The Tasks tab's journals of open sessions, by session id.
  public internal(set) var tasksStores: [String: SessionTasksStore] = [:]
  @ObservationIgnored var panelFeatureRevision: UInt64 = 0
  /// The new-session form, once created.
  public internal(set) var creationStore: CreationStore?
  /// Automations, Usage and the Inbox's comments and replies; `nil` when the core did not start.
  public let pages: PagesStore?
  /// The Canvas page's sessions and layout; `nil` when the core did not start.
  public let canvas: CanvasStore?
  /// Saved workflows; `nil` when the core did not start.
  public let workflows: WorkflowsStore?
  /// The server's extensions; `nil` when the core did not start.
  public let extensions: ExtensionsStore?
  /// Keeps composer drafts across launches; `nil` keeps them in memory only.
  public var draftArchive: ComposerDraftArchive? { didSet { markSavedDrafts() } }
  /// The core, or `nil` when it could not start (see ``issues``).
  public let core: ClientCore?
  @ObservationIgnored var uploadHTTP: (any HttpTransport)?
  let relay = CoreEventRelay()
  var eventWaiters: [(target: Int, resume: CheckedContinuation<Void, Never>)] = []
  private var pump: Task<Void, Never>?
  private var preferenceWatch: Task<Void, Never>?
  @ObservationIgnored var offeredPagesReload: Task<Void, Never>?
  @ObservationIgnored var offeredPagesIssueID: Int?
  @ObservationIgnored var offeredPagesRetryDelay: (Int) -> Duration = ConnectionStore
    .offeredPagesBackoff
  private var attempt = 0
  private var nextIssueID = 0
  private var signedInUserID: String?
  private init(core: ClientCore?, uploadTransport: (any HttpTransport)?, startupError: CoreError?) {
    (self.core, uploadHTTP) = (core, uploadTransport)
    let list = sessionList
    notifications = core.map { NotificationsStore(core: $0, list: list) }
    (browserActions, pages, canvas) = (
      core.map(BrowserActionStore.init), core.map { PagesStore(core: $0) },
      core.map { CanvasStore(core: $0) }
    )
    (workflows, extensions) = (core.map(WorkflowsStore.init), core.map(ExtensionsStore.init))
    if let core {
      sessionList.core = core
      sessionList.eventsBeforeAnswer = { [weak self] in await self?.eventsSentSoFarApplied() }
      sessionList.hostReads.reload = { [weak self] in self?.reloadHosts() }
      _ = core.subscribe(listener: relay)
      pump = Task { [weak self, relay] in
        for await _ in relay.wakes {
          guard let self else { return }
          for event in relay.drain() { apply(event) }
        }
      }
      preferenceWatch = Self.watchBackgroundTitles(core)
    } else if let startupError {
      record(scope: .connection, startupError)
      phase = .failed(serverUrl: "", error: startupError)
    }
  }
  /// Creates a store over an existing core and starts applying its events.
  public convenience init(core: ClientCore, uploadTransport: (any HttpTransport)? = nil) {
    self.init(core: core, uploadTransport: uploadTransport, startupError: nil)
  }
  /// A store over the host's services.
  public convenience init(services: HostServices = .live(), config: HostConfig = .app) {
    self.init(http: services.http, services: services, config: config)
  }
  /// A store whose REST requests go through `transport`; everything else is live.
  public convenience init(transport: any HttpTransport) {
    self.init(http: transport, services: .live(), config: .app)
  }
  private convenience init(http: any HttpTransport, services: HostServices, config: HostConfig) {
    do {
      let core = try ClientCore(
        http: http, streams: services.eventStreams, sockets: services.webSockets,
        clock: services.clock, scheduler: services.scheduler, secureStore: services.secureStore,
        entropy: services.entropy, config: config)
      self.init(core: core, uploadTransport: http, startupError: nil)
    } catch { self.init(core: nil, uploadTransport: nil, startupError: coreError(error)) }
  }
  isolated deinit {
    pump?.cancel()
    preferenceWatch?.cancel()
    offeredPagesReload?.cancel()
    relay.finish()
    core?.shutdown()
  }
  /// Runs discovery against `serverURL` and publishes the outcome in ``state``.
  public func discover(serverURL: String) async {
    let trimmed = serverURL.trimmed
    attempt += 1
    let current = attempt
    state = .loading(serverURL: trimmed)
    guard let core else {
      state = .failed(serverURL: trimmed, message: issues.last?.error.message ?? "No core")
      return
    }
    let next: State
    do { next = .connected(try await core.discoverServer(serverUrl: trimmed)) } catch {
      next = .failed(serverURL: trimmed, message: Self.describe(error))
    }
    if current == attempt { state = next }
  }
  /// Signs in with a username and password (accounts mode).
  public func signIn(username: String, password: String) async -> ConnectedServer? {
    await connectionCall { try await $0.signInWithPassword(username: username, password: password) }
  }
  /// Starts a native OIDC sign-in redirecting to `redirectURI`.
  public func beginBrowserSignIn(redirectURI: String) -> OidcChallenge? {
    syncConnectionCall { try $0.beginOidcSignIn(redirectUri: redirectURI) }
  }
  /// Finishes a native OIDC sign-in with the callback the sheet or listener received.
  public func completeBrowserSignIn(_ challenge: OidcChallenge, callbackURL: URL) async
    -> ConnectedServer?
  {
    await connectionCall {
      try await $0.completeOidcSignIn(
        attemptId: challenge.attemptId, callbackUrl: callbackURL.absoluteString)
    }
  }
  /// Abandons a native OIDC sign-in (the user closed the sheet).
  public func cancelBrowserSignIn(_ challenge: OidcChallenge) {
    core?.cancelOidcSignIn(attemptId: challenge.attemptId)
  }
  /// Starts the browser-ticket sign-in; ``browserLogin`` holds the page to open.
  public func beginBrowserTicketSignIn() async {
    if let login = await connectionCall({ try await $0.beginBrowserLogin() }) {
      browserLogin = login
    }
  }
  private func connectionCall<Value>(
    scope: ErrorScope = .connection, _ body: (ClientCore) async throws -> Value
  ) async -> Value? {
    guard let core else { return nil }
    do { return try await body(core) } catch {
      record(scope: scope, coreError(error))
      return nil
    }
  }
  private func syncConnectionCall<Value>(_ body: (ClientCore) throws -> Value) -> Value? {
    guard let core else { return nil }
    do { return try body(core) } catch {
      record(scope: .connection, coreError(error))
      return nil
    }
  }
  /// Signs out and forgets the saved credential.
  @discardableResult public func signOut() async -> CoreError? {
    guard let core else { return nil }
    phase = .disconnected
    forgetAccount()
    do {
      try await core.signOut()
      return nil
    } catch {
      let failure = coreError(error)
      record(scope: .connection, failure)
      return failure
    }
  }
  /// Ends the connection and every stream.
  public func disconnect() {
    phase = .disconnected
    core?.disconnect()
  }
  /// Returns to ``State/idle`` and drops any in-flight outcome.
  public func reset() {
    (attempt, state) = (attempt + 1, .idle)
    disconnect()
  }
  private func ensureConversation(_ sessionID: String) -> ConversationStore? {
    if let existing = conversations[sessionID] { return existing }
    guard let core else { return nil }
    let pendingComposer = pendingComposers.removeValue(forKey: sessionID)
    pendingComposer?.sendFinished = nil
    let store = ConversationStore(
      sessionID: sessionID, core: core, pendingComposer: pendingComposer,
      listStatus: ListStatusExpectation(list: sessionList, sessionID: sessionID))
    store.tools.goalChanged = { [weak sessionList] in sessionList?.setOpenGoal($0, for: sessionID) }
    store.composer.uploadHTTP = uploadHTTP
    store.composer.draftChanged = { [weak sessionList] in sessionList?.setDraft(sessionID, $0) }
    store.composer.eventsBeforeAnswer = { [weak self] in await self?.eventsSentSoFarApplied() }
    if pendingComposer == nil { keepDraft(of: store) }
    withMutation(keyPath: \.[open: sessionID]) { conversations[sessionID] = store }
    core.openSession(sessionId: sessionID)
    return store
  }
  /// One session's open conversation: another session opening or closing leaves its reader alone.
  public func openConversation(_ sessionID: String) -> ConversationStore? {
    access(keyPath: \.[open: sessionID])
    return self[open: sessionID]
  }
  private subscript(open sessionID: String) -> ConversationStore? { _conversations[sessionID] }
  /// Closes the stream while preserving the identity of any send still being resolved.
  public func closeConversation(_ sessionID: String) {
    if sharedConversationIDs.contains(sessionID) {
      sharedOnlyIDs.insert(sessionID)
      return
    }
    preservePendingComposer(sessionID)
    _conversations[sessionID]?.tools.goalChanged = nil
    sessionList.setOpenGoal(nil, for: sessionID)
    withMutation(keyPath: \.[open: sessionID]) { conversations[sessionID] = nil }
    dropStores(of: sessionID)
    core?.closeSession(sessionId: sessionID)
  }
  @discardableResult func record(scope: ErrorScope, _ error: CoreError) -> Int {
    nextIssueID += 1
    issues.appendCapped(CoreIssue(id: nextIssueID, scope: scope, error: error), limit: 50)
    return nextIssueID
  }
  /// The session the user is looking at, for notifications and the badge.
  public func setView(sessionID: String?, focused: Bool) {
    core?.setView(activeSessionId: sessionID, windowFocused: focused)
  }
  /// Marks `sessionID` seen, as opening it does.
  @discardableResult public func markSeen(_ sessionID: String) async -> Bool {
    await connectionCall(scope: .session(sessionId: sessionID)) {
      try await $0.markSessionSeen(sessionId: sessionID)
    } != nil
  }
  /// The store of `sessionID`, opening the conversation (stream and history) on first use.
  public func conversation(_ sessionID: String) -> ConversationStore? {
    sharedOnlyIDs.remove(sessionID)
    return ensureConversation(sessionID)
  }
  /// Shares an open stream or starts one owned by the Mac's phone sharing session.
  public func sharedConversation(_ sessionID: String) -> ConversationStore? {
    if conversations[sessionID] == nil { sharedOnlyIDs.insert(sessionID) }
    sharedConversationIDs.insert(sessionID)
    return ensureConversation(sessionID)
  }
  /// Releases the phone's stream without closing a conversation open in a Mac window.
  public func releaseSharedConversation(_ sessionID: String) {
    sharedConversationIDs.remove(sessionID)
    if sharedOnlyIDs.remove(sessionID) != nil { closeConversation(sessionID) }
  }
  /// Starts a Databricks workspace sign-in.
  @discardableResult public func beginDatabricksSignIn(loopbackPort: UInt16? = nil)
    -> DatabricksChallenge?
  {
    syncConnectionCall { core in
      let challenge = try core.beginDatabricksSignIn(loopbackPort: loopbackPort)
      databricksChallenge = challenge
      return challenge
    }
  }
  /// Finishes a Databricks sign-in with the callback the sheet intercepted.
  public func completeDatabricksSignIn(_ challenge: DatabricksChallenge, callbackURL: URL) async
    -> ConnectedServer?
  {
    guard let core else { return nil }
    if databricksChallenge?.attemptId == challenge.attemptId { databricksChallenge = nil }
    do {
      return try await core.completeDatabricksSignIn(
        attemptId: challenge.attemptId, callbackUrl: callbackURL.absoluteString)
    } catch {
      let error = coreError(error)
      if !error.isCancellation { record(scope: .connection, error) }
      return nil
    }
  }
  /// Abandons a Databricks sign-in (the sheet closed or could not be presented).
  public func cancelDatabricksSignIn(_ challenge: DatabricksChallenge) {
    if databricksChallenge?.attemptId == challenge.attemptId { databricksChallenge = nil }
    core?.cancelDatabricksSignIn(attemptId: challenge.attemptId)
  }
  /// The new-session form's store, created on first use.
  public func creation() -> CreationStore? {
    if let creationStore { return creationStore }
    guard let core else { return nil }
    let store = CreationStore(core: core)
    store.conversation = { [weak self] in self?.conversation($0) }
    creationStore = store
    return store
  }
  /// The sharing of `sessionID`: a new store each time the Share sheet opens.
  public func share(sessionID: String) -> ShareStore? {
    guard let core else { return nil }
    let store = ShareStore(core: core, sessionID: sessionID)
    (store.policy, store.workspace) = (pages?.offered, sessionList.session(sessionID)?.workspace)
    return store
  }
  /// A store for this server's settings in the Settings window.
  public func serverSettings() -> ServerSettingsStore? { core.map(ServerSettingsStore.init) }
  /// The workspace (files, search, changes, diffs) of `sessionID`, created on first use.
  public func workspace(_ sessionID: String, environmentID: String = "default") -> WorkspaceStore? {
    if let existing = workspaceStores[sessionID], existing.environmentID == environmentID {
      return existing
    }
    guard let core else { return nil }
    let store = WorkspaceStore(sessionID: sessionID, environmentID: environmentID, core: core)
    store.viewerID = { [weak self] in self?.sessionList.viewerID }
    store.ownerMayBrowse = { [weak self] in
      guard let self else { return false }
      let (row, header) = (sessionList.session(sessionID), conversations[sessionID]?.header)
      guard row != nil || header?.isPlaceholder == false else { return false }
      return (header?.permissionLevel ?? row?.permissionLevel).map { $0 >= 4 } ?? true
    }
    store.sessionFolder = { [weak self] in
      environmentID == "default" ? self?.sessionList.session(sessionID)?.workspace : nil
    }
    store.comparisonServer = state.serverURL
    workspaceStores[sessionID] = store
    return store
  }
  /// The terminal list of `sessionID`, created on first use.
  public func terminals(_ sessionID: String) -> SessionTerminalsStore? {
    if let existing = terminalStores[sessionID] { return existing }
    guard let core else { return nil }
    let store = SessionTerminalsStore(sessionID: sessionID, core: core)
    terminalStores[sessionID] = store
    return store
  }
  /// Reloads the session list.
  public func refreshSessions() { core?.refreshSessions() }
  /// The app returned to the foreground or the Mac woke.
  public func foreground() {
    core?.foreground()
    reloadOfferedPages()
  }
  /// Creates an accounts-mode account and signs in with it.
  public func createAccount(invite: String?, username: String, password: String) async
    -> ConnectedServer?
  {
    await connectionCall { core in
      if let invite {
        return try await core.registerAccount(
          invite: invite, username: username, password: password)
      }
      return try await core.createFirstAdmin(username: username, password: password)
    }
  }
  private func forgetAccount() {
    sessionList.clear()
    (sharedConversationIDs, sharedOnlyIDs) = ([], [])
    for sessionID in conversations.keys { closeConversation(sessionID) }
    for composer in pendingComposers.values {
      (composer.draftChanged, composer.draftStored, composer.sendFinished) = (nil, nil, nil)
    }
    (pendingComposers, workspaceStores, terminalStores, creationStore, signedInUserID) = (
      [:], [:], [:], nil, nil
    )
  }
  func accountConnected(_ userID: String) {
    if let signedInUserID, signedInUserID != userID { forgetAccount() }
    signedInUserID = userID
  }
  private func preservePendingComposer(_ sessionID: String) {
    guard let composer = conversations[sessionID]?.composer, composer.needsSendReceipt
    else { return }
    pendingComposers[sessionID] = composer
    composer.sendFinished = { [weak self, weak composer] in
      guard let self, let composer, !composer.needsSendReceipt,
        pendingComposers[sessionID] === composer
      else { return }
      pendingComposers.removeValue(forKey: sessionID)
    }
  }
  func markSavedDrafts() {
    guard let archive = draftArchive, let account = connectedServer?.accountId else { return }
    if let failure = archive.lastError {
      record(scope: .connection, .InvalidState(message: failure))
    }
    for sessionID in archive.sessions(account: account) { sessionList.setDraft(sessionID, true) }
  }
  private func keepDraft(of store: ConversationStore) {
    let sessionID = store.sessionID
    store.composer.draftStored = { [weak self] draft in
      guard let self, let archive = draftArchive, let account = connectedServer?.accountId
      else { return }
      archive.record(draft, account: account, session: sessionID) { [weak self] message in
        self?.record(scope: .session(sessionId: sessionID), .InvalidState(message: message))
      }
    }
    guard let core, let account = connectedServer?.accountId,
      let saved = draftArchive?.draft(account: account, session: sessionID)
    else { return }
    do {
      let current = try core.composerText(sessionId: sessionID)
      if current.isEmpty || current == saved.message { store.composer.restore(saved) }
    } catch { record(scope: .session(sessionId: sessionID), coreError(error)) }
  }
  static func watchBackgroundTitles(_ core: ClientCore) -> Task<Void, Never> {
    watchBackgroundTitles(in: .standard) { [weak core] in
      core?.setBackgroundSessionTitles(enabled: $0)
    }
  }
  static func watchBackgroundTitles(
    in defaults: UserDefaults, apply: @escaping @MainActor (Bool) -> Void
  ) -> Task<Void, Never> {
    var applied = SessionPreferences.backgroundTitles(in: defaults)
    apply(applied)
    return Task {
      for await _ in NotificationCenter.default.notifications(
        named: UserDefaults.didChangeNotification)
      {
        let enabled = SessionPreferences.backgroundTitles(in: defaults)
        guard enabled != applied else { continue }
        applied = enabled
        apply(enabled)
      }
    }
  }
  /// Whether discovery is in flight.
  public var isLoading: Bool { if case .loading = state { true } else { false } }
  /// Whether discovery succeeded and the server is usable.
  public var isConnected: Bool { discovery != nil }
  /// Whether the core is connected and signed in.
  public var isSignedIn: Bool { connectedServer != nil }
  /// The server the core is connected to.
  public var connectedServer: ConnectedServer? {
    if case .connected(let server) = phase { server } else { nil }
  }
  /// The discovered server, when connected.
  public var discovery: ServerDiscovery? {
    if case .connected(let discovery) = state { discovery } else { nil }
  }
  /// The failure message, when discovery failed.
  public var errorMessage: String? {
    if case .failed(_, let message) = state { message } else { nil }
  }
  /// Turns the admin view on or off for this server and connects again with it.
  public func setAdminView(_ enabled: Bool) async {
    guard let server = connectedServer else { return }
    AdminViewPreference.set(enabled, for: server.baseUrl)
    await connect(serverURL: server.baseUrl, expectedUserID: server.userId)
  }
}
extension ConnectionStore {
  func apply(_ event: CoreEvent) {
    eventsApplied += 1
    defer { if !eventWaiters.isEmpty { resumeEventWaiters() } }
    if case .error(_, let error) = event, case .MessageCache = error {
      Self.savedCopyLogger.error("\(error.message, privacy: .public)")
    }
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
      setIfChanged(on: self, \.updatesLink, to: state)
      observeReachability()
    case .sessionListChanged(let change): sessionList.apply(change)
    case .sessionListLoaded: sessionList.loaded()
    case .offlineChanged(let serverURL):
      offlineChanged(serverURL)
      observeReachability()
    case .savedListShown(let serverURL, let viewerID): savedListShown(serverURL, viewerID: viewerID)
    case .unreadChanged(let ids): setIfChanged(on: sessionList, \.unreadIDs, to: Set(ids))
    case .mutedUnseenChanged(let ids): setIfChanged(on: self, \.mutedUnseenIDs, to: Set(ids))
    default: applySessionEvent(event)
    }
  }
  private func applySessionEvent(_ event: CoreEvent) {
    switch event {
    case .sessionOfflineChanged(let id, let offline): conversations[id]?.offlineChanged(offline)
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
    default: applyWorkspaceEvent(event)
    }
  }
  private func applyWorkspaceEvent(_ event: CoreEvent) {
    switch event {
    case .sessionSuperseded(let id, let target): conversations[id]?.superseded(by: target)
    case .sessionJournalAppended(let id, let entry): tasksStores[id]?.journalAppended(entry)
    case .changedFiles(let id, let environment, let update):
      workspaceStores[id]?.changedFilesInvalidated(environmentID: environment, update: update)
      countFileChange(in: id)
    case .terminalsChanged(let id, let rows, let harness):
      terminals(id)?.apply(terminals: rows, harness: harness)
    case .sessionListPagingChanged(let hasMore, let isLoading):
      sessionList.paging.pagingChanged(hasMore: hasMore, isLoading: isLoading)
    case .projectsLoaded(let projects, let sortMode):
      sessionList.projectsLoaded(projects, sortMode: sortMode)
    case .projectsFailed(let error): sessionList.projectsError = error
    case .projectFoldersChanged(let folders): sessionList.paging.foldersChanged(folders)
    case .projectFolderFailed(let folderID, let error):
      sessionList.paging.folderFailed(folderID, error)
    default: applyServerEvent(event)
    }
  }
  private func applyServerEvent(_ event: CoreEvent) {
    switch event {
    case .credentialRotated(let expiresAt):
      (credentialExpiresAtMs, credentialRotations) = (expiresAt, credentialRotations + 1)
      reloadOfferedPages()
    case .browserActionRequested(let id, let actionID, let action, let args):
      guard let browserActions else { return }
      let request = BrowserActionRequest(
        sessionId: id, actionId: actionID, action: action, argsJson: args)
      Task { await browserActions.handle(request) }
    case .notification(let notification): notifications?.notify(notification)
    case .badgeChanged(let ids): notifications?.badge(ids)
    case .hostsChanged:
      hostsRevision += 1
      reloadHosts()
    case .projectsChanged: projectsRevision += 1
    case .unknownUpdate(let frameType): unknownUpdates.appendCapped(frameType, limit: 20)
    case .error(let scope, let error): applyReadFailure(scope: scope, error: error)
    default: break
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
    } catch { record(scope: .connection, coreError(error)) }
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
    setIfChanged(on: self, \.phase, to: phase)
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
  private func loadServerLists(_ server: ConnectedServer) {
    let (list, offlineHosts) = (sessionList, notifications?.offlineHosts)
    Task { offlineHosts?.observe(await list.loadHosts(serverURL: server.baseUrl)) }
  }
  func reloadHosts() { if let server = connectedServer { loadServerLists(server) } }
  private func applyReadFailure(scope: ErrorScope, error: CoreError) {
    if isSignedIn && error.isAwaitingConnection { return }
    if case .session(let id) = scope, let conversation = conversations[id] {
      conversation.recordStreamFailure(error)
    } else {
      record(scope: scope, error)
    }
    if scope == .sessionList { sessionList.failed(error) }
  }
  /// Clears ``issues`` after the user has seen them.
  public func dismissIssues() { issues = [] }
  private var reachabilitySignal: ReachabilitySignal {
    if isOffline { return .disrupted(.offline) }
    if case .failed(_, let error) = phase, error.isConnectivityProblem {
      return .disrupted(.unreachable(error))
    }
    guard isSignedIn else { return .unsettled }
    return switch updatesLink {
    case .live: .reachable
    case .reconnecting(let reason, let failures, _):
      failures > 0 ? .disrupted(.reconnecting(reason: reason, failures: failures)) : .unsettled
    case .failed(let error): error.requiresSignIn ? .unsettled : .disrupted(.unreachable(error))
    case .idle, .connecting, .closed, .stopped: .unsettled
    }
  }
  private var reachabilityServer: String? {
    if let offlineServerURL { return offlineServerURL }
    return switch phase {
    case .discovering(let url), .failed(let url, _), .connecting(let url): url
    case .connected(let server): server.baseUrl
    case .disconnected, .signInRequired, .signingIn, .awaitingBrowserLogin: nil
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
    return offlineServerURL != nil ? offlineListAccountID : savedListAccountID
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
    setIfChanged(on: self, \.savedListServerURL, to: serverURL)
    setIfChanged(on: self, \.savedListViewerID, to: serverURL == nil ? nil : viewerID)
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
    let (firstPath, secondPath) = (directories(first.workspace), directories(second.workspace))
    return firstPath.starts(with: secondPath) || secondPath.starts(with: firstPath)
  }
  private nonisolated static func directories(_ workspace: String) -> [Substring] {
    workspace.split { $0 == "/" || $0 == "\\" }
  }
  /// Stops `run`'s plan from its row; its session's Tasks tab shows "Stopping…" at once too.
  @discardableResult public func stopWorkflowRun(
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
      if let tasks = tasksStores[run.sessionId],
        tasks.isPlanStopping(
          working: isWorkflowRunWorking(run: run),
          latest: conversations[run.sessionId]?.latestRequest)
      {
        stopping.insert(run.id)
      }
    }
    return stopping
  }
}
/// Device preferences the core applies to its requests, under the web's local-storage keys.
public enum SessionPreferences {
  /// "Automatically name new sessions".
  public static let backgroundTitlesKey = "omnigent:background-session-titles"
  /// The stored value of ``backgroundTitlesKey``.
  public static func backgroundTitles(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: backgroundTitlesKey) as? Bool ?? true
  }
}
/// Whether an admin uses the admin view on a server.
public enum AdminViewPreference {
  static func key(for serverURL: String) -> String? {
    guard let components = URLComponents(string: serverURL), let host = components.host,
      !host.isEmpty
    else { return nil }
    let scheme = components.scheme?.lowercased() ?? "https"
    let port = components.port.map { ":\($0)" } ?? ""
    return "omnigent.admin-view-off.\(scheme)://\(host.lowercased())\(port)"
  }
  /// Whether the admin view is on for `serverURL`: on unless the admin turned it off there.
  public static func isOn(for serverURL: String, defaults: UserDefaults = .standard) -> Bool {
    key(for: serverURL).map { !defaults.bool(forKey: $0) } ?? true
  }
  /// Keeps the admin view on or off for `serverURL`'s origin.
  public static func set(_ enabled: Bool, for serverURL: String, defaults: UserDefaults = .standard)
  {
    guard let key = key(for: serverURL) else { return }
    if enabled { defaults.removeObject(forKey: key) } else { defaults.set(true, forKey: key) }
  }
}
/// Previews and the offline sample use the core's demo server.
public enum PreviewData {
  /// The address the offline sample server answers on; the demo connects to it on launch.
  public static let demoServerURL = "http://127.0.0.1:6767"
  /// A store over the offline sample server, not yet connected.
  public static func demoStore() throws -> ConnectionStore {
    ConnectionStore(core: try ClientCore.newDemo(clock: SystemClock(), scheduler: TaskScheduler()))
  }
  /// A store connected to the offline sample server, with its session list loaded.
  public static func connectedDemoStore() async throws -> ConnectionStore {
    let store = try demoStore()
    await store.connect(serverURL: demoServerURL)
    if let issue = store.issues.last { throw issue.error }
    return store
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
    return switch self {
    case .Transport(let kind, _): kind != .cancelled
    case .HttpStatus(let status, _): (502...504).contains(status)
    case .Link(let kind, _, let requiresSignIn): !requiresSignIn && kind != .notFound
    case .Session(let kind, _, _, let requiresSignIn, let deliveryUncertain):
      !requiresSignIn && !deliveryUncertain
        && [SessionErrorKind.transport, .offline].contains(kind)
    case .Auth(_, let failure, _, _), .Oidc(_, let failure, _): failure == .transport
    default: false
    }
  }
}
nonisolated final class CoreEventRelay: CoreListener, Sendable {
  let wakes: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation
  private let state = Mutex((events: [CoreEvent](), sent: 0))
  var eventsSent: Int { state.withLock { $0.sent } }
  init() { (wakes, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1)) }
  func onEvent(event: CoreEvent) {
    if SidebarLoadSignposts.isEnabled, let kind = SidebarLoadSignposts.kind(of: event) {
      SidebarLoadSignposts.mark("core event", kind)
    }
    state.withLock {
      $0.events.append(event)
      $0.sent += 1
    }
    continuation.yield()
  }
  func drain() -> [CoreEvent] {
    state.withLock { pending in
      defer { pending.events = [] }
      return pending.events
    }
  }
  func finish() { continuation.finish() }
}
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
    let (cpu, text) = (threadCPUMilliseconds(), detail())
    signposter.emitEvent(name, "\(text, privacy: .public) cpu=\(cpu)")
  }
  /// Runs `body` inside an interval named `name`, its end carrying `detail` and the CPU time.
  public static func measure<Result>(
    _ name: StaticString, detail: (Result) -> String = { _ in "" }, _ body: () throws -> Result
  ) rethrows -> Result {
    guard signposter.isEnabled else { return try body() }
    let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
    let result = try body()
    let (cpu, text) = (threadCPUMilliseconds(), detail(result))
    signposter.endInterval(name, state, "\(text, privacy: .public) cpu=\(cpu)")
    return result
  }
  /// What a sidebar event is, with its rows; `nil` for other events.
  public static func kind(of event: CoreEvent) -> String? {
    switch event {
    case .connectionChanged(let phase): "phase \(phase.signpostName)"
    case .sessionListChanged(let change): listChangeKind(change)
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
  private static func listChangeKind(_ change: SessionListChange) -> String {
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
