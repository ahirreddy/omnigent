public import Foundation
import Observation
/// Keeps one native control synchronized with observable properties it reads.
@MainActor
public final class NativeObservation {
  private var generation: UInt64 = 0
  private var isTracking = false
  private var activeKey: AnyHashable?
  private var refresh: (@MainActor () -> Void)?
  /// Creates an idle observer.
  public init() {}
  /// Delivers the initial value immediately and subsequent values only when changed.
  public func bind<Value: Equatable>(_ read: @escaping @MainActor () -> Value, update: @escaping @MainActor (Value) -> Void) {
    var previous: Value?
    start(read) { value in
      guard previous != value else { return }
      previous = value
      update(value)
    }
  }
  /// Like `bind(_:update:)`, reusing an armed observation registration while `key` is unchanged.
  public func bind<Value: Equatable>(
    key: AnyHashable, _ read: @escaping @MainActor () -> Value,
    update: @escaping @MainActor (Value) -> Void
  ) {
    var previous: Value?
    start(key: key, read) { value in
      guard previous != value else { return }
      previous = value
      update(value)
    }
  }
  /// Runs `update` immediately and again on the main actor after any observed read changes.
  public func observe(_ update: @escaping @MainActor () -> Void) { start(update) {} }
  /// Like `observe(_:)`, reusing an armed observation registration while `key` is unchanged.
  public func observe(key: AnyHashable, _ update: @escaping @MainActor () -> Void) {
    start(key: key, update) {}
  }
  /// Cancels active and pending observation callbacks.
  public func cancel() {
    generation &+= 1
    isTracking = false
    activeKey = nil
    refresh = nil
  }
  /// Tracks reads inside `read` and delivers each snapshot to `deliver` without tracking writes.
  public func start<Value>(_ read: @escaping @MainActor () -> Value, deliver: @escaping @MainActor (Value) -> Void) {
    cancel()
    arm(key: nil, read, deliver: deliver)
    refresh?()
  }
  /// Like `start(_:deliver:)`, reusing an armed observation registration while `key` is unchanged.
  public func start<Value>(
    key: AnyHashable, _ read: @escaping @MainActor () -> Value,
    deliver: @escaping @MainActor (Value) -> Void
  ) {
    if isTracking, activeKey == key {
      let revision = generation
      installRefresh(revision: revision, read, deliver: deliver)
      let value = read()
      if generation == revision { deliver(value) }
      return
    }
    cancel()
    arm(key: key, read, deliver: deliver)
    refresh?()
  }
  private func arm<Value>(
    key: AnyHashable?, _ read: @escaping @MainActor () -> Value,
    deliver: @escaping @MainActor (Value) -> Void
  ) {
    activeKey = key
    installRefresh(revision: generation, read, deliver: deliver)
  }
  private func installRefresh<Value>(
    revision: UInt64, _ read: @escaping @MainActor () -> Value,
    deliver: @escaping @MainActor (Value) -> Void
  ) {
    refresh = { [weak self] in
      guard let self, self.generation == revision else { return }
      self.isTracking = true
      let value = withObservationTracking {
        read()
      } onChange: { [weak self] in
        // Observation fires once before mutation; reading on the next turn coalesces bursts.
        Task { @MainActor in
          guard let self, self.generation == revision else { return }
          self.isTracking = false
          self.refresh?()
        }
      }
      if self.generation == revision { deliver(value) }
    }
  }
}
/// Observes `UserDefaults` changes and forwards them to the main actor without blocking posters.
@MainActor
public final class NativeDefaultsObservation {
  private let changed: @MainActor () -> Void
  private var token: (any NSObjectProtocol)?
  /// Subscribes to `defaults` changes until this observer is deallocated.
  public init(_ defaults: UserDefaults, changed: @escaping @MainActor () -> Void) {
    self.changed = changed
    token = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { @Sendable [weak self] _ in
      if Thread.isMainThread { MainActor.assumeIsolated { self?.changed() } } else { Task { @MainActor [weak self] in self?.changed() } }
    }
  }
  isolated deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}
/// Observable wrapper around a single `UserDefaults` key.
@MainActor
@Observable
public final class StoredPreference<Value: Equatable> {
  @ObservationIgnored private var changes: NativeDefaultsObservation?
  private let read: () -> Value
  private let write: (Value) -> Void
  private var stored: Value
  /// Current value mirrored to and from the backing `UserDefaults`.
  public var value: Value {
    get { stored }
    set {
      if stored != newValue { stored = newValue }
      if read() != newValue { write(newValue) }
    }
  }
  /// Creates a Boolean preference backed by `store`.
  public convenience init(_ key: String, default fallback: Bool, store: UserDefaults = .standard) where Value == Bool {
    self.init(store: store, read: { store.object(forKey: key) == nil ? fallback : store.bool(forKey: key) }, write: { store.set($0, forKey: key) })
  }
  /// Creates a string preference backed by `store`.
  public convenience init(_ key: String, default fallback: String, store: UserDefaults = .standard) where Value == String {
    self.init(store: store, read: { store.string(forKey: key) ?? fallback }, write: { store.set($0, forKey: key) })
  }
  /// Creates a string-backed `RawRepresentable` preference backed by `store`.
  public convenience init(_ key: String, default fallback: Value, store: UserDefaults = .standard) where Value: RawRepresentable, Value.RawValue == String {
    self.init(store: store, read: { store.choice(key, default: fallback) }, write: { store.set($0.rawValue, forKey: key) })
  }
  private init(store: UserDefaults, read: @escaping () -> Value, write: @escaping (Value) -> Void) {
    (self.read, self.write, stored) = (read, write, read())
    changes = NativeDefaultsObservation(store) { [weak self] in
      guard let self else { return }
      let updated = self.read()
      if self.stored != updated { self.stored = updated }
    }
  }
}
extension UserDefaults {
  /// Reads a saved `RawRepresentable` string choice or returns `fallback`.
  public func choice<Value: RawRepresentable>(_ key: String, default fallback: Value) -> Value where Value.RawValue == String {
    string(forKey: key).flatMap(Value.init(rawValue:)) ?? fallback
  }
}
