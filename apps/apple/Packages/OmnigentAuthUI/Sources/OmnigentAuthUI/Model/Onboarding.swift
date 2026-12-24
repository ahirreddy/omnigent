public import Foundation

/// Status of the local `omnigent` CLI and local server during onboarding.
public nonisolated struct LocalSetupState: Hashable, Sendable {
  /// Lookup state for the `omnigent` CLI.
  public enum CLI: Hashable, Sendable {
    /// Lookup has not finished.
    case checking
    /// CLI was found.
    case found
    /// CLI is unavailable, with explanation.
    case missing(String)
  }

  /// Lifecycle state of the local server process.
  public enum Server: Hashable, Sendable {
    /// Not running.
    case stopped
    /// Transitioning with a short status summary.
    case busy(String)
    /// Ready at `url`.
    case running(url: String)
    /// Startup failed or crashed with explanation.
    case failed(String)
  }

  /// Status of an in-app CLI installation attempt.
  public enum Install: Hashable, Sendable {
    /// Not installing.
    case idle
    /// Installer is running.
    case installing
    /// Installer failed with explanation.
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

  /// Creates a local setup state snapshot.
  public init(cli: CLI, server: Server, log: [String] = [], install: Install = .idle) {
    self.cli = cli
    self.server = server
    self.log = log
    self.install = install
  }

  /// Whether the local server is already running.
  public var isRunning: Bool {
    if case .running = server { return true }
    return false
  }

  /// Whether the CLI is missing and no server is already running.
  public var needsCLI: Bool {
    if case .missing = cli { return !isRunning }
    return false
  }
}

/// How the user chooses to join a remote server from the runner step.
public nonisolated enum RunnerChoice: Hashable, Sendable {
  /// Open the server without hosting agents on this Mac.
  case join
  /// Open the server and host agents once signed in.
  case host
  /// Install the CLI first, then open and host.
  case installFirst
}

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

  /// Creates local setup actions.
  public init(
    start: @escaping @MainActor () -> Void, recheckCLI: @escaping @MainActor () -> Void,
    hostAfterSignIn: @escaping @MainActor (String) -> Void,
    showLogs: (@MainActor () -> Void)? = nil, installCLI: (@MainActor () -> Void)? = nil
  ) {
    self.start = start
    self.recheckCLI = recheckCLI
    self.hostAfterSignIn = hostAfterSignIn
    self.showLogs = showLogs
    self.installCLI = installCLI
  }

  /// Documentation URL explaining how to install the CLI.
  public static let installGuideURL = URL(
    string: "https://omnigent.ai/quickstart/install#install-omnigent")

  /// No-op local setup actions for previews and snapshots.
  public static let inert = Self(start: {}, recheckCLI: {}, hostAfterSignIn: { _ in })
}

/// First-run onboarding step shown before connecting to a server.
public nonisolated enum OnboardingStep: Hashable, Sendable {
  /// First-run landing with local setup and team join options.
  case landing
  /// Local setup overview with Start/Open/Install action.
  case localIntro
  /// Local server startup progress and live log tail.
  case localProgress
  /// CLI installation instructions and recheck controls.
  case installCLI
  /// Server picker with managed servers, recents, and URL field.
  case servers
  /// Runner hosting choice before joining `serverUrl`.
  case runner(serverUrl: String)
  /// In-app CLI installation before joining `serverUrl`.
  case runnerInstall(serverUrl: String)

  /// Chooses the opening step from server history, banners, and local-setup availability.
  public static func initial(
    directory: ServerDirectory, banner: AuthBanner?, offersLocalSetup: Bool
  ) -> Self {
    if case .error = banner { return .servers }
    if !directory.recentServers.isEmpty { return .servers }
    if !offersLocalSetup && directory.managed.isEmpty { return .servers }
    return .landing
  }

  /// Whether joining `serverUrl` prompts where agents should run.
  public static func asksForRunner(
    joining serverUrl: String, directory: ServerDirectory, localSetup: LocalSetupState?
  ) -> Bool {
    guard localSetup != nil, directory.recentServers.isEmpty else { return false }
    return !LocalInstall.isLoopback(serverUrl)
  }
}

/// Probe outcome for a recent server entry.
public nonisolated enum ServerReachability: Hashable, Sendable {
  /// Answered as an Omnigent server with optional display name.
  case omnigent(name: String?)
  /// Answered over HTTP, but not as an Omnigent server.
  case reachable
  /// Did not answer.
  case unreachable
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
    let path = components.path
    return components.scheme == "http" && components.port == port && (path.isEmpty || path == "/")
  }
}

/// Active mode of the accounts authentication screen.
public nonisolated enum AccountForm: Hashable, Sendable {
  /// Sign in with an existing account.
  case signIn
  /// Create the server's first administrator.
  case createAdmin
  /// Register an invited account.
  case register
}

