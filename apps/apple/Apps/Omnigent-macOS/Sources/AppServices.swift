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

protocol NotificationAuthorizing: AnyObject {
  var authorization: DesktopNotificationCenter.Authorization { get }
  func refreshAuthorization() async throws(DesktopNotificationError)
  @discardableResult func requestAuthorization() async throws(DesktopNotificationError) -> Bool
}
extension DesktopNotificationCenter: NotificationAuthorizing {}

@Observable final class AppServices {
  static let noNotificationPromptArgument = "-OmnigentNoNotificationPrompt"
  static let tabsDirectoryKey = "OmnigentTabsDirectory"
  let desktop: DesktopController
  private let defaults: UserDefaults
  let phoneRelay = MacPhoneRelay()
  let logger: Logger
  let recentServers: RecentServers
  let browserProvider: DefaultBrowserEngineProvider
  let browserPreferences: BrowserPreferences
  let theme: ThemePreferences
  let menuBar = MenuBarSessions()
  let keychain = KeychainModeSelection.current()
  let agentBrowser: AgentBrowserPerformer?
  let browser: BrowserEnvironment
  let browserTabs: BrowserTabHost
  let tabPersistence: TabPersistence?
  @ObservationIgnored let floatingNewAgent: FloatingNewAgentHost
  @ObservationIgnored private(set) var isTerminating = false
  var updaterIssue: String?
  @ObservationIgnored let isDemo: Bool
  @ObservationIgnored private var windowWorkspaces: [UUID: ServerWindowWorkspace] = [:]
  private var windowTabCommands: [UUID: @MainActor () -> TabCommandActions?] = [:]
  @ObservationIgnored private var notificationAuthorizationRequested = false
  @ObservationIgnored private let asksForNotifications: Bool
  @ObservationIgnored private let flushDrafts: () -> Void
  @ObservationIgnored private let notificationPermission: any NotificationAuthorizing
  @ObservationIgnored private let makeDemoSession: @MainActor () throws -> ServerSession

