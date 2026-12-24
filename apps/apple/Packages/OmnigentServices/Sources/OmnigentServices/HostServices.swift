public import Foundation
import Network
import OSLog
public import OmnigentCoreFFI
import Security

#if os(iOS)
  public import OmnigentPlatform
#endif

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
    self.http = http
    self.eventStreams = eventStreams
    self.webSockets = webSockets
    self.clock = clock
    self.scheduler = scheduler
    self.secureStore = secureStore
    self.entropy = entropy
    self.settings = settings
    self.managedPreferences = managedPreferences
  }

  /// The production bundle.
  public static func live(
    defaults: UserDefaults = .standard,
    keychainMode: KeychainStorageMode = .dataProtection,
    credentialDirectory: URL? = nil
  ) -> Self {
    make(
      http: URLSessionHttpTransport(routes: liveRelayRoutes),
      eventStreams: URLSessionEventStreamTransport(routes: liveRelayRoutes),
      webSockets: URLSessionWebSocketTransport(routes: liveRelayRoutes),
      secureStore: credentialDirectory.map { CredentialFileStore(directory: $0) }
        ?? KeychainSecureStore(mode: keychainMode),
      defaults: defaults)
  }

  private static func make(
    http: URLSessionHttpTransport, eventStreams: URLSessionEventStreamTransport,
    webSockets: URLSessionWebSocketTransport, secureStore: any SecureStore,
    defaults: UserDefaults = .standard
  ) -> Self {
    Self(
      http: http, eventStreams: eventStreams, webSockets: webSockets,
      clock: SystemClock(), scheduler: TaskScheduler(), secureStore: secureStore,
      entropy: SystemEntropySource(), settings: UserDefaultsSettingsStorage(defaults: defaults),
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

// MARK: - MessageCacheDirectory

/// Where the core keeps this device's saved copy of sessions (`HostConfig.cacheDirectory`).
public enum MessageCacheDirectory {
  static let name = "MessageCache"

  /// The folder, created when missing.
  public static func prepared(
    fileManager: FileManager = .default,
    bundleIdentifier: String? = Bundle.main.bundleIdentifier
  ) -> URL? {
    guard let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      servicesLogger.error("The system has no Caches folder; sessions are not saved offline")
      return nil
    }
    let folder = caches.appending(path: bundleIdentifier ?? "ai.omnigent.app")
      .appending(path: name, directoryHint: .isDirectory)
    let protection = cacheDirectoryProtection
    do {
      try fileManager.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: protection)
      // A folder made before protection was set gets it now.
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

// MARK: - SystemClock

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

// MARK: - SystemEntropySource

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

// MARK: - TaskScheduler

/// `Scheduler` host implementation on Swift concurrency.
public final class TaskScheduler: Scheduler, Sendable {
  /// Creates a scheduler.
  public init() {}

  /// Sleeps for `delayMs` on the continuous clock.
  public func sleep(delayMs: UInt64) async {
    do { try await Task.sleep(for: .milliseconds(delayMs)) } catch {
      // Cancellation is how the core cancels a timer, and the only way Task.sleep fails.
      assert(error is CancellationError, "Task.sleep threw an unexpected error: \(error)")
    }
  }

  /// Runs `task` in an unstructured background task.
  public func spawn(task: CoreTask) { Task(priority: .userInitiated) { await task.run() } }
}

// MARK: - NetworkPathMonitor

/// One reading of the device's route to the network.
public struct NetworkPath: Equatable, Sendable {
  /// A route exists.
  public var isSatisfied: Bool
  /// The interfaces it uses, by name (`en0`, `utun3`); another set is another network or a VPN.
  public var interfaces: [String]

  /// Creates a reading.
  public init(isSatisfied: Bool, interfaces: [String]) {
    self.isSatisfied = isSatisfied
    self.interfaces = interfaces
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
            isSatisfied: path.status == .satisfied,
            interfaces: path.availableInterfaces.map(\.name)))
      }
      continuation.onTermination = { _ in box.value.cancel() }
      box.value.start(queue: DispatchQueue(label: "ai.omnigent.network-path"))
    }
  }
}
