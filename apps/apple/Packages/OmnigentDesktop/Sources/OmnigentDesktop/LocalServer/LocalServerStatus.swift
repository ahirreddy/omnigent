public import Foundation
public import Observation

/// Who started a process, which decides whether quitting the app stops it.
nonisolated public enum LocalServiceOwnership: Equatable, Sendable {
  /// This launch of the app spawned it.
  case owned
  /// An earlier launch spawned it and quit without stopping it (it crashed); found through the
  /// app's record, so this launch stops it on quit as if it had started it.
  case recovered
  /// Started outside the app, for example `omnigent server` in Terminal. Never stopped on quit.
  case adopted

  /// Whether the app stops it when it quits.
  public var stopsOnQuit: Bool { self != .adopted }

  /// "Started by Omnigent", "Started outside Omnigent".
  public var label: String {
    switch self {
    case .owned: "Started by Omnigent"
    case .recovered: "Started by Omnigent before it last quit"
    case .adopted: "Started outside Omnigent"
    }
  }
}

/// A ready local server.
nonisolated public struct LocalServerEndpoint: Equatable, Sendable {
  /// `http://127.0.0.1:<port>`.
  public var url: URL
  /// The TCP port.
  public var port: Int
  /// The server's PID when known.
  public var pid: Int32?
  /// What its manifest advertised; `nil` for servers older than the manifest route.
  public var manifest: LocalServerManifest?

  /// Creates an endpoint, or `nil` when `port` is outside 1...65535.
  /// - Parameters:
  ///   - port: The loopback port.
  ///   - pid: The PID.
  ///   - manifest: The manifest.
  public init?(port: Int, pid: Int32?, manifest: LocalServerManifest?) {
    guard let url = Self.loopbackURL(port: port) else { return nil }
    self.url = url
    self.port = port
    self.pid = pid
    self.manifest = manifest
  }

  /// `http://127.0.0.1:<port>`, the URL the CLI records and prints.
  /// - Parameter port: The port.
  /// - Returns: The URL, or `nil` when `port` is outside 1...65535.
  public static func loopbackURL(port: Int) -> URL? {
    guard (1...65_535).contains(port) else { return nil }
    var components = URLComponents()
    components.scheme = "http"
    components.host = "127.0.0.1"
    components.port = port
    return components.url
  }
}

/// Why the manager started a server, which decides whether the app offers to open a window.
nonisolated public enum LocalServerStartTrigger: Equatable, Sendable {
  /// The user chose Start Server.
  case user
  /// A window's "Get started locally", which connects that window itself.
  case window
  /// Settings > Local Server > Start when Omnigent opens.
  case launch
  /// An automatic restart after a crash.
  case restart(attempt: Int)
}

/// The local server's state.
nonisolated public enum LocalServerStatus: Equatable, Sendable {
  /// Local processes are off for this build.
  case unavailable(LocalServerUnavailableReason)
  /// Not running.
  case stopped
  /// Looking for the CLI or a server that is already running.
  case checking
  /// Spawned and waiting for `/health` and the manifest.
  case starting(LocalServerStartTrigger)
  /// Ready.
  case running(LocalServerEndpoint, LocalServiceOwnership)
  /// Stopping.
  case stopping
  /// It exited on its own. `restartAt` is set while a restart is scheduled.
  case crashed(LocalProcessExit, restartAt: Date?)
  /// Starting or stopping failed.
  case failed(LocalServerError)

  /// The endpoint while running.
  public var endpoint: LocalServerEndpoint? {
    if case .running(let endpoint, _) = self { return endpoint }
    return nil
  }

  /// Who started it, while running.
  public var ownership: LocalServiceOwnership? {
    if case .running(_, let ownership) = self { return ownership }
    return nil
  }

  /// Whether Start Server is meaningful now.
  public var canStart: Bool {
    switch self {
    case .stopped, .failed, .crashed(_, restartAt: nil): true
    default: false
    }
  }

  /// Whether Stop Server is meaningful now.
  public var canStop: Bool {
    switch self {
    case .running, .starting, .crashed(_, restartAt: .some): true
    default: false
    }
  }

  /// A short description for menus and Settings.
  public var summary: String {
    switch self {
    case .unavailable: "Unavailable in this edition"
    case .stopped: "Not running"
    case .checking: "Checking\u{2026}"
    case .starting(.restart(let attempt)): "Restarting (attempt \(attempt))\u{2026}"
    case .starting: "Starting\u{2026}"
    case .running(let endpoint, _): "Running at \(endpoint.url.absoluteString)"
    case .stopping: "Stopping\u{2026}"
    case .crashed(let exit, let restartAt):
      restartAt == nil ? "Crashed: \(exit.summary)" : "Crashed; restarting soon"
    case .failed(let error): error.message
    }
  }
}

