import AppKit
public import Foundation
public import Observation
public import UserNotifications

/// Why a notification operation failed.
nonisolated public enum DesktopNotificationError: Error, Sendable {
  case unavailable
  case authorization(any Error)
  case post(any Error)
  case soundUnavailable(String)
}

/// A tapped notification, ready for `DesktopRouter.open(_:onServer:)`.
nonisolated public struct NotificationActivation: Hashable, Sendable {
  /// The full server URL the notification came from.
  public var serverURL: URL
  /// Where to go.
  public var route: DeepLinkRoute
  /// Creates an activation.
  public init(serverURL: URL, route: DeepLinkRoute) {
    (self.serverURL, self.route) = (serverURL, route)
  }
}

/// A notification action button the user chose.
nonisolated public struct NotificationActionResponse: Hashable, Sendable {
  /// The notification's server and session.
  public var activation: NotificationActivation
  /// The action's identifier.
  public var actionIdentifier: String
  /// Text typed into a text-input action.
  public var text: String?
  /// The routing identifiers the event's ``NotificationActions`` carried.
  public var context: [String: String]
}

nonisolated protocol NotificationSystemCenter: AnyObject {
  var delegate: (any UNUserNotificationCenterDelegate)? { get set }
  func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
  func notificationSettings() async -> UNNotificationSettings
  func add(_ request: UNNotificationRequest) async throws
  func removeDeliveredNotifications(withIdentifiers identifiers: [String])
}

extension UNUserNotificationCenter: NotificationSystemCenter {}

