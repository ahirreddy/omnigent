public import Foundation
import Network
import OSLog
import Synchronization

/// A local HTTP/1.1 test server bound to an ephemeral loopback port.
public final class MockHTTPServer: Sendable {
  /// A received HTTP request with lowercased header names.
  public struct Request: Sendable, Equatable {
    /// The HTTP method, upper case.
    public let method: String
    /// The path without the query string.
    public let path: String
    /// The request target, path and query.
    public let target: String
    /// The request headers, with lowercased names.
    public let headers: [String: String]
    /// The request body.
    public let body: Data
  }
  /// How the server answers one request.
  public enum Response: Sendable {
    /// A complete response with a `Content-Length` body.
    case complete(status: Int, headers: [String: String], body: Data)
    /// A chunked streaming response; empty chunks are skipped.
    case streaming(status: Int, headers: [String: String], chunks: AsyncStream<Data>)
  }
  /// Answers one request on the server's connection task.
  public typealias Handler = @Sendable (Request) -> Response
  /// The bound port on 127.0.0.1.
  public let port: UInt16
  private let listener: NWListener
  private let core: HTTPConnectionCore
  private init(listener: NWListener, port: UInt16, core: HTTPConnectionCore) {
    (self.listener, self.port, self.core) = (listener, port, core)
  }
  /// Starts a server answering each request with `handler`.
  public static func start(handler: @escaping Handler) async throws -> MockHTTPServer {
    let core = HTTPConnectionCore(handler: handler)
    let (listener, port) = try await ListenerStart.startLoopback(
      queueLabel: "omnigent.test.mock-http"
    ) { box, queue in Task { await core.serve(box, queue: queue) } }
    return MockHTTPServer(listener: listener, port: port, core: core)
  }
  /// An absolute URL for `path` on this server.
  public func url(for path: String) -> String { "http://127.0.0.1:\(port)\(path)" }
  /// Every request received so far, in arrival order.
  public var requests: [Request] { core.recorded.withLock { $0 } }
  /// Stops accepting connections.
  public func stop() { listener.cancel() }
}
private final class HTTPConnectionCore: Sendable {
  let handler: MockHTTPServer.Handler
  let recorded = Mutex<[MockHTTPServer.Request]>([])
  init(handler: @escaping MockHTTPServer.Handler) { self.handler = handler }
  func serve(_ box: ConnectionBox, queue: DispatchQueue) async {
    box.connection.start(queue: queue)
    defer { box.connection.cancel() }
    do {
      let request = try await readRequest(box)
      _ = (recorded.withLock { $0.append(request) }, try await write(handler(request), to: box))
    } catch { Logger.mockHTTP.debug("Mock HTTP connection ended: \(String(describing: error))") }
  }
  private func readRequest(_ box: ConnectionBox) async throws -> MockHTTPServer.Request {
    let terminator = Data("\r\n\r\n".utf8)
    var (buffer, headEnd): (Data, Data.Index?) = (Data(), nil)
    while headEnd == nil {
      let chunk = try await box.receive()
      guard !chunk.isEmpty else {
        throw TestServerError.sendFailed("connection closed before the request head ended")
      }
      buffer.append(chunk)
      headEnd = buffer.range(of: terminator)?.upperBound
    }
    guard let headEnd, let head = String(bytes: buffer[..<headEnd], encoding: .utf8) else {
      throw TestServerError.sendFailed("request head is not UTF-8")
    }
    var lines = head.components(separatedBy: "\r\n")
    let requestLine = lines.removeFirst().split(separator: " ")
    guard requestLine.count >= 2 else { throw TestServerError.sendFailed("malformed request line") }
    var headers: [String: String] = [:]
    for line in lines where !line.isEmpty {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(
        in: .whitespaces)
    }
    let contentLength = Int(headers["content-length"] ?? "") ?? 0
    var body = Data(buffer[headEnd...])
    while body.count < contentLength {
      let chunk = try await box.receive()
      guard !chunk.isEmpty else { break }
      body.append(chunk)
    }
    let target = String(requestLine[1])
    let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
    return MockHTTPServer.Request(
      method: String(requestLine[0]).uppercased(), path: path, target: target, headers: headers,
      body: body)
  }
  private func write(_ response: MockHTTPServer.Response, to box: ConnectionBox) async throws {
    switch response {
    case .complete(let status, var allHeaders, let body):
      allHeaders["content-length"] = allHeaders["content-length"] ?? "\(body.count)"
      allHeaders["connection"] = "close"
      try await box.send(Self.headData(status: status, headers: allHeaders) + body)
    case .streaming(let status, var allHeaders, let chunks):
      allHeaders["content-type"] = allHeaders["content-type"] ?? "text/event-stream; charset=utf-8"
      (allHeaders["transfer-encoding"], allHeaders["connection"]) = ("chunked", "close")
      try await box.send(Self.headData(status: status, headers: allHeaders))
      for await chunk in chunks where !chunk.isEmpty {
        let len = Data("\(String(chunk.count, radix: 16))\r\n".utf8)
        try await box.send(len + chunk + Data("\r\n".utf8))
      }
      try await box.send(Data("0\r\n\r\n".utf8))
    }
  }
  private static func headData(status: Int, headers: [String: String]) -> Data {
    let lines = headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
    return Data("HTTP/1.1 \(status) \(reasonPhrase(for: status))\r\n\(lines)\r\n".utf8)
  }
  private static func reasonPhrase(for status: Int) -> String {
    switch status {
    case 200: "OK"
    case 201: "Created"
    case 302: "Found"
    case 400: "Bad Request"
    case 403: "Forbidden"
    case 404: "Not Found"
    case 500: "Internal Server Error"
    default: "Status \(status)"
    }
  }
}
extension Logger {
  static let mockHTTP = Logger(subsystem: "ai.omnigent.test-support", category: "mock-http")
}
