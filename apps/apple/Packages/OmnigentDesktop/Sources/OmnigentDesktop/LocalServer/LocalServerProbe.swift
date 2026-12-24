public import Foundation
import OmnigentPlatform

/// What `/.well-known/omnigent.json` advertised, or nothing for servers older than the route.
nonisolated public struct LocalServerManifest: Equatable, Sendable {
  /// The envelope version. Clients gate on `>=`.
  public var manifestVersion: Int
  /// The installed omnigent version, for display.
  public var serverVersion: String?
  /// The operator's display name, for display only.
  public var serverName: String?
  /// How the server signs users in (`none`, `accounts`, `oidc`, ...).
  public var authMode: String?

  /// Creates a manifest summary.
  /// - Parameters:
  ///   - manifestVersion: Envelope version.
  ///   - serverVersion: Server version.
  ///   - serverName: Display name.
  ///   - authMode: Sign-in mode.
  public init(
    manifestVersion: Int, serverVersion: String? = nil, serverName: String? = nil,
    authMode: String? = nil
  ) {
    self.manifestVersion = manifestVersion
    self.serverVersion = serverVersion
    self.serverName = serverName
    self.authMode = authMode
  }

  /// Decodes a manifest body, ignoring unknown fields.
  /// - Parameter data: The JSON body.
  /// - Returns: The summary.
  /// - Throws: A description of what is wrong.
  public static func decode(_ data: Data) throws(ProbeProblem) -> Self {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw ProbeProblem("the manifest is not JSON: \(error.localizedDescription)")
    }
    guard let fields = object as? [String: Any] else {
      throw ProbeProblem("the manifest is not a JSON object")
    }
    guard let version = fields["manifest_version"] as? Int, version >= 1 else {
      throw ProbeProblem("the manifest has no positive integer manifest_version")
    }
    let auth = fields["auth"] as? [String: Any]
    return Self(
      manifestVersion: version, serverVersion: fields["server_version"] as? String,
      serverName: fields["server_name"] as? String, authMode: auth?["mode"] as? String)
  }
}

/// A reason a probe did not succeed.
nonisolated public struct ProbeProblem: Error, Equatable, Sendable {
  /// The description.
  public var description: String

  /// Creates a problem.
  /// - Parameter description: The description.
  public init(_ description: String) {
    self.description = description
  }
}

/// The outcome of probing a loopback URL.
nonisolated public enum LocalServerProbeResult: Equatable, Sendable {
  /// `/health` answered `{"status":"ok"}` and the manifest was valid or absent (404).
  case ready(LocalServerManifest?)
  /// Nothing useful answered yet (connection refused, timeout, 5xx). Keep waiting.
  case notReady(String)
  /// Something answered that is not an Omnigent server. Do not use it.
  case rejected(String)
}

/// Probes a candidate server's `/health` and manifest.
nonisolated public protocol LocalServerProbing: Sendable {
  /// Probes `baseURL`.
  /// - Parameter baseURL: For example `http://127.0.0.1:6767`.
  /// - Returns: The outcome.
  func probe(_ baseURL: URL) async -> LocalServerProbeResult

  /// Whether the CLI's `bearer` is signed in to `serverURL`, before hosting for it.
  /// - Parameters:
  ///   - serverURL: The remote server.
  ///   - bearer: The CLI's stored token for it, if any.
  /// - Returns: The answer.
  func signInProbe(_ serverURL: URL, bearer: String?) async -> CLISignInProbe
}

