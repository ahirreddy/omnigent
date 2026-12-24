import CryptoKit
public import Foundation
public import OmnigentCoreFFI
import Security

/// Which Keychain the store uses.
public enum KeychainStorageMode: Sendable, Equatable {
  /// The data-protection keychain (`kSecUseDataProtectionKeychain`). The default, and the only
  /// mode on iOS. It needs the keychain entitlement, so unsigned command-line test binaries on
  /// macOS fail with `errSecMissingEntitlement`.
  case dataProtection
  /// The legacy file-based keychain. Works for unsigned processes, so tests and ad-hoc signed
  /// Debug builds use it when the data-protection keychain is unavailable to them.
  ///
  /// macOS ties a file-based item to the code signature that created it. For an ad-hoc signed
  /// binary that is its code directory hash, which changes on every build. Another build can
  /// overwrite the item's data but cannot delete it (`errSecInvalidOwnerEdit`), and reading it
  /// blocks on a modal prompt for the login keychain password. Nothing suppresses that prompt,
  /// not even an `LAContext` with `interactionNotAllowed`. With `build` set, the item's service
  /// carries that build's identity, so each build reads and replaces only its own items. A
  /// rebuilt app starts signed out instead of hanging on the prompt.
  /// - Parameter build: The identity of the running build, normally its code directory hash, or
  ///   `nil` to share items across builds (tests that create and delete their own items).
  case fileBased(build: String?)
}

/// `SecureStore` host implementation over generic-password Keychain items.
///
/// Items are device-only (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) and never synchronize
/// through iCloud. Each `SecureStoreKey.namespace` selects a Keychain service through
/// `serviceName` (suffixed with the build in ``KeychainStorageMode/fileBased(build:)``), and
/// `SecureStoreKey.account` is the item's account.
public final class KeychainSecureStore: SecureStore, Sendable {
  private let mode: KeychainStorageMode
  private let serviceName: @Sendable (String) -> String
  private let addItem: @Sendable (CFDictionary) -> OSStatus

  /// Creates a store.
  /// - Parameters:
  ///   - mode: Which Keychain to use.
  ///   - serviceName: Maps a namespace to its Keychain service. Tests inject a unique mapping so
  ///     they never touch real items.
  public convenience init(
    mode: KeychainStorageMode = .dataProtection,
    serviceName: @escaping @Sendable (String) -> String = {
      KeychainSecureStore.defaultService(for: $0)
    }
  ) {
    self.init(mode: mode, serviceName: serviceName, addItem: { SecItemAdd($0, nil) })
  }

  /// Creates a store whose new items go through `addItem`, so a failed add can be tested.
  init(
    mode: KeychainStorageMode,
    serviceName: @escaping @Sendable (String) -> String,
    addItem: @escaping @Sendable (CFDictionary) -> OSStatus
  ) {
    self.mode = mode
    self.serviceName = serviceName
    self.addItem = addItem
  }

  /// The production service for a namespace. These names match the existing iOS app, so
  /// credentials it stored remain readable.
  /// - Parameter namespace: The owning flow: `databricks`, `oidc` or `accounts`.
  /// - Returns: The Keychain service name.
  public static func defaultService(for namespace: String) -> String {
    switch namespace {
    case "databricks": "ai.omnigent.ios.databricks-oauth"
    case "oidc": "ai.omnigent.ios.oidc"
    case "accounts": "ai.omnigent.accounts"
    default: "ai.omnigent.\(namespace)"
    }
  }

