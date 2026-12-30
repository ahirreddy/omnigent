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

@main final class PhoneAppDelegate: UIResponder, UIApplicationDelegate {
  static let supervision = PhoneSupervision()
  static let theme = ThemePreferences()
  func application(
    _ application: UIApplication,
    // swiftlint:disable:next discouraged_optional_collection
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    Self.supervision.lastServerURL = {
      UserDefaults.standard.string(forKey: IOSWorkspace.lastServerKey)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(restoreWindow(_:)), name: UIScene.willConnectNotification,
      object: nil)
    Self.supervision.install()
    #if DEBUG
      FrameMonitor.startIfRequested()
    #endif
    return true
  }
  // Restored sessions can reuse an obsolete delegate and skip configurationForConnecting.
  @objc private func restoreWindow(_ notification: Notification) {
    guard let scn = notification.object as? UIWindowScene, scn.session.role == .windowApplication,
      !(scn.delegate is PhoneSceneDelegate), scn.windows.isEmpty
    else { return }
    let del = PhoneSceneDelegate()
    scn.delegate = del
    del.attach(to: scn)
  }
  func application(
    _ application: UIApplication, configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let cfg = UISceneConfiguration(name: nil, sessionRole: session.role)
    cfg.delegateClass = PhoneSceneDelegate.self
    return cfg
  }
}

