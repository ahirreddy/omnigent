public import Foundation
public import OmnigentCoreFFI

extension ConnectionStore {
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
}
