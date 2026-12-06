#if os(macOS)
  import Foundation
  import Network
  import OmnigentPlatform
  import OmnigentTestSupport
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
      let origin = try await MockHTTPServer.start { request in
        .complete(status: 200, headers: [:], body: request.body)
      }
      defer { origin.stop() }
      let serverURL = try #require(URL(string: "https://server.example:\(origin.port)"))
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      let link = try await start(relay, serverURL)
      let wrongKey = try PhoneRelayLink(
        serverURL: serverURL, host: link.host, port: link.port, key: PhoneRelayLink.generateKey())
      await #expect(throws: NWError.self) { try await self.connected(wrongKey).cancel() }

      let authority = "server.example:\(origin.port)"
      try await verifyRejectedRequests(link, origin: origin)

      let client = try await connected(link)
      defer { client.cancel() }
      // Fragment the CONNECT header and pipeline origin bytes in the same final write.
      try await send(Data("CON".utf8), to: client)
      let header = "NECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n\r\n"
      let post =
        "POST /echo HTTP/1.1\r\nHost: \(authority)\r\nContent-Length: \(body.count)\r\n\r\n"
      try await send(Data((header + post).utf8) + body, to: client)
      let response = try await read(from: client, until: body)
      #expect(
        response.starts(with: Data("HTTP/1.1 200 Connection Established\r\n\r\nHTTP/1.1 200".utf8)))
      #expect(response.suffix(body.count) == body)
      #expect(origin.requests.map(\.body) == [body])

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

    private func verifyRejectedRequests(_ link: PhoneRelayLink, origin: MockHTTPServer) async throws
    {
      let blocked = try await connected(link)
      defer { blocked.cancel() }
      try await send(
        Data("CONNECT other.example:443 HTTP/1.1\r\nHost: other.example:443\r\n\r\n".utf8),
        to: blocked)
      let denial = try await read(from: blocked, until: Data("\r\n\r\n".utf8))
      #expect(denial.starts(with: Data("HTTP/1.1 403".utf8)))
      #expect(origin.requests.isEmpty)

      let oversized = try await connected(link)
      defer { oversized.cancel() }
      try await send(Data(repeating: 65, count: 8192), to: oversized)
      let malformed = try await read(from: oversized, until: Data("\r\n\r\n".utf8))
      #expect(malformed.starts(with: Data("HTTP/1.1 400".utf8)))
    }

    private func start(_ relay: MacPhoneRelay, _ url: URL) async throws -> PhoneRelayLink {
      try relay.start(serverURL: url)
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
#endif
