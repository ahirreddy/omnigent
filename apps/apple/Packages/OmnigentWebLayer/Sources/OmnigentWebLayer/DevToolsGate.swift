internal import CryptoKit
internal import Foundation
internal import Network
internal import Synchronization
internal import os

/// Where an agent's DevTools proxy reaches this Mac's browser: `ws://127.0.0.1:<port><path>`.
/// The path carries a secret for one scope, so treat it like a password: never log it.
nonisolated public struct AgentDevToolsEndpoint: Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// The loopback TCP port.
  public let port: Int
  /// `/devtools/browser/<secret>`.
  public let path: String

  /// The port only: interpolating an endpoint into a log line must not leak its secret.
  public var description: String { "127.0.0.1:\(port) (secret path withheld)" }
  /// Same as `description`.
  public var debugDescription: String { description }
}

/// The loopback WebSocket front of Chromium's DevTools pipe.
///
/// It listens only while an agent needs it: the first `endpoint(scope:)` opens it, and it closes
/// once no connection has been open for `idleTimeout`. Each scope (an Omnigent session) gets its
/// own random secret, which the request path must carry; anything else is refused before the
/// WebSocket opens, as is any request from a web page (an `Origin` header) or for another host.
/// Accepted connections share the pipe through `DevToolsMultiplexer`.
nonisolated final class DevToolsGate: Sendable {
  /// The log of the agent DevTools pieces. Never given a secret or a message's content.
  static let log = Logger(subsystem: "ai.omnigent.weblayer", category: "devtools")
  static let pathPrefix = "/devtools/browser/"
  /// Largest request head accepted before the request is refused.
  static let maximumHeadBytes = 16 * 1024
  /// Largest message an agent may send.
  static let maximumMessageBytes = 64 * 1024 * 1024

  private struct State {
    var listener: NWListener?
    var port: UInt16?
    var startWaiters: [CheckedContinuation<Result<UInt16, WebLayerError>, Never>] = []
    var secrets: [String: String] = [:]
    var connections: [ObjectIdentifier: GateConnection] = [:]
    /// Bumped by every connection and idle check, so only the latest check may close.
    var idleGeneration = 0
    var closed = false
  }

  private let multiplexer: DevToolsMultiplexer
  private let idleTimeout: Duration
  private let queue = DispatchQueue(label: "ai.omnigent.weblayer.devtools-gate")
  private let state = Mutex(State())

  /// Creates a gate. Nothing listens until `endpoint(scope:)`.
  /// - Parameters:
  ///   - multiplexer: The pipe's multiplexer.
  ///   - idleTimeout: How long the gate stays open with no connection.
  init(multiplexer: DevToolsMultiplexer, idleTimeout: Duration = .seconds(60)) {
    self.multiplexer = multiplexer
    self.idleTimeout = idleTimeout
  }

  /// Whether the gate is listening.
  var isListening: Bool { state.withLock { $0.listener != nil } }

  /// How many WebSocket connections are open.
  var connectionCount: Int { state.withLock { $0.connections.count } }

  /// Opens the gate if needed and returns `scope`'s endpoint. A scope keeps its secret while the
  /// gate stays open.
  /// - Throws: `.devToolsFailed` when no loopback port can be opened.
  func endpoint(scope: String) async throws(WebLayerError) -> AgentDevToolsEndpoint {
    let port = try await listen().get()
    let secret = state.withLock { state in
      if let existing = state.secrets.first(where: { $0.value == scope })?.key { return existing }
      let fresh = Self.randomSecret()
      state.secrets[fresh] = scope
      return fresh
    }
    scheduleIdleCheck()
    return AgentDevToolsEndpoint(port: Int(port), path: Self.pathPrefix + secret)
  }

  /// Stops listening, closes every connection and forgets every secret.
  func close() {
    let closing = state.withLock { state in
      let open = state
      state = State(idleGeneration: state.idleGeneration + 1, closed: state.closed)
      return open
    }
    closing.listener?.cancel()
    for connection in closing.connections.values { connection.cancel() }
    for waiter in closing.startWaiters {
      waiter.resume(returning: .failure(Self.failure("The gate closed while opening.")))
    }
  }

  /// Closes the gate for good, when the browser behind it is gone.
  func shutDown() {
    state.withLock { $0.closed = true }
    close()
  }

  /// The scope a request path's secret opens, if any. Compares in constant time.
  func scope(forPath path: String) -> String? {
    guard path.hasPrefix(Self.pathPrefix) else { return nil }
    let offered = Data(path.dropFirst(Self.pathPrefix.count).utf8)
    return state.withLock { state in
      var match: String?
      for (secret, scope) in state.secrets
      where Self.constantTimeEqual(Data(secret.utf8), offered) {
        match = scope
      }
      return match
    }
  }

  // MARK: Listener

  private func listen() async -> Result<UInt16, WebLayerError> {
    await withCheckedContinuation { continuation in
      let action = state.withLock { state -> ListenAction in
        if state.closed { return .fail }
        if let port = state.port { return .ready(port) }
        state.startWaiters.append(continuation)
        return state.listener == nil ? .start : .wait
      }
      switch action {
      case .fail:
        continuation.resume(returning: .failure(Self.failure("The browser has exited.")))
      case .ready(let port):
        continuation.resume(returning: .success(port))
      case .wait:
        break
      case .start:
        startListener()
      }
    }
  }

  private enum ListenAction {
    case fail
    case ready(UInt16)
    case wait, start
  }

  private func startListener() {
    let parameters = NWParameters.tcp
    parameters.acceptLocalOnly = true
    parameters.requiredInterfaceType = .loopback
    let listener: NWListener
    do {
      listener = try NWListener(using: parameters, on: .any)
    } catch {
      finishStart(.failure(Self.failure("No loopback port: \(error)")))
      return
    }
    state.withLock { $0.listener = listener }
    listener.stateUpdateHandler = { [weak self, weak listener] newState in
      guard let self else { return }
      switch newState {
      case .ready:
        if let port = listener?.port?.rawValue {
          state.withLock { $0.port = port }
          finishStart(.success(port))
        } else {
          finishStart(.failure(Self.failure("The listener reported no port.")))
          close()
        }
      case .failed(let error):
        Self.log.error("The DevTools gate failed: \(error.localizedDescription)")
        finishStart(.failure(Self.failure("The listener failed: \(error)")))
        close()
      default:
        break
      }
    }
    listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
    listener.start(queue: queue)
  }

  private func finishStart(_ result: Result<UInt16, WebLayerError>) {
    let waiters = state.withLock { state in
      defer { state.startWaiters = [] }
      return state.startWaiters
    }
    for waiter in waiters { waiter.resume(returning: result) }
  }

  private func accept(_ connection: NWConnection) {
    let gateConnection = GateConnection(
      connection: connection, multiplexer: multiplexer,
      scopeForPath: { [weak self] path in self?.scope(forPath: path) })
    let key = ObjectIdentifier(gateConnection)
    state.withLock { state in
      state.connections[key] = gateConnection
      state.idleGeneration += 1
    }
    gateConnection.start(queue: queue) { [weak self] in
      guard let self else { return }
      let empty = state.withLock { state in
        state.connections[key] = nil
        return state.connections.isEmpty
      }
      if empty { scheduleIdleCheck() }
    }
  }

  private func scheduleIdleCheck() {
    let generation = state.withLock { state in
      state.idleGeneration += 1
      return state.idleGeneration
    }
    let seconds =
      Double(idleTimeout.components.seconds) + Double(idleTimeout.components.attoseconds) / 1e18
    queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
      guard let self else { return }
      let idle = state.withLock { state in
        state.idleGeneration == generation && state.connections.isEmpty && state.listener != nil
      }
      guard idle else { return }
      Self.log.info("The DevTools gate closes: no agent used it for a while.")
      close()
    }
  }

  // MARK: Helpers

  static func randomSecret() -> String {
    var generator = SystemRandomNumberGenerator()
    return (0..<32).map { _ in UInt8.random(in: 0...255, using: &generator).hexByte }.joined()
  }

  static func constantTimeEqual(_ left: Data, _ right: Data) -> Bool {
    guard left.count == right.count else { return false }
    var difference: UInt8 = 0
    for (leftByte, rightByte) in zip(left, right) { difference |= leftByte ^ rightByte }
    return difference == 0
  }

  static func failure(_ message: String) -> WebLayerError {
    .devToolsFailed(method: "gate", message: message)
  }
}

