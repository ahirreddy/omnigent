import Foundation
import OSLog
import OmnigentBrowser
import OmnigentCoreFFI

nonisolated final class BrowserDevToolsTunnel: Sendable {
  private static let logger = Logger(subsystem: "ai.omnigent.mac", category: "agent-devtools")
  static let maximumMessageSize = 64 * 1024 * 1024
  static let openTimeout = Duration.seconds(15)
  private static let unlimitedInterval: TimeInterval = 60 * 60 * 24 * 365
  private let session: URLSession
  private let server: URLSessionWebSocketTask
  private let gate: URLSessionWebSocketTask

  private init(
    session: URLSession, server: URLSessionWebSocketTask, gate: URLSessionWebSocketTask
  ) { (self.session, self.server, self.gate) = (session, server, gate) }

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
    let config = URLSessionConfiguration.ephemeral
    (config.httpCookieStorage, config.urlCache) = (nil, nil)
    config.timeoutIntervalForRequest = unlimitedInterval
    config.timeoutIntervalForResource = unlimitedInterval
    let session = URLSession(configuration: config)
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
  private func openEnd(_ task: URLSessionWebSocketTask) async throws {
    task.maximumMessageSize = Self.maximumMessageSize
    task.resume()
    let timeout = Task {
      try await Task.sleep(for: Self.openTimeout)
      task.cancel(with: .goingAway, reason: nil)
    }
    defer { timeout.cancel() }
    try await withCheckedThrowingContinuation { (continuation: Pong) in
      task.sendPing {
        if let error = $0 { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }
  private func splice() {
    Self.logger.info("An agent on another machine reaches this Mac's browser through the server.")
    Task { await pump(from: server, to: gate, direction: "runner to browser") }
    Task { await pump(from: gate, to: server, direction: "browser to runner") }
  }
  private func pump(
    from source: URLSessionWebSocketTask, to sink: URLSessionWebSocketTask, direction: String
  ) async {
    do { while true { try await sink.send(try await source.receive()) } } catch {
      Self.logger.info(
        "Agent browser tunnel ended (\(direction, privacy: .public)): \(error.localizedDescription, privacy: .public)"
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
