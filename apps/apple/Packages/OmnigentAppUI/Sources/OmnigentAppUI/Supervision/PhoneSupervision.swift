#if os(iOS)
  import BackgroundTasks
  public import Foundation
  import OSLog
  public import Observation
  public import OmnigentAuthUI
  import OmnigentCoreFFI
  public import OmnigentPlatform
  import OmnigentServices
  public import OmnigentStores
  public import OmnigentUIComponents
  public import UIKit
  public import UserNotifications

  /// Phone supervision without server push: actionable notifications for what needs the user,
  /// from the core's events while the app runs or was just backgrounded, and from a
  /// `BGAppRefreshTask` poll of attention after that.
  ///
  /// Approve, Deny and Reply re-check the request through the core before answering it
  /// (``SupervisionActionRouter``). Install it from the app delegate's
  /// `application(_:didFinishLaunchingWithOptions:)`, so actions and refresh tasks that launch
  /// the app in the background reach it.
  @Observable
  public final class PhoneSupervision: NSObject {
    /// The `BGTaskSchedulerPermittedIdentifiers` entry.
    public static let refreshTaskIdentifier = "ai.omnigent.attention-refresh"
    /// How long after backgrounding the app keeps its streams to notify from live events.
    static let backgroundGrace: Duration = .seconds(25)
    /// The earliest next background poll.
    static let refreshInterval: TimeInterval = 15 * 60
    static let ledgerKey = "omnigent.supervision.ledger"

    /// Which kinds notify.
    public let preferences: SupervisionPreferences
    /// The notification permission, as last read.
    public private(set) var authorization: UNAuthorizationStatus = .notDetermined
    /// The last failure, for Settings › Notifications.
    public private(set) var lastError: String?
    /// A tapped notification waiting for the scene to open its session.
    public var pendingOpen: SupervisionPayload?
    /// The server the app last used, for a poll with no scene.
    @ObservationIgnored public var lastServerURL: () -> String? = { nil }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let connections: SupervisionConnections
    @ObservationIgnored private var ledger: SupervisionLedger
    /// Connections opened for background work when no scene had one.
    @ObservationIgnored private var headless: [String: ServerSession] = [:]
    @ObservationIgnored private let logger = Logger(
      subsystem: "ai.omnigent.ios", category: "supervision")

    /// Creates the coordinator.
    /// - Parameters:
    ///   - defaults: Where the preferences and the notified-request ledger are kept.
    ///   - connections: The scenes' connections.
    public init(defaults: UserDefaults = .standard, connections: SupervisionConnections = .shared) {
      self.defaults = defaults
      self.connections = connections
      preferences = SupervisionPreferences(defaults: defaults)
      ledger = SupervisionLedger(entries: defaults.stringArray(forKey: Self.ledgerKey) ?? [])
      super.init()
    }

    /// Becomes the notification delegate, registers the categories and the refresh task.
    public func install() {
      let center = UNUserNotificationCenter.current()
      center.delegate = self
      center.setNotificationCategories(SupervisionNotificationCategories.all)
      let registered = BGTaskScheduler.shared.register(
        forTaskWithIdentifier: Self.refreshTaskIdentifier, using: .main
      ) { [weak self] task in
        MainActor.assumeIsolated { self?.run(task) }
      }
      if !registered {
        report("The background refresh task is not permitted by Info.plist.")
      }
      Task { await refreshAuthorization() }
    }

    /// Re-reads the permission.
    public func refreshAuthorization() async {
      // The completion form: only the Sendable status crosses back to the main actor.
      authorization = await withCheckedContinuation { continuation in
        UNUserNotificationCenter.current().getNotificationSettings { settings in
          continuation.resume(returning: settings.authorizationStatus)
        }
      }
      logger.notice("Notification permission: \(self.authorization.rawValue, privacy: .public)")
    }

    /// A scene signed in: actions may use its connection, the core may notify, and permission
    /// is asked for the first time.
    /// - Parameter connection: The scene's signed-in connection.
    public func didSignIn(_ connection: ConnectionStore) async {
      connections.register(connection)
      logger.notice("Supervising a signed-in connection")
      // The system prompts only while undecided; afterwards this returns the decision.
      #if DEBUG
        // Screenshot runs launched with -OmnigentNoNotificationPrompt YES keep the screen clear.
        let asks = !UserDefaults.standard.bool(forKey: "OmnigentNoNotificationPrompt")
      #else
        let asks = true
      #endif
      if asks { await requestAuthorization() }
      connection.notifications?.setAllowed(isAllowed)
    }

    /// Asks for alert, sound and badge permission.
    public func requestAuthorization() async {
      do {
        let granted = try await UNUserNotificationCenter.current().requestAuthorization(
          options: [.alert, .sound, .badge])
        logger.notice("Notification permission granted: \(granted, privacy: .public)")
      } catch {
        report("Notification permission could not be requested: \(error.localizedDescription)")
      }
      await refreshAuthorization()
    }

    /// Whether notifications may be shown.
    public var isAllowed: Bool {
      authorization == .authorized || authorization == .provisional
        || authorization == .ephemeral
    }

    // MARK: - Delivery

    /// Posts what the core decided to notify for `connection`: each request a session now
    /// waits on (re-read through the core), and turn ends.
    /// - Parameter connection: A signed-in connection.
    public func deliverPending(from connection: ConnectionStore) async {
      guard let notifications = connection.notifications, isAllowed,
        let server = connection.supervisedServerURL
      else { return }
      for notification in notifications.take() {
        switch notification.kind {
        case .approval:
          await notifyDecisions(
            in: [notification.sessionId], connection: connection)
        case .completed, .failed:
          let kind: SupervisionKind = notification.kind == .failed ? .failed : .completed
          guard preferences.isEnabled(kind) else { continue }
          await post(
            .turnEnded(
              kind, serverURL: server, sessionID: notification.sessionId,
              sessionTitle: notification.title
                ?? connection.sessionList.session(notification.sessionId)?.title))
        }
      }
    }

    /// Notifies every request the connection's sessions wait on and that was not notified yet:
    /// the poll, run on backgrounding and from the refresh task.
    /// - Parameter connection: A signed-in connection.
    public func sweep(_ connection: ConnectionStore) async {
      guard isAllowed else { return }
      let list = connection.sessionList
      // A sub-agent's requests are read through its parent, which mirrors them.
      let sessions = list.needsResponse.filter { !$0.isArchived }.map {
        list.parent(of: $0.id) ?? $0.id
      }
      logger.notice("Sweeping \(sessions.count, privacy: .public) sessions that need you")
      var seen: Set<String> = []
      await notifyDecisions(
        in: sessions.filter { seen.insert($0).inserted }, connection: connection)
    }

    private func notifyDecisions(in sessionIDs: [String], connection: ConnectionStore) async {
      for sessionID in sessionIDs {
        let contents: [SupervisionContent]
        do {
          contents = try await SupervisionNotifier.decisions(
            in: sessionID, openSessionID: sessionID,
            sessionTitle: connection.sessionList.session(sessionID)?.title, source: connection,
            isEnabled: preferences.isEnabled)
        } catch {
          report("Could not read the requests of a session: \(error.message)")
          continue
        }
        for content in contents where ledger.admit(content) {
          if !(await post(content)) { ledger.forget(content) }
        }
      }
      defaults.set(ledger.entries, forKey: Self.ledgerKey)
    }

    @discardableResult
    private func post(_ content: SupervisionContent) async -> Bool {
      let notification = UNMutableNotificationContent()
      notification.title = content.title
      notification.body = content.body
      notification.threadIdentifier = content.threadIdentifier
      notification.categoryIdentifier = content.category.rawValue
      notification.userInfo = content.payload.userInfo
      notification.targetContentIdentifier = content.payload.openSessionID
      notification.sound = .default
      notification.interruptionLevel = .active
      do {
        try await UNUserNotificationCenter.current().add(
          UNNotificationRequest(identifier: content.identifier, content: notification, trigger: nil)
        )
        logger.notice("Posted a \(content.category.rawValue, privacy: .public) notification")
        return true
      } catch {
        report("A notification could not be shown: \(error.localizedDescription)")
        return false
      }
    }

    /// Mirrors the attention badge on the app icon.
    /// - Parameter count: Sessions that need the user.
    public func setBadge(_ count: Int) async {
      do {
        try await UNUserNotificationCenter.current().setBadgeCount(count)
      } catch {
        report("The app badge could not be set: \(error.localizedDescription)")
      }
    }

    // MARK: - Background

    /// The scene went to the background: notify what is pending now, keep the streams for a
    /// short grace period so new requests still notify from live events, and schedule the poll.
    /// - Parameter connection: The scene's signed-in connection.
    public func didEnterBackground(_ connection: ConnectionStore) {
      scheduleRefresh()
      let application = UIApplication.shared
      var taskID = UIBackgroundTaskIdentifier.invalid
      let work = Task { [weak self] in
        guard let self else { return }
        await sweep(connection)
        do {
          try await Task.sleep(for: Self.backgroundGrace)
        } catch {
          return
        }
        await deliverPending(from: connection)
      }
      taskID = application.beginBackgroundTask(withName: "Omnigent attention") {
        work.cancel()
      }
      Task {
        await work.value
        application.endBackgroundTask(taskID)
      }
    }

    /// Asks for the next background poll.
    public func scheduleRefresh() {
      let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskIdentifier)
      request.earliestBeginDate = Date(timeIntervalSinceNow: Self.refreshInterval)
      do {
        try BGTaskScheduler.shared.submit(request)
      } catch {
        report("The background refresh could not be scheduled: \(error.localizedDescription)")
      }
    }

    private func run(_ task: BGTask) {
      scheduleRefresh()
      let work = Task { [weak self] () -> Bool in
        guard let self else { return false }
        return await poll()
      }
      task.expirationHandler = { work.cancel() }
      Task {
        let success = await work.value
        task.setTaskCompleted(success: success)
      }
    }

    /// One background poll: refresh the session list through the core, then sweep it.
    /// - Returns: Whether the poll reached the server.
    func poll() async -> Bool {
      guard let server = lastServerURL(), let connection = await connection(for: server) else {
        return false
      }
      let applied = connection.eventsApplied
      connection.core?.refreshSessions()
      for _ in 0..<40 where connection.eventsApplied == applied {
        do {
          try await Task.sleep(for: .milliseconds(250))
        } catch {
          return false
        }
      }
      await sweep(connection)
      return true
    }

    // MARK: - Actions

    /// A signed-in connection to `serverURL`: a scene's, or one opened with the saved sign-in.
    func connection(for serverURL: String) async -> ConnectionStore? {
      if let connection = connections.connection(for: serverURL) { return connection }
      let key = SupervisionConnections.key(serverURL)
      if let session = headless[key], session.isSignedIn { return session.connection }
      let session = ServerSession.live(keychain: KeychainModeSelection.current())
      headless[key] = session
      await session.signIn.connectNow(serverURL)
      guard session.isSignedIn else {
        headless[key] = nil
        return nil
      }
      return session.connection
    }

    func perform(_ action: SupervisionAction, text: String?, payload: SupervisionPayload) async {
      guard let connection = await connection(for: payload.serverURL) else {
        await post(.failure(.notConnected, payload: payload, sessionTitle: nil))
        return
      }
      let title = connection.sessionList.session(payload.openSessionID)?.title
      do {
        try await SupervisionActionRouter.perform(
          action, text: text, payload: payload, source: connection)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [
          "\(payload.serverURL)/c/\(payload.sessionID)/failure"
        ])
      } catch {
        report("A notification action did not run: \(error.message)")
        await post(.failure(error, payload: payload, sessionTitle: title))
      }
    }

    func report(_ message: String) {
      lastError = message
      logger.error("\(message, privacy: .public)")
    }
  }

  extension PhoneSupervision: UNUserNotificationCenterDelegate {
    /// Shows banners while the app is open; the core already skips the session on screen.
    nonisolated public func userNotificationCenter(
      _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
      withCompletionHandler completionHandler:
        @escaping (UNNotificationPresentationOptions) ->
        Void
    ) {
      completionHandler([.banner, .list, .sound])
    }

    /// Opens the session on a tap, or runs Approve, Deny or Reply. The completion handler is
    /// called on the main thread: UIKit snapshots the app from it.
    nonisolated public func userNotificationCenter(
      _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
      withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
      let identifier = response.actionIdentifier
      let text = (response as? UNTextInputNotificationResponse)?.userText
      let payload = Result { () throws(SupervisionError) in
        try SupervisionPayload(userInfo: response.notification.request.content.userInfo)
      }
      Task { @MainActor in
        await handle(identifier: identifier, text: text, payload: payload)
        completionHandler()
      }
    }
  }

  extension PhoneSupervision {
    func handle(
      identifier: String, text: String?, payload read: Result<SupervisionPayload, SupervisionError>
    ) async {
      let payload: SupervisionPayload
      do {
        payload = try read.get()
      } catch {
        report("Ignored a notification: \(error.message)")
        return
      }
      if identifier == UNNotificationDefaultActionIdentifier {
        pendingOpen = payload
        return
      }
      guard let action = SupervisionAction(rawValue: identifier) else { return }
      await perform(action, text: text, payload: payload)
    }
  }

  // MARK: - Scene

  extension NativeViewContext {
    private enum PhonePairing: NativeContextKey {
      static let defaultValue: (@MainActor () -> PhonePairingActions?)? = nil
    }

    fileprivate var pairingSource: (@MainActor () -> PhonePairingActions?)? {
      get { self[PhonePairing.self] }
      set { self[PhonePairing.self] = newValue }
    }

    /// Reads the current paired Macs, so a disconnect or forgotten route updates open settings.
    public var phonePairingActions: PhonePairingActions? { pairingSource?() }

    /// The scene's sign-in and pairing options, including its current sheet's dismissal action.
    public var phoneAuthOptions: AuthViewOptions {
      var options = AuthViewOptions()
      options.phonePairingActions = phonePairingActions
      options.locale = locale
      options.direction = isRightToLeft ? .rightToLeft : .leftToRight
      options.isEnabled = isEnabled
      options.dismiss = dismiss
      options.openURL = openURL
      return options
    }
  }

  /// Owns notification delivery, pairing and Settings routing for one connected scene.
  @MainActor
  public final class PhoneSupervisionScene {
    private let supervision: PhoneSupervision
    private let selection: NativeValue<SidebarDestination?>
    private let onPair: @MainActor (PhoneRelayLink) -> Void
    private let settings: PhoneSettingsHost
    private let changes = NativeObservation()
    private let preferences = SettingsDefaultsMonitor()
    private var context = NativeViewContext()
    private var session: ServerSession?
    private var last: Notifications?
    private var pendingPairing: URL?
    private var reconnect: NativeView?
    private let workspace = NativeValue.local(true)
    private static let workspaceKey = "omnigent.phone.prefersPairedWorkspace"

    /// Connects the scene’s sidebar selection and pairing handler to phone supervision.
    public init(
      supervision: PhoneSupervision, selection: NativeValue<SidebarDestination?>,
      onPair: @escaping @MainActor (PhoneRelayLink) -> Void
    ) {
      self.supervision = supervision
      self.selection = selection
      self.onPair = onPair
      settings = PhoneSettingsHost(supervision: supervision, connection: nil, selection: selection)
      preferences.watch(.standard) { [weak self] in self?.refreshPreference() }
      refreshPreference()
    }

    private var connection: ConnectionStore? {
      session.flatMap { $0.isSignedIn ? $0.connection : nil }
    }

    /// Publishes settings and pairing commands. A disconnected paired workspace can temporarily
    /// replace the sign-in screen with a prompt to scan a new code.
    public func update(_ context: inout NativeViewContext, session: ServerSession?) -> UIView? {
      self.session = session
      context.pairingSource = { [weak self] in
        guard let self else { return nil }
        return PhoneRelayPairingController.shared.actions(for: self.session) { [weak self] link in
          self?.choosePairedWorkspace(true)
          self?.onPair(link)
        }
      }
      settings.update(&context, connection: connection)
      self.context = context
      observeNotifications()
      if let pendingPairing, context.presentationAnchor?.window != nil {
        openPairingCode(pendingPairing)
      }
      guard session?.signIn.pairedConnect == nil, workspace.value,
        PhoneRelayPairingController.shared.needsScan, connection == nil
      else {
        reconnect = nil
        return nil
      }
      if reconnect == nil { reconnect = reconnectPrompt() }
      return reconnect
    }

    private struct Notifications: Equatable {
      let connection: ObjectIdentifier?
      let allowed: Bool
      let badge: Int
      let pending: Int
      let tapped: SupervisionPayload?
    }

    private func observeNotifications() {
      changes.bind { [session, supervision] in
        let store = session.flatMap { $0.isSignedIn ? $0.connection : nil }
        return Notifications(
          connection: store.map(ObjectIdentifier.init), allowed: supervision.isAllowed,
          badge: store?.notifications?.badgeCount ?? 0,
          pending: store?.notifications?.pending.count ?? 0, tapped: supervision.pendingOpen)
      } update: { [weak self] current in
        self?.notice(current)
      }
    }

    private func notice(_ current: Notifications) {
      let previous = last
      last = current
      if let previous, previous.badge != current.badge {
        Task { [supervision] in await supervision.setBadge(current.badge) }
      }
      guard let connection else { return }
      let changed = previous?.connection != current.connection
      if changed { Task { [supervision] in await supervision.didSignIn(connection) } }
      if changed || previous?.allowed != current.allowed {
        connection.notifications?.setAllowed(current.allowed)
      }
      if current.pending > 0,
        changed || previous?.pending != current.pending || previous?.allowed != current.allowed
      {
        Task { [supervision] in await supervision.deliverPending(from: connection) }
      }
      if changed || previous?.tapped != current.tapped { open() }
    }

    /// Schedules the scene's background check and gives active streams their grace period.
    public func didEnterBackground() {
      if let connection { supervision.didEnterBackground(connection) }
    }

    /// Rechecks permission after the user may have changed it in Settings.
    public func didBecomeActive() {
      if connection != nil { Task { [supervision] in await supervision.refreshAuthorization() } }
      if let pendingPairing { openPairingCode(pendingPairing) }
    }

    private func open() {
      guard let payload = supervision.pendingOpen, let connection, let session,
        let server = connection.supervisedServerURL,
        SupervisionConnections.key(server) == SupervisionConnections.key(payload.serverURL)
      else { return }
      supervision.pendingOpen = nil
      Task { [weak self] in
        let destination = await session.showLinkedSession(payload.openSessionID)
        guard let self, self.session === session, self.connection === connection else { return }
        selection.value = destination
      }
    }

    private func refreshPreference() {
      let preferred = UserDefaults.standard.object(forKey: Self.workspaceKey) as? Bool ?? true
      if workspace.value != preferred { workspace.value = preferred }
    }

    private func choosePairedWorkspace(_ preferred: Bool) {
      workspace.value = preferred
      UserDefaults.standard.set(preferred, forKey: Self.workspaceKey)
    }

    private func reconnectPrompt() -> NativeView {
      let column = NativeStack(spacing: 14, insets: .init(24), alignment: .center)
      column.appendSpace()
      column.append(contentIcon("laptopcomputer", size: 42))
      column.append(context.formHeading("Reconnect to your Mac"))
      column.append(context.formDetail("Scan the sharing code in Omnigent on your signed-in Mac."))
      let scan = ContentAction("Scan Pairing Code", in: context) { [weak self] in self?.scan() }
      scan.configuration = .filled()
      scan.configuration?.title = "Scan Pairing Code"
      column.append(scan.named("scan-pairing-code"))
      column.append(
        ContentAction("Use another connection", in: context) { [weak self] in
          self?.choosePairedWorkspace(false)
        }.named("choose-connection"))
      column.appendSpace()
      return column
    }

    private func scan() {
      context.presentSheet("Scan Pairing Code", showsDone: false) { [weak self] sheet in
        PairingScannerSheet(validator: .app) { [weak self] server in
          self?.choosePairedWorkspace(false)
          self?.session?.signIn.connect(server)
        }.makeView(options: sheet.phoneAuthOptions)
      }
    }

    /// Validates a Camera link and waits for explicit confirmation before connecting.
    public func openPairingCode(_ url: URL) {
      let code: PairingCode
      do {
        code = try PairingCode(parsing: url.absoluteString)
      } catch .notAPairingCode {
        return
      } catch {
        showPairingError(error.message, url: url)
        return
      }
      do {
        let confirmation = try code.confirmation(validator: .app)
        guard session != nil else {
          pendingPairing = url
          return
        }
        let sheet = context.presentSheet("Pairing code", showsDone: false) { [weak self] sheet in
          PairingConfirmationView(
            confirmation: confirmation,
            connect: {
              self?.session?.signIn.connect(confirmation.serverURL)
              sheet.dismiss()
            }, cancel: sheet.dismiss
          ).makeView(options: sheet.phoneAuthOptions)
        }
        pendingPairing = sheet == nil ? url : nil
      } catch {
        showPairingError(error.message, url: url)
      }
    }

    private func showPairingError(_ message: String, url: URL) {
      guard let anchor = context.presentationAnchor, anchor.window != nil else {
        pendingPairing = url
        return
      }
      pendingPairing = nil
      let alert = UIAlertController(title: "Pairing code", message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "OK", style: .cancel))
      anchor.presentFromFront(alert)
    }
  }

  /// Notification permission, delivery controls and any failure reported by the app's coordinator.
  struct PhoneNotificationSettingsView {
    let supervision: PhoneSupervision

    func makeView(in context: NativeViewContext) -> NativeView {
      let form = NativeStack(spacing: 18, insets: .init(16))
      form.append(ObservedContent { permissionSection(in: context) })
      let notify = context.formSection("Notify when")
      notify.append(toggle("Approval requests", .approval, in: context))
      notify.append(toggle("Questions", .question, in: context))
      notify.append(toggle("Finished turns", .completed, in: context))
      notify.append(toggle("Failed turns", .failed, in: context))
      notify.append(
        context.formDetail(
          """
          Approve needs Face ID, Touch ID or your passcode. Omnigent checks that a request \
          is still waiting before it answers. Notifications arrive while Omnigent is open or \
          recently used, and from periodic background checks. Instant alerts while it is \
          closed need server push.
          """))
      form.append(notify)
      form.append(
        ObservedContent {
          guard let error = supervision.lastError else { return nil }
          return context.formSection(
            "Last problem",
            views: [
              context.formDetail(error).named("notifications.last-error")
            ])
        })
      form.attachmentDidChange = { visible in
        if visible { Task { await supervision.refreshAuthorization() } }
      }
      return NativeScrollPane(content: form).named("notification-settings")
    }

    private func permissionSection(in context: NativeViewContext) -> NativeView {
      let section = context.formSection(
        "Permission",
        views: [
          contentLabel(permission, font: context.font(.body))
        ])
      switch supervision.authorization {
      case .notDetermined:
        section.append(
          ContentAction("Allow Notifications", in: context) {
            Task { await supervision.requestAuthorization() }
          }.named("notifications.allow"))
      case .denied:
        section.append(
          ContentAction("Open Settings", in: context) {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
              context.openURL(url)
            }
          })
      default: break
      }
      return section
    }

    private func toggle(
      _ title: String, _ kind: SupervisionKind, in context: NativeViewContext
    ) -> NativeView {
      let enabled = NativeValue(
        get: { supervision.preferences.isEnabled(kind) },
        set: { supervision.preferences.set(kind, enabled: $0) })
      return ContentToggle(
        title, isOn: enabled, identifier: "notifications.\(kind.rawValue)", in: context)
    }

    private var permission: String {
      switch supervision.authorization {
      case .notDetermined: "Not requested"
      case .denied: "Off in Settings"
      case .authorized: "Allowed"
      case .provisional: "Delivered quietly"
      case .ephemeral: "Allowed for now"
      @unknown default: "Unknown"
      }
    }
  }

  // MARK: - Relay Pairing

  /// A confirmed camera scan. The identity changes even when the same code is scanned again.
  public struct ConfirmedPhonePairing: Identifiable, Sendable {
    /// Identifies this confirmation across the app’s windows.
    public let id = UUID()
    /// The encrypted route confirmed by the user.
    public let link: PhoneRelayLink
  }

  /// Shares the origin list with all scenes. Only the camera confirmation holds the scanned link.
  @Observable
  public final class PhoneRelayPairingController {
    /// The pairing registry for all scenes of the app.
    public static let shared = PhoneRelayPairingController()
    private let routes: PhoneRelayRoutes
    private let sessions = NSHashTable<ServerSession>.weakObjects()
    private var confirmed: [String: ConfirmedPhonePairing] = [:]

    /// A pairing available to other scenes of this app until the phone disconnects.
    public func pairing(for url: URL) -> ConfirmedPhonePairing? {
      guard let origin = PhoneRelayLink.origin(for: url), let pairing = confirmed[origin],
        pairing.link.serverURL == url
      else { return nil }
      return pairing
    }

    private var servers: [PairedPhoneServer] = []

    init(routes: PhoneRelayRoutes = .shared) {
      self.routes = routes
      refresh()
    }

    var needsScan: Bool { servers.contains { $0.needsScan } }

    func actions(
      for session: ServerSession?,
      openWorkspace: @escaping @MainActor @Sendable (PhoneRelayLink) -> Void
    ) -> PhonePairingActions {
      if let session { sessions.add(session) }
      return PhonePairingActions(
        servers: servers,
        readCameraCode: { [self] text in
          if text.hasPrefix(PhoneRelayLink.qrPrefix) { throw PairingError.oldMac }
          guard text.hasPrefix(PhoneRelayLink.workspacePrefix) else { return nil }
          let link: PhoneRelayLink
          do {
            link = try PhoneRelayLink(scanned: text)
          } catch PhoneRelayLink.LinkError.unsupportedServer {
            throw ServerURLRejection.unsupportedForMacSharing
          }
          guard let origin = PhoneRelayLink.origin(for: link.serverURL),
            case .valid(let server) = ServerURLValidator.app.check(link.serverURL.absoluteString),
            let normalized = URL(string: server), PhoneRelayLink.origin(for: normalized) == origin
          else { throw PhoneRelayLink.LinkError.invalidLink }
          return ScannedPhoneRelay(host: link.host, origin: origin, serverURL: server) {
            try self.routes.install(link)
            self.confirmed[origin] = ConfirmedPhonePairing(link: link)
            session?.signIn.leaveForPairedWorkspace()
            self.refresh()
            openWorkspace(link)
          }
        },
        disconnect: { [self] origin in
          disconnect(origin)
        },
        forget: { [self] origin in
          guard let url = URL(string: origin) else { return }
          disconnect(origin)
          routes.forget(serverURL: url)
          refresh()
        })
    }

    func disconnectPairedSession(_ connection: ConnectionStore) -> Bool {
      guard let scene = sessions.allObjects.first(where: { $0.connection === connection }),
        let disconnect = scene.signIn.pairedDisconnect
      else { return false }
      disconnect()
      return true
    }

    /// Ends sharing for every window using this origin.
    public func disconnect(_ origin: String) {
      guard let url = URL(string: origin) else { return }
      confirmed[origin] = nil
      routes.disconnect(serverURL: url)
      for session in sessions.allObjects {
        let connection = session.connection
        let address =
          connection.supervisedServerURL ?? connection.state.serverURL
          ?? session.signIn.lastServerUrl
        if let address, let server = URL(string: address),
          PhoneRelayLink.origin(for: server) == origin
        {
          connection.disconnect()
        }
      }
      refresh()
    }

    private enum PairingError: LocalizedError {
      case oldMac
      var errorDescription: String? {
        "Update Omnigent on the Mac and start sharing its signed-in workspace."
      }
    }

    private func refresh() {
      servers = routes.pairedServerURLs.map { url in
        PairedPhoneServer(
          origin: url.absoluteString, needsScan: routes.requiresPairing(serverURL: url))
      }
    }
  }

  // MARK: - Paired Session

  extension ServerSession {
    /// Creates the ordinary app session with each transport bound to this camera confirmation.
    public static func paired(_ pairing: ConfirmedPhonePairing) -> ServerSession {
      let link = pairing.link
      var config = HostConfig.app
      config.cacheDirectory = nil
      let connection = ConnectionStore(services: .pairedWorkspace(link), config: config)
      let session = ServerSession(
        connection: connection, pairedSandbox: PairedSandboxChrome(link: link))
      session.signIn.pairedConnect = { [weak connection, weak session] url in
        guard url == link.serverURL.absoluteString,
          PhoneRelayPairingController.shared.pairing(for: link.serverURL)?.id == pairing.id,
          let core = connection?.core
        else { throw CoreError.InvalidState(message: "Scan the current sharing code on your Mac.") }
        let reply: PairedWorkspaceReply
        do {
          reply = try await PhoneRelayRoutes.shared.workspaceRequest(.identity, through: link)
        } catch {
          try Task.checkCancellation()
          switch TransportErrorMapping.map(error) {
          case .Offline(let message): throw CoreError.Transport(kind: .offline, message: message)
          case .Tls(let message): throw CoreError.Transport(kind: .tls, message: message)
          default:
            throw CoreError.Transport(
              kind: .other,
              message: "The Mac stopped responding. Check that it’s still sharing and retry.")
          }
        }
        guard case .identity(let identity) = reply,
          identity.connectedServer.baseUrl == link.serverURL.absoluteString
        else {
          throw CoreError.InvalidState(
            message: "Start sharing from the updated Mac app and scan its code.")
        }
        try Task.checkCancellation()
        session?.sandboxChromeProvider = identity.sandboxChromeProvider
        return try await core.connectPairedWorkspace(server: identity.connectedServer)
      }
      session.signIn.pairedDisconnect = {
        guard let origin = PhoneRelayLink.origin(for: link.serverURL),
          PhoneRelayPairingController.shared.pairing(for: link.serverURL)?.id == pairing.id
        else { return }
        PhoneRelayPairingController.shared.disconnect(origin)
      }
      return session
    }
  }
#endif
