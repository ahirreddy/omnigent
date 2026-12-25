import AppKit
import OmnigentAppUI
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentServices
import OmnigentStores
import OmnigentUIComponents

@MainActor final class ServerWorkspaceView: NativeLayoutView {
  let session: ServerSession
  private let root: ServerWindowRoot
  private let reporter: ServerWindowContent
  private let settings: SettingsPageHost
  private let composer: MacWorkspaceComposerHost
  private let edits: UnsavedEditsWindowGuard
  private let state = NativeObservation()
  private let floating = NativeObservation()
  private let debug = NativeObservation()
  private var context: NativeViewContext
  private var commands: NativeViewContext?
  private var pane: NSView?
  private var previousServer: URL?
  private var lifetime: Task<Void, Never>?
  private var attention: DesktopAttentionMonitor?
  private var menuBar: MenuBarSessionRegistration?
  private var inspector: NativeSheet?
  private weak var mounted: NSWindow?
  private var applyingAppearance = false

  init(_ root: ServerWindowRoot, context: NativeViewContext) {
    let session = root.start()
    self.root = root
    self.context = context
    self.session = session
    previousServer = root.id.serverURL
    reporter = ServerWindowContent(
      id: root.$id, desktop: root.services.desktop, owner: root.owner,
      status: { root.status(session, showing: root.workspace.selection) },
      onRoute: { root.follow($0, in: session, settings: root.settings) })
    let page = root.settingsPage(root.settings)
    settings = SettingsPageHost(
      navigator: root.settings, page: { page.makeView(in: $0) },
      update: { page.update($0, in: $1) })
    edits = UnsavedEditsWindowGuard { [weak session] in session }
    composer = MacWorkspaceComposerHost(root.workspace.composerFocus)
    super.init(frame: .zero)
    addSubview(reporter)
    reporter.addSubview(settings)
    settings.leaveOnNavigation { root.workspace.selection }
    self.context.workspaceCommands = { [weak self] in self?.commands = $0 }
  }
  deinit { lifetime?.cancel() }

