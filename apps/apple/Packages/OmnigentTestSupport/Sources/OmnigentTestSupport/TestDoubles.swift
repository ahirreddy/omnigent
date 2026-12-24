public import Foundation
public import OmnigentCoreFFI
import Synchronization

/// A clock the test moves by hand.
public final class TestClock: Clock, Sendable {
  private struct State {
    var monotonic: UInt64 = 0
    var unix: UInt64 = 1_700_000_000_000
  }

  private let state = Mutex(State())

  /// Creates a clock at monotonic 0 and a fixed Unix time.
  public init() {}

  /// The monotonic time, as set by the test.
  public func monotonicMs() -> UInt64 {
    state.withLock { $0.monotonic }
  }

  /// The wall-clock time, as set by the test.
  public func unixTimeMs() -> UInt64 {
    state.withLock { $0.unix }
  }

  /// Moves both clocks forward by `milliseconds`.
  public func advance(byMs milliseconds: UInt64) {
    state.withLock { state in
      state.monotonic += milliseconds
      state.unix += milliseconds
    }
  }
}

/// A scheduler for tests. Sleeps are scaled by `sleepScale` (0 makes every sleep an immediate
/// yield).
public final class TestScheduler: Scheduler, Sendable {
  private let sleepScale: Double

  /// Creates a scheduler scaling each requested delay by `sleepScale`.
  public init(sleepScale: Double = 0) {
    self.sleepScale = sleepScale
  }

  /// Sleeps for the scaled delay, or yields when the scale is zero.
  public func sleep(delayMs: UInt64) async {
    let scaled = UInt64(Double(delayMs) * sleepScale)
    guard scaled > 0 else {
      await Task.yield()
      return
    }
    do {
      try await Task.sleep(for: .milliseconds(scaled))
    } catch is CancellationError {
      // Cancellation ends the sleep early, as with the production scheduler.
      return
    } catch {
      // Task.sleep documents CancellationError as its only failure; anything else is a bug.
      preconditionFailure("Task.sleep threw an unexpected error: \(error)")
    }
  }

  /// Runs `task` in a new unstructured `Task`.
  public func spawn(task: CoreTask) {
    Task {
      await task.run()
    }
  }
}

/// A secure store kept in memory, keyed by namespace and account.
public final class InMemorySecureStore: SecureStore, Sendable {
  private let items = Mutex<[String: Data]>([:])

  /// Creates an empty store.
  public init() {}

  /// The stored value under `key`, or `nil` when absent.
  public func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? {
    items.withLock { $0[Self.name(key)] }
  }

  /// Stores `value` under `key`.
  public func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) {
    items.withLock { $0[Self.name(key)] = value }
  }

  /// Removes `key`.
  public func delete(key: SecureStoreKey) throws(SecureStoreError) {
    _ = items.withLock { $0.removeValue(forKey: Self.name(key)) }
  }

  private static func name(_ key: SecureStoreKey) -> String {
    "\(key.namespace)/\(key.account)"
  }
}

/// An entropy source that returns a repeating pattern, so tests get the same bytes each run.
public final class FixedEntropySource: EntropySource, Sendable {
  private let pattern: [UInt8]

  /// Creates a source cycling `pattern` (must not be empty).
  public init(pattern: [UInt8] = [0xA5]) {
    self.pattern = pattern
  }

  /// Returns `len` bytes cycled from the pattern, or throws when the pattern is empty.
  public func randomBytes(len: UInt32) throws(EntropyError) -> Data {
    guard !pattern.isEmpty else {
      throw .Unavailable(message: "FixedEntropySource has an empty pattern")
    }
    return Data((0..<Int(len)).map { pattern[$0 % pattern.count] })
  }
}

/// A Databricks workspace for sign-in tests, on the domain the core classifies as a workspace.
public enum TestWorkspace {
  /// The domain the core treats as a Databricks workspace.
  public static let domain = "databricks.com"
  /// The workspace host.
  public static let host = "dbc-1.cloud.\(domain)"
  /// The workspace URL a person types, with its `?o=` workspace selector.
  public static let url = "https://\(host)/?o=42"
  /// The workspace's OIDC discovery document.
  public static let discovery =
    #"{"issuer":"https://\#(host)/oidc","token_endpoint":"https://\#(host)/oidc/v1/token"}"#
}
