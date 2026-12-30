public import Foundation
public import OmnigentStores

#if os(macOS)
  import OmnigentCoreFFI
  public import OmnigentServices
  import UserNotifications
#else
  import BackgroundTasks
  import OSLog
  public import Observation
  public import OmnigentAuthUI
  import OmnigentCoreFFI
  public import OmnigentPlatform
  import OmnigentServices
  public import OmnigentUIComponents
  public import UIKit
  public import UserNotifications
#endif
/// The signed-in connections of the app's windows and scenes, by server.
@MainActor public final class SupervisionConnections {
  /// The app's registry.
  public static let shared = SupervisionConnections()
  private struct Entry { weak var connection: ConnectionStore? }
  private struct WebHostEntry {
    weak var connection: ConnectionStore?
    let host: EmbeddedWebPagesHost
  }
  private var entries: [String: Entry] = [:]
  private var webHosts: [ObjectIdentifier: WebHostEntry] = [:]
  private var registrationObservers: [ObjectIdentifier: @MainActor (String) -> Void] = [:]
  /// Creates an empty registry.
  public init() {}
  /// Records that `connection` is signed in to its server.
  public func register(_ connection: ConnectionStore) {
    guard let server = connection.supervisedServerURL else { return }
    let key = Self.key(server)
    entries = entries.filter { $0.value.connection != nil && $0.value.connection !== connection }
    entries[key] = Entry(connection: connection)
    for observer in registrationObservers.values { observer(key) }
  }
  func observeRegistrations(owner: AnyObject, _ handler: @escaping @MainActor (String) -> Void) {
    registrationObservers[ObjectIdentifier(owner)] = handler
  }
  func stopObservingRegistrations(owner: AnyObject) {
    registrationObservers.removeValue(forKey: ObjectIdentifier(owner))
  }
  /// Associates a session's `EmbeddedWebPagesHost` with its `ConnectionStore` so Settings reuses it.
  func registerWebPages(_ host: EmbeddedWebPagesHost, for connection: ConnectionStore) {
    pruneWebHosts()
    webHosts[ObjectIdentifier(connection)] = WebHostEntry(connection: connection, host: host)
  }
  /// Returns an existing `EmbeddedWebPagesHost` registered for `connection`, if any.
  func existingWebPages(for connection: ConnectionStore) -> EmbeddedWebPagesHost? {
    pruneWebHosts()
    return webHosts[ObjectIdentifier(connection)]?.host
  }
  /// Returns the shared `EmbeddedWebPagesHost` for `connection`, creating one lazily if needed.
  func webPages(for connection: ConnectionStore) -> EmbeddedWebPagesHost {
    if let existing = existingWebPages(for: connection) { return existing }
    let created = EmbeddedWebPagesHost(connection: connection)
    webHosts[ObjectIdentifier(connection)] = WebHostEntry(connection: connection, host: created)
    return created
  }
  private func pruneWebHosts() {
    webHosts = webHosts.filter { $0.value.connection != nil }
  }
  /// The signed-in connection to `serverURL`, if a window or scene has one.
  public func connection(for serverURL: String) -> ConnectionStore? {
    guard let connection = entries[Self.key(serverURL)]?.connection,
      let server = connection.supervisedServerURL, Self.key(server) == Self.key(serverURL)
    else { return nil }
    return connection
  }
  /// The servers with a signed-in connection, for the pairing code.
  public var serverURLs: [String] {
    entries.values.compactMap { $0.connection?.supervisedServerURL }.sorted()
  }
  /// The signed-in connections, one per server, by server URL; for Settings' server picker.
  public var connections: [ConnectionStore] {
    entries.keys.sorted().compactMap { connection(for: $0) }
  }
  /// ``connections``, registering `scene` first if it is signed in and not yet registered.
  public func connections(including scene: ConnectionStore?) -> [ConnectionStore] {
    if let scene, let server = scene.supervisedServerURL, connection(for: server) == nil {
      register(scene)
    }
    return connections
  }
  static func key(_ serverURL: String) -> String { normalizedServerURL(serverURL) }
}
enum SupervisionNotificationCategories {
  static var all: Set<UNNotificationCategory> {
    Set(
      SupervisionCategory.allCases.map { category in
        UNNotificationCategory(
          identifier: category.rawValue,
          actions: category.actions.map { action(for: $0, in: category) }, intentIdentifiers: [],
          hiddenPreviewsBodyPlaceholder: "Omnigent request", options: [])
      })
  }
  static func action(for action: SupervisionAction, in category: SupervisionCategory)
    -> UNNotificationAction
  {
    switch action {
    case .approve:
      UNNotificationAction(
        identifier: action.rawValue, title: "Approve", options: [.authenticationRequired],
        icon: UNNotificationActionIcon(systemImageName: "checkmark"))
    case .deny:
      UNNotificationAction(
        identifier: action.rawValue, title: "Deny", options: [.destructive],
        icon: UNNotificationActionIcon(systemImageName: "xmark"))
    case .reply:
      UNTextInputNotificationAction(
        identifier: action.rawValue, title: "Reply", options: [],
        icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
        textInputButtonTitle: "Send",
        textInputPlaceholder: category == .question
          ? "An option, its number, or your answer" : "Tell the agent what to do instead")
    }
  }
}
#if os(macOS)
  extension SupervisionConnections {
    /// Shares the selected window's live account until it disconnects or changes.
    public func phoneWorkspace(for url: URL) -> MacPhoneRelay.Workspace? {
      guard let connection = connection(for: url.absoluteString),
        let account = connection.connectedServer, account.baseUrl == url.absoluteString,
        let core = connection.core,
        // The window may still be showing a cached account after the live connection closed.
        let generation = try? core.pairedWorkspaceGeneration(accountId: account.accountId)
      else { return nil }
      let signedIn = connection.signedInGeneration
      let available: @MainActor () -> Bool = { [weak connection] in
        guard let connection, connection.signedInGeneration == signedIn,
          connection.connectedServer == account
        else { return false }
        return (try? core.pairedWorkspaceGeneration(accountId: account.accountId)) == generation
      }
      let chrome = MacSandboxChrome.installed(core: core)
      return MacPhoneRelay.Workspace(
        available: available, sandbox: chrome.map { ($0, account.accountId) },
        authorize: { kind, request in
          guard available() else { throw CoreError.InvalidState(message: "Mac sharing ended.") }
          let coreKind: PairedRequestKind =
            kind == .http ? .http : kind == .events ? .eventStream : .webSocket
          return try core.preparePairedWorkspaceRequest(
            accountId: account.accountId, generation: generation, kind: coreKind, request: request)
        },
        handle: { request in
          guard available() else {
            return .unavailable("Start sharing again on the signed-in Mac.")
          }
          switch request {
          case .identity:
            return .identity(
              PairedWorkspaceIdentity(server: account, sandboxChromeProvider: chrome?.provider))
          case .transport, .sandboxChrome:
            return .unavailable("This request needs a workspace transport.")
          case .sessions, .conversation, .send:
            return .unavailable("Update Omnigent on your phone to open the shared workspace.")
          }
        })
    }
  }
