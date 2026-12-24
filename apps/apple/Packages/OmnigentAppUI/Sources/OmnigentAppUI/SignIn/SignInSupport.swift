public import Foundation
public import OmnigentAuthUI
public import OmnigentCoreFFI
public import OmnigentServices
import OmnigentStores
import Security

#if os(macOS)
  import AppKit
  public import OmnigentDesktop
#else
  import UIKit
#endif

// MARK: - Local Server Setup

#if os(macOS)
  /// "Get started locally" over the app's ``LocalServerManager``: the CLI and server state for
  /// the setup screens, starting (or reusing) the server and connecting the window to it, and
  /// hosting for a joined server once signed in, as Server > Start Host on This Mac does.
  public final class LocalServerSetup: LocalSetupSource {
    /// How many output lines the progress screen shows.
    static let logLines = 12

    private let manager: LocalServerManager
    private let showLogs: (@MainActor () -> Void)?
    /// The server the user asked this Mac to host for, until the window signs in to it.
    private(set) var pendingHost: String?

    /// Creates the setup, or `nil` when this edition cannot run local processes.
    /// - Parameters:
    ///   - manager: The app's local server manager.
    ///   - showLogs: Opens the Server Logs window.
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

    /// The installer's state as the install screen shows it.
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
        recheckCLI: { [weak self] in
          guard let manager = self?.manager else { return }
          Task { await manager.refreshCLI() }
        },
        hostAfterSignIn: { [weak self] url in self?.pendingHost = url },
        showLogs: showLogs,
        installCLI: { [weak self] in
          guard let manager = self?.manager else { return }
          Task { await manager.installCLI() }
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

    /// Opens a running server, or starts one and connects once it is ready. A failure stays on
    /// the manager's state, which the progress screen shows.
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

    /// Maps the manager's state onto the setup screens'.
    /// - Parameters:
    ///   - cli: The CLI lookup.
    ///   - server: The server.
    ///   - log: Recent output lines.
    /// - Returns: The screens' state.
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

    /// Two server URLs share an origin. The typed URL and the server's canonical API root can
    /// differ in their mount path.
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
  /// - Parameter open: Opens a URL; returns whether the system accepted it.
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
    #if os(macOS)
      NSWorkspace.shared.open(url)
    #else
      await UIApplication.shared.open(url)
    #endif
  }
}

// MARK: - Remembered Accounts

/// The account last signed in on each accounts-mode server, so the next connect can ask the core
/// to restore that account's saved credential. Only the user id is stored here; the credential
/// itself stays in the Keychain, owned by the core.
struct RememberedAccounts {
  static let defaultsKey = "omnigent.accountsUsers"

  let defaults: UserDefaults

  func user(for serverURL: String) -> String? {
    users()[Self.key(serverURL)]
  }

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

  /// Typed and canonical forms of a server share one entry: no trailing slash, lowercased.
  private static func key(_ serverURL: String) -> String {
    var key = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    while key.hasSuffix("/") { key.removeLast() }
    return key
  }
}

// MARK: - Server URL Validator

extension ServerURLValidator {
  /// The picker's live check with the core's normalizer and this build's URL policy (Debug
  /// accepts `http` to any host; Release requires `https` except for loopback), so the hint
  /// shows exactly what connecting will use.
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

/// What a core call threw. Its calls declare only `throws`, and only ever throw ``CoreError``.
nonisolated func thrownByCore(_ error: any Error) -> CoreError {
  error as? CoreError ?? .InvalidState(message: String(describing: error))
}

// MARK: - Databricks OAuth Settings

extension DatabricksOAuthSettings {
  /// Info.plist key for the public OAuth client id (as in `web/ios`).
  public static let clientIDKey = "DatabricksOAuthClientID"
  /// Info.plist key for the exact HTTPS redirect registered with that client.
  public static let redirectURLKey = "DatabricksOAuthRedirectURL"

