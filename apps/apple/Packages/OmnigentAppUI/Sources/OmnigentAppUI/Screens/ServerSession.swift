public import Foundation
public import Observation
import OmnigentAuthUI
import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentRemoteBrowser
public import OmnigentServices
public import OmnigentStores
public import OmnigentTerminalStores
public import OmnigentUIComponents
public import OmnigentWorkspaceUI
import os

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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

// MARK: - Unsaved Edits

/// The window's unsaved file edits, for the question asked before it closes (Mac) and the save
/// when its scene goes to the background (iOS).
extension ServerSession {
  /// The files with unsaved edits in this window's workspaces, by path.
  public var unsavedFilePaths: [String] {
    workspaces.values.flatMap(\.unsavedPaths).sorted()
  }

  /// Saves every unsaved edit in this window's workspaces.
  /// - Returns: The paths still unsaved: a save failed or waits on a conflict.
  @discardableResult
  public func saveUnsavedFiles() async -> [String] {
    var unsaved: [String] = []
    for workspace in workspaces.values { unsaved += await workspace.saveAll() }
    return unsaved.sorted()
  }

  /// Discards every unsaved edit in this window's workspaces.
  public func discardUnsavedFiles() {
    for workspace in workspaces.values { workspace.discardAll() }
  }
}

// MARK: - Automatic Reconnect

/// Tries the server again without the user asking: at once when the network or VPN comes back,
/// and on a widening schedule while nothing else will (offline with the saved copy, a connect
/// that could not reach the server, or a live link that gave up). The core retries a dropped
/// link itself; this covers what it leaves to the app.
struct AutomaticReconnect {
  let session: ServerSession
  /// The network's readings; a test passes its own.
  var paths: @MainActor () -> AsyncStream<NetworkPath> = { NetworkPathMonitor.paths() }

  static func waitsForTheApp(_ connection: ConnectionStore) -> Bool {
    switch connection.health.reachability {
    case .offline, .unreachable: true
    case .online, .reconnecting: false
    }
  }

  /// The wait before the app's `attempt`-th try (from 1): 2, 4, 8 and 16 seconds, then 30.
  static func delay(attempt: Int) -> Duration {
    .seconds(min(30, 1 << min(max(attempt, 1), 5)))
  }

  /// Whether a connect is already on its way, which a new one would only restart.
  static func isConnecting(_ connection: ConnectionStore) -> Bool {
    switch connection.phase {
    case .discovering, .connecting, .signingIn, .awaitingBrowserLogin: true
    case .disconnected, .signInRequired, .connected, .failed: false
    }
  }

  fileprivate func retryWhileUnreachable() async {
    var attempt = 0
    while !Task.isCancelled {
      attempt += 1
      do {
        try await Task.sleep(for: Self.delay(attempt: attempt))
      } catch {
        return  // Cancelled: the server came back or the view left.
      }
      guard Self.waitsForTheApp(session.connection) else { return }
      if !Self.isConnecting(session.connection) { session.reconnect() }
    }
  }

  fileprivate func reconnectWhenTheNetworkReturns() async {
    var previous: NetworkPath?
    for await path in paths() {
      defer { previous = path }
      guard path.isReturn(after: previous), session.showsSessions else { continue }
      // A link that looks live may have died with the old network; foreground replaces the
      // ones silent long enough and redials the ones waiting.
      if !Self.isConnecting(session.connection) { session.reconnect() }
    }
  }
}

/// Path observation stays alive across sign-in and page switches. Only an outage starts a retry timer.
final class ServerReconnectWatch {
  private let reachability = NativeObservation()
  private var paths: Task<Void, Never>?
  private var retry: Task<Void, Never>?

  func start(_ reconnect: AutomaticReconnect) {
    guard paths == nil else { return }
    paths = Task { await reconnect.reconnectWhenTheNetworkReturns() }
    reachability.bind {
      AutomaticReconnect.waitsForTheApp(reconnect.session.connection)
    } update: { [weak self] needed in
      self?.retry?.cancel()
      self?.retry = needed ? Task { await reconnect.retryWhileUnreachable() } : nil
    }
  }

  func stop() {
    reachability.cancel()
    paths?.cancel()
    retry?.cancel()
    paths = nil
    retry = nil
  }

  isolated deinit { stop() }
}

// MARK: - Server Root View

/// What a window or scene shows for its ``ServerSession``: the sign-in flow until the core is
/// connected, then the connected app.
public struct ServerRootView {
  fileprivate let session: ServerSession
  @NativeValue fileprivate var selection: SidebarDestination?
  fileprivate let isWindowFocused: Bool
  fileprivate let openInNewWindow: (@MainActor (String) -> Void)?
  fileprivate let tabContext: TabWindowContext
  fileprivate let serverSwitching: ServerSwitching?