/// `UNUserNotificationCenter` wrapper.
@Observable public final class DesktopNotificationCenter: NSObject {
  /// Notification permission.
  public enum Authorization: Hashable, Sendable {
    case unknown
    case notDetermined
    case denied
    case authorized
    case provisional
  }
  nonisolated static let payloadKey = "omnigent.desktop"
  /// The last authorization read.
  public internal(set) var authorization: Authorization = .unknown
  /// Frontmost window state, usually `ServerWindowRegistry.notificationContext`.
  @ObservationIgnored public var contextProvider: () -> NotificationContext = {
    .init(appIsActive: false, viewing: nil, activeServerCount: 0)
  }
  /// The user's notification choices.
  @ObservationIgnored public var preferencesProvider: () -> NotificationPreferences = { .init() }
  /// The chosen system sound.
  @ObservationIgnored public var soundNameProvider: () -> String = { SystemSounds.defaultName }
  /// Called when the user clicks a notification.
  @ObservationIgnored public var onActivate: (NotificationActivation) -> Void = { _ in }
  /// Called when the user chooses an action button; returns when the action finished.
  @ObservationIgnored public var onAction: (NotificationActionResponse) async -> Void = { _ in }
  @ObservationIgnored private var throttle = SoundThrottle()
  @ObservationIgnored private let reportIssue: DesktopIssueReporter
  @ObservationIgnored var systemCenter: @MainActor () -> (any NotificationSystemCenter)? =
    DesktopNotificationCenter.currentSystemCenter
  /// Creates the wrapper. Call `installAsDelegate()` from `applicationWillFinishLaunching`.
  public init(reportIssue: @escaping DesktopIssueReporter = StandardErrorIssueReporter.report) {
    self.reportIssue = reportIssue
    super.init()
  }
  /// Whether this process can use `UNUserNotificationCenter`.
  public static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }
  static func systemSettingsURL(bundleIdentifier: String?) -> URL? {
    var comps = URLComponents(
      string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
    comps?.queryItems = bundleIdentifier.map { [URLQueryItem(name: "id", value: $0)] }
    return comps?.url
  }
  private static func currentSystemCenter() -> (any NotificationSystemCenter)? {
    guard isAvailable else { return nil }
    // coverage:off only in an app bundle
    return UNUserNotificationCenter.current()
    // coverage:on
  }
  private func center() throws(DesktopNotificationError) -> any NotificationSystemCenter {
    guard let center = systemCenter() else { throw .unavailable }
    return center
  }
  /// Becomes the center's delegate so banners show while frontmost and taps are routed.
  public func installAsDelegate() throws(DesktopNotificationError) { try center().delegate = self }
  /// Registers the categories whose action buttons notifications may use.
  public func setCategories(_ categories: Set<UNNotificationCategory>)
    throws(DesktopNotificationError)
  { try center().setNotificationCategories(categories) }
  /// Asks for alert, sound and badge permission. The badge is needed for the Dock count.
  @discardableResult public func requestAuthorization() async throws(DesktopNotificationError)
    -> Bool
  {
    let center = try center()
    let granted: Bool
    do { granted = try await center.requestAuthorization(options: [.alert, .sound, .badge]) } catch
    { throw .authorization(error) }
    try await refreshAuthorization()
    return granted
  }
  /// Re-reads the permission, for example when the Settings window appears.
  public func refreshAuthorization() async throws(DesktopNotificationError) {
    authorization =
      switch try await center().notificationSettings().authorizationStatus {
      case .notDetermined: .notDetermined
      case .denied: .denied
      case .authorized, .ephemeral: .authorized
      case .provisional: .provisional
      @unknown default: .unknown
      }
  }
  /// Applies the policy and posts the notification if it passes.
  @discardableResult public func post(_ event: DesktopNotificationEvent)
    async throws(DesktopNotificationError) -> NotificationDecision
  {
    let decision = NotificationPolicy.decide(
      event, context: contextProvider(), preferences: preferencesProvider())
    guard case .deliver(let del) = decision else { return decision }
    let center = try center()
    let content = UNMutableNotificationContent()
    (content.title, content.body, content.threadIdentifier) =
      (del.title, del.body, del.threadIdentifier)
    if let cat = del.categoryIdentifier { content.categoryIdentifier = cat }
    content.userInfo = [Self.payloadKey: Self.payload(for: event)]
    // Sound is played by the app so it can be chosen, opt-in and throttled per session.
    content.sound = nil
    let req = UNNotificationRequest(identifier: del.identifier, content: content, trigger: nil)
    do { try await center.add(req) } catch { throw .post(error) }
    if del.wantsSound, throttle.shouldPlay(key: del.identifier, now: Date()) {
      do { try SystemSounds.play(soundNameProvider()) } catch {
        reportIssue(.notificationFailed(error))
      }
    }
    if del.requestsAttention { DockAttention.requestAttention() }
    return decision
  }
  /// Removes delivered notifications for a conversation, for example once the user opens it.
  public func removeDelivered(sessionID: String, origin: ServerOrigin)
    throws(DesktopNotificationError)
  {
    try center().removeDeliveredNotifications(
      withIdentifiers: [NotificationPolicy.identifier(origin: origin, sessionID: sessionID)])
  }
  static func payload(for event: DesktopNotificationEvent) -> [String: any Sendable] {
    var out: [String: any Sendable] = ["version": 1, "serverURL": event.serverURL.absoluteString]
    if let sid = event.sessionID { out["sessionID"] = sid }
    if let actions = event.actions { out["actionContext"] = actions.context }
    return out
  }
  nonisolated static func activation(from userInfo: [AnyHashable: Any]) -> NotificationActivation? {
    guard let data = userInfo[payloadKey] as? [String: Any], data["version"] as? Int == 1,
      let raw = data["serverURL"] as? String, let url = URL(string: raw)
    else { return nil }
    guard let sid = data["sessionID"] as? String else { return .init(serverURL: url, route: .home) }
    guard !sid.isEmpty, !sid.contains("/") else { return nil }
    return .init(serverURL: url, route: .conversation(sessionID: sid))
  }
  func presentationOptions(for act: NotificationActivation?) -> UNNotificationPresentationOptions {
    guard let act, case .conversation(let sid) = act.route else { return [.banner, .list] }
    let origin: ServerOrigin
    do { origin = try ServerOrigin(url: act.serverURL) } catch {
      reportIssue(.invalidServerURL(act.serverURL, error))
      return [.banner, .list]
    }
    let ctx = contextProvider()
    return ctx.appIsActive && ctx.viewing == ViewedSession(origin: origin, sessionID: sid)
      ? [] : [.banner, .list]
  }
  private func perform(_ action: NotificationActionResponse) async { await onAction(action) }
  private func activate(_ activation: NotificationActivation?, identifier: String) {
    guard let activation else {
      return reportIssue(.unrecognizedNotificationPayload(identifier: identifier))
    }
    onActivate(activation)
  }
}

