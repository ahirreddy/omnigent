public import Foundation
public import Observation
import OmnigentCoreFFI
import OmnigentPlatform
public import OmnigentRemoteBrowser
public import OmnigentServices
public import OmnigentStores
public import OmnigentTerminalStores
public import OmnigentUIComponents
public import OmnigentWorkspaceUI

/// One server connection on screen: the core-backed ``ConnectionStore`` and the
/// ``SignInController`` that signs it in. Each window (Mac) or scene (iOS) owns one.
@Observable
public final class ServerSession {
  /// The connection and its stores.
  public let connection: ConnectionStore
  let forkRequests: ForkRequests
  /// Sign-in for `connection`.
  public let signIn: SignInController
  /// Terminal surfaces of open sessions, kept while the session is open so the screen and
  /// scrollback survive switching between Chat and Terminal.
  public private(set) var terminalStores: [String: TerminalStore] = [:]
  /// Workspace browsers (Files, Changes, documents) of open sessions.
  public private(set) var workspaces: [String: WorkspaceBrowserModel] = [:]
  /// The right panel's server data (panel features, pull requests) of open sessions.
  public private(set) var panels: [String: SessionPanelStore] = [:]
  /// The Tasks tab's journals of open sessions.
  public private(set) var sessionTasks: [String: SessionTasksStore] = [:]
  /// The window's tabs, per session, and the page it shows.
  public let tabs = SessionTabGroups()
  /// The Browser design tools' requests on their way to this window's sessions.
  public let designOutbox: DesignRequestOutbox
  /// The drafts of new side chats, by tab.
  let sideChatDrafts = SideChatDrafts()
  /// What Add nested agent composers keep while the user is elsewhere, by source session.
  let nestedComposerDrafts = NestedComposerDrafts()
  /// The sessions waiting for the side chat their agent forks from a typed `/side`.
  let forkedSideChats = ForkedSideChats()
  /// Messages that `?message=` links ask the transcript to scroll to.
  public let transcriptFocus = TranscriptFocus()
  /// The approval request an `/approve/…` link opened, shown as a sheet until closed.
  public var approvalLink: ApprovalLinkRequest?
  /// Sessions whose conversation, terminals and workspace are open.
  public private(set) var openSessionIDs: Set<String> = []
  /// The terminal names each session's agent declares, once read.
  public private(set) var declaredTerminals: [String: [String]] = [:]
  /// Remote browser tabs; `nil` when this build has no remote browser connector.
  public let remoteBrowsers: RemoteBrowserTabs?
  /// A given connector or a development default offers remote tabs without asking the server.
  let remoteBrowsersForced: Bool
  /// A successful capability read confirmed that this server does not offer streamed tabs.
  var remoteBrowserUnavailable = false
  /// The connected account that supplied the last streaming capability.
  var remoteBrowserOfferAccount: String?
  var sandboxChromeProvider: String?
  var sandboxChromeHosts: Set<String> = []
  private let remoteBrowserSignIn = NativeObservation()
  /// Runs on the core's offline demo server (``demo()``).
  public private(set) var isDemo = false
  /// Files to show once their session's workspace opens: path and character offset.
  @ObservationIgnored private var pendingFiles: [String: (path: String, offset: UInt64?)] = [:]

