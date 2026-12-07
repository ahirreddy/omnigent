import OSLog
import OmnigentAppBrowser
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

#if OMNIGENT_CHROMIUM
  import OmnigentDesktopUpdate
#endif

/// One server window: its own ``ServerSession`` (a core-backed `ConnectionStore` and its
/// sign-in), bound to the server in its `ServerWindowID`.
///
/// The window is ready (deep links navigate in place, notifications are suppressed while it
/// shows a session) only while its core is signed in to exactly the server the window is bound
/// to, so rebinding the window makes it not ready in the same update.
struct ServerWindowRoot: View {
  @Binding var id: ServerWindowID
  let services: AppServices
  #if OMNIGENT_CHROMIUM
    /// Backs Settings › General › Updates.
    var updater: SparkleUpdater?
  #endif

  let workspace: ServerWindowWorkspace
  @State private var configured = false
  @Environment(\.openWindow) private var openWindow
  @Environment(\.appearsActive) private var appearsActive

  init(id: Binding<ServerWindowID>, services: AppServices) {
    _id = id
    self.services = services
    workspace = services.workspace(for: id.wrappedValue.instance)
  }

  #if OMNIGENT_CHROMIUM
    init(id: Binding<ServerWindowID>, services: AppServices, updater: SparkleUpdater?) {
      self.init(id: id, services: services)
      self.updater = updater
    }
  #endif

  private var desktop: DesktopController { services.desktop }

  var body: some View {
    Group {
      if let session = workspace.session {
        window(session)
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
          .serverWindowLifetime(id, registry: desktop.registry)
      }
    }
    .restoresWorkspaceComposer(workspace.composerFocus) {
      workspace.settings.isPresented ? nil : workspace.session?.tabs.current?.selectedID
    }
    .appearanceSettings(services.theme)
    // Controls take the theme's accent, or the system's under Use system accent.
    .omnigentAppearance(services.theme)
    // Connects as the session is made, so a saved list can show before a sign-in screen does.
    .task(id: id.serverURL) { await connectBoundServer(start(), force: false) }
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

  private func window(_ session: ServerSession) -> some View {
    let isReady = Self.isReady(session, boundTo: id.serverURL)
    return ServerRootView(
      session: session, selection: Bindable(workspace).selection,
      // Under Settings nobody is reading the chat, so its turns notify.
      isWindowFocused: appearsActive && !settings.isPresented,
      openInNewWindow: { sessionID in openNewWindow(on: sessionID) },
      tabContext: services.tabContext(for: id.instance, settings: settings),
      serverSwitching: serverSwitching(session, openSettingsAt: .settingsPage(settings))
    )
    .windowRestoresTabs()
    .environment(\.windowSidebarVisibility, workspace.sidebarVisibility)
    .modifier(HostManagerPresentation(server: isReady ? id.serverURL : nil))
    .environment(\.useThisMachine, useThisMachine)
    .remoteHostLaunching(
      available: desktop.localServer.capability.isAvailable, browser: services.browser
    )
    .navigationTitle(Self.title(session, boundTo: id.serverURL))
    .modifier(settingsHost)
    // Before the rest, so only the window's content and its Settings keep the look: the
    // modifiers below still read the window's real state (the key-window registry does).
    .keepsActiveLook()
    .sheet(isPresented: Bindable(workspace).showsCoreDebug) {
      CoreDebugView()
        .environment(session.connection)
        .frame(minWidth: 720, minHeight: 600)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { workspace.showsCoreDebug = false }
          }
        }
    }
    .focusedSceneValue(\.coreDebug, CoreDebugToggle { workspace.showsCoreDebug.toggle() })
    // The selection, the badge and the selected tab are read where they are reported: a body
    // that reads them here builds the whole window again on every session and tab switch.
    .serverWindow(
      $id, desktop: desktop, selection: Bindable(workspace).selection,
      status: { shown in status(session, showing: shown) },
      onRoute: { route in follow(route, in: session, settings: settings) }
    )
    .desktopAttention(session.connection, serverURL: id.serverURL, desktop: desktop)
    .floatingNewAgentSupport(
      session.connection, window: id.instance, registry: desktop.registry,
      host: services.floatingNewAgent, settings: settings
    )
    .menuBarSessions(
      session.connection, serverURL: isReady ? id.serverURL : nil, instance: id.instance,
      in: services.menuBar
    )
    .background { UnsavedEditsWindowAccessor(session: session).frame(width: 0, height: 0) }
    .onChange(of: id.serverURL) { _, url in
      // Back on the server list: show the servers connected to since the window opened.
      if url == nil { session.signIn.directory = services.serverDirectory() }
    }
    .task { await reconnectOnSystemTriggers(session) }
  }

  /// Creates the window's session once and binds its sign-in to the window.
  /// - Returns: The window's session.
  private func start() -> ServerSession {
    defer { services.restoreTabs(in: id.instance) }
    if let session = workspace.session {
      if !configured { configure(session) }
      configured = true
      return session
    }
    let session = services.makeServerSession()
    configure(session)
    configured = true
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
    let openWindow = openWindow
    session.signIn.localSetup = LocalServerSetup(
      manager: desktop.localServer,
      showLogs: { [desktop] in desktop.showServerLogs(using: openWindow) })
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
  private func connectBoundServer(_ session: ServerSession, force: Bool) async {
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
  private func reconnectOnSystemTriggers(_ session: ServerSession) async {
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
  private func status(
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
  /// Puts the Settings page over the window's content.
  private var settingsHost: some ViewModifier {
    WindowSettingsHost(
      settings: settings, selection: Bindable(workspace).selection, window: id.instance,
      desktop: desktop,
      page: settingsPage(settings))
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
