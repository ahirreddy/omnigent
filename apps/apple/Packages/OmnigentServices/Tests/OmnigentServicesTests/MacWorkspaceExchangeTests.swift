#if os(macOS)
  import Foundation
  import Network
  import OmnigentCoreFFI
  import OmnigentPlatform
  @testable import OmnigentTestSupport
  import Testing

  @testable import OmnigentServices

  extension MacPhoneRelayTests {
    private func identityReply(for server: URL) -> PairedWorkspaceReply {
      .identity(
        .init(
          server: .init(
            baseUrl: server.absoluteString, serverName: nil,
            userId: "viewer", accountId: server.absoluteString + "\nviewer", mode: .accounts)))
    }

    func pairedRoutes(
      _ server: URL, relay: MacPhoneRelay,
      authorize:
        @escaping @MainActor (PairedTransportRequest.Kind, HttpRequest) async throws -> HttpRequest
    ) async throws -> (PhoneRelayLink, PhoneRelayRoutes) {
      let identity = identityReply(for: server)
      let workspace = MacPhoneRelay.Workspace(
        available: { true }, authorize: authorize, handle: { _ in identity })
      let link = try await start(relay, server, workspace: workspace)
      let suite = "paired-workspace-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let routes = PhoneRelayRoutes(defaults: defaults, workspaceHost: .ipv4(.loopback))
      try routes.install(link)
      return (link, routes)
    }

    @Test func decodedTransportCommandsStayInsideTheScannedMount() throws {
      let base = try #require(URL(string: "https://workspace.example/team"))
      for route in [
        "//other.example/team/v1/sessions", "https://other.example/team/v1/sessions",
        "/team-b/v1/sessions", "/team/%2e%2E/secrets", "/team/v1/items?access_token=sample",
      ] {
        let data = try JSONSerialization.data(withJSONObject: [
          "kind": "http", "method": "GET", "route": route, "headers": [],
        ])
        let command = try JSONDecoder().decode(PairedTransportRequest.self, from: data)
        #expect(throws: PairedTransportError.invalidRequest) {
          try command.unsignedRequest(serverURL: base)
        }
      }
    }

    @Test func workspaceForwardsChunkedBodiesStripsCookiesAndChecksFileScope() async throws {
      let server = try #require(URL(string: "https://server.example/mount"))
      let upstream = try await MockHTTPServer.start { request in
        if request.path.hasSuffix("unconfirmed") {
          return .complete(status: 200, headers: [:], body: Data("outside".utf8))
        }
        return .complete(
          status: 200,
          headers: ["X-Omnigent-File-Scope": "workspace", "Set-Cookie": "private=value"],
          body: request.body.isEmpty ? Data("file".utf8) : request.body)
      }
      defer { upstream.stop() }
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      let (link, routes) = try await pairedRoutes(server, relay: relay) { _, incoming in
        #expect(incoming.headers.isEmpty)
        var request = incoming
        request.url = upstream.url(for: try #require(URL(string: incoming.url)?.path))
        request.headers.append(.init(name: "Authorization", value: "Mac fixture"))
        return request
      }
      let transport = URLSessionHttpTransport(pairedWorkspace: link, routes: routes)
      let upload = Data(repeating: 0xff, count: 2 * PairedWorkspaceChannel.chunkLimit + 1)
      let response = try await transport.send(
        request: .init(
          method: "POST", url: server.absoluteString + "/v1/sessions/one/resources/files",
          headers: [.init(name: "Authorization", value: "Phone fixture")], body: upload))
      #expect(response.body == upload)
      #expect(!response.headers.contains { $0.name.lowercased() == "set-cookie" })
      #expect(upstream.requests.first?.headers["authorization"] == "Mac fixture")

      let files = server.absoluteString + "/v1/sessions/one/resources/environments/env/filesystem/"
      let file = try await transport.send(
        request: .init(method: "GET", url: files + "confirmed", headers: [], body: nil))
      #expect(file.body == Data("file".utf8))
      await #expect(throws: TransportError.self) {
        try await transport.send(
          request: .init(method: "GET", url: files + "unconfirmed", headers: [], body: nil))
      }
    }

    @Test func workspacePolicyDenialsReachAllTransportsAndSandboxBoundsFrames() async throws {
      let pipe = Pipe()
      try pipe.fileHandleForWriting.write(contentsOf: Data([66, 0, 128, 0, 1]))
      try pipe.fileHandleForWriting.close()
      #expect(throws: TransportError.self) {
        try SandboxChromeFrame.read(from: pipe.fileHandleForReading)
      }

      let server = try #require(URL(string: "https://workspace.example"))
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      let (link, routes) = try await pairedRoutes(server, relay: relay) { _, _ in
        throw CoreError.Session(
          kind: .forbidden, message: "Denied", detail: nil,
          requiresSignIn: false, deliveryUncertain: false)
      }
      let request = HttpRequest(
        method: "GET", url: "https://workspace.example/v1/settings", headers: [], body: nil)
      #expect(
        try await URLSessionHttpTransport(pairedWorkspace: link, routes: routes).send(
          request: request
        ).status == 403)
      let events = RecordingByteSink()
      let stream = try URLSessionEventStreamTransport(pairedWorkspace: link, routes: routes)
        .startStream(request: request, sink: events)
      defer { stream.cancel() }
      let messages = RecordingMessageSink()
      var upgrade = request
      upgrade.url = "wss://workspace.example/v1/settings"
      let socket = try URLSessionWebSocketTransport(pairedWorkspace: link, routes: routes)
        .startSocket(request: upgrade, sink: messages)
      defer { socket.close(code: 1000, reason: "") }
      #expect(
        await eventually {
          events.snapshot == [.response(status: 403, headers: []), .finish(nil)]
            && messages.snapshot == [.ended(.handshakeRejected(status: 403))]
        })
    }

    @Test func liveSocketAndEventStreamEndWhenTheMacRotatesTheInvitation() async throws {
      let server = try #require(URL(string: "https://server.example"))
      let socketServer = try await MockWebSocketServer.start(echoPrefix: "echo ")
      defer { socketServer.stop() }
      let (bytes, writer) = AsyncStream<Data>.makeStream()
      defer { writer.finish() }
      let streamServer = try await MockHTTPServer.start { _ in
        .streaming(status: 200, headers: ["content-type": "text/event-stream"], chunks: bytes)
      }
      defer { streamServer.stop() }
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      let (link, routes) = try await pairedRoutes(server, relay: relay) { kind, request in
        var request = request
        request.url = kind == .socket ? socketServer.url : streamServer.url(for: "/events")
        return request
      }
      let events = RecordingByteSink()
      let stream = try URLSessionEventStreamTransport(pairedWorkspace: link, routes: routes)
        .startStream(
          request: .init(
            method: "GET", url: "https://server.example/v1/sessions/one/stream", headers: [],
            body: nil), sink: events)
      defer { stream.cancel() }
      let messages = RecordingMessageSink()
      let socket = try URLSessionWebSocketTransport(pairedWorkspace: link, routes: routes)
        .startSocket(
          request: .init(
            method: "GET", url: "wss://server.example/v1/sessions/updates", headers: [], body: nil),
          sink: messages)
      defer { socket.close(code: 1000, reason: "") }
      let event = Data("data: ready\n\n".utf8)
      writer.yield(event)
      #expect(await eventually { events.body == event && messages.snapshot == [.opened] })
      try await socket.sendText(text: "hello")
      #expect(await eventually { messages.snapshot.last == .message(.text(text: "echo hello")) })
      _ = try await start(relay, server)
      #expect(
        await eventually {
          guard case .ended = messages.snapshot.last, case .finish = events.snapshot.last else {
            return false
          }
          return true
        })
    }
  }
#endif