/// The host connection's state: this Mac running agent work for a server.
nonisolated public enum LocalHostStatus: Equatable, Sendable {
  /// Local processes are off for this build.
  case unavailable(LocalServerUnavailableReason)
  /// Not hosting.
  case stopped
  /// Waiting for the user to allow host mode.
  case awaitingConfirmation(serverURL: URL)
  /// Spawned and waiting for `omnigent host` to report it connected.
  case connecting(serverURL: URL)
  /// Connected and taking work.
  case connected(serverURL: URL, LocalServiceOwnership)
  /// Stopping.
  case stopping
  /// It exited on its own. `restartAt` is set while a restart is scheduled.
  case crashed(serverURL: URL, LocalProcessExit, restartAt: Date?)
  /// Starting or stopping failed.
  case failed(LocalServerError)

  /// The server being hosted for, while connecting or connected.
  public var serverURL: URL? {
    switch self {
    case .awaitingConfirmation(let url), .connecting(let url), .connected(let url, _),
      .crashed(let url, _, _):
      url
    default: nil
    }
  }

  /// Whether Start Host is meaningful now.
  public var canStart: Bool {
    switch self {
    case .stopped, .failed, .crashed(_, _, restartAt: nil): true
    default: false
    }
  }

  /// Whether Stop Host is meaningful now.
  public var canStop: Bool {
    switch self {
    case .connecting, .connected, .crashed(_, _, restartAt: .some): true
    default: false
    }
  }

  /// A short description for menus and Settings.
  public var summary: String {
    switch self {
    case .unavailable: "Unavailable in this edition"
    case .stopped: "Not hosting"
    case .awaitingConfirmation: "Waiting for your confirmation\u{2026}"
    case .connecting(let url): "Connecting to \(url.host() ?? url.absoluteString)\u{2026}"
    case .connected(let url, _): "Hosting for \(url.host() ?? url.absoluteString)"
    case .stopping: "Stopping\u{2026}"
    case .crashed(_, let exit, let restartAt):
      restartAt == nil ? "Crashed: \(exit.summary)" : "Crashed; restarting soon"
    case .failed(let error): error.message
    }
  }
}

/// What the app writes about a process it spawned, so a later launch can find it after a crash.
nonisolated public struct LocalServerRecord: Codable, Equatable, Sendable {
  /// Which process.
  public enum Kind: String, Codable, Sendable, CaseIterable {
    /// `omnigent server`.
    case server
    /// `omnigent host`.
    case host
  }

  /// Which process.
  public var kind: Kind
  /// Its PID and start time. The start time guards against a reused PID.
  public var process: LocalProcessIdentity
  /// The server's port once known; `nil` for hosts and servers still starting.
  public var port: Int?
  /// The server a host connects to.
  public var serverURL: URL?
  /// The command line, for diagnostics.
  public var commandLine: String
  /// When the record was written.
  public var recordedAt: Date

  /// Creates a record.
  /// - Parameters:
  ///   - kind: Which process.
  ///   - process: Its identity.
  ///   - port: The server port.
  ///   - serverURL: The host's server.
  ///   - commandLine: The command line.
  ///   - recordedAt: When.
  public init(
    kind: Kind, process: LocalProcessIdentity, port: Int? = nil, serverURL: URL? = nil,
    commandLine: String, recordedAt: Date = Date()
  ) {
    self.kind = kind
    self.process = process
    self.port = port
    self.serverURL = serverURL
    self.commandLine = commandLine
    self.recordedAt = recordedAt
  }
}

