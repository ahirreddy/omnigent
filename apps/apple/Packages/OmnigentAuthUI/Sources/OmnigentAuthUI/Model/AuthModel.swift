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
  public var usesBrowser: Bool { self != .password }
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
  case disconnected
  case discovering(serverUrl: String)
  case signInRequired(
    baseUrl: String, serverName: String?, mode: SignInMode, methods: [SignInOption],
    reason: SignInError?)
  case signingIn(baseUrl: String, method: SignInOption? = nil)
  case awaitingBrowserLogin(baseUrl: String, login: BrowserApproval)
  case connecting(baseUrl: String)
  case connected(server: SignedInAccount)
  case failed(serverUrl: String, error: SignInError)
  /// Server URL for this phase, or `nil` when disconnected.
  public var serverUrl: String? {
    switch self {
    case .disconnected: nil
    case .discovering(let url), .failed(let url, _), .signInRequired(let url, _, _, _, _),
      .signingIn(let url, _), .awaitingBrowserLogin(let url, _), .connecting(let url):
      url
    case .connected(let server): server.baseUrl
    }
  }
}

/// Connection or sign-in failure displayed in the authentication UI.
public nonisolated struct SignInError: Error, Hashable, Sendable {
  /// Origin `CoreError` variant category.
  public enum Category: Hashable, Sendable {
    case invalidUrl, transport, decode, auth, oidc, secureStore, other
    case httpStatus(status: UInt16)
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
    (self.category, self.failure, self.message, self.serverReason) = (
      category, failure, message, serverReason
    )
  }
  /// Non-blank verbatim server refusal reason to display, if any.
  public var refusalReason: String? {
    let reason: String? =
      if case .refused(let refused) = failure { refused ?? serverReason } else { serverReason }
    return reason.flatMap { $0.trimmed.isEmpty ? nil : $0 }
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
    case .refused: "Sign-in refused"
    case .expired: "Sign-in expired"
    case .endedByServer: "Session ended"
    case .signInRequired: "Sign-in required"
    case .transport: "Can\u{2019}t reach the server"
    case .failed, nil:
      switch category {
      case .invalidUrl: "Check the server URL"
      case .transport: "Can\u{2019}t reach the server"
      case .httpStatus(let status): "The server returned HTTP \(status)"
      case .decode: "Unexpected server response"
      case .secureStore: "Keychain unavailable"
      case .auth, .oidc, .other: "Couldn\u{2019}t connect"
      }
    }
  }
  /// Body message, or `nil` when empty or identical to ``refusalReason``.
  public var detail: String? {
    let cleaned = message.trimmed
    return cleaned.isEmpty || cleaned == refusalReason?.trimmed ? nil : message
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
    (self.baseUrl, self.serverName, self.serverVersion, self.mode, self.needsSetup) = (
      baseUrl, serverName, serverVersion, mode, needsSetup
    )
  }
  /// `host[:port]` of ``baseUrl``, or escaped ``baseUrl`` when unparseable.
  public var hostLabel: String { Self.hostLabel(baseUrl) }
  /// Display name preferring ``serverName`` over ``hostLabel``.
  public var displayName: String {
    serverName.flatMap { $0.trimmedSpaces.isEmpty ? nil : ServerText.escaped($0, limit: 80) }
      ?? hostLabel
  }
  /// Web app address for "Open in Browser".
  public var webURL: URL? { URL(string: baseUrl) }
  /// Extracts `host[:port]` from `url`, falling back to escaped input.
  public static func hostLabel(_ url: String) -> String {
    guard let components = URLComponents(string: url), let host = components.host, !host.isEmpty
    else { return ServerText.escaped(url, limit: 120) }
    return components.port.map { "\(host):\($0)" } ?? host
  }
}

