#if os(macOS)
  import Foundation
  import Network
  import OmnigentPlatform
  @testable import OmnigentTestSupport
  import Synchronization
  import Testing

  @testable import OmnigentServices

  @MainActor @Suite struct MacPhoneRelayTests {
    @Test func listenerUsesAnAvailableLANWhenTheDefaultRouteIsATunnel() {
      #expect(MacPhoneRelay.listenerInterfaceIndex(in: [.other, .wifi]) == 1)
      #expect(MacPhoneRelay.listenerInterfaceIndex(in: [.wiredEthernet, .wifi]) == 0)
      #expect(MacPhoneRelay.listenerInterfaceIndex(in: [.loopback, .other, .cellular]) == nil)
      #expect(MacPhoneRelay.listenerInterfaceIndex(in: []) == nil)
    }

    @Test func removingGatewayPolicyStopsSharingAndRevokesTheScannedCode() async throws {
      let server = try #require(URL(string: "https://server.example"))
      let enabled = Mutex(true)
      let relay = MacPhoneRelay(loopback: true) { origin in
        guard enabled.withLock({ $0 }) else { return nil }
        return try PhoneRelayGateway.configured(
          for: origin, entries: ["https://server.example": "https://gateway.example"])
      }
      defer { relay.stop() }
      _ = try await start(relay, server)
      enabled.withLock { $0 = false }
      let timeout = ContinuousClock.now + .seconds(5)
      while relay.link != nil, ContinuousClock.now < timeout {
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(relay.link == nil)
      #expect(relay.errorMessage == RelayError.gatewayChanged.localizedDescription)
    }

    @Test func serverConnectionUsesTheMacRouteToTheSelectedHost() throws {
      let url = try #require(URL(string: "https://server.example:8443/app"))
      let target = try PhoneRelayTarget(url) { _ in nil }
      let connection = target.connection()
      defer { connection.cancel() }
      #expect(connection.endpoint == .hostPort(host: "server.example", port: 8443))
      #expect(connection.parameters.requiredInterface == nil)
      #expect(connection.parameters.requiredInterfaceType == NWParameters.tcp.requiredInterfaceType)
      #expect(connection.parameters.prohibitedInterfaceTypes?.isEmpty != false)
    }

    @Test func strictConnectAcceptsOnlyTheConfiguredAuthority() throws {
      let target = try PhoneRelayTarget(#require(URL(string: "https://example.com/chat")))
      let good = "CONNECT EXAMPLE.COM:443 HTTP/1.1\r\nHost: example.com:443"
      #expect(target.permits(head: Data(good.utf8)))
      for invalid in [
        good.replacingOccurrences(of: "EXAMPLE.COM:443", with: "example.com:444"),
        good.replacingOccurrences(of: "EXAMPLE.COM:443", with: "other.example.com:443"),
        good.replacingOccurrences(of: "EXAMPLE.COM:443", with: "example.com:443/path"),
        good.replacingOccurrences(of: "HTTP/1.1", with: "HTTP/1.0"),
        good.replacingOccurrences(of: "CONNECT ", with: "GET "),
        good.replacingOccurrences(of: "Host:", with: " Host:"),
        good + "\r\nHost: example.com:443", good + "\r\nTransfer-Encoding: chunked",
        good + "\r\nContent-Length: 0", good + "\r\nAuthorization: sample",
        good + "\r\nX-Name: value\nSmuggled: field",
      ] {
        #expect(!target.permits(head: Data(invalid.utf8)))
      }
      let ipv6 = try PhoneRelayTarget(#require(URL(string: "https://[::1]:8443")))
      #expect(ipv6.permits(head: Data("CONNECT [::1]:8443 HTTP/1.1\r\nHost: [::1]:8443".utf8)))
    }

    @Test func pairedClientForwardsOnlyItsConfiguredServerAndRotationDisconnectsIt() async throws {
      let body = Data((0..<120_000).map { UInt8(truncatingIfNeeded: $0) })
      let parameters = NWParameters.tcp
      parameters.requiredInterfaceType = .loopback
      let listener = try NWListener(using: parameters)
      defer { listener.cancel() }
      let received = Mutex(0)
      let queue = DispatchQueue(label: "test.phone-relay.echo")
      let port = try await ListenerStart.start(listener, queue: queue) { connection in
        connection.start(queue: queue)
        Self.echo(connection) { count in received.withLock { $0 += count } }
      }
      let serverURL = try #require(URL(string: "https://server.example:\(port)"))
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      let link = try await start(relay, serverURL)
      let wrongKey = try PhoneRelayLink(
        serverURL: serverURL, host: link.host, port: link.port, key: PhoneRelayLink.generateKey())
      await #expect(throws: NWError.self) { try await self.connected(wrongKey).cancel() }

      let authority = "server.example:\(port)"
      try await verifyRejectedRequests(link)
      #expect(received.withLock { $0 } == 0)

      let client = try await connected(link)
      defer { client.cancel() }
      // Fragment the CONNECT header and pipeline origin bytes in the same final write.
      try await send(Data("CON".utf8), to: client)
      let header = "NECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n\r\n"
      let hello = RelayHelloFixture.record(RelayHelloFixture.handshake(for: "server.example"))
      try await send(Data(header.utf8) + hello.prefix(4), to: client)
      try await send(hello.dropFirst(4) + body, to: client)
      let response = try await read(from: client, until: body)
      #expect(response == Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8) + hello + body)
      #expect(received.withLock { $0 } == hello.count + body.count)

      try await verifyRotationAndStop(relay, serverURL: serverURL, link: link, authority: authority)
    }

    private func verifyRotationAndStop(
      _ relay: MacPhoneRelay, serverURL: URL, link: PhoneRelayLink, authority: String
    ) async throws {
      let held = try await connected(link)
      defer { held.cancel() }
      let tunnelHead = "CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n\r\n"
      try await send(Data(tunnelHead.utf8), to: held)
      let accepted = try await read(from: held, until: Data("\r\n\r\n".utf8))
      #expect(accepted.starts(with: Data("HTTP/1.1 200".utf8)))
      let beforeRotation = ContinuousClock.now
      let rotated = try await start(relay, serverURL)
      #expect(rotated.key != link.key)
      do { #expect(try await receive(held).isEmpty) } catch is NWError {
        // Cancelling the live tunnel can surface as a reset or an orderly EOF.
      }
      #expect(ContinuousClock.now - beforeRotation < .seconds(2))
      let oldKey = try PhoneRelayLink(
        serverURL: serverURL, host: rotated.host, port: rotated.port, key: link.key)
      await #expect(throws: NWError.self) { try await self.connected(oldKey).cancel() }
      let fresh = try await connected(rotated)
      defer { fresh.cancel() }
      try await verifyStopClosesTunnel(relay, fresh, head: tunnelHead)
      #expect(relay.link == nil)
      #expect(!relay.isStarting)
    }

    private nonisolated static func echo(
      _ connection: NWConnection, onBytes: @escaping @Sendable (Int) -> Void
    ) {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { data, _, eof, error in
        guard error == nil, let data, !data.isEmpty else {
          connection.cancel()
          return
        }
        onBytes(data.count)
        connection.send(
          content: data,
          completion: .contentProcessed { error in
            if eof || error != nil {
              connection.cancel()
            } else {
              echo(connection, onBytes: onBytes)
            }
          })
      }
    }

    private func verifyStopClosesTunnel(
      _ relay: MacPhoneRelay, _ client: NWConnection, head: String
    ) async throws {
      try await send(Data(head.utf8), to: client)
      let reply = try await read(from: client, until: Data("\r\n\r\n".utf8))
      #expect(reply.starts(with: Data("HTTP/1.1 200".utf8)))
      let beforeStop = ContinuousClock.now
      relay.stop()
      do { #expect(try await receive(client).isEmpty) } catch is NWError {
        // Either a reset or EOF closes an established tunnel.
      }
      #expect(ContinuousClock.now - beforeStop < .seconds(2))
    }

    private func verifyRejectedRequests(_ link: PhoneRelayLink) async throws {
      let blocked = try await connected(link)
      defer { blocked.cancel() }
      try await send(
        Data("CONNECT other.example:443 HTTP/1.1\r\nHost: other.example:443\r\n\r\n".utf8),
        to: blocked)
      let denial = try await read(from: blocked, until: Data("\r\n\r\n".utf8))
      #expect(denial.starts(with: Data("HTTP/1.1 403".utf8)))
      let wrongName = try await connected(link)
      defer { wrongName.cancel() }
      let authority = "server.example:\(try #require(link.serverURL.port))"
      let request = "CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n\r\n"
      try await send(Data(request.utf8), to: wrongName)
      let accepted = try await read(from: wrongName, until: Data("\r\n\r\n".utf8))
      #expect(accepted.starts(with: Data("HTTP/1.1 200".utf8)))
      let hello = RelayHelloFixture.record(RelayHelloFixture.handshake(for: "other.example"))
      try await send(hello, to: wrongName)
      do { #expect(try await receive(wrongName).isEmpty) } catch is NWError {
        // The invalid TLS name can close the connection with a reset.
      }

      let oversized = try await connected(link)
      defer { oversized.cancel() }
      try await send(Data(repeating: 65, count: 8192), to: oversized)
      let malformed = try await read(from: oversized, until: Data("\r\n\r\n".utf8))
      #expect(malformed.starts(with: Data("HTTP/1.1 400".utf8)))
    }

    func start(
      _ relay: MacPhoneRelay, _ url: URL, workspace: MacPhoneRelay.Workspace? = nil
    ) async throws -> PhoneRelayLink {
      try relay.start(serverURL: url, workspace: workspace)
      let timeout = ContinuousClock.now + .seconds(4)
      while relay.isStarting, ContinuousClock.now < timeout {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(relay.errorMessage == nil)
      return try #require(relay.link)
    }

    private func connected(_ link: PhoneRelayLink) async throws -> NWConnection {
      let parameters = NWParameters(tls: link.tlsOptions(), tcp: NWProtocolTCP.Options())
      parameters.requiredInterfaceType = .loopback
      let connection = NWConnection(
        host: .ipv4(.loopback), port: try #require(.init(rawValue: link.port)), using: parameters)
      let queue = DispatchQueue(label: "ai.omnigent.test.phone-relay")
      queue.asyncAfter(deadline: .now() + 5) { [weak connection] in connection?.forceCancel() }
      let once = Mutex(false)
      return try await withCheckedThrowingContinuation { continuation in
        connection.stateUpdateHandler = { state in
          let result: Result<NWConnection, NWError>
          switch state {
          case .ready: result = .success(connection)
          case .waiting(let error), .failed(let error): result = .failure(error)
          case .cancelled: result = .failure(.posix(.ECANCELED))
          default: return
          }
          guard
            once.withLock({
              if $0 { return false }
              $0 = true
              return true
            })
          else { return }
          connection.stateUpdateHandler = nil
          if case .failure = result { connection.cancel() }
          continuation.resume(with: result)
        }
        connection.start(queue: queue)
      }
    }

    private func send(_ data: Data, to connection: NWConnection) async throws {
      try await withCheckedThrowingContinuation { continuation in
        connection.send(content: data, completion: .contentProcessed(continuation.resumeOnSend))
      }
    }

    private func read(from client: NWConnection, until marker: Data) async throws -> Data {
      var result = Data()
      while !result.contains(marker), result.count < 256 * 1024 {
        let chunk = try await receive(client)
        if chunk.isEmpty { break }
        result.append(chunk)
      }
      return result
    }

    private func receive(_ client: NWConnection) async throws -> Data {
      try await withCheckedThrowingContinuation { continuation in
        client.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { data, _, _, error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume(returning: data ?? Data())
          }
        }
      }
    }
  }
  extension MacPhoneRelayTests {
    @Test func signedInWorkspaceOpensWithOnlyTheScannedKeyAndEndsOnSignOut() async throws {
      let url = try #require(URL(string: "https://server.example/one"))
      let relay = MacPhoneRelay(loopback: true)
      let active = Mutex(true)
      let seen = Mutex(0)
      defer { relay.stop() }
      let result = PairedWorkspaceReply.sessions(
        [.init(id: "first", title: "Shared chat", readOnly: false)], loaded: true)
      let workspace = MacPhoneRelay.Workspace(
        available: { active.withLock { $0 } },
        handle: { request in
          seen.withLock { $0 += 1 }
          guard case .sessions = request else { return .unavailable("Unknown session") }
          return result
        })
      let link = try await start(relay, url, workspace: workspace)
      let scanned = try PhoneRelayLink(scanned: link.qrText)
      #expect(scanned.sharesAccount)
      let wrong = try PhoneRelayLink(
        serverURL: url, host: link.host, port: link.port,
        key: PhoneRelayLink.generateKey(), sharesAccount: true)
      await #expect(throws: (any Error).self) {
        try await PairedWorkspaceChannel.exchange(.sessions, link: wrong, host: .ipv4(.loopback))
      }
      #expect(seen.withLock { $0 } == 0)
      let reply = try await PairedWorkspaceChannel.exchange(
        .sessions, link: scanned, host: .ipv4(.loopback))
      #expect(reply == result)
      active.withLock { $0 = false }
      await #expect(throws: (any Error).self) {
        try await PairedWorkspaceChannel.exchange(.sessions, link: scanned, host: .ipv4(.loopback))
      }
      #expect(seen.withLock { $0 } == 1)
      #expect(throws: RelayError.signedOut) {
        try relay.start(serverURL: url, workspace: workspace)
      }
    }
  }

  extension MacPhoneRelayTests {
    func checkScopedService(lan: NWEndpoint, interface: NWInterface) {
      let route = PairedWorkspaceRoute()
      let id = UUID()
      let name = id.uuidString
      func service(_ id: String, on interface: NWInterface? = nil) -> NWEndpoint {
        .service(
          name: id, type: PairedWorkspaceChannel.serviceType, domain: "local.", interface: interface
        )
      }
      let nearby = service(name)
      let scoped = service(name, on: interface)
      #expect(NearbyMacDiscovery.endpoint(id: id, interfaces: [], avoiding: interface) == nil)
      #expect(
        NearbyMacDiscovery.endpoint(id: id, interfaces: [interface], avoiding: interface) == nearby)
      #expect(NearbyMacDiscovery.endpoint(id: id, interfaces: [interface], avoiding: nil) == nearby)
      route.connected(to: scoped)
      #expect(route.endpoints(lan: lan, nearby: nearby) == [scoped, lan, nearby])
      let replacement = service(UUID().uuidString)
      #expect(route.endpoints(lan: lan, nearby: replacement) == [lan, replacement])
      #expect(route.endpoints(lan: lan, nearby: nil) == [lan])
    }
  }
#endif
