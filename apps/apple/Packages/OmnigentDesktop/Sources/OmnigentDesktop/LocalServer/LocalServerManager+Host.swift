public import Foundation

/// Host mode: this Mac running agent work for a server.
extension LocalServerManager {
  /// The line `omnigent host` prints once its tunnel is up (`omnigent/host/connect.py`).
  private static let hostConnectedMarker = "\u{2713} Connected"

  /// Connects this Mac as a host. Its own local server needs no permission; another server's
  /// sessions could run anything here, so that asks first.
  /// - Parameter serverURL: The server to host for; defaults to the running local server.
  public func startHost(serverURL: URL? = nil) async {
    guard capability.isAvailable, host.canStart else { return }
    guard let target = serverURL ?? server.endpoint?.url else {
      failHost(.noServerForHost)
      return
    }
    if isOwnServer(target) {
      preferences.localHostingStopped = false
    } else {
      host = .awaitingConfirmation(serverURL: target)
      guard await confirmHostMode(target) else {
        hostLog.appendEvent("Hosting for \(target.absoluteString) was not allowed.")
        host = .stopped
        return
      }
    }
    await connectHost(target)
  }

  /// Hosts for this Mac's own local server, unless the user stopped hosting. Other servers wait
  /// for the user to ask.
  /// - Parameter serverURL: The server just signed in to.
  public func resumeHost(serverURL: URL) async {
    guard capability.isAvailable, host.canStart, isOwnServer(serverURL),
      !preferences.localHostingStopped
    else { return }
    hostLog.appendEvent("Hosting for this Mac's local server, \(serverURL.absoluteString).")
    await connectHost(serverURL)
  }

  private func connectHost(_ target: URL) async {
    hostCrashes = 0
    host = .connecting(serverURL: target)
    if case .failure(let error) = await signInCLI(to: target) {
      failHost(error)
      return
    }
    await launchHost(target, restartAttempt: nil)
  }

  /// Whether `url` is the local server running on this Mac. A loopback address alone isn't: it
  /// can be a tunnel to another machine.
  private func isOwnServer(_ url: URL) -> Bool {
    guard let own = server.endpoint?.url else { return false }
    return own.host(percentEncoded: false) == url.host(percentEncoded: false)
      && own.port == url.port
  }

  /// The user stopped hosting: disconnects this Mac, and it stays disconnected from the local
  /// server until the user starts hosting again.
  public func stopHost() async {
    if let hosted = host.serverURL, isOwnServer(hosted) {
      preferences.localHostingStopped = true
    }
    await disconnectHost()
  }

  /// Disconnects this Mac. A host the app started is signaled; one it found already running is
  /// stopped with `omnigent host stop`.
  func disconnectHost() async {
    hostRestart?.cancel()
    hostRestart = nil
    if let run = hostRun {
      run.stopRequested = true
      host = .stopping
      hostLog.appendEvent("Stopping the host.")
      let result = await terminate(run, log: hostLog)
      run.cancelTasks()
      hostRun = nil
      removeRecord(.host, log: hostLog)
      finishHostStop(result)
    } else if case .connected(let url, .adopted) = host {
      host = .stopping
      finishHostStop(
        await runCLI(["host", "stop", "--server", url.absoluteString], log: hostLog))
    } else if host.canStop || host.canStart {
      host = .stopped
    }
  }

  private func finishHostStop(_ result: Result<Void, LocalServerError>) {
    switch result {
    case .success: host = .stopped
    case .failure(let error): failHost(error)
    }
  }

