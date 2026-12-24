public import Foundation
public import OmnigentCoreFFI

/// How a server signs users in.
public typealias SignInMode = OmnigentCoreFFI.AuthenticationMode

nonisolated extension SignInMode {
  /// User-facing name for the authentication mode.
  public var displayName: String {
    switch self {
    case .localSingleUser: "Local, single user"
    case .accounts: "Username and password"
    case .oidc: "Single sign-on"
    case .proxy: "Proxy sign-in"
    case .unsupported(let mode): "Unsupported (\(ServerText.escaped(mode, limit: 40)))"
    }
  }
}

/// A way this app can sign in to a server, best first.
public typealias SignInOption = OmnigentCoreFFI.SignInMethod

nonisolated extension SignInOption {
  /// Convenience constructor for screens and tests that only need the workspace host.
  public static func databricksWorkspace(workspaceHost: String) -> Self {
    .databricksWorkspace(
      workspaceHost: workspaceHost, loopback: false, callbackHost: "", callbackPath: "")
  }

  /// Whether this option signs in through a browser window or sheet.
  public var usesBrowser: Bool {
    switch self {
    case .password: false
    case .browser, .loopbackBrowser, .browserTicket, .databricksWorkspace: true
    }
  }

  /// Button title that starts this sign-in option.
  public var actionTitle: String {
    switch self {
    case .password: "Sign In"
    case .browser, .loopbackBrowser: "Continue in Browser"
    case .browserTicket: "Sign In with a Browser Link"
    case .databricksWorkspace: "Continue with Databricks"
    }
  }
}

/// What a sign-in failure means for the user.
public typealias SignInFailure = OmnigentCoreFFI.AuthFailure

nonisolated extension SignInFailure {
  /// Whether signing in again resolves the failure (triggers the reauth prompt).
  public var asksToSignInAgain: Bool {
    switch self {
    case .expired, .endedByServer, .signInRequired: true
    case .refused, .transport, .failed: false
    }
  }
}

/// Connection lifecycle phase mirrored from `omnigent-ffi` `ConnectionPhase`.
public nonisolated enum SignInPhase: Hashable, Sendable {
  /// Not connected.
  case disconnected
  /// Reading the manifest and `/v1/info`.
  case discovering(serverUrl: String)
  /// Server requires interactive sign-in with the supplied options and optional reason.
  case signInRequired(
    baseUrl: String, serverName: String?, mode: SignInMode, methods: [SignInOption],
    reason: SignInError?)
  /// Sign-in is in progress with the started option, if known.
  case signingIn(baseUrl: String, method: SignInOption? = nil)
  /// Browser-ticket sign-in is waiting for approval.
  case awaitingBrowserLogin(baseUrl: String, login: BrowserApproval)
  /// Confirming identity with the credential.
  case connecting(baseUrl: String)
  /// Connected; sessions load and stream.
  case connected(server: SignedInAccount)
  /// Connecting failed.
  case failed(serverUrl: String, error: SignInError)

  /// Server URL for this phase, or `nil` when disconnected.
  public var serverUrl: String? {
    switch self {
    case .disconnected: nil
    case .discovering(let serverUrl), .failed(let serverUrl, _): serverUrl
    case .signInRequired(let baseUrl, _, _, _, _), .signingIn(let baseUrl, _),
      .awaitingBrowserLogin(let baseUrl, _), .connecting(let baseUrl):
      baseUrl
    case .connected(let server): server.baseUrl
    }
  }
}

