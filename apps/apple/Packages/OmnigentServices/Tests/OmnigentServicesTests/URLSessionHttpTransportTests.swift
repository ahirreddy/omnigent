import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentServices

final class StubURLProtocol: URLProtocol {
  enum Reply: Sendable {
    case response(status: Int, headers: [String: String], body: Data)
    case failure(URLError)
    case notHTTP
  }

  struct Recorded: Sendable {
    var method: String?
    var url: URL?
    var headers: [String: String]
  }

  static let reply = Mutex<Reply>(.failure(URLError(.unknown)))
  static let recorded = Mutex<[Recorded]>([])
  static let routes = Mutex<[String: Reply]>([:])

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    Self.recorded.withLock {
      $0.append(
        Recorded(
          method: request.httpMethod, url: request.url, headers: request.allHTTPHeaderFields ?? [:])
      )
    }
    let route = request.url.flatMap { url in Self.routes.withLock { $0[url.absoluteString] } }
    switch route ?? Self.reply.withLock({ $0 }) {
    case .failure(let error):
      client?.urlProtocol(self, didFailWithError: error)
    case .notHTTP:
      let response = URLResponse(
        url: request.url ?? URL(filePath: "/"), mimeType: nil, expectedContentLength: 0,
        textEncodingName: nil)
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
    case .response(let status, let headers, let body):
      guard let url = request.url,
        let response = HTTPURLResponse(
          url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.badURL))
        return
      }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: body)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}

@Suite(.serialized) struct URLSessionHttpTransportTests {
  private func makeTransport() -> URLSessionHttpTransport {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    StubURLProtocol.recorded.withLock { $0.removeAll() }
    return URLSessionHttpTransport(session: URLSession(configuration: configuration))
  }