/// Confirmed signed-in account.
public typealias SignedInAccount = OmnigentCoreFFI.ConnectedServer
nonisolated extension SignedInAccount {
  /// Creates an account without an explicit operator display name.
  public init(baseUrl: String, userId: String, accountId: String, mode: SignInMode) {
    self.init(baseUrl: baseUrl, serverName: nil, userId: userId, accountId: accountId, mode: mode)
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
  /// Stable URL identifier.
  public var id: String { url }
  /// Creates a managed server entry.
  public init(url: String, name: String?, origin: String, authority: String, displayName: String) {
    (self.url, self.name, self.origin, self.authority, self.displayName) = (
      url, name, origin, authority, displayName
    )
  }
}

/// Managed and recent servers offered by the server picker.
public nonisolated struct ServerDirectory: Hashable, Sendable {
  /// Organization servers, most preferred first.
  public var managed: [ManagedServerEntry]
  /// Whether an MDM profile enforces the organization server list.
  public var serversAreForced: Bool
  /// User's recent non-managed servers, newest first.
  public var recentServers: [String]
  /// Whether neither managed nor recent servers are present.
  public var isEmpty: Bool { managed.isEmpty && recentServers.isEmpty }
  /// Creates a server directory.
  public init(
    managed: [ManagedServerEntry] = [], serversAreForced: Bool = false, recentServers: [String] = []
  ) {
    (self.managed, self.serversAreForced, self.recentServers) = (
      managed, serversAreForced, recentServers
    )
  }
}

/// Escapes control and bidi-override scalars in server-supplied text and caps display length.
public nonisolated enum ServerText {
  /// Maximum character length before truncation.
  public static let defaultLimit = 500
  /// Escapes unsafe scalars in `text` and truncates to `limit` characters with an ellipsis.
  public static func escaped(_ text: String, limit: Int = defaultLimit) -> String {
    var result = ""
    for (count, scalar) in text.unicodeScalars.enumerated() {
      if count >= limit { return result + "\u{2026}" }
      switch scalar.value {
      case 0x09, 0x0A: result.unicodeScalars.append(scalar)
      case 0x00...0x1F, 0x7F...0x9F, 0x061C, 0x200E, 0x200F, 0x2028, 0x2029, 0x202A...0x202E,
        0x2066...0x2069:
        result += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
      default: result.unicodeScalars.append(scalar)
      }
    }
    return result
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
    let (host, isLocal) = (ServerIdentity.hostLabel(url), LocalInstall.isLoopback(url))
    if isLocal {
      title = "Local installation (\(host))"
    } else if case .omnigent(let name?) = reachability, !name.trimmedSpaces.isEmpty {
      title = "\(ServerText.escaped(name, limit: 60)) (\(host))"
    } else {
      title = host
    }
    subtitle =
      switch reachability {
      case nil: "Checking\u{2026}"
      case .omnigent: isLocal ? "Running" : "Omnigent server"
      case .reachable: "Reachable"
      case .unreachable: LocalInstall.isLocalInstall(url) ? "Not running" : "Can\u{2019}t reach"
      }
    (isError, badge, systemImage) = (
      reachability == .unreachable && !isLocal, isLastUsed ? "Last used" : nil,
      isLocal ? "laptopcomputer" : "server.rack"
    )
  }
}

/// Validation failure reasons when parsing a scanned or pasted pairing code.
public nonisolated enum PairingCodeError: Error, Hashable, Sendable {
  case notAPairingCode, unsupportedVersion, missingServer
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
  /// Serialized URI payload for QR encoding.
  public var text: String {
    let server = serverURL.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? ""
    return "\(Self.scheme):\(Self.path)?v=\(Self.version)&server=\(server)"
  }
  /// Creates a pairing code for `serverURL`.
  public init(serverURL: String) { self.serverURL = serverURL }
  /// Parses scanned or pasted pairing code text.
  public init(parsing raw: String) throws(PairingCodeError) {
    guard let components = URLComponents(string: raw.trimmed),
      components.scheme?.lowercased() == Self.scheme, components.host == nil,
      components.path == Self.path
    else { throw .notAPairingCode }
    let query = { name in components.queryItems?.first { $0.name == name }?.value }
    guard query("v") == String(Self.version) else { throw .unsupportedVersion }
    guard let server = query("server"), !server.trimmedSpaces.isEmpty else { throw .missingServer }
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
    case .invalid(let message): throw .invalidServer(message)
    case .empty: throw .missingServer
    }
  }
  /// Whether `url` targets a loopback host unreachable from another device.
  public static func isLoopback(_ url: String) -> Bool { LocalInstall.isLoopback(url) }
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

/// Complete view state rendered by the authentication UI.
public nonisolated struct AuthViewState: Hashable, Sendable {
  /// Current connection lifecycle phase.
  public var phase: SignInPhase
  /// Discovered server metadata matching the active phase's URL.
  public var server: ServerIdentity?
  /// Managed and recent servers offered by the picker.
  public var directory: ServerDirectory
  /// Last attempted server URL kept for picker prefill after cancel or failure.
  public var lastServerUrl: String?
  /// One-off informational notice shown above the picker.
  public var notice: String?
  /// Active accounts form variant (sign-in, first admin, or registration).
  public var accountForm: AccountForm
  /// Local server setup state on platforms supporting local hosting.
  public var localSetup: LocalSetupState?
  /// Invite link that launched the app, prefilled into registration.
  public var inviteLink: String?
  /// Active screen derived from this state.
  public var screen: AuthScreen { AuthScreen(state: self) }
  /// URL to prefill in the server picker.
  public var prefillServerUrl: String {
    if case .failed(let serverUrl, _) = phase { serverUrl } else { lastServerUrl ?? "" }
  }
  /// Creates an authentication view state.
  public init(
    phase: SignInPhase = .disconnected, server: ServerIdentity? = nil,
    directory: ServerDirectory = ServerDirectory(), lastServerUrl: String? = nil,
    notice: String? = nil, accountForm: AccountForm = .signIn, localSetup: LocalSetupState? = nil,
    inviteLink: String? = nil
  ) {
    (self.phase, self.server, self.directory, self.lastServerUrl) = (
      phase, server, directory, lastServerUrl
    )
    (self.notice, self.accountForm, self.localSetup, self.inviteLink) = (
      notice, accountForm, localSetup, inviteLink
    )
  }
  /// Builds a server identity merging discovered metadata when it matches `baseUrl`.
  public func identity(baseUrl: String, serverName: String? = nil, mode: SignInMode? = nil)
    -> ServerIdentity
  {
    var identity = ServerIdentity(baseUrl: baseUrl)
    if let server, server.baseUrl == baseUrl { identity = server }
    if let serverName { identity.serverName = serverName }
    if let mode { identity.mode = mode }
    return identity
  }
}

/// Informational notice or error banner displayed above a sign-in form.
public nonisolated enum AuthBanner: Hashable, Sendable {
  case notice(String)
  case error(SignInError)
}

/// Reason a saved sign-in requires reauthentication.
public nonisolated struct ReauthCause: Hashable, Sendable {
  /// Failure classification triggering reauthentication.
  public var failure: SignInFailure
  /// Core-supplied explanation naming the server and cause.
  public var message: String
  /// Fallback one-line headline for the failure classification.
  public var headline: String {
    switch failure {
    case .expired: "Your sign-in expired."
    case .endedByServer: "The server ended your session."
    case .signInRequired: "You need to sign in to continue."
    case .refused, .transport, .failed: "Your sign-in no longer works."
    }
  }
  /// Escaped core message, falling back to ``headline`` when empty.
  public var explanation: String {
    message.trimmed.isEmpty ? headline : ServerText.escaped(message.trimmed)
  }
  /// SF Symbol representing this reauthentication cause.
  public var systemImage: String {
    switch failure {
    case .expired: "clock.badge.exclamationmark"
    case .endedByServer: "person.crop.circle.badge.xmark"
    case .signInRequired, .refused, .transport, .failed: "person.crop.circle.badge.questionmark"
    }
  }
  /// Creates a reauthentication cause.
  public init(failure: SignInFailure, message: String) {
    (self.failure, self.message) = (failure, message)
  }
}

/// Pure screen state derived from ``AuthViewState``.
public nonisolated enum AuthScreen: Hashable, Sendable {
  case serverPicker(banner: AuthBanner?)
  case discovering(serverUrl: String)
  case password(server: ServerIdentity, banner: AuthBanner?, isSubmitting: Bool)
  case createAccount(
    server: ServerIdentity, form: AccountForm, banner: AuthBanner?, isSubmitting: Bool)
  case browserSignIn(
    server: ServerIdentity, option: SignInOption, alternatives: [SignInOption], banner: AuthBanner?)
  case reauthenticate(server: ServerIdentity, cause: ReauthCause, option: SignInOption)
  case workspaceSignIn(
    server: ServerIdentity, workspaceHost: String, banner: AuthBanner?, isSigningIn: Bool)
  case signingIn(server: ServerIdentity, option: SignInOption?)
  case awaitingBrowserApproval(server: ServerIdentity, approval: BrowserApproval)
  case connecting(server: ServerIdentity)
  case unsupported(server: ServerIdentity, mode: SignInMode)
  case signedIn(account: SignedInAccount)
  /// Maps `state` onto its active screen.
  public init(state: AuthViewState) {
    self =
      switch state.phase {
      case .disconnected: .serverPicker(banner: state.notice.map(AuthBanner.notice))
      case .discovering(let serverUrl): .discovering(serverUrl: serverUrl)
      case .signInRequired(let baseUrl, let serverName, let mode, let methods, let reason):
        Self.signIn(
          server: state.identity(baseUrl: baseUrl, serverName: serverName, mode: mode), mode: mode,
          methods: methods, reason: reason, state: state)
      case .signingIn(let baseUrl, let method):
        Self.methodScreen(
          server: state.identity(baseUrl: baseUrl), option: method, busy: true,
          form: state.accountForm)
      case .awaitingBrowserLogin(let baseUrl, let login):
        .awaitingBrowserApproval(server: state.identity(baseUrl: baseUrl), approval: login)
      case .connecting(let baseUrl): .connecting(server: state.identity(baseUrl: baseUrl))
      case .connected(let account): .signedIn(account: account)
      case .failed(_, let error): .serverPicker(banner: .error(error))
      }
  }
  private static func signIn(
    server: ServerIdentity, mode: SignInMode, methods: [SignInOption], reason: SignInError?,
    state: AuthViewState
  ) -> Self {
    let banner = reason.map(AuthBanner.error) ?? state.notice.map(AuthBanner.notice)
    guard let primary = methods.first else {
      return mode == .localSingleUser
        ? .serverPicker(banner: banner) : .unsupported(server: server, mode: mode)
    }
    if primary.usesBrowser, let reason, let failure = reason.failure, failure.asksToSignInAgain {
      return .reauthenticate(
        server: server, cause: ReauthCause(failure: failure, message: reason.message),
        option: primary)
    }
    return methodScreen(
      server: server, option: primary, alternatives: Array(methods.dropFirst()), banner: banner,
      busy: false, form: state.accountForm)
  }
  private static func methodScreen(
    server: ServerIdentity, option: SignInOption?, alternatives: [SignInOption] = [],
    banner: AuthBanner? = nil, busy: Bool, form: AccountForm
  ) -> Self {
    switch option {
    case .password where form != .signIn:
      .createAccount(server: server, form: form, banner: banner, isSubmitting: busy)
    case .password: .password(server: server, banner: banner, isSubmitting: busy)
    case .databricksWorkspace(let host, _, _, _):
      .workspaceSignIn(server: server, workspaceHost: host, banner: banner, isSigningIn: busy)
    case let chosen? where !busy:
      .browserSignIn(server: server, option: chosen, alternatives: alternatives, banner: banner)
    default: .signingIn(server: server, option: option)
    }
  }
  /// Server associated with this screen, if any.
  public var server: ServerIdentity? {
    switch self {
    case .serverPicker, .discovering: nil
    case .password(let server, _, _), .createAccount(let server, _, _, _),
      .browserSignIn(let server, _, _, _), .reauthenticate(let server, _, _),
      .workspaceSignIn(let server, _, _, _), .signingIn(let server, _),
      .awaitingBrowserApproval(let server, _), .connecting(let server),
      .unsupported(let server, _):
      server
    case .signedIn(let account): account.server
    }
  }
  /// Whether work is currently in flight on this screen.
  public var isBusy: Bool {
    switch self {
    case .discovering, .signingIn, .awaitingBrowserApproval, .connecting: true
    case .password(_, _, let busy), .createAccount(_, _, _, let busy),
      .workspaceSignIn(_, _, _, let busy):
      busy
    case .serverPicker, .browserSignIn, .reauthenticate, .unsupported, .signedIn: false
    }
  }
}

/// Username and password credentials with password redacted from formatting and reflection.
public nonisolated struct AccountCredentials: Sendable, CustomStringConvertible,
  CustomDebugStringConvertible, CustomReflectable
{
  /// Trimmed username.
  public let username: String
  /// Password exactly as typed.
  public let password: String
  /// Formatted description with password redacted.
  public var description: String {
    "AccountCredentials(username: \(username), password: <redacted>)"
  }
  /// Debug description with password redacted.
  public var debugDescription: String { description }
  /// Reflection mirror with password redacted.
  public var customMirror: Mirror {
    Mirror(self, children: ["username": username, "password": "<redacted>"])
  }
  /// Creates credentials, trimming whitespace from `username`.
  public init(username: String, password: String) {
    (self.username, self.password) = (CredentialsInput.trimmedUsername(username), password)
  }
}

/// Store callbacks triggered by authentication UI screens.
public struct AuthActions {
  /// Connects to the typed server URL.
  public var connect: @MainActor (String) -> Void
  /// Submits username and password credentials.
  public var submitCredentials: @MainActor (AccountCredentials) -> Void
  /// Starts a browser sign-in flow for the chosen option.
  public var startBrowserSignIn: @MainActor (SignInOption) -> Void
  /// Cancels in-flight work or returns to the server picker.
  public var cancel: @MainActor () -> Void
  /// Signs out of the connected account.
  public var signOut: @MainActor () -> Void
  /// Retries the last connection attempt.
  public var retry: @MainActor () -> Void
  /// Removes a server URL from recents.
  public var forgetServer: @MainActor (String) -> Void
  /// Creates an admin or invited account and signs in.
  public var createAccount: @MainActor (AccountCreationRequest) -> Void
  /// Switches between sign-in and account-creation forms.
  public var showAccountForm: @MainActor (AccountForm) -> Void
  /// Extracts an invite token from a pasted link or token string.
  public var inviteToken: @MainActor (String) -> String?
  /// Probes whether a recent server answers.
  public var checkServer: @MainActor (String) async -> ServerReachability
  /// Local Mac server setup callbacks, when supported.
  public var localSetup: LocalSetupActions?
  /// Creates an action bundle for the authentication UI.
  public init(
    connect: @escaping @MainActor (String) -> Void,
    submitCredentials: @escaping @MainActor (AccountCredentials) -> Void,
    startBrowserSignIn: @escaping @MainActor (SignInOption) -> Void,
    cancel: @escaping @MainActor () -> Void, signOut: @escaping @MainActor () -> Void,
    retry: @escaping @MainActor () -> Void, forgetServer: @escaping @MainActor (String) -> Void,
    createAccount: @escaping @MainActor (AccountCreationRequest) -> Void = { _ in },
    showAccountForm: @escaping @MainActor (AccountForm) -> Void = { _ in },
    inviteToken: @escaping @MainActor (String) -> String? = Self.previewInviteToken,
    checkServer: @escaping @MainActor (String) async -> ServerReachability = { _ in .reachable },
    localSetup: LocalSetupActions? = nil
  ) {
    (self.connect, self.submitCredentials, self.startBrowserSignIn, self.cancel) = (
      connect, submitCredentials, startBrowserSignIn, cancel
    )
    (self.signOut, self.retry, self.forgetServer, self.createAccount) = (
      signOut, retry, forgetServer, createAccount
    )
    (self.showAccountForm, self.inviteToken, self.checkServer, self.localSetup) = (
      showAccountForm, inviteToken, checkServer, localSetup
    )
  }
  /// Preview/test stand-in extracting an `invite` query item or bare token.
  public static func previewInviteToken(_ text: String) -> String? {
    let cleaned = text.trimmed
    guard !cleaned.isEmpty else { return nil }
    guard let components = URLComponents(string: cleaned), components.scheme != nil else {
      return cleaned.contains(" ") ? nil : cleaned
    }
    return components.queryItems?.first { $0.name == "invite" }?.value.flatMap {
      $0.isEmpty ? nil : $0
    }
  }
  /// No-op actions for previews and snapshots.
  public static let inert = Self(
    connect: { _ in }, submitCredentials: { _ in }, startBrowserSignIn: { _ in }, cancel: {},
    signOut: {}, retry: {}, forgetServer: { _ in }, localSetup: .inert)
}

/// Status of the local `omnigent` CLI and local server during onboarding.
public nonisolated struct LocalSetupState: Hashable, Sendable {
  /// Lookup state for the `omnigent` CLI.
  public enum CLI: Hashable, Sendable {
    case checking, found
    case missing(String)
  }
  /// Lifecycle state of the local server process.
  public enum Server: Hashable, Sendable {
    case stopped
    case busy(String)
    case running(url: String)
    case failed(String)
  }
  /// Status of an in-app CLI installation attempt.
  public enum Install: Hashable, Sendable {
    case idle, installing
    case failed(String)
  }
  /// CLI lookup status.
  public var cli: CLI
  /// Local server status.
  public var server: Server
  /// Recent server/installer output lines, oldest first.
  public var log: [String]
  /// In-app CLI installation status.
  public var install: Install
  /// Whether the local server is already running.
  public var isRunning: Bool { if case .running = server { true } else { false } }
  /// Whether the CLI is missing and no server is already running.
  public var needsCLI: Bool { if case .missing = cli { !isRunning } else { false } }
  /// Creates a local setup state snapshot.
  public init(cli: CLI, server: Server, log: [String] = [], install: Install = .idle) {
    (self.cli, self.server, self.log, self.install) = (cli, server, log, install)
  }
}

/// How the user chooses to join a remote server from the runner step.
public nonisolated enum RunnerChoice: Hashable, Sendable { case join, host, installFirst }

/// App callbacks for local server setup and CLI installation screens.
public struct LocalSetupActions {
  /// Starts or reuses the local server and connects the window.
  public var start: @MainActor () -> Void
  /// Re-checks for the `omnigent` CLI.
  public var recheckCLI: @MainActor () -> Void
  /// Schedules hosting for the given server URL after sign-in completes.
  public var hostAfterSignIn: @MainActor (String) -> Void
  /// Opens the full local server logs window, when available.
  public var showLogs: (@MainActor () -> Void)?
  /// Starts an in-app CLI installation, when supported.
  public var installCLI: (@MainActor () -> Void)?
  /// Documentation URL explaining how to install the CLI.
  public static let installGuideURL = URL(
    string: "https://omnigent.ai/quickstart/install#install-omnigent")
  /// No-op local setup actions for previews and snapshots.
  public static let inert = Self(start: {}, recheckCLI: {}, hostAfterSignIn: { _ in })
  /// Creates local setup actions.
  public init(
    start: @escaping @MainActor () -> Void, recheckCLI: @escaping @MainActor () -> Void,
    hostAfterSignIn: @escaping @MainActor (String) -> Void,
    showLogs: (@MainActor () -> Void)? = nil, installCLI: (@MainActor () -> Void)? = nil
  ) {
    (self.start, self.recheckCLI, self.hostAfterSignIn, self.showLogs, self.installCLI) = (
      start, recheckCLI, hostAfterSignIn, showLogs, installCLI
    )
  }
}

/// First-run onboarding step shown before connecting to a server.
public nonisolated enum OnboardingStep: Hashable, Sendable {
  case landing, localIntro, localProgress, installCLI, servers
  case runner(serverUrl: String)
  case runnerInstall(serverUrl: String)
  /// Chooses the opening step from server history, banners, and local-setup availability.
  public static func initial(
    directory: ServerDirectory, banner: AuthBanner?, offersLocalSetup: Bool
  ) -> Self {
    if case .error = banner { return .servers }
    return !directory.recentServers.isEmpty || (!offersLocalSetup && directory.managed.isEmpty)
      ? .servers : .landing
  }
  /// Whether joining `serverUrl` prompts where agents should run.
  public static func asksForRunner(
    joining serverUrl: String, directory: ServerDirectory, localSetup: LocalSetupState?
  ) -> Bool {
    localSetup != nil && directory.recentServers.isEmpty && !LocalInstall.isLoopback(serverUrl)
  }
}

/// Probe outcome for a recent server entry.
public nonisolated enum ServerReachability: Hashable, Sendable {
  case omnigent(name: String?)
  case reachable, unreachable
}

/// Loopback detection and local CLI server URL helpers.
public nonisolated enum LocalInstall {
  /// Default port used by the local CLI server.
  public static let port = 6767
  /// Whether `url` resolves to a loopback host on this machine.
  public static func isLoopback(_ url: String) -> Bool {
    guard let host = URLComponents(string: url)?.host?.lowercased() else { return false }
    return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
  }
  /// Whether `url` is the default plain-HTTP loopback root for the local CLI install.
  public static func isLocalInstall(_ url: String) -> Bool {
    guard isLoopback(url), let components = URLComponents(string: url) else { return false }
    return components.scheme == "http" && components.port == port
      && (components.path.isEmpty || components.path == "/")
  }
}

/// Active mode of the accounts authentication screen.
public nonisolated enum AccountForm: Hashable, Sendable { case signIn, createAdmin, register }

/// Account creation payload with redacted credentials.
public nonisolated struct AccountCreationRequest: Sendable {
  /// Whether creating the first admin or an invited user.
  public enum Kind: Hashable, Sendable {
    case firstAdmin
    case invited(token: String)
  }
  /// Kind of account to create.
  public var kind: Kind
  /// Username and password credentials.
  public var credentials: AccountCredentials
  /// Creates an account creation request.
  public init(kind: Kind, credentials: AccountCredentials) {
    (self.kind, self.credentials) = (kind, credentials)
  }
}

/// Validation helpers for the account-creation form.
public nonisolated enum AccountFormInput {
  /// Minimum accepted password length.
  public static let minimumPasswordLength = 8
  /// Trims and lowercases `username` to match server storage.
  public static func normalizedUsername(_ username: String) -> String {
    CredentialsInput.trimmedUsername(username).lowercased()
  }
  /// Returns a validation problem for non-empty mismatched or short passwords, else `nil`.
  public static func problem(password: String, confirmation: String) -> String? {
    guard !password.isEmpty && !confirmation.isEmpty else { return nil }
    if password.count < minimumPasswordLength {
      return "Password must be at least \(minimumPasswordLength) characters."
    }
    return password == confirmation ? nil : "Passwords don\u{2019}t match."
  }
  static func request(
    username: String, password: String, confirmation: String,
    requiresInvite: Bool, invite: String?
  ) -> AccountCreationRequest? {
    let kind: AccountCreationRequest.Kind? =
      requiresInvite ? invite.map(AccountCreationRequest.Kind.invited) : .firstAdmin
    guard let kind,
      canSubmit(
        username: username, password: password, confirmation: confirmation,
        requiresInvite: requiresInvite, invite: invite)
    else { return nil }
    return AccountCreationRequest(
      kind: kind,
      credentials: AccountCredentials(username: normalizedUsername(username), password: password))
  }
  /// Whether the account creation form satisfies all submission rules.
  public static func canSubmit(
    username: String, password: String, confirmation: String, requiresInvite: Bool,
    invite: String?
  ) -> Bool {
    (!requiresInvite || invite != nil) && !normalizedUsername(username).isEmpty
      && !password.isEmpty && password == confirmation && password.count >= minimumPasswordLength
  }
}

/// Rejection reason for an invalid server URL.
public nonisolated struct ServerURLRejection: Error, Hashable, Sendable {
  /// User-facing rejection explanation.
  public var message: String
  /// Guidance for a server that cannot be reached through Mac sharing.
  public static let unsupportedForMacSharing = Self(
    message: "Mac sharing needs an HTTPS server with a fully qualified DNS name, such as "
      + "server.example.com. For an IP address or local name, use the direct pairing code.")
  /// Creates a URL rejection error.
  public init(message: String) { self.message = message }
}

/// Outcome of validating a typed server URL.
public nonisolated enum ServerURLCheck: Hashable, Sendable {
  case empty
  case valid(normalized: String)
  case invalid(message: String)
  /// Whether Connect is enabled for this check outcome.
  public var canConnect: Bool { if case .valid = self { true } else { false } }
}

/// Validates and normalizes typed server URLs using the core's rules.
public nonisolated struct ServerURLValidator: Sendable {
  /// Core URL normalizer returning the canonical URL or a rejection.
  public var normalize: @Sendable (String) -> Result<String, ServerURLRejection>
  /// Creates a validator wrapping `normalize`.
  public init(normalize: @escaping @Sendable (String) -> Result<String, ServerURLRejection>) {
    self.normalize = normalize
  }
  /// Checks and normalizes `raw`.
  public func check(_ raw: String) -> ServerURLCheck {
    let cleaned = raw.trimmed
    guard !cleaned.isEmpty else { return .empty }
    return switch normalize(cleaned) {
    case .success(let normalized): .valid(normalized: normalized)
    case .failure(let rejection): .invalid(message: rejection.message)
    }
  }
  /// Returns an error or rewrite hint to show below the URL field, if any.
  public func hint(for raw: String, revealed: Bool) -> (text: String, isError: Bool)? {
    switch check(raw) {
    case .empty: nil
    case .invalid(let message): revealed ? (message, true) : nil
    case .valid(let normalized):
      normalized == raw.trimmed ? nil : ("Connects to \(normalized)", false)
    }
  }
  /// Preview/test stand-in approximating release HTTPS/loopback URL rules.
  public static let preview = Self { raw in
    let loopback = ["localhost", "127.0.0.1", "[::1]"]
    let isLoopback = loopback.contains { raw.hasPrefix($0) || raw.hasPrefix("http://\($0)") }
    let withScheme = raw.contains("://") ? raw : (isLoopback ? "http://" : "https://") + raw
    guard let components = URLComponents(string: withScheme), let host = components.host,
      !host.isEmpty, !host.contains(" ")
    else { return .failure(.init(message: "Invalid URL: \(withScheme)")) }
    switch components.scheme {
    case "https": break
    case "http" where loopback.contains(host) || loopback.contains("[\(host)]"): break
    case "http": return .failure(.init(message: "This build requires https:// server URLs."))
    default:
      return .failure(
        .init(message: "Unsupported scheme '\(components.scheme ?? "")'. Use https."))
    }
    return .success(String(withScheme.reversed().drop { $0 == "/" }.reversed()))
  }
}

/// Presentational validation and focus-step helpers for the accounts sign-in form.
public nonisolated enum CredentialsInput {
  /// Focus or submit action taken when Return is pressed in a credentials field.
  public enum Step: Hashable, Sendable { case focusPassword, focusUsername, submit, none }
  /// Returns `username` trimmed of surrounding whitespace and newlines.
  public static func trimmedUsername(_ username: String) -> String { username.trimmed }
  /// Whether Sign In is enabled (non-blank username, non-empty password, not already submitting).
  public static func canSubmit(username: String, password: String, isSubmitting: Bool) -> Bool {
    !isSubmitting && !trimmedUsername(username).isEmpty && !password.isEmpty
  }
  /// Computes the next focus or submit step when Return is pressed.
  public static func returnStep(
    fromPassword: Bool, username: String, password: String, isSubmitting: Bool
  ) -> Step {
    if isSubmitting { return .none }
    if canSubmit(username: username, password: password, isSubmitting: false) { return .submit }
    let hasUsername = !trimmedUsername(username).isEmpty
    return fromPassword
      ? (hasUsername ? .none : .focusUsername) : (hasUsername ? .focusPassword : .none)
  }
}

nonisolated extension String {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
  var trimmedSpaces: String { trimmingCharacters(in: .whitespaces) }
}
