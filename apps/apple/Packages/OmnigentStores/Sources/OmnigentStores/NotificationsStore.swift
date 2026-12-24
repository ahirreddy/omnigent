public import Observation
public import OmnigentCoreFFI

/// Notifications the core decided to show, and the app badge.
@Observable
public final class NotificationsStore {
  /// Notifications not yet taken by the presenter, oldest first.
  public private(set) var pending: [AttentionNotification] = []
  /// Sessions the core's notification tracker counts: waiting for input and not being viewed.
  /// The badge number is ``badgeCount``, from the shared attention model.
  public private(set) var badgeSessionIDs: [String] = []
  /// Whether the app may show notifications.
  public private(set) var isAllowed = false
  /// Hosts that went offline, for the runner-offline notification.
  public let offlineHosts = OfflineHosts()

  private let core: ClientCore
  /// The session list whose attention totals are the badge.
  private let list: SessionListStore
  /// Sub-agent notifications fold into their parent's.
  private var rollup = ChildNotificationRollup()
  /// Indexes in ``pending`` of sessions' own finished turns, whose body can be the reply.
  @ObservationIgnored private var ownTurnEnds: Set<Int> = []

  init(core: ClientCore, list: SessionListStore) {
    self.core = core
    self.list = list
  }

  /// The badge count (Dock, app icon, menu bar): sessions that need the user, the same number as
  /// the sidebar's Inbox and Needs you counts (`AttentionTotals.sessionsNeedingYou`).
  public var badgeCount: Int { Int(list.attentionTotals.sessionsNeedingYou) }

  /// Hands the pending notifications to the presenter.
  /// - Returns: The notifications, oldest first.
  public func take() -> [AttentionNotification] {
    defer {
      pending = []
      ownTurnEnds = []
      rollup.reset()
    }
    return pending
  }

  /// Hands the pending notifications to the presenter, as the web does: a session's own finished
  /// turn carries the agent's reply preview as its body. Without a reply, or when it cannot be
  /// read, the core's default body stays.
  /// - Returns: The notifications, oldest first, and the reads that failed.
  public func takeWithReplyPreviews() async -> (
    notifications: [AttentionNotification], failures: [CoreError]
  ) {
    let previewed = ownTurnEnds
    var notifications = take()
    var failures: [CoreError] = []
    for index in previewed.sorted() where notifications.indices.contains(index) {
      do {
        let output = try await core.latestOutput(sessionId: notifications[index].sessionId)
        if let preview = output?.preview, !preview.isEmpty { notifications[index].body = preview }
      } catch {
        failures.append(coreError(error))
      }
    }
    return (notifications, failures)
  }

  /// Records whether notification permission was granted.
  /// - Parameter allowed: Whether the app may show notifications.
  public func setAllowed(_ allowed: Bool) {
    isAllowed = allowed
    core.setNotificationsAllowed(allowed: allowed)
  }

  func notify(_ notification: AttentionNotification) {
    let parent = list.parent(of: notification.sessionId).map {
      ChildNotificationRollup.Parent(id: $0, title: list.session($0)?.title)
    }
    // A top-level turn end is appended as is; rollups only replace their own earlier entries.
    if notification.kind == .completed, parent == nil || parent?.id == notification.sessionId {
      ownTurnEnds.insert(pending.count)
    }
    rollup.add(
      notification, to: &pending, parent: parent,
      childTitle: list.session(notification.sessionId)?.title)
  }

  func badge(_ ids: [String]) {
    badgeSessionIDs = ids
  }
}

// MARK: - ChildNotificationRollup

/// Rolls sub-agent notifications into their parent, as Warp and the roadmap describe: a child's
/// notification opens the parent (where its requests are answerable), and several from the same
/// parent and kind fold into one ("2 subagents finished"). A child's request still notifies, so
/// blocked child work stays discoverable; it is only routed and grouped.
public struct ChildNotificationRollup: Sendable {
  /// A child's parent, as the session list knows it.
  public struct Parent: Hashable, Sendable {
    /// The parent session.
    public var id: String
    /// Its title, when known.
    public var title: String?

    /// Creates a parent.
    /// - Parameters:
    ///   - id: Parent session id.
    ///   - title: Its title.
    public init(id: String, title: String?) {
      self.id = id
      self.title = title
    }
  }

  private struct Key: Hashable {
    let parent: String
    let kind: NotificationKind
  }