  private func launchHost(_ target: URL, restartAttempt: Int?) async {
    guard let resolution = await resolveCLI() else {
      failHost(cliError)
      return
    }
    host = .connecting(serverURL: target)
    let launch = LocalProcessLaunch(
      executable: resolution.command.executable,
      arguments: resolution.command.arguments([
        "host", "--server", target.absoluteString, "--non-interactive",
      ]),
      environment: childEnvironment(resolution), workingDirectory: dependencies.homeDirectory)
    let run: ProcessRun
    do {
      run = try spawn(
        launch, kind: .host, log: hostLog,
        onLine: { run, line in Self.observeHostLine(line, run: run) },
        onExit: { [weak self] run, exit in self?.hostExited(run, exit) })
    } catch {
      failHost(error)
      return
    }
    run.serverURL = target
    hostRun = run
    writeRecord(for: run, log: hostLog)
    await finishHostLaunch(run, target: target, restartAttempt: restartAttempt)
  }

  private func finishHostLaunch(_ run: ProcessRun, target: URL, restartAttempt: Int?) async {
    let outcome = await waitForHostConnected(run, target: target)
    if run.stopRequested { return }  // `stopHost` owns the state now.
    if case .success = outcome, !run.alreadyHosted {
      run.readyAt = dependencies.clock.now
      host = .connected(serverURL: target, .owned)
      return
    }
    if run.exit == nil, case .failure(let error) = await terminate(run, log: hostLog) {
      note(error, in: hostLog)
    }
    run.cancelTasks()
    if hostRun === run { hostRun = nil }
    removeRecord(.host, log: hostLog)
    switch outcome {
    case .success:
      hostLog.appendEvent("A host was already connected to \(target.absoluteString); using it.")
      host = .connected(serverURL: target, .adopted)
    case .failure(let error) where restartAttempt != nil:
      hostLog.appendEvent(error.message)
      hostCrashed(target, run.exit ?? .unknown, uptime: nil)
    case .failure(let error):
      failHost(error)
    }
  }

  /// Polls until the host prints its connected line, exits, or time runs out. A conflict with a
  /// daemon already hosting for the server counts as success with `run.alreadyHosted` set.
  private func waitForHostConnected(_ run: ProcessRun, target: URL) async -> Result<
    Void, LocalServerError
  > {
    let clock = dependencies.clock
    let deadline = clock.now + dependencies.timing.hostConnect
    while !run.connected, !run.stopRequested {
      if let exit = run.exit {
        if run.alreadyHosted { return .success(()) }
        let lines = hostLog.lastProcessLines(10)
        let text = lines.joined(separator: "\n")
        if Self.isAuthenticationFailure(text) {
          return .failure(.hostAuthenticationRequired(serverURL: target, detail: text))
        }
        return .failure(.exitedBeforeReady(exit, lastLines: lines))
      }
      guard clock.now < deadline else {
        let seconds = Int(dependencies.timing.hostConnect.components.seconds)
        return .failure(
          .readinessTimedOut(seconds: seconds, lastProblem: "the host never reported connected"))
      }
      do {
        try await clock.sleep(for: dependencies.timing.pollInterval)
      } catch {
        break
      }
    }
    return run.stopRequested
      ? .failure(.commandFailed(command: run.commandLine, exit: nil, output: "stopped"))
      : .success(())
  }

  private static func observeHostLine(_ line: String, run: ProcessRun) {
    if line.contains(hostConnectedMarker) { run.connected = true }
    let lowered = line.lowercased()
    if lowered.contains("already running for this server")
      || lowered.contains("host daemon is already running")
    {
      run.alreadyHosted = true
    }
  }

  /// Mirrors `isAuthError` in the Electron shell's `server_manager.js`.
  private static func isAuthenticationFailure(_ text: String) -> Bool {
    let lowered = text.lowercased()
    return ["authentication failed", "http 401", "unauthor", "login page", "omnigent login"]
      .contains { lowered.contains($0) }
  }

  private func hostExited(_ run: ProcessRun, _ exit: LocalProcessExit) {
    guard hostRun === run, !run.stopRequested, let readyAt = run.readyAt,
      let target = run.serverURL
    else { return }
    run.cancelTasks()
    hostRun = nil
    removeRecord(.host, log: hostLog)
    hostCrashed(target, exit, uptime: dependencies.clock.now - readyAt)
  }

