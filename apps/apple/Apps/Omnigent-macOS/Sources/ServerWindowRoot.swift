import OSLog
import Observation
import OmnigentAppBrowser
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if OMNIGENT_CHROMIUM
  import OmnigentDesktopUpdate
#endif

/// One server window: its own ``ServerSession`` (a core-backed `ConnectionStore` and its
/// sign-in), bound to the server in its `ServerWindowID`.
///
/// The window is ready (deep links navigate in place, notifications are suppressed while it
/// shows a session) only while its core is signed in to exactly the server the window is bound
/// to, so rebinding the window makes it not ready in the same update.
@MainActor struct ServerWindowRoot {
  @NativeValue var id: ServerWindowID
  let services: AppServices
  #if OMNIGENT_CHROMIUM
    /// Backs Settings › General › Updates.
    var updater: SparkleUpdater?
  #endif

  let workspace: ServerWindowWorkspace
  var owner: ServerWindowOwner = .scene

  init(id: NativeValue<ServerWindowID>, services: AppServices) {
    _id = id
    self.services = services
    workspace = services.workspace(for: id.wrappedValue.instance)
  }

  #if OMNIGENT_CHROMIUM
    init(id: NativeValue<ServerWindowID>, services: AppServices, updater: SparkleUpdater?) {
      self.init(id: id, services: services)
      self.updater = updater
    }
  #endif

  private var desktop: DesktopController { services.desktop }

  func makeView(in context: NativeViewContext = .init()) -> ServerWorkspaceView {
    ServerWorkspaceView(self, context: context)
  }

  /// A controller retains this task while replacing the workspace's content.
  func run(_ session: ServerSession) async {
    guard !Task.isCancelled else { return }
    async let monitor: Void = reconnectOnSystemTriggers(session)
    var connection: Task<Void, Never>?
    for await server in Observations({ id.serverURL }) {
      guard !Task.isCancelled else { break }
      connection?.cancel()
      connection = Task {
        guard !Task.isCancelled, id.serverURL == server else { return }
        await connectBoundServer(session, force: false)
      }
    }
    connection?.cancel()
    await monitor
  }

  /// "Use This Mac" in Connect a Host: hosts for the server where the edition runs the CLI.
  var useThisMachine: UseThisMachineAction? {
    let server = desktop.localServer
    guard server.capability.isAvailable else { return nil }
    return UseThisMachineAction { url in
      await server.startHost(serverURL: url)
      return server.host.summary
    }
  }

  /// Creates the window's session once and binds its sign-in to the window.
  /// - Returns: The window's session.
  func start(configuringExisting: Bool = true) -> ServerSession {
    defer { services.restoreTabs(in: id.instance) }
    if let session = workspace.session {
      if configuringExisting { configure(session) }
      return session
    }
    let session = services.makeServerSession()
    configure(session)
    workspace.session = session
    let localServer = desktop.localServer
    guard localServer.capability.isAvailable else { return session }
    if Self.resumesLocalServer(
      boundTo: id.serverURL, isDemo: services.isDemo,
      localServerIsRunning: localServer.server.endpoint != nil,
      isServed: { url in isServed(url, by: localServer) })
    {
      session.signIn.resumeLocalServer()
    }
    return session
  }

