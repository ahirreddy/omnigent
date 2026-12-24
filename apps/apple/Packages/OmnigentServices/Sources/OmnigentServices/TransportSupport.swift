public import Foundation
import OSLog
public import OmnigentCoreFFI

// MARK: - SinkReceiving

/// Receives the events of one event stream. `ByteSink` conforms; tests record into their own
/// implementation, because the generated `ByteSink` can only be created by the Rust core.
protocol ByteSinkReceiving: Sendable {
  /// The response status and headers, delivered once before any chunk.
  func response(status: UInt16, headers: [HttpHeader])
  /// Body bytes exactly as received.
  func chunk(bytes: Data)
  /// The end of the stream, exactly once, last.
  func finish(failure: ConnectionFailure?)
}

/// Receives the events of one WebSocket. `MessageSink` conforms for the same reason as
/// ``ByteSinkReceiving``.
protocol MessageSinkReceiving: Sendable {
  /// The 101 handshake completed.
  func opened()
  /// One inbound data frame.
  func message(message: SocketMessage)
  /// The connection is over, exactly once, last.
  func ended(end: SocketEnd)
}

extension ByteSink: ByteSinkReceiving {}

extension MessageSink: MessageSinkReceiving {}

// MARK: - TransportErrorMapping

/// Maps Foundation networking errors onto the core's `TransportError` and `ConnectionFailure`.
public enum TransportErrorMapping {
  /// Maps any error thrown while performing a request.
  /// - Parameter error: The error thrown by `URLSession` or the surrounding task.
  /// - Returns: The matching `TransportError`; unknown errors become `.Other` with their
  ///   description.
  public static func map(_ error: any Error) -> TransportError {
    if let transportError = error as? TransportError {
      return transportError
    }
    if let channel = error as? PairedWorkspaceChannel.ChannelError {
      return channel.transportError
    }
    if error is CancellationError {
      return .Cancelled
    }
    if let urlError = error as? URLError {
      return map(urlError)
    }
    return .Other(message: String(describing: error))
  }

  /// Maps a `URLError` by code.
  /// - Parameter error: The URL loading error.
  /// - Returns: The matching `TransportError`. `.Offline` is only a connection never made, so
  ///   nothing was sent; a connection lost mid-request may have delivered it and is `.Other`.
  public static func map(_ error: URLError) -> TransportError {
    let message = error.localizedDescription
    switch error.code {
    case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
      return .Offline(message: message)
    case .timedOut:
      return .Timeout(message: message)
    case .cancelled:
      return .Cancelled
    case .secureConnectionFailed,
      .serverCertificateHasBadDate,
      .serverCertificateUntrusted,
      .serverCertificateHasUnknownRoot,
      .serverCertificateNotYetValid,
      .clientCertificateRejected,
      .clientCertificateRequired,
      .appTransportSecurityRequiresSecureConnection:
      return .Tls(message: message)
    default:
      return .Other(message: "\(message) (URLError \(error.code.rawValue))")
    }
  }

  /// Maps an error that ended a long-lived stream or socket.
  /// - Parameter error: The error reported by the task.
  /// - Returns: The matching `ConnectionFailure`. Platform authentication demands map to
  ///   `.authenticationRequired`, because the core never supplies credentials. A lost connection
  ///   is `.offline` here: a stream carries no request whose delivery could be in doubt.
  public static func connectionFailure(from error: any Error) -> ConnectionFailure {
    if let urlError = error as? URLError {
      switch urlError.code {
      case .userAuthenticationRequired, .userCancelledAuthentication:
        return .authenticationRequired(message: urlError.localizedDescription)
      case .networkConnectionLost:
        return .offline(message: urlError.localizedDescription)
      default:
        break
      }
    }
    switch map(error) {
    case .Offline(let message): return .offline(message: message)
    case .Timeout(let message): return .timeout(message: message)
    case .Cancelled: return .cancelled
    case .Tls(let message): return .tls(message: message)
    case .Other(let message): return .other(message: message)
    }
  }
}

// MARK: - ServicesLog

/// Logger for failures that cannot be thrown to a caller, such as a non-throwing protocol method.
let servicesLogger = Logger(subsystem: "ai.omnigent", category: "services")

/// The log line for a request the server refused: method, URL without userinfo or query, status,
/// routing key (a host id), query parameter names, whether a workspace was named, and the start
/// of the server's answer. Never a query value, another header, a token or the request's body.
enum RefusedRequestLine {
  /// How much of the server's answer is kept.
  static let bodyLimit = 200

