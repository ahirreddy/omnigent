import AppKit
public import Foundation
public import Observation
public import UserNotifications

/// Why a notification operation failed.
nonisolated public enum DesktopNotificationError: Error, Sendable {
  /// The process has no bundle identifier (for example `swift run`), so
  /// `UNUserNotificationCenter` is unavailable.
  case unavailable
  /// Requesting authorization failed.
  case authorization(any Error)
  /// Adding the notification request failed.
  case post(any Error)
  /// The chosen system sound could not be loaded or played.
  case soundUnavailable(String)
}

/// A tapped notification, ready for `DesktopRouter.open(_:onServer:)`.
nonisolated public struct NotificationActivation: Hashable, Sendable {
  /// The full server URL the notification came from.
  public var serverURL: URL
  /// Where to go.
  public var route: DeepLinkRoute

  /// Creates an activation.
  /// - Parameters:
  ///   - serverURL: The full server URL.
  ///   - route: The destination.
  public init(serverURL: URL, route: DeepLinkRoute) {
    self.serverURL = serverURL
    self.route = route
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

/// What the wrapper uses from `UNUserNotificationCenter`, which exists only in an app bundle.
nonisolated protocol NotificationSystemCenter: AnyObject {
  var delegate: (any UNUserNotificationCenterDelegate)? { get set }
  func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
  func notificationSettings() async -> UNNotificationSettings
  func add(_ request: UNNotificationRequest) async throws
  func removeDeliveredNotifications(withIdentifiers identifiers: [String])
}

extension UNUserNotificationCenter: NotificationSystemCenter {}

/// `UNUserNotificationCenter` wrapper: applies `NotificationPolicy`, presents banners while the
/// app is frontmost (unlike Electron, where macOS hid them), plays the opt-in sound, bounces the
/// Dock and turns taps into routes.
@Observable
public final class DesktopNotificationCenter: NSObject {
  /// Notification permission.
  public enum Authorization: Hashable, Sendable {
    /// Not read yet.
    case unknown
    /// The user has not been asked.
    case notDetermined
    /// The user turned notifications off.
    case denied
    /// Allowed.
    case authorized
    /// Delivered quietly to Notification Center.
    case provisional
  }

  nonisolated static let payloadKey = "omnigent.desktop"

  /// The last authorization read.
  public internal(set) var authorization: Authorization = .unknown

  /// Frontmost window state, usually `ServerWindowRegistry.notificationContext`.
  @ObservationIgnored public var contextProvider: () -> NotificationContext
  /// The user's notification choices.
  @ObservationIgnored public var preferencesProvider: () -> NotificationPreferences
  /// The chosen system sound.
  @ObservationIgnored public var soundNameProvider: () -> String
  /// Called when the user clicks a notification.
  @ObservationIgnored public var onActivate: (NotificationActivation) -> Void = { _ in }
  /// Called when the user chooses an action button; returns when the action finished.
  @ObservationIgnored public var onAction: (NotificationActionResponse) async -> Void = { _ in }
  @ObservationIgnored private var throttle = SoundThrottle()
  @ObservationIgnored private let reportIssue: DesktopIssueReporter
  /// The center posts go to.
  @ObservationIgnored var systemCenter: @MainActor () -> (any NotificationSystemCenter)? =
    DesktopNotificationCenter.currentSystemCenter

  /// Creates the wrapper. Call `installAsDelegate()` from `applicationWillFinishLaunching`.
  /// - Parameter reportIssue: Receives sound and payload problems that do not fail a post.
  public init(reportIssue: @escaping DesktopIssueReporter = StandardErrorIssueReporter.report) {
    self.reportIssue = reportIssue
    contextProvider = {
      NotificationContext(appIsActive: false, viewing: nil, activeServerCount: 0)
    }
    preferencesProvider = { NotificationPreferences() }
    soundNameProvider = { SystemSounds.defaultName }
    super.init()
  }

  /// Whether this process can use `UNUserNotificationCenter`.
  public static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }

  /// System Settings' notifications page, on this app's row when it has a bundle identifier.
  static func systemSettingsURL(bundleIdentifier: String?) -> URL? {
    var components = URLComponents()
    components.scheme = "x-apple.systempreferences"
    components.path = "com.apple.Notifications-Settings.extension"
    components.queryItems = bundleIdentifier.map { [URLQueryItem(name: "id", value: $0)] }
    return components.url
  }

  /// The system's center, or `nil` outside an app bundle, where asking for it would crash.
  private static func currentSystemCenter() -> (any NotificationSystemCenter)? {
    guard isAvailable else { return nil }
    // coverage:off only in an app bundle; the flow testANotificationPostsAndOpensItsSession
    return UNUserNotificationCenter.current()
    // coverage:on
  }

  private func center() throws(DesktopNotificationError) -> any NotificationSystemCenter {
    guard let center = systemCenter() else { throw .unavailable }
    return center
  }

  /// Becomes the center's delegate so banners show while frontmost and taps are routed.
  /// Install before launch finishes so a tap that launched the app is delivered.
  /// - Throws: `DesktopNotificationError.unavailable` outside an app bundle.
  public func installAsDelegate() throws(DesktopNotificationError) {
    try center().delegate = self
  }

  /// Registers the categories whose action buttons notifications may use.
  /// - Parameter categories: The categories.
  /// - Throws: `DesktopNotificationError.unavailable` outside an app bundle.
  public func setCategories(_ categories: Set<UNNotificationCategory>)
    throws(DesktopNotificationError)
  {
    try center().setNotificationCategories(categories)
  }

  /// Asks for alert, sound and badge permission. The badge is needed for the Dock count.
  /// - Returns: Whether notifications are allowed.
  /// - Throws: `DesktopNotificationError` when the request fails.
  @discardableResult
  public func requestAuthorization() async throws(DesktopNotificationError) -> Bool {
    let center = try center()
    let granted: Bool
    do {
      granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
    } catch {
      throw .authorization(error)
    }
    try await refreshAuthorization()
    return granted
  }

  /// Re-reads the permission, for example when the Settings window appears.
  /// - Throws: `DesktopNotificationError.unavailable` outside an app bundle.
  public func refreshAuthorization() async throws(DesktopNotificationError) {
    let settings = try await center().notificationSettings()
    authorization =
      switch settings.authorizationStatus {
      case .notDetermined: .notDetermined
      case .denied: .denied
      case .authorized, .ephemeral: .authorized
      case .provisional: .provisional
      @unknown default: .unknown
      }
  }

  /// Applies the policy and posts the notification if it passes.
  /// - Parameter event: The event.
  /// - Returns: The policy decision.
  /// - Throws: `DesktopNotificationError` when the center is unavailable or rejects the request.
  @discardableResult
  public func post(_ event: DesktopNotificationEvent) async throws(DesktopNotificationError)
    -> NotificationDecision
  {
    let decision = NotificationPolicy.decide(
      event, context: contextProvider(), preferences: preferencesProvider())
    guard case .deliver(let delivery) = decision else { return decision }
    let center = try center()

    let content = UNMutableNotificationContent()
    content.title = delivery.title
    content.body = delivery.body
    content.threadIdentifier = delivery.threadIdentifier
    if let category = delivery.categoryIdentifier { content.categoryIdentifier = category }
    content.userInfo = [Self.payloadKey: Self.payload(for: event)]
    // Sound is played by the app so it can be chosen, opt-in and throttled per session.
    content.sound = nil
    let request = UNNotificationRequest(
      identifier: delivery.identifier, content: content, trigger: nil)
    do {
      try await center.add(request)
    } catch {
      throw .post(error)
    }

    if delivery.wantsSound, throttle.shouldPlay(key: delivery.identifier, now: Date()) {
      do {
        try SystemSounds.play(soundNameProvider())
      } catch {
        reportIssue(.notificationFailed(error))
      }
    }
    if delivery.requestsAttention { DockAttention.requestAttention() }
    return decision
  }

  /// Removes delivered notifications for a conversation, for example once the user opens it.
  /// - Parameters:
  ///   - sessionID: The conversation.
  ///   - origin: Its server.
  /// - Throws: `DesktopNotificationError.unavailable` outside an app bundle.
  public func removeDelivered(sessionID: String, origin: ServerOrigin)
    throws(DesktopNotificationError)
  {
    try center().removeDeliveredNotifications(
      withIdentifiers: [NotificationPolicy.identifier(origin: origin, sessionID: sessionID)])
  }

  static func payload(for event: DesktopNotificationEvent) -> [String: any Sendable] {
    var payload: [String: any Sendable] = [
      "version": 1, "serverURL": event.serverURL.absoluteString,
    ]
    if let sessionID = event.sessionID { payload["sessionID"] = sessionID }
    if let actions = event.actions { payload["actionContext"] = actions.context }
    return payload
  }

  /// Parses a payload written by `payload(for:)`. Other versions and shapes are rejected.
  nonisolated static func activation(from userInfo: [AnyHashable: Any]) -> NotificationActivation? {
    guard let payload = userInfo[payloadKey] as? [String: Any],
      payload["version"] as? Int == 1,
      let rawURL = payload["serverURL"] as? String,
      let serverURL = URL(string: rawURL)
    else { return nil }
    guard let sessionID = payload["sessionID"] as? String else {
      return NotificationActivation(serverURL: serverURL, route: .home)
    }
    guard !sessionID.isEmpty, !sessionID.contains("/") else { return nil }
    return NotificationActivation(
      serverURL: serverURL, route: .conversation(sessionID: sessionID))
  }

  func presentationOptions(for activation: NotificationActivation?)
    -> UNNotificationPresentationOptions
  {
    guard let activation, case .conversation(let sessionID) = activation.route else {
      return [.banner, .list]
    }
    let origin: ServerOrigin
    do {
      origin = try ServerOrigin(url: activation.serverURL)
    } catch {
      reportIssue(.invalidServerURL(activation.serverURL, error))
      return [.banner, .list]
    }
    let context = contextProvider()
    let viewing = ViewedSession(origin: origin, sessionID: sessionID)
    return context.appIsActive && context.viewing == viewing ? [] : [.banner, .list]
  }

  private func perform(_ action: NotificationActionResponse) async {
    await onAction(action)
  }

  private func activate(_ activation: NotificationActivation?, identifier: String) {
    guard let activation else {
      reportIssue(.unrecognizedNotificationPayload(identifier: identifier))
      return
    }
    onActivate(activation)
  }
}

extension DesktopNotificationCenter: UNUserNotificationCenterDelegate {
  /// Shows banners while frontmost unless the user is already viewing that conversation.
  nonisolated public func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    let activation = Self.activation(from: notification.request.content.userInfo)
    return await MainActor.run { presentationOptions(for: activation) }
  }

  /// Routes a click on the notification body to its conversation, and an action button to
  /// ``onAction``.
  nonisolated public func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    await respond(
      actionIdentifier: response.actionIdentifier,
      identifier: response.notification.request.identifier,
      userInfo: response.notification.request.content.userInfo,
      text: (response as? UNTextInputNotificationResponse)?.userText)
  }

  /// Acts on a choice in a delivered notification: `identifier` names it, `userInfo` its payload.
  nonisolated func respond(
    actionIdentifier: String, identifier: String, userInfo: [AnyHashable: Any], text: String?
  ) async {
    let activation = Self.activation(from: userInfo)
    switch actionIdentifier {
    case UNNotificationDefaultActionIdentifier:
      await MainActor.run { activate(activation, identifier: identifier) }
    case UNNotificationDismissActionIdentifier:
      return
    default:
      let payload = userInfo[Self.payloadKey] as? [String: Any]
      guard let activation, let context = payload?["actionContext"] as? [String: String] else {
        await MainActor.run { activate(nil, identifier: identifier) }
        return
      }
      let action = NotificationActionResponse(
        activation: activation, actionIdentifier: actionIdentifier, text: text, context: context)
      await perform(action)
    }
  }
}

