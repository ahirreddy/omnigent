public import AppKit
public import Foundation

/// The desktop shell services, wired together: window registry, router, notifications, Dock
/// badge, preferences, managed preferences and the local server.
///
/// The app owns one, normally through `OmnigentDesktopAppDelegate`, and binds the closures on
/// `router` (known servers, remembering consented servers) to its connection store.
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
  /// Runs `omnigent server` and `omnigent host` on this Mac. Inert when the build cannot spawn
  /// processes (the App Store edition).
  public let localServer: LocalServerManager
  lazy var serverLogs = LocalServerLogsWindow(manager: localServer)
  /// The floating New Agent panel's system-wide shortcut (Settings › General).
  public let floatingPanelShortcut: FloatingPanelShortcut
  /// Asks whether to open a window on a local server the user just started. Defaults to
  /// `LocalServerReadyAlert.confirm`.
  public var confirmOpenLocalServer: (LocalServerEndpoint) async -> Bool = { endpoint in
    await LocalServerReadyAlert.confirm(endpoint)
  }
  private let relay: IssueRelay

  /// Receives every `DesktopIssue`. Defaults to standard error; bind to the app's logger.
  public var onIssue: DesktopIssueReporter {
    get { relay.handler }
    set { relay.handler = newValue }
  }

  /// Creates and wires the services.
  /// - Parameters:
  ///   - defaults: Store for `DesktopPreferences` and `LocalServerPreferences`.
  ///   - managedDomains: Managed-preference domains in precedence order.
  ///   - acknowledger: CLI handshake for `desktop_ack` links.
  ///   - localServerCapability: Whether this edition may spawn the CLI. Pass the edition's
  ///     value; the default detects App Sandbox.
  ///   - localServerDependencies: The local server's system access; tests and the example app
  ///     pass isolated ones.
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

  /// After the user starts a local server, offers to open a window on it unless one is open.
  /// - Parameter endpoint: The ready server.
  func offerWindow(on endpoint: LocalServerEndpoint) async {
    let origin: ServerOrigin
    do {
      origin = try ServerOrigin(url: endpoint.url)
    } catch {
      relay.handler(.invalidServerURL(endpoint.url, error))
      return
    }
    guard !registry.activeOrigins.contains(origin) else { return }
    guard await confirmOpenLocalServer(endpoint) else { return }
    router.open(.home, onServer: endpoint.url)
  }

  /// Starts a monitor whose `triggers` stream yields on wake, unlock and session switch. Keep it
  /// alive while consuming; it stops when released.
  /// - Returns: The monitor.
  public func makeReconnectMonitor() -> SystemWakeMonitor {
    SystemWakeMonitor()
  }
}

extension ManagedPreferences {
  /// Info.plist Boolean. When `true` the app reads only its own preference domain.
  ///
  /// Sandboxed builds (the Mac App Store edition) set it: reading another app's domain from App
  /// Sandbox needs a `temporary-exception.shared-preference.read-only` entitlement, which App
  /// Review may reject. MDM profiles for that edition target its own bundle identifier.
  nonisolated public static let ownDomainOnlyInfoKey = "OmnigentManagedPreferencesOwnDomainOnly"

  /// The app's own domain first (so Debug `.lab` builds can be tested locally), then
  /// `defaultDomains`, without duplicates.
  /// - Parameters:
  ///   - bundleIdentifier: `Bundle.main.bundleIdentifier`.
  ///   - ownDomainOnly: Read only `bundleIdentifier`'s domain.
  /// - Returns: Domains in precedence order.
  nonisolated public static func domains(
    forBundleIdentifier bundleIdentifier: String?, ownDomainOnly: Bool = false
  ) -> [String] {
    let own = [bundleIdentifier].compactMap(\.self)
    if ownDomainOnly { return own }
    var domains: [String] = []
    for domain in own + defaultDomains where !domains.contains(domain) {
      domains.append(domain)
    }
    return domains
  }

