import AppKit
import OSLog
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentBrowser
import OmnigentDesktop
import OmnigentPlatform
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if OMNIGENT_CHROMIUM
  import OmnigentDesktopUpdate
#endif

@main
enum OmnigentMacApp {
  static let helpURL = URL(string: "https://github.com/omnigent-ai/omnigent")
  static func main() {
    let (application, delegate) = (NSApplication.shared, OmnigentMacAppDelegate())
    application.delegate = delegate
    application.setActivationPolicy(OmnigentMacAppDelegate.isTestHost ? .prohibited : .regular)
    withExtendedLifetime(delegate) { application.run() }
  }
  static func newWindowServerURL(demo: URL?, linked: URL?, preferred: URL?) -> URL? {
    demo ?? linked ?? preferred
  }
  static func newWindowServerURL(demo: URL?, desktop: DesktopController) -> URL? {
    newWindowServerURL(
      demo: demo, linked: desktop.router.requestedServerURL,
      preferred: desktop.preferences.defaultServerURL)
  }
  static func newWindowServerURL(desktop: DesktopController) -> () -> URL? {
    { newWindowServerURL(demo: OmnigentMacAppDelegate.demoServerURL, desktop: desktop) }
  }
  static func showSettings(desktop: DesktopController, toggling: Bool) -> () -> Void {
    { desktop.router.showSettings(toggling: toggling) }
  }
  static func initialWorkspace(demo: URL?, services: AppServices, coldLaunch: Bool)
    -> ServerWindowID
  {
    let server = newWindowServerURL(demo: demo, desktop: services.desktop)
    if server == nil, coldLaunch,
      let saved = services.recentServers.savedWorkspace(in: services.tabPersistence)
    {
      return saved
    }
    return .newWindow(serverURL: server)
  }
  static func windowRoot(_ id: NativeValue<ServerWindowID>, delegate: OmnigentMacAppDelegate)
    -> ServerWindowRoot
  {
    #if OMNIGENT_CHROMIUM
      ServerWindowRoot(id: id, services: delegate.services, updater: delegate.updater)
    #else
      ServerWindowRoot(id: id, services: delegate.services)
    #endif
  }
}

final class OmnigentMacAppDelegate: OmnigentDesktopAppDelegate {
  static let isDemo = ProcessInfo.processInfo.arguments.contains("-OmnigentDemo")
  static let demoServerURL = isDemo ? URL(string: ServerSession.demoServerURL) : nil
  static let isTestHost = TestHost.isHosting(
    environment: ProcessInfo.processInfo.environment,
    hasXCTest: NSClassFromString("XCTestCase") != nil)

  let testHostIsolation: TestHost.Isolation?
  private var tabKeyMonitor: Any?
  private enum WorkspaceRequest { case launch, reopen }
  private var pendingInitialWorkspace: WorkspaceRequest?
  private var primaryWindows: [UUID: PrimaryWorkspaceWindowController] = [:]
  private var statusItem: OmnigentStatusItem?
  private(set) lazy var services =
    testHostIsolation?.makeServices(desktop: desktop) ?? AppServices(desktop: desktop)
  private var openPrimary: (ServerWindowID) -> Void {
    { [weak self] in self?.openPrimaryWindow($0) }
  }
  #if OMNIGENT_CHROMIUM
    private(set) lazy var updater = SparkleUpdater(reportIssue: updaterIssueReporter)
    var updaterIssueReporter: SparkleUpdaterIssueReporter {
      { [weak self] in self?.reportUpdater($0) }
    }
  #endif