  private func hostCrashed(_ target: URL, _ exit: LocalProcessExit, uptime: Duration?) {
    let policy = dependencies.restartPolicy
    guard preferences.restartOnCrash else {
      host = .crashed(serverURL: target, exit, restartAt: nil)
      reportIssue(.exitedBeforeReady(exit, lastLines: hostLog.lastProcessLines(10)))
      return
    }
    hostCrashes = policy.attempt(after: hostCrashes, uptime: uptime)
    guard let delay = policy.delay(forAttempt: hostCrashes) else {
      failHost(.restartLimitReached(attempts: hostCrashes - 1, lastExit: exit))
      return
    }
    let attempt = hostCrashes
    host = .crashed(
      serverURL: target, exit, restartAt: Date().addingTimeInterval(delay.timeInterval))
    hostLog.appendEvent("Reconnecting in \(delay.components.seconds) s (attempt \(attempt)).")
    let clock = dependencies.clock
    hostRestart = Task { [weak self] in
      do {
        try await clock.sleep(for: delay)
      } catch {
        return  // Cancelled by Stop Host or quit.
      }
      guard let self, case .crashed = host else { return }
      // Consent was given for this session; a restart does not ask again.
      await launchHost(target, restartAttempt: attempt)
    }
  }

  // MARK: Adoption
  // Finding servers that are already running and processes an earlier launch left behind.

  /// A healthy server found through a record.
  struct FoundServer {
    var endpoint: LocalServerEndpoint
    var identity: LocalProcessIdentity
    var ownership: LocalServiceOwnership
    var commandLine: String
  }

  /// The app's own record first (a server an earlier launch started, `.recovered`), then the
  /// CLI's canonical pidfile (`.adopted`). Each must name a live process and answer the probe;
  /// a stale app record is removed, and a stale CLI record is left for the CLI.
  func existingServer() async -> FoundServer? {
    if let recovered = await recoveredServer() { return recovered }
    let record: CanonicalServerRecord?
    do {
      record = try CanonicalServerRecord.read(dataDirectory: dataDirectory)
    } catch {
      note(error, in: serverLog)
      return nil
    }
    guard let record, let identity = dependencies.runner.identity(of: record.pid),
      let endpoint = LocalServerEndpoint(port: record.port, pid: record.pid, manifest: nil)
    else { return nil }
    switch await dependencies.probe.probe(endpoint.url) {
    case .ready(let manifest):
      var ready = endpoint
      ready.manifest = manifest
      return FoundServer(
        endpoint: ready, identity: identity, ownership: .adopted,
        commandLine: "omnigent server (PID \(record.pid))")
    case .notReady(let problem), .rejected(let problem):
      serverLog.appendEvent(
        "Not using the server recorded at \(endpoint.url.absoluteString): \(problem).")
      return nil
    }
  }

  private func recoveredServer() async -> FoundServer? {
    let record: LocalServerRecord?
    do {
      record = try dependencies.records.read(.server)
    } catch {
      note(error, in: serverLog)
      return nil
    }
    guard let record else { return nil }
    let alive = dependencies.runner.identity(of: record.process.pid) == record.process
    if alive, let port = record.port,
      let endpoint = LocalServerEndpoint(port: port, pid: record.process.pid, manifest: nil),
      case .ready(let manifest) = await dependencies.probe.probe(endpoint.url)
    {
      var ready = endpoint
      ready.manifest = manifest
      return FoundServer(
        endpoint: ready, identity: record.process, ownership: .recovered,
        commandLine: record.commandLine)
    }
    if alive {
      // An earlier launch started it and it is not answering (or never reported a port), so
      // nothing can use it.
      serverLog.appendEvent(
        "Stopping an unresponsive server an earlier launch started (PID \(record.process.pid)).")
      let run = watch(
        kind: .server, ownership: .recovered, identity: record.process,
        commandLine: record.commandLine, onExit: { _, _ in })
      if case .failure(let error) = await terminate(run, log: serverLog) {
        note(error, in: serverLog)
      }
      run.cancelTasks()
    } else {
      serverLog.appendEvent("Removed the record of a server that is no longer running.")
    }
    removeRecord(.server, log: serverLog)
    return nil
  }

