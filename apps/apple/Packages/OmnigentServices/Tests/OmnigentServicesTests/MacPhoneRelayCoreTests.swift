#if os(macOS)
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentTestSupport
  import Synchronization
  import Testing

  @testable import OmnigentServices

  extension MacPhoneRelayTests {
    @Test func phoneCoreLoadsItsRegularSessionListAndSendsThroughTheMac() async throws {
      let server = try #require(URL(string: "https://workspace.example"))
      let (events, writer) = AsyncStream<Data>.makeStream()
      defer { writer.finish() }
      let heartbeat = #"{"sequence_number":null,"type":"session.heartbeat","server_time":null}"#
      writer.yield(Data("event: session.heartbeat\ndata: \(heartbeat)\n\n".utf8))
      let upstream = try await MockHTTPServer.start { request in
        Self.workspaceResponse(request, events: events)
      }
      defer { upstream.stop() }
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      let (link, routes) = try await pairedRoutes(server, relay: relay) { kind, incoming in
        var request = incoming
        let path = try #require(URL(string: incoming.url)?.path)
        let target = upstream.url(for: path)
        request.url =
          kind == .socket ? target.replacingOccurrences(of: "http:", with: "ws:") : target
        request.headers.append(.init(name: "Authorization", value: "Mac fixture"))
        return request
      }
      let core = try Self.phoneCore(link: link, routes: routes)
      defer { core.shutdown() }
      let listener = WorkspacePhoneListener()
      _ = core.subscribe(listener: listener)
      guard
        case .identity(let identity) = try await routes.workspaceRequest(.identity, through: link)
      else {
        Issue.record("Expected a workspace identity from the Mac")
        return
      }
      let connected = try await core.connectPairedWorkspace(server: identity.connectedServer)
      #expect(connected.userId == "viewer")
      #expect(await eventually { listener.hasFixtureSession })
      core.openSession(sessionId: "conv_a")
      defer { core.closeSession(sessionId: "conv_a") }
      try #require(
        await eventually { listener.isHydrated },
        "Requests: \(upstream.requests.map(\.target))")
      let sent = try await core.sendMessage(
        sessionId: "conv_a", text: "Hello from the paired phone")
      #expect(sent.itemId == "item_1")
      let posts = upstream.requests.filter {
        $0.method == "POST" && $0.path == "/v1/sessions/conv_a/events"
      }
      #expect(posts.count == 1)
      let post = try #require(posts.first)
      #expect(post.headers["authorization"] == "Mac fixture")
      #expect(
        String(data: post.body, encoding: .utf8)?.contains("Hello from the paired phone") == true)
    }

    private static func phoneCore(link: PhoneRelayLink, routes: PhoneRelayRoutes) throws
      -> ClientCore
    {
      try ClientCore(
        http: URLSessionHttpTransport(pairedWorkspace: link, routes: routes),
        streams: URLSessionEventStreamTransport(pairedWorkspace: link, routes: routes),
        sockets: URLSessionWebSocketTransport(pairedWorkspace: link, routes: routes),
        clock: SystemClock(), scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
        entropy: SystemEntropySource(), config: .init(urlPolicy: .development, oidcRedirect: .none))
    }

    private nonisolated static func workspaceResponse(
      _ request: MockHTTPServer.Request, events: AsyncStream<Data>
    )
      -> MockHTTPServer.Response
    {
      if request.path == "/v1/sessions/conv_a/stream" {
        return .streaming(
          status: 200, headers: ["content-type": "text/event-stream"], chunks: events)
      }
      let session =
        #"{"id":"conv_a","title":"Shared conversation","owner":"viewer","status":"idle","created_at":1,"permission_level":4}"#
      let json: String
      switch request.path {
      case "/v1/info": json = #"{"single_user":false,"accounts_enabled":true}"#
      case "/v1/me": json = #"{"user_id":"viewer"}"#
      case "/v1/sessions": json = #"{"object":"list","has_more":false,"data":[\#(session)]}"#
      case "/v1/sessions/conv_a": json = session
      case "/v1/sessions/conv_a/items": json = #"{"data":[],"has_more":false}"#
      case "/v1/sessions/conv_a/events": json = #"{"queued":true,"item_id":"item_1"}"#
      default: return .complete(status: 404, headers: [:], body: Data())
      }
      return .complete(
        status: 200, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
    }
  }

  private final class WorkspacePhoneListener: CoreListener, Sendable {
    private let received = Mutex(false)
    var hasFixtureSession: Bool { received.withLock { $0 } }

    private let hydrated = Mutex(false)
    var isHydrated: Bool { hydrated.withLock { $0 } }

    func onEvent(event: CoreEvent) {
      if case .sessionHydrated("conv_a") = event { hydrated.withLock { $0 = true } }
      guard case .sessionListChanged(let change) = event else { return }
      let rows: [SessionSummary]
      switch change {
      case .reset(let sessions), .upsert(let sessions): rows = sessions
      case .remove: return
      }
      if rows.contains(where: { $0.id == "conv_a" && $0.title == "Shared conversation" }) {
        received.withLock { $0 = true }
      }
    }
  }
#endif