  /// Binds a new session's sign-in to this window and the app's services.
  func configure(_ session: ServerSession) {
    session.signIn.directory = services.serverDirectory()
    session.signIn.localSetup = LocalServerSetup(
      manager: desktop.localServer, showLogs: desktop.showServerLogs)
    session.connection.sessionList.thisMachineHostID = { [services, server = desktop.localServer] in
      do {
        return try server.cliConfigText().flatMap { hostIdFromCliConfig(configYaml: $0) }
      } catch {
        services.logger.error(
          "This Mac's host id is unreadable: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
    session.signIn.forgetServer = { [weak session, services] url in
      if let url = URL(string: url) { services.recentServers.forget(url) }
      session?.signIn.directory = services.serverDirectory()
    }
    let binding = $id
    session.signIn.onServerChange = { [weak workspace] url in
      let current = binding.wrappedValue
      guard let url else {
        workspace?.selection = nil
        binding.wrappedValue = current.rebound(to: nil)
        return
      }
      if !Self.sameServer(current.serverURL, url) {
        binding.wrappedValue = current.rebound(to: url)
      }
    }
    session.signIn.onSignedIn = { [services] server in
      guard let url = URL(string: server.baseUrl) else {
        services.logger.error(
          "Signed in to an unparseable server URL: \(server.baseUrl, privacy: .public)")
        return
      }
      Task { await services.didConnect(to: url) }
    }
  }

  func actions(_ session: ServerSession) -> ServerWindowActions {
    let bound = id.serverURL != nil
    let signInActions = session.signIn.actions
    return ServerWindowActions(
      newSession: session.isSignedIn ? { selection = .newSession } : nil,
      changeServer: bound
        ? {
          session.connection.disconnect()
          selection = nil
          id = id.rebound(to: nil)
        } : nil,
      signOut: session.connection.connectedServer?.mode == .localSingleUser || !session.isSignedIn
        ? nil : { signInActions.signOut() },
      reconnect: bound ? { Task { await connectBoundServer(session, force: true) } } : nil,
      find: browserPage(session).map(Self.find), zoom: browserPage(session).map(Self.zoom))
  }

  /// The selected tab's page, when it is a browser tab: Edit > Find and View > Zoom act on it.
  private func browserPage(_ session: ServerSession) -> BrowserTabModel? {
    guard case .browser(let pageID) = session.tabs.selected?.content else { return nil }
    return services.browserTabs.page(pageID)
  }

  /// Shows a deep link's destination.
  /// - Parameters:
  ///   - route: The destination.
  ///   - session: The window's session.
  ///   - openSettingsAt: Opens Settings, for a link to it.
  func apply(
    _ route: OmnigentDesktop.DeepLinkRoute, in session: ServerSession,
    openSettingsAt: OpenSettingsDestinationAction
  ) {
    switch route {
    case .home: selection = nil
    case .conversation(let sessionID):
      // A link to a conversation shows its chat, whichever of its tabs was selected; a
      // sub-agent's or side chat's shows in the strip of the session it runs under.
      Task { selection = await session.showLinkedSession(sessionID) }
    case .file(let sessionID, let path, let commentID):
      Task {
        selection =
          await session.showLinkedFile(path, commentID: commentID, in: sessionID) ?? selection
      }
    case .message(let sessionID, let messageID):
      session.transcriptFocus.focus(messageID, in: sessionID)
      Task { selection = await session.showLinkedSession(sessionID) }
    case .page(let page): selection = DeepLinkDestinations.selection(for: page)
    case .automation, .workflow, .canvas: selection = Self.itemPage(route, in: session)
    case .extensionPage(let extensionID, let route):
      selection = .extensionPage(extensionID: extensionID, route: route)
    case .settings(let section):
      openSettingsAt(
        DeepLinkDestinations.settings(
          section: section, server: session.connection.supervisedServerURL))
    case .register(let invite): Self.openInvite(invite, server: id.serverURL, in: session)
    case .approval: session.approvalLink = ApprovalLinkRequest(route)
    }
  }

  /// Connects to the window's server when the binding changes, and on Reconnect.
  func connectBoundServer(_ session: ServerSession, force: Bool) async {
    guard let serverURL = id.serverURL else { return }
    if !force, Self.isConnecting(session, to: serverURL) { return }
    await session.signIn.connectNow(serverURL.absoluteString)
    guard !Task.isCancelled, id.serverURL == serverURL else { return }
    // A signed-in outcome reaches `didConnect` through `signIn.onSignedIn`.
    if let failure = Self.connectionFailure(session) {
      services.logger.notice(
        "Could not connect to \(serverURL.absoluteString, privacy: .public): \(failure, privacy: .public)"
      )
    }
  }

  /// Why the last connect failed. The core's failed phase can arrive after the connect returns,
  /// and the sign-in holds the error until then.
  static func connectionFailure(_ session: ServerSession) -> String? {
    if case .failed(_, let error) = session.connection.phase { return error.message }
    return session.isSignedIn ? nil : session.signIn.flowError?.message
  }

  /// Wake, unlock and session switches reopen the streams, so a server that came back with the
  /// VPN reconnects within seconds.
  func reconnectOnSystemTriggers(_ session: ServerSession) async {
    let monitor = desktop.makeReconnectMonitor()
    for await trigger in monitor.triggers {
      guard id.serverURL != nil else { continue }
      services.logger.info("Reconnecting after \(String(describing: trigger), privacy: .public)")
      if session.isSignedIn {
        session.connection.foreground()
      } else {
        await connectBoundServer(session, force: true)
      }
    }
    monitor.stop()
  }

  func openNewWindow(on sessionID: String) {
    guard let serverURL = id.serverURL else { return }
    services.openSessionInNewWindow(on: serverURL, session: sessionID)
  }

  /// Whether the core is signed in to the window's server.
  static func isReady(_ session: ServerSession, boundTo serverURL: URL?) -> Bool {
    guard let serverURL, let connected = session.connectedURL else { return false }
    return sameServer(connected, serverURL)
  }

  /// Whether the core is already connected, connecting or signing in to `serverURL`.
  static func isConnecting(_ session: ServerSession, to serverURL: URL) -> Bool {
    sameServer(session.targetURL, serverURL)
  }

  /// Two server URLs name the same server, ignoring case and a trailing slash.
  static func sameServer(_ lhs: URL?, _ rhs: URL?) -> Bool {
    ServerSession.sameServer(lhs, rhs)
  }
}

extension ServerWindowRoot {
  /// What the window tells the desktop shell while it shows `selection`.
  func status(
    _ session: ServerSession, showing selection: SidebarDestination?
  ) -> ServerWindowStatus {
    let isReady = Self.isReady(session, boundTo: id.serverURL)
    let isViewing = isReady && !settings.isPresented
    return ServerWindowStatus(
      isReady: isReady, viewedSessionID: isViewing ? selection?.sessionID : nil,
      unreadCount: isReady ? session.connection.notifications?.badgeCount ?? 0 : 0,
      actions: actions(session))
  }
}

extension ServerWindowRoot {
  /// Quitting stopped the server this Mac runs for itself, so a window opened on the connect
  /// screen or on that stopped server goes back to it. A window on another server does not, nor
  /// one on a loopback address another server still answers (Terminal's, a test's), nor any
  /// window of the offline demo.
  /// - Parameters:
  ///   - serverURL: The server the window opens on.
  ///   - isDemo: Whether this launch runs the offline demo.
  ///   - localServerIsRunning: Whether this Mac's server is up.
  ///   - isServed: Whether something listens at a loopback server URL; asked last.
  /// - Returns: Whether to offer to start the local server again.
  static func resumesLocalServer(
    boundTo serverURL: URL?, isDemo: Bool, localServerIsRunning: Bool,
    isServed: (URL) -> Bool
  ) -> Bool {
    guard !isDemo else { return false }
    guard let serverURL else { return true }
    return LocalInstall.isLocalInstall(serverURL.absoluteString) && !localServerIsRunning
      && !isServed(serverURL)
  }

  /// Whether something listens at `url`. A check that fails counts as served, so the window
  /// stays on its server rather than moving to one this Mac starts.
  private func isServed(_ url: URL, by localServer: LocalServerManager) -> Bool {
    do {
      return try localServer.isListening(at: url)
    } catch {
      services.logger.error(
        "Could not check whether \(url.absoluteString, privacy: .public) is served: \(error.message, privacy: .public)"
      )
      return true
    }
  }
}

extension ServerWindowRoot {
  /// The Automations page, asked to show the automation `id`.
  static func automation(_ id: String, in session: ServerSession) -> SidebarDestination {
    session.connection.pages?.requestedAutomationID = id
    return .automations
  }
}
