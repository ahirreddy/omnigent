public import Foundation
public import Observation
internal import Security

/// Where a download stands.
nonisolated public enum BrowserDownloadState: Sendable, Hashable {
  /// Receiving data.
  case inProgress
  /// Paused.
  case paused
  /// Finished; the file is at the destination.
  case complete
  /// Cancelled.
  case cancelled
  /// Failed, with the engine's reason.
  case failed(String)

  /// Whether the download stopped for good.
  public var isFinal: Bool {
    switch self {
    case .inProgress, .paused: false
    case .complete, .cancelled, .failed: true
    }
  }
}

/// One download from either engine.
@Observable
public final class BrowserDownload: Identifiable {
  /// Identity.
  public let id = UUID()
  /// What is downloaded.
  public let url: URL?
  /// The file name.
  public let suggestedName: String
  /// Where the file goes.
  public let destination: URL
  /// The engine downloading it.
  public let engine: BrowserEngineKind
  /// Bytes received.
  public package(set) var receivedBytes: Int64 = 0
  /// The size, when known.
  public package(set) var totalBytes: Int64?
  /// Progress state.
  public package(set) var state = BrowserDownloadState.inProgress
  /// The storage identifier of the profile whose tab started it.
  public package(set) var profileIdentifier: String?
  @ObservationIgnored private let cancelAction: () throws(BrowserError) -> Void

  /// Creates a download; `cancel` asks the engine to stop it.
  package init(
    url: URL?, suggestedName: String, destination: URL, engine: BrowserEngineKind,
    totalBytes: Int64?, cancel: @escaping () throws(BrowserError) -> Void
  ) {
    self.url = url
    self.suggestedName = suggestedName
    self.destination = destination
    self.engine = engine
    self.totalBytes = totalBytes
    cancelAction = cancel
  }

  /// Progress in `0...1`, when the size is known.
  public var fractionCompleted: Double? {
    if state == .complete { return 1 }
    guard let totalBytes, totalBytes > 0 else { return nil }
    return min(1, Double(receivedBytes) / Double(totalBytes))
  }

  /// Stops the download.
  public func cancel() throws(BrowserError) {
    guard !state.isFinal else { throw .downloadFailed("The download already stopped.") }
    try cancelAction()
  }
}

/// Every download in the app, newest first. Shared by every tab and both engines.
@Observable
public final class BrowserDownloadCenter {
  /// The app-wide list.
  public static let shared = BrowserDownloadCenter()

  /// The downloads.
  public private(set) var items: [BrowserDownload] = []

  /// Creates an empty list; tests make their own.
  public init() {}

  /// Adds a download at the top.
  public func add(_ download: BrowserDownload) {
    guard !items.contains(where: { $0 === download }) else { return }
    items.insert(download, at: 0)
  }

  /// Removes finished downloads. Files stay on disk.
  public func clearFinished() {
    items.removeAll { $0.state.isFinal }
  }

  /// Removes one profile's finished downloads.
  public func clearFinished(profileIdentifier: String) {
    items.removeAll { $0.state.isFinal && $0.profileIdentifier == profileIdentifier }
  }

  /// One profile's downloads, newest first.
  public func items(profileIdentifier: String) -> [BrowserDownload] {
    items.filter { $0.profileIdentifier == profileIdentifier }
  }

  /// Whether anything is still downloading.
  public var hasActiveDownloads: Bool {
    items.contains { !$0.state.isFinal }
  }
}

/// Download preferences: the save folder and whether to ask each time. Persisted in
/// `UserDefaults`.
@Observable
public final class BrowserDownloadSettings {
  /// Key for the folder path.
  public static let directoryKey = "ai.omnigent.browser.downloads.directory"
  /// Key for the ask flag.
  public static let askKey = "ai.omnigent.browser.downloads.ask"

  @ObservationIgnored private let defaults: UserDefaults

  /// Where downloads go unless the user is asked. Defaults to ~/Downloads.
  public var directory: URL {
    didSet { defaults.set(directory.path, forKey: Self.directoryKey) }
  }

  /// Whether to ask for a location for each download.
  public var askBeforeDownload: Bool {
    didSet { defaults.set(askBeforeDownload, forKey: Self.askKey) }
  }

  /// Reads the settings from `defaults`.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let path = defaults.string(forKey: Self.directoryKey), !path.isEmpty {
      directory = URL(fileURLWithPath: path, isDirectory: true)
    } else {
      directory = URL.downloadsDirectory
    }
    askBeforeDownload = defaults.bool(forKey: Self.askKey)
  }

  /// A destination in `directory` that does not exist yet: "name.ext", then "name 2.ext", ...
  public func uniqueDestination(for suggestedName: String, fileManager: FileManager = .default)
    -> URL
  {
    let cleaned = Self.safeFileName(suggestedName)
    let file = URL(fileURLWithPath: cleaned)
    let base = file.deletingPathExtension().lastPathComponent
    let ext = file.pathExtension
    var candidate = directory.appending(path: cleaned, directoryHint: .notDirectory)
    var counter = 2
    while fileManager.fileExists(atPath: candidate.path) {
      let name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
      candidate = directory.appending(path: name, directoryHint: .notDirectory)
      counter += 1
    }
    return candidate
  }

  /// A name with no path separators and no leading dots, so a server cannot pick the folder.
  public static func safeFileName(_ name: String) -> String {
    let lastComponent = name.split(separator: "/").last.map(String.init) ?? ""
    var cleaned = lastComponent.replacingOccurrences(of: ":", with: "-")
    while cleaned.hasPrefix(".") {
      cleaned.removeFirst()
    }
    return cleaned.isEmpty ? "download" : cleaned
  }
}

