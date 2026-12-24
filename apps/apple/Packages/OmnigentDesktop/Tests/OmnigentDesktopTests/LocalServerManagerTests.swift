import Foundation
import Synchronization
import Testing

@testable import OmnigentDesktop

@Suite @MainActor struct LocalServerManagerTests {
  private let manifest = LocalServerManifest(manifestVersion: 1, serverVersion: "0.9.0")
  private let problem = LocalServerError.spawnSetupFailed("no permission")
  private let connected: FakeRunner.Behavior = { $0.print("\u{2713} Connected as 'mac'.") }
  private func seed(
    _ har: LocalServerHarness, pid: Int32, port: Int, recStart: Int64 = 1, liveStart: Int64? = nil
  ) throws {
    har.runner.addExternal(.init(pid: pid, startMicroseconds: liveStart ?? recStart))
    try har.records.write(
      .init(
        kind: .server, process: .init(pid: pid, startMicroseconds: recStart), port: port,
        commandLine: "omnigent"))
    har.probe.answer(try loopback(port), .ready(manifest))
  }

  @Test func readinessPortsAndStartupFailures() async throws {
    #expect(LocalServerManager.serverFeatures("canvas") == "canvas,harness_install")
    let ready = try LocalServerHarness()
    let srv = try loopback(6767)
    ready.runner.script(announces(6767))
    ready.probe.answer(srv, .notReady("refused"), .notReady("HTTP 503"), .ready(manifest))
    var trig: LocalServerStartTrigger?
    ready.manager.onServerReady = { trig = $1 }
    await ready.manager.startServer()
    let end = try #require(ready.manager.server.endpoint)
    let launch = try #require(ready.runner.launches.first)
    let rec = try #require(try ready.records.read(.server))
    #expect(end.url == srv && end.manifest == manifest && trig == .user && rec.port == 6767)
    #expect(ready.probe.state.withLock { $0.counts[srv] } == 3)
    #expect(ready.manager.server.ownership == .owned)
    #expect(rec.process.pid == ready.runner.processes.first?.pid)
    #expect(launch.arguments == ["server", "--host", "127.0.0.1", "--no-open"])
    #expect(launch.environment["OMNIGENT_DATA_DIR"] == ready.dataDirectory.path)
    #expect(launch.environment["OMNIGENT_FEATURES"] == "harness_install")
    #expect(launch.environment["DYLD_INSERT_LIBRARIES"] == nil)
    func checkFail(
      _ exp: LocalServerStatus, cap: LocalServerCapability = .available,
      ints: Bool = false, _ setup: (LocalServerHarness) -> Void = { _ in }
    ) async throws -> LocalServerHarness {
      let har = try LocalServerHarness(capability: cap)
      setup(har)
      await har.manager.startServer(trigger: .launch)
      #expect(har.manager.server == exp)
      if ints { #expect(har.runner.processes.first?.signals == [.interrupt]) }
      return har
    }
    let busy = try await checkFail(.failed(.portUnavailable(port: 7100))) {
      $0.preferences.port = 7100
      $0.runner.state.withLock { _ = $0.busyPorts.insert(7100) }
    }
    let busyOn = try busy.manager.isListening(at: loopback(7100))
    let freeOn = try busy.manager.isListening(at: loopback(7101))
    #expect(busy.runner.launches.isEmpty && busyOn && !freeOn)
    _ = try await checkFail(.unavailable(.appSandbox), cap: .unavailable(.appSandbox))
    _ = try await checkFail(.failed(.configuredCLIInvalid(path: "/nope"))) {
      $0.preferences.cliPath = "/nope"
    }
    _ = try await checkFail(.failed(.spawnSetupFailed("port 70000 is out of range"))) {
      $0.preferences.port = 70_000
    }
    _ = try await checkFail(.failed(problem)) {
      $0.preferences.port = 7301
      $0.runner.state.withLock { $0.portCheckFailure = problem }
    }
    let rej = LocalServerError.notAnOmnigentServer(url: srv, detail: "/health returned HTTP 404")
    _ = try await checkFail(.failed(rej), ints: true) {
      $0.runner.script(announces(6767))
      $0.probe.answer(srv, .rejected("/health returned HTTP 404"))
    }
    let early = try LocalServerHarness()
    early.runner.script(
      {
        $0.print("Traceback: boom", stream: .standardError)
        $0.exit(.exited(1))
      }, announces(6767))
    await early.manager.startServer()
    let exitOK =
      if case .failed(.exitedBeforeReady(.exited(1), let lines)) = early.manager.server {
        lines.contains("Traceback: boom")
      } else { false }
    let earlyRec = try early.records.read(.server)
    await early.manager.startServer()
    let timed = LocalServerError.readinessTimedOut(seconds: 30, lastProblem: "connection refused")
    #expect(exitOK && earlyRec == nil && early.manager.server == .failed(timed))
    #expect(early.runner.processes.last?.signals == [.interrupt])
  }

  @Test func restartAdoptionEscalationAndRecovery() async throws {
    let cap = try LocalServerHarness()
    let crash: FakeRunner.Behavior = { $0.exit(.exited(3)) }
    cap.runner.script(announces(6767), announces(6767), crash, crash, crash, crash)
    cap.probe.answer(try loopback(6767), .ready(manifest))
    var triggers: [LocalServerStartTrigger] = []
    cap.manager.onServerReady = { triggers.append($1) }
    await cap.manager.startServer()
    cap.runner.processes.first?.exit(.signaled(9))
    await waitUntil(within: .seconds(5)) {
      cap.runner.launches.count == 2 && cap.manager.server.endpoint != nil
    }
    cap.runner.processes.last?.exit(.signaled(6))
    await waitUntil(within: .seconds(5)) { cap.manager.serverRestart != nil }
    await cap.manager.waitForScheduledRestarts()
    let sleeps = cap.clock.recordedSleeps.filter { $0 >= .seconds(1) }
    #expect(triggers == [.user, .restart(attempt: 1)])
    #expect(cap.manager.server == .failed(.restartLimitReached(attempts: 5, lastExit: .exited(3))))
    #expect(sleeps == [1, 2, 4, 8, 16].map(Duration.seconds))
    let noR = try LocalServerHarness {
      $0.restartOnCrash = false
      $0.startOnLaunch = true
    }
    noR.runner.script(announces(6767))
    noR.probe.answer(try loopback(6767), .ready(manifest))
    await noR.manager.launch()
    noR.runner.processes.last?.exit(.exited(1))
    await waitUntil(within: .seconds(5)) { noR.manager.server.endpoint == nil }
    #expect(noR.manager.server == .crashed(.exited(1), restartAt: nil))
    let adp = try LocalServerHarness()
    adp.runner.addExternal(.init(pid: 4_242, startMicroseconds: 1))
    try writeText(
      "4242\n7777\n", to: CanonicalServerRecord.fileURL(dataDirectory: adp.dataDirectory))
    adp.probe.answer(try loopback(7_777), .ready(manifest))
    await adp.manager.startServer()
    await adp.manager.stopOwnedProcesses()
    let adpOK = adp.manager.server.ownership == .adopted && !adp.manager.hasProcessesToStopOnQuit
    adp.runner.script { $0.exit(.exited(0)) }
    await adp.manager.stopServer()
    #expect(adpOK && adp.runner.externalSignals.isEmpty && adp.manager.server == .stopped)
    #expect(adp.runner.launches.last?.arguments == ["server", "stop"])
    let (kill, rec, stale) = try (LocalServerHarness(), LocalServerHarness(), LocalServerHarness())
    kill.runner.state.withLock { $0.ignoresTerminate = true }
    _ = try await kill.startReady(port: 6767, manifest: manifest)
    await kill.manager.stopServer()
    let killRec = try kill.records.read(.server)
    try seed(rec, pid: 5_151, port: 8_888, recStart: 99)
    await rec.manager.launch()
    await rec.manager.stopOwnedProcesses()
    try seed(stale, pid: 6_161, port: 8_889, recStart: 1, liveStart: 2)
    await stale.manager.launch()
    let staleRec = try stale.records.read(.server)
    #expect(kill.runner.processes.first?.signals == [.interrupt, .kill] && killRec == nil)
    #expect(kill.manager.server == .stopped && rec.manager.server.ownership == .recovered)
    #expect(rec.runner.externalSignals.map(\.0) == [5_151] && staleRec == nil)
    #expect(stale.manager.server == .stopped && stale.runner.externalSignals.isEmpty)
  }

  @Test func commandsAndInstall() async throws {
    let back = try LocalServerHarness()
    _ = try await back.startReady(port: 6767)
    back.clock.holdLaterSleeps()
    back.runner.processes.first?.exit(.signaled(9))
    await waitUntil(within: .seconds(5)) { back.clock.recordedSleeps.contains(.seconds(1)) }
    await back.manager.stopServer()
    await back.manager.waitForScheduledRestarts()
    #expect(back.manager.server == .stopped && back.runner.launches.count == 1)
    let (clk, qRun, tRun) = (FakeClock(), FakeRunner(), FakeRunner())
    clk.holdLaterSleeps()
    let cmd = LocalProcessLaunch(
      executable: URL(filePath: "/bin/sh"), arguments: [], environment: [:])
    let query = Task {
      try await LocalCommand.run(
        cmd, runner: qRun, clock: clk, timeout: .seconds(35), cancelOnDismiss: true)
    }
    await waitUntil(within: .seconds(5)) { !qRun.processes.isEmpty }
    query.cancel()
    let qOut = try await query.value
    await #expect(throws: LocalServerError.self) {
      _ = try await LocalCommand.run(cmd, runner: tRun, clock: FakeClock(), timeout: .seconds(1))
    }
    #expect(qOut.exit == .signaled(9) && qRun.processes.first?.signals == [.kill])
    #expect(tRun.processes.first?.signals == [.kill])
    let uvCmd = "curl -fsSL \(LocalServerManager.installScriptURL) | sh -s -- --non-interactive"
    let installCases: [(Set<String>, String)] = [
      ([fakeCLI, "/fake/bin/uv"], uvCmd),
      ([fakeCLI], LocalServerManager.uvInstallCommand),
    ]
    for (bins, expArg) in installCases {
      let har = try LocalServerHarness(executables: bins)
      har.runner.script { $0.exit(.exited(0)) }
      await har.manager.installCLI()
      #expect(har.runner.launches.first?.arguments == ["-c", expArg])
      #expect(har.manager.cliInstall == .idle)
    }
  }

