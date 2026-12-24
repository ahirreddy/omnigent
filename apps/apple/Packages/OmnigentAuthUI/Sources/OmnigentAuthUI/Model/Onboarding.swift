public import Foundation

/// Where "Get started locally" stands on this Mac: the `omnigent` CLI and the local server.
///
/// The app builds it from its local server manager; platforms without one leave
/// ``AuthViewState/localSetup`` `nil`, and the flow offers only servers to join.
public nonisolated struct LocalSetupState: Hashable, Sendable {
  /// The `omnigent` CLI lookup.
  public enum CLI: Hashable, Sendable {
    /// Not looked for yet, or looking.
    case checking
    /// Found.
    case found
    /// Not found, with why.
    case missing(String)
  }

  /// The local server.
  public enum Server: Hashable, Sendable {
    /// Not running.
    case stopped
    /// Starting, restarting or stopping, with a short description.
    case busy(String)
    /// Ready at `url`.
    case running(url: String)
    /// Starting failed or it crashed, with why.
    case failed(String)
  }

  /// Installing the CLI from the app.
  public enum Install: Hashable, Sendable {
    /// Not installing.
    case idle
    /// The installer is running.
    case installing
    /// The installer failed, with why.
    case failed(String)
  }

  /// The CLI lookup.
  public var cli: CLI
  /// The local server.
  public var server: Server
  /// The server's most recent output lines, oldest first.
  public var log: [String]
  /// Installing the CLI.
  public var install: Install

  /// Creates a state.
  /// - Parameters:
  ///   - cli: The CLI lookup.
  ///   - server: The local server.
  ///   - log: Recent output lines.
  ///   - install: Installing the CLI.
  public init(cli: CLI, server: Server, log: [String] = [], install: Install = .idle) {
    self.cli = cli
    self.server = server
    self.log = log
    self.install = install
  }

  /// Whether the server already runs, so the action opens it rather than starting it.
  public var isRunning: Bool {
    if case .running = server { return true }
    return false
  }

  /// Whether the CLI is missing, so the action explains how to install it.
  public var needsCLI: Bool {
    if case .missing = cli { return !isRunning }
    return false
  }
}

/// How the user joins a server from the runner step.
public nonisolated enum RunnerChoice: Hashable, Sendable {
  /// Open the server; this Mac runs no agents.
  case join
  /// Open the server, and host for it once signed in.
  case host
  /// Install the CLI, then open the server and host for it.
  case installFirst
}

