#if os(macOS)
  import Foundation
  import Network
  import OmnigentCoreFFI
  import OmnigentPlatform
  @testable import OmnigentTestSupport
  import Synchronization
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

    @Test func blockedLANUsesOnlyOneAuthenticatedChannelAndRemembersItUntilRescan() async throws {
      let server = try #require(URL(string: "https://server.example"))
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      var sends = 0
      let expectedIdentity = identityReply(for: server)
      let workspace = MacPhoneRelay.Workspace(
        available: { true },
        handle: { request in
          if case .identity = request { return expectedIdentity }
          if case .send = request { sends += 1 }
          return .sent
        })
      let link = try await start(relay, server, workspace: workspace)

      // The LAN answers identity, then accepts TCP without completing the next TLS handshake.
      let parameters = NWParameters(tls: link.tlsOptions(), tcp: NWProtocolTCP.Options())
      parameters.requiredInterfaceType = .loopback
      let listener = try NWListener(using: parameters)
      let clients = Mutex<[NWConnection]>([])
      defer {
        listener.cancel()
        clients.withLock { for client in $0 { client.forceCancel() } }
      }
      let answerIdentity = try identityResponder(for: server, workspace: workspace)
      let port = try await ListenerStart.start(listener, queue: .main) { client in
        let first = clients.withLock {
          $0.append(client)
          return $0.count == 1
        }
        guard first else { return }
        client.start(queue: PairedWorkspaceChannel.queue)
        Task { await answerIdentity(client) }
      }
      let first = try PhoneRelayLink(
        serverURL: server, host: link.host, port: port, key: link.key, sharesAccount: true)
      let route = PairedWorkspaceRoute()
      let identity = try await PairedWorkspaceChannel.exchange(
        .identity, link: first, host: .ipv4(.loopback), route: route)
      #expect(identity == expectedIdentity)
      let lan = NWEndpoint.hostPort(
        host: .ipv4(.loopback), port: try #require(.init(rawValue: port)))
      let nearby = NWEndpoint.hostPort(
        host: .ipv4(.loopback), port: try #require(.init(rawValue: link.port)))
      #expect(route.endpoints(lan: lan, nearby: nearby) == [lan, nearby])
      try await sendOnce(link: link, route: route, lan: lan, nearby: nearby)
      #expect(sends == 1)
      #expect(clients.withLock { $0.count } == 2)
      #expect(route.endpoints(lan: lan, nearby: nearby) == [nearby, lan])
      #expect(PairedWorkspaceRoute().endpoints(lan: lan, nearby: nearby) == [lan, nearby])
      try await checkCancelled(link: link, route: route, lan: lan, nearby: nearby)
      try await checkLocalTimeout(link: first, lan: lan)
      #expect(sends == 1)
    }

    private func identityResponder(
      for server: URL, workspace: MacPhoneRelay.Workspace
    ) throws -> @MainActor @Sendable (NWConnection) async -> Void {
      let target = try PhoneRelayTarget(server, loopback: true)
      return { client in
        defer { client.cancel() }
        await MacWorkspaceExchange(
          client: client, serverURL: server, workspace: workspace, target: target
        ).serve()
      }
    }

    private func sendOnce(
      link: PhoneRelayLink, route: PairedWorkspaceRoute, lan: NWEndpoint, nearby: NWEndpoint
    ) async throws {
      let channel = PairedWorkspaceConnection(link: link, route: route, lan: lan, nearby: nearby)
      defer { channel.cancel() }
      let connection = try await channel.open()
      #expect(connection.endpoint == nearby)
      let interface = try #require(connection.currentPath?.availableInterfaces.first)
      checkScopedService(lan: lan, interface: interface)
      try await PairedWorkspaceChannel.write(
        PairedWorkspaceRequest.send(id: "session", text: "once"), to: connection,
        limit: PairedWorkspaceChannel.requestLimit)
      let reply = try await PairedWorkspaceChannel.read(
        PairedWorkspaceReply.self, from: connection, limit: PairedWorkspaceChannel.replyLimit)
      #expect(reply == .sent)
    }

    private func checkLocalTimeout(link: PhoneRelayLink, lan: NWEndpoint) async throws {
      let stalled = PairedWorkspaceConnection(
        link: link, route: PairedWorkspaceRoute(), lan: lan, nearby: nil)
      defer { stalled.cancel() }
      await #expect(throws: PairedWorkspaceChannel.ChannelError.localTimeout) {
        try await stalled.open()
      }
    }

    private func checkCancelled(
      link: PhoneRelayLink, route: PairedWorkspaceRoute, lan: NWEndpoint, nearby: NWEndpoint
    ) async throws {
      let cancelled = PairedWorkspaceConnection(link: link, route: route, lan: lan, nearby: nearby)
      cancelled.cancel()
      await #expect(throws: CancellationError.self) { try await cancelled.open() }
    }

    func pairedRoutes(
      _ server: URL, relay: MacPhoneRelay,
      sandbox: MacSandboxChrome? = nil,
      authorize:
        @escaping @MainActor (PairedTransportRequest.Kind, HttpRequest) async throws -> HttpRequest
    ) async throws -> (PhoneRelayLink, PhoneRelayRoutes) {
      let identity = identityReply(for: server)
      let workspace = MacPhoneRelay.Workspace(
        available: { true }, sandbox: sandbox.map { ($0, "account") },
        authorize: authorize, handle: { _ in identity })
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
        "/team-b/v1/sessions", "/team/%2e%2E/secrets", "/team/x%2Fy",
        "/team/v1/sessions?%6f=123", "/team/v1/items?access_token=sample",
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

    @Test func workspaceForwardsBodiesAndRequiresTheServerToConfirmFileScope() async throws {
      let server = try #require(URL(string: "https://server.example/mount"))
      let upstream = try await MockHTTPServer.start { request in
        if request.path.hasSuffix("unconfirmed") {
          return .complete(status: 200, headers: [:], body: Data("outside".utf8))
        }
        return .complete(
          status: 200,
          headers: [
            "X-Omnigent-File-Scope": "workspace",
            "Set-Cookie": "private=value",
          ], body: request.body.isEmpty ? Data("file".utf8) : request.body)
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
      let upload = Data(repeating: 0xff, count: 3 * PairedWorkspaceChannel.chunkLimit + 1)
      let response = try await transport.send(
        request: .init(
          method: "POST",
          url: server.absoluteString + "/v1/sessions/one/resources/files",
          headers: [
            .init(name: "Authorization", value: "Phone fixture"),
            .init(name: "X-Omnigent-Native-Browser-Relay", value: "true"),
          ], body: upload))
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

    @Test func workspacePolicyDenialsReachEachTransportAsForbidden() async throws {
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
      let response = try await URLSessionHttpTransport(pairedWorkspace: link, routes: routes).send(
        request: request)
      #expect(response.status == 403)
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

    private func makeSandboxCommand(in directory: URL) throws -> URL {
      let cli = directory.appending(path: "example")
      let script = #"""
        #!/bin/sh
        set -eu
        test "$2" = --quiet
        test "$3" = omnigent-example-123
        if [ "$1" = status ]; then
          echo '{"example":{"state":"ACTIVE","name":"omnigent-example-123"}}'
          exit
        fi
        test "$1" = ssh
        test "$4" = --
        test "$5" = sh
        test "$6" = -c
        test "$8" = chrome
        case "$9" in *ChromeBrowserSession*) ;; *) exit 1;; esac
        printf 'T\000\000\000\002{}'
        test "$(dd bs=1 count=6 2>/dev/null | od -An -tx1 | tr -d ' \n')" = 000000027b7d
        printf 'B\000\000\000\003\000\376\377'
        cat >/dev/null
        """#
      try script.write(to: cli, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
      return cli
    }

    @Test func privateSandboxChromeUsesOnlyThePairedSessionAndMacAccount() async throws {
      let server = try #require(URL(string: "https://server.example"))
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
      defer {
        do { try FileManager.default.removeItem(at: directory) } catch { Issue.record(error) }
      }
      let cli = try makeSandboxCommand(in: directory)
      let sandbox = MacSandboxChrome(executable: cli) { session, account in
        #expect(account == "account")
        return session == "owned" ? "omnigent-example-123" : nil
      }
      let (link, routes) = try await pairedRoutes(server, relay: relay, sandbox: sandbox) { _, _ in
        Issue.record("The sandbox connection must not issue a workspace upgrade.")
        throw PairedTransportError.invalidFrame
      }
      let phone = PairedSandboxChrome(link: link, routes: routes)
      let denied = RecordingMessageSink()
      let blocked = try phone.start(sessionID: "other", sink: denied)
      defer { blocked.close(code: 1000, reason: "") }
      try #require(
        await eventually { denied.snapshot == [.ended(.closed(code: 4462, reason: ""))] })
      let sink = RecordingMessageSink()
      let socket = try phone.start(sessionID: "owned", sink: sink)
      defer { socket.close(code: 1000, reason: "") }
      try #require(await eventually { sink.snapshot == [.opened, .message(.text(text: "{}"))] })
      try await socket.sendText(text: "{}")
      #expect(
        await eventually { sink.snapshot.last == .message(.binary(bytes: Data([0, 254, 255]))) })
      relay.stop()
      #expect(await eventually { if case .ended = sink.snapshot.last { true } else { false } })
    }

    @Test func sandboxChromeBoundsFramesBeforeReadingTheirBodies() throws {
      let pipe = Pipe()
      try pipe.fileHandleForWriting.write(contentsOf: Data([66, 0, 128, 0, 1]))
      try pipe.fileHandleForWriting.close()
      #expect(throws: TransportError.self) {
        try SandboxChromeFrame.read(from: pipe.fileHandleForReading)
      }
      #expect(throws: TransportError.self) {
        try SandboxChromeFrame.control(String(repeating: "é", count: 524_289))
      }
    }

    @Test func chromePicturesAndAcknowledgmentsCrossThePairedSocket() async throws {
      let server = try #require(URL(string: "https://server.example"))
      let stream = try await MockWebSocketServer.start()
      defer { stream.stop() }
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      let path = "/v1/sessions/one/resources/chrome_browser/attach"
      let (link, routes) = try await pairedRoutes(server, relay: relay) { kind, request in
        #expect(kind == .socket)
        #expect(request.url == "wss://server.example" + path)
        var request = request
        request.url = stream.url
        return request
      }
      let sink = RecordingMessageSink()
      let socket = try URLSessionWebSocketTransport(pairedWorkspace: link, routes: routes)
        .startSocket(
          request: .init(
            method: "GET", url: "wss://server.example" + path, headers: [], body: nil), sink: sink)
      defer { socket.close(code: 1000, reason: "") }
      try #require(await eventually { sink.snapshot == [.opened] })
      let ready = #"{"type":"ready","read_only":false}"#
      try await stream.sendText(ready)
      let header = Data(#"{"seq":3,"width":1440,"height":900}"#.utf8)
      let picture =
        Data([0, 0, 0, UInt8(header.count)]) + header + Data(repeating: 0xff, count: 262_144)
      try await stream.sendBinary(picture)
      #expect(
        await eventually {
          sink.snapshot == [
            .opened, .message(.text(text: ready)), .message(.binary(bytes: picture)),
          ]
        })
      let ack = #"{"type":"frame_ack","seq":3}"#
      try await socket.sendText(text: ack)
      #expect(await eventually { stream.receivedTexts == [ack] })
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
