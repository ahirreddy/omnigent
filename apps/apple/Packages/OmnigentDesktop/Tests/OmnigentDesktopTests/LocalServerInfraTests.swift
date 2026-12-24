import Darwin
import Foundation
import Synchronization
import Testing

@testable import OmnigentDeepLinks
@testable import OmnigentDesktop

@Suite("CLI discovery, parsing, process runner, and loopback requests")
struct LocalServerInfraTests {
  private func system(executables: Set<String>, path: String?) -> LocalCLIDiscovery.System {
    LocalCLIDiscovery.System(
      homeDirectory: URL(filePath: "/Users/me"), isExecutableFile: { executables.contains($0) },
      loginShellPath: { () throws(LocalServerError) in
        guard let path else { throw .commandFailed(command: "zsh -l", exit: .exited(1), output: "no profile") }
        return path
      })
  }

  @Test("discovers configured CLI first, then login PATH, known locations, and checkout")
  func cliDiscovery() async throws {
    let configured = try await LocalCLIDiscovery(
      configuredPath: "/opt/tools/omnigent", developmentCheckout: nil,
      system: system(executables: ["/opt/tools/omnigent"], path: nil)
    ).discover()
    #expect(configured.command.source == .configured && configured.warnings.count == 1)
    await #expect(throws: LocalServerError.configuredCLIInvalid(path: "/missing")) {
      try await LocalCLIDiscovery(configuredPath: "/missing", developmentCheckout: nil, system: system(executables: [], path: nil)).discover()
    }
    let onPath = try await LocalCLIDiscovery(
      configuredPath: nil, developmentCheckout: nil,
      system: system(executables: ["/Users/me/.pyenv/shims/omnigent"], path: "/Users/me/.pyenv/shims:/usr/bin")
    ).discover()
    #expect(onPath.command.source == .loginShellPath)
    let known = try await LocalCLIDiscovery(
      configuredPath: nil, developmentCheckout: nil,
      system: system(executables: ["/opt/homebrew/bin/omni"], path: "/usr/bin")
    ).discover()
    #expect(known.command.source == .knownLocation)
    let checkout = try await LocalCLIDiscovery(
      configuredPath: nil, developmentCheckout: URL(filePath: "/src/omnigent"),
      system: system(executables: ["/src/omnigent/.venv/bin/omnigent"], path: "/usr/bin")
    ).discover()
    #expect(checkout.command.source == .developmentCheckout)
    await #expect(throws: LocalServerError.self) {
      _ = try await LocalCLIDiscovery(configuredPath: nil, developmentCheckout: nil, system: system(executables: [], path: "/a")).discover()
    }
  }

  @Test("parses markers, ports, pidfiles, manifests, health, backoff, logs, and private records")
  @MainActor
  func parsingLogAndRecords() throws {
    #expect(LoginShell.parse("hi\n\(LoginShell.marker)/a:/b\(LoginShell.marker)\n") == "/a:/b")
    #expect(LocalServerManager.announcedPort(in: "Starting omnigent server on 127.0.0.1:6767") == 6767)
    #expect(LocalServerManager.announcedPort(in: "Starting omnigent server on [::1]:7001") == 7001)
    #expect(CanonicalServerRecord.parse("123\n6767\n")?.port == 6767 && CanonicalServerRecord.parse("123\n0") == nil)

    let manifest = try LocalServerManifest.decode(
      Data(#"{"manifest_version": 2, "server_version": "1.2.3", "auth": {"mode": "none"}}"#.utf8))
    #expect(manifest == LocalServerManifest(manifestVersion: 2, serverVersion: "1.2.3", authMode: "none"))
    #expect(URLSessionLocalServerProbe.healthProblem(Data(#"{"status":"ok"}"#.utf8)) == nil)
    #expect(URLSessionLocalServerProbe.healthProblem(Data(#"{"status":"up"}"#.utf8)) != nil)

    let policy = LocalRestartPolicy()
    #expect((1...5).compactMap(policy.delay(forAttempt:)) == [1, 2, 4, 8, 16].map(Duration.seconds))
    #expect(policy.delay(forAttempt: 6) == nil && policy.attempt(after: 3, uptime: .seconds(61)) == 1)

    let log = LocalProcessLog(capacity: 10)
    log.append(LocalProcessOutput(.standardOutput, Data("hel".utf8)))
    log.append(LocalProcessOutput(.standardError, Data("err\r\n".utf8)))
    #expect(log.append(LocalProcessOutput(.standardOutput, Data("lo \u{1B}[32mgreen\u{1B}[0m\n".utf8))) == ["hello green"])
    for index in 0..<25 { log.appendEvent("line \(index)") }
    #expect(log.lines.count <= 11 && log.droppedLineCount > 0)

    let dir = FileManager.default.temporaryDirectory.appending(path: "lsm-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = LocalServerRecordStore(directory: dir)
    let record = LocalServerRecord(
      kind: .server, process: LocalProcessIdentity(pid: 9, startMicroseconds: 10), port: 6767,
      commandLine: "omnigent server", recordedAt: Date(timeIntervalSince1970: 1_000))
    try store.write(record)
    #expect(try store.read(.server) == record)
    #expect((try FileManager.default.attributesOfItem(atPath: store.fileURL(.server).path)[.posixPermissions] as? Int) == 0o600)
    try Data("{".utf8).write(to: store.fileURL(.host))
    #expect(throws: LocalServerError.self) { try store.read(.host) }
  }

  @Test("PosixSpawnProcessRunner captures pipes, signals groups, cleans FDs on error, and watches exit")
  func posixSpawnRunner() async throws {
    let runner = PosixSpawnProcessRunner()
    let process = try runner.launch(
      LocalProcessLaunch(
        executable: URL(filePath: "/bin/sh"),
        arguments: ["-c", "echo out; echo err >&2; echo \"$ONLY\"; exit 3"],
        environment: ["ONLY": "this"], workingDirectory: URL(filePath: "/")))
    var stdout = Data()
    var stderr = Data()
    for await chunk in process.output {
      if chunk.stream == .standardOutput { stdout.append(chunk.data) } else { stderr.append(chunk.data) }
    }
    #expect(await process.waitForExit() == .exited(3))
    #expect(String(bytes: stdout, encoding: .utf8) == "out\nthis\n" && String(bytes: stderr, encoding: .utf8) == "err\n")

    let sleeper = try runner.launch(
      LocalProcessLaunch(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "sleep 30 & wait"], environment: [:]))
    try sleeper.send(.terminate)
    #expect(await sleeper.waitForExit() == .signaled(SIGTERM))
    #expect(throws: LocalServerError.spawnFailed(executable: "/nonexistent/x", errno: ENOENT)) {
      _ = try runner.launch(LocalProcessLaunch(executable: URL(filePath: "/nonexistent/x"), arguments: [], environment: [:]))
    }

    let made = Mutex([OutputPipe]())
    var failing = PosixSpawnProcessRunner()
    let pipeErr = LocalServerError.spawnSetupFailed("pipe: too many open files")
    failing.makePipe = { () throws(LocalServerError) in
      if made.withLock({ !$0.isEmpty }) { throw pipeErr }
      let pipe = try OutputPipe()
      made.withLock { $0.append(pipe) }
      return pipe
    }
    #expect(throws: pipeErr) {
      _ = try failing.launch(LocalProcessLaunch(executable: URL(filePath: "/bin/echo"), arguments: [], environment: [:]))
    }
    let first = try #require(made.withLock { $0.first })
    #expect(fcntl(first.readEnd, F_GETFD) == -1 && fcntl(first.writeEnd, F_GETFD) == -1)

    let wait = Task { await runner.waitForExit(ofUnrelated: getpid()) }
    await Task.yield()
    wait.cancel()
    await wait.value
  }

  @Test("loopback probes, sign-in checks, and CLI deep-link acknowledgments enforce status/redirect rules")
  func loopbackRequests() async throws {
    let health = LoopbackStub.Reply(status: 200, body: #"{"status":"ok"}"#)
    let manifest = LoopbackStub.Reply(
      status: 200,
      body: #"{"manifest_version":2,"server_version":"1.2","server_name":"Lab","auth":{"mode":"none"}}"#)
    let stub = try await LoopbackStub([
      "/health": health, "/.well-known/omnigent.json": manifest,
      "/v1/me": LoopbackStub.Reply(status: 200),
      "/moved/v1/me": LoopbackStub.Reply(status: 302, headers: ["Location": "http://127.0.0.1:1/login"]),
      "/desktop-open/ok": LoopbackStub.Reply(status: 204),
      "/desktop-open/bad": LoopbackStub.Reply(status: 200),
      "/desktop-open/redir": LoopbackStub.Reply(status: 302, headers: ["Location": "http://127.0.0.1:1/ok"]),
    ])
    let probe = URLSessionLocalServerProbe()
    let server = try stub.url
    #expect(
      await probe.probe(server)
        == .ready(LocalServerManifest(manifestVersion: 2, serverVersion: "1.2", serverName: "Lab", authMode: "none")))
    #expect(await probe.signInProbe(server, bearer: "token") == .signedIn)
    #expect(await probe.signInProbe(server.appending(path: "moved"), bearer: nil) == .signInNeeded)

    let ack = LoopbackDeepLinkAcknowledger(timeout: 1)
    #expect(try await ack.acknowledge(DeepLinkAcknowledgment(port: stub.port, nonce: "ok")))
    #expect(try await !ack.acknowledge(DeepLinkAcknowledgment(port: stub.port, nonce: "bad")))
    #expect(try await !ack.acknowledge(DeepLinkAcknowledgment(port: stub.port, nonce: "redir")))

    let closedPort = stub.port
    stub.stop()
    try await Task.sleep(for: .milliseconds(20))
    #expect(await probe.signInProbe(server, bearer: nil) == .unreachable)
    await #expect(throws: DeepLinkAcknowledgmentError.self) {
      try await ack.acknowledge(DeepLinkAcknowledgment(port: closedPort, nonce: "ok"))
    }

    let redirectStub = try await LoopbackStub(["/health": LoopbackStub.Reply(status: 302, headers: ["Location": "http://127.0.0.1:1/health"])])
    defer { redirectStub.stop() }
    #expect(await probe.probe(try redirectStub.url) == .rejected("/health returned HTTP 302"))
  }
}

