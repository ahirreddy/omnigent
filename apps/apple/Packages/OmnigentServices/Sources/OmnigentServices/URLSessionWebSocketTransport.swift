public import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform
import Synchronization

/// `WebSocketTransport` host implementation backed by `URLSessionWebSocketTask`.
public final class URLSessionWebSocketTransport: WebSocketTransport, Sendable {
  static let maximumMessageSize = 8 * 1024 * 1024

  private let routes: PhoneRelayRoutes?
  private let workspace: PhoneRelayRoutes.Workspace?

  /// Creates a transport.
  public init(routes: PhoneRelayRoutes? = nil) {
    self.routes = routes
    workspace = nil
  }

  /// Creates a WebSocket transport bound to this installation of the Mac workspace.
  public init(pairedWorkspace link: PhoneRelayLink, routes: PhoneRelayRoutes = .shared) {
    self.routes = routes
    workspace = PhoneRelayRoutes.Workspace(link, routes: routes)
  }

  /// Starts a WebSocket upgrade.
  public func openSocket(
    request: HttpRequest, sink: MessageSink
  ) throws(TransportError) -> any WebSocketHandle {
    try startSocket(request: request, sink: sink)
  }

  func startSocket(
    request: HttpRequest, sink: any MessageSinkReceiving
  ) throws(TransportError) -> any WebSocketHandle {
    if let workspace {
      return PhoneWorkspaceSocket(exchange: try workspace.open(request, kind: .socket), sink: sink)
    }
    let delegate = SocketDelegate(sink: sink)
    return try PhoneRelayRoutes.openStreamingSession(
      routes: routes, request: request, delegate: delegate, queue: delegate.queue
    ) { session, urlRequest in
      let task = session.webSocketTask(with: urlRequest)
      task.maximumMessageSize = Self.maximumMessageSize
      task.resume()
      return SocketHandleImpl(session: session, task: task)
    }
  }
}

private final class SocketHandleImpl: WebSocketHandle, Sendable {
  private let session: URLSession
  private let task: URLSessionWebSocketTask

  init(session: URLSession, task: URLSessionWebSocketTask) {
    self.session = session
    self.task = task
  }

  private func send(_ message: URLSessionWebSocketTask.Message) async throws(TransportError) {
    do { try await task.send(message) } catch { throw TransportErrorMapping.map(error) }
  }

  func sendText(text: String) async throws(TransportError) { try await send(.string(text)) }
  func sendBinary(bytes: Data) async throws(TransportError) { try await send(.data(bytes)) }

  func close(code: UInt16, reason: String) {
    // CloseCode is an imported C enum and takes any raw value, so application codes pass through.
    let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: Int(code)) ?? .invalid
    task.cancel(with: closeCode, reason: reason.isEmpty ? nil : Data(reason.utf8))
  }
}

final class SocketDelegate: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate,
  Sendable
{
  struct State {
    var opened = false
    var ended = false
  }

  let sink: any MessageSinkReceiving
  let queue: OperationQueue
  private let state = Mutex(State())

  init(sink: any MessageSinkReceiving) {
    self.sink = sink
    queue = makeSerialOperationQueue(name: "ai.omnigent.websocket")
  }

  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
    didOpenWithProtocol protocol: String?
  ) {
    queue.addOperation { [self] in
      let deliver = state.withLock { state -> Bool in
        guard !state.opened, !state.ended else { return false }
        state.opened = true
        return true
      }
      guard deliver else { return }
      sink.opened()
      receiveNext(webSocketTask)
    }
  }

  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
  ) {
    let code = UInt16(truncatingIfNeeded: closeCode.rawValue)
    // Lossy decoding keeps the close reason visible even if the server sent invalid UTF-8.
    // swiftlint:disable:next optional_data_string_conversion
    let text = String(decoding: reason ?? Data(), as: UTF8.self)
    queue.addOperation { [self] in end(.closed(code: code, reason: text), session: session) }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    let response = task.response as? HTTPURLResponse
    queue.addOperation { [self] in
      if !state.withLock({ $0.opened }), let response, response.statusCode != 101 {
        logRefusedRequest(task.originalRequest, status: response.statusCode)
        end(
          .handshakeRejected(status: UInt16(truncatingIfNeeded: response.statusCode)),
          session: session)
        return
      }
      let failure =
        error.map(TransportErrorMapping.connectionFailure(from:))
        ?? .other(message: "The WebSocket ended without a close frame.")
      end(.failed(failure: failure), session: session)
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }

  private func receiveNext(_ task: URLSessionWebSocketTask) {
    task.receive { [self] result in
      queue.addOperation { [self] in
        if case .success(let message) = result { deliver(Self.socketMessage(message), from: task) }
      }
    }
  }

  func deliver(_ frame: SocketMessage?, from task: URLSessionWebSocketTask) {
    guard !state.withLock({ $0.ended }) else { return }
    guard let frame else {
      end(.failed(failure: .other(message: "Unsupported WebSocket frame type.")), session: nil)
      task.cancel()
      return
    }
    sink.message(message: frame)
    receiveNext(task)
  }

  private func end(_ end: SocketEnd, session: URLSession?) {
    let deliver = state.withLock { state -> Bool in
      guard !state.ended else { return false }
      state.ended = true
      return true
    }
    session?.finishTasksAndInvalidate()
    if deliver { sink.ended(end: end) }
  }

  private static func socketMessage(_ message: URLSessionWebSocketTask.Message) -> SocketMessage? {
    switch message {
    case .string(let text): .text(text: text)
    case .data(let bytes): .binary(bytes: bytes)
    @unknown default: nil
    }
  }
}
