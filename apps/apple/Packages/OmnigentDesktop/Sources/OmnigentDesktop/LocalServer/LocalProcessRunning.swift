import Darwin
public import Foundation
import OSLog
public import Observation
import Synchronization

/// What to run: an executable, its full argument list, environment and working directory.
nonisolated public struct LocalProcessLaunch: Equatable, Sendable {
  /// Absolute path of the executable.
  public var executable: URL
  /// Arguments after `argv[0]`.
  public var arguments: [String]
  /// The complete environment; nothing else is inherited.
  public var environment: [String: String]
  /// The child's working directory.
  public var workingDirectory: URL?

  /// Creates a launch description.
  /// - Parameters:
  ///   - executable: Absolute executable path.
  ///   - arguments: Arguments after `argv[0]`.
  ///   - environment: The complete environment.
  ///   - workingDirectory: The working directory, or `nil` for the app's.
  public init(
    executable: URL, arguments: [String], environment: [String: String],
    workingDirectory: URL? = nil
  ) {
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
    self.workingDirectory = workingDirectory
  }

  /// The command line for logs, without the environment.
  public var commandLine: String {
    ([executable.path] + arguments).map { $0.contains(" ") ? "'\($0)'" : $0 }
      .joined(separator: " ")
  }
}

/// A chunk of a child's output.
nonisolated public struct LocalProcessOutput: Equatable, Sendable {
  /// Which pipe it came from.
  public enum Stream: Equatable, Sendable {
    /// Standard output.
    case standardOutput
    /// Standard error.
    case standardError
  }

  /// The pipe.
  public var stream: Stream
  /// Raw bytes as read; lines may span chunks.
  public var data: Data

  /// Creates a chunk.
  /// - Parameters:
  ///   - stream: The pipe.
  ///   - data: The bytes.
  public init(_ stream: Stream, _ data: Data) {
    self.stream = stream
    self.data = data
  }
}

/// Signals the manager sends.
nonisolated public enum LocalProcessSignal: Equatable, Sendable {
  /// `SIGINT`, as Control-C in Terminal. The CLI's graceful path: a foreground
  /// `omnigent server` clears its pidfile only when stopped this way, because uvicorn re-raises
  /// SIGTERM after shutdown and skips the cleanup.
  case interrupt
  /// `SIGTERM`: shut down gracefully.
  case terminate
  /// `SIGKILL`: stop now.
  case kill

  var rawValue: Int32 {
    switch self {
    case .interrupt: SIGINT
    case .terminate: SIGTERM
    case .kill: SIGKILL
    }
  }
}

/// Identifies one process across PID reuse: the PID and when it started.
nonisolated public struct LocalProcessIdentity: Codable, Equatable, Sendable {
  /// The PID.
  public var pid: Int32
  /// Start time in microseconds since 1970, from the kernel.
  public var startMicroseconds: Int64

  /// Creates an identity.
  /// - Parameters:
  ///   - pid: The PID.
  ///   - startMicroseconds: Kernel start time.
  public init(pid: Int32, startMicroseconds: Int64) {
    self.pid = pid
    self.startMicroseconds = startMicroseconds
  }
}

/// A child the app spawned.
nonisolated public protocol LocalProcessHandle: AnyObject, Sendable {
  /// Its PID, which is also its process group ID.
  var pid: Int32 { get }
  /// Output from both pipes until both close. Iterate it once.
  var output: AsyncStream<LocalProcessOutput> { get }
  /// Waits until the process exits and returns how. Safe to call more than once.
  /// - Returns: The exit.
  func waitForExit() async -> LocalProcessExit
  /// Signals the child's whole process group, so a wrapper such as `uv run` and the server it
  /// started both receive it. Does nothing once the child has exited, so a reused PID is never
  /// signaled.
  /// - Parameter signal: The signal.
  /// - Throws: `LocalServerError.commandFailed` when the kernel refuses.
  func send(_ signal: LocalProcessSignal) throws(LocalServerError)
}

