public import Foundation
import Synchronization

/// A `URLProtocol` test stub returning a configurable HTTP reply, or a bare `URLResponse` when cleared.
public final class StubURLProtocol: URLProtocol {
  /// One scripted HTTP response.
  public struct Reply: Sendable {
    /// The HTTP status code.
    public let status: Int
    /// The HTTP header fields.
    public let headers: [String: String]
    /// The response body bytes.
    public let body: Data
    /// Creates a scripted response.
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
      (self.status, self.headers, self.body) = (status, headers, body)
    }
  }
  private static let reply = Mutex<Reply?>(nil)
  /// Sets the HTTP reply served to subsequent requests.
  public static func set(
    _ status: Int, headers: [String: String] = [:], body: Data = Data()
  ) { reply.withLock { $0 = Reply(status: status, headers: headers, body: body) } }
  /// Clears the scripted reply so requests receive a non-HTTP `URLResponse`.
  public static func clear() { reply.withLock { $0 = nil } }
  /// Returns `true` for every request.
  override public static func canInit(with request: URLRequest) -> Bool { true }
  /// Returns `request` unchanged.
  override public static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  /// Stops loading (no-op).
  override public func stopLoading() {}
  /// Delivers the scripted reply or a bare `URLResponse` to `client`.
  override public func startLoading() {
    let (target, current) = (request.url ?? URL(filePath: "/"), Self.reply.withLock { $0 })
    let response =
      current.flatMap {
        HTTPURLResponse(
          url: target, statusCode: $0.status, httpVersion: "HTTP/1.1", headerFields: $0.headers)
      }
      ?? URLResponse(url: target, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if let body = current?.body, !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
    client?.urlProtocolDidFinishLoading(self)
  }
}
