import Foundation
import OmnigentCoreFFI
import Synchronization
import Testing

private final class TestHost: HttpTransport, EventStreamTransport, WebSocketTransport, Clock,
  Scheduler, SecureStore, EntropySource
{
  private let result: Result<HttpResponse, TransportError>
  private let sent = Mutex<[HttpRequest]>([])
  private let unused = TransportError.Other(message: "unused")
  init(_ result: Result<HttpResponse, TransportError>) { self.result = result }
  var requests: [HttpRequest] { sent.withLock { $0 } }
  func core() throws -> ClientCore {
    try ClientCore(
      http: self, streams: self, sockets: self, clock: self, scheduler: self, secureStore: self,
      entropy: self, config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
  }
  func send(request: HttpRequest) async throws -> HttpResponse {
    sent.withLock { $0.append(request) }
    await Task.yield()
    return try result.get()
  }
  func openStream(request: HttpRequest, sink: ByteSink) throws -> any StreamHandle { throw unused }
  func openSocket(request: HttpRequest, sink: MessageSink) throws -> any WebSocketHandle {
    throw unused
  }
  func monotonicMs() -> UInt64 { 0 }
  func unixTimeMs() -> UInt64 { 0 }
  func sleep(delayMs: UInt64) async { await Task.yield() }
  func spawn(task: CoreTask) { Task { await task.run() } }
  func get(key: SecureStoreKey) async throws -> Data? { await Task<Data?, Never> { nil }.value }
  func set(key: SecureStoreKey, value: Data) async throws { await Task.yield() }
  func delete(key: SecureStoreKey) async throws { await Task.yield() }
  func randomBytes(len: UInt32) throws -> Data { Data(repeating: 7, count: Int(len)) }
}
private func jsonResp(_ body: Data, _ status: UInt16 = 200) -> HttpResponse {
  .init(
    status: status,
    headers: [.init(name: "Content-Type", value: "application/json; charset=utf-8")], body: body)
}
private func fixture(_ name: String) throws -> Data {
  var root = URL(filePath: #filePath)
  for _ in 0..<7 { root.deleteLastPathComponent() }
  return try Data(contentsOf: root.appending(path: "client-core/fixtures/manifest/\(name)"))
}
@Suite struct ClientCoreFFITests {
  @Test func discoveryErrorsAndVersion() async throws {
    let srv = "https://omnigent.example.com"
    let oidcHost = TestHost(.success(jsonResp(try fixture("oidc.json"))))
    let oidc = try await oidcHost.core().discoverServer(serverUrl: "localhost:6767/omnigent")
    let unk = try await TestHost(.success(jsonResp(try fixture("unknown-mode.json")))).core()
      .discoverServer(serverUrl: srv)
    let miss = try await TestHost(.success(jsonResp(Data("{}".utf8), 404))).core()
      .discoverServer(serverUrl: srv + "/")
    let exp = ServerDiscovery(
      baseUrl: "http://localhost:6767/omnigent", serverName: "Omnigent Dev",
      serverVersion: "0.18.0", minClientVersion: nil, authMode: .oidc,
      nativeRedirectUris: [
        "ai.omnigent.android:/oauth/callback", "ai.omnigent.ios:/oauth/callback",
      ])
    let req = try #require(oidcHost.requests.first)
    #expect(
      oidc == exp && oidcHost.requests.count == 1 && req.method == "GET" && req.body == nil
        && req.url == "http://localhost:6767/.well-known/omnigent.json"
        && req.headers == [.init(name: "Accept", value: "application/json")]
        && unk.authMode == .unknown(value: "saml") && miss.baseUrl == srv && miss.authMode == nil
        && !coreVersion().isEmpty)
    let msg = "The Internet connection appears to be offline."
    let errCases = [
      (
        Result<HttpResponse, TransportError>.failure(.Offline(message: msg)), srv,
        CoreError.Transport(kind: .offline, message: "offline: \(msg)")
      ),
      (.success(jsonResp(Data("boom".utf8), 503)), srv, .HttpStatus(status: 503, body: "boom")),
      (.success(jsonResp(Data())), "  ", .InvalidUrl(message: "Server URL is empty.")),
    ]
    for (reply, url, err) in errCases {
      let host = TestHost(reply)
      await #expect(throws: err) { try await host.core().discoverServer(serverUrl: url) }
      if url == "  " { #expect(host.requests.isEmpty) }
    }
  }
}
