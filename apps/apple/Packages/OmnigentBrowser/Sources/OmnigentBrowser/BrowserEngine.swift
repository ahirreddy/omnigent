internal import CryptoKit
public import Foundation
public import Observation

/// The web engines the embedded browser can host.
nonisolated public enum BrowserEngineKind: String, CaseIterable, Codable, Hashable, Sendable,
  Identifiable
{
  case chromium
  case system
  /// Stable identifier for lists and pickers.
  public var id: String { rawValue }
  /// User-facing engine name.
  public var displayName: String { self == .chromium ? "Chromium" : "System (WebKit)" }
  /// Whether this platform can ever host the engine.
  public var isSupportedOnThisPlatform: Bool {
    self == .system || browserValue(mac: true, touch: false)
  }
  /// Engines the user may choose on this platform, in display order.
  public static var supportedOnThisPlatform: [Self] { allCases.filter(\.isSupportedOnThisPlatform) }
}

/// Whether an engine can be used right now.
nonisolated public enum BrowserEngineAvailability: Hashable, Sendable {
  case available
  case unavailable(BrowserError)
  /// Whether the engine can be used.
  public var isAvailable: Bool { self == .available }
}

/// A started engine that creates tabs.
public protocol BrowserEngine: AnyObject {
  var kind: BrowserEngineKind { get }
  func makeTab(profile: BrowserProfile, initialURL: URL?) throws(BrowserError) -> any BrowserTab
  func removeData(
    _ types: BrowserDataTypes, for profile: BrowserProfile, since: Date?, origins: [URL]
  ) async throws(BrowserError)
  func deleteProfileData(_ profile: BrowserProfile) async throws(BrowserError)
}

/// Resolves engine kinds to engines. Inject a fake in tests.
public protocol BrowserEngineProvider: AnyObject {
  var offeredEngines: [BrowserEngineKind] { get }
  func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability
  func engine(for kind: BrowserEngineKind) throws(BrowserError) -> any BrowserEngine
  func runningEngine(for kind: BrowserEngineKind) -> (any BrowserEngine)?
}

extension BrowserEngineProvider {
  /// Every engine this platform supports. Providers that ship fewer engines override this.
  public var offeredEngines: [BrowserEngineKind] { BrowserEngineKind.supportedOnThisPlatform }
  /// The engine of `kind` if it has started; providers that track engines override this.
  public func runningEngine(for kind: BrowserEngineKind) -> (any BrowserEngine)? { nil }
  /// Clears `types` of engine data for `profile` across all offered engines.
  public func removeData(
    _ types: BrowserDataTypes, for profile: BrowserProfile, since: Date?, origins: [URL]
  ) async throws(BrowserError) {
    for kind in offeredEngines where availability(of: kind).isAvailable {
      try await engine(for: kind).removeData(types, for: profile, since: since, origins: origins)
    }
  }
  /// Deletes all of a deleted profile's engine data from every offered engine.
  public func deleteProfileData(_ profile: BrowserProfile) async throws(BrowserError) {
    for kind in offeredEngines where availability(of: kind).isAvailable {
      try await engine(for: kind).deleteProfileData(profile)
    }
  }
}

/// An engine that is not part of the core package, such as Chromium from `OmnigentBrowserChromium`.
public protocol BrowserEngineFactory: AnyObject {
  var kind: BrowserEngineKind { get }
  func availability() -> BrowserEngineAvailability
  func start() throws(BrowserError) -> any BrowserEngine
}