/// The OS operations the manager needs, behind a protocol so tests can script them.
nonisolated public protocol LocalProcessRunning: Sendable {
  /// Spawns a process in its own process group with both output pipes captured.
  /// - Parameter launch: What to run.
  /// - Returns: The running child.
  /// - Throws: `LocalServerError.spawnFailed` or `.spawnSetupFailed`.
  func launch(_ launch: LocalProcessLaunch) throws(LocalServerError) -> any LocalProcessHandle
  /// The identity of a running process, or `nil` when no such process exists.
  /// - Parameter pid: The PID.
  /// - Returns: Its identity.
  func identity(of pid: Int32) -> LocalProcessIdentity?
  /// Returns once a process the app did not spawn exits.
  /// - Parameter pid: The PID.
  func waitForExit(ofUnrelated pid: Int32) async
  /// Signals the process group led by `pid`, falling back to the process alone when it does not
  /// lead a group.
  /// - Parameters:
  ///   - signal: The signal.
  ///   - pid: The PID.
  /// - Throws: `LocalServerError.commandFailed` when the kernel refuses.
  func send(_ signal: LocalProcessSignal, toGroupOf pid: Int32) throws(LocalServerError)
  /// Whether `127.0.0.1:port` can be bound now.
  /// - Parameter port: The TCP port.
  /// - Returns: `true` when free.
  /// - Throws: `LocalServerError.spawnSetupFailed` when no socket could be created to check.
  func isLoopbackPortAvailable(_ port: Int) throws(LocalServerError) -> Bool
}

/// Time for polling and backoff, behind a protocol so tests run instantly.
nonisolated public protocol LocalServerClock: Sendable {
  /// The current instant.
  var now: ContinuousClock.Instant { get }
  /// Sleeps.
  /// - Parameter duration: How long.
  /// - Throws: `CancellationError` when the task is cancelled.
  func sleep(for duration: Duration) async throws
}

/// The real clock.
nonisolated public struct SystemLocalServerClock: LocalServerClock {
  /// Creates the clock.
  public init() {}

  /// The current instant.
  public var now: ContinuousClock.Instant { ContinuousClock.now }

  /// Sleeps on the continuous clock.
  /// - Parameter duration: How long.
  /// - Throws: `CancellationError` when the task is cancelled.
  public func sleep(for duration: Duration) async throws {
    try await Task.sleep(for: duration)
  }
}

/// The result of a short command run to completion.
nonisolated public struct LocalCommandResult: Equatable, Sendable {
  /// How it ended.
  public var exit: LocalProcessExit
  /// Standard output, decoded as UTF-8 with invalid bytes replaced.
  public var standardOutput: String
  /// Standard error, decoded the same way.
  public var standardError: String

  /// Both streams for messages, trimmed.
  public var combinedOutput: String {
    [standardOutput, standardError]
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: "\n")
  }
}

/// Runs short commands (`$SHELL -l -c ...`, `omnigent server stop`) to completion with a
/// timeout. Long-lived processes go through `LocalServerManager` instead.
nonisolated enum LocalCommand {
  /// Runs `launch` and collects its output.
  /// - Parameters:
  ///   - launch: What to run.
  ///   - runner: Spawns it.
  ///   - clock: Measures the timeout.
  ///   - timeout: How long before the process group is killed.
  ///   - drainLimit: How long to keep reading output after the exit.
  ///   - cancelOnDismiss: Stop this process group when its caller cancels.
  /// - Returns: The exit and output.
  /// - Throws: `LocalServerError.spawnFailed`, or `.commandFailed` on timeout.
  static func run(
    _ launch: LocalProcessLaunch, runner: any LocalProcessRunning,
    clock: any LocalServerClock, timeout: Duration, drainLimit: Duration = .seconds(2),
    cancelOnDismiss: Bool = false
  ) async throws(LocalServerError) -> LocalCommandResult {
    let process = try runner.launch(launch)
    let collector = Task {
      var stdout = Data()
      var stderr = Data()
      for await chunk in process.output {
        switch chunk.stream {
        case .standardOutput: stdout.append(chunk.data)
        case .standardError: stderr.append(chunk.data)
        }
      }
      return (stdout, stderr)
    }
    let watchdog = Task { () -> String? in
      do {
        try await clock.sleep(for: timeout)
      } catch {
        return nil  // Cancelled: the command finished first.
      }
      do throws(LocalServerError) {
        try process.send(.kill)
        return "timed out after \(timeout.components.seconds) seconds and was killed"
      } catch {
        return "timed out after \(timeout.components.seconds) seconds; killing it failed: "
          + error.message
      }
    }
    let exit = await withTaskCancellationHandler {
      await process.waitForExit()
    } onCancel: {
      guard cancelOnDismiss else { return }
      do { try process.send(.kill) } catch {
        Logger().error("Could not cancel the local query: \(error.localizedDescription)")
      }
    }
    watchdog.cancel()
    let timeoutProblem = await watchdog.value
    // A grandchild (a shell's background helper, say) can hold the pipes open after the command
    // exits. Stop reading shortly after the exit instead of waiting for an EOF that may not come.
    // Real time on purpose: this only bounds a hang, and test clocks do not really sleep.
    let drainTimer = Task {
      do {
        try await Task.sleep(for: drainLimit)
        collector.cancel()
      } catch {
        // Cancelled: the output finished first.
      }
    }
    let (stdout, stderr) = await collector.value
    drainTimer.cancel()
    if let timeoutProblem {
      throw .commandFailed(command: launch.commandLine, exit: exit, output: timeoutProblem)
    }
    return LocalCommandResult(
      exit: exit, standardOutput: stdout.lossyUTF8, standardError: stderr.lossyUTF8)
  }
}

