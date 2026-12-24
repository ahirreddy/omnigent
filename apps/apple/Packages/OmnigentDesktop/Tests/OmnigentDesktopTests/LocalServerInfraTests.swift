import Darwin
import Foundation
import Network
import Testing

@testable import OmnigentDeepLinks
@testable import OmnigentDesktop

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
    return try await LocalCLIDiscovery(configuredPath: cfg, developmentCheckout: chk, system: sys)
      .discover()
  }
  private func shell(_ args: [String], env: [String: String] = [:]) -> LocalProcessLaunch {
    .init(
      executable: URL(filePath: "/bin/sh"), arguments: args, environment: env,
      workingDirectory: URL(filePath: "/"))
  }

  @Test @MainActor func cliDiscoveryAndParsing() async throws {
    func checkDisc(
      _ cfg: String? = nil, _ chk: URL? = nil, _ bins: Set<String>, _ path: String? = "/bin",
      _ src: LocalCLICommand.Source, _ warns: Int = 0
    ) async throws {
      let res = try await discover(cfg: cfg, chk: chk, bins: bins, path: path)
      #expect(res.command.source == src && res.warnings.count == warns)
    }
    try await checkDisc("/opt/omni", nil, ["/opt/omni"], nil, .configured, 1)
    try await checkDisc(
      nil, nil, ["/u/.pyenv/shims/omnigent"], "/u/.pyenv/shims:/bin", .loginShellPath)
    try await checkDisc(nil, nil, ["/opt/homebrew/bin/omni"], "/bin", .knownLocation)
    try await checkDisc(
      nil, URL(filePath: "/src/o"), ["/src/o/.venv/bin/omnigent"], "/bin", .developmentCheckout)
    await #expect(throws: LocalServerError.configuredCLIInvalid(path: "/missing")) {
      try await discover(cfg: "/missing", path: nil)
    }
    await #expect(throws: LocalServerError.self) { _ = try await discover(path: "/a") }
    let ann = LocalServerManager.announcedPort(in:)
    let recParse = CanonicalServerRecord.parse
    let prob = URLSessionLocalServerProbe.healthProblem
    let man = try LocalServerManifest.decode(
      Data(#"{"manifest_version":2,"server_version":"1.2","auth":{"mode":"none"}}"#.utf8))
    let pol = LocalRestartPolicy()
    #expect(LoginShell.parse("hi\n\(LoginShell.marker)/a:/b\(LoginShell.marker)\n") == "/a:/b")
    #expect(ann("Starting omnigent server on 127.0.0.1:6767") == 6767)
    #expect(ann("Starting omnigent server on [::1]:7001") == 7001)
    #expect(recParse("123\n6767\n")?.port == 6767 && recParse("123\n0") == nil)
    #expect(man == LocalServerManifest(manifestVersion: 2, serverVersion: "1.2", authMode: "none"))
    #expect(prob(Data(#"{"status":"ok"}"#.utf8)) == nil)
    #expect(prob(Data(#"{"status":"up"}"#.utf8)) != nil)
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
    let readRec = try store.read(.server)
    #expect(stripped == ["hello g"] && log.lines.count <= 11 && log.droppedLineCount > 0)
    #expect(readRec == rec && (attrs[.posixPermissions] as? Int) == 0o600)
    try writeText("{", to: store.fileURL(.host))
    #expect(throws: LocalServerError.self) { try store.read(.host) }
  }

  @Test func posixSpawnAndLoopback() async throws {
    let run = PosixSpawnProcessRunner()
    let proc = try run.launch(
      shell(["-c", "echo out; echo err >&2; echo \"$ONLY\"; exit 3"], env: ["ONLY": "this"]))
    var out = Data()
    var err = Data()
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
      "/health": .init(200, #"{"status":"ok"}"#),
      "/.well-known/omnigent.json": .init(200, manJSON),
      "/v1/me": .init(200), "/moved/v1/me": .init(302, "", "http://127.0.0.1:1/login"),
      "/bad/health": .init(302, "", "http://127.0.0.1:1/health"), "/desktop-open/ok": .init(204),
      "/desktop-open/bad": .init(200),
      "/desktop-open/redir": .init(302, "", "http://127.0.0.1:1/ok"),
    ])
    let prb = URLSessionLocalServerProbe()
    let expMan = LocalServerManifest(
      manifestVersion: 2, serverVersion: "1.2", serverName: "Lab", authMode: "none")
    let readyRes = await prb.probe(stub.url)
    let badRes = await prb.probe(stub.url.appending(path: "bad"))
    let inRes = await prb.signInProbe(stub.url, bearer: "token")
    let movRes = await prb.signInProbe(stub.url.appending(path: "moved"), bearer: nil)
    #expect(try !run.isLoopbackPortAvailable(stub.port))
    #expect(readyRes == .ready(expMan) && badRes == .rejected("/health returned HTTP 302"))
    #expect(inRes == .signedIn && movRes == .signInNeeded)
    let ack = LoopbackDeepLinkAcknowledger(timeout: 1)
    for (nonce, ok) in [("ok", true), ("bad", false), ("redir", false)] {
      let acked = try await ack.acknowledge(.init(port: stub.port, nonce: nonce))
      #expect(acked == ok)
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
      #"{"name":"C","executable":"\#(bin.path)","instanceTypes":["s","l"],"#
      + #""startArguments":["start"],"sshArguments":["ssh"],"hostCommand":["omni","host"],"#
      + #""loopbackHostCommand":["loc-h"],"management":{"stopArguments":["stop"],"#
      + #""extendArguments":["ext"],"extensionModes":["ov"],"inventory":{"#
      + #""statusArguments":["status"],"portHistory":{"relativePath":"ports.json","#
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
    #expect(extend.contains("unset CN") && extend.contains("'ext' 'ov'"))
    #expect(rep.status == "running" && rep.sshHostName == "b")
    #expect(rep.instance?.instanceType == "med")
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
    func status(_ state: String, id: String? = nil) -> FakeRunner.Behavior {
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
    let (hostID, srv) = (String(repeating: "a", count: 32), try url("https://example.org/service"))
    for bad in ["-Fconfig", "user@machine arg", "user@machine;echo", "user@@machine"] {
      #expect(throws: SSHHostConnection.Failure.self) {
        try SSHHostConnection(destination: bad, server: srv, installer: nil)
      }
    }
    let conn = try SSHHostConnection(destination: "editor@lab", server: srv, installer: nil)
    let termCmd = try conn.terminalCommand()
    let cbURL = try url(
      "https://example.org/oidc/v1/authorize?redirect_uri=http%3A%2F%2Flocalhost%3A8021%2Fcallback")
    let cbPort = try SSHHostConnection.callbackPort(for: cbURL, server: srv)
    #expect(termCmd.contains("editor@lab") && cbPort == 8021)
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
    let onID = SSHHostConnection.confirmedHost(in: daemonJSON("online"), server: srv)
    let offID = SSHHostConnection.confirmedHost(in: daemonJSON("offline"), server: srv)
    #expect(onID == hostID && offID == nil)
    let defs = try freshDefaults("trusted-ssh")
    let store = TrustedSSHHosts(defaults: defs)
    let loc = try url("http://localhost:6000/test")
    store.record(server: srv, hostID: hostID, destination: "lab")
    let row = try #require(store.records(for: srv).first)
    let before = store.permits(loc, for: row)
    store.setTrusted(true, for: row)
    let restored = TrustedSSHHosts(defaults: defs)
    let trustedLoc = restored.permits(loc, for: row) && !restored.permits(srv, for: row)
    restored.setTrusted(false, for: row)
    #expect(!before && trustedLoc && !restored.permits(loc, for: row))
  }
}