  /// Uses a found server: watches its PID and marks it running.
  func adopt(_ found: FoundServer, trigger: LocalServerStartTrigger) {
    let run = watch(
      kind: .server, ownership: found.ownership, identity: found.identity,
      commandLine: found.commandLine,
      onExit: { [weak self] run, exit in self?.serverExited(run, exit) })
    run.port = found.endpoint.port
    run.readyAt = dependencies.clock.now
    serverRun = run
    server = .running(found.endpoint, found.ownership)
    serverLog.appendEvent(
      "Using the server already running at \(found.endpoint.url.absoluteString) "
        + "(\(found.ownership.label.lowercased())).")
    onServerReady(found.endpoint, trigger)
  }

  /// Stops a host an earlier launch started: consent to host lasts one app session.
  func stopLeftoverHost() async {
    let record: LocalServerRecord?
    do {
      record = try dependencies.records.read(.host)
    } catch {
      note(error, in: hostLog)
      return
    }
    guard let record else { return }
    if dependencies.runner.identity(of: record.process.pid) == record.process {
      hostLog.appendEvent(
        "Stopping the host an earlier launch left running (PID \(record.process.pid)). "
          + "Start it again from the Server menu to keep hosting.")
      let run = watch(
        kind: .host, ownership: .recovered, identity: record.process,
        commandLine: record.commandLine, onExit: { _, _ in })
      if case .failure(let error) = await terminate(run, log: hostLog) {
        note(error, in: hostLog)
      }
      run.cancelTasks()
    }
    removeRecord(.host, log: hostLog)
  }
}

/// Installing the `omnigent` CLI from onboarding.
nonisolated public enum LocalCLIInstallState: Equatable, Sendable {
  /// Not installing.
  case idle
  /// The installer is running.
  case installing
  /// The installer failed, with why.
  case failed(String)
}

/// Installs the CLI the way the Electron shell's `cli_install.js` does: makes sure `uv` is
/// installed (the installer's non-interactive mode will not), then runs the published installer
/// (`scripts/install_oss.sh --non-interactive`), which runs `uv tool install omnigent` and wires
/// up `PATH`. Output goes to the server log, which the setup screens show.
extension LocalServerManager {
  /// The published installer, the one the install guide gives.
  static let installScriptURL =
    "https://raw.githubusercontent.com/omnigent-ai/omnigent/main/scripts/install_oss.sh"
  /// uv's official installer, the one `install_oss.sh` offers interactively.
  static let uvInstallCommand = "curl -LsSf https://astral.sh/uv/install.sh | sh"
  /// Installing pulls uv, a Python toolchain and the package.
  private static let installTimeout: Duration = .seconds(600)

  /// Installs the CLI, then looks for it again. A failure stays in ``cliInstall``.
  public func installCLI() async {
    guard capability.isAvailable, cliInstall != .installing else { return }
    cliInstall = .installing
    let environment = await installEnvironment()
    if !hasUV(environment) {
      serverLog.appendEvent("Installing uv, which the Omnigent installer requires\u{2026}")
      guard await runInstallStep(Self.uvInstallCommand, environment: environment),
        hasUV(environment)
      else {
        failInstall(
          "Couldn\u{2019}t install uv, which the Omnigent installer requires. Install it from "
            + "https://docs.astral.sh/uv/getting-started/installation/ and try again.")
        return
      }
    }
    serverLog.appendEvent("Installing the Omnigent CLI\u{2026}")
    let script = "curl -fsSL \(Self.installScriptURL) | sh -s -- --non-interactive"
    guard await runInstallStep(script, environment: environment) else {
      failInstall("The installer did not finish. Its output is in the server log.")
      return
    }
    cliInstall = .idle
    await refreshCLI()
  }