/// Where a log line came from.
nonisolated public enum LocalLogSource: Equatable, Sendable {
  /// The process's standard output.
  case standardOutput
  /// The process's standard error.
  case standardError
  /// The app: start, stop, exit and restart events.
  case app
}

/// The most recent output lines of one process, for Show Server Logs.
///
/// Output arrives as raw chunks; this splits them into lines across chunk boundaries, strips
/// ANSI escapes, caps very long lines, and keeps at most `capacity` lines.
@Observable
public final class LocalProcessLog {
  /// One line.
  public struct Line: Identifiable, Equatable, Sendable {
    /// Increasing across the log's lifetime, so views keep identity across trimming.
    public let id: Int
    /// When it was received.
    public let date: Date
    /// Where it came from.
    public let source: LocalLogSource
    /// The text without its newline.
    public let text: String
  }

  /// Lines longer than this are cut, with a marker.
  public static let maximumLineLength = 8_192

  /// How many lines are kept.
  public let capacity: Int
  /// The kept lines, oldest first.
  public private(set) var lines: [Line] = []
  /// Lines dropped to stay within `capacity`.
  public private(set) var droppedLineCount = 0
  @ObservationIgnored private var nextID = 0
  @ObservationIgnored private var partial: [LocalProcessOutput.Stream: Data] = [:]

  /// Creates a log.
  /// - Parameter capacity: Lines to keep.
  public init(capacity: Int = 5_000) {
    self.capacity = max(1, capacity)
  }

  /// Adds a chunk and returns the complete lines it finished.
  /// - Parameter output: The chunk.
  /// - Returns: The new lines' text.
  @discardableResult
  public func append(_ output: LocalProcessOutput) -> [String] {
    var buffer = partial[output.stream, default: Data()]
    buffer.append(output.data)
    var finished: [String] = []
    while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
      finished.append(Self.clean(buffer[buffer.startIndex..<newline]))
      buffer = Data(buffer[buffer.index(after: newline)...])
    }
    if buffer.count > Self.maximumLineLength {
      finished.append(Self.clean(buffer))
      buffer = Data()
    }
    partial[output.stream] = buffer
    let source: LocalLogSource =
      output.stream == .standardOutput ? .standardOutput : .standardError
    for text in finished { add(text, source: source) }
    return finished
  }

  /// Emits any unterminated text, for when the process exits.
  public func flush() {
    for (stream, data) in partial where !data.isEmpty {
      add(Self.clean(data), source: stream == .standardOutput ? .standardOutput : .standardError)
    }
    partial = [:]
  }

  /// Adds an app event, such as "Started" or "Exited with status 1".
  /// - Parameter text: The event.
  public func appendEvent(_ text: String) {
    add(text, source: .app)
  }

  /// Removes every line.
  public func clear() {
    lines = []
    droppedLineCount = 0
    partial = [:]
  }

  /// The last `count` process lines, for error messages.
  /// - Parameter count: How many.
  /// - Returns: Their text.
  public func lastProcessLines(_ count: Int) -> [String] {
    lines.lazy.filter { $0.source != .app }.suffix(count).map(\.text)
  }

  /// Every kept line as plain text, for copying.
  public var text: String {
    lines.map { $0.source == .app ? "[Omnigent] \($0.text)" : $0.text }.joined(separator: "\n")
  }

  private func add(_ text: String, source: LocalLogSource) {
    lines.append(Line(id: nextID, date: Date(), source: source, text: text))
    nextID += 1
    // Trim in batches so a busy log does not shift the array on every line.
    if lines.count > capacity + capacity / 10 {
      let excess = lines.count - capacity
      lines.removeFirst(excess)
      droppedLineCount += excess
    }
  }

  /// Decodes UTF-8 (replacing invalid bytes), drops a trailing CR, strips ANSI escapes and caps
  /// the length.
  static func clean(_ bytes: Data) -> String {
    var text = bytes.lossyUTF8
    if text.hasSuffix("\r") { text.removeLast() }
    text = stripANSI(text)
    if text.count > maximumLineLength {
      text = String(text.prefix(maximumLineLength)) + " [line cut]"
    }
    return text
  }

  /// Removes CSI sequences (`ESC [ ... final`) and other two-character escapes.
  static func stripANSI(_ text: String) -> String {
    guard text.contains("\u{1B}") else { return text }
    var result = ""
    var iterator = text.unicodeScalars.makeIterator()
    while let scalar = iterator.next() {
      guard scalar == "\u{1B}" else {
        result.unicodeScalars.append(scalar)
        continue
      }
      guard let next = iterator.next() else { break }
      if next == "[" {
        // Parameters and intermediates run until a final byte in 0x40...0x7E.
        while let byte = iterator.next(), !(0x40...0x7E).contains(byte.value) {}
      }
    }
    return result
  }
}

