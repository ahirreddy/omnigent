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
import OmnigentServices
import OmnigentStores
import OmnigentUIComponents

protocol NotificationAuthorizing: AnyObject {
  var authorization: DesktopNotificationCenter.Authorization { get }
  func refreshAuthorization() async throws(DesktopNotificationError)
  @discardableResult func requestAuthorization() async throws(DesktopNotificationError) -> Bool
}

extension DesktopNotificationCenter: NotificationAuthorizing {}

@Observable
final class AppServices {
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
  let keychain: KeychainModeSelection.Choice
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
    isDemo = demo
    asksForNotifications = !launchArguments.contains(Self.noNotificationPromptArgument)
    self.makeDemoSession = makeDemoSession
    (self.desktop, self.flushDrafts, self.defaults) = (desktop, flushDrafts, defaults)
    self.notificationPermission = notificationPermission ?? desktop.notifications
    let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ai.omnigent.mac", category: "app")
    logger = log
    recentServers = RecentServers(defaults: defaults)
    browserProvider = AppEdition.makeBrowserProvider(browserDirectory: browserDirectory)
    browserPreferences = BrowserPreferences(defaults: defaults, provider: browserProvider)
    theme = ThemePreferences(defaults: defaults)
    keychain = KeychainModeSelection.current()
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
    observeWorkspaceLifetime()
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
  func tabContext(for window: UUID, settings: SettingsNavigator) -> TabWindowContext {
    TabWindowContext(
      window: window, persistence: tabPersistence, browser: browserTabs,
      reportCommands: { [weak self] commands in
        if let commands {
          self?.windowTabCommands[window] = { settings.isPresented ? nil : commands }
        } else {
          self?.windowTabCommands[window] = nil
        }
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
    let logger = logger
    desktop.onIssue = { issue in
      let message = String(describing: issue)
      switch issue {
      case .consentDeclined, .awaitingWindowOpener, .acknowledgmentDeclined:
        logger.notice("Desktop: \(message, privacy: .public)")
      case .deepLinkRejected, .acknowledgmentFailed, .invalidServerURL, .routingFailed,
        .notificationFailed, .unrecognizedNotificationPayload, .localServer, .supervision,
        .systemShortcut:
        logger.error("Desktop: \(message, privacy: .public)")
      }
    }
    desktop.router.knownServers = { [weak self] in self?.knownServers() ?? [] }
    desktop.router.rememberServer = { [weak self] in self?.recentServers.record($0) }
    DesktopSupervision.install(on: desktop)
    if let reason = keychain.fallbackReason { logger.notice("\(reason, privacy: .public)") }
    for error in theme.readErrors { logger.error("\(error.description, privacy: .public)") }
    for entry in recentServers.rejectedEntries {
      logger.error("Ignored a stored recent server that is not a URL: \(entry, privacy: .public)")
    }
    let engines = browserProvider.offeredEngines.map(\.rawValue).joined(separator: ", ")
    logger.notice(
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
    let managed =
      snapshot?.servers.map {
        ManagedServerEntry(
          url: $0.url.absoluteString, name: $0.name, origin: $0.origin.serialized,
          authority: $0.origin.authority, displayName: $0.displayName)
      } ?? []
    return ServerDirectory(
      managed: managed, serversAreForced: snapshot?.serversAreForced ?? false,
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