  /// The Databricks workspace OAuth client this build carries, or `nil` when the bundle has
  /// none (Databricks servers then offer no native sign-in, which the sign-in screen says).
  /// - Parameter bundle: Normally `.main`.
  /// - Returns: The settings.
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
///
/// A team-signed build uses the data-protection keychain: it carries the `keychain-access-groups`
/// entitlement, and a missing entitlement there is a packaging bug that must fail loudly (the core
/// reports the Keychain error on sign-in).
///
/// A Mac build without a team (Debug, or a Release built and signed locally) has no provisioning
/// profile, and macOS refuses it the data-protection keychain with `errSecMissingEntitlement`
/// (-34018). The login keychain is no substitute: without an Apple-issued team ID it ties each
/// item to the exact build that saved it, so every rebuild either loses its sign-ins or blocks on
/// a keychain prompt. Such a build probes for the entitlement once and otherwise keeps credentials
/// in files only the user can read (``CredentialFileStore``), reporting the fallback so it is
/// visible.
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

  /// Picks the storage for this build.
  /// - Returns: The data-protection keychain, or for a Mac build without a team credential
  ///   files when the data-protection keychain is not entitled.
  public static func current() -> Choice {
    #if os(macOS)
      #if DEBUG
        let kind = "Debug build"
        let folder = "DebugCredentials"
      #else
        // A team-signed release must keep failing loudly without the entitlement.
        guard !hasTeamIdentifier() else {
          return Choice(mode: .dataProtection, credentialDirectory: nil, fallbackReason: nil)
        }
        let kind = "locally signed build"
        let folder = "LocalCredentials"
      #endif
      return choice(probed: probeDataProtectionKeychain(), kind: kind, folder: folder)
    #else
      return Choice(mode: .dataProtection, credentialDirectory: nil, fallbackReason: nil)
    #endif
  }

  #if os(macOS)
    /// The keychain unless the probe found this build isn't entitled to it.
    static func choice(probed status: OSStatus, kind: String, folder: String) -> Choice {
      guard status == errSecMissingEntitlement else {
        return Choice(mode: .dataProtection, credentialDirectory: nil, fallbackReason: nil)
      }
      let directory = credentialDirectory(folder)
      return Choice(
        mode: .dataProtection, credentialDirectory: directory,
        fallbackReason:
          "This \(kind) is not entitled to the data-protection keychain (OSStatus \(status)); "
          + "credentials are kept in files only you can read, in \(directory.path), so they "
          + "survive rebuilds. Team-signed builds use the keychain.")
    }

    /// `Application Support/<bundle id>/<folder>`.
    static func credentialDirectory(_ folder: String) -> URL {
      URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "ai.omnigent", directoryHint: .isDirectory)
        .appending(path: folder, directoryHint: .isDirectory)
    }

    /// Whether the running app is signed by an Apple-issued team. Ad-hoc and self-signed builds
    /// are not; nor is a binary whose signature cannot be read.
    static func hasTeamIdentifier() -> Bool {
      var code: SecCode?
      guard unsafe SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
      var staticCode: SecStaticCode?
      guard unsafe SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
        let staticCode
      else { return false }
      var information: CFDictionary?
      guard
        unsafe SecCodeCopySigningInformation(
          staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
          == errSecSuccess,
        let information = information as? [String: Any]
      else { return false }
      let team = information[kSecCodeInfoTeamIdentifier as String] as? String
      return team.map { !$0.isEmpty } ?? false
    }

    /// Deletes an item that never exists. An entitled process gets `errSecItemNotFound`; an
    /// unentitled one `errSecMissingEntitlement`. (A read is no probe: lookups in the
    /// data-protection keychain answer "not found" even without the entitlement, and only
    /// writes and deletes are refused.)
    private static func probeDataProtectionKeychain() -> OSStatus {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ai.omnigent.keychain-probe",
        kSecAttrAccount as String: "probe",
        kSecUseDataProtectionKeychain as String: true,
      ]
      return SecItemDelete(query as CFDictionary)
    }
  #endif
}