// Pure notification decisions, matching web/src/hooks/useIdleNotifications.ts and the Electron
// notify handler: anything that needs attention notifies, except the conversation the user is
// looking at in the frontmost window. Covered by NotificationPolicyTests.

/// Something that may deserve a system notification.
nonisolated public struct DesktopNotificationEvent: Hashable, Sendable {
  /// What happened.
  public enum Kind: Hashable, Sendable {
    /// A turn settled (`running` to `idle`).
    case turnFinished
    /// A turn ended in failure.
    case turnFailed
    /// The agent is asking the user for input or approval.
    case elicitation
    /// A runner the session depends on went offline.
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
  /// - Parameters:
  ///   - kind: What happened.
  ///   - origin: The reporting server's origin.
  ///   - serverURL: The full server URL.
  ///   - sessionID: The conversation, if any.
  ///   - title: Title text.
  ///   - body: Body text.
  ///   - actions: Action buttons for one request.
  public init(
    kind: Kind, origin: ServerOrigin, serverURL: URL, sessionID: String?, title: String,
    body: String, actions: NotificationActions? = nil
  ) {
    self.kind = kind
    self.origin = origin
    self.serverURL = serverURL
    self.sessionID = sessionID
    self.title = title
    self.body = body
    self.actions = actions
  }
}

/// A notification's action buttons, for one request.
nonisolated public struct NotificationActions: Hashable, Sendable {
  /// The registered category with the buttons.
  public var categoryIdentifier: String
  /// The request identifier: one notification per request, so a session's several requests
  /// each show.
  public var identifier: String
  /// Routing identifiers handed back with the chosen action. Never shown.
  public var context: [String: String]

  /// Creates the actions.
  /// - Parameters:
  ///   - categoryIdentifier: The registered category.
  ///   - identifier: The request identifier.
  ///   - context: Routing identifiers handed back with the action.
  public init(categoryIdentifier: String, identifier: String, context: [String: String]) {
    self.categoryIdentifier = categoryIdentifier
    self.identifier = identifier
    self.context = context
  }
}

/// A conversation shown in a window.
nonisolated public struct ViewedSession: Hashable, Sendable {
  /// The window's server.
  public var origin: ServerOrigin
  /// The conversation.
  public var sessionID: String

  /// Creates a viewed session.
  /// - Parameters:
  ///   - origin: The server.
  ///   - sessionID: The conversation.
  public init(origin: ServerOrigin, sessionID: String) {
    self.origin = origin
    self.sessionID = sessionID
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
  /// - Parameters:
  ///   - appIsActive: Whether the app is frontmost.
  ///   - viewing: The key window's conversation.
  ///   - activeServerCount: Distinct servers with a window.
  public init(appIsActive: Bool, viewing: ViewedSession?, activeServerCount: Int) {
    self.appIsActive = appIsActive
    self.viewing = viewing
    self.activeServerCount = activeServerCount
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
  /// - Parameters:
  ///   - turnEnded: Turn-end notifications.
  ///   - elicitations: Input-request notifications.
  ///   - runnerOffline: Runner-offline notifications.
  ///   - soundEnabled: Sound.
  public init(
    turnEnded: Bool = true, elicitations: Bool = true, runnerOffline: Bool = true,
    soundEnabled: Bool = false
  ) {
    self.turnEnded = turnEnded
    self.elicitations = elicitations
    self.runnerOffline = runnerOffline
    self.soundEnabled = soundEnabled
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
  /// The user turned this kind off.
  case disabledByUser
  /// The user is looking at this conversation in the frontmost window.
  case viewingSession
}

/// The outcome of `NotificationPolicy.decide`.
nonisolated public enum NotificationDecision: Hashable, Sendable {
  /// Post this notification.
  case deliver(NotificationDelivery)
  /// Do not notify.
  case suppress(NotificationSuppression)
}

/// Decides whether and how to notify.
nonisolated public enum NotificationPolicy {
  /// Decides for one event.
  /// - Parameters:
  ///   - event: The event.
  ///   - context: Frontmost window state.
  ///   - preferences: The user's choices.
  /// - Returns: The decision.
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

    if context.appIsActive, let sessionID = event.sessionID,
      context.viewing == ViewedSession(origin: event.origin, sessionID: sessionID)
    {
      return .suppress(.viewingSession)
    }

    let title =
      context.activeServerCount > 1 ? "[\(event.origin.authority)] \(event.title)" : event.title
    return .deliver(
      NotificationDelivery(
        identifier: identifier(for: event),
        threadIdentifier: event.origin.serialized,
        title: title,
        body: event.body,
        wantsSound: preferences.soundEnabled,
        requestsAttention: !context.appIsActive,
        categoryIdentifier: event.actions?.categoryIdentifier))
  }

  /// One identifier per conversation (or runner), so repeats replace rather than stack; an
  /// actionable request has its own.
  /// - Parameter event: The event.
  /// - Returns: The request identifier.
  public static func identifier(for event: DesktopNotificationEvent) -> String {
    if let actions = event.actions { return actions.identifier }
    return switch event.kind {
    case .runnerOffline(let runnerID): "\(event.origin.serialized)/runner/\(runnerID)"
    case .turnFinished, .turnFailed, .elicitation:
      identifier(origin: event.origin, sessionID: event.sessionID ?? "")
    }
  }

  /// The identifier shared by every notification for one conversation.
  /// - Parameters:
  ///   - origin: The server.
  ///   - sessionID: The conversation.
  /// - Returns: The request identifier.
  public static func identifier(origin: ServerOrigin, sessionID: String) -> String {
    "\(origin.serialized)/c/\(sessionID)"
  }
}

/// Plays a sound at most once per key in a window, so a burst of notifications for one
/// conversation sounds once while different conversations each still sound.
nonisolated public struct SoundThrottle: Sendable {
  /// The quiet period per key.
  public let interval: TimeInterval
  private var lastPlayed: [String: Date] = [:]

  /// Creates a throttle.
  /// - Parameter interval: Quiet period; Electron uses three seconds.
  public init(interval: TimeInterval = 3) {
    self.interval = interval
  }

  /// Records a play and returns `true` unless `key` played within the interval.
  /// - Parameters:
  ///   - key: The notification identifier.
  ///   - now: The current time.
  /// - Returns: Whether to play.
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
  ///
  /// macOS only draws the badge while the app's notification setting allows badges, so request
  /// `.badge` authorization through `DesktopNotificationCenter`.
  /// - Parameter count: The unread total.
  public static func setBadge(_ count: Int) {
    NSApplication.shared.dockTile.badgeLabel = count > 0 ? String(count) : nil
  }

  /// Bounces the Dock icon once. AppKit ignores the request while the app is active.
  public static func requestAttention() {
    // The request id is only needed to cancel early; activation cancels it anyway.
    _ = NSApplication.shared.requestUserAttention(.informationalRequest)
  }
}

/// macOS system alert sounds from `/System/Library/Sounds`.
public enum SystemSounds {
  /// The default notification sound, as in the Electron app.
  public static let defaultName = "Glass"

  /// Installed sound names without extension, sorted.
  /// - Returns: For example `["Basso", "Blow", ..., "Tink"]`.
  /// - Throws: The file system error when the directory cannot be listed.
  public static func names() throws -> [String] {
    let directory = URL(filePath: "/System/Library/Sounds", directoryHint: .isDirectory)
    return try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil
    )
    .filter { $0.pathExtension == "aiff" }
    .map { $0.deletingPathExtension().lastPathComponent }
    .sorted()
  }

  /// Plays a system sound by name.
  /// - Parameter name: A name from `names()`.
  /// - Throws: `DesktopNotificationError.soundUnavailable` when it cannot be loaded or played.
  public static func play(_ name: String) throws(DesktopNotificationError) {
    guard let sound = NSSound(named: NSSound.Name(name)), sound.play() else {
      throw .soundUnavailable(name)
    }
  }
}