  /// Children folded into each pending parent notification.
  private var children: [Key: [String]] = [:]

  /// Creates an empty rollup.
  public init() {}

  /// Adds `notification` to `pending`, rolled into its parent when it comes from a child.
  /// - Parameters:
  ///   - notification: What the core decided to show.
  ///   - pending: Notifications not yet presented, oldest first.
  ///   - parent: The notified session's parent, or `nil` for a top-level session.
  ///   - childTitle: The child's title, when the notification has none.
  public mutating func add(
    _ notification: AttentionNotification, to pending: inout [AttentionNotification],
    parent: Parent?, childTitle: String? = nil
  ) {
    guard let parent, parent.id != notification.sessionId else {
      pending.append(notification)
      return
    }
    let key = Key(parent: parent.id, kind: notification.kind)
    let name = notification.title ?? childTitle ?? "A subagent"
    let previous = children[key] ?? []
    var names = previous
    if !names.contains(name) { names.append(name) }
    children[key] = names
    let rolled = AttentionNotification(
      sessionId: parent.id, kind: notification.kind, title: parent.title,
      body: Self.body(kind: notification.kind, names: names))
    // Replace this parent's earlier rollup, never the parent's own notification.
    let earlier = previous.isEmpty ? nil : Self.body(kind: notification.kind, names: previous)
    if let earlier,
      let index = pending.firstIndex(where: {
        $0.sessionId == parent.id && $0.kind == notification.kind && $0.body == earlier
      })
    {
      pending[index] = rolled
    } else {
      pending.append(rolled)
    }
  }

  /// The presenter took everything pending; the next child notification starts a new group.
  public mutating func reset() {
    children = [:]
  }

  static func body(kind: NotificationKind, names: [String]) -> String {
    let subject =
      names.count == 1 ? "Subagent \u{201C}\(names[0])\u{201D}" : "\(names.count) subagents"
    switch kind {
    case .approval:
      return names.count == 1
        ? "\(subject) is asking for your input." : "\(subject) are asking for your input."
    case .completed:
      return "\(subject) finished."
    case .failed:
      return "\(subject) failed."
    }
  }
}

// MARK: - HostOfflineWatch

/// A host that was online and went offline, for the "A runner goes offline" notification.
public struct HostWentOffline: Hashable, Sendable {
  /// The host's id.
  public let hostID: String
  /// Its display name.
  public let name: String

  /// Creates the record.
  /// - Parameters:
  ///   - hostID: The host's id.
  ///   - name: Its display name.
  public init(hostID: String, name: String) {
    self.hostID = hostID
    self.name = name
  }
}

/// Notices hosts going offline between host-list reads (the server pushes `hosts_changed` when
/// a host connects or disconnects). A host seen for the first time never counts, and managed
/// sandboxes are left out: they sleep when idle and wake on the next message.
struct HostOfflineWatch: Equatable {
  private var online: [String: Bool] = [:]

  /// Records `hosts` and returns those that were online at the previous read and are not now.
  /// An empty read (a failed one, or no hosts) keeps the previous state.
  mutating func observe(_ hosts: [CreationHost]) -> [HostWentOffline] {
    guard !hosts.isEmpty else { return [] }
    var wentOffline: [HostWentOffline] = []
    var next: [String: Bool] = [:]
    for host in hosts where host.sandboxProvider == nil {
      let isOnline = host.status == "online"
      next[host.hostId] = isOnline
      if online[host.hostId] == true, !isOnline {
        wentOffline.append(HostWentOffline(hostID: host.hostId, name: host.name))
      }
    }
    online = next
    return wentOffline
  }
}

/// The hosts that went offline since the notifier last took them.
@Observable
public final class OfflineHosts {
  /// Waiting for the notifier, oldest first.
  public private(set) var pending: [HostWentOffline] = []
  @ObservationIgnored private var watch = HostOfflineWatch()

  init() {}

  /// Feeds a host-list read to the watch and queues the hosts that went offline.
  func observe(_ hosts: [CreationHost]) {
    let offline = watch.observe(hosts)
    if !offline.isEmpty { pending.append(contentsOf: offline) }
  }

  /// Hands the pending hosts to the notifier.
  /// - Returns: The hosts, oldest first.
  public func take() -> [HostWentOffline] {
    defer { if !pending.isEmpty { pending = [] } }
    return pending
  }
}