/// The production provider: the system engine, plus any engines the app registers.
public final class DefaultBrowserEngineProvider: BrowserEngineProvider {
  private var systemEngine: SystemBrowserEngine?
  private let factories: [BrowserEngineKind: any BrowserEngineFactory]
  private var startedEngines: [BrowserEngineKind: any BrowserEngine] = [:]
  private var startErrors: [BrowserEngineKind: BrowserError] = [:]
  /// Creates a provider.
  public init(additionalEngines: [any BrowserEngineFactory] = []) {
    var factories: [BrowserEngineKind: any BrowserEngineFactory] = [:]
    for factory in additionalEngines where factory.kind != .system {
      factories[factory.kind] = factory
    }
    self.factories = factories
  }
  /// Supported engines (system plus registered), ordered by `BrowserEngineKind`.
  public var offeredEngines: [BrowserEngineKind] {
    BrowserEngineKind.supportedOnThisPlatform.filter { $0 == .system || factories[$0] != nil }
  }
  /// See `BrowserEngineProvider.availability(of:)`.
  public func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability {
    guard kind.isSupportedOnThisPlatform else { return .unavailable(.engineUnsupported(kind)) }
    if kind == .system { return .available }
    guard let factory = factories[kind] else { return .unavailable(Self.notOffered(kind)) }
    return startErrors[kind].map(BrowserEngineAvailability.unavailable) ?? factory.availability()
  }
  /// The engine of `kind` if it has started; never starts one.
  public func runningEngine(for kind: BrowserEngineKind) -> (any BrowserEngine)? {
    kind == .system ? systemEngine : startedEngines[kind]
  }
  /// See `BrowserEngineProvider.engine(for:)`.
  public func engine(for kind: BrowserEngineKind) throws(BrowserError) -> any BrowserEngine {
    guard kind.isSupportedOnThisPlatform else { throw .engineUnsupported(kind) }
    if kind == .system {
      if let systemEngine { return systemEngine }
      let engine = SystemBrowserEngine()
      systemEngine = engine
      return engine
    }
    guard let factory = factories[kind] else { throw Self.notOffered(kind) }
    if let engine = startedEngines[kind] { return engine }
    if let startError = startErrors[kind] { throw startError }
    do {
      let engine = try factory.start()
      startedEngines[kind] = engine
      return engine
    } catch {
      startErrors[kind] = error
      throw error
    }
  }
  private static func notOffered(_ kind: BrowserEngineKind) -> BrowserError {
    .engineNotBundled(kind, reason: "This edition of the app ships only the system engine.")
  }
}

/// Where an agent's DevTools proxy reaches an engine: `ws://127.0.0.1:<port><path>`.
nonisolated public struct BrowserAgentDevToolsEndpoint: Sendable, Equatable,
  CustomStringConvertible, CustomDebugStringConvertible
{
  /// The loopback TCP port.
  public let port: Int
  /// The WebSocket path, with the session's secret.
  public let path: String
  /// The port only: interpolating an endpoint into a log line must not leak its secret.
  public var description: String { "127.0.0.1:\(port) (secret path withheld)" }
  /// Same as `description`.
  public var debugDescription: String { description }
  /// Creates an endpoint.
  public init(port: Int, path: String) { (self.port, self.path) = (port, path) }
}

/// Engine exposing an access-gated loopback Chrome DevTools endpoint (Chromium).
public protocol BrowserAgentDevToolsGate: AnyObject {
  func agentDevToolsEndpoint(scope: String) async throws(BrowserError)
    -> BrowserAgentDevToolsEndpoint
  func setAgentDevToolsScope(_ scope: String, targets: Set<String>)
  func addAgentDevToolsTarget(_ target: String, scope: String)
  func closeAgentDevToolsEndpoint()
}

/// Kinds of browsing data that "Clear Browsing Data" removes.
nonisolated public struct BrowserDataTypes: OptionSet, Sendable, Hashable, Codable {
  /// Raw bits.
  public let rawValue: Int
  /// Creates a set from raw bits.
  public init(rawValue: Int) { self.rawValue = rawValue }
  /// Cookies (the engine's).
  public static let cookies = Self(rawValue: 1 << 0)
  /// Cached images and files (the engine's).
  public static let cache = Self(rawValue: 1 << 1)
  /// Local storage, IndexedDB, service workers and other site storage (the engine's).
  public static let siteData = Self(rawValue: 1 << 2)
  /// Browsing history (the app's).
  public static let history = Self(rawValue: 1 << 3)
  /// Remembered site permissions and zoom levels (the app's).
  public static let siteSettings = Self(rawValue: 1 << 4)
  /// The downloads list; files stay on disk (the app's).
  public static let downloads = Self(rawValue: 1 << 5)
  /// What engines store.
  public static let engineData: Self = [.cookies, .cache, .siteData]
  /// Everything.
  public static let all: Self = [.cookies, .cache, .siteData, .history, .siteSettings, .downloads]
}

/// Storage identity for browser tabs.
nonisolated public struct BrowserProfile: Hashable, Sendable {
  /// How long profile data lives.
  public enum Persistence: Hashable, Sendable {
    case persistent
    case ephemeral
  }
  /// Caller-chosen identity, for example a server ID or origin.
  public let identifier: String
  /// Whether data survives relaunch.
  public let persistence: Persistence
  /// Creates a profile.
  public init(identifier: String, persistence: Persistence) {
    (self.identifier, self.persistence) = (identifier, persistence)
  }
  /// A persistent profile scoped to one Omnigent server.
  public static func server(_ serverID: String) -> Self {
    Self(identifier: "server:\(serverID)", persistence: .persistent)
  }
  /// An in-memory profile, for example for one agent conversation.
  public static func ephemeral(_ identifier: String) -> Self {
    Self(identifier: identifier, persistence: .ephemeral)
  }
  private var digest: SHA256.Digest { SHA256.hash(data: Data(identifier.utf8)) }
  /// Filesystem-safe directory name derived from the identifier.
  public var storageKey: String {
    digest.prefix(16).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
  }
  /// Deterministic RFC 9562 v8 UUID for `WKWebsiteDataStore(forIdentifier:)`.
  public var dataStoreIdentifier: UUID {
    var bytes = Array(digest.prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x80
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(
      uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
        bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
      ))
  }
}

