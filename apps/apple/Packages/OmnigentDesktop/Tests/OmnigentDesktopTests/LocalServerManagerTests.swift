import Darwin
import Foundation
import Network
import OmnigentViewTesting
import Synchronization
import Testing

@testable import OmnigentDeepLinks
@testable import OmnigentDesktop

#if os(macOS)
  import AppKit
  import ObjectiveC
  import os
#endif

typealias ProcAct = @Sendable (FakeProcess) -> Void
struct StubReply: Sendable {
  let status: Int
  let body: String
  let loc: String?
}
let fakeCLI = "/fake/bin/omnigent"
func url(_ raw: String) throws -> URL { try #require(URL(string: raw)) }
func loopback(_ port: Int) throws -> URL {
  try #require(LocalServerEndpoint.loopbackURL(port: port))
}
func rep(_ code: Int, _ body: String = "", _ loc: String? = nil) -> StubReply {
  StubReply(status: code, body: body, loc: loc)
}
func announces(_ port: Int) -> ProcAct {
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
@MainActor func waitUntil(_ dur: Duration = .seconds(5), _ cond: () -> Bool) async {
  _ = await MainLoop.waitUntil(timeout: dur, cond)
}
final class TempDir: Sendable {
  let url = FileManager.default.temporaryDirectory.appending(path: "ot-\(UUID().uuidString)")
  init() throws {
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
  private let state = Mutex<(exit: LocalProcessExit?, sigs: [LocalProcessSignal])>((nil, []))
  init(pid: Int32, launch: LocalProcessLaunch, termExits: Bool) {
    (self.pid, self.launch, self.termExits) = (pid, launch, termExits)
    (output, cont) = AsyncStream.makeStream(of: LocalProcessOutput.self)
  }
  var signals: [LocalProcessSignal] { state.withLock(\.sigs) }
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
      cur.sigs.append(sig)
      return true
    }
    if alive && (sig == .kill || termExits) { exit(.signaled(sig.rawValue)) }
  }
}
final class FakeRunner: LocalProcessRunning {
  struct State {
    var procs: [FakeProcess] = []
    var acts: [ProcAct] = []
    var ext: [Int32: LocalProcessIdentity] = [:]
    var extSigs: [(Int32, LocalProcessSignal)] = []
    var busy: Set<Int> = []
    var noTerm = false
    var launchErr: LocalServerError?
    var portErr: LocalServerError?
  }
  let state = Mutex(State())
  var procs: [FakeProcess] { state.withLock(\.procs) }
  var launches: [LocalProcessLaunch] { procs.map(\.launch) }
  var extSigs: [(Int32, LocalProcessSignal)] { state.withLock(\.extSigs) }
  func script(_ list: ProcAct...) { state.withLock { $0.acts += list } }
  func addExternal(_ id: LocalProcessIdentity) { state.withLock { $0.ext[id.pid] = id } }
  func launch(_ launch: LocalProcessLaunch) throws(LocalServerError) -> any LocalProcessHandle {
    if let err = state.withLock(\.launchErr) { throw err }
    let (proc, act) = state.withLock { cur -> (FakeProcess, ProcAct?) in
      let proc = FakeProcess(
        pid: Int32(1_001 + cur.procs.count), launch: launch, termExits: !cur.noTerm)
      cur.procs.append(proc)
      return (proc, cur.acts.isEmpty ? nil : cur.acts.removeFirst())
    }
    act?(proc)
    return proc
  }
  func identity(of pid: Int32) -> LocalProcessIdentity? {
    state.withLock { cur in
      cur.ext[pid]
        ?? (cur.procs.contains { $0.pid == pid && !$0.exited }
          ? LocalProcessIdentity(pid: pid, startMicroseconds: Int64(pid) * 1_000) : nil)
    }
  }
  func waitForExit(ofUnrelated pid: Int32) async {
    while state.withLock({ $0.ext[pid] != nil }) {
      guard (try? await Task.sleep(for: .milliseconds(5))) != nil else { return }
    }
  }
  func send(_ sig: LocalProcessSignal, toGroupOf pid: Int32) throws(LocalServerError) {
    state.withLock { cur in
      cur.extSigs.append((pid, sig))
      if sig == .kill || !cur.noTerm { cur.ext[pid] = nil }
    }
  }
  func isLoopbackPortAvailable(_ port: Int) throws(LocalServerError) -> Bool {
    if let err = state.withLock(\.portErr) { throw err }
    return state.withLock { !$0.busy.contains(port) }
  }
}
final class FakeProbe: LocalServerProbing {
  struct State {
    var ans: [URL: [LocalServerProbeResult]] = [:]
    var cnt: [URL: Int] = [:]
    var signIn: CLISignInProbe = .unreachable
    var bearers: [String?] = []
  }
  let state = Mutex(State())
  func answer(_ url: URL, _ list: LocalServerProbeResult...) {
    state.withLock { $0.ans[url] = list }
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
      cur.cnt[baseURL, default: 0] += 1
      guard let list = cur.ans[baseURL], !list.isEmpty else {
        return .notReady("connection refused")
      }
      if list.count > 1 { cur.ans[baseURL] = Array(list.dropFirst()) }
      return list[0]
    }
  }
}
final class FakeClock: LocalServerClock {
  private struct State {
    var elapsed: Duration = .zero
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
@MainActor final class LocalServerHarness {
  let run = FakeRunner()
  let prb = FakeProbe()
  let clk = FakeClock()
  let dir: TempDir
  let mgr: LocalServerManager
  let recs: LocalServerRecordStore
  let deps: LocalServerManager.Dependencies
  var dataDir: URL { dir.url.appending(path: "data") }
  var prefs: LocalServerPreferences { mgr.preferences }
  var srv: LocalServerStatus { mgr.server }
  var host: LocalHostStatus { mgr.host }
  init(
    cap: LocalServerCapability = .available, bins: Set<String> = [fakeCLI],
    configure: (LocalServerPreferences) -> Void = { _ in }
  ) throws {
    dir = try TempDir()
    let prefs = LocalServerPreferences(defaults: try freshDefaults("ai.omnigent.desktop.lsm"))
    prefs.dataDirectory = dir.url.appending(path: "data").path
    configure(prefs)
    recs = LocalServerRecordStore(directory: dir.url.appending(path: "records"))
    let sys = LocalCLIDiscovery.System(
      homeDirectory: dir.url, isExecutableFile: { bins.contains($0) },
      loginShellPath: { "/fake/bin:/usr/bin:/bin" })
    var timing = LocalServerManager.Timing()
    (timing.serverReadiness, timing.hostConnect) = (.seconds(30), .seconds(30))
    deps = .init(
      runner: run, probe: prb, clock: clk, records: recs, cliSystem: sys,
      environment: ["HOME": dir.url.path, "DYLD_INSERT_LIBRARIES": "/x.dylib", "LANG": "C"],
      homeDirectory: dir.url, timing: timing)
    mgr = LocalServerManager(capability: cap, preferences: prefs, dependencies: deps)
  }
  @discardableResult
  func startReady(
    _ port: Int = 6767, man: LocalServerManifest? = nil, trigger: LocalServerStartTrigger? = .user
  ) async throws -> URL {
    let tgt = try loopback(port)
    run.script(announces(port))
    prb.answer(tgt, .ready(man))
    if let trigger { await mgr.startServer(trigger: trigger) }
    return tgt
  }
}
final class LoopbackStub: Sendable {
  let listener: NWListener
  let port: Int
  let url: URL
  init(_ replies: [String: StubReply]) async throws {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let sock = try NWListener(using: params)
    listener = sock
    sock.newConnectionHandler = { conn in
      conn.start(queue: .global())
      conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
        let path =
          data.flatMap { String(bytes: $0, encoding: .utf8) }?
          .split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let rep = replies[path] ?? StubReply(status: 404, body: "", loc: nil)
        let hdr = rep.loc.map { "Location: \($0)\r\n" } ?? ""
        let head = "HTTP/1.1 \(rep.status) OK\r\nContent-Length: \(rep.body.utf8.count)\r\n"
        let raw = Data((head + "Connection: close\r\n\(hdr)\r\n\(rep.body)").utf8)
        conn.send(content: raw, completion: .contentProcessed { _ in conn.cancel() })
      }
    }
    let que = DispatchQueue(label: "ai.omnigent.test.stub")
    let bound = await withCheckedContinuation { (cont: CheckedContinuation<Int, Never>) in
      sock.stateUpdateHandler = { state in
        guard case .ready = state else { return }
        sock.stateUpdateHandler = nil
        cont.resume(returning: Int(sock.port?.rawValue ?? 0))
      }
      sock.start(queue: que)
    }
    (port, url) = (bound, try OmnigentDesktopTests.url("http://127.0.0.1:\(bound)"))
  }
  deinit { listener.cancel() }
}
#if os(macOS)
  @MainActor final class DesktopFixture {
    let local: LocalServerHarness
    let desktop: DesktopController
    var issues: [DesktopIssue] = []
    init(cap: LocalServerCapability = .available) throws {
      local = try LocalServerHarness(cap: cap)
      desktop = DesktopController(
        defaults: try freshDefaults("ai.omnigent.desktop.view-tests"), managedDomains: [],
        localServerCapability: cap, localServerDependencies: local.deps)
      desktop.localServerPreferences.dataDirectory = local.dataDir.path
      desktop.onIssue = { [weak self] in self?.issues.append($0) }
    }
    var mgr: LocalServerManager { desktop.localServer }
  }
  enum DesktopSideEffects {
    struct State {
      var sounds: [String] = []
      var terms: [Bool] = []
      var attn = 0
    }
    private static let lock = OSAllocatedUnfairLock(initialState: State())
    static var state: State { lock.withLock { $0 } }
    private static let installation: Void = {
      SystemSideEffects.install()
      replace(
        NSSound.self, "play",
        with: { snd, _ in
          lock.withLock { $0.sounds.append(MainActor.assumeIsolated { snd.name ?? "" }) }
          return true
        } as @convention(c) (NSSound, Selector) -> Bool)
      replace(
        NSApplication.self, "replyToApplicationShouldTerminate:",
        with: { _, _, ans in lock.withLock { $0.terms.append(ans) } }
          as @convention(c) (NSApplication, Selector, Bool) -> Void)
      replace(
        NSApplication.self, "requestUserAttention:",
        with: { _, _, _ in
          lock.withLock { $0.attn += 1 }
          return 0
        } as @convention(c) (NSApplication, Selector, UInt) -> Int)
    }()
    static func reset() {
      _ = installation
      SystemSideEffects.reset()
      lock.withLock { $0 = State() }
    }
    private static func replace<Impl>(_ owner: AnyClass, _ name: String, with impl: Impl) {
      guard let method = unsafe class_getInstanceMethod(owner, NSSelectorFromString(name)) else {
        preconditionFailure("DesktopSideEffects: \(owner) has no \(name)")
      }
      unsafe method_setImplementation(method, unsafeBitCast(impl, to: IMP.self))
    }
  }
#endif
@Suite struct LocalServerInfraTests {
  private func discover(
    cfg: String? = nil, chk: URL? = nil, bins: Set<String> = [], path: String? = "/bin"
  ) async throws -> LocalCLIResolution {
    let sys = LocalCLIDiscovery.System(
      homeDirectory: URL(filePath: "/u"), isExecutableFile: { bins.contains($0) },
      loginShellPath: { () throws(LocalServerError) in
        guard let path else { throw .commandFailed(command: "zsh", exit: .exited(1), output: "") }
        return path
      })
    return try await LocalCLIDiscovery(
      configuredPath: cfg, developmentCheckout: chk, system: sys
    ).discover()
  }
  private func shell(_ args: [String], env: [String: String] = [:]) -> LocalProcessLaunch {
    .init(
      executable: URL(filePath: "/bin/sh"), arguments: args, environment: env,
      workingDirectory: URL(filePath: "/"))
  }
  @Test @MainActor func cliDiscoveryAndParsing() async throws {
    for (cfg, chk, bins, path, src, warns) in [
      (
        "/opt/omni" as String?, nil as URL?, Set(["/opt/omni"]), nil as String?,
        LocalCLICommand.Source.configured, 1
      ),
      (nil, nil, ["/u/.pyenv/shims/omnigent"], "/u/.pyenv/shims:/bin", .loginShellPath, 0),
      (nil, nil, ["/opt/homebrew/bin/omni"], "/bin", .knownLocation, 0),
      (
        nil, URL(filePath: "/src/o"), ["/src/o/.venv/bin/omnigent"], "/bin", .developmentCheckout, 0
      ),
    ] {
      let res = try await discover(cfg: cfg, chk: chk, bins: bins, path: path)
      #expect(res.command.source == src && res.warnings.count == warns)
    }
    await #expect(throws: LocalServerError.configuredCLIInvalid(path: "/missing")) {
      try await discover(cfg: "/missing", path: nil)
    }
    await #expect(throws: LocalServerError.self) { _ = try await discover(path: "/a") }
    let ann = LocalServerManager.announcedPort(in:)
    let recParse = CanonicalServerRecord.parse
    let prob = URLSessionLocalServerProbe.healthProblem
    let pol = LocalRestartPolicy()
    let man = try LocalServerManifest.decode(
      Data(#"{"manifest_version":2,"server_version":"1.2","auth":{"mode":"none"}}"#.utf8))
    #expect(LoginShell.parse("hi\n\(LoginShell.marker)/a:/b\(LoginShell.marker)\n") == "/a:/b")
    #expect(ann("Starting omnigent server on 127.0.0.1:6767") == 6767)
    #expect(ann("Starting omnigent server on [::1]:7001") == 7001)
    #expect(recParse("123\n6767\n")?.port == 6767 && recParse("123\n0") == nil)
    #expect(man == LocalServerManifest(manifestVersion: 2, serverVersion: "1.2", authMode: "none"))
    #expect(
      prob(Data(#"{"status":"ok"}"#.utf8)) == nil && prob(Data(#"{"status":"up"}"#.utf8)) != nil)
    #expect((1...5).compactMap(pol.delay(forAttempt:)) == [1, 2, 4, 8, 16].map(Duration.seconds))
    #expect(pol.delay(forAttempt: 6) == nil && pol.attempt(after: 3, uptime: .seconds(61)) == 1)
    let log = LocalProcessLog(capacity: 10)
    log.append(.init(.standardOutput, Data("hel".utf8)))
    let stripped = log.append(.init(.standardOutput, Data("lo \u{1B}[32mg\u{1B}[0m\n".utf8)))
    for idx in 0..<25 { log.appendEvent("l \(idx)") }
    let tmp = try TempDir()
    let store = LocalServerRecordStore(directory: tmp.url)
    let rec = LocalServerRecord(
      kind: .server, process: .init(pid: 9, startMicroseconds: 10), port: 6767,
      commandLine: "omnigent server", recordedAt: Date(timeIntervalSince1970: 1_000))
    try store.write(rec)
    let attrs = try FileManager.default.attributesOfItem(atPath: store.fileURL(.server).path)
    #expect(stripped == ["hello g"] && log.lines.count <= 11 && log.droppedLineCount > 0)
    #expect(try store.read(.server) == rec)
    #expect((attrs[.posixPermissions] as? Int) == 0o600)
    try writeText("{", to: store.fileURL(.host))
    #expect(throws: LocalServerError.self) { try store.read(.host) }
  }
  @Test func posixSpawnAndLoopback() async throws {
    let run = PosixSpawnProcessRunner()
    let proc = try run.launch(
      shell(["-c", "echo out; echo err >&2; echo \"$ONLY\"; exit 3"], env: ["ONLY": "this"]))
    var (out, err) = (Data(), Data())
    for await chunk in proc.output {
      if chunk.stream == .standardOutput { out.append(chunk.data) } else { err.append(chunk.data) }
    }
    let code = await proc.waitForExit()
    let slp = try run.launch(shell(["-c", "sleep 30 & wait"]))
    try slp.send(.terminate)
    let termExit = await slp.waitForExit()
    #expect(code == .exited(3) && String(bytes: out, encoding: .utf8) == "out\nthis\n")
    #expect(String(bytes: err, encoding: .utf8) == "err\n" && termExit == .signaled(SIGTERM))
    #expect(throws: LocalServerError.spawnFailed(executable: "/nonexistent/x", errno: ENOENT)) {
      _ = try run.launch(
        .init(executable: URL(filePath: "/nonexistent/x"), arguments: [], environment: [:]))
    }
    let manJSON =
      #"{"manifest_version":2,"server_version":"1.2","server_name":"Lab","auth":{"mode":"none"}}"#
    let stub = try await LoopbackStub([
      "/health": rep(200, #"{"status":"ok"}"#), "/.well-known/omnigent.json": rep(200, manJSON),
      "/v1/me": rep(200), "/moved/v1/me": rep(302, "", "http://127.0.0.1:1/login"),
      "/bad/health": rep(302, "", "http://127.0.0.1:1/health"), "/desktop-open/ok": rep(204),
      "/desktop-open/bad": rep(200), "/desktop-open/redir": rep(302, "", "http://127.0.0.1:1/ok"),
    ])
    let prb = URLSessionLocalServerProbe()
    let expMan = LocalServerManifest(
      manifestVersion: 2, serverVersion: "1.2", serverName: "Lab", authMode: "none")
    #expect(try !run.isLoopbackPortAvailable(stub.port))
    #expect(await prb.probe(stub.url) == .ready(expMan))
    #expect(
      await prb.probe(stub.url.appending(path: "bad")) == .rejected("/health returned HTTP 302"))
    #expect(await prb.signInProbe(stub.url, bearer: "token") == .signedIn)
    #expect(await prb.signInProbe(stub.url.appending(path: "moved"), bearer: nil) == .signInNeeded)
    let ack = LoopbackDeepLinkAcknowledger(timeout: 1)
    for (nonce, ok) in [("ok", true), ("bad", false), ("redir", false)] {
      #expect(try await ack.acknowledge(.init(port: stub.port, nonce: nonce)) == ok)
    }
    stub.listener.cancel()
    try await Task.sleep(for: .milliseconds(20))
    #expect(await prb.signInProbe(stub.url, bearer: nil) == .unreachable)
    await #expect(throws: DeepLinkAcknowledgmentError.self) {
      try await ack.acknowledge(.init(port: stub.port, nonce: "ok"))
    }
  }
  @Test func remoteHostLauncherAndAliases() async throws {
    let tmp = try TempDir()
    let root = tmp.url
    for (rel, txt) in [
      (".ssh/m.ssh", ""), (".ssh/m_a.b.ssh", ""), (".ms/h", "main"),
      (".ms-one/h", "one.example.test"), ("c.toml", "[instance]"),
    ] { try writeText(txt, to: root.appending(path: rel)) }
    let bin = root.appending(path: ".omnigent/provider")
    let shOut =
      "{\"status\":\"running\",\"ssh_host_name\":\"'\"$CN\"'\","
      + "\"instance\":{\"instance_type\":\"med\"}}"
    try writeText("#!/bin/sh\necho '\(shOut)'\n", to: bin)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.path)
    let body =
      #"{"name":"C","executable":"\#(bin.path)","instanceTypes":["s","l"],"startArguments":["start"],"#
      + #""sshArguments":["ssh"],"hostCommand":["omni","host"],"loopbackHostCommand":["loc-h"],"#
      + #""management":{"stopArguments":["stop"],"extendArguments":["ext"],"extensionModes":["ov"],"#
      + #""inventory":{"statusArguments":["status"],"portHistory":{"relativePath":"ports.json","#
      + #""defaultKey":"main","namedPrefix":"m_"}}},"instanceNaming":{"environmentVariable":"CN","#
      + #""directoryPrefix":".ms","hostnameFile":"h","instanceMarkerFile":"r"}}"#
    try writeText(body, to: root.appending(path: ".omnigent/host-launcher.json"))
    let lch = try #require(try RemoteHostLauncher.load(home: root))
    let srv = try url("https://example.test/team?o=1&name=it's")
    #expect(throws: (any Error).self) { try lch.terminalScript(instanceType: "bad", server: srv) }
    let rem = try lch.terminalScript(instanceType: "l", server: srv)
    let loc = try lch.terminalScript(instanceType: "l", server: try url("http://127.0.0.1:6767"))
    let alias = RemoteHostLauncher.AliasDiscovery(
      configPath: "c.toml", sshDirectory: ".ssh", prefix: "m")
    let conf = try await alias.configuredAliases(home: root) { _ in
      ["m", "m_a.b", "ms_x", "m_bad/p"]
    }
    let found = try await alias.sshAliases(home: root)
    let known = try #require(try lch.instanceNaming?.knownInstances(home: root))
    let restart = try lch.terminalScript(
      instanceType: "s", server: try url("https://one.example.test"), instanceName: "one",
      restarting: true)
    let connect = try lch.terminalScript(
      instanceType: nil, server: try url("http://localhost:6767"), connectOnly: true)
    let extend = try lch.extendScript(instanceName: "", mode: "ov")
    let rep = try await lch.status(instanceName: "b")
    let dirFwd = try lch.forwardScript(instanceName: "n", local: 1, remote: 65_535, reverse: false)
    let revFwd = try lch.forwardScript(instanceName: "", local: 8080, remote: 80, reverse: true)
    #expect(rem.contains("--no-open") && rem.contains("--background"))
    #expect(loc.contains("127.0.0.1:6767:127.0.0.1:6767") && loc.contains("-O"))
    #expect(loc.contains("forward") && conf == ["m.ssh", "m_a.b.ssh"])
    #expect(Set(found.keys) == Set(conf) && Set(known.map(\.name)) == ["", "one"])
    #expect(connect.contains("loc-h") && restart.contains("export CN='one'"))
    #expect(restart.contains("'stop'") && restart.contains("&&"))
    #expect(extend.contains("unset CN") && extend.contains("'ext' 'ov'") && rep.status == "running")
    #expect(rep.sshHostName == "b" && rep.instance?.instanceType == "med")
    #expect(dirFwd.contains("'-L' '127.0.0.1:1:127.0.0.1:65535'"))
    #expect(revFwd.contains("'-R' '127.0.0.1:80:127.0.0.1:8080'"))
    #expect(throws: (any Error).self) { try lch.extendScript(instanceName: "a/b", mode: "ov") }
    #expect(throws: (any Error).self) {
      try lch.forwardScript(instanceName: "", local: 0, remote: 80, reverse: true)
    }
    let hist = try #require(lch.management?.inventory?.portHistory)
    try writeText(
      #"{"instances":{"main":{"80":{"local_port":8080}},"m_n":{"22":{"local_port":2222}}}}"#,
      to: root.appending(path: "ports.json"))
    #expect(try await hist.mappings(for: "n", home: root).map(\.local) == [2222])
  }
  @Test @MainActor func sandboxAndSSHTrust() async throws {
    let run = FakeRunner()
    let (host, envID) = ("omnigent-example-123", UUID().uuidString.lowercased())
    let rtm = SandboxRuntime(executable: URL(filePath: "/usr/local/bin/example"), runner: run)
    func status(_ state: String, id: String? = nil) -> ProcAct {
      let json =
        #"{"example":{"name":"\#(host)","state":"\#(state)","execution_profile":"x86","#
        + #""flavor":"std","environment_id":"\#(id ?? envID)"}}"#
      return {
        $0.print(json)
        $0.exit(.exited(0))
      }
    }
    run.script(status("ACTIVE"), status("ACTIVE"), { $0.exit(.exited(0)) })
    let act = try await rtm.status(of: host)
    try await rtm.apply(act)
    #expect(act.action == .keepAwake)
    #expect(run.launches.last?.arguments == ["extend", host, "--for", "24h", "--quiet"])
    run.script(status("STOPPED"), status("STOPPED", id: UUID().uuidString))
    let stale = try await rtm.status(of: host)
    await #expect(throws: SandboxRuntime.Failure.changed) { try await rtm.apply(stale) }
  }
  @Test @MainActor func sshConnectionsAndTrust() throws {
    let (hostID, srv) = (String(repeating: "a", count: 32), try url("https://example.org/service"))
    for bad in ["-Fconfig", "user@machine arg", "user@machine;echo", "user@@machine"] {
      #expect(throws: SSHHostConnection.Failure.self) {
        try SSHHostConnection(destination: bad, server: srv, installer: nil)
      }
    }
    let conn = try SSHHostConnection(destination: "editor@lab", server: srv, installer: nil)
    let cbURL = try url(
      "https://example.org/oidc/v1/authorize?redirect_uri=http%3A%2F%2Flocalhost%3A8021%2Fcallback")
    #expect(try conn.terminalCommand().contains("editor@lab"))
    #expect(try SSHHostConnection.callbackPort(for: cbURL, server: srv) == 8021)
    #expect(throws: SSHHostConnection.Failure.self) {
      try SSHHostConnection.callbackPort(for: try url("https://other.example/sign-in"), server: srv)
    }
    let base = srv.absoluteString
    func daemonJSON(_ status: String) -> Data {
      let json =
        #"{"daemons":[{"mode":"server","process":"online","host_status":"\#(status)","#
        + #""host_id":"\#(hostID)","target":"\#(base)","server_url":"\#(base)"}]}"#
      return Data(json.utf8)
    }
    let (defs, loc) = (try freshDefaults("trusted-ssh"), try url("http://localhost:6000/test"))
    let store = TrustedSSHHosts(defaults: defs)
    store.record(server: srv, hostID: hostID, destination: "lab")
    let row = try #require(store.records(for: srv).first)
    let before = store.permits(loc, for: row)
    store.setTrusted(true, for: row)
    let restored = TrustedSSHHosts(defaults: defs)
    let trustedLoc = restored.permits(loc, for: row) && !restored.permits(srv, for: row)
    restored.setTrusted(false, for: row)
    #expect(SSHHostConnection.confirmedHost(in: daemonJSON("online"), server: srv) == hostID)
    #expect(SSHHostConnection.confirmedHost(in: daemonJSON("offline"), server: srv) == nil)
    #expect(!before && trustedLoc && !restored.permits(loc, for: row))
  }
}
@Suite @MainActor struct LocalServerManagerTests {
  private let manifest = LocalServerManifest(manifestVersion: 1, serverVersion: "0.9.0")
  private let problem = LocalServerError.spawnSetupFailed("no permission")
  private let connected: ProcAct = { $0.print("\u{2713} Connected as 'mac'.") }
  private func seed(
    _ har: LocalServerHarness, pid: Int32, port: Int, recStart: Int64 = 1, liveStart: Int64? = nil
  ) throws {
    har.run.addExternal(.init(pid: pid, startMicroseconds: liveStart ?? recStart))
    try har.recs.write(
      .init(
        kind: .server, process: .init(pid: pid, startMicroseconds: recStart), port: port,
        commandLine: "omnigent"))
    har.prb.answer(try loopback(port), .ready(manifest))
  }
  @Test func readinessPortsAndStartupFailures() async throws {
    #expect(LocalServerManager.serverFeatures("canvas") == "canvas,harness_install")
    let (ready, srv) = (try LocalServerHarness(), try loopback(6767))
    ready.run.script(announces(6767))
    ready.prb.answer(srv, .notReady("refused"), .notReady("HTTP 503"), .ready(manifest))
    var trig: LocalServerStartTrigger?
    ready.mgr.onServerReady = { trig = $1 }
    await ready.mgr.startServer()
    let end = try #require(ready.srv.endpoint)
    let launch = try #require(ready.run.launches.first)
    let rec = try #require(try ready.recs.read(.server))
    let env = launch.environment
    #expect(end.url == srv && end.manifest == manifest && trig == .user && rec.port == 6767)
    #expect(ready.prb.state.withLock { $0.cnt[srv] } == 3 && ready.srv.ownership == .owned)
    #expect(rec.process.pid == ready.run.procs.first?.pid)
    #expect(launch.arguments == ["server", "--host", "127.0.0.1", "--no-open"])
    #expect(env["OMNIGENT_DATA_DIR"] == ready.dataDir.path && env["DYLD_INSERT_LIBRARIES"] == nil)
    #expect(env["OMNIGENT_FEATURES"] == "harness_install")
    let busy = try LocalServerHarness { $0.port = 7100 }
    busy.run.state.withLock { _ = $0.busy.insert(7100) }
    await busy.mgr.startServer(trigger: .launch)
    #expect(busy.srv == .failed(.portUnavailable(port: 7100)) && busy.run.launches.isEmpty)
    #expect(try busy.mgr.isListening(at: loopback(7100)))
    #expect(try !busy.mgr.isListening(at: loopback(7101)))
    func fail(
      _ exp: LocalServerStatus, cap: LocalServerCapability = .available,
      _ setup: (LocalServerHarness) -> Void = { _ in }
    ) async throws {
      let har = try LocalServerHarness(cap: cap)
      setup(har)
      await har.mgr.startServer(trigger: .launch)
      #expect(har.srv == exp)
    }
    try await fail(.unavailable(.appSandbox), cap: .unavailable(.appSandbox))
    try await fail(.failed(.configuredCLIInvalid(path: "/nope"))) { $0.prefs.cliPath = "/nope" }
    try await fail(.failed(.spawnSetupFailed("port 70000 is out of range"))) {
      $0.prefs.port = 70_000
    }
    try await fail(.failed(problem)) {
      $0.prefs.port = 7301
      $0.run.state.withLock { $0.portErr = problem }
    }
    let rejMsg = "/health returned HTTP 404"
    let rej = try LocalServerHarness()
    rej.run.script(announces(6767))
    rej.prb.answer(srv, .rejected(rejMsg))
    await rej.mgr.startServer(trigger: .launch)
    #expect(
      rej.srv == .failed(.notAnOmnigentServer(url: srv, detail: rejMsg))
        && rej.run.procs.first?.signals == [.interrupt])
    let early = try LocalServerHarness()
    early.run.script(
      {
        $0.print("Traceback: boom", stream: .standardError)
        $0.exit(.exited(1))
      }, announces(6767))
    await early.mgr.startServer()
    let exitOK =
      if case .failed(.exitedBeforeReady(.exited(1), let lines)) = early.srv {
        lines.contains("Traceback: boom")
      } else { false }
    let earlyRec = try early.recs.read(.server)
    await early.mgr.startServer()
    let timed = LocalServerError.readinessTimedOut(seconds: 30, lastProblem: "connection refused")
    #expect(exitOK && earlyRec == nil && early.srv == .failed(timed))
    #expect(early.run.procs.last?.signals == [.interrupt])
  }
  @Test func restartAdoptionEscalationAndRecovery() async throws {
    let cap = try LocalServerHarness()
    let crash: ProcAct = { $0.exit(.exited(3)) }
    cap.run.script(announces(6767), announces(6767), crash, crash, crash, crash)
    cap.prb.answer(try loopback(6767), .ready(manifest))
    var triggers: [LocalServerStartTrigger] = []
    cap.mgr.onServerReady = { triggers.append($1) }
    await cap.mgr.startServer()
    cap.run.procs.first?.exit(.signaled(9))
    await waitUntil { cap.run.launches.count == 2 && cap.srv.endpoint != nil }
    cap.run.procs.last?.exit(.signaled(6))
    await waitUntil { cap.mgr.serverRestart != nil }
    await cap.mgr.waitForScheduledRestarts()
    let sleeps = cap.clk.recordedSleeps.filter { $0 >= .seconds(1) }
    #expect(triggers == [.user, .restart(attempt: 1)])
    #expect(sleeps == [1, 2, 4, 8, 16].map(Duration.seconds))
    #expect(cap.srv == .failed(.restartLimitReached(attempts: 5, lastExit: .exited(3))))
    let noR = try LocalServerHarness { ($0.restartOnCrash, $0.startOnLaunch) = (false, true) }
    try await noR.startReady(6767, man: manifest, trigger: nil)
    await noR.mgr.launch()
    noR.run.procs.last?.exit(.exited(1))
    await waitUntil { noR.srv.endpoint == nil }
    #expect(noR.srv == .crashed(.exited(1), restartAt: nil))
    let adp = try LocalServerHarness()
    adp.run.addExternal(.init(pid: 4_242, startMicroseconds: 1))
    try writeText("4242\n7777\n", to: CanonicalServerRecord.fileURL(dataDirectory: adp.dataDir))
    adp.prb.answer(try loopback(7_777), .ready(manifest))
    await adp.mgr.startServer()
    await adp.mgr.stopOwnedProcesses()
    let adpOK = adp.srv.ownership == .adopted && !adp.mgr.hasProcessesToStopOnQuit
    adp.run.script { $0.exit(.exited(0)) }
    await adp.mgr.stopServer()
    #expect(adpOK && adp.run.extSigs.isEmpty && adp.srv == .stopped)
    #expect(adp.run.launches.last?.arguments == ["server", "stop"])
    let (kill, rec, stale) = try (LocalServerHarness(), LocalServerHarness(), LocalServerHarness())
    kill.run.state.withLock { $0.noTerm = true }
    try await kill.startReady(6767, man: manifest)
    await kill.mgr.stopServer()
    try seed(rec, pid: 5_151, port: 8_888, recStart: 99)
    await rec.mgr.launch()
    await rec.mgr.stopOwnedProcesses()
    try seed(stale, pid: 6_161, port: 8_889, recStart: 1, liveStart: 2)
    await stale.mgr.launch()
    #expect(kill.run.procs.first?.signals == [.interrupt, .kill] && kill.srv == .stopped)
    #expect(try kill.recs.read(.server) == nil)
    #expect(rec.srv.ownership == .recovered && rec.run.extSigs.map(\.0) == [5_151])
    #expect(try stale.recs.read(.server) == nil)
    #expect(stale.srv == .stopped && stale.run.extSigs.isEmpty)
  }
  @Test func commandsAndInstall() async throws {
    let back = try LocalServerHarness()
    try await back.startReady(6767)
    back.clk.holdLaterSleeps()
    back.run.procs.first?.exit(.signaled(9))
    await waitUntil { back.clk.recordedSleeps.contains(.seconds(1)) }
    await back.mgr.stopServer()
    await back.mgr.waitForScheduledRestarts()
    #expect(back.srv == .stopped && back.run.launches.count == 1)
    let (clk, qRun, tRun) = (FakeClock(), FakeRunner(), FakeRunner())
    clk.holdLaterSleeps()
    let cmd = LocalProcessLaunch(
      executable: URL(filePath: "/bin/sh"), arguments: [], environment: [:])
    let query = Task {
      try await LocalCommand.run(
        cmd, runner: qRun, clock: clk, timeout: .seconds(35), cancelOnDismiss: true)
    }
    await waitUntil { !qRun.procs.isEmpty }
    query.cancel()
    let qOut = try await query.value
    await #expect(throws: LocalServerError.self) {
      _ = try await LocalCommand.run(cmd, runner: tRun, clock: FakeClock(), timeout: .seconds(1))
    }
    #expect(qOut.exit == .signaled(9) && qRun.procs.first?.signals == [.kill])
    #expect(tRun.procs.first?.signals == [.kill])
    let uvCmd = "curl -fsSL \(LocalServerManager.installScriptURL) | sh -s -- --non-interactive"
    let cases: [(Set<String>, String)] = [
      ([fakeCLI, "/fake/bin/uv"], uvCmd), ([fakeCLI], LocalServerManager.uvInstallCommand),
    ]
    for (bins, expArg) in cases {
      let har = try LocalServerHarness(bins: bins)
      har.run.script { $0.exit(.exited(0)) }
      await har.mgr.installCLI()
      #expect(har.run.launches.first?.arguments == ["-c", expArg] && har.mgr.cliInstall == .idle)
    }
  }
  @Test func hostModeLifecycleAndRecovery() async throws {
    let loc = try loopback(6767)
    let remote = try url("https://omnigent.example.com")
    let tunnel = try loopback(7000)
    let own = try LocalServerHarness()
    try await own.startReady(6767, man: manifest)
    var asked: [URL] = []
    own.mgr.confirmHostMode = {
      asked.append($0)
      return false
    }
    own.run.script(connected)
    await own.mgr.resumeHost(serverURL: loc)
    let ownOK = own.host == .connected(serverURL: loc, .owned) && asked.isEmpty
    await own.mgr.stopHost()
    await own.mgr.resumeHost(serverURL: loc)
    await own.mgr.startHost(serverURL: remote)
    await own.mgr.stopOwnedProcesses()
    #expect(ownOK && own.prefs.localHostingStopped && own.host == .stopped && asked == [remote])
    let adp = try LocalServerHarness()
    adp.mgr.confirmHostMode = { _ in true }
    adp.run.script {
      $0.print("Error: A host daemon is already running for this server (pid 77).")
      $0.exit(.exited(1))
    }
    await adp.mgr.startHost(serverURL: loc)
    let adpOK = adp.host == .connected(serverURL: loc, .adopted)
    adp.run.script { $0.exit(.exited(0)) }
    await adp.mgr.stopHost()
    #expect(adpOK && !adp.mgr.hasProcessesToStopOnQuit)
    #expect(adp.run.launches.last?.arguments == ["host", "stop", "--server", loc.absoluteString])
    let auth = try LocalServerHarness()
    auth.mgr.confirmHostMode = { _ in true }
    auth.prb.state.withLock { $0.signIn = .signInNeeded }
    auth.run.state.withLock { $0.launchErr = problem }
    await auth.mgr.startHost(serverURL: remote)
    let needsAuth = if case .failed(.hostAuthenticationRequired) = auth.host { true } else { false }
    auth.run.state.withLock { $0.launchErr = nil }
    try writeText(
      #"{"https://omnigent.example.com":{"token":"tok","expires_at":1}}"#,
      to: auth.dir.url.appending(path: ".omnigent/auth_tokens.json"))
    auth.run.script({ $0.exit(.exited(0)) }, connected)
    let rSlash = try url("https://omnigent.example.com/")
    await auth.mgr.startHost(serverURL: rSlash)
    await auth.mgr.stopOwnedProcesses()
    #expect(needsAuth && auth.run.launches.map(\.arguments.first) == ["login", "host"])
    #expect(auth.prb.state.withLock(\.bearers) == [nil, nil])
    #expect(auth.host == .connected(serverURL: rSlash, .owned))
    let rec = try LocalServerHarness()
    var recAsked = 0
    rec.mgr.confirmHostMode = { _ in
      recAsked += 1
      return true
    }
    rec.run.script(connected, connected)
    await rec.mgr.startHost(serverURL: tunnel)
    recAsked = 0
    rec.run.procs.last?.exit(.exited(9))
    await waitUntil(.seconds(2)) {
      rec.run.launches.count == 2 && rec.host == .connected(serverURL: tunnel, .owned)
    }
    #expect(recAsked == 0 && rec.host == .connected(serverURL: tunnel, .owned))
    let left = try LocalServerHarness()
    await left.mgr.startHost()
    let id = LocalProcessIdentity(pid: 7_171, startMicroseconds: 5)
    left.run.addExternal(id)
    try left.recs.write(
      .init(kind: .host, process: id, serverURL: tunnel, commandLine: "omnigent host"))
    await left.mgr.launch()
    #expect(left.host == .failed(.noServerForHost) && left.run.extSigs.map(\.0) == [7_171])
    #expect(try left.recs.read(.host) == nil)
  }
}