nonisolated extension Data {
  /// UTF-8 text with invalid bytes replaced by U+FFFD. Process output is not guaranteed to be
  /// UTF-8, and a log line with one bad byte must still be shown rather than dropped, so this is
  /// deliberately the lossy conversion.
  var lossyUTF8: String {
    // swiftlint:disable:next optional_data_string_conversion
    String(decoding: self, as: UTF8.self)
  }
}

/// Runs local processes with `posix_spawn`.
///
/// `Foundation.Process` cannot set spawn attributes, so this calls `posix_spawn` directly:
///
/// - `POSIX_SPAWN_SETPGROUP` puts each child in its own process group. Stopping signals the
///   whole group, which reaches the Python server behind a `uv run` wrapper, and a Control-C in
///   the terminal that launched the app does not reach the child.
/// - `POSIX_SPAWN_CLOEXEC_DEFAULT` closes every descriptor except standard input (`/dev/null`)
///   and the two output pipes, so the child cannot hold the app's sockets or files open.
/// - `POSIX_SPAWN_SETSIGDEF` and `POSIX_SPAWN_SETSIGMASK` give the child default signal
///   handling and an empty mask whatever the app has blocked or ignored.
///
/// macOS has no parent-death signal, so a child outlives an app that crashes. The manager stops
/// what it started on a normal quit, and its record lets the next launch find a server that
/// survived a crash (see `LocalServerManager`).
nonisolated public struct PosixSpawnProcessRunner: LocalProcessRunning {
  /// Makes each output pipe. A pipe can fail when the process is out of descriptors.
  var makePipe: @Sendable () throws(LocalServerError) -> OutputPipe = {
    () throws(LocalServerError) in try OutputPipe()
  }

  /// Creates the runner.
  public init() {}

  /// Spawns a process in its own process group with both output pipes captured.
  /// - Parameter launch: What to run.
  /// - Returns: The running child.
  /// - Throws: `LocalServerError.spawnFailed` or `.spawnSetupFailed`.
  public func launch(_ launch: LocalProcessLaunch) throws(LocalServerError)
    -> any LocalProcessHandle
  {
    let stdout = try makePipe()
    let stderr: OutputPipe
    do {
      stderr = try makePipe()
    } catch {
      stdout.closeBoth()
      throw error
    }
    let pid: pid_t
    do {
      pid = try Self.spawn(launch, stdout: stdout.writeEnd, stderr: stderr.writeEnd)
    } catch {
      stdout.closeBoth()
      stderr.closeBoth()
      throw error
    }
    close(stdout.writeEnd)
    close(stderr.writeEnd)
    return SpawnedProcess(pid: pid, stdout: stdout.readEnd, stderr: stderr.readEnd)
  }

  /// The identity of a running process, or `nil` when no such process exists (or it is a
  /// zombie waiting to be reaped).
  /// - Parameter pid: The PID.
  /// - Returns: Its identity.
  public func identity(of pid: Int32) -> LocalProcessIdentity? {
    guard pid > 0 else { return nil }
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = unsafe kinfo_proc()
    var size = unsafe MemoryLayout<kinfo_proc>.stride
    let result = unsafe sysctl(&mib, u_int(mib.count), &info, &size, nil, 0)
    // A missing PID succeeds with size 0.
    guard result == 0, size > 0, unsafe info.kp_proc.p_stat != SZOMB else { return nil }
    let start = unsafe info.kp_proc.p_un.__p_starttime
    return LocalProcessIdentity(
      pid: pid, startMicroseconds: Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec))
  }

  /// Returns once a process the app did not spawn exits, using a kqueue process source.
  /// - Parameter pid: The PID.
  public func waitForExit(ofUnrelated pid: Int32) async {
    let watch = UnrelatedExitWatch(pid: pid)
    await withTaskCancellationHandler {
      await watch.wait(isAlive: { identity(of: pid) != nil })
    } onCancel: {
      watch.finish()
    }
  }

  /// Signals the process group led by `pid`, or the process alone when it leads no group.
  /// `ESRCH` (already gone) is success.
  /// - Parameters:
  ///   - signal: The signal.
  ///   - pid: The PID.
  /// - Throws: `LocalServerError.commandFailed` when the kernel refuses.
  public func send(_ signal: LocalProcessSignal, toGroupOf pid: Int32) throws(LocalServerError) {
    try Self.send(signalNumber: signal.rawValue, toGroupOf: pid)
  }

  static func send(signalNumber: Int32, toGroupOf pid: Int32) throws(LocalServerError) {
    if killpg(pid, signalNumber) == 0 { return }
    let groupError = errno
    if groupError == ESRCH, Darwin.kill(pid, signalNumber) == 0 || errno == ESRCH { return }
    throw .commandFailed(
      command: "kill -\(signalNumber) \(pid)", exit: nil, output: Errno.describe(groupError))
  }

  /// Whether `127.0.0.1:port` can be bound now, with `SO_REUSEADDR` as uvicorn binds.
  /// - Parameter port: The TCP port.
  /// - Returns: `true` when free.
  /// - Throws: `LocalServerError.spawnSetupFailed` when no socket could be created.
  public func isLoopbackPortAvailable(_ port: Int) throws(LocalServerError) -> Bool {
    let socketFD = socket(AF_INET, SOCK_STREAM, 0)
    guard socketFD >= 0 else { throw .spawnSetupFailed("socket: \(Errno.describe(errno))") }
    defer { close(socketFD) }
    try Self.allowAddressReuse(on: socketFD)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(UInt16(clamping: port).bigEndian)
    address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
    let bound = withUnsafePointer(to: &address) { pointer in
      unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
        unsafe bind(socketFD, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    return bound == 0
  }

  static func allowAddressReuse(on socketFD: Int32) throws(LocalServerError) {
    var reuse: Int32 = 1
    let length = socklen_t(MemoryLayout<Int32>.size)
    guard unsafe setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &reuse, length) == 0 else {
      throw .spawnSetupFailed("setsockopt: \(Errno.describe(errno))")
    }
  }

  /// Fails a `posix_spawn` setup step, which returns its error code rather than setting `errno`.
  static func check(_ step: String, _ status: Int32) throws(LocalServerError) {
    guard status == 0 else { throw .spawnSetupFailed("\(step): \(Errno.describe(status))") }
  }

  private static func spawn(_ launch: LocalProcessLaunch, stdout: Int32, stderr: Int32)
    throws(LocalServerError) -> pid_t
  {
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    try check("posix_spawn_file_actions_init", unsafe posix_spawn_file_actions_init(&actions))
    defer { unsafe posix_spawn_file_actions_destroy(&actions) }
    try check("posix_spawnattr_init", unsafe posix_spawnattr_init(&attributes))
    defer { unsafe posix_spawnattr_destroy(&attributes) }

    var steps: [(String, Int32)] = [
      (
        "open /dev/null",
        unsafe posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
      ),
      ("dup2 stdout", unsafe posix_spawn_file_actions_adddup2(&actions, stdout, 1)),
      ("dup2 stderr", unsafe posix_spawn_file_actions_adddup2(&actions, stderr, 2)),
    ]
    if let directory = launch.workingDirectory {
      steps.append(("chdir", unsafe posix_spawn_file_actions_addchdir(&actions, directory.path)))
    }
    let flags =
      POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
      | POSIX_SPAWN_CLOEXEC_DEFAULT
    var emptyMask = sigset_t()
    var allSignals = sigset_t()
    unsafe sigemptyset(&emptyMask)
    unsafe sigfillset(&allSignals)
    steps += [
      ("setflags", unsafe posix_spawnattr_setflags(&attributes, Int16(flags))),
      ("setpgroup", unsafe posix_spawnattr_setpgroup(&attributes, 0)),
      ("setsigmask", unsafe posix_spawnattr_setsigmask(&attributes, &emptyMask)),
      ("setsigdefault", unsafe posix_spawnattr_setsigdefault(&attributes, &allSignals)),
    ]
    for (step, status) in steps { try check(step, status) }

    let argv = [launch.executable.path] + launch.arguments
    let envp = launch.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
    var pid: pid_t = 0
    let status = unsafe CStringArray.with(argv) { argvPointer in
      unsafe CStringArray.with(envp) { envPointer in
        unsafe posix_spawn(
          &pid, launch.executable.path, &actions, &attributes, argvPointer, envPointer)
      }
    }
    guard status == 0 else {
      throw .spawnFailed(executable: launch.executable.path, errno: status)
    }
    return pid
  }
}

