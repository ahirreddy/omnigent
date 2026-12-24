import Foundation
import Network
import OmnigentViewTesting
import Synchronization
import Testing

@testable import OmnigentDesktop

let fakeCLI = "/fake/bin/omnigent"
func url(_ raw: String) throws -> URL { try #require(URL(string: raw)) }
func loopback(_ port: Int) throws -> URL {
  try #require(LocalServerEndpoint.loopbackURL(port: port))
}
func announces(_ port: Int) -> FakeRunner.Behavior {
  { $0.print("Starting omnigent server on 127.0.0.1:\(port)") }
}
func writeText(_ text: String, to file: URL) throws {
  try FileManager.default.createDirectory(
    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(text.utf8).write(to: file)
}
func freshDefaults(_ prefix: String = "ai.omnigent.desktop.tests") throws -> UserDefaults {
  let suite = "\(prefix).\(UUID().uuidString)"
  let defs = try #require(UserDefaults(suiteName: suite))
  defs.removePersistentDomain(forName: suite)
  return defs
}
@MainActor func waitUntil(within dur: Duration, _ cond: () -> Bool) async {
  _ = await MainLoop.waitUntil(timeout: dur, cond)
}

final class TempDir: Sendable {
  let url: URL
  init() throws {
    url = FileManager.default.temporaryDirectory.appending(path: "ot-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }
  deinit { try? FileManager.default.removeItem(at: url) }
}

final class FakeProcess: LocalProcessHandle {
  let pid: Int32
  let output: AsyncStream<LocalProcessOutput>
  let launch: LocalProcessLaunch
  private let termExits: Bool
  private let cont: AsyncStream<LocalProcessOutput>.Continuation
  private let state = Mutex<(exit: LocalProcessExit?, signals: [LocalProcessSignal])>((nil, []))
  init(pid: Int32, launch: LocalProcessLaunch, termExits: Bool) {
    (self.pid, self.launch, self.termExits) = (pid, launch, termExits)
    (output, cont) = AsyncStream.makeStream(of: LocalProcessOutput.self)
  }
  var signals: [LocalProcessSignal] { state.withLock(\.signals) }
  var exited: Bool { state.withLock { $0.exit != nil } }
  func print(_ line: String, stream: LocalProcessOutput.Stream = .standardOutput) {
    cont.yield(LocalProcessOutput(stream, Data((line + "\n").utf8)))
  }
  func exit(_ code: LocalProcessExit) {
    cont.finish()
    state.withLock { if $0.exit == nil { $0.exit = code } }
  }
  func waitForExit() async -> LocalProcessExit {
    while true {
      if let code = state.withLock(\.exit) { return code }
      if (try? await Task.sleep(for: .milliseconds(2))) == nil { await Task.yield() }
    }
  }
  func send(_ sig: LocalProcessSignal) throws(LocalServerError) {
    let alive = state.withLock { cur -> Bool in
      guard cur.exit == nil else { return false }
      cur.signals.append(sig)
      return true
    }
    if alive && (sig == .kill || termExits) { exit(.signaled(sig.rawValue)) }
  }
}

final class FakeRunner: LocalProcessRunning {
  typealias Behavior = @Sendable (FakeProcess) -> Void
  struct State {
    var processes: [FakeProcess] = []
    var behaviors: [Behavior] = []
    var external: [Int32: LocalProcessIdentity] = [:]
    var externalSignals: [(Int32, LocalProcessSignal)] = []
    var busyPorts: Set<Int> = []
    var ignoresTerminate = false
    var launchFailure: LocalServerError?
    var portCheckFailure: LocalServerError?
  }
  let state = Mutex(State())
  var processes: [FakeProcess] { state.withLock(\.processes) }
  var launches: [LocalProcessLaunch] { processes.map(\.launch) }
  var externalSignals: [(Int32, LocalProcessSignal)] { state.withLock(\.externalSignals) }
  func script(_ list: Behavior...) { state.withLock { $0.behaviors += list } }
  func addExternal(_ id: LocalProcessIdentity) { state.withLock { $0.external[id.pid] = id } }
  func launch(_ launch: LocalProcessLaunch) throws(LocalServerError) -> any LocalProcessHandle {
    if let err = state.withLock(\.launchFailure) { throw err }
    let (proc, act) = state.withLock { cur -> (FakeProcess, Behavior?) in
      let pid = Int32(1_001 + cur.processes.count)
      let proc = FakeProcess(pid: pid, launch: launch, termExits: !cur.ignoresTerminate)
      cur.processes.append(proc)
      return (proc, cur.behaviors.isEmpty ? nil : cur.behaviors.removeFirst())
    }
    act?(proc)
    return proc
  }
  func identity(of pid: Int32) -> LocalProcessIdentity? {
    state.withLock { cur in
      if let ext = cur.external[pid] { return ext }
      guard cur.processes.contains(where: { $0.pid == pid && !$0.exited }) else { return nil }
      return LocalProcessIdentity(pid: pid, startMicroseconds: Int64(pid) * 1_000)
    }
  }
  func waitForExit(ofUnrelated pid: Int32) async {
    while state.withLock({ $0.external[pid] != nil }) {
      guard (try? await Task.sleep(for: .milliseconds(5))) != nil else { return }
    }
  }
  func send(_ sig: LocalProcessSignal, toGroupOf pid: Int32) throws(LocalServerError) {
    state.withLock { cur in
      cur.externalSignals.append((pid, sig))
      if sig == .kill || !cur.ignoresTerminate { cur.external[pid] = nil }
    }
  }
  func isLoopbackPortAvailable(_ port: Int) throws(LocalServerError) -> Bool {
    if let err = state.withLock(\.portCheckFailure) { throw err }
    return state.withLock { !$0.busyPorts.contains(port) }
  }
}

final class FakeProbe: LocalServerProbing {
  struct State {
    var answers: [URL: [LocalServerProbeResult]] = [:]
    var counts: [URL: Int] = [:]
    var signIn: CLISignInProbe = .unreachable
    var bearers: [String?] = []
  }
  let state = Mutex(State())
  func answer(_ url: URL, _ list: LocalServerProbeResult...) {
    state.withLock { $0.answers[url] = list }
  }
  func signInProbe(_ serverURL: URL, bearer: String?) async -> CLISignInProbe {
    await Task.yield()
    return state.withLock { cur in
      cur.bearers.append(bearer)
      return cur.signIn
    }
  }
  func probe(_ baseURL: URL) async -> LocalServerProbeResult {
    await Task.yield()
    return state.withLock { cur in
      cur.counts[baseURL, default: 0] += 1
      guard var list = cur.answers[baseURL], !list.isEmpty else {
        return .notReady("connection refused")
      }
      let next = list.count > 1 ? list.removeFirst() : list[0]
      cur.answers[baseURL] = list
      return next
    }
  }
}

final class FakeClock: LocalServerClock {
  private struct State {
    var elapsed = Duration.zero
    var sleeps: [Duration] = []
    var holds = false
  }
  private let base = ContinuousClock.now
  private let state = Mutex(State())
  var now: ContinuousClock.Instant { base + state.withLock(\.elapsed) }
  var recordedSleeps: [Duration] { state.withLock(\.sleeps) }
  func holdLaterSleeps(_ holds: Bool = true) { state.withLock { $0.holds = holds } }
  func sleep(for dur: Duration) async throws {
    try Task.checkCancellation()
    let holds = state.withLock { cur -> Bool in
      cur.sleeps.append(dur)
      if !cur.holds { cur.elapsed += dur }
      return cur.holds
    }
    if holds { try await Task.sleep(for: .seconds(600)) }
    for _ in 0..<5 { await Task.yield() }
    try Task.checkCancellation()
  }
}

@MainActor
final class LocalServerHarness {
  let runner = FakeRunner()
  let probe = FakeProbe()
  let clock = FakeClock()
  let dir: TempDir
  let dataDirectory: URL
  let preferences: LocalServerPreferences
  let manager: LocalServerManager
  let records: LocalServerRecordStore
  let dependencies: LocalServerManager.Dependencies
  init(
    capability: LocalServerCapability = .available, executables: Set<String> = [fakeCLI],
    configure: (LocalServerPreferences) -> Void = { _ in }
  ) throws {
    dir = try TempDir()
    dataDirectory = dir.url.appending(path: "data")
    preferences = LocalServerPreferences(defaults: try freshDefaults("ai.omnigent.desktop.lsm"))
    preferences.dataDirectory = dataDirectory.path
    configure(preferences)
    records = LocalServerRecordStore(directory: dir.url.appending(path: "records"))
    let sys = LocalCLIDiscovery.System(
      homeDirectory: dir.url, isExecutableFile: { executables.contains($0) },
      loginShellPath: { "/fake/bin:/usr/bin:/bin" })
    var timing = LocalServerManager.Timing()
    (timing.serverReadiness, timing.hostConnect) = (.seconds(30), .seconds(30))
    dependencies = LocalServerManager.Dependencies(
      runner: runner, probe: probe, clock: clock, records: records, cliSystem: sys,
      environment: ["HOME": dir.url.path, "DYLD_INSERT_LIBRARIES": "/x.dylib", "LANG": "C"],
      homeDirectory: dir.url, timing: timing)
    manager = LocalServerManager(
      capability: capability, preferences: preferences, dependencies: dependencies)
  }
  func startReady(
    port: Int = 6767, manifest: LocalServerManifest? = nil, trigger: LocalServerStartTrigger = .user
  ) async throws -> URL {
    let tgt = try loopback(port)
    runner.script(announces(port))
    probe.answer(tgt, .ready(manifest))
    await manager.startServer(trigger: trigger)
    return tgt
  }
}

final class LoopbackStub: Sendable {
  struct Reply: Sendable {
    let status: Int
    let body: String
    let location: String?
    init(_ status: Int, _ body: String = "", _ location: String? = nil) {
      (self.status, self.body, self.location) = (status, body, location)
    }
  }
  let listener: NWListener
  let port: Int
  let url: URL
  init(_ replies: [String: Reply]) async throws {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let sock = try NWListener(using: params)
    listener = sock
    sock.newConnectionHandler = { conn in
      conn.start(queue: .global())
      conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
        let req = data.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        let path = req.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let rep = replies[path] ?? Reply(404)
        let hdr = rep.location.map { "Location: \($0)\r\n" } ?? ""
        let raw = Data(
          ("HTTP/1.1 \(rep.status) OK\r\nContent-Length: \(rep.body.utf8.count)\r\n"
            + "Connection: close\r\n\(hdr)\r\n" + rep.body).utf8)
        conn.send(content: raw, completion: .contentProcessed { _ in conn.cancel() })
      }
    }
    let bound = await withCheckedContinuation { (cont: CheckedContinuation<Int, Never>) in
      let done = Mutex(false)
      sock.stateUpdateHandler = { state in
        guard case .ready = state else { return }
        if done.withLock({ cur in
          defer { cur = true }
          return !cur
        }) {
          cont.resume(returning: Int(sock.port?.rawValue ?? 0))
        }
      }
      sock.start(queue: .global())
    }
    (port, url) = (bound, try OmnigentDesktopTests.url("http://127.0.0.1:\(bound)"))
  }
  deinit { listener.cancel() }
}
