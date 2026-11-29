import Foundation
import Testing

@testable import OmnigentDesktop

@Suite("Named host operations")
struct NamedHostOperationTests {
  @Test("Discovery, extend and restart use the same instance selector, including the default")
  func namedOperations() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let manager = FileManager.default
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    defer { do { try manager.removeItem(at: root) } catch { Issue.record("\(error)") } }
    let launcher = try installFixture(in: root)
    let known = try #require(try launcher.instanceNaming?.knownInstances(home: root))
    #expect(known.map(\.name) == ["", "one", "stopped"])
    #expect(known.map(\.hostname) == ["main", "one.example.test", ""])
    let server = try #require(URL(string: "https://one.example.test"))
    let restart = try launcher.terminalScript(
      instanceType: "small", server: server, instanceName: "one", restarting: true)
    let local = try #require(URL(string: "http://localhost:6767"))
    let connect = try launcher.terminalScript(instanceType: nil, server: local, connectOnly: true)
    #expect(connect.contains("local-host") && !restart.contains("local-host"))
    let extend = try launcher.extendScript(instanceName: "", mode: "overnight")
    #expect(throws: (any Error).self) {
      try launcher.extendScript(instanceName: "two", mode: "never")
    }
    #expect(throws: (any Error).self) {
      try launcher.extendScript(instanceName: "a/b", mode: "overnight")
    }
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
    #expect(try execute(restart, stopStatus: "3") == 3)
    #expect(try execute(restart) == 0)
    #expect(try execute(extend) == 0)
    #expect(
      try String(contentsOf: root.appending(path: "calls"), encoding: .utf8)
        == "stop  one\nstop  one\nstart small one\nssh -t one\nextend overnight unset\n")
  }

  @Test("Live status, standalone power and tools use the named instance")
  func liveManagement() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("\(error)") } }
    let launcher = try installFixture(in: root)
    let report = try await launcher.status(instanceName: "builder")
    #expect(report.status == "running" && report.sshHostName == "builder")
    #expect(report.instance?.instanceType == "medium")
    #expect(
      try RemoteHostLauncher.MachineStatus.decode(#"{"status":"terminated"}"#).instance == nil)
    #expect(throws: (any Error).self) { try RemoteHostLauncher.MachineStatus.decode("unavailable") }
    #expect(
      try launcher.startScript(instanceName: "builder", instanceType: "small").hasSuffix(
        "'start' 'small'"))
    #expect(throws: (any Error).self) {
      try launcher.startScript(instanceName: "builder", instanceType: "absent")
    }
    let stop = try launcher.stopScript(instanceName: "builder")
    let start = try launcher.startScript(instanceName: "builder")
    #expect(stop.hasSuffix("'stop'") && start.hasSuffix("'start'"))
    #expect(stop.contains("export COMPUTE_NAME='builder'") && !stop.contains("'ssh'"))
    #expect(try launcher.toolScript(instanceName: "", toolID: "shell").hasSuffix("'ssh' '-t'"))
    #expect(throws: (any Error).self) {
      try launcher.toolScript(instanceName: "x", toolID: "unknown")
    }
  }

  @Test("Port forwards bind loopback in the chosen direction, with history scoped to the instance")
  func forwarding() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("\(error)") } }
    let launcher = try installFixture(in: root)
    let direct = try launcher.forwardScript(
      instanceName: "node", local: 1, remote: 65535, reverse: false)
    #expect(
      direct.contains("export COMPUTE_NAME='node'")
        && direct.contains("mux -O forward '-L' '127.0.0.1:1:127.0.0.1:65535' localhost"))
    let reverse = try launcher.forwardScript(
      instanceName: "", local: 8080, remote: 80, reverse: true)
    #expect(
      reverse.contains("unset COMPUTE_NAME")
        && reverse.contains("mux -O forward '-R' '127.0.0.1:80:127.0.0.1:8080' localhost"))
    #expect(throws: (any Error).self) {
      try launcher.forwardScript(instanceName: "", local: 0, remote: 80, reverse: true)
    }
    let history = try #require(launcher.management?.inventory?.portHistory)
    #expect(try await history.mappings(for: "", home: root).isEmpty)
    let cache =
      #"{"instances":{"main":{"80":{"local_port":8080}},"machine_node":{"22":{"local_port":2222}}}}"#
    try Data(cache.utf8).write(to: root.appending(path: "ports.json"))
    #expect(try await history.mappings(for: "node", home: root).map(\.local) == [2222])
    #expect(try await history.mappings(for: "", home: root).map(\.remote) == [80])
  }

  @Test("Resource readings and confirmed preference values come from the provider")
  func tools() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("\(error)") } }
    let launcher = try installFixture(in: root)
    let readings = try await launcher.resources(instanceName: "node")
    #expect(readings.count == 1 && readings.first?.name == "CPU" && readings.first?.used == 12)
    #expect(try await launcher.preference("threshold", setting: "80") == "80")
    #expect(try await launcher.preference("threshold") == "80")
    await #expect(throws: (any Error).self) {
      try await launcher.preference("unknown", setting: "80")
    }
  }

  private func installFixture(in root: URL) throws -> RemoteHostLauncher {
    let manager = FileManager.default
    func directory(_ name: String) throws -> URL {
      let path = root.appending(path: name)
      try manager.createDirectory(at: path, withIntermediateDirectories: true)
      return path
    }
    for (dir, hostname) in [(".machines", "main"), (".machines-one", "one.example.test")] {
      try Data(hostname.utf8).write(to: directory(dir).appending(path: "hostname"))
    }
    try Data("east".utf8).write(to: directory(".machines-stopped").appending(path: "region"))
    _ = try directory(".machines-tools")
    let executable = root.appending(path: "compute")
    try writeExecutable(at: executable)
    let config: [String: Any] = [
      "name": "Compute", "executable": executable.path, "instanceTypes": ["small"],
      "startArguments": ["start"], "sshArguments": ["ssh"], "hostCommand": ["omni", "host"],
      "loopbackHostCommand": ["local-host"],
      "management": [
        "stopArguments": ["stop"], "extendArguments": ["extend"], "extensionModes": ["overnight"],
        "inventory": [
          "statusArguments": ["status"], "linuxResources": true,
          "preferences": ["arguments": ["setting"], "fields": ["threshold": "Threshold"]],
          "portHistory": [
            "relativePath": "ports.json", "defaultKey": "main", "namedPrefix": "machine_",
          ],
          "tools": [
            ["id": "shell", "title": "Shell", "arguments": ["ssh", "-t"]]
          ],
        ],
      ],
      "instanceNaming": [
        "environmentVariable": "COMPUTE_NAME", "directoryPrefix": ".machines",
        "hostnameFile": "hostname", "instanceMarkerFile": "region",
      ],
    ]
    try JSONSerialization.data(withJSONObject: config)
      .write(to: directory(".omnigent").appending(path: "host-launcher.json"))
    return try #require(try RemoteHostLauncher.load(home: root))
  }
  private func writeExecutable(at executable: URL) throws {
    try Data(
      """
      #!/bin/sh
      if [ "$1" = status ]; then
        echo 'Reading instance'
        echo "{\\"status\\":\\"running\\",\\"ssh_host_name\\":\\"$COMPUTE_NAME\\",\\"instance\\":{\\"instance_type\\":\\"medium\\"}}"
        exit 0
      fi
      if [ "$1" = setting ]; then
        file="$(dirname "$0")/preference"
        if [ "$#" = 3 ]; then echo "$3" > "$file"; else cat "$file"; fi
        exit $?
      fi
      if [ "$1" = ssh ] && [ "$2" = -T ]; then
        echo '[{"name":"CPU","used":12,"total":100}]'
        exit 0
      fi
      echo "$1 ${2-} ${COMPUTE_NAME-unset}" >> calls
      if [ "$1" = stop ]; then exit "$STOP_STATUS"; fi
      """.utf8
    ).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
  }
}
