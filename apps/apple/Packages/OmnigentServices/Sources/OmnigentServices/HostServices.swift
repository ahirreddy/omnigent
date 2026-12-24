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
    http: URLSessionHttpTransport,
    eventStreams: URLSessionEventStreamTransport,
    webSockets: URLSessionWebSocketTransport,
    clock: SystemClock,
    scheduler: TaskScheduler,
    secureStore: any SecureStore,
    entropy: SystemEntropySource,
    settings: UserDefaultsSettingsStorage,
    managedPreferences: ManagedPreferencesSource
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
  /// - Parameters:
  ///   - defaults: The defaults database for settings. Apps pass `.standard`.
  ///   - keychainMode: The Keychain the secure store uses.
  ///   - credentialDirectory: Store credentials in files here instead of the Keychain (Debug Mac
  ///     builds only; see ``CredentialFileStore``).
  /// - Returns: The bundle.
  public static func live(
    defaults: UserDefaults = .standard,
    keychainMode: KeychainStorageMode = .dataProtection,
    credentialDirectory: URL? = nil
  ) -> Self {
    #if os(iOS)
      let routes: PhoneRelayRoutes? = .shared
    #else
      let routes: PhoneRelayRoutes? = nil
    #endif
    return Self(
      http: URLSessionHttpTransport(routes: routes),
      eventStreams: URLSessionEventStreamTransport(routes: routes),
      webSockets: URLSessionWebSocketTransport(routes: routes),
      clock: SystemClock(),
      scheduler: TaskScheduler(),
      secureStore: credentialDirectory.map { CredentialFileStore(directory: $0) }
        ?? KeychainSecureStore(mode: keychainMode),
      entropy: SystemEntropySource(),
      settings: UserDefaultsSettingsStorage(defaults: defaults),
      managedPreferences: ManagedPreferencesSource()
    )
  }
}

#if os(iOS)
  extension HostServices {
    /// Every network operation in this session is bound to the confirmed Mac pairing.
    public static func pairedWorkspace(_ link: PhoneRelayLink) -> Self {
      Self(
        http: URLSessionHttpTransport(pairedWorkspace: link),
        eventStreams: URLSessionEventStreamTransport(pairedWorkspace: link),
        webSockets: URLSessionWebSocketTransport(pairedWorkspace: link),
        clock: SystemClock(), scheduler: TaskScheduler(), secureStore: PairedCredentialStore(),
        entropy: SystemEntropySource(), settings: UserDefaultsSettingsStorage(defaults: .standard),
        managedPreferences: ManagedPreferencesSource())
    }
  }

  /// The Mac owns authentication. A paired client has no local account credentials.
  private final class PairedCredentialStore: SecureStore {
    func get(key: SecureStoreKey) throws(SecureStoreError) -> Data? { nil }
    func delete(key: SecureStoreKey) throws(SecureStoreError) {}
    func set(key: SecureStoreKey, value: Data) throws(SecureStoreError) {
      throw .Other(message: "Credentials for this connection are managed by the paired Mac.")
    }
  }
#endif

// MARK: - MessageCacheDirectory

/// Where the core keeps this device's saved copy of sessions (`HostConfig.cacheDirectory`): a
/// folder in the app's Caches. On iOS its files are protected while the device is locked; files
/// the core creates in it inherit that.
public enum MessageCacheDirectory {
  /// The folder's name inside the app's own Caches folder.
  static let name = "MessageCache"

  /// The folder, created when missing. A folder that cannot be created or protected is logged and
  /// still returned: the core then reports each failed write.
  /// - Parameters:
  ///   - fileManager: The file manager.
  ///   - bundleIdentifier: The app's bundle id, which keeps the Mac's shared Caches apart.
  /// - Returns: The folder, or `nil` when the system has no Caches folder for the app.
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

  /// Unreadable while the device is locked, except by a file already open; new files can still
  /// be written then, so a session that streams in the background keeps saving.
  private static var protection: [FileAttributeKey: Any] {
    #if os(iOS)
      [.protectionKey: FileProtectionType.completeUnlessOpen]
    #else
      [:]
    #endif
  }
}

