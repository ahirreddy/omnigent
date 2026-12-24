import AppKit
import Foundation
import OmnigentViewTesting
import Testing

@testable import OmnigentDesktop

@Suite("Local server manager")
@MainActor
struct LocalServerManagerTests {
  private let manifest = LocalServerManifest(manifestVersion: 1, serverVersion: "0.9.0")

  @Test("starts server, merges features, waits for /health and manifest, and records PID")
  func readiness() async throws {
    #expect(LocalServerManager.serverFeatures(nil) == "harness_install")
    #expect(LocalServerManager.serverFeatures("canvas") == "canvas,harness_install")

    let harness = try LocalServerHarness()
    defer { harness.cleanUp() }
    let url = try loopback(6767)
    harness.runner.script(announces(6767))
    harness.probe.answer(url, .notReady("refused"), .notReady("HTTP 503"), .ready(manifest))
    var offered: [(LocalServerEndpoint, LocalServerStartTrigger)] = []
    harness.manager.onServerReady = { offered.append(($0, $1)) }

    await harness.manager.startServer()

    let endpoint = try #require(harness.manager.server.endpoint)
    #expect(endpoint.url == url && endpoint.manifest == manifest && harness.probe.count(url) == 3)
    #expect(harness.manager.server.ownership == .owned && offered.first?.1 == .user)

    let launch = try #require(harness.runner.launches.first)
    #expect(launch.arguments == ["server", "--host", "127.0.0.1", "--no-open"])
    #expect(launch.environment["OMNIGENT_DATA_DIR"] == harness.dataDirectory.path)
    #expect(launch.environment["OMNIGENT_FEATURES"] == "harness_install")
    #expect(launch.environment["DYLD_INSERT_LIBRARIES"] == nil)

    let record = try #require(try harness.records.read(.server))
    #expect(record.port == 6767 && record.process.pid == harness.runner.processes.first?.pid)
  }

  @Test("enforces fixed ports, availability, startup failures, sandbox capability, and missing CLI")
  func portsCapabilityAndFailures() async throws {
    let busy = try LocalServerHarness { $0.port = 7100 }
    defer { busy.cleanUp() }
    busy.runner.setBusy(7100)
    await busy.manager.startServer()
    #expect(busy.manager.server == .failed(.portUnavailable(port: 7100)) && busy.runner.launches.isEmpty)
    #expect(try busy.manager.isListening(at: loopback(7100)) && !busy.manager.isListening(at: loopback(7101)))

    let free = try LocalServerHarness { $0.port = 7101 }
    defer { free.cleanUp() }
    free.probe.answer(try loopback(7101), .ready(nil))
    free.runner.script({ _ in })
    await free.manager.startServer(trigger: .window)
    #expect(free.manager.server.endpoint?.port == 7101)
    #expect(free.runner.launches.first?.arguments.suffix(2) == ["--port", "7101"])

    let sandbox = try LocalServerHarness(capability: .unavailable(.appSandbox))
    defer { sandbox.cleanUp() }
    await sandbox.manager.startServer()
    #expect(sandbox.manager.server == .unavailable(.appSandbox) && sandbox.runner.launches.isEmpty)

    let missing = try LocalServerHarness { $0.cliPath = "/nope/omnigent" }
    defer { missing.cleanUp() }
    await missing.manager.startServer()
    #expect(missing.manager.server == .failed(.configuredCLIInvalid(path: "/nope/omnigent")))

    let early = try LocalServerHarness()
    defer { early.cleanUp() }
    early.runner.script { process in
      process.print("Traceback: boom", stream: .standardError)
      process.exit(.exited(1))
    }
    await early.manager.startServer()
    guard case .failed(.exitedBeforeReady(.exited(1), let lines)) = early.manager.server else {
      Issue.record("expected exitedBeforeReady, got \(early.manager.server)")
      return
    }
    #expect(try lines.contains("Traceback: boom") && early.records.read(.server) == nil)

    let timedOut = try LocalServerHarness()
    defer { timedOut.cleanUp() }
    timedOut.runner.script(announces(6767))
    await timedOut.manager.startServer()
    guard case .failed(.readinessTimedOut(30, "connection refused")) = timedOut.manager.server else {
      Issue.record("expected timeout, got \(timedOut.manager.server)")
      return
    }
    #expect(timedOut.runner.processes.first?.signals == [.interrupt])

    let foreign = try LocalServerHarness()
    defer { foreign.cleanUp() }
    let url = try loopback(6767)
    foreign.runner.script(announces(6767))
    foreign.probe.answer(url, .rejected("/health returned HTTP 404"))
    await foreign.manager.startServer()
    #expect(foreign.manager.server == .failed(.notAnOmnigentServer(url: url, detail: "/health returned HTTP 404")))
  }