/// Account creation payload with redacted credentials.
public nonisolated struct AccountCreationRequest: Sendable {
  /// Whether creating the first admin or an invited user.
  public enum Kind: Hashable, Sendable {
    /// First administrator account.
    case firstAdmin
    /// Invited user account with invite token.
    case invited(token: String)
  }

  /// Kind of account to create.
  public var kind: Kind
  /// Username and password credentials.
  public var credentials: AccountCredentials

  /// Creates an account creation request.
  public init(kind: Kind, credentials: AccountCredentials) {
    self.kind = kind
    self.credentials = credentials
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
    if password.isEmpty || confirmation.isEmpty { return nil }
    if password.count < minimumPasswordLength {
      return "Password must be at least \(minimumPasswordLength) characters."
    }
    if password != confirmation { return "Passwords don\u{2019}t match." }
    return nil
  }

  static func request(
    username: String, password: String, confirmation: String,
    requiresInvite: Bool, invite: String?
  ) -> AccountCreationRequest? {
    guard
      canSubmit(
        username: username, password: password, confirmation: confirmation,
        requiresInvite: requiresInvite, invite: invite)
    else { return nil }
    let kind: AccountCreationRequest.Kind
    if requiresInvite {
      guard let invite else { return nil }
      kind = .invited(token: invite)
    } else {
      kind = .firstAdmin
    }
    return AccountCreationRequest(
      kind: kind,
      credentials: AccountCredentials(
        username: normalizedUsername(username), password: password))
  }

  /// Whether the account creation form satisfies all submission rules.
  public static func canSubmit(
    username: String, password: String, confirmation: String, requiresInvite: Bool,
    invite: String?
  ) -> Bool {
    if requiresInvite && invite == nil { return false }
    return !normalizedUsername(username).isEmpty && !password.isEmpty
      && password == confirmation && password.count >= minimumPasswordLength
  }
}

/// Rejection reason for an invalid server URL.
public nonisolated struct ServerURLRejection: Error, Hashable, Sendable {
  /// User-facing rejection explanation.
  public var message: String

  /// Guidance for a server that cannot be reached through Mac sharing.
  public static let unsupportedForMacSharing = Self(
    message: """
      Mac sharing needs an HTTPS server with a fully qualified DNS name, such as server.example.com. \
      For an IP address or local name, use the direct pairing code.
      """)

  /// Creates a URL rejection error.
  public init(message: String) {
    self.message = message
  }
}

/// Outcome of validating a typed server URL.
public nonisolated enum ServerURLCheck: Hashable, Sendable {
  /// Field is blank.
  case empty
  /// URL is valid and normalized.
  case valid(normalized: String)
  /// URL was rejected with a user-facing message.
  case invalid(message: String)

  /// Whether Connect is enabled for this check outcome.
  public var canConnect: Bool {
    if case .valid = self { return true }
    return false
  }

  fileprivate func hint(for raw: String, revealed: Bool) -> (text: String, isError: Bool)? {
    switch self {
    case .empty:
      return nil
    case .invalid(let message):
      return revealed ? (message, true) : nil
    case .valid(let normalized):
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      return normalized == trimmed ? nil : ("Connects to \(normalized)", false)
    }
  }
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
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .empty }
    switch normalize(trimmed) {
    case .success(let normalized): return .valid(normalized: normalized)
    case .failure(let rejection): return .invalid(message: rejection.message)
    }
  }

  /// Returns an error or rewrite hint to show below the URL field, if any.
  public func hint(for raw: String, revealed: Bool) -> (text: String, isError: Bool)? {
    check(raw).hint(for: raw, revealed: revealed)
  }

  /// Preview/test stand-in approximating release HTTPS/loopback URL rules.
  public static let preview = Self { raw in
    let loopback = ["localhost", "127.0.0.1", "[::1]"]
    let isLoopback = loopback.contains { raw.hasPrefix($0) || raw.hasPrefix("http://\($0)") }
    let withScheme =
      raw.contains("://") ? raw : (isLoopback ? "http://" : "https://") + raw
    guard let components = URLComponents(string: withScheme), let host = components.host,
      !host.isEmpty, !host.contains(" ")
    else {
      return .failure(ServerURLRejection(message: "Invalid URL: \(withScheme)"))
    }
    switch components.scheme {
    case "https":
      break
    case "http" where loopback.contains(host) || loopback.contains("[\(host)]"):
      break
    case "http":
      return .failure(ServerURLRejection(message: "This build requires https:// server URLs."))
    default:
      return .failure(
        ServerURLRejection(message: "Unsupported scheme '\(components.scheme ?? "")'. Use https."))
    }
    var display = withScheme
    while display.hasSuffix("/") { display.removeLast() }
    return .success(display)
  }
}

/// Presentational validation and focus-step helpers for the accounts sign-in form.
public nonisolated enum CredentialsInput {
  /// Returns `username` trimmed of surrounding whitespace and newlines.
  public static func trimmedUsername(_ username: String) -> String {
    username.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Whether Sign In is enabled (non-blank username, non-empty password, not already submitting).
  public static func canSubmit(username: String, password: String, isSubmitting: Bool) -> Bool {
    !isSubmitting && !trimmedUsername(username).isEmpty && !password.isEmpty
  }

  /// Focus or submit action taken when Return is pressed in a credentials field.
  public enum Step: Hashable, Sendable {
    /// Move focus to the password field.
    case focusPassword
    /// Move focus to the username field.
    case focusUsername
    /// Submit the form.
    case submit
    /// Do nothing.
    case none
  }

  /// Computes the next focus or submit step when Return is pressed.
  public static func returnStep(
    fromPassword: Bool, username: String, password: String, isSubmitting: Bool
  ) -> Step {
    if isSubmitting { return .none }
    if canSubmit(username: username, password: password, isSubmitting: false) { return .submit }
    let hasUsername = !trimmedUsername(username).isEmpty
    if !fromPassword { return hasUsername ? .focusPassword : .none }
    return hasUsername ? .none : .focusUsername
  }
}