extension DesktopNotificationCenter: UNUserNotificationCenterDelegate {
  /// Shows banners while frontmost unless the user is already viewing that conversation.
  nonisolated public func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    let act = Self.activation(from: notification.request.content.userInfo)
    return await MainActor.run { presentationOptions(for: act) }
  }
  /// Routes a click on the notification body to its conversation.
  nonisolated public func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    await respond(
      actionIdentifier: response.actionIdentifier,
      identifier: response.notification.request.identifier,
      userInfo: response.notification.request.content.userInfo,
      text: (response as? UNTextInputNotificationResponse)?.userText)
  }
  nonisolated func respond(
    actionIdentifier: String, identifier: String, userInfo: [AnyHashable: Any], text: String?
  ) async {
    let act = Self.activation(from: userInfo)
    switch actionIdentifier {
    case UNNotificationDefaultActionIdentifier:
      await MainActor.run { activate(act, identifier: identifier) }
    case UNNotificationDismissActionIdentifier: return
    default:
      let payload = userInfo[Self.payloadKey] as? [String: Any]
      guard let act, let ctx = payload?["actionContext"] as? [String: String] else {
        await MainActor.run { activate(nil, identifier: identifier) }
        return
      }
      await perform(
        .init(activation: act, actionIdentifier: actionIdentifier, text: text, context: ctx))
    }
  }
}

/// Something that may deserve a system notification.
nonisolated public struct DesktopNotificationEvent: Hashable, Sendable {
  /// What happened.
  public enum Kind: Hashable, Sendable {
    case turnFinished
    case turnFailed
    case elicitation
    case runnerOffline(runnerID: String)
  }
  /// What happened.
  public var kind: Kind
  /// The server that reported it.
  public var origin: ServerOrigin
  /// The full server URL including any workspace mount, used to reopen the right window.
  public var serverURL: URL
  /// The conversation, when the event belongs to one.
  public var sessionID: String?
  /// Notification title, usually the conversation title.
  public var title: String
  /// Notification body.
  public var body: String
  /// Action buttons for one request, when the notification can answer it.
  public var actions: NotificationActions?
  /// Creates an event.
  public init(
    kind: Kind, origin: ServerOrigin, serverURL: URL, sessionID: String?, title: String,
    body: String, actions: NotificationActions? = nil
  ) {
    (self.kind, self.origin, self.serverURL, self.sessionID, self.title, self.body, self.actions) =
      (kind, origin, serverURL, sessionID, title, body, actions)
  }
}

/// A notification's action buttons, for one request.
nonisolated public struct NotificationActions: Hashable, Sendable {
  /// The registered category with the buttons.
  public var categoryIdentifier: String
  /// The request identifier.
  public var identifier: String
  /// Routing identifiers handed back with the chosen action. Never shown.
  public var context: [String: String]
  /// Creates the actions.
  public init(categoryIdentifier: String, identifier: String, context: [String: String]) {
    (self.categoryIdentifier, self.identifier, self.context) =
      (categoryIdentifier, identifier, context)
  }
}

/// A conversation shown in a window.
nonisolated public struct ViewedSession: Hashable, Sendable {
  /// The window's server.
  public var origin: ServerOrigin
  /// The conversation.
  public var sessionID: String
  /// Creates a viewed session.
  public init(origin: ServerOrigin, sessionID: String) {
    (self.origin, self.sessionID) = (origin, sessionID)
  }
}

/// The app state a notification decision depends on.
nonisolated public struct NotificationContext: Hashable, Sendable {
  /// Whether the app is frontmost.
  public var appIsActive: Bool
  /// The conversation in the key window, if any.
  public var viewing: ViewedSession?
  /// Distinct servers with an open window. Titles name the server when this exceeds one.
  public var activeServerCount: Int
  /// Creates a context.
  public init(appIsActive: Bool, viewing: ViewedSession?, activeServerCount: Int) {
    (self.appIsActive, self.viewing, self.activeServerCount) =
      (appIsActive, viewing, activeServerCount)
  }
}

/// Which notifications the user wants. Mirrors the Notifications settings tab.
nonisolated public struct NotificationPreferences: Hashable, Sendable {
  /// Notify when a turn finishes or fails.
  public var turnEnded: Bool
  /// Notify when an agent asks for input.
  public var elicitations: Bool
  /// Notify when a runner goes offline.
  public var runnerOffline: Bool
  /// Play a sound. Opt-in, as in the Electron app.
  public var soundEnabled: Bool
  /// Creates preferences. Every kind is on and sound is off by default.
  public init(
    turnEnded: Bool = true, elicitations: Bool = true, runnerOffline: Bool = true,
    soundEnabled: Bool = false
  ) {
    (self.turnEnded, self.elicitations, self.runnerOffline, self.soundEnabled) =
      (turnEnded, elicitations, runnerOffline, soundEnabled)
  }
}