  /// Wraps an existing store.
  /// - Parameters:
  ///   - connection: The store.
  ///   - opener: Opens pages in the system browser.
  ///   - remoteBrowser: The remote browser connector; by default the one
  ///     ``RemoteBrowserAvailability`` turns on for this connection, if any.
  ///   - pairedSandbox: The phone's transport through its selected Mac.
  ///   - designOutboxStorage: Where unsent design requests are kept across launches.
  public init(
    connection: ConnectionStore, opener: ExternalURLOpener = .system,
    remoteBrowser: (any RemoteBrowserConnecting)? = nil,
    pairedSandbox: PairedSandboxChrome? = nil,
    designOutboxStorage: DesignOutboxStorage? = nil
  ) {
    self.connection = connection
    forkRequests = ForkRequests(presentsBanners: true) { [weak connection] in
      connection?.connectedServer.map { $0.baseUrl + "\n" + $0.userId }
    }
    designOutbox = DesignRequestOutbox(connection: connection, storage: designOutboxStorage)
    let paging = connection.sessionList.paging
    paging.savedOpenFolders = { account in
      SidebarNavigationOrder.adoptLegacyDisclosures(for: account)
      return SidebarNavigationOrder.expandedProjects(account: account)
    }
    paging.restoreOpenFolders(for: connection.sessionListAccountID)
    signIn = SignInController(store: connection, opener: opener)
    // Remote tabs are offered once the server says so, unless a connector or default forces them.
    let forced = remoteBrowser != nil || RemoteBrowserAvailability.forced()
    remoteBrowsersForced = forced
    #if os(macOS)
      let sandbox = connection.core.flatMap { MacSandboxChrome.installed(core: $0) }
      sandboxChromeProvider = sandbox?.provider
    #else
      let sandbox = pairedSandbox
    #endif
    remoteBrowsers =
      (remoteBrowser ?? RemoteBrowserAvailability.connector(core: connection.core, sandbox: sandbox))
      .map { RemoteBrowserTabs(connector: $0, offered: forced) }
    // An SSH viewer can stay alive while its tab is hidden, even across a fresh sign-in.
    remoteBrowserSignIn.bind(
      { connection.signedInGeneration },
      update: { [weak self] _ in
        guard let self else { return }
        remoteBrowsers?.detachAll()
        if !remoteBrowsersForced { remoteBrowsers?.backend = nil }
        remoteBrowserUnavailable = false
        remoteBrowserOfferAccount = nil
        sandboxChromeHosts.removeAll()
      })
    tabs.stopSideChat = { [weak connection, weak tabs] childID in
      guard let connection else { return false }
      let stop: @MainActor () async -> Bool = {
        let stopped = await connection.sessionList.stop(childID)
        if !stopped {
          tabs?.sideChatStopFailure =
            connection.sessionList.lastError?.message ?? "Could not close the side chat."
        }
        return stopped
      }
      if let composer = connection.openConversation(childID)?.composer {
        return await composer.stopSideChat(using: stop)
      }
      return await stop()
    }
  }

  /// A session over the live host services, with this build's Keychain (see
  /// ``KeychainModeSelection``).
  /// - Parameter keychain: The Keychain choice, normally ``KeychainModeSelection/current()``.
  /// - Returns: The session.
  public static func live(keychain: KeychainModeSelection.Choice) -> ServerSession {
    let connection = ConnectionStore(
      services: .live(
        keychainMode: keychain.mode, credentialDirectory: keychain.credentialDirectory),
      config: .app(databricks: DatabricksOAuthSettings.bundled()))
    connection.draftArchive = ComposerDraftArchive.shared
    return ServerSession(connection: connection, designOutboxStorage: .shared)
  }

  /// A session over the core's offline demo server: sample sessions, approvals and replies that
  /// stream on a timer. For previews, screenshots and trying the UI without a server.
  /// - Returns: The session.
  /// - Throws: `CoreError` when the bundled sample does not load.
  public static func demo() throws -> ServerSession {
    let session = ServerSession(connection: try PreviewData.demoStore())
    session.isDemo = true
    return session
  }

  /// The demo server's address, which a demo window connects to when nothing else is bound.
  public static let demoServerURL = PreviewData.demoServerURL

  /// Opens `sessionID`: its conversation (stream and history), terminal list and workspace.
  /// - Parameter sessionID: The session.
  public func open(_ sessionID: String) {
    // `conversation(_:)` returns nil only when the core failed to start; that failure is in
    // `connection.issues`, which the screen shows.
    guard connection.conversation(sessionID) != nil else { return }
    openSessionIDs.insert(sessionID)
    changingStores(of: sessionID) {
      if terminalStores[sessionID] == nil, let terminals = connection.terminals(sessionID) {
        terminalStores[sessionID] = TerminalStore(terminals: terminals)
      }
      if workspaces[sessionID] == nil, let workspace = connection.workspace(sessionID) {
        workspaces[sessionID] = WorkspaceBrowserModel(source: workspace)
      }
      if let pending = pendingFiles.removeValue(forKey: sessionID) {
        openFile(pending.path, at: pending.offset, in: sessionID)
      }
      if panels[sessionID] == nil, let panel = connection.makePanelStore(sessionID) {
        // A local review comment written in the Changes tab goes to this session's composer.
        let composer = connection.conversation(sessionID)?.composer
        panel.attachReviewComment = { [weak composer] in composer?.attachReviewComment($0) }
        panel.detachReviewComment = { [weak composer] in composer?.detachReviewComment($0) }
        panels[sessionID] = panel
      }
      if sessionTasks[sessionID] == nil {
        sessionTasks[sessionID] = connection.tasks(
          sessionID, sharingFeaturesWith: panels[sessionID])
      }
    }
    Task { await loadDeclaredTerminalNames([sessionID]) }
  }