/// Probes with an ephemeral `URLSession` that ignores system proxies and refuses redirects, so
/// a loopback probe can never be answered by anything but the local listener.
nonisolated public struct URLSessionLocalServerProbe: LocalServerProbing {
  private let session: URLSession

  /// Creates a probe.
  /// - Parameter timeout: Per-request timeout.
  public init(timeout: Duration = .seconds(2)) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.connectionProxyDictionary = [:]
    configuration.timeoutIntervalForRequest = Double(timeout.components.seconds)
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpCookieStorage = nil
    session = URLSession(configuration: configuration)
  }

  /// Probes `/health`, then `/.well-known/omnigent.json`.
  /// - Parameter baseURL: The server.
  /// - Returns: The outcome.
  public func probe(_ baseURL: URL) async -> LocalServerProbeResult {
    let health: (Data, Int)
    do {
      health = try await get(baseURL.appending(path: "health"))
    } catch {
      return .notReady(error.description)
    }
    guard health.1 == 200 else {
      return health.1 >= 500
        ? .notReady("/health returned HTTP \(health.1)")
        : .rejected("/health returned HTTP \(health.1)")
    }
    if let problem = Self.healthProblem(health.0) { return .rejected(problem) }
    let manifest: (Data, Int)
    do {
      manifest = try await get(baseURL.appending(path: ".well-known/omnigent.json"))
    } catch {
      return .notReady(error.description)
    }
    switch manifest.1 {
    case 200:
      do {
        return .ready(try LocalServerManifest.decode(manifest.0))
      } catch {
        return .rejected(error.description)
      }
    // Servers older than the manifest route are the pre-manifest baseline, not an error.
    case 404: return .ready(nil)
    case 500...: return .notReady("the manifest returned HTTP \(manifest.1)")
    default: return .rejected("the manifest returned HTTP \(manifest.1)")
    }
  }

  /// Why a 200 `/health` body is not Omnigent's `{"status": "ok"}`, or `nil` when it is.
  static func healthProblem(_ body: Data) -> String? {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: body)
    } catch {
      return "/health did not return JSON: \(error.localizedDescription)"
    }
    guard (object as? [String: Any])?["status"] as? String == "ok" else {
      return "/health did not answer {\"status\": \"ok\"}"
    }
    return nil
  }

  /// The status `request` answers with, redirects unfollowed.
  func statusCode(for request: URLRequest) async throws -> Int {
    let (_, response) = try await session.data(for: request, delegate: RefuseRedirects())
    guard let http = response as? HTTPURLResponse else {
      throw ProbeProblem("\(request.url?.path() ?? "") did not return an HTTP response")
    }
    return http.statusCode
  }

  private func get(_ url: URL) async throws(ProbeProblem) -> (Data, Int) {
    do {
      let (data, response) = try await session.data(
        for: URLRequest(url: url), delegate: RefuseRedirects())
      guard let http = response as? HTTPURLResponse else {
        throw ProbeProblem("\(url.path()) did not return an HTTP response")
      }
      return (data, http.statusCode)
    } catch let problem as ProbeProblem {
      throw problem
    } catch {
      throw ProbeProblem("\(url.path()): \(error.localizedDescription)")
    }
  }
}

/// Leaves 3xx responses unfollowed, so they surface as non-200 statuses.
nonisolated private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    // The completion-handler form: the async form crashes Swift 6.4's ObjC thunk emission.
    completionHandler(nil)
  }
}

/// How to invoke the `omnigent` CLI: an executable plus any fixed leading arguments, so both
/// `/Users/me/.local/bin/omnigent` and `uv run --project <repo> omnigent` work.
nonisolated public struct LocalCLICommand: Equatable, Sendable {
  /// Where the command was found.
  public enum Source: Equatable, Sendable {
    /// The path set in Settings.
    case configured
    /// A directory on the user's login-shell `PATH`.
    case loginShellPath
    /// A well-known install directory (`uv tool`, pipx, Homebrew, Cargo).
    case knownLocation
    /// The `.venv` of the source checkout a development build came from.
    case developmentCheckout
    /// Constructed by the caller, for example `uv run` in tests.
    case explicit
  }

  /// The executable.
  public var executable: URL
  /// Arguments placed before the subcommand.
  public var prefixArguments: [String]
  /// Where it came from.
  public var source: Source

  /// Creates a command.
  /// - Parameters:
  ///   - executable: The executable.
  ///   - prefixArguments: Arguments placed before the subcommand.
  ///   - source: Where it came from.
  public init(executable: URL, prefixArguments: [String] = [], source: Source) {
    self.executable = executable
    self.prefixArguments = prefixArguments
    self.source = source
  }

  /// The full argument list for a subcommand.
  /// - Parameter subcommand: For example `["server", "--no-open"]`.
  /// - Returns: `prefixArguments + subcommand`.
  public func arguments(_ subcommand: [String]) -> [String] {
    prefixArguments + subcommand
  }

  /// The command as typed in a terminal, for Settings.
  public var displayString: String {
    ([executable.path] + prefixArguments).joined(separator: " ")
  }
}

