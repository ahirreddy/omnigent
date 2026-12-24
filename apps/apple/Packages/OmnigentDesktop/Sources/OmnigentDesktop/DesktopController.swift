public import AppKit
// Keep CloudKit imported so NSApplicationDelegate's CKShare.Metadata resolves without CoreData warnings.
import CloudKit
public import Foundation

/// The desktop shell services, wired together.
public final class DesktopController {
  /// User settings.
  public let preferences: DesktopPreferences
  /// Open windows.
  public let registry: ServerWindowRegistry
  /// Deep links and notification taps.
  public let router: DesktopRouter
  /// System notifications.
  public let notifications: DesktopNotificationCenter
  /// Organization-provided servers.
  public let managedPreferences: ManagedPreferences
  /// Settings > Local Server and the menu bar extra toggle.
  public let localServerPreferences: LocalServerPreferences
  /// Runs `omnigent server` and `omnigent host` on this Mac.
  public let localServer: LocalServerManager
  lazy var serverLogs = LocalServerLogsWindow(manager: localServer)
  /// The floating New Agent panel's system-wide shortcut (Settings › General).
  public let floatingPanelShortcut: FloatingPanelShortcut
  /// Asks whether to open a window on a local server the user just started.
  public var confirmOpenLocalServer: (LocalServerEndpoint) async -> Bool = {
    await LocalServerReadyAlert.confirm($0)
  }
  private let relay: IssueRelay

  /// Receives every `DesktopIssue`. Defaults to standard error; bind to the app's logger.
  public var onIssue: DesktopIssueReporter {
    get { relay.handler }
    set { relay.handler = newValue }
  }

  /// Creates and wires the services.
  public init(
    defaults: UserDefaults = .standard,
    managedDomains: [String] = ManagedPreferences.domains(for: .main),
    acknowledger: any DeepLinkAcknowledging = LoopbackDeepLinkAcknowledger(),
    localServerCapability: LocalServerCapability = .detect(),
    localServerDependencies: LocalServerManager.Dependencies = .live(
      developmentCheckout: LocalServerManager.sourceCheckout)
  ) {
    let relay = IssueRelay()
    let report: DesktopIssueReporter = { relay.handler($0) }
    let preferences = DesktopPreferences(defaults: defaults)
    let registry = ServerWindowRegistry(reportIssue: report)
    let router = DesktopRouter(registry: registry, acknowledger: acknowledger, reportIssue: report)
    let notifications = DesktopNotificationCenter(reportIssue: report)

    registry.onUnreadTotalChange = { DockAttention.setBadge($0) }
    notifications.contextProvider = {
      registry.notificationContext(appIsActive: NSApplication.shared.isActive)
    }
    notifications.preferencesProvider = { preferences.notificationPreferences }
    notifications.soundNameProvider = { preferences.soundName }
    notifications.onActivate = { router.open($0.route, onServer: $0.serverURL) }

    self.relay = relay

    self.preferences = preferences
    self.registry = registry
    self.router = router
    self.notifications = notifications
    managedPreferences = ManagedPreferences(domains: managedDomains)
    floatingPanelShortcut = FloatingPanelShortcut(defaults: defaults, reportIssue: report)
    localServerPreferences = LocalServerPreferences(defaults: defaults)
    localServer = LocalServerManager(
      capability: localServerCapability, preferences: localServerPreferences,
      dependencies: localServerDependencies)
    localServer.reportIssue = { report(.localServer($0)) }
    localServer.confirmHostMode = { await HostModeConfirmation.confirm(serverURL: $0) }
    localServer.onServerReady = { [weak self] endpoint, trigger in
      guard trigger == .user else { return }
      Task { await self?.offerWindow(on: endpoint) }
    }
  }

  func offerWindow(on endpoint: LocalServerEndpoint) async {
    let origin: ServerOrigin
    do { origin = try ServerOrigin(url: endpoint.url) } catch {
      relay.handler(.invalidServerURL(endpoint.url, error))
      return
    }
    guard !registry.activeOrigins.contains(origin), await confirmOpenLocalServer(endpoint) else {
      return
    }
    router.open(.home, onServer: endpoint.url)
  }

  /// Starts a monitor whose `triggers` stream yields on wake, unlock and session switch.
  public func makeReconnectMonitor() -> SystemWakeMonitor { SystemWakeMonitor() }
}

extension ManagedPreferences {
  /// Info.plist Boolean.
  nonisolated public static let ownDomainOnlyInfoKey = "OmnigentManagedPreferencesOwnDomainOnly"

  /// The app's own domain first (so Debug `.lab` builds can be tested locally).
  nonisolated public static func domains(
    forBundleIdentifier bundleIdentifier: String?, ownDomainOnly: Bool = false
  ) -> [String] {
    let own = [bundleIdentifier].compactMap(\.self)
    if ownDomainOnly { return own }
    var domains: [String] = []
    for domain in own + defaultDomains where !domains.contains(domain) { domains.append(domain) }
    return domains
  }

  /// Domains for an app bundle, honoring `ownDomainOnlyInfoKey`.
  nonisolated public static func domains(for bundle: Bundle) -> [String] {
    domains(
      forBundleIdentifier: bundle.bundleIdentifier,
      ownDomainOnly: bundle.object(forInfoDictionaryKey: ownDomainOnlyInfoKey) as? Bool ?? false)
  }
}