  /// Shows a workspace file in `sessionID`'s right panel, now or once the session opens, and
  /// marks the line holding the character at `offset` (a file comment's start).
  /// - Parameters:
  ///   - path: The workspace-relative path.
  ///   - offset: A 0-based character offset in the file.
  ///   - sessionID: The session.
  public func openFile(_ path: String, at offset: UInt64?, in sessionID: String) {
    guard let workspace = workspaces[sessionID] else {
      pendingFiles[sessionID] = (path, offset)
      return
    }
    Task {
      await workspace.open(.file(path: path, line: nil))
      guard let offset, case .loaded(let file) = workspace.file, file.path == path,
        case .text(let preview) = file.preview,
        let line = lineAtCharacter(text: preview.text, offset: offset)
      else { return }
      workspace.reveal(line: line)
    }
  }

  /// Closes `sessionID`: its stream, terminal attaches and workspace browser. Unsaved file
  /// edits are saved first; a workspace whose edits cannot be saved stays, so reopening the
  /// session shows them and closing the window or quitting asks about them.
  /// - Parameter sessionID: The session.
  public func close(_ sessionID: String) {
    connection.closeConversation(sessionID)
    forkedSideChats.sessionClosed(sessionID)
    openSessionIDs.remove(sessionID)
    changingStores(of: sessionID) {
      if let terminals = terminalStores.removeValue(forKey: sessionID) {
        for id in terminals.controllers.keys { terminals.close(id) }
      }
      if let workspace = workspaces[sessionID], !workspace.unsavedPaths.isEmpty {
        saveThenDrop(workspace, of: sessionID)
      } else {
        workspaces[sessionID] = nil
      }
      panels[sessionID] = nil
      sessionTasks[sessionID] = nil
    }
  }

  /// Saves a closed session's unsaved edits, then drops its workspace unless the session
  /// reopened meanwhile.
  private func saveThenDrop(_ workspace: WorkspaceBrowserModel, of sessionID: String) {
    Task { [weak self] in
      let unsaved = await workspace.saveAll()
      guard let self, unsaved.isEmpty, !self.openSessionIDs.contains(sessionID),
        self.workspaces[sessionID] === workspace
      else { return }
      self.changingStores(of: sessionID) { self.workspaces[sessionID] = nil }
    }
  }

  /// A session's terminal surfaces, for a reader that another session opening or closing should
  /// not redraw; ``workspace(of:)`` and ``panel(of:)`` read the same way.
  /// - Parameter sessionID: The session.
  /// - Returns: Its store while the session is open.
  public func terminals(of sessionID: String) -> TerminalStore? {
    access(keyPath: \.[storesOf: sessionID])
    return self[storesOf: sessionID].terminals
  }

  /// A session's workspace browser.
  /// - Parameter sessionID: The session.
  /// - Returns: Its model while the session is open, or while it holds edits that did not save.
  public func workspace(of sessionID: String) -> WorkspaceBrowserModel? {
    access(keyPath: \.[storesOf: sessionID])
    return self[storesOf: sessionID].workspace
  }

  /// A session's right panel data.
  /// - Parameter sessionID: The session.
  /// - Returns: Its store while the session is open.
  public func panel(of sessionID: String) -> SessionPanelStore? {
    access(keyPath: \.[storesOf: sessionID])
    return self[storesOf: sessionID].panel
  }