/// A discovered CLI and the `PATH` its children should get.
nonisolated public struct LocalCLIResolution: Equatable, Sendable {
  /// The command.
  public var command: LocalCLICommand
  /// The user's login-shell `PATH`, or `nil` when it could not be read.
  public var loginShellPath: String?
  /// Problems that did not stop discovery, such as an unreadable shell profile.
  public var warnings: [String]

  /// Creates a resolution.
  /// - Parameters:
  ///   - command: The command.
  ///   - loginShellPath: The login-shell `PATH`.
  ///   - warnings: Non-fatal problems.
  public init(command: LocalCLICommand, loginShellPath: String?, warnings: [String] = []) {
    self.command = command
    self.loginShellPath = loginShellPath
    self.warnings = warnings
  }
}

/// Finds the `omnigent` CLI the way a terminal would, for a GUI app that inherits launchd's
/// minimal `PATH`.
///
/// Order: the path set in Settings (an invalid one is an error, never silently replaced), then
/// each directory on the user's login-shell `PATH`, then well-known install directories, then the
/// development checkout's `.venv`. Each directory is tried for `omnigent`, then its `omni` alias.
nonisolated public struct LocalCLIDiscovery: Sendable {
  /// What `discover()` reads from the system, injected for tests.
  public struct System: Sendable {
    /// The user's home directory.
    public var homeDirectory: URL
    /// Whether a path is an executable regular file.
    public var isExecutableFile: @Sendable (String) -> Bool
    /// The login shell's `PATH`.
    public var loginShellPath: @Sendable () async throws(LocalServerError) -> String

    /// Creates a system description.
    /// - Parameters:
    ///   - homeDirectory: Home.
    ///   - isExecutableFile: Executable check.
    ///   - loginShellPath: Reads the login shell's `PATH`.
    public init(
      homeDirectory: URL, isExecutableFile: @escaping @Sendable (String) -> Bool,
      loginShellPath: @escaping @Sendable () async throws(LocalServerError) -> String
    ) {
      self.homeDirectory = homeDirectory
      self.isExecutableFile = isExecutableFile
      self.loginShellPath = loginShellPath
    }

    /// The real file system and `$SHELL -l -i`.
    /// - Parameters:
    ///   - runner: Runs the shell.
    ///   - clock: Times it out.
    /// - Returns: The live system.
    public static func live(
      runner: any LocalProcessRunning = PosixSpawnProcessRunner(),
      clock: any LocalServerClock = SystemLocalServerClock()
    ) -> Self {
      Self(
        homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
        isExecutableFile: { path in
          var isDirectory: ObjCBool = false
          return unsafe FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
        },
        loginShellPath: { () throws(LocalServerError) in
          try await LoginShell.path(runner: runner, clock: clock)
        })
    }
  }

  /// The names the CLI installs, canonical first.
  public static let executableNames = ["omnigent", "omni"]

  /// Shown when nothing is found.
  public static let installGuidance =
    "Install it with `uv tool install omnigent` (or `brew install omnigent-ai/tap/omnigent`), "
    + "then choose Refresh, or set its path in Settings > Local Server."

  /// The path set in Settings, if any.
  public var configuredPath: String?
  /// The source checkout of a development build, whose `.venv/bin` is tried last.
  public var developmentCheckout: URL?
  /// The system.
  public var system: System

  /// Creates a discovery.
  /// - Parameters:
  ///   - configuredPath: The path set in Settings.
  ///   - developmentCheckout: A development build's source checkout.
  ///   - system: The system.
  public init(configuredPath: String?, developmentCheckout: URL?, system: System) {
    self.configuredPath = configuredPath
    self.developmentCheckout = developmentCheckout
    self.system = system
  }

  /// Well-known install directories: `uv tool` and pipx (`~/.local/bin`), Homebrew, then Cargo.
  public var knownDirectories: [String] {
    let home = system.homeDirectory.path
    return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.cargo/bin"]
  }

  /// Finds the CLI.
  /// - Returns: The command, the login-shell `PATH` and any warnings.
  /// - Throws: `.configuredCLIInvalid` or `.cliNotFound`.
  public func discover() async throws(LocalServerError) -> LocalCLIResolution {
    var warnings: [String] = []
    var loginPath: String?
    do {
      loginPath = try await system.loginShellPath()
    } catch {
      warnings.append("Could not read your login shell's PATH: \(error.message)")
    }
    if let configuredPath, !configuredPath.isEmpty {
      guard system.isExecutableFile(configuredPath) else {
        throw .configuredCLIInvalid(path: configuredPath)
      }
      return LocalCLIResolution(
        command: LocalCLICommand(executable: URL(filePath: configuredPath), source: .configured),
        loginShellPath: loginPath, warnings: warnings)
    }
    var searched: [String] = []
    let shellDirectories = (loginPath ?? "").split(separator: ":").map(String.init)
    let groups: [(LocalCLICommand.Source, [String])] = [
      (.loginShellPath, shellDirectories),
      (.knownLocation, knownDirectories.filter { !shellDirectories.contains($0) }),
      (
        .developmentCheckout,
        developmentCheckout.map { [$0.appending(path: ".venv/bin").path] } ?? []
      ),
    ]
    for (source, directories) in groups {
      for directory in directories where !directory.isEmpty {
        for name in Self.executableNames {
          let candidate = URL(filePath: directory, directoryHint: .isDirectory)
            .appending(path: name).path
          searched.append(candidate)
          if system.isExecutableFile(candidate) {
            return LocalCLIResolution(
              command: LocalCLICommand(executable: URL(filePath: candidate), source: source),
              loginShellPath: loginPath, warnings: warnings)
          }
        }
      }
    }
    throw .cliNotFound(searched: searched)
  }
}

