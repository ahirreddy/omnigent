#if os(macOS)
  import Foundation
  import Network
  import OmnigentTestSupport
  import Testing

  @testable import OmnigentServices

  @MainActor @Suite struct PhoneRelayGatewayTests {
    @Test func policyAppliesOnlyToItsServerAndRequiresAValidHTTPSProxy() throws {
      let origin = "https://server.example"
      let entries = [origin: "https://proxy.example:8443"]
      let gateway = try #require(try PhoneRelayGateway.configured(for: origin, entries: entries))
      #expect(gateway.endpoint == .hostPort(host: "proxy.example", port: 8443))
      #expect(try PhoneRelayGateway.configured(for: origin + ":444", entries: entries) == nil)
      for invalid in [
        "http://proxy.example", "https://proxy.example/path", "https://proxy.example?o=12",
        "https://user@proxy.example", "https://127.0.0.1", "https://proxy.example:0",
      ] {
        #expect(throws: RelayError.invalidGateway) {
          try PhoneRelayGateway.configured(for: origin, entries: [origin: invalid])
        }
      }
      #expect(throws: RelayError.invalidGateway) {
        try PhoneRelayGateway.configured(for: origin, entries: [42])
      }
      let name = "ai.omnigent.tests." + UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: name))
      defer { defaults.removePersistentDomain(forName: name) }
      defaults.set(entries, forKey: PhoneRelayGateway.preference)
      #expect(try PhoneRelayGateway.managed(for: origin, defaults: defaults) == nil)
    }

    @Test func workspaceUpgradeRequiresTheNamedProtocolBeforeSendingPhoneData() {
      let handshake = PhoneRelayHandshake.workspace
      let request =
        "GET /.well-known/omnigent-phone-relay HTTP/1.1\r\nHost: server.example:443\r\nConnection: Upgrade\r\nUpgrade: omnigent-phone-relay/1\r\n\r\n"
      #expect(handshake.request(authority: "server.example:443") == Data(request.utf8))
      let accepted =
        "HTTP/1.1 101 Switching Protocols\r\nConnection: keep-alive, Upgrade\r\nUpgrade: omnigent-phone-relay/1"
      #expect(handshake.accepts(Data(accepted.utf8)))
      for invalid in [
        accepted.replacingOccurrences(of: "101", with: "200"),
        accepted.replacingOccurrences(of: "101", with: "403"),
        accepted.replacingOccurrences(of: "omnigent-phone-relay/1", with: "websocket"),
        accepted.replacingOccurrences(of: "keep-alive, Upgrade", with: "close"),
        accepted + "\r\nUpgrade: websocket",
        "HTTP/1.1 101 Switching Protocols",
      ] {
        #expect(!handshake.accepts(Data(invalid.utf8)))
      }
    }

    @Test(arguments: [200, 403, 407])
    func waitsForTheGatewayToAcceptTheSelectedAuthority(status: Int) async throws {
      let gateway = try await MockHTTPServer.start { _ in
        .complete(status: status, headers: [:], body: Data())
      }
      defer { gateway.stop() }
      let remote = NWConnection(
        host: .ipv4(.loopback), port: try #require(.init(rawValue: gateway.port)), using: .tcp)
      defer { remote.cancel() }
      remote.start(queue: .global())
      if status == 200 {
        try await PhoneRelayGateway.open(remote, authority: "server.example:8443")
      } else {
        await #expect(throws: RelayError.gatewayDenied) {
          try await PhoneRelayGateway.open(remote, authority: "server.example:8443")
        }
      }
      let request = try #require(gateway.requests.first)
      #expect(request.method == "CONNECT")
      #expect(request.target == "server.example:8443")
      #expect(request.headers == ["host": "server.example:8443"])
      #expect(request.body.isEmpty)
    }
  }
#endif
