#if os(macOS)
  public import Foundation
  import LocalAuthentication
  public import Observation
  public import OmnigentCoreFFI
  public import OmnigentDesktop
  import OmnigentPlatform
  public import OmnigentStores

  // MARK: - Desktop Attention

  /// Hands the notifications the core decided on (`NotificationsStore`) to the desktop's
  /// notification center, which applies the user's preferences, suppresses the conversation the
  /// user is looking at, and posts.
  public enum DesktopAttention {
    /// The desktop event for a core notification.
    public static func event(
      for notification: AttentionNotification, serverURL: URL, sessionTitle: String?
    ) throws(ServerOriginError) -> DesktopNotificationEvent {
      let kind: DesktopNotificationEvent.Kind =
        switch notification.kind {
        case .approval: .elicitation
        case .completed: .turnFinished
        case .failed: .turnFailed
        }
      return DesktopNotificationEvent(
        kind: kind, origin: try ServerOrigin(url: serverURL), serverURL: serverURL,
        sessionID: notification.sessionId,
        title: notification.title ?? sessionTitle ?? "Omnigent", body: notification.body)
    }

    @MainActor static var ledger = SupervisionLedger()

    /// Posts every pending notification of `notifications`.
    public static func deliverPending(
      _ notifications: NotificationsStore, list: SessionListStore, serverURL: URL,
      desktop: DesktopController, source: (any SupervisionDecisionSource)? = nil
    ) async {
      let (taken, failures) = await notifications.takeWithReplyPreviews()
      // Those turn ends still notify, with the default body.
      for failure in failures {
        desktop.onIssue(.supervision("Reply preview not read: \(failure.message)"))
      }
      for notification in taken {
        let event: DesktopNotificationEvent
        do {
          event = try Self.event(
            for: notification, serverURL: serverURL,
            sessionTitle: list.session(notification.sessionId)?.title)
        } catch {
          desktop.onIssue(.invalidServerURL(serverURL, error))
          continue
        }
        if notification.kind == .approval, let source, let sessionID = event.sessionID {
          do {
            let events = try await actionableEvents(
              for: event, sessionID: sessionID,
              sessionTitle: list.session(notification.sessionId)?.title, source: source)
            for actionable in events { await post(actionable, desktop: desktop) }
            continue
          } catch {
            // The plain notification still goes out; only its buttons are lost.
            desktop.onIssue(.supervision("Requests of \(sessionID) not read: \(error.message)"))
          }
        }
        await post(event, desktop: desktop)
      }
    }

    static func actionableEvents(
      for event: DesktopNotificationEvent, sessionID: String, sessionTitle: String?,
      source: any SupervisionDecisionSource
    ) async throws(SupervisionError) -> [DesktopNotificationEvent] {
      let contents = try await SupervisionNotifier.decisions(
        in: sessionID, openSessionID: sessionID, sessionTitle: sessionTitle ?? event.title,
        source: source, isEnabled: { _ in true })
      return contents.filter { ledger.admit($0) }.map { content in
        var actionable = event
        actionable.title = content.title
        actionable.body = content.body
        actionable.actions = NotificationActions(
          categoryIdentifier: content.category.rawValue, identifier: content.identifier,
          context: content.payload.context)
        return actionable
      }
    }

    /// The notification for a host that went offline.
    public static func event(
      hostWentOffline host: HostWentOffline, serverURL: URL
    ) throws(ServerOriginError) -> DesktopNotificationEvent {
      DesktopNotificationEvent(
        kind: .runnerOffline(runnerID: host.hostID), origin: try ServerOrigin(url: serverURL),
        serverURL: serverURL, sessionID: nil, title: "\(host.name) went offline",
        body: "Sessions on this host pause until it reconnects.")
    }

    static func deliverHostsWentOffline(
      _ connection: ConnectionStore, serverURL: URL, desktop: DesktopController
    ) async {
      for host in connection.notifications?.offlineHosts.take() ?? [] {
        do {
          await post(try event(hostWentOffline: host, serverURL: serverURL), desktop: desktop)
        } catch {
          desktop.onIssue(.invalidServerURL(serverURL, error))
        }
      }
    }

    static func post(_ event: DesktopNotificationEvent, desktop: DesktopController) async {
      do { try await desktop.notifications.post(event) } catch {
        desktop.onIssue(.notificationFailed(error))
      }
    }
  }

  /// Scoped to one mounted server window. Message traffic only rechecks the pending queues.
  @MainActor public final class DesktopAttentionMonitor {
    private let signIn = NativeObservation()
    private let permission = NativeObservation()
    private let pending = NativeObservation()
    private let offline = NativeObservation()

    private struct Queue: Equatable {
      let store: ObjectIdentifier?
      let server: URL?
      let pendingCount: Int
    }

    private struct Access: Equatable {
      let store: ObjectIdentifier?
      let allowed: Bool
    }

    /// Starts observing the connection and current binding of one workspace.
    public init(
      _ connection: ConnectionStore, serverURL: @escaping @MainActor () -> URL?,
      desktop: DesktopController
    ) {
      signIn.bind {
        connection.isSignedIn
      } update: { signedIn in
        if signedIn { SupervisionConnections.shared.register(connection) }
      }
      permission.bind {
        let auth = desktop.notifications.authorization
        return Access(
          store: connection.notifications.map(ObjectIdentifier.init),
          allowed: auth == .authorized || auth == .provisional)
      } update: {
        connection.notifications?.setAllowed($0.allowed)
      }
      Self.observeQueue(
        pending, connection: connection, serverURL: serverURL, count: { $0?.pending.count ?? 0 },
        deliver: { notifications, server in
          await DesktopAttention.deliverPending(
            notifications, list: connection.sessionList, serverURL: server, desktop: desktop,
            source: connection)
        })
      Self.observeQueue(
        offline, connection: connection, serverURL: serverURL,
        count: { $0?.offlineHosts.pending.count ?? 0 },
        deliver: { _, server in
          await DesktopAttention.deliverHostsWentOffline(
            connection, serverURL: server, desktop: desktop)
        })
    }

    private static func observeQueue(
      _ observation: NativeObservation, connection: ConnectionStore,
      serverURL: @escaping @MainActor () -> URL?,
      count: @escaping @MainActor (NotificationsStore?) -> Int,
      deliver: @escaping @MainActor (NotificationsStore, URL) async -> Void
    ) {
      observation.bind {
        Queue(
          store: connection.notifications.map(ObjectIdentifier.init), server: serverURL(),
          pendingCount: count(connection.notifications))
      } update: { queue in
        guard queue.pendingCount > 0, let server = queue.server,
          let notifications = connection.notifications
        else { return }
        Task { await deliver(notifications, server) }
      }
    }

    /// Stops receiving changes when the window disconnects.
    public func stop() {
      for observation in [signIn, permission, pending, offline] { observation.cancel() }
    }
  }

  // MARK: - Desktop Supervision

  /// Approve, Deny and Reply from the Mac's notifications.
  public enum DesktopSupervision {
    /// Registers the categories and handles their actions.
    public static func install(
      on desktop: DesktopController, connections: SupervisionConnections = .shared
    ) {
      registerCategories(on: desktop, isAvailable: DesktopNotificationCenter.isAvailable)
      desktop.notifications.onAction = {
        await perform($0, desktop: desktop, connections: connections)
      }
    }

    static func registerCategories(on desktop: DesktopController, isAvailable: Bool) {
      guard isAvailable else { return }
      do { try desktop.notifications.setCategories(SupervisionNotificationCategories.all) } catch {
        desktop.onIssue(.notificationFailed(error))
      }
    }

    static func perform(
      _ response: NotificationActionResponse, desktop: DesktopController,
      connections: SupervisionConnections
    ) async {
      await perform(
        response, desktop: desktop, connections: connections, evaluate: askTheDeviceOwner)
    }

    static func perform(
      _ response: NotificationActionResponse, desktop: DesktopController,
      connections: SupervisionConnections, evaluate: () async throws -> Bool
    ) async {
      let payload: SupervisionPayload
      do { payload = try SupervisionPayload(context: response.context) } catch {
        desktop.onIssue(.supervision("Ignored a notification action: \(error.message)"))
        return
      }
      guard let action = SupervisionAction(rawValue: response.actionIdentifier) else {
        desktop.onIssue(.supervision("Unknown notification action \(response.actionIdentifier)"))
        return
      }
      do throws(SupervisionError) {
        if action == .approve { try await authenticate(evaluate: evaluate) }
        guard let connection = connections.connection(for: payload.serverURL) else {
          throw .notConnected
        }
        try await SupervisionActionRouter.perform(
          action, text: response.text, payload: payload, source: connection)
      } catch {
        desktop.onIssue(.supervision("A notification action did not run: \(error.message)"))
        await notifyFailure(error, response: response, desktop: desktop)
      }
    }

    static func authenticate(evaluate: () async throws -> Bool) async throws(SupervisionError) {
      guard (try? await evaluate()) == true else { throw .authenticationFailed }
    }

    // coverage:off shows the system's Touch ID prompt; VM flow backlog: approve from a notification
    private static func askTheDeviceOwner() async throws -> Bool {
      try await LAContext().evaluatePolicy(
        .deviceOwnerAuthentication, localizedReason: "approve a request from a notification")
    }
    // coverage:on

    private static func notifyFailure(
      _ error: SupervisionError, response: NotificationActionResponse, desktop: DesktopController
    ) async {
      let serverURL = response.activation.serverURL
      let origin: ServerOrigin
      do { origin = try ServerOrigin(url: serverURL) } catch {
        desktop.onIssue(.invalidServerURL(serverURL, error))
        return
      }
      let sessionID: String? =
        if case .conversation(let id) = response.activation.route { id } else { nil }
      await DesktopAttention.post(
        DesktopNotificationEvent(
          kind: .elicitation, origin: origin, serverURL: serverURL, sessionID: sessionID,
          title: "Omnigent", body: error.message), desktop: desktop)
    }
  }

  // MARK: - Menu Bar Sessions

  /// The menu bar extra's sessions, across every open server window.
  @Observable
  public final class MenuBarSessions: MenuBarSessionSource {
    private struct Registration {
      let serverURL: URL
      let connection: ConnectionStore
    }

    private var windows: [UUID: Registration] = [:]

    /// Creates an empty source.
    public init() {}

    /// Starts listing `connection`'s sessions for the window `instance`.
    public func register(_ connection: ConnectionStore, serverURL: URL, instance: UUID) {
      windows[instance] = Registration(serverURL: serverURL, connection: connection)
    }

    /// Stops listing the window `instance`.
    public func unregister(_ instance: UUID) { windows[instance] = nil }

    /// Sessions that need the user.
    public var sessionsNeedingAttention: [AttentionSession] {
      var seen = Set<String>()
      var rows: [AttentionSession] = []
      for registration in windows.values {
        let list = registration.connection.sessionList
        for summary in list.sessionsByID.values {
          // An archived session is listed only for a pending decision, as the totals count it.
          guard let reason = Self.reason(list.attention(of: summary.id)),
            !summary.isArchived || reason == .awaitingInput,
            seen.insert("\(registration.serverURL.absoluteString)#\(summary.id)").inserted
          else { continue }
          rows.append(
            AttentionSession(
              id: summary.id, title: summary.title, serverURL: registration.serverURL,
              reason: reason,
              updatedAt: Date(timeIntervalSince1970: TimeInterval(summary.updatedAt))
            ))
        }
      }
      return rows.sorted { lhs, rhs in
        let (left, right) = (Self.rank(lhs.reason), Self.rank(rhs.reason))
        return left == right ? lhs.updatedAt > rhs.updatedAt : left < right
      }
    }

    /// Sessions that need the user across servers (each server's
    /// `AttentionTotals.sessionsNeedingYou` once), the same number as the Dock badge.
    public var unreadCount: Int {
      Dictionary(
        windows.values.map {
          ($0.serverURL, Int($0.connection.sessionList.attentionTotals.sessionsNeedingYou))
        }, uniquingKeysWith: { _, latest in latest }
      ).values.reduce(0, +)
    }

    private static func reason(_ attention: SessionAttention) -> AttentionSession.Reason? {
      switch attention.state {
      case .needsYou: .awaitingInput
      case .failed: .failed
      case .unread: .unread(count: 1)
      case .working, .idle: nil
      }
    }

    private static func rank(_ reason: AttentionSession.Reason) -> Int {
      switch reason {
      case .awaitingInput: 0
      case .failed: 1
      case .unread: 2
      }
    }
  }

  /// Keeps one window registered for the duration of its current server binding.
  @MainActor public final class MenuBarSessionRegistration {
    private let menuBar: MenuBarSessions
    private let instance: UUID
    private let observation = NativeObservation()
    private var registered = false

    /// Registers the connection while the window is bound and signed in.
    public init(
      _ connection: ConnectionStore, serverURL: @escaping @MainActor () -> URL?,
      instance: UUID, in menuBar: MenuBarSessions
    ) {
      self.menuBar = menuBar
      self.instance = instance
      observation.bind(serverURL) { [weak self] server in
        self?.registered = server != nil
        if let server {
          menuBar.register(connection, serverURL: server, instance: instance)
        } else {
          menuBar.unregister(instance)
        }
      }
    }

    /// Stops listing sessions immediately when the window closes.
    public func stop() {
      observation.cancel()
      if registered {
        menuBar.unregister(instance)
        registered = false
      }
    }

    isolated deinit { stop() }
  }
#endif