/// Where HTTP authentication credentials are kept when the user opts in. Nothing is stored
/// unless the user ticks "Remember in Keychain", and never for ephemeral profiles.
public protocol BrowserCredentialStore: AnyObject {
  /// The stored credential for `space`, if any.
  func credential(for space: BrowserProtectionSpace) throws(BrowserError) -> BrowserCredential?
  /// Stores or replaces the credential for `space`.
  func save(_ credential: BrowserCredential, for space: BrowserProtectionSpace)
    throws(BrowserError)
  /// Removes the credential for `space`. Missing items are not an error.
  func removeCredential(for space: BrowserProtectionSpace) throws(BrowserError)
}

/// The Security calls behind the Keychain store, separate so its handling of each answer can be
/// tested without touching the login Keychain.
struct KeychainItemCalls {
  /// `SecItemCopyMatching`: its status and the item it found.
  var copyMatching: ([String: Any]) -> (status: OSStatus, item: CFTypeRef?)
  /// `SecItemAdd`.
  var add: ([String: Any]) -> OSStatus
  /// `SecItemDelete`.
  var delete: ([String: Any]) -> OSStatus

  // coverage:off the login Keychain; KeychainCredentialStoreTests, run only in the VM
  static let system = Self(
    copyMatching: { query in
      var item: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &item)
      return (status, item)
    },
    add: { item in SecItemAdd(item as CFDictionary, nil) },
    delete: { query in SecItemDelete(query as CFDictionary) })
  // coverage:on
}

/// Internet passwords in the user's Keychain, tagged so only this app's browser items are read.
public final class KeychainBrowserCredentialStore: BrowserCredentialStore {
  /// The app-wide store.
  public static let shared = KeychainBrowserCredentialStore()

  /// Marks the items this store owns (`kSecAttrDescription`).
  public let itemDescription: String

  private let calls: KeychainItemCalls

  /// Creates a store; tests pass their own description to stay apart from real items.
  public convenience init(itemDescription: String = "Omnigent Browser Password") {
    self.init(itemDescription: itemDescription, calls: .system)
  }

  init(itemDescription: String, calls: KeychainItemCalls) {
    self.itemDescription = itemDescription
    self.calls = calls
  }

  private func query(for space: BrowserProtectionSpace) -> [String: Any] {
    [
      kSecClass as String: kSecClassInternetPassword,
      kSecAttrServer as String: space.host,
      kSecAttrPort as String: space.port,
      kSecAttrSecurityDomain as String: space.realm,
      kSecAttrProtocol as String: space.isSecure ? kSecAttrProtocolHTTPS : kSecAttrProtocolHTTP,
      kSecAttrDescription as String: itemDescription,
    ]
  }

  /// See `BrowserCredentialStore.credential(for:)`.
  public func credential(for space: BrowserProtectionSpace) throws(BrowserError)
    -> BrowserCredential?
  {
    var request = query(for: space)
    request[kSecReturnAttributes as String] = true
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    let (status, result) = calls.copyMatching(request)
    if status == errSecItemNotFound {
      return nil
    }
    guard status == errSecSuccess else { throw Self.failure("reading", status) }
    guard let item = result as? [String: Any],
      let account = item[kSecAttrAccount as String] as? String,
      let data = item[kSecValueData as String] as? Data,
      let password = String(bytes: data, encoding: .utf8)
    else {
      throw .credentialStoreFailed("The Keychain item for \(space.host) is malformed.")
    }
    return BrowserCredential(username: account, password: password)
  }

  /// See `BrowserCredentialStore.save(_:for:)`.
  public func save(_ credential: BrowserCredential, for space: BrowserProtectionSpace)
    throws(BrowserError)
  {
    try removeCredential(for: space)
    var item = query(for: space)
    item[kSecAttrAccount as String] = credential.username
    item[kSecValueData as String] = Data(credential.password.utf8)
    item[kSecAttrLabel as String] = "\(space.host) (\(itemDescription))"
    let status = calls.add(item)
    guard status == errSecSuccess else { throw Self.failure("saving", status) }
  }