  @Test("restarts with exponential backoff, caps attempts, honors restartOnCrash=false, and stops host")
  func restartPolicyAndHostTeardown() async throws {
    let harness = try LocalServerHarness()
    defer { harness.cleanUp() }
    harness.runner.script(announces(6767), announces(6767))
    harness.probe.answer(try loopback(6767), .ready(manifest))
    var triggers: [LocalServerStartTrigger] = []
    harness.manager.onServerReady = { triggers.append($1) }
    await harness.manager.startServer()
    harness.runner.processes.first?.exit(.signaled(9))
    await waitUntil(within: .seconds(5)) {
      harness.runner.launches.count == 2 && harness.manager.server.endpoint != nil
    }
    await harness.manager.waitForScheduledRestarts()
    #expect(triggers == [.user, .restart(attempt: 1)] && harness.clock.recordedSleeps.contains(.seconds(1)))

    let capped = try LocalServerHarness()
    defer { capped.cleanUp() }
    let crash: FakeRunner.Behavior = { $0.exit(.exited(3)) }
    capped.runner.script(announces(6767), crash, crash, crash, crash, crash)
    capped.probe.answer(try loopback(6767), .ready(manifest))
    await capped.manager.startServer()
    capped.runner.processes.first?.exit(.signaled(6))
    await waitUntil(within: .seconds(5)) { capped.manager.serverRestart != nil }
    await capped.manager.waitForScheduledRestarts()
    #expect(capped.manager.server == .failed(.restartLimitReached(attempts: 5, lastExit: .exited(3))))
    #expect(capped.clock.recordedSleeps.filter { $0 >= .seconds(1) } == [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16)])

    let noRestart = try LocalServerHarness { $0.restartOnCrash = false; $0.startOnLaunch = true }
    defer { noRestart.cleanUp() }
    let url = try loopback(6767)
    noRestart.runner.script(announces(6767), { $0.print("\u{2713} Connected as 'mac'.") })
    noRestart.probe.answer(url, .ready(manifest))
    await noRestart.manager.launch()
    await noRestart.manager.startHost()
    #expect(noRestart.manager.host == .connected(serverURL: url, .owned))
    await noRestart.manager.stopServer()
    #expect(noRestart.manager.host == .stopped && noRestart.manager.server == .stopped)

    noRestart.runner.script(announces(6767))
    await noRestart.manager.startServer()
    noRestart.runner.processes.last?.exit(.exited(1))
    await waitUntil(within: .seconds(5)) { noRestart.manager.server.endpoint == nil }
    #expect(noRestart.manager.server == .crashed(.exited(1), restartAt: nil))
  }
}

@Suite("Local server adoption, hand-off, cancellation, and CLI install")
@MainActor
struct LocalServerLifecycleTests {
  private let manifest = LocalServerManifest(manifestVersion: 1, serverVersion: "0.9.0")

  private struct SlowProbe: LocalServerProbing {
    func probe(_ baseURL: URL) async -> LocalServerProbeResult {
      do { try await Task.sleep(for: .milliseconds(30)) } catch { return .notReady("cancelled") }
      return .ready(nil)
    }
    func signInProbe(_ serverURL: URL, bearer: String?) async -> CLISignInProbe {
      await Task.yield()
      return .unreachable
    }
  }

