internal import Darwin
internal import Foundation
internal import OWLProtocol
internal import Synchronization
internal import os

/// Spawned web host process (`posix_spawn`) reporting exit on the main actor.
final class HostProcess {
  let pid: pid_t
  var sendSignal: (pid_t, Int32) -> Int32 = Darwin.kill
  private let exitSink: ExitSink
  private let exited = ExitFlag()

  var onExit: ((Int32, Bool) -> Void)? {
    get { exitSink.handler }
    set { exitSink.handler = newValue }
  }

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

  func kill() {
    if sendSignal(pid, SIGKILL) != 0, errno != ESRCH {
      Logger.session.error("kill(\(self.pid), SIGKILL) failed: errno \(errno)")
    }
  }

  func waitForExit(timeout: Duration) -> Bool {
    let deadline = ContinuousClock.now + timeout
    while isRunning, ContinuousClock.now < deadline { usleep(5_000) }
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

  private static func check(_ executable: URL, _ step: String, _ status: Int32)
    throws(WebLayerError)
  {
    guard status == 0 else {
      let reason = unsafe String(cString: strerror(status))
      throw .launchFailed("\(executable.path): \(step): \(reason)")
    }
  }
}

nonisolated private func reapChild(_ pid: pid_t) -> (Int32, Bool) {
  var status: Int32 = 0
  while true {
    let result = unsafe waitpid(pid, &status, 0)
    if result == pid { break }
    if result == -1, errno != EINTR { return (0, false) }
  }
  let signal = status & 0x7f
  return signal == 0 ? ((status >> 8) & 0xff, false) : (signal, true)
}

nonisolated private func withCStringArray<Result>(
  _ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> Result
) -> Result {
  let pointers: [UnsafeMutablePointer<CChar>?] = unsafe strings.map { unsafe strdup($0) } + [nil]
  defer { for unsafe pointer in unsafe pointers { unsafe free(pointer) } }
  return pointers.withUnsafeBufferPointer { buffer in
    guard let base = buffer.baseAddress else { preconditionFailure("empty C array") }
    return unsafe body(base)
  }
}

nonisolated private final class ExitFlag: Sendable {
  let value = Mutex(false)
}

private final class ExitSink {
  var handler: ((Int32, Bool) -> Void)?
  // The reaper thread can drop the last reference off the main actor.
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
  static let freeze = Logger(subsystem: "ai.omnigent.weblayer", category: "freeze")
}

/// Client-side stall detector comparing input delivery against frame arrivals (`owl_freeze.h`).
nonisolated struct FreezeDetector: Sendable {
  enum Verdict: Equatable, Sendable {
    case quiet
    case stalled(milliseconds: UInt64, line: UInt32)
    case recovered(milliseconds: UInt64)
  }

  private(set) var inputsSent: UInt64 = 0
  private(set) var inputsUnsent: UInt64 = 0
  private(set) var lastInputNanos: UInt64 = 0
  private(set) var unansweredSinceNanos: UInt64 = 0
  private(set) var waiting = InlineArray<7, UInt32>(repeating: 0)
  private(set) var frames: UInt64 = 0
  private(set) var lastFrameNanos: UInt64 = 0
  private var waitingTotal: UInt32 = 0
  private var expectantInputs: UInt64 = 0
  private var episode = owl_stall_episode()
  private var framesAtUnseenTick: UInt64 = 0
  private var unseenSinceNanos: UInt64 = 0
  private var unseenEpisode = owl_stall_episode()

  var isWaiting: Bool { unansweredSinceNanos != 0 }

  static let lateInputNanos: UInt64 = 300_000_000
  static let lateInputQuietNanos: UInt64 = 5_000_000_000
  private var lateInputs: UInt64 = 0
  private var worstLateNanos: UInt64 = 0
  private var lateLineNanos: UInt64 = 0

  struct LateInput: Equatable, Sendable {
    var milliseconds: UInt64
    var count: UInt64
    var worstMilliseconds: UInt64
  }

  mutating func noteDelivery(happened: UInt64, now: UInt64) -> LateInput? {
    guard happened != 0, now > happened, now - happened >= Self.lateInputNanos else { return nil }
    lateInputs += 1
    worstLateNanos = max(worstLateNanos, now - happened)
    guard lateLineNanos == 0 || now - lateLineNanos >= Self.lateInputQuietNanos else { return nil }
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

  mutating func tick(now: UInt64) -> Verdict {
    Self.advance(&episode, now: now, since: unansweredSinceNanos, inputs: expectantInputs)
  }

  mutating func tickUnseen(now: UInt64, showable: Bool) -> Verdict {
    let arrived = frames != framesAtUnseenTick
    framesAtUnseenTick = frames
    if showable || !arrived {
      unseenSinceNanos = 0
    } else if unseenSinceNanos == 0 {
      unseenSinceNanos = now
    }
    return Self.advance(&unseenEpisode, now: now, since: unseenSinceNanos, inputs: 0)
  }

  private static func advance(
    _ episode: inout owl_stall_episode, now: UInt64, since: UInt64, inputs: UInt64
  ) -> Verdict {
    let step = owl_stall_advance(episode, now, since, OWL_STALL_VIEW_SECONDS, inputs, true)
    episode = step.episode
    let milliseconds = now > step.since_nanos ? (now - step.since_nanos) / 1_000_000 : 0
    switch step.action {
    case .report: return .stalled(milliseconds: milliseconds, line: step.line)
    case .ended: return .recovered(milliseconds: milliseconds)
    default: return .quiet
    }
  }

  var waitingText: String {
    ["click", "wheel", "key", "move", "text", "drag", "keyup"]
      .enumerated().map { "\($0.element):\(waiting[$0.offset])" }.joined(separator: ",")
  }
}

nonisolated struct HostHealthReport: Equatable, Sendable {
  var kind: UInt64
  var milliseconds: UInt64
  var receivedNanos: UInt64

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

nonisolated struct WebSurfaceState: Equatable, Sendable {
  var inWindow = false
  var windowVisible = false
  var windowIsKey = false
  var isHidden = false
  var isFirstResponder = false
  var firstResponder = "none"

  var text: String {
    "window:\(inWindow ? 1 : 0),on_screen:\(windowVisible ? 1 : 0),key:\(windowIsKey ? 1 : 0)"
      + ",hidden:\(isHidden ? 1 : 0),first_responder:\(isFirstResponder ? 1 : 0)"
      + ",keyboard_at:\(firstResponder)"
  }
}

nonisolated struct SessionFreezeState: Sendable {
  var lastTickNanos: UInt64 = 0
  var hostCPU: (cpuNanos: UInt64, atNanos: UInt64)?
  var hostCPUPercent: Int?
  var lastHostReport: HostHealthReport?
  var sendFailures: UInt64 = 0
}

extension Session {
  static let freezeLineLimit = 128
  private static let lateTickNanos: UInt64 = 2_500_000_000

  func logFreeze(_ line: String) {
    Logger.freeze.notice("freeze \(line, privacy: .public)")
    freezeLines.append(line)
    if freezeLines.count > Self.freezeLineLimit {
      freezeLines.removeFirst(freezeLines.count - Self.freezeLineLimit)
    }
  }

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
      return
    }
    for view in views.values.sorted(by: { $0.id < $1.id }) { view.freezeTick(now: now) }
  }

  func noteHostReport(_ fields: WireDecoder, view: WebView?) {
    guard let text = fields.string(.text), !text.isEmpty else {
      Logger.freeze.error("A host health report carried no text.")
      lastProtocolError = .channelFailed("A host health report carried no text.")
      return
    }
    let report = HostHealthReport(
      kind: fields.u64(.healthKind) ?? 0, milliseconds: fields.u64(.elapsedMilliseconds) ?? 0,
      receivedNanos: uptimeNanos())
    if let view { view.lastHostReport = report } else { freeze.lastHostReport = report }
    logFreeze("from=host \(text.prefix(1000))")
  }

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