/// Reads and writes `LocalServerRecord`s as JSON files in one directory.
nonisolated public struct LocalServerRecordStore: Sendable {
  /// The directory holding `server.json` and `host.json`.
  public let directory: URL

  /// Creates a store.
  /// - Parameter directory: The directory; created on first write.
  public init(directory: URL) {
    self.directory = directory
  }

  /// `~/Library/Application Support/<bundle identifier>/LocalServer`.
  /// - Parameter bundleIdentifier: Normally `Bundle.main.bundleIdentifier`.
  /// - Returns: The store.
  public static func applicationSupport(bundleIdentifier: String?) -> Self {
    let base = URL.applicationSupportDirectory
      .appending(path: bundleIdentifier ?? "ai.omnigent.desktop", directoryHint: .isDirectory)
    return Self(directory: base.appending(path: "LocalServer", directoryHint: .isDirectory))
  }

  /// The file for a kind.
  /// - Parameter kind: The kind.
  /// - Returns: Its URL.
  public func fileURL(_ kind: LocalServerRecord.Kind) -> URL {
    directory.appending(path: "\(kind.rawValue).json")
  }

  /// Reads a record.
  /// - Parameter kind: Which.
  /// - Returns: The record, or `nil` when none is stored.
  /// - Throws: `LocalServerError.recordFailed` when the file exists but cannot be read.
  public func read(_ kind: LocalServerRecord.Kind) throws(LocalServerError) -> LocalServerRecord? {
    let url = fileURL(kind)
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      throw .recordFailed("reading \(url.path): \(error.localizedDescription)")
    }
    do {
      return try JSONDecoder().decode(LocalServerRecord.self, from: data)
    } catch {
      throw .recordFailed("\(url.path) is not a valid record: \(error)")
    }
  }

  /// Writes a record atomically, readable only by the user.
  /// - Parameter record: The record.
  /// - Throws: `LocalServerError.recordFailed`.
  public func write(_ record: LocalServerRecord) throws(LocalServerError) {
    let url = fileURL(record.kind)
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(record).write(to: url, options: [.atomic])
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    } catch {
      throw .recordFailed("writing \(url.path): \(error.localizedDescription)")
    }
  }

  /// Deletes a record; a missing one is not an error.
  /// - Parameter kind: Which.
  /// - Throws: `LocalServerError.recordFailed`.
  public func remove(_ kind: LocalServerRecord.Kind) throws(LocalServerError) {
    let url = fileURL(kind)
    do {
      try FileManager.default.removeItem(at: url)
    } catch CocoaError.fileNoSuchFile {
      return
    } catch {
      throw .recordFailed("removing \(url.path): \(error.localizedDescription)")
    }
  }
}

/// The CLI's own record of the machine's canonical local server: `<data dir>/local_server.pid`,
/// two lines (PID, then port), written by `omnigent server` and `omnigent server --background`.
/// Mirrors `_read_local_server_pid_file()` in `omnigent/host/local_server.py`.
nonisolated public struct CanonicalServerRecord: Equatable, Sendable {
  /// The recorded PID.
  public var pid: Int32
  /// The recorded port.
  public var port: Int
  /// When the file was last written.
  public var modified: Date

  /// The pidfile path.
  /// - Parameter dataDirectory: The CLI data directory, normally `~/.omnigent`.
  /// - Returns: The path.
  public static func fileURL(dataDirectory: URL) -> URL {
    dataDirectory.appending(path: "local_server.pid")
  }

  /// Parses the two-line format. Like the CLI, a malformed file counts as no record.
  /// - Parameter text: The file contents.
  /// - Returns: `(pid, port)`, or `nil` when malformed.
  public static func parse(_ text: String) -> (pid: Int32, port: Int)? {
    let lines = text.split(whereSeparator: \.isNewline).map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    guard lines.count >= 2, let pid = Int32(lines[0]), let port = Int(lines[1]), pid > 0,
      (1...65_535).contains(port)
    else { return nil }
    return (pid, port)
  }

  /// Reads the pidfile.
  /// - Parameter dataDirectory: The CLI data directory.
  /// - Returns: The record, or `nil` when missing or malformed.
  /// - Throws: `LocalServerError.recordFailed` when it exists but cannot be read.
  public static func read(dataDirectory: URL) throws(LocalServerError) -> Self? {
    let url = fileURL(dataDirectory: dataDirectory)
    let text: String
    let modified: Date
    do {
      text = try String(contentsOf: url, encoding: .utf8)
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      modified = attributes[.modificationDate] as? Date ?? .distantPast
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
      return nil
    } catch {
      throw .recordFailed("reading \(url.path): \(error.localizedDescription)")
    }
    guard let parsed = parse(text) else { return nil }
    return Self(pid: parsed.pid, port: parsed.port, modified: modified)
  }
}