  /// The app's environment with the login shell's `PATH` and the directories uv installs to,
  /// so a just-installed uv is found by the next step.
  private func installEnvironment() async -> [String: String] {
    var environment = dependencies.environment
    var directories: [String] = []
    do {
      let path = try await dependencies.cliSystem.loginShellPath()
      directories = path.split(separator: ":").map(String.init)
    } catch {
      serverLog.appendEvent("Could not read your login shell's PATH: \(error.message)")
      directories = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    }
    let known = LocalCLIDiscovery(
      configuredPath: nil, developmentCheckout: nil, system: dependencies.cliSystem
    ).knownDirectories
    for directory in known.reversed() where !directories.contains(directory) {
      directories.insert(directory, at: 0)
    }
    environment["PATH"] = directories.joined(separator: ":")
    environment["HOME"] = environment["HOME"] ?? dependencies.homeDirectory.path
    environment["NO_COLOR"] = "1"
    return environment
  }

  private func hasUV(_ environment: [String: String]) -> Bool {
    (environment["PATH"] ?? "").split(separator: ":").contains {
      dependencies.cliSystem.isExecutableFile("\($0)/uv")
    }
  }

  /// Runs `command` with `/bin/sh -c`, logging its output; whether it exited cleanly.
  private func runInstallStep(_ command: String, environment: [String: String]) async -> Bool {
    let launch = LocalProcessLaunch(
      executable: URL(filePath: "/bin/sh"), arguments: ["-c", command],
      environment: environment, workingDirectory: dependencies.homeDirectory)
    serverLog.appendEvent("$ \(command)")
    do {
      let result = try await LocalCommand.run(
        launch, runner: dependencies.runner, clock: dependencies.clock,
        timeout: Self.installTimeout)
      for line in result.combinedOutput.split(whereSeparator: \.isNewline) {
        serverLog.appendEvent(String(line))
      }
      if !result.exit.isSuccess { serverLog.appendEvent("The installer \(result.exit.summary).") }
      return result.exit.isSuccess
    } catch {
      serverLog.appendEvent(error.message)
      return false
    }
  }

  private func failInstall(_ message: String) {
    cliInstall = .failed(message)
    serverLog.appendEvent(message)
  }
}

/// Whether the CLI is signed in to a server, as `GET /v1/me` with its stored token answers.
nonisolated public enum CLISignInProbe: Equatable, Sendable {
  /// `200`: signed in.
  case signedIn
  /// Anything else (a `401`, a redirect to a sign-in page): `omnigent login` is needed.
  case signInNeeded
  /// Nothing answered; the host's own connect reports the clearer error.
  case unreachable
}

/// The CLI's stored session tokens (`~/.omnigent/auth_tokens.json`, always under the home
/// directory), keyed by server URL. A Databricks pointer record has no token to send.
nonisolated enum CLIAuthTokens {
  /// The unexpired token for `serverURL`.
  /// - Parameters:
  ///   - serverURL: The server.
  ///   - home: The home directory.
  ///   - now: The current time.
  /// - Returns: The token, or `nil` when there is none, it expired, or the file is unreadable
  ///   (the probe then asks the server, which answers sign-in needed).
  static func bearer(for serverURL: URL, home: URL, now: Date = Date()) -> String? {
    let file = home.appending(path: ".omnigent/auth_tokens.json")
    guard let data = try? Data(contentsOf: file),  // Missing or unreadable: no token to offer.
      let records = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return nil }
    var key = serverURL.absoluteString
    while key.hasSuffix("/") { key.removeLast() }
    guard let entry = records[key] as? [String: Any], let token = entry["token"] as? String,
      !token.isEmpty
    else { return nil }
    if let expiry = entry["expires_at"] as? Double, expiry < now.timeIntervalSince1970 {
      return nil
    }
    return token
  }
}

/// Signing the CLI in to a remote server before this Mac hosts for it, as the Electron shell's
/// `ensureServerAuth` does: `omnigent host --non-interactive` cannot open a browser itself.
extension LocalServerManager {
  /// How long `omnigent login` may wait for the user to finish in the browser; the CLI's own
  /// ticket deadline is 300 seconds.
  private static let loginTimeout: Duration = .seconds(305)

