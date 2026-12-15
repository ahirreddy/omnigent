import OSLog
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import UIKit

/// One scene keeps its workspace mounted through trait changes and keyboard transitions.
final class IOSRootView: OmnigentCommandController {
  private let workspace: IOSWorkspace
  private let host = NativeSlot()
  private let changes = NativeObservation()
  private let toggle = SidebarToggle()
  private var commands: NativeViewContext? {
    didSet {
      // The session-list menu joins the menu bar when the workspace becomes available.
      if (oldValue == nil) != (commands == nil) {
        UIMenuSystem.main.setNeedsRebuild()
      } else {
        UIMenuSystem.main.setNeedsRevalidate()
      }
    }
  }
  private var fallback = NativeViewContext()
  private var start: Task<Void, Never>?
  private weak var mountedServer: UIView?
  private var hinge = HingePosture.unavailable
  private var extendsEdges = false
  private var isConnected = false
  private var alertTints: [UIColor] = []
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  var restorationActivity: NSUserActivity { workspace.restorationActivity }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    view.keyboardLayoutGuide.usesBottomSafeArea = false
    view.addSubview(host)
    commandContext = { [weak self] in self?.commands ?? self?.fallback }
    host.trackHingePosture { [weak self] posture in
      self?.hinge = posture
      self?.refresh()
    }
    registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
      UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self,
      UITraitDisplayScale.self, UITraitLayoutDirection.self,
      UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self,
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
    #if DEBUG
      if Self.gallery != nil { return }
    #endif
    guard start == nil else { return }
    #if DEBUG
      installPerformanceHooks()
    #endif
    start = Task { [workspace] in
      if !Task.isCancelled { await workspace.start() }
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    var frame = extendsEdges ? view.bounds : view.safeAreaLayoutGuide.layoutFrame
    let keyboard = view.keyboardLayoutGuide.layoutFrame
    if keyboard.minY > frame.minY {
      frame.size.height = min(frame.maxY, keyboard.minY) - frame.minY
    }
    host.place(in: frame)
  }

  @objc private func refresh() {
    guard isConnected else { return }
    let short = traitCollection.verticalSizeClass == .compact
    host.traitOverrides.horizontalSizeClass = short ? .compact : traitCollection.horizontalSizeClass
    var context = NativeViewContext(view: host)
    context.layoutWidth =
      short || traitCollection.horizontalSizeClass == .compact ? .compact : .regular
    context.hingePosture = hinge
    context.sidebarToggle = toggle
    context.workspaceCommands = { [weak self] active in self?.commands = active }
    #if DEBUG
      if let options = Self.gallery {
        let gallery = GalleryCatalogView(options: options)
        if let content = host.content {
          gallery.update(content, in: context)
        } else {
          host.content = gallery.makeView(in: context)
        }
        return
      }
    #endif
    changes.observe { [weak self] in self?.render(context) }
  }

  private func render(_ input: NativeViewContext) {
    var context = input
    let session = workspace.session
    let theme = PhoneAppDelegate.theme
    let style: UIUserInterfaceStyle =
      switch theme.mode.colorScheme {
      case .light: .light
      case .dark: .dark
      case nil: .unspecified
      }
    if overrideUserInterfaceStyle != style { overrideUserInterfaceStyle = style }
    context.windowIsActive = workspace.phase == .active
    context.appearsActive = context.windowIsActive
    context.windowRestoresTabs = true
    context.apply(theme)
    context.appearanceSettings(theme)
    context.serverCommands = session.map(workspace.serverCommands)
    updateAlertTint(context)
    let reconnect = supervision.update(&context, session: session)
    fallback = context
    links.update(
      session: session, restoringServer: workspace.restoringServer,
      knownServers: workspace.knownServers, in: context)
    if let issue = workspace.demoLoadError {
      show(notice("Offline demo unavailable", message: issue, in: context))
    } else if let reconnect {
      show(reconnect)
    } else if let pair = workspace.pairing, workspace.confirmedPairing?.id != pair.id {
      show(LoadingCaptionView(title: "Opening Mac workspace…"))
    } else if let pair = workspace.pairing, let paired = workspace.pairedSession, !paired.isSignedIn
    {
      show(pairedStatus(paired, pairing: pair, in: context))
    } else if let session,
      !(workspace.restoringServer != nil && session.signIn.state.phase == .disconnected)
    {
      display(session, in: context)
    } else {
      show(LoadingCaptionView(title: "Connecting…"))
    }
    UIMenuSystem.main.setNeedsRevalidate()
    view.setNeedsLayout()
  }

