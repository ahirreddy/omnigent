public import Foundation
import OSLog
public import OmnigentCoreFFI

/// `SettingsStorage` host implementation over `UserDefaults`.
///
/// The core exchanges JSON text. Storing native property-list values keeps existing app
/// settings compatible. Dates and binary data are rejected because JSON cannot represent them.
public final class UserDefaultsSettingsStorage: SettingsStorage, Sendable {
  private let store: DefaultsBox

  /// Creates a storage over `defaults`.
  /// - Parameter defaults: The defaults database. Tests pass a suite they remove afterwards.
  public init(defaults: UserDefaults = .standard) {
    self.store = DefaultsBox(defaults: defaults)
  }

  private var defaults: UserDefaults { store.defaults }

  /// The stored value under `key`, as JSON text.
  /// - Parameter key: The settings key.
  /// - Returns: The JSON text, or nil when nothing is stored.
  /// - Throws: `SettingsStorageError.Failed` when the stored value has no JSON form.
  public func get(key: String) throws(SettingsStorageError) -> String? {
    guard let object = defaults.object(forKey: key) else { return nil }
    guard Self.isPropertyListJSONCompatible(object) else {
      throw .Failed(
        message: "Setting \(key) holds a \(type(of: object)) value, which has no JSON form")
    }
    do {
      let data = try JSONSerialization.data(
        withJSONObject: object, options: [.fragmentsAllowed, .withoutEscapingSlashes])
      // JSONSerialization always writes UTF-8.
      // swiftlint:disable:next optional_data_string_conversion
      return String(decoding: data, as: UTF8.self)
    } catch {
      throw .Failed(message: "Setting \(key) could not be encoded as JSON: \(error)")
    }
  }

