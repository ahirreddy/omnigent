public import Foundation
public import Observation
public import OmnigentCoreFFI
public import OmnigentServices

/// Connection to one Omnigent server: discovery, sign-in, and the root of the stores fed by the
/// core's events (session list, open conversations, notifications). Errors are kept as state.
@Observable
public final class ConnectionStore {
  /// Where discovery stands.
  public enum State: Equatable {
    /// No discovery has run yet, or the store was reset.
    case idle
    /// Discovery of `serverURL` is in flight.
    case loading(serverURL: String)
    /// The server answered with its manifest.
    case connected(ServerDiscovery)
    /// Discovery of `serverURL` failed; `message` is suitable for display.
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
  /// The server whose saved sessions show because it could not be reached; `nil` when online
  /// or when nothing was saved. See ``isOffline``.
  public internal(set) var offlineServerURL: String?
  /// The server whose saved sessions show while the app connects to it, until its own list
  /// replaces them; `nil` otherwise. See ``isShowingSavedList``.
  public internal(set) var savedListServerURL: String?
  /// The owner reported by the displayed saved list. Older caches may omit it.
  public internal(set) var savedListViewerID: String?
  /// Verified owner when the same saved list continues offline.
  var offlineListAccountID: String?
  /// Bumped when the server's host inventory changes.
  public internal(set) var hostsRevision = 0
  /// Bumped when the server's project list changes.
  public internal(set) var projectsRevision = 0
  /// File changes that reached each open session's workspace; read with `fileChanges(in:)`.
  @ObservationIgnored var fileChangeCounts: [String: Int] = [:]
  /// Bumped when the bearer was renewed in place (no reconnect).
  public internal(set) var credentialRotations = 0
  /// When the current credential expires, in ms since the Unix epoch, after a renewal.
  public internal(set) var credentialExpiresAtMs: UInt64?
  /// A Databricks sign-in waiting for the sign-in sheet's callback.
  public internal(set) var databricksChallenge: DatabricksChallenge?
  /// Update frame types this client did not know, newest last.
  public internal(set) var unknownUpdates: [String] = []
  /// Muted sessions with activity the user has not seen (`mutedUnseenChanged`): they show no
  /// unread, but their menus offer Mark as read.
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
  /// Invalidates capability reads when credentials, the connection or the offered pages refresh.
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
  public var draftArchive: ComposerDraftArchive? {
    didSet { markSavedDrafts() }
  }

  /// The core, or `nil` when it could not start (see ``issues``).
  public let core: ClientCore?
  @ObservationIgnored var uploadHTTP: (any HttpTransport)?
  let relay = CoreEventRelay()
  /// Callers of ``eventsSentSoFarApplied()``, each with the count of events it waits for.
  var eventWaiters: [(target: Int, resume: CheckedContinuation<Void, Never>)] = []
  private var pump: Task<Void, Never>?
  private var preferenceWatch: Task<Void, Never>?
  /// The offered pages' read and its retries, while they run.
  @ObservationIgnored var offeredPagesReload: Task<Void, Never>?
  /// The issue a failed read of the offered pages recorded, until a read succeeds.
  @ObservationIgnored var offeredPagesIssueID: Int?
  /// How long to wait before reading the offered pages again after `failures` failed reads.
  @ObservationIgnored var offeredPagesRetryDelay: (Int) -> Duration = ConnectionStore
    .offeredPagesBackoff
  private var attempt = 0
  private var nextIssueID = 0
  /// Who connected last; open conversations belong to them.
  private var signedInUserID: String?

  /// Creates a store over an existing core and starts applying its events.
  /// - Parameters:
  ///   - core: The Rust client core.
  ///   - uploadTransport: The same host transport, for cancellable uploads.
  public init(core: ClientCore, uploadTransport: (any HttpTransport)? = nil) {
    self.core = core
    uploadHTTP = uploadTransport
    notifications = NotificationsStore(core: core, list: sessionList)
    browserActions = BrowserActionStore(core: core)
    pages = PagesStore(core: core)
    canvas = CanvasStore(core: core)
    workflows = WorkflowsStore(core: core)
    extensions = ExtensionsStore(core: core)
    sessionList.core = core
    sessionList.eventsBeforeAnswer = { [weak self] in await self?.eventsSentSoFarApplied() }
    sessionList.hostReads.reload = { [weak self] in self?.reloadHosts() }
    _ = core.subscribe(listener: relay)
    startPump()
    preferenceWatch = Self.watchBackgroundTitles(core)
  }

