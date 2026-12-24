import Foundation
import Network
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentServices

@Suite struct PhoneRelayRoutesTests {
  @Test func pairedOriginUsesProxyRejectsDowngradeAndRequiresPairingOnRelaunch() async throws {
    let suite = "phone-relay-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let routes = PhoneRelayRoutes(defaults: defaults)
    let server = try #require(URL(string: "https://Example.test:443/mount?o=12345"))
    let socket = try #require(URL(string: "wss://example.test/updates"))
    let other = try #require(URL(string: "https://example.test:8443"))
    let link = try PhoneRelayLink(
      serverURL: server, host: "relay.local", port: 4321, key: Data(repeating: 1, count: 32))
    try routes.install(link)
    #expect(routes.isPaired(serverURL: socket) && !routes.isPaired(serverURL: other))

    for (url, proxied) in [(server, true), (other, false)] {
      let target = try #require(try PhoneRelayRoutes.Target(url))
      _ = try await routes.perform(to: target, held: false) { session in
        #expect(session.configuration.proxyConfigurations.count == (proxied ? 1 : 0))
        return (Data(), URLResponse())
      }
    }

    let downgrade = HttpRequest(
      method: "GET", url: "http://example.test:80/v1/token", headers: [], body: nil)
    await #expect(
      throws: TransportError.Tls(message: "This paired server requires a secure connection.")
    ) { _ = try await URLSessionHttpTransport(routes: routes).send(request: downgrade) }

    let restored = PhoneRelayRoutes(defaults: defaults)
    #expect(restored.requiresPairing(serverURL: server))
    let token = HttpRequest(
      method: "POST", url: "https://example.test/token", headers: [], body: nil)
    await #expect(
      throws: TransportError.Offline(
        message: "Scan the Mac sharing code to reconnect to this server.")
    ) { _ = try await URLSessionHttpTransport(routes: restored).send(request: token) }

    restored.forget(serverURL: server)
    #expect(PhoneRelayRoutes(defaults: defaults).pairedServerURLs.isEmpty)
  }

  @Test func workspacePairingBlocksDirectAndOutsideOriginAndRevokesOldLinks() async throws {
    let suite = "paired-workspace-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let routes = PhoneRelayRoutes(defaults: defaults)
    let server = try #require(URL(string: "https://example.test"))
    func link() throws -> PhoneRelayLink {
      try PhoneRelayLink(
        serverURL: server, host: "desk.local", port: 4321,
        key: PhoneRelayLink.generateKey(), sharesAccount: true)
    }
    let original = try link()
    try routes.install(original)
    await #expect(
      throws: TransportError.Offline(
        message: "Open the paired Mac workspace to use its signed-in session.")
    ) {
      _ = try await URLSessionHttpTransport(routes: routes).send(
        request: .init(method: "GET", url: server.absoluteString, headers: [], body: nil))
    }

    let http = URLSessionHttpTransport(pairedWorkspace: original, routes: routes)
    let outsideError = TransportError.Other(
      message: PairedTransportError.invalidRequest.localizedDescription)
    await #expect(throws: outsideError) {
      try await http.send(
        request: .init(method: "GET", url: "https://other.test/v1/sessions", headers: [], body: nil))
    }

    try routes.install(try link())
    await #expect(
      throws: TransportError.Offline(message: "Scan the Mac sharing code to reconnect.")
    ) { _ = try await routes.workspaceRequest(.sessions, through: original) }
  }

  @Test func routeChangesCancelInFlightAndStaleWork() async throws {
    let suite = "phone-relay-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let routes = PhoneRelayRoutes(defaults: defaults)
    let server = try #require(URL(string: "https://example.test"))
    let target = try #require(try PhoneRelayRoutes.Target(server))
    try routes.install(
      PhoneRelayLink(
        serverURL: server, host: "desk.local", port: 4321, key: PhoneRelayLink.generateKey()))
    await #expect(throws: CancellationError.self) {
      _ = try await routes.perform(to: target, held: false) { _ in
        routes.disconnect(serverURL: server)
        return (Data("stale".utf8), URLResponse())
      }
    }
  }
}