/// Reads the user's login-shell `PATH` by running `$SHELL -l -i -c`, as a terminal would.
nonisolated enum LoginShell {
  static let marker = "__OMNIGENT_LOGIN_PATH__"

  static func path(runner: any LocalProcessRunning, clock: any LocalServerClock)
    async throws(LocalServerError) -> String
  {
    let environment = ProcessInfo.processInfo.environment
    let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    let home = FileManager.default.homeDirectoryForCurrentUser
    var childEnvironment = [
      "HOME": home.path, "SHELL": shell, "TERM": "dumb",
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    ]
    for key in ["USER", "LOGNAME", "LANG", "TMPDIR"] { childEnvironment[key] = environment[key] }
    let launch = LocalProcessLaunch(
      executable: URL(filePath: shell),
      arguments: ["-l", "-i", "-c", "printf '\\n%s%s%s\\n' \(marker) \"$PATH\" \(marker)"],
      environment: childEnvironment, workingDirectory: home)
    let result = try await LocalCommand.run(
      launch, runner: runner, clock: clock, timeout: .seconds(10))
    guard let path = parse(result.standardOutput) else {
      throw .commandFailed(
        command: launch.commandLine, exit: result.exit,
        output: "no PATH in its output. \(result.combinedOutput.suffix(300))")
    }
    return path
  }

  /// Extracts the `PATH` printed between markers, ignoring whatever the profile printed.
  static func parse(_ output: String) -> String? {
    guard let start = output.range(of: marker),
      let end = output.range(of: marker, range: start.upperBound..<output.endIndex)
    else { return nil }
    let path = String(output[start.upperBound..<end.lowerBound])
    return path.isEmpty ? nil : path
  }
}

