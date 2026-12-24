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
    ([executable.path] + arguments).map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ")
  }
}

/// A chunk of a child's output.
nonisolated public struct LocalProcessOutput: Equatable, Sendable {
  /// Which pipe it came from.
  public enum Stream: Equatable, Sendable {
    case standardOutput
    case standardError

    var logSource: LocalLogSource { self == .standardOutput ? .standardOutput : .standardError }
  }

  /// The pipe.
  public var stream: Stream
  /// Raw bytes as read; lines may span chunks.
  public var data: Data

  /// Creates a chunk.
  public init(_ stream: Stream, _ data: Data) {
    self.stream = stream
    self.data = data
  }
}

/// Signals the manager sends.
nonisolated public enum LocalProcessSignal: Equatable, Sendable {
  case interrupt
  case terminate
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
  public init(pid: Int32, startMicroseconds: Int64) {
    self.pid = pid
    self.startMicroseconds = startMicroseconds
  }
}

/// A child the app spawned.
nonisolated public protocol LocalProcessHandle: AnyObject, Sendable {
  var pid: Int32 { get }
  var output: AsyncStream<LocalProcessOutput> { get }
  func waitForExit() async -> LocalProcessExit
  func send(_ signal: LocalProcessSignal) throws(LocalServerError)
}

/// The OS operations the manager needs, behind a protocol so tests can script them.
nonisolated public protocol LocalProcessRunning: Sendable {
  func launch(_ launch: LocalProcessLaunch) throws(LocalServerError) -> any LocalProcessHandle
  func identity(of pid: Int32) -> LocalProcessIdentity?
  func waitForExit(ofUnrelated pid: Int32) async
  func send(_ signal: LocalProcessSignal, toGroupOf pid: Int32) throws(LocalServerError)
  func isLoopbackPortAvailable(_ port: Int) throws(LocalServerError) -> Bool
}

/// Time for polling and backoff, behind a protocol so tests run instantly.
nonisolated public protocol LocalServerClock: Sendable {
  var now: ContinuousClock.Instant { get }
  func sleep(for duration: Duration) async throws
}

/// The real clock.
nonisolated public struct SystemLocalServerClock: LocalServerClock {
  /// Creates the clock.
  public init() {}

  /// The current instant.
  public var now: ContinuousClock.Instant { ContinuousClock.now }

  /// Sleeps on the continuous clock.
  public func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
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

nonisolated enum LocalCommand {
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
        if chunk.stream == .standardOutput {
          stdout.append(chunk.data)
        } else {
          stderr.append(chunk.data)
        }
      }
      return (stdout, stderr)
    }
    let watchdog = Task { () -> String? in
      do { try await clock.sleep(for: timeout) } catch { return nil }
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
    // Bound pipe drain in real time so a grandchild holding pipes open cannot hang exit.
    let drainTimer = Task {
      do {
        try await Task.sleep(for: drainLimit)
        collector.cancel()
      } catch {}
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
  case standardOutput
  case standardError
  case app
}

/// The most recent output lines of one process, for Show Server Logs.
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
  public init(capacity: Int = 5_000) { self.capacity = max(1, capacity) }

  /// Adds a chunk and returns the complete lines it finished.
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
    let source = output.stream.logSource
    for text in finished { add(text, source: source) }
    return finished
  }

  /// Emits any unterminated text, for when the process exits.
  public func flush() {
    for (stream, data) in partial where !data.isEmpty {
      add(Self.clean(data), source: stream.logSource)
    }
    partial = [:]
  }

  /// Adds an app event, such as "Started" or "Exited with status 1".
  public func appendEvent(_ text: String) { add(text, source: .app) }

  /// Removes every line.
  public func clear() {
    lines = []
    droppedLineCount = 0
    partial = [:]
  }

  /// The last `count` process lines, for error messages.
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

  static func clean(_ bytes: Data) -> String {
    var text = bytes.lossyUTF8
    if text.hasSuffix("\r") { text.removeLast() }
    text = stripANSI(text)
    return text.count > maximumLineLength
      ? String(text.prefix(maximumLineLength)) + " [line cut]" : text
  }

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
        while let byte = iterator.next(), !(0x40...0x7E).contains(byte.value) {}
      }
    }
    return result
  }
}

nonisolated extension Data {
  var lossyUTF8: String {
    // swiftlint:disable:next optional_data_string_conversion
    String(decoding: self, as: UTF8.self)
  }
}

/// Runs local processes with `posix_spawn`.
nonisolated public struct PosixSpawnProcessRunner: LocalProcessRunning {
  var makePipe: @Sendable () throws(LocalServerError) -> OutputPipe = {
    () throws(LocalServerError) in try OutputPipe()
  }

  /// Creates the runner.
  public init() {}

  /// Spawns a process in its own process group with both output pipes captured.
  public func launch(_ launch: LocalProcessLaunch) throws(LocalServerError)
    -> any LocalProcessHandle
  {
    let stdout = try makePipe()
    let stderr: OutputPipe
    do { stderr = try makePipe() } catch {
      stdout.closeBoth()
      throw error
    }
    let pid: pid_t
    do { pid = try Self.spawn(launch, stdout: stdout.writeEnd, stderr: stderr.writeEnd) } catch {
      stdout.closeBoth()
      stderr.closeBoth()
      throw error
    }
    close(stdout.writeEnd)
    close(stderr.writeEnd)
    return SpawnedProcess(pid: pid, stdout: stdout.readEnd, stderr: stderr.readEnd)
  }

  /// The identity of a running process, or `nil` when no such process exists.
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
  public func waitForExit(ofUnrelated pid: Int32) async {
    let watch = UnrelatedExitWatch(pid: pid)
    await withTaskCancellationHandler {
      await watch.wait(isAlive: { identity(of: pid) != nil })
    } onCancel: {
      watch.finish()
    }
  }

  /// Signals the process group led by `pid`, or the process alone when it leads no group.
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

nonisolated enum Errno {
  static func describe(_ code: Int32) -> String {
    "\(unsafe String(cString: strerror(code))) (errno \(code))"
  }
}

nonisolated enum CStringArray {
  static func with<Result>(
    _ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> Result
  ) -> Result {
    let pointers: [UnsafeMutablePointer<CChar>?] = unsafe strings.map { unsafe strdup($0) } + [nil]
    defer { for unsafe pointer in unsafe pointers { unsafe free(pointer) } }
    return pointers.withUnsafeBufferPointer { buffer in
      guard let base = buffer.baseAddress else { preconditionFailure("empty C array") }
      return unsafe body(base)
    }
  }
}

nonisolated struct OutputPipe {
  let readEnd: Int32
  let writeEnd: Int32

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
    for (descriptor, kind) in [
      (stdout, LocalProcessOutput.Stream.standardOutput), (stderr, .standardError),
    ] {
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
      if result == -1, errno != EINTR { return .unknown }
    }
    // <sys/wait.h> macros are not imported: low 7 bits are signal, 0 for normal exit.
    let signal = status & 0x7f
    return signal == 0 ? .exited((status >> 8) & 0xff) : .signaled(signal)
  }
}

nonisolated final class UnrelatedExitWatch: Sendable {
  private struct State {
    var continuation: CheckedContinuation<Void, Never>?
    var source: (any DispatchSourceProcess)?
    var finished = false
  }

  private let pid: Int32
  private let state = Mutex(State())

  init(pid: Int32) { self.pid = pid }

  func wait(isAlive: @escaping @Sendable () -> Bool) async {
    await withCheckedContinuation { continuation in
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
