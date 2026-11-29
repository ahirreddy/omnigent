import Foundation
import Testing

@testable import OmnigentDesktop

@MainActor
@Suite("SSH host setup and preview trust")
struct SSHHostConnectionTests {
  private let host = String(repeating: "a", count: 32)

  @Test("SSH options, remote shell syntax and a laptop-only server cannot become a connection")
  func validatesTargets() async throws {
    let server = try #require(URL(string: "https://example.org/service"))
    for target in ["-Fconfig", "user@machine arg", "user@machine;echo", "user@@machine"] {
      #expect(throws: SSHHostConnection.Failure.self) {
        try SSHHostConnection(destination: target, server: server, installer: nil)
      }
    }
    let local = try #require(URL(string: "http://localhost:8000"))
    #expect(throws: SSHHostConnection.Failure.self) {
      try SSHHostConnection(destination: "lab", server: local, installer: nil)
    }
    let connection = try SSHHostConnection(
      destination: "editor@lab", server: server, installer: nil)
    #expect(try connection.terminalCommand().contains("editor@lab"))
    await connection.finish()
  }

  @Test("Only the selected server or its workspace sign-in can use the callback forward")
  func restrictsLoginLinks() throws {
    let server = try #require(URL(string: "https://example.org/service"))
    let device = try #require(URL(string: "https://example.org/login/device"))
    #expect(try SSHHostConnection.callbackPort(for: device, server: server) == nil)
    let valid = try #require(
      URL(
        string:
          "https://example.org/oidc/v1/authorize?redirect_uri=http%3A%2F%2Flocalhost%3A8021%2Fcallback"
      ))
    #expect(try SSHHostConnection.callbackPort(for: valid, server: server) == 8021)
    for text in [
      "https://other.example/sign-in",
      "https://example.org/oidc/v1/authorize?redirect_uri=http://localhost:1",
      "https://example.org/oidc/v1/authorize?redirect_uri=http://other.example:8020",
    ] {
      let url = try #require(URL(string: text))
      #expect(throws: SSHHostConnection.Failure.self) {
        try SSHHostConnection.callbackPort(for: url, server: server)
      }
    }
  }

  @Test("A host must be online on the right server before its identity is saved")
  func confirmsServerIdentity() throws {
    let server = try #require(URL(string: "https://example.org/service"))
    let record: [String: Any] = [
      "mode": "server", "process": "online", "host_status": "online", "host_id": host,
      "target": server.absoluteString, "server_url": server.absoluteString,
    ]
    func read(_ rows: [[String: Any]], for selected: URL? = nil) throws -> String? {
      let data = try JSONSerialization.data(withJSONObject: ["daemons": rows])
      return SSHHostConnection.confirmedHost(
        in: Data("Selected server\n".utf8) + data, server: selected ?? server)
    }
    #expect(try read([record]) == host)
    let selected = try #require(URL(string: "https://example.org/service?o=7"))
    let matching = record.merging(["target": selected.absoluteString]) { _, value in value }
    #expect(try read([matching], for: selected) == host)
    let mismatch = record.merging(["target": "https://example.org/service?o=8"]) { _, value in value
    }
    #expect(try read([mismatch], for: selected) == nil)
    #expect(try read([record, record]) == nil)
    #expect(try read([record.merging(["host_status": "offline"]) { _, value in value }]) == nil)
    #expect(
      try read([record.merging(["target": "https://example.org/other"]) { _, value in value }])
        == nil)
  }

  @Test("A grant belongs to one server and alias, survives relaunch and is revoked immediately")
  func grantsAndRevocation() throws {
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let store = TrustedSSHHosts(defaults: defaults)
    let server = try #require(URL(string: "https://example.org/service"))
    let other = try #require(URL(string: "https://example.org/other"))
    let local = try #require(URL(string: "http://localhost:6000/test"))
    store.record(server: server, hostID: host, destination: "lab")
    store.record(server: other, hostID: host, destination: "other")
    let row = try #require(store.records(for: server).first)
    #expect(!store.permits(local, for: row))
    store.setTrusted(true, for: row)
    let restored = TrustedSSHHosts(defaults: defaults)
    #expect(restored.permits(local, for: row))
    #expect(!restored.permits(server, for: row))
    #expect(!restored.permits(local, for: try #require(restored.records.last)))
    restored.setTrusted(false, for: row)
    #expect(!restored.permits(local, for: row))
    restored.record(server: server, hostID: host, destination: "new-alias")
    restored.setTrusted(true, for: row)
    #expect(!restored.permits(local, for: row))
    restored.forget(try #require(restored.records.first))
    #expect(restored.records.count == 1)
  }
}
