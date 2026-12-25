internal import CryptoKit
internal import Foundation
internal import Network
internal import Synchronization
internal import os

/// Loopback WebSocket endpoint (`ws://127.0.0.1:<port><path>`) carrying a per-scope secret.
nonisolated public struct AgentDevToolsEndpoint: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
  /// Loopback TCP port.
  public let port: Int
  /// Secret request path (`/devtools/browser/<secret>`).
  public let path: String
  /// Formatted endpoint withholding the secret path.
  public var description: String { "127.0.0.1:\(port) (secret path withheld)" }
  /// Debug description withholding the secret path.
  public var debugDescription: String { description }
}
nonisolated final class DevToolsGate: Sendable {
  static let log = Logger(subsystem: "ai.omnigent.weblayer", category: "devtools")
  static let pathPrefix = "/devtools/browser/"
  static let maximumHeadBytes = 16 * 1024
  static let maximumMessageBytes = 64 * 1024 * 1024
  private struct State {
    var listener: NWListener?
    var port: UInt16?
    var startWaiters: [CheckedContinuation<Result<UInt16, WebLayerError>, Never>] = []
    var secrets: [String: String] = [:]
    var connections: [ObjectIdentifier: GateConnection] = [:]
    var idleGeneration = 0
    var closed = false
  }
  private enum ListenAction {
    case fail, wait, start
    case ready(UInt16)
  }
  private let multiplexer: DevToolsMultiplexer
  private let idleTimeout: Duration
  private let queue = DispatchQueue(label: "ai.omnigent.weblayer.devtools-gate")
  private let state = Mutex(State())
  init(multiplexer: DevToolsMultiplexer, idleTimeout: Duration = .seconds(60)) { (self.multiplexer, self.idleTimeout) = (multiplexer, idleTimeout) }
  var isListening: Bool { state.withLock { $0.listener != nil } }
  var connectionCount: Int { state.withLock { $0.connections.count } }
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
  func close() {
    let closing = state.withLock { exchange(&$0, State(idleGeneration: $0.idleGeneration + 1, closed: $0.closed)) }
    closing.listener?.cancel()
    for conn in closing.connections.values { conn.cancel() }
    for waiter in closing.startWaiters { waiter.resume(returning: .failure(Self.failure("The gate closed while opening."))) }
  }
  func shutDown() {
    state.withLock { $0.closed = true }
    close()
  }
  func scope(forPath path: String) -> String? {
    guard path.hasPrefix(Self.pathPrefix) else { return nil }
    let offered = Data(path.dropFirst(Self.pathPrefix.count).utf8)
    return state.withLock { state in
      var match: String?
      for (secret, scope) in state.secrets where Self.constantTimeEqual(Data(secret.utf8), offered) { match = scope }
      return match
    }
  }
  private func listen() async -> Result<UInt16, WebLayerError> {
    await withCheckedContinuation { cont in
      switch state.withLock({ state -> ListenAction in
        if state.closed { return .fail }
        if let port = state.port { return .ready(port) }
        state.startWaiters.append(cont)
        return state.listener == nil ? .start : .wait
      }) {
      case .fail: cont.resume(returning: .failure(Self.failure("The browser has exited.")))
      case .ready(let port): cont.resume(returning: .success(port))
      case .wait: break
      case .start: startListener()
      }
    }
  }
  private func startListener() {
    let params = NWParameters.tcp
    (params.acceptLocalOnly, params.requiredInterfaceType) = (true, .loopback)
    let listener: NWListener
    do { listener = try NWListener(using: params, on: .any) } catch {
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
      case .failed(let err):
        Self.log.error("The DevTools gate failed: \(err.localizedDescription)")
        finishStart(.failure(Self.failure("The listener failed: \(err)")))
        close()
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] in self?.accept($0) }
    listener.start(queue: queue)
  }
  private func finishStart(_ result: Result<UInt16, WebLayerError>) {
    for waiter in state.withLock({ exchange(&$0.startWaiters, []) }) { waiter.resume(returning: result) }
  }
  private func accept(_ connection: NWConnection) {
    let gateConn = GateConnection(connection: connection, multiplexer: multiplexer) { [weak self] in self?.scope(forPath: $0) }
    let key = ObjectIdentifier(gateConn)
    state.withLock {
      $0.connections[key] = gateConn
      $0.idleGeneration += 1
    }
    gateConn.start(queue: queue) { [weak self] in
      guard let self else { return }
      let empty = state.withLock { state -> Bool in
        state.connections[key] = nil
        return state.connections.isEmpty
      }
      if empty { scheduleIdleCheck() }
    }
  }
  private func scheduleIdleCheck() {
    let gen = state.withLock { state -> Int in
      state.idleGeneration += 1
      return state.idleGeneration
    }
    queue.asyncAfter(deadline: .now() + idleTimeout.seconds) { [weak self] in
      guard let self, state.withLock({ $0.idleGeneration == gen && $0.connections.isEmpty && $0.listener != nil }) else { return }
      Self.log.info("The DevTools gate closes: no agent used it for a while.")
      close()
    }
  }
  static func randomSecret() -> String { randomHex(bytes: 32) }
  static func constantTimeEqual(_ left: Data, _ right: Data) -> Bool { left.count == right.count && zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0 }
  static func failure(_ message: String) -> WebLayerError { .devToolsFailed(method: "gate", message: message) }
}
nonisolated final class GateConnection: Sendable {
  private enum Phase { case head, open, closed }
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
  init(connection: NWConnection, multiplexer: DevToolsMultiplexer, scopeForPath: @escaping @Sendable (String) -> String?) {
    (self.connection, self.multiplexer, self.scopeForPath) = (connection, multiplexer, scopeForPath)
  }
  func start(queue: DispatchQueue, onEnd: @escaping @Sendable () -> Void) {
    state.withLock { $0.onEnd = onEnd }
    connection.stateUpdateHandler = { [weak self] in if case .failed = $0 { self?.finish() } else if case .cancelled = $0 { self?.finish() } }
    connection.start(queue: queue)
    receive()
  }
  func cancel() {
    connection.cancel()
    finish()
  }
  func sendText(_ payload: Data) { send(WebSocketFrame.encode(opcode: WebSocketFrame.text, payload)) }
  private func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] content, _, eof, err in
      guard let self else { return }
      if let content {
        let phase = state.withLock { state -> Phase in
          state.buffer.append(content)
          return state.phase
        }
        if phase == .head { readHead() } else if phase == .open { readFrames() }
      }
      if err != nil || eof { cancel() } else if state.withLock({ $0.phase != .closed }) { receive() }
    }
  }
  private func readHead() {
    guard let head = state.withLock({ state -> Data? in
      guard let end = state.buffer.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
      let head = Data(state.buffer[state.buffer.startIndex..<end.lowerBound])
      state.buffer = Data(state.buffer[end.upperBound...])
      return head
    }) else {
      if state.withLock({ $0.buffer.count }) > DevToolsGate.maximumHeadBytes { refuse(GateHandshake.Refusal(code: 431, reason: "Request Header Fields Too Large")) }
      return
    }
    switch GateHandshake.check(head, scopeForPath: scopeForPath) {
    case .failure(let refusal): refuse(refusal)
    case .success(let accepted):
      send(Data(GateHandshake.switchingProtocols(key: accepted.key).utf8))
      let id = multiplexer.addClient(scope: accepted.scope, send: { [weak self] in self?.sendText($0) }, close: { [weak self] in self?.close(code: 1011, reason: "The browser exited.") })
      state.withLock { ($0.clientID, $0.phase) = (id, .open) }
      readFrames()
    }
  }
  private func refuse(_ refusal: GateHandshake.Refusal) {
    DevToolsGate.log.info("The DevTools gate refused a connection: \(refusal.code)")
    state.withLock { $0.phase = .closed }
    connection.send(content: Data(GateHandshake.refusal(refusal).utf8), completion: .contentProcessed { [weak self] _ in self?.cancel() })
  }
  private func readFrames() {
    while let next = state.withLock({ WebSocketFrame.take(from: &$0.buffer) }) {
      switch next {
      case .failure(let problem):
        close(code: problem.code, reason: problem.reason)
        return
      case .success(let frame): if !handle(frame) { return }
      }
    }
  }
  private func handle(_ frame: WebSocketFrame) -> Bool {
    switch frame.opcode {
    case WebSocketFrame.continuation, WebSocketFrame.text, WebSocketFrame.binary: return appendDataFrame(frame)
    case WebSocketFrame.close:
      close(code: 1000, reason: "")
      return false
    case WebSocketFrame.ping:
      send(WebSocketFrame.encode(opcode: WebSocketFrame.pong, frame.payload))
      return true
    case WebSocketFrame.pong: return true
    default:
      close(code: 1002, reason: "Unknown opcode")
      return false
    }
  }
  private func appendDataFrame(_ frame: WebSocketFrame) -> Bool {
    guard let finished = state.withLock({ state -> Data? in
      if frame.opcode != WebSocketFrame.continuation { (state.message, state.messageOpen) = (Data(), true) }
      guard state.messageOpen else { return nil }
      state.message.append(frame.payload)
      guard frame.final else { return nil }
      state.messageOpen = false
      return exchange(&state.message, Data())
    }) else { return true }
    guard finished.count <= DevToolsGate.maximumMessageBytes else {
      close(code: 1009, reason: "Message too big")
      return false
    }
    if let id = state.withLock({ $0.clientID }) { multiplexer.clientMessage(id, finished) }
    return true
  }
  private func send(_ data: Data) { connection.send(content: data, completion: .contentProcessed { [weak self] in if $0 != nil { self?.cancel() } }) }
  private func close(code: UInt16, reason: String) {
    guard state.withLock({ exchange(&$0.phase, .closed) == .open }) else { return }
    send(WebSocketFrame.encode(opcode: WebSocketFrame.close, Data([UInt8(code >> 8), UInt8(code & 0xFF)]) + Data(reason.utf8)))
    connection.send(content: nil, isComplete: true, completion: .contentProcessed { [weak self] _ in self?.cancel() })
  }
  private func finish() {
    let (id, onEnd) = state.withLock { state -> (DevToolsMultiplexer.ClientID?, (@Sendable () -> Void)?) in
      state.phase = .closed
      return (exchange(&state.clientID, nil), exchange(&state.onEnd, nil))
    }
    if let id { multiplexer.removeClient(id) }
    onEnd?()
  }
}
nonisolated enum GateHandshake {
  struct Refusal: Error, Equatable {
    let code: UInt16
    let reason: String
    static let forbidden = Self(code: 403, reason: "Forbidden")
  }
  struct Accepted: Equatable {
    let scope: String
    let key: String
  }
  static func check(_ head: Data, scopeForPath: (String) -> String?) -> Result<Accepted, Refusal> {
    guard let text = String(bytes: head, encoding: .utf8) else { return .failure(Refusal(code: 400, reason: "Bad Request")) }
    let lines = text.components(separatedBy: "\r\n")
    let requestLine = lines.first?.split(separator: " ") ?? []
    guard requestLine.count == 3, requestLine[0] == "GET" else { return .failure(Refusal(code: 405, reason: "Method Not Allowed")) }
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    let host = headers["host"]?.split(separator: ":").first.map(String.init) ?? ""
    guard headers["origin"] == nil, host == "127.0.0.1" || host == "localhost", let scope = scopeForPath(String(requestLine[1])) else { return .failure(.forbidden) }
    guard headers["upgrade"]?.lowercased() == "websocket", headers["sec-websocket-version"] == "13",
      let key = headers["sec-websocket-key"], !key.isEmpty else { return .failure(Refusal(code: 400, reason: "Bad Request")) }
    return .success(Accepted(scope: scope, key: key))
  }
  static func switchingProtocols(key: String) -> String {
    let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
    return "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
  }
  static func refusal(_ refusal: Refusal) -> String { "HTTP/1.1 \(refusal.code) \(refusal.reason)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
}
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
  static func take(from buffer: inout Data) -> Result<Self, GateHandshake.Refusal>? {
    let bytes = [UInt8](buffer.prefix(14))
    guard bytes.count >= 2 else { return nil }
    guard bytes[1] & 0x80 != 0 else { return .failure(.init(code: 1002, reason: "Client frames must be masked")) }
    guard let (length, lengthBytes) = readLength(bytes) else { return nil }
    guard length <= UInt64(DevToolsGate.maximumMessageBytes) else { return .failure(.init(code: 1009, reason: "Message too big")) }
    let maskOffset = 2 + lengthBytes
    guard bytes.count >= maskOffset + 4 else { return nil }
    let start = buffer.startIndex + maskOffset + 4
    guard buffer.endIndex - start >= Int(length) else { return nil }
    let end = start + Int(length)
    var payload = [UInt8](buffer[start..<end])
    for idx in payload.indices { payload[idx] ^= bytes[maskOffset + idx % 4] }
    buffer = Data(buffer[end...])
    return .success(Self(final: bytes[0] & 0x80 != 0, opcode: bytes[0] & 0x0F, payload: Data(payload)))
  }
  private static func readLength(_ bytes: [UInt8]) -> (UInt64, Int)? {
    switch UInt64(bytes[1] & 0x7F) {
    case 126: bytes.count >= 4 ? (UInt64(bytes[2]) << 8 | UInt64(bytes[3]), 2) : nil
    case 127: bytes.count >= 10 ? (bytes[2..<10].reduce(0) { $0 << 8 | UInt64($1) }, 8) : nil
    case let short: (short, 0)
    }
  }
  static func encode(opcode: UInt8, _ payload: Data) -> Data {
    var frame = Data([0x80 | opcode])
    switch payload.count {
    case 0..<126: frame.append(UInt8(payload.count))
    case 126..<65_536: frame.append(contentsOf: [126, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)])
    default:
      frame.append(127)
      frame.append(contentsOf: stride(from: 56, through: 0, by: -8).map { UInt8((UInt64(payload.count) >> UInt64($0)) & 0xFF) })
    }
    frame.append(payload)
    return frame
  }
}
