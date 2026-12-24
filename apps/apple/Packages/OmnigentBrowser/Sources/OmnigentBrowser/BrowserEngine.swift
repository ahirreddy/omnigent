internal import CryptoKit
public import Foundation
public import Observation

/// The web engines the embedded browser can host.
///
/// Raw values are persisted, so they must stay stable.
nonisolated public enum BrowserEngineKind: String, CaseIterable, Codable, Hashable, Sendable,
  Identifiable
{
  /// Chromium via CEF. macOS only.
  case chromium
  /// The web view the OS provides. Currently WKWebView on macOS and iOS.
  case system

  /// Stable identifier for lists and pickers.
  public var id: String { rawValue }

  /// User-facing engine name.
  public var displayName: String {
    switch self {
    case .chromium: "Chromium"
    case .system: "System (WebKit)"
    }
  }

  /// Whether this platform can ever host the engine. App Store rules limit iOS and iPadOS to
  /// WebKit, so Chromium is macOS-only.
  public var isSupportedOnThisPlatform: Bool {
    switch self {
    case .system:
      return true
    case .chromium:
      #if os(macOS)
        return true
      #else
        return false
      #endif
    }
  }

  /// Engines the user may choose on this platform, in display order.
  public static var supportedOnThisPlatform: [Self] {
    allCases.filter(\.isSupportedOnThisPlatform)
  }
}

/// Whether an engine can be used right now.
nonisolated public enum BrowserEngineAvailability: Hashable, Sendable {
  /// Ready, or expected to start on first use.
  case available
  /// Cannot be used; the error says why.
  case unavailable(BrowserError)

  /// Whether the engine can be used.
  public var isAvailable: Bool { self == .available }
}

/// A started engine that creates tabs.
public protocol BrowserEngine: AnyObject {
  /// The engine kind.
  var kind: BrowserEngineKind { get }
  /// Creates a tab, optionally starting a load.
  func makeTab(profile: BrowserProfile, initialURL: URL?) throws(BrowserError) -> any BrowserTab
  /// Removes cookies, cache or site data (`types` outside `BrowserDataTypes.engineData` are
  /// ignored) for `profile`, changed since `since` (nil: all time). `origins` names sites for
  /// engines that clear site storage per origin.
  func removeData(
    _ types: BrowserDataTypes, for profile: BrowserProfile, since: Date?, origins: [URL]
  ) async throws(BrowserError)
  /// Deletes everything the engine stores for a profile that is being deleted. Its tabs should
  /// be closed first.
  func deleteProfileData(_ profile: BrowserProfile) async throws(BrowserError)
}

/// Resolves engine kinds to engines. Inject a fake in tests.
public protocol BrowserEngineProvider: AnyObject {
  /// Engines this build offers, in display order. Pickers list exactly these. A build that
  /// does not include an engine (the Mac App Store edition has no Chromium) leaves it out.
  var offeredEngines: [BrowserEngineKind] { get }
  /// Cheap check that never starts an engine.
  func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability
  /// Returns the engine, starting it on first use.
  func engine(for kind: BrowserEngineKind) throws(BrowserError) -> any BrowserEngine
  /// The engine of `kind` if it has started; never starts one.
  func runningEngine(for kind: BrowserEngineKind) -> (any BrowserEngine)?
}

extension BrowserEngineProvider {
  /// Every engine this platform supports. Providers that ship fewer engines override this.
  public var offeredEngines: [BrowserEngineKind] { BrowserEngineKind.supportedOnThisPlatform }

  /// The engine of `kind` if it has started; providers that track engines override this.
  public func runningEngine(for kind: BrowserEngineKind) -> (any BrowserEngine)? { nil }