  /// Stores `value` under `key`, parsing it as JSON. JSON `null` and nil both remove the key.
  /// - Parameters:
  ///   - key: The settings key.
  ///   - value: The JSON text, or nil to remove the key.
  /// - Throws: `SettingsStorageError.Failed` when `value` is not JSON or holds `null` inside a
  ///   container, which property lists cannot store.
  public func set(key: String, value: String?) throws(SettingsStorageError) {
    guard let value else {
      defaults.removeObject(forKey: key)
      return
    }
    let parsed: Any
    do {
      parsed = try JSONSerialization.jsonObject(
        with: Data(value.utf8), options: .fragmentsAllowed)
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

  /// Whether `value` is a property-list object that `JSONSerialization` can encode. Checked
  /// before encoding: `JSONSerialization` raises an Objective-C exception on other types.
  static func isPropertyListJSONCompatible(_ value: Any) -> Bool {
    switch value {
    case is String:
      return true
    // NSNumber is the property-list number type, which Swift numeric types cannot stand in for.
    // swiftlint:disable:next legacy_objc_type
    case let number as NSNumber:
      // JSON has no NaN or infinity, and encoding one raises an exception too.
      return number.doubleValue.isFinite
    case let array as [Any]:
      return array.allSatisfy(isPropertyListJSONCompatible)
    case let dictionary as [String: Any]:
      return dictionary.values.allSatisfy(isPropertyListJSONCompatible)
    default:
      return false
    }
  }
}

/// Holds `UserDefaults` for use across isolation domains. The SDK does not mark `UserDefaults`
/// Sendable, but Apple documents it as thread-safe, and this box only ever makes single get, set
/// or remove calls on it.
final class DefaultsBox: @unchecked Sendable {
  let defaults: UserDefaults

  init(defaults: UserDefaults) {
    self.defaults = defaults
  }
}

// MARK: - ManagedPreferencesSource

/// Why a managed preference value could not be converted to JSON text.
public enum ManagedPreferenceError: Error, Sendable, Equatable {
  /// The value is not a property-list type.
  case unsupportedType(String)
  /// The value is a number that JSON cannot represent (NaN or infinity).
  case nonFiniteNumber
}

/// `ManagedPreferenceSource` host implementation over `CFPreferences`.
///
/// Values are read from the given domain and converted to JSON text: property-list booleans
/// become JSON booleans (never numbers), dates become ISO 8601 strings and data becomes base64
/// text, as the core's contract requires.
public final class ManagedPreferencesSource: ManagedPreferenceSource, Sendable {
  private let reader: @Sendable (_ key: String, _ domain: String) -> Any?
  private let forced: @Sendable (_ key: String, _ domain: String) -> Bool

  /// Creates a source that reads the system's preference domains.
  public convenience init() {
    self.init(
      reader: { key, domain in
        CFPreferencesCopyAppValue(key as CFString, domain as CFString)
      },
      forced: { key, domain in
        CFPreferencesAppValueIsForced(key as CFString, domain as CFString)
      })
  }

  /// Creates a source over injected readers. Tests use this to supply a dictionary instead of
  /// real managed preferences.
  /// - Parameters:
  ///   - reader: Returns the property-list value of a key in a domain, or nil.
  ///   - forced: Whether an administrator forces the key in the domain.
  public init(
    reader: @escaping @Sendable (_ key: String, _ domain: String) -> Any?,
    forced: @escaping @Sendable (_ key: String, _ domain: String) -> Bool
  ) {
    self.reader = reader
    self.forced = forced
  }

  /// The JSON text of `key` in `domain`. A value that cannot be converted is logged and
  /// reported as absent, because the core's contract has no error channel here.
  public func value(key: String, domain: String) -> String? {
    guard let raw = reader(key, domain) else { return nil }
    do {
      return try Self.jsonText(for: raw)
    } catch {
      servicesLogger.error(
        "Managed preference \(key) in \(domain) is not convertible to JSON: \(String(describing: error))"
      )
      return nil
    }
  }

  /// Whether an administrator forces `key` in `domain`.
  public func isForced(key: String, domain: String) -> Bool {
    forced(key, domain)
  }

  /// Converts a property-list value to JSON text.
  /// - Parameter value: A `String`, `NSNumber` (including booleans), `Date`, `Data`, or an array
  ///   or string-keyed dictionary of those.
  /// - Returns: The JSON text.
  /// - Throws: `ManagedPreferenceError` for any other type or a non-finite number.
  public static func jsonText(for value: Any) throws(ManagedPreferenceError) -> String {
    let jsonObject = try jsonObject(for: value)
    let options: JSONSerialization.WritingOptions = [.fragmentsAllowed, .withoutEscapingSlashes]
    let data: Data
    do {
      data = try JSONSerialization.data(withJSONObject: jsonObject, options: options)
    } catch {
      throw .unsupportedType(String(describing: error))
    }
    // JSONSerialization always writes UTF-8.
    // swiftlint:disable:next optional_data_string_conversion
    return String(decoding: data, as: UTF8.self)
  }

  /// The JSON-compatible tree for a property-list value.
  private static func jsonObject(for value: Any) throws(ManagedPreferenceError) -> Any {
    if let array = value as? [Any] {
      var converted: [Any] = []
      for element in array {
        converted.append(try jsonObject(for: element))
      }
      return converted
    }
    if let dictionary = value as? [String: Any] {
      var converted: [String: Any] = [:]
      for (key, element) in dictionary {
        converted[key] = try jsonObject(for: element)
      }
      return converted
    }
    return try scalarJSONObject(for: value)
  }

  /// The JSON-compatible value of a scalar property-list value.
  private static func scalarJSONObject(for value: Any) throws(ManagedPreferenceError) -> Any {
    switch value {
    case let string as String:
      return string
    // swiftlint:disable:next legacy_objc_type
    case let number as NSNumber:
      return try numberJSONObject(number)
    case let date as Date:
      return date.formatted(.iso8601)
    case let data as Data:
      return data.base64EncodedString()
    default:
      throw .unsupportedType(String(describing: type(of: value)))
    }
  }

  // NSNumber is the property-list number type, and a CFBoolean bridges to it too.
  // swiftlint:disable legacy_objc_type
  /// A boolean stays a boolean; any other number must be finite.
  private static func numberJSONObject(_ number: NSNumber) throws(ManagedPreferenceError) -> Any {
    // Check the CFBoolean type so that 1 is never read as true.
    if CFGetTypeID(number) == CFBooleanGetTypeID() {
      return number.boolValue
    }
    guard number.doubleValue.isFinite else { throw .nonFiniteNumber }
    return number
  }
  // swiftlint:enable legacy_objc_type
}
