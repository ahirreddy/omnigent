public import Observation
public import OmnigentCoreFFI

/// Whether the server can be reached: the one state every connection warning shows.
public enum ConnectionReachability: Equatable, Sendable {
  case online
  case reconnecting(reason: CoreError, failures: UInt32)
  case offline
  case unreachable(CoreError)

  /// Whether a warning is on screen.
  public var isDisrupted: Bool { self != .online }
}

enum ReachabilitySignal: Equatable {
  case reachable
  case unsettled
  case disrupted(ConnectionReachability)
}

struct ConnectionRecovery: Equatable {
  private(set) var server: String?
  private(set) var disruption: ConnectionReachability?

  var reachability: ConnectionReachability { disruption ?? .online }

  mutating func observe(server: String?, signal: ReachabilitySignal) -> Bool {
    let normalized = server.map(Self.normalized)
    if normalized != self.server {
      self.server = normalized
      disruption = nil
    }
    guard normalized != nil else { return false }
    switch signal {
    case .reachable:
      guard disruption != nil else { return false }
      disruption = nil
      return true
    case .unsettled:
      return false
    case .disrupted(let reachability):
      disruption = reachability
      return false
    }
  }

  static func normalized(_ server: String) -> String {
    var trimmed = server.lowercased()
    for scheme in ["https://", "http://"] where trimmed.hasPrefix(scheme) {
      trimmed.removeFirst(scheme.count)
    }
    while trimmed.hasSuffix("/") { trimmed.removeLast() }
    return trimmed
  }
}

/// The connection's reachability, as every warning shows it.
@Observable
public final class ConnectionHealth {
  /// How long "Reconnected" shows.
  public static let reconnectedNoticeDuration: Duration = .seconds(2)

  /// What the connection warnings show.
  public private(set) var reachability: ConnectionReachability = .online
  /// "Reconnected" shows: the connection came back after a disruption the user could see.
  public private(set) var showsReconnected = false
  /// How many times the connection came back; a read keyed on it runs again.
  public private(set) var reconnections = 0
  /// The disruption that lasted long enough to show in the window.
  public private(set) var visibleDisruption: ConnectionReachability?
  @ObservationIgnored var warningDelay: Duration = .seconds(4)
  @ObservationIgnored private var warningTask: Task<Void, Never>?
  @ObservationIgnored private var recovery = ConnectionRecovery()
  @ObservationIgnored var noticeDuration = ConnectionHealth.reconnectedNoticeDuration
  @ObservationIgnored private var noticeTask: Task<Void, Never>?

  /// Creates a health with nothing observed.
  public init() {}

  isolated deinit {
    warningTask?.cancel()
    noticeTask?.cancel()
  }

  func observe(server: String?, signal: ReachabilitySignal) -> Bool {
    let before = recovery
    let recovered = recovery.observe(server: server, signal: signal)
    if recovery.reachability != reachability { reachability = recovery.reachability }
    let wasVisible = visibleDisruption != nil
    if before.server != recovery.server || !reachability.isDisrupted {
      warningTask?.cancel()
      warningTask = nil
      visibleDisruption = nil
    }
    if reachability.isDisrupted {
      scheduleWarning()
      hideReconnected()
    } else if recovery.server != before.server {
      hideReconnected()
    }
    guard recovered else { return false }
    reconnections += 1
    if wasVisible { showReconnected() }
    return true
  }

  private func scheduleWarning() {
    if visibleDisruption != nil || warningDelay == .zero || reachability == .offline {
      visibleDisruption = reachability
    } else if warningTask == nil {
      warningTask = scheduleAfter(warningDelay) { store in
        if store.reachability.isDisrupted { store.visibleDisruption = store.reachability }
        store.warningTask = nil
      }
    }
  }

  private func showReconnected() {
    showsReconnected = true
    noticeTask?.cancel()
    noticeTask = scheduleAfter(noticeDuration) { $0.showsReconnected = false }
  }

  private func scheduleAfter(
    _ delay: Duration, _ action: @escaping @MainActor (ConnectionHealth) -> Void
  ) -> Task<Void, Never> {
    Task { [weak self] in
      guard await sleepIfNotCancelled(for: delay), let self else { return }
      action(self)
    }
  }

  private func hideReconnected() {
    noticeTask?.cancel()
    noticeTask = nil
    if showsReconnected { showsReconnected = false }
  }
}
