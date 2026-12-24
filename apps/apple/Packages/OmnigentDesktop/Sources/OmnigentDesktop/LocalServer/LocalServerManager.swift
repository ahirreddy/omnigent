public import Foundation
public import Observation

/// The CLI lookup's state.
nonisolated public enum LocalCLIState: Equatable, Sendable {
  /// Not looked for yet.
  case notChecked
  /// Looking.
  case checking
  /// Found.
  case found(LocalCLIResolution)
  /// Not found, or the configured path is invalid.
  case missing(LocalServerError)

  /// The resolution when found.
  public var resolution: LocalCLIResolution? {
    if case .found(let resolution) = self { return resolution }
    return nil
  }
}

/// Runs Omnigent entirely on this Mac: starts, adopts, supervises and stops `omnigent server`
/// and, with the user's confirmation, `omnigent host`, as the Electron shell's `server_manager.js`
/// does.
///
/// - Server: `omnigent server --host 127.0.0.1 --no-open` in the foreground under the app, so its
///   output streams into `serverLog`. With an automatic port it is the CLI's canonical local
///   server (6767, or a free port when that is taken), registered in `<data dir>/local_server.pid`
///   so `omnigent run` in Terminal reuses it. A fixed port runs a dedicated server with
///   `--port`. Ready means `/health` answers `{"status":"ok"}` and the manifest is valid or 404.
/// - Host: `omnigent host --server <url> --non-interactive`, only after `confirmHostMode`
///   approves, because host mode runs agents with this user's permissions. Connected means the
///   CLI printed its `✓ Connected` line. Hosting is never started automatically.
/// - Ownership: a process this launch spawned is `.owned`. One an earlier launch spawned and left
///   behind (the app crashed; macOS has no parent-death signal) is found through the app's
///   record and is `.recovered`: a server is reused and a host is stopped, since consent to host
///   lasts one session. A server started in Terminal is `.adopted` and never stopped on quit.
/// - Crashes: an owned process that exits on its own restarts with `restartPolicy` backoff when
///   `preferences.restartOnCrash` is on.
/// - Errors: every failure becomes `server`, `host` or `cli` state and goes to `reportIssue`.
@Observable
public final class LocalServerManager {
  /// Timeouts and polling.
  public struct Timing: Sendable {
    /// How long a server may take to become ready. A first boot runs migrations; the CLI allows
    /// up to 120 seconds.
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

  /// Asks the user to allow host mode for a server. Defaults to declining; the desktop binds it
  /// to `HostModeConfirmation.confirm`.
  @ObservationIgnored public var confirmHostMode: (URL) async -> Bool = { _ in false }
  /// Called when a server becomes ready or is adopted.
  @ObservationIgnored public var onServerReady:
    (LocalServerEndpoint, LocalServerStartTrigger) ->
      Void = { _, _ in }
  /// Receives every error, in addition to the state.
  @ObservationIgnored public var reportIssue: (LocalServerError) -> Void = { _ in }

  @ObservationIgnored let dependencies: Dependencies
  @ObservationIgnored var serverRun: ProcessRun?
  @ObservationIgnored var hostRun: ProcessRun?
  @ObservationIgnored var serverCrashes = 0
  @ObservationIgnored var hostCrashes = 0
  @ObservationIgnored var serverRestart: Task<Void, Never>?
  @ObservationIgnored var hostRestart: Task<Void, Never>?
  @ObservationIgnored private var cliCacheKey: CLICacheKey?