private final class IssueRelay {
  var handler: DesktopIssueReporter = StandardErrorIssueReporter.report
}

/// A problem the desktop shell handled without crashing but that the app should log or show.
nonisolated public enum DesktopIssue: Sendable {
  case deepLinkRejected(String, DeepLinkError)
  case acknowledgmentDeclined(OmnigentDeepLink)
  case acknowledgmentFailed(OmnigentDeepLink, DeepLinkAcknowledgmentError)
  case consentDeclined(ServerOrigin)
  case invalidServerURL(URL, ServerOriginError)
  case awaitingWindowOpener(pending: Int)
  case routingFailed(String)
  case notificationFailed(DesktopNotificationError)
  case unrecognizedNotificationPayload(identifier: String)
  case supervision(String)
  case localServer(LocalServerError)
  case systemShortcut(SystemHotKeyError)
}

/// Receives `DesktopIssue`s. The app binds this to its logger.
public typealias DesktopIssueReporter = @MainActor (DesktopIssue) -> Void

/// Writes issues to standard error. The default until the app installs its own reporter.
public enum StandardErrorIssueReporter {
  /// Writes one line describing `issue` to standard error.
  public static func report(_ issue: DesktopIssue) {
    FileHandle.standardError.write(Data("[OmnigentDesktop] \(issue)\n".utf8))
  }
}

/// The app delegate owns the `DesktopController`.
open class OmnigentDesktopAppDelegate: NSObject, NSApplicationDelegate {
  /// The shell services.
  public let desktop: DesktopController

  /// Creates the delegate with `desktop`.
  public init(desktop: DesktopController) {
    self.desktop = desktop
    super.init()
  }

  override public convenience init() { self.init(desktop: DesktopController()) }

  /// Installs the notification delegate so a notification that launched the app is delivered.
  open func applicationWillFinishLaunching(_ notification: Notification) {
    do { try desktop.notifications.installAsDelegate() } catch {
      desktop.onIssue(.notificationFailed(error))
    }
  }

  /// Lets the local server manager reuse a running server or start one.
  open func applicationDidFinishLaunching(_ notification: Notification) {
    let localServer = desktop.localServer
    Task { await localServer.launch() }
  }

  /// Restores an existing workspace on Dock reopen once every window has been minimized.
  open func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows flag: Bool
  ) -> Bool {
    let ordered = sender.orderedWindows
    // A minimized workspace can still count as a visible window in the reopen event.
    guard !flag || !ordered.contains(where: \.isVisible),
      let workspace = desktop.registry.workspaceToReopen(in: ordered), workspace.isMiniaturized
    else { return true }
    workspace.presentWithSheets()
    return false
  }

  /// Delays quitting until the server and host the app started have stopped.
  open func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let localServer = desktop.localServer
    guard localServer.hasProcessesToStopOnQuit else { return .terminateNow }
    Task {
      await localServer.stopOwnedProcesses()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  /// Routes opened `omnigent://` URLs.
  open func application(_ application: NSApplication, open urls: [URL]) {
    desktop.router.open(urls)
  }
}

/// Why connections should restart their fast reconnect schedule.
nonisolated public enum ReconnectTrigger: Hashable, Sendable {
  case systemWake
  case screenUnlock
  case sessionActivated
}

/// Turns system wake, screen unlock and session switches into an `AsyncStream`.
public final class SystemWakeMonitor {
  /// One notification that maps to a trigger.
  public struct Source: Sendable {
    /// The center that posts it.
    public var center: NotificationCenter
    /// The notification name.
    public var name: Notification.Name
    /// The trigger to emit.
    public var trigger: ReconnectTrigger

    /// Creates a source.
    public init(center: NotificationCenter, name: Notification.Name, trigger: ReconnectTrigger) {
      self.center = center
      self.name = name
      self.trigger = trigger
    }

    /// `NSWorkspace` wake and session notifications and the distributed screen-unlock notification.
    public static var system: [Self] {
      let workspace = NSWorkspace.shared.notificationCenter
      return [
        Self(center: workspace, name: NSWorkspace.didWakeNotification, trigger: .systemWake),
        Self(
          center: workspace, name: NSWorkspace.sessionDidBecomeActiveNotification,
          trigger: .sessionActivated),
        Self(
          center: DistributedNotificationCenter.default(),
          name: Notification.Name("com.apple.screenIsUnlocked"), trigger: .screenUnlock),
      ]
    }
  }

  /// Triggers in arrival order. Single consumer; the newest eight are buffered.
  public let triggers: AsyncStream<ReconnectTrigger>
  private let continuation: AsyncStream<ReconnectTrigger>.Continuation
  private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

  /// Starts observing immediately.
  public init(sources: [Source] = Source.system) {
    let (stream, continuation) = AsyncStream.makeStream(
      of: ReconnectTrigger.self, bufferingPolicy: .bufferingNewest(8))
    triggers = stream
    self.continuation = continuation
    observers = sources.map { source in
      let token = source.center.addObserver(forName: source.name, object: nil, queue: nil) { _ in
        continuation.yield(source.trigger)
      }
      return (source.center, token)
    }
  }

  isolated deinit { stop() }

  /// Stops observing and finishes the stream.
  public func stop() {
    for observer in observers { observer.center.removeObserver(observer.token) }
    observers.removeAll()
    continuation.finish()
  }
}