/// A notification to post.
nonisolated public struct NotificationDelivery: Hashable, Sendable {
  /// Request identifier. A newer notification for the same session replaces the older one.
  public var identifier: String
  /// Groups notifications by server in Notification Center.
  public var threadIdentifier: String
  /// Title, prefixed with `[host]` when several servers are open.
  public var title: String
  /// Body.
  public var body: String
  /// Whether to play the chosen sound, before per-session throttling.
  public var wantsSound: Bool
  /// Whether to bounce the Dock icon because the app is in the background.
  public var requestsAttention: Bool
  /// The category with the request's action buttons, if any.
  public var categoryIdentifier: String?
}

/// Why a notification was not posted.
nonisolated public enum NotificationSuppression: Hashable, Sendable {
  case disabledByUser
  case viewingSession
}

/// The outcome of `NotificationPolicy.decide`.
nonisolated public enum NotificationDecision: Hashable, Sendable {
  case deliver(NotificationDelivery)
  case suppress(NotificationSuppression)
}

/// Decides whether and how to notify.
nonisolated public enum NotificationPolicy {
  /// Decides for one event.
  public static func decide(
    _ event: DesktopNotificationEvent, context: NotificationContext,
    preferences: NotificationPreferences
  ) -> NotificationDecision {
    let enabled =
      switch event.kind {
      case .turnFinished, .turnFailed: preferences.turnEnded
      case .elicitation: preferences.elicitations
      case .runnerOffline: preferences.runnerOffline
      }
    guard enabled else { return .suppress(.disabledByUser) }
    if context.appIsActive, let sid = event.sessionID,
      context.viewing == ViewedSession(origin: event.origin, sessionID: sid)
    {
      return .suppress(.viewingSession)
    }
    let title =
      context.activeServerCount > 1 ? "[\(event.origin.authority)] \(event.title)" : event.title
    return .deliver(
      .init(
        identifier: identifier(for: event), threadIdentifier: event.origin.serialized, title: title,
        body: event.body, wantsSound: preferences.soundEnabled,
        requestsAttention: !context.appIsActive,
        categoryIdentifier: event.actions?.categoryIdentifier))
  }
  /// One identifier per conversation, so repeats replace rather than stack.
  public static func identifier(for event: DesktopNotificationEvent) -> String {
    if let id = event.actions?.identifier { return id }
    if case .runnerOffline(let runnerID) = event.kind {
      return "\(event.origin.serialized)/runner/\(runnerID)"
    }
    return identifier(origin: event.origin, sessionID: event.sessionID ?? "")
  }
  /// The identifier shared by every notification for one conversation.
  public static func identifier(origin: ServerOrigin, sessionID: String) -> String {
    "\(origin.serialized)/c/\(sessionID)"
  }
}

/// Plays a sound at most once per key in a window.
nonisolated public struct SoundThrottle: Sendable {
  /// The quiet period per key.
  public let interval: TimeInterval
  private var lastPlayed: [String: Date] = [:]
  /// Creates a throttle.
  public init(interval: TimeInterval = 3) { self.interval = interval }
  /// Records a play and returns `true` unless `key` played within the interval.
  public mutating func shouldPlay(key: String, now: Date) -> Bool {
    if let last = lastPlayed[key], now.timeIntervalSince(last) < interval { return false }
    lastPlayed = lastPlayed.filter { now.timeIntervalSince($0.value) < interval }
    lastPlayed[key] = now
    return true
  }
}

/// Dock badge and bounce.
public enum DockAttention {
  /// Shows `count` on the Dock icon, or clears it for zero.
  public static func setBadge(_ count: Int) {
    NSApplication.shared.dockTile.badgeLabel = count > 0 ? String(count) : nil
  }
  /// Bounces the Dock icon once. AppKit ignores the request while the app is active.
  public static func requestAttention() {
    _ = NSApplication.shared.requestUserAttention(.informationalRequest)
  }
}

/// macOS system alert sounds from `/System/Library/Sounds`.
public enum SystemSounds {
  /// The default notification sound, as in the Electron app.
  public static let defaultName = "Glass"
  /// Installed sound names without extension, sorted.
  public static func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(
      at: URL(filePath: "/System/Library/Sounds", directoryHint: .isDirectory),
      includingPropertiesForKeys: nil
    ).compactMap { $0.pathExtension == "aiff" ? $0.deletingPathExtension().lastPathComponent : nil }
      .sorted()
  }
  /// Plays a system sound by name.
  public static func play(_ name: String) throws(DesktopNotificationError) {
    guard let sound = NSSound(named: NSSound.Name(name)), sound.play() else {
      throw .soundUnavailable(name)
    }
  }
}