final class PhoneSceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private var root: IOSRootView? { window?.rootViewController as? IOSRootView }
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions
  ) { if let scn = scene as? UIWindowScene { attach(to: scn, options: options) } }
  func attach(to scene: UIWindowScene, options: UIScene.ConnectionOptions? = nil) {
    guard window == nil else { return }
    let req =
      options?.userActivities.compactMap(PhoneWindowRequest.init(activity:)).first
      ?? scene.session.stateRestorationActivity.flatMap(PhoneWindowRequest.init(activity:))
    let (ctl, win) = (IOSRootView(request: req), UIWindow(windowScene: scene))
    if let scheme = PhoneAppDelegate.theme.mode.colorScheme {
      win.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
    }
    (win.rootViewController, window) = (ctl, win)
    win.makeKeyAndVisible()
    if let url = options?.urlContexts.first?.url
      ?? options?.userActivities.compactMap(\.webpageURL).first
    {
      ctl.receive(url)
    } else if let launch = IOSWorkspace.launchLink {
      ctl.receive(launch)
    }
  }
  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    for ctx in contexts { root?.receive(ctx.url) }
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
  private var (fallback, start): (NativeViewContext, Task<Void, Never>?) = (
    NativeViewContext(), nil
  )
  private var (hinge, isConnected): (HingePosture, Bool) = (.unavailable, false)
  private var (hostConstraints, alertTints): ([NSLayoutConstraint], [UIColor]) = ([], [])
  private weak var mountedServer: UIView?
  private var lastRootKey: RootRenderKey?
  private var extendsEdges = false { didSet { if oldValue != extendsEdges { pinHost() } } }
  private struct RootRenderKey: Equatable {
    let scheme: InterfaceScheme
    let themeMode: AppearancePreference
    let omnigentTheme: OmnigentTheme
    let terminalTheme: TerminalThemePreference
    let textSize: InterfaceTextSize
    let highContrast: Bool
    let flattensGlass: Bool
    let reduceMotion: Bool
    let layoutWidth: LayoutWidth
    let hinge: HingePosture
    let sessionID: ObjectIdentifier?
    let active: Bool
    let pairingID: UUID?
    let confirmedPairingID: UUID?
    let pairedSessionID: ObjectIdentifier?
    let pairedSignedIn: Bool
    let pairedPhase: SignInPhase?
    let restoringServer: URL?
    let knownServers: [URL]
    let sessionPhase: SignInPhase?
    let showsSessions: Bool
    let needsReconnect: Bool
  }
  private struct RootSnapshot {
    let key: RootRenderKey
    let context: NativeViewContext
    let session: ServerSession?
    let pairedSession: ServerSession?
  }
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
    ]) { (ctl: Self, _: UITraitCollection) in ctl.refresh() }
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
        PerformanceHooks(["newsession", "list"]) { [weak workspace] hook in
          workspace?.selection = hook == "list" ? nil : .newSession
        })
    #endif
    start = Task { [workspace] in if !Task.isCancelled { await workspace.start() } }
  }
  private func applyInterfaceStyle(_ mode: AppearancePreference) -> Bool {
    let style: UIUserInterfaceStyle =
      mode.colorScheme.map { $0 == .dark ? .dark : .light } ?? .unspecified
    var changed = false
    if let window = view.window, window.overrideUserInterfaceStyle != style {
      window.overrideUserInterfaceStyle = style
      changed = true
    }
    if overrideUserInterfaceStyle != style {
      overrideUserInterfaceStyle = style
      changed = true
    }
    return changed
  }
  @objc private func refresh() {
    guard isConnected else { return }
    _ = applyInterfaceStyle(PhoneAppDelegate.theme.mode)
    view.window?.updateTraitsIfNeeded()
    updateTraitsIfNeeded()
    let short = traitCollection.verticalSizeClass == .compact
    host.traitOverrides.horizontalSizeClass = short ? .compact : traitCollection.horizontalSizeClass
    host.updateTraitsIfNeeded()
    var ctx = NativeViewContext(view: host)
    (ctx.layoutWidth, ctx.hingePosture, ctx.sidebarToggle) = (
      short || traitCollection.horizontalSizeClass == .compact ? .compact : .regular, hinge, toggle
    )
    ctx.workspaceCommands = { [weak self] in self?.commands = $0 }
    lastRootKey = nil
    // Track only top-level root state in `read`; deliver child updates outside `withObservationTracking`
    // so child `@Observable` reads never cascade full-app re-renders from `IOSRootView`.
    changes.start(
      { [weak self] () -> RootSnapshot? in
        guard let self else { return nil }
        return self.readSnapshot(base: ctx)
      },
      deliver: { [weak self] snapshot in
        guard let self, let snapshot else { return }
        self.render(snapshot)
      })
  }
  private func readSnapshot(base input: NativeViewContext) -> RootSnapshot {
    var ctx = input
    let (ses, theme, active) = (
      workspace.session, PhoneAppDelegate.theme, workspace.phase == .active
    )
    if applyInterfaceStyle(theme.mode) {
      view.window?.updateTraitsIfNeeded()
      updateTraitsIfNeeded()
      host.updateTraitsIfNeeded()
      ctx.resolveAppearance(of: host)
    }
    (ctx.windowIsActive, ctx.appearsActive, ctx.windowRestoresTabs) = (active, active, true)
    ctx.apply(theme)
    ctx.appearanceSettings(theme)
    let pairing = workspace.pairing
    let confirmedID = workspace.confirmedPairing?.id
    let paired = workspace.pairedSession
    let pairedSignedIn = paired?.isSignedIn ?? false
    let pairedPhase = paired?.signIn.state.phase
    let restoring = workspace.restoringServer
    let known = workspace.knownServers
    let sessionPhase = ses?.signIn.state.phase
    let showsSessions = ses?.showsSessions ?? false
    let needsReconnect = supervision.showsReconnect(for: ses)
    let key = RootRenderKey(
      scheme: ctx.colorScheme,
      themeMode: theme.mode,
      omnigentTheme: ctx.omnigentTheme,
      terminalTheme: theme.terminal,
      textSize: ctx.dynamicTypeSize,
      highContrast: ctx.colorSchemeContrast == .increased,
      flattensGlass: ctx.flattensGlass,
      reduceMotion: ctx.accessibilityReduceMotion,
      layoutWidth: ctx.layoutWidth,
      hinge: ctx.hingePosture,
      sessionID: ses.map(ObjectIdentifier.init),
      active: active,
      pairingID: pairing?.id,
      confirmedPairingID: confirmedID,
      pairedSessionID: paired.map(ObjectIdentifier.init),
      pairedSignedIn: pairedSignedIn,
      pairedPhase: pairedPhase,
      restoringServer: restoring,
      knownServers: known,
      sessionPhase: sessionPhase,
      showsSessions: showsSessions,
      needsReconnect: needsReconnect)
    return RootSnapshot(key: key, context: ctx, session: ses, pairedSession: paired)
  }
  private func render(_ snapshot: RootSnapshot) {
    guard snapshot.key != lastRootKey else { return }
    lastRootKey = snapshot.key
    var ctx = snapshot.context
    let (ses, active) = (snapshot.session, snapshot.key.active)
    ctx.serverCommands = ses.map(workspace.serverCommands)
    let tints = [InterfaceScheme.light, .dark].map { scheme in
      var app = ctx
      app.colorScheme = scheme
      return app.controlAccent
    }
    if tints != alertTints {
      alertTints = tints
      UIView.appearance(whenContainedInInstancesOf: [UIAlertController.self]).tintColor = .adaptive(
        light: tints[0], dark: tints[1])
    }
    let reconnect = supervision.update(&ctx, session: ses)
    fallback = ctx
    links.update(
      session: ses, restoringServer: snapshot.key.restoringServer,
      knownServers: snapshot.key.knownServers, in: ctx)
    if let reconnect {
      show(reconnect)
    } else if let pairID = snapshot.key.pairingID, snapshot.key.confirmedPairingID != pairID {
      show(LoadingCaptionView(title: "Opening Mac workspace…"))
    } else if let paired = snapshot.pairedSession, !snapshot.key.pairedSignedIn {
      let status =
        host.content as? MacWorkspaceStatus
        ?? MacWorkspaceStatus(
          in: ctx, retry: { [weak workspace] in workspace?.retryPairing() },
          disconnect: { [weak workspace] in workspace?.disconnectPairing() })
      status.update(snapshot.key.pairedPhase ?? paired.signIn.state.phase, in: ctx)
      show(status)
    } else if let ses,
      !(snapshot.key.restoringServer != nil && snapshot.key.sessionPhase == .disconnected)
    {
      let root = ServerRootView(
        session: ses, selection: workspace.selectionBinding, isWindowFocused: active,
        openInNewWindow: workspace.openInNewWindow(ses), tabContext: workspace.tabContext,
        serverSwitching: workspace.serverSwitching(ses))
      extendsEdges = snapshot.key.showsSessions
      if let mountedServer, mountedServer === host.content {
        root.update(mountedServer, in: ctx)
      } else {
        let body = root.makeView(in: ctx)
        (host.content, mountedServer) = (body, body)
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
    start = nil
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
    for lbl in [title, detail] { (lbl.numberOfLines, lbl.textAlignment) = (0, .center) }
    (title.accessibilityTraits, detail.textColor) = (.header, .secondaryLabel)
    self.retry.identify("paired-workspace-retry")
    self.disconnect.identify("paired-workspace-disconnect")
    var style = UIButton.Configuration.filled()
    (style.title, style.image, style.imagePadding, style.cornerStyle) = (
      "Retry", UIImage(systemName: "arrow.clockwise"), 6, .capsule
    )
    self.retry.configuration = style
    let col = NativeStack(spacing: 12, insets: .init(24), alignment: .center)
    for view in [spinner, title, detail] as [UIView] { col.append(view) }
    for btn in [self.retry, self.disconnect] {
      col.append(SizedContent(btn, width: 200, height: 48))
    }
    content = NativeScrollPane(content: col, centersShortContent: true)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func update(_ phase: SignInPhase, in context: NativeViewContext) {
    (title.font, detail.font) = (context.font(.headline), context.font(.body))
    (retry.tintColor, disconnect.tintColor) = (context.controlAccent, context.controlAccent)
    let (spinning, heading, msg) =
      switch phase {
      case .failed(_, let err): (false, "Mac workspace unavailable", err.message)
      case .signInRequired:
        (
          false, "Mac workspace unavailable",
          "Sign in on your Mac and start sharing the workspace again."
        )
      case .connecting:
        (true, "Opening Mac workspace…", "Your Mac responded. Checking its workspace connection.")
      default: (true, "Connecting to your Mac…", "Keep your Mac nearby with Wi-Fi and sharing on.")
      }
    if spinning { spinner.startAnimating() } else { spinner.stopAnimating() }
    (title.text, detail.text) = (heading, msg)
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
  static let recentServers = RecentServers()
  static let tabPersistence: TabPersistence? = TabPersistence.openDefault(
    bundleID: Bundle.main.bundleIdentifier ?? "ai.omnigent.ios",
    logger: Logger(subsystem: "ai.omnigent.ios", category: "app"))
  let request: PhoneWindowRequest?
  private let windowID: UUID
  private var directSession: ServerSession?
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
    let prev = phase
    guard prev != next else { return }
    phase = next
    if SceneReturn.isReturn(from: prev, to: next, hasBeenActive: hasBeenActive),
      session?.showsSessions == true
    {
      session?.reconnect()
    }
    if next == .active { hasBeenActive = true }
    NotificationCenter.default.post(name: .omnigentVisibilityDidChange, object: nil)
    guard next == .background else { return }
    Self.tabPersistence?.flush()
    ComposerDraftArchive.shared?.flush()
  }
  func disconnect() {
    tabRestoration.stop()
    IOSBrowser.tabs.detach(window: windowID)
    pairingChanges.cancel()
    pairingTask?.cancel()
    pairingTask = nil
    pairedSession?.connection.disconnect()
    directSession?.connection.disconnect()
    pairedSession = nil
    directSession = nil
  }
  func start() async {
    guard session == nil else { return }
    pairingChanges.bind(
      { [weak self] in self?.confirmedPairing?.id },
      update: { [weak self] cur in
        if let self, pairing?.id != cur { selectPairing(confirmedPairing) }
      })
    let live = ServerSession.live(keychain: KeychainModeSelection.current())
    bindRecents(live)
    directSession = live
    tabRestoration.start(session: live, context: tabContext)
    let saved = UserDefaults.standard.string(forKey: Self.lastServerKey)
    let srv = request?.serverURL ?? (saved?.isEmpty == false ? saved : nil)
    if let srv, let url = URL(string: srv) {
      if let confirmed = PhoneRelayPairingController.shared.pairing(for: url) {
        selectPairing(confirmed, opening: selection)
      } else if !PhoneRelayRoutes.shared.isPaired(serverURL: url) {
        restoringServer = url
        await live.signIn.connectNow(srv)
        restoringServer = nil
      }
    }
    #if DEBUG
      if request == nil, let tgt = directSession,
        let sid = UserDefaults.standard.string(forKey: "OmnigentOpenWindow")
      {
        openInNewWindow(tgt)?(sid)
      }
    #endif
  }
  func pair(_ link: PhoneRelayLink) {
    selectPairing(PhoneRelayPairingController.shared.pairing(for: link.serverURL))
  }
  private func selectPairing(
    _ next: ConfirmedPhonePairing?, opening dest: SidebarDestination? = nil
  ) {
    guard pairing?.id != next?.id else { return }
    (pairing, selection) = (next, dest)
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
    if let session {
      tabRestoration.start(session: session, context: tabContext)
    } else {
      tabRestoration.stop()
    }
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
    let recents = Self.recentServers
    session.signIn.directory = ServerDirectory(recentServers: recents.rawURLs)
    session.signIn.onServerChange = { [weak self, weak session] url in
      guard let self, let session else { return }
      guard let url else {
        recents.defaults.removeObject(forKey: Self.lastServerKey)
        selection = nil
        return
      }
      recents.defaults.set(url.absoluteString, forKey: Self.lastServerKey)
      recents.record(url)
      session.signIn.directory = ServerDirectory(recentServers: recents.rawURLs)
    }
    session.signIn.forgetServer = { [weak session] url in
      recents.forget(url)
      session?.signIn.directory = ServerDirectory(recentServers: recents.rawURLs)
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
    guard let session else { return }
    if session.isSignedIn, ServerSession.sameServer(session.connectedURL, url) { return }
    if let confirmed = PhoneRelayPairingController.shared.pairing(for: url) {
      selectPairing(confirmed)
      return
    }
    leaveDirect()?.signIn.connect(url.absoluteString)
  }
  func changeServer() {
    guard leaveDirect() != nil else { return }
    UserDefaults.standard.removeObject(forKey: Self.lastServerKey)
  }
  func serverCommands(_ session: ServerSession) -> ServerCommandActions {
    var acts = ServerCommandActions()
    let failed: String? =
      if case .failed(let url, _) = session.connection.phase { url } else { nil }
    if let srv = session.connectedURL?.absoluteString ?? failed {
      acts.reconnect = { Task { await session.signIn.connectNow(srv) } }
    }
    if session.targetURL != nil || failed != nil {
      acts.changeServer = { [weak self] in self?.changeServer() }
    }
    if case .connected(let acct) = session.signIn.state.phase, acct.canSignOut {
      acts.signOut = { [signIn = session.signIn.actions] in signIn.signOut() }
    }
    if session.isSignedIn {
      acts.newSession = { [sel = selectionBinding] in sel.value = .newSession }
    }
    if UIApplication.shared.supportsMultipleScenes {
      let srv = session.connectedURL?.absoluteString
      acts.newWindow = { PhoneWindowRequest(serverURL: srv).activate() }
    }
    return acts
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
    let prov = DefaultBrowserEngineProvider()
    let env = BrowserEnvironment(
      directory: BrowserEnvironment.standardDirectory, provider: prov,
      preferences: BrowserPreferences(defaults: .standard, provider: prov))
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
    ) { err in
      Logger(subsystem: "ai.omnigent.ios", category: "window").error(
        "Opening a window failed: \(err.localizedDescription, privacy: .private)")
    }
  }
}