@Suite("Remote host launcher, sandbox runtime, and SSH trust")
struct RemoteAndSSHHostTests {
  @Test("RemoteHostLauncher tunnels loopback servers, validates sizes, and scopes alias discovery")
  func launcherAndAliases() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let directory = root.appending(path: ".omnigent")
    let ssh = root.appending(path: ".ssh")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let executable = directory.appending(path: "example provider")
    try Data(
      """
      #!/bin/sh
      if [ "$1" = start ]; then echo "$2" > size; exit "$START_STATUS"; fi
      for last do printf '%s\\n' "$last" >> ssh; done
      case " $* " in *" -MNf "*) exit 0;; *" -O forward "*) exit "$FORWARD_STATUS";; *" -O exit "*) exit 0;; esac
      /bin/sh -c "$last"
      """.utf8
    ).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    try FileManager.default.createSymbolicLink(at: directory.appending(path: "ssh"), withDestinationURL: executable)
    try JSONSerialization.data(
      withJSONObject: [
        "name": "Example", "executable": executable.path, "instanceTypes": ["Small", "Large"],
        "startArguments": ["start"], "sshArguments": ["ssh"], "hostCommand": ["printf", "%s\\n"],
      ]
    ).write(to: directory.appending(path: "host-launcher.json"))

    let launcher = try #require(try RemoteHostLauncher.load(home: root))
    let server = try #require(URL(string: "https://example.test/team?o=1&name=it's"))
    #expect(throws: (any Error).self) { try launcher.terminalScript(instanceType: "unknown", server: server) }

