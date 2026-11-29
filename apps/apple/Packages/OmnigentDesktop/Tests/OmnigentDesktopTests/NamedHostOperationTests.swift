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
    #expect(known.map(\.name) == ["", "one"])
    #expect(known.map(\.hostname) == ["main", "one.example.test"])
    let server = try #require(URL(string: "https://one.example.test"))
    let restart = try launcher.terminalScript(
      instanceType: "small", server: server, instanceName: "one", restarting: true)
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
    _ = try directory(".machines-tools")
    let executable = root.appending(path: "compute")
    try Data(
      """
      #!/bin/sh
      echo "$1 ${2-} ${COMPUTE_NAME-unset}" >> calls
      if [ "$1" = stop ]; then exit "$STOP_STATUS"; fi
      """.utf8
    ).write(to: executable)
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let config: [String: Any] = [
      "name": "Compute", "executable": executable.path, "instanceTypes": ["small"],
      "startArguments": ["start"], "sshArguments": ["ssh"], "hostCommand": ["omni", "host"],
      "management": [
        "stopArguments": ["stop"], "extendArguments": ["extend"], "extensionModes": ["overnight"],
      ],
      "instanceNaming": [
        "environmentVariable": "COMPUTE_NAME", "directoryPrefix": ".machines",
        "hostnameFile": "hostname",
      ],
    ]
    try JSONSerialization.data(withJSONObject: config)
      .write(to: directory(".omnigent").appending(path: "host-launcher.json"))
    return try #require(try RemoteHostLauncher.load(home: root))
  }
}