  var keyWindowTabCommands: TabCommandActions? {
    desktop.registry.keyWindow.flatMap { windowTabCommands[$0]?() }
  }
  func menuTabCommands(in window: NSWindow?) -> TabCommandActions? {
    desktop.registry.commandWindow(for: window).flatMap { windowTabCommands[$0]?() }
  }
  func performTabShortcut(_ key: String?, modifiers: NSEvent.ModifierFlags) -> Bool {
    guard modifiers.intersection([.command, .shift, .control, .option, .function]) == .command,
      key == "t" || key == "w", let actions = keyWindowTabCommands
    else { return false }
    if key == "w" { return actions.handleCloseTab() }
    actions.newTab()
    return true
  }
  init(
    desktop: DesktopController, defaults: UserDefaults = .standard,
    browserDirectory: URL = BrowserEnvironment.standardDirectory,
    // coverage:off rewrites the user's own drafts file; VM flow backlog: a draft survives quitting
    flushDrafts: @escaping () -> Void = { ComposerDraftArchive.shared?.flush() },
    // coverage:on
    notificationPermission: (any NotificationAuthorizing)? = nil,
    launchArguments: [String] = ProcessInfo.processInfo.arguments,
    makeDemoSession: @escaping @MainActor () throws -> ServerSession = ServerSession.demo,
    applicationSupportTabs: @MainActor (_ isDemo: Bool) throws -> TabPersistence = AppServices
      .standardTabs
  ) {
    let demo = launchArguments.contains("-OmnigentDemo")
    let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ai.omnigent.mac", category: "app")
    (isDemo, asksForNotifications, self.makeDemoSession, logger) = (
      demo, !launchArguments.contains(Self.noNotificationPromptArgument), makeDemoSession, log
    )
    (self.desktop, self.flushDrafts, self.defaults) = (desktop, flushDrafts, defaults)
    self.notificationPermission = notificationPermission ?? desktop.notifications
    recentServers = RecentServers(defaults: defaults)
    browserProvider = AppEdition.makeBrowserProvider(browserDirectory: browserDirectory)
    browserPreferences = BrowserPreferences(defaults: defaults, provider: browserProvider)
    theme = ThemePreferences(defaults: defaults)
    agentBrowser = AgentBrowserPerformer.forEdition(provider: browserProvider)
    browser = BrowserEnvironment(
      directory: browserDirectory, provider: browserProvider, preferences: browserPreferences,
      defaults: defaults, extensions: AppEdition.extensionStore(browserDirectory: browserDirectory))
    floatingNewAgent = FloatingNewAgentHost(desktop: desktop, theme: theme, browser: browser)
    browserTabs = BrowserTabHost(
      environment: browser, agent: agentBrowser?.agentController, logger: log)
    if let dir = defaults.string(forKey: Self.tabsDirectoryKey) {
      tabPersistence = TabPersistence(directory: URL(filePath: dir))
    } else {
      do { tabPersistence = try applicationSupportTabs(demo) } catch {
        log.error("Tabs will not be saved: \(error.localizedDescription, privacy: .public)")
        tabPersistence = nil
      }
    }
    desktop.registry.windowDidAttach = { [weak self] id in
      guard let self else { return }
      workspace(for: id).attached = true
      restoreTabs(in: id)
    }
    desktop.registry.windowDidClose = { [weak self] in self?.windowClosed($0) }
  }
  static func standardTabs(isDemo: Bool) throws -> TabPersistence {
    try TabPersistence.applicationSupport(
      bundleID: Bundle.main.bundleIdentifier ?? "ai.omnigent.mac", isDemo: isDemo)
  }
  func willTerminate() {
    isTerminating = true
    if !isDemo { recentServers.rememberLastWindow(in: desktop.registry) }
    tabPersistence?.flush()
    flushDrafts()
  }
  func workspace(for instance: UUID) -> ServerWindowWorkspace {
    if let owned = windowWorkspaces[instance] { return owned }
    let owned = ServerWindowWorkspace(defaults: defaults)
    windowWorkspaces[instance] = owned
    return owned
  }
  func restoreTabs(in id: UUID) {
    let owner = workspace(for: id)
    guard owner.attached, let session = owner.session else { return }
    owner.tabRestoration.start(
      session: session, context: tabContext(for: id, settings: owner.settings))
  }
  func tabContext(for window: UUID, settings: SettingsNavigator) -> TabWindowContext {
    TabWindowContext(
      window: window, persistence: tabPersistence, browser: browserTabs,
      reportCommands: { [weak self] commands in
        let active: (@MainActor () -> TabCommandActions?)? =
          if let commands { { settings.isPresented ? nil : commands } } else { nil }
        self?.windowTabCommands[window] = active
      })
  }
  func windowClosed(_ window: UUID) {
    windowTabCommands[window] = nil
    windowWorkspaces[window]?.tabRestoration.stop()
    guard !isTerminating else { return }
    windowWorkspaces[window] = nil
    tabPersistence?.windowClosed(window)
    browserTabs.windowClosed(window)
  }
  func bind() {
    let log = logger
    desktop.onIssue = { issue in
      let message = String(describing: issue)
      switch issue {
      case .consentDeclined, .awaitingWindowOpener, .acknowledgmentDeclined:
        log.notice("Desktop: \(message, privacy: .public)")
      default: log.error("Desktop: \(message, privacy: .public)")
      }
    }
    desktop.router.knownServers = { [weak self] in self?.knownServers() ?? [] }
    desktop.router.rememberServer = { [weak self] in self?.recentServers.record($0) }
    DesktopSupervision.install(on: desktop)
    if let reason = keychain.fallbackReason { log.notice("\(reason, privacy: .public)") }
    for error in theme.readErrors { log.error("\(error.description, privacy: .public)") }
    for entry in recentServers.rejectedEntries {
      log.error("Ignored a stored recent server that is not a URL: \(entry, privacy: .public)")
    }
    let engines = browserProvider.offeredEngines.map(\.rawValue).joined(separator: ", ")
    log.notice(
      "Omnigent \(AppEdition.current.displayName, privacy: .public) edition; browser engines: \(engines, privacy: .public); default \(self.browserPreferences.engine.rawValue, privacy: .public)"
    )
  }
  func knownServers() -> [URL] {
    [desktop.preferences.defaultServerURL].compactMap(\.self) + recentServers.urls
      + organizationServers()
  }
  private func managedServersSnapshot() -> ManagedPreferencesSnapshot? {
    do { return try desktop.managedPreferences.servers() } catch {
      logger.error("Organization servers ignored: \(error.localizedSummary, privacy: .public)")
      return nil
    }
  }
  func organizationServers() -> [URL] { managedServersSnapshot()?.servers.map(\.url) ?? [] }
  func pairingServers() -> [String] {
    var seen: Set<String> = []
    return (SupervisionConnections.shared.serverURLs + recentServers.urls.map(\.absoluteString))
      .filter { seen.insert($0).inserted }
  }
  func serverDirectory() -> ServerDirectory {
    let snapshot = managedServersSnapshot()
    return ServerDirectory(
      managed: snapshot?.servers.map {
        ManagedServerEntry(
          url: $0.url.absoluteString, name: $0.name, origin: $0.origin.serialized,
          authority: $0.origin.authority, displayName: $0.displayName)
      } ?? [], serversAreForced: snapshot?.serversAreForced ?? false,
      recentServers: recentServers.urls.map(\.absoluteString))
  }
  func makeServerSession() -> ServerSession {
    if isDemo {
      do { return try makeDemoSession() } catch {
        logger.error("The demo server did not load: \(String(describing: error), privacy: .public)")
      }
    }
    let session = ServerSession.live(keychain: keychain)
    session.connection.browserActions?.performer = agentBrowser
    if agentBrowser != nil {
      if let core = session.connection.core { observeBrowserRelaySetting(core) }
      session.connection.browserActions?.advancedToolsEnabled = { [settings = browser.settings] in
        settings.advancedAgentTools
      }
      let provider = browserProvider
      session.connection.browserActions?.devToolsPerformer = BrowserDevToolsPerformer(
        tabs: browserTabs, settings: browser.settings, connection: session.connection,
        gate: { () throws(BrowserError) in try AppEdition.agentDevToolsGate(provider) })
    }
    return session
  }
  private func observeBrowserRelaySetting(_ core: ClientCore) {
    withObservationTracking {
      core.setNativeBrowserRelay(advanced: browser.settings.advancedAgentTools)
    } onChange: { [weak self, weak core] in
      Task { @MainActor in if let self, let core { self.observeBrowserRelaySetting(core) } }
    }
  }
  func openSession(on server: URL, session: String) {
    desktop.router.open(.conversation(sessionID: session), onServer: server)
  }
  func openSessionInNewWindow(on server: URL, session: String) {
    desktop.router.openInNewWindow(.conversation(sessionID: session), onServer: server)
  }
  func didConnect(to serverURL: URL) async {
    recentServers.record(serverURL)
    guard asksForNotifications, !notificationAuthorizationRequested,
      DesktopNotificationCenter.isAvailable
    else { return }
    notificationAuthorizationRequested = true
    do {
      try await notificationPermission.refreshAuthorization()
      guard notificationPermission.authorization == .notDetermined else { return }
      let granted = try await notificationPermission.requestAuthorization()
      logger.notice("Notification permission \(granted ? "granted" : "declined", privacy: .public)")
    } catch { desktop.onIssue(.notificationFailed(error)) }
  }
}

