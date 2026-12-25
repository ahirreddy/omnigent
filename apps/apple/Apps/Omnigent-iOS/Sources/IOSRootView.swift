import Foundation
import OSLog
import Observation
import OmnigentAppBrowser
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentServices
import OmnigentStores
import OmnigentUIComponents
import UIKit

@main
final class PhoneAppDelegate: UIResponder, UIApplicationDelegate {
  static let supervision = PhoneSupervision()
  static let theme = ThemePreferences()

  func application(
    _ application: UIApplication,
    // swiftlint:disable:next discouraged_optional_collection
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    Self.supervision.lastServerURL = {
      IOSWorkspace.isDemoLaunch
        ? nil : UserDefaults.standard.string(forKey: IOSWorkspace.lastServerKey)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(restoreWindow(_:)), name: UIScene.willConnectNotification,
      object: nil)
    Self.supervision.install()
    #if DEBUG
      FrameMonitor.startIfRequested()
      PerfDriver.startIfRequested()
    #endif
    return true
  }
  // Restored sessions can reuse an obsolete delegate and skip configurationForConnecting.
  @objc private func restoreWindow(_ notification: Notification) {
    guard let scene = notification.object as? UIWindowScene,
      scene.session.role == .windowApplication, !(scene.delegate is PhoneSceneDelegate),
      scene.windows.isEmpty
    else { return }
    let delegate = PhoneSceneDelegate()
    scene.delegate = delegate
    delegate.attach(to: scene)
  }
  func application(
    _ application: UIApplication, configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let config = UISceneConfiguration(name: "Workspace", sessionRole: session.role)
    config.delegateClass = PhoneSceneDelegate.self
    return config
  }
}

final class PhoneSceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private var root: IOSRootView? { window?.rootViewController as? IOSRootView }

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions
  ) {
    if let windowScene = scene as? UIWindowScene { attach(to: windowScene, options: options) }
  }
  func attach(to scene: UIWindowScene, options: UIScene.ConnectionOptions? = nil) {
    guard window == nil else { return }
    let request =
      options?.userActivities.compactMap(PhoneWindowRequest.init(activity:)).first
      ?? scene.session.stateRestorationActivity.flatMap(PhoneWindowRequest.init(activity:))
    let (controller, win) = (IOSRootView(request: request), UIWindow(windowScene: scene))
    (win.rootViewController, window) = (controller, win)
    win.makeKeyAndVisible()
    if let url = options?.urlContexts.first?.url
      ?? options?.userActivities.compactMap(\.webpageURL).first
    {
      controller.receive(url)
    } else if request == nil, let launch = IOSWorkspace.launchLink {
      controller.receive(launch)
    }
  }
  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    for context in contexts { root?.receive(context.url) }
  }
  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if let url = userActivity.webpageURL { root?.receive(url) }
  }
  func stateRestorationActivity(for scene: UIScene) -> NSUserActivity? { root?.restorationActivity }
  func sceneWillEnterForeground(_ scene: UIScene) { root?.transition(to: .inactive) }
  func sceneDidBecomeActive(_ scene: UIScene) { root?.transition(to: .active) }
  func sceneWillResignActive(_ scene: UIScene) { root?.transition(to: .inactive) }
  func sceneDidEnterBackground(_ scene: UIScene) { root?.transition(to: .background) }
  func sceneDidDisconnect(_ scene: UIScene) {
    root?.disconnect()
    window = nil
  }
}

final class IOSRootView: OmnigentCommandController {
  private let workspace: IOSWorkspace
  private let (host, changes, toggle) = (NativeSlot(), NativeObservation(), SidebarToggle())
  private var commands: NativeViewContext? {
    didSet {
      if (oldValue == nil) != (commands == nil) {
        UIMenuSystem.main.setNeedsRebuild()
      } else {
        UIMenuSystem.main.setNeedsRevalidate()
      }
    }
  }
  private var (fallback, start, hinge, isConnected):
    (
      NativeViewContext, Task<Void, Never>?, HingePosture, Bool
    ) = (NativeViewContext(), nil, .unavailable, false)
  private var (hostConstraints, alertTints): ([NSLayoutConstraint], [UIColor]) = ([], [])
  private weak var mountedServer: UIView?
  private var extendsEdges = false { didSet { if oldValue != extendsEdges { pinHost() } } }
  private lazy var supervision = PhoneSupervisionScene(
    supervision: PhoneAppDelegate.supervision, selection: workspace.selectionBinding,
    onPair: { [weak workspace] in workspace?.pair($0) })
  private lazy var links = PhoneDeepLinks(
    selection: workspace.selectionBinding,
    switchServer: { [weak workspace] in workspace?.switchServer(to: $0) })

