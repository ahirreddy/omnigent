public import Foundation
import Observation
import OmnigentPlatform

/// Follows a single default. Writes to unrelated keys leave observing controls undisturbed.
@MainActor
@Observable
public final class StoredPreference<Value: Equatable> {
  @ObservationIgnored private var changes: NativeDefaultsObservation?
  private let read: () -> Value
  private let write: (Value) -> Void
  private var stored: Value

  /// The current choice. Changes also update the underlying store.
  public var value: Value {
    get { stored }
    set {
      if stored != newValue { stored = newValue }
      if read() != newValue { write(newValue) }
    }
  }

  /// A Boolean preference.
  public convenience init(_ key: String, default fallback: Bool, store: UserDefaults = .standard)
  where Value == Bool {
    self.init(
      store: store, read: { store.object(forKey: key) == nil ? fallback : store.bool(forKey: key) },
      write: { store.set($0, forKey: key) })
  }

  /// A text preference. An empty string remains distinct from a missing key.
  public convenience init(_ key: String, default fallback: String, store: UserDefaults = .standard)
  where Value == String {
    self.init(
      store: store, read: { store.string(forKey: key) ?? fallback },
      write: { store.set($0, forKey: key) })
  }

  /// A choice saved as its raw string. Unknown values read as the default.
  public convenience init(_ key: String, default fallback: Value, store: UserDefaults = .standard)
  where Value: RawRepresentable, Value.RawValue == String {
    self.init(
      store: store, read: { store.choice(key, default: fallback) },
      write: { store.set($0.rawValue, forKey: key) })
  }

  private init(store: UserDefaults, read: @escaping () -> Value, write: @escaping (Value) -> Void) {
    self.read = read
    self.write = write
    stored = read()
    changes = NativeDefaultsObservation(store) { [weak self] in
      guard let self else { return }
      let updated = self.read()
      if self.stored != updated { self.stored = updated }
    }
  }

}

extension UserDefaults {
  /// Reads a saved choice or returns the default if the raw string is absent or unknown.
  public func choice<Value: RawRepresentable>(_ key: String, default fallback: Value) -> Value
  where Value.RawValue == String {
    guard let rawValue = string(forKey: key) else { return fallback }
    return Value(rawValue: rawValue) ?? fallback
  }
}
