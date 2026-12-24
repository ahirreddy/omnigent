import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentServices

@Suite("Host services") struct HostServicesTests {
  private func localServer() async throws -> MockHTTPServer {
    try await MockHTTPServer.start { request in
      let json = { (text: String) -> MockHTTPServer.Response in
        .complete(status: 200, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
      }
      switch request.path {
      case "/.well-known/omnigent.json": return json(ManifestFixtures.localNoAuth)
      case "/v1/info": return json(#"{"single_user":true,"accounts_enabled":false}"#)
      case "/v1/me": return json(#"{"user_id":"local"}"#)
      case "/v1/sessions": return json(#"{"object":"list","data":[],"has_more":false}"#)
      default: return .complete(status: 404, headers: [:], body: Data())
      }
    }
  }

  @Test("The core connects over live transports, runs scheduled jobs, and opens streams")
  func coreRunsOverTheTransports() async throws {
    let server = try await localServer()
    defer { server.stop() }
    let core = try ClientCore(
      http: URLSessionHttpTransport(), streams: URLSessionEventStreamTransport(),
      sockets: URLSessionWebSocketTransport(), clock: SystemClock(), scheduler: TaskScheduler(),
      secureStore: InMemorySecureStore(), entropy: SystemEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))

    _ = try await core.discoverServer(serverUrl: server.url(for: ""))
    let phase = try await core.connect(serverUrl: server.url(for: ""), expectedUserId: nil)
    guard case .connected(let connected) = phase else {
      Issue.record("phase: \(phase)")
      return
    }
    #expect(connected.userId == "local")
    #expect(await eventually { server.requests.contains { $0.path == "/v1/sessions" } })
    #expect(await eventually { server.requests.contains { $0.path.hasSuffix("/updates") } })
    core.openSession(sessionId: "conv_a")
    #expect(
      await eventually { server.requests.contains { $0.path == "/v1/sessions/conv_a/stream" } })
    core.closeSession(sessionId: "conv_a")
  }

  @Test("Entropy source produces varying bytes and surfaces generator failures")
  func entropySource() throws {
    let source = SystemEntropySource()
    let first = try source.randomBytes(len: 32)
    let second = try source.randomBytes(len: 32)
    #expect(first.count == 32 && first != second)
    #expect(try source.randomBytes(len: 0).isEmpty)

    let failing = SystemEntropySource(fill: { _ in errSecNotAvailable })
    guard case .Unavailable = thrownError({ _ = try failing.randomBytes(len: 32) }) as? EntropyError
    else {
      Issue.record("expected unavailable error")
      return
    }
  }

  @Test("Network path identifies reconnections and interface changes")
  func networkPathReturns() {
    let wifi = NetworkPath(isSatisfied: true, interfaces: ["en0"])
    let none = NetworkPath(isSatisfied: false, interfaces: [])
    #expect(!wifi.isReturn(after: nil))
    #expect(wifi.isReturn(after: none))
    #expect(NetworkPath(isSatisfied: true, interfaces: ["en0", "utun3"]).isReturn(after: wifi))
    #expect(!wifi.isReturn(after: wifi))
    #expect(!none.isReturn(after: wifi))
  }
}
