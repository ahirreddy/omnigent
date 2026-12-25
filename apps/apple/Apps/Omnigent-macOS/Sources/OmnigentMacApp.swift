import AppKit
import OSLog
import Observation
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
    let (app, delegate) = (NSApplication.shared, OmnigentMacAppDelegate())
    app.delegate = delegate
    app.setActivationPolicy(OmnigentMacAppDelegate.isTestHost ? .prohibited : .regular)
    withExtendedLifetime(delegate) { app.run() }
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
}

final class OmnigentMacAppDelegate: OmnigentDesktopAppDelegate {
  static let isDemo = ProcessInfo.processInfo.arguments.contains("-OmnigentDemo")
  static let demoServerURL = isDemo ? URL(string: ServerSession.demoServerURL) : nil
  static let isTestHost = TestHost.isHosting(
    environment: ProcessInfo.processInfo.environment,
    hasXCTest: NSClassFromString("XCTestCase") != nil)
  let testHostIsolation: TestHost.Isolation?
  private enum WorkspaceRequest {
    case launch
    case reopen
  }
  private var (tabKeyMonitor, pendingInitialWorkspace, statusItem):
    (
      Any?, WorkspaceRequest?, OmnigentStatusItem?
    ) = (nil, nil, nil)
  private var primaryWindows: [UUID: PrimaryWorkspaceWindowController] = [:]
  private(set) lazy var services =
    testHostIsolation?.makeServices(desktop: desktop) ?? AppServices(desktop: desktop)
  #if OMNIGENT_CHROMIUM
    private(set) lazy var updater = SparkleUpdater(reportIssue: updaterIssueReporter)
    var updaterIssueReporter: SparkleUpdaterIssueReporter {
      { [weak self] in self?.reportUpdater($0) }
    }
  #endif
  init() {
    let isolation: TestHost.Isolation?
    if Self.isTestHost {
      do {
        let host = try TestHost.Isolation.forHostProcess()
        try host.replaceStandardDefaults()
        try TestHostNotifications.install()
        isolation = host
        // coverage:off ends the process hosting the tests; TestHostTests pin each thrown failure
      } catch { fatalError(error.description) }
      // coverage:on
    } else {
      isolation = nil
    }
    testHostIsolation = isolation
    super.init(
      desktop: isolation?.makeDesktop()
        ?? DesktopController(localServerCapability: AppEdition.current.localServerCapability))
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
    ) {
      #if OMNIGENT_CHROMIUM
        ServerWindowRoot(id: $0, services: self.services, updater: self.updater)
      #else
        ServerWindowRoot(id: $0, services: self.services)
      #endif
    }
    primaryWindows[id.instance] = owner
    owner.didClose = { [weak self] in self?.primaryWindows[id.instance] = nil }
    return owner
  }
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
    if Self.isTestHost || Self.isDemo {
      UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }
    NSWindow.allowsAutomaticWindowTabbing = false
    #if DEBUG
      if !UserDefaults.standard.bool(forKey: "OmnigentNoTextUndoGuard") { TextUndoGuard.install() }
    #else
      TextUndoGuard.install()
    #endif
    Self.install(Self.appKitGuards, logger: services.logger)
    PrimaryWorkspaceWindowController.restorationDelegate = self
    let openPrimary: (ServerWindowID) -> Void = { [weak self] in self?.openPrimaryWindow($0) }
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
        guard let win = NSApp.keyWindow, event.window === win, win.sheetParent == nil,
          win.attachedSheet == nil,
          self?.services.performTabShortcut(
            event.charactersIgnoringModifiers?.lowercased(), modifiers: event.modifierFlags) == true
        else { return event }
        return nil
      }
    }
    if !Self.isTestHost { super.applicationWillFinishLaunching(notification) }
  }
  private func finishTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    services.willTerminate()
    return super.applicationShouldTerminate(sender)
  }
  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply
  {
    askAboutUnsavedEdits(
      sender, quit: Self.isTestHost ? nil : UnsavedEditsQuit(), paths: UnsavedFileEdits.paths
    ) { self.finishTerminate(sender) }
  }
  override func applicationDidFinishLaunching(_ notification: Notification) {
    finishLaunching(notification, isTestHost: Self.isTestHost) {
      // coverage:off Sparkle's real scheduled checks; a real launch in the VM starts them
      #if OMNIGENT_CHROMIUM
        try self.updater.start()
      #endif
      // coverage:on
    }
    if !Self.isTestHost, statusItem == nil {
      statusItem = OmnigentStatusItem(
        desktop: desktop, sessions: services.menuBar,
        openWorkspace: { [weak self] in self?.openPrimaryWindow($0) },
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
    !Self.isTestHost && openInitialWorkspaceIfNeeded()
      ? false : super.applicationShouldHandleReopen(sender, hasVisibleWindows: flag)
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
      startChaos: {
        MainThreadWatch.shared.start()
        #if DEBUG
          let serverURL = { [desktop = self.services.desktop] in
            Self.demoServerURL ?? desktop.preferences.defaultServerURL
          }
          if !ChaosScript.startIfRequested(router: self.services.desktop.router, serverURL: serverURL) {
            ChaosDriver.startIfRequested(router: self.services.desktop.router, serverURL: serverURL)
          }
        #endif
      },
      startUpdater: { [self] in
        do { try startUpdates() } catch {
          services.logger.notice("Automatic updates are off for this run.")
        }
      }
    ).run(isTestHost: isTestHost, isDemo: Self.isDemo)
  }
  #if OMNIGENT_CHROMIUM
    func reportUpdater(_ issue: SparkleUpdaterIssue) {
      let message: String
      switch issue {
      case .startFailed(let error):
        message = "Automatic updates could not start: \(error.localizedDescription)"
        services.updaterIssue = message
      case .updateAborted(let error): message = "The update stopped: \(error.localizedDescription)"
      }
      services.logger.error("\(message, privacy: .public)")
    }
  #endif
}