/// `strerror` text for an errno value.
nonisolated enum Errno {
  static func describe(_ code: Int32) -> String {
    "\(unsafe String(cString: strerror(code))) (errno \(code))"
  }
}

/// A NULL-terminated `char *[]` that lives for the duration of a closure.
nonisolated enum CStringArray {
  static func with<Result>(
    _ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> Result
  ) -> Result {
    let pointers: [UnsafeMutablePointer<CChar>?] = unsafe strings.map { unsafe strdup($0) } + [nil]
    defer {
      for unsafe pointer in unsafe pointers { unsafe free(pointer) }
    }
    return pointers.withUnsafeBufferPointer { buffer in
      // `withUnsafeBufferPointer` on a non-empty array always has a base address.
      guard let base = buffer.baseAddress else { preconditionFailure("empty C array") }
      return unsafe body(base)
    }
  }
}

/// A pipe whose ends are close-on-exec in the parent, so unrelated spawns never inherit them.
nonisolated struct OutputPipe {
  let readEnd: Int32
  let writeEnd: Int32

  /// Opens the pipe.
  /// - Parameter markCloseOnExec: Marks a descriptor and returns `errno` on failure, else 0.
  /// - Throws: `LocalServerError.spawnSetupFailed` when the pipe can't be made or marked.
  init(
    markCloseOnExec: (Int32) -> Int32 = { fcntl($0, F_SETFD, FD_CLOEXEC) == 0 ? 0 : errno }
  ) throws(LocalServerError) {
    var fds: [Int32] = [-1, -1]
    guard unsafe pipe(&fds) == 0 else { throw .spawnSetupFailed("pipe: \(Errno.describe(errno))") }
    readEnd = fds[0]
    writeEnd = fds[1]
    for descriptor in fds {
      let code = markCloseOnExec(descriptor)
      guard code != 0 else { continue }
      closeBoth()
      throw .spawnSetupFailed("fcntl FD_CLOEXEC: \(Errno.describe(code))")
    }
  }

  func closeBoth() {
    close(readEnd)
    close(writeEnd)
  }
}