@Observable final class RecentServers {
  static let defaultsKey = "omnigent.recentServers"
  private static let leftAtChooserKey = "omnigent.leftAtServerChooser"
  static let limit = 10
  private(set) var urls: [URL] = []
  private(set) var rejectedEntries: [String] = []
  @ObservationIgnored private let defaults: UserDefaults
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    for entry in defaults.stringArray(forKey: Self.defaultsKey) ?? [] {
      if let url = URL(string: entry), url.scheme != nil {
        urls.append(url)
      } else {
        rejectedEntries.append(entry)
      }
    }
  }
  func record(_ url: URL) {
    urls = Array(([url] + urls.filter { $0 != url }).prefix(Self.limit))
    save()
  }
  func forget(_ url: URL) {
    urls.removeAll { $0 == url }
    save()
  }
  func rememberLastWindow(in registry: ServerWindowRegistry) {
    let last =
      registry.entries.first { $0.id.instance == registry.keyWindow } ?? registry.entries.last
    defaults.set(last?.id.serverURL == nil, forKey: Self.leftAtChooserKey)
  }
  func savedWorkspace(in tabs: TabPersistence?) -> ServerWindowID? {
    guard !defaults.bool(forKey: Self.leftAtChooserKey), let server = urls.first,
      server.query == nil, server.fragment == nil,
      let instance = tabs?.savedWorkspace(for: server, defaults: defaults)
    else { return nil }
    let id = ServerWindowID(instance: instance, serverURL: server)
    return (try? id.origin) == nil ? nil : id
  }
  private func save() { defaults.set(urls.map(\.absoluteString), forKey: Self.defaultsKey) }
}