/// Connection or sign-in failure displayed in the authentication UI.
public nonisolated struct SignInError: Error, Hashable, Sendable {
  /// Origin `CoreError` variant category.
  public enum Category: Hashable, Sendable {
    /// URL was rejected before any request.
    case invalidUrl
    /// Host transport failed.
    case transport
    /// Unexpected HTTP status code.
    case httpStatus(status: UInt16)
    /// Response could not be decoded.
    case decode
    /// Hosted sign-in or identity confirmation failed.
    case auth
    /// Native OIDC sign-in, refresh, or sign-out failed.
    case oidc
    /// Keychain access failed.
    case secureStore
    /// Any other failure category.
    case other
  }

  /// Error category.
  public var category: Category
  /// Semantic failure classification for auth and OIDC errors.
  public var failure: SignInFailure?
  /// Core-supplied user-facing message.
  public var message: String
  /// Verbatim server explanation kept outside ``SignInFailure/refused(reason:)``.
  public var serverReason: String?

  /// Creates a sign-in error.
  public init(
    category: Category, failure: SignInFailure? = nil, message: String, serverReason: String? = nil
  ) {
    self.category = category
    self.failure = failure
    self.message = message
    self.serverReason = serverReason
  }

  /// Non-blank verbatim server refusal reason to display, if any.
  public var refusalReason: String? {
    let reason: String?
    if case .refused(let refused) = failure {
      reason = refused ?? serverReason
    } else {
      reason = serverReason
    }
    guard let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return nil
    }
    return reason
  }

  /// Whether retrying the connection may succeed.
  public var isRetryable: Bool {
    switch category {
    case .transport, .httpStatus: true
    case .invalidUrl, .decode, .auth, .oidc, .secureStore, .other: failure == .transport
    }
  }

  /// Short user-facing title for this error.
  public var title: String {
    switch failure {
    case .refused: return "Sign-in refused"
    case .expired: return "Sign-in expired"
    case .endedByServer: return "Session ended"
    case .signInRequired: return "Sign-in required"
    case .transport: return "Can\u{2019}t reach the server"
    case .failed, nil: break
    }
    switch category {
    case .invalidUrl: return "Check the server URL"
    case .transport: return "Can\u{2019}t reach the server"
    case .httpStatus(let status): return "The server returned HTTP \(status)"
    case .decode: return "Unexpected server response"
    case .secureStore: return "Keychain unavailable"
    case .auth, .oidc, .other: return "Couldn\u{2019}t connect"
    }
  }

  /// Body message, or `nil` when empty or identical to ``refusalReason``.
  public var detail: String? {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed == refusalReason?.trimmingCharacters(in: .whitespacesAndNewlines)
    {
      return nil
    }
    return message
  }
}

/// Discovered metadata for a server before and during sign-in.
public nonisolated struct ServerIdentity: Hashable, Sendable {
  /// Canonical API root, mount path included.
  public var baseUrl: String
  /// Operator's display name from the manifest (display only).
  public var serverName: String?
  /// Server package version, informational.
  public var serverVersion: String?
  /// Authentication mode once discovered.
  public var mode: SignInMode?
  /// Whether first-time administrator setup is still pending.
  public var needsSetup: Bool

  /// Creates a server identity record.
  public init(
    baseUrl: String, serverName: String? = nil, serverVersion: String? = nil,
    mode: SignInMode? = nil, needsSetup: Bool = false
  ) {
    self.baseUrl = baseUrl
    self.serverName = serverName
    self.serverVersion = serverVersion
    self.mode = mode
    self.needsSetup = needsSetup
  }

  /// `host[:port]` of ``baseUrl``, or escaped ``baseUrl`` when unparseable.
  public var hostLabel: String { Self.hostLabel(baseUrl) }

  /// Display name preferring ``serverName`` over ``hostLabel``.
  public var displayName: String {
    if let serverName, !serverName.trimmingCharacters(in: .whitespaces).isEmpty {
      return ServerText.escaped(serverName, limit: 80)
    }
    return hostLabel
  }

  /// Web app address for "Open in Browser".
  public var webURL: URL? { URL(string: baseUrl) }

  /// Extracts `host[:port]` from `url`, falling back to escaped input.
  public static func hostLabel(_ url: String) -> String {
    guard let components = URLComponents(string: url), let host = components.host, !host.isEmpty
    else {
      return ServerText.escaped(url, limit: 120)
    }
    if let port = components.port { return "\(host):\(port)" }
    return host
  }
}

/// Confirmed signed-in account.
public typealias SignedInAccount = OmnigentCoreFFI.ConnectedServer

