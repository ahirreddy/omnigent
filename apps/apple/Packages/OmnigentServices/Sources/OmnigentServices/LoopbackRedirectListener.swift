public import Foundation
import Network
import OSLog
import Synchronization

/// Why a loopback redirect wait failed.
public enum LoopbackRedirectError: Error, Sendable, Equatable {
  case alreadyStarted, notStarted, alreadyWaiting, cancelled
  case failed(message: String)
}

/// Receives one OAuth redirect on `http://<host>:<port><path>`.
public final class LoopbackRedirectListener: Sendable {
  private static let maximumHeadBytes = 16 * 1024

  private typealias StartWaiter = CheckedContinuation<Result<UInt16, LoopbackRedirectError>, Never>
  private typealias CallbackWaiter = CheckedContinuation<Result<URL, LoopbackRedirectError>, Never>

  private struct State {
    var listener: NWListener?
    var path: String?
    var host = "127.0.0.1"
    var startWaiter: StartWaiter?
    var callbackWaiter: CallbackWaiter?
    var outcome: Result<URL, LoopbackRedirectError>?
  }

  private let state = Mutex(State())
  private let queue = DispatchQueue(label: "ai.omnigent.loopback-redirect")
  private let makeListener: @Sendable (NWParameters) throws -> NWListener
  private let successMessage: String

  /// The page's text when the sign-in finished in the system browser.
  public static let closeWindowMessage = "Sign-in complete. You can close this window."

  /// Creates a listener.
  public convenience init(successMessage: String = closeWindowMessage) {
    self.init(
      successMessage: successMessage, makeListener: { try NWListener(using: $0, on: .any) })
  }

  init(
    successMessage: String = closeWindowMessage,
    makeListener: @escaping @Sendable (NWParameters) throws -> NWListener
  ) {
    self.successMessage = successMessage
    self.makeListener = makeListener
  }

  /// Binds an ephemeral port on the loopback interface.
  public func start(path: String, host: String = "127.0.0.1") async throws(LoopbackRedirectError)
    -> URL
  {
    guard path.hasPrefix("/") else {
      throw .failed(message: "The redirect path must start with /: \(path)")
    }
    guard host == "127.0.0.1" || host == "localhost" else {
      throw .failed(message: "The redirect host must be 127.0.0.1 or localhost: \(host)")
    }
    state.withLock { $0.host = host }
    let result = await withCheckedContinuation { (continuation: StartWaiter) in
      let parameters = NWParameters.tcp
      parameters.acceptLocalOnly = true
      parameters.requiredInterfaceType = .loopback
      let listener: NWListener
      do { listener = try makeListener(parameters) } catch {
        continuation.resume(
          returning: .failure(.failed(message: "The listener could not be created: \(error)")))
        return
      }
      let accepted = state.withLock { state -> Bool in
        guard state.listener == nil, state.outcome == nil else { return false }
        state.listener = listener
        state.path = path
        state.startWaiter = continuation
        return true
      }
      guard accepted else {
        listener.cancel()
        continuation.resume(returning: .failure(.alreadyStarted))
        return
      }
      listener.stateUpdateHandler = { [self] in listenerStateChanged($0) }
      listener.newConnectionHandler = { [self] in accept($0) }
      listener.start(queue: queue)
    }
    let port = try result.get()
    guard let url = Self.callbackURL(host: host, port: port, target: path) else {
      throw .failed(message: "The redirect URL could not be formed for \(path).")
    }
    return url
  }

