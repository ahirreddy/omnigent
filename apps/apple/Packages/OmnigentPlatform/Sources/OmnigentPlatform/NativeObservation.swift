public import Foundation
import Observation

/// Keeps one native control in sync with the observable properties it reads.
/// Hold the observer on the control and capture the control weakly in callbacks.
@MainActor
public final class NativeObservation {
  private var generation: UInt64 = 0
  private var refresh: (@MainActor () -> Void)?

  /// Creates an idle observer.
  public init() {}

  /// Reads and delivers the initial value immediately, then only delivers changed values.
  /// Properties read while updating the control don't become dependencies of the projection.
  public func bind<Value: Equatable>(
    _ read: @escaping @MainActor () -> Value,
    update: @escaping @MainActor (Value) -> Void
  ) {
    var previous: Value?
    start(read) { value in
      if let previous, previous == value { return }
      previous = value
      update(value)
    }
  }

  /// Runs immediately and again on the main actor after any observed property changes.
  /// Each pass tracks its own dependencies, including changes to conditional reads.
  public func observe(_ update: @escaping @MainActor () -> Void) {
    start(update) {}
  }

  /// Discards the current callbacks, including any change pending on the main actor.
  public func cancel() {
    generation &+= 1
    refresh = nil
  }

  /// Tracks a snapshot, then applies it without observing reads made by the receiving control.
  public func start<Value>(
    _ read: @escaping @MainActor () -> Value,
    deliver: @escaping @MainActor (Value) -> Void
  ) {
    cancel()
    let revision = generation
    refresh = { [weak self] in
      let value = withObservationTracking {
        read()
      } onChange: { [weak self] in
        // Observation fires once, before mutation. Reading on the next turn coalesces a burst.
        Task { @MainActor in
          guard let self, self.generation == revision else { return }
          self.refresh?()
        }
      }
      guard self?.generation == revision else { return }
      deliver(value)
    }
    refresh?()
  }
}

/// Delivers preference changes to UI owners without blocking the posting thread.
@MainActor
public final class NativeDefaultsObservation {
  private let changed: @MainActor () -> Void
  private var token: (any NSObjectProtocol)?

  /// Retain for the lifetime of the binding. Capture the owner weakly in the callback.
  public init(_ defaults: UserDefaults, changed: @escaping @MainActor () -> Void) {
    self.changed = changed
    // TextKit may register defaults while holding a lock needed by main-thread layout.
    token = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
    ) { @Sendable [weak self] _ in
      if Thread.isMainThread {
        MainActor.assumeIsolated { self?.changed() }
      } else {
        Task { @MainActor [weak self] in self?.changed() }
      }
    }
  }

  isolated deinit {
    if let token { NotificationCenter.default.removeObserver(token) }
  }
}
