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
  public init(
    manifestVersion: Int, serverVersion: String? = nil, serverName: String? = nil,
    authMode: String? = nil
  ) {
    (self.manifestVersion, self.serverVersion, self.serverName, self.authMode) =
      (manifestVersion, serverVersion, serverName, authMode)
  }
  /// Decodes a manifest body, ignoring unknown fields.
  public static func decode(_ data: Data) throws(ProbeProblem) -> Self {
    let raw: Any
    do { raw = try JSONSerialization.jsonObject(with: data) } catch {
      throw ProbeProblem("the manifest is not JSON: \(error.localizedDescription)")
    }
    guard let fields = raw as? [String: Any] else {
      throw ProbeProblem("the manifest is not a JSON object")
    }
    guard let ver = fields["manifest_version"] as? Int, ver >= 1 else {
      throw ProbeProblem("the manifest has no positive integer manifest_version")
    }
    return Self(
      manifestVersion: ver, serverVersion: fields["server_version"] as? String,
      serverName: fields["server_name"] as? String,
      authMode: (fields["auth"] as? [String: Any])?["mode"] as? String)
  }
}

/// A reason a probe did not succeed.
nonisolated public struct ProbeProblem: Error, Equatable, Sendable {
  /// The description.
  public var description: String
  /// Creates a problem.
  public init(_ description: String) { self.description = description }
}

/// The outcome of probing a loopback URL.
nonisolated public enum LocalServerProbeResult: Equatable, Sendable {
  case ready(LocalServerManifest?)
  case notReady(String)
  case rejected(String)
}

/// Whether the CLI is signed in to a server, as `GET /v1/me` with its stored token answers.
nonisolated public enum CLISignInProbe: Equatable, Sendable {
  case signedIn
  case signInNeeded
  case unreachable
}

/// Probes a candidate server's `/health` and manifest.
nonisolated public protocol LocalServerProbing: Sendable {
  func probe(_ baseURL: URL) async -> LocalServerProbeResult
  func signInProbe(_ serverURL: URL, bearer: String?) async -> CLISignInProbe
}

/// Probes with an ephemeral `URLSession` that ignores system proxies and refuses redirects.
nonisolated public struct URLSessionLocalServerProbe: LocalServerProbing {
  private let session: URLSession
  /// Creates a probe.
  public init(timeout: Duration = .seconds(2)) {
    session = URLSession(
      configuration: .ephemeralNoProxy(timeout: Double(timeout.components.seconds)))
  }
  /// Probes `/health`, then `/.well-known/omnigent.json`.
  public func probe(_ baseURL: URL) async -> LocalServerProbeResult {
    do {
      let (health, hStatus) = try await fetch(URLRequest(url: baseURL.appending(path: "health")))
      guard hStatus == 200 else { return Self.httpFailure("/health", status: hStatus) }
      if let problem = Self.healthProblem(health) { return .rejected(problem) }
      let (manifest, mStatus) = try await fetch(
        URLRequest(url: baseURL.appending(path: ".well-known/omnigent.json")))
      switch mStatus {
      case 200:
        do { return .ready(try LocalServerManifest.decode(manifest)) } catch {
          return .rejected(error.description)
        }
      case 404: return .ready(nil)
      default: return Self.httpFailure("the manifest", status: mStatus)
      }
    } catch { return .notReady(error.description) }
  }
  /// `GET <server>/v1/me` with `bearer`, never following a redirect.
  public func signInProbe(_ serverURL: URL, bearer: String?) async -> CLISignInProbe {
    var req = URLRequest(url: serverURL.appending(path: "v1/me"), timeoutInterval: 10)
    if let bearer { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
    do { return try await fetch(req).1 == 200 ? .signedIn : .signInNeeded } catch {
      return .unreachable
    }
  }
  private static func httpFailure(_ target: String, status: Int) -> LocalServerProbeResult {
    let msg = "\(target) returned HTTP \(status)"
    return status >= 500 ? .notReady(msg) : .rejected(msg)
  }
  static func healthProblem(_ body: Data) -> String? {
    let raw: Any
    do { raw = try JSONSerialization.jsonObject(with: body) } catch {
      return "/health did not return JSON: \(error.localizedDescription)"
    }
    return (raw as? [String: Any])?["status"] as? String == "ok"
      ? nil : "/health did not answer {\"status\": \"ok\"}"
  }
  private func fetch(_ request: URLRequest) async throws(ProbeProblem) -> (Data, Int) {
    let path = request.url?.path() ?? ""
    do {
      let (data, res) = try await session.data(for: request, delegate: RefuseRedirects())
      guard let http = res as? HTTPURLResponse else {
        throw ProbeProblem("\(path) did not return an HTTP response")
      }
      return (data, http.statusCode)
    } catch let problem as ProbeProblem { throw problem } catch {
      throw ProbeProblem("\(path): \(error.localizedDescription)")
    }
  }
}

nonisolated final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    // Completion-handler form avoids Swift 6.4 async ObjC thunk / SILGen crashes.
    completionHandler(nil)
  }
}