  private func display(_ session: ServerSession, in context: NativeViewContext) {
    let root = ServerRootView(
      session: session, selection: workspace.selectionBinding,
      isWindowFocused: context.windowIsActive,
      openInNewWindow: workspace.openInNewWindow(session), tabContext: workspace.tabContext,
      serverSwitching: session.isDemo ? nil : workspace.serverSwitching(session))
    extendsEdges = session.showsSessions
    if let mountedServer, mountedServer === host.content {
      root.update(mountedServer, in: context)
    } else {
      let content = root.makeView(in: context)
      host.content = content
      mountedServer = content
    }
  }

  private func show(_ content: UIView) {
    commands = nil
    extendsEdges = false
    mountedServer = nil
    host.content = content
  }

  private func notice(_ title: String, message: String, in context: NativeViewContext)
    -> NativeStack
  {
    let body = NativeStack(spacing: 12, insets: .init(24), alignment: .center)
    body.appendSpace()
    body.append(contentLabel(title, font: context.font(.headline)))
    body.append(contentLabel(message, font: context.font(.body), color: .secondaryText))
    body.appendSpace()
    return body
  }

  private func pairedStatus(
    _ session: ServerSession, pairing: ConfirmedPhonePairing,
    in context: NativeViewContext
  ) -> UIView {
    let problem: String? =
      switch session.signIn.state.phase {
      case .failed(_, let error): error.message
      case .signInRequired: "Sign in on your Mac and start sharing the workspace again."
      default: session.signIn.flowError?.message
      }
    guard let problem else { return LoadingCaptionView(title: "Opening Mac workspace…") }
    let message = notice("Mac workspace unavailable", message: problem, in: context)
    let actions = NativeStack(.horizontal, spacing: 16, alignment: .center)
    actions.appendSpace()
    actions.append(
      ContentAction("Retry", in: context) {
        session.signIn.connect(pairing.link.serverURL.absoluteString)
      })
    actions.append(ContentAction("Disconnect", in: context, action: workspace.disconnectPairing))
    actions.appendSpace()
    return NativeStack(spacing: 12, insets: .init(16), views: [message, actions])
  }

  func transition(to phase: SceneReturn.Phase) {
    #if DEBUG
      if Self.gallery != nil { return }
    #endif
    workspace.transition(to: phase)
    if phase == .active { supervision.didBecomeActive() }
    if phase == .background { supervision.didEnterBackground() }
  }

  func receive(_ url: URL) {
    #if DEBUG
      if Self.gallery != nil { return }
    #endif
    if !links.receive(url) { supervision.openPairingCode(url) }
  }

  func disconnect() {
    isConnected = false
    start?.cancel()
    changes.cancel()
    workspace.disconnect()
    host.content = nil
    commands = nil
  }

  override var keyCommands: [UIKeyCommand] {
    let keys = super.keyCommands
    return commands == nil ? keys : keys + [toggleSidebar]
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
    if action == #selector(toggleSessions) { return commands != nil }
    return super.canPerformAction(action, withSender: sender)
  }

  @objc private func toggleSessions() { toggle() }

}

extension IOSRootView {
  /// Give UIKit alerts the control tint while preserving the window’s default keyboard focus ring.
  private func updateAlertTint(_ context: NativeViewContext) {
    let tints = [InterfaceScheme.light, .dark].map { scheme in
      var appearance = context
      appearance.colorScheme = scheme
      return appearance.controlAccent
    }
    guard tints != alertTints else { return }
    alertTints = tints
    UIView.appearance(whenContainedInInstancesOf: [UIAlertController.self]).tintColor =
      .adaptive(light: tints[0], dark: tints[1])
  }

  #if DEBUG
    private func installPerformanceHooks() {
      let hooks = PerformanceHooks(["open", "newsession", "list"]) { [weak workspace] hook in
        switch hook {
        case "open":
          if let id = PerfDriver.requestedSession() { workspace?.selection = .session(id) }
        case "list": workspace?.selection = nil
        default: workspace?.selection = .newSession
        }
      }
      view.addSubview(hooks)
    }
  #endif

  #if DEBUG
    /// The gallery's launch options when `-OmnigentGallery` asked for it; a bad option is logged
    /// and the app starts normally.
    private static let gallery: GalleryLaunchOptions? = {
      do {
        let options = try GalleryLaunchOptions(
          arguments: ProcessInfo.processInfo.arguments,
          environment: ProcessInfo.processInfo.environment)
        return options.showsGallery ? options : nil
      } catch {
        Logger(subsystem: "ai.omnigent.ios", category: "gallery").error(
          "Gallery launch options: \(String(describing: error), privacy: .public)")
        return nil
      }
    }()
  #endif
}

extension UIColor {
  /// UIKit can resolve or encode a dynamic tint on a background thread.
  nonisolated static func adaptive(light: UIColor, dark: UIColor) -> UIColor {
    UIColor { $0.userInterfaceStyle == .dark ? dark : light }
  }
}
