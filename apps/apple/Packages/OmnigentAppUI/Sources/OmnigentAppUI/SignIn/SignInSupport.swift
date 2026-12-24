public import Foundation
public import OmnigentAuthUI
public import OmnigentCoreFFI
import OmnigentPlatform
public import OmnigentServices
import OmnigentStores
import Security

#if os(macOS)
  public import OmnigentDesktop
#endif

// MARK: - Local Server Setup

#if os(macOS)
  /// "Get started locally" over the app's ``LocalServerManager``.
  public final class LocalServerSetup: LocalSetupSource {
    static let logLines = 12

    private let manager: LocalServerManager
    private let showLogs: (@MainActor () -> Void)?
    private(set) var pendingHost: String?

    /// Creates the setup, or `nil` when this edition cannot run local processes.
    public init?(manager: LocalServerManager, showLogs: (@MainActor () -> Void)? = nil) {
      guard manager.capability.isAvailable else { return nil }
      self.manager = manager
      self.showLogs = showLogs
      // The landing's action depends on whether the CLI is installed.
      if manager.cli == .notChecked {
        Task { await manager.refreshCLI() }
      }
    }

    /// The CLI and server as the setup screens show them.
    public var state: LocalSetupState {
      var state = Self.state(cli: manager.cli, server: manager.server, log: recentLog)
      state.install = Self.install(manager.cliInstall)
      return state
    }

    nonisolated static func install(_ install: LocalCLIInstallState) -> LocalSetupState.Install {
      switch install {
      case .idle: .idle
      case .installing: .installing
      case .failed(let reason): .failed(reason)
      }
    }

    private var recentLog: [String] {
      manager.serverLog.lines.suffix(Self.logLines).map(\.text)
    }

    /// The setup screens' actions.
    public func actions(connect: @escaping @MainActor (String) -> Void) -> LocalSetupActions {
      LocalSetupActions(
        start: { [weak self] in self?.start(connect: connect) },
        recheckCLI: { [weak manager] in
          if let manager { Task { await manager.refreshCLI() } }
        },
        hostAfterSignIn: { [weak self] in self?.pendingHost = $0 },
        showLogs: showLogs,
        installCLI: { [weak manager] in
          if let manager { Task { await manager.installCLI() } }
        })
    }

    /// Hosts for `baseUrl` when the user chose this Mac for it before signing in.
    public func didSignIn(to baseUrl: String) {
      guard let url = URL(string: baseUrl) else { return }
      guard let pending = pendingHost, Self.sameServer(pending, baseUrl) else {
        Task { await manager.resumeHost(serverURL: url) }
        return
      }
      pendingHost = nil
      // Onboarding connected this Mac as a host: its window reviews what the host carries over.
      ImportReviewRequests.shared.request(baseUrl)
      Task { await manager.startHost(serverURL: url) }
    }

    private func start(connect: @escaping @MainActor (String) -> Void) {
      if let endpoint = manager.server.endpoint {
        connect(endpoint.url.absoluteString)
        return
      }
      let manager = manager
      Task {
        await manager.startServer(trigger: .window)
        if let endpoint = manager.server.endpoint { connect(endpoint.url.absoluteString) }
      }
    }

    nonisolated static func state(cli: LocalCLIState, server: LocalServerStatus, log: [String])
      -> LocalSetupState
    {
      let cliState: LocalSetupState.CLI =
        switch cli {
        case .notChecked, .checking: .checking
        case .found: .found
        case .missing(let error): .missing(error.message)
        }
      let serverState: LocalSetupState.Server =
        switch server {
        case .running(let endpoint, _): .running(url: endpoint.url.absoluteString)
        case .stopped: .stopped
        case .unavailable: .failed(server.summary)
        case .checking, .starting, .stopping: .busy(server.summary)
        case .crashed(_, nil): .failed(server.summary)
        case .crashed: .busy(server.summary)
        case .failed(let error): .failed(error.message)
        }
      return LocalSetupState(cli: cliState, server: serverState, log: log)
    }

    nonisolated static func sameServer(_ lhs: String, _ rhs: String) -> Bool {
      func origin(_ url: String) -> String? {
        guard let components = URLComponents(string: url), let host = components.host else {
          return nil
        }
        return "\(components.scheme ?? "")://\(host.lowercased()):\(components.port ?? -1)"
      }
      guard let left = origin(lhs) else { return false }
      return left == origin(rhs)
    }
  }
#endif

// MARK: - External URL Opener

/// Opens a URL in the user's default browser, outside the app.
public struct ExternalURLOpener {
  /// Opens `url`; returns whether the system accepted it.
  public var open: @MainActor (URL) async -> Bool

  /// Creates an opener.
  public init(open: @escaping @MainActor (URL) async -> Bool) {
    self.open = open
  }

  /// Uses the supplied in-app browser for web pages when the preference is enabled.
  public func preferringInApp(_ enabled: Bool, openPage: @escaping @MainActor (URL) -> Void)
    -> Self
  {
    guard enabled else { return self }
    return Self { url in
      guard Self.opensInApp(url) else { return await open(url) }
      openPage(url)
      return true
    }
  }

  static func opensInApp(_ url: URL) -> Bool {
    ["http", "https"].contains(url.scheme?.lowercased() ?? "")
  }

  /// The system browser.
  public static let system = Self { url in
    do {
      try await OmnigentPlatform.ExternalURLOpener.open(url)
      return true
    } catch {
      return false
    }
  }
}

