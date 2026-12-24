public import Foundation
import Network
import OSLog
import Synchronization

/// A local WebSocket server for tests, built on `NWProtocolWebSocket` so the handshake and
/// framing are the platform's own.
///
/// Text and binary frames it receives are recorded and, when `echoPrefix` is set, echoed back
/// with the prefix (binary frames as binary, prefixed with the prefix's UTF-8 bytes). Frames can be pushed to every connected client, and the server can send a close frame
/// with a chosen code and reason.
public final class MockWebSocketServer: Sendable {
  /// The bound port on 127.0.0.1.
  public let port: UInt16

  private let listener: NWListener
  private let core: WebSocketConnectionCore

  private init(listener: NWListener, port: UInt16, core: WebSocketConnectionCore) {
    self.listener = listener
    self.port = port
    self.core = core
  }

  /// Starts a server, echoing frames prefixed with `echoPrefix` when set. Stop it with ``stop()``.
  public static func start(echoPrefix: String? = nil) async throws -> MockWebSocketServer {
    let core = WebSocketConnectionCore(echoPrefix: echoPrefix)
    let (listener, port) = try await ListenerStart.startLoopback(
      queueLabel: "omnigent.test.mock-websocket",
      configure: { parameters in
        let webSocket = NWProtocolWebSocket.Options(.version13)
        webSocket.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
      },
      onConnection: { box, queue in
        core.add(box)
        Task { await core.serve(box, queue: queue) }
      }
    )
    return MockWebSocketServer(listener: listener, port: port, core: core)
  }

  /// The `ws://` URL for the server's socket.
  public var url: String {
    "ws://127.0.0.1:\(port)/socket"
  }

  /// Every text frame received so far, in arrival order.
  public var receivedTexts: [String] {
    core.texts.withLock { $0 }
  }

  /// Sends one text frame to every connected client.
  public func sendText(_ text: String) async throws {
    for box in core.connections.withLock({ $0 }) {
      try await box.sendFrame(opcode: .text, content: Data(text.utf8))
    }
  }

  /// Sends one binary frame to every connected client.
  public func sendBinary(_ bytes: Data) async throws {
    for box in core.connections.withLock({ $0 }) {
      try await box.sendFrame(opcode: .binary, content: bytes)
    }
  }

  /// Sends a close frame to every connected client.
  public func sendClose(code: UInt16, reason: String) async throws {
    for box in core.connections.withLock({ $0 }) {
      try await box.sendFrame(opcode: .close, content: Data(reason.utf8), closeCode: code)
    }
  }

  /// Drops the underlying connections without a WebSocket close handshake.
  public func disconnectClients() {
    for box in core.connections.withLock({ $0 }) {
      box.connection.forceCancel()
    }
  }

  /// Stops accepting connections.
  public func stop() {
    listener.cancel()
  }
}

/// Serves the connections of one ``MockWebSocketServer``. Holds no reference to the listener, so
/// the listener's handler can capture it.
private final class WebSocketConnectionCore: Sendable {
  let echoPrefix: String?
  let connections = Mutex<[ConnectionBox]>([])
  let texts = Mutex<[String]>([])

  init(echoPrefix: String?) {
    self.echoPrefix = echoPrefix
  }

  func add(_ box: ConnectionBox) {
    connections.withLock { $0.append(box) }
  }

  func serve(_ box: ConnectionBox, queue: DispatchQueue) async {
    defer { connections.withLock { $0.removeAll { $0 === box } } }
    box.connection.start(queue: queue)
    while true {
      let frame: ConnectionBox.Frame
      do {
        frame = try await box.receiveFrame()
      } catch {
        // A client that closes the socket ends the receive loop; that is how a test connection ends.
        Logger.mockWebSocket.debug("Mock WebSocket receive ended: \(String(describing: error))")
        break
      }
      switch frame.opcode {
      case .text:
        // Lossy decoding: a test server records whatever the client sent.
        // swiftlint:disable:next optional_data_string_conversion
        let text = String(decoding: frame.content, as: UTF8.self)
        texts.withLock { $0.append(text) }
        if let echoPrefix {
          guard await echo(.text, Data((echoPrefix + text).utf8), on: box) else { return }
        }
      case .binary:
        if let echoPrefix {
          guard await echo(.binary, Data(echoPrefix.utf8) + frame.content, on: box) else {
            return
          }
        }
      case .close:
        box.connection.cancel()
        return
      default:
        continue
      }
    }
    box.connection.cancel()
  }

  /// Sends one echo frame. Returns false, after closing the connection, when the send fails.
  private func echo(
    _ opcode: NWProtocolWebSocket.Opcode, _ content: Data, on box: ConnectionBox
  ) async -> Bool {
    do {
      try await box.sendFrame(opcode: opcode, content: content)
      return true
    } catch {
      Logger.mockWebSocket.debug("Mock WebSocket echo failed: \(String(describing: error))")
      box.connection.cancel()
      return false
    }
  }
}

extension Logger {
  /// Logs test-server WebSocket events.
  static let mockWebSocket = Logger(
    subsystem: "ai.omnigent.test-support", category: "mock-websocket")
}

extension ConnectionBox {
  /// One received WebSocket message.
  struct Frame: Sendable {
    let opcode: NWProtocolWebSocket.Opcode
    let content: Data
  }

  /// Receives the next complete message, with its opcode.
  func receiveFrame() async throws -> Frame {
    try await withCheckedThrowingContinuation { continuation in
      connection.receiveMessage { content, context, _, error in
        if let error {
          continuation.resume(throwing: error)
          return
        }
        let metadata =
          context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
          as? NWProtocolWebSocket.Metadata
        continuation.resume(
          returning: Frame(opcode: metadata?.opcode ?? .cont, content: content ?? Data()))
      }
    }
  }

  /// Sends one WebSocket frame, optionally with a close code, and waits until it is handed off.
  func sendFrame(
    opcode: NWProtocolWebSocket.Opcode, content: Data, closeCode: UInt16? = nil
  ) async throws {
    let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
    if let closeCode {
      metadata.closeCode = .applicationCode(closeCode)
    }
    let context = NWConnection.ContentContext(identifier: "frame", metadata: [metadata])
    try await send(content, context: context)
  }
}
