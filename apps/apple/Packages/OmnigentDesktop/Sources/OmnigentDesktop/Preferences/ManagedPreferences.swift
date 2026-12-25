public import Foundation
public import Observation

extension UserDefaults {
  func bool(forKey key: String, default fallback: Bool) -> Bool {
    object(forKey: key) as? Bool ?? fallback
  }
  func nonEmptyString(forKey key: String) -> String? {
    string(forKey: key).flatMap { $0.isEmpty ? nil : $0 }
  }
}

/// User-chosen desktop settings, persisted in `UserDefaults`.
@Observable public final class DesktopPreferences {
  @ObservationIgnored private let defaults: UserDefaults
  /// The server new windows open on, or `nil` for the connect screen.
  public var defaultServerURL: URL? {
    didSet { defaults.set(defaultServerURL?.absoluteString, forKey: "desktop.defaultServerURL") }
  }
  /// Notify when a turn finishes or fails.
  public var notifyTurnEnded: Bool { didSet { setNote(notifyTurnEnded, "turnEnded") } }
  /// Notify when an agent asks for input.
  public var notifyElicitations: Bool { didSet { setNote(notifyElicitations, "elicitations") } }
  /// Notify when a runner goes offline.
  public var notifyRunnerOffline: Bool { didSet { setNote(notifyRunnerOffline, "runnerOffline") } }
  /// Play a sound with notifications. Off until the user turns it on.
  public var soundEnabled: Bool { didSet { setNote(soundEnabled, "soundEnabled") } }
  /// The system sound to play.
  public var soundName: String { didSet { setNote(soundName, "soundName") } }
  /// Loads settings.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let prefix = "desktop.notifications."
    defaultServerURL = defaults.string(forKey: "desktop.defaultServerURL").flatMap(
      URL.init(string:))
    notifyTurnEnded = defaults.bool(forKey: prefix + "turnEnded", default: true)
    notifyElicitations = defaults.bool(forKey: prefix + "elicitations", default: true)
    notifyRunnerOffline = defaults.bool(forKey: prefix + "runnerOffline", default: true)
    soundEnabled = defaults.bool(forKey: prefix + "soundEnabled", default: false)
    soundName = defaults.string(forKey: prefix + "soundName") ?? SystemSounds.defaultName
  }
  /// The notification subset, for `NotificationPolicy`.
  public var notificationPreferences: NotificationPreferences {
    NotificationPreferences(
      turnEnded: notifyTurnEnded, elicitations: notifyElicitations,
      runnerOffline: notifyRunnerOffline, soundEnabled: soundEnabled)
  }
  private func setNote(_ value: Any?, _ key: String) {
    defaults.set(value, forKey: "desktop.notifications.\(key)")
  }
}

// MDM Managed Preferences: read on demand, never copied into app settings.

/// Why a managed preference was rejected. The whole value is rejected, never applied in part.
nonisolated public enum ManagedPreferencesError: Error, Equatable, Sendable {
  case notAnArray(domain: String)
  case tooManyServers(domain: String, count: Int)
  case invalidServer(domain: String, index: Int, reason: String)
  case notABoolean(domain: String, key: String)
}

/// A server offered by the organization.
nonisolated public struct ManagedServer: Hashable, Sendable {
  /// The URL to connect to, path and query preserved, `omnigentServerName` removed.
  public var url: URL
  /// The administrator's display name, if any.
  public var name: String?
  /// The server's origin.
  public var origin: ServerOrigin
  /// The name, or the host when unnamed.
  public var displayName: String { name ?? origin.authority }
}

/// The effective managed configuration and where it came from.
nonisolated public struct ManagedPreferencesSnapshot: Hashable, Sendable {
  /// The domain `serverUrls` was read from, or `nil` when no domain sets it.
  public var serversDomain: String?
  /// Whether an MDM profile forces `serverUrls`, as opposed to a plain `defaults write`.
  public var serversAreForced: Bool
  /// Organization servers, most preferred first.
  public var servers: [ManagedServer]
}

