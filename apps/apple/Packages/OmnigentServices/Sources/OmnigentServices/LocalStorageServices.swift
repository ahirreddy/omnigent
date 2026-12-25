public import AuthenticationServices
import CryptoKit
public import Foundation
import Network
import OSLog
public import OmnigentCoreFFI
import Security
import Synchronization

#if os(macOS)
  import AppKit
#else
  public import OmnigentPlatform
  import UIKit
#endif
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
  ) { (self.mode, self.serviceName, self.addItem) = (mode, serviceName, addItem) }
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
    (query[kSecReturnData as String], query[kSecMatchLimit as String]) = (true, kSecMatchLimitOne)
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
    let (file, fileManager) = (file(for: key), FileManager.default)
    do {
      try fileManager.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try value.write(to: file, options: .atomic)
      try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    } catch { throw .Other(message: "Could not write \(describe(key)) to \(file.path): \(error)") }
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
    let account = SHA256.hash(data: Data(key.account.utf8)).map {
      ($0 < 0x10 ? "0" : "") + String($0, radix: 16)
    }.joined()
    let namespace = key.namespace.filter { $0.isLetter || $0.isNumber || $0 == "-" }
    return directory.appending(path: "\(namespace)-\(account)", directoryHint: .notDirectory)
  }
  private func describe(_ key: SecureStoreKey) -> String { "the \(key.namespace) credential" }
}
private func encodeJSONText(_ object: Any) throws -> String {
  let data = try JSONSerialization.data(
    withJSONObject: object, options: [.fragmentsAllowed, .withoutEscapingSlashes])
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
    // swiftlint:disable:next legacy_objc_type
    case let number as NSNumber: number.doubleValue.isFinite
    case let array as [Any]: array.allSatisfy(isPropertyListJSONCompatible)
    case let dictionary as [String: Any]: dictionary.values.allSatisfy(isPropertyListJSONCompatible)
    default: false
    }
  }
}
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
  ) { (self.reader, self.forced) = (reader, forced) }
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
  // swiftlint:disable legacy_objc_type
  private static func jsonObject(for value: Any) throws(ManagedPreferenceError) -> Any {
    switch value {
    case let string as String: return string
    case let number as NSNumber:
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
/// One instance of every non-UI host implementation, for the app to hand to the core.
public struct HostServices: Sendable {
  /// The request/response transport.
  public let http: URLSessionHttpTransport
  /// The server-sent event stream transport.
  public let eventStreams: URLSessionEventStreamTransport
  /// The WebSocket transport.
  public let webSockets: URLSessionWebSocketTransport
  /// The monotonic and wall clocks.
  public let clock: SystemClock
  /// Timers and background tasks.
  public let scheduler: TaskScheduler
  /// Secure storage: the Keychain, or files in Debug Mac builds (``CredentialFileStore``).
  public let secureStore: any SecureStore
  /// The system random source.
  public let entropy: SystemEntropySource
  /// UserDefaults-backed settings.
  public let settings: UserDefaultsSettingsStorage
  /// Organization-managed preferences.
  public let managedPreferences: ManagedPreferencesSource
  /// Creates the bundle from explicit parts.
  public init(
    http: URLSessionHttpTransport, eventStreams: URLSessionEventStreamTransport,
    webSockets: URLSessionWebSocketTransport, clock: SystemClock, scheduler: TaskScheduler,
    secureStore: any SecureStore, entropy: SystemEntropySource,
    settings: UserDefaultsSettingsStorage, managedPreferences: ManagedPreferencesSource
  ) {
    (self.http, self.eventStreams, self.webSockets) = (http, eventStreams, webSockets)
    (self.clock, self.scheduler, self.secureStore) = (clock, scheduler, secureStore)
    (self.entropy, self.settings, self.managedPreferences) = (entropy, settings, managedPreferences)
  }
  /// The production bundle.
  public static func live(
    defaults: UserDefaults = .standard, keychainMode: KeychainStorageMode = .dataProtection,
    credentialDirectory: URL? = nil
  ) -> Self {
    make(
      http: URLSessionHttpTransport(routes: liveRelayRoutes),
      eventStreams: URLSessionEventStreamTransport(routes: liveRelayRoutes),
      webSockets: URLSessionWebSocketTransport(routes: liveRelayRoutes),
      secureStore: credentialDirectory.map(CredentialFileStore.init(directory:))
        ?? KeychainSecureStore(mode: keychainMode), defaults: defaults)
  }
  private static func make(
    http: URLSessionHttpTransport, eventStreams: URLSessionEventStreamTransport,
    webSockets: URLSessionWebSocketTransport, secureStore: any SecureStore,
    defaults: UserDefaults = .standard
  ) -> Self {
    Self(
      http: http, eventStreams: eventStreams, webSockets: webSockets, clock: SystemClock(),
      scheduler: TaskScheduler(), secureStore: secureStore, entropy: SystemEntropySource(),
      settings: UserDefaultsSettingsStorage(defaults: defaults),
      managedPreferences: ManagedPreferencesSource())
  }
}
#if os(iOS)
  private let liveRelayRoutes: PhoneRelayRoutes? = .shared
  private var cacheDirectoryProtection: [FileAttributeKey: Any] {
    [.protectionKey: FileProtectionType.completeUnlessOpen]
  }
  extension HostServices {
    /// Every network operation in this session is bound to the confirmed Mac pairing.
    public static func pairedWorkspace(_ link: PhoneRelayLink) -> Self {
      make(
        http: URLSessionHttpTransport(pairedWorkspace: link),
        eventStreams: URLSessionEventStreamTransport(pairedWorkspace: link),
        webSockets: URLSessionWebSocketTransport(pairedWorkspace: link),
        secureStore: PairedCredentialStore())
    }
  }
  private final class PairedCredentialStore: SecureStore {
    func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? { nil }
    func delete(key: SecureStoreKey) throws(SecureStoreError) {}
    func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) {
      throw .Other(message: "Credentials for this connection are managed by the paired Mac.")
    }
  }
#else
  private let liveRelayRoutes: PhoneRelayRoutes? = nil
  private var cacheDirectoryProtection: [FileAttributeKey: Any] { [:] }
#endif
/// Where the core keeps this device's saved copy of sessions (`HostConfig.cacheDirectory`).
public enum MessageCacheDirectory {
  static let name = "MessageCache"
  /// The folder, created when missing.
  public static func prepared(
    fileManager: FileManager = .default, bundleIdentifier: String? = Bundle.main.bundleIdentifier
  ) -> URL? {
    guard let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      servicesLogger.error("The system has no Caches folder; sessions are not saved offline")
      return nil
    }
    let folder = caches.appending(path: bundleIdentifier ?? "ai.omnigent.app").appending(
      path: name, directoryHint: .isDirectory)
    let protection = cacheDirectoryProtection
    do {
      try fileManager.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: protection)
      if !protection.isEmpty {
        try fileManager.setAttributes(protection, ofItemAtPath: folder.path(percentEncoded: false))
      }
    } catch {
      servicesLogger.error(
        "Could not prepare the saved-sessions folder: \(error.localizedDescription, privacy: .public)"
      )
    }
    return folder
  }
}
/// `Clock` host implementation: `ContinuousClock` for monotonic time, `Date` for wall time.
public final class SystemClock: Clock, Sendable {
  private static let origin = ContinuousClock.now
  /// Creates a clock.
  public init() {}
  /// Monotonic milliseconds since the process origin.
  public func monotonicMs() -> UInt64 {
    UInt64(max(0, (ContinuousClock.now - Self.origin) / .milliseconds(1)))
  }
  /// Milliseconds since the Unix epoch, for token expiry.
  public func unixTimeMs() -> UInt64 {
    UInt64(max(0, (Date().timeIntervalSince1970 * 1000).rounded(.down)))
  }
}
/// `EntropySource` host implementation backed by `SecRandomCopyBytes`.
public final class SystemEntropySource: EntropySource, Sendable {
  private let fill: @Sendable (inout [UInt8]) -> OSStatus
  /// Creates an entropy source over the system's generator.
  public convenience init() {
    self.init(fill: { bytes in unsafe SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) })
  }
  init(fill: @escaping @Sendable (inout [UInt8]) -> OSStatus) { self.fill = fill }
  /// Returns exactly `len` cryptographically secure random bytes.
  public func randomBytes(len: UInt32) throws(EntropyError) -> Data {
    guard len > 0 else { return Data() }
    var bytes = [UInt8](repeating: 0, count: Int(len))
    let status = fill(&bytes)
    guard status == errSecSuccess else {
      throw .Unavailable(message: "SecRandomCopyBytes failed with OSStatus \(status)")
    }
    return Data(bytes)
  }
}
/// `Scheduler` host implementation on Swift concurrency.
public final class TaskScheduler: Scheduler, Sendable {
  /// Creates a scheduler.
  public init() {}
  /// Sleeps for `delayMs` on the continuous clock.
  public func sleep(delayMs: UInt64) async {
    do { try await Task.sleep(for: .milliseconds(delayMs)) } catch {
      assert(error is CancellationError, "Task.sleep threw an unexpected error: \(error)")
    }
  }
  /// Runs `task` in an unstructured background task.
  public func spawn(task: CoreTask) { Task(priority: .userInitiated) { await task.run() } }
}
/// One reading of the device's route to the network.
public struct NetworkPath: Equatable, Sendable {
  /// A route exists.
  public var isSatisfied: Bool
  /// The interfaces it uses, by name (`en0`, `utun3`); another set is another network or a VPN.
  public var interfaces: [String]
  /// Creates a reading.
  public init(isSatisfied: Bool, interfaces: [String]) {
    (self.isSatisfied, self.interfaces) = (isSatisfied, interfaces)
  }
  /// Whether this reading, after `previous`, is a network coming back or a new one.
  public func isReturn(after previous: Self?) -> Bool {
    guard isSatisfied, let previous else { return false }
    return !previous.isSatisfied || previous.interfaces != interfaces
  }
}
/// The device's network route as it changes (`NWPathMonitor`).
public enum NetworkPathMonitor {
  /// The current reading, then one per change.
  public static func paths() -> AsyncStream<NetworkPath> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let box = UncheckedBox(NWPathMonitor())
      box.value.pathUpdateHandler = { path in
        continuation.yield(
          NetworkPath(
            isSatisfied: path.status == .satisfied, interfaces: path.availableInterfaces.map(\.name)
          ))
      }
      continuation.onTermination = { _ in box.value.cancel() }
      box.value.start(queue: DispatchQueue(label: "ai.omnigent.network-path"))
    }
  }
}
/// Why a loopback redirect wait failed.
public enum LoopbackRedirectError: Error, Sendable, Equatable {
  case alreadyStarted, notStarted, alreadyWaiting, cancelled
  case failed(message: String)
}
/// Receives one OAuth redirect on `http://<host>:<port><path>`.
public final class LoopbackRedirectListener: Sendable {
  private static let maximumHeadBytes = 16 * 1024
  private typealias StartWaiter = CheckedContinuation<Result<UInt16, LoopbackRedirectError>, Never>
  private typealias CallbackWaiter = CheckedContinuation<Result<URL, LoopbackRedirectError>, Never>
  private struct State {
    var listener: NWListener?
    var path: String?
    var host = "127.0.0.1"
    var startWaiter: StartWaiter?
    var callbackWaiter: CallbackWaiter?
    var outcome: Result<URL, LoopbackRedirectError>?
  }
  private let state = Mutex(State())
  private let queue = DispatchQueue(label: "ai.omnigent.loopback-redirect")
  private let makeListener: @Sendable (NWParameters) throws -> NWListener
  private let successMessage: String
  /// The page's text when the sign-in finished in the system browser.
  public static let closeWindowMessage = "Sign-in complete. You can close this window."
  /// Creates a listener.
  public convenience init(successMessage: String = closeWindowMessage) {
    self.init(successMessage: successMessage, makeListener: { try NWListener(using: $0, on: .any) })
  }
  init(
    successMessage: String = closeWindowMessage,
    makeListener: @escaping @Sendable (NWParameters) throws -> NWListener
  ) { (self.successMessage, self.makeListener) = (successMessage, makeListener) }
  /// Binds an ephemeral port on the loopback interface.
  public func start(path: String, host: String = "127.0.0.1") async throws(LoopbackRedirectError)
    -> URL
  {
    guard path.hasPrefix("/") else {
      throw .failed(message: "The redirect path must start with /: \(path)")
    }
    guard host == "127.0.0.1" || host == "localhost" else {
      throw .failed(message: "The redirect host must be 127.0.0.1 or localhost: \(host)")
    }
    state.withLock { $0.host = host }
    let result = await withCheckedContinuation { (continuation: StartWaiter) in
      let parameters = NWParameters.tcp
      (parameters.acceptLocalOnly, parameters.requiredInterfaceType) = (true, .loopback)
      let listener: NWListener
      do { listener = try makeListener(parameters) } catch {
        continuation.resume(
          returning: .failure(.failed(message: "The listener could not be created: \(error)")))
        return
      }
      let accepted = state.withLock { state -> Bool in
        guard state.listener == nil, state.outcome == nil else { return false }
        (state.listener, state.path, state.startWaiter) = (listener, path, continuation)
        return true
      }
      guard accepted else {
        listener.cancel()
        continuation.resume(returning: .failure(.alreadyStarted))
        return
      }
      listener.stateUpdateHandler = { [self] in listenerStateChanged($0) }
      listener.newConnectionHandler = { [self] in accept($0) }
      listener.start(queue: queue)
    }
    let port = try result.get()
    guard let url = Self.callbackURL(host: host, port: port, target: path) else {
      throw .failed(message: "The redirect URL could not be formed for \(path).")
    }
    return url
  }
  /// Waits for the redirect.
  public func waitForCallback() async throws(LoopbackRedirectError) -> URL {
    let result = await withTaskCancellationHandler(
      operation: {
        await withCheckedContinuation { (continuation: CallbackWaiter) in
          let immediate = state.withLock { state -> Result<URL, LoopbackRedirectError>? in
            if let outcome = state.outcome { return outcome }
            guard state.listener != nil else { return .failure(.notStarted) }
            guard state.callbackWaiter == nil else { return .failure(.alreadyWaiting) }
            state.callbackWaiter = continuation
            return nil
          }
          if let immediate { continuation.resume(returning: immediate) }
        }
      }, onCancel: { self.cancel() })
    return try result.get()
  }
  /// Stops listening and fails any pending wait with ``LoopbackRedirectError/cancelled``.
  public func cancel() { finish(.failure(.cancelled)) }
  private func finish(
    _ outcome: Result<URL, LoopbackRedirectError>, startFailure: LoopbackRedirectError = .cancelled
  ) {
    let pending = state.withLock { state -> (NWListener?, CallbackWaiter?, StartWaiter?)? in
      guard state.outcome == nil else { return nil }
      state.outcome = outcome
      let tuple = (state.listener, state.callbackWaiter, state.startWaiter)
      (state.callbackWaiter, state.startWaiter) = (nil, nil)
      return tuple
    }
    guard let (listener, callback, start) = pending else { return }
    listener?.stateUpdateHandler = nil
    listener?.newConnectionHandler = nil
    listener?.cancel()
    start?.resume(returning: .failure(startFailure))
    callback?.resume(returning: outcome)
  }
  private func listenerStateChanged(_ newState: NWListener.State) {
    switch newState {
    case .ready:
      let (port, startWaiter) = state.withLock { state -> (UInt16?, StartWaiter?) in
        guard let port = state.listener?.port?.rawValue else { return (nil, nil) }
        defer { state.startWaiter = nil }
        return (port, state.startWaiter)
      }
      if let port {
        startWaiter?.resume(returning: .success(port))
      } else {
        let error = LoopbackRedirectError.failed(message: "The listener is ready without a port.")
        finish(.failure(error), startFailure: error)
      }
    case .failed(let error):
      let message = "The listener failed: \(error)"
      servicesLogger.error("\(message)")
      finish(.failure(.failed(message: message)), startFailure: .failed(message: message))
    default: return
    }
  }
  private func accept(_ connection: NWConnection) {
    guard state.withLock({ $0.outcome == nil }) else {
      connection.cancel()
      return
    }
    connection.start(queue: queue)
    receive(connection, buffer: Data())
  }
  private func receive(_ connection: NWConnection, buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) {
      [self] content, _, isComplete, error in
      var buffer = buffer
      if let content { buffer.append(content) }
      if let error {
        servicesLogger.error("Loopback redirect connection failed: \(error)")
        connection.cancel()
      } else if let line = Self.requestLine(in: buffer) {
        let (expected, port, host) = state.withLock {
          ($0.path, $0.listener?.port?.rawValue, $0.host)
        }
        switch Self.decision(for: line, expectedPath: expected, port: port, host: host) {
        case .refuse(let status, let reason, let body):
          respond(on: connection, status: status, reason: reason, body: body)
        case .complete(let url):
          respond(
            on: connection, status: 200, reason: "OK",
            body: "<!doctype html><title>Omnigent</title><p>\(successMessage)</p>")
          finish(.success(url))
        }
      } else if buffer.count > Self.maximumHeadBytes {
        respond(on: connection, status: 400, reason: "Bad Request", body: "Request too large.")
      } else if isComplete {
        connection.cancel()
      } else {
        receive(connection, buffer: buffer)
      }
    }
  }
  private func respond(on connection: NWConnection, status: Int, reason: String, body: String) {
    let payload = Data(body.utf8)
    let head =
      "HTTP/1.1 \(status) \(reason)\r\nContent-Type: text/html; charset=utf-8\r\n"
      + "Content-Length: \(payload.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    connection.send(
      content: Data(head.utf8) + payload,
      completion: .contentProcessed { error in
        if let error { servicesLogger.error("Loopback redirect response failed: \(error)") }
        connection.cancel()
      })
  }
  enum RequestDecision: Equatable {
    case complete(URL)
    case refuse(status: Int, reason: String, body: String)
  }
  struct RequestLine: Equatable {
    let method: String
    let target: String
  }
  static func decision(for line: RequestLine, expectedPath: String?, port: UInt16?, host: String)
    -> RequestDecision
  {
    let malformed = RequestDecision.refuse(
      status: 400, reason: "Bad Request", body: "Malformed request.")
    guard !line.method.isEmpty else { return malformed }
    guard line.method == "GET" else {
      return .refuse(status: 405, reason: "Method Not Allowed", body: "Method not allowed.")
    }
    let requestPath = line.target.split(separator: "?", maxSplits: 1).first.map(String.init)
    guard requestPath == expectedPath else {
      return .refuse(status: 404, reason: "Not Found", body: "Not found.")
    }
    return callbackURL(host: host, port: port, target: line.target).map(RequestDecision.complete)
      ?? malformed
  }
  private static func callbackURL(host: String, port: UInt16?, target: String) -> URL? {
    port.flatMap { URL(string: "http://\(host):\($0)\(target)") }
  }
  static func requestLine(in buffer: Data) -> RequestLine? {
    guard buffer.firstRange(of: Data("\r\n\r\n".utf8)) != nil else { return nil }
    guard
      let firstLine = String(bytes: buffer, encoding: .utf8)?.components(separatedBy: "\r\n").first
    else { return RequestLine(method: "", target: "") }
    let parts = firstLine.split(separator: " ")
    return parts.count == 3
      ? RequestLine(method: String(parts[0]), target: String(parts[1]))
      : RequestLine(method: "", target: "")
  }
}
/// Supplies the window that the sign-in sheet attaches to.
@MainActor public protocol WebAuthenticationAnchorProviding: AnyObject {
  func presentationAnchor() -> ASPresentationAnchor?
}
/// The callback forms `ASWebAuthenticationSession` can receive.
public enum WebAuthenticationCallback: Sendable, Equatable {
  case customScheme(String)
  case https(host: String, path: String)
}
/// Why an interactive sign-in did not produce a callback.
public enum WebAuthenticationError: Error, Sendable, Equatable {
  case cancelled
  case failed(message: String)
}
private typealias OutcomeContinuation = CheckedContinuation<
  Result<URL, WebAuthenticationError>, Never