    func run(_ target: URL, startStatus: String = "0", forwardStatus: String = "0") throws -> (Int32, String) {
      let file = root.appending(path: "launch.command")
      try Data(try launcher.terminalScript(instanceType: "Large", server: target).utf8).write(to: file)
      let process = Process()
      process.executableURL = URL(filePath: "/bin/sh")
      process.arguments = [file.path]
      process.currentDirectoryURL = root
      process.environment = ["START_STATUS": startStatus, "FORWARD_STATUS": forwardStatus, "PATH": directory.path + ":/usr/bin:/bin"]
      let output = Pipe()
      process.standardOutput = output
      try process.run()
      process.waitUntilExit()
      return (process.terminationStatus, try #require(String(data: try output.fileHandleForReading.readToEnd() ?? Data(), encoding: .utf8)))
    }

    #expect(try run(server, startStatus: "7").0 == 7)
    #expect(try run(server).1.hasSuffix("--no-open\n--background\n--server\n\(server.absoluteString)\n"))
    let local = try #require(URL(string: "http://127.0.0.1:6767"))
    #expect(try run(local).0 == 0 && String(contentsOf: root.appending(path: "ssh"), encoding: .utf8).contains("-R\n127.0.0.1:6767:127.0.0.1:6767\n"))
    #expect(try run(local, forwardStatus: "19").0 == 19)

    let aliasSource = RemoteHostLauncher.AliasDiscovery(configPath: "client.toml", sshDirectory: ".ssh", prefix: "machine")
    try Data("[instance]".utf8).write(to: root.appending(path: "client.toml"))
    #expect(try await aliasSource.configuredAliases(home: root) { _ in ["machine", "machine_a.b", "machines_other", "machine_bad/part"] } == ["machine.ssh", "machine_a.b.ssh"])
    for file in ["machine.ssh", "machine_a.b.ssh", "machineX.ssh"] { try Data().write(to: ssh.appending(path: file)) }
    #expect(Set(try await aliasSource.sshAliases(home: root).keys) == ["machine.ssh", "machine_a.b.ssh"])
  }

