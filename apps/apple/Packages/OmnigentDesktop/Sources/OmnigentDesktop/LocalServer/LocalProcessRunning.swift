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
    (self.executable, self.arguments, self.environment, self.workingDirectory) =
      (executable, arguments, environment, workingDirectory)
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
  public init(_ stream: Stream, _ data: Data) { (self.stream, self.data) = (stream, data) }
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
    (self.pid, self.startMicroseconds) = (pid, startMicroseconds)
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
    [standardOutput, standardError].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }.joined(separator: "\n")
  }
}

nonisolated enum LocalCommand {
  static func run(
    _ launch: LocalProcessLaunch, runner: any LocalProcessRunning,
    clock: any LocalServerClock, timeout: Duration, drainLimit: Duration = .seconds(2),
    cancelOnDismiss: Bool = false
  ) async throws(LocalServerError) -> LocalCommandResult {
    let proc = try runner.launch(launch)
    let collector = Task {
      var (out, err) = (Data(), Data())
      for await chunk in proc.output {
        if chunk.stream == .standardOutput {
          out.append(chunk.data)
        } else {
          err.append(chunk.data)
        }
      }
      return (out, err)
    }
    let watchdog = Task { () -> String? in
      do { try await clock.sleep(for: timeout) } catch { return nil }
      let secs = timeout.components.seconds
      do throws(LocalServerError) {
        try proc.send(.kill)
        return "timed out after \(secs) seconds and was killed"
      } catch { return "timed out after \(secs) seconds; killing it failed: \(error.message)" }
    }
    let exit = await withTaskCancellationHandler {
      await proc.waitForExit()
    } onCancel: {
      guard cancelOnDismiss else { return }
      do { try proc.send(.kill) } catch {
        Logger().error("Could not cancel the local query: \(error.localizedDescription)")
      }
    }
    watchdog.cancel()
    let timeoutProblem = await watchdog.value
    // Bound pipe drain in real time so a grandchild holding pipes open cannot hang exit.
    let drainTimer = Task {
      if (try? await Task.sleep(for: drainLimit)) != nil { collector.cancel() }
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
@Observable public final class LocalProcessLog {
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
  @discardableResult public func append(_ output: LocalProcessOutput) -> [String] {
    var buf = partial[output.stream, default: Data()]
    var finished: [String] = []
    buf.append(output.data)
    while let newline = buf.firstIndex(of: UInt8(ascii: "\n")) {
      finished.append(Self.clean(buf[buf.startIndex..<newline]))
      buf = Data(buf[buf.index(after: newline)...])
    }
    if buf.count > Self.maximumLineLength {
      finished.append(Self.clean(buf))
      buf = Data()
    }
    partial[output.stream] = buf
    for text in finished { add(text, source: output.stream.logSource) }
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
  public func clear() { (lines, droppedLineCount, partial) = ([], 0, [:]) }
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
    return text.count > maximumLineLength ? "\(text.prefix(maximumLineLength)) [line cut]" : text
  }
  static func stripANSI(_ text: String) -> String {
    guard text.contains("\u{1B}") else { return text }
    var (res, iter) = ("", text.unicodeScalars.makeIterator())
    while let scalar = iter.next() {
      guard scalar == "\u{1B}" else {
        res.unicodeScalars.append(scalar)
        continue
      }
      guard let next = iter.next() else { break }
      if next == "[" { while let byte = iter.next(), !(0x40...0x7E).contains(byte.value) {} }
    }
    return res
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
    var (stderr, handedOff): (OutputPipe?, Bool) = (nil, false)
    defer {
      if !handedOff {
        stdout.closeBoth()
        stderr?.closeBoth()
      }
    }
    let errPipe = try makePipe()
    stderr = errPipe
    let pid = try Self.spawn(launch, stdout: stdout.writeEnd, stderr: errPipe.writeEnd)
    handedOff = true
    close(stdout.writeEnd)
    close(errPipe.writeEnd)
    return SpawnedProcess(pid: pid, stdout: stdout.readEnd, stderr: errPipe.readEnd)
  }
  /// The identity of a running process, or `nil` when no such process exists.
  public func identity(of pid: Int32) -> LocalProcessIdentity? {
    guard pid > 0 else { return nil }
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = unsafe kinfo_proc()
    var size = unsafe MemoryLayout<kinfo_proc>.stride
    // A missing PID succeeds with size 0.
    guard unsafe sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0,
      unsafe info.kp_proc.p_stat != SZOMB
    else { return nil }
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
    let err = errno
    if err == ESRCH, Darwin.kill(pid, signalNumber) == 0 || errno == ESRCH { return }
    throw .commandFailed(
      command: "kill -\(signalNumber) \(pid)", exit: nil, output: Errno.describe(err))
  }
  /// Whether `127.0.0.1:port` can be bound now, with `SO_REUSEADDR` as uvicorn binds.
  public func isLoopbackPortAvailable(_ port: Int) throws(LocalServerError) -> Bool {
    let sock = socket(AF_INET, SOCK_STREAM, 0)
    guard sock >= 0 else { throw .spawnSetupFailed("socket: \(Errno.describe(errno))") }
    defer { close(sock) }
    try Self.allowAddressReuse(on: sock)
    var addr = sockaddr_in()
    (addr.sin_len, addr.sin_family, addr.sin_port, addr.sin_addr.s_addr) = (
      UInt8(MemoryLayout<sockaddr_in>.size), sa_family_t(AF_INET),
      in_port_t(UInt16(clamping: port).bigEndian), INADDR_LOOPBACK.bigEndian
    )
    return withUnsafePointer(to: &addr) { ptr in
      unsafe ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        unsafe bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
      }
    }
  }
  static func allowAddressReuse(on socketFD: Int32) throws(LocalServerError) {
    var reuse: Int32 = 1
    let len = socklen_t(MemoryLayout<Int32>.size)
    guard unsafe setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &reuse, len) == 0 else {
      throw .spawnSetupFailed("setsockopt: \(Errno.describe(errno))")
    }
  }
  static func check(_ step: String, _ status: Int32) throws(LocalServerError) {
    if status != 0 { throw .spawnSetupFailed("\(step): \(Errno.describe(status))") }
  }
  private static func spawn(_ launch: LocalProcessLaunch, stdout: Int32, stderr: Int32)
    throws(LocalServerError) -> pid_t
  {
    var (actions, attrs): (posix_spawn_file_actions_t?, posix_spawnattr_t?) = (nil, nil)
    try check("posix_spawn_file_actions_init", unsafe posix_spawn_file_actions_init(&actions))
    defer { unsafe posix_spawn_file_actions_destroy(&actions) }
    try check("posix_spawnattr_init", unsafe posix_spawnattr_init(&attrs))
    defer { unsafe posix_spawnattr_destroy(&attrs) }
    let flags =
      POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
      | POSIX_SPAWN_CLOEXEC_DEFAULT
    var (emptyMask, allSigs) = (sigset_t(), sigset_t())
    unsafe sigemptyset(&emptyMask)
    unsafe sigfillset(&allSigs)
    try check(
      "open /dev/null",
      unsafe posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0))
    try check("dup2 stdout", unsafe posix_spawn_file_actions_adddup2(&actions, stdout, 1))
    try check("dup2 stderr", unsafe posix_spawn_file_actions_adddup2(&actions, stderr, 2))
    try check("setflags", unsafe posix_spawnattr_setflags(&attrs, Int16(flags)))
    try check("setpgroup", unsafe posix_spawnattr_setpgroup(&attrs, 0))
    try check("setsigmask", unsafe posix_spawnattr_setsigmask(&attrs, &emptyMask))
    try check("setsigdefault", unsafe posix_spawnattr_setsigdefault(&attrs, &allSigs))
    if let dir = launch.workingDirectory {
      try check("chdir", unsafe posix_spawn_file_actions_addchdir(&actions, dir.path))
    }
    let argv = [launch.executable.path] + launch.arguments
    let envp = launch.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
    var pid: pid_t = 0
    let status = unsafe CStringArray.with(argv) { argvPtr in
      unsafe CStringArray.with(envp) { envPtr in
        unsafe posix_spawn(&pid, launch.executable.path, &actions, &attrs, argvPtr, envPtr)
      }
    }
    guard status == 0 else { throw .spawnFailed(executable: launch.executable.path, errno: status) }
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
    let ptrs: [UnsafeMutablePointer<CChar>?] = unsafe strings.map { unsafe strdup($0) } + [nil]
    defer { for unsafe ptr in unsafe ptrs { unsafe free(ptr) } }
    return ptrs.withUnsafeBufferPointer {
      guard let base = $0.baseAddress else { preconditionFailure("empty C array") }
      return unsafe body(base)
    }
  }
}

