internal import Darwin
internal import Foundation
internal import OWLProtocol
internal import Synchronization
internal import os

/// A spawned web host process. Reports its exit on the main actor.
///
/// Spawned with `posix_spawn` (as `PosixSpawnProcessRunner` in OmnigentDesktop does) so the host
/// can get extra descriptors, the DevTools pipe, while every other descriptor of the app stays
/// closed in it.
final class HostProcess {
  let pid: pid_t
  /// Delivers a signal, returning `kill`'s result. A test swaps it to model a refusal.
  var sendSignal: (pid_t, Int32) -> Int32 = Darwin.kill
  private let exitSink: ExitSink
  private let exited = ExitFlag()

  /// Called once, on the main actor, with the exit status and whether a signal ended it.
  var onExit: ((Int32, Bool) -> Void)? {
    get { exitSink.handler }
    set { exitSink.handler = newValue }
  }

  /// Spawns `executable` with standard input from `/dev/null` and the app's standard output.
  /// - Parameters:
  ///   - executable: The program.
  ///   - arguments: Its arguments, without the program name.
  ///   - descriptors: Extra descriptors for the child, keyed by their number there (for example
  ///     `[3: commandsReadEnd, 4: repliesWriteEnd]`). The caller still owns and closes its own.
  /// - Throws: `.launchFailed` when the process cannot start.
  init(executable: URL, arguments: [String], descriptors: [Int32: Int32] = [:])
    throws(WebLayerError)
  {
    let pid = try Self.spawn(executable: executable, arguments: arguments, descriptors: descriptors)
    let sink = ExitSink()
    self.pid = pid
    exitSink = sink
    let exited = exited
    Thread.detachNewThread {
      let (status, signaled) = reapChild(pid)
      exited.value.withLock { $0 = true }
      DispatchQueue.main.async {
        MainActor.assumeIsolated { sink.fire(status: status, signaled: signaled) }
      }
    }
  }

  var isRunning: Bool { !exited.value.withLock { $0 } }

  /// Sends SIGKILL. A host that already exited is not an error.
  func kill() {
    if sendSignal(pid, SIGKILL) != 0, errno != ESRCH {
      Logger.session.error("kill(\(self.pid), SIGKILL) failed: errno \(errno)")
    }
  }

  /// Blocks the caller until the process exits or `timeout` passes.
  /// - Returns: Whether the process exited.
  func waitForExit(timeout: Duration) -> Bool {
    let deadline = ContinuousClock.now + timeout
    while isRunning, ContinuousClock.now < deadline {
      usleep(5_000)
    }
    return !isRunning
  }

  private static func spawn(executable: URL, arguments: [String], descriptors: [Int32: Int32])
    throws(WebLayerError) -> pid_t
  {
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    let initActions = unsafe posix_spawn_file_actions_init(&actions)
    try check(executable, "posix_spawn_file_actions_init", initActions)
    defer { unsafe posix_spawn_file_actions_destroy(&actions) }
    try check(executable, "posix_spawnattr_init", unsafe posix_spawnattr_init(&attributes))
    defer { unsafe posix_spawnattr_destroy(&attributes) }

    var steps: [(String, Int32)] = [
      (
        "open /dev/null",
        unsafe posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
      ),
      ("inherit stdout", unsafe posix_spawn_file_actions_addinherit_np(&actions, 1)),
      ("inherit stderr", unsafe posix_spawn_file_actions_addinherit_np(&actions, 2)),
    ]
    for (child, parent) in descriptors.sorted(by: { $0.key < $1.key }) {
      let status =
        parent == child
        ? unsafe posix_spawn_file_actions_addinherit_np(&actions, parent)
        : unsafe posix_spawn_file_actions_adddup2(&actions, parent, child)
      steps.append(("descriptor \(child)", status))
    }
    // Only the descriptors named above reach the child; signals start at their defaults.
    let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
    var emptyMask = sigset_t()
    var allSignals = sigset_t()
    unsafe sigemptyset(&emptyMask)
    unsafe sigfillset(&allSignals)
    steps += [
      ("setflags", unsafe posix_spawnattr_setflags(&attributes, Int16(flags))),
      ("setsigmask", unsafe posix_spawnattr_setsigmask(&attributes, &emptyMask)),
      ("setsigdefault", unsafe posix_spawnattr_setsigdefault(&attributes, &allSignals)),
    ]
    for (step, status) in steps { try check(executable, step, status) }

    let argv = [executable.path] + arguments
    let environment = ProcessInfo.processInfo.environment.sorted { $0.key < $1.key }
      .map { "\($0.key)=\($0.value)" }
    var pid: pid_t = 0
    let status = unsafe withCStringArray(argv) { argvPointer in
      unsafe withCStringArray(environment) { environmentPointer in
        unsafe posix_spawn(
          &pid, executable.path, &actions, &attributes, argvPointer, environmentPointer)
      }
    }
    try check(executable, "posix_spawn", status)
    return pid
  }

