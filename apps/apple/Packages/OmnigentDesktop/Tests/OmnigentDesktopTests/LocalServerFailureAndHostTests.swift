import Foundation
import OmnigentViewTesting
import Testing

@testable import OmnigentDesktop

@Suite("Local server and command failures")
@MainActor
struct LocalServerFailureTests {
  private let problem = LocalServerError.spawnSetupFailed("no permission")

  @Test("handles clean exit, hand-off, out-of-range/failed port checks, blocked pidfile, and cancel")
  func startupFailureGuards() async throws {
    let empty = try LocalServerHarness()
    defer { empty.cleanUp() }
    empty.runner.script { $0.exit(.exited(0)) }
    await empty.manager.startServer(trigger: .launch)
    guard case .failed(.exitedBeforeReady(.exited(0), _)) = empty.manager.server else {
      Issue.record("expected early exit, got \(empty.manager.server)")
      return
    }

    let outOfRange = try LocalServerHarness { $0.port = 70_000 }
    defer { outOfRange.cleanUp() }
    await outOfRange.manager.startServer(trigger: .launch)
    #expect(outOfRange.manager.server == .failed(.spawnSetupFailed("port 70000 is out of range")))
    #expect(outOfRange.runner.processes.first?.signals == [.interrupt])

    let portCheck = try LocalServerHarness { $0.port = 7301 }
    defer { portCheck.cleanUp() }
    portCheck.runner.failPortChecks(with: problem)
    await portCheck.manager.startServer(trigger: .launch)
    #expect(portCheck.manager.server == .failed(problem) && portCheck.runner.launches.isEmpty)

    let blocked = try LocalServerHarness()
    defer { blocked.cleanUp() }
    let pidfile = CanonicalServerRecord.fileURL(dataDirectory: blocked.dataDirectory)
    blocked.runner.script { _ in try? FileManager.default.createDirectory(at: pidfile, withIntermediateDirectories: true) }
    await blocked.manager.startServer(trigger: .launch)
    guard case .failed(.readinessTimedOut(_, let reason)) = blocked.manager.server else {
      Issue.record("expected timeout, got \(blocked.manager.server)")
      return
    }
    #expect(reason?.contains(pidfile.lastPathComponent) == true)

    let cancelled = try LocalServerHarness()
    defer { cancelled.cleanUp() }
    let start = Task { await cancelled.manager.startServer(trigger: .launch) }
    start.cancel()
    await start.value
    if case .failed(let error) = cancelled.manager.server { Issue.record("cancelled start failed: \(error)") }
  }

  @Test("handles kill survival, reused PIDs, unwritable records, failed CLI stop, and sign-in failure")
  func stopRecordAndCommandFailures() async throws {
    let immortal = try LocalServerHarness()
    defer { immortal.cleanUp() }
    immortal.runner.ignoreTerminate()
    immortal.runner.surviveKill()
    immortal.runner.script(announces(7304))
    immortal.probe.answer(try loopback(7304), .ready(nil))
    await immortal.manager.startServer(trigger: .launch)
    await immortal.manager.stopServer()
    guard case .failed(.commandFailed(_, _, "the process did not exit")) = immortal.manager.server else {
      Issue.record("expected failed stop, got \(immortal.manager.server)")
      return
    }

    let reused = try LocalServerHarness()
    defer { reused.cleanUp() }
    let id = LocalProcessIdentity(pid: 60, startMicroseconds: 1)
    reused.runner.addExternal(id)
    try reused.records.write(LocalServerRecord(kind: .server, process: id, port: 7305, commandLine: "omnigent"))
    reused.probe.answer(try loopback(7305), .ready(nil))
    await reused.manager.startServer(trigger: .launch)
    reused.runner.addExternal(LocalProcessIdentity(pid: 60, startMicroseconds: 2))
    await reused.manager.stopServer()
    #expect(reused.runner.externalSignals.isEmpty && reused.manager.server == .stopped)

    let unwritable = try LocalServerHarness()
    defer { unwritable.cleanUp() }
    var reported: [LocalServerError] = []
    unwritable.manager.reportIssue = { reported.append($0) }
    try Data().write(to: unwritable.records.fileURL(.server).deletingLastPathComponent())
    unwritable.runner.script(announces(7307))
    unwritable.probe.answer(try loopback(7307), .ready(nil))
    await unwritable.manager.startServer(trigger: .launch)
    #expect(unwritable.manager.server.endpoint?.port == 7307 && !reported.isEmpty)
    await unwritable.manager.stopServer()

    let adopted = try LocalServerHarness()
    defer { adopted.cleanUp() }
    adopted.runner.addExternal(LocalProcessIdentity(pid: 61, startMicroseconds: 1))
    try adopted.writeCanonicalRecord(pid: 61, port: 7306)
    adopted.probe.answer(try loopback(7306), .ready(nil))
    await adopted.manager.startServer(trigger: .launch)
    adopted.runner.failLaunches(with: problem)
    await adopted.manager.stopServer()
    #expect(adopted.manager.server == .failed(problem))

    let signIn = try LocalServerHarness()
    defer { signIn.cleanUp() }
    signIn.manager.confirmHostMode = { _ in true }
    signIn.probe.answerSignIn(.signInNeeded)
    signIn.runner.failLaunches(with: problem)
    await signIn.manager.startHost(serverURL: try url("https://omnigent.example.com"))
    guard case .failed(.hostAuthenticationRequired) = signIn.manager.host else {
      Issue.record("expected auth failure, got \(signIn.manager.host)")
      return
    }

    let prefs = try LocalServerHarness { $0.dataDirectory = nil }
    defer { prefs.cleanUp() }
    #expect(
      prefs.preferences.effectiveDataDirectory(environment: ["OMNIGENT_DATA_DIR": "  "], home: prefs.root)
        == prefs.preferences.effectiveDataDirectory(environment: [:], home: prefs.root))
  }
}

