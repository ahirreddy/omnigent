#if os(macOS)
  import Foundation
  import Network
  import OmnigentCoreFFI
  import OmnigentPlatform
  @testable import OmnigentTestSupport
  import Synchronization
  import Testing

  @testable import OmnigentServices

  @MainActor @Suite struct MacPhoneRelayTests {
    @Test func strictConnectAcceptsOnlyTheConfiguredAuthority() throws {
      let target = try PhoneRelayTarget(#require(URL(string: "https://example.com/chat")))
      let good = "CONNECT EXAMPLE.COM:443 HTTP/1.1\r\nHost: example.com:443"
      #expect(target.permits(head: Data(good.utf8)))
      for invalid in [
        good.replacingOccurrences(of: "EXAMPLE.COM:443", with: "example.com:444"),
        good.replacingOccurrences(of: "EXAMPLE.COM:443", with: "other.example.com:443"),
        good.replacingOccurrences(of: "CONNECT ", with: "GET "),
        good + "\r\nHost: example.com:443",
        good + "\r\nTransfer-Encoding: chunked",
        good + "\r\nAuthorization: sample",
      ] {
        #expect(!target.permits(head: Data(invalid.utf8)))
      }
      let ipv6 = try PhoneRelayTarget(#require(URL(string: "https://[::1]:8443")))
      #expect(ipv6.permits(head: Data("CONNECT [::1]:8443 HTTP/1.1\r\nHost: [::1]:8443".utf8)))
    }

    @Test func pairedClientForwardsOnlyConfiguredServerAndRotationDisconnects() async throws {
      let body = Data((0..<32_768).map { UInt8(truncatingIfNeeded: $0) })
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

      let blocked = try await connected(link)
      defer { blocked.cancel() }
      try await send(
        Data("CONNECT other.example:443 HTTP/1.1\r\nHost: other.example:443\r\n\r\n".utf8),
        to: blocked)
      #expect(
        try await read(from: blocked, until: Data("\r\n\r\n".utf8)).starts(
          with: Data("HTTP/1.1 403".utf8)))
      #expect(received.withLock { $0 } == 0)

      let authority = "server.example:\(port)"
      let client = try await connected(link)
      defer { client.cancel() }
      let header = "CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n\r\n"
      let hello = RelayHelloFixture.record(RelayHelloFixture.handshake(for: "server.example"))
      try await send(Data(header.utf8) + hello + body, to: client)
      let response = try await read(from: client, until: body)
      #expect(response == Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8) + hello + body)
      #expect(received.withLock { $0 } == hello.count + body.count)

      let rotated = try await start(relay, serverURL)
      #expect(rotated.key != link.key)
      do { #expect(try await receive(client).isEmpty) } catch is NWError {}
      relay.stop()
      #expect(relay.link == nil && !relay.isStarting)
    }

    @Test func signedInWorkspaceRequiresScannedKeyAndEndsOnSignOut() async throws {
      let url = try #require(URL(string: "https://server.example/one"))
      let relay = MacPhoneRelay(loopback: true)
      let active = Mutex(true)
      defer { relay.stop() }
      let expected = PairedWorkspaceReply.sessions(
        [.init(id: "first", title: "Shared chat", readOnly: false)], loaded: true)
      let workspace = MacPhoneRelay.Workspace(
        available: { active.withLock { $0 } },
        handle: { request in if case .sessions = request { expected } else { .unavailable("no") } })
      let link = try await start(relay, url, workspace: workspace)
      let scanned = try PhoneRelayLink(scanned: link.qrText)
      #expect(scanned.sharesAccount)

      let wrong = try PhoneRelayLink(
        serverURL: url, host: link.host, port: link.port,
        key: PhoneRelayLink.generateKey(), sharesAccount: true)
      await #expect(throws: (any Error).self) {
        try await PairedWorkspaceChannel.exchange(.sessions, link: wrong, host: .ipv4(.loopback))
      }
      #expect(
        try await PairedWorkspaceChannel.exchange(.sessions, link: scanned, host: .ipv4(.loopback))
          == expected)
      active.withLock { $0 = false }
      await #expect(throws: (any Error).self) {
        try await PairedWorkspaceChannel.exchange(.sessions, link: scanned, host: .ipv4(.loopback))
      }
      #expect(throws: RelayError.signedOut) { try relay.start(serverURL: url, workspace: workspace) }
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
            if eof || error != nil { connection.cancel() } else { echo(connection, onBytes: onBytes) }
          })
      }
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
          guard once.withLock({ if $0 { return false }; $0 = true; return true }) else { return }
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
          if let error { continuation.resume(throwing: error) }
          else { continuation.resume(returning: data ?? Data()) }
        }
      }
    }
  }

  enum RelayHelloFixture {
    static func handshake(for name: String) -> [UInt8] {
      func vector(_ contents: [UInt8]) -> [UInt8] {
        [UInt8(contents.count >> 8), UInt8(truncatingIfNeeded: contents.count)] + contents
      }
      let names = vector([0] + vector(Array(name.utf8)))
      let extensions = vector([0, 0] + vector(names))
      let fixed = [3, 3] as [UInt8] + [UInt8](repeating: 0, count: 32)
      let body = fixed + [0, 0, 2, 0x13, 1, 1, 0] + extensions
      return [1, 0] + vector(body)
    }

    static func record(_ bytes: [UInt8]) -> Data {
      Data([22, 3, 1, UInt8(bytes.count >> 8), UInt8(truncatingIfNeeded: bytes.count)] + bytes)
    }
  }

  @Suite struct PhoneRelayClientHelloAndGatewayTests {
    @Test func clientHelloInspectsFragmentedSNIAndRejectsWrongOrMalformed() {
      let message = RelayHelloFixture.handshake(for: "SERVER.example")
      let first = RelayHelloFixture.record(Array(message.prefix(20)))
      let rest = RelayHelloFixture.record(Array(message.dropFirst(20)))
      #expect(PhoneRelayClientHello.inspect(first.prefix(3), hostname: "server.example") == .readThrough(5))
      #expect(PhoneRelayClientHello.inspect(first + rest + Data([23]), hostname: "server.example") == .allowed)
      #expect(
        PhoneRelayClientHello.inspect(
          RelayHelloFixture.record(RelayHelloFixture.handshake(for: "other.example")),
          hostname: "server.example") == .denied)
      #expect(PhoneRelayClientHello.inspect(Data("plain".utf8), hostname: "server.example") == .denied)
    }

    @Test func gatewayRequiresValidHTTPSProxyAndChecksConnectStatus() async throws {
      let origin = "https://server.example"
      let gateway = try #require(
        try PhoneRelayGateway.configured(for: origin, entries: [origin: "https://proxy.example:8443"]))
      #expect(gateway.endpoint == .hostPort(host: "proxy.example", port: 8443))
      for invalid in ["http://proxy.example", "https://proxy.example/path", "https://127.0.0.1"] {
        #expect(throws: RelayError.invalidGateway) {
          try PhoneRelayGateway.configured(for: origin, entries: [origin: invalid])
        }
      }

      let server = try await MockHTTPServer.start { _ in
        .complete(status: 403, headers: [:], body: Data())
      }
      defer { server.stop() }
      let remote = NWConnection(
        host: .ipv4(.loopback), port: try #require(.init(rawValue: server.port)), using: .tcp)
      defer { remote.cancel() }
      remote.start(queue: .global())
      await #expect(throws: RelayError.gatewayDenied) {
        try await PhoneRelayGateway.open(remote, authority: "server.example:8443")
      }
    }
  }
#endif