// MARK: - SystemClock

/// `Clock` host implementation: `ContinuousClock` for monotonic time, `Date` for wall time.
public final class SystemClock: Clock, Sendable {
  /// The fixed origin for monotonic time, fixed on first use for the whole process.
  private static let origin = ContinuousClock.now

  /// Creates a clock.
  public init() {}

  /// Monotonic milliseconds since the process origin. Continues across sleep like the
  /// continuous clock it reads.
  public func monotonicMs() -> UInt64 {
    let elapsed = ContinuousClock.now - Self.origin
    return UInt64(max(0, elapsed / .milliseconds(1)))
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

  /// Creates an entropy source over `fill`, which overwrites the bytes and returns its status.
  init(fill: @escaping @Sendable (inout [UInt8]) -> OSStatus) {
    self.fill = fill
  }

  /// Returns exactly `len` cryptographically secure random bytes.
  /// - Parameter len: The number of bytes.
  /// - Returns: The bytes.
  /// - Throws: `EntropyError.Unavailable` when the system RNG fails.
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

  /// Sleeps for `delayMs` on the continuous clock. Cancelling the calling task ends the sleep
  /// early: the core cancels a timer by cancelling the task that awaits it.
  public func sleep(delayMs: UInt64) async {
    do {
      try await Task.sleep(for: .milliseconds(delayMs))
    } catch {
      // Cancellation is how the core cancels a timer, and the only way Task.sleep fails.
      assert(error is CancellationError, "Task.sleep threw an unexpected error: \(error)")
    }
  }

  /// Runs `task` in an unstructured background task. The core's jobs are user-visible
  /// (hydration, reconnects), so they run at `.userInitiated` rather than `.background`.
  public func spawn(task: CoreTask) {
    Task(priority: .userInitiated) {
      await task.run()
    }
  }
}

// MARK: - NetworkPathMonitor

/// One reading of the device's route to the network.
public struct NetworkPath: Equatable, Sendable {
  /// A route exists.
  public var isSatisfied: Bool
  /// The interfaces it uses, by name (`en0`, `utun3`); another set is another network or a VPN.
  public var interfaces: [String]

  /// Creates a reading.
  /// - Parameters:
  ///   - isSatisfied: Whether a route exists.
  ///   - interfaces: The interfaces it uses.
  public init(isSatisfied: Bool, interfaces: [String]) {
    self.isSatisfied = isSatisfied
    self.interfaces = interfaces
  }

  /// Whether this reading, after `previous`, is a network coming back or a new one (Wi-Fi to
  /// Ethernet, a VPN up or down): connections should try the server again at once.
  /// - Parameter previous: The reading before, `nil` for the first.
  /// - Returns: Whether to try again.
  public func isReturn(after previous: Self?) -> Bool {
    guard isSatisfied, let previous else { return false }
    return !previous.isSatisfied || previous.interfaces != interfaces
  }
}

/// The device's network route as it changes (`NWPathMonitor`), so a connection waiting out a
/// backoff tries again as soon as the network or VPN is back.
public enum NetworkPathMonitor {
  /// The current reading, then one per change. The monitor stops when the stream's consumer does.
  /// - Returns: The readings; only the newest waits while the consumer is busy.
  public static func paths() -> AsyncStream<NetworkPath> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let monitor = PathMonitor()
      monitor.monitor.pathUpdateHandler = { path in
        continuation.yield(
          NetworkPath(
            isSatisfied: path.status == .satisfied,
            interfaces: path.availableInterfaces.map(\.name)))
      }
      continuation.onTermination = { _ in monitor.monitor.cancel() }
      monitor.monitor.start(queue: DispatchQueue(label: "ai.omnigent.network-path"))
    }
  }
}

/// Owns one `NWPathMonitor`, which is not `Sendable`: it is configured before it starts, and
/// afterwards only its thread-safe `cancel` is called.
private final class PathMonitor: @unchecked Sendable {
  let monitor = NWPathMonitor()
}