  init(request: PhoneWindowRequest?) {
    workspace = IOSWorkspace(request: request)
    super.init(nibName: nil, bundle: nil)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  var restorationActivity: NSUserActivity { workspace.restorationActivity }

  override func viewDidLoad() {
    super.viewDidLoad()
    (view.backgroundColor, host.translatesAutoresizingMaskIntoConstraints) = (
      .systemBackground, false
    )
    view.addSubview(host)
    pinHost()
    commandContext = { [weak self] in self?.commands ?? self?.fallback }
    host.trackHingePosture { [weak self] in
      self?.hinge = $0
      self?.refresh()
    }
    registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
      UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self, UITraitDisplayScale.self,
      UITraitLayoutDirection.self, UITraitPreferredContentSizeCategory.self,
      UITraitLegibilityWeight.self,
    ]) { (controller: Self, _: UITraitCollection) in controller.refresh() }
    for name in unsafe [
      UIAccessibility.reduceMotionStatusDidChangeNotification,
      UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      UIAccessibility.voiceOverStatusDidChangeNotification,
      UIAccessibility.switchControlStatusDidChangeNotification,
    ] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(refresh), name: name, object: nil)
    }
  }
  override func viewIsAppearing(_ animated: Bool) {
    super.viewIsAppearing(animated)
    isConnected = true
    refresh()
    guard start == nil else { return }
    #if DEBUG
      view.addSubview(
        PerformanceHooks(["open", "newsession", "list"]) { [weak workspace] hook in
          if hook == "open" {
            if let id = PerfDriver.requestedSession() { workspace?.selection = .session(id) }
          } else {
            workspace?.selection = hook == "list" ? nil : .newSession
          }
        })
    #endif
    start = Task { [workspace] in if !Task.isCancelled { await workspace.start() } }
  }
  @objc private func refresh() {
    guard isConnected else { return }
    let short = traitCollection.verticalSizeClass == .compact
    host.traitOverrides.horizontalSizeClass = short ? .compact : traitCollection.horizontalSizeClass
    var ctx = NativeViewContext(view: host)
    (ctx.layoutWidth, ctx.hingePosture, ctx.sidebarToggle) = (
      short || traitCollection.horizontalSizeClass == .compact ? .compact : .regular, hinge, toggle
    )
    ctx.workspaceCommands = { [weak self] in self?.commands = $0 }
    changes.observe { [weak self] in self?.render(ctx) }
  }
  private func render(_ input: NativeViewContext) {
    var ctx = input
    let (session, theme, active) = (
      workspace.session, PhoneAppDelegate.theme, workspace.phase == .active
    )
    let style: UIUserInterfaceStyle =
      theme.mode.colorScheme.map { $0 == .dark ? .dark : .light } ?? .unspecified
    if overrideUserInterfaceStyle != style { overrideUserInterfaceStyle = style }
    (ctx.windowIsActive, ctx.appearsActive, ctx.windowRestoresTabs) = (active, active, true)
    ctx.apply(theme)
    ctx.appearanceSettings(theme)
    ctx.serverCommands = session.map(workspace.serverCommands)
    let tints = [InterfaceScheme.light, .dark].map { scheme in
      var appearance = ctx
      appearance.colorScheme = scheme
      return appearance.controlAccent
    }
    if tints != alertTints {
      alertTints = tints
      UIView.appearance(whenContainedInInstancesOf: [UIAlertController.self]).tintColor =
        .adaptive(light: tints[0], dark: tints[1])
    }
    let reconnect = supervision.update(&ctx, session: session)
    fallback = ctx
    links.update(
      session: session, restoringServer: workspace.restoringServer,
      knownServers: workspace.knownServers, in: ctx)
    if let issue = workspace.demoLoadError {
      let body = NativeStack(spacing: 12, insets: .init(24), alignment: .center)
      body.appendSpace()
      body.append(contentLabel("Offline demo unavailable", font: ctx.font(.headline)))
      body.append(contentLabel(issue, font: ctx.font(.body), color: .secondaryText))
      body.appendSpace()
      show(body)
    } else if let reconnect {
      show(reconnect)
    } else if let pair = workspace.pairing,
      workspace.confirmedPairing?.id != pair.id
    {
      show(LoadingCaptionView(title: "Opening Mac workspace…"))
    } else if let paired =
      workspace.pairedSession, !paired.isSignedIn
    {
      let status =
        host.content as? MacWorkspaceStatus
        ?? MacWorkspaceStatus(
          in: ctx, retry: { [weak workspace] in workspace?.retryPairing() },
          disconnect: { [weak workspace] in workspace?.disconnectPairing() })
      status.update(paired.signIn.state.phase, in: ctx)
      show(status)
    } else if let session,
      !(workspace.restoringServer != nil && session.signIn.state.phase == .disconnected)
    {
      let root = ServerRootView(
        session: session, selection: workspace.selectionBinding, isWindowFocused: active,
        openInNewWindow: workspace.openInNewWindow(session), tabContext: workspace.tabContext,
        serverSwitching: session.isDemo ? nil : workspace.serverSwitching(session))
      extendsEdges = session.showsSessions
      if let mountedServer, mountedServer === host.content {
        root.update(mountedServer, in: ctx)
      } else {
        let content = root.makeView(in: ctx)
        (host.content, mountedServer) = (content, content)
      }
    } else {
      show(LoadingCaptionView(title: "Connecting…"))
    }
    UIMenuSystem.main.setNeedsRevalidate()
    view.setNeedsLayout()
  }
  private func show(_ content: UIView) {
    (commands, extendsEdges, mountedServer, host.content) = (nil, false, nil, content)
  }
  func transition(to phase: SceneReturn.Phase) {
    workspace.transition(to: phase)
    if phase == .active { supervision.didBecomeActive() }
    if phase == .background { supervision.didEnterBackground() }
  }
  func receive(_ url: URL) { if !links.receive(url) { supervision.openPairingCode(url) } }
  func disconnect() {
    isConnected = false
    start?.cancel()
    changes.cancel()
    workspace.disconnect()
    (host.content, commands) = (nil, nil)
  }
  override var keyCommands: [UIKeyCommand] {
    commands == nil ? super.keyCommands : super.keyCommands + [toggleSidebar]
  }
  private var toggleSidebar: UIKeyCommand {
    AppShortcuts.toggleSidebar.command("Toggle Sidebar", action: #selector(toggleSessions))
  }
  override func buildMenu(with builder: any UIMenuBuilder) {
    super.buildMenu(with: builder)
    if builder.system === UIMenuSystem.main {
      builder.insertChild(
        UIMenu(options: .displayInline, children: [toggleSidebar]), atStartOfMenu: .view)
    }
  }
  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    action == #selector(toggleSessions)
      ? commands != nil : super.canPerformAction(action, withSender: sender)
  }
  @objc private func toggleSessions() { toggle() }
  private func pinHost() {
    let safe = view.safeAreaLayoutGuide
    NSLayoutConstraint.deactivate(hostConstraints)
    let (left, right, top, bottom) =
      extendsEdges
      ? (view.leadingAnchor, view.trailingAnchor, view.topAnchor, view.bottomAnchor)
      : (
        safe.leadingAnchor, safe.trailingAnchor, safe.topAnchor, view.keyboardLayoutGuide.topAnchor
      )
    hostConstraints = [
      host.leadingAnchor.constraint(equalTo: left), host.trailingAnchor.constraint(equalTo: right),
      host.topAnchor.constraint(equalTo: top), host.bottomAnchor.constraint(equalTo: bottom),
    ]
    NSLayoutConstraint.activate(hostConstraints)
  }
}