/// A child spawned by `PosixSpawnProcessRunner`. One thread reaps it with `waitpid`, and one
/// thread per pipe reads its output, because blocking reads are the simplest correct way to see
/// every byte up to EOF.
nonisolated final class SpawnedProcess: LocalProcessHandle {
  private enum ExitState {
    case running(waiters: [CheckedContinuation<LocalProcessExit, Never>])
    case exited(LocalProcessExit)
  }

  let pid: Int32
  let output: AsyncStream<LocalProcessOutput>
  private let state = Mutex(ExitState.running(waiters: []))

  init(pid: Int32, stdout: Int32, stderr: Int32) {
    self.pid = pid
    let (stream, continuation) = AsyncStream.makeStream(of: LocalProcessOutput.self)
    output = stream
    let openPipes = Mutex(2)
    let pipes = [(stdout, LocalProcessOutput.Stream.standardOutput), (stderr, .standardError)]
    for (descriptor, kind) in pipes {
      Thread.detachNewThread {
        Self.drain(descriptor, kind, into: continuation)
        let remaining = openPipes.withLock { count in
          count -= 1
          return count
        }
        if remaining == 0 { continuation.finish() }
      }
    }
    Thread.detachNewThread { [self] in
      let exit = Self.reap(pid)
      let waiters = state.withLock { current -> [CheckedContinuation<LocalProcessExit, Never>] in
        guard case .running(let waiters) = current else { return [] }
        current = .exited(exit)
        return waiters
      }
      for waiter in waiters { waiter.resume(returning: exit) }
    }
  }

  func waitForExit() async -> LocalProcessExit {
    await withCheckedContinuation { continuation in
      let finished = state.withLock { current -> LocalProcessExit? in
        switch current {
        case .exited(let exit): return exit
        case .running(var waiters):
          waiters.append(continuation)
          current = .running(waiters: waiters)
          return nil
        }
      }
      if let finished { continuation.resume(returning: finished) }
    }
  }

  func send(_ signal: LocalProcessSignal) throws(LocalServerError) {
    try send(signalNumber: signal.rawValue)
  }

  func send(signalNumber: Int32) throws(LocalServerError) {
    // Held across `killpg` so the reaper cannot mark the exit (freeing the PID) mid-signal.
    let failure = state.withLock { current -> Int32? in
      guard case .running = current else { return nil }
      return killpg(pid, signalNumber) == 0 || errno == ESRCH ? nil : errno
    }
    if let failure {
      throw .commandFailed(
        command: "kill -\(signalNumber) -\(pid)", exit: nil, output: Errno.describe(failure))
    }
  }

  static func drain(
    _ descriptor: Int32, _ kind: LocalProcessOutput.Stream,
    into continuation: AsyncStream<LocalProcessOutput>.Continuation
  ) {
    defer { close(descriptor) }
    var buffer = [UInt8](repeating: 0, count: 16_384)
    var count = 0
    repeat {
      count = buffer.withUnsafeMutableBytes { bytes in
        unsafe read(descriptor, bytes.baseAddress, bytes.count)
      }
      if count > 0 {
        continuation.yield(LocalProcessOutput(kind, Data(buffer[0..<count])))
      } else if count < 0, errno != EINTR {
        let message = "[Omnigent] Reading the process output failed: \(Errno.describe(errno))\n"
        continuation.yield(LocalProcessOutput(kind, Data(message.utf8)))
        return
      }
    } while count != 0
  }

  static func reap(_ pid: Int32) -> LocalProcessExit {
    var status: Int32 = 0
    while true {
      let result = unsafe waitpid(pid, &status, 0)
      if result == pid { break }
      // ECHILD means something else reaped it; nothing more can be learned.
      if result == -1, errno != EINTR { return .unknown }
    }
    // The <sys/wait.h> macros are not imported: low 7 bits are the signal, 0 for a normal exit.
    let signal = status & 0x7f
    return signal == 0 ? .exited((status >> 8) & 0xff) : .signaled(signal)
  }
}