  /// Removes engine data of `types` for `profile` from every offered engine, starting engines
  /// that are not running.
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

/// An engine that is not part of the core package, such as Chromium from
/// `OmnigentBrowserChromium`. Apps that ship it register it with `DefaultBrowserEngineProvider`.
public protocol BrowserEngineFactory: AnyObject {
  /// The engine kind this factory starts.
  var kind: BrowserEngineKind { get }
  /// Cheap check that never starts the engine.
  func availability() -> BrowserEngineAvailability
  /// Starts the engine. Called at most once per successful start; failures are remembered by
  /// the provider.
  func start() throws(BrowserError) -> any BrowserEngine
}

/// The production provider: the system engine, plus any engines the app registers.
///
/// The core package never links an engine that a build may not ship. The Developer ID Mac app
/// registers Chromium (`ChromiumEngineFactory`); the Mac App Store and iOS builds register
/// nothing, so they offer only the system engine.
public final class DefaultBrowserEngineProvider: BrowserEngineProvider {
  private var systemEngine: SystemBrowserEngine?
  private let factories: [BrowserEngineKind: any BrowserEngineFactory]
  private var startedEngines: [BrowserEngineKind: any BrowserEngine] = [:]
  private var startErrors: [BrowserEngineKind: BrowserError] = [:]

  /// Creates a provider.
  /// - Parameter additionalEngines: Engines beyond the system engine. Factories for kinds this
  ///   platform cannot host are ignored and reported as unsupported.
  public init(additionalEngines: [any BrowserEngineFactory] = []) {
    var factories: [BrowserEngineKind: any BrowserEngineFactory] = [:]
    for factory in additionalEngines where factory.kind != .system {
      factories[factory.kind] = factory
    }
    self.factories = factories
  }

  /// The system engine and every registered engine the platform supports, in
  /// `BrowserEngineKind.allCases` order.
  public var offeredEngines: [BrowserEngineKind] {
    BrowserEngineKind.supportedOnThisPlatform.filter { $0 == .system || factories[$0] != nil }
  }

  /// See `BrowserEngineProvider.availability(of:)`.
  public func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability {
    guard kind.isSupportedOnThisPlatform else { return .unavailable(.engineUnsupported(kind)) }
    if kind == .system {
      return .available
    }
    guard let factory = factories[kind] else {
      return .unavailable(Self.notOffered(kind))
    }
    if let startError = startErrors[kind] {
      return .unavailable(startError)
    }
    return factory.availability()
  }

  /// The engine of `kind` if it has started; never starts one.
  public func runningEngine(for kind: BrowserEngineKind) -> (any BrowserEngine)? {
    kind == .system ? systemEngine : startedEngines[kind]
  }

