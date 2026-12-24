import Foundation
public import OmnigentCoreFFI

/// Everything the sign-in UI renders.
///
/// The store builds it from core events: ``phase`` from `ConnectionChanged`, ``server`` from
/// `discover_server`, ``directory`` from `SettingsStore` and `ManagedPreferences`, ``notice`` from
/// sign-out and cancel outcomes.
public nonisolated struct AuthViewState: Hashable, Sendable {
  /// Where the connection stands.
  public var phase: SignInPhase
  /// The discovered server, for its version and setup state. Ignored when its ``ServerIdentity/baseUrl``
  /// is not the phase's server.
  public var server: ServerIdentity?
  /// The servers the picker offers.
  public var directory: ServerDirectory
  /// The last server the user tried, kept on cancel and failure to prefill the picker.
  public var lastServerUrl: String?
  /// A one-off informational message, for example Rust `signed_out_message` ("You're signed
  /// out of host.") or "Sign-in was cancelled."
  public var notice: String?
  /// Which accounts form to show: signing in, or creating an account.
  public var accountForm: AccountForm
  /// This Mac's local setup; `nil` where the platform cannot run a local server.
  public var localSetup: LocalSetupState?
  /// An invite link that opened the app, prefilled in Create Account.
  public var inviteLink: String?

  /// Creates a state.
  /// - Parameters:
  ///   - phase: Where the connection stands.
  ///   - server: The discovered server.
  ///   - directory: The servers the picker offers.
  ///   - lastServerUrl: The last server the user tried.
  ///   - notice: A one-off informational message.
  ///   - accountForm: Which accounts form to show.
  ///   - localSetup: This Mac's local setup.
  ///   - inviteLink: An invite link to prefill.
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

  /// The screen to show.
  public var screen: AuthScreen { AuthScreen(state: self) }

  /// The URL to prefill in the picker: the phase's server, else the last one tried.
  public var prefillServerUrl: String {
    if case .failed(let serverUrl, _) = phase { return serverUrl }
    return lastServerUrl ?? ""
  }

  /// The identity for `baseUrl`, using the discovered details when they are for the same server.
  /// - Parameters:
  ///   - baseUrl: The phase's server.
  ///   - serverName: The phase's display name, which wins over the discovered one.
  ///   - mode: The phase's mode, which wins over the discovered one.
  /// - Returns: The identity.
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

/// A message shown above a sign-in form.
public nonisolated enum AuthBanner: Hashable, Sendable {
  /// Information, for example "You're signed out of host."
  case notice(String)
  /// A failure, with Retry when it is retryable.
  case error(SignInError)
}

/// Why the user is asked to sign in again.
public nonisolated struct ReauthCause: Hashable, Sendable {
  /// The classification: ``SignInFailure/expired``, ``SignInFailure/endedByServer`` or
  /// ``SignInFailure/signInRequired``.
  public var failure: SignInFailure
  /// The core's message, which names the server and the cause (Rust
  /// `reauthentication_message`). Empty when the core sent none.
  public var message: String

  /// Creates a cause.
  /// - Parameters:
  ///   - failure: The classification.
  ///   - message: The core's message.
  public init(failure: SignInFailure, message: String) {
    self.failure = failure
    self.message = message
  }

  /// One line naming the cause.
  public var headline: String {
    switch failure {
    case .expired: "Your sign-in expired."
    case .endedByServer: "The server ended your session."
    case .signInRequired: "You need to sign in to continue."
    case .refused, .transport, .failed: "Your sign-in no longer works."
    }
  }

  /// What the prompt says: the core's message, which names the server and the cause, or
  /// ``headline`` when the core sent none.
  public var explanation: String {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? headline : ServerText.escaped(trimmed)
  }

  /// The SF Symbol for the cause.
  public var systemImage: String {
    switch failure {
    case .expired: "clock.badge.exclamationmark"
    case .endedByServer: "person.crop.circle.badge.xmark"
    case .signInRequired, .refused, .transport, .failed: "person.crop.circle.badge.questionmark"
    }
  }
}

/// The screen for an ``AuthViewState``: the state-to-view mapping, kept pure so it is tested
/// without rendering.
public nonisolated enum AuthScreen: Hashable, Sendable {
  /// The server picker, with a notice or the last connection failure.
  case serverPicker(banner: AuthBanner?)
  /// Reading the server's manifest.
  case discovering(serverUrl: String)
  /// The accounts form; `isSubmitting` while the password sign-in runs.
  case password(server: ServerIdentity, banner: AuthBanner?, isSubmitting: Bool)
  /// Creating an account: the first administrator (`form` ``AccountForm/createAdmin``) or an
  /// invited user (``AccountForm/register``); `isSubmitting` while it is created.
  case createAccount(
    server: ServerIdentity, form: AccountForm, banner: AuthBanner?, isSubmitting: Bool)
  /// A browser sign-in to start, with any other options to offer.
  case browserSignIn(
    server: ServerIdentity, option: SignInOption, alternatives: [SignInOption], banner: AuthBanner?)
  /// "Sign in again?" naming why the saved sign-in stopped working.
  case reauthenticate(server: ServerIdentity, cause: ReauthCause, option: SignInOption)
  /// Databricks workspace OAuth; `isSigningIn` while the browser is open.
  case workspaceSignIn(
    server: ServerIdentity, workspaceHost: String, banner: AuthBanner?, isSigningIn: Bool)
  /// "Signing in..." with Cancel, while a browser sign-in runs.
  case signingIn(server: ServerIdentity, option: SignInOption?)
  /// A browser-ticket sign-in waiting for approval.
  case awaitingBrowserApproval(server: ServerIdentity, approval: BrowserApproval)
  /// Confirming identity with the credential.
  case connecting(server: ServerIdentity)
  /// The server signs in a way this app cannot; offers the web app instead.
  case unsupported(server: ServerIdentity, mode: SignInMode)
  /// Connected.
  case signedIn(account: SignedInAccount)

  /// Maps `state` onto a screen.
  /// - Parameter state: The view state.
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
      if mode == .localSingleUser {
        // A loopback server that still wants a sign-in is a connection problem, not a mode.
        return .serverPicker(banner: banner)
      }
      return .unsupported(server: server, mode: mode)
    }
    switch primary {
    case .password:
      if form != .signIn {
        return .createAccount(server: server, form: form, banner: banner, isSubmitting: false)
      }
      return .password(server: server, banner: banner, isSubmitting: false)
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

  /// A password sign-in keeps its form on screen; a browser sign-in shows "Signing in...".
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

  /// A saved browser sign-in that stopped working asks "Sign in again?"; a refusal, a network
  /// failure or anything else shows on the sign-in screen instead.
  private static func reauthCause(_ reason: SignInError?) -> ReauthCause? {
    guard let reason, let failure = reason.failure, failure.asksToSignInAgain else { return nil }
    return ReauthCause(failure: failure, message: reason.message)
  }

  /// The server the screen is about, when it is about one.
  public var server: ServerIdentity? {
    switch self {
    case .serverPicker, .discovering: nil
    case .password(let server, _, _), .createAccount(let server, _, _, _),
      .browserSignIn(let server, _, _, _),
      .reauthenticate(let server, _, _), .workspaceSignIn(let server, _, _, _),
      .signingIn(let server, _), .awaitingBrowserApproval(let server, _),
      .connecting(let server), .unsupported(let server, _):
      server
    case .signedIn(let account): account.server
    }
  }

  /// Whether Cancel stops work in flight (rather than leaving a form).
  public var isBusy: Bool {
    switch self {
    case .discovering, .signingIn, .awaitingBrowserApproval, .connecting: true
    case .password(_, _, let isSubmitting), .createAccount(_, _, _, let isSubmitting):
      isSubmitting
    case .workspaceSignIn(_, _, _, let isSigningIn): isSigningIn
    case .serverPicker, .browserSignIn, .reauthenticate, .unsupported, .signedIn: false
    }
  }
}

/// A username and password to submit. The password is never printed: `description`,
/// `debugDescription` and reflection redact it.
public nonisolated struct AccountCredentials: Sendable, CustomStringConvertible,
  CustomDebugStringConvertible, CustomReflectable
{
  /// The username, trimmed.
  public let username: String
  /// The password, exactly as typed.
  public let password: String

  /// Creates credentials.
  /// - Parameters:
  ///   - username: The username; surrounding whitespace is removed.
  ///   - password: The password, kept exactly.
  public init(username: String, password: String) {
    self.username = CredentialsInput.trimmedUsername(username)
    self.password = password
  }

  /// The username, with the password redacted.
  public var description: String {
    "AccountCredentials(username: \(username), password: <redacted>)"
  }

  /// The username, with the password redacted.
  public var debugDescription: String { description }

  /// The username only.
  public var customMirror: Mirror {
    Mirror(self, children: ["username": username, "password": "<redacted>"])
  }
}

/// What the sign-in UI asks the store to do. Every action is fire-and-forget: the store runs the
/// work and reports its progress and failures through ``AuthViewState/phase``.
public struct AuthActions {
  /// Connect to a server, as typed. The store normalizes it, discovers the server and connects.
  public var connect: @MainActor (String) -> Void
  /// Sign in with a username and password (accounts mode).
  public var submitCredentials: @MainActor (AccountCredentials) -> Void
  /// Start a browser sign-in with the given option.
  public var startBrowserSignIn: @MainActor (SignInOption) -> Void
  /// Stop the work in flight, or leave a sign-in form for the server picker, keeping the URL.
  public var cancel: @MainActor () -> Void
  /// Sign out of the connected account.
  public var signOut: @MainActor () -> Void
  /// Connect again to the last server.
  public var retry: @MainActor () -> Void
  /// Remove a server from the recents (organization servers cannot be forgotten).
  public var forgetServer: @MainActor (String) -> Void
  /// Create an account (the first administrator, or an invited user) and sign in with it.
  public var createAccount: @MainActor (AccountCreationRequest) -> Void
  /// Switch the accounts screen between signing in and creating an account.
  public var showAccountForm: @MainActor (AccountForm) -> Void
  /// Read the invite token from a pasted invite link or token, with the core's rules.
  public var inviteToken: @MainActor (String) -> String?
  /// Check whether a server answers, for the server list.
  public var checkServer: @MainActor (String) async -> ServerReachability
  /// Set up Omnigent on this Mac; `nil` where the platform cannot run a local server.
  public var localSetup: LocalSetupActions?

  /// Creates actions.
  /// - Parameters:
  ///   - connect: Connect to a server, as typed.
  ///   - submitCredentials: Sign in with a username and password.
  ///   - startBrowserSignIn: Start a browser sign-in.
  ///   - cancel: Stop the work in flight or leave the form.
  ///   - signOut: Sign out of the connected account.
  ///   - retry: Connect again to the last server.
  ///   - forgetServer: Remove a server from the recents.
  ///   - createAccount: Create an account and sign in with it.
  ///   - showAccountForm: Switch between signing in and creating an account.
  ///   - inviteToken: Read the invite token from a pasted link.
  ///   - checkServer: Check whether a server answers.
  ///   - localSetup: Set up Omnigent on this Mac.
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

  /// A stand-in for previews and tests only: the `invite` query item of a link, or the text.
  /// The app passes the core's `invite_token_from_link`.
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

  /// Actions that do nothing, for previews and snapshots only.
  public static let inert = Self(
    connect: { _ in }, submitCredentials: { _ in }, startBrowserSignIn: { _ in }, cancel: {},
    signOut: {}, retry: {}, forgetServer: { _ in }, localSetup: .inert)
}