/// Waits for a process the app did not spawn to exit, using `DispatchSource.makeProcessSource`.
nonisolated final class UnrelatedExitWatch: Sendable {
  private struct State {
    var continuation: CheckedContinuation<Void, Never>?
    var source: (any DispatchSourceProcess)?
    var finished = false
  }

  private let pid: Int32
  private let state = Mutex(State())

  init(pid: Int32) {
    self.pid = pid
  }

  func wait(isAlive: @escaping @Sendable () -> Bool) async {
    await withCheckedContinuation { continuation in
      // A source released before it is resumed crashes, so a finished watch never makes one.
      let armed = state.withLock { current -> (any DispatchSourceProcess)? in
        if current.finished { return nil }
        let source = DispatchSource.makeProcessSource(
          identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        current.continuation = continuation
        current.source = source
        return source
      }
      guard let source = armed else {
        continuation.resume()
        return
      }
      source.setEventHandler { [self] in finish() }
      source.resume()
      // kqueue cannot watch a process that already exited, so check after arming.
      if !isAlive() { finish() }
    }
  }

  func finish() {
    let (continuation, source) = state.withLock { current in
      current.finished = true
      defer {
        current.continuation = nil
        current.source = nil
      }
      return (current.continuation, current.source)
    }
    source?.cancel()
    continuation?.resume()
  }
}
