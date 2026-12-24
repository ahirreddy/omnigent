public import Foundation
import OSLog
public import OmnigentCoreFFI

private func encodeJSONText(_ object: Any) throws -> String {
  let data = try JSONSerialization.data(
    withJSONObject: object, options: [.fragmentsAllowed, .withoutEscapingSlashes])
  // JSONSerialization always writes UTF-8.
  // swiftlint:disable:next optional_data_string_conversion
  return String(decoding: data, as: UTF8.self)
}

/// `SettingsStorage` host implementation over `UserDefaults`.
public final class UserDefaultsSettingsStorage: SettingsStorage, Sendable {
  private let store: UncheckedBox<UserDefaults>

  /// Creates a storage over `defaults`.
  public init(defaults: UserDefaults = .standard) { store = UncheckedBox(defaults) }

  private var defaults: UserDefaults { store.value }

  /// The stored value under `key`, as JSON text.
  public func get(key: String) throws(SettingsStorageError) -> String? {
    guard let object = defaults.object(forKey: key) else { return nil }
    guard Self.isPropertyListJSONCompatible(object) else {
      throw .Failed(
        message: "Setting \(key) holds a \(type(of: object)) value, which has no JSON form")
    }
    do { return try encodeJSONText(object) } catch {
      throw .Failed(message: "Setting \(key) could not be encoded as JSON: \(error)")
    }
  }

  /// Stores `value` under `key`, parsing it as JSON.
  public func set(key: String, value: String?) throws(SettingsStorageError) {
    guard let value else {
      defaults.removeObject(forKey: key)
      return
    }
    let parsed: Any
    do {
      parsed = try JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed)
    } catch {
      throw .Failed(message: "Setting \(key) is not valid JSON: \(error.localizedDescription)")
    }
    if parsed is NSNull {
      defaults.removeObject(forKey: key)
      return
    }
    guard Self.isPropertyListJSONCompatible(parsed) else {
      throw .Failed(
        message: "Setting \(key) holds JSON null inside a container, which cannot be stored")
    }
    defaults.set(parsed, forKey: key)
  }

  static func isPropertyListJSONCompatible(_ value: Any) -> Bool {
    switch value {
    case is String: true
    // NSNumber is the property-list number type, which Swift numeric types cannot stand in for.
    // swiftlint:disable:next legacy_objc_type
    case let number as NSNumber: number.doubleValue.isFinite
    case let array as [Any]: array.allSatisfy(isPropertyListJSONCompatible)
    case let dictionary as [String: Any]: dictionary.values.allSatisfy(isPropertyListJSONCompatible)
    default: false
    }
  }
}

// MARK: - ManagedPreferencesSource

/// Why a managed preference value could not be converted to JSON text.
public enum ManagedPreferenceError: Error, Sendable, Equatable {
  case unsupportedType(String)
  case nonFiniteNumber
}

/// `ManagedPreferenceSource` host implementation over `CFPreferences`.
public final class ManagedPreferencesSource: ManagedPreferenceSource, Sendable {
  private let reader: @Sendable (_ key: String, _ domain: String) -> Any?
  private let forced: @Sendable (_ key: String, _ domain: String) -> Bool

  /// Creates a source that reads the system's preference domains.
  public convenience init() {
    self.init(
      reader: { CFPreferencesCopyAppValue($0 as CFString, $1 as CFString) },
      forced: { CFPreferencesAppValueIsForced($0 as CFString, $1 as CFString) })
  }

  /// Creates a source over injected readers.
  public init(
    reader: @escaping @Sendable (_ key: String, _ domain: String) -> Any?,
    forced: @escaping @Sendable (_ key: String, _ domain: String) -> Bool
  ) {
    self.reader = reader
    self.forced = forced
  }

  /// The JSON text of `key` in `domain`.
  public func value(key: String, domain: String) -> String? {
    guard let raw = reader(key, domain) else { return nil }
    do { return try Self.jsonText(for: raw) } catch {
      servicesLogger.error(
        "Managed preference \(key) in \(domain) is not convertible to JSON: \(String(describing: error))"
      )
      return nil
    }
  }

  /// Whether an administrator forces `key` in `domain`.
  public func isForced(key: String, domain: String) -> Bool { forced(key, domain) }

  /// Converts a property-list value to JSON text.
  public static func jsonText(for value: Any) throws(ManagedPreferenceError) -> String {
    let jsonObject = try jsonObject(for: value)
    do { return try encodeJSONText(jsonObject) } catch {
      throw .unsupportedType(String(describing: error))
    }
  }

  // NSNumber is the property-list number type, and a CFBoolean bridges to it too.
  // swiftlint:disable legacy_objc_type
  private static func jsonObject(for value: Any) throws(ManagedPreferenceError) -> Any {
    switch value {
    case let string as String: return string
    case let number as NSNumber:
      // Check the CFBoolean type so that 1 is never read as true.
      if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
      guard number.doubleValue.isFinite else { throw .nonFiniteNumber }
      return number
    case let date as Date: return date.formatted(.iso8601)
    case let data as Data: return data.base64EncodedString()
    case let array as [Any]:
      var converted: [Any] = []
      for element in array { converted.append(try jsonObject(for: element)) }
      return converted
    case let dictionary as [String: Any]:
      var converted: [String: Any] = [:]
      for (key, element) in dictionary { converted[key] = try jsonObject(for: element) }
      return converted
    default: throw .unsupportedType(String(describing: type(of: value)))
    }
  }
  // swiftlint:enable legacy_objc_type
}