  init(startupError: CoreError) {
    core = nil
    notifications = nil
    browserActions = nil
    pages = nil
    canvas = nil
    workflows = nil
    extensions = nil
    record(scope: .connection, startupError)
    phase = .failed(serverUrl: "", error: startupError)
  }

  /// A store over the host's services.
  /// - Parameters:
  ///   - services: The host implementations.
  ///   - config: The build's URL and sign-in policy.
  public convenience init(services: HostServices = .live(), config: HostConfig = .app) {
    self.init(http: services.http, services: services, config: config)
  }

  /// A store whose REST requests go through `transport`; everything else is live.
  /// - Parameter transport: The host HTTP transport.
  public convenience init(transport: any HttpTransport) {
    self.init(http: transport, services: .live(), config: .app)
  }

  private convenience init(http: any HttpTransport, services: HostServices, config: HostConfig) {
    do {
      let core = try ClientCore(
        http: http, streams: services.eventStreams, sockets: services.webSockets,
        clock: services.clock, scheduler: services.scheduler, secureStore: services.secureStore,
        entropy: services.entropy, config: config)
      self.init(core: core, uploadTransport: http)
    } catch {
      self.init(startupError: coreError(error))
    }
  }

  isolated deinit {
    pump?.cancel()
    preferenceWatch?.cancel()
    offeredPagesReload?.cancel()
    relay.finish()
    core?.shutdown()
  }

  /// Runs discovery against `serverURL` and publishes the outcome in ``state``.
  ///
  /// A newer call supersedes an in-flight one: the older outcome is dropped because the user has
  /// already asked for a different server.
  /// - Parameter serverURL: The server URL as typed by the user.
  public func discover(serverURL: String) async {
    let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
    attempt += 1
    let current = attempt
    state = .loading(serverURL: trimmed)
    guard let core else {
      state = .failed(serverURL: trimmed, message: issues.last?.error.message ?? "No core")
      return
    }
    let next: State
    do {
      next = .connected(try await core.discoverServer(serverUrl: trimmed))
    } catch {
      next = .failed(serverURL: trimmed, message: Self.describe(error))
    }
    guard current == attempt else { return }
    state = next
  }

  /// Signs in with a username and password (accounts mode).
  ///
  /// The returned server is the outcome: ``phase`` follows through the core's events, which can
  /// arrive after this returns, so it may still read `signingIn` here.
  /// - Parameters:
  ///   - username: The account name.
  ///   - password: The password; it is not kept.
  /// - Returns: The server signed in to, or `nil` after recording the failure.
  public func signIn(username: String, password: String) async -> ConnectedServer? {
    guard let core else { return nil }
    do {
      return try await core.signInWithPassword(username: username, password: password)
    } catch {
      record(scope: .connection, coreError(error))
      return nil
    }
  }

  /// Starts a native OIDC sign-in redirecting to `redirectURI`.
  /// - Parameter redirectURI: The registered scheme URI, or the loopback listener's URI.
  /// - Returns: What to present, or `nil` after recording the failure.
  public func beginBrowserSignIn(redirectURI: String) -> OidcChallenge? {
    guard let core else { return nil }
    do {
      return try core.beginOidcSignIn(redirectUri: redirectURI)
    } catch {
      record(scope: .connection, coreError(error))
      return nil
    }
  }

  /// Finishes a native OIDC sign-in with the callback the sheet or listener received.
  /// - Parameters:
  ///   - challenge: The challenge from ``beginBrowserSignIn(redirectURI:)``.
  ///   - callbackURL: The full callback URL.
  /// - Returns: The server signed in to, or `nil` after recording the failure. Like
  ///   ``signIn(username:password:)``, it can return before ``phase`` reads `connected`.
  public func completeBrowserSignIn(_ challenge: OidcChallenge, callbackURL: URL) async
    -> ConnectedServer?
  {
    guard let core else { return nil }
    do {
      return try await core.completeOidcSignIn(
        attemptId: challenge.attemptId, callbackUrl: callbackURL.absoluteString)
    } catch {
      record(scope: .connection, coreError(error))
      return nil
    }
  }