  /// Signs the CLI in to `target` when it is remote and not signed in. A loopback server needs
  /// no sign-in, and an unreachable one is left to the host's connect to report.
  /// - Parameter target: The server to host for.
  /// - Returns: Success, or `.hostAuthenticationRequired` when the sign-in did not complete.
  private func signInCLI(to target: URL) async -> Result<Void, LocalServerError> {
    guard !Self.isLoopback(target) else { return .success(()) }
    let bearer = CLIAuthTokens.bearer(for: target, home: dependencies.homeDirectory)
    switch await dependencies.probe.signInProbe(target, bearer: bearer) {
    case .signedIn, .unreachable: return .success(())
    case .signInNeeded: break
    }
    guard let resolution = await resolveCLI() else { return .failure(cliError) }
    hostLog.appendEvent(
      "Signing in to \(target.absoluteString). If a browser window opens, finish signing in there.")
    let launch = LocalProcessLaunch(
      executable: resolution.command.executable,
      arguments: resolution.command.arguments(["login", target.absoluteString]),
      environment: childEnvironment(resolution), workingDirectory: dependencies.homeDirectory)
    // The output is not logged: on OIDC servers it carries the login ticket URL.
    let failed = LocalServerError.hostAuthenticationRequired(
      serverURL: target, detail: "omnigent login did not complete")
    do {
      let result = try await LocalCommand.run(
        launch, runner: dependencies.runner, clock: dependencies.clock,
        timeout: Self.loginTimeout)
      guard result.exit.isSuccess else { return .failure(failed) }
      hostLog.appendEvent("Signed in. Connecting this Mac to the server\u{2026}")
      return .success(())
    } catch {
      hostLog.appendEvent(error.message)
      return .failure(failed)
    }
  }

  private static func isLoopback(_ url: URL) -> Bool {
    let host = url.host(percentEncoded: false)?.lowercased() ?? ""
    return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
  }
}

extension URLSessionLocalServerProbe {
  /// `GET <server>/v1/me` with `bearer`, never following a redirect, so a Databricks sign-in
  /// redirect reads as sign-in needed rather than as its `200` login page.
  public func signInProbe(_ serverURL: URL, bearer: String?) async -> CLISignInProbe {
    var request = URLRequest(url: serverURL.appending(path: "v1/me"), timeoutInterval: 10)
    if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
    do {
      let status = try await statusCode(for: request)
      return status == 200 ? .signedIn : .signInNeeded
    } catch {
      return .unreachable
    }
  }
}

/// This Mac's identity as a host: the CLI's `config.yaml`, which holds its host id.
extension LocalServerManager {
  /// The CLI's config file: `$OMNIGENT_CONFIG_HOME/config.yaml`, or `~/.omnigent/config.yaml`
  /// (`omnigent/host/identity.py`).
  public var cliConfigFile: URL {
    let home = dependencies.homeDirectory
    let raw = dependencies.environment["OMNIGENT_CONFIG_HOME"]?
      .trimmingCharacters(in: .whitespaces)
    let directory: URL
    if let raw, !raw.isEmpty {
      directory =
        raw.hasPrefix("~")
        ? home.appending(path: String(raw.dropFirst()).trimmingPrefix("/"))
        : URL(filePath: raw, directoryHint: .isDirectory)
    } else {
      directory = home.appending(path: ".omnigent", directoryHint: .isDirectory)
    }
    return directory.appending(path: "config.yaml")
  }

  /// The CLI config's text, which names this Mac's host id once the CLI generated one.
  /// - Returns: The text, or `nil` when this edition cannot run the CLI or the file does not
  ///   exist yet.
  /// - Throws: A read error other than the file not existing.
  public func cliConfigText() throws -> String? {
    guard capability.isAvailable else { return nil }
    do {
      return try String(contentsOf: cliConfigFile, encoding: .utf8)
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
      return nil
    }
  }
}
