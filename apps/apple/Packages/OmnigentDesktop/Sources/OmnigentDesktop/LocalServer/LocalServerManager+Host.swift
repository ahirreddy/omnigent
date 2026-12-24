public import Foundation
import OmnigentDeepLinks

extension LocalServerManager {
  private static let hostConnectedMarker = "\u{2713} Connected"

  /// Connects this Mac as a host.
  public func startHost(serverURL: URL? = nil) async {
    guard capability.isAvailable, host.canStart else { return }
    guard let target = serverURL ?? server.endpoint?.url else {
      fail(.host, .noServerForHost)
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

  /// Hosts for this Mac's own local server, unless the user stopped hosting.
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
      fail(.host, error)
      return
    }
    await launchHost(target, restartAttempt: nil)
  }

  private func isOwnServer(_ url: URL) -> Bool {
    guard let own = server.endpoint?.url else { return false }
    return own.host(percentEncoded: false) == url.host(percentEncoded: false)
      && own.port == url.port
  }

  /// The user stopped hosting.
  public func stopHost() async {
    if let hosted = host.serverURL, isOwnServer(hosted) { preferences.localHostingStopped = true }
    await disconnectHost()
  }

  func disconnectHost() async {
    hostRestart?.cancel()
    hostRestart = nil
    if let run = hostRun {
      run.stopRequested = true
      host = .stopping
      hostLog.appendEvent("Stopping the host.")
      let result = await terminate(run, log: hostLog)
      clearRun(run)
      finishStop(kind: .host, result)
    } else if case .connected(let url, .adopted) = host {
      host = .stopping
      finishStop(
        kind: .host, await runCLI(["host", "stop", "--server", url.absoluteString], log: hostLog))
    } else if host.canStop || host.canStart {
      host = .stopped
    }
  }

  private func launchHost(_ target: URL, restartAttempt: Int?) async {
    guard let resolution = await resolveCLI() else {
      fail(.host, cliError)
      return
    }
    host = .connecting(serverURL: target)
    let launch = cliLaunch(
      resolution, ["host", "--server", target.absoluteString, "--non-interactive"])
    let run: ProcessRun
    do {
      run = try spawn(
        launch, kind: .host, log: hostLog,
        onLine: { run, line in Self.observeHostLine(line, run: run) },
        onExit: { [weak self] run, exit in self?.hostExited(run, exit) })
    } catch {
      fail(.host, error)
      return
    }
    run.serverURL = target
    hostRun = run
    writeRecord(for: run)
    await finishHostLaunch(run, target: target, restartAttempt: restartAttempt)
  }

  private func finishHostLaunch(_ run: ProcessRun, target: URL, restartAttempt: Int?) async {
    let outcome = await waitForHostConnected(run, target: target)
    if run.stopRequested { return }
    if case .success = outcome, !run.alreadyHosted {
      run.readyAt = dependencies.clock.now
      host = .connected(serverURL: target, .owned)
      return
    }
    await terminateAndClear(run)
    switch outcome {
    case .success:
      hostLog.appendEvent("A host was already connected to \(target.absoluteString); using it.")
      host = .connected(serverURL: target, .adopted)
    case .failure(let error) where restartAttempt != nil:
      hostLog.appendEvent(error.message)
      hostCrashed(target, run.exit ?? .unknown, uptime: nil)
    case .failure(let error):
      fail(.host, error)
    }
  }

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
      guard await sleepStep(dependencies.timing.pollInterval) else { break }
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

  private static func isAuthenticationFailure(_ text: String) -> Bool {
    let lowered = text.lowercased()
    return ["authentication failed", "http 401", "unauthor", "login page", "omnigent login"]
      .contains { lowered.contains($0) }
  }

  private func hostExited(_ run: ProcessRun, _ exit: LocalProcessExit) {
    guard hostRun === run, !run.stopRequested, let readyAt = run.readyAt, let target = run.serverURL
    else { return }
    clearRun(run)
    hostCrashed(target, exit, uptime: dependencies.clock.now - readyAt)
  }

  private func hostCrashed(_ target: URL, _ exit: LocalProcessExit, uptime: Duration?) {
    handleCrash(
      kind: .host, exit: exit, uptime: uptime,
      setCrashed: { self.host = .crashed(serverURL: target, exit, restartAt: $0) },
      onLimitReached: { self.fail(.host, $0) },
      restartMessage: { delay, attempt, _ in "Reconnecting in \(delay) s (attempt \(attempt))." },
      restart: { [weak self] attempt in
        guard let self, case .crashed = host else { return }
        // Consent was given for this session; a restart does not ask again.
        await launchHost(target, restartAttempt: attempt)
      })
  }

  // MARK: Adoption

  struct FoundServer {
    var endpoint: LocalServerEndpoint
    var identity: LocalProcessIdentity
    var ownership: LocalServiceOwnership
    var commandLine: String
  }

  func existingServer() async -> FoundServer? {
    if let recovered = await recoveredServer() { return recovered }
    let record: CanonicalServerRecord?
    do { record = try CanonicalServerRecord.read(dataDirectory: dataDirectory) } catch {
      note(error, in: serverLog)
      return nil
    }
    guard let record, let identity = dependencies.runner.identity(of: record.pid),
      let (endpoint, result) = await probeEndpoint(port: record.port, pid: record.pid)
    else { return nil }
    switch result {
    case .ready:
      return FoundServer(
        endpoint: endpoint, identity: identity, ownership: .adopted,
        commandLine: "omnigent server (PID \(record.pid))")
    case .notReady(let problem), .rejected(let problem):
      serverLog.appendEvent(
        "Not using the server recorded at \(endpoint.url.absoluteString): \(problem).")
      return nil
    }
  }

