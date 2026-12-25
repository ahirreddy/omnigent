import Foundation
import Network
import OmnigentCoreFFI
import OmnigentPlatform
import Synchronization
import Testing

@testable import OmnigentServices

#if os(macOS)
  @testable import OmnigentTestSupport
#endif

@Suite struct PhoneRelayRoutesTests {
  @Test func proxyRoutingSecurityDowngradeRelaunchWorkspaceAndCancellation() async throws {
    try await withDefaults { defs in
      func send(_ routes: PhoneRelayRoutes, _ method: String = "GET", _ raw: String) async throws {
        _ = try await URLSessionHttpTransport(routes: routes).send(request: httpReq(raw, method))
      }
      func expectErr(_ err: TransportError, _ body: () async throws -> Void) async {
        await #expect(throws: err) { try await body() }
      }
      let routes = PhoneRelayRoutes(defaults: defs)
      let srv = try testURL("https://Example.test:443/mount?o=12345")
      let sock = try testURL("wss://example.test/updates")
      let other = try testURL("https://example.test:8443")
      try routes.install(
        PhoneRelayLink(
          serverURL: srv, host: "relay.local", port: 4321, key: Data(repeating: 1, count: 32)))
      #expect(routes.isPaired(serverURL: sock) && !routes.isPaired(serverURL: other))
      for (tgtURL, proxied) in [(srv, true), (other, false)] {
        let tgt = try #require(try PhoneRelayRoutes.Target(tgtURL))
        _ = try await routes.perform(to: tgt, held: false) { ses in
          #expect(ses.configuration.proxyConfigurations.count == (proxied ? 1 : 0))
          return (Data(), URLResponse())
        }
      }
      await expectErr(.Tls(message: "This paired server requires a secure connection.")) {
        try await send(routes, "GET", "http://example.test:80/v1/t")
      }
      let restored = PhoneRelayRoutes(defaults: defs)
      #expect(restored.requiresPairing(serverURL: srv))
      await expectErr(.Offline(message: "Scan the Mac sharing code to reconnect to this server.")) {
        try await send(restored, "POST", "https://example.test/token")
      }
      restored.forget(serverURL: srv)
      let wsRoutes = PhoneRelayRoutes(defaults: defs)
      #expect(wsRoutes.pairedServerURLs.isEmpty)
      let base = try testURL("https://example.test")
      func makeLink(_ shared: Bool = true) throws -> PhoneRelayLink {
        try PhoneRelayLink(
          serverURL: base, host: "desk.local", port: 4321, key: PhoneRelayLink.generateKey(),
          sharesAccount: shared)
      }
      let orig = try makeLink()
      try wsRoutes.install(orig)
      await expectErr(
        .Offline(message: "Open the paired Mac workspace to use its signed-in session.")
      ) { try await send(wsRoutes, "GET", base.absoluteString) }
      await expectErr(.Other(message: PairedTransportError.invalidRequest.localizedDescription)) {
        _ = try await URLSessionHttpTransport(pairedWorkspace: orig, routes: wsRoutes)
          .send(request: httpReq("https://other.test/v1/sessions"))
      }
      try wsRoutes.install(try makeLink())
      await expectErr(.Offline(message: "Scan the Mac sharing code to reconnect.")) {
        _ = try await wsRoutes.workspaceRequest(.sessions, through: orig)
      }
      let tgt = try #require(try PhoneRelayRoutes.Target(base))
      try wsRoutes.install(try makeLink(false))
      await #expect(throws: CancellationError.self) {
        _ = try await wsRoutes.perform(to: tgt, held: false) { _ in
          wsRoutes.disconnect(serverURL: base)
          return (utf8Data("stale"), URLResponse())
        }
      }
    }
  }
}