  /// Abandons a native OIDC sign-in (the user closed the sheet).
  /// - Parameter challenge: The challenge.
  public func cancelBrowserSignIn(_ challenge: OidcChallenge) {
    core?.cancelOidcSignIn(attemptId: challenge.attemptId)
  }

  /// Starts the browser-ticket sign-in; ``browserLogin`` holds the page to open.
  public func beginBrowserTicketSignIn() async {
    guard let core else { return }
    do {
      browserLogin = try await core.beginBrowserLogin()
    } catch {
      record(scope: .connection, coreError(error))
    }
  }

  /// Signs out and forgets the saved credential.
  /// - Returns: Why signing out failed, also recorded in ``issues``; `nil` once signed out. A
  ///   sign-in the server could not revoke still signs out here, and is reported only in
  ///   ``issues``.
  @discardableResult
  public func signOut() async -> CoreError? {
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
    attempt += 1
    state = .idle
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
    store.tools.goalChanged = { [weak sessionList] goal in
      sessionList?.setOpenGoal(goal, for: sessionID)
    }
    store.composer.uploadHTTP = uploadHTTP
    store.composer.draftChanged = { [weak sessionList] in sessionList?.setDraft(sessionID, $0) }
    store.composer.eventsBeforeAnswer = { [weak self] in await self?.eventsSentSoFarApplied() }
    if pendingComposer == nil { keepDraft(of: store) }
    withMutation(keyPath: \.[open: sessionID]) { conversations[sessionID] = store }
    core.openSession(sessionId: sessionID)
    return store
  }

  /// One session's open conversation: another session opening or closing leaves its reader alone.
  /// - Parameter sessionID: The session.
  /// - Returns: Its store while the session is open.
  public func openConversation(_ sessionID: String) -> ConversationStore? {
    access(keyPath: \.[open: sessionID])
    return self[open: sessionID]
  }

  private subscript(open sessionID: String) -> ConversationStore? { _conversations[sessionID] }

  /// Closes the stream while preserving the identity of any send still being resolved.
  /// - Parameter sessionID: The session.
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

}

extension ConnectionStore {
  private func startPump() {
    let relay = relay
    pump = Task { [weak self] in
      for await _ in relay.wakes {
        guard let self else { return }
        for event in relay.drain() { self.apply(event) }
      }
    }
  }

  /// Records a failure in ``issues``.
  /// - Returns: The issue's id.
  @discardableResult
  func record(scope: ErrorScope, _ error: CoreError) -> Int {
    nextIssueID += 1
    issues.append(CoreIssue(id: nextIssueID, scope: scope, error: error))
    if issues.count > 50 { issues.removeFirst(issues.count - 50) }
    return nextIssueID
  }
}

extension ConnectionStore {
  // MARK: - Stores

  /// The session the user is looking at, for notifications and the badge.
  /// - Parameters:
  ///   - sessionID: The visible session.
  ///   - focused: Whether its window is focused.
  public func setView(sessionID: String?, focused: Bool) {
    core?.setView(activeSessionId: sessionID, windowFocused: focused)
  }

  /// Marks `sessionID` seen, as opening it does, for a session read somewhere other than its
  /// open view (for example from a notification). ``setView(sessionID:focused:)`` already marks
  /// the viewed session. A failure is recorded in ``issues``; the mark stays on this device.
  /// - Parameter sessionID: The session.
  /// - Returns: Whether the server accepted the mark (or nothing needed writing).
  @discardableResult
  public func markSeen(_ sessionID: String) async -> Bool {
    guard let core else { return false }
    do {
      try await core.markSessionSeen(sessionId: sessionID)
      return true
    } catch {
      record(scope: .session(sessionId: sessionID), coreError(error))
      return false
    }
  }

  /// The store of `sessionID`, opening the conversation (stream and history) on first use.
  /// - Parameter sessionID: The session.
  /// - Returns: Its store, or `nil` when the core did not start.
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

