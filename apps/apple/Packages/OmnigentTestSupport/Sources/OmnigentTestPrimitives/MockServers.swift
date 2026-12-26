public import Dispatch
public import Foundation
public import Network
import OSLog
import Synchronization

/// Failures of the test servers themselves.
public enum TestServerError: Error, Sendable {
  /// The listener became ready without reporting a port.
  case noPort
  /// The server could not write to a connection.
  case sendFailed(String)
}
/// Starts a TCP listener bound to an ephemeral loopback port.
public func startLoopback(
  queueLabel: String, bindIPv4Loopback: Bool = false, configure: (NWParameters) -> Void = { _ in },
  onConnection: @escaping @Sendable (NWConnection, DispatchQueue) -> Void
) async throws -> (NWListener, UInt16) {
  let params = NWParameters.tcp
  if bindIPv4Loopback {
    params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
  } else {
    (params.acceptLocalOnly, params.requiredInterfaceType) = (true, .loopback)
  }
  configure(params)
  let listener =
    bindIPv4Loopback ? try NWListener(using: params) : try NWListener(using: params, on: .any)
  let queue = DispatchQueue(label: queueLabel)
  listener.newConnectionHandler = { onConnection($0, queue) }
  let port: UInt16 = try await withCheckedThrowingContinuation { cont in
    let done = Locked(false)
    let claim: @Sendable () -> Bool = {
      done.with { flag in
        defer { flag = true }
        return !flag
      }
    }
    listener.stateUpdateHandler = { state in
      switch state {
      case .ready where claim():
        if let port = listener.port?.rawValue {
          cont.resume(returning: port)
        } else {
          cont.resume(throwing: TestServerError.noPort)
        }
      case .failed(let err) where claim(): cont.resume(throwing: err)
      default: break
      }
    }
    listener.start(queue: queue)
  }
  return (listener, port)
}
private final class ConnectionBox: @unchecked Sendable {
  let connection: NWConnection
  init(_ connection: NWConnection) { self.connection = connection }
  func receive() async throws -> Data {
    try await withCheckedThrowingContinuation { cont in
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, err in
        if let err { cont.resume(throwing: err) } else { cont.resume(returning: data ?? Data()) }
      }
    }
  }
  func send(_ data: Data, context: NWConnection.ContentContext = .defaultMessage) async throws {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
      connection.send(
        content: data, contentContext: context, isComplete: true,
        completion: .contentProcessed { err in
          if let err { cont.resume(throwing: err) } else { cont.resume() }
        })
    }
  }
  func receiveFrame() async throws -> (NWProtocolWebSocket.Opcode, Data) {
    try await withCheckedThrowingContinuation { cont in
      connection.receiveMessage { content, context, _, err in
        if let err { return cont.resume(throwing: err) }
        let meta =
          context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
          as? NWProtocolWebSocket.Metadata
        cont.resume(returning: (meta?.opcode ?? .cont, content ?? Data()))
      }
    }
  }
  func sendFrame(_ opcode: NWProtocolWebSocket.Opcode, _ content: Data, close: UInt16? = nil)
    async throws
  {
    let meta = NWProtocolWebSocket.Metadata(opcode: opcode)
    if let close { meta.closeCode = .applicationCode(close) }
    try await send(content, context: .init(identifier: "frame", metadata: [meta]))
  }
}
private final class Locked<Value: Sendable>: Sendable {
  let lock: Mutex<Value>
  init(_ value: Value) { lock = Mutex(value) }
  func with<Out: Sendable>(_ body: (inout Value) throws -> Out) rethrows -> Out {
    try lock.withLock { try body(&$0) }
  }
}
private let serverLog = Logger(subsystem: "ai.omnigent.test-support", category: "mock-server")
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
  private let recorded: Locked<[Request]>
  private init(listener: NWListener, port: UInt16, recorded: Locked<[Request]>) {
    (self.listener, self.port, self.recorded) = (listener, port, recorded)
  }
  /// Starts a server answering each request with `handler`.
  public static func start(bindIPv4Loopback: Bool = false, handler: @escaping Handler) async throws
    -> MockHTTPServer
  {
    let recorded = Locked<[Request]>([])
    let label = "omnigent.test.mock-http"
    let (listener, port) = try await startLoopback(
      queueLabel: label, bindIPv4Loopback: bindIPv4Loopback
    ) { conn, queue in
      let box = ConnectionBox(conn)
      Task { await Self.serve(box, queue: queue, handler: handler, recorded: recorded) }
    }
    return MockHTTPServer(listener: listener, port: port, recorded: recorded)
  }
  /// An absolute URL for `path` on this server.
  public func url(for path: String) -> String { "http://127.0.0.1:\(port)\(path)" }
  /// Every request received so far, in arrival order.
  public var requests: [Request] { recorded.with { $0 } }
  /// Stops accepting connections.
  public func stop() { listener.cancel() }
  private static func serve(
    _ box: ConnectionBox, queue: DispatchQueue, handler: Handler, recorded: Locked<[Request]>
  ) async {
    box.connection.start(queue: queue)
    defer { box.connection.cancel() }
    do {
      let req = try await readRequest(box)
      recorded.with { $0.append(req) }
      try await write(handler(req), to: box)
    } catch { serverLog.debug("Mock HTTP ended: \(String(describing: error))") }
  }
  private static func readRequest(_ box: ConnectionBox) async throws -> Request {
    let sep = Data("\r\n\r\n".utf8)
    var (buf, end): (Data, Data.Index?) = (Data(), nil)
    while end == nil {
      let chunk = try await box.receive()
      guard !chunk.isEmpty else { throw TestServerError.sendFailed("closed before request head") }
      buf.append(chunk)
      end = buf.range(of: sep)?.upperBound
    }
    guard let end, let head = String(bytes: buf[..<end], encoding: .utf8) else {
      throw TestServerError.sendFailed("request head is not UTF-8")
    }
    var lines = head.components(separatedBy: "\r\n")
    let parts = lines.removeFirst().split(separator: " ")
    guard parts.count >= 2 else { throw TestServerError.sendFailed("malformed request line") }
    let hdrs = lines.reduce(into: [String: String]()) { map, line in
      if let col = line.firstIndex(of: ":") {
        map[line[..<col].lowercased()] = line[line.index(after: col)...].trimmingCharacters(
          in: .whitespaces)
      }
    }
    let len = Int(hdrs["content-length"] ?? "") ?? 0
    var body = Data(buf[end...])
    while body.count < len {
      let chunk = try await box.receive()
      guard !chunk.isEmpty else { break }
      body.append(chunk)
    }
    let target = String(parts[1])
    let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
    return Request(
      method: parts[0].uppercased(), path: path, target: target, headers: hdrs, body: body)
  }
  private static func write(_ res: Response, to box: ConnectionBox) async throws {
    func head(_ status: Int, _ headers: [String: String]) -> Data {
      let reason =
        [
          200: "OK", 201: "Created", 204: "No Content", 302: "Found", 400: "Bad Request",
          403: "Forbidden", 404: "Not Found", 500: "Internal Server Error",
        ][status] ?? "Status \(status)"
      let lines = headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
      return Data("HTTP/1.1 \(status) \(reason)\r\n\(lines)\r\n".utf8)
    }
    switch res {
    case .complete(let status, var hdrs, let body):
      (hdrs["content-length"], hdrs["connection"]) = (
        hdrs["content-length"] ?? "\(body.count)", "close"
      )
      try await box.send(head(status, hdrs) + body)
    case .streaming(let status, var hdrs, let chunks):
      hdrs["content-type"] = hdrs["content-type"] ?? "text/event-stream; charset=utf-8"
      (hdrs["transfer-encoding"], hdrs["connection"]) = ("chunked", "close")
      try await box.send(head(status, hdrs))
      for await chunk in chunks where !chunk.isEmpty {
        try await box.send(
          Data("\(String(chunk.count, radix: 16))\r\n".utf8) + chunk + Data("\r\n".utf8))
      }
      try await box.send(Data("0\r\n\r\n".utf8))
    }
  }
}
/// A local WebSocket test server built on `NWProtocolWebSocket`.
public final class MockWebSocketServer: Sendable {
  /// The bound port on 127.0.0.1.
  public let port: UInt16
  private let listener: NWListener
  private let state: Locked<([ConnectionBox], [String])>
  private init(listener: NWListener, port: UInt16, state: Locked<([ConnectionBox], [String])>) {
    (self.listener, self.port, self.state) = (listener, port, state)
  }
  /// Starts a server, echoing frames prefixed with `echoPrefix` when set.
  public static func start(echoPrefix: String? = nil) async throws -> MockWebSocketServer {
    let state = Locked<([ConnectionBox], [String])>(([], []))
    let (listener, port) = try await startLoopback(
      queueLabel: "omnigent.test.mock-websocket",
      configure: {
        let webSocket = NWProtocolWebSocket.Options(.version13)
        webSocket.autoReplyPing = true
        $0.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
      },
      onConnection: { conn, queue in
        let box = ConnectionBox(conn)
        state.with { $0.0.append(box) }
        Task { await Self.serve(box, queue: queue, echoPrefix: echoPrefix, state: state) }
      })
    return MockWebSocketServer(listener: listener, port: port, state: state)
  }
  /// The `ws://` URL for the server's socket.
  public var url: String { "ws://127.0.0.1:\(port)/socket" }
  /// Every text frame received so far, in arrival order.
  public var receivedTexts: [String] { state.with { $0.1 } }
  private func broadcast(_ opcode: NWProtocolWebSocket.Opcode, _ data: Data, close: UInt16? = nil)
    async throws
  { for box in state.with({ $0.0 }) { try await box.sendFrame(opcode, data, close: close) } }
  /// Sends one text frame to every connected client.
  public func sendText(_ text: String) async throws { try await broadcast(.text, Data(text.utf8)) }
  /// Sends one binary frame to every connected client.
  public func sendBinary(_ bytes: Data) async throws { try await broadcast(.binary, bytes) }
  /// Sends a close frame to every connected client.
  public func sendClose(code: UInt16, reason: String) async throws {
    try await broadcast(.close, Data(reason.utf8), close: code)
  }
  /// Drops the underlying connections without a WebSocket close handshake.
  public func disconnectClients() {
    for box in state.with({ $0.0 }) { box.connection.forceCancel() }
  }
  /// Stops accepting connections.
  public func stop() { listener.cancel() }
  private static func serve(
    _ box: ConnectionBox, queue: DispatchQueue, echoPrefix: String?,
    state: Locked<([ConnectionBox], [String])>
  ) async {
    defer {
      state.with { $0.0.removeAll { $0 === box } }
      box.connection.cancel()
    }
    box.connection.start(queue: queue)
    while let (opcode, content) = try? await box.receiveFrame() {
      switch opcode {
      case .text:
        // swiftlint:disable:next optional_data_string_conversion
        let text = String(decoding: content, as: UTF8.self)
        state.with { $0.1.append(text) }
        if let echoPrefix, (try? await box.sendFrame(.text, Data((echoPrefix + text).utf8))) == nil
        {
          return
        }
      case .binary:
        if let echoPrefix,
          (try? await box.sendFrame(.binary, Data(echoPrefix.utf8) + content)) == nil
        {
          return
        }
      case .close: return
      default: continue
      }
    }
  }
}