  /// Creates a manager. Nothing runs until `launch()` or a start call.
  public init(
    capability: LocalServerCapability, preferences: LocalServerPreferences,
    dependencies: Dependencies = .live()
  ) {
    self.capability = capability
    self.preferences = preferences
    self.dependencies = dependencies
    switch capability {
    case .available:
      server = .stopped
      host = .stopped
    case .unavailable(let reason):
      server = .unavailable(reason)
      host = .unavailable(reason)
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
  /// Release builds return `nil`.
  public static var sourceCheckout: URL? {
    #if DEBUG
      // apps/apple/Packages/OmnigentDesktop/Sources/OmnigentDesktop/LocalServer/<file>.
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

  /// At app launch: stops a host an earlier launch left behind, finds the CLI, reuses a running
  /// server, and starts one when `preferences.startOnLaunch` is on.
  public func launch() async {
    guard capability.isAvailable else { return }
    await stopLeftoverHost()
    server = .checking
    if let found = await existingServer() {
      adopt(found, trigger: .launch)
      return
    }
    server = .stopped
    guard preferences.startOnLaunch else {
      await resolveCLI()
      return
    }
    await startServer(trigger: .launch)
  }

  /// Looks for the CLI again, for Settings > Refresh and after the CLI path changes.
  public func refreshCLI() async {
    cliCacheKey = nil
    await resolveCLI()
  }

  /// Stops what the app started (owned and recovered processes) and leaves adopted ones running.
  /// Call when the app quits.
  public func stopOwnedProcesses() async {
    if hostRun?.ownership.stopsOnQuit == true { await disconnectHost() }
    if serverRun?.ownership.stopsOnQuit == true { await stopServer() }
  }

  /// Waits for scheduled restarts to run, for tests.
  func waitForScheduledRestarts() async {
    while let task = serverRestart ?? hostRestart {
      await task.value
      if serverRestart == task { serverRestart = nil }
      if hostRestart == task { hostRestart = nil }
    }
  }

  /// The cached CLI, or a fresh lookup when the configured path changed.
  @discardableResult
  func resolveCLI() async -> LocalCLIResolution? {
    let key = CLICacheKey(configuredPath: preferences.cliPath)
    if let fixed = dependencies.fixedCLI {
      cli = .found(fixed)
      return fixed
    }
    if cliCacheKey == key, let resolution = cli.resolution { return resolution }
    cli = .checking
    let discovery = LocalCLIDiscovery(
      configuredPath: preferences.cliPath, developmentCheckout: dependencies.developmentCheckout,
      system: dependencies.cliSystem)
    do {
      let resolution = try await discovery.discover()
      cli = .found(resolution)
      cliCacheKey = key
      for warning in resolution.warnings { serverLog.appendEvent(warning) }
      return resolution
    } catch {
      cli = .missing(error)
      cliCacheKey = nil
      return nil
    }
  }

  /// Why the CLI is unavailable, after `resolveCLI()` returned `nil`.
  var cliError: LocalServerError {
    if case .missing(let error) = cli { return error }
    return .cliNotFound(searched: [])
  }

  /// Records an error as state and reports it.
  private func failServer(_ error: LocalServerError) {
    server = .failed(error)
    note(error, in: serverLog)
  }

  /// Records a host error as state and reports it.
  func failHost(_ error: LocalServerError) {
    host = .failed(error)
    note(error, in: hostLog)
  }

  /// Logs and reports an error that does not change state, such as an unreadable stale record.
  func note(_ error: LocalServerError, in log: LocalProcessLog) {
    log.appendEvent(error.message)
    reportIssue(error)
  }

  func log(for kind: LocalServerRecord.Kind) -> LocalProcessLog {
    kind == .server ? serverLog : hostLog
  }
}

/// What a cached CLI lookup depended on.
struct CLICacheKey: Equatable {
  var configuredPath: String?
}

/// One supervised process: spawned by this launch (`handle` set) or found through a record.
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

/// The local server: start, readiness, crashes, restarts and stop.
extension LocalServerManager {
  /// How waiting for readiness ended.
  enum ServerReadiness {
    case ready(LocalServerEndpoint)
    /// The canonical CLI found a healthy server and exited 0 to let it be reused.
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
      failServer(cliError)
      return
    }
    if let port = preferences.port {
      do {
        guard try dependencies.runner.isLoopbackPortAvailable(port) else {
          failServer(.portUnavailable(port: port))
          return
        }
      } catch {
        failServer(error)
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

  /// Stops the server. One the app started is signaled; one started outside the app is stopped
  /// with `omnigent server stop`, because the user asked. A host the app started for this server
  /// is stopped first, since it cannot work without it.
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
    switch result {
    case .success: server = .stopped
    case .failure(let error): failServer(error)
    }
  }

  /// `omnigent server --host 127.0.0.1 --no-open`, plus `--port` for a fixed port.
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
        onLine: { run, line in
          if run.port == nil { run.port = Self.announcedPort(in: line) }
        },
        onExit: { [weak self] run, exit in self?.serverExited(run, exit) })
    } catch {
      failServer(error)
      return
    }
    run.port = preferences.port
    serverRun = run
    writeRecord(for: run, log: serverLog)
    switch await waitForServerReady(run) {
    case .ready(let endpoint):
      run.readyAt = dependencies.clock.now
      writeRecord(for: run, log: serverLog)
      server = .running(endpoint, .owned)
      serverLog.appendEvent("Ready at \(endpoint.url.absoluteString).")
      onServerReady(endpoint, trigger)
    case .reuseExisting:
      clearRun(run)
      if let found = await existingServer() {
        adopt(found, trigger: trigger)
      } else {
        failServer(.exitedBeforeReady(.exited(0), lastLines: serverLog.lastProcessLines(10)))
      }
    case .failed(let error):
      await terminateAndClear(run)
      if case .restart = trigger {
        serverLog.appendEvent(error.message)
        serverCrashed(run.exit ?? .unknown, uptime: nil)
      } else {
        failServer(error)
      }
    case .stopRequested:
      return
    }
  }

  /// Polls until the server answers `/health` and its manifest, it exits, or time runs out.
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

  /// One probe of the run's port: an outcome when ready or rejected, `nil` to keep waiting.
  private func probeOnce(_ run: ProcessRun, problem: inout String?) async -> ServerReadiness? {
    guard let port = run.port else {
      problem = problem ?? "the server has not reported its port yet"
      return nil
    }
    guard let endpoint = LocalServerEndpoint(port: port, pid: run.pid, manifest: nil) else {
      return .failed(.spawnSetupFailed("port \(port) is out of range"))
    }
    switch await dependencies.probe.probe(endpoint.url) {
    case .ready(let manifest):
      var ready = endpoint
      ready.manifest = manifest
      return .ready(ready)
    case .notReady(let reason):
      problem = reason
      return nil
    case .rejected(let reason):
      return .failed(.notAnOmnigentServer(url: endpoint.url, detail: reason))
    }
  }

  /// The port in the CLI's pidfile when it was written after `launchDate`, which is how the
  /// canonical server reports a fallback port.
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

  /// The port in the CLI's startup line `Starting omnigent server on 127.0.0.1:6767`.
  static func announcedPort(in line: String) -> Int? {
    let marker = "Starting omnigent server on "
    guard let range = line.range(of: marker) else { return nil }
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

  /// Schedules a restart with backoff, or gives up.
  private func serverCrashed(_ exit: LocalProcessExit, uptime: Duration?) {
    handleCrash(
      kind: .server, exit: exit, uptime: uptime,
      hooks: CrashHooks(
        setCrashed: { self.server = .crashed(exit, restartAt: $0) },
        onLimitReached: { self.failServer($0) },
        restartMessage: { "Restarting in \($0) s (attempt \($1) of \($2))." },
        restart: { [weak self] attempt in
          await self?.startServer(trigger: .restart(attempt: attempt))
        }))
  }
}

extension Duration {
  /// Seconds as a `TimeInterval`.
  var timeInterval: TimeInterval {
    let parts = components
    return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
  }
}

/// Spawning, watching and stopping processes, shared by the server and the host.
extension LocalServerManager {
  /// Environment variables never passed to children: Xcode's dylib injection, XPC and
  /// CoreFoundation bookkeeping, and the sandbox marker.
  private static let droppedEnvironmentPrefixes = [
    "DYLD_", "__XPC_", "XPC_", "__CF", "APP_SANDBOX_", "OS_ACTIVITY_", "FORCE_COLOR",
    "CLICOLOR_FORCE",
  ]

  /// The children's environment with the login shell's `PATH`, unbuffered Python, stderr logs,
  /// and the configured data directory.
  func childEnvironment(_ resolution: LocalCLIResolution) -> [String: String] {
    var environment = dependencies.environment.filter { key, _ in
      !Self.droppedEnvironmentPrefixes.contains { key.hasPrefix($0) }
    }
    let shellPath = resolution.loginShellPath ?? "/usr/bin:/bin:/usr/sbin:/sbin"
    environment["PATH"] = mergedPath(
      leading: [resolution.command.executable.deletingLastPathComponent().path],
      shellDirectories: shellPath.split(separator: ":").map(String.init),
      knownFirst: false)
    environment["HOME"] = environment["HOME"] ?? dependencies.homeDirectory.path
    environment["PYTHONUNBUFFERED"] = "1"
    // Naming stderr streams CLI logs into the log window while still writing its log file.
    environment["OMNIGENT_LOG_TO_STDERR"] = "1"
    environment["OMNIGENT_LOG_TTY_FD"] = "2"
    environment["NO_COLOR"] = "1"
    environment["OMNIGENT_DATA_DIR"] = dataDirectory.path
    return environment
  }

  /// Deduplicates `PATH` entries combining shell directories with known CLI install locations.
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

  /// The features for this app's own server, adding one-click agent installs: the server and
  /// its host are this Mac, for this user. An explicit `-harness_install` still wins.
  static func serverFeatures(_ existing: String?) -> String {
    [existing, "harness_install"].compactMap { $0 }.filter { !$0.isEmpty }
      .joined(separator: ",")
  }

  /// Builds a launch descriptor for a CLI subcommand.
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

  /// Cancels a run's tasks, clears its active slot if still current, and removes its record.
  func clearRun(_ run: ProcessRun) {
    run.cancelTasks()
    switch run.kind {
    case .server:
      if serverRun === run { serverRun = nil }
    case .host:
      if hostRun === run { hostRun = nil }
    }
    if run.ownership != .adopted { removeRecord(run.kind, log: log(for: run.kind)) }
  }

  /// Terminates a still-running process if needed, then clears its slot and record.
  func terminateAndClear(_ run: ProcessRun) async {
    let processLog = log(for: run.kind)
    if run.exit == nil, case .failure(let error) = await terminate(run, log: processLog) {
      note(error, in: processLog)
    }
    clearRun(run)
  }

  /// Callbacks customizing crash state updates and restart execution per process kind.
  struct CrashHooks {
    let setCrashed: (Date?) -> Void
    let onLimitReached: (LocalServerError) -> Void
    let restartMessage: (_ delaySeconds: Int64, _ attempt: Int, _ maxAttempts: Int) -> String
    let restart: (Int) async -> Void
  }

  /// Schedules a backoff restart after a server or host crash, or transitions to failed at limit.
  func handleCrash(
    kind: LocalServerRecord.Kind, exit: LocalProcessExit, uptime: Duration?, hooks: CrashHooks
  ) {
    let processLog = log(for: kind)
    let policy = dependencies.restartPolicy
    guard preferences.restartOnCrash else {
      hooks.setCrashed(nil)
      reportIssue(.exitedBeforeReady(exit, lastLines: processLog.lastProcessLines(10)))
      return
    }
    let attempt = policy.attempt(
      after: kind == .server ? serverCrashes : hostCrashes, uptime: uptime)
    if kind == .server { serverCrashes = attempt } else { hostCrashes = attempt }
    guard let delay = policy.delay(forAttempt: attempt) else {
      hooks.onLimitReached(.restartLimitReached(attempts: attempt - 1, lastExit: exit))
      return
    }
    hooks.setCrashed(Date().addingTimeInterval(delay.timeInterval))
    processLog.appendEvent(
      hooks.restartMessage(delay.components.seconds, attempt, policy.maximumAttempts))
    let clock = dependencies.clock
    let restart = hooks.restart
    let task = Task {
      do {
        try await clock.sleep(for: delay)
      } catch {
        return  // Cancelled by Stop or quit.
      }
      await restart(attempt)
    }
    if kind == .server { serverRestart = task } else { hostRestart = task }
  }

  /// Reads a stored process record, noting any error in the corresponding log.
  func readRecord(_ kind: LocalServerRecord.Kind) -> LocalServerRecord? {
    do {
      return try dependencies.records.read(kind)
    } catch {
      note(error, in: log(for: kind))
      return nil
    }
  }

  /// Whether `process` still matches the live process with its PID.
  func isAlive(_ process: LocalProcessIdentity) -> Bool {
    dependencies.runner.identity(of: process.pid) == process
  }

  /// Terminates a recovered process from a previous launch and cancels its watcher.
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

  /// Spawns a process and starts consuming its output and exit.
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
      // Read output up to the exit so error messages include the last lines, but not forever:
      // a grandchild can hold the pipes open after the process itself exited.
      await firstOf(output, orSeconds: 2)
      run.exit = exit
      log.appendEvent("The process \(exit.summary).")
      onExit(run, exit)
    }
    run.tasks = [output, exit]
    return run
  }