  /// Creates the root.
  /// - Parameters:
  ///   - session: The connection and its sign-in.
  ///   - selection: What the connected app shows; kept by the host for deep links.
  ///   - isWindowFocused: Whether the window is key.
  ///   - openInNewWindow: Opens a session in a new window, where the platform has windows.
  ///   - tabContext: Where the window's tabs are saved, the browser, and tear-off.
  ///   - serverSwitching: Other servers the sidebar's switcher offers.
  public init(
    session: ServerSession, selection: NativeValue<SidebarDestination?>,
    isWindowFocused: Bool = true, openInNewWindow: (@MainActor (String) -> Void)? = nil,
    tabContext: TabWindowContext = TabWindowContext(), serverSwitching: ServerSwitching? = nil
  ) {
    self.session = session
    _selection = selection
    self.isWindowFocused = isWindowFocused
    self.openInNewWindow = openInNewWindow
    self.tabContext = tabContext
    self.serverSwitching = serverSwitching
  }

  /// Installs the active workspace or its sign-in screen.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let host = ServerRootHost(frame: .zero)
    host.apply(self, in: context)
    return host
  }

  /// Updates scene inputs while preserving the mounted workspace.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ServerRootHost)?.apply(self, in: context)
  }
}

private final class ServerRootHost: NativeSlot {
  private let route = NativeObservation()
  private let signIn = NativeObservation()
  private let brand = NativeObservation()
  private let reconnect = ServerReconnectWatch()
  private var branding: ServerBrandingEnvironment?
  private var approvals: ApprovalLinkPresentation?
  private var imports: ImportReviewPresenter?
  private var input: ServerRootView?
  private var context = NativeViewContext()
  private var attached = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] visible in self?.mounted(visible) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func mounted(_ visible: Bool) {
    guard attached != visible else { return }
    attached = visible
    if let input, visible {
      reconnect.start(AutomaticReconnect(session: input.session))
      if input.session.showsSessions { present() }
    } else {
      reconnect.stop()
      imports?.stop()
      approvals = nil
    }
  }

  func apply(_ root: ServerRootView, in values: NativeViewContext) {
    let session = root.session
    if input?.session !== session {
      reconnect.stop()
      imports?.stop()
      branding = ServerBrandingEnvironment(connection: session.connection)
      imports = ImportReviewPresenter(connection: session.connection)
      approvals = nil
      content = nil
    }
    input = root
    context = values
    context.presentationAnchor = self
    if attached { reconnect.start(AutomaticReconnect(session: session)) }
    route.bind {
      session.showsSessions
    } update: { [weak self] connected in
      if connected { self?.showWorkspace(root) } else { self?.showAuthentication(root) }
    }
  }

  private func showAuthentication(_ root: ServerRootView) {
    brand.cancel()
    imports?.stop()
    approvals = nil
    context.workspaceCommands?(nil)
    var options = AuthViewOptions()
    #if os(iOS)
      options = context.phoneAuthOptions
    #else
      options.accent = context.controlAccent
      options.openURL = context.openURL
      options.locale = context.locale
      options.direction = context.isRightToLeft ? .rightToLeft : .leftToRight
    #endif
    let signIn = root.session.signIn
    (content as? AuthView)?.options = options
    self.signIn.start {
      AuthFlowView(state: signIn.state, actions: signIn.actions, validator: .app)
    } deliver: { [weak self] auth in
      guard let self else { return }
      if let view = self.content as? AuthView {
        auth.update(view)
      } else {
        let view = auth.makeView(options: options)
        view.identify("auth.flow")
        self.content = view
      }
    }
  }

  private func showWorkspace(_ root: ServerRootView) {
    signIn.cancel()
    if content is AuthView { content = nil }
    brand.start { [context, branding] in
      var values = context
      branding?.update(&values)
      return values
    } deliver: { [weak self] values in
      guard let self else { return }
      let workspace = ConnectedServerView(
        session: root.session, selection: root.$selection,
        isWindowFocused: root.isWindowFocused, openInNewWindow: root.openInNewWindow,
        tabContext: root.tabContext, serverSwitching: root.serverSwitching)
      if let content = self.content {
        workspace.update(content, in: values)
      } else {
        self.content = workspace.makeView(in: values)
      }
      if self.attached { self.present() }
    }
  }

  private func present() {
    guard let input else { return }
    if approvals == nil {
      let session = input.session
      approvals = ApprovalLinkPresentation(session: session) { [weak self] sessionID in
        Task { [weak self] in
          let destination = await session.showLinkedSession(sessionID)
          guard self?.input?.session === session else { return }
          self?.input?.selection = destination
        }
      }
    }
    approvals?.update(in: context)
    imports?.update(in: context)
  }
}

// MARK: - Server Branding Environment

/// Puts the connected server's branding in the environment: its app name, the main logo once
/// read, and whether "Powered by Omnigent" shows.
@MainActor @Observable
final class ServerBrandingEnvironment {
  let connection: ConnectionStore
  private var logo: Data?
  @ObservationIgnored private var requestedPath: String?
  @ObservationIgnored private var load: Task<Void, Never>?

  init(connection: ConnectionStore) { self.connection = connection }

  isolated deinit { load?.cancel() }