  @Test func hostModeLifecycleAndRecovery() async throws {
    let (loc, remote, tunnel) = try (
      loopback(6767), url("https://omnigent.example.com"), loopback(7000)
    )
    let own = try LocalServerHarness()
    _ = try await own.startReady(port: 6767, manifest: manifest)
    var asked: [URL] = []
    own.manager.confirmHostMode = {
      asked.append($0)
      return false
    }
    own.runner.script(connected)
    await own.manager.resumeHost(serverURL: loc)
    let ownOK = own.manager.host == .connected(serverURL: loc, .owned) && asked.isEmpty
    await own.manager.stopHost()
    await own.manager.resumeHost(serverURL: loc)
    await own.manager.startHost(serverURL: remote)
    #expect(ownOK && own.manager.preferences.localHostingStopped && own.manager.host == .stopped)
    #expect(asked == [remote])
    await own.manager.stopOwnedProcesses()
    let adp = try LocalServerHarness()
    adp.manager.confirmHostMode = { _ in true }
    adp.runner.script {
      $0.print("Error: A host daemon is already running for this server (pid 77).")
      $0.exit(.exited(1))
    }
    await adp.manager.startHost(serverURL: loc)
    let adpOK = adp.manager.host == .connected(serverURL: loc, .adopted)
    adp.runner.script { $0.exit(.exited(0)) }
    await adp.manager.stopHost()
    #expect(adpOK && !adp.manager.hasProcessesToStopOnQuit)
    #expect(
      adp.runner.launches.last?.arguments == ["host", "stop", "--server", loc.absoluteString])
    let auth = try LocalServerHarness()
    auth.manager.confirmHostMode = { _ in true }
    auth.probe.state.withLock { $0.signIn = .signInNeeded }
    auth.runner.state.withLock { $0.launchFailure = problem }
    await auth.manager.startHost(serverURL: remote)
    let needsAuth =
      if case .failed(.hostAuthenticationRequired) = auth.manager.host { true } else { false }
    auth.runner.state.withLock { $0.launchFailure = nil }
    try writeText(
      #"{"https://omnigent.example.com":{"token":"tok","expires_at":1}}"#,
      to: auth.dir.url.appending(path: ".omnigent/auth_tokens.json"))
    auth.runner.script({ $0.exit(.exited(0)) }, connected)
    let rSlash = try url("https://omnigent.example.com/")
    await auth.manager.startHost(serverURL: rSlash)
    #expect(needsAuth && auth.runner.launches.map(\.arguments.first) == ["login", "host"])
    #expect(auth.probe.state.withLock(\.bearers) == [nil, nil])
    #expect(auth.manager.host == .connected(serverURL: rSlash, .owned))
    await auth.manager.stopOwnedProcesses()
    let rec = try LocalServerHarness()
    var recAsked = 0
    rec.manager.confirmHostMode = { _ in
      recAsked += 1
      return true
    }
    rec.runner.script(connected, connected)
    await rec.manager.startHost(serverURL: tunnel)
    recAsked = 0
    rec.runner.processes.last?.exit(.exited(9))
    await waitUntil(within: .seconds(2)) {
      rec.runner.launches.count == 2 && rec.manager.host == .connected(serverURL: tunnel, .owned)
    }
    #expect(recAsked == 0 && rec.manager.host == .connected(serverURL: tunnel, .owned))
    let left = try LocalServerHarness()
    await left.manager.startHost()
    let id = LocalProcessIdentity(pid: 7_171, startMicroseconds: 5)
    left.runner.addExternal(id)
    try left.records.write(
      .init(kind: .host, process: id, serverURL: tunnel, commandLine: "omnigent host"))
    await left.manager.launch()
    let leftRec = try left.records.read(.host)
    #expect(left.manager.host == .failed(.noServerForHost) && leftRec == nil)
    #expect(left.runner.externalSignals.map(\.0) == [7_171])
  }
}