  /// Starts a Databricks workspace sign-in. With a loopback client, pass the port the local
  /// listener bound and open ``databricksChallenge``'s `authorizeUrl` in the system browser;
  /// otherwise present it in the sign-in sheet, intercepting the HTTPS callback at its callback
  /// host and path.
  /// - Parameter loopbackPort: The listener's port for a loopback client, else `nil`.
  /// - Returns: The challenge, or `nil` after recording the failure.
  @discardableResult
  public func beginDatabricksSignIn(loopbackPort: UInt16? = nil) -> DatabricksChallenge? {
    guard let core else { return nil }
    do {
      let challenge = try core.beginDatabricksSignIn(loopbackPort: loopbackPort)
      databricksChallenge = challenge
      return challenge
    } catch {
      record(scope: .connection, coreError(error))
      return nil
    }
  }

  /// Finishes a Databricks sign-in with the callback the sheet intercepted.
  /// - Parameters:
  ///   - challenge: The challenge from ``beginDatabricksSignIn(loopbackPort:)``.
  ///   - callbackURL: The full callback URL.
  /// - Returns: The server signed in to, or `nil` after recording the failure or when the
  ///   sign-in was cancelled. It can return before ``phase`` reads `connected`.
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
  /// - Parameter challenge: The challenge.
  public func cancelDatabricksSignIn(_ challenge: DatabricksChallenge) {
    if databricksChallenge?.attemptId == challenge.attemptId { databricksChallenge = nil }
    core?.cancelDatabricksSignIn(attemptId: challenge.attemptId)
  }

  /// The new-session form's store, created on first use.
  /// - Returns: The store, or `nil` when the core did not start.
  public func creation() -> CreationStore? {
    if let creationStore { return creationStore }
    guard let core else { return nil }
    let store = CreationStore(core: core)
    store.conversation = { [weak self] sessionID in self?.conversation(sessionID) }
    creationStore = store
    return store
  }

  /// The sharing of `sessionID`: a new store each time the Share sheet opens.
  /// - Parameter sessionID: The session.
  /// - Returns: The store, or `nil` without a core.
  public func share(sessionID: String) -> ShareStore? {
    guard let core else { return nil }
    let store = ShareStore(core: core, sessionID: sessionID)
    store.policy = pages?.offered
    store.workspace = sessionList.session(sessionID)?.workspace
    return store
  }

  /// A store for this server's settings in the Settings window.
  /// - Returns: The store, or `nil` when the core did not start.
  public func serverSettings() -> ServerSettingsStore? {
    core.map { ServerSettingsStore(core: $0) }
  }

  /// The workspace (files, search, changes, diffs) of `sessionID`, created on first use.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - environmentID: The environment, `default` unless the session has others.
  /// - Returns: The store, or `nil` when the core did not start.
  public func workspace(_ sessionID: String, environmentID: String = "default") -> WorkspaceStore? {
    if let existing = workspaceStores[sessionID], existing.environmentID == environmentID {
      return existing
    }
    guard let core else { return nil }
    let store = WorkspaceStore(sessionID: sessionID, environmentID: environmentID, core: core)
    store.viewerID = { [weak self] in self?.sessionList.viewerID }
    store.ownerMayBrowse = { [weak self] in
      guard let self else { return false }
      let row = sessionList.session(sessionID)
      let header = conversations[sessionID]?.header
      guard row != nil || header?.isPlaceholder == false else { return false }
      let permission = header?.permissionLevel ?? row?.permissionLevel
      return permission.map { $0 >= 4 } ?? true
    }
    store.sessionFolder = { [weak self] in
      environmentID == "default" ? self?.sessionList.session(sessionID)?.workspace : nil
    }
    store.comparisonServer = state.serverURL
    workspaceStores[sessionID] = store
    return store
  }

  /// The terminal list of `sessionID`, created on first use. It is kept current while the
  /// session is open (see ``conversation(_:)``).
  /// - Parameter sessionID: The session.
  /// - Returns: The store, or `nil` when the core did not start.
  public func terminals(_ sessionID: String) -> SessionTerminalsStore? {
    if let existing = terminalStores[sessionID] { return existing }
    guard let core else { return nil }
    let store = SessionTerminalsStore(sessionID: sessionID, core: core)
    terminalStores[sessionID] = store
    return store
  }