@Suite("Local host mode and recovery")
@MainActor
struct LocalHostModeTests {
  private let connected: FakeRunner.Behavior = { $0.print("\u{2713} Connected as 'mac'.") }

  @Test("hosts own server silently until stopped, asks for external servers, adopts, and signs in")
  func hostModeLifecycle() async throws {
    let harness = try LocalServerHarness()
    defer { harness.cleanUp() }
    let local = try loopback(6767)
    harness.runner.script(announces(6767))
    harness.probe.answer(local, .ready(LocalServerManifest(manifestVersion: 1, serverVersion: "0.9.0")))
    await harness.manager.startServer()

    var asked: [URL] = []
    harness.manager.confirmHostMode = { asked.append($0); return false }
    harness.runner.script(connected)
    await harness.manager.resumeHost(serverURL: local)
    #expect(harness.manager.host == .connected(serverURL: local, .owned) && asked.isEmpty)
    await harness.manager.stopHost()
    #expect(harness.manager.preferences.localHostingStopped)
    await harness.manager.resumeHost(serverURL: local)
    #expect(harness.manager.host == .stopped)

    let remote = try #require(URL(string: "https://omnigent.example.com"))
    let tunnel = try loopback(7000)
    await harness.manager.startHost(serverURL: remote)
    await harness.manager.startHost(serverURL: tunnel)
    #expect(asked == [remote, tunnel])
    await harness.manager.stopOwnedProcesses()

    let adopted = try LocalServerHarness()
    defer { adopted.cleanUp() }
    adopted.manager.confirmHostMode = { _ in true }
    adopted.runner.script {
      $0.print("Error: A host daemon is already running for this server (pid 77).")
      $0.exit(.exited(1))
    }
    await adopted.manager.startHost(serverURL: local)
    #expect(adopted.manager.host == .connected(serverURL: local, .adopted) && !adopted.manager.hasProcessesToStopOnQuit)
    adopted.runner.script { $0.exit(.exited(0)) }
    await adopted.manager.stopHost()
    #expect(adopted.runner.launches.last?.arguments == ["host", "stop", "--server", local.absoluteString])

    let signIn = try LocalServerHarness()
    defer { signIn.cleanUp() }
    signIn.manager.confirmHostMode = { _ in true }
    signIn.probe.answerSignIn(.signInNeeded)
    let tokens = signIn.root.appending(path: ".omnigent")
    try FileManager.default.createDirectory(at: tokens, withIntermediateDirectories: true)
    try Data(#"{"https://omnigent.example.com":{"token":"tok","expires_at":1}}"#.utf8)
      .write(to: tokens.appending(path: "auth_tokens.json"))
    signIn.runner.script({ $0.exit(.exited(0)) }, connected)
    let remoteSlash = try url("https://omnigent.example.com/")
    await signIn.manager.startHost(serverURL: remoteSlash)
    #expect(
      signIn.runner.launches.map(\.arguments.first) == ["login", "host"]
        && signIn.probe.signInBearers == [nil]
        && signIn.manager.host == .connected(serverURL: remoteSlash, .owned))
    await signIn.manager.stopOwnedProcesses()
  }