/// One TCP connection to the DevTools gate: the HTTP upgrade (`GateHandshake`), then RFC 6455
/// frames (`WebSocketFrame`) whose text messages go to the multiplexer.
nonisolated final class GateConnection: Sendable {
  private enum Phase {
    case head, open, closed
  }

  private struct State {
    var phase = Phase.head
    var buffer = Data()
    var message = Data()
    var messageOpen = false
    var clientID: DevToolsMultiplexer.ClientID?
    var onEnd: (@Sendable () -> Void)?
  }

  private let connection: NWConnection
  private let multiplexer: DevToolsMultiplexer
  private let scopeForPath: @Sendable (String) -> String?
  private let state = Mutex(State())

  /// Wraps an accepted connection.
  /// - Parameters:
  ///   - connection: The TCP connection.
  ///   - multiplexer: The pipe's multiplexer.
  ///   - scopeForPath: The scope a request path's secret opens, or `nil`.
  init(
    connection: NWConnection, multiplexer: DevToolsMultiplexer,
    scopeForPath: @escaping @Sendable (String) -> String?
  ) {
    self.connection = connection
    self.multiplexer = multiplexer
    self.scopeForPath = scopeForPath
  }

  /// Starts reading; `onEnd` runs once when the connection ends.
  func start(queue: DispatchQueue, onEnd: @escaping @Sendable () -> Void) {
    state.withLock { $0.onEnd = onEnd }
    connection.stateUpdateHandler = { [weak self] newState in
      switch newState {
      case .failed, .cancelled: self?.finish()
      default: break
      }
    }
    connection.start(queue: queue)
    receive()
  }

  /// Drops the connection.
  func cancel() {
    connection.cancel()
    finish()
  }

  /// Sends one text message.
  func sendText(_ payload: Data) {
    send(WebSocketFrame.encode(opcode: WebSocketFrame.text, payload))
  }

  private static let readSize = 1 << 20

  private func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { [weak self] in
      self?.received($0, isComplete: $2, error: $3)
    }
  }

  private func received(_ content: Data?, isComplete: Bool, error: NWError?) {
    if let content { consume(content) }
    if error != nil || isComplete {
      cancel()
    } else if state.withLock({ $0.phase != .closed }) {
      receive()
    }
  }

  private func consume(_ bytes: Data) {
    let phase = state.withLock { state in
      state.buffer.append(bytes)
      return state.phase
    }
    switch phase {
    case .head: readHead()
    case .open: readFrames()
    case .closed: break
    }
  }

  private func readHead() {
    let head = state.withLock { state -> Data? in
      guard let end = state.buffer.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
      let head = Data(state.buffer[state.buffer.startIndex..<end.lowerBound])
      state.buffer = Data(state.buffer[end.upperBound...])
      return head
    }
    guard let head else {
      if state.withLock({ $0.buffer.count }) > DevToolsGate.maximumHeadBytes {
        refuse(GateHandshake.Refusal(code: 431, reason: "Request Header Fields Too Large"))
      }
      return
    }
    switch GateHandshake.check(head, scopeForPath: scopeForPath) {
    case .failure(let refusal):
      refuse(refusal)
    case .success(let accepted):
      open(accepted)
    }
  }

  private func open(_ accepted: GateHandshake.Accepted) {
    send(Data(GateHandshake.switchingProtocols(key: accepted.key).utf8))
    let id = multiplexer.addClient(
      scope: accepted.scope,
      send: { [weak self] data in self?.sendText(data) },
      close: { [weak self] in self?.close(code: 1011, reason: "The browser exited.") })
    state.withLock { state in
      state.clientID = id
      state.phase = .open
    }
    readFrames()
  }

  private func refuse(_ refusal: GateHandshake.Refusal) {
    DevToolsGate.log.info("The DevTools gate refused a connection: \(refusal.code)")
    state.withLock { $0.phase = .closed }
    connection.send(
      content: Data(GateHandshake.refusal(refusal).utf8),
      completion: .contentProcessed { [weak self] _ in self?.cancel() })
  }

  private func readFrames() {
    while true {
      let next = state.withLock { state in WebSocketFrame.take(from: &state.buffer) }
      switch next {
      case nil:
        return
      case .failure(let problem):
        close(code: problem.code, reason: problem.reason)
        return
      case .success(let frame):
        guard handle(frame) else { return }
      }
    }
  }

  /// Handles one frame; returns false once the connection is closing.
  private func handle(_ frame: WebSocketFrame) -> Bool {
    switch frame.opcode {
    case WebSocketFrame.continuation, WebSocketFrame.text, WebSocketFrame.binary:
      return collect(frame)
    case WebSocketFrame.close:
      close(code: 1000, reason: "")
      return false
    case WebSocketFrame.ping:
      send(WebSocketFrame.encode(opcode: WebSocketFrame.pong, frame.payload))
      return true
    case WebSocketFrame.pong:
      return true
    default:
      close(code: 1002, reason: "Unknown opcode")
      return false
    }
  }

  /// Adds a data frame to the message it belongs to and passes on a finished message.
  private func collect(_ frame: WebSocketFrame) -> Bool {
    let finished = state.withLock { state -> Data? in
      if frame.opcode != WebSocketFrame.continuation {
        state.message = Data()
        state.messageOpen = true
      }
      guard state.messageOpen else { return nil }
      state.message.append(frame.payload)
      guard frame.final else { return nil }
      state.messageOpen = false
      defer { state.message = Data() }
      return state.message
    }
    guard let finished else { return true }
    guard finished.count <= DevToolsGate.maximumMessageBytes else {
      close(code: 1009, reason: "Message too big")
      return false
    }
    if let id = state.withLock({ $0.clientID }) { multiplexer.clientMessage(id, finished) }
    return true
  }

  private func send(_ data: Data) {
    connection.send(
      content: data,
      completion: .contentProcessed { [weak self] error in
        if error != nil { self?.cancel() }
      })
  }

  private func close(code: UInt16, reason: String) {
    let wasOpen = state.withLock { state in
      defer { state.phase = .closed }
      return state.phase == .open
    }
    guard wasOpen else { return }
    var payload = Data([UInt8(code >> 8), UInt8(code & 0xFF)])
    payload.append(Data(reason.utf8))
    send(WebSocketFrame.encode(opcode: WebSocketFrame.close, payload))
    connection.send(
      content: nil, isComplete: true,
      completion: .contentProcessed { [weak self] _ in self?.cancel() })
  }

  private func finish() {
    let ended = state.withLock { state in
      defer {
        state.phase = .closed
        state.clientID = nil
        state.onEnd = nil
      }
      return (state.clientID, state.onEnd)
    }
    if let id = ended.0 { multiplexer.removeClient(id) }
    ended.1?()
  }
}

