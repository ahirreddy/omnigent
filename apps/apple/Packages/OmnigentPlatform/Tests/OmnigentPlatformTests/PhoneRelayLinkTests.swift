import Foundation
import Testing

@testable import OmnigentPlatform

@Suite("Phone relay pairing")
struct PhoneRelayLinkTests {
  private let server = URL(string: "https://server.example/team?o=12345")!
  private let key = Data(repeating: 0x4a, count: 32)

  @Test("Camera codes round-trip the selected service and session key")
  func roundTrip() throws {
    let link = try PhoneRelayLink(serverURL: server, host: "mac.local", port: 4433, key: key)
    let scanned = try PhoneRelayLink(scanned: link.qrText)
    #expect(scanned == link)
    #expect(scanned.serverURL.path == "/team")
    #expect(scanned.serverURL.query == "o=12345")
    #expect(!String(describing: scanned).contains(link.qrText))
    #expect(!String(reflecting: scanned).contains(key.base64EncodedString()))
    let firstKey = try PhoneRelayLink.generateKey()
    #expect(firstKey.count == 32)
    #expect(try PhoneRelayLink.generateKey() != firstKey)
    _ = scanned.tlsOptions()
  }

  @Test func workspaceCodeUsesTheFirstEligibleInterfaceAddress() throws {
    let addresses = ["127.0.0.1", "192.0.2.2", "192.168.10.2", "fd12::2"]
    let host = try #require(PhoneRelayLink.preferredLANAddress(in: addresses))
    #expect(host == "192.168.10.2")
    let link = try PhoneRelayLink(
      serverURL: server, host: host, port: 4321, key: key, sharesAccount: true)
    #expect(try PhoneRelayLink(scanned: link.qrText) == link)
    #expect(PhoneRelayLink.preferredLANAddress(in: ["fe80::1", "fd12::2"]) == "fd12::2")
    #expect(PhoneRelayLink.preferredLANAddress(in: ["mac.local", "2001:db8::1"]) == nil)
  }

  @Test func nearbyServiceIsScopedToOneWorkspaceInvitation() throws {
    let service = UUID()
    let offer = try PhoneRelayLink(
      serverURL: server, host: "mac.local", port: 4433, key: key,
      sharesAccount: true, nearbyID: service)
    let scanned = try PhoneRelayLink(scanned: offer.qrText)
    #expect(scanned == offer)
    #expect(scanned.nearbyID == service)
    let lan = try PhoneRelayLink(
      serverURL: server, host: "mac.local", port: 4433, key: key, sharesAccount: true)
    #expect(try PhoneRelayLink(scanned: lan.qrText).nearbyID == nil)
    #expect(lan != offer)
    #expect(throws: PhoneRelayLink.LinkError.invalidLink) {
      try PhoneRelayLink(
        serverURL: server, host: "mac.local", port: 4433, key: key, nearbyID: service)
    }
  }

  @Test(arguments: [
    "127.0.0.1", "0.0.0.0", "2001:db8::1", "host.example", "foo..local",
    "sneaky.local/path", "-a.local", "fd00::1%en0",
  ])
  func rejectsInvalidPeer(_ host: String) {
    #expect(throws: PhoneRelayLink.LinkError.self) {
      try PhoneRelayLink(serverURL: server, host: host, port: 1234, key: key)
    }
  }

  @Test(arguments: ["192.168.10.2", "10.0.0.4", "172.31.20.5", "fd12::2", "Desk-1.local"])
  func acceptsLANPeer(_ host: String) throws {
    let link = try PhoneRelayLink(serverURL: server, host: host, port: 1234, key: key)
    #expect(try PhoneRelayLink(scanned: link.qrText) == link)
  }

  @Test(arguments: [
    "localhost", "127.0.0.1", "127.1", "2130706433", "0177.0.0.1", "0x7f.0x1",
    "[::1]", "[::ffff:127.0.0.1]", "server", "server.LOCAL", "v4.localhost",
    "localhost.localdomain", "server.local.", "server..example",
  ])
  func rejectsUpstreamsThatMayBypassTheProxy(_ host: String) throws {
    let url = try #require(URL(string: "https://" + host))
    #expect(!PhoneRelayLink.supportsUpstream(url))
    #expect(throws: PhoneRelayLink.LinkError.unsupportedServer) {
      try PhoneRelayLink(serverURL: url, host: "mac.local", port: 443, key: key)
    }
  }

  @Test("Only a secure upstream and a complete pairing secret are accepted")
  func invalidOffers() throws {
    for raw in [
      "http://server.example", "https://user@server.example",
      "https://server.example/?code=sample", "https://server.example/#frag",
      "https://server.example/?o=", "https://server.example/?o=sample",
      "https://server.example/?o=123&code=sample", "https://server.example/?o=12&o=34",
    ] {
      let url = try #require(URL(string: raw))
      #expect(throws: PhoneRelayLink.LinkError.self) {
        try PhoneRelayLink(serverURL: url, host: "mac.local", port: 443, key: key)
      }
    }
    #expect(throws: PhoneRelayLink.LinkError.self) {
      try PhoneRelayLink(serverURL: server, host: "mac.local", port: 443, key: Data())
    }
    for raw in [
      "omnigent:pair?v=1", PhoneRelayLink.qrPrefix + "?", String(repeating: "A", count: 2049),
    ] {
      #expect(throws: PhoneRelayLink.LinkError.self) { try PhoneRelayLink(scanned: raw) }
    }
  }

  @Test("HTTP and WebSocket transports agree on the same secure origin")
  func origin() throws {
    for raw in ["https://SERVER.example:443/a", "wss://server.example/ws"] {
      let url = try #require(URL(string: raw))
      #expect(PhoneRelayLink.origin(for: url) == "https://server.example")
    }
    let custom = try #require(URL(string: "wss://[fd00::1]:8443/live"))
    #expect(PhoneRelayLink.origin(for: custom) == "https://[fd00::1]:8443")
    let cleartext = try #require(URL(string: "http://server.example"))
    #expect(PhoneRelayLink.origin(for: cleartext) == nil)
  }
}
