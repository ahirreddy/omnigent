public import Foundation
public import Observation

/// The CLI lookup's state.
nonisolated public enum LocalCLIState: Equatable, Sendable {
  case notChecked
  case checking
  case found(LocalCLIResolution)
  case missing(LocalServerError)

  /// The resolution when found.
  public var resolution: LocalCLIResolution? {
    if case .found(let resolution) = self { return resolution }
    return nil
  }
}

/// Runs Omnigent entirely on this Mac.
@Observable
public final class LocalServerManager {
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
      runner: any LocalProcessRunning, probe: any LocalServerProbing,
      clock: any LocalServerClock, records: LocalServerRecordStore,
      cliSystem: LocalCLIDiscovery.System, environment: [String: String], homeDirectory: URL,
      developmentCheckout: URL? = nil, timing: Timing = Timing(),
      restartPolicy: LocalRestartPolicy = LocalRestartPolicy(), fixedCLI: LocalCLIResolution? = nil
    ) {
      self.runner = runner
      self.probe = probe
      self.clock = clock
      self.records = records
      self.cliSystem = cliSystem
      self.environment = environment
      self.homeDirectory = homeDirectory
      self.developmentCheckout = developmentCheckout
      self.timing = timing
      self.restartPolicy = restartPolicy
      self.fixedCLI = fixedCLI
    }

    /// The real system dependencies.
    public static func live(
      records: LocalServerRecordStore = .applicationSupport(
        bundleIdentifier: Bundle.main.bundleIdentifier),
      developmentCheckout: URL? = nil
    ) -> Self {
      let runner = PosixSpawnProcessRunner()
      let clock = SystemLocalServerClock()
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

  @ObservationIgnored let dependencies: Dependencies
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
    self.capability = capability
    self.preferences = preferences
    self.dependencies = dependencies
    if case .unavailable(let reason) = capability {
      server = .unavailable(reason)
      host = .unavailable(reason)
    } else {
      server = .stopped
      host = .stopped
    }
  }

  /// The CLI data directory children use.
  public var dataDirectory: URL {
    preferences.effectiveDataDirectory(
      environment: dependencies.environment, home: dependencies.homeDirectory)
  }

  /// The server's own log files, written by the CLI.
  public var serverLogDirectory: URL {
    dataDirectory.appending(path: "logs/server", directoryHint: .isDirectory)
  }

  /// The source checkout this package was built from, for debug builds, when it has a `.venv`.
  public static var sourceCheckout: URL? {
    #if DEBUG
      var url = URL(filePath: #filePath)
      for _ in 0..<8 { url.deleteLastPathComponent() }
      let venv = url.appending(path: ".venv/bin/omnigent").path
      return FileManager.default.isExecutableFile(atPath: venv) ? url : nil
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
    await stopLeftoverHost()
    server = .checking
    if let found = await existingServer() {
      adopt(found, trigger: .launch)
      return
    }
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

  @discardableResult
  func resolveCLI() async -> LocalCLIResolution? {
    if let fixed = dependencies.fixedCLI {
      cli = .found(fixed)
      return fixed
    }
    let key = preferences.cliPath
    if let cached = cachedCLIPath, cached == key, let resolution = cli.resolution {
      return resolution
    }
    cli = .checking
    let discovery = LocalCLIDiscovery(
      configuredPath: key, developmentCheckout: dependencies.developmentCheckout,
      system: dependencies.cliSystem)
    do {
      let resolution = try await discovery.discover()
      cli = .found(resolution)
      cachedCLIPath = .some(key)
      for warning in resolution.warnings { serverLog.appendEvent(warning) }
      return resolution
    } catch {
      cli = .missing(error)
      cachedCLIPath = nil
      return nil
    }
  }

  var cliError: LocalServerError {
    if case .missing(let error) = cli { return error }
    return .cliNotFound(searched: [])
  }

  func fail(_ kind: LocalServerRecord.Kind, _ error: LocalServerError) {
    if kind == .server { server = .failed(error) } else { host = .failed(error) }
    note(error, in: log(for: kind))
  }

  func note(_ error: LocalServerError, in log: LocalProcessLog) {
    log.appendEvent(error.message)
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
  var outputFinished = false
  var stopRequested = false
  var readyAt: ContinuousClock.Instant?
  var connected = false
  var alreadyHosted = false
  var tasks: [Task<Void, Never>] = []

  init(
    kind: LocalServerRecord.Kind, ownership: LocalServiceOwnership,
    handle: (any LocalProcessHandle)?, pid: Int32, identity: LocalProcessIdentity?,
    commandLine: String
  ) {
    self.kind = kind
    self.ownership = ownership
    self.handle = handle
    self.pid = pid
    self.identity = identity
    self.commandLine = commandLine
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
    if let found = await existingServer() {
      adopt(found, trigger: trigger)
      return
    }
    guard let resolution = await resolveCLI() else {
      fail(.server, cliError)
      return
    }
    if let port = preferences.port {
      do {
        guard try dependencies.runner.isLoopbackPortAvailable(port) else {
          fail(.server, .portUnavailable(port: port))
          return
        }
      } catch {
        fail(.server, error)
        return
      }
    }
    server = .starting(trigger)
    await spawnServer(resolution, trigger: trigger)
  }

  /// Whether something already listens on `url`'s loopback port.
  public func isListening(at url: URL) throws(LocalServerError) -> Bool {
    guard let port = url.port else { return false }
    return try !dependencies.runner.isLoopbackPortAvailable(port)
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
    run.stopRequested = true
    server = .stopping
    serverLog.appendEvent("Stopping the server.")
    if let url = run.port.flatMap(LocalServerEndpoint.loopbackURL(port:)),
      hostRun?.serverURL == url
    {
      await disconnectHost()
    }
    let result =
      run.ownership == .adopted
      ? await runCLI(["server", "stop"], log: serverLog) : await terminate(run, log: serverLog)
    clearRun(run)
    finishStop(kind: .server, result)
  }

  private func serverLaunch(_ resolution: LocalCLIResolution) -> LocalProcessLaunch {
    var subcommand = ["server", "--host", "127.0.0.1", "--no-open"]
    if let port = preferences.port { subcommand += ["--port", String(port)] }
    return cliLaunch(
      resolution, subcommand,
      extraEnvironment: [
        "OMNIGENT_NATIVE_BROWSER_AVAILABLE": "1",
        "OMNIGENT_FEATURES": Self.serverFeatures(dependencies.environment["OMNIGENT_FEATURES"]),
      ])
  }

  private func spawnServer(_ resolution: LocalCLIResolution, trigger: LocalServerStartTrigger)
    async
  {
    let run: ProcessRun
    do {
      run = try spawn(
        serverLaunch(resolution), kind: .server, log: serverLog,
        onLine: { run, line in if run.port == nil { run.port = Self.announcedPort(in: line) } },
        onExit: { [weak self] run, exit in self?.serverExited(run, exit) })
    } catch {
      fail(.server, error)
      return
    }
    run.port = preferences.port
    serverRun = run
    writeRecord(for: run)
    switch await waitForServerReady(run) {
    case .ready(let endpoint):
      run.readyAt = dependencies.clock.now
      writeRecord(for: run)
      server = .running(endpoint, .owned)
      serverLog.appendEvent("Ready at \(endpoint.url.absoluteString).")
      onServerReady(endpoint, trigger)
    case .reuseExisting:
      clearRun(run)
      if let found = await existingServer() {
        adopt(found, trigger: trigger)
      } else {
        fail(.server, .exitedBeforeReady(.exited(0), lastLines: serverLog.lastProcessLines(10)))
      }
    case .failed(let error):
      await terminateAndClear(run)
      if case .restart = trigger {
        serverLog.appendEvent(error.message)
        serverCrashed(run.exit ?? .unknown, uptime: nil)
      } else {
        fail(.server, error)
      }
    case .stopRequested:
      return
    }
  }

  private func waitForServerReady(_ run: ProcessRun) async -> ServerReadiness {
    let clock = dependencies.clock
    let deadline = clock.now + dependencies.timing.serverReadiness
    var lastProblem: String?
    while !run.stopRequested {
      if let exit = run.exit {
        if exit.isSuccess, preferences.port == nil { return .reuseExisting }
        return .failed(.exitedBeforeReady(exit, lastLines: serverLog.lastProcessLines(10)))
      }
      if run.port == nil { run.port = canonicalPort(since: run.launchDate, problem: &lastProblem) }
      if let outcome = await probeOnce(run, problem: &lastProblem) {
        // A process that exited during the probe isn't what answered it; the exit decides.
        if case .ready = outcome, run.exit != nil { continue }
        return outcome
      }
      guard clock.now < deadline else {
        let seconds = Int(dependencies.timing.serverReadiness.components.seconds)
        return .failed(.readinessTimedOut(seconds: seconds, lastProblem: lastProblem))
      }
      guard await sleepStep(dependencies.timing.pollInterval) else { return .stopRequested }
    }
    return .stopRequested
  }

  private func probeOnce(_ run: ProcessRun, problem: inout String?) async -> ServerReadiness? {
    guard let port = run.port else {
      problem = problem ?? "the server has not reported its port yet"
      return nil
    }
    guard let (endpoint, result) = await probeEndpoint(port: port, pid: run.pid) else {
      return .failed(.spawnSetupFailed("port \(port) is out of range"))
    }
    switch result {
    case .ready: return .ready(endpoint)
    case .notReady(let reason):
      problem = reason
      return nil
    case .rejected(let reason):
      return .failed(.notAnOmnigentServer(url: endpoint.url, detail: reason))
    }
  }

  func probeEndpoint(port: Int, pid: Int32) async -> (
    endpoint: LocalServerEndpoint, result: LocalServerProbeResult
  )? {
    guard var endpoint = LocalServerEndpoint(port: port, pid: pid, manifest: nil) else {
      return nil
    }
    let result = await dependencies.probe.probe(endpoint.url)
    if case .ready(let manifest) = result { endpoint.manifest = manifest }
    return (endpoint, result)
  }

  func finishStop(kind: LocalServerRecord.Kind, _ result: Result<Void, LocalServerError>) {
    switch result {
    case .success:
      if kind == .server { server = .stopped } else { host = .stopped }
    case .failure(let error):
      fail(kind, error)
    }
  }

  private func canonicalPort(since launchDate: Date, problem: inout String?) -> Int? {
    do {
      guard let record = try CanonicalServerRecord.read(dataDirectory: dataDirectory),
        record.modified >= launchDate.addingTimeInterval(-2)
      else { return nil }
      return record.port
    } catch {
      problem = error.message
      return nil
    }
  }

  static func announcedPort(in line: String) -> Int? {
    guard let range = line.range(of: "Starting omnigent server on ") else { return nil }
    let address = line[range.upperBound...].prefix { !$0.isWhitespace }
    guard let colon = address.lastIndex(of: ":"),
      let port = Int(address[address.index(after: colon)...]), (1...65_535).contains(port)
    else { return nil }
    return port
  }

  func serverExited(_ run: ProcessRun, _ exit: LocalProcessExit) {
    // Startup failures belong to `waitForServerReady`, deliberate stops to `stopServer`.
    guard serverRun === run, !run.stopRequested, let readyAt = run.readyAt else { return }
    clearRun(run)
    guard run.ownership != .adopted else {
      serverLog.appendEvent("The server started outside Omnigent stopped.")
      server = .stopped
      return
    }
    serverCrashed(exit, uptime: dependencies.clock.now - readyAt)
  }

  private func serverCrashed(_ exit: LocalProcessExit, uptime: Duration?) {
    handleCrash(
      kind: .server, exit: exit, uptime: uptime,
      setCrashed: { self.server = .crashed(exit, restartAt: $0) },
      onLimitReached: { self.fail(.server, $0) },
      restartMessage: { "Restarting in \($0) s (attempt \($1) of \($2))." },
      restart: { [weak self] attempt in
        await self?.startServer(trigger: .restart(attempt: attempt))
      })
  }
}

extension Duration {
  var timeInterval: TimeInterval {
    let parts = components
    return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
  }
}

extension LocalServerManager {
  private static let droppedEnvironmentPrefixes = [
    "DYLD_", "__XPC_", "XPC_", "__CF", "APP_SANDBOX_", "OS_ACTIVITY_", "FORCE_COLOR",
    "CLICOLOR_FORCE",
  ]
  static let fallbackShellDirectories = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]

  func childEnvironment(_ resolution: LocalCLIResolution) -> [String: String] {
    var environment = dependencies.environment.filter { key, _ in
      !Self.droppedEnvironmentPrefixes.contains { key.hasPrefix($0) }
    }
    let shellDirs =
      resolution.loginShellPath?.split(separator: ":").map(String.init)
      ?? Self.fallbackShellDirectories
    environment["PATH"] = mergedPath(
      leading: [resolution.command.executable.deletingLastPathComponent().path],
      shellDirectories: shellDirs, knownFirst: false)
    environment["HOME"] = environment["HOME"] ?? dependencies.homeDirectory.path
    environment["PYTHONUNBUFFERED"] = "1"
    // Naming stderr streams CLI logs into the log window while still writing its log file.
    environment["OMNIGENT_LOG_TO_STDERR"] = "1"
    environment["OMNIGENT_LOG_TTY_FD"] = "2"
    environment["NO_COLOR"] = "1"
    environment["OMNIGENT_DATA_DIR"] = dataDirectory.path
    return environment
  }

  func mergedPath(leading: [String], shellDirectories: [String], knownFirst: Bool) -> String {
    let known = LocalCLIDiscovery(
      configuredPath: nil, developmentCheckout: nil, system: dependencies.cliSystem
    ).knownDirectories
    let candidates =
      knownFirst ? known + leading + shellDirectories : leading + shellDirectories + known
    var directories: [String] = []
    for directory in candidates where !directory.isEmpty && !directories.contains(directory) {
      directories.append(directory)
    }
    return directories.joined(separator: ":")
  }

  static func serverFeatures(_ existing: String?) -> String {
    [existing, "harness_install"].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ",")
  }

  func cliLaunch(
    _ resolution: LocalCLIResolution, _ subcommand: [String],
    extraEnvironment: [String: String] = [:]
  ) -> LocalProcessLaunch {
    var environment = childEnvironment(resolution)
    for (key, value) in extraEnvironment { environment[key] = value }
    return LocalProcessLaunch(
      executable: resolution.command.executable,
      arguments: resolution.command.arguments(subcommand),
      environment: environment, workingDirectory: dependencies.homeDirectory)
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
    let processLog = log(for: run.kind)
    if run.exit == nil, case .failure(let error) = await terminate(run, log: processLog) {
      note(error, in: processLog)
    }
    clearRun(run)
  }

  func handleCrash(
    kind: LocalServerRecord.Kind, exit: LocalProcessExit, uptime: Duration?,
    setCrashed: (Date?) -> Void, onLimitReached: (LocalServerError) -> Void,
    restartMessage: (_ delaySeconds: Int64, _ attempt: Int, _ maxAttempts: Int) -> String,
    restart: @escaping (Int) async -> Void
  ) {
    let processLog = log(for: kind)
    let policy = dependencies.restartPolicy
    guard preferences.restartOnCrash else {
      setCrashed(nil)
      reportIssue(.exitedBeforeReady(exit, lastLines: processLog.lastProcessLines(10)))
      return
    }
    let attempt = policy.attempt(
      after: kind == .server ? serverCrashes : hostCrashes, uptime: uptime)
    if kind == .server { serverCrashes = attempt } else { hostCrashes = attempt }
    guard let delay = policy.delay(forAttempt: attempt) else {
      onLimitReached(.restartLimitReached(attempts: attempt - 1, lastExit: exit))
      return
    }
    setCrashed(Date().addingTimeInterval(delay.timeInterval))
    processLog.appendEvent(
      restartMessage(delay.components.seconds, attempt, policy.maximumAttempts))
    let clock = dependencies.clock
    let task = Task {
      do { try await clock.sleep(for: delay) } catch { return }
      await restart(attempt)
    }
    if kind == .server { serverRestart = task } else { hostRestart = task }
  }

  func readRecord(_ kind: LocalServerRecord.Kind) -> LocalServerRecord? {
    recording(kind) { try dependencies.records.read(kind) }.flatMap(\.self)
  }

  private func recording<Result>(
    _ kind: LocalServerRecord.Kind, _ body: () throws -> Result
  ) -> Result? {
    do {
      return try body()
    } catch let error as LocalServerError {
      note(error, in: log(for: kind))
      return nil
    } catch {
      log(for: kind).appendEvent(error.localizedDescription)
      return nil
    }
  }

  func isAlive(_ process: LocalProcessIdentity) -> Bool {
    dependencies.runner.identity(of: process.pid) == process
  }

  func terminateRecovered(_ record: LocalServerRecord) async {
    let processLog = log(for: record.kind)
    let run = watch(
      kind: record.kind, ownership: .recovered, identity: record.process,
      commandLine: record.commandLine, onExit: { _, _ in })
    if case .failure(let error) = await terminate(run, log: processLog) {
      note(error, in: processLog)
    }
    run.cancelTasks()
  }

  func spawn(
    _ launch: LocalProcessLaunch, kind: LocalServerRecord.Kind, log: LocalProcessLog,
    onLine: @escaping (ProcessRun, String) -> Void,
    onExit: @escaping (ProcessRun, LocalProcessExit) -> Void
  ) throws(LocalServerError) -> ProcessRun {
    let handle = try dependencies.runner.launch(launch)
    let run = ProcessRun(
      kind: kind, ownership: .owned, handle: handle, pid: handle.pid,
      identity: dependencies.runner.identity(of: handle.pid), commandLine: launch.commandLine)
    log.appendEvent("Started \(launch.commandLine) (PID \(handle.pid)).")
    let output = Task {
      for await chunk in handle.output {
        for line in log.append(chunk) { onLine(run, line) }
      }
      log.flush()
      run.outputFinished = true
    }
    let exit = Task {
      let exit = await handle.waitForExit()
      // Bound pipe drain so a grandchild holding FDs open cannot block exit handling.
      await firstOf(output, orSeconds: 2)
      run.exit = exit
      log.appendEvent("The process \(exit.summary).")
      onExit(run, exit)
    }
    run.tasks = [output, exit]
    return run
  }

  func watch(
    kind: LocalServerRecord.Kind, ownership: LocalServiceOwnership,
    identity: LocalProcessIdentity, commandLine: String,
    onExit: @escaping (ProcessRun, LocalProcessExit) -> Void
  ) -> ProcessRun {
    let run = ProcessRun(
      kind: kind, ownership: ownership, handle: nil, pid: identity.pid, identity: identity,
      commandLine: commandLine)
    run.outputFinished = true
    let runner = dependencies.runner
    run.tasks = [
      Task {
        await runner.waitForExit(ofUnrelated: identity.pid)
        guard !Task.isCancelled else { return }
        run.exit = .unknown
        onExit(run, .unknown)
      }
    ]
    return run
  }

  func terminate(_ run: ProcessRun, log: LocalProcessLog) async -> Result<Void, LocalServerError> {
    run.stopRequested = true
    for (signal, grace) in [
      (LocalProcessSignal.interrupt, dependencies.timing.stopGrace), (.kill, .seconds(5)),
    ] {
      guard run.exit == nil else { return .success(()) }
      if signal == .kill {
        log.appendEvent("Still running after \(grace.components.seconds) seconds; killing it.")
      }
      do { try send(signal, to: run) } catch { return .failure(error) }
      if await waitForExit(run, within: grace) { return .success(()) }
    }
    return .failure(
      .commandFailed(command: "kill -9 \(run.pid)", exit: nil, output: "the process did not exit"))
  }

  func send(_ signal: LocalProcessSignal, to run: ProcessRun) throws(LocalServerError) {
    if let handle = run.handle {
      try handle.send(signal)
      return
    }
    guard let identity = run.identity, dependencies.runner.identity(of: run.pid) == identity else {
      run.exit = run.exit ?? .unknown
      return
    }
    try dependencies.runner.send(signal, toGroupOf: run.pid)
  }

  func waitForExit(_ run: ProcessRun, within duration: Duration) async -> Bool {
    let deadline = dependencies.clock.now + duration
    while run.exit == nil {
      guard dependencies.clock.now < deadline, await sleepStep(.milliseconds(100)) else {
        return run.exit != nil
      }
    }
    return true
  }

  func sleepStep(_ duration: Duration) async -> Bool {
    do {
      try await dependencies.clock.sleep(for: duration)
      return true
    } catch {
      return false
    }
  }

  func runCLI(_ subcommand: [String], log: LocalProcessLog) async -> Result<Void, LocalServerError>
  {
    guard let resolution = await resolveCLI() else { return .failure(cliError) }
    let launch = cliLaunch(resolution, subcommand)
    log.appendEvent("Running \(launch.commandLine).")
    return await runLoggedCommand(launch, timeout: dependencies.timing.command, log: log)
  }

  func runLoggedCommand(
    _ launch: LocalProcessLaunch, timeout: Duration, log: LocalProcessLog
  ) async -> Result<Void, LocalServerError> {
    do {
      let result = try await LocalCommand.run(
        launch, runner: dependencies.runner, clock: dependencies.clock, timeout: timeout)
      for line in result.combinedOutput.split(whereSeparator: \.isNewline) {
        log.appendEvent(String(line))
      }
      guard result.exit.isSuccess else {
        return .failure(
          .commandFailed(
            command: launch.commandLine, exit: result.exit, output: result.combinedOutput))
      }
      return .success(())
    } catch {
      return .failure(error)
    }
  }

  func writeRecord(for run: ProcessRun) {
    guard let identity = run.identity else {
      log(for: run.kind).appendEvent("PID \(run.pid) exited before it could be recorded.")
      return
    }
    let record = LocalServerRecord(
      kind: run.kind, process: identity, port: run.port, serverURL: run.serverURL,
      commandLine: run.commandLine)
    _ = recording(run.kind) { try dependencies.records.write(record) }
  }

  func removeRecord(_ kind: LocalServerRecord.Kind) {
    _ = recording(kind) { try dependencies.records.remove(kind) }
  }
}

func firstOf(_ task: Task<Void, Never>, orSeconds seconds: Int) async {
  await withTaskGroup(of: Void.self) { group in
    group.addTask { await task.value }
    group.addTask { do { try await Task.sleep(for: .seconds(seconds)) } catch {} }
    await group.next()
    group.cancelAll()
  }
}
