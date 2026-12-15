import AppKit
import OmnigentAppUI
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// One mount of the workspace. The owning controller keeps the connection alive across mounts.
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
    self.root = root
    self.context = context
    let session = root.start()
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

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window = unsafe self.window, mounted !== window else { return }
    mounted = window
    composer.attached(true)
    let center = NotificationCenter.default
    for name in [
      NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
      NSWindow.didChangeBackingPropertiesNotification,
    ] {
      center.addObserver(self, selector: #selector(refresh), name: name, object: window)
    }
    center.addObserver(
      self, selector: #selector(detach),
      name: NSWindow.willCloseNotification, object: window)
    if root.owner == .scene {
      edits.install(on: window)
      root.services.desktop.registry.setSettingsPage(
        for: root.id.instance,
        ServerWindowRoot.windowPage(root.settings))
      lifetime = Task { [root, session] in await root.run(session) }
    }
    attachServices()
    state.bind { [root, session] in
      State(root, session)
    } update: { [weak self] _ in
      self?.refresh()
    }
    debug.bind { [root] in
      root.workspace.showsCoreDebug
    } update: { [weak self] shown in
      self?.showInspector(shown)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if !applyingAppearance { refresh() }
  }

  @objc private func detach() {
    guard let window = mounted else { return }
    mounted = nil
    composer.attached(false)
    NotificationCenter.default.removeObserver(self, name: nil, object: window)
    lifetime?.cancel()
    lifetime = nil
    edits.uninstall()
    state.cancel()
    debug.cancel()
    floating.cancel()
    inspector?.dismiss()
    inspector = nil
    commands = nil
    attention?.stop()
    attention = nil
    menuBar?.stop()
    menuBar = nil
    root.services.floatingNewAgent.closed(root.id.instance)
  }

  private func attachServices() {
    let services = root.services
    let instance = root.id.instance
    attention = DesktopAttentionMonitor(
      session.connection, serverURL: { [root] in root.id.serverURL }, desktop: services.desktop)
    menuBar = MenuBarSessionRegistration(
      session.connection,
      serverURL: { [root, session] in
        let url = root.id.serverURL
        return ServerWindowRoot.isReady(session, boundTo: url) ? url : nil
      }, instance: instance, in: services.menuBar)
    floating.bind { [session] in
      session.connection.pages?.offered?.floatingComposer == true
    } update: { [root, session] offered in
      let host = services.floatingNewAgent
      host.announce(
        window: instance, connection: offered ? session.connection : nil,
        settings: root.settings)
      if offered && services.desktop.registry.keyWindow == instance { host.focused(instance) }
    }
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
}

extension ServerWorkspaceView {
  /// Changes to the unread badge or an incoming response only update their own controls.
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
      id = root.id
      title = ServerWindowRoot.title(session, boundTo: id.serverURL)
      server = root.services.desktop.preferences.defaultServerURL
      recent = root.services.recentServers.urls
      selectedTab = session.tabs.current?.selectedID
      settings = root.settings.isPresented
      let preferences = root.services.theme
      mode = preferences.mode
      theme = preferences.theme
      systemAccent = preferences.usesSystemAccent
      transcript = preferences.transcript.appearance(
        style: TranscriptStyle(rawValue: root.workspace.transcriptStyle))
    }
  }

  @objc private func refresh() {
    guard let window = mounted else { return }
    if root.id.serverURL != previousServer {
      commands = nil
      previousServer = root.id.serverURL
      if previousServer == nil { session.signIn.directory = root.services.serverDirectory() }
    }
    let services = root.services
    let workspace = root.workspace
    let navigator = root.settings
    if window.isKeyWindow { services.floatingNewAgent.focused(root.id.instance) }
    let title = ServerWindowRoot.title(session, boundTo: root.id.serverURL)
    if window.title != title { window.title = title }
    let mode = services.theme.mode.colorScheme
    let name: NSAppearance.Name? = mode.map { $0 == .dark ? .darkAqua : .aqua }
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
    let palette = context.omnigentTheme.palette(for: context.colorScheme)
    let background = (palette.canvas ?? NSColor.windowBackgroundColor).resolved(in: context)
    if window.backgroundColor != background { window.backgroundColor = background }
    context.appearsActive = true
    context.windowRestoresTabs = true
    context.windowSidebarVisibility = workspace.sidebarVisibility
    context.useThisMachine = root.useThisMachine
    context.remoteHostLaunching(
      available: services.desktop.localServer.capability.isAvailable,
      browser: services.browser)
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
    show(server)
  }

  private func show(_ server: ServerRootView) {
    if let pane {
      server.update(pane, in: context)
      settings.show(pane, in: context)
    } else {
      let view = server.makeView(in: context)
      pane = view
      settings.show(view, in: context)
    }
  }
}