nonisolated struct OutputPipe {
  let readEnd: Int32
  let writeEnd: Int32
  init(markCloseOnExec: (Int32) -> Int32 = { fcntl($0, F_SETFD, FD_CLOEXEC) == 0 ? 0 : errno })
    throws(LocalServerError)
  {
    var fds: [Int32] = [-1, -1]
    guard unsafe pipe(&fds) == 0 else { throw .spawnSetupFailed("pipe: \(Errno.describe(errno))") }
    (readEnd, writeEnd) = (fds[0], fds[1])
    for desc in fds {
      let code = markCloseOnExec(desc)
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
    let (stream, cont) = AsyncStream.makeStream(of: LocalProcessOutput.self)
    output = stream
    let openPipes = Mutex(2)
    for (desc, kind) in [
      (stdout, LocalProcessOutput.Stream.standardOutput), (stderr, .standardError),
    ] {
      Thread.detachNewThread {
        Self.drain(desc, kind, into: cont)
        let rem = openPipes.withLock {
          $0 -= 1
          return $0
        }
        if rem == 0 { cont.finish() }
      }
    }
    Thread.detachNewThread { [self] in
      let exit = Self.reap(pid)
      let waiters = state.withLock { cur -> [CheckedContinuation<LocalProcessExit, Never>] in
        guard case .running(let list) = cur else { return [] }
        cur = .exited(exit)
        return list
      }
      for waiter in waiters { waiter.resume(returning: exit) }
    }
  }
  func waitForExit() async -> LocalProcessExit {
    await withCheckedContinuation { cont in
      let done = state.withLock { cur -> LocalProcessExit? in
        switch cur {
        case .exited(let exit): return exit
        case .running(var list):
          list.append(cont)
          cur = .running(waiters: list)
          return nil
        }
      }
      if let done { cont.resume(returning: done) }
    }
  }
  func send(_ signal: LocalProcessSignal) throws(LocalServerError) {
    try send(signalNumber: signal.rawValue)
  }
  func send(signalNumber: Int32) throws(LocalServerError) {
    // Held across `killpg` so the reaper cannot mark the exit (freeing the PID) mid-signal.
    let err = state.withLock { cur -> Int32? in
      guard case .running = cur else { return nil }
      return killpg(pid, signalNumber) == 0 || errno == ESRCH ? nil : errno
    }
    if let err {
      throw .commandFailed(
        command: "kill -\(signalNumber) -\(pid)", exit: nil, output: Errno.describe(err))
    }
  }
  static func drain(
    _ desc: Int32, _ kind: LocalProcessOutput.Stream,
    into cont: AsyncStream<LocalProcessOutput>.Continuation
  ) {
    defer { close(desc) }
    var (buf, count) = ([UInt8](repeating: 0, count: 16_384), 0)
    repeat {
      count = buf.withUnsafeMutableBytes { unsafe read(desc, $0.baseAddress, $0.count) }
      if count > 0 {
        cont.yield(LocalProcessOutput(kind, Data(buf[0..<count])))
      } else if count < 0, errno != EINTR {
        let msg = "[Omnigent] Reading the process output failed: \(Errno.describe(errno))\n"
        cont.yield(LocalProcessOutput(kind, Data(msg.utf8)))
        return
      }
    } while count != 0
  }
  static func reap(_ pid: Int32) -> LocalProcessExit {
    var status: Int32 = 0
    while true {
      let res = unsafe waitpid(pid, &status, 0)
      if res == pid { break }
      if res == -1, errno != EINTR { return .unknown }
    }
    // <sys/wait.h> macros are not imported: low 7 bits are signal, 0 for normal exit.
    let sig = status & 0x7f
    return sig == 0 ? .exited((status >> 8) & 0xff) : .signaled(sig)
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
    await withCheckedContinuation { cont in
      let armed = state.withLock { cur -> (any DispatchSourceProcess)? in
        if cur.finished { return nil }
        let src = DispatchSource.makeProcessSource(
          identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        (cur.continuation, cur.source) = (cont, src)
        return src
      }
      guard let src = armed else { return cont.resume() }
      src.setEventHandler { [self] in finish() }
      src.resume()
      // kqueue cannot watch a process that already exited, so check after arming.
      if !isAlive() { finish() }
    }
  }
  func finish() {
    let (cont, src) = state.withLock { cur in
      cur.finished = true
      defer { (cur.continuation, cur.source) = (nil, nil) }
      return (cur.continuation, cur.source)
    }
    src?.cancel()
    cont?.resume()
  }
}