  private func recoveredServer() async -> FoundServer? {
    guard let record = readRecord(.server) else { return nil }
    let alive = isAlive(record.process)
    if alive, let port = record.port,
      let (endpoint, result) = await probeEndpoint(port: port, pid: record.process.pid),
      case .ready = result
    {
      return FoundServer(
        endpoint: endpoint, identity: record.process, ownership: .recovered,
        commandLine: record.commandLine)
    }
    if alive {
      serverLog.appendEvent(
        "Stopping an unresponsive server an earlier launch started (PID \(record.process.pid)).")
      await terminateRecovered(record)
    } else {
      serverLog.appendEvent("Removed the record of a server that is no longer running.")
    }
    removeRecord(.server)
    return nil
  }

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

  func stopLeftoverHost() async {
    guard let record = readRecord(.host) else { return }
    if isAlive(record.process) {
      hostLog.appendEvent(
        "Stopping the host an earlier launch left running (PID \(record.process.pid)). "
          + "Start it again from the Server menu to keep hosting.")
      await terminateRecovered(record)
    }
    removeRecord(.host)
  }
}

/// Installing the `omnigent` CLI from onboarding.
nonisolated public enum LocalCLIInstallState: Equatable, Sendable {
  case idle
  case installing
  case failed(String)
}

extension LocalServerManager {
  static let installScriptURL =
    "https://raw.githubusercontent.com/omnigent-ai/omnigent/main/scripts/install_oss.sh"
  static let uvInstallCommand = "curl -LsSf https://astral.sh/uv/install.sh | sh"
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

  private func installEnvironment() async -> [String: String] {
    var environment = dependencies.environment
    var shellDirectories: [String]
    do {
      shellDirectories = try await dependencies.cliSystem.loginShellPath()
        .split(separator: ":").map(String.init)
    } catch {
      serverLog.appendEvent("Could not read your login shell's PATH: \(error.message)")
      shellDirectories = Self.fallbackShellDirectories
    }
    environment["PATH"] = mergedPath(
      leading: [], shellDirectories: shellDirectories, knownFirst: true)
    environment["HOME"] = environment["HOME"] ?? dependencies.homeDirectory.path
    environment["NO_COLOR"] = "1"
    return environment
  }

  private func hasUV(_ environment: [String: String]) -> Bool {
    (environment["PATH"] ?? "").split(separator: ":").contains {
      dependencies.cliSystem.isExecutableFile("\($0)/uv")
    }
  }

  private func runInstallStep(_ command: String, environment: [String: String]) async -> Bool {
    let launch = LocalProcessLaunch(
      executable: URL(filePath: "/bin/sh"), arguments: ["-c", command],
      environment: environment, workingDirectory: dependencies.homeDirectory)
    serverLog.appendEvent("$ \(command)")
    switch await runLoggedCommand(launch, timeout: Self.installTimeout, log: serverLog) {
    case .success: return true
    case .failure(.commandFailed(_, let exit?, _)):
      serverLog.appendEvent("The installer \(exit.summary).")
      return false
    case .failure(let error):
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
  case signedIn
  case signInNeeded
  case unreachable
}

nonisolated enum CLIAuthTokens {
  static func bearer(for serverURL: URL, home: URL, now: Date = Date()) -> String? {
    let file = home.appending(path: ".omnigent/auth_tokens.json")
    guard let data = try? Data(contentsOf: file),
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

extension LocalServerManager {
  private static let loginTimeout: Duration = .seconds(305)

  private func signInCLI(to target: URL) async -> Result<Void, LocalServerError> {
    guard (try? ServerOrigin(url: target))?.isLoopback != true else { return .success(()) }
    let bearer = CLIAuthTokens.bearer(for: target, home: dependencies.homeDirectory)
    switch await dependencies.probe.signInProbe(target, bearer: bearer) {
    case .signedIn, .unreachable: return .success(())
    case .signInNeeded: break
    }
    guard let resolution = await resolveCLI() else { return .failure(cliError) }
    hostLog.appendEvent(
      "Signing in to \(target.absoluteString). If a browser window opens, finish signing in there.")
    let launch = cliLaunch(resolution, ["login", target.absoluteString])
    // Output is not logged: on OIDC servers it carries the login ticket URL.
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
}

extension URLSessionLocalServerProbe {
  /// `GET <server>/v1/me` with `bearer`, never following a redirect.
  public func signInProbe(_ serverURL: URL, bearer: String?) async -> CLISignInProbe {
    var request = URLRequest(url: serverURL.appending(path: "v1/me"), timeoutInterval: 10)
    if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
    do { return try await statusCode(for: request) == 200 ? .signedIn : .signInNeeded } catch {
      return .unreachable
    }
  }
}

extension LocalServerManager {
  /// The CLI's config file.
  public var cliConfigFile: URL {
    LocalServerPreferences.omnigentDirectory(
      envKey: "OMNIGENT_CONFIG_HOME", environment: dependencies.environment,
      home: dependencies.homeDirectory
    ).appending(path: "config.yaml")
  }

  /// The CLI config's text naming this Mac's host id, or `nil` when unavailable or absent.
  public func cliConfigText() throws -> String? {
    guard capability.isAvailable else { return nil }
    do { return try String(contentsOf: cliConfigFile, encoding: .utf8) } catch
      CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile
    {
      return nil
    }
  }
}