  @Test("recovers crashed host without re-asking, enforces restart limit, cleans leftover, reads config")
  func recoveryTimeoutAndConfig() async throws {
    let harness = try LocalServerHarness()
    defer { harness.cleanUp() }
    var asked = 0
    harness.manager.confirmHostMode = { _ in asked += 1; return true }
    let server = try loopback(7000)
    harness.runner.script(connected, connected)
    await harness.manager.startHost(serverURL: server)
    asked = 0
    harness.runner.processes.last?.exit(.exited(9))
    await waitUntil(within: .seconds(2)) {
      harness.runner.launches.count == 2 && harness.manager.host == .connected(serverURL: server, .owned)
    }
    #expect(asked == 0)
    await harness.manager.stopOwnedProcesses()

    let capped = try LocalServerHarness()
    defer { capped.cleanUp() }
    capped.manager.confirmHostMode = { _ in true }
    capped.runner.script(connected)
    await capped.manager.startHost(serverURL: server)
    for _ in 0..<(capped.dependencies.restartPolicy.maximumAttempts + 2) {
      capped.runner.script { $0.exit(.exited(1)) }
    }
    capped.runner.processes.last?.exit(.exited(9))
    await waitUntil(within: .seconds(3)) {
      if case .failed = capped.manager.host { return true }
      return false
    }
    guard case .failed(.restartLimitReached) = capped.manager.host else {
      Issue.record("expected restartLimitReached, got \(capped.manager.host)")
      return
    }

    let leftover = try LocalServerHarness()
    defer { leftover.cleanUp() }
    await leftover.manager.startHost()
    #expect(leftover.manager.host == .failed(.noServerForHost))
    let id = LocalProcessIdentity(pid: 7_171, startMicroseconds: 5)
    leftover.runner.addExternal(id)
    try leftover.records.write(LocalServerRecord(kind: .host, process: id, serverURL: server, commandLine: "omnigent host"))
    await leftover.manager.launch()
    #expect(try leftover.runner.externalSignals.map(\.0) == [7_171] && leftover.records.read(.host) == nil)

    let dir = leftover.root.appending(path: ".omnigent")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try "host_id: mac\n".write(to: leftover.manager.cliConfigFile, atomically: true, encoding: .utf8)
    #expect(try leftover.manager.cliConfigText() == "host_id: mac\n")
  }
}

@Suite("Named host operations")
struct NamedHostOperationTests {
  @Test("discovery, restart, extend, live status, port forwarding, and provider tools work by instance")
  func namedOperationsAndForwarding() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let launcher = try installFixture(in: root)

    let known = try #require(try launcher.instanceNaming?.knownInstances(home: root))
    #expect(known.map(\.name) == ["", "one", "stopped"] && known.map(\.hostname) == ["main", "one.example.test", ""])