nonisolated extension SignedInAccount {
  /// Creates an account without an explicit operator display name.
  public init(baseUrl: String, userId: String, accountId: String, mode: SignInMode) {
    self.init(
      baseUrl: baseUrl, serverName: nil, userId: userId, accountId: accountId, mode: mode)
  }

  /// Server identity for this connected account.
  public var server: ServerIdentity {
    ServerIdentity(baseUrl: baseUrl, serverName: serverName, mode: mode)
  }

  /// User display label ("Local user" for local single-user mode).
  public var userLabel: String {
    mode == .localSingleUser ? "Local user" : ServerText.escaped(userId, limit: 80)
  }

  /// Whether the user can sign out of this account.
  public var canSignOut: Bool { mode != .localSingleUser }
}

/// Browser-ticket sign-in awaiting approval (``loginUrl`` is opened, never printed).
public typealias BrowserApproval = OmnigentCoreFFI.BrowserLoginInfo

nonisolated extension BrowserApproval {
  /// Creates an approval without a user code.
  public init(loginUrl: String, expiresAtMs: UInt64) {
    self.init(loginUrl: loginUrl, userCode: nil, expiresAtMs: expiresAtMs)
  }

  /// Expiration timestamp for the browser ticket.
  public var expiresAt: Date { Date(timeIntervalSince1970: Double(expiresAtMs) / 1_000) }
}

/// Organization server entry from managed preferences.
public nonisolated struct ManagedServerEntry: Hashable, Sendable, Identifiable {
  /// Server URL.
  public var url: String
  /// Administrator-assigned display name, if set.
  public var name: String?
  /// Server origin.
  public var origin: String
  /// `host[:port]` authority.
  public var authority: String
  /// Effective display name.
  public var displayName: String

  /// Creates a managed server entry.
  public init(url: String, name: String?, origin: String, authority: String, displayName: String) {
    self.url = url
    self.name = name
    self.origin = origin
    self.authority = authority
    self.displayName = displayName
  }

  /// Stable URL identifier.
  public var id: String { url }
}

/// Managed and recent servers offered by the server picker.
public nonisolated struct ServerDirectory: Hashable, Sendable {
  /// Organization servers, most preferred first.
  public var managed: [ManagedServerEntry]
  /// Whether an MDM profile enforces the organization server list.
  public var serversAreForced: Bool
  /// User's recent non-managed servers, newest first.
  public var recentServers: [String]

  /// Creates a server directory.
  public init(
    managed: [ManagedServerEntry] = [], serversAreForced: Bool = false, recentServers: [String] = []
  ) {
    self.managed = managed
    self.serversAreForced = serversAreForced
    self.recentServers = recentServers
  }

  /// Whether neither managed nor recent servers are present.
  public var isEmpty: Bool { managed.isEmpty && recentServers.isEmpty }
}

/// Escapes control and bidi-override scalars in server-supplied text and caps display length.
public nonisolated enum ServerText {
  /// Maximum character length before truncation.
  public static let defaultLimit = 500

  /// Escapes unsafe scalars in `text` and truncates to `limit` characters with an ellipsis.
  public static func escaped(_ text: String, limit: Int = defaultLimit) -> String {
    var result = ""
    var count = 0
    for scalar in text.unicodeScalars {
      if count >= limit {
        result.append("\u{2026}")
        break
      }
      if scalar == "\n" || scalar == "\t" {
        result.unicodeScalars.append(scalar)
      } else if needsEscape(scalar) {
        result += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
      } else {
        result.unicodeScalars.append(scalar)
      }
      count += 1
    }
    return result
  }

  private static func needsEscape(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x00...0x1F, 0x7F...0x9F, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0x061C,
      0x2028, 0x2029:
      true
    default:
      false
    }
  }
}