  /// Reloads the session list.
  public func refreshSessions() {
    core?.refreshSessions()
  }

  /// The app returned to the foreground or the Mac woke: streams reopen and reconcile, and the
  /// offered pages are read again.
  public func foreground() {
    core?.foreground()
    reloadOfferedPages()
  }

  // MARK: - Accounts

  /// Creates an accounts-mode account and signs in with it: the server's first administrator
  /// when `invite` is `nil`, otherwise an invited user.
  /// - Parameters:
  ///   - invite: The invite token, or `nil` for the first administrator.
  ///   - username: The account name.
  ///   - password: The password; it is not kept.
  /// - Returns: The server signed in to, or `nil` after recording the failure.
  public func createAccount(invite: String?, username: String, password: String) async
    -> ConnectedServer?
  {
    guard let core else { return nil }
    do {
      if let invite {
        return try await core.registerAccount(
          invite: invite, username: username, password: password)
      }
      return try await core.createFirstAdmin(username: username, password: password)
    } catch {
      record(scope: .connection, coreError(error))
      return nil
    }
  }

  /// Drops what belongs to the account that was signed in, so the next one never sees it. The
  /// core keeps open sessions for its next connect, so each is closed there too.
  private func forgetAccount() {
    sessionList.clear()
    sharedConversationIDs.removeAll()
    sharedOnlyIDs.removeAll()
    for sessionID in conversations.keys { closeConversation(sessionID) }
    for composer in pendingComposers.values {
      composer.draftChanged = nil
      composer.draftStored = nil
      composer.sendFinished = nil
    }
    pendingComposers.removeAll()
    workspaceStores = [:]
    terminalStores = [:]
    creationStore = nil
    signedInUserID = nil
  }

  /// Records who connected. A different user than the last one starts with nothing of theirs.
  func accountConnected(_ userID: String) {
    if let signedInUserID, signedInUserID != userID { forgetAccount() }
    signedInUserID = userID
  }
}

// MARK: - Drafts

/// Device preferences the core applies to its requests, under the web's local-storage keys.
public enum SessionPreferences {
  /// "Automatically name new sessions" (on by default): the server titles a new session in the
  /// background after its first message.
  public static let backgroundTitlesKey = "omnigent:background-session-titles"

  /// The stored value of ``backgroundTitlesKey``.
  /// - Parameter defaults: Where the Settings window writes it.
  /// - Returns: Whether automatic titles are on.
  public static func backgroundTitles(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: backgroundTitlesKey) as? Bool ?? true
  }
}

/// Drafts kept across launches, and the device preferences the core needs.
extension ConnectionStore {
  /// Keeps the original receipt handler when the user closes a tab during a send.
  private func preservePendingComposer(_ sessionID: String) {
    if let composer = conversations[sessionID]?.composer, composer.needsSendReceipt {
      pendingComposers[sessionID] = composer
      composer.sendFinished = { [weak self, weak composer] in
        guard let self, let composer, !composer.needsSendReceipt,
          pendingComposers[sessionID] === composer
        else { return }
        pendingComposers.removeValue(forKey: sessionID)
      }
    }
  }

  /// Marks the sessions with a saved draft in the sidebar, for this account.
  func markSavedDrafts() {
    guard let archive = draftArchive, let account = connectedServer?.accountId else { return }
    if let failure = archive.lastError {
      record(scope: .connection, .InvalidState(message: failure))
    }
    for sessionID in archive.sessions(account: account) {
      sessionList.setDraft(sessionID, true)
    }
  }