/// The DevTools gate's HTTP upgrade: which requests may open a WebSocket, and the answers.
nonisolated enum GateHandshake {
  /// Why a request is refused, as an HTTP status (or, once open, a WebSocket close code).
  struct Refusal: Error, Equatable {
    let code: UInt16
    let reason: String

    static let forbidden = Self(code: 403, reason: "Forbidden")
  }

  /// An accepted upgrade: the scope its secret opens and its WebSocket key.
  struct Accepted: Equatable {
    let scope: String
    let key: String
  }

  /// Checks an upgrade request's head (without the blank line).
  /// - Parameters:
  ///   - head: The request line and headers.
  ///   - scopeForPath: The scope a path's secret opens, or `nil`.
  /// - Returns: The accepted upgrade, or the refusal to send.
  static func check(_ head: Data, scopeForPath: (String) -> String?) -> Result<Accepted, Refusal> {
    guard let text = String(bytes: head, encoding: .utf8) else {
      return .failure(Refusal(code: 400, reason: "Bad Request"))
    }
    let lines = text.components(separatedBy: "\r\n")
    let requestLine = lines.first?.split(separator: " ") ?? []
    guard requestLine.count == 3, requestLine[0] == "GET" else {
      return .failure(Refusal(code: 405, reason: "Method Not Allowed"))
    }
    let headers = Self.headers(lines.dropFirst())
    // A web page can open WebSockets to loopback; browsers always send its origin.
    guard headers["origin"] == nil else { return .failure(.forbidden) }
    let host = headers["host"]?.split(separator: ":").first.map(String.init) ?? ""
    guard host == "127.0.0.1" || host == "localhost" else { return .failure(.forbidden) }
    guard let scope = scopeForPath(String(requestLine[1])) else { return .failure(.forbidden) }
    guard headers["upgrade"]?.lowercased() == "websocket",
      headers["sec-websocket-version"] == "13", let key = headers["sec-websocket-key"],
      !key.isEmpty
    else { return .failure(Refusal(code: 400, reason: "Bad Request")) }
    return .success(Accepted(scope: scope, key: key))
  }

  /// The 101 answer for `key`.
  static func switchingProtocols(key: String) -> String {
    let accept = Data(
      Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
    ).base64EncodedString()
    return "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
      + "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
  }

  /// The answer that refuses a request.
  static func refusal(_ refusal: Refusal) -> String {
    "HTTP/1.1 \(refusal.code) \(refusal.reason)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
  }

  private static func headers(_ lines: ArraySlice<String>) -> [String: String] {
    var headers: [String: String] = [:]
    for line in lines {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
      headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    return headers
  }
}

/// One RFC 6455 frame: parsing a client's (masked) frames and encoding the server's.
nonisolated struct WebSocketFrame: Equatable {
  static let continuation: UInt8 = 0x0
  static let text: UInt8 = 0x1
  static let binary: UInt8 = 0x2
  static let close: UInt8 = 0x8
  static let ping: UInt8 = 0x9
  static let pong: UInt8 = 0xA

  let final: Bool
  let opcode: UInt8
  let payload: Data

  /// Takes one complete client frame off the front of `buffer`.
  /// - Returns: The frame, a close code for a malformed one, or `nil` while it is incomplete.
  static func take(from buffer: inout Data) -> Result<Self, GateHandshake.Refusal>? {
    let bytes = [UInt8](buffer.prefix(14))
    guard bytes.count >= 2 else { return nil }
    guard bytes[1] & 0x80 != 0 else {
      return .failure(GateHandshake.Refusal(code: 1002, reason: "Client frames must be masked"))
    }
    guard let encodedLength = payloadLength(bytes) else { return nil }
    let (length, lengthBytes) = encodedLength
    guard length <= UInt64(DevToolsGate.maximumMessageBytes) else {
      return .failure(GateHandshake.Refusal(code: 1009, reason: "Message too big"))
    }
    let maskOffset = 2 + lengthBytes
    guard bytes.count >= maskOffset + 4 else { return nil }
    let mask = Array(bytes[maskOffset..<maskOffset + 4])
    let start = buffer.startIndex + maskOffset + 4
    guard buffer.endIndex - start >= Int(length) else { return nil }
    let end = start + Int(length)
    var payload = [UInt8](buffer[start..<end])
    for index in payload.indices { payload[index] ^= mask[index % 4] }
    buffer = Data(buffer[end...])
    return .success(
      Self(final: bytes[0] & 0x80 != 0, opcode: bytes[0] & 0x0F, payload: Data(payload)))
  }

  /// The payload length and how many extra bytes encoded it; `nil` while they have not arrived.
  private static func payloadLength(_ bytes: [UInt8]) -> (UInt64, Int)? {
    let short = UInt64(bytes[1] & 0x7F)
    switch short {
    case 126:
      guard bytes.count >= 4 else { return nil }
      return (UInt64(bytes[2]) << 8 | UInt64(bytes[3]), 2)
    case 127:
      guard bytes.count >= 10 else { return nil }
      return (bytes[2..<10].reduce(0) { $0 << 8 | UInt64($1) }, 8)
    default:
      return (short, 0)
    }
  }

  /// One unmasked, final server frame.
  static func encode(opcode: UInt8, _ payload: Data) -> Data {
    var frame = Data([0x80 | opcode])
    switch payload.count {
    case 0..<126:
      frame.append(UInt8(payload.count))
    case 126..<65_536:
      frame.append(126)
      frame.append(UInt8(payload.count >> 8))
      frame.append(UInt8(payload.count & 0xFF))
    default:
      frame.append(127)
      for shift in stride(from: 56, through: 0, by: -8) {
        frame.append(UInt8((UInt64(payload.count) >> UInt64(shift)) & 0xFF))
      }
    }
    frame.append(payload)
    return frame
  }
}