  @Test("SandboxRuntime extends active, resizes stopped, and revalidates before mutating")
  func sandboxRuntime() async throws {
    let runner = FakeRunner()
    let host = "omnigent-example-123"
    let id = UUID().uuidString.lowercased()
    let runtime = SandboxRuntime(executable: URL(filePath: "/usr/local/bin/example"), runner: runner)

    func status(_ state: String, flavor: String = "standard", replacement: String? = nil) -> FakeRunner.Behavior {
      let json = "{\"example\":{\"name\":\"\(host)\",\"state\":\"\(state)\",\"execution_profile\":\"example-x86\",\"flavor\":\"\(flavor)\",\"environment_id\":\"\(replacement ?? id)\"}}"
      return { $0.print(json); $0.exit(.exited(0)) }
    }

    runner.script(status("ACTIVE"), status("ACTIVE"), { $0.exit(.exited(0)) })
    let active = try await runtime.status(of: host)
    #expect(active.action == .keepAwake)
    try await runtime.apply(active)
    #expect(runner.launches.last?.arguments == ["extend", host, "--for", "24h", "--quiet"])

    runner.script(status("STOPPED"), status("STOPPED"), { $0.exit(.exited(0)) }, status("STOPPED", flavor: "small"))
    let stopped = try await runtime.status(of: host)
    try await runtime.apply(stopped)

    runner.script(status("STOPPED"), status("STOPPED", replacement: UUID().uuidString))
    let stale = try await runtime.status(of: host)
    await #expect(throws: SandboxRuntime.Failure.changed) { try await runtime.apply(stale) }
  }

  @Test("SSHHostConnection validates targets, restricts callbacks, confirms identity, and enforces trust")
  @MainActor
  func sshHostSecurity() async throws {
    let host = String(repeating: "a", count: 32)
    let server = try #require(URL(string: "https://example.org/service"))
    for bad in ["-Fconfig", "user@machine arg", "user@machine;echo", "user@@machine"] {
      #expect(throws: SSHHostConnection.Failure.self) { try SSHHostConnection(destination: bad, server: server, installer: nil) }
    }
    let connection = try SSHHostConnection(destination: "editor@lab", server: server, installer: nil)
    #expect(try connection.terminalCommand().contains("editor@lab"))
    await connection.finish()

    let valid = try #require(URL(string: "https://example.org/oidc/v1/authorize?redirect_uri=http%3A%2F%2Flocalhost%3A8021%2Fcallback"))
    #expect(try SSHHostConnection.callbackPort(for: valid, server: server) == 8021)
    #expect(throws: SSHHostConnection.Failure.self) {
      try SSHHostConnection.callbackPort(for: try #require(URL(string: "https://other.example/sign-in")), server: server)
    }

    let record: [String: Any] = [
      "mode": "server", "process": "online", "host_status": "online", "host_id": host,
      "target": server.absoluteString, "server_url": server.absoluteString,
    ]
    #expect(try SSHHostConnection.confirmedHost(in: JSONSerialization.data(withJSONObject: ["daemons": [record]]), server: server) == host)
    #expect(try SSHHostConnection.confirmedHost(in: JSONSerialization.data(withJSONObject: ["daemons": [record.merging(["host_status": "offline"]) { _, v in v }]]), server: server) == nil)

    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let store = TrustedSSHHosts(defaults: defaults)
    let local = try #require(URL(string: "http://localhost:6000/test"))
    store.record(server: server, hostID: host, destination: "lab")
    let row = try #require(store.records(for: server).first)
    #expect(!store.permits(local, for: row))
    store.setTrusted(true, for: row)
    let restored = TrustedSSHHosts(defaults: defaults)
    #expect(restored.permits(local, for: row) && !restored.permits(server, for: row))
    restored.setTrusted(false, for: row)
    #expect(!restored.permits(local, for: row))
  }
}