#if os(macOS)
  private enum RelayHelloFixture {
    static func handshake(for name: String) -> [UInt8] {
      func vec(_ raw: [UInt8]) -> [UInt8] {
        [UInt8(raw.count >> 8), UInt8(truncatingIfNeeded: raw.count)] + raw
      }
      let hdr: [UInt8] = [3, 3] + [UInt8](repeating: 0, count: 32) + [0, 0, 2, 0x13, 1, 1, 0]
      return [1, 0] + vec(hdr + vec([0, 0] + vec(vec([0] + vec(Array(name.utf8))))))
    }
    static func record(_ raw: [UInt8]) -> Data {
      Data([22, 3, 1, UInt8(raw.count >> 8), UInt8(truncatingIfNeeded: raw.count)] + raw)
    }
  }

  @MainActor @Suite struct MacPhoneRelayTests {
    private func start(
      _ relay: MacPhoneRelay, _ url: URL, workspace: MacPhoneRelay.Workspace? = nil
    ) async throws -> PhoneRelayLink {
      try relay.start(serverURL: url, workspace: workspace)
      let end = ContinuousClock.now + .seconds(4)
      while relay.isStarting, ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(relay.errorMessage == nil)
      return try #require(relay.link)
    }
    private nonisolated static func echo(
      _ conn: NWConnection, onBytes: @escaping @Sendable (Int) -> Void
    ) {
      conn.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { data, _, eof, err in
        guard err == nil, let data, !data.isEmpty else {
          conn.cancel()
          return
        }
        onBytes(data.count)
        conn.send(
          content: data,
          completion: .contentProcessed { err in
            if eof || err != nil { conn.cancel() } else { echo(conn, onBytes: onBytes) }
          })
      }
    }
    private func connected(_ link: PhoneRelayLink) async throws -> NWConnection {
      let params = NWParameters(tls: link.tlsOptions(), tcp: NWProtocolTCP.Options())
      params.requiredInterfaceType = .loopback
      let conn = NWConnection(
        host: .ipv4(.loopback), port: try #require(.init(rawValue: link.port)), using: params)
      let queue = DispatchQueue(label: "ai.omnigent.test.phone-relay")
      queue.asyncAfter(deadline: .now() + 5) { [weak conn] in conn?.forceCancel() }
      return try await withCheckedThrowingContinuation { cont in
        conn.stateUpdateHandler = { state in
          let res: Result<NWConnection, NWError>? =
            switch state {
            case .ready: .success(conn)
            case .waiting(let err), .failed(let err): .failure(err)
            case .cancelled: .failure(.posix(.ECANCELED))
            default: nil
            }
          guard let res else { return }
          conn.stateUpdateHandler = nil
          if case .failure = res { conn.cancel() }
          cont.resume(with: res)
        }
        conn.start(queue: queue)
      }
    }
    private func read(_ client: NWConnection, until marker: Data? = nil) async throws -> Data {
      var out = Data()
      while out.count < 262_144 {
        let chunk: Data = try await withCheckedThrowingContinuation { cont in
          client.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { data, _, _, err in
            cont.resume(with: err.map { .failure($0) } ?? .success(data ?? Data()))
          }
        }
        if chunk.isEmpty { break }
        out.append(chunk)
        if marker == nil || marker.map(out.contains) == true { break }
      }
      return out
    }

    @Test func strictConnectClientHelloGatewayFrameAndRouteContainment() async throws {
      let target = try PhoneRelayTarget(try testURL("https://example.com/chat"))
      let good = "CONNECT EXAMPLE.COM:443 HTTP/1.1\r\nHost: example.com:443"
      let ipv6 = try PhoneRelayTarget(try testURL("https://[::1]:8443"))
      #expect(target.permits(head: utf8Data(good)))
      #expect(ipv6.permits(head: utf8Data("CONNECT [::1]:8443 HTTP/1.1\r\nHost: [::1]:8443")))
      for bad in [
        "CONNECT example.com:444 HTTP/1.1\r\nHost: example.com:443",
        "CONNECT other.example.com:443 HTTP/1.1\r\nHost: example.com:443",
        "GET EXAMPLE.COM:443 HTTP/1.1\r\nHost: example.com:443",
        good + "\r\nHost: example.com:443", good + "\r\nTransfer-Encoding: chunked",
        good + "\r\nAuthorization: sample",
      ] { #expect(!target.permits(head: utf8Data(bad))) }
      let inspect = PhoneRelayClientHello.inspect
      let msg = RelayHelloFixture.handshake(for: "SERVER.example")
      let head = RelayHelloFixture.record(Array(msg.prefix(20)))
      let tail = RelayHelloFixture.record(Array(msg.dropFirst(20)))
      let wrong = RelayHelloFixture.record(RelayHelloFixture.handshake(for: "other.example"))
      #expect(inspect(head.prefix(3), "server.example") == .readThrough(5))
      #expect(inspect(head + tail + Data([23]), "server.example") == .allowed)
      #expect(inspect(wrong, "server.example") == .denied)
      #expect(inspect(utf8Data("plain"), "server.example") == .denied)
      let origin = "https://server.example"
      let gwCfg = try PhoneRelayGateway.configured(
        for: origin, entries: [origin: "https://proxy.example:8443"])
      #expect(gwCfg?.endpoint == .hostPort(host: "proxy.example", port: 8443))
      for bad in ["http://proxy.example", "https://proxy.example/path", "https://127.0.0.1"] {
        #expect(throws: RelayError.invalidGateway) {
          try PhoneRelayGateway.configured(for: origin, entries: [origin: bad])
        }
      }
      let denied = try await MockHTTPServer.start { _ in mockResp(403) }
      defer { denied.stop() }
      let remote = NWConnection(
        host: .ipv4(.loopback), port: try #require(.init(rawValue: denied.port)), using: .tcp)
      defer { remote.cancel() }
      remote.start(queue: .global())
      await #expect(throws: RelayError.gatewayDenied) {
        try await PhoneRelayGateway.open(remote, authority: "server.example:8443")
      }
      let base = try testURL("https://workspace.example/team")
      for route in [
        "//other.example/team/v1/sessions", "https://other.example/team/v1/sessions",
        "/team-b/v1/sessions", "/team/%2e%2E/secrets", "/team/v1/items?access_token=sample",
      ] {
        let json = utf8Data(#"{"kind":"http","method":"GET","route":"\#(route)","headers":[]}"#)
        let cmd = try JSONDecoder().decode(PairedTransportRequest.self, from: json)
        #expect(throws: PairedTransportError.invalidRequest) {
          try cmd.unsignedRequest(serverURL: base)
        }
      }
      let pipe = Pipe()
      try pipe.fileHandleForWriting.write(contentsOf: Data([66, 0, 128, 0, 1]))
      try pipe.fileHandleForWriting.close()
      #expect(throws: TransportError.self) {
        try SandboxChromeFrame.read(from: pipe.fileHandleForReading)
      }
    }

    @Test func pairedClientForwardsOnlyConfiguredServerAndWorkspaceEnforcesKeyAndSignOut()
      async throws
    {
      let body = Data((0..<32_768).map { UInt8(truncatingIfNeeded: $0) })
      let received = Mutex(0)
      let (listener, port) = try await ListenerStart.startLoopback(
        queueLabel: "test.phone-relay.echo"
      ) { box, queue in
        box.connection.start(queue: queue)
        Self.echo(box.connection) { count in received.withLock { $0 += count } }
      }
      defer { listener.cancel() }
      let srvURL = try testURL("https://server.example:\(port)")
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      let link = try await start(relay, srvURL)
      let wrongKey = try PhoneRelayLink(
        serverURL: srvURL, host: link.host, port: link.port, key: PhoneRelayLink.generateKey())
      await #expect(throws: NWError.self) { try await self.connected(wrongKey).cancel() }
      let blocked = try await connected(link)
      defer { blocked.cancel() }
      let badReq = "CONNECT other.example:443 HTTP/1.1\r\nHost: other.example:443\r\n\r\n"
      try await sendNW(utf8Data(badReq), to: blocked)
      let blockedReply = try await read(blocked, until: utf8Data("\r\n\r\n"))
      #expect(blockedReply.starts(with: utf8Data("HTTP/1.1 403")) && received.withLock { $0 } == 0)
      let auth = "server.example:\(port)"
      let client = try await connected(link)
      defer { client.cancel() }
      let hello = RelayHelloFixture.record(RelayHelloFixture.handshake(for: "server.example"))
      try await sendNW(
        utf8Data("CONNECT \(auth) HTTP/1.1\r\nHost: \(auth)\r\n\r\n") + hello + body, to: client)
      let resp = try await read(client, until: body)
      let rotated = try await start(relay, srvURL)
      #expect(resp == utf8Data("HTTP/1.1 200 Connection Established\r\n\r\n") + hello + body)
      #expect(received.withLock { $0 } == hello.count + body.count && rotated.key != link.key)
      do { #expect(try await read(client).isEmpty) } catch is NWError {}
      relay.stop()
      #expect(relay.link == nil && !relay.isStarting)
      let active = Mutex(true)
      let exp = PairedWorkspaceReply.sessions(
        [.init(id: "first", title: "Shared", readOnly: false)], loaded: true)
      let workspace = MacPhoneRelay.Workspace(
        available: { active.withLock { $0 } },
        handle: { if case .sessions = $0 { exp } else { .unavailable("no") } })
      let wsURL = try testURL("https://server.example/one")
      let wsLink = try await start(relay, wsURL, workspace: workspace)
      let scan = try PhoneRelayLink(scanned: wsLink.qrText)
      let wrongWS = try PhoneRelayLink(
        serverURL: wsURL, host: wsLink.host, port: wsLink.port, key: PhoneRelayLink.generateKey(),
        sharesAccount: true)
      func exch(_ peer: PhoneRelayLink) async throws -> PairedWorkspaceReply {
        try await PairedWorkspaceChannel.exchange(.sessions, link: peer, host: .ipv4(.loopback))
      }
      await #expect(throws: (any Error).self) { _ = try await exch(wrongWS) }
      let reply = try await exch(scan)
      #expect(scan.sharesAccount && reply == exp)
      active.withLock { $0 = false }
      await #expect(throws: (any Error).self) { _ = try await exch(scan) }
      #expect(throws: RelayError.signedOut) {
        try relay.start(serverURL: wsURL, workspace: workspace)
      }
    }

    @Test func workspaceChunkedUploadFileScopeDenialsAndLiveRotation() async throws {
      let base = "https://server.example/mount"
      let server = try testURL(base)
      let (bytes, writer) = AsyncStream<Data>.makeStream()
      defer { writer.finish() }
      let upstream = try await MockHTTPServer.start { req in
        if req.path == "/events" {
          return .streaming(
            status: 200, headers: ["content-type": "text/event-stream"], chunks: bytes)
        }
        let hdrs =
          req.path.hasSuffix("bad")
          ? [:] : ["X-Omnigent-File-Scope": "workspace", "Set-Cookie": "p=v"]
        return .complete(
          status: 200, headers: hdrs, body: req.body.isEmpty ? utf8Data("file") : req.body)
      }
      let wsServer = try await MockWebSocketServer.start(echoPrefix: "echo ")
      let relay = MacPhoneRelay(loopback: true)
      defer {
        upstream.stop()
        wsServer.stop()
        relay.stop()
      }
      let workspace = MacPhoneRelay.Workspace(
        available: { true },
        authorize: { kind, incoming in
          let path = try #require(URL(string: incoming.url)?.path)
          if path.hasSuffix("/v1/settings") {
            throw CoreError.Session(
              kind: .forbidden, message: "Denied", detail: nil, requiresSignIn: false,
              deliveryUncertain: false)
          }
          var req = incoming
          req.url =
            kind == .socket
            ? wsServer.url : upstream.url(for: path.hasSuffix("/stream") ? "/events" : path)
          if kind != .socket && !path.hasSuffix("/stream") {
            #expect(incoming.headers.isEmpty)
            req.headers.append(.init(name: "Authorization", value: "Mac fixture"))
          }
          return req
        }, handle: { _ in .unavailable("unused") })
      let link = try await start(relay, server, workspace: workspace)
      try await withDefaults { defs in
        let routes = PhoneRelayRoutes(defaults: defs, workspaceHost: .ipv4(.loopback))
        try routes.install(link)
        let http = URLSessionHttpTransport(pairedWorkspace: link, routes: routes)
        let sse = URLSessionEventStreamTransport(pairedWorkspace: link, routes: routes)
        let sock = URLSessionWebSocketTransport(pairedWorkspace: link, routes: routes)
        let upload = Data(repeating: 0xff, count: 2 * PairedWorkspaceChannel.chunkLimit + 1)
        let upReq = httpReq(
          base + "/v1/sessions/one/resources/files", "POST",
          headers: [.init(name: "Authorization", value: "Phone")], body: upload)
        let uploaded = try await http.send(request: upReq)
        let files = base + "/v1/sessions/one/resources/environments/env/filesystem/"
        let file = try await http.send(request: httpReq(files + "ok"))
        #expect(uploaded.body == upload && file.body == utf8Data("file"))
        #expect(!uploaded.headers.contains { $0.name.lowercased() == "set-cookie" })
        #expect(upstream.requests.first?.headers["authorization"] == "Mac fixture")
        await #expect(throws: TransportError.self) {
          try await http.send(request: httpReq(files + "bad"))
        }
        let denyReq = httpReq(base + "/v1/settings")
        let denyStatus = try await http.send(request: denyReq).status
        let (denySSE, events) = (RecordingByteSink(), RecordingByteSink())
        let (denyWS, msgs) = (RecordingMessageSink(), RecordingMessageSink())
        let wss = "wss://server.example/mount/v1/"
        let denyS = try sse.startStream(request: denyReq, sink: denySSE)
        let denyW = try sock.startSocket(request: httpReq(wss + "settings"), sink: denyWS)
        let stream = try sse.startStream(
          request: httpReq(base + "/v1/sessions/one/stream"), sink: events)
        let liveWS = try sock.startSocket(request: httpReq(wss + "sessions/updates"), sink: msgs)
        defer {
          for item in [denyS, stream] { item.cancel() }
          for item in [denyW, liveWS] { item.close(code: 1000, reason: "") }
        }
        let event = utf8Data("data: ready\n\n")
        writer.yield(event)
        let deniedAndLive = await eventually {
          denySSE.snapshot == [.response(status: 403, headers: []), .finish(nil)]
            && denyWS.snapshot == [.ended(.handshakeRejected(status: 403))]
            && events.body == event && msgs.snapshot == [.opened]
        }
        #expect(denyStatus == 403 && deniedAndLive)
        try await liveWS.sendText(text: "hello")
        #expect(await eventually { msgs.snapshot.last == .message(.text(text: "echo hello")) })
        _ = try await start(relay, server)
        let ended = await eventually {
          if case .ended = msgs.snapshot.last, case .finish = events.snapshot.last {
            true
          } else {
            false
          }
        }
        #expect(ended)
      }
    }
  }
#endif
