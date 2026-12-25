public import Foundation
public import Observation
import OmnigentDeepLinks

/// The CLI lookup's state.
nonisolated public enum LocalCLIState: Equatable, Sendable {
  case notChecked
  case checking
  case found(LocalCLIResolution)
  case missing(LocalServerError)
  /// The resolution when found.
  public var resolution: LocalCLIResolution? { if case .found(let res) = self { res } else { nil } }
}

/// Installing the `omnigent` CLI from onboarding.
nonisolated public enum LocalCLIInstallState: Equatable, Sendable {
  case idle
  case installing
  case failed(String)
}

/// Runs Omnigent entirely on this Mac.
@Observable public final class LocalServerManager {
  /// Timeouts and polling.
  public struct Timing: Sendable {
    /// How long a server may take to become ready.
    public var serverReadiness: Duration = .seconds(120)
    /// How long a host may take to connect.
    public var hostConnect: Duration = .seconds(60)
    /// Between readiness probes.
    public var pollInterval: Duration = .milliseconds(250)
    /// After SIGINT before SIGKILL. The server's own graceful shutdown takes up to 5 seconds.
    public var stopGrace: Duration = .seconds(8)
    /// For `omnigent server stop` and `omnigent host stop`.
    public var command: Duration = .seconds(30)
    /// The defaults.
    public init() {}
  }
  /// Everything the manager touches outside itself.
  public struct Dependencies: Sendable {
    /// Spawns and signals processes.
    public var runner: any LocalProcessRunning
    /// Probes servers.
    public var probe: any LocalServerProbing
    /// Polling and backoff time.
    public var clock: any LocalServerClock
    /// The app's records of what it spawned.
    public var records: LocalServerRecordStore
    /// What CLI discovery reads.
    public var cliSystem: LocalCLIDiscovery.System
    /// The app's environment, the base of the children's.
    public var environment: [String: String]
    /// The user's home directory.
    public var homeDirectory: URL
    /// A development build's source checkout, whose `.venv` is the last CLI candidate.
    public var developmentCheckout: URL?
    /// Timeouts.
    public var timing: Timing
    /// Crash restarts.
    public var restartPolicy: LocalRestartPolicy
    /// A CLI to use instead of discovering one, such as `uv run` in a source checkout.
    public var fixedCLI: LocalCLIResolution?
    /// Creates dependencies.
    public init(
      runner: any LocalProcessRunning, probe: any LocalServerProbing, clock: any LocalServerClock,
      records: LocalServerRecordStore, cliSystem: LocalCLIDiscovery.System,
      environment: [String: String], homeDirectory: URL, developmentCheckout: URL? = nil,
      timing: Timing = Timing(), restartPolicy: LocalRestartPolicy = LocalRestartPolicy(),
      fixedCLI: LocalCLIResolution? = nil
    ) {
      (self.runner, self.probe, self.clock, self.records, self.cliSystem) =
        (runner, probe, clock, records, cliSystem)
      (self.environment, self.homeDirectory, self.developmentCheckout) =
        (environment, homeDirectory, developmentCheckout)
      (self.timing, self.restartPolicy, self.fixedCLI) = (timing, restartPolicy, fixedCLI)
    }
    /// The real system dependencies.
    public static func live(
      records: LocalServerRecordStore = .applicationSupport(
        bundleIdentifier: Bundle.main.bundleIdentifier), developmentCheckout: URL? = nil
    ) -> Self {
      let (runner, clock) = (PosixSpawnProcessRunner(), SystemLocalServerClock())
      return Self(
        runner: runner, probe: URLSessionLocalServerProbe(), clock: clock, records: records,
        cliSystem: .live(runner: runner, clock: clock),
        environment: ProcessInfo.processInfo.environment,
        homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
        developmentCheckout: developmentCheckout)
    }
  }
  /// Whether this build may run local processes at all.
  public let capability: LocalServerCapability
  /// Settings > Local Server.
  public let preferences: LocalServerPreferences
  /// The server's recent output.
  public let serverLog = LocalProcessLog()
  /// The host's recent output.
  public let hostLog = LocalProcessLog()
  /// The local server.
  public internal(set) var server: LocalServerStatus
  /// This Mac's host connection.
  public internal(set) var host: LocalHostStatus
  /// The CLI lookup.
  public internal(set) var cli: LocalCLIState = .notChecked
  /// Installing the CLI from onboarding.
  public internal(set) var cliInstall: LocalCLIInstallState = .idle
  /// Asks the user to allow host mode for a server.
  @ObservationIgnored public var confirmHostMode: (URL) async -> Bool = { _ in false }
  /// Called when a server becomes ready or is adopted.
  @ObservationIgnored public var onServerReady:
    (LocalServerEndpoint, LocalServerStartTrigger) -> Void = { _, _ in }
  /// Receives every error, in addition to the state.
  @ObservationIgnored public var reportIssue: (LocalServerError) -> Void = { _ in }
  @ObservationIgnored let deps: Dependencies
  @ObservationIgnored var serverRun: ProcessRun?
  @ObservationIgnored var hostRun: ProcessRun?
  @ObservationIgnored var serverCrashes = 0
  @ObservationIgnored var hostCrashes = 0
  @ObservationIgnored var serverRestart: Task<Void, Never>?
  @ObservationIgnored var hostRestart: Task<Void, Never>?
  @ObservationIgnored private var cachedCLIPath: String??
  /// Creates a manager. Nothing runs until `launch()` or a start call.
  public init(
    capability: LocalServerCapability, preferences: LocalServerPreferences,
    dependencies: Dependencies = .live()
  ) {
    (self.capability, self.preferences, deps) = (capability, preferences, dependencies)
    if case .unavailable(let reason) = capability {
      (server, host) = (.unavailable(reason), .unavailable(reason))
    } else {
      (server, host) = (.stopped, .stopped)
    }
  }
  /// The CLI data directory children use.
  public var dataDirectory: URL {
    preferences.effectiveDataDirectory(environment: deps.environment, home: deps.homeDirectory)
  }
  /// The server's own log files, written by the CLI.
  public var serverLogDirectory: URL {
    dataDirectory.appending(path: "logs/server", directoryHint: .isDirectory)
  }
  /// The CLI's config file.
  public var cliConfigFile: URL {
    LocalServerPreferences.omnigentDirectory(
      envKey: "OMNIGENT_CONFIG_HOME", environment: deps.environment, home: deps.homeDirectory
    ).appending(path: "config.yaml")
  }
  /// The CLI config's text naming this Mac's host id, or `nil` when unavailable or absent.
  public func cliConfigText() throws -> String? {
    guard capability.isAvailable else { return nil }
    return try ignoringMissingFile { try String(contentsOf: cliConfigFile, encoding: .utf8) }
  }
  /// The source checkout this package was built from, for debug builds, when it has a `.venv`.
  public static var sourceCheckout: URL? {
    #if DEBUG
      var url = URL(filePath: #filePath)
      for _ in 0..<8 { url.deleteLastPathComponent() }
      return FileManager.default.isExecutableFile(
        atPath: url.appending(path: ".venv/bin/omnigent").path) ? url : nil
    #else
      return nil
    #endif
  }
  /// Whether quitting has anything to stop: an owned or recovered server or host.
  public var hasProcessesToStopOnQuit: Bool {
    serverRun?.ownership.stopsOnQuit == true || hostRun?.ownership.stopsOnQuit == true
  }
  /// At app launch.
  public func launch() async {
    guard capability.isAvailable else { return }
    if let rec = readRecord(.host) {
      if isAlive(rec.process) {
        hostLog.appendEvent(
          "Stopping the host an earlier launch left running (PID \(rec.process.pid)). "
            + "Start it again from the Server menu to keep hosting.")
        await terminateRecovered(rec)
      }
      removeRecord(.host)
    }
    server = .checking
    if let found = await existingServer() { return adopt(found, trigger: .launch) }
    server = .stopped
    if preferences.startOnLaunch { await startServer(trigger: .launch) } else { await resolveCLI() }
  }
  /// Looks for the CLI again, for Settings > Refresh and after the CLI path changes.
  public func refreshCLI() async {
    cachedCLIPath = nil
    await resolveCLI()
  }
  /// Stops what the app started (owned and recovered processes) and leaves adopted ones running.
  public func stopOwnedProcesses() async {
    if hostRun?.ownership.stopsOnQuit == true { await disconnectHost() }
    if serverRun?.ownership.stopsOnQuit == true { await stopServer() }
  }
  func waitForScheduledRestarts() async {
    while let task = serverRestart ?? hostRestart {
      await task.value
      if serverRestart == task { serverRestart = nil }
      if hostRestart == task { hostRestart = nil }
    }
  }
  @discardableResult func resolveCLI() async -> LocalCLIResolution? {
    if let fixed = deps.fixedCLI {
      cli = .found(fixed)
      return fixed
    }
    let key = preferences.cliPath
    if let cached = cachedCLIPath, cached == key, let res = cli.resolution { return res }
    cli = .checking
    do {
      let res = try await LocalCLIDiscovery(
        configuredPath: key, developmentCheckout: deps.developmentCheckout, system: deps.cliSystem
      ).discover()
      (cli, cachedCLIPath) = (.found(res), .some(key))
      for warning in res.warnings { serverLog.appendEvent(warning) }
      return res
    } catch {
      (cli, cachedCLIPath) = (.missing(error), nil)
      return nil
    }
  }
  var cliError: LocalServerError {
    if case .missing(let err) = cli { err } else { .cliNotFound(searched: []) }
  }
  func fail(_ kind: LocalServerRecord.Kind, _ error: LocalServerError) {
    if kind == .server { server = .failed(error) } else { host = .failed(error) }
    note(error, kind: kind)
  }
  func note(_ error: LocalServerError, kind: LocalServerRecord.Kind) {
    log(for: kind).appendEvent(error.message)
    reportIssue(error)
  }
  func log(for kind: LocalServerRecord.Kind) -> LocalProcessLog {
    kind == .server ? serverLog : hostLog
  }
}

final class ProcessRun {
  let kind: LocalServerRecord.Kind
  let ownership: LocalServiceOwnership
  let handle: (any LocalProcessHandle)?
  let pid: Int32
  let identity: LocalProcessIdentity?
  let commandLine: String
  let launchDate = Date()
  var port: Int?
  var serverURL: URL?
  var exit: LocalProcessExit?
  var stopRequested = false
  var readyAt: ContinuousClock.Instant?
  var connected = false
  var alreadyHosted = false
  var tasks: [Task<Void, Never>] = []
  init(
    _ kind: LocalServerRecord.Kind, _ ownership: LocalServiceOwnership,
    handle: (any LocalProcessHandle)? = nil, pid: Int32, identity: LocalProcessIdentity?,
    commandLine: String
  ) {
    (self.kind, self.ownership, self.handle, self.pid, self.identity, self.commandLine) =
      (kind, ownership, handle, pid, identity, commandLine)
  }
  func cancelTasks() {
    for task in tasks { task.cancel() }
    tasks = []
  }
}

extension LocalServerManager {
  enum ServerReadiness {
    case ready(LocalServerEndpoint)
    case reuseExisting
    case failed(LocalServerError)
    case stopRequested
  }
  struct FoundServer {
    var endpoint: LocalServerEndpoint
    var identity: LocalProcessIdentity
    var ownership: LocalServiceOwnership
    var commandLine: String
  }
  static let installScriptURL =
    "https://raw.githubusercontent.com/omnigent-ai/omnigent/main/scripts/install_oss.sh"
  static let uvInstallCommand = "curl -LsSf https://astral.sh/uv/install.sh | sh"
  private static let droppedEnvPrefixes = [
    "DYLD_", "__XPC_", "XPC_", "__CF", "APP_SANDBOX_", "OS_ACTIVITY_", "FORCE_COLOR",
    "CLICOLOR_FORCE",
  ]
  static let fallbackShellDirectories = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
  /// Starts the local server, or reuses one already running.
  public func startServer(trigger: LocalServerStartTrigger = .user) async {
    guard capability.isAvailable else { return }
    if case .restart = trigger {
      guard case .crashed = server else { return }
    } else {
      guard server.canStart || server == .checking else { return }
      serverCrashes = 0
    }
    server = .checking
    if let found = await existingServer() { return adopt(found, trigger: trigger) }
    guard let res = await resolveCLI() else { return fail(.server, cliError) }
    if let port = preferences.port {
      do {
        guard try deps.runner.isLoopbackPortAvailable(port) else {
          return fail(.server, .portUnavailable(port: port))
        }
      } catch { return fail(.server, error) }
    }
    server = .starting(trigger)
    await spawnServer(res, trigger: trigger)
  }
  /// Whether something already listens on `url`'s loopback port.
  public func isListening(at url: URL) throws(LocalServerError) -> Bool {
    guard let port = url.port else { return false }
    return try !deps.runner.isLoopbackPortAvailable(port)
  }
  /// Stops the server.
  public func stopServer() async {
    serverRestart?.cancel()
    serverRestart = nil
    guard let run = serverRun else {
      if case .unavailable = server { return }
      server = .stopped
      return
    }
    (run.stopRequested, server) = (true, .stopping)
    serverLog.appendEvent("Stopping the server.")
    if let url = run.port.flatMap(LocalServerEndpoint.loopbackURL(port:)), hostRun?.serverURL == url
    {
      await disconnectHost()
    }
    await finishRunStop(run, adoptedCLI: ["server", "stop"])
  }
  private func finishRunStop(_ run: ProcessRun, adoptedCLI: [String]? = nil) async {
    let res =
      if run.ownership == .adopted, let adoptedCLI { await runCLI(adoptedCLI, kind: run.kind) } else
      { await terminate(run) }
    clearRun(run)
    switch res {
    case .success: if run.kind == .server { server = .stopped } else { host = .stopped }
    case .failure(let err): fail(run.kind, err)
    }
  }
  private func spawnServer(_ res: LocalCLIResolution, trigger: LocalServerStartTrigger) async {
    let args =
      ["server", "--host", "127.0.0.1", "--no-open"]
      + (preferences.port.map { ["--port", String($0)] } ?? [])
    let launch = cliLaunch(
      res, args,
      extra: [
        "OMNIGENT_NATIVE_BROWSER_AVAILABLE": "1",
        "OMNIGENT_FEATURES": Self.serverFeatures(deps.environment["OMNIGENT_FEATURES"]),
      ])
    let run: ProcessRun
    do {
      run = try spawn(launch, kind: .server, port: preferences.port) {
        if $0.port == nil { $0.port = Self.announcedPort(in: $1) }
      }
    } catch { return fail(.server, error) }
    switch await waitForServerReady(run) {
    case .ready(let end):
      (run.readyAt, server) = (deps.clock.now, .running(end, .owned))
      writeRecord(for: run)
      serverLog.appendEvent("Ready at \(end.url.absoluteString).")
      onServerReady(end, trigger)
    case .reuseExisting:
      clearRun(run)
      if let found = await existingServer() { return adopt(found, trigger: trigger) }
      fail(.server, .exitedBeforeReady(.exited(0), lastLines: serverLog.lastProcessLines(10)))
    case .failed(let err):
      await terminateAndClear(run)
      if case .restart = trigger {
        serverLog.appendEvent(err.message)
        return crashed(.server, exit: run.exit ?? .unknown, uptime: nil)
      }
      fail(.server, err)
    case .stopRequested: return
    }
  }
  private func waitForServerReady(_ run: ProcessRun) async -> ServerReadiness {
    var problem: String?
    let outcome: ServerReadiness? = await poll(for: deps.timing.serverReadiness) {
      if run.stopRequested { return .stopRequested }
      if let exit = run.exit {
        return exit.isSuccess && preferences.port == nil
          ? .reuseExisting
          : .failed(.exitedBeforeReady(exit, lastLines: serverLog.lastProcessLines(10)))
      }
      if run.port == nil {
        do throws(LocalServerError) {
          if let rec = try CanonicalServerRecord.read(dataDirectory: dataDirectory),
            rec.modified >= run.launchDate.addingTimeInterval(-2)
          {
            run.port = rec.port
          }
        } catch { problem = error.message }
      }
      guard let port = run.port else {
        problem = problem ?? "the server has not reported its port yet"
        return nil
      }
      guard let (end, res) = await probeEndpoint(port: port, pid: run.pid) else {
        return .failed(.spawnSetupFailed("port \(port) is out of range"))
      }
      switch res {
      // A process that exited during the probe isn't what answered it; the exit decides.
      case .ready: return run.exit != nil ? nil : .ready(end)
      case .notReady(let reason):
        problem = reason
        return nil
      case .rejected(let reason): return .failed(.notAnOmnigentServer(url: end.url, detail: reason))
      }
    }
    if let outcome { return outcome }
    if Task.isCancelled { return .stopRequested }
    let secs = Int(deps.timing.serverReadiness.components.seconds)
    return .failed(.readinessTimedOut(seconds: secs, lastProblem: problem))
  }
  func probeEndpoint(port: Int, pid: Int32) async -> (
    endpoint: LocalServerEndpoint, result: LocalServerProbeResult
  )? {
    guard var end = LocalServerEndpoint(port: port, pid: pid, manifest: nil) else { return nil }
    let res = await deps.probe.probe(end.url)
    if case .ready(let manifest) = res { end.manifest = manifest }
    return (end, res)
  }
  static func announcedPort(in line: String) -> Int? {
    guard let range = line.range(of: "Starting omnigent server on ") else { return nil }
    let addr = line[range.upperBound...].prefix { !$0.isWhitespace }
    guard let colon = addr.lastIndex(of: ":"),
      let port = Int(addr[addr.index(after: colon)...]), (1...65_535).contains(port)
    else { return nil }
    return port
  }
  private func processExited(_ run: ProcessRun, _ exit: LocalProcessExit) {
    // Startup failures belong to readiness polling, deliberate stops to stopServer/disconnectHost.
    let active = run.kind == .server ? serverRun : hostRun
    guard active === run, !run.stopRequested, let readyAt = run.readyAt else { return }
    clearRun(run)
    if run.kind == .server, run.ownership == .adopted {
      serverLog.appendEvent("The server started outside Omnigent stopped.")
      server = .stopped
      return
    }
    if run.kind == .host, run.serverURL == nil { return }
    crashed(run.kind, target: run.serverURL, exit: exit, uptime: deps.clock.now - readyAt)
  }
  func existingServer() async -> FoundServer? {
    if let rec = readRecord(.server) {
      let alive = isAlive(rec.process)
      if alive, let port = rec.port,
        let (end, res) = await probeEndpoint(port: port, pid: rec.process.pid), case .ready = res
      {
        return .init(
          endpoint: end, identity: rec.process, ownership: .recovered, commandLine: rec.commandLine)
      }
      if alive {
        serverLog.appendEvent(
          "Stopping an unresponsive server an earlier launch started (PID \(rec.process.pid)).")
        await terminateRecovered(rec)
      } else {
        serverLog.appendEvent("Removed the record of a server that is no longer running.")
      }
      removeRecord(.server)
    }
    let rec: CanonicalServerRecord?
    do { rec = try CanonicalServerRecord.read(dataDirectory: dataDirectory) } catch {
      note(error, kind: .server)
      return nil
    }
    guard let rec, let id = deps.runner.identity(of: rec.pid),
      let (end, res) = await probeEndpoint(port: rec.port, pid: rec.pid)
    else { return nil }
    switch res {
    case .ready:
      return .init(
        endpoint: end, identity: id, ownership: .adopted,
        commandLine: "omnigent server (PID \(rec.pid))")
    case .notReady(let problem), .rejected(let problem):
      serverLog.appendEvent(
        "Not using the server recorded at \(end.url.absoluteString): \(problem).")
      return nil
    }
  }
  func adopt(_ found: FoundServer, trigger: LocalServerStartTrigger) {
    let run = watch(.server, found.ownership, found.identity, found.commandLine)
    (run.port, run.readyAt, serverRun) = (found.endpoint.port, deps.clock.now, run)
    server = .running(found.endpoint, found.ownership)
    serverLog.appendEvent(
      "Using the server already running at \(found.endpoint.url.absoluteString) "
        + "(\(found.ownership.label.lowercased())).")
    onServerReady(found.endpoint, trigger)
  }
  /// Connects this Mac as a host.
  public func startHost(serverURL: URL? = nil) async {
    guard capability.isAvailable, host.canStart else { return }
    guard let target = serverURL ?? server.endpoint?.url else {
      return fail(.host, .noServerForHost)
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
    (hostCrashes, host) = (0, .connecting(serverURL: target))
    if case .failure(let err) = await signInCLI(to: target) { return fail(.host, err) }
    await launchHost(target, restartAttempt: nil)
  }
  private func isOwnServer(_ url: URL) -> Bool {
    server.endpoint.map {
      $0.url.host(percentEncoded: false) == url.host(percentEncoded: false)
        && $0.url.port == url.port
    } ?? false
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
      (run.stopRequested, host) = (true, .stopping)
      hostLog.appendEvent("Stopping the host.")
      await finishRunStop(run)
    } else if case .connected(let url, .adopted) = host {
      host = .stopping
      switch await runCLI(["host", "stop", "--server", url.absoluteString], kind: .host) {
      case .success: host = .stopped
      case .failure(let err): fail(.host, err)
      }
    } else if host.canStop || host.canStart {
      host = .stopped
    }
  }
  private func launchHost(_ target: URL, restartAttempt: Int?) async {
    guard let res = await resolveCLI() else { return fail(.host, cliError) }
    host = .connecting(serverURL: target)
    let launch = cliLaunch(res, ["host", "--server", target.absoluteString, "--non-interactive"])
    let run: ProcessRun
    do {
      run = try spawn(launch, kind: .host, serverURL: target) { run, line in
        if line.contains("\u{2713} Connected") { run.connected = true }
        let lower = line.lowercased()
        if lower.contains("already running for this server")
          || lower.contains("host daemon is already running")
        {
          run.alreadyHosted = true
        }
      }
    } catch { return fail(.host, error) }
    let outcome = await waitForHostConnected(run, target: target)
    if run.stopRequested { return }
    if case .success = outcome, !run.alreadyHosted {
      (run.readyAt, host) = (deps.clock.now, .connected(serverURL: target, .owned))
      return
    }
    await terminateAndClear(run)
    switch outcome {
    case .success:
      hostLog.appendEvent("A host was already connected to \(target.absoluteString); using it.")
      host = .connected(serverURL: target, .adopted)
    case .failure(let err) where restartAttempt != nil:
      hostLog.appendEvent(err.message)
      crashed(.host, target: target, exit: run.exit ?? .unknown, uptime: nil)
    case .failure(let err): fail(.host, err)
    }
  }
  private func waitForHostConnected(_ run: ProcessRun, target: URL) async
    -> Result<Void, LocalServerError>
  {
    let outcome: Result<Void, LocalServerError>? = await poll(for: deps.timing.hostConnect) {
      if run.connected { return .success(()) }
      if run.stopRequested {
        return .failure(.commandFailed(command: run.commandLine, exit: nil, output: "stopped"))
      }
      guard let exit = run.exit else { return nil }
      if run.alreadyHosted { return .success(()) }
      let lines = hostLog.lastProcessLines(10)
      let text = lines.joined(separator: "\n")
      let lower = text.lowercased()
      let isAuth = [
        "authentication failed", "http 401", "unauthor", "login page", "omnigent login",
      ]
      .contains { lower.contains($0) }
      return .failure(
        isAuth
          ? .hostAuthenticationRequired(serverURL: target, detail: text)
          : .exitedBeforeReady(exit, lastLines: lines))
    }
    if let outcome { return outcome }
    if Task.isCancelled {
      return run.stopRequested
        ? .failure(.commandFailed(command: run.commandLine, exit: nil, output: "stopped"))
        : .success(())
    }
    return .failure(
      .readinessTimedOut(
        seconds: Int(deps.timing.hostConnect.components.seconds),
        lastProblem: "the host never reported connected"))
  }
  private func signInCLI(to target: URL) async -> Result<Void, LocalServerError> {
    guard (try? ServerOrigin(url: target))?.isLoopback != true else { return .success(()) }
    let bearer = CLIAuthTokens.bearer(for: target, home: deps.homeDirectory)
    guard await deps.probe.signInProbe(target, bearer: bearer) == .signInNeeded else {
      return .success(())
    }
    guard let res = await resolveCLI() else { return .failure(cliError) }
    hostLog.appendEvent(
      "Signing in to \(target.absoluteString). If a browser window opens, finish signing in there.")
    // Output is not logged: on OIDC servers it carries the login ticket URL.
    let failed = LocalServerError.hostAuthenticationRequired(
      serverURL: target, detail: "omnigent login did not complete")
    do {
      let res = try await LocalCommand.run(
        cliLaunch(res, ["login", target.absoluteString]), runner: deps.runner, clock: deps.clock,
        timeout: .seconds(305))
      guard res.exit.isSuccess else { return .failure(failed) }
      hostLog.appendEvent("Signed in. Connecting this Mac to the server\u{2026}")
      return .success(())
    } catch {
      hostLog.appendEvent(error.message)
      return .failure(failed)
    }
  }
  /// Installs the CLI, then looks for it again. A failure stays in ``cliInstall``.
  public func installCLI() async {
    guard capability.isAvailable, cliInstall != .installing else { return }
    cliInstall = .installing
    var env = deps.environment
    let shellDirs: [String]
    do {
      shellDirs = try await deps.cliSystem.loginShellPath().split(separator: ":").map(String.init)
    } catch {
      serverLog.appendEvent("Could not read your login shell's PATH: \(error.message)")
      shellDirs = Self.fallbackShellDirectories
    }
    env["PATH"] = mergedPath(leading: [], shellDirectories: shellDirs, knownFirst: true)
    (env["HOME"], env["NO_COLOR"]) = (env["HOME"] ?? deps.homeDirectory.path, "1")
    let installEnv = env
    let hasUV = {
      (installEnv["PATH"] ?? "").split(separator: ":").contains {
        self.deps.cliSystem.isExecutableFile("\($0)/uv")
      }
    }
    func run(_ cmd: String) async -> Bool {
      let launch = LocalProcessLaunch(
        executable: URL(filePath: "/bin/sh"), arguments: ["-c", cmd], environment: installEnv,
        workingDirectory: deps.homeDirectory)
      serverLog.appendEvent("$ \(cmd)")
      switch await runLoggedCommand(launch, timeout: .seconds(600), kind: .server) {
      case .success: return true
      case .failure(.commandFailed(_, let exit?, _)):
        serverLog.appendEvent("The installer \(exit.summary).")
      case .failure(let err): serverLog.appendEvent(err.message)
      }
      return false
    }
    func failInstall(_ msg: String) {
      cliInstall = .failed(msg)
      serverLog.appendEvent(msg)
    }
    if !hasUV() {
      serverLog.appendEvent("Installing uv, which the Omnigent installer requires\u{2026}")
      guard await run(Self.uvInstallCommand), hasUV() else {
        return failInstall(
          "Couldn\u{2019}t install uv, which the Omnigent installer requires. Install it from "
            + "https://docs.astral.sh/uv/getting-started/installation/ and try again.")
      }
    }
    serverLog.appendEvent("Installing the Omnigent CLI\u{2026}")
    guard await run("curl -fsSL \(Self.installScriptURL) | sh -s -- --non-interactive") else {
      return failInstall("The installer did not finish. Its output is in the server log.")
    }
    cliInstall = .idle
    await refreshCLI()
  }
  func mergedPath(leading: [String], shellDirectories: [String], knownFirst: Bool) -> String {
    let known = LocalCLIDiscovery(
      configuredPath: nil, developmentCheckout: nil, system: deps.cliSystem
    ).knownDirectories
    let all = knownFirst ? known + leading + shellDirectories : leading + shellDirectories + known
    var dirs: [String] = []
    for dir in all where !dir.isEmpty && !dirs.contains(dir) { dirs.append(dir) }
    return dirs.joined(separator: ":")
  }
  static func serverFeatures(_ existing: String?) -> String {
    [existing, "harness_install"].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ",")
  }
  func cliLaunch(
    _ res: LocalCLIResolution, _ subcommand: [String], extra: [String: String] = [:]
  ) -> LocalProcessLaunch {
    var env = deps.environment.filter { key, _ in
      !Self.droppedEnvPrefixes.contains { key.hasPrefix($0) }
    }
    let shellDirs =
      res.loginShellPath?.split(separator: ":").map(String.init) ?? Self.fallbackShellDirectories
    env["PATH"] = mergedPath(
      leading: [res.command.executable.deletingLastPathComponent().path],
      shellDirectories: shellDirs, knownFirst: false)
    env["HOME"] = env["HOME"] ?? deps.homeDirectory.path
    // Naming stderr streams CLI logs into the log window while still writing its log file.
    for (key, val) in [
      ("PYTHONUNBUFFERED", "1"), ("OMNIGENT_LOG_TO_STDERR", "1"), ("OMNIGENT_LOG_TTY_FD", "2"),
      ("NO_COLOR", "1"), ("OMNIGENT_DATA_DIR", dataDirectory.path),
    ] + extra.map({ ($0.key, $0.value) }) { env[key] = val }
    return LocalProcessLaunch(
      executable: res.command.executable, arguments: res.command.arguments(subcommand),
      environment: env, workingDirectory: deps.homeDirectory)
  }
  func clearRun(_ run: ProcessRun) {
    run.cancelTasks()
    if run.kind == .server {
      if serverRun === run { serverRun = nil }
    } else if hostRun === run {
      hostRun = nil
    }
    if run.ownership != .adopted { removeRecord(run.kind) }
  }
  func terminateAndClear(_ run: ProcessRun) async {
    if run.exit == nil, case .failure(let err) = await terminate(run) { note(err, kind: run.kind) }
    clearRun(run)
  }
  func crashed(
    _ kind: LocalServerRecord.Kind, target: URL? = nil, exit: LocalProcessExit, uptime: Duration?
  ) {
    let (pLog, policy) = (log(for: kind), deps.restartPolicy)
    func setCrashed(_ date: Date?) {
      if kind == .server {
        server = .crashed(exit, restartAt: date)
      } else if let target {
        host = .crashed(serverURL: target, exit, restartAt: date)
      }
    }
    guard preferences.restartOnCrash else {
      setCrashed(nil)
      return reportIssue(.exitedBeforeReady(exit, lastLines: pLog.lastProcessLines(10)))
    }
    let attempt = policy.attempt(
      after: kind == .server ? serverCrashes : hostCrashes, uptime: uptime)
    if kind == .server { serverCrashes = attempt } else { hostCrashes = attempt }
    guard let delay = policy.delay(forAttempt: attempt) else {
      return fail(kind, .restartLimitReached(attempts: attempt - 1, lastExit: exit))
    }
    let secs =
      TimeInterval(delay.components.seconds) + TimeInterval(delay.components.attoseconds) / 1e18
    setCrashed(Date().addingTimeInterval(secs))
    pLog.appendEvent(
      kind == .server
        ? "Restarting in \(delay.components.seconds) s (attempt \(attempt) of \(policy.maximumAttempts))."
        : "Reconnecting in \(delay.components.seconds) s (attempt \(attempt)).")
    let clock = deps.clock
    let task = Task { [weak self] in
      guard (try? await clock.sleep(for: delay)) != nil, let self else { return }
      if kind == .server {
        await startServer(trigger: .restart(attempt: attempt))
      } else if let target, case .crashed = host {
        // Consent was given for this session; a restart does not ask again.
        await launchHost(target, restartAttempt: attempt)
      }
    }
    if kind == .server { serverRestart = task } else { hostRestart = task }
  }
  func readRecord(_ kind: LocalServerRecord.Kind) -> LocalServerRecord? {
    do { return try deps.records.read(kind) } catch {
      note(error, kind: kind)
      return nil
    }
  }
  func isAlive(_ proc: LocalProcessIdentity) -> Bool { deps.runner.identity(of: proc.pid) == proc }
  func terminateRecovered(_ rec: LocalServerRecord) async {
    let run = watch(rec.kind, .recovered, rec.process, rec.commandLine)
    if case .failure(let err) = await terminate(run) { note(err, kind: rec.kind) }
    run.cancelTasks()
  }
  func spawn(
    _ launch: LocalProcessLaunch, kind: LocalServerRecord.Kind, port: Int? = nil,
    serverURL: URL? = nil, onLine: @escaping (ProcessRun, String) -> Void
  ) throws(LocalServerError) -> ProcessRun {
    let (handle, pLog) = (try deps.runner.launch(launch), log(for: kind))
    let run = ProcessRun(
      kind, .owned, handle: handle, pid: handle.pid,
      identity: deps.runner.identity(of: handle.pid), commandLine: launch.commandLine)
    (run.port, run.serverURL) = (port, serverURL)
    if kind == .server { serverRun = run } else { hostRun = run }
    pLog.appendEvent("Started \(launch.commandLine) (PID \(handle.pid)).")
    let output = Task {
      for await chunk in handle.output { for line in pLog.append(chunk) { onLine(run, line) } }
      pLog.flush()
    }
    let exit = Task { [weak self] in
      let exit = await handle.waitForExit()
      // Bound pipe drain so a grandchild holding FDs open cannot block exit handling.
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await output.value }
        group.addTask { _ = try? await Task.sleep(for: .seconds(2)) }
        await group.next()
        group.cancelAll()
      }
      run.exit = exit
      pLog.appendEvent("The process \(exit.summary).")
      self?.processExited(run, exit)
    }
    run.tasks = [output, exit]
    writeRecord(for: run)
    return run
  }
  func watch(
    _ kind: LocalServerRecord.Kind, _ ownership: LocalServiceOwnership,
    _ identity: LocalProcessIdentity, _ commandLine: String
  ) -> ProcessRun {
    let run = ProcessRun(
      kind, ownership, pid: identity.pid, identity: identity, commandLine: commandLine)
    let runner = deps.runner
    run.tasks = [
      Task { [weak self] in
        await runner.waitForExit(ofUnrelated: identity.pid)
        guard !Task.isCancelled else { return }
        run.exit = .unknown
        self?.processExited(run, .unknown)
      }
    ]
    return run
  }
  func terminate(_ run: ProcessRun) async -> Result<Void, LocalServerError> {
    run.stopRequested = true
    for (sig, grace) in [
      (LocalProcessSignal.interrupt, deps.timing.stopGrace), (.kill, .seconds(5)),
    ] {
      guard run.exit == nil else { return .success(()) }
      if sig == .kill {
        log(for: run.kind).appendEvent(
          "Still running after \(grace.components.seconds) seconds; killing it.")
      }
      do { try send(sig, to: run) } catch { return .failure(error) }
      if await poll(for: grace, every: .milliseconds(100), { run.exit != nil ? true : nil })
        ?? (run.exit != nil)
      {
        return .success(())
      }
    }
    return .failure(
      .commandFailed(command: "kill -9 \(run.pid)", exit: nil, output: "the process did not exit"))
  }
  func send(_ signal: LocalProcessSignal, to run: ProcessRun) throws(LocalServerError) {
    if let handle = run.handle { return try handle.send(signal) }
    guard let id = run.identity, deps.runner.identity(of: run.pid) == id else {
      run.exit = run.exit ?? .unknown
      return
    }
    try deps.runner.send(signal, toGroupOf: run.pid)
  }
  func poll<Value>(
    for duration: Duration, every interval: Duration? = nil, _ step: () async -> Value?
  ) async -> Value? {
    let (deadline, stepWait) = (deps.clock.now + duration, interval ?? deps.timing.pollInterval)
    while true {
      if let value = await step() { return value }
      guard deps.clock.now < deadline else { return nil }
      guard (try? await deps.clock.sleep(for: stepWait)) != nil else { return nil }
    }
  }
  func runCLI(_ subcommand: [String], kind: LocalServerRecord.Kind) async
    -> Result<Void, LocalServerError>
  {
    guard let res = await resolveCLI() else { return .failure(cliError) }
    let launch = cliLaunch(res, subcommand)
    log(for: kind).appendEvent("Running \(launch.commandLine).")
    return await runLoggedCommand(launch, timeout: deps.timing.command, kind: kind)
  }
  func runLoggedCommand(
    _ launch: LocalProcessLaunch, timeout: Duration, kind: LocalServerRecord.Kind
  ) async -> Result<Void, LocalServerError> {
    do {
      let res = try await LocalCommand.run(
        launch, runner: deps.runner, clock: deps.clock, timeout: timeout)
      let pLog = log(for: kind)
      for line in res.combinedOutput.split(whereSeparator: \.isNewline) {
        pLog.appendEvent(String(line))
      }
      return res.exit.isSuccess
        ? .success(())
        : .failure(
          .commandFailed(command: launch.commandLine, exit: res.exit, output: res.combinedOutput))
    } catch { return .failure(error) }
  }
  func writeRecord(for run: ProcessRun) {
    guard let id = run.identity else {
      return log(for: run.kind).appendEvent("PID \(run.pid) exited before it could be recorded.")
    }
    do {
      try deps.records.write(
        .init(
          kind: run.kind, process: id, port: run.port, serverURL: run.serverURL,
          commandLine: run.commandLine))
    } catch { note(error, kind: run.kind) }
  }
  func removeRecord(_ kind: LocalServerRecord.Kind) {
    do { try deps.records.remove(kind) } catch { note(error, kind: kind) }
  }
}

nonisolated enum CLIAuthTokens {
  static func bearer(for serverURL: URL, home: URL, now: Date = Date()) -> String? {
    let file = home.appending(path: ".omnigent/auth_tokens.json")
    guard let data = try? Data(contentsOf: file),
      let records = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return nil }
    let key = String(serverURL.absoluteString.reversed().drop { $0 == "/" }.reversed())
    guard let entry = records[key] as? [String: Any], let token = entry["token"] as? String,
      !token.isEmpty
    else { return nil }
    return (entry["expires_at"] as? Double).map { $0 >= now.timeIntervalSince1970 } ?? true
      ? token : nil
  }
}