  /// The line for `request` answered with `status`, or `nil` below 400.
  /// - Parameters:
  ///   - request: The request that was sent.
  ///   - status: The response status.
  ///   - body: The response body, if read.
  /// - Returns: The line.
  static func make(_ request: URLRequest?, status: Int, body: Data?) -> String? {
    guard status >= 400 else { return nil }
    let method = request?.httpMethod ?? "GET"
    var components = request?.url.flatMap {
      URLComponents(url: $0, resolvingAgainstBaseURL: false)
    }
    let names = components?.queryItems?.map(\.name) ?? []
    components?.user = nil
    components?.password = nil
    components?.query = nil
    components?.fragment = nil
    let target = components?.string ?? "<no URL>"
    let key = request?.value(forHTTPHeaderField: "X-Databricks-Omnigent-Slice-Key") ?? "none"
    let workspace = request?.value(forHTTPHeaderField: "X-Databricks-Org-Id") == nil ? "no" : "yes"
    let query = names.isEmpty ? "none" : names.joined(separator: ",")
    var line = "HTTP \(status) \(method) \(target) key=\(key) query=\(query) org=\(workspace)"
    if let excerpt = excerpt(of: body) { line += " body=\(excerpt)" }
    return line
  }

  /// The first ``bodyLimit`` characters of `body` on one line; `nil` when there is none.
  static func excerpt(of body: Data?) -> String? {
    guard let body, !body.isEmpty else { return nil }
    // A cut inside a multi-byte character must not lose the text before it.
    // swiftlint:disable:next optional_data_string_conversion
    let text = String(decoding: body.prefix(bodyLimit * 4), as: UTF8.self)
    let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
    return flat.isEmpty ? nil : String(flat.prefix(bodyLimit))
  }
}

/// Logs a request the server refused (see ``RefusedRequestLine``).
/// - Parameters:
///   - request: The request that was sent.
///   - status: The response status.
///   - body: The response body, if read.
func logRefusedRequest(_ request: URLRequest?, status: Int, body: Data? = nil) {
  guard let line = RefusedRequestLine.make(request, status: status, body: body) else { return }
  servicesLogger.error("\(line, privacy: .public)")
}

// MARK: - SlowHTTPRead

/// URLSession's completed task duration includes setup, retries and the response body.
enum SlowHTTPRead {
  enum Route: String {
    case sessionList = "session-list"
    case sidebar
    case sessionMetadata = "session-metadata"
    case sessionHistory = "session-history"
    case other
  }

  enum Outcome: String {
    case response
    case httpError = "http-error"
    case failed
    case cancelled
  }

  static func record(_ task: URLSessionTask, metrics: URLSessionTaskMetrics) {
    let duration = metrics.taskInterval.duration
    guard duration >= 0.25, let request = task.originalRequest, request.httpMethod == "GET",
      let url = request.url, url.scheme == "http" || url.scheme == "https"
    else { return }

    let route = route(for: url)
    let outcome = outcome(
      status: (task.response as? HTTPURLResponse)?.statusCode, error: task.error)
    let transaction = metrics.transactionMetrics.last
    let headers = milliseconds(
      from: transaction?.requestEndDate, to: transaction?.responseStartDate)
    let response = milliseconds(
      from: transaction?.responseStartDate, to: transaction?.responseEndDate)
    servicesLogger.notice(
      """
      Slow HTTP read route=\(route.rawValue, privacy: .public) outcome=\(outcome.rawValue, privacy: .public) \
      total_ms=\(Int(duration * 1_000)) last_header_wait_ms=\(headers) last_response_ms=\(response)
      """
    )
  }

  /// Foundation may omit a phase for a cached, interrupted or otherwise unmeasured transaction.
  static func milliseconds(from start: Date?, to end: Date?) -> Int {
    guard let start, let end, end >= start else { return -1 }
    return Int(end.timeIntervalSince(start) * 1_000)
  }

  static func route(for url: URL) -> Route {
    // Match from the end so hosted mounts and direct connections use the same labels.
    var segments = url.path(percentEncoded: true).split(
      separator: "/", omittingEmptySubsequences: false
    )
    .reversed().makeIterator()
    switch (segments.next(), segments.next(), segments.next()) {
    case ("sidebar", "v1", _), ("projects", "sessions", "v1"), ("order", "projects", "v1"):
      return .sidebar
    case ("sessions", "v1", _):
      let keys = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      if keys.contains(where: { $0.name == "project" || $0.name == "pinned" }) { return .sidebar }
      return keys.contains(where: { $0.name == "search_query" }) ? .other : .sessionList
    case ("items", let id?, "sessions") where !id.isEmpty && segments.next() == "v1":
      return .sessionHistory
    case (let id?, "sessions", "v1") where !id.isEmpty:
      let keys = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      return keys.contains(where: { $0.name == "include_items" }) ? .sessionMetadata : .other
    default:
      return .other
    }
  }

  static func outcome(status: Int?, error: (any Error)?) -> Outcome {
    if let error {
      return (error as? URLError)?.code == .cancelled ? .cancelled : .failed
    }
    guard let status else { return .failed }
    return status >= 400 ? .httpError : .response
  }
}