  @Test("adopts canonical CLI server, escalates to SIGKILL, recovers own record, and drops stale PIDs")
  func adoptionEscalationAndRecovery() async throws {
    let adopted = try LocalServerHarness()
    defer { adopted.cleanUp() }
    adopted.runner.addExternal(LocalProcessIdentity(pid: 4_242, startMicroseconds: 1))
    try adopted.writeCanonicalRecord(pid: 4_242, port: 7_777)
    adopted.probe.answer(try loopback(7_777), .ready(manifest))
    await adopted.manager.startServer()
    #expect(adopted.manager.server.ownership == .adopted && !adopted.manager.hasProcessesToStopOnQuit)
    await adopted.manager.stopOwnedProcesses()
    #expect(adopted.runner.externalSignals.isEmpty && adopted.manager.server.ownership == .adopted)
    adopted.runner.script { $0.exit(.exited(0)) }
    await adopted.manager.stopServer()
    #expect(adopted.runner.launches.first?.arguments == ["server", "stop"] && adopted.manager.server == .stopped)

    let kill = try LocalServerHarness()
    defer { kill.cleanUp() }
    kill.runner.ignoreTerminate()
    kill.runner.script(announces(6767))
    kill.probe.answer(try loopback(6767), .ready(manifest))
    await kill.manager.startServer()
    await kill.manager.stopServer()
    #expect(kill.runner.processes.first?.signals == [.interrupt, .kill])
    #expect(try kill.manager.server == .stopped && kill.records.read(.server) == nil)

    let recovered = try LocalServerHarness()
    defer { recovered.cleanUp() }
    let id = LocalProcessIdentity(pid: 5_151, startMicroseconds: 99)
    recovered.runner.addExternal(id)
    try recovered.records.write(LocalServerRecord(kind: .server, process: id, port: 8_888, commandLine: "omnigent"))
    recovered.probe.answer(try loopback(8_888), .ready(manifest))
    await recovered.manager.launch()
    #expect(recovered.manager.server.ownership == .recovered)
    await recovered.manager.stopOwnedProcesses()
    #expect(recovered.runner.externalSignals.map(\.0) == [5_151])

    let stale = try LocalServerHarness()
    defer { stale.cleanUp() }
    stale.runner.addExternal(LocalProcessIdentity(pid: 6_161, startMicroseconds: 2))
    try stale.records.write(
      LocalServerRecord(
        kind: .server, process: LocalProcessIdentity(pid: 6_161, startMicroseconds: 1),
        port: 8_889, commandLine: "omnigent"))
    stale.probe.answer(try loopback(8_889), .ready(manifest))
    await stale.manager.launch()
    #expect(try stale.manager.server == .stopped && stale.runner.externalSignals.isEmpty && stale.records.read(.server) == nil)
  }

  @Test("CLI hand-off adopts an already-running server even when CLI exits during probe")
  func handOff() async throws {
    let slow = try LocalServerHarness()
    defer { slow.cleanUp() }
    slow.runner.addExternal(LocalProcessIdentity(pid: 77, startMicroseconds: 1))
    var deps = slow.dependencies
    deps.probe = SlowProbe()
    let manager = LocalServerManager(capability: .available, preferences: slow.preferences, dependencies: deps)
    let dataDirectory = slow.dataDirectory
    slow.runner.script { process in
      try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
      try? "77\n7300\n".write(
        to: CanonicalServerRecord.fileURL(dataDirectory: dataDirectory), atomically: true, encoding: .utf8)
      process.exit(.exited(0))
    }
    await manager.startServer()
    #expect(manager.server.endpoint?.port == 7_300 && manager.server.ownership == .adopted && slow.runner.launches.count == 1)
  }