    let server = try #require(URL(string: "https://one.example.test"))
    let restart = try launcher.terminalScript(instanceType: "small", server: server, instanceName: "one", restarting: true)
    let connect = try launcher.terminalScript(instanceType: nil, server: try #require(URL(string: "http://localhost:6767")), connectOnly: true)
    #expect(connect.contains("local-host") && !restart.contains("local-host"))
    let extend = try launcher.extendScript(instanceName: "", mode: "overnight")
    #expect(throws: (any Error).self) { try launcher.extendScript(instanceName: "a/b", mode: "overnight") }

    func execute(_ script: String, stopStatus: String = "0") throws -> Int32 {
      let process = Process()
      process.executableURL = URL(filePath: "/bin/sh")
      process.arguments = ["-c", script]
      process.currentDirectoryURL = root
      process.environment = ["STOP_STATUS": stopStatus, "COMPUTE_NAME": "inherited"]
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus
    }
    #expect(try execute(restart, stopStatus: "3") == 3 && execute(restart) == 0 && execute(extend) == 0)
    #expect(try String(contentsOf: root.appending(path: "calls"), encoding: .utf8) == "stop  one\nstop  one\nstart small one\nssh -t one\nextend overnight unset\n")

    let report = try await launcher.status(instanceName: "builder")
    #expect(report.status == "running" && report.sshHostName == "builder" && report.instance?.instanceType == "medium")
    #expect(try launcher.stopScript(instanceName: "builder").contains("export COMPUTE_NAME='builder'"))
    #expect(try launcher.toolScript(instanceName: "", toolID: "shell").hasSuffix("'ssh' '-t'"))

    let direct = try launcher.forwardScript(instanceName: "node", local: 1, remote: 65535, reverse: false)
    let reverse = try launcher.forwardScript(instanceName: "", local: 8080, remote: 80, reverse: true)
    #expect(direct.contains("'-L' '127.0.0.1:1:127.0.0.1:65535'") && reverse.contains("'-R' '127.0.0.1:80:127.0.0.1:8080'"))
    #expect(throws: (any Error).self) { try launcher.forwardScript(instanceName: "", local: 0, remote: 80, reverse: true) }

    let history = try #require(launcher.management?.inventory?.portHistory)
    try Data(#"{"instances":{"main":{"80":{"local_port":8080}},"machine_node":{"22":{"local_port":2222}}}}"#.utf8)
      .write(to: root.appending(path: "ports.json"))
    #expect(try await history.mappings(for: "node", home: root).map(\.local) == [2222])
    #expect(try await launcher.resources(instanceName: "node").first?.used == 12)
    #expect(try await launcher.preference("threshold", setting: "80") == "80")
    #expect(try await launcher.preference("threshold") == "80")
  }

  private func installFixture(in root: URL) throws -> RemoteHostLauncher {
    let fm = FileManager.default
    func dir(_ name: String) throws -> URL {
      let path = root.appending(path: name)
      try fm.createDirectory(at: path, withIntermediateDirectories: true)
      return path
    }
    try Data("main".utf8).write(to: dir(".machines").appending(path: "hostname"))
    try Data("one.example.test".utf8).write(to: dir(".machines-one").appending(path: "hostname"))
    try Data("east".utf8).write(to: dir(".machines-stopped").appending(path: "region"))
    let executable = root.appending(path: "compute")
    try Data(
      """
      #!/bin/sh
      if [ "$1" = status ]; then echo '{"status":"running","ssh_host_name":"'"$COMPUTE_NAME"'","instance":{"instance_type":"medium"}}'; exit 0; fi
      if [ "$1" = setting ]; then f="$(dirname "$0")/pref"; if [ "$#" = 3 ]; then echo "$3" > "$f"; else cat "$f"; fi; exit $?; fi
      if [ "$1" = ssh ] && [ "$2" = -T ]; then echo '[{"name":"CPU","used":12,"total":100}]'; exit 0; fi
      echo "$1 ${2-} ${COMPUTE_NAME-unset}" >> calls
      if [ "$1" = stop ]; then exit "$STOP_STATUS"; fi
      """.utf8
    ).write(to: executable)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let config: [String: Any] = [
      "name": "Compute", "executable": executable.path, "instanceTypes": ["small"],
      "startArguments": ["start"], "sshArguments": ["ssh"], "hostCommand": ["omni", "host"],
      "loopbackHostCommand": ["local-host"],
      "management": [
        "stopArguments": ["stop"], "extendArguments": ["extend"], "extensionModes": ["overnight"],
        "inventory": [
          "statusArguments": ["status"], "linuxResources": true,
          "preferences": ["arguments": ["setting"], "fields": ["threshold": "Threshold"]],
          "portHistory": ["relativePath": "ports.json", "defaultKey": "main", "namedPrefix": "machine_"],
          "tools": [["id": "shell", "title": "Shell", "arguments": ["ssh", "-t"]]],
        ],
      ],
      "instanceNaming": [
        "environmentVariable": "COMPUTE_NAME", "directoryPrefix": ".machines",
        "hostnameFile": "hostname", "instanceMarkerFile": "region",
      ],
    ]
    try JSONSerialization.data(withJSONObject: config)
      .write(to: dir(".omnigent").appending(path: "host-launcher.json"))
    return try #require(try RemoteHostLauncher.load(home: root))
  }
}