@MainActor final class FloatingNewAgentHost {
  private let (desktop, browser, theme, panel):
    (
      DesktopController, BrowserEnvironment, ThemePreferences, FloatingPanelController
    )
  private var (supporting, focusOrder, settings):
    (
      [UUID: ConnectionStore], [UUID], [UUID: SettingsNavigator]
    ) = ([:], [], [:])
  private weak var shown: ConnectionStore?
  init(desktop: DesktopController, theme: ThemePreferences, browser: BrowserEnvironment) {
    (self.desktop, self.browser, self.theme, panel) = (
      desktop, browser, theme, FloatingPanelController()
    )
    desktop.floatingPanelShortcut.onPress = { [weak self] in self?.show() }
  }
  func announce(window: UUID, connection: ConnectionStore?, settings: SettingsNavigator? = nil) {
    (supporting[window], self.settings[window]) = (connection, connection == nil ? nil : settings)
    if connection == nil { focusOrder.removeAll { $0 == window } }
    desktop.floatingPanelShortcut.isAvailable = !supporting.isEmpty
    if let shown, !supporting.values.contains(where: { $0 === shown }) {
      panel.hide()
      self.shown = nil
      panel.replaceContent(NSView())
    }
  }
  func focused(_ window: UUID) {
    guard supporting[window] != nil else { return }
    focusOrder.removeAll { $0 == window }
    focusOrder.append(window)
  }
  func closed(_ window: UUID) { announce(window: window, connection: nil) }
  private var targetWindow: UUID? {
    focusOrder.reversed().first { supporting[$0] != nil } ?? supporting.keys.first
  }
  func show() {
    guard let connection = targetWindow.flatMap({ supporting[$0] }) else { return }
    if shown !== connection {
      let pane = content(connection)
      panel.replaceContent(pane)
      panel.show { pane }
    } else {
      panel.show { content(connection) }
    }
    shown = connection
  }
  private func content(_ connection: ConnectionStore) -> NSView {
    let composer = FloatingNewAgentView(
      connection: connection,
      claimsEscape: { [weak self] in self?.panel.contentClaimsEscape = $0 },
      opened: { [weak self, weak connection] sessionID in
        guard let self, let connection else { return }
        if let url = connection.supervisedServerURL.flatMap(URL.init(string:)) {
          desktop.router.openBehind(.conversation(sessionID: sessionID), onServer: url)
        } else {
          desktop.onIssue(
            .routingFailed("the panel's session \(sessionID) has no server to open on"))
        }
        panel.hide()
        panel.replaceContent(content(connection))
      })
    let pane = FloatingComposerPane(frame: .zero)
    var ctx = NativeViewContext(view: pane)
    ctx.useThisMachine = desktop.localServer.useThisMachine
    ctx.remoteHostLaunching(available: desktop.localServer.capability.isAvailable, browser: browser)
    ctx.openSettingsAt = OpenSettingsDestinationAction { [weak self] destination in
      guard let self else { return }
      guard let window = targetWindow, let nav = settings[window] else {
        desktop.router.showSettings()
        return
      }
      nav.open(destination)
      desktop.router.showSettings(in: window)
    }
    pane.show(composer, theme: theme, context: ctx)
    return pane
  }
}

private final class FloatingComposerPane: NativeSlot {
  private let appearanceSettings = NativeObservation()
  func show(_ composer: FloatingNewAgentView, theme: ThemePreferences, context: NativeViewContext) {
    appearanceSettings.observe { [weak self] in
      guard let self else { return }
      var values = context
      values.resolveAppearance(of: self)
      values.appearanceSettings(theme)
      values.apply(theme)
      if let content {
        composer.update(content, in: values)
      } else {
        content = composer.makeView(in: values)
      }
    }
  }
}

final class AgentBrowserPerformer: BrowserActionPerforming {
  private let controller: any AgentBrowserActing
  init(controller: any AgentBrowserActing) { self.controller = controller }
  var agentController: AgentBrowserController? { controller as? AgentBrowserController }
  static func forEdition(provider: DefaultBrowserEngineProvider) -> AgentBrowserPerformer? {
    #if OMNIGENT_CHROMIUM
      AgentBrowserPerformer(
        controller: AgentBrowserController(provider: provider, engine: .chromium))
    #else
      nil
    #endif
  }
  func perform(_ request: BrowserActionRequest) async throws -> Data {
    try await controller.perform(
      try AgentBrowserActionRequest(
        eventJSON: try request.eventJSON(), conversationID: request.sessionId)
    ).jsonData()
  }
}