  /// Wraps a process the app did not spawn in this launch and watches for its exit.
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

  /// SIGINT (as Control-C in Terminal), then SIGKILL after `timing.stopGrace`.
  func terminate(_ run: ProcessRun, log: LocalProcessLog) async -> Result<Void, LocalServerError> {
    run.stopRequested = true
    for (signal, grace) in [
      (LocalProcessSignal.interrupt, dependencies.timing.stopGrace), (.kill, .seconds(5)),
    ] {
      guard run.exit == nil else { return .success(()) }
      if signal == .kill {
        log.appendEvent("Still running after \(grace.components.seconds) seconds; killing it.")
      }
      do {
        try send(signal, to: run)
      } catch {
        return .failure(error)
      }
      if await waitForExit(run, within: grace) { return .success(()) }
    }
    return .failure(
      .commandFailed(
        command: "kill -9 \(run.pid)", exit: nil, output: "the process did not exit"))
  }

  /// Signals a run's process group. For a process the app did not spawn this launch, the
  /// identity is checked first, so a reused PID is never signaled.
  func send(_ signal: LocalProcessSignal, to run: ProcessRun) throws(LocalServerError) {
    if let handle = run.handle {
      try handle.send(signal)
      return
    }
    guard let identity = run.identity, dependencies.runner.identity(of: run.pid) == identity
    else {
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

  /// Sleeps one poll step, returning `false` if cancelled.
  func sleepStep(_ duration: Duration) async -> Bool {
    do {
      try await dependencies.clock.sleep(for: duration)
      return true
    } catch {
      return false
    }
  }

  /// Runs a short CLI command such as `server stop`.
  func runCLI(_ subcommand: [String], log: LocalProcessLog) async -> Result<
    Void, LocalServerError
  > {
    guard let resolution = await resolveCLI() else { return .failure(cliError) }
    let launch = cliLaunch(resolution, subcommand)
    log.appendEvent("Running \(launch.commandLine).")
    return await runLoggedCommand(launch, timeout: dependencies.timing.command, log: log)
  }

  /// Runs a command with a timeout, appending its combined output lines to `log`.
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

  /// Writes a record, reporting a failure without stopping the process: the record only helps
  /// a later launch.
  func writeRecord(for run: ProcessRun, log: LocalProcessLog) {
    guard let identity = run.identity else {
      // The process exited before its start time could be read; there is nothing to find later.
      log.appendEvent("PID \(run.pid) exited before it could be recorded.")
      return
    }
    let record = LocalServerRecord(
      kind: run.kind, process: identity, port: run.port, serverURL: run.serverURL,
      commandLine: run.commandLine)
    do {
      try dependencies.records.write(record)
    } catch {
      note(error, in: log)
    }
  }

  /// Removes a record, reporting a failure.
  func removeRecord(_ kind: LocalServerRecord.Kind, log: LocalProcessLog) {
    do {
      try dependencies.records.remove(kind)
    } catch {
      note(error, in: log)
    }
  }
}

/// Waits for `task` to finish or for `seconds` of real time, whichever comes first.
func firstOf(_ task: Task<Void, Never>, orSeconds seconds: Int) async {
  await withTaskGroup(of: Void.self) { group in
    group.addTask { await task.value }
    group.addTask {
      do {
        try await Task.sleep(for: .seconds(seconds))
      } catch {
        return  // Cancelled because the task finished first.
      }
    }
    await group.next()
    group.cancelAll()
  }
}