  @Test func sendsRequestsReturnsNon2xxAndRejectsInvalidOrNonHTTPResponses() async throws {
    let transport = makeTransport()
    let body = Data(#"{"ok":true}"#.utf8)
    StubURLProtocol.reply.withLock {
      $0 = .response(status: 200, headers: ["Content-Type": "application/json"], body: body)
    }
    let ok = try await transport.send(
      request: HttpRequest(
        method: "GET", url: "http://127.0.0.1:6767/.well-known/omnigent.json",
        headers: [HttpHeader(name: "Accept", value: "application/json")], body: nil))
    #expect(ok.status == 200 && ok.body == body)
    #expect(StubURLProtocol.recorded.withLock { $0.first?.headers["Accept"] } == "application/json")

    StubURLProtocol.reply.withLock {
      $0 = .response(status: 404, headers: [:], body: Data("missing".utf8))
    }
    let missing = try await transport.send(
      request: HttpRequest(
        method: "GET", url: "http://127.0.0.1:6767/missing", headers: [], body: nil))
    #expect(missing.status == 404 && String(bytes: missing.body, encoding: .utf8) == "missing")

    StubURLProtocol.reply.withLock { $0 = .notHTTP }
    await #expect(throws: TransportError.self) {
      _ = try await transport.send(
        request: HttpRequest(method: "GET", url: "http://127.0.0.1:1/plain", headers: [], body: nil))
    }
    await #expect(throws: TransportError.self) {
      _ = try await transport.send(
        request: HttpRequest(method: "GET", url: "not a url", headers: [], body: nil))
    }
  }

  @Test func sessionEventsUseHeldTimeoutAndDefaultSessionIsStateless() {
    let req = { (method: String, path: String) in
      HttpRequest(method: method, url: "http://127.0.0.1:6767\(path)", headers: [], body: nil)
    }
    #expect(URLSessionHttpTransport.isHeldForTheUser(req("POST", "/v1/sessions/conv_a/events")))
    #expect(
      URLSessionHttpTransport.isHeldForTheUser(
        req("POST", "/api/2.0/omnigent/v1/sessions/conv_a/events")))
    #expect(!URLSessionHttpTransport.isHeldForTheUser(req("GET", "/v1/sessions/conv_a/events")))
    #expect(!URLSessionHttpTransport.isHeldForTheUser(req("POST", "/v1/sessions")))
    #expect(
      URLSessionHttpTransport.makeHeldSession().configuration.timeoutIntervalForRequest == 86_400)

    let config = URLSessionHttpTransport.makeDefaultSession().configuration
    #expect(config.httpCookieStorage == nil && !config.httpShouldSetCookies)
    #expect(config.urlCache == nil && !config.waitsForConnectivity)
    #expect(config.timeoutIntervalForRequest == 30)
  }

  @Test func redirectsAreNotFollowedAndUploadReportsProgress() async throws {
    let server = try await MockHTTPServer.start { _ in
      .complete(status: 307, headers: ["Location": "/elsewhere"], body: Data())
    }
    defer { server.stop() }
    let body = Data(repeating: 65, count: 256 * 1024)
    let fractions = Mutex<[Double]>([])
    let response = try await URLSessionHttpTransport().upload(
      HttpRequest(method: "POST", url: server.url(for: "/files"), headers: [], body: body)
    ) { fraction in fractions.withLock { $0.append(fraction) } }
    let sent = fractions.withLock { $0 }
    #expect(sent.last == 1 && sent == sent.sorted())
    #expect(response.status == 307)
    #expect(server.requests.map(\.path) == ["/files"])
    #expect(server.requests.first?.body == body)
  }

  @Test func publicPullRequestImagesFollowOnlySignedHostWithoutCredentials() async throws {
    let signed = try #require(
      URL(string: "https://private-user-images.githubusercontent.com/fixture/original"))
    #expect(
      PublicPullRequestImage.signedDestination("chart?name=a", relativeTo: signed)?.absoluteString
        == "https://private-user-images.githubusercontent.com/fixture/chart?name=a")
    for invalid in [
      "https://example.org/image", "http://private-user-images.githubusercontent.com/chart",
      "../chart",
    ] {
      #expect(PublicPullRequestImage.signedDestination(invalid, relativeTo: signed) == nil)
    }

    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    StubURLProtocol.reply.withLock {
      $0 = .response(status: 200, headers: ["Content-Type": "image/png"], body: Data("bad".utf8))
    }
    await #expect(throws: PublicPullRequestImage.Unavailable.self) {
      try await PublicPullRequestImage.read(UUID(), configuration: config)
    }
  }

  @Test func transportErrorMappingClassifiesNetworkFailures() {
    guard
      case .Offline = TransportErrorMapping.map(URLError(.cannotConnectToHost)),
      case .Other = TransportErrorMapping.map(URLError(.networkConnectionLost)),
      case .Timeout = TransportErrorMapping.map(URLError(.timedOut)),
      case .Cancelled = TransportErrorMapping.map(CancellationError()),
      case .Tls = TransportErrorMapping.map(URLError(.serverCertificateUntrusted))
    else {
      Issue.record("unexpected TransportErrorMapping classification")
      return
    }
    guard case .offline = TransportErrorMapping.connectionFailure(from: URLError(.networkConnectionLost))
    else {
      Issue.record("lost connection should end streams as offline")
      return
    }
  }

  @Test func refusedRequestLogRedactsSecretsAndSkipsSuccesses() throws {
    var refused = URLRequest(
      url: try #require(
        URL(string: "https://user:secret@example.test/v1/skills?session_id=conv_1&path=%2Fhome")))
    refused.setValue("host_a", forHTTPHeaderField: "X-Databricks-Omnigent-Slice-Key")
    refused.setValue("Bearer token-value", forHTTPHeaderField: "Authorization")
    let line = try #require(
      RefusedRequestLine.make(refused, status: 400, body: Data(#"{"error":"bad"}"#.utf8)))
    #expect(line.contains("HTTP 400 GET https://example.test/v1/skills key=host_a"))
    #expect(line.contains("query=session_id,path"))
    for hidden in ["conv_1", "secret", "token-value"] { #expect(!line.contains(hidden)) }
    #expect(RefusedRequestLine.make(refused, status: 200, body: Data("ok".utf8)) == nil)
  }
}
