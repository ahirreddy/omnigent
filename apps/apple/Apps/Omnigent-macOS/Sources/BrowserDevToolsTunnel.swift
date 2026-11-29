import Foundation
import OSLog
import OmnigentBrowser
import OmnigentCoreFFI

/// An agent DevTools connection for a runner on another machine: a WebSocket this app dials to
/// the server, which relays it to the session's runner, spliced to a connection to this app's
/// own loopback gate. The Mac needs no inbound port, and the gate keeps the runner's commands to
/// the session's tabs as it does for a runner on this Mac.
nonisolated final class BrowserDevToolsTunnel: Sendable {
  private static let logger = Logger(subsystem: "ai.omnigent.mac", category: "agent-devtools")
  /// Largest message carried either way; a screenshot is a few MiB.
  static let maximumMessageSize = 64 * 1024 * 1024
  /// How long either end may take to open.
  static let openTimeout = Duration.seconds(15)
  /// "No timeout" for a long-lived socket, as URLSession counts it.
  private static let unlimitedInterval: TimeInterval = 60 * 60 * 24 * 365

  private let session: URLSession
  private let server: URLSessionWebSocketTask
  private let gate: URLSessionWebSocketTask

  private init(
    session: URLSession, server: URLSessionWebSocketTask, gate: URLSessionWebSocketTask
  ) {
    self.session = session
    self.server = server
    self.gate = gate
  }

  /// Opens the gate end, then the server end, and splices them until either closes.
  /// - Parameters:
  ///   - request: The core's authenticated upgrade to the server's tunnel path.
  ///   - endpoint: The session's gate; its path holds the session's secret.
  /// - Throws: When either end does not open.
  static func open(server request: HttpRequest, gate endpoint: BrowserAgentDevToolsEndpoint)
    async throws
  {
    guard let serverURL = URL(string: request.url),
      let gateURL = URL(string: "ws://127.0.0.1:\(endpoint.port)\(endpoint.path)")
    else { throw BrowserError.agentActionFailed("The tunnel's addresses are not URLs.") }
    var serverRequest = URLRequest(url: serverURL)
    serverRequest.httpShouldHandleCookies = false
    for header in request.headers {
      serverRequest.addValue(header.value, forHTTPHeaderField: header.name)
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = unlimitedInterval
    configuration.timeoutIntervalForResource = unlimitedInterval
    let session = URLSession(configuration: configuration)
    let tunnel = BrowserDevToolsTunnel(
      session: session, server: session.webSocketTask(with: serverRequest),
      gate: session.webSocketTask(with: gateURL))
    do {
      try await tunnel.openEnd(tunnel.gate)
      try await tunnel.openEnd(tunnel.server)
    } catch {
      tunnel.close()
      throw error
    }
    tunnel.splice()
  }

  private typealias Pong = CheckedContinuation<Void, any Error>

  /// Starts one end and waits for its handshake: only an open socket answers a ping.
  private func openEnd(_ task: URLSessionWebSocketTask) async throws {
    task.maximumMessageSize = Self.maximumMessageSize
    task.resume()
    let timeout = Task {
      try await Task.sleep(for: Self.openTimeout)
      task.cancel(with: .goingAway, reason: nil)
    }
    defer { timeout.cancel() }
    try await withCheckedThrowingContinuation { (continuation: Pong) in
      task.sendPing { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }

  private func splice() {
    Self.logger.info("An agent on another machine reaches this Mac's browser through the server.")
    Task { await pump(from: server, to: gate, direction: "runner to browser") }
    Task { await pump(from: gate, to: server, direction: "browser to runner") }
  }

  /// Forwards messages until either end fails or closes, then closes both.
  private func pump(
    from source: URLSessionWebSocketTask, to sink: URLSessionWebSocketTask, direction: String
  ) async {
    do {
      while true {
        let message = try await source.receive()
        try await sink.send(message)
      }
    } catch {
      let reason = error.localizedDescription
      Self.logger.info(
        "Agent browser tunnel ended (\(direction, privacy: .public)): \(reason, privacy: .public)"
      )
    }
    close()
  }

  private func close() {
    server.cancel(with: .normalClosure, reason: nil)
    gate.cancel(with: .normalClosure, reason: nil)
    session.finishTasksAndInvalidate()
  }
}