final class BrowserDevToolsPerformer: BrowserActionPerforming {
  private static let logger = Logger(subsystem: "ai.omnigent.mac", category: "agent-devtools")
  private static let emptyReply = DevToolsReply(data: DevToolsEmpty())
  private let (tabs, settings, gate):
    (
      BrowserTabHost, BrowserSettings, () throws(BrowserError) -> (any BrowserAgentDevToolsGate)?
    )
  private weak var connection: ConnectionStore?
  init(
    tabs: BrowserTabHost, settings: BrowserSettings, connection: ConnectionStore?,
    gate: @escaping () throws(BrowserError) -> (any BrowserAgentDevToolsGate)?
  ) { (self.tabs, self.settings, self.connection, self.gate) = (tabs, settings, connection, gate) }
  func perform(_ request: BrowserActionRequest) async throws -> Data {
    let operation = String(request.action.dropFirst(BrowserActionStore.devToolsActionPrefix.count))
    guard
      let args = try JSONSerialization.jsonObject(with: Data(request.argsJson.utf8))
        as? [String: Any]
    else { throw BrowserError.agentActionFailed("The request's arguments are not an object.") }
    guard settings.agentDevTools else {
      do throws(BrowserError) { try gate()?.closeAgentDevToolsEndpoint() } catch {
        Self.logger.error(
          "The agent DevTools gate could not be closed: \(String(describing: error), privacy: .public)"
        )
      }
      return try Self.encode(
        DevToolsRefusal(
          "agent_browsing_off", "Agent browsing is turned off in this Mac's browser settings."))
    }
    let sessionID = request.sessionId
    let stop: @MainActor () -> Void = { [weak connection] in
      if let conv = connection?.conversation(sessionID) { Task { await conv.interrupt() } }
    }
    let reply: any Encodable
    do throws(BrowserError) {
      switch operation {
      case "attach":
        reply = try await withGate(sessionID) { _, end in
          DevToolsReply(data: DevToolsAttach(port: end.port, path: end.path))
        }
      case "tunnel":
        let ticket = args["ticket"] as? String ?? ""
        reply = try await withGate(sessionID) { core, end in
          do {
            try await BrowserDevToolsTunnel.open(
              server: try core.browserDevtoolsTunnelRequest(sessionId: sessionID, ticket: ticket),
              gate: end)
            return Self.emptyReply
          } catch {
            return DevToolsRefusal(
              "tunnel_failed",
              "This Mac could not open its browser tunnel: \(error.localizedDescription)")
          }
        }
      case "tabs.list":
        reply = DevToolsReply(
          data: DevToolsListing(tabs: await syncScope(sessionID, gate: try gate())))
      case "tabs.create":
        let tab = try await tabs.openDevToolsTab(
          sessionID: sessionID, url: (args["url"] as? String).flatMap(URL.init(string:)),
          stopTurn: stop)
        try gate()?.addAgentDevToolsTarget(tab.targetID, scope: sessionID)
        reply = DevToolsReply(data: tab)
      case "tabs.close":
        try tabs.closeDevToolsTab(sessionID: sessionID, targetID: Self.target(args))
        reply = Self.emptyReply
      case "tabs.agent_state":
        try tabs.setDevToolsAgentState(
          sessionID: sessionID, targetID: Self.target(args),
          state: args["state"] as? String ?? "", stopTurn: stop)
        reply = Self.emptyReply
      default: reply = DevToolsRefusal("unknown_op", "This app does not know \(operation).")
      }
    } catch { reply = DevToolsRefusal("browser_error", String(describing: error)) }
    return try Self.encode(reply)
  }
  private func syncScope(_ sessionID: String, gate: (any BrowserAgentDevToolsGate)?) async
    -> [BrowserDevToolsTab]
  {
    let listing = await tabs.devToolsTabs(sessionID: sessionID)
    gate?.setAgentDevToolsScope(sessionID, targets: Set(listing.map(\.targetID)))
    return listing
  }
  private func withGate(
    _ sessionID: String, _ run: (ClientCore, BrowserAgentDevToolsEndpoint) async -> any Encodable
  ) async throws(BrowserError) -> any Encodable {
    guard let core = connection?.core else {
      return DevToolsRefusal("not_connected", "The app has no server connection.")
    }
    do {
      guard try await core.panelFeatures().agentBrowserDevtools else {
        return DevToolsRefusal("feature_off", "The server does not offer agent browsing.")
      }
    } catch {
      return DevToolsRefusal(
        "server_error",
        "The app could not read the server's features: \(error.localizedDescription)")
    }
    guard let gate = try gate() else {
      return DevToolsRefusal("endpoint_unavailable", "This Mac's browser has no agent DevTools.")
    }
    _ = await syncScope(sessionID, gate: gate)
    return await run(core, try await gate.agentDevToolsEndpoint(scope: sessionID))
  }
  private static func target(_ args: [String: Any]) throws(BrowserError) -> String {
    guard let target = args["target_id"] as? String, !target.isEmpty else {
      throw .agentActionFailed("The request names no target_id.")
    }
    return target
  }
  private static func encode(_ value: some Encodable) throws -> Data {
    try JSONEncoder().encode(value)
  }
}