  /// See `BrowserCredentialStore.removeCredential(for:)`.
  public func removeCredential(for space: BrowserProtectionSpace) throws(BrowserError) {
    let status = calls.delete(query(for: space))
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw Self.failure("removing", status)
    }
  }

  private static func failure(_ operation: String, _ status: OSStatus) -> BrowserError {
    let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
    return .credentialStoreFailed("Keychain \(operation) failed: \(message) (\(status)).")
  }
}

/// Keeps credentials in memory; for tests and previews.
public final class InMemoryBrowserCredentialStore: BrowserCredentialStore {
  private var items: [BrowserProtectionSpace: BrowserCredential] = [:]

  /// Creates an empty store.
  public init() {}

  /// See `BrowserCredentialStore.credential(for:)`.
  public func credential(for space: BrowserProtectionSpace) -> BrowserCredential? {
    items[space]
  }

  /// See `BrowserCredentialStore.save(_:for:)`.
  public func save(_ credential: BrowserCredential, for space: BrowserProtectionSpace) {
    items[space] = credential
  }

  /// See `BrowserCredentialStore.removeCredential(for:)`.
  public func removeCredential(for space: BrowserProtectionSpace) {
    items[space] = nil
  }
}

/// A remembered permission decision.
nonisolated public enum BrowserPermissionDecision: String, Sendable, Hashable, Codable {
  /// Granted.
  case allow
  /// Denied.
  case deny
}

/// Permission decisions per profile and origin. Persistent profiles keep them in
/// `UserDefaults` (one dictionary per profile storage key); ephemeral profiles keep them in
/// memory for the life of the store, so an agent run never leaves decisions behind.
public final class BrowserPermissionStore {
  /// Prefix of the per-profile `UserDefaults` keys.
  public static let defaultsKeyPrefix = "ai.omnigent.browser.permissions."

  /// The app-wide store.
  public static let shared = BrowserPermissionStore()

  private let defaults: UserDefaults
  private var ephemeral: [String: [String: BrowserPermissionDecision]] = [:]

  /// Creates a store over `defaults`.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// The remembered decision covering every permission in `permissions`, or nil when any of
  /// them is undecided. A deny for any of them denies the request.
  public func decision(
    for permissions: BrowserPermissions, origin: String, profile: BrowserProfile
  ) -> BrowserPermissionDecision? {
    let stored = decisions(for: profile)
    var allAllowed = true
    for (permission, _) in BrowserPermissions.named where permissions.contains(permission) {
      switch stored[Self.key(origin: origin, permission: permission)] {
      case .deny: return .deny
      case .allow: continue
      case nil: allAllowed = false
      }
    }
    return allAllowed && !permissions.isEmpty ? .allow : nil
  }

  /// Remembers `decision` for each permission in `permissions`.
  public func record(
    _ decision: BrowserPermissionDecision, for permissions: BrowserPermissions, origin: String,
    profile: BrowserProfile
  ) {
    var stored = decisions(for: profile)
    for (permission, _) in BrowserPermissions.named where permissions.contains(permission) {
      stored[Self.key(origin: origin, permission: permission)] = decision
    }
    save(stored, for: profile)
  }

  /// Every remembered decision for a profile, keyed "origin|permission bit".
  public func decisions(for profile: BrowserProfile) -> [String: BrowserPermissionDecision] {
    switch profile.persistence {
    case .ephemeral:
      return ephemeral[profile.identifier] ?? [:]
    case .persistent:
      let raw = defaults.dictionary(forKey: Self.defaultsKey(profile)) as? [String: String] ?? [:]
      return raw.compactMapValues(BrowserPermissionDecision.init(rawValue:))
    }
  }

  /// Forgets one remembered decision ("origin|permission bit" key from `decisions(for:)`).
  public func forget(key: String, profile: BrowserProfile) {
    var stored = decisions(for: profile)
    stored[key] = nil
    save(stored, for: profile)
  }

  /// Forgets a profile's decisions.
  public func reset(profile: BrowserProfile) {
    switch profile.persistence {
    case .ephemeral: ephemeral[profile.identifier] = nil
    case .persistent: defaults.removeObject(forKey: Self.defaultsKey(profile))
    }
  }

  /// `scheme://host[:port]` of `url`, lowercase; the unit decisions are kept for.
  public static func origin(of url: URL?) -> String {
    guard let url, let scheme = url.scheme?.lowercased() else { return "" }
    let host = url.host(percentEncoded: false)?.lowercased() ?? ""
    let port = url.port.map { ":\($0)" } ?? ""
    return "\(scheme)://\(host)\(port)"
  }

  private func save(_ stored: [String: BrowserPermissionDecision], for profile: BrowserProfile) {
    switch profile.persistence {
    case .ephemeral:
      ephemeral[profile.identifier] = stored
    case .persistent:
      defaults.set(stored.mapValues(\.rawValue), forKey: Self.defaultsKey(profile))
    }
  }

  private static func defaultsKey(_ profile: BrowserProfile) -> String {
    defaultsKeyPrefix + profile.storageKey
  }

  private static func key(origin: String, permission: BrowserPermissions) -> String {
    "\(origin)|\(permission.rawValue)"
  }
}
