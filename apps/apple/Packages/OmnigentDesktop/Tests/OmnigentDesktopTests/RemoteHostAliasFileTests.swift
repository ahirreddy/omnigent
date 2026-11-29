import Foundation
import Testing

@testable import OmnigentDesktop

struct RemoteHostAliasFileTests {
  @Test("Configured keys and SSH filenames are scoped to the provider's exact namespace")
  func sources() async throws {
    let manager = FileManager.default
    let temporary =
      ProcessInfo.processInfo.environment["TMPDIR"].map { URL(filePath: $0) }
      ?? manager.temporaryDirectory
    let home = temporary.appending(path: UUID().uuidString)
    let ssh = home.appending(path: ".ssh")
    try manager.createDirectory(at: ssh, withIntermediateDirectories: true)
    defer { do { try manager.removeItem(at: home) } catch { Issue.record("\(error)") } }
    let source = RemoteHostLauncher.AliasDiscovery(
      configPath: "client.toml", sshDirectory: ".ssh", prefix: "machine")
    #expect(source.isValid)
    let empty = try await source.configuredAliases(home: home) { _ in
      throw CocoaError(.fileReadCorruptFile)
    }
    #expect(empty.isEmpty)
    try Data("[instance]".utf8).write(to: home.appending(path: "client.toml"))
    let configured = try await source.configuredAliases(home: home) { _ in
      ["machine", "machine_a.b", "machine-known", "machines_other", "machine_bad/part"]
    }
    #expect(configured == ["machine.ssh", "machine_a.b.ssh", "machine-known.ssh"])
    await #expect(throws: CocoaError.self) {
      try await source.configuredAliases(home: home) { _ in throw CocoaError(.fileReadCorruptFile) }
    }
    for file in ["machine.ssh", "machine_a.b.ssh", "machineX.ssh", "other_a.ssh", "machine.log"] {
      try Data().write(to: ssh.appending(path: file))
    }
    let date = Date(timeIntervalSince1970: 123_456)
    try manager.setAttributes(
      [.modificationDate: date], ofItemAtPath: ssh.appending(path: "machine.ssh").path)
    let files = try await source.sshAliases(home: home)
    #expect(Set(files.keys) == ["machine.ssh", "machine_a.b.ssh"])
    #expect(files["machine.ssh"] == date)
    #expect(
      !RemoteHostLauncher.AliasDiscovery(
        configPath: "../file", sshDirectory: ".ssh", prefix: "machine"
      ).isValid)
  }
}