/// What the local setup screens ask the app to do.
public struct LocalSetupActions {
  /// Start the local server (or reuse a running one), then connect this window to it.
  public var start: @MainActor () -> Void
  /// Look for the CLI again, after the user installed it.
  public var recheckCLI: @MainActor () -> Void
  /// Once signed in to the server, connect this Mac to it as a host.
  public var hostAfterSignIn: @MainActor (String) -> Void
  /// Show the local server's full log, when the app has a window for it.
  public var showLogs: (@MainActor () -> Void)?
  /// Install the CLI from the app, where it can.
  public var installCLI: (@MainActor () -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - start: Start or reuse the local server, then connect to it.
  ///   - recheckCLI: Look for the CLI again.
  ///   - hostAfterSignIn: Host for a server once signed in to it.
  ///   - showLogs: Show the server's full log.
  ///   - installCLI: Install the CLI.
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

  /// Where to read how to install the CLI.
  public static let installGuideURL = URL(
    string: "https://omnigent.ai/quickstart/install#install-omnigent")

  /// Actions that do nothing, for previews and snapshots only.
  public static let inert = Self(start: {}, recheckCLI: {}, hostAfterSignIn: { _ in })
}

/// A step of the first-run flow shown while no server is chosen.
public nonisolated enum OnboardingStep: Hashable, Sendable {
  /// "Meet Omnigent": get started locally, or join your team.
  case landing
  /// What the local setup gives you, with Start (or Open) Omnigent.
  case localIntro
  /// Starting the local server, with its output.
  case localProgress
  /// How to install the CLI, with Check Again.
  case installCLI
  /// The server list: organization servers, recents and a URL field.
  case servers
  /// "Where do you work today?" before joining `serverUrl`.
  case runner(serverUrl: String)
  /// Installing the CLI before joining `serverUrl` and hosting for it ("Install CLI first").
  case runnerInstall(serverUrl: String)

  /// Where the flow opens. A failed connect, a returning user and a platform with nothing to
  /// set up locally open the server list; a new user sees the landing.
  /// - Parameters:
  ///   - directory: The servers on offer.
  ///   - banner: The picker's banner.
  ///   - offersLocalSetup: Whether this platform can run a local server.
  /// - Returns: The first step.
  public static func initial(
    directory: ServerDirectory, banner: AuthBanner?, offersLocalSetup: Bool
  ) -> Self {
    if case .error = banner { return .servers }
    if !directory.recentServers.isEmpty { return .servers }
    if !offersLocalSetup && directory.managed.isEmpty { return .servers }
    return .landing
  }

  /// Whether joining `serverUrl` first asks where agents run: a new user joining a remote
  /// server from a Mac that can host.
  /// - Parameters:
  ///   - serverUrl: The server to join.
  ///   - directory: The servers on offer.
  ///   - localSetup: This Mac's local setup, when it has one.
  /// - Returns: Whether to show ``runner(serverUrl:)``.
  public static func asksForRunner(
    joining serverUrl: String, directory: ServerDirectory, localSetup: LocalSetupState?
  ) -> Bool {
    guard localSetup != nil, directory.recentServers.isEmpty else { return false }
    return !LocalInstall.isLoopback(serverUrl)
  }
}

/// Whether a recent server answers, for the server list.
public nonisolated enum ServerReachability: Hashable, Sendable {
  /// An Omnigent server, with the name it gives itself.
  case omnigent(name: String?)
  /// Something answers, but not as an Omnigent server.
  case reachable
  /// Nothing answers.
  case unreachable
}

/// Loopback servers and the CLI's local install.
public nonisolated enum LocalInstall {
  /// The CLI's local server port (`omnigent/host/local_server.py`).
  public static let port = 6767

  /// Whether `url` is on this machine.
  /// - Parameter url: A server URL.
  /// - Returns: Whether its host is loopback.
  public static func isLoopback(_ url: String) -> Bool {
    guard let host = URLComponents(string: url)?.host?.lowercased() else { return false }
    return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
  }

  /// Whether `url` is the CLI's local install: a plain-HTTP loopback root on its port, which
  /// Start Omnigent boots. Any other loopback URL is an exact destination.
  /// - Parameter url: A server URL.
  /// - Returns: Whether it is the local install.
  public static func isLocalInstall(_ url: String) -> Bool {
    guard isLoopback(url), let components = URLComponents(string: url) else { return false }
    let path = components.path
    return components.scheme == "http" && components.port == port && (path.isEmpty || path == "/")
  }
}

/// Which account form the accounts screen shows.
public nonisolated enum AccountForm: Hashable, Sendable {
  /// Sign in with an existing account.
  case signIn
  /// Create the server's first administrator.
  case createAdmin
  /// Create an account with an invite.
  case register
}

/// An account to create, with its credentials. Like ``AccountCredentials``, the password is
/// never printed.
public nonisolated struct AccountCreationRequest: Sendable {
  /// The server's first administrator, or an invited user with the invite token.
  public enum Kind: Hashable, Sendable {
    /// The first administrator.
    case firstAdmin
    /// An invited user.
    case invited(token: String)
  }

  /// What to create.
  public var kind: Kind
  /// The username and password.
  public var credentials: AccountCredentials

  /// Creates a request.
  /// - Parameters:
  ///   - kind: What to create.
  ///   - credentials: The username and password.
  public init(kind: Kind, credentials: AccountCredentials) {
    self.kind = kind
    self.credentials = credentials
  }
}

/// Checks for the account creation form, as the web's Setup and Register pages check.
public nonisolated enum AccountFormInput {
  /// The server's minimum password length.
  public static let minimumPasswordLength = 8

  /// Usernames are lowercase on the server; the form lowercases as the user types.
  /// - Parameter username: The field's text.
  /// - Returns: The username to send.
  public static func normalizedUsername(_ username: String) -> String {
    CredentialsInput.trimmedUsername(username).lowercased()
  }

  /// Why the form cannot be submitted yet, or `nil` when it can. Blank fields return `nil`
  /// with ``canSubmit(username:password:confirmation:requiresInvite:invite:)`` false, so nothing is flagged
  /// before the user types.
  /// - Parameters:
  ///   - password: The password.
  ///   - confirmation: The repeated password.
  /// - Returns: The problem to show.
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

  /// Whether Create Account is enabled.
  /// - Parameters:
  ///   - username: The username.
  ///   - password: The password.
  ///   - confirmation: The repeated password.
  ///   - requiresInvite: Whether this is an invited account.
  ///   - invite: The invite token read from the invite field.
  /// - Returns: Whether the form can be submitted.
  public static func canSubmit(
    username: String, password: String, confirmation: String, requiresInvite: Bool,
    invite: String?
  ) -> Bool {
    if requiresInvite && invite == nil { return false }
    return !normalizedUsername(username).isEmpty && !password.isEmpty
      && password == confirmation && password.count >= minimumPasswordLength
  }
}

/// Why a server URL was rejected, in the core's words.
public nonisolated struct ServerURLRejection: Error, Hashable, Sendable {
  /// For display, for example "This build requires https:// server URLs."
  public var message: String

  /// Guidance for a server that cannot be reached through Mac sharing.
  public static let unsupportedForMacSharing = Self(
    message: """
      Mac sharing needs an HTTPS server with a fully qualified DNS name, such as server.example.com. \
      For an IP address or local name, use the direct pairing code.
      """)

  /// Creates a rejection.
  /// - Parameter message: For display.
  public init(message: String) {
    self.message = message
  }
}

/// The outcome of checking a typed server URL.
public nonisolated enum ServerURLCheck: Hashable, Sendable {
  /// Nothing typed yet; Connect is disabled and no message shows.
  case empty
  /// Accepted; `normalized` is what connecting will use.
  case valid(normalized: String)
  /// Rejected, with the reason to show under the field.
  case invalid(message: String)

  /// Whether Connect is enabled.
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

/// Checks typed server URLs with the core's normalizer.
///
/// The rules (schemes, the release https policy, loopback, the Databricks `?o=` selector) live in
/// Rust. The app builds this from `omnigent-ffi` `normalize_server_url(server_url, policy)`; the
/// package only trims, handles the empty field and decides when to show the result.
public nonisolated struct ServerURLValidator: Sendable {
  /// The core's normalizer: the canonical URL, or why it is rejected.
  public var normalize: @Sendable (String) -> Result<String, ServerURLRejection>

  /// Creates a validator.
  /// - Parameter normalize: The core's normalizer.
  public init(normalize: @escaping @Sendable (String) -> Result<String, ServerURLRejection>) {
    self.normalize = normalize
  }

  /// Checks `raw`.
  /// - Parameter raw: The field's text.
  /// - Returns: The outcome.
  public func check(_ raw: String) -> ServerURLCheck {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .empty }
    switch normalize(trimmed) {
    case .success(let normalized): return .valid(normalized: normalized)
    case .failure(let rejection): return .invalid(message: rejection.message)
    }
  }

  /// The hint under the field: the rejection, or where a valid entry will connect when that
  /// differs from what was typed. `nil` hides the hint, which it does until the user submits or
  /// leaves a non-empty field, so a half-typed URL is not flagged.
  /// - Parameters:
  ///   - raw: The field's text.
  ///   - revealed: Whether the user has submitted or left the field.
  /// - Returns: The hint and whether it is an error.
  public func hint(for raw: String, revealed: Bool) -> (text: String, isError: Bool)? {
    check(raw).hint(for: raw, revealed: revealed)
  }

  /// A stand-in for previews, snapshots and tests only. It approximates the release policy
  /// (https, or http to loopback; a schemeless entry gets https) and is not the app's rule.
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

/// Presentational checks for the accounts form.
public nonisolated enum CredentialsInput {
  /// `username` without surrounding whitespace.
  /// - Parameter username: The field's text.
  /// - Returns: The trimmed username.
  public static func trimmedUsername(_ username: String) -> String {
    username.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Whether Sign In is enabled: a non-blank username, a non-empty password, and no sign-in
  /// already running. The password is not trimmed; spaces may be part of it.
  /// - Parameters:
  ///   - username: The username field.
  ///   - password: The password field.
  ///   - isSubmitting: Whether a sign-in is running.
  /// - Returns: Whether the form can be submitted.
  public static func canSubmit(username: String, password: String, isSubmitting: Bool) -> Bool {
    !isSubmitting && !trimmedUsername(username).isEmpty && !password.isEmpty
  }

  /// Where Return in a field goes next.
  public enum Step: Hashable, Sendable {
    /// Move focus to the password field.
    case focusPassword
    /// Move focus to the username field, which is still blank.
    case focusUsername
    /// Submit the form.
    case submit
    /// Stay: a sign-in is already running.
    case none
  }

  /// What Return does: submit once both fields are filled; otherwise a filled username moves to
  /// the password, and the password field returns to a blank username.
  /// - Parameters:
  ///   - fromPassword: Whether Return was pressed in the password field.
  ///   - username: The username field.
  ///   - password: The password field.
  ///   - isSubmitting: Whether a sign-in is running.
  /// - Returns: The next step.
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
