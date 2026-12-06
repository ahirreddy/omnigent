import Foundation
import Network
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentServices

@Suite struct PhoneRelayRoutesTests {
  @Test func onlyThePairedOriginUsesTheProxyAndRequiresPairingOnRelaunch() async throws {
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
    #expect(routes.isPaired(serverURL: socket))
    #expect(!routes.requiresPairing(serverURL: server))
    #expect(!routes.isPaired(serverURL: other))

    for (url, proxied) in [(server, true), (other, false)] {
      let target = try #require(try PhoneRelayRoutes.Target(url))
      _ = try await routes.perform(to: target, held: false) { session in
        let proxies = session.configuration.proxyConfigurations
        #expect(proxies.count == (proxied ? 1 : 0))
        #expect(proxies.first?.allowFailover != true)
        return (Data(), URLResponse())
      }
    }

    try await expectDowngradeRejection(routes)

    let restored = PhoneRelayRoutes(defaults: defaults)
    #expect(restored.pairedServerURLs == [URL(string: "https://example.test")])
    #expect(restored.requiresPairing(serverURL: server))
    let token = HttpRequest(
      method: "POST", url: "https://example.test/token", headers: [], body: nil)
    let offline = TransportError.Offline(
      message: "Scan the Mac sharing code to reconnect to this server.")
    await #expect(throws: offline) {
      _ = try await URLSessionHttpTransport(routes: restored).send(request: token)
    }
    #expect(throws: offline) {
      _ = try URLSessionEventStreamTransport(routes: restored).startStream(
        request: token, sink: RecordingByteSink())
    }
    #expect(throws: offline) {
      let request = HttpRequest(method: "GET", url: socket.absoluteString, headers: [], body: nil)
      _ = try URLSessionWebSocketTransport(routes: restored).startSocket(
        request: request, sink: RecordingMessageSink())
    }

    try restored.install(link)
    restored.disconnect(serverURL: socket)
    #expect(restored.requiresPairing(serverURL: server))
    restored.forget(serverURL: server)
    #expect(PhoneRelayRoutes(defaults: defaults).pairedServerURLs.isEmpty)
  }

  @Test func workspacePairingBlocksDirectTransportAndRevokesOldLinks() async throws {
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
    let request = HttpRequest(method: "GET", url: server.absoluteString, headers: [], body: nil)
    await #expect(
      throws: TransportError.Offline(
        message: "Open the paired Mac workspace to use its signed-in session.")
    ) {
      _ = try await URLSessionHttpTransport(routes: routes).send(request: request)
    }
    let replacement = try link()
    try routes.install(replacement)
    let revoked = TransportError.Offline(message: "Scan the Mac sharing code to reconnect.")
    await #expect(throws: revoked) {
      _ = try await routes.workspaceRequest(.sessions, through: original)
    }
    routes.disconnect(serverURL: server)
    await #expect(throws: revoked) {
      _ = try await routes.workspaceRequest(.sessions, through: replacement)
    }
  }

  private func expectDowngradeRejection(_ routes: PhoneRelayRoutes) async throws {
    let tlsRequired = TransportError.Tls(
      message: "This paired server requires a secure connection.")
    for url in ["http://example.test:80/v1/token", "ws://example.test/updates"] {
      let request = HttpRequest(method: "GET", url: url, headers: [], body: nil)
      await #expect(throws: tlsRequired) {
        _ = try await URLSessionHttpTransport(routes: routes).send(request: request)
      }
    }

    let dotted = HttpRequest(
      method: "GET", url: "https://example.test./token", headers: [], body: nil)
    await #expect(
      throws: TransportError.Tls(message: "Use the server name from the Mac sharing code.")
    ) {
      _ = try await URLSessionHttpTransport(routes: routes).send(request: dotted)
    }
  }

  @Test func selectingAndDisconnectingCancelWorkAlreadyRunningAtThatOrigin() async throws {
    let suite = "phone-relay-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let routes = PhoneRelayRoutes(defaults: defaults)
    let server = try #require(URL(string: "https://example.test"))
    let link = try PhoneRelayLink(
      serverURL: server, host: "relay.local", port: 4321, key: Data(repeating: 1, count: 32))
    let target = try #require(try PhoneRelayRoutes.Target(server))
    for paired in [false, true] {
      let (started, signal) = AsyncStream.makeStream(of: Bool.self)
      let running = Task {
        try await routes.perform(to: target, held: true) { _ in
          signal.yield(true)
          signal.finish()
          try await Task.sleep(for: .seconds(10))
          return (Data(), URLResponse())
        }
      }
      for await _ in started { break }
      if paired { routes.disconnect(serverURL: server) } else { try routes.install(link) }
      await #expect(throws: CancellationError.self) { _ = try await running.value }
    }
  }

  @Test func aCompletedResponseCannotOutliveItsSharingSession() async throws {
    let suite = "phone-relay-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let routes = PhoneRelayRoutes(defaults: defaults)
    let server = try #require(URL(string: "https://example.test"))
    let target = try #require(try PhoneRelayRoutes.Target(server))
    try routes.install(
      PhoneRelayLink(
        serverURL: server, host: "desk.local", port: 4321,
        key: PhoneRelayLink.generateKey()))
    await #expect(throws: CancellationError.self) {
      _ = try await routes.perform(to: target, held: false) { _ in
        routes.disconnect(serverURL: server)
        return (Data("old session".utf8), URLResponse())
      }
    }
  }
}