  @Test("cancels restart backoff on Stop, kills stubborn server on cancelled Stop, and bounds LocalCommand")
  func cancellationAndCommands() async throws {
    let harness = try LocalServerHarness()
    defer { harness.cleanUp() }
    harness.runner.script(announces(6767))
    harness.probe.answer(try loopback(6767), .ready(nil))
    await harness.manager.startServer()
    harness.clock.holdLaterSleeps()
    harness.runner.processes.first?.exit(.signaled(9))
    await waitUntil(within: .seconds(5)) {
      if case .crashed = harness.manager.server { return harness.clock.recordedSleeps.contains(.seconds(1)) }
      return false
    }
    await harness.manager.stopServer()
    await harness.manager.waitForScheduledRestarts()
    #expect(harness.manager.server == .stopped && harness.runner.launches.count == 1)

    let stopHarness = try LocalServerHarness()
    defer { stopHarness.cleanUp() }
    stopHarness.runner.ignoreTerminate()
    stopHarness.runner.script(announces(6767))
    stopHarness.probe.answer(try loopback(6767), .ready(nil))
    await stopHarness.manager.startServer()
    let stop = Task { await stopHarness.manager.stopServer() }
    stop.cancel()
    await stop.value
    #expect(stopHarness.runner.processes.first?.signals == [.interrupt, .kill])

    let clock = FakeClock()
    clock.holdLaterSleeps()
    let queryRunner = FakeRunner()
    let query = Task {
      try await LocalCommand.run(
        LocalProcessLaunch(executable: URL(filePath: "/bin/sh"), arguments: [], environment: [:]),
        runner: queryRunner, clock: clock, timeout: .seconds(35), cancelOnDismiss: true)
    }
    await waitUntil(within: .seconds(5)) { !queryRunner.processes.isEmpty }
    query.cancel()
    #expect(try await query.value.exit == .signaled(9) && queryRunner.processes.first?.signals == [.kill])

    let timeoutRunner = FakeRunner()
    await #expect(throws: LocalServerError.self) {
      _ = try await LocalCommand.run(
        LocalProcessLaunch(executable: URL(filePath: "/bin/sleep"), arguments: ["100"], environment: [:]),
        runner: timeoutRunner, clock: FakeClock(), timeout: .seconds(1))
    }
    #expect(timeoutRunner.processes.first?.signals == [.kill])
  }

  @Test("CLI install installs uv when missing, runs installer, and handles unresponsive/foreign servers")
  func installAndEdgeCases() async throws {
    let ok = try LocalServerHarness(executables: [LocalServerHarness.cliPath, "/fake/bin/uv"])
    defer { ok.cleanUp() }
    ok.runner.script { $0.exit(.exited(0)) }
    await ok.manager.installCLI()
    #expect(
      ok.runner.launches.first?.arguments
        == ["-c", "curl -fsSL \(LocalServerManager.installScriptURL) | sh -s -- --non-interactive"]
        && ok.manager.cliInstall == .idle)

    let noUV = try LocalServerHarness()
    defer { noUV.cleanUp() }
    noUV.runner.script { $0.exit(.exited(0)) }
    await noUV.manager.installCLI()
    #expect(noUV.runner.launches.map(\.arguments) == [["-c", LocalServerManager.uvInstallCommand]])

    let unresponsive = try LocalServerHarness()
    defer { unresponsive.cleanUp() }
    let id = LocalProcessIdentity(pid: 56, startMicroseconds: 1)
    unresponsive.runner.addExternal(id)
    try unresponsive.records.write(LocalServerRecord(kind: .server, process: id, port: 7101, commandLine: "omnigent server"))
    #expect(await unresponsive.manager.existingServer() == nil)
    #expect(unresponsive.runner.externalSignals.map(\.0).contains(56))

    let stub = try await LoopbackStub([:])
    defer { stub.stop() }
    #expect(try !PosixSpawnProcessRunner().isLoopbackPortAvailable(stub.port))

    DesktopSideEffects.reset()
    let origin = try ServerOrigin(url: try url("https://new.test"))
    #expect(!DeepLinkConsentAlert.confirm(origin))
    SystemSideEffects.answer(alert: .alertSecondButtonReturn)
    #expect(DeepLinkConsentAlert.confirm(origin))
  }
}
