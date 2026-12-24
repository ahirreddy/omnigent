public import Foundation
public import OmnigentCoreFFI

/// How a server signs users in.
public typealias SignInMode = OmnigentCoreFFI.AuthenticationMode

nonisolated extension SignInMode {
  /// A short, user-facing name for the mode.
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
  /// Convenience constructor for previews, tests, and screens that only need the workspace host.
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

  /// The button title that starts this option.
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
  /// Whether signing in again is the fix, which is when the UI asks "Sign in again?".
  public var asksToSignInAgain: Bool {
    switch self {
    case .expired, .endedByServer, .signInRequired: true
    case .refused, .transport, .failed: false
    }
  }
}

/// Where the connection to a server stands.
///
/// Mirrors `omnigent-ffi` `ConnectionPhase` case for case and label for label, so the adapter maps
/// `CoreEvent.ConnectionChanged { phase }` with one switch. The one addition is the optional
/// `method` on ``signingIn(baseUrl:method:)``: the store knows which sign-in it started, and the UI
/// keeps the password form on screen while a password sign-in runs.
public nonisolated enum SignInPhase: Hashable, Sendable {
  /// Not connected.
  case disconnected
  /// Reading the manifest and `/v1/info`.
  case discovering(serverUrl: String)
  /// The server needs a sign-in the core cannot complete on its own.
  ///
  /// `methods` is what the app can offer, best first; empty when none works natively. `reason`
  /// says why a saved sign-in no longer works, when that is why.
  case signInRequired(
    baseUrl: String, serverName: String?, mode: SignInMode, methods: [SignInOption],
    reason: SignInError?)
  /// A sign-in is in progress. `method` is the option the store started, when it knows it.
  case signingIn(baseUrl: String, method: SignInOption? = nil)
  /// A browser-ticket sign-in waits for approval.
  case awaitingBrowserLogin(baseUrl: String, login: BrowserApproval)
  /// Confirming identity with the credential.
  case connecting(baseUrl: String)
  /// Connected; sessions load and stream.
  case connected(server: SignedInAccount)
  /// Connecting failed.
  case failed(serverUrl: String, error: SignInError)

  /// The server this phase is about, as typed or canonical; `nil` when disconnected.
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

/// A connection or sign-in failure, as the UI shows it.
///
/// Mirrors the auth-relevant shape of `omnigent-ffi` `CoreError`: ``category`` is the variant,
/// ``failure`` is the `failure` field of `CoreError.Auth` and `CoreError.Oidc`, and ``message`` is
/// the core's user-facing text (its `Display`), which never carries a credential.
public nonisolated struct SignInError: Error, Hashable, Sendable {
  /// Which `CoreError` variant this came from.
  public enum Category: Hashable, Sendable {
    /// `CoreError.InvalidUrl`: the URL was rejected before any request.
    case invalidUrl
    /// `CoreError.Transport`: the host transport failed.
    case transport
    /// `CoreError.HttpStatus`: an unexpected status. The body is deliberately not kept.
    case httpStatus(status: UInt16)
    /// `CoreError.Decode`: a response could not be decoded.
    case decode
    /// `CoreError.Auth`: hosted sign-in or identity confirmation failed.
    case auth
    /// `CoreError.Oidc`: native OIDC sign-in, refresh or sign-out failed.
    case oidc
    /// `CoreError.SecureStore`: the Keychain failed.
    case secureStore
    /// Any other variant.
    case other
  }

  /// Which variant this came from.
  public var category: Category
  /// What it means for the user, for `Auth` and `Oidc` errors.
  public var failure: SignInFailure?
  /// The core's message, for display.
  public var message: String
  /// The server's own explanation (its `error` text), verbatim, when the core kept one outside
  /// ``SignInFailure/refused(reason:)``, for example the accounts login's
  /// "invalid username or password".
  public var serverReason: String?

  /// Creates an error.
  /// - Parameters:
  ///   - category: Which `CoreError` variant this came from.
  ///   - failure: The `AuthFailure`, for `Auth` and `Oidc` errors.
  ///   - message: The core's message.
  ///   - serverReason: The server's own explanation, verbatim.
  public init(
    category: Category, failure: SignInFailure? = nil, message: String, serverReason: String? = nil
  ) {
    self.category = category
    self.failure = failure
    self.message = message
    self.serverReason = serverReason
  }

  /// The server's refusal reason to show verbatim: the refused reason, else ``serverReason``.
  /// Blank reasons count as none.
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

  /// Whether connecting again may fix it (the network or the server's status), so the UI offers
  /// Retry.
  public var isRetryable: Bool {
    switch category {
    case .transport, .httpStatus: return true
    case .invalidUrl, .decode, .auth, .oidc, .secureStore, .other: return failure == .transport
    }
  }

  /// A short title for the failure.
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

  /// The body text: ``message``, or `nil` when it only repeats the refusal reason (an OIDC
  /// refusal's message is the reason itself).
  public var detail: String? {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed == refusalReason?.trimmingCharacters(in: .whitespacesAndNewlines)
    {
      return nil
    }
    return message
  }
}

/// What the client knows about a server before and while signing in.
///
/// Field names follow `omnigent-ffi` `ServerDiscovery` (`base_url`, `server_name`,
/// `server_version`) and the Rust `AuthenticationDiscovery` (`mode`, `needs_setup`).
public nonisolated struct ServerIdentity: Hashable, Sendable {
  /// The canonical API root, mount path included.
  public var baseUrl: String
  /// The operator's display name, from the manifest. Display only, never for trust decisions.
  public var serverName: String?
  /// The server package version, informational.
  public var serverVersion: String?
  /// How it signs users in, once known.
  public var mode: SignInMode?
  /// Accounts mode with no admin yet: first-time setup must happen in the web app.
  public var needsSetup: Bool

  /// Creates an identity.
  /// - Parameters:
  ///   - baseUrl: The canonical API root.
  ///   - serverName: The operator's display name.
  ///   - serverVersion: The server package version.
  ///   - mode: How it signs users in.
  ///   - needsSetup: Whether first-time setup is still pending.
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

  /// `host[:port]` of ``baseUrl``, or ``baseUrl`` itself when it does not parse.
  public var hostLabel: String { Self.hostLabel(baseUrl) }

  /// The name to show: ``serverName`` when set, otherwise ``hostLabel``.
  public var displayName: String {
    if let serverName, !serverName.trimmingCharacters(in: .whitespaces).isEmpty {
      return ServerText.escaped(serverName, limit: 80)
    }
    return hostLabel
  }

  /// The web app's address, for "Open in Browser".
  public var webURL: URL? { URL(string: baseUrl) }

  /// `host[:port]` for `url`; the input when it has no host.
  /// - Parameter url: A server URL.
  /// - Returns: The host label.
  public static func hostLabel(_ url: String) -> String {
    guard let components = URLComponents(string: url), let host = components.host, !host.isEmpty
    else {
      return ServerText.escaped(url, limit: 120)
    }
    if let port = components.port { return "\(host):\(port)" }
    return host
  }
}

/// The account a connection confirmed.
public typealias SignedInAccount = OmnigentCoreFFI.ConnectedServer

nonisolated extension SignedInAccount {
  /// Creates an account without an explicit operator display name.
  public init(baseUrl: String, userId: String, accountId: String, mode: SignInMode) {
    self.init(
      baseUrl: baseUrl, serverName: nil, userId: userId, accountId: accountId, mode: mode)
  }

  /// The server this account is on.
  public var server: ServerIdentity {
    ServerIdentity(baseUrl: baseUrl, serverName: serverName, mode: mode)
  }

  /// The user to show. A single-user server's `local` reads as "Local user".
  public var userLabel: String {
    mode == .localSingleUser ? "Local user" : ServerText.escaped(userId, limit: 80)
  }

  /// Whether the user can sign out: a single-user server has nothing to sign out of.
  public var canSignOut: Bool { mode != .localSingleUser }
}

/// A browser-ticket sign-in waiting for approval. ``loginUrl`` carries the ticket, so views open
/// it but never print it.
public typealias BrowserApproval = OmnigentCoreFFI.BrowserLoginInfo

nonisolated extension BrowserApproval {
  /// Creates an approval without a user code.
  public init(loginUrl: String, expiresAtMs: UInt64) {
    self.init(loginUrl: loginUrl, userCode: nil, expiresAtMs: expiresAtMs)
  }

  /// When the ticket expires.
  public var expiresAt: Date { Date(timeIntervalSince1970: Double(expiresAtMs) / 1_000) }
}

/// An organization server from managed (MDM) preferences.
///
/// Mirrors `omnigent-ffi` `ManagedServer`.
public nonisolated struct ManagedServerEntry: Hashable, Sendable, Identifiable {
  /// The server URL.
  public var url: String
  /// The administrator's name for it.
  public var name: String?
  /// Its origin.
  public var origin: String
  /// `host[:port]`.
  public var authority: String
  /// The name, or the host.
  public var displayName: String

  /// Creates an entry.
  /// - Parameters:
  ///   - url: The server URL.
  ///   - name: The administrator's name for it.
  ///   - origin: Its origin.
  ///   - authority: `host[:port]`.
  ///   - displayName: The name, or the host.
  public init(url: String, name: String?, origin: String, authority: String, displayName: String) {
    self.url = url
    self.name = name
    self.origin = origin
    self.authority = authority
    self.displayName = displayName
  }

  /// The URL identifies the entry.
  public var id: String { url }
}

/// The servers the picker offers.
///
/// ``managed`` and ``serversAreForced`` mirror `omnigent-ffi` `ManagedServers`. ``recentServers``
/// is `SettingsStore.recent_servers()` after Rust `recents_excluding_managed`, newest first.
public nonisolated struct ServerDirectory: Hashable, Sendable {
  /// Organization servers, most preferred first.
  public var managed: [ManagedServerEntry]
  /// An MDM profile forces the organization servers.
  public var serversAreForced: Bool
  /// The user's recent servers that are not organization servers, newest first.
  public var recentServers: [String]

  /// Creates a directory.
  /// - Parameters:
  ///   - managed: Organization servers.
  ///   - serversAreForced: Whether an MDM profile forces them.
  ///   - recentServers: Recent servers, newest first.
  public init(
    managed: [ManagedServerEntry] = [], serversAreForced: Bool = false, recentServers: [String] = []
  ) {
    self.managed = managed
    self.serversAreForced = serversAreForced
    self.recentServers = recentServers
  }

  /// No servers to offer.
  public var isEmpty: Bool { managed.isEmpty && recentServers.isEmpty }
}

/// Makes server-supplied text safe to show verbatim.
///
/// Server and identity-provider text (a refusal reason, a server name, an unknown mode) is shown
/// as given, never interpreted: views render it with `Text(verbatim:)`, so Markdown and links stay
/// literal. This also escapes the characters that would let it misrepresent itself on screen:
/// control characters and Unicode bidirectional overrides become visible `\u{...}` escapes, and
/// overlong text is cut with an ellipsis.
public nonisolated enum ServerText {
  /// The longest reason shown, in characters.
  public static let defaultLimit = 500

  /// `text` with control and bidi-override characters escaped and its length capped.
  /// - Parameters:
  ///   - text: Server-supplied text.
  ///   - limit: The longest result, in characters, before the ellipsis.
  /// - Returns: The displayable text.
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
    case 0x00...0x1F, 0x7F...0x9F:
      // C0 and C1 controls, including CR and ESC.
      return true
    case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0x061C:
      // Directional marks, embeddings, overrides and isolates.
      return true
    case 0x2028, 0x2029:
      // Line and paragraph separators.
      return true
    default:
      return false
    }
  }
}

