import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform
import Synchronization

/// Uses this pairing's authenticated Mac for both the session check and sandbox access.
public final class PairedSandboxChrome: SandboxChromeTransport {
  private let workspace: PhoneRelayRoutes.Workspace

  /// Opens exchanges only through this pairing.
  public init(link: PhoneRelayLink, routes: PhoneRelayRoutes = .shared) {
    workspace = PhoneRelayRoutes.Workspace(link, routes: routes)
  }

  /// The Mac resolves the account and host for this session.
  public func openSandboxChrome(sessionId: String, accountId: String, sink: MessageSink)
    throws(TransportError) -> any WebSocketHandle
  {
    try start(sessionID: sessionId, sink: sink)
  }

  func start(sessionID: String, sink: any MessageSinkReceiving) throws(TransportError)
    -> any WebSocketHandle
  {
    PhoneWorkspaceSocket(
      exchange: try workspace.open(.sandboxChrome(sessionID: sessionID)), sink: sink)
  }
}

/// Each native socket owns one bidirectional workspace exchange.
final class PhoneWorkspaceSocket: WebSocketHandle, Sendable {
  private let output: WorkspaceSocketOutput

  init(exchange: PhoneWorkspaceExchange, sink: any MessageSinkReceiving) {
    let output = WorkspaceSocketOutput(exchange: exchange)
    self.output = output
    Task {
      let end: SocketEnd
      do {
        try await exchange.start()
        end = try await Self.receive(exchange, sink: sink, output: output)
      } catch {
        end = .failed(failure: TransportErrorMapping.connectionFailure(from: error))
      }
      sink.ended(end: output.finish(end))
      exchange.cancel()
    }
  }

  private static func receive(
    _ exchange: PhoneWorkspaceExchange, sink: any MessageSinkReceiving,
    output: WorkspaceSocketOutput
  ) async throws -> SocketEnd {
    switch try await exchange.read() {
    case .closed(let code, let reason): return .closed(code: code, reason: reason)
    case .rejected(let status): return .handshakeRejected(status: status)
    case .opened:
      try output.open()
      sink.opened()
    default: throw PhoneWorkspaceExchange.unexpectedFrame
    }
    while true {
      switch try await exchange.read() {
      case .text(let text)
      where text.value.utf8.count <= URLSessionWebSocketTransport.maximumMessageSize:
        sink.message(message: .text(text: text.value))
      case .binary(let bytes) where bytes.count <= URLSessionWebSocketTransport.maximumMessageSize:
        sink.message(message: .binary(bytes: bytes))
      case .closed(let code, let reason): return .closed(code: code, reason: reason)
      default: throw PhoneWorkspaceExchange.unexpectedFrame
      }
    }
  }

  func sendText(text: String) async throws(TransportError) {
    try await output.send(.text(text), size: text.utf8.count)
  }

  func sendBinary(bytes: Data) async throws(TransportError) {
    try await output.send(.binary(bytes), size: bytes.count)
  }

  func close(code: UInt16, reason: String) {
    output.close(code: code, reason: reason)
  }

  deinit { output.close(code: 1001, reason: "") }

}

/// Sends the close after any previously accepted messages. The reader alone calls the sink.
private final class WorkspaceSocketOutput: Sendable {
  private struct State {
    var open = false
    var closed: SocketEnd?
    var lastWrite: Task<Void, any Error>?
  }

  private let state = Mutex(State())
  private let exchange: PhoneWorkspaceExchange
  init(exchange: PhoneWorkspaceExchange) { self.exchange = exchange }

  func open() throws {
    try state.withLock {
      guard $0.closed == nil else { throw CancellationError() }
      $0.open = true
    }
  }

  func finish(_ end: SocketEnd) -> SocketEnd {
    state.withLock {
      let result = $0.closed ?? end
      $0.closed = result
      $0.lastWrite = nil
      return result
    }
  }

  func send(_ frame: PairedTransportFrame, size: Int) async throws(TransportError) {
    guard size <= URLSessionWebSocketTransport.maximumMessageSize else {
      throw .Other(message: "The workspace socket message is too large.")
    }
    do {
      let write = try state.withLock { state in
        guard state.open, state.closed == nil else {
          throw TransportError.Other(message: "The workspace socket is not open.")
        }
        let previous = state.lastWrite
        let write = Task { [exchange] in
          try await previous?.value
          try await exchange.write(frame)
        }
        state.lastWrite = write
        return write
      }
      try await withTaskCancellationHandler {
        try await write.value
      } onCancel: {
        self.exchange.cancel()
      }
    } catch {
      throw TransportErrorMapping.map(error)
    }
  }

  func close(code: UInt16, reason: String) {
    state.withLock { state in
      guard state.closed == nil else { return }
      state.closed = .closed(code: code, reason: reason)
      guard state.open else {
        exchange.cancel()
        return
      }
      let previous = state.lastWrite
      Task { [exchange] in
        let deadline = Task {
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          exchange.cancel()
        }
        defer {
          deadline.cancel()
          exchange.cancel()
        }
        do {
          try await previous?.value
          try await exchange.write(.closed(code: code, reason: reason))
        } catch {
          // Closing the connection also tells the Mac to release its upstream socket.
          return
        }
      }
    }
  }
}
