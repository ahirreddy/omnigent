public import Foundation
public import OmnigentCoreFFI
import Synchronization

/// A clock the test moves by hand.
public final class TestClock: Clock, Sendable {
  private let state = Mutex<(UInt64, UInt64)>((0, 1_700_000_000_000))
  /// Creates a clock at monotonic 0 and a fixed Unix time.
  public init() {}
  /// The monotonic time, as set by the test.
  public func monotonicMs() -> UInt64 { state.withLock { $0.0 } }
  /// The wall-clock time, as set by the test.
  public func unixTimeMs() -> UInt64 { state.withLock { $0.1 } }
  /// Moves both clocks forward by `milliseconds`.
  public func advance(byMs milliseconds: UInt64) {
    state.withLock { $0 = ($0.0 + milliseconds, $0.1 + milliseconds) }
  }
}
/// A scheduler for tests whose sleeps are scaled by `sleepScale`.
public final class TestScheduler: Scheduler, Sendable {
  private let sleepScale: Double
  /// Creates a scheduler scaling each requested delay by `sleepScale`.
  public init(sleepScale: Double = 0) { self.sleepScale = sleepScale }
  /// Sleeps for the scaled delay, or yields when the scale is zero.
  public func sleep(delayMs: UInt64) async {
    let scaled = UInt64(Double(delayMs) * sleepScale)
    guard scaled > 0 else {
      await Task.yield()
      return
    }
    do { try await Task.sleep(for: .milliseconds(scaled)) } catch is CancellationError {
    } catch { preconditionFailure("Task.sleep threw an unexpected error: \(error)") }
  }
  /// Runs `task` in a new unstructured `Task`.
  public func spawn(task: CoreTask) { Task { await task.run() } }
}
/// A secure store kept in memory, keyed by namespace and account.
public final class InMemorySecureStore: SecureStore, Sendable {
  private let items = Mutex<[String: Data]>([:])
  /// Creates an empty store.
  public init() {}
  /// The stored value under `key`, or `nil` when absent.
  public func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? {
    items.withLock { $0["\(key.namespace)/\(key.account)"] }
  }
  /// Stores `value` under `key`.
  public func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) {
    items.withLock { $0["\(key.namespace)/\(key.account)"] = value }
  }
  /// Removes `key`.
  public func delete(key: SecureStoreKey) throws(SecureStoreError) {
    _ = items.withLock { $0.removeValue(forKey: "\(key.namespace)/\(key.account)") }
  }
}
/// An entropy source that returns a repeating pattern.
public final class FixedEntropySource: EntropySource, Sendable {
  private let pattern: [UInt8]
  /// Creates a source cycling `pattern` (must not be empty).
  public init(pattern: [UInt8] = [0xA5]) { self.pattern = pattern }
  /// Returns `len` bytes cycled from the pattern, or throws when empty.
  public func randomBytes(len: UInt32) throws(EntropyError) -> Data {
    guard !pattern.isEmpty else {
      throw .Unavailable(message: "FixedEntropySource has an empty pattern")
    }
    return Data((0..<Int(len)).map { pattern[$0 % pattern.count] })
  }
}
/// A Databricks workspace for sign-in tests.
public enum TestWorkspace {
  /// The domain the core treats as a Databricks workspace.
  public static let domain = "databricks.com"
  /// The workspace host.
  public static let host = "dbc-1.cloud.\(domain)"
  /// The workspace URL with its `?o=` workspace selector.
  public static let url = "https://\(host)/?o=42"
  /// The workspace's OIDC discovery document.
  public static let discovery =
    #"{"issuer":"https://\#(host)/oidc","token_endpoint":"https://\#(host)/oidc/v1/token"}"#
  /// Fixed routes for a Databricks workspace OIDC login flow.
  public static let routes: [String: HttpResponse] = [
    "/oidc/.well-known/openid-configuration": .json(discovery),
    "/oidc/v1/token": .json(
      #"{"access_token":"access-1","refresh_token":"refresh-1","token_type":"Bearer","expires_in":3600}"#
    ), "/api/2.0/omnigent/v1/info": .json(#"{"single_user":false,"accounts_enabled":false}"#),
    "/api/2.0/omnigent/v1/me": .json(#"{"user_id":"ada"}"#),
    "/api/2.0/omnigent/v1/sessions": TestJSON.list([]),
  ]
}