/// The user's engine choice, persisted in `UserDefaults`.
@Observable
public final class BrowserPreferences {
  /// `UserDefaults` key holding the chosen engine's raw value.
  public static let engineDefaultsKey = "ai.omnigent.browser.engine"
  @ObservationIgnored private let defaults: UserDefaults
  /// The engine used when the user has not chosen one.
  public let defaultEngine: BrowserEngineKind
  /// Engines a stored choice may name. Anything else falls back to `defaultEngine`.
  public let allowedEngines: [BrowserEngineKind]
  /// The user's explicit choice, if any.
  public private(set) var storedEngine: BrowserEngineKind?
  /// The engine to use.
  public var engine: BrowserEngineKind {
    get { storedEngine ?? defaultEngine }
    set {
      storedEngine = newValue
      defaults.set(newValue.rawValue, forKey: Self.engineDefaultsKey)
    }
  }
  /// Creates preferences with an explicit default and allowed engines.
  public init(
    defaults: UserDefaults = .standard, defaultEngine: BrowserEngineKind,
    allowedEngines: [BrowserEngineKind] = BrowserEngineKind.supportedOnThisPlatform
  ) {
    (self.defaults, self.defaultEngine, self.allowedEngines) = (
      defaults, defaultEngine, allowedEngines
    )
    if let raw = defaults.string(forKey: Self.engineDefaultsKey),
      let kind = BrowserEngineKind(rawValue: raw), kind.isSupportedOnThisPlatform,
      allowedEngines.contains(kind)
    {
      storedEngine = kind
    }
  }
  /// Creates preferences whose default and allowed engines reflect what the provider offers.
  public convenience init(defaults: UserDefaults = .standard, provider: any BrowserEngineProvider) {
    let offered = provider.offeredEngines
    let chromium: BrowserEngineAvailability =
      offered.contains(.chromium)
      ? provider.availability(of: .chromium)
      : .unavailable(.engineNotBundled(.chromium, reason: "Not offered by this build."))
    self.init(
      defaults: defaults, defaultEngine: Self.defaultEngine(chromiumAvailability: chromium),
      allowedEngines: offered)
  }
  /// Chromium when supported and available, otherwise the system engine.
  public static func defaultEngine(chromiumAvailability: BrowserEngineAvailability)
    -> BrowserEngineKind
  {
    BrowserEngineKind.chromium.isSupportedOnThisPlatform && chromiumAvailability.isAvailable
      ? .chromium : .system
  }
  /// Forgets the explicit choice.
  public func resetToDefault() {
    storedEngine = nil
    defaults.removeObject(forKey: Self.engineDefaultsKey)
  }
}

/// Every failure the embedded browser can report.
nonisolated public enum BrowserError: Error, Hashable, Sendable {
  case engineUnsupported(BrowserEngineKind)
  case engineNotBundled(BrowserEngineKind, reason: String)
  case engineFailedToStart(BrowserEngineKind, reason: String)
  case engineStopped(BrowserEngineKind, reason: String)
  case engineError(BrowserEngineKind, message: String)
  case invalidURL(String)
  case navigationFailed(url: URL?, code: Int, message: String)
  case navigationCancelled(url: URL?)
  case contentProcessTerminated(reason: String)
  case scriptFailed(message: String)
  case unsupportedScriptResult(String)
  case downloadsUnsupported(url: URL?)
  case featureUnsupported(feature: String, engine: BrowserEngineKind)
  case devToolsFailed(method: String, message: String)
  case tabNotReady
  case tabClosed
  case snapshotFailed(String)
  case findFailed(String)
  case navigationBlocked(url: URL?, reason: String)
  case popupBlocked(url: URL?, reason: String)
  case notAllowed(String)
  case downloadFailed(String)
  case credentialStoreFailed(String)
  case agentActionFailed(String)
  case storageFailed(String)
  case restoreStateUnsupported(version: Int)
  case profileNotFound(UUID)
  case profileInvalid(String)
  case printFailed(String)
  case designToolFailed(String)
  case extensionFailed(String)
  /// Whether the error only reflects a superseded or stopped navigation.
  public var isCancellation: Bool {
    if case .navigationCancelled = self { return true }
    return false
  }
}