  var commandValues: NativeViewContext? {
    guard mounted != nil else { return nil }
    var values = root.settings.isPresented ? context : commands ?? context
    values.serverWindow = reporter.focusedServerWindow
    values.coreDebug = CoreDebugToggle { [weak workspace = root.workspace] in
      workspace?.showsCoreDebug.toggle()
    }
    if let url = root.id.serverURL, ServerWindowRoot.isReady(session, boundTo: url) {
      values.showHostManager = HostManagerAction(server: url, in: context)
    }
    return values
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
    guard let window = unsafe self.window, mounted !== window else { return }
    mounted = window
    composer.attached(true)
    let center = NotificationCenter.default
    for name in [
      NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
      NSWindow.didChangeBackingPropertiesNotification,
    ] { center.addObserver(self, selector: #selector(refresh), name: name, object: window) }
    center.addObserver(
      self, selector: #selector(detach), name: NSWindow.willCloseNotification, object: window)
    if root.owner == .scene {
      edits.install(on: window)
      root.services.desktop.registry.setSettingsPage(
        for: root.id.instance, ServerWindowRoot.windowPage(root.settings))
      lifetime = Task { [root, session] in await root.run(session) }
    }
    attachServices()
    state.bind(
      { [root, session] in State(root, session) }, update: { [weak self] _ in self?.refresh() })
    debug.bind(
      { [root] in root.workspace.showsCoreDebug },
      update: { [weak self] in self?.showInspector($0) }
    )
  }
  @objc private func detach() {
    guard let window = mounted else { return }
    composer.attached(false)
    NotificationCenter.default.removeObserver(self, name: nil, object: window)
    lifetime?.cancel()
    edits.uninstall()
    for observer in [state, debug, floating] { observer.cancel() }
    inspector?.dismiss()
    attention?.stop()
    menuBar?.stop()
    (mounted, lifetime, inspector, commands, attention, menuBar) = (nil, nil, nil, nil, nil, nil)
    root.services.floatingNewAgent.closed(root.id.instance)
  }
  private func attachServices() {
    let (services, instance) = (root.services, root.id.instance)
    attention = DesktopAttentionMonitor(
      session.connection, serverURL: { [root] in root.id.serverURL }, desktop: services.desktop)
    menuBar = MenuBarSessionRegistration(
      session.connection,
      serverURL: { [root, session] in
        let url = root.id.serverURL
        return ServerWindowRoot.isReady(session, boundTo: url) ? url : nil
      }, instance: instance, in: services.menuBar)
    floating.bind(
      { [session] in session.connection.pages?.offered?.floatingComposer == true },
      update: { [root, session] offered in
        let host = services.floatingNewAgent
        host.announce(
          window: instance, connection: offered ? session.connection : nil, settings: root.settings)
        if offered && services.desktop.registry.keyWindow == instance { host.focused(instance) }
      })
  }
  private func showInspector(_ shown: Bool) {
    guard shown else {
      inspector?.dismiss()
      return
    }
    inspector = context.presentSheet(
      "Core Inspector", size: ServerWindowMetrics.minimumSize,
      onDismiss: { [weak self, weak workspace = root.workspace] in
        self?.inspector = nil
        workspace?.showsCoreDebug = false
      }, content: { _ in CoreDebugView(connection: session.connection) })
    if inspector == nil { root.workspace.showsCoreDebug = false }
  }

  private struct State: Equatable {
    let id: ServerWindowID
    let title: String
    let server: URL?
    let recent: [URL]
    let selectedTab: String?
    let settings: Bool
    let mode: AppearancePreference
    let theme: OmnigentTheme
    let systemAccent: Bool
    let transcript: TranscriptAppearance
    init(_ root: ServerWindowRoot, _ session: ServerSession) {
      let prefs = root.services.theme
      id = root.id
      title = ServerWindowRoot.title(session, boundTo: root.id.serverURL)
      server = root.services.desktop.preferences.defaultServerURL
      recent = root.services.recentServers.urls
      selectedTab = session.tabs.current?.selectedID
      settings = root.settings.isPresented
      (mode, theme, systemAccent) = (prefs.mode, prefs.theme, prefs.usesSystemAccent)
      transcript = prefs.transcript.appearance(
        style: TranscriptStyle(rawValue: root.workspace.transcriptStyle))
    }
  }

  @objc private func refresh() {
    guard let window = mounted else { return }
    if root.id.serverURL != previousServer {
      (commands, previousServer) = (nil, root.id.serverURL)
      if previousServer == nil { session.signIn.directory = root.services.serverDirectory() }
    }
    let (services, workspace, navigator) = (root.services, root.workspace, root.settings)
    if window.isKeyWindow { services.floatingNewAgent.focused(root.id.instance) }
    let title = ServerWindowRoot.title(session, boundTo: root.id.serverURL)
    if window.title != title { window.title = title }
    let name: NSAppearance.Name? = services.theme.mode.colorScheme.map {
      $0 == .dark ? .darkAqua : .aqua
    }
    if window.appearance?.name != name {
      applyingAppearance = true
      window.appearance = name.flatMap(NSAppearance.init(named:))
      applyingAppearance = false
    }
    context.resolveAppearance(of: self)
    context.presentationAnchor = self
    context.windowTranscriptStyle = NativeValue.constant(workspace).transcriptStyle
    context.appearanceSettings(services.theme)
    context.apply(services.theme)
    let background =
      (context.omnigentTheme.palette(for: context.colorScheme).canvas
      ?? NSColor.windowBackgroundColor).resolved(in: context)
    if window.backgroundColor != background { window.backgroundColor = background }
    (context.appearsActive, context.windowRestoresTabs) = (true, true)
    context.windowSidebarVisibility = workspace.sidebarVisibility
    context.useThisMachine = root.useThisMachine
    let localAvailable = services.desktop.localServer.capability.isAvailable
    configureRuntime(available: localAvailable)
    context.remoteHostLaunching(available: localAvailable, browser: services.browser)
    workspace.generalSettings.bind(to: root.id, in: &context)
    composer.update(
      &context, selectedTab: navigator.isPresented ? nil : session.tabs.current?.selectedID)
    settings.configure(&context)
    let server = ServerRootView(
      session: session, selection: NativeValue.constant(workspace).selection,
      isWindowFocused: context.windowIsActive && !navigator.isPresented,
      openInNewWindow: root.openNewWindow,
      tabContext: services.tabContext(for: root.id.instance, settings: navigator),
      serverSwitching: root.serverSwitching(session, openSettingsAt: .settingsPage(navigator)))
    let target = pane ?? server.makeView(in: context)
    if pane != nil { server.update(target, in: context) } else { pane = target }
    settings.show(target, in: context)
  }

  private func configureRuntime(available: Bool) {
    guard available, let executable = MacSandboxCLI.executable else {
      context.manageSandbox = nil
      return
    }
    let runtime = SandboxRuntime(executable: executable)
    context.manageSandbox = (
      runtime.provider,
      { [weak self] target in
        guard let self else { return "The workspace closed." }
        return await manageSandbox(target, runtime: runtime)
      }
    )
  }
  private func manageSandbox(_ target: SandboxRuntimeTarget, runtime: SandboxRuntime) async
    -> String?
  {
    guard let window = unsafe self.window, let core = session.connection.core else {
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
      guard unsafe self.window === window, window.isVisible,
        session.connection.connectedServer?.accountId == target.accountID
      else { return "The workspace changed. Check the runtime again." }
      let response = await Self.sandboxPrompt(status).beginSheetModal(for: window)
      guard response == .alertFirstButtonReturn, let action = status.action else { return nil }
      guard try await host() == name, unsafe self.window === window, window.isVisible else {
        throw SandboxRuntime.Failure.changed
      }
      try await runtime.apply(status)
      let nextWake =
        "\(name) will use the new size the next time it wakes. The session’s original launch profile is unchanged."
      switch action {
      case .keepAwake:
        result = .make(
          "Sandbox extended for 24 hours",
          message: "\(name) will stay awake while idle for 24 hours.")
      case .longRunning: result = .make("Long Running enabled", message: nextWake)
      case .standard: result = .make("Standard size restored", message: nextWake)
      }
    } catch {
      result = .make(
        "Couldn’t confirm the sandbox runtime",
        message: (error as? CoreError)?.message ?? error.localizedDescription, style: .warning)
    }
    if unsafe self.window === window, window.isVisible { await result.beginSheetModal(for: window) }
    return nil
  }
  private static func sandboxPrompt(_ status: SandboxRuntime.Status) -> NSAlert {
    let label = status.flavor == "small" ? "Long Running" : status.flavor.capitalized
    let copy: String
    let button: String?
    switch status.action {
    case .keepAwake:
      copy =
        "Keep this machine awake while idle for 24 hours. For Long Running, let it stop first or fork a new session with that profile."
      button = "Keep Awake for 24 Hours"
    case .longRunning:
      copy =
        "Switch this stopped sandbox to 4 vCPUs and 32 GiB of memory. It will stay up while idle after it wakes. Your account needs access to this size."
      button = "Use Long Running"
    case .standard:
      copy =
        "This stopped sandbox already uses Long Running. Switching back to Standard restores automatic idle shutdown."
      button = "Switch to Standard"
    case nil:
      copy =
        status.flavor == "small"
        ? "Long Running is enabled. This sandbox stays up while idle."
        : "Long Running is available for stopped x86 sandboxes. You can also fork into a new Long Running sandbox."
      button = nil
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
