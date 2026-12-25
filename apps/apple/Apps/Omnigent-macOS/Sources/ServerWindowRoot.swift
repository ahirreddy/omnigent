import AppKit
import Foundation
import OSLog
import Observation
import OmnigentAppBrowser
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentServices
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if OMNIGENT_CHROMIUM
  import OmnigentDesktopUpdate
#endif

@Observable final class ServerWindowWorkspace {
  @ObservationIgnored let tabRestoration = WindowTabRestoration()
  @ObservationIgnored var attached = false
  let composerFocus = MacWorkspaceComposerFocus()
  let sidebarVisibility: WindowSidebarVisibility
  var transcriptStyle = "" { didSet { if transcriptStyle != oldValue { styleDidChange?() } } }
  @ObservationIgnored var styleDidChange: (() -> Void)?
  var session: ServerSession?
  var selection: SidebarDestination? {
    get { tabRestoration.navigation.selection }
    set { tabRestoration.navigation.selection = newValue }
  }
  let settings = SettingsNavigator()
  let generalSettings = MacGeneralSettingsRetention()
  var showsCoreDebug = false
  init(defaults: UserDefaults) { sidebarVisibility = WindowSidebarVisibility(defaults: defaults) }
}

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
  var settings: SettingsNavigator { workspace.settings }
  var selection: SidebarDestination? {
    get { workspace.selection }
    nonmutating set { workspace.selection = newValue }
  }
  func makeView(in context: NativeViewContext = .init()) -> ServerWorkspaceView {
    ServerWorkspaceView(self, context: context)
  }
  func settingsPage(_ settings: SettingsNavigator) -> AppSettingsView {
    #if OMNIGENT_CHROMIUM
      AppSettingsView(services: services, updater: updater, navigator: settings)
    #else
      AppSettingsView(services: services, navigator: settings)
    #endif
  }
  static func windowPage(_ settings: SettingsNavigator) -> WindowSettingsPage {
    WindowSettingsPage(
      isShown: { settings.isPresented },
      setShown: { if $0 { settings.open() } else { settings.close() } })
  }
  static func leavesSettings(_ route: OmnigentDesktop.DeepLinkRoute) -> Bool {
    if case .settings = route { return false }
    return true
  }
  func follow(
    _ route: OmnigentDesktop.DeepLinkRoute, in session: ServerSession, settings: SettingsNavigator
  ) {
    if Self.leavesSettings(route) { settings.close() }
    apply(route, in: session, openSettingsAt: .settingsPage(settings))
  }
  func serverSwitching(_ session: ServerSession, openSettingsAt: OpenSettingsDestinationAction)
    -> ServerSwitching
  {
    ServerSwitching(
      servers: services.knownServers(), organizationServers: services.organizationServers(),
      switchTo: { if !Self.sameServer(id.serverURL, $0) { rebind(session, to: $0) } },
      addServer: { rebind(session, to: nil) },
      openSettings: {
        openSettingsAt(.server(url: session.connection.supervisedServerURL, pane: nil))
      })
  }
  static func title(_ session: ServerSession, boundTo serverURL: URL?) -> String {
    if let srv = session.connection.connectedServer {
      return ExecutionContext.serverDisplayName(name: srv.serverName, baseURL: srv.baseUrl)
    }
    return serverURL.map {
      ExecutionContext.serverDisplayName(name: nil, baseURL: $0.absoluteString)
    } ?? "Omnigent"
  }
  func run(_ session: ServerSession) async {
    guard !Task.isCancelled else { return }
    async let monitor: Void = reconnectOnSystemTriggers(session)
    var conn: Task<Void, Never>?
    for await srv in Observations({ id.serverURL }) {
      guard !Task.isCancelled else { break }
      conn?.cancel()
      conn = Task {
        if !Task.isCancelled, id.serverURL == srv {
          await connectBoundServer(session, force: false)
        }
      }
    }
    conn?.cancel()
    await monitor
  }
  func start(configuringExisting: Bool = true) -> ServerSession {
    defer { services.restoreTabs(in: id.instance) }
    if let ses = workspace.session {
      if configuringExisting { configure(ses) }
      return ses
    }
    let ses = services.makeServerSession()
    configure(ses)
    workspace.session = ses
    let local = desktop.localServer
    if local.capability.isAvailable,
      Self.resumesLocalServer(
        boundTo: id.serverURL, isDemo: services.isDemo,
        localServerIsRunning: local.server.endpoint != nil,
        isServed: {
          do throws(LocalServerError) { return try local.isListening(at: $0) } catch {
            services.logger.error(
              "Could not check whether \($0.absoluteString, privacy: .public) is served: \(error.message, privacy: .public)"
            )
            return true
          }
        })
    {
      ses.signIn.resumeLocalServer()
    }
    return ses
  }
  func configure(_ session: ServerSession) {
    let signIn = session.signIn
    signIn.directory = services.serverDirectory()
    signIn.localSetup = LocalServerSetup(
      manager: desktop.localServer, showLogs: desktop.showServerLogs)
    session.connection.sessionList.thisMachineHostID = { [services, srv = desktop.localServer] in
      do { return try srv.cliConfigText().flatMap { hostIdFromCliConfig(configYaml: $0) } } catch {
        services.logger.error(
          "This Mac's host id is unreadable: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
    signIn.forgetServer = { [weak session, services] url in
      if let url = URL(string: url) { services.recentServers.forget(url) }
      session?.signIn.directory = services.serverDirectory()
    }
    let binding = $id
    signIn.onServerChange = { [weak workspace] url in
      let cur = binding.wrappedValue
      if url == nil { workspace?.selection = nil }
      if url == nil || !Self.sameServer(cur.serverURL, url) {
        binding.wrappedValue = cur.rebound(to: url)
      }
    }
    signIn.onSignedIn = { [services] srv in
      guard let url = URL(string: srv.baseUrl) else {
        services.logger.error(
          "Signed in to an unparseable server URL: \(srv.baseUrl, privacy: .public)")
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
    let (bound, act) = (id.serverURL != nil, DesktopMenuCommands.action)
    let page: BrowserTabModel? =
      if case .browser(let pageID) = session.tabs.selected?.content {
        services.browserTabs.page(pageID)
      } else { nil }
    let signIn = session.signIn.actions
    let canOut = session.isSignedIn && session.connection.connectedServer?.mode != .localSingleUser
    return ServerWindowActions(
      newSession: act(session.isSignedIn) { selection = .newSession },
      changeServer: act(bound) { rebind(session, to: nil) },
      signOut: act(canOut) { signIn.signOut() },
      reconnect: act(bound) { Task { await connectBoundServer(session, force: true) } },
      find: page.map { tab in
        ServerWindowActions.Find(
          show: { tab.findSeedingSelection() },
          next: { Task { await tab.findNext(forward: true) } },
          previous: { Task { await tab.findNext(forward: false) } },
          useSelection: { Task { await tab.useSelectionForFind() } })
      },
      zoom: page.map { tab in
        ServerWindowActions.Zoom(
          reset: { tab.resetZoom() }, zoomIn: { tab.zoomIn() }, zoomOut: { tab.zoomOut() })
      })
  }
  static func find(_ tbl: DataTableFindActions) -> ServerWindowActions.Find {
    ServerWindowActions.Find(
      show: { tbl.show() }, next: { tbl.next() }, previous: { tbl.previous() })
  }
  func apply(
    _ route: OmnigentDesktop.DeepLinkRoute, in session: ServerSession,
    openSettingsAt: OpenSettingsDestinationAction
  ) {
    switch route {
    case .home: selection = nil
    case .conversation(let sid): Task { selection = await session.showLinkedSession(sid) }
    case .file(let sid, let pth, let cid):
      Task { selection = await session.showLinkedFile(pth, commentID: cid, in: sid) ?? selection }
    case .message(let sid, let mid):
      session.transcriptFocus.focus(mid, in: sid)
      Task { selection = await session.showLinkedSession(sid) }
    case .page(let page): selection = DeepLinkDestinations.selection(for: page)
    case .automation(let id):
      session.connection.pages?.requestedAutomationID = id
      selection = .automations
    case .workflow(let id):
      session.connection.workflows?.requestedWorkflowID = id
      selection = .workflows
    case .canvas(let brd, let sid):
      session.connection.pages?.requestedCanvasLink = CanvasLinkRequest(board: brd, sessionID: sid)
      selection = .canvas
    case .extensionPage(let eid, let rte): selection = .extensionPage(extensionID: eid, route: rte)
    case .settings(let sec):
      openSettingsAt(
        DeepLinkDestinations.settings(section: sec, server: session.connection.supervisedServerURL))
    case .register(let inv):
      if let srv = id.serverURL, let lnk = SceneLinkPlan.inviteLink(server: srv, invite: inv) {
        session.signIn.openInvite(lnk)
      }
    case .approval: session.approvalLink = ApprovalLinkRequest(route)
    }
  }
  func connectBoundServer(_ session: ServerSession, force: Bool) async {
    guard let url = id.serverURL, force || !Self.isConnecting(session, to: url) else { return }
    await session.signIn.connectNow(url.absoluteString)
    let fail: String? =
      if case .failed(_, let err) = session.connection.phase { err.message } else {
        session.isSignedIn ? nil : session.signIn.flowError?.message
      }
    guard !Task.isCancelled, id.serverURL == url, let fail else { return }
    services.logger.notice(
      "Could not connect to \(url.absoluteString, privacy: .public): \(fail, privacy: .public)")
  }
  func reconnectOnSystemTriggers(_ session: ServerSession) async {
    let mon = desktop.makeReconnectMonitor()
    for await trg in mon.triggers where id.serverURL != nil {
      services.logger.info("Reconnecting after \(String(describing: trg), privacy: .public)")
      if session.isSignedIn {
        session.connection.foreground()
      } else {
        await connectBoundServer(session, force: true)
      }
    }
    mon.stop()
  }
  func openNewWindow(on sessionID: String) {
    if let url = id.serverURL { services.openSessionInNewWindow(on: url, session: sessionID) }
  }
  func status(_ session: ServerSession, showing selection: SidebarDestination?)
    -> ServerWindowStatus
  {
    let ready = Self.isReady(session, boundTo: id.serverURL)
    return ServerWindowStatus(
      isReady: ready, viewedSessionID: ready && !settings.isPresented ? selection?.sessionID : nil,
      unreadCount: ready ? session.connection.notifications?.badgeCount ?? 0 : 0,
      actions: actions(session))
  }
  static func isReady(_ session: ServerSession, boundTo serverURL: URL?) -> Bool {
    serverURL != nil && sameServer(session.connectedURL, serverURL)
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
}

@MainActor final class ServerWorkspaceView: NativeLayoutView {
  let session: ServerSession
  private let (root, reporter): (ServerWindowRoot, ServerWindowContent)
  private let settings: SettingsPageHost
  private let (composer, edits): (MacWorkspaceComposerHost, UnsavedEditsWindowGuard)
  private let (state, floating, debug) = (
    NativeObservation(), NativeObservation(), NativeObservation()
  )
  private var (context, commands): (NativeViewContext, NativeViewContext?)
  private var pane: NSView?
  private var (previousServer, applyingAppearance): (URL?, Bool)
  private var (lifetime, attention): (Task<Void, Never>?, DesktopAttentionMonitor?) = (nil, nil)
  private var (menuBar, inspector): (MenuBarSessionRegistration?, NativeSheet?) = (nil, nil)
  private weak var mounted: NSWindow?
  init(_ root: ServerWindowRoot, context: NativeViewContext) {
    let ses = root.start()
    (self.root, session) = (root, ses)
    (self.context, commands, pane) = (context, nil, nil)
    (previousServer, applyingAppearance) = (root.id.serverURL, false)
    reporter = ServerWindowContent(
      id: root.$id, desktop: root.services.desktop, owner: root.owner,
      status: { root.status(ses, showing: root.workspace.selection) },
      onRoute: { root.follow($0, in: ses, settings: root.settings) })
    let page = root.settingsPage(root.settings)
    settings = SettingsPageHost(
      navigator: root.settings, page: { page.makeView(in: $0) }, update: { page.update($0, in: $1) }
    )
    (edits, composer) = (
      UnsavedEditsWindowGuard { [weak ses] in ses },
      MacWorkspaceComposerHost(root.workspace.composerFocus)
    )
    super.init(frame: .zero)
    addSubview(reporter)
    reporter.addSubview(settings)
    settings.leaveOnNavigation { root.workspace.selection }
    self.context.workspaceCommands = { [weak self] in self?.commands = $0 }
  }
  deinit { lifetime?.cancel() }
  var commandValues: NativeViewContext? {
    guard mounted != nil else { return nil }
    var vals = root.settings.isPresented ? context : commands ?? context
    vals.serverWindow = reporter.focusedServerWindow
    vals.coreDebug = CoreDebugToggle { [weak space = root.workspace] in
      space?.showsCoreDebug.toggle()
    }
    if let url = root.id.serverURL, ServerWindowRoot.isReady(session, boundTo: url) {
      vals.showHostManager = HostManagerAction(server: url, in: context)
    }
    return vals
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if mounted !== newWindow { detach() }
    super.viewWillMove(toWindow: newWindow)
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if !applyingAppearance { refresh() }
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let win = unsafe self.window, mounted !== win else { return }
    mounted = win
    composer.attached(true)
    for (name, sel) in [
      (NSWindow.didBecomeKeyNotification, #selector(refresh)),
      (NSWindow.didResignKeyNotification, #selector(refresh)),
      (NSWindow.didChangeBackingPropertiesNotification, #selector(refresh)),
      (NSWindow.willCloseNotification, #selector(detach)),
    ] { NotificationCenter.default.addObserver(self, selector: sel, name: name, object: win) }
    let (srv, inst) = (root.services, root.id.instance)
    if root.owner == .scene {
      edits.install(on: win)
      srv.desktop.registry.setSettingsPage(for: inst, ServerWindowRoot.windowPage(root.settings))
      lifetime = Task { [root, session] in await root.run(session) }
    }
    attention = DesktopAttentionMonitor(
      session.connection, serverURL: { [root] in root.id.serverURL }, desktop: srv.desktop)
    menuBar = MenuBarSessionRegistration(
      session.connection,
      serverURL: { [root, session] in
        ServerWindowRoot.isReady(session, boundTo: root.id.serverURL) ? root.id.serverURL : nil
      }, instance: inst, in: srv.menuBar)
    floating.bind(
      { [session] in session.connection.pages?.offered?.floatingComposer == true },
      update: { [root, session] offered in
        srv.floatingNewAgent.announce(
          window: inst, connection: offered ? session.connection : nil, settings: root.settings)
        if offered && srv.desktop.registry.keyWindow == inst { srv.floatingNewAgent.focused(inst) }
      })
    state.bind(
      { [root, session] in State(root, session) }, update: { [weak self] _ in self?.refresh() })
    debug.bind(
      { [root] in root.workspace.showsCoreDebug },
      update: { [weak self] shown in
        guard let self else { return }
        guard shown else {
          inspector?.dismiss()
          return
        }
        inspector = context.presentSheet(
          "Core Inspector", size: ServerWindowMetrics.minimumSize,
          onDismiss: { [weak self, weak space = root.workspace] in
            self?.inspector = nil
            space?.showsCoreDebug = false
          }, content: { _ in CoreDebugView(connection: session.connection) })
        if inspector == nil { root.workspace.showsCoreDebug = false }
      })
  }
  @objc private func detach() {
    guard let win = mounted else { return }
    composer.attached(false)
    NotificationCenter.default.removeObserver(self, name: nil, object: win)
    lifetime?.cancel()
    edits.uninstall()
    for obs in [state, debug, floating] { obs.cancel() }
    inspector?.dismiss()
    attention?.stop()
    menuBar?.stop()
    (mounted, lifetime, inspector, commands, attention, menuBar) = (nil, nil, nil, nil, nil, nil)
    root.services.floatingNewAgent.closed(root.id.instance)
  }
  private struct State: Equatable {
    let (id, title): (ServerWindowID, String)
    let (server, recent): (URL?, [URL])
    let (selectedTab, settings): (String?, Bool)
    let (mode, theme): (AppearancePreference, OmnigentTheme)
    let (systemAccent, transcript): (Bool, TranscriptAppearance)
    init(_ root: ServerWindowRoot, _ session: ServerSession) {
      let prefs = root.services.theme
      (id, title, server, recent) = (
        root.id, ServerWindowRoot.title(session, boundTo: root.id.serverURL),
        root.services.desktop.preferences.defaultServerURL, root.services.recentServers.urls
      )
      (selectedTab, settings, mode, theme) = (
        session.tabs.current?.selectedID, root.settings.isPresented, prefs.mode, prefs.theme
      )
      (systemAccent, transcript) = (
        prefs.usesSystemAccent,
        prefs.transcript.appearance(
          style: TranscriptStyle(rawValue: root.workspace.transcriptStyle))
      )
    }
  }
  @objc private func refresh() {
    guard let win = mounted else { return }
    if root.id.serverURL != previousServer {
      (commands, previousServer) = (nil, root.id.serverURL)
      if previousServer == nil { session.signIn.directory = root.services.serverDirectory() }
    }
    let (srv, space, nav) = (root.services, root.workspace, root.settings)
    if win.isKeyWindow { srv.floatingNewAgent.focused(root.id.instance) }
    let title = ServerWindowRoot.title(session, boundTo: root.id.serverURL)
    if win.title != title { win.title = title }
    let name: NSAppearance.Name? = srv.theme.mode.colorScheme.map {
      $0 == .dark ? .darkAqua : .aqua
    }
    if win.appearance?.name != name {
      applyingAppearance = true
      win.appearance = name.flatMap(NSAppearance.init(named:))
      applyingAppearance = false
    }
    var ctx = context
    ctx.resolveAppearance(of: self)
    ctx.appearanceSettings(srv.theme)
    ctx.apply(srv.theme)
    let canvas =
      (ctx.omnigentTheme.palette(for: ctx.colorScheme).canvas ?? NSColor.windowBackgroundColor)
      .resolved(in: ctx)
    if win.backgroundColor != canvas { win.backgroundColor = canvas }
    (ctx.presentationAnchor, ctx.appearsActive, ctx.windowRestoresTabs) = (self, true, true)
    (ctx.windowTranscriptStyle, ctx.windowSidebarVisibility, ctx.useThisMachine) = (
      NativeValue.constant(space).transcriptStyle, space.sidebarVisibility, root.useThisMachine
    )
    let localAvail = srv.desktop.localServer.capability.isAvailable
    ctx.manageSandbox =
      localAvail
      ? MacSandboxCLI.executable.map { exe in
        let runtime = SandboxRuntime(executable: exe)
        return (
          runtime.provider,
          { [weak self] in
            await self?.manageSandbox($0, runtime: runtime) ?? "The workspace closed."
          }
        )
      } : nil
    ctx.remoteHostLaunching(available: localAvail, browser: srv.browser)
    space.generalSettings.bind(to: root.id, in: &ctx)
    composer.update(&ctx, selectedTab: nav.isPresented ? nil : session.tabs.current?.selectedID)
    settings.configure(&ctx)
    context = ctx
    let server = ServerRootView(
      session: session, selection: NativeValue.constant(space).selection,
      isWindowFocused: ctx.windowIsActive && !nav.isPresented, openInNewWindow: root.openNewWindow,
      tabContext: srv.tabContext(for: root.id.instance, settings: nav),
      serverSwitching: root.serverSwitching(session, openSettingsAt: .settingsPage(nav)))
    let target = pane ?? server.makeView(in: ctx)
    if pane != nil { server.update(target, in: ctx) } else { pane = target }
    settings.show(target, in: ctx)
  }
  private func manageSandbox(_ target: SandboxRuntimeTarget, runtime: SandboxRuntime) async
    -> String?
  {
    guard let win = unsafe self.window, let core = session.connection.core else {
      return "Reconnect the workspace and try again."
    }
    func host() async throws -> String {
      guard
        let name = try await core.sandboxRuntimeHost(
          sessionId: target.sessionID, accountId: target.accountID, expectedHostId: target.hostID,
          provider: runtime.provider)
      else { throw SandboxRuntime.Failure.changed }
      return name
    }
    let result: NSAlert
    do {
      let name = try await host()
      let status = try await runtime.status(of: name)
      guard unsafe self.window === win, win.isVisible,
        session.connection.connectedServer?.accountId == target.accountID
      else { return "The workspace changed. Check the runtime again." }
      guard await Self.sandboxPrompt(status).beginSheetModal(for: win) == .alertFirstButtonReturn,
        let action = status.action
      else { return nil }
      guard try await host() == name, unsafe self.window === win, win.isVisible else {
        throw SandboxRuntime.Failure.changed
      }
      try await runtime.apply(status)
      let wake =
        "\(name) will use the new size the next time it wakes. The session’s original launch profile is unchanged."
      result =
        switch action {
        case .keepAwake:
          .make(
            "Sandbox extended for 24 hours",
            message: "\(name) will stay awake while idle for 24 hours.")
        case .longRunning: .make("Long Running enabled", message: wake)
        case .standard: .make("Standard size restored", message: wake)
        }
    } catch {
      result = .make(
        "Couldn’t confirm the sandbox runtime",
        message: (error as? CoreError)?.message ?? error.localizedDescription, style: .warning)
    }
    if unsafe self.window === win, win.isVisible { await result.beginSheetModal(for: win) }
    return nil
  }
  private static func sandboxPrompt(_ status: SandboxRuntime.Status) -> NSAlert {
    let label = status.flavor == "small" ? "Long Running" : status.flavor.capitalized
    let (copy, button): (String, String?) =
      switch status.action {
      case .keepAwake:
        (
          "Keep this machine awake while idle for 24 hours. For Long Running, let it stop first or fork a new session with that profile.",
          "Keep Awake for 24 Hours"
        )
      case .longRunning:
        (
          "Switch this stopped sandbox to 4 vCPUs and 32 GiB of memory. It will stay up while idle after it wakes. Your account needs access to this size.",
          "Use Long Running"
        )
      case .standard:
        (
          "This stopped sandbox already uses Long Running. Switching back to Standard restores automatic idle shutdown.",
          "Switch to Standard"
        )
      case nil:
        (
          status.flavor == "small"
            ? "Long Running is enabled. This sandbox stays up while idle."
            : "Long Running is available for stopped x86 sandboxes. You can also fork into a new Long Running sandbox.",
          nil
        )
      }
    let suffix =
      button == nil
      ? ""
      : "\n\nThis affects every session on this sandbox. The saved launch profile stays the same."
    return .make(
      "Sandbox runtime",
      message: "\(status.name) · \(status.state.capitalized) · \(label)\n\n\(copy)\(suffix)",
      buttons: button.map { [$0, "Cancel"] } ?? [])
  }
}