  /// A session's Tasks tab journal.
  /// - Parameter sessionID: The session.
  /// - Returns: Its store while the session is open.
  public func tasks(of sessionID: String) -> SessionTasksStore? {
    access(keyPath: \.[storesOf: sessionID])
    return self[storesOf: sessionID].tasks
  }

  /// One session's stores, which its readers are told about together.
  private struct SessionStores {
    let terminals: TerminalStore?
    let workspace: WorkspaceBrowserModel?
    let panel: SessionPanelStore?
    let tasks: SessionTasksStore?
  }

  private subscript(storesOf sessionID: String) -> SessionStores {
    SessionStores(
      terminals: _terminalStores[sessionID], workspace: _workspaces[sessionID],
      panel: _panels[sessionID], tasks: _sessionTasks[sessionID])
  }

  private subscript(declaredTerminalsOf sessionID: String) -> DeclaredTerminals {
    _declaredTerminals[sessionID].map(DeclaredTerminals.names) ?? .unknown
  }

  /// Applies `change` to `sessionID`'s stores, telling the views that read that session.
  private func changingStores(of sessionID: String, _ change: () -> Void) {
    withMutation(keyPath: \.[storesOf: sessionID], change)
  }

  /// Opens and closes sessions so exactly `wanted` are open: the sessions the window showed
  /// most recently (``SessionTabGroups/liveSessionIDs``).
  /// - Parameter wanted: The sessions to keep open.
  public func keepOpen(_ wanted: Set<String>) {
    for id in openSessionIDs.subtracting(wanted) { close(id) }
    for id in wanted.subtracting(openSessionIDs) { open(id) }
  }

  /// The terminal New Terminal starts while the agent's declared names are unknown.
  public static let defaultTerminalName = "Shell"

  /// The terminal names `sessionID`'s agent declares, for New Terminal and the new-tab page:
  /// ``DeclaredTerminals/unknown`` until ``loadDeclaredTerminalNames(_:)`` reads them, and for a
  /// server too old to report them.
  /// - Parameter sessionID: The session.
  /// - Returns: The declared names.
  public func declaredTerminalNames(in sessionID: String) -> DeclaredTerminals {
    access(keyPath: \.[declaredTerminalsOf: sessionID])
    return self[declaredTerminalsOf: sessionID]
  }

  /// Reads the declared terminal names of sessions not read yet. A failure stays on the
  /// session's terminal store (``SessionTerminalsStore/lastError``, shown in its Terminals
  /// panel) and leaves the names unknown.
  /// - Parameter sessionIDs: The sessions.
  public func loadDeclaredTerminalNames(_ sessionIDs: [String]) async {
    for id in sessionIDs where declaredTerminals[id] == nil {
      guard let terminals = connection.terminals(id) else { continue }
      if !terminals.knowsDeclaredTerminalNames { await terminals.loadDeclaredTerminalNames() }
      if terminals.knowsDeclaredTerminalNames {
        withMutation(keyPath: \.[declaredTerminalsOf: id]) {
          declaredTerminals[id] = terminals.declaredTerminalNames
        }
      }
    }
  }

  /// Whether the connection is signed in.
  public var isSignedIn: Bool { connection.isSignedIn }

  /// Whether the app shows the server's sessions rather than sign-in: signed in, or offline with
  /// this device's saved copy of them.
  public var showsSessions: Bool { connection.showsSessions }

  /// Reconnect: reopens the streams when signed in, and connects again when offline or when the
  /// last connect could not reach the server.
  public func reconnect() {
    if isSignedIn {
      connection.foreground()
    } else if connection.isOffline || connection.health.reachability.isDisrupted {
      signIn.reconnect()
    }
  }

  /// The connected server's canonical URL.
  public var connectedURL: URL? {
    connection.connectedServer.flatMap { URL(string: $0.baseUrl) }
  }
}

/// The terminals a session's agent declares.
public enum DeclaredTerminals: Hashable, Sendable {
  /// Not read yet, or a server that does not report them: New Terminal offers
  /// ``ServerSession/defaultTerminalName``.
  case unknown
  /// The declared names; empty when the agent declares none, so no terminal can start.
  case names([String])

  /// What New Terminal offers.
  var choices: [String] {
    switch self {
    case .unknown: [ServerSession.defaultTerminalName]
    case .names(let names): names
    }
  }
}
