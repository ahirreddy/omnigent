import Foundation
import Testing

@testable import OmnigentPlatform

@Suite struct PhoneRelayLinkTests {
  private typealias Link = PhoneRelayLink
  private let key = Data(repeating: 0x4a, count: 32)
  private func parse(_ raw: String) throws -> URL { try #require(URL(string: raw)) }
  private func make(
    _ raw: String = "https://server.example/team?o=12345", host: String = "mac.local",
    port: UInt16 = 4433, key: Data? = nil, shared: Bool = false, nearby: UUID? = nil
  ) throws -> Link {
    try Link(
      serverURL: try parse(raw), host: host, port: port, key: key ?? self.key,
      sharesAccount: shared, nearbyID: nearby)
  }

  @Test func pairingAndValidation() throws {
    let link = try make()
    let scan = try Link(scanned: link.qrText)
    let (keyOne, keyTwo) = try (Link.generateKey(), Link.generateKey())
    _ = scan.tlsOptions()
    #expect(scan == link && scan.serverURL.path == "/team" && scan.serverURL.query == "o=12345")
    #expect(!String(describing: scan).contains(link.qrText))
    #expect(!String(reflecting: scan).contains(key.base64EncodedString()))
    #expect(keyOne.count == 32 && keyTwo != keyOne)
    let pick = Link.preferredLANAddress
    let host = try #require(pick(["127.0.0.1", "192.0.2.2", "192.168.10.2", "fd12::2"]))
    let svc = UUID()
    let offer = try make(host: host, port: 4321, shared: true, nearby: svc)
    let lan = try make(host: host, port: 4321, shared: true)
    let (scanOffer, scanLAN) = try (Link(scanned: offer.qrText), Link(scanned: lan.qrText))
    #expect(host == "192.168.10.2" && pick(["fe80::1", "fd12::2"]) == "fd12::2")
    #expect(pick(["mac.local", "2001:db8::1"]) == nil && scanOffer == offer)
    #expect(scanOffer.nearbyID == svc && scanLAN == lan && scanLAN.nearbyID == nil && lan != offer)
    #expect(throws: Link.LinkError.invalidLink) { try make(nearby: svc) }
    for peer in ["192.168.10.2", "10.0.0.4", "172.31.20.5", "fd12::2", "Desk-1.local"] {
      let valid = try make(host: peer, port: 1234)
      #expect(try Link(scanned: valid.qrText) == valid)
    }
    for peer in [
      "127.0.0.1", "0.0.0.0", "2001:db8::1", "host.example", "foo..local", "sneaky.local/path",
      "-a.local", "fd00::1%en0",
    ] { #expect(throws: Link.LinkError.self) { try make(host: peer, port: 1234) } }
    for badHost in [
      "localhost", "127.0.0.1", "127.1", "2130706433", "0177.0.0.1", "0x7f.0x1", "[::1]",
      "[::ffff:127.0.0.1]", "server", "server.LOCAL", "v4.localhost", "localhost.localdomain",
      "server.local.", "server..example",
    ] {
      let tgt = try parse("https://" + badHost)
      #expect(!Link.supportsUpstream(tgt))
      #expect(throws: Link.LinkError.unsupportedServer) {
        try make("https://" + badHost, port: 443)
      }
    }
    let badTails = ["/?code=a", "/#f", "/?o=", "/?o=a", "/?o=1&code=a", "/?o=1&o=2"]
    for raw in ["http://server.example", "https://u@server.example"]
      + badTails.map({ "https://server.example" + $0 })
    { #expect(throws: Link.LinkError.self) { try make(raw, port: 443) } }
    #expect(throws: Link.LinkError.self) { try make(port: 443, key: Data()) }
    for raw in ["omnigent:pair?v=1", Link.qrPrefix + "?", String(repeating: "A", count: 2049)] {
      #expect(throws: Link.LinkError.self) { try Link(scanned: raw) }
    }
    for (raw, exp) in [
      ("https://SERVER.example:443/a", "https://server.example"),
      ("wss://server.example/ws", "https://server.example"),
      ("wss://[fd00::1]:8443/live", "https://[fd00::1]:8443"), ("http://server.example", nil),
    ] { #expect(Link.origin(for: try parse(raw)) == exp) }
  }
}
