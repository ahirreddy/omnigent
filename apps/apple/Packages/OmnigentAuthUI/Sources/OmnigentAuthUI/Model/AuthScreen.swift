import Foundation
public import OmnigentCoreFFI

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

  /// Creates an authentication view state.
  public init(
    phase: SignInPhase = .disconnected, server: ServerIdentity? = nil,
    directory: ServerDirectory = ServerDirectory(), lastServerUrl: String? = nil,
    notice: String? = nil, accountForm: AccountForm = .signIn, localSetup: LocalSetupState? = nil,
    inviteLink: String? = nil
  ) {
    self.phase = phase
    self.server = server
    self.directory = directory
    self.lastServerUrl = lastServerUrl
    self.notice = notice
    self.accountForm = accountForm
    self.localSetup = localSetup
    self.inviteLink = inviteLink
  }

  /// Active screen derived from this state.
  public var screen: AuthScreen { AuthScreen(state: self) }

  /// URL to prefill in the server picker.
  public var prefillServerUrl: String {
    if case .failed(let serverUrl, _) = phase { return serverUrl }
    return lastServerUrl ?? ""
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
  /// Informational notice text.
  case notice(String)
  /// Connection or authentication failure.
  case error(SignInError)
}

/// Reason a saved sign-in requires reauthentication.
public nonisolated struct ReauthCause: Hashable, Sendable {
  /// Failure classification triggering reauthentication.
  public var failure: SignInFailure
  /// Core-supplied explanation naming the server and cause.
  public var message: String

  /// Creates a reauthentication cause.
  public init(failure: SignInFailure, message: String) {
    self.failure = failure
    self.message = message
  }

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
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? headline : ServerText.escaped(trimmed)
  }

  /// SF Symbol representing this reauthentication cause.
  public var systemImage: String {
    switch failure {
    case .expired: "clock.badge.exclamationmark"
    case .endedByServer: "person.crop.circle.badge.xmark"
    case .signInRequired, .refused, .transport, .failed: "person.crop.circle.badge.questionmark"
    }
  }
}