/// How the server list shows one recent server: its name, whether it answers, and whether it was
/// the last one used.
public nonisolated struct RecentStatus: Hashable, Sendable {
  /// The row's title: "Local installation (host)" for this Mac, the server's own name beside
  /// its host, or the host.
  public var title: String
  /// Whether it answers, or "Checking…" while unknown.
  public var subtitle: String
  /// Whether ``subtitle`` reports a remote server that does not answer.
  public var isError: Bool
  /// "Last used" on the most recent server.
  public var badge: String?
  /// A laptop for this Mac's servers, a server otherwise.
  public var systemImage: String

  /// The status of `url`.
  /// - Parameters:
  ///   - url: The recent server.
  ///   - reachability: The probe's answer; `nil` while it runs.
  ///   - isLastUsed: Whether it is the most recent server.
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

/// Why scanned or pasted text is not a pairing code this app accepts.
public nonisolated enum PairingCodeError: Error, Hashable, Sendable {
  /// Not an `omnigent:pair` code.
  case notAPairingCode
  /// A pairing code from a newer app.
  case unsupportedVersion
  /// No server in the code.
  case missingServer
  /// The core's URL rules reject the server; the message is the core's.
  case invalidServer(String)

  /// For display.
  public var message: String {
    switch self {
    case .notAPairingCode: "This isn't an Omnigent pairing code."
    case .unsupportedVersion: "This pairing code needs a newer version of Omnigent."
    case .missingServer: "This pairing code has no server address."
    case .invalidServer(let message): message
    }
  }
}

/// The QR code the Mac shows in Settings › Phone and the phone scans: the server's URL, so the
/// phone can connect and sign in on its own. It carries no credential.
///
/// The text is `omnigent:pair?v=1&server=<percent-encoded URL>`. It has no `//` authority, so the
/// `omnigent://` deep-link parsers reject it instead of reading `pair` as a host. Unknown query
/// items are ignored, so a later version can add a short-lived link token.
public nonisolated struct PairingCode: Hashable, Sendable {
  /// The scheme, shared with deep links so the system camera hands the code to the app.
  public static let scheme = "omnigent"
  /// The path that marks a pairing code.
  public static let path = "pair"
  /// The version this app writes and reads.
  public static let version = 1
  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

  /// The server URL, as the Mac connects to it.
  public var serverURL: String

  /// Creates a code for `serverURL`.
  /// - Parameter serverURL: The server's canonical URL.
  public init(serverURL: String) {
    self.serverURL = serverURL
  }

  /// The text the QR code encodes.
  public var text: String {
    let server = serverURL.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? ""
    return "\(Self.scheme):\(Self.path)?v=\(Self.version)&server=\(server)"
  }

  /// Reads scanned or pasted text.
  /// - Parameter raw: The text.
  /// - Throws: ``PairingCodeError`` for anything but a v1 code with a server.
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

  /// Checks the server with the core's rules, for the confirmation the phone shows before it
  /// connects. A code is never trusted on its own: the user sees the host and confirms.
  /// - Parameter validator: The core's URL check.
  /// - Returns: What to confirm.
  /// - Throws: ``PairingCodeError/invalidServer(_:)``.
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

  /// Whether `url` names this device (`localhost`, `127.0.0.1`, `[::1]`), which another device
  /// can't reach.
  /// - Parameter url: A server URL.
  /// - Returns: Whether it is loopback.
  public static func isLoopback(_ url: String) -> Bool {
    guard let host = URLComponents(string: url)?.host?.lowercased() else { return false }
    return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
  }
}

/// A validated pairing code, ready to confirm.
public nonisolated struct PairingConfirmation: Hashable, Sendable, Identifiable {
  /// The normalized URL connecting will use.
  public var serverURL: String
  /// `host[:port]`, shown prominently.
  public var host: String
  /// The server is loopback on the device that showed the code.
  public var isLoopback: Bool

  /// The URL.
  public var id: String { serverURL }
}