  init() {
    let isolation = Self.isolationForLaunch(isTestHost: Self.isTestHost)
    testHostIsolation = isolation
    super.init(desktop: Self.makeDesktop(isolation: isolation))
    if isolation == nil {
      desktop.registry.frameAutosaveName = ServerWindowMetrics.frameAutosaveName
    }
  }
  func openPrimaryWindow(_ id: ServerWindowID) {
    let owner = primaryWorkspace(id)
    owner.showWindow(nil)
    owner.window?.makeKeyAndOrderFront(nil)
  }
  func primaryWorkspace(_ id: ServerWindowID, restoredState: NSCoder? = nil)
    -> PrimaryWorkspaceWindowController
  {
    if let owner = primaryWindows[id.instance] { return owner }
    if let restoredState {
      PrimaryWorkspaceWindowController.restorePreferences(
        services.workspace(for: id.instance), from: restoredState)
    }
    let owner = PrimaryWorkspaceWindowController(
      id: id, registry: desktop.registry, restoring: restoredState != nil
    ) { OmnigentMacApp.windowRoot($0, delegate: self) }
    primaryWindows[id.instance] = owner
    owner.didClose = { [weak self] in self?.primaryWindows[id.instance] = nil }
    return owner
  }
  static func isolationForLaunch(isTestHost: Bool) -> TestHost.Isolation? {
    guard isTestHost else { return nil }
    do {
      let isolation = try TestHost.Isolation.forHostProcess()
      try isolation.replaceStandardDefaults()
      try TestHostNotifications.install()
      return isolation
      // coverage:off ends the process hosting the tests; TestHostTests pin each thrown failure
    } catch {
      fatalError(error.description)
    }
  }
  // coverage:on
  static func makeDesktop(isolation: TestHost.Isolation?) -> DesktopController {
    isolation?.makeDesktop()
      ?? DesktopController(localServerCapability: AppEdition.current.localServerCapability)
  }
  static func ignoresSavedWindows(isTestHost: Bool, isDemo: Bool) -> Bool { isTestHost || isDemo }
  static func opensWorkspaceOnLaunch(_ notification: Notification, isTestHost: Bool) -> Bool {
    !isTestHost && notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == true
  }
  var checkForUpdates: (() -> Void)? {
    #if OMNIGENT_CHROMIUM
      // coverage:off Sparkle's real check and window; on the VM flow backlog (Check for Updates)
      { [weak self] in self?.updater.checkForUpdates() }
    // coverage:on
    #else
      nil
    #endif
  }
  override func applicationWillFinishLaunching(_ notification: Notification) {
    if Self.isTestHost { NSApp.setActivationPolicy(.prohibited) }
    if Self.ignoresSavedWindows(isTestHost: Self.isTestHost, isDemo: Self.isDemo) {
      UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }
    // Windows carry their own tab strip; native window tabbing also throws across full-screen spaces.
    NSWindow.allowsAutomaticWindowTabbing = false
    #if DEBUG
      if !UserDefaults.standard.bool(forKey: "OmnigentNoTextUndoGuard") { TextUndoGuard.install() }
    #else
      TextUndoGuard.install()
    #endif
    Self.install(Self.appKitGuards, logger: services.logger)
    PrimaryWorkspaceWindowController.restorationDelegate = self
    desktop.router.requestWindow = { [weak self] in
      if !Self.isTestHost { self?.openInitialWorkspaceIfNeeded() }
    }
    desktop.router.beginRestoringWindows(openWith: openPrimary)
    NotificationCenter.default.addObserver(
      self, selector: #selector(workspaceWindowsRestored),
      name: NSApplication.didFinishRestoringWindowsNotification, object: NSApp)
    services.bind()
    DesktopMenuCommands(
      actions: DesktopCommandActions(
        defaultServerURL: OmnigentMacApp.newWindowServerURL(desktop: desktop),
        openServerWindow: openPrimary, helpURL: OmnigentMacApp.helpURL,
        checkForUpdates: checkForUpdates,
        showSettings: OmnigentMacApp.showSettings(desktop: desktop, toggling: true),
        localServer: desktop.localServer, showServerLogs: desktop.showServerLogs)
    ).install(services: services)
    if !Self.isTestHost, tabKeyMonitor == nil {
      tabKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let window = NSApp.keyWindow, event.window === window,
          window.sheetParent == nil, window.attachedSheet == nil,
          self?.services.performTabShortcut(
            event.charactersIgnoringModifiers?.lowercased(), modifiers: event.modifierFlags) == true
        else { return event }
        return nil
      }
    }
    takeNotificationTaps(notification, isTestHost: Self.isTestHost)
  }
  func takeNotificationTaps(_ notification: Notification, isTestHost: Bool) {
    TestHost.LaunchWork.takeNotificationTaps(isTestHost: isTestHost) {
      super.applicationWillFinishLaunching(notification)
    }
  }
  private func finishTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    services.willTerminate()
    return super.applicationShouldTerminate(sender)
  }
  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply
  {
    askAboutUnsavedEdits(
      sender, quit: Self.isTestHost ? nil : UnsavedEditsQuit(), paths: UnsavedFileEdits.paths
    ) {
      self.finishTerminate(sender)
    }
  }
  override func applicationDidFinishLaunching(_ notification: Notification) {
    finishLaunching(notification, isTestHost: Self.isTestHost, startUpdates: startUpdates)
    if !Self.isTestHost, statusItem == nil {
      statusItem = OmnigentStatusItem(
        desktop: desktop, sessions: services.menuBar, openWorkspace: openPrimary,
        showSettings: OmnigentMacApp.showSettings(desktop: desktop, toggling: false))
    }
    if Self.opensWorkspaceOnLaunch(notification, isTestHost: Self.isTestHost) {
      openInitialWorkspaceIfNeeded(.launch)
    }
  }
  @objc private func workspaceWindowsRestored(_ notification: Notification) {
    desktop.router.finishRestoringWindows()
    if let pending = pendingInitialWorkspace {
      pendingInitialWorkspace = nil
      openInitialWorkspaceIfNeeded(pending)
    }
  }
  override func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows flag: Bool
  ) -> Bool {
    guard !Self.isTestHost, openInitialWorkspaceIfNeeded() else {
      return super.applicationShouldHandleReopen(sender, hasVisibleWindows: flag)
    }
    return false
  }
  @discardableResult
  private func openInitialWorkspaceIfNeeded(_ request: WorkspaceRequest = .reopen) -> Bool {
    guard desktop.registry.workspaceToReopen(in: NSApp.orderedWindows) == nil else { return false }
    if desktop.router.isRestoringWindows {
      if pendingInitialWorkspace == nil || request == .launch { pendingInitialWorkspace = request }
      return true
    }
    openPrimaryWindow(
      OmnigentMacApp.initialWorkspace(
        demo: Self.demoServerURL, services: services, coldLaunch: request == .launch))
    return true
  }
  func finishLaunching(
    _ notification: Notification, isTestHost: Bool, startUpdates: @escaping () throws -> Void
  ) {
    TestHost.LaunchWork(
      startLocalServer: { super.applicationDidFinishLaunching(notification) },
      startChaos: startDiagnostics, startUpdater: { [self] in startUpdater(startUpdates) }
    ).run(isTestHost: isTestHost, isDemo: Self.isDemo)
  }
  // coverage:off Sparkle's real scheduled checks; a real launch in the VM starts them
  private func startUpdates() throws {
    #if OMNIGENT_CHROMIUM
      try updater.start()
    #endif
  }
  // coverage:on
  private func startDiagnostics() {
    MainThreadWatch.shared.start()
    #if DEBUG
      let desktop = services.desktop
      let serverURL = { Self.demoServerURL ?? desktop.preferences.defaultServerURL }
      if !ChaosScript.startIfRequested(router: desktop.router, serverURL: serverURL) {
        ChaosDriver.startIfRequested(router: desktop.router, serverURL: serverURL)
      }
    #endif
  }
  private func startUpdater(_ startUpdates: () throws -> Void) {
    do { try startUpdates() } catch {
      services.logger.notice("Automatic updates are off for this run.")
    }
  }
  #if OMNIGENT_CHROMIUM
    func reportUpdater(_ issue: SparkleUpdaterIssue) {
      let message: String
      switch issue {
      case .startFailed(let error):
        message = "Automatic updates could not start: \(error.localizedDescription)"
        services.updaterIssue = message
      case .updateAborted(let error):
        message = "The update stopped: \(error.localizedDescription)"
      }
      services.logger.error("\(message, privacy: .public)")
    }
  #endif
}