/// Pure screen state derived from ``AuthViewState``.
public nonisolated enum AuthScreen: Hashable, Sendable {
  /// Server picker with an optional notice or failure banner.
  case serverPicker(banner: AuthBanner?)
  /// Reading the server's manifest.
  case discovering(serverUrl: String)
  /// Accounts password sign-in screen.
  case password(server: ServerIdentity, banner: AuthBanner?, isSubmitting: Bool)
  /// First-admin or invited account creation screen.
  case createAccount(
    server: ServerIdentity, form: AccountForm, banner: AuthBanner?, isSubmitting: Bool)
  /// Browser sign-in start screen with primary and alternative options.
  case browserSignIn(
    server: ServerIdentity, option: SignInOption, alternatives: [SignInOption], banner: AuthBanner?)
  /// Reauthentication prompt for an expired or ended session.
  case reauthenticate(server: ServerIdentity, cause: ReauthCause, option: SignInOption)
  /// Databricks workspace OAuth screen.
  case workspaceSignIn(
    server: ServerIdentity, workspaceHost: String, banner: AuthBanner?, isSigningIn: Bool)
  /// In-flight browser sign-in progress screen.
  case signingIn(server: ServerIdentity, option: SignInOption?)
  /// Browser-ticket approval screen.
  case awaitingBrowserApproval(server: ServerIdentity, approval: BrowserApproval)
  /// Identity confirmation progress screen.
  case connecting(server: ServerIdentity)
  /// Unsupported native sign-in mode screen offering browser fallback.
  case unsupported(server: ServerIdentity, mode: SignInMode)
  /// Connected confirmation screen.
  case signedIn(account: SignedInAccount)

  /// Maps `state` onto its active screen.
  public init(state: AuthViewState) {
    let noticeBanner = state.notice.map(AuthBanner.notice)
    switch state.phase {
    case .disconnected:
      self = .serverPicker(banner: noticeBanner)
    case .discovering(let serverUrl):
      self = .discovering(serverUrl: serverUrl)
    case .signInRequired(let baseUrl, let serverName, let mode, let methods, let reason):
      let server = state.identity(baseUrl: baseUrl, serverName: serverName, mode: mode)
      self = Self.signIn(
        server: server, mode: mode, methods: methods, reason: reason, state: state)
    case .signingIn(let baseUrl, let method):
      self = Self.signingIn(
        server: state.identity(baseUrl: baseUrl), method: method, form: state.accountForm)
    case .awaitingBrowserLogin(let baseUrl, let login):
      self = .awaitingBrowserApproval(server: state.identity(baseUrl: baseUrl), approval: login)
    case .connecting(let baseUrl):
      self = .connecting(server: state.identity(baseUrl: baseUrl))
    case .connected(let account):
      self = .signedIn(account: account)
    case .failed(_, let error):
      self = .serverPicker(banner: .error(error))
    }
  }

  private static func signIn(
    server: ServerIdentity, mode: SignInMode, methods: [SignInOption], reason: SignInError?,
    state: AuthViewState
  ) -> Self {
    let banner = reason.map(AuthBanner.error) ?? state.notice.map(AuthBanner.notice)
    let form = state.accountForm
    guard let primary = methods.first else {
      return mode == .localSingleUser
        ? .serverPicker(banner: banner)
        : .unsupported(server: server, mode: mode)
    }
    switch primary {
    case .password:
      return form == .signIn
        ? .password(server: server, banner: banner, isSubmitting: false)
        : .createAccount(server: server, form: form, banner: banner, isSubmitting: false)
    case .databricksWorkspace(let host, _, _, _):
      if let cause = reauthCause(reason) {
        return .reauthenticate(server: server, cause: cause, option: primary)
      }
      return .workspaceSignIn(
        server: server, workspaceHost: host, banner: banner, isSigningIn: false)
    case .browser, .loopbackBrowser, .browserTicket:
      if let cause = reauthCause(reason) {
        return .reauthenticate(server: server, cause: cause, option: primary)
      }
      return .browserSignIn(
        server: server, option: primary, alternatives: Array(methods.dropFirst()), banner: banner)
    }
  }

  private static func signingIn(server: ServerIdentity, method: SignInOption?, form: AccountForm)
    -> Self
  {
    switch method {
    case .password where form != .signIn:
      .createAccount(server: server, form: form, banner: nil, isSubmitting: true)
    case .password:
      .password(server: server, banner: nil, isSubmitting: true)
    case .databricksWorkspace(let host, _, _, _):
      .workspaceSignIn(server: server, workspaceHost: host, banner: nil, isSigningIn: true)
    case .browser, .loopbackBrowser, .browserTicket, nil:
      .signingIn(server: server, option: method)
    }
  }

  private static func reauthCause(_ reason: SignInError?) -> ReauthCause? {
    guard let reason, let failure = reason.failure, failure.asksToSignInAgain else { return nil }
    return ReauthCause(failure: failure, message: reason.message)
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
    case .password(_, _, let isSubmitting), .createAccount(_, _, _, let isSubmitting): isSubmitting
    case .workspaceSignIn(_, _, _, let isSigningIn): isSigningIn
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

  /// Creates credentials, trimming whitespace from `username`.
  public init(username: String, password: String) {
    self.username = CredentialsInput.trimmedUsername(username)
    self.password = password
  }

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
    cancel: @escaping @MainActor () -> Void,
    signOut: @escaping @MainActor () -> Void,
    retry: @escaping @MainActor () -> Void,
    forgetServer: @escaping @MainActor (String) -> Void,
    createAccount: @escaping @MainActor (AccountCreationRequest) -> Void = { _ in },
    showAccountForm: @escaping @MainActor (AccountForm) -> Void = { _ in },
    inviteToken: @escaping @MainActor (String) -> String? = Self.previewInviteToken,
    checkServer: @escaping @MainActor (String) async -> ServerReachability = { _ in .reachable },
    localSetup: LocalSetupActions? = nil
  ) {
    self.connect = connect
    self.submitCredentials = submitCredentials
    self.startBrowserSignIn = startBrowserSignIn
    self.cancel = cancel
    self.signOut = signOut
    self.retry = retry
    self.forgetServer = forgetServer
    self.createAccount = createAccount
    self.showAccountForm = showAccountForm
    self.inviteToken = inviteToken
    self.checkServer = checkServer
    self.localSetup = localSetup
  }

  /// Preview/test stand-in extracting an `invite` query item or bare token.
  public static func previewInviteToken(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    guard let components = URLComponents(string: trimmed), components.scheme != nil else {
      return trimmed.contains(" ") ? nil : trimmed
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