#else
  /// Phone supervision without server push.
  @Observable public final class PhoneSupervision: NSObject {
    /// The `BGTaskSchedulerPermittedIdentifiers` entry.
    public static let refreshTaskIdentifier = "ai.omnigent.attention-refresh"
    static let backgroundGrace: Duration = .seconds(25)
    static let refreshInterval: TimeInterval = 15 * 60
    static let ledgerKey = "omnigent.supervision.ledger"
    /// Which kinds notify.
    public let preferences: SupervisionPreferences
    /// The notification permission, as last read.
    public private(set) var authorization: UNAuthorizationStatus = .notDetermined
    /// The last failure, for Settings › Notifications.
    public private(set) var lastError: String?
    var pendingOpen: SupervisionPayload?
    /// The server the app last used, for a poll with no scene.
    @ObservationIgnored public var lastServerURL: () -> String? = { nil }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let connections: SupervisionConnections
    @ObservationIgnored private var ledger: SupervisionLedger
    @ObservationIgnored private var headless: [String: ServerSession] = [:]
    @ObservationIgnored private var headlessUses: [String: Int] = [:]
    @ObservationIgnored private var backgroundGrace: BackgroundGrace?
    @ObservationIgnored private let logger = Logger(
      subsystem: "ai.omnigent.ios", category: "supervision")
    /// Creates the coordinator.
    public init(defaults: UserDefaults = .standard, connections: SupervisionConnections = .shared) {
      (self.defaults, self.connections) = (defaults, connections)
      preferences = SupervisionPreferences(defaults: defaults)
      ledger = SupervisionLedger(entries: defaults.stringArray(forKey: Self.ledgerKey) ?? [])
      super.init()
      connections.observeRegistrations(owner: self) { [weak self] key in
        self?.evictHeadless(key: key)
      }
    }
    isolated deinit {
      connections.stopObservingRegistrations(owner: self)
      cancelBackgroundGrace()
      for session in headless.values { session.connection.disconnect() }
      headless.removeAll()
    }
    /// Becomes the notification delegate, registers the categories and the refresh task.
    public func install() {
      let center = UNUserNotificationCenter.current()
      center.delegate = self
      center.setNotificationCategories(SupervisionNotificationCategories.all)
      if !BGTaskScheduler.shared.register(
        forTaskWithIdentifier: Self.refreshTaskIdentifier, using: .main,
        launchHandler: { [weak self] task in
          MainActor.assumeIsolated {
            let completion = BackgroundRefreshCompletion(task)
            guard let self else {
              completion.finish(success: false)
              return
            }
            self.scheduleRefresh()
            let work = Task { [weak self] in await self?.poll() ?? false }
            task.expirationHandler = {
              work.cancel()
              MainActor.assumeIsolated { completion.finish(success: false) }
            }
            Task { completion.finish(success: await work.value) }
          }
        })
      {
        report("The background refresh task is not permitted by Info.plist.")
      }
      Task { await refreshAuthorization() }
    }
    /// Re-reads the permission.
    public func refreshAuthorization() async {
      // The completion form: only the Sendable status crosses back to the main actor.
      authorization = await withCheckedContinuation { continuation in
        UNUserNotificationCenter.current().getNotificationSettings {
          continuation.resume(returning: $0.authorizationStatus)
        }
      }
      logger.notice("Notification permission: \(self.authorization.rawValue, privacy: .public)")
    }
    func didSignIn(_ connection: ConnectionStore) async {
      connections.register(connection)
      logger.notice("Supervising a signed-in connection")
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
        let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [
          .alert, .sound, .badge,
        ])
        logger.notice("Notification permission granted: \(granted, privacy: .public)")
      } catch {
        report("Notification permission could not be requested: \(error.localizedDescription)")
      }
      await refreshAuthorization()
    }
    /// Whether notifications may be shown.
    public var isAllowed: Bool { [.authorized, .provisional, .ephemeral].contains(authorization) }
    func deliverPending(from connection: ConnectionStore) async {
      guard let notifications = connection.notifications, isAllowed,
        let server = connection.supervisedServerURL
      else { return }
      for notification in notifications.take() {
        switch notification.kind {
        case .approval: await notifyDecisions(in: [notification.sessionId], connection: connection)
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
    /// Notifies every request the connection's sessions wait on and that was not notified yet.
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
        do {
          let contents = try await SupervisionNotifier.decisions(
            in: sessionID, openSessionID: sessionID,
            sessionTitle: connection.sessionList.session(sessionID)?.title, source: connection,
            isEnabled: preferences.isEnabled)
          for content in contents where ledger.admit(content) {
            if !(await post(content)) { ledger.forget(content) }
          }
        } catch { report("Could not read the requests of a session: \(error.message)") }
      }
      defaults.set(ledger.entries, forKey: Self.ledgerKey)
    }
    @discardableResult private func post(_ content: SupervisionContent) async -> Bool {
      let note = UNMutableNotificationContent()
      (note.title, note.body, note.sound) = (content.title, content.body, .default)
      (note.interruptionLevel, note.threadIdentifier) = (.active, content.threadIdentifier)
      note.categoryIdentifier = content.category.rawValue
      note.userInfo = content.payload.userInfo
      note.targetContentIdentifier = content.payload.openSessionID
      do {
        try await UNUserNotificationCenter.current().add(
          UNNotificationRequest(identifier: content.identifier, content: note, trigger: nil))
        logger.notice("Posted a \(content.category.rawValue, privacy: .public) notification")
        return true
      } catch {
        report("A notification could not be shown: \(error.localizedDescription)")
        return false
      }
    }
    /// Mirrors the attention badge on the app icon.
    public func setBadge(_ count: Int) async {
      do { try await UNUserNotificationCenter.current().setBadgeCount(count) } catch {
        report("The app badge could not be set: \(error.localizedDescription)")
      }
    }
    /// The scene went to the background.
    public func didEnterBackground(_ connection: ConnectionStore) {
      scheduleRefresh()
      cancelBackgroundGrace()
      let grace = BackgroundGrace()
      guard
        grace.begin(
          name: "Omnigent attention",
          onExpire: { [weak self, weak grace] in
            if let grace, self?.backgroundGrace === grace { self?.backgroundGrace = nil }
          })
      else { return }
      backgroundGrace = grace
      grace.work = Task { [weak self, weak grace] in
        defer {
          grace?.end()
          if let grace, self?.backgroundGrace === grace { self?.backgroundGrace = nil }
        }
        guard let self, !Task.isCancelled else { return }
        await sweep(connection)
        guard !Task.isCancelled, (try? await Task.sleep(for: Self.backgroundGrace)) != nil else {
          return
        }
        guard !Task.isCancelled else { return }
        await deliverPending(from: connection)
      }
    }
    /// The scene became active again; cancels any pending background grace task.
    public func didBecomeActive() {
      cancelBackgroundGrace()
    }
    private func cancelBackgroundGrace() {
      guard let active = backgroundGrace else { return }
      backgroundGrace = nil
      active.cancel()
    }
    func scheduleRefresh() {
      let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskIdentifier)
      request.earliestBeginDate = Date(timeIntervalSinceNow: Self.refreshInterval)
      do { try BGTaskScheduler.shared.submit(request) } catch {
        report("The background refresh could not be scheduled: \(error.localizedDescription)")
      }
    }
    func poll() async -> Bool {
      guard let server = lastServerURL() else { return false }
      let key = SupervisionConnections.key(server)
      headlessUses[key, default: 0] += 1
      defer { releaseHeadless(key: key) }
      guard let connection = await connection(for: server) else { return false }
      let applied = connection.eventsApplied
      connection.core?.refreshSessions()
      for _ in 0..<40 where connection.eventsApplied == applied {
        guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return false }
      }
      await sweep(connection)
      return true
    }
    func connection(for serverURL: String) async -> ConnectionStore? {
      if let connection = connections.connection(for: serverURL) { return connection }
      let key = SupervisionConnections.key(serverURL)
      if let session = headless[key], session.isSignedIn { return session.connection }
      let session = ServerSession.live(keychain: KeychainModeSelection.current())
      if let replaced = headless.updateValue(session, forKey: key), replaced !== session {
        replaced.connection.disconnect()
      }
      await session.signIn.connectNow(serverURL)
      if let foreground = connections.connection(for: serverURL) {
        if headless[key] === session { headless.removeValue(forKey: key) }
        session.connection.disconnect()
        return foreground
      }
      guard headless[key] === session, session.isSignedIn else {
        if headless[key] === session { headless.removeValue(forKey: key) }
        session.connection.disconnect()
        return headless[key]?.isSignedIn == true ? headless[key]?.connection : nil
      }
      return session.connection
    }
    private func releaseHeadless(key: String) {
      let remaining = (headlessUses[key] ?? 1) - 1
      if remaining <= 0 {
        headlessUses.removeValue(forKey: key)
        evictHeadless(key: key)
      } else {
        headlessUses[key] = remaining
      }
    }
    private func evictHeadless(key: String) {
      guard let session = headless.removeValue(forKey: key) else { return }
      session.connection.disconnect()
    }
    func perform(_ action: SupervisionAction, text: String?, payload: SupervisionPayload) async {
      let key = SupervisionConnections.key(payload.serverURL)
      headlessUses[key, default: 0] += 1
      defer { releaseHeadless(key: key) }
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
    func handle(
      identifier: String, text: String?, payload read: Result<SupervisionPayload, SupervisionError>
    ) async {
      let payload: SupervisionPayload
      do { payload = try read.get() } catch {
        report("Ignored a notification: \(error.message)")
        return
      }
      if identifier == UNNotificationDefaultActionIdentifier {
        pendingOpen = payload
        return
      }
      if let action = SupervisionAction(rawValue: identifier) {
        await perform(action, text: text, payload: payload)
      }
    }
    func report(_ message: String) {
      lastError = message
      logger.error("\(message, privacy: .public)")
    }
  }
  private final class BackgroundGrace {
    private let application: UIApplication
    private var taskID: UIBackgroundTaskIdentifier = .invalid
    private var ended = false
    private var onExpire: (@MainActor () -> Void)?
    var work: Task<Void, Never>?

    init(application: UIApplication = .shared) {
      self.application = application
    }

    func begin(name: String, onExpire: @escaping @MainActor () -> Void = {}) -> Bool {
      self.onExpire = onExpire
      taskID = application.beginBackgroundTask(withName: name) { [self] in
        let expire = self.onExpire
        cancel()
        expire?()
      }
      if taskID == .invalid { self.onExpire = nil }
      return taskID != .invalid
    }

    func end() {
      guard !ended else { return }
      ended = true
      onExpire = nil
      let id = taskID
      taskID = .invalid
      if id != .invalid { application.endBackgroundTask(id) }
    }

    func cancel() {
      work?.cancel()
      work = nil
      end()
    }
  }
  private final class BackgroundRefreshCompletion {
    private let task: BGTask
    private var completed = false

    init(_ task: BGTask) {
      self.task = task
    }

    func finish(success: Bool) {
      guard !completed else { return }
      completed = true
      task.setTaskCompleted(success: success)
    }
  }
  extension PhoneSupervision: UNUserNotificationCenterDelegate {
    /// Shows banners while the app is open; the core already skips the session on screen.
    nonisolated public func userNotificationCenter(
      _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
      withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) { completionHandler([.banner, .list, .sound]) }
    /// Opens the session on a tap, or runs Approve, Deny or Reply.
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
    var phoneAuthOptions: AuthViewOptions {
      var options = AuthViewOptions()
      (options.phonePairingActions, options.locale) = (phonePairingActions, locale)
      (options.isEnabled, options.dismiss, options.openURL) = (isEnabled, dismiss, openURL)
      options.direction = isRightToLeft ? .rightToLeft : .leftToRight
      return options
    }
  }
  /// Owns notification delivery, pairing and Settings routing for one connected scene.
  @MainActor public final class PhoneSupervisionScene {
    private let supervision: PhoneSupervision
    private let selection: NativeValue<NavTarget?>
    private let onPair: @MainActor (PhoneRelayLink) -> Void
    private let settings: PhoneSettingsHost
    private let (changes, preferences) = (Watch(), SettingsDefaultsMonitor())
    private let workspace = NativeValue.local(true)
    private var context = ViewContext()
    private var (session, last): (ServerSession?, Notifications?) = (nil, nil)
    private var (pendingPairing, reconnect): (URL?, NativeView?) = (nil, nil)
    private static let workspaceKey = "omnigent.phone.prefersPairedWorkspace"
    /// Connects the scene’s sidebar selection and pairing handler to phone supervision.
    public init(
      supervision: PhoneSupervision, selection: NativeValue<SidebarDestination?>,
      onPair: @escaping @MainActor (PhoneRelayLink) -> Void
    ) {
      (self.supervision, self.selection, self.onPair) = (supervision, selection, onPair)
      settings = PhoneSettingsHost(supervision: supervision, connection: nil, selection: selection)
      preferences.watch(.standard) { [weak self] in self?.refreshPreference() }
      refreshPreference()
    }
    private var connection: ConnectionStore? {
      session.flatMap { $0.isSignedIn ? $0.connection : nil }
    }
    /// Whether the pairing reconnect screen should currently replace the workspace.
    public func showsReconnect(for session: ServerSession?) -> Bool {
      let conn = session.flatMap { $0.isSignedIn ? $0.connection : nil }
      return session?.signIn.pairedConnect == nil && workspace.value
        && PhoneRelayPairingController.shared.needsScan && conn == nil
    }
    /// Publishes settings and pairing commands.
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
      changes.bind(
        { [session, supervision] in
          let store = session.flatMap { $0.isSignedIn ? $0.connection : nil }
          return Notifications(
            connection: store.map(ObjectIdentifier.init), allowed: supervision.isAllowed,
            badge: store?.notifications?.badgeCount ?? 0,
            pending: store?.notifications?.pending.count ?? 0, tapped: supervision.pendingOpen)
        },
        update: { [weak self] current in
          guard let self else { return }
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
        })
      if let pendingPairing, context.presentationAnchor?.window != nil {
        openPairingCode(pendingPairing)
      }
      guard session?.signIn.pairedConnect == nil, workspace.value,
        PhoneRelayPairingController.shared.needsScan, connection == nil
      else {
        reconnect = nil
        return nil
      }
      if reconnect == nil {
        let scan = ContentAction("Scan Pairing Code", in: context) { [weak self] in
          self?.context.presentSheet("Scan Pairing Code", showsDone: false) { [weak self] sheet in
            PairingScannerSheet(validator: .app) { [weak self] server in
              self?.choosePairedWorkspace(false)
              self?.session?.signIn.connect(server)
            }.makeView(options: sheet.phoneAuthOptions)
          }
        }
        scan.configuration = .filled()
        scan.configuration?.title = "Scan Pairing Code"
        reconnect = NativeStack.centered(
          spacing: 14, insets: .init(24),
          views: [
            contentIcon("laptopcomputer", size: 42), context.formHeading("Reconnect to your Mac"),
            context.formDetail("Scan the sharing code in Omnigent on your signed-in Mac."),
            scan.named("scan-pairing-code"),
            ContentAction("Use another connection", in: context) { [weak self] in
              self?.choosePairedWorkspace(false)
            }.named("choose-connection"),
          ])
      }
      return reconnect
    }
    private struct Notifications: Equatable {
      let connection: ObjectIdentifier?
      let allowed: Bool
      let badge, pending: Int
      let tapped: SupervisionPayload?
    }
    /// Schedules the scene's background check and gives active streams their grace period.
    public func didEnterBackground() {
      if let connection { supervision.didEnterBackground(connection) }
    }
    /// Rechecks permission after the user may have changed it in Settings.
    public func didBecomeActive() {
      supervision.didBecomeActive()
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
    /// Validates a Camera link and waits for explicit confirmation before connecting.
    public func openPairingCode(_ url: URL) {
      let confirmation: PairingConfirmation
      do {
        confirmation = try PairingCode(parsing: url.absoluteString).confirmation(validator: .app)
      } catch .notAPairingCode { return } catch {
        pendingPairing = context.acknowledge("Pairing code", message: error.message) ? nil : url
        return
      }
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
    }
  }
  struct PhoneNotificationSettingsView {
    let supervision: PhoneSupervision
    func makeView(in context: ViewContext) -> NativeView {
      let form = NativeStack(spacing: 18, insets: .init(16))
      form.append(
        ObservedContent {
          let status =
            switch supervision.authorization {
            case .notDetermined: "Not requested"
            case .denied: "Off in Settings"
            case .authorized: "Allowed"
            case .provisional: "Delivered quietly"
            case .ephemeral: "Allowed for now"
            @unknown default: "Unknown"
            }
          let section = context.formSection(
            "Permission", views: [contentLabel(status, font: context.font(.body))])
          if supervision.authorization == .notDetermined {
            section.append(
              ContentAction(
                "Allow Notifications", in: context,
                action: asyncAction(supervision.requestAuthorization)
              ).named("notifications.allow"))
          } else if supervision.authorization == .denied {
            section.append(
              ContentAction("Open Settings", in: context) {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                  context.openURL(url)
                }
              })
          }
          return section
        })
      let kinds: [(String, SupervisionKind)] = [
        ("Approval requests", .approval), ("Questions", .question), ("Finished turns", .completed),
        ("Failed turns", .failed),
      ]
      form.append(
        context.formSection(
          "Notify when",
          views: kinds.map { title, kind in
            ContentToggle(
              title,
              isOn: NativeValue(
                get: { supervision.preferences.isEnabled(kind) },
                set: { supervision.preferences.set(kind, enabled: $0) }),
              identifier: "notifications.\(kind.rawValue)", in: context)
          } + [
            context.formDetail(
              "Approve needs Face ID, Touch ID or your passcode. Omnigent checks that a request "
                + "is still waiting before it answers. Notifications arrive while Omnigent is open "
                + "or recently used, and from periodic background checks. Instant alerts while it "
                + "is closed need server push.")
          ]))
      form.append(
        ObservedContent {
          supervision.lastError.map {
            context.formSection(
              "Last problem", views: [context.formDetail($0).named("notifications.last-error")])
          }
        })
      form.attachmentDidChange = { if $0 { Task { await supervision.refreshAuthorization() } } }
      return NativeScrollPane(content: form).named("notification-settings")
    }
  }
  /// A confirmed camera scan. The identity changes even when the same code is scanned again.
  public struct ConfirmedPhonePairing: Identifiable, Sendable {
    /// Identifies this confirmation across the app’s windows.
    public let id = UUID()
    /// The encrypted route confirmed by the user.
    public let link: PhoneRelayLink
  }
  /// Shares the origin list with all scenes. Only the camera confirmation holds the scanned link.
  @Observable public final class PhoneRelayPairingController {
    /// The pairing registry for all scenes of the app.
    public static let shared = PhoneRelayPairingController()
    private let routes: PhoneRelayRoutes
    private let sessions = NSHashTable<ServerSession>.weakObjects()
    private var confirmed: [String: ConfirmedPhonePairing] = [:]
    private var servers: [PairedPhoneServer] = []
    /// A pairing available to other scenes of this app until the phone disconnects.
    public func pairing(for url: URL) -> ConfirmedPhonePairing? {
      guard let origin = PhoneRelayLink.origin(for: url), let pairing = confirmed[origin],
        pairing.link.serverURL == url
      else { return nil }
      return pairing
    }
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
          do { link = try PhoneRelayLink(scanned: text) } catch PhoneRelayLink.LinkError
            .unsupportedServer
          { throw ServerURLRejection.unsupportedForMacSharing }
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
        }, disconnect: disconnect,
        forget: { [self] origin in
          guard let url = URL(string: origin) else { return }
          disconnect(origin)
          routes.forget(serverURL: url)
          refresh()
        })
    }
    func isPairedSession(_ connection: ConnectionStore) -> Bool {
      sessions.allObjects.first(where: { $0.connection === connection })?.signIn.pairedDisconnect
        != nil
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
      servers = routes.pairedServerURLs.map {
        PairedPhoneServer(
          origin: $0.absoluteString, needsScan: routes.requiresPairing(serverURL: $0))
      }
    }
  }
  extension ServerSession {
    /// Creates the ordinary app session with each transport bound to this camera confirmation.
    public static func paired(_ pairing: ConfirmedPhonePairing) -> ServerSession {
      let link = pairing.link
      var config = HostConfig.app
      config.cacheDirectory = nil
      let connection = ConnectionStore(services: .pairedWorkspace(link), config: config)
      let session = ServerSession(
        connection: connection, pairedSandbox: PairedSandboxChrome(link: link))
      let isCurrentPairing: @MainActor () -> Bool = {
        PhoneRelayPairingController.shared.pairing(for: link.serverURL)?.id == pairing.id
      }
      session.signIn.pairedConnect = { [weak connection, weak session] url in
        guard url == link.serverURL.absoluteString, isCurrentPairing(), let core = connection?.core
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
        if isCurrentPairing(), let origin = PhoneRelayLink.origin(for: link.serverURL) {
          PhoneRelayPairingController.shared.disconnect(origin)
        }
      }
      return session
    }
  }
#endif