/// Reads and validates organization-provided preferences.
public struct ManagedPreferences {
  /// The array of server URL strings.
  nonisolated public static let serverURLsKey = "serverUrls"
  /// Query parameter naming a server inside a `serverUrls` entry.
  nonisolated public static let serverNameParameter = "omnigentServerName"
  /// Boolean gating internal features.
  nonisolated public static let databricksInternalFeaturesKey = "databricksInternalFeaturesEnabled"
  /// Keeps the connect screen's organization list bounded.
  nonisolated public static let maximumServerCount = 10
  /// The native app's domain first, then the Electron app's, so existing profiles keep working.
  nonisolated public static let defaultDomains = ["ai.omnigent.mac", "ai.omnigent.desktop"]
  /// Info.plist Boolean limiting preference lookup to the app's own domain.
  nonisolated public static let ownDomainOnlyInfoKey = "OmnigentManagedPreferencesOwnDomainOnly"
  /// Reads one key from one domain.
  public typealias ValueReader = (_ key: String, _ domain: String) -> Any?
  /// Whether one key in one domain is forced by a profile.
  public typealias ForcedReader = (_ key: String, _ domain: String) -> Bool
  /// Domains in precedence order.
  public let domains: [String]
  private let readValue: ValueReader
  private let readForced: ForcedReader
  /// Creates a reader checking `domains` in precedence order without merging across domains.
  public init(
    domains: [String] = Self.defaultDomains,
    readValue: @escaping ValueReader = {
      CFPreferencesCopyAppValue($0 as CFString, $1 as CFString)
    },
    readForced: @escaping ForcedReader = {
      CFPreferencesAppValueIsForced($0 as CFString, $1 as CFString)
    }
  ) { (self.domains, self.readValue, self.readForced) = (domains, readValue, readForced) }
  /// The app's own domain first (so Debug `.lab` builds can be tested locally).
  nonisolated public static func domains(
    forBundleIdentifier bundleIdentifier: String?, ownDomainOnly: Bool = false
  ) -> [String] {
    let own = [bundleIdentifier].compactMap(\.self)
    if ownDomainOnly { return own }
    var res: [String] = []
    for dom in own + defaultDomains where !res.contains(dom) { res.append(dom) }
    return res
  }
  /// Domains for an app bundle, honoring `ownDomainOnlyInfoKey`.
  nonisolated public static func domains(for bundle: Bundle) -> [String] {
    domains(
      forBundleIdentifier: bundle.bundleIdentifier,
      ownDomainOnly: bundle.object(forInfoDictionaryKey: ownDomainOnlyInfoKey) as? Bool ?? false)
  }
  /// Reads and validates `serverUrls` from the first domain that sets it.
  public func servers() throws(ManagedPreferencesError) -> ManagedPreferencesSnapshot {
    for dom in domains {
      guard let val = readValue(Self.serverURLsKey, dom) else { continue }
      return .init(
        serversDomain: dom, serversAreForced: readForced(Self.serverURLsKey, dom),
        servers: try Self.parseServers(val, domain: dom))
    }
    return .init(serversDomain: nil, serversAreForced: false, servers: [])
  }
  /// Reads the internal features key; only an explicit boolean `true` enables it.
  public func internalFeaturesEnabled() throws(ManagedPreferencesError) -> Bool {
    for domain in domains {
      guard let value = readValue(Self.databricksInternalFeaturesKey, domain) else { continue }
      // Property lists bridge booleans and numbers to NSNumber; require a real CFBoolean.
      guard CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(), let flag = value as? Bool else {
        throw .notABoolean(domain: domain, key: Self.databricksInternalFeaturesKey)
      }
      return flag
    }
    return false
  }
  /// Validates a `serverUrls` value and deduplicates servers by origin, keeping the first.
  nonisolated public static func parseServers(_ value: Any, domain: String)
    throws(ManagedPreferencesError) -> [ManagedServer]
  {
    guard let entries = value as? [Any] else { throw .notAnArray(domain: domain) }
    guard entries.count <= maximumServerCount else {
      throw .tooManyServers(domain: domain, count: entries.count)
    }
    var (servers, origins): ([ManagedServer], Set<ServerOrigin>) = ([], [])
    for (idx, entry) in entries.enumerated() {
      guard let text = entry as? String else {
        throw .invalidServer(domain: domain, index: idx, reason: "is not a string")
      }
      let srv: ManagedServer
      do { srv = try parseServer(text) } catch {
        throw .invalidServer(domain: domain, index: idx, reason: error.reason)
      }
      if origins.insert(srv.origin).inserted { servers.append(srv) }
    }
    return servers
  }
  /// Normalizes one `serverUrls` entry, defaulting schemeless hosts to https.
  nonisolated public static func parseServer(_ text: String) throws(ManagedServerEntryError)
    -> ManagedServer
  {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw .init("is empty") }
    let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
    guard var comp = URLComponents(string: withScheme) else { throw .init("is not a valid URL") }
    guard comp.scheme?.lowercased() == "https" else { throw .init("must use https://") }
    guard comp.user == nil, comp.password == nil else {
      throw .init("must not contain credentials")
    }
    guard let host = comp.percentEncodedHost, !host.isEmpty else { throw .init("has no host") }
    let origin: ServerOrigin
    do { origin = try ServerOrigin(scheme: .https, host: host, port: comp.port) } catch {
      throw .init("has an invalid host or port (\(error))")
    }
    (comp.scheme, comp.percentEncodedHost, comp.port) = ("https", origin.host, origin.port)
    if comp.percentEncodedPath.isEmpty { comp.percentEncodedPath = "/" }
    let name = extractServerName(from: &comp)
    guard let url = comp.url else { throw .init("is not a valid URL") }
    return ManagedServer(url: url, name: name, origin: origin)
  }
  /// Drops recent servers whose origin an organization server already covers.
  nonisolated public static func excludingManaged(_ recents: [URL], managed: [ManagedServer])
    -> [URL]
  {
    let origins = Set(managed.map(\.origin))
    return recents.filter { (try? !origins.contains(ServerOrigin(url: $0))) ?? true }
  }
  nonisolated private static func extractServerName(from comp: inout URLComponents) -> String? {
    guard let query = comp.percentEncodedQuery else { return nil }
    let pairs = query.split(separator: "&", omittingEmptySubsequences: false)
    var (kept, names): ([Substring], [String]) = ([], [])
    let decode: (Substring) -> String? = { $0.replacing("+", with: " ").removingPercentEncoding }
    for pair in pairs {
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard let rawName = parts.first, decode(rawName) == serverNameParameter else {
        kept.append(pair)
        continue
      }
      names.append(parts.dropFirst().first.flatMap(decode) ?? "")
    }
    guard kept.count != pairs.count else { return nil }
    comp.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
    let name = names.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return name.isEmpty ? nil : name
  }
}

/// Why one `serverUrls` entry was rejected.
nonisolated public struct ManagedServerEntryError: Error, Equatable, Sendable {
  /// Human-readable reason, for example "must use https://".
  public let reason: String
  init(_ reason: String) { self.reason = reason }
}