  func update(_ context: inout NativeViewContext) {
    let branding = connection.pages?.offered?.branding
    let path = branding?.logoMain
    if requestedPath != path || (path != nil && load == nil && connection.core != nil) {
      requestedPath = path
      load?.cancel()
      logo = nil
      load = nil
      if let path, let core = connection.core {
        load = Task { [weak self] in
          do {
            let image = Data(try await core.brandingLogo(path: path))
            guard !Task.isCancelled else { return }
            self?.logo = image
          } catch {
            guard !Task.isCancelled else { return }
            Logger(subsystem: "ai.omnigent.app", category: "branding").error(
              "Could not read the server's logo: \(error.localizedDescription, privacy: .public)")
          }
        }
      }
    }
    context.appBranding = Self.appBranding(branding, logo: logo)
  }

  /// The environment's branding: `nil` (the built-in look) when the server sets none.
  static func appBranding(_ branding: ServerBranding?, logo: Data?) -> AppBranding? {
    guard let branding else { return nil }
    return AppBranding(appName: branding.appName, logo: logo, poweredBy: branding.poweredBy)
  }
}

// MARK: - Supporting Screens

struct ConnectionIssuesBanner {
  let connection: ConnectionStore
  var retry: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let stack = NativeStack()
    let status = ObservedContent {
      Self.status(connection.health)
    } render: { status in
      guard let status else { return nil }
      return ConnectionStatusBanner(state: status, retry: retry).makeView(in: context)
    }
    stack.append(status)
    let issue = ObservedContent { () -> String? in
      let issues = Self.shownIssues(connection)
      guard let issue = issues.last else { return nil }
      return issues.count > 1
        ? "\(issue.error.message) (\(issues.count) problems)" : issue.error.message
    } render: { message in
      guard let message else { return nil }
      return TabFailureBanner(message: message, dismiss: connection.dismissIssues)
        .makeView(in: context, identifier: "connection.issue", buttonID: "issues.dismiss")
    }
    stack.append(issue)
    return stack.named("connection.issues")
  }

  static func status(_ health: ConnectionHealth) -> ConnectionBannerState? {
    if health.showsReconnected { return .reconnected }
    switch health.visibleDisruption {
    case .online, .offline, nil: return nil
    case .reconnecting(let reason, _): return .reconnecting(detail: ConnectionReason.text(reason))
    case .unreachable(let error): return .unreachable(detail: ConnectionReason.text(error))
    }
  }

  /// Whether the state line covers an outage of the server connection, which the composer
  /// then leaves to it.
  static func showsOutage(_ health: ConnectionHealth) -> Bool {
    switch health.visibleDisruption {
    case .reconnecting, .unreachable: true
    case .online, .offline, nil: false
    }
  }

  /// The failures to show: while the server can't be reached the state line says so, and its
  /// return clears them, so failures that only say the network is down wait unseen.
  static func shownIssues(_ connection: ConnectionStore) -> [CoreIssue] {
    connection.issues.filter { !$0.error.isConnectivityProblem }
  }
}

struct TabFailureBanner {
  let message: String
  let dismiss: @MainActor () -> Void

  func makeView(
    in context: NativeViewContext, identifier: String = "tab-failure",
    buttonID: String = "tab-failure.dismiss"
  ) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: 10, insets: .init(horizontal: 12, vertical: 6), alignment: .center)
    line.backdrop = ThemeBackdrop(.bar, in: context)
    line.append(
      contentCaption(
        message, symbol: "exclamationmark.triangle", in: context,
        color: .systemRed, selectable: true), share: 1)
    line.append(ContentAction("Dismiss", in: context, action: dismiss).named(buttonID))
    return line.named(identifier)
  }
}

// MARK: - Device UI Feature Sheet

/// Device overrides follow live server defaults while this settings sheet is open.
struct DeviceUIFeatureSheet {
  let pages: PagesStore

  func makeView(in context: NativeViewContext) -> NativeView {
    let content = ObservedContent {
      let section = context.formSection()
      for feature in LocalUIFeature.allCases {
        guard let server = pages.featureDefault(feature) else { continue }
        let value = NativeValue(
          get: { pages.override(for: feature) },
          set: { pages.setOverride($0, for: feature) })
        section.append(
          context.formChoice(
            feature.title, selection: value,
            options: [
              (.automatic, "Automatic (\(server.enabled ? "On" : "Off"))"),
              (.enabled, "On"), (.disabled, "Off"),
            ], identifier: "feature-\(feature.rawValue)"))
      }
      let reset = ContentAction("Reset all to Automatic", in: context) {
        pages.clearUIFeatureOverrides()
      }
      reset.isEnabled = LocalUIFeature.allCases.contains { pages.override(for: $0) != .automatic }
      let note = context.formDetail(
        "Automatic follows this server. Your choices apply on this device.")
      return NativeStack(
        spacing: 12, insets: .init(16), views: [section, note, reset.named("reset-ui-features")])
    }
    return NativeScrollPane(content: content)
  }
}