/// Every way managing a local server or host can fail. Each one is shown as state, never dropped.
nonisolated public enum LocalServerError: Error, Equatable, Sendable {
  /// No usable `omnigent` CLI was found. `searched` lists the places tried, in order.
  case cliNotFound(searched: [String])
  /// The CLI path set in Settings is missing or not executable.
  case configuredCLIInvalid(path: String)
  /// `posix_spawn` failed before the process ran.
  case spawnFailed(executable: String, errno: Int32)
  /// A pipe or file action could not be prepared for the child.
  case spawnSetupFailed(String)
  /// The fixed port in Settings is taken by another process.
  case portUnavailable(port: Int)
  /// The process exited before it reported ready.
  case exitedBeforeReady(LocalProcessExit, lastLines: [String])
  /// The process ran but never became ready in time.
  case readinessTimedOut(seconds: Int, lastProblem: String?)
  /// Something answered on the server's port that is not an Omnigent server.
  case notAnOmnigentServer(url: URL, detail: String)
  /// The app's record of the server it started could not be read or written.
  case recordFailed(String)
  /// A short CLI command (`server stop`, `host stop`) failed.
  case commandFailed(command: String, exit: LocalProcessExit?, output: String)
  /// Hosting needs a server URL: start the local server or open a server window first.
  case noServerForHost
  /// `omnigent host` could not sign in to the server non-interactively.
  case hostAuthenticationRequired(serverURL: URL, detail: String)
  /// The process crashed `attempts` times in a row and is no longer restarted.
  case restartLimitReached(attempts: Int, lastExit: LocalProcessExit)
  /// Local processes are off for this build.
  case unavailable(LocalServerUnavailableReason)

  /// One or two sentences for Settings, the menu bar and the issue log.
  public var message: String {
    switch self {
    case .cliNotFound(let searched):
      "The omnigent command-line tool was not found (looked in \(searched.count) places). "
        + LocalCLIDiscovery.installGuidance
    case .configuredCLIInvalid(let path):
      "The CLI path set in Settings, \(path), is not an executable file. Choose another file "
        + "or switch back to automatic detection."
    case .spawnFailed(let executable, let code):
      "Could not run \(executable): \(Errno.describe(code))."
    case .spawnSetupFailed(let detail): "Could not prepare the process: \(detail)."
    case .portUnavailable(let port):
      "Port \(port) is already in use. No process was stopped. Free the port or choose "
        + "Automatic in Settings."
    case .exitedBeforeReady(let exit, _): "The process \(exit.summary) before it was ready."
    case .readinessTimedOut(let seconds, let problem):
      "Not ready after \(seconds) seconds" + (problem.map { ": \($0)." } ?? ".")
    case .notAnOmnigentServer(let url, let detail):
      "\(url.absoluteString) is not an Omnigent server: \(detail)."
    case .recordFailed(let detail): "Could not update the local server record: \(detail)."
    case .commandFailed(let command, let exit, let output):
      "`\(command)` \(exit?.summary ?? "did not finish")"
        + (output.isEmpty ? "." : ": \(output)")
    case .noServerForHost:
      "Start the local server or open a window on a server before hosting on this Mac."
    case .hostAuthenticationRequired(let url, _):
      "Sign in first: run `omnigent login \(url.absoluteString)` in Terminal, then try again."
    case .restartLimitReached(let attempts, let exit):
      "Stopped restarting after \(attempts) crashes in a row (last \(exit.summary))."
    case .unavailable(let reason): reason.explanation
    }
  }
}