private struct DevToolsReply<Payload: Encodable>: Encodable {
  var ok = true
  let data: Payload
}
private struct DevToolsRefusal: Encodable {
  var ok = false
  let error: String
  let message: String
  init(_ error: String, _ message: String) { (self.error, self.message) = (error, message) }
}
private struct DevToolsListing: Encodable { let tabs: [BrowserDevToolsTab] }
private struct DevToolsAttach: Encodable {
  let port: Int
  let path: String
}
private struct DevToolsEmpty: Encodable {}

nonisolated final class BrowserDevToolsTunnel: Sendable {
  private static let logger = Logger(subsystem: "ai.omnigent.mac", category: "agent-devtools")
  static let maximumMessageSize = 64 * 1024 * 1024
  static let openTimeout = Duration.seconds(15)
  private let (session, server, gate):
    (
      URLSession, URLSessionWebSocketTask, URLSessionWebSocketTask
    )
  private init(
    session: URLSession, server: URLSessionWebSocketTask, gate: URLSessionWebSocketTask
  ) { (self.session, self.server, self.gate) = (session, server, gate) }
  static func open(server request: HttpRequest, gate endpoint: BrowserAgentDevToolsEndpoint)
    async throws
  {
    guard let serverURL = URL(string: request.url),
      let gateURL = URL(string: "ws://127.0.0.1:\(endpoint.port)\(endpoint.path)")
    else { throw BrowserError.agentActionFailed("The tunnel's addresses are not URLs.") }
    var serverRequest = URLRequest(url: serverURL)
    serverRequest.httpShouldHandleCookies = false
    for header in request.headers {
      serverRequest.addValue(header.value, forHTTPHeaderField: header.name)
    }
    let (config, unlimited) = (URLSessionConfiguration.ephemeral, TimeInterval(60 * 60 * 24 * 365))
    (config.httpCookieStorage, config.urlCache) = (nil, nil)
    (config.timeoutIntervalForRequest, config.timeoutIntervalForResource) = (unlimited, unlimited)
    let session = URLSession(configuration: config)
    let tunnel = BrowserDevToolsTunnel(
      session: session, server: session.webSocketTask(with: serverRequest),
      gate: session.webSocketTask(with: gateURL))
    do {
      try await tunnel.openEnd(tunnel.gate)
      try await tunnel.openEnd(tunnel.server)
    } catch {
      tunnel.close()
      throw error
    }
    logger.info("An agent on another machine reaches this Mac's browser through the server.")
    Task { await tunnel.pump(from: tunnel.server, to: tunnel.gate, direction: "runner to browser") }
    Task { await tunnel.pump(from: tunnel.gate, to: tunnel.server, direction: "browser to runner") }
  }
  private func openEnd(_ task: URLSessionWebSocketTask) async throws {
    task.maximumMessageSize = Self.maximumMessageSize
    task.resume()
    let timeout = Task {
      try await Task.sleep(for: Self.openTimeout)
      task.cancel(with: .goingAway, reason: nil)
    }
    defer { timeout.cancel() }
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
      task.sendPing { if let error = $0 { cont.resume(throwing: error) } else { cont.resume() } }
    }
  }
  private func pump(
    from source: URLSessionWebSocketTask, to sink: URLSessionWebSocketTask, direction: String
  ) async {
    do { while true { try await sink.send(try await source.receive()) } } catch {
      Self.logger.info(
        "Agent browser tunnel ended (\(direction, privacy: .public)): \(error.localizedDescription, privacy: .public)"
      )
    }
    close()
  }
  private func close() {
    server.cancel(with: .normalClosure, reason: nil)
    gate.cancel(with: .normalClosure, reason: nil)
    session.finishTasksAndInvalidate()
  }
}