/// How to invoke the `omnigent` CLI.
nonisolated public struct LocalCLICommand: Equatable, Sendable {
  /// Where the command was found.
  public enum Source: Equatable, Sendable {
    case configured
    case loginShellPath
    case knownLocation
    case developmentCheckout
    case explicit
  }
  /// The executable.
  public var executable: URL
  /// Arguments placed before the subcommand.
  public var prefixArguments: [String]
  /// Where it came from.
  public var source: Source
  /// Creates a command.
  public init(executable: URL, prefixArguments: [String] = [], source: Source) {
    (self.executable, self.prefixArguments, self.source) = (executable, prefixArguments, source)
  }
  /// The full argument list for a subcommand.
  public func arguments(_ subcommand: [String]) -> [String] { prefixArguments + subcommand }
  /// The command as typed in a terminal, for Settings.
  public var displayString: String { ([executable.path] + prefixArguments).joined(separator: " ") }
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
  public init(command: LocalCLICommand, loginShellPath: String?, warnings: [String] = []) {
    (self.command, self.loginShellPath, self.warnings) = (command, loginShellPath, warnings)
  }
}

/// Finds the `omnigent` CLI the way a terminal would.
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
    public init(
      homeDirectory: URL, isExecutableFile: @escaping @Sendable (String) -> Bool,
      loginShellPath: @escaping @Sendable () async throws(LocalServerError) -> String
    ) {
      (self.homeDirectory, self.isExecutableFile, self.loginShellPath) =
        (homeDirectory, isExecutableFile, loginShellPath)
    }
    /// The real file system and `$SHELL -l -i`.
    public static func live(
      runner: any LocalProcessRunning = PosixSpawnProcessRunner(),
      clock: any LocalServerClock = SystemLocalServerClock()
    ) -> Self {
      Self(
        homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
        isExecutableFile: { path in
          var isDir: ObjCBool = false
          return unsafe FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            && !isDir.boolValue && FileManager.default.isExecutableFile(atPath: path)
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
  public init(configuredPath: String?, developmentCheckout: URL?, system: System) {
    (self.configuredPath, self.developmentCheckout, self.system) =
      (configuredPath, developmentCheckout, system)
  }
  /// Well-known install directories: `uv tool` and pipx (`~/.local/bin`), Homebrew, then Cargo.
  public var knownDirectories: [String] {
    let home = system.homeDirectory.path
    return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.cargo/bin"]
  }
  /// Finds the CLI.
  public func discover() async throws(LocalServerError) -> LocalCLIResolution {
    var (warnings, loginPath): ([String], String?) = ([], nil)
    do { loginPath = try await system.loginShellPath() } catch {
      warnings.append("Could not read your login shell's PATH: \(error.message)")
    }
    if let configuredPath, !configuredPath.isEmpty {
      guard system.isExecutableFile(configuredPath) else {
        throw .configuredCLIInvalid(path: configuredPath)
      }
      return .init(
        command: .init(executable: URL(filePath: configuredPath), source: .configured),
        loginShellPath: loginPath, warnings: warnings)
    }
    var searched: [String] = []
    let shellDirs = (loginPath ?? "").split(separator: ":").map(String.init)
    let groups: [(LocalCLICommand.Source, [String])] = [
      (.loginShellPath, shellDirs),
      (.knownLocation, knownDirectories.filter { !shellDirs.contains($0) }),
      (
        .developmentCheckout,
        developmentCheckout.map { [$0.appending(path: ".venv/bin").path] } ?? []
      ),
    ]
    for (source, dirs) in groups {
      for dir in dirs where !dir.isEmpty {
        for name in Self.executableNames {
          let path = URL(filePath: dir, directoryHint: .isDirectory).appending(path: name).path
          searched.append(path)
          if system.isExecutableFile(path) {
            return .init(
              command: .init(executable: URL(filePath: path), source: source),
              loginShellPath: loginPath, warnings: warnings)
          }
        }
      }
    }
    throw .cliNotFound(searched: searched)
  }
}

nonisolated enum LoginShell {
  static let marker = "__OMNIGENT_LOGIN_PATH__"
  static func path(runner: any LocalProcessRunning, clock: any LocalServerClock)
    async throws(LocalServerError) -> String
  {
    let env = ProcessInfo.processInfo.environment
    let shell = env["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    let home = FileManager.default.homeDirectoryForCurrentUser
    var childEnv = [
      "HOME": home.path, "SHELL": shell, "TERM": "dumb", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    ]
    for key in ["USER", "LOGNAME", "LANG", "TMPDIR"] { childEnv[key] = env[key] }
    let launch = LocalProcessLaunch(
      executable: URL(filePath: shell),
      arguments: ["-l", "-i", "-c", "printf '\\n%s%s%s\\n' \(marker) \"$PATH\" \(marker)"],
      environment: childEnv, workingDirectory: home)
    let res = try await LocalCommand.run(
      launch, runner: runner, clock: clock, timeout: .seconds(10))
    guard let path = parse(res.standardOutput) else {
      throw .commandFailed(
        command: launch.commandLine, exit: res.exit,
        output: "no PATH in its output. \(res.combinedOutput.suffix(300))")
    }
    return path
  }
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
    case keepAwake
    case longRunning
    case standard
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
      return switch state {
      case "ACTIVE": flavor == "small" ? nil : .keepAwake
      case "STOPPED" where executionProfile.hasSuffix("-x86"):
        flavor == "small" ? .standard : .longRunning
      default: nil
      }
    }
  }
  /// A stale selection, failed command or unexpected provider response.
  public enum Failure: LocalizedError, Equatable {
    case changed
    case unconfirmed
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
    (self.executable, self.runner) = (executable, runner)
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
    if action == .keepAwake {
      try await command(["extend", confirmed.name, "--for", "24h", "--quiet"])
      return
    }
    let (id, size) = (
      confirmed.environmentId.uuidString.lowercased(),
      action == .longRunning ? "small" : "standard"
    )
    try await command(["set-flavor", "--env-id", id, "--flavor", size, "--json", "--quiet"])
    let updated = try await readStatus(["status", "--env-id", id], expected: confirmed.name)
    guard updated.environmentId == confirmed.environmentId, updated.flavor == size else {
      throw Failure.unconfirmed
    }
  }
  private func readStatus(_ arguments: [String], expected name: String) async throws -> Status {
    let out = try await command(arguments + ["--json", "--quiet"])
    let status: Status
    do {
      status = try MacSandboxCLI.decodeStatus(
        Status.self, from: Data(out.utf8), executable: executable)
    } catch { throw Failure.malformed(error.localizedDescription) }
    guard status.name == name else { throw Failure.changed }
    return status
  }
  @discardableResult private func command(_ arguments: [String]) async throws -> String {
    let launch = LocalProcessLaunch(
      executable: executable, arguments: arguments, environment: ProcessInfo.processInfo.environment
    )
    let res: LocalCommandResult
    do throws(LocalServerError) {
      res = try await LocalCommand.run(
        launch, runner: runner, clock: SystemLocalServerClock(), timeout: .seconds(25),
        cancelOnDismiss: arguments.first == "status")
    } catch { throw Failure.command(error.message) }
    guard res.exit.isSuccess else {
      let detail = res.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
      throw Failure.command(detail.isEmpty ? res.exit.summary : String(detail.prefix(600)))
    }
    return res.standardOutput
  }
}