/// How a process ended.
nonisolated public enum LocalProcessExit: Equatable, Sendable {
  /// It called `exit` with this status.
  case exited(Int32)
  /// A signal ended it.
  case signaled(Int32)
  /// It ended, but `waitpid` could not report how. Used for processes the app did not spawn,
  /// whose status only their parent can collect.
  case unknown

  /// "exited with status 1", "was ended by signal 9 (Killed)".
  public var summary: String {
    switch self {
    case .exited(let status): "exited with status \(status)"
    case .signaled(let signal):
      "was ended by signal \(signal) (\(unsafe String(cString: strsignal(signal))))"
    case .unknown: "exited"
    }
  }

  /// Whether the exit was a clean `exit(0)`.
  public var isSuccess: Bool { self == .exited(0) }
}

/// Whether this build may run the `omnigent` CLI as a child process.
///
/// The Developer ID edition (`OmnigentMac`) can. The Mac App Store edition runs in App Sandbox,
/// where a child process inherits the sandbox and cannot reach the user's CLI install, its
/// `~/.omnigent` data or the agent tools host mode needs. That edition passes `.unavailable` and
/// every local-server surface shows `explanation` instead of controls.
nonisolated public enum LocalServerCapability: Equatable, Sendable {
  /// Starting, adopting and stopping local processes is allowed.
  case available
  /// Local processes are off for this build.
  case unavailable(LocalServerUnavailableReason)

  /// `.unavailable(.appSandbox)` inside App Sandbox, otherwise `.available`.
  ///
  /// The app should pass its edition's capability explicitly; this is the fallback for code that
  /// has no edition, such as the example app and tests.
  /// - Parameter environment: Normally `ProcessInfo.processInfo.environment`.
  /// - Returns: The capability.
  public static func detect(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Self {
    // macOS sets this variable for every process launched inside App Sandbox.
    environment["APP_SANDBOX_CONTAINER_ID"] == nil ? .available : .unavailable(.appSandbox)
  }

  /// Whether processes may be spawned.
  public var isAvailable: Bool { self == .available }
}

/// Why local processes are off.
nonisolated public enum LocalServerUnavailableReason: Equatable, Sendable {
  /// The Mac App Store edition runs in App Sandbox.
  case appSandbox
  /// Turned off for another reason, such as an organization policy.
  case disabled(String)

  /// A sentence or two for Settings and the menu bar.
  public var explanation: String {
    switch self {
    case .appSandbox:
      "This edition of Omnigent comes from the Mac App Store and runs in App Sandbox, so it "
        + "cannot run the omnigent command-line tool. Start a server in Terminal with "
        + "`omnigent server`, then connect to it, or use the Developer ID edition of Omnigent "
        + "to manage a server from the app."
    case .disabled(let reason): reason
    }
  }
}

/// Settings > Local Server, persisted in `UserDefaults`.
@Observable
public final class LocalServerPreferences {
  enum Key {
    static let cliPath = "desktop.localServer.cliPath"
    static let startOnLaunch = "desktop.localServer.startOnLaunch"
    static let port = "desktop.localServer.port"
    static let dataDirectory = "desktop.localServer.dataDirectory"
    static let restartOnCrash = "desktop.localServer.restartOnCrash"
    static let localHostingStopped = "desktop.localServer.hostingStopped"
    static let showsMenuBarExtra = "desktop.menuBarExtra.shown"
  }

  @ObservationIgnored private let defaults: UserDefaults

  /// The CLI chosen in Settings, or `nil` to find it automatically.
  public var cliPath: String? {
    didSet { persist(cliPath, oldValue, forKey: Key.cliPath) }
  }
  /// Start (or adopt) the local server when the app opens. Off by default.
  public var startOnLaunch: Bool {
    didSet { persist(startOnLaunch, oldValue, forKey: Key.startOnLaunch) }
  }
  /// A fixed port, or `nil` for automatic: the CLI's canonical server, which prefers 6767,
  /// falls back to a free port and is shared with `omnigent run` in Terminal.
  public var port: Int? {
    didSet { persist(port, oldValue, forKey: Key.port) }
  }
  /// The CLI data directory (`OMNIGENT_DATA_DIR`), or `nil` for `~/.omnigent`.
  public var dataDirectory: String? {
    didSet { persist(dataDirectory, oldValue, forKey: Key.dataDirectory) }
  }
  /// The user stopped this Mac hosting its local server, which it otherwise does whenever the
  /// app opens. Off by default.
  public var localHostingStopped: Bool {
    didSet { defaults.set(localHostingStopped, forKey: Key.localHostingStopped) }
  }
  /// Restart a server or host the app started when it crashes. On by default.
  public var restartOnCrash: Bool {
    didSet { persist(restartOnCrash, oldValue, forKey: Key.restartOnCrash) }
  }
  /// Show the Omnigent menu bar extra. On by default.
  public var showsMenuBarExtra: Bool {
    didSet { persist(showsMenuBarExtra, oldValue, forKey: Key.showsMenuBarExtra) }
  }

  /// Loads settings.
  /// - Parameter defaults: The store; tests pass a private suite.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    cliPath = defaults.string(forKey: Key.cliPath).flatMap { $0.isEmpty ? nil : $0 }
    startOnLaunch = defaults.object(forKey: Key.startOnLaunch) as? Bool ?? false
    port = (defaults.object(forKey: Key.port) as? Int).flatMap {
      (1...65_535).contains($0) ? $0 : nil
    }
    dataDirectory = defaults.string(forKey: Key.dataDirectory).flatMap { $0.isEmpty ? nil : $0 }
    localHostingStopped = defaults.bool(forKey: Key.localHostingStopped)
    restartOnCrash = defaults.object(forKey: Key.restartOnCrash) as? Bool ?? true
    showsMenuBarExtra = defaults.object(forKey: Key.showsMenuBarExtra) as? Bool ?? true
  }

  /// A nil value removes the key. Skip unchanged writes to avoid waking defaults observers.
  private func persist<Value: Equatable>(_ value: Value?, _ oldValue: Value?, forKey key: String) {
    guard value != oldValue else { return }
    defaults.set(value, forKey: key)
  }

  /// The data directory in effect: the setting, else `OMNIGENT_DATA_DIR`, else `~/.omnigent`.
  /// - Parameters:
  ///   - environment: The app's environment.
  ///   - home: The home directory.
  /// - Returns: The directory.
  public func effectiveDataDirectory(environment: [String: String], home: URL) -> URL {
    let configured =
      dataDirectory
      ?? environment["OMNIGENT_DATA_DIR"].flatMap {
        $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0
      }
    guard let configured else {
      return home.appending(path: ".omnigent", directoryHint: .isDirectory)
    }
    let expanded =
      configured.hasPrefix("~") ? home.path + String(configured.dropFirst()) : configured
    return URL(filePath: expanded, directoryHint: .isDirectory).standardizedFileURL
  }
}