// MARK: - Remembered Accounts

struct RememberedAccounts {
  static let defaultsKey = "omnigent.accountsUsers"

  let defaults: UserDefaults

  func user(for serverURL: String) -> String? { users()[Self.key(serverURL)] }

  func remember(_ server: ConnectedServer) {
    guard case .accounts = server.mode else { return }
    var users = users()
    users[Self.key(server.baseUrl)] = server.userId
    defaults.set(users, forKey: Self.defaultsKey)
  }

  func forget(_ serverURL: String) {
    var users = users()
    users[Self.key(serverURL)] = nil
    defaults.set(users, forKey: Self.defaultsKey)
  }

  private func users() -> [String: String] {
    defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
  }

  private static func key(_ serverURL: String) -> String {
    normalizedServerURL(serverURL.trimmedText)
  }
}

nonisolated func normalizedServerURL(_ url: String) -> String {
  var value = url.lowercased()
  while value.hasSuffix("/") { value.removeLast() }
  return value
}

nonisolated extension String {
  var trimmedText: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Server URL Validator

extension ServerURLValidator {
  /// The picker's live check with the core's normalizer and this build's URL policy (Debug accepts
  /// `http` to any host; Release requires `https` except for loopback), so the hint shows exactly
  /// what connecting will use.
  public static let app = Self { raw in
    #if DEBUG
      let policy = UrlPolicy.development
    #else
      let policy = UrlPolicy.release
    #endif
    do {
      return .success(try normalizeServerUrl(serverUrl: raw, policy: policy))
    } catch {
      return .failure(ServerURLRejection(message: thrownByCore(error).message))
    }
  }
}

nonisolated func thrownByCore(_ error: any Error) -> CoreError {
  error as? CoreError ?? .InvalidState(message: String(describing: error))
}

// MARK: - Databricks OAuth Settings

extension DatabricksOAuthSettings {
  /// Info.plist key for the public OAuth client id (as in `web/ios`).
  public static let clientIDKey = "DatabricksOAuthClientID"
  /// Info.plist key for the exact HTTPS redirect registered with that client.
  public static let redirectURLKey = "DatabricksOAuthRedirectURL"

  /// The Databricks workspace OAuth client this build carries, or `nil` when the bundle has none.
  public static func bundled(_ bundle: Bundle = .main) -> Self? {
    guard let clientID = bundle.object(forInfoDictionaryKey: clientIDKey) as? String,
      let redirect = bundle.object(forInfoDictionaryKey: redirectURLKey) as? String,
      !clientID.isEmpty, !redirect.isEmpty
    else { return nil }
    return Self(clientId: clientID, redirectUrl: redirect)
  }
}

// MARK: - Keychain Mode Selection

/// Where this build stores credentials.
public enum KeychainModeSelection {
  /// The chosen storage, and why when it is not the default.
  public struct Choice: Sendable, Equatable {
    /// The Keychain to use when ``credentialDirectory`` is nil.
    public var mode: KeychainStorageMode
    /// For a build without a team: keep credentials in files here instead of the Keychain.
    public var credentialDirectory: URL?
    /// Set when the build fell back to credential files.
    public var fallbackReason: String?
  }

  #if os(macOS)
    /// Picks the storage for this build.
    public static func current() -> Choice {
      #if DEBUG
        let (kind, folder) = ("Debug build", "DebugCredentials")
      #else
        // A team-signed release must keep failing loudly without the entitlement.
        guard !hasTeamIdentifier() else { return .default }
        let (kind, folder) = ("locally signed build", "LocalCredentials")
      #endif
      return choice(probed: probeDataProtectionKeychain(), kind: kind, folder: folder)
    }

    static func choice(probed status: OSStatus, kind: String, folder: String) -> Choice {
      guard status == errSecMissingEntitlement else { return .default }
      let directory = credentialDirectory(folder)
      return Choice(
        mode: .dataProtection, credentialDirectory: directory,
        fallbackReason:
          "This \(kind) is not entitled to the data-protection keychain (OSStatus \(status)); "
          + "credentials are kept in files only you can read, in \(directory.path), so they "
          + "survive rebuilds. Team-signed builds use the keychain.")
    }

    static func credentialDirectory(_ folder: String) -> URL {
      URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "ai.omnigent", directoryHint: .isDirectory)
        .appending(path: folder, directoryHint: .isDirectory)
    }

    static func hasTeamIdentifier() -> Bool {
      var code: SecCode?
      var staticCode: SecStaticCode?
      var info: CFDictionary?
      guard unsafe SecCodeCopySelf([], &code) == errSecSuccess, let code,
        unsafe SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
        unsafe SecCodeCopySigningInformation(
          staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
        let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
      else { return false }
      return !team.isEmpty
    }

    private static func probeDataProtectionKeychain() -> OSStatus {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ai.omnigent.keychain-probe",
        kSecAttrAccount as String: "probe",
        kSecUseDataProtectionKeychain as String: true,
      ]
      return SecItemDelete(query as CFDictionary)
    }
  #else
    /// Picks the storage for this build.
    public static func current() -> Choice { .default }
  #endif
}

extension KeychainModeSelection.Choice {
  fileprivate static let `default` = Self(
    mode: .dataProtection, credentialDirectory: nil, fallbackReason: nil)
}