@MainActor
final class PrimaryWorkspaceWindowController: NSWindowController, NSWindowDelegate,
  MacWorkspaceCommandProvider, NSWindowRestoration
{
  static weak var restorationDelegate: OmnigentMacAppDelegate?
  private static let serverKey = "serverURL"
  private static let sidebarKey = "sidebarHidden"
  private static let styleKey = "transcriptStyle"
  private let (binding, workspace, edits):
    (
      WindowBinding, ServerWindowWorkspace, UnsavedEditsWindowGuard
    )
  private var lifetime: Task<Void, Never>?
  var didClose: (() -> Void)?
  var workspaceCommandValues: NativeViewContext? {
    (window?.contentViewController?.view as? ServerWorkspaceView)?.commandValues
  }
  init(
    id: ServerWindowID, registry: ServerWindowRegistry, restoring: Bool,
    root: (NativeValue<ServerWindowID>) -> ServerWindowRoot
  ) {
    let (binding, win) = (WindowBinding(id), ServerWindowScene.makeWindow(id))
    #if DEBUG
      ChaosDriver.observeToolbar(in: win)
    #endif
    (win.restorationClass, win.isRestorable) = (Self.self, true)
    registry.attach(win, to: id, restoringSharedFrame: !restoring)
    var content = root(NativeValue.constant(binding).id)
    content.owner = .appKit
    let space = content.workspace
    (self.binding, workspace, edits) = (
      binding, space, UnsavedEditsWindowGuard { [weak space] in space?.session }
    )
    registry.setSettingsPage(for: id.instance, ServerWindowRoot.windowPage(space.settings))
    let (host, view) = (NSViewController(), content.makeView())
    (host.view, win.contentViewController) = (view, host)
    win.setContentSize(ServerWindowMetrics.defaultSize)
    win.center()
    super.init(window: win)
    (win.delegate, binding.window) = (self, win)
    space.styleDidChange = { [weak win] in win?.invalidateRestorableState() }
    space.sidebarVisibility.didChange = space.styleDidChange
    lifetime = Task { [session = view.session, content] in await content.run(session) }
  }
  deinit { lifetime?.cancel() }
  @available(*, unavailable) required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool { edits.windowShouldClose(sender) }
  func windowWillClose(_ notification: Notification) {
    lifetime?.cancel()
    lifetime = nil
    didClose?()
  }
  func window(_ window: NSWindow, willEncodeRestorableState state: NSCoder) {
    if let url = binding.id.serverURL { state.encode(url.absoluteString, forKey: Self.serverKey) }
    state.encode(workspace.sidebarVisibility.isHidden, forKey: Self.sidebarKey)
    state.encode(workspace.transcriptStyle, forKey: Self.styleKey)
  }
  static func restoreWindow(
    withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder,
    completionHandler: @escaping (NSWindow?, (any Error)?) -> Void
  ) {
    let win = restoredID(identifier, state: state).flatMap {
      restorationDelegate?.primaryWorkspace($0, restoredState: state).window
    }
    completionHandler(win, nil)
  }
  static func restorePreferences(_ workspace: ServerWindowWorkspace, from state: NSCoder) {
    if state.containsValue(forKey: sidebarKey) {
      workspace.sidebarVisibility.restore(isHidden: state.decodeBool(forKey: sidebarKey))
    }
    if state.containsValue(forKey: styleKey),
      let style = state.decodePropertyList(forKey: styleKey) as? String
    {
      workspace.transcriptStyle = TranscriptStyle(rawValue: style)?.rawValue ?? ""
    }
  }
  static func restoredID(_ identifier: NSUserInterfaceItemIdentifier, state: NSCoder)
    -> ServerWindowID?
  {
    guard let instance = UUID(uuidString: identifier.rawValue) else { return nil }
    guard state.containsValue(forKey: serverKey) else {
      return ServerWindowID(instance: instance, serverURL: nil)
    }
    guard let raw = state.decodePropertyList(forKey: serverKey) as? String,
      let url = URL(string: raw)
    else { return nil }
    return ServerWindowID(instance: instance, serverURL: url)
  }
  @Observable fileprivate final class WindowBinding {
    var id: ServerWindowID { didSet { if oldValue != id { window?.invalidateRestorableState() } } }
    @ObservationIgnored weak var window: NSWindow?
    init(_ id: ServerWindowID) { self.id = id }
  }
}