/// When to restart a crashed process: exponential backoff that gives up after a run of crashes.
nonisolated public struct LocalRestartPolicy: Equatable, Sendable {
  /// Delays before restart attempts 1, 2, ...; the last repeats.
  public var delays: [Duration]
  /// Consecutive crashes after which restarting stops.
  public var maximumAttempts: Int
  /// Uptime after which a crash starts a fresh run of attempts.
  public var stableUptime: Duration

  /// Creates a policy.
  /// - Parameters:
  ///   - delays: Backoff delays.
  ///   - maximumAttempts: Attempts before giving up.
  ///   - stableUptime: Uptime that resets the count.
  public init(
    delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16)],
    maximumAttempts: Int = 5, stableUptime: Duration = .seconds(60)
  ) {
    self.delays = delays.isEmpty ? [.seconds(1)] : delays
    self.maximumAttempts = maximumAttempts
    self.stableUptime = stableUptime
  }

  /// The delay before restart `attempt`, or `nil` once attempts are exhausted.
  /// - Parameter attempt: 1 for the first restart after a crash.
  /// - Returns: The delay.
  public func delay(forAttempt attempt: Int) -> Duration? {
    guard attempt >= 1, attempt <= maximumAttempts else { return nil }
    return delays[min(attempt, delays.count) - 1]
  }

  /// The attempt number for a new crash.
  /// - Parameters:
  ///   - previousAttempts: Consecutive crashes so far.
  ///   - uptime: How long the process ran, or `nil` when it never became ready.
  /// - Returns: The new consecutive count.
  public func attempt(after previousAttempts: Int, uptime: Duration?) -> Int {
    guard let uptime, uptime >= stableUptime else { return previousAttempts + 1 }
    return 1
  }
}