extension BrowserError: LocalizedError {
  /// Human-readable description for alerts and inline banners.
  nonisolated public var errorDescription: String? {
    switch self {
    case .engineUnsupported(let kind): "\(kind.displayName) is not available on this platform."
    case .engineNotBundled(let kind, let reason):
      "\(kind.displayName) is not included in this build. \(reason)"
    case .engineFailedToStart(let kind, let reason):
      "\(kind.displayName) failed to start. \(reason)"
    case .engineStopped(let kind, let reason):
      "\(kind.displayName) stopped. \(reason) Reload to restart it."
    case .engineError(let kind, let message): "\(kind.displayName) reported an error: \(message)"
    case .invalidURL(let text): "\"\(text)\" is not a valid URL."
    case .navigationFailed(let url, let code, let message):
      "Could not load \(url?.absoluteString ?? "the page") (\(code)): \(message)"
    case .navigationCancelled(let url):
      "Loading \(url?.absoluteString ?? "the page") was cancelled."
    case .contentProcessTerminated(let reason):
      "The page's web content process stopped. \(reason) Reload to restart it."
    case .scriptFailed(let message): "Script failed: \(message)"
    case .unsupportedScriptResult(let type): "Script returned an unsupported value of type \(type)."
    case .downloadsUnsupported(let url):
      "Downloads are not supported yet (\(url?.absoluteString ?? "unknown URL"))."
    case .featureUnsupported(let feature, let engine):
      "\(engine.displayName) does not support \(feature)."
    case .devToolsFailed(let method, let message): "DevTools call \(method) failed: \(message)"
    case .tabNotReady: "The browser tab is still starting."
    case .tabClosed: "The browser tab was closed."
    case .snapshotFailed(let message): "Could not capture the page: \(message)"
    case .findFailed(let message): "Find in page failed: \(message)"
    case .navigationBlocked(let url, let reason):
      "Navigation to \(url?.absoluteString ?? "the page") was blocked: \(reason)"
    case .popupBlocked(let url, let reason):
      "A popup for \(url?.absoluteString ?? "a page") was blocked: \(reason)"
    case .notAllowed(let message): "Not allowed: \(message)"
    case .downloadFailed(let message): "Download failed: \(message)"
    case .credentialStoreFailed(let message): "Saving or reading the password failed: \(message)"
    case .agentActionFailed(let message): "The browser action failed: \(message)"
    case .storageFailed(let message): "Saving or reading browser data failed: \(message)"
    case .restoreStateUnsupported(let version):
      "The saved browser state (version \(version)) is from a newer version of the app."
    case .profileNotFound(let id): "No browser profile has the ID \(id.uuidString)."
    case .profileInvalid(let message), .designToolFailed(let message),
      .extensionFailed(let message):
      message
    case .printFailed(let message): "Printing failed: \(message)"
    }
  }
}

/// A JavaScript value returned from script evaluation, normalized across engines.
nonisolated public enum BrowserScriptValue: Hashable, Sendable {
  case undefined
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([Self])
  case object([String: Self])
  /// Converts a Foundation object graph (WebKit and `JSONSerialization` results).
  public init(foundationObject: Any?) throws(BrowserError) {
    guard let object = foundationObject else {
      self = .undefined
      return
    }
    // Booleans and numbers both arrive as NSNumber; only the CFBoolean singletons are booleans.
    if CFGetTypeID(object as CFTypeRef) == CFBooleanGetTypeID(), let bool = object as? Bool {
      self = .bool(bool)
      return
    }
    switch object {
    case is NSNull: self = .null
    case let string as String: self = .string(string)
    case let number as Double: self = .number(number)
    case let integer as Int: self = .number(Double(integer))
    case let array as [Any]:
      self = .array(try array.map { elem throws(BrowserError) in try Self(foundationObject: elem) })
    case let dict as [String: Any]:
      var values: [String: Self] = [:]
      for (key, elem) in dict { values[key] = try Self(foundationObject: elem) }
      self = .object(values)
    case let date as Date: self = .number(date.timeIntervalSince1970 * 1000)
    default: throw .unsupportedScriptResult(String(describing: type(of: object)))
    }
  }
  /// Parses a JSON document.
  public init(jsonData: Data) throws(BrowserError) {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: jsonData, options: [.fragmentsAllowed])
    } catch { throw .scriptFailed(message: "Invalid JSON result: \(error.localizedDescription)") }
    try self.init(foundationObject: object)
  }
  /// The string payload, if this is a string.
  public var stringValue: String? { if case .string(let value) = self { value } else { nil } }
  /// The number payload, if this is a number.
  public var numberValue: Double? { if case .number(let value) = self { value } else { nil } }
}
