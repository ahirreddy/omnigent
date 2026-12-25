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

@MainActor struct ServerWindowRoot {
  @NativeValue var id: ServerWindowID
  let services: AppServices
  #if OMNIGENT_CHROMIUM
    var updater: SparkleUpdater?
  #endif
  let workspace: ServerWindowWorkspace
  var owner: ServerWindowOwner = .scene

  init(id: NativeValue<ServerWindowID>, services: AppServices) {
    (_id, self.services) = (id, services)
    workspace = services.workspace(for: id.wrappedValue.instance)
  }
  #if OMNIGENT_CHROMIUM
    init(id: NativeValue<ServerWindowID>, services: AppServices, updater: SparkleUpdater?) {
      self.init(id: id, services: services)
      self.updater = updater
    }
  #endif
  private var desktop: DesktopController { services.desktop }
  var useThisMachine: UseThisMachineAction? { desktop.localServer.useThisMachine }
  func makeView(in context: NativeViewContext = .init()) -> ServerWorkspaceView {
    ServerWorkspaceView(self, context: context)
  }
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
    if localServer.capability.isAvailable,
      Self.resumesLocalServer(
        boundTo: id.serverURL, isDemo: services.isDemo,
        localServerIsRunning: localServer.server.endpoint != nil,
        isServed: { isServed($0, by: localServer) })
    {
      session.signIn.resumeLocalServer()
    }
    return session
  }
  func configure(_ session: ServerSession) {
    session.signIn.directory = services.serverDirectory()
    session.signIn.localSetup = LocalServerSetup(
      manager: desktop.localServer, showLogs: desktop.showServerLogs)
    session.connection.sessionList.thisMachineHostID = { [services, server = desktop.localServer] in
      do { return try server.cliConfigText().flatMap { hostIdFromCliConfig(configYaml: $0) } } catch
      {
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
  func rebind(_ session: ServerSession, to url: URL?) {
    session.connection.disconnect()
    selection = nil
    id = id.rebound(to: url)
  }
  func actions(_ session: ServerSession) -> ServerWindowActions {
    let (bound, page) = (id.serverURL != nil, browserPage(session))
    let signInActions = session.signIn.actions
    let canSignOut =
      session.isSignedIn && session.connection.connectedServer?.mode != .localSingleUser
    return ServerWindowActions(
      newSession: DesktopMenuCommands.action(if: session.isSignedIn) { selection = .newSession },
      changeServer: DesktopMenuCommands.action(if: bound) { rebind(session, to: nil) },
      signOut: DesktopMenuCommands.action(if: canSignOut) { signInActions.signOut() },
      reconnect: DesktopMenuCommands.action(if: bound) {
        Task { await connectBoundServer(session, force: true) }
      },
      find: page.map(Self.find), zoom: page.map(Self.zoom))
  }
  private func browserPage(_ session: ServerSession) -> BrowserTabModel? {
    guard case .browser(let pageID) = session.tabs.selected?.content else { return nil }
    return services.browserTabs.page(pageID)
  }
  func apply(
    _ route: OmnigentDesktop.DeepLinkRoute, in session: ServerSession,
    openSettingsAt: OpenSettingsDestinationAction
  ) {
    switch route {
    case .home: selection = nil
    case .conversation(let sessionID):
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
  func connectBoundServer(_ session: ServerSession, force: Bool) async {
    guard let serverURL = id.serverURL else { return }
    if !force, Self.isConnecting(session, to: serverURL) { return }
    await session.signIn.connectNow(serverURL.absoluteString)
    guard !Task.isCancelled, id.serverURL == serverURL,
      let failure = Self.connectionFailure(session)
    else { return }
    services.logger.notice(
      "Could not connect to \(serverURL.absoluteString, privacy: .public): \(failure, privacy: .public)"
    )
  }
  static func connectionFailure(_ session: ServerSession) -> String? {
    if case .failed(_, let error) = session.connection.phase { return error.message }
    return session.isSignedIn ? nil : session.signIn.flowError?.message
  }
  func reconnectOnSystemTriggers(_ session: ServerSession) async {
    let monitor = desktop.makeReconnectMonitor()
    for await trigger in monitor.triggers where id.serverURL != nil {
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
    if let serverURL = id.serverURL {
      services.openSessionInNewWindow(on: serverURL, session: sessionID)
    }
  }
  func status(_ session: ServerSession, showing selection: SidebarDestination?)
    -> ServerWindowStatus
  {
    let isReady = Self.isReady(session, boundTo: id.serverURL)
    return ServerWindowStatus(
      isReady: isReady,
      viewedSessionID: isReady && !settings.isPresented ? selection?.sessionID : nil,
      unreadCount: isReady ? session.connection.notifications?.badgeCount ?? 0 : 0,
      actions: actions(session))
  }
  static func isReady(_ session: ServerSession, boundTo serverURL: URL?) -> Bool {
    guard let serverURL, let connected = session.connectedURL else { return false }
    return sameServer(connected, serverURL)
  }
  static func isConnecting(_ session: ServerSession, to serverURL: URL) -> Bool {
    sameServer(session.targetURL, serverURL)
  }
  static func sameServer(_ lhs: URL?, _ rhs: URL?) -> Bool { ServerSession.sameServer(lhs, rhs) }
  static func resumesLocalServer(
    boundTo serverURL: URL?, isDemo: Bool, localServerIsRunning: Bool, isServed: (URL) -> Bool
  ) -> Bool {
    guard !isDemo else { return false }
    guard let serverURL else { return true }
    return LocalInstall.isLocalInstall(serverURL.absoluteString) && !localServerIsRunning
      && !isServed(serverURL)
  }
  private func isServed(_ url: URL, by localServer: LocalServerManager) -> Bool {
    do { return try localServer.isListening(at: url) } catch {
      services.logger.error(
        "Could not check whether \(url.absoluteString, privacy: .public) is served: \(error.message, privacy: .public)"
      )
      return true
    }
  }
  static func automation(_ id: String, in session: ServerSession) -> SidebarDestination {
    session.connection.pages?.requestedAutomationID = id
    return .automations
  }
}