  /// Waits for the redirect.
  public func waitForCallback() async throws(LoopbackRedirectError) -> URL {
    let result = await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CallbackWaiter) in
        let immediate = state.withLock { state -> Result<URL, LoopbackRedirectError>? in
          if let outcome = state.outcome { return outcome }
          guard state.listener != nil else { return .failure(.notStarted) }
          guard state.callbackWaiter == nil else { return .failure(.alreadyWaiting) }
          state.callbackWaiter = continuation
          return nil
        }
        if let immediate { continuation.resume(returning: immediate) }
      }
    } onCancel: {
      self.cancel()
    }
    return try result.get()
  }

  /// Stops listening and fails any pending wait with ``LoopbackRedirectError/cancelled``.
  public func cancel() { finish(.failure(.cancelled)) }

  private func finish(
    _ outcome: Result<URL, LoopbackRedirectError>, startFailure: LoopbackRedirectError = .cancelled
  ) {
    let pending = state.withLock { state -> (NWListener?, CallbackWaiter?, StartWaiter?)? in
      guard state.outcome == nil else { return nil }
      state.outcome = outcome
      let tuple = (state.listener, state.callbackWaiter, state.startWaiter)
      state.callbackWaiter = nil
      state.startWaiter = nil
      return tuple
    }
    guard let (listener, callback, start) = pending else { return }
    listener?.stateUpdateHandler = nil
    listener?.newConnectionHandler = nil
    listener?.cancel()
    start?.resume(returning: .failure(startFailure))
    callback?.resume(returning: outcome)
  }

  private func listenerStateChanged(_ newState: NWListener.State) {
    switch newState {
    case .ready:
      let (port, startWaiter) = state.withLock { state -> (UInt16?, StartWaiter?) in
        guard let port = state.listener?.port?.rawValue else { return (nil, nil) }
        let waiter = state.startWaiter
        state.startWaiter = nil
        return (port, waiter)
      }
      if let port {
        startWaiter?.resume(returning: .success(port))
      } else {
        let error = LoopbackRedirectError.failed(message: "The listener is ready without a port.")
        finish(.failure(error), startFailure: error)
      }
    case .failed(let error):
      let message = "The listener failed: \(error)"
      servicesLogger.error("\(message)")
      finish(.failure(.failed(message: message)), startFailure: .failed(message: message))
    default: return
    }
  }

  private func accept(_ connection: NWConnection) {
    guard state.withLock({ $0.outcome == nil }) else {
      connection.cancel()
      return
    }
    connection.start(queue: queue)
    receive(connection, buffer: Data())
  }

  private func receive(_ connection: NWConnection, buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) {
      [self] content, _, isComplete, error in
      var buffer = buffer
      if let content { buffer.append(content) }
      if let error {
        servicesLogger.error("Loopback redirect connection failed: \(error)")
        connection.cancel()
      } else if let line = Self.requestLine(in: buffer) {
        let (expected, port, host) = state.withLock {
          ($0.path, $0.listener?.port?.rawValue, $0.host)
        }
        switch Self.decision(for: line, expectedPath: expected, port: port, host: host) {
        case .refuse(let status, let reason, let body):
          respond(on: connection, status: status, reason: reason, body: body)
        case .complete(let url):
          respond(
            on: connection, status: 200, reason: "OK",
            body: "<!doctype html><title>Omnigent</title><p>\(successMessage)</p>")
          finish(.success(url))
        }
      } else if buffer.count > Self.maximumHeadBytes {
        respond(on: connection, status: 400, reason: "Bad Request", body: "Request too large.")
      } else if isComplete {
        connection.cancel()
      } else {
        receive(connection, buffer: buffer)
      }
    }
  }

  private func respond(on connection: NWConnection, status: Int, reason: String, body: String) {
    let payload = Data(body.utf8)
    let head =
      "HTTP/1.1 \(status) \(reason)\r\nContent-Type: text/html; charset=utf-8\r\n"
      + "Content-Length: \(payload.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    connection.send(
      content: Data(head.utf8) + payload,
      completion: .contentProcessed { error in
        if let error { servicesLogger.error("Loopback redirect response failed: \(error)") }
        connection.cancel()
      })
  }
}

extension LoopbackRedirectListener {
  enum RequestDecision: Equatable {
    case complete(URL)
    case refuse(status: Int, reason: String, body: String)
  }

  struct RequestLine: Equatable {
    let method: String
    let target: String
  }

  static func decision(
    for line: RequestLine, expectedPath: String?, port: UInt16?, host: String
  ) -> RequestDecision {
    let malformed = RequestDecision.refuse(
      status: 400, reason: "Bad Request", body: "Malformed request.")
    guard !line.method.isEmpty else { return malformed }
    guard line.method == "GET" else {
      return .refuse(status: 405, reason: "Method Not Allowed", body: "Method not allowed.")
    }
    let requestPath = line.target.split(separator: "?", maxSplits: 1).first.map(String.init)
    guard requestPath == expectedPath else {
      return .refuse(status: 404, reason: "Not Found", body: "Not found.")
    }
    guard let url = callbackURL(host: host, port: port, target: line.target) else {
      return malformed
    }
    return .complete(url)
  }

  private static func callbackURL(host: String, port: UInt16?, target: String) -> URL? {
    port.flatMap { URL(string: "http://\(host):\($0)\(target)") }
  }

  static func requestLine(in buffer: Data) -> RequestLine? {
    guard buffer.firstRange(of: Data("\r\n\r\n".utf8)) != nil else { return nil }
    guard
      let firstLine = String(bytes: buffer, encoding: .utf8)?.components(separatedBy: "\r\n").first
    else { return RequestLine(method: "", target: "") }
    let parts = firstLine.split(separator: " ")
    guard parts.count == 3 else { return RequestLine(method: "", target: "") }
    return RequestLine(method: String(parts[0]), target: String(parts[1]))
  }
}