  /// See `BrowserEngineProvider.engine(for:)`.
  public func engine(for kind: BrowserEngineKind) throws(BrowserError) -> any BrowserEngine {
    guard kind.isSupportedOnThisPlatform else { throw .engineUnsupported(kind) }
    if kind == .system {
      if let systemEngine {
        return systemEngine
      }
      let engine = SystemBrowserEngine()
      systemEngine = engine
      return engine
    }
    guard let factory = factories[kind] else {
      throw Self.notOffered(kind)
    }
    if let engine = startedEngines[kind] {
      return engine
    }
    if let startError = startErrors[kind] {
      throw startError
    }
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

/// Where an agent's DevTools proxy reaches an engine: `ws://127.0.0.1:<port><path>`. The path
/// carries a secret for one session, so it is never logged.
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
  public init(port: Int, path: String) {
    self.port = port
    self.path = path
  }
}

/// An engine that lets agents' DevTools proxies drive it through an access-gated loopback
/// endpoint (Chromium). Each scope, an Omnigent session, gets its own secret and sees only the
/// targets it was given.
public protocol BrowserAgentDevToolsGate: AnyObject {
  /// Opens the endpoint if needed, once the engine runs.
  /// - Parameter scope: The session.
  /// - Returns: The session's endpoint.
  /// - Throws: When the engine does not start or no loopback port can be opened.
  func agentDevToolsEndpoint(scope: String) async throws(BrowserError)
    -> BrowserAgentDevToolsEndpoint
  /// Sets the DevTools targets `scope` may use: its tabs.
  func setAgentDevToolsScope(_ scope: String, targets: Set<String>)
  /// Lets `scope` use one more target, e.g. a tab just opened for its agent.
  func addAgentDevToolsTarget(_ target: String, scope: String)
  /// Closes the endpoint and its connections.
  func closeAgentDevToolsEndpoint()
}

/// Kinds of browsing data that "Clear Browsing Data" removes.
nonisolated public struct BrowserDataTypes: OptionSet, Sendable, Hashable, Codable {
  /// Raw bits.
  public let rawValue: Int

  /// Creates a set from raw bits.
  public init(rawValue: Int) {
    self.rawValue = rawValue
  }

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

/// Storage identity for browser tabs. Tabs with equal profiles share cookies, local storage and
/// cache; different profiles are fully isolated. Use one persistent profile per server.
nonisolated public struct BrowserProfile: Hashable, Sendable {
  /// How long profile data lives.
  public enum Persistence: Hashable, Sendable {
    /// Stored on disk and kept across launches.
    case persistent
    /// Kept in memory for the life of the process.
    case ephemeral
  }

  /// Caller-chosen identity, for example a server ID or origin.
  public let identifier: String
  /// Whether data survives relaunch.
  public let persistence: Persistence

  /// Creates a profile.
  public init(identifier: String, persistence: Persistence) {
    self.identifier = identifier
    self.persistence = persistence
  }

  /// A persistent profile scoped to one Omnigent server.
  public static func server(_ serverID: String) -> Self {
    Self(identifier: "server:\(serverID)", persistence: .persistent)
  }

  /// An in-memory profile, for example for one agent conversation.
  public static func ephemeral(_ identifier: String) -> Self {
    Self(identifier: identifier, persistence: .ephemeral)
  }

  private var digest: SHA256.Digest {
    SHA256.hash(data: Data(identifier.utf8))
  }

  /// Filesystem-safe directory name derived from the identifier.
  public var storageKey: String {
    digest.prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  /// Deterministic UUID for `WKWebsiteDataStore(forIdentifier:)`, with RFC 9562 version 8 and
  /// variant bits set.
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
///
/// Until the user picks, the default is Chromium on macOS when the build offers it and it is
/// available, and the system engine otherwise. A stored choice is honored even when that engine
/// later fails to start; the UI then shows the failure and offers the system engine instead of
/// switching on its own. A stored choice the build does not offer is ignored.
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

  /// Creates preferences with an explicit default.
  /// - Parameters:
  ///   - defaults: The store; tests pass a private suite.
  ///   - defaultEngine: The engine until the user picks one.
  ///   - allowedEngines: Engines a stored choice may name.
  public init(
    defaults: UserDefaults = .standard, defaultEngine: BrowserEngineKind,
    allowedEngines: [BrowserEngineKind] = BrowserEngineKind.supportedOnThisPlatform
  ) {
    self.defaults = defaults
    self.defaultEngine = defaultEngine
    self.allowedEngines = allowedEngines
    storedEngine = Self.readStoredEngine(from: defaults, allowed: allowedEngines)
  }

  /// Creates preferences whose default and allowed engines reflect what the provider offers.
  public convenience init(defaults: UserDefaults = .standard, provider: any BrowserEngineProvider) {
    let offered = provider.offeredEngines
    let chromium: BrowserEngineAvailability =
      offered.contains(.chromium)
      ? provider.availability(of: .chromium)
      : .unavailable(.engineNotBundled(.chromium, reason: "Not offered by this build."))
    self.init(
      defaults: defaults,
      defaultEngine: Self.defaultEngine(chromiumAvailability: chromium),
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

  private static func readStoredEngine(from defaults: UserDefaults, allowed: [BrowserEngineKind])
    -> BrowserEngineKind?
  {
    guard let raw = defaults.string(forKey: engineDefaultsKey),
      let kind = BrowserEngineKind(rawValue: raw), kind.isSupportedOnThisPlatform,
      allowed.contains(kind)
    else {
      return nil
    }
    return kind
  }
}

/// Every failure the embedded browser can report. Errors are surfaced to callers or shown in
/// the UI, never dropped.
nonisolated public enum BrowserError: Error, Hashable, Sendable {
  /// The platform cannot host the engine (Chromium on iOS).
  case engineUnsupported(BrowserEngineKind)
  /// The engine is supported but missing from this build or app bundle.
  case engineNotBundled(BrowserEngineKind, reason: String)
  /// The engine is bundled but failed to start. The provider remembers it until relaunch.
  case engineFailedToStart(BrowserEngineKind, reason: String)
  /// The engine's process stopped or hung while in use. Reloading the tab restarts it.
  case engineStopped(BrowserEngineKind, reason: String)
  /// The engine reported an error that has no more specific case.
  case engineError(BrowserEngineKind, message: String)
  /// A string could not be turned into a loadable URL.
  case invalidURL(String)
  /// A main-frame navigation failed.
  case navigationFailed(url: URL?, code: Int, message: String)
  /// A navigation was superseded or stopped. Reported, but not presented as a failure.
  case navigationCancelled(url: URL?)
  /// The web content (renderer) process exited. Reloading the tab starts a new one.
  case contentProcessTerminated(reason: String)
  /// Script evaluation threw or could not run.
  case scriptFailed(message: String)
  /// Script evaluation produced a value with no `BrowserScriptValue` equivalent.
  case unsupportedScriptResult(String)
  /// The page tried to start a download, which this build does not support yet.
  case downloadsUnsupported(url: URL?)
  /// The engine does not implement the feature.
  case featureUnsupported(feature: String, engine: BrowserEngineKind)
  /// A Chrome DevTools Protocol call failed.
  case devToolsFailed(method: String, message: String)
  /// The tab has not finished creating its engine view yet.
  case tabNotReady
  /// The tab was closed.
  case tabClosed
  /// Capturing a page snapshot failed.
  case snapshotFailed(String)
  /// Find-in-page failed.
  case findFailed(String)
  /// A URL policy or navigation rule stopped a navigation.
  case navigationBlocked(url: URL?, reason: String)
  /// The popup policy stopped a window the page opened.
  case popupBlocked(url: URL?, reason: String)
  /// The request is not allowed (an override the policy forbids, for example).
  case notAllowed(String)
  /// A download failed or could not be controlled.
  case downloadFailed(String)
  /// Storing or reading a credential failed (Keychain status in the message).
  case credentialStoreFailed(String)
  /// Agent input or an agent action failed.
  case agentActionFailed(String)
  /// Reading or writing the browser's files (profiles, history, bookmarks, restore state) failed.
  case storageFailed(String)
  /// Saved state is from a newer version of the app.
  case restoreStateUnsupported(version: Int)
  /// No profile has this ID.
  case profileNotFound(UUID)
  /// A profile operation is not possible (deleting the last profile, an empty name).
  case profileInvalid(String)
  /// Printing failed.
  case printFailed(String)
  /// A design tool (Annotate, Draw) couldn't hand its request on.
  case designToolFailed(String)
  /// A Chrome extension cannot be installed or used; the message says why.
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
    case .engineUnsupported(let kind):
      "\(kind.displayName) is not available on this platform."
    case .engineNotBundled(let kind, let reason):
      "\(kind.displayName) is not included in this build. \(reason)"
    case .engineFailedToStart(let kind, let reason):
      "\(kind.displayName) failed to start. \(reason)"
    case .engineStopped(let kind, let reason):
      "\(kind.displayName) stopped. \(reason) Reload to restart it."
    case .engineError(let kind, let message):
      "\(kind.displayName) reported an error: \(message)"
    case .invalidURL(let text):
      "\"\(text)\" is not a valid URL."
    case .navigationFailed(let url, let code, let message):
      "Could not load \(url?.absoluteString ?? "the page") (\(code)): \(message)"
    case .navigationCancelled(let url):
      "Loading \(url?.absoluteString ?? "the page") was cancelled."
    case .contentProcessTerminated(let reason):
      "The page's web content process stopped. \(reason) Reload to restart it."
    case .scriptFailed(let message):
      "Script failed: \(message)"
    case .unsupportedScriptResult(let type):
      "Script returned an unsupported value of type \(type)."
    case .downloadsUnsupported(let url):
      "Downloads are not supported yet (\(url?.absoluteString ?? "unknown URL"))."
    case .featureUnsupported(let feature, let engine):
      "\(engine.displayName) does not support \(feature)."
    case .devToolsFailed(let method, let message):
      "DevTools call \(method) failed: \(message)"
    case .tabNotReady:
      "The browser tab is still starting."
    case .tabClosed:
      "The browser tab was closed."
    case .snapshotFailed(let message):
      "Could not capture the page: \(message)"
    case .findFailed(let message):
      "Find in page failed: \(message)"
    case .navigationBlocked(let url, let reason):
      "Navigation to \(url?.absoluteString ?? "the page") was blocked: \(reason)"
    case .popupBlocked(let url, let reason):
      "A popup for \(url?.absoluteString ?? "a page") was blocked: \(reason)"
    case .notAllowed(let message):
      "Not allowed: \(message)"
    case .downloadFailed(let message):
      "Download failed: \(message)"
    case .credentialStoreFailed(let message):
      "Saving or reading the password failed: \(message)"
    case .agentActionFailed(let message):
      "The browser action failed: \(message)"
    case .storageFailed(let message):
      "Saving or reading browser data failed: \(message)"
    case .restoreStateUnsupported(let version):
      "The saved browser state (version \(version)) is from a newer version of the app."
    case .profileNotFound(let id):
      "No browser profile has the ID \(id.uuidString)."
    case .profileInvalid(let message):
      message
    case .printFailed(let message):
      "Printing failed: \(message)"
    case .designToolFailed(let message):
      message
    case .extensionFailed(let message):
      message
    }
  }
}

/// A JavaScript value returned from script evaluation, normalized across engines.
nonisolated public enum BrowserScriptValue: Hashable, Sendable {
  /// `undefined`, including scripts whose completion value is empty.
  case undefined
  /// `null`.
  case null
  /// A boolean.
  case bool(Bool)
  /// A number. `NaN` and infinities are preserved.
  case number(Double)
  /// A string.
  case string(String)
  /// An array.
  case array([Self])
  /// A plain object.
  case object([String: Self])

  /// Converts a Foundation object graph (WebKit and `JSONSerialization` results).
  /// - Throws: `BrowserError.unsupportedScriptResult` for values with no JSON equivalent.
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
    case is NSNull:
      self = .null
    case let string as String:
      self = .string(string)
    case let number as Double:
      self = .number(number)
    case let integer as Int:
      self = .number(Double(integer))
    case let array as [Any]:
      self = .array(
        try array.map { element throws(BrowserError) in try Self(foundationObject: element) })
    case let dictionary as [String: Any]:
      self = .object(try Self.convert(dictionary))
    case let date as Date:
      self = .number(date.timeIntervalSince1970 * 1000)
    default:
      throw .unsupportedScriptResult(String(describing: type(of: object)))
    }
  }

  private static func convert(_ dictionary: [String: Any]) throws(BrowserError) -> [String: Self] {
    var values: [String: Self] = [:]
    for (key, element) in dictionary {
      values[key] = try Self(foundationObject: element)
    }
    return values
  }

  /// Parses a JSON document.
  /// - Throws: `BrowserError.scriptFailed` when the data is not valid JSON.
  public init(jsonData: Data) throws(BrowserError) {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: jsonData, options: [.fragmentsAllowed])
    } catch {
      throw .scriptFailed(message: "Invalid JSON result: \(error.localizedDescription)")
    }
    try self.init(foundationObject: object)
  }

  /// The string payload, if this is a string.
  public var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  /// The number payload, if this is a number.
  public var numberValue: Double? {
    if case .number(let value) = self { return value }
    return nil
  }
}
