import CryptoKit
public import Foundation
public import OmnigentCoreFFI
import Security

/// Which Keychain the store uses.
public enum KeychainStorageMode: Sendable, Equatable {
  case dataProtection
  case fileBased(build: String?)
}

/// `SecureStore` host implementation over generic-password Keychain items.
public final class KeychainSecureStore: SecureStore, Sendable {
  private let mode: KeychainStorageMode
  private let serviceName: @Sendable (String) -> String
  private let addItem: @Sendable (CFDictionary) -> OSStatus

  /// Creates a store.
  public convenience init(
    mode: KeychainStorageMode = .dataProtection,
    serviceName: @escaping @Sendable (String) -> String = {
      KeychainSecureStore.defaultService(for: $0)
    }
  ) { self.init(mode: mode, serviceName: serviceName, addItem: { SecItemAdd($0, nil) }) }

  init(
    mode: KeychainStorageMode, serviceName: @escaping @Sendable (String) -> String,
    addItem: @escaping @Sendable (CFDictionary) -> OSStatus
  ) {
    self.mode = mode
    self.serviceName = serviceName
    self.addItem = addItem
  }

  /// The production service for a namespace.
  public static func defaultService(for namespace: String) -> String {
    switch namespace {
    case "databricks": "ai.omnigent.ios.databricks-oauth"
    case "oidc": "ai.omnigent.ios.oidc"
    case "accounts": "ai.omnigent.accounts"
    default: "ai.omnigent.\(namespace)"
    }
  }

  /// Reads the value under `key`.
  public func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? {
    var query = baseQuery(for: key)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = unsafe SecItemCopyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess: return try Self.itemData(result, of: describe(key))
    case errSecItemNotFound: return nil
    default: throw Self.failure(status, operation: "read \(describe(key))")
    }
  }

  /// Stores `value` under `key`, replacing any existing value.
  public func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) {
    let query = baseQuery(for: key)
    let attributes: [String: Any] = [
      kSecValueData as String: value,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    switch updateStatus {
    case errSecSuccess: return
    case errSecItemNotFound:
      let addStatus = addItem(query.merging(attributes) { _, new in new } as CFDictionary)
      guard addStatus == errSecSuccess else {
        throw Self.failure(addStatus, operation: "write \(describe(key))")
      }
    default: throw Self.failure(updateStatus, operation: "update \(describe(key))")
    }
  }

  /// Removes the item under `key`.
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
      kSecAttrAccount as String: key.account, kSecAttrSynchronizable as String: false,
    ]
    if mode == .dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
    return query
  }

  func service(for namespace: String) -> String {
    switch mode {
    case .dataProtection, .fileBased(build: nil): serviceName(namespace)
    case .fileBased(build: let build?): "\(serviceName(namespace)).build-\(build)"
    }
  }

  static func itemData(_ result: CFTypeRef?, of item: String) throws(SecureStoreError) -> Data {
    guard let data = result as? Data else {
      throw .Other(message: "Keychain returned a non-data value for \(item)")
    }
    return data
  }

  private func describe(_ key: SecureStoreKey) -> String {
    "\(service(for: key.namespace)) account \(key.account)"
  }

  static func failure(_ status: OSStatus, operation: String) -> SecureStoreError {
    let detail = SecCopyErrorMessageString(status, nil) as String? ?? "no description"
    let message = "Keychain could not \(operation): OSStatus \(status) (\(detail))"
    return status == errSecInteractionNotAllowed
      ? .Unavailable(message: message) : .Other(message: message)
  }
}

// MARK: - CredentialFileStore

/// `SecureStore` over plain files, one per key, in a directory only the user can read.
public final class CredentialFileStore: SecureStore, Sendable {
  private let directory: URL

  /// A store in `directory`, created on the first write.
  public init(directory: URL) { self.directory = directory }

  /// Reads the value under `key`.
  public func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? {
    let file = file(for: key)
    do { return try Data(contentsOf: file) } catch let error as CocoaError
      where error.code == .fileReadNoSuchFile
    { return nil } catch {
      throw .Other(message: "Could not read \(describe(key)) from \(file.path): \(error)")
    }
  }

  /// Stores `value` under `key`, replacing any existing value, readable only by the user.
  public func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) {
    let file = file(for: key)
    let fileManager = FileManager.default
    do {
      try fileManager.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try value.write(to: file, options: .atomic)
      try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    } catch {
      throw .Other(message: "Could not write \(describe(key)) to \(file.path): \(error)")
    }
  }

  /// Deletes the value under `key`; a missing one is not an error.
  public func delete(key: SecureStoreKey) throws(SecureStoreError) {
    let file = file(for: key)
    do { try FileManager.default.removeItem(at: file) } catch let error as CocoaError
      where error.code == .fileNoSuchFile
    { return } catch {
      throw .Other(message: "Could not delete \(describe(key)) at \(file.path): \(error)")
    }
  }

  private func file(for key: SecureStoreKey) -> URL {
    let account = SHA256.hash(data: Data(key.account.utf8))
      .map { ($0 < 0x10 ? "0" : "") + String($0, radix: 16) }.joined()
    let namespace = key.namespace.filter { $0.isLetter || $0.isNumber || $0 == "-" }
    return directory.appending(path: "\(namespace)-\(account)", directoryHint: .notDirectory)
  }

  private func describe(_ key: SecureStoreKey) -> String { "the \(key.namespace) credential" }
}