  /// Reads the value under `key`.
  /// - Parameter key: The item to read.
  /// - Returns: The bytes, or nil when no item exists.
  /// - Throws: `SecureStoreError` when the Keychain fails.
  public func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? {
    var query = baseQuery(for: key)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = unsafe SecItemCopyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess:
      return try Self.itemData(result, of: describe(key))
    case errSecItemNotFound:
      return nil
    default:
      throw Self.failure(status, operation: "read \(describe(key))")
    }
  }

  /// Stores `value` under `key`, replacing any existing value.
  /// - Parameters:
  ///   - key: The item to write.
  ///   - value: The bytes to store.
  /// - Throws: `SecureStoreError` when the Keychain fails.
  public func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) {
    let query = baseQuery(for: key)
    let attributes: [String: Any] = [
      kSecValueData as String: value,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    switch updateStatus {
    case errSecSuccess:
      return
    case errSecItemNotFound:
      var addQuery = query
      for (name, attribute) in attributes {
        addQuery[name] = attribute
      }
      let addStatus = addItem(addQuery as CFDictionary)
      guard addStatus == errSecSuccess else {
        throw Self.failure(addStatus, operation: "write \(describe(key))")
      }
    default:
      throw Self.failure(updateStatus, operation: "update \(describe(key))")
    }
  }

  /// Removes the item under `key`. Deleting an absent item succeeds.
  /// - Parameter key: The item to remove.
  /// - Throws: `SecureStoreError` when the Keychain fails.
  public func delete(key: SecureStoreKey) throws(SecureStoreError) {
    let status = SecItemDelete(baseQuery(for: key) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw Self.failure(status, operation: "delete \(describe(key))")
    }
  }

  private func baseQuery(for key: SecureStoreKey) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service(for: key.namespace),
      kSecAttrAccount as String: key.account,
      kSecAttrSynchronizable as String: false,
    ]
    if mode == .dataProtection {
      query[kSecUseDataProtectionKeychain as String] = true
    }
    return query
  }

  /// The Keychain service of `namespace` in this store's mode.
  /// - Parameter namespace: The owning flow.
  /// - Returns: The service name.
  func service(for namespace: String) -> String {
    switch mode {
    case .dataProtection, .fileBased(build: nil):
      serviceName(namespace)
    case .fileBased(build: let build?):
      "\(serviceName(namespace)).build-\(build)"
    }
  }

  /// The bytes a successful read returned.
  /// - Parameters:
  ///   - result: What the Keychain returned.
  ///   - item: The item's description, for the error.
  /// - Returns: The bytes.
  /// - Throws: `SecureStoreError.Other` when the Keychain returned anything else.
  static func itemData(_ result: CFTypeRef?, of item: String) throws(SecureStoreError) -> Data {
    guard let data = result as? Data else {
      throw .Other(message: "Keychain returned a non-data value for \(item)")
    }
    return data
  }

  private func describe(_ key: SecureStoreKey) -> String {
    "\(service(for: key.namespace)) account \(key.account)"
  }

  /// Maps a failed Keychain status. A locked device is `Unavailable`, which the core treats as
  /// retryable; everything else is `Other`.
  static func failure(_ status: OSStatus, operation: String) -> SecureStoreError {
    let detail = SecCopyErrorMessageString(status, nil) as String? ?? "no description"
    let message = "Keychain could not \(operation): OSStatus \(status) (\(detail))"
    if status == errSecInteractionNotAllowed {
      return .Unavailable(message: message)
    }
    return .Other(message: message)
  }
}

// MARK: - CredentialFileStore

/// `SecureStore` over plain files, one per key, in a directory only the user can read (0700, files
/// 0600). For Debug Mac builds only: without an Apple-issued team ID macOS ties each login
/// keychain item to the exact build that saved it, so every rebuild lost its sign-ins or blocked
/// on a keychain prompt (see `KeychainModeSelection`). Release builds use the keychain.
public final class CredentialFileStore: SecureStore, Sendable {
  private let directory: URL

  /// A store in `directory`, created on the first write.
  /// - Parameter directory: Where the files live, for example the app's Application Support.
  public init(directory: URL) {
    self.directory = directory
  }

  /// Reads the value under `key`.
  /// - Parameter key: The item to read.
  /// - Returns: The bytes, or nil when no item exists.
  /// - Throws: `SecureStoreError` when the file cannot be read.
  public func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? {
    let file = file(for: key)
    do {
      return try Data(contentsOf: file)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    } catch {
      throw .Other(message: "Could not read \(describe(key)) from \(file.path): \(error)")
    }
  }

  /// Stores `value` under `key`, replacing any existing value, readable only by the user.
  /// - Parameters:
  ///   - key: The item to write.
  ///   - value: The bytes to store.
  /// - Throws: `SecureStoreError` when the file cannot be written.
  public func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) {
    let file = file(for: key)
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try value.write(to: file, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    } catch {
      throw .Other(message: "Could not write \(describe(key)) to \(file.path): \(error)")
    }
  }

  /// Deletes the value under `key`; a missing one is not an error.
  /// - Parameter key: The item to delete.
  /// - Throws: `SecureStoreError` when the file cannot be removed.
  public func delete(key: SecureStoreKey) throws(SecureStoreError) {
    let file = file(for: key)
    do {
      try FileManager.default.removeItem(at: file)
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
      return
    } catch {
      throw .Other(message: "Could not delete \(describe(key)) at \(file.path): \(error)")
    }
  }

  /// `<namespace>-<SHA-256 of the account>`: the account can be any string, a URL included.
  private func file(for key: SecureStoreKey) -> URL {
    let digest = SHA256.hash(data: Data(key.account.utf8))
    let account = digest.map { byte in
      let digits = String(byte, radix: 16)
      return byte < 0x10 ? "0" + digits : digits
    }.joined()
    let namespace = key.namespace.filter { $0.isLetter || $0.isNumber || $0 == "-" }
    return directory.appending(path: "\(namespace)-\(account)", directoryHint: .notDirectory)
  }

  private func describe(_ key: SecureStoreKey) -> String {
    "the \(key.namespace) credential"
  }
}