>
@MainActor protocol WebAuthenticationSessionRunning: AnyObject {
  var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)? {
    get set
  }
  var prefersEphemeralWebBrowserSession: Bool { get set }
  func start() -> Bool
  func cancel()
}
extension ASWebAuthenticationSession: WebAuthenticationSessionRunning {}
/// Runs an `ASWebAuthenticationSession` for OIDC sign-in and returns its callback URL.
@MainActor public final class WebAuthenticationPresenter {
  typealias SessionFactory =
    @MainActor (URL, WebAuthenticationCallback, @escaping @Sendable (URL?, (any Error)?) -> Void) ->
    any WebAuthenticationSessionRunning
  private let makeSession: SessionFactory
  private var activeSession: (any WebAuthenticationSessionRunning)?
  private var presentationContext: SignInPresentationContext?
  /// Creates a presenter.
  public convenience init() { self.init(makeSession: Self.makeSystemSession) }
  init(makeSession: @escaping SessionFactory) { self.makeSession = makeSession }
  static func makeSystemSession(
    url: URL, callback: WebAuthenticationCallback,
    completion: @escaping @Sendable (URL?, (any Error)?) -> Void
  ) -> any WebAuthenticationSessionRunning {
    let sessionCallback: ASWebAuthenticationSession.Callback =
      switch callback {
      case .customScheme(let scheme): .customScheme(scheme)
      case .https(let host, let path): .https(host: host, path: path)
      }
    return ASWebAuthenticationSession(
      url: url, callback: sessionCallback, completionHandler: completion)
  }
  /// Presents the sign-in page and waits for the callback.
  public func authenticate(
    url: URL, callback: WebAuthenticationCallback, prefersEphemeralSession: Bool = false,
    anchorProvider: any WebAuthenticationAnchorProviding
  ) async throws(WebAuthenticationError) -> URL {
    guard activeSession == nil else { throw .failed(message: "A sign-in is already in progress.") }
    guard let anchor = anchorProvider.presentationAnchor() else {
      throw .failed(message: "No window is available to present the sign-in sheet.")
    }
    let context = SignInPresentationContext(anchor: anchor)
    presentationContext = context
    defer { (activeSession, presentationContext) = (nil, nil) }
    let waiter = OutcomeWaiter()
    let outcome = await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: OutcomeContinuation) in
        guard waiter.wait(continuation) else { return }
        let session = makeSession(url, callback) { @Sendable callbackURL, error in
          waiter.resume(returning: Self.outcome(callbackURL: callbackURL, error: error))
        }
        session.presentationContextProvider = context
        session.prefersEphemeralWebBrowserSession = prefersEphemeralSession
        activeSession = session
        if !session.start() {
          waiter.resume(
            returning: .failure(.failed(message: "The sign-in session could not start.")))
        }
      }
    } onCancel: {
      waiter.resume(returning: .failure(.cancelled))
    }
    if Task.isCancelled { activeSession?.cancel() }
    return try outcome.get()
  }
  nonisolated static func outcome(callbackURL: URL?, error: (any Error)?) -> Result<
    URL, WebAuthenticationError
  > {
    if let error {
      return (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
        ? .failure(.cancelled) : .failure(.failed(message: error.localizedDescription))
    }
    return callbackURL.map(Result.success)
      ?? .failure(.failed(message: "The sign-in session ended without a callback URL."))
  }
}
@MainActor
private final class SignInPresentationContext: NSObject,
  ASWebAuthenticationPresentationContextProviding
{
  private let anchor: ASPresentationAnchor
  init(anchor: ASPresentationAnchor) { self.anchor = anchor }
  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    anchor
  }
}
private final class OutcomeWaiter: Sendable {
  private struct State {
    var continuation: OutcomeContinuation?
    var early: Result<URL, WebAuthenticationError>?
    var resumed = false
  }
  private let state = Mutex(State())
  func wait(_ continuation: OutcomeContinuation) -> Bool {
    let early = state.withLock { state -> Result<URL, WebAuthenticationError>? in
      if let early = state.early {
        state.resumed = true
        return early
      }
      state.continuation = continuation
      return nil
    }
    if let early {
      continuation.resume(returning: early)
      return false
    }
    return true
  }
  func resume(returning outcome: Result<URL, WebAuthenticationError>) {
    let waiting = state.withLock { state -> OutcomeContinuation? in
      guard !state.resumed else { return nil }
      guard let continuation = state.continuation else {
        if state.early == nil { state.early = outcome }
        return nil
      }
      (state.resumed, state.continuation) = (true, nil)
      return continuation
    }
    waiting?.resume(returning: outcome)
  }
}
/// Presents from the app's key window.
@MainActor public final class KeyWindowAnchorProvider: WebAuthenticationAnchorProviding {
  /// Creates a provider.
  public init() {}
  /// The key window, or the main window on macOS when no window is key.
  public func presentationAnchor() -> ASPresentationAnchor? {
    #if os(macOS)
      NSApplication.shared.keyWindow ?? NSApplication.shared.mainWindow
    #else
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        .first { $0.isKeyWindow }
    #endif
  }
}