/// Presentation state for one recent server row including reachability and recency badge.
public nonisolated struct RecentStatus: Hashable, Sendable {
  /// Row title combining discovered server name and host when available.
  public var title: String
  /// Reachability summary or "Checking…" while pending.
  public var subtitle: String
  /// Whether ``subtitle`` represents an unreachable remote server error.
  public var isError: Bool
  /// "Last used" badge on the most recent server.
  public var badge: String?
  /// SF Symbol for this server row.
  public var systemImage: String

  /// Computes display status for a recent server entry.
  public init(url: String, reachability: ServerReachability?, isLastUsed: Bool) {
    let host = ServerIdentity.hostLabel(url)
    let isLocal = LocalInstall.isLoopback(url)
    if isLocal {
      title = "Local installation (\(host))"
    } else if case .omnigent(let name?) = reachability,
      !name.trimmingCharacters(in: .whitespaces).isEmpty
    {
      title = "\(ServerText.escaped(name, limit: 60)) (\(host))"
    } else {
      title = host
    }
    switch reachability {
    case nil:
      subtitle = "Checking\u{2026}"
      isError = false
    case .omnigent:
      subtitle = isLocal ? "Running" : "Omnigent server"
      isError = false
    case .reachable:
      subtitle = "Reachable"
      isError = false
    case .unreachable:
      subtitle = LocalInstall.isLocalInstall(url) ? "Not running" : "Can\u{2019}t reach"
      isError = !isLocal
    }
    badge = isLastUsed ? "Last used" : nil
    systemImage = isLocal ? "laptopcomputer" : "server.rack"
  }
}

/// Validation failure reasons when parsing a scanned or pasted pairing code.
public nonisolated enum PairingCodeError: Error, Hashable, Sendable {
  /// Not an `omnigent:pair` code.
  case notAPairingCode
  /// Code version is newer than supported.
  case unsupportedVersion
  /// Code omits a server URL.
  case missingServer
  /// Server URL failed validation with the supplied message.
  case invalidServer(String)

  /// User-facing error description.
  public var message: String {
    switch self {
    case .notAPairingCode: "This isn't an Omnigent pairing code."
    case .unsupportedVersion: "This pairing code needs a newer version of Omnigent."
    case .missingServer: "This pairing code has no server address."
    case .invalidServer(let message): message
    }
  }
}

/// Versioned `omnigent:pair?v=1&server=...` QR payload carrying only a server URL.
public nonisolated struct PairingCode: Hashable, Sendable {
  /// URI scheme shared with deep links.
  public static let scheme = "omnigent"
  /// Path marking a pairing URI.
  public static let path = "pair"
  /// Supported pairing payload version.
  public static let version = 1
  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

  /// Canonical server URL encoded in the pairing code.
  public var serverURL: String

  /// Creates a pairing code for `serverURL`.
  public init(serverURL: String) {
    self.serverURL = serverURL
  }

  /// Serialized URI payload for QR encoding.
  public var text: String {
    let server = serverURL.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? ""
    return "\(Self.scheme):\(Self.path)?v=\(Self.version)&server=\(server)"
  }

  /// Parses scanned or pasted pairing code text.
  public init(parsing raw: String) throws(PairingCodeError) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let components = URLComponents(string: trimmed),
      components.scheme?.lowercased() == Self.scheme, components.host == nil,
      components.path == Self.path
    else { throw .notAPairingCode }
    let items = components.queryItems ?? []
    guard items.first(where: { $0.name == "v" })?.value == String(Self.version) else {
      throw .unsupportedVersion
    }
    guard let server = items.first(where: { $0.name == "server" })?.value,
      !server.trimmingCharacters(in: .whitespaces).isEmpty
    else { throw .missingServer }
    self.init(serverURL: server)
  }

  /// Validates the pairing code's server URL and returns confirmation details.
  public func confirmation(validator: ServerURLValidator) throws(PairingCodeError)
    -> PairingConfirmation
  {
    switch validator.check(serverURL) {
    case .valid(let normalized):
      return PairingConfirmation(
        serverURL: normalized, host: ServerIdentity.hostLabel(normalized),
        isLoopback: Self.isLoopback(normalized))
    case .invalid(let message):
      throw .invalidServer(message)
    case .empty:
      throw .missingServer
    }
  }

  /// Whether `url` targets a loopback host unreachable from another device.
  public static func isLoopback(_ url: String) -> Bool {
    LocalInstall.isLoopback(url)
  }
}

/// Validated pairing code payload ready for user confirmation.
public nonisolated struct PairingConfirmation: Hashable, Sendable, Identifiable {
  /// Normalized server URL to connect to.
  public var serverURL: String
  /// Prominent `host[:port]` label.
  public var host: String
  /// Whether the server address is loopback.
  public var isLoopback: Bool

  /// Stable URL identifier.
  public var id: String { serverURL }
}
