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
  public convenience init(mode: KeychainStorageMode = .dataProtection, serviceName: @escaping @Sendable (String) -> String = KeychainSecureStore.defaultService(for:)) {
    self.init(mode: mode, serviceName: serviceName, addItem: { SecItemAdd($0, nil) })
  }
  init(mode: KeychainStorageMode, serviceName: @escaping @Sendable (String) -> String, addItem: @escaping @Sendable (CFDictionary) -> OSStatus) {
    (self.mode, self.serviceName, self.addItem) = (mode, serviceName, addItem)
  }
  /// The production service for a namespace.
  public static func defaultService(for namespace: String) -> String {
    ["databricks": "ai.omnigent.ios.databricks-oauth", "oidc": "ai.omnigent.ios.oidc", "accounts": "ai.omnigent.accounts"][namespace] ?? "ai.omnigent.\(namespace)"
  }
  /// Reads the value under `key`.
  public func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? {
    var (query, result): ([CFString: Any], CFTypeRef?) = (baseQuery(for: key), nil)
    (query[kSecReturnData], query[kSecMatchLimit]) = (true, kSecMatchLimitOne)
    return switch unsafe SecItemCopyMatching(query as CFDictionary, &result) {
    case errSecSuccess: try Self.itemData(result, of: describe(key))
    case errSecItemNotFound: nil
    case let status: throw Self.failure(status, operation: "read \(describe(key))")
    }
  }
  /// Stores `value` under `key`, replacing any existing value.
  public func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) {
    let query = baseQuery(for: key)
    let attrs: [CFString: Any] = [kSecValueData: value, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
    switch SecItemUpdate(query as CFDictionary, attrs as CFDictionary) {
    case errSecSuccess: return
    case errSecItemNotFound:
      let status = addItem(query.merging(attrs) { _, new in new } as CFDictionary)
      guard status == errSecSuccess else { throw Self.failure(status, operation: "write \(describe(key))") }
    case let status: throw Self.failure(status, operation: "update \(describe(key))")
    }
  }
  /// Removes the item under `key`.
  public func delete(key: SecureStoreKey) throws(SecureStoreError) {
    let status = SecItemDelete(baseQuery(for: key) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.failure(status, operation: "delete \(describe(key))") }
  }
  private func baseQuery(for key: SecureStoreKey) -> [CFString: Any] {
    var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service(for: key.namespace), kSecAttrAccount: key.account, kSecAttrSynchronizable: false]
    if mode == .dataProtection { query[kSecUseDataProtectionKeychain] = true }
    return query
  }
  func service(for namespace: String) -> String {
    if case .fileBased(let build?) = mode { return "\(serviceName(namespace)).build-\(build)" }
    return serviceName(namespace)
  }
  static func itemData(_ result: CFTypeRef?, of item: String) throws(SecureStoreError) -> Data {
    guard let data = result as? Data else { throw .Other(message: "Keychain returned a non-data value for \(item)") }
    return data
  }
  private func describe(_ key: SecureStoreKey) -> String { "\(service(for: key.namespace)) account \(key.account)" }
  static func failure(_ status: OSStatus, operation: String) -> SecureStoreError {
    let msg = "Keychain could not \(operation): OSStatus \(status) (\(SecCopyErrorMessageString(status, nil) as String? ?? "no description"))"
    return status == errSecInteractionNotAllowed ? .Unavailable(message: msg) : .Other(message: msg)
  }
}
/// `SecureStore` over plain files, one per key, in a directory only the user can read.
public final class CredentialFileStore: SecureStore, Sendable {
  private let directory: URL
  /// A store in `directory`, created on the first write.
  public init(directory: URL) { self.directory = directory }
  /// Reads the value under `key`.
  public func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? {
    try access("read", "from", key, missing: .fileReadNoSuchFile) { try Data(contentsOf: $0) }
  }
  /// Stores `value` under `key`, replacing any existing value, readable only by the user.
  public func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) {
    _ = try access("write", "to", key) { path in
      let mgr = FileManager.default
      try mgr.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try mgr.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try value.write(to: path, options: .atomic)
      try mgr.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }
  }
  /// Deletes the value under `key`; a missing one is not an error.
  public func delete(key: SecureStoreKey) throws(SecureStoreError) {
    _ = try access("delete", "at", key, missing: .fileNoSuchFile) { try FileManager.default.removeItem(at: $0) }
  }
  private func access<Value>(_ verb: String, _ prep: String, _ key: SecureStoreKey, missing: CocoaError.Code? = nil, _ body: (URL) throws -> Value) throws(SecureStoreError) -> Value? {
    let acct = SHA256.hash(data: Data(key.account.utf8)).map { ($0 < 0x10 ? "0" : "") + String($0, radix: 16) }.joined()
    let path = directory.appending(path: "\(key.namespace.filter { $0.isLetter || $0.isNumber || $0 == "-" })-\(acct)", directoryHint: .notDirectory)
    do { return try body(path) } catch let err as CocoaError where err.code == missing { return nil }
    catch { throw .Other(message: "Could not \(verb) the \(key.namespace) credential \(prep) \(path.path): \(error)") }
  }
}
private func encodeJSONText(_ object: Any) throws -> String {
  // swiftlint:disable:next optional_data_string_conversion
  try String(decoding: JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
}
/// `SettingsStorage` host implementation over `UserDefaults`.
public final class UserDefaultsSettingsStorage: SettingsStorage, Sendable {
  private let store: UncheckedBox<UserDefaults>
  /// Creates a storage over `defaults`.
  public init(defaults: UserDefaults = .standard) { store = UncheckedBox(defaults) }
  /// The stored value under `key`, as JSON text.
  public func get(key: String) throws(SettingsStorageError) -> String? {
    guard let object = store.value.object(forKey: key) else { return nil }
    guard Self.isPropertyListJSONCompatible(object) else { throw .Failed(message: "Setting \(key) holds a \(type(of: object)) value, which has no JSON form") }
    do { return try encodeJSONText(object) } catch { throw .Failed(message: "Setting \(key) could not be encoded as JSON: \(error)") }
  }
  /// Stores `value` under `key`, parsing it as JSON.
  public func set(key: String, value: String?) throws(SettingsStorageError) {
    let parsed: Any
    do { parsed = try value.map { try JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) } ?? NSNull() }
    catch { throw .Failed(message: "Setting \(key) is not valid JSON: \(error.localizedDescription)") }
    if parsed is NSNull { store.value.removeObject(forKey: key) }
    else if Self.isPropertyListJSONCompatible(parsed) { store.value.set(parsed, forKey: key) }
    else { throw .Failed(message: "Setting \(key) holds JSON null inside a container, which cannot be stored") }
  }
  static func isPropertyListJSONCompatible(_ value: Any) -> Bool {
    switch value {
    case is String: true
    // swiftlint:disable:next legacy_objc_type
    case let number as NSNumber: number.doubleValue.isFinite
    case let array as [Any]: array.allSatisfy(isPropertyListJSONCompatible)
    case let dict as [String: Any]: dict.values.allSatisfy(isPropertyListJSONCompatible)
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
    self.init(reader: { CFPreferencesCopyAppValue($0 as CFString, $1 as CFString) }, forced: { CFPreferencesAppValueIsForced($0 as CFString, $1 as CFString) })
  }
  /// Creates a source over injected readers.
  public init(reader: @escaping @Sendable (_ key: String, _ domain: String) -> Any?, forced: @escaping @Sendable (_ key: String, _ domain: String) -> Bool) {
    (self.reader, self.forced) = (reader, forced)
  }
  /// The JSON text of `key` in `domain`.
  public func value(key: String, domain: String) -> String? {
    guard let raw = reader(key, domain) else { return nil }
    do { return try Self.jsonText(for: raw) } catch {
      servicesLogger.error("Managed preference \(key) in \(domain) is not convertible to JSON: \(String(describing: error))")
      return nil
    }
  }
  /// Whether an administrator forces `key` in `domain`.
  public func isForced(key: String, domain: String) -> Bool { forced(key, domain) }
  /// Converts a property-list value to JSON text.
  public static func jsonText(for value: Any) throws(ManagedPreferenceError) -> String {
    let obj = try jsonObject(for: value)
    do { return try encodeJSONText(obj) } catch { throw .unsupportedType(String(describing: error)) }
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
    case let array as [Any]: return try array.map { elem throws(ManagedPreferenceError) -> Any in try jsonObject(for: elem) }
    case let dict as [String: Any]: return try dict.mapValues { elem throws(ManagedPreferenceError) -> Any in try jsonObject(for: elem) }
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
  public init(http: URLSessionHttpTransport, eventStreams: URLSessionEventStreamTransport, webSockets: URLSessionWebSocketTransport, clock: SystemClock, scheduler: TaskScheduler, secureStore: any SecureStore, entropy: SystemEntropySource, settings: UserDefaultsSettingsStorage, managedPreferences: ManagedPreferencesSource) {
    (self.http, self.eventStreams, self.webSockets, self.clock, self.scheduler, self.secureStore, self.entropy, self.settings, self.managedPreferences) = (
      http, eventStreams, webSockets, clock, scheduler, secureStore, entropy, settings, managedPreferences)
  }
  /// The production bundle.
  public static func live(defaults: UserDefaults = .standard, keychainMode: KeychainStorageMode = .dataProtection, credentialDirectory: URL? = nil) -> Self {
    make(http: .init(routes: liveRelayRoutes), eventStreams: .init(routes: liveRelayRoutes), webSockets: .init(routes: liveRelayRoutes),
      secureStore: credentialDirectory.map(CredentialFileStore.init(directory:)) ?? KeychainSecureStore(mode: keychainMode), defaults: defaults)
  }
  private static func make(http: URLSessionHttpTransport, eventStreams: URLSessionEventStreamTransport, webSockets: URLSessionWebSocketTransport, secureStore: any SecureStore, defaults: UserDefaults = .standard) -> Self {
    Self(http: http, eventStreams: eventStreams, webSockets: webSockets, clock: SystemClock(), scheduler: TaskScheduler(), secureStore: secureStore, entropy: SystemEntropySource(), settings: UserDefaultsSettingsStorage(defaults: defaults), managedPreferences: ManagedPreferencesSource())
  }
}
#if os(iOS)
  private let liveRelayRoutes: PhoneRelayRoutes? = .shared
  private var cacheDirectoryProtection: [FileAttributeKey: Any] { [.protectionKey: FileProtectionType.completeUnlessOpen] }
  extension HostServices {
    /// Every network operation in this session is bound to the confirmed Mac pairing.
    public static func pairedWorkspace(_ link: PhoneRelayLink) -> Self {
      make(http: .init(pairedWorkspace: link), eventStreams: .init(pairedWorkspace: link), webSockets: .init(pairedWorkspace: link), secureStore: PairedCredentialStore())
    }
  }
  private final class PairedCredentialStore: SecureStore {
    func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? { nil }
    func delete(key: SecureStoreKey) throws(SecureStoreError) {}
    func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) { throw .Other(message: "Credentials for this connection are managed by the paired Mac.") }
  }
#else
  private let liveRelayRoutes: PhoneRelayRoutes? = nil
  private var cacheDirectoryProtection: [FileAttributeKey: Any] { [:] }
#endif
/// Where the core keeps this device's saved copy of sessions (`HostConfig.cacheDirectory`).
public enum MessageCacheDirectory {
  static let name = "MessageCache"
  /// The folder, created when missing.
  public static func prepared(fileManager: FileManager = .default, bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> URL? {
    guard let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      servicesLogger.error("The system has no Caches folder; sessions are not saved offline")
      return nil
    }
    let (folder, protection) = (caches.appending(path: bundleIdentifier ?? "ai.omnigent.app").appending(path: name, directoryHint: .isDirectory), cacheDirectoryProtection)
    do {
      try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
      if !protection.isEmpty { try fileManager.setAttributes(protection, ofItemAtPath: folder.path(percentEncoded: false)) }
    } catch { servicesLogger.error("Could not prepare the saved-sessions folder: \(error.localizedDescription, privacy: .public)") }
    return folder
  }
}
/// `Clock` host implementation: `ContinuousClock` for monotonic time, `Date` for wall time.
public final class SystemClock: Clock, Sendable {
  private static let origin = ContinuousClock.now
  /// Creates a clock.
  public init() {}
  /// Monotonic milliseconds since the process origin.
  public func monotonicMs() -> UInt64 { UInt64(max(0, (ContinuousClock.now - Self.origin) / .milliseconds(1))) }
  /// Milliseconds since the Unix epoch, for token expiry.
  public func unixTimeMs() -> UInt64 { UInt64(max(0, (Date().timeIntervalSince1970 * 1000).rounded(.down))) }
}
/// `EntropySource` host implementation backed by `SecRandomCopyBytes`.
public final class SystemEntropySource: EntropySource, Sendable {
  private let fill: @Sendable (inout [UInt8]) -> OSStatus
  /// Creates an entropy source over the system's generator.
  public convenience init() { self.init(fill: { bytes in unsafe SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) }) }
  init(fill: @escaping @Sendable (inout [UInt8]) -> OSStatus) { self.fill = fill }
  /// Returns exactly `len` cryptographically secure random bytes.
  public func randomBytes(len: UInt32) throws(EntropyError) -> Data {
    guard len > 0 else { return Data() }
    var bytes = [UInt8](repeating: 0, count: Int(len))
    let status = fill(&bytes)
    guard status == errSecSuccess else { throw .Unavailable(message: "SecRandomCopyBytes failed with OSStatus \(status)") }
    return Data(bytes)
  }
}
/// `Scheduler` host implementation on Swift concurrency.
public final class TaskScheduler: Scheduler, Sendable {
  /// Creates a scheduler.
  public init() {}
  /// Sleeps for `delayMs` on the continuous clock.
  public func sleep(delayMs: UInt64) async {
    do { try await Task.sleep(for: .milliseconds(delayMs)) } catch { assert(error is CancellationError, "Task.sleep threw an unexpected error: \(error)") }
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
  public init(isSatisfied: Bool, interfaces: [String]) { (self.isSatisfied, self.interfaces) = (isSatisfied, interfaces) }
  /// Whether this reading, after `previous`, is a network coming back or a new one.
  public func isReturn(after previous: Self?) -> Bool { isSatisfied && previous.map { !$0.isSatisfied || $0.interfaces != interfaces } == true }
}
/// The device's network route as it changes (`NWPathMonitor`).
public enum NetworkPathMonitor {
  /// The current reading, then one per change.
  public static func paths() -> AsyncStream<NetworkPath> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { cont in
      let box = UncheckedBox(NWPathMonitor())
      box.value.pathUpdateHandler = { cont.yield(NetworkPath(isSatisfied: $0.status == .satisfied, interfaces: $0.availableInterfaces.map(\.name))) }
      cont.onTermination = { _ in box.value.cancel() }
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
  private struct Pending {
    let listener: NWListener?
    let callback: CallbackWaiter?
    let start: StartWaiter?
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
  init(successMessage: String = closeWindowMessage, makeListener: @escaping @Sendable (NWParameters) throws -> NWListener) {
    (self.successMessage, self.makeListener) = (successMessage, makeListener)
  }
  /// Binds an ephemeral port on the loopback interface.
  public func start(path: String, host: String = "127.0.0.1") async throws(LoopbackRedirectError) -> URL {
    guard path.hasPrefix("/") else { throw .failed(message: "The redirect path must start with /: \(path)") }
    guard host == "127.0.0.1" || host == "localhost" else { throw .failed(message: "The redirect host must be 127.0.0.1 or localhost: \(host)") }
    state.withLock { $0.host = host }
    let result = await withCheckedContinuation { (cont: StartWaiter) in
      let params = NWParameters.tcp
      (params.acceptLocalOnly, params.requiredInterfaceType) = (true, .loopback)
      let listener: NWListener
      do { listener = try makeListener(params) } catch { return cont.resume(returning: .failure(.failed(message: "The listener could not be created: \(error)"))) }
      guard state.withLock({ state -> Bool in
        guard state.listener == nil, state.outcome == nil else { return false }
        (state.listener, state.path, state.startWaiter) = (listener, path, cont)
        return true
      }) else {
        listener.cancel()
        return cont.resume(returning: .failure(.alreadyStarted))
      }
      (listener.stateUpdateHandler, listener.newConnectionHandler) = ({ [self] in listenerStateChanged($0) }, { [self] in accept($0) })
      listener.start(queue: queue)
    }
    guard let url = Self.callbackURL(host: host, port: try result.get(), target: path) else { throw .failed(message: "The redirect URL could not be formed for \(path).") }
    return url
  }
  /// Waits for the redirect.
  public func waitForCallback() async throws(LoopbackRedirectError) -> URL {
    try await withTaskCancellationHandler(operation: {
      await withCheckedContinuation { (cont: CallbackWaiter) in
        state.withLock { state -> Result<URL, LoopbackRedirectError>? in
          if let outcome = state.outcome { return outcome }
          guard state.listener != nil else { return .failure(.notStarted) }
          guard state.callbackWaiter == nil else { return .failure(.alreadyWaiting) }
          state.callbackWaiter = cont
          return nil
        }.map { cont.resume(returning: $0) }
      }
    }, onCancel: { self.cancel() }).get()
  }
  /// Stops listening and fails any pending wait with ``LoopbackRedirectError/cancelled``.
  public func cancel() { finish(.failure(.cancelled)) }
  private func finish(_ outcome: Result<URL, LoopbackRedirectError>, startFailure: LoopbackRedirectError = .cancelled) {
    guard let pending = state.withLock({ state -> Pending? in
      guard state.outcome == nil else { return nil }
      state.outcome = outcome
      return Pending(listener: state.listener, callback: exchange(&state.callbackWaiter, nil), start: exchange(&state.startWaiter, nil))
    }) else { return }
    if let listener = pending.listener {
      (listener.stateUpdateHandler, listener.newConnectionHandler) = (nil, nil)
      listener.cancel()
    }
    pending.start?.resume(returning: .failure(startFailure))
    pending.callback?.resume(returning: outcome)
  }
  private func listenerStateChanged(_ newState: NWListener.State) {
    switch newState {
    case .ready:
      let (port, waiter) = state.withLock { ($0.listener?.port?.rawValue, $0.listener?.port != nil ? exchange(&$0.startWaiter, nil) : nil) }
      if let port { waiter?.resume(returning: .success(port)) }
      else {
        let err = LoopbackRedirectError.failed(message: "The listener is ready without a port.")
        finish(.failure(err), startFailure: err)
      }
    case .failed(let err):
      let msg = "The listener failed: \(err)"
      servicesLogger.error("\(msg)")
      finish(.failure(.failed(message: msg)), startFailure: .failed(message: msg))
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
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [self] content, _, isComplete, err in
      var buf = buffer
      if let content { buf.append(content) }
      if let err {
        servicesLogger.error("Loopback redirect connection failed: \(err)")
        connection.cancel()
      } else if let line = Self.requestLine(in: buf) {
        let snap = state.withLock { $0 }
        switch Self.decision(for: line, expectedPath: snap.path, port: snap.listener?.port?.rawValue, host: snap.host) {
        case .refuse(let status, let reason, let body): respond(on: connection, status: status, reason: reason, body: body)
        case .complete(let url):
          respond(on: connection, status: 200, reason: "OK", body: "<!doctype html><title>Omnigent</title><p>\(successMessage)</p>")
          finish(.success(url))
        }
      } else if buf.count > Self.maximumHeadBytes { respond(on: connection, status: 400, reason: "Bad Request", body: "Request too large.") }
      else if isComplete { connection.cancel() }
      else { receive(connection, buffer: buf) }
    }
  }
  private func respond(on connection: NWConnection, status: Int, reason: String, body: String) {
    let payload = Data(body.utf8)
    let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(payload.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { err in
      if let err { servicesLogger.error("Loopback redirect response failed: \(err)") }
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
  static func decision(for line: RequestLine, expectedPath: String?, port: UInt16?, host: String) -> RequestDecision {
    let malformed = RequestDecision.refuse(status: 400, reason: "Bad Request", body: "Malformed request.")
    guard !line.method.isEmpty else { return malformed }
    guard line.method == "GET" else { return .refuse(status: 405, reason: "Method Not Allowed", body: "Method not allowed.") }
    guard line.target.split(separator: "?", maxSplits: 1).first.map(String.init) == expectedPath else { return .refuse(status: 404, reason: "Not Found", body: "Not found.") }
    return callbackURL(host: host, port: port, target: line.target).map(RequestDecision.complete) ?? malformed
  }
  private static func callbackURL(host: String, port: UInt16?, target: String) -> URL? { port.flatMap { URL(string: "http://\(host):\($0)\(target)") } }
  static func requestLine(in buffer: Data) -> RequestLine? {
    guard buffer.firstRange(of: Data("\r\n\r\n".utf8)) != nil else { return nil }
    let parts = String(bytes: buffer, encoding: .utf8)?.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
    return parts.count == 3 ? RequestLine(method: String(parts[0]), target: String(parts[1])) : RequestLine(method: "", target: "")
  }
}
/// Supplies the window that the sign-in sheet attaches to.
@MainActor public protocol WebAuthenticationAnchorProviding: AnyObject { func presentationAnchor() -> ASPresentationAnchor? }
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
private typealias OutcomeContinuation = CheckedContinuation<Result<URL, WebAuthenticationError>, Never>
@MainActor protocol WebAuthenticationSessionRunning: AnyObject {
  var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)? { get set }
  var prefersEphemeralWebBrowserSession: Bool { get set }
  func start() -> Bool
  func cancel()
}
extension ASWebAuthenticationSession: WebAuthenticationSessionRunning {}
/// Runs an `ASWebAuthenticationSession` for OIDC sign-in and returns its callback URL.
@MainActor public final class WebAuthenticationPresenter {
  typealias SessionFactory = @MainActor (URL, WebAuthenticationCallback, @escaping @Sendable (URL?, (any Error)?) -> Void) -> any WebAuthenticationSessionRunning
  private let makeSession: SessionFactory
  private var activeSession: (any WebAuthenticationSessionRunning)?
  private var presentationContext: SignInPresentationContext?
  /// Creates a presenter.
  public convenience init() {
    self.init { url, callback, done in
      let target: ASWebAuthenticationSession.Callback = switch callback {
      case .customScheme(let scheme): .customScheme(scheme)
      case .https(let host, let path): .https(host: host, path: path)
      }
      return ASWebAuthenticationSession(url: url, callback: target, completionHandler: done)
    }
  }
  init(makeSession: @escaping SessionFactory) { self.makeSession = makeSession }
  /// Presents the sign-in page and waits for the callback.
  public func authenticate(url: URL, callback: WebAuthenticationCallback, prefersEphemeralSession: Bool = false, anchorProvider: any WebAuthenticationAnchorProviding) async throws(WebAuthenticationError) -> URL {
    guard activeSession == nil else { throw .failed(message: "A sign-in is already in progress.") }
    guard let anchor = anchorProvider.presentationAnchor() else { throw .failed(message: "No window is available to present the sign-in sheet.") }
    let (context, waiter) = (SignInPresentationContext(anchor: anchor), OutcomeWaiter())
    presentationContext = context
    defer { (activeSession, presentationContext) = (nil, nil) }
    let outcome = await withTaskCancellationHandler {
      await withCheckedContinuation { (cont: OutcomeContinuation) in
        guard waiter.wait(cont) else { return }
        let session = makeSession(url, callback) { @Sendable callbackURL, err in waiter.resume(returning: Self.outcome(callbackURL: callbackURL, error: err)) }
        (session.presentationContextProvider, session.prefersEphemeralWebBrowserSession, activeSession) = (context, prefersEphemeralSession, session)
        if !session.start() { waiter.resume(returning: .failure(.failed(message: "The sign-in session could not start."))) }
      }
    } onCancel: { waiter.resume(returning: .failure(.cancelled)) }
    if Task.isCancelled { activeSession?.cancel() }
    return try outcome.get()
  }
  nonisolated static func outcome(callbackURL: URL?, error: (any Error)?) -> Result<URL, WebAuthenticationError> {
    if let error { return (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin ? .failure(.cancelled) : .failure(.failed(message: error.localizedDescription)) }
    return callbackURL.map(Result.success) ?? .failure(.failed(message: "The sign-in session ended without a callback URL."))
  }
}
@MainActor private final class SignInPresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
  private let anchor: ASPresentationAnchor
  init(anchor: ASPresentationAnchor) { self.anchor = anchor }
  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
}
private final class OutcomeWaiter: Sendable {
  private enum State {
    case idle, done
    case waiting(OutcomeContinuation)
    case ready(Result<URL, WebAuthenticationError>)
  }
  private let state = Mutex(State.idle)
  func wait(_ cont: OutcomeContinuation) -> Bool {
    guard let early = state.withLock({ state -> Result<URL, WebAuthenticationError>? in
      if case .ready(let res) = state {
        state = .done
        return res
      }
      state = .waiting(cont)
      return nil
    }) else { return true }
    cont.resume(returning: early)
    return false
  }
  func resume(returning outcome: Result<URL, WebAuthenticationError>) {
    state.withLock { state -> OutcomeContinuation? in
      switch state {
      case .idle: state = .ready(outcome)
      case .waiting(let cont):
        state = .done
        return cont
      case .ready, .done: break
      }
      return nil
    }?.resume(returning: outcome)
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
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }
    #endif
  }
}