  /// Restores `store`'s saved draft into an empty composer and keeps its later changes.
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
      // Other text the core already holds is newer than the file; the saved draft flattened
      // (a session reopened in this launch) gets its quote blocks back.
      let current = try core.composerText(sessionId: sessionID)
      if current.isEmpty || current == saved.message {
        store.composer.restore(saved)
      }
    } catch {
      record(scope: .session(sessionId: sessionID), coreError(error))
    }
  }

  /// Applies the automatic-titles preference to `core` now and whenever it changes.
  static func watchBackgroundTitles(_ core: ClientCore) -> Task<Void, Never> {
    watchBackgroundTitles(in: .standard) { [weak core] enabled in
      core?.setBackgroundSessionTitles(enabled: enabled)
    }
  }

  /// Hands `apply` the automatic-titles preference in `defaults` now and whenever it changes.
  /// - Parameters:
  ///   - defaults: Where the preference is stored.
  ///   - apply: Receives each new value.
  /// - Returns: The task watching for changes.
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
}

extension ConnectionStore {
  // MARK: - Status

  // Where discovery and sign-in stand, read from ``ConnectionStore/state`` and
  // ``ConnectionStore/phase``.
  /// Whether discovery is in flight.
  public var isLoading: Bool { if case .loading = state { true } else { false } }

  /// Whether discovery succeeded and the server is usable.
  public var isConnected: Bool { discovery != nil }

  /// Whether the core is connected and signed in.
  public var isSignedIn: Bool {
    if case .connected = phase { return true }
    return false
  }

  /// The server the core is connected to.
  public var connectedServer: ConnectedServer? {
    if case .connected(let server) = phase { return server }
    return nil
  }

  /// The discovered server, when connected.
  public var discovery: ServerDiscovery? {
    if case .connected(let discovery) = state { return discovery }
    return nil
  }

  /// The failure message, when discovery failed.
  public var errorMessage: String? {
    if case .failed(_, let message) = state { return message }
    return nil
  }
}

// MARK: - AdminViewPreference

/// Whether an admin uses the admin view on a server, as the web keeps it in the
/// `omnigent_admin_view` cookie: per origin, on unless turned off.
public enum AdminViewPreference {
  /// The key for `serverURL`'s origin; `nil` for a URL without a host.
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
    guard let key = key(for: serverURL) else { return true }
    return !defaults.bool(forKey: key)
  }

  /// Keeps the admin view on or off for `serverURL`'s origin.
  public static func set(
    _ enabled: Bool, for serverURL: String, defaults: UserDefaults = .standard
  ) {
    guard let key = key(for: serverURL) else { return }
    if enabled {
      defaults.removeObject(forKey: key)
    } else {
      defaults.set(true, forKey: key)
    }
  }
}

extension ConnectionStore {
  /// Turns the admin view on or off for this server and connects again with it, as the web
  /// reloads after setting its cookie: every request, stream and socket then carries it.
  /// - Parameter enabled: Use the admin view.
  public func setAdminView(_ enabled: Bool) async {
    guard let server = connectedServer else { return }
    AdminViewPreference.set(enabled, for: server.baseUrl)
    await connect(serverURL: server.baseUrl, expectedUserID: server.userId)
  }
}

// MARK: - PreviewData

/// Previews and the offline sample use the core's demo server. It supplies sample sessions
/// and streams replies on a timer without making network requests.
public enum PreviewData {
  /// The address the offline sample server answers on; the demo connects to it on launch.
  public static let demoServerURL = "http://127.0.0.1:6767"

  /// A store over the offline sample server, not yet connected.
  /// - Returns: The store.
  /// - Throws: `CoreError` when the bundled sample does not load.
  public static func demoStore() throws -> ConnectionStore {
    ConnectionStore(core: try ClientCore.newDemo(clock: SystemClock(), scheduler: TaskScheduler()))
  }

  /// A store connected to the offline sample server, with its session list loaded.
  /// - Returns: The store.
  /// - Throws: `CoreError` when the bundled sample does not load or connect.
  public static func connectedDemoStore() async throws -> ConnectionStore {
    let store = try demoStore()
    await store.connect(serverURL: demoServerURL)
    if let issue = store.issues.last { throw issue.error }
    return store
  }
}

// MARK: - SleepUnlessCancelled

/// Waits for `duration`, or returns early when the task is cancelled, the only way the sleep fails.
/// - Parameter duration: How long to wait.
func sleepUnlessCancelled(for duration: Duration) async {
  do {
    try await Task.sleep(for: duration)
  } catch {
    assert(error is CancellationError, "Task.sleep threw an unexpected error: \(error)")
  }
}