  /// Fails a spawn step, which returns its error code rather than setting `errno`.
  private static func check(_ executable: URL, _ step: String, _ status: Int32)
    throws(WebLayerError)
  {
    guard status == 0 else {
      let reason = unsafe String(cString: strerror(status))
      throw .launchFailed("\(executable.path): \(step): \(reason)")
    }
  }
}

/// Blocks until `pid` exits. Returns the exit status, or the signal and `true`.
nonisolated private func reapChild(_ pid: pid_t) -> (Int32, Bool) {
  var status: Int32 = 0
  while true {
    let result = unsafe waitpid(pid, &status, 0)
    if result == pid { break }
    // ECHILD means something else reaped it; report a plain exit.
    if result == -1, errno != EINTR { return (0, false) }
  }
  // The <sys/wait.h> macros are not imported: low 7 bits are the signal, 0 for a normal exit.
  let signal = status & 0x7f
  return signal == 0 ? ((status >> 8) & 0xff, false) : (signal, true)
}

/// A NULL-terminated `char *[]` that lives for the duration of `body`.
nonisolated private func withCStringArray<Result>(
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

/// Whether the reaper saw the child exit.
nonisolated private final class ExitFlag: Sendable {
  let value = Mutex(false)
}

private final class ExitSink {
  var handler: ((Int32, Bool) -> Void)?

  // The reaper thread can drop the last reference off the main actor; run deinit on the main
  // actor instead of trapping there.
  isolated deinit {}

  func fire(status: Int32, signaled: Bool) {
    let handler = handler
    self.handler = nil
    handler?(status, signaled)
  }
}

extension Logger {
  static let session = Logger(subsystem: "ai.omnigent.weblayer", category: "session")
  static let view = Logger(subsystem: "ai.omnigent.weblayer", category: "view")

  /// Freeze diagnostics. Read with
  /// `log show --last 30m --predicate 'subsystem BEGINSWITH "ai.omnigent.weblayer"'`.
  static let freeze = Logger(subsystem: "ai.omnigent.weblayer", category: "freeze")
}

/// The client's own evidence that a page is frozen: input was sent and no frame came back. It
/// needs nothing from the host, so it still speaks when the host is what is stuck. Times are
/// uptime nanoseconds from the caller; the rules are the host's (owl_freeze.h).
nonisolated struct FreezeDetector: Sendable {
  /// What a tick found.
  enum Verdict: Equatable, Sendable {
    case quiet
    /// Input has waited this long for a frame; `line` is the place in the reporting schedule.
    case stalled(milliseconds: UInt64, line: UInt32)
    /// A frame arrived after a reported stall of this length.
    case recovered(milliseconds: UInt64)
  }

  /// Input messages sent to the host, and input that was not sent because the view was not live.
  private(set) var inputsSent: UInt64 = 0
  private(set) var inputsUnsent: UInt64 = 0
  private(set) var lastInputNanos: UInt64 = 0
  /// The first input that expects a frame since the last frame; 0 when nothing waits.
  private(set) var unansweredSinceNanos: UInt64 = 0
  /// Input sent since the last frame, by `OWLInputClass`.
  private(set) var waiting = InlineArray<7, UInt32>(repeating: 0)
  private(set) var frames: UInt64 = 0
  private(set) var lastFrameNanos: UInt64 = 0
  private var waitingTotal: UInt32 = 0
  private var expectantInputs: UInt64 = 0
  private var episode = owl_stall_episode()
  private var framesAtUnseenTick: UInt64 = 0
  private var unseenSinceNanos: UInt64 = 0
  private var unseenEpisode = owl_stall_episode()

  /// Whether input is waiting for a frame.
  var isWaiting: Bool { unansweredSinceNanos != 0 }

  /// A user's input that reaches the view this long after it happened was held up in the app.
  static let lateInputNanos: UInt64 = 300_000_000
  /// Nanoseconds between two lines about late input, as between the first lines of two stalls.
  static let lateInputQuietNanos: UInt64 = 5_000_000_000
  private var lateInputs: UInt64 = 0
  private var worstLateNanos: UInt64 = 0
  private var lateLineNanos: UInt64 = 0

  /// Input that waited in the app before the view got it: the page could not answer meanwhile.
  struct LateInput: Equatable, Sendable {
    var milliseconds: UInt64
    /// Late inputs since the last line, this one included, and the longest wait among them.
    var count: UInt64
    var worstMilliseconds: UInt64
  }

  /// Compares when a user's input happened with when the view got it, both in uptime
  /// nanoseconds. Returns what to write when it was held up; later ones within
  /// `lateInputQuietNanos` are counted into the next line.
  mutating func noteDelivery(happened: UInt64, now: UInt64) -> LateInput? {
    guard happened != 0, now > happened, now - happened >= Self.lateInputNanos else { return nil }
    lateInputs += 1
    worstLateNanos = max(worstLateNanos, now - happened)
    guard lateLineNanos == 0 || now - lateLineNanos >= Self.lateInputQuietNanos else {
      return nil
    }
    let late = LateInput(
      milliseconds: (now - happened) / 1_000_000, count: lateInputs,
      worstMilliseconds: worstLateNanos / 1_000_000)
    lateLineNanos = now
    lateInputs = 0
    worstLateNanos = 0
    return late
  }

  mutating func noteInput(_ input: OWLInputClass, sent: Bool, now: UInt64) {
    guard sent else {
      inputsUnsent += 1
      return
    }
    inputsSent += 1
    lastInputNanos = now
    let index = Int(input.rawValue)
    if waiting.indices.contains(index) { waiting[index] &+= 1 }
    waitingTotal &+= 1
    guard owl_input_expects_frame(input) else { return }
    expectantInputs += 1
    if unansweredSinceNanos == 0 { unansweredSinceNanos = now }
  }

  mutating func noteFrame(now: UInt64) {
    frames += 1
    lastFrameNanos = now
    guard waitingTotal != 0 else { return }
    waitingTotal = 0
    unansweredSinceNanos = 0
    waiting = InlineArray(repeating: 0)
  }

  /// Advances the detector by one tick of the client's timer.
  mutating func tick(now: UInt64) -> Verdict {
    let step = owl_stall_advance(
      episode, now, unansweredSinceNanos, OWL_STALL_VIEW_SECONDS, expectantInputs, true)
    episode = step.episode
    let milliseconds = now > step.since_nanos ? (now - step.since_nanos) / 1_000_000 : 0
    switch step.action {
    case .report: return .stalled(milliseconds: milliseconds, line: step.line)
    case .ended: return .recovered(milliseconds: milliseconds)
    default: return .quiet
    }
  }

  /// Advances the check for frames nobody can see: they keep arriving while the layer that
  /// shows them is in no window or has no size. Reported once, and once more when it ends.
  mutating func tickUnseen(now: UInt64, showable: Bool) -> Verdict {
    let arrived = frames != framesAtUnseenTick
    framesAtUnseenTick = frames
    if showable || !arrived {
      unseenSinceNanos = 0
    } else if unseenSinceNanos == 0 {
      unseenSinceNanos = now
    }
    let step = owl_stall_advance(
      unseenEpisode, now, unseenSinceNanos, OWL_STALL_VIEW_SECONDS, 0, true)
    unseenEpisode = step.episode
    let milliseconds = now > step.since_nanos ? (now - step.since_nanos) / 1_000_000 : 0
    switch step.action {
    case .report: return .stalled(milliseconds: milliseconds, line: step.line)
    case .ended: return .recovered(milliseconds: milliseconds)
    default: return .quiet
    }
  }

  /// The waiting input as `click:1,wheel:0,...`, in the order the host writes it.
  var waitingText: String {
    let names = ["click", "wheel", "key", "move", "text", "drag", "keyup"]
    return names.enumerated().map { "\($0.element):\(waiting[$0.offset])" }.joined(separator: ",")
  }
}

/// A health report from the host's freeze watch, as the client last received it.
nonisolated struct HostHealthReport: Equatable, Sendable {
  /// `OWLHealthKind`, raw: a newer host may send kinds this client does not know.
  var kind: UInt64
  var milliseconds: UInt64
  var receivedNanos: UInt64

  /// The kind as the host names it in its lines.
  var kindName: String {
    switch OWLHealthKind(rawValue: kind) {
    case .viewStall: "view-stall"
    case .viewRecovered: "view-recovered"
    case .rendererProbe: "renderer-probe"
    case .rendererUnresponsive: "renderer-unresponsive"
    case .rendererResponsive: "renderer-responsive"
    case .hostStall: "host-stall"
    case .hostRecovered: "host-recovered"
    case .channelBacklog: "channel-backlog"
    case .channelDrained: "channel-drained"
    default: "kind-\(kind)"
    }
  }
}

/// What the hosting view knows that its `WebView` does not: whether clicks and typing can reach
/// the page at all.
nonisolated struct WebSurfaceState: Equatable, Sendable {
  var inWindow = false
  var windowVisible = false
  var windowIsKey = false
  var isHidden = false
  var isFirstResponder = false
  /// The class that has the keyboard instead; never anything it holds.
  var firstResponder = "none"

  var text: String {
    "window:\(inWindow ? 1 : 0),on_screen:\(windowVisible ? 1 : 0),key:\(windowIsKey ? 1 : 0)"
      + ",hidden:\(isHidden ? 1 : 0),first_responder:\(isFirstResponder ? 1 : 0)"
      + ",keyboard_at:\(firstResponder)"
  }
}

/// What the session keeps for freeze diagnostics between ticks.
nonisolated struct SessionFreezeState: Sendable {
  var lastTickNanos: UInt64 = 0
  /// The host's CPU time at the previous tick, while a view waited for a frame.
  var hostCPU: (cpuNanos: UInt64, atNanos: UInt64)?
  /// The share of one core the host used over the last tick, in percent; nil when not sampled.
  var hostCPUPercent: Int?
  /// The last report about the host itself (its main thread, the channel).
  var lastHostReport: HostHealthReport?
  /// Messages the channel refused to take from this side.
  var sendFailures: UInt64 = 0
}

/// The client half of the freeze diagnostics: a coarse timer that notices input going
/// unanswered, and the place every freeze line is written. See DESIGN.md, "Freeze diagnostics".
extension Session {
  /// How many diagnostic lines `freezeLines` keeps.
  static let freezeLineLimit = 128
  /// A tick this late means the app was not running its timers, so frames may sit unread.
  private static let lateTickNanos: UInt64 = 2_500_000_000

  /// Writes a freeze diagnostic to the unified log and keeps it in `freezeLines`.
  func logFreeze(_ line: String) {
    Logger.freeze.notice("freeze \(line, privacy: .public)")
    freezeLines.append(line)
    if freezeLines.count > Self.freezeLineLimit {
      freezeLines.removeFirst(freezeLines.count - Self.freezeLineLimit)
    }
  }

  /// Runs about once a second while the host is up. Costs a few comparisons per view unless a
  /// view has input waiting for a frame.
  func freezeTick() {
    let now = uptimeNanos()
    let previous = freeze.lastTickNanos
    freeze.lastTickNanos = now
    let waiting = views.values.contains { $0.freeze.isWaiting }
    sampleHostCPU(now: now, wanted: waiting)
    if previous != 0, now - previous > Self.lateTickNanos {
      if waiting {
        logFreeze(
          "kind=client-timer-late late_ms=\((now - previous) / 1_000_000) "
            + freezeStateText(now: now))
      }
      return  // Let the frames that queued up meanwhile be read before judging anything.
    }
    for view in views.values.sorted(by: { $0.id < $1.id }) {
      view.freezeTick(now: now)
    }
  }

  /// A report from the host's freeze watch: about `view`, or about the host itself.
  func noteHostReport(_ fields: WireDecoder, view: WebView?) {
    guard let text = fields.string(.text), !text.isEmpty else {
      Logger.freeze.error("A host health report carried no text.")
      lastProtocolError = .channelFailed("A host health report carried no text.")
      return
    }
    let report = HostHealthReport(
      kind: fields.u64(.healthKind) ?? 0, milliseconds: fields.u64(.elapsedMilliseconds) ?? 0,
      receivedNanos: uptimeNanos())
    if let view {
      view.lastHostReport = report
    } else {
      freeze.lastHostReport = report
    }
    logFreeze("from=host \(text.prefix(1000))")
  }

  /// The host and the channel as the app sees them, as `key=value` pairs.
  func freezeStateText(now: UInt64) -> String {
    let ping = outstandingPing.map { (ContinuousClock.now - $0.sent).milliseconds } ?? 0
    let report = freeze.lastHostReport.map {
      "\($0.kindName),age_ms:\(WebView.ageMilliseconds(now, $0.receivedNanos))"
    }
    let cpu = freeze.hostCPUPercent.map(String.init) ?? "unknown"
    return [
      "host=pid:\(process?.pid ?? 0),running:\(process?.isRunning == true ? 1 : 0),cpu_pct:\(cpu)",
      "ping_ms=\(ping)", "recv_queue=\(channel?.receiveBacklog ?? -1)",
      "send_failures=\(freeze.sendFailures)", "host_report=\(report ?? "none")",
    ].joined(separator: " ")
  }

  /// Samples the host's CPU time while a view waits, so a stall line can say whether the host
  /// was spinning or idle.
  private func sampleHostCPU(now: UInt64, wanted: Bool) {
    guard wanted, let process, let cpu = hostCPUNanos(process.pid) else {
      freeze.hostCPU = nil
      freeze.hostCPUPercent = nil
      return
    }
    if let last = freeze.hostCPU, now > last.atNanos, cpu >= last.cpuNanos {
      freeze.hostCPUPercent = Int((cpu - last.cpuNanos) * 100 / (now - last.atNanos))
    }
    freeze.hostCPU = (cpu, now)
  }

  /// User plus system CPU time `pid` has used, in nanoseconds; nil when the kernel will not say.
  nonisolated static func processCPUNanos(_ pid: pid_t) -> UInt64? {
    var info = rusage_info_current()
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      unsafe pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        unsafe proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0)
      }
    }
    var timebase = mach_timebase_info_data_t()
    guard result == 0, unsafe mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0
    else { return nil }
    return (info.ri_user_time + info.ri_system_time) * UInt64(timebase.numer)
      / UInt64(timebase.denom)
  }
}

extension Duration {
  /// Whole milliseconds, for log lines.
  fileprivate var milliseconds: Int64 {
    components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
  }
}