final class MacWorkspaceStatus: NativeSlot {
  private let (spinner, title, detail) = (
    UIActivityIndicatorView(style: .medium), UILabel(), UILabel()
  )
  private let (retry, disconnect): (ContentAction, ContentAction)

  init(
    in context: NativeViewContext, retry: @escaping @MainActor () -> Void,
    disconnect: @escaping @MainActor () -> Void
  ) {
    (self.retry, self.disconnect) = (
      ContentAction("Retry", in: context, action: retry),
      ContentAction("Disconnect", in: context, action: disconnect)
    )
    super.init(frame: .zero)
    for label in [title, detail] { (label.numberOfLines, label.textAlignment) = (0, .center) }
    (title.accessibilityTraits, detail.textColor) = (.header, .secondaryLabel)
    self.retry.identify("paired-workspace-retry")
    self.disconnect.identify("paired-workspace-disconnect")
    var style = UIButton.Configuration.filled()
    (style.title, style.image, style.imagePadding, style.cornerStyle) = (
      "Retry", UIImage(systemName: "arrow.clockwise"), 6, .capsule
    )
    self.retry.configuration = style
    let column = NativeStack(spacing: 12, insets: .init(24), alignment: .center)
    for view in [spinner, title, detail] as [UIView] { column.append(view) }
    for btn in [self.retry, self.disconnect] {
      column.append(SizedContent(btn, width: 200, height: 48))
    }
    content = NativeScrollPane(content: column, centersShortContent: true)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func update(_ phase: SignInPhase, in context: NativeViewContext) {
    (title.font, detail.font) = (context.font(.headline), context.font(.body))
    (retry.tintColor, disconnect.tintColor) = (context.controlAccent, context.controlAccent)
    let (spinning, heading, message): (Bool, String, String) =
      switch phase {
      case .failed(_, let error): (false, "Mac workspace unavailable", error.message)
      case .signInRequired:
        (
          false, "Mac workspace unavailable",
          "Sign in on your Mac and start sharing the workspace again."
        )
      case .connecting:
        (
          true, "Opening Mac workspace…",
          "Your Mac responded. Checking its workspace connection."
        )
      default:
        (true, "Connecting to your Mac…", "Keep your Mac nearby with Wi-Fi and sharing on.")
      }
    if spinning { spinner.startAnimating() } else { spinner.stopAnimating() }
    (title.text, detail.text) = (heading, message)
    content?.requestLayout()
  }
}

extension UIColor {
  /// UIKit can resolve or encode a dynamic tint on a background thread.
  nonisolated static func adaptive(light: UIColor, dark: UIColor) -> UIColor {
    UIColor { $0.userInterfaceStyle == .dark ? dark : light }
  }
}

@Observable final class IOSWorkspace {
  static let lastServerKey = "omnigent.lastServer"
  static let recentServersKey = "omnigent.recentServers"
  static let isDemoLaunch = ProcessInfo.processInfo.arguments.contains("-OmnigentDemo")
  static let tabPersistence: TabPersistence? = {
    if let dir = UserDefaults.standard.string(forKey: "OmnigentTabsDirectory") {
      return TabPersistence(directory: URL(filePath: dir))
    }
    do {
      return try TabPersistence.applicationSupport(
        bundleID: Bundle.main.bundleIdentifier ?? "ai.omnigent.ios", isDemo: isDemoLaunch)
    } catch {
      Logger(subsystem: "ai.omnigent.ios", category: "app").error(
        "Tabs will not be saved: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }()

  let request: PhoneWindowRequest?
  private let windowID: UUID
  private var directSession: ServerSession?
  private(set) var demoLoadError: String?
  private(set) var pairedSession: ServerSession?
  private(set) var pairing: ConfirmedPhonePairing?
  private var pairingTask: Task<Void, Never>?
  private let pairingChanges = NativeObservation()
  private(set) var restoringServer: URL?
  private(set) var hasBeenActive = false
  private(set) var phase = SceneReturn.Phase.inactive
  private let tabRestoration = WindowTabRestoration()
  var session: ServerSession? { pairedSession ?? directSession }
  var selection: SidebarDestination? {
    get { tabRestoration.navigation.selection }
    set { tabRestoration.navigation.selection = newValue }
  }
  var selectionBinding: NativeValue<SidebarDestination?> {
    let nav = tabRestoration.navigation
    return NativeValue(get: { nav.selection }, set: { nav.selection = $0 })
  }
  var tabContext: TabWindowContext {
    TabWindowContext(window: windowID, persistence: Self.tabPersistence, browser: IOSBrowser.tabs)
  }
  var restorationActivity: NSUserActivity {
    PhoneWindowRequest(
      window: windowID, serverURL: (session?.targetURL ?? restoringServer)?.absoluteString
    ).activity(restoring: true)
  }
  var confirmedPairing: ConfirmedPhonePairing? {
    pairing.flatMap { PhoneRelayPairingController.shared.pairing(for: $0.link.serverURL) }
  }
  var knownServers: [URL] {
    directSession?.signIn.directory.recentServers.compactMap(URL.init(string:)) ?? []
  }
  static var launchLink: URL? {
    #if DEBUG
      UserDefaults.standard.string(forKey: "OmnigentOpenURL").flatMap(URL.init(string:))
    #else
      nil
    #endif
  }

  init(request: PhoneWindowRequest?) {
    (self.request, windowID) = (request, request?.window ?? UUID())
    if let id = request?.sessionID { selection = .session(id) }
  }
  func transition(to next: SceneReturn.Phase) {
    let previous = phase
    guard previous != next else { return }
    phase = next
    if SceneReturn.isReturn(from: previous, to: next, hasBeenActive: hasBeenActive),
      session?.showsSessions == true
    {
      session?.reconnect()
    }
    if next == .active { hasBeenActive = true }
    guard next == .background else { return }
    Self.tabPersistence?.flush()
    ComposerDraftArchive.shared?.flush()
    guard let session, !session.unsavedFilePaths.isEmpty else { return }
    let app = UIApplication.shared
    let task = app.beginBackgroundTask(withName: "Save unsaved files")
    Task {
      await session.saveUnsavedFiles()
      if task != .invalid { app.endBackgroundTask(task) }
    }
  }
  func disconnect() {
    tabRestoration.stop()
    pairingChanges.cancel()
    pairingTask?.cancel()
  }
  func start() async {
    guard session == nil else { return }
    pairingChanges.bind(
      { [weak self] in self?.confirmedPairing?.id },
      update: { [weak self] current in
        if let self, pairing?.id != current { selectPairing(confirmedPairing) }
      })
    if Self.isDemoLaunch {
      do {
        let demo = try ServerSession.demo()
        directSession = demo
        tabRestoration.start(session: demo, context: tabContext)
        await demo.signIn.connectNow(ServerSession.demoServerURL)
      } catch {
        demoLoadError = error.localizedDescription
        return
      }
    } else {
      let live = ServerSession.live(keychain: KeychainModeSelection.current())
      bindRecents(live)
      directSession = live
      tabRestoration.start(session: live, context: tabContext)
      let saved = UserDefaults.standard.string(forKey: Self.lastServerKey)
      let server = request?.serverURL ?? (saved?.isEmpty == false ? saved : nil)
      if let server, let url = URL(string: server) {
        if let confirmed = PhoneRelayPairingController.shared.pairing(for: url) {
          selectPairing(confirmed, opening: selection)
        } else if !PhoneRelayRoutes.shared.isPaired(serverURL: url) {
          restoringServer = url
          await live.signIn.connectNow(server)
          restoringServer = nil
        }
      }
    }
    #if DEBUG
      if request == nil, let target = directSession,
        let sessionID = UserDefaults.standard.string(forKey: "OmnigentOpenWindow")
      {
        openInNewWindow(target)?(sessionID)
      }
    #endif
  }
  func pair(_ link: PhoneRelayLink) {
    if !Self.isDemoLaunch {
      selectPairing(PhoneRelayPairingController.shared.pairing(for: link.serverURL))
    }
  }
  private func selectPairing(
    _ next: ConfirmedPhonePairing?, opening destination: SidebarDestination? = nil
  ) {
    guard pairing?.id != next?.id else { return }
    (pairing, selection) = (next, destination)
    openPairing(next)
  }
  func retryPairing() {
    if let pairing, pairing.id == confirmedPairing?.id, pairedSession?.isSignedIn == false {
      openPairing(pairing)
    }
  }
  private func openPairing(_ next: ConfirmedPhonePairing?) {
    pairingTask?.cancel()
    pairingTask = nil
    pairedSession?.connection.disconnect()
    pairedSession = next.map(ServerSession.paired)
    if let session { tabRestoration.start(session: session, context: tabContext) }
    if let next, let pairedSession {
      pairingTask = Task {
        if !Task.isCancelled {
          await pairedSession.signIn.connectNow(next.link.serverURL.absoluteString)
        }
      }
    }
  }
  func disconnectPairing() {
    guard let pairing, let origin = PhoneRelayLink.origin(for: pairing.link.serverURL) else {
      return
    }
    PhoneRelayPairingController.shared.disconnect(origin)
    selectPairing(nil)
  }
  private func bindRecents(_ session: ServerSession) {
    let defaults = UserDefaults.standard
    func update(in target: ServerSession?, cap: Bool = false, _ mutate: (inout [String]) -> Void) {
      guard let target else { return }
      var list = defaults.stringArray(forKey: Self.recentServersKey) ?? []
      mutate(&list)
      defaults.set(cap ? Array(list.prefix(10)) : list, forKey: Self.recentServersKey)
      target.signIn.directory = ServerDirectory(recentServers: list)
    }
    session.signIn.directory = ServerDirectory(
      recentServers: defaults.stringArray(forKey: Self.recentServersKey) ?? [])
    session.signIn.onServerChange = { [weak self, weak session] url in
      guard let self, let session else { return }
      guard let url else {
        defaults.removeObject(forKey: Self.lastServerKey)
        selection = nil
        return
      }
      defaults.set(url.absoluteString, forKey: Self.lastServerKey)
      update(in: session, cap: true) {
        $0.removeAll { $0 == url.absoluteString }
        $0.insert(url.absoluteString, at: 0)
      }
    }
    session.signIn.forgetServer = { [weak session] url in
      update(in: session) { $0.removeAll { $0 == url } }
    }
  }
  func serverSwitching(_ session: ServerSession) -> ServerSwitching {
    ServerSwitching(
      servers: knownServers, switchTo: { [weak self] in self?.switchServer(to: $0) },
      addServer: { [weak self] in self?.changeServer() })
  }
  private func leaveDirect() -> ServerSession? {
    disconnectPairing()
    guard let directSession else { return nil }
    directSession.connection.disconnect()
    selection = nil
    return directSession
  }
  func switchServer(to url: URL) {
    guard let session, !session.isDemo else { return }
    if session.isSignedIn, ServerSession.sameServer(session.connectedURL, url) { return }
    if let confirmed = PhoneRelayPairingController.shared.pairing(for: url) {
      selectPairing(confirmed)
      return
    }
    leaveDirect()?.signIn.connect(url.absoluteString)
  }
  func changeServer() {
    guard !Self.isDemoLaunch, leaveDirect() != nil else { return }
    UserDefaults.standard.removeObject(forKey: Self.lastServerKey)
  }
  func serverCommands(_ session: ServerSession) -> ServerCommandActions {
    var actions = ServerCommandActions()
    let failed: String? =
      if case .failed(let serverURL, _) = session.connection.phase { serverURL } else { nil }
    if let server = session.connectedURL?.absoluteString ?? failed {
      actions.reconnect = { Task { await session.signIn.connectNow(server) } }
    }
    if session.targetURL != nil || failed != nil {
      actions.changeServer = { [weak self] in self?.changeServer() }
    }
    if case .connected(let account) = session.signIn.state.phase, account.canSignOut {
      actions.signOut = { [signIn = session.signIn.actions] in signIn.signOut() }
    }
    if session.isSignedIn {
      actions.newSession = { [selection = selectionBinding] in selection.value = .newSession }
    }
    if UIApplication.shared.supportsMultipleScenes {
      let server = session.connectedURL?.absoluteString
      actions.newWindow = { PhoneWindowRequest(serverURL: server).activate() }
    }
    return actions
  }
  func openInNewWindow(_ session: ServerSession) -> (@MainActor (String) -> Void)? {
    guard UIApplication.shared.supportsMultipleScenes else { return nil }
    return {
      PhoneWindowRequest(serverURL: session.connectedURL?.absoluteString, sessionID: $0).activate()
    }
  }
}

@MainActor enum IOSBrowser {
  private static let logger = Logger(subsystem: "ai.omnigent.ios", category: "browser")
  static let tabs: BrowserTabHost = {
    let provider = DefaultBrowserEngineProvider()
    let env = BrowserEnvironment(
      directory: BrowserEnvironment.standardDirectory, provider: provider,
      preferences: BrowserPreferences(defaults: .standard, provider: provider))
    NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        do { try env.flush() } catch {
          logger.error(
            "Saving browser data failed: \(error.localizedDescription, privacy: .public)")
        }
      }
    }
    return BrowserTabHost(environment: env, agent: nil, logger: logger, keyboardShortcuts: true)
  }()
}

extension PhoneWindowRequest {
  @MainActor func activate() {
    UIApplication.shared.activateSceneSession(
      for: UISceneSessionActivationRequest(userActivity: activity())
    ) { error in
      Logger(subsystem: "ai.omnigent.ios", category: "window").error(
        "Opening a window failed: \(error.localizedDescription, privacy: .private)")
    }
  }
}