  /// Domains for an app bundle, honoring `ownDomainOnlyInfoKey`.
  /// - Parameter bundle: Normally `.main`.
  /// - Returns: Domains in precedence order.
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
///
/// Every shell component reports through a `DesktopIssueReporter` instead of dropping errors.
nonisolated public enum DesktopIssue: Sendable {
  /// An `omnigent://` URL was not a supported link.
  case deepLinkRejected(String, DeepLinkError)
  /// The CLI did not answer its handshake with HTTP 204, so the link was left to the browser.
  case acknowledgmentDeclined(OmnigentDeepLink)
  /// The CLI handshake request failed, so the link was left to the browser.
  case acknowledgmentFailed(OmnigentDeepLink, DeepLinkAcknowledgmentError)
  /// The user declined to connect to a server they had never used.
  case consentDeclined(ServerOrigin)
  /// A window, known server or notification carried a URL that is not a valid http(s) server.
  case invalidServerURL(URL, ServerOriginError)
  /// A route was requested before any window could open others; it stays queued.
  case awaitingWindowOpener(pending: Int)
  /// A routing invariant did not hold, for example a window closed mid-request.
  case routingFailed(String)
  /// Posting or authorizing a notification failed.
  case notificationFailed(DesktopNotificationError)
  /// A notification tap carried a payload this version does not understand.
  case unrecognizedNotificationPayload(identifier: String)
  /// A notification action or an actionable notification failed; the message is for logs.
  case supervision(String)
  /// Starting, adopting or stopping the local server or host failed. The manager's state shows
  /// it too.
  case localServer(LocalServerError)
  /// A system-wide shortcut could not be registered or released.
  case systemShortcut(SystemHotKeyError)
}

/// Receives `DesktopIssue`s. The app binds this to its logger.
public typealias DesktopIssueReporter = @MainActor (DesktopIssue) -> Void

/// Writes issues to standard error. The default until the app installs its own reporter.
public enum StandardErrorIssueReporter {
  /// Writes one line describing `issue` to standard error.
  /// - Parameter issue: The issue.
  public static func report(_ issue: DesktopIssue) {
    FileHandle.standardError.write(Data("[OmnigentDesktop] \(issue)\n".utf8))
  }
}

// `NSApplicationDelegate` names `CKShare.Metadata`. Without CloudKit imported here this module
// records the type under CoreData, and every client that subclasses this delegate warns that
// the reference is broken ("CKShareMetadata ... found only in CloudKit").
import CloudKit

/// The app delegate owns the `DesktopController`, installs the
/// notification delegate before launch finishes, and receives `omnigent://` URLs.
///
/// Routes incoming links to the matching window, including during a cold launch.
///
/// At launch it hands the local server manager its chance to reuse or start a server, and at
/// quit it stops the server and host the app started (never ones it adopted), delaying
/// termination until they exit.
///
/// Apps may subclass it to bind `desktop` to their own services before launch finishes; call
/// `super` from overrides. A subclass that needs a configured controller (for example the App
/// Store edition's `.unavailable` local-server capability) overrides `init()` and calls
/// `init(desktop:)`.
open class OmnigentDesktopAppDelegate: NSObject, NSApplicationDelegate {
  /// The shell services.
  public let desktop: DesktopController

  /// Creates the delegate with `desktop`.
  /// - Parameter desktop: The shell services.
  public init(desktop: DesktopController) {
    self.desktop = desktop
    super.init()
  }

  /// Creates the delegate with a default `DesktopController`.
  override public convenience init() {
    self.init(desktop: DesktopController())
  }

  /// Installs the notification delegate so a notification that launched the app is delivered.
  /// - Parameter notification: The launch notification.
  open func applicationWillFinishLaunching(_ notification: Notification) {
    do {
      try desktop.notifications.installAsDelegate()
    } catch {
      desktop.onIssue(.notificationFailed(error))
    }
  }

  /// Lets the local server manager reuse a running server or start one (Settings > Local
  /// Server > Start when Omnigent opens).
  /// - Parameter notification: The launch notification.
  open func applicationDidFinishLaunching(_ notification: Notification) {
    let localServer = desktop.localServer
    Task { await localServer.launch() }
  }

  /// Restores an existing workspace on Dock reopen once every window has been minimized.
  /// - Parameters:
  ///   - sender: The running app.
  ///   - flag: Whether the app already has a visible window.
  /// - Returns: Whether AppKit should continue its normal reopen handling.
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

  /// Delays quitting until the server and host the app started have stopped. Adopted processes
  /// keep running.
  /// - Parameter sender: The app.
  /// - Returns: `.terminateLater` while processes stop, else `.terminateNow`.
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
  /// - Parameters:
  ///   - application: The app.
  ///   - urls: The URLs.
  open func application(_ application: NSApplication, open urls: [URL]) {
    desktop.router.open(urls)
  }
}

/// Why connections should restart their fast reconnect schedule.
nonisolated public enum ReconnectTrigger: Hashable, Sendable {
  /// The Mac woke from sleep (Electron `powerMonitor` `resume`).
  case systemWake
  /// The screen was unlocked (Electron `unlock-screen`).
  case screenUnlock
  /// The user switched back to this login session.
  case sessionActivated
}

/// Turns system wake, screen unlock and session switches into an `AsyncStream`, so pending
/// reconnects retry within seconds of a VPN coming back instead of waiting out their backoff.
///
/// Wake and unlock often arrive together; consumers that reconnect should coalesce.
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
    /// - Parameters:
    ///   - center: The posting center.
    ///   - name: The notification name.
    ///   - trigger: The trigger to emit.
    public init(center: NotificationCenter, name: Notification.Name, trigger: ReconnectTrigger) {
      self.center = center
      self.name = name
      self.trigger = trigger
    }

    /// `NSWorkspace` wake and session notifications and the distributed screen-unlock
    /// notification.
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
  /// - Parameter sources: What to observe; tests pass their own center.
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

  isolated deinit {
    stop()
  }

  /// Stops observing and finishes the stream.
  public func stop() {
    for observer in observers {
      observer.center.removeObserver(observer.token)
    }
    observers.removeAll()
    continuation.finish()
  }
}
