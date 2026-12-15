import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentServices
import OmnigentStores

/// Tries the server again without the user asking: at once when the network or VPN comes back,
/// and on a widening schedule while nothing else will (offline with the saved copy, a connect
/// that could not reach the server, or a live link that gave up). The core retries a dropped
/// link itself; this covers what it leaves to the app.
struct AutomaticReconnect {
  let session: ServerSession
  /// The network's readings; a test passes its own.
  var paths: @MainActor () -> AsyncStream<NetworkPath> = { NetworkPathMonitor.paths() }

  static func waitsForTheApp(_ connection: ConnectionStore) -> Bool {
    switch connection.health.reachability {
    case .offline, .unreachable: true
    case .online, .reconnecting: false
    }
  }

  /// The wait before the app's `attempt`-th try (from 1): 2, 4, 8 and 16 seconds, then 30.
  static func delay(attempt: Int) -> Duration {
    .seconds(min(30, 1 << min(max(attempt, 1), 5)))
  }

  /// Whether a connect is already on its way, which a new one would only restart.
  static func isConnecting(_ connection: ConnectionStore) -> Bool {
    switch connection.phase {
    case .discovering, .connecting, .signingIn, .awaitingBrowserLogin: true
    case .disconnected, .signInRequired, .connected, .failed: false
    }
  }

  fileprivate func retryWhileUnreachable() async {
    var attempt = 0
    while !Task.isCancelled {
      attempt += 1
      do {
        try await Task.sleep(for: Self.delay(attempt: attempt))
      } catch {
        return  // Cancelled: the server came back or the view left.
      }
      guard Self.waitsForTheApp(session.connection) else { return }
      if !Self.isConnecting(session.connection) { session.reconnect() }
    }
  }

  fileprivate func reconnectWhenTheNetworkReturns() async {
    var previous: NetworkPath?
    for await path in paths() {
      defer { previous = path }
      guard path.isReturn(after: previous), session.showsSessions else { continue }
      // A link that looks live may have died with the old network; foreground replaces the
      // ones silent long enough and redials the ones waiting.
      if !Self.isConnecting(session.connection) { session.reconnect() }
    }
  }
}

/// Path observation stays alive across sign-in and page switches. Only an outage starts a retry timer.
final class ServerReconnectWatch {
  private let reachability = NativeObservation()
  private var paths: Task<Void, Never>?
  private var retry: Task<Void, Never>?

  func start(_ reconnect: AutomaticReconnect) {
    guard paths == nil else { return }
    paths = Task { await reconnect.reconnectWhenTheNetworkReturns() }
    reachability.bind {
      AutomaticReconnect.waitsForTheApp(reconnect.session.connection)
    } update: { [weak self] needed in
      self?.retry?.cancel()
      self?.retry = needed ? Task { await reconnect.retryWhileUnreachable() } : nil
    }
  }

  func stop() {
    reachability.cancel()
    paths?.cancel()
    retry?.cancel()
    paths = nil
    retry = nil
  }

  isolated deinit { stop() }
}