/// Changes the machine underneath a session. Its immutable launch profile stays on the server.
nonisolated public struct SandboxRuntime: Sendable {
  /// The only change available for the current machine state.
  public enum Action: Sendable {
    case keepAwake, longRunning, standard
  }

  /// The identity and state that the user sees before confirming a change.
  public struct Status: Decodable, Equatable, Sendable {
    /// Server-assigned host name.
    public let name: String
    /// Current lifecycle state.
    public let state: String
    /// Active compute size.
    public let flavor: String
    private let executionProfile: String
    fileprivate let environmentId: UUID

    /// The CLI calls the long-running compute size "small".
    public var action: Action? {
      guard ["standard", "small", "xl"].contains(flavor) else { return nil }
      switch state {
      case "ACTIVE": return flavor == "small" ? nil : .keepAwake
      case "STOPPED" where executionProfile.hasSuffix("-x86"):
        return flavor == "small" ? .standard : .longRunning
      default: return nil
      }
    }
  }

  /// A stale selection, failed command or unexpected provider response.
  public enum Failure: LocalizedError, Equatable {
    case changed, unconfirmed
    case command(String)
    case malformed(String)

    /// Message suitable for the runtime sheet.
    public var errorDescription: String? {
      switch self {
      case .changed: "The sandbox changed. Check its runtime again before making changes."
      case .unconfirmed:
        "The sandbox accepted the change but has not confirmed its new size. Check its runtime again."
      case .command(let problem): "The sandbox command failed. \(problem)"
      case .malformed(let problem): "Couldn’t read the sandbox status. \(problem)"
      }
    }
  }

  /// Only this provider can manage the selected host.
  public var provider: String { executable.lastPathComponent }
  private let executable: URL
  private let runner: any LocalProcessRunning

  /// Uses the same installed executable as the sandbox browser transport.
  public init(executable: URL, runner: any LocalProcessRunning = PosixSpawnProcessRunner()) {
    self.executable = executable
    self.runner = runner
  }

  /// Read-only. The core has already resolved a managed host owned by this account.
  public func status(of name: String) async throws -> Status {
    guard !name.isEmpty, !name.hasPrefix("-"), !name.utf8.contains(0) else { throw Failure.changed }
    return try await readStatus(["status", name], expected: name)
  }

  /// Revalidate the confirmed environment, even when a name has been reused. Never stop or wake it.
  public func apply(_ confirmed: Status) async throws {
    guard let action = confirmed.action, try await status(of: confirmed.name) == confirmed else {
      throw Failure.changed
    }
    try Task.checkCancellation()
    switch action {
    case .keepAwake:
      try await command(["extend", confirmed.name, "--for", "24h", "--quiet"])
    case .longRunning, .standard:
      let id = confirmed.environmentId.uuidString.lowercased()
      let size = action == .longRunning ? "small" : "standard"
      try await command(["set-flavor", "--env-id", id, "--flavor", size, "--json", "--quiet"])
      let updated = try await readStatus(["status", "--env-id", id], expected: confirmed.name)
      guard updated.environmentId == confirmed.environmentId, updated.flavor == size else {
        throw Failure.unconfirmed
      }
    }
  }

  private func readStatus(_ arguments: [String], expected name: String) async throws -> Status {
    let output = try await command(arguments + ["--json", "--quiet"])
    let status: Status
    do {
      status = try MacSandboxCLI.decodeStatus(
        Status.self, from: Data(output.utf8), executable: executable)
    } catch {
      throw Failure.malformed(error.localizedDescription)
    }
    guard status.name == name else { throw Failure.changed }
    return status
  }

  @discardableResult
  private func command(_ arguments: [String]) async throws -> String {
    let launch = LocalProcessLaunch(
      executable: executable, arguments: arguments, environment: ProcessInfo.processInfo.environment
    )
    let result: LocalCommandResult
    do throws(LocalServerError) {
      result = try await LocalCommand.run(
        launch, runner: runner, clock: SystemLocalServerClock(), timeout: .seconds(25),
        cancelOnDismiss: arguments.first == "status")
    } catch {
      throw Failure.command(error.message)
    }
    guard result.exit.isSuccess else {
      let detail = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
      throw Failure.command(detail.isEmpty ? result.exit.summary : String(detail.prefix(600)))
    }
    return result.standardOutput
  }
}
