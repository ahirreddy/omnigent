public import Foundation
import Network
import OSLog
public import OmnigentCoreFFI

// MARK: - SinkReceiving

protocol ByteSinkReceiving: Sendable {
  func response(status: UInt16, headers: [HttpHeader])
  func chunk(bytes: Data)
  func finish(failure: ConnectionFailure?)
}

protocol MessageSinkReceiving: Sendable {
  func opened()
  func message(message: SocketMessage)
  func ended(end: SocketEnd)
}

extension ByteSink: ByteSinkReceiving {}
extension MessageSink: MessageSinkReceiving {}

// MARK: - SharedHelpers

final class UncheckedBox<Value>: @unchecked Sendable {
  let value: Value
  init(_ value: Value) { self.value = value }
}

let unlimitedSessionTimeout: TimeInterval = 60 * 60 * 24 * 365

func makeStatelessSessionConfiguration(
  from base: URLSessionConfiguration = .ephemeral,
  requestTimeout: TimeInterval,
  resourceTimeout: TimeInterval? = nil
) -> URLSessionConfiguration {
  base.timeoutIntervalForRequest = requestTimeout
  if let resourceTimeout { base.timeoutIntervalForResource = resourceTimeout }
  base.waitsForConnectivity = false
  base.httpShouldSetCookies = false
  base.httpCookieAcceptPolicy = .never
  base.httpCookieStorage = nil
  base.urlCache = nil
  base.requestCachePolicy = .reloadIgnoringLocalCacheData
  return base
}

func makeSerialOperationQueue(name: String) -> OperationQueue {
  let queue = OperationQueue()
  queue.maxConcurrentOperationCount = 1
  queue.name = name
  return queue
}

func afterDelay(
  _ duration: Duration, _ action: @escaping @Sendable () -> Void
) -> Task<Void, Never> {
  Task {
    guard (try? await Task.sleep(for: duration)) != nil else { return }
    action()
  }
}

func bigEndianBytes(_ value: UInt32) -> Data {
  Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) })
}

func readBigEndianUInt(_ bytes: some Sequence<UInt8>) -> Int {
  bytes.reduce(0) { ($0 << 8) | Int($1) }
}

extension NWConnection {
  func sendAsync(_ content: Data) async throws {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
      send(
        content: content,
        completion: .contentProcessed { error in
          if let error { done.resume(throwing: error) } else { done.resume() }
        })
    }
  }

  func receiveChunk(maximumLength: Int, onEOF errorOnEOF: any Error) async throws -> Data {
    try await withCheckedThrowingContinuation { done in
      receive(minimumIncompleteLength: 1, maximumLength: maximumLength) { data, _, _, error in
        if let error {
          done.resume(throwing: error)
        } else if let data, !data.isEmpty {
          done.resume(returning: data)
        } else {
          done.resume(throwing: errorOnEOF)
        }
      }
    }
  }
}

// MARK: - TransportErrorMapping

/// Maps Foundation networking errors onto the core's `TransportError` and `ConnectionFailure`.
public enum TransportErrorMapping {
  /// Maps any error thrown while performing a request.
  public static func map(_ error: any Error) -> TransportError {
    switch error {
    case let transportError as TransportError: transportError
    case let channel as PairedWorkspaceChannel.ChannelError: channel.transportError
    case let paired as PairedTransportError: .Other(message: paired.localizedDescription)
    case is CancellationError: .Cancelled
    case let urlError as URLError: map(urlError)
    default: .Other(message: String(describing: error))
    }
  }

  /// Maps a `URLError` by code.
  public static func map(_ error: URLError) -> TransportError {
    let message = error.localizedDescription
    return switch error.code {
    case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
      .Offline(message: message)
    case .timedOut: .Timeout(message: message)
    case .cancelled: .Cancelled
    case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
      .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
      .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
      .Tls(message: message)
    default: .Other(message: "\(message) (URLError \(error.code.rawValue))")
    }
  }

  /// Maps an error that ended a long-lived stream or socket.
  public static func connectionFailure(from error: any Error) -> ConnectionFailure {
    if let urlError = error as? URLError {
      switch urlError.code {
      case .userAuthenticationRequired, .userCancelledAuthentication:
        return .authenticationRequired(message: urlError.localizedDescription)
      case .networkConnectionLost: return .offline(message: urlError.localizedDescription)
      default: break
      }
    }
    return switch map(error) {
    case .Offline(let message): .offline(message: message)
    case .Timeout(let message): .timeout(message: message)
    case .Cancelled: .cancelled
    case .Tls(let message): .tls(message: message)
    case .Other(let message): .other(message: message)
    }
  }
}

// MARK: - ServicesLog

let servicesLogger = Logger(subsystem: "ai.omnigent", category: "services")

enum RefusedRequestLine {
  static let bodyLimit = 200

  static func make(_ request: URLRequest?, status: Int, body: Data?) -> String? {
    guard status >= 400 else { return nil }
    var components = request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
    let names = components?.queryItems?.map(\.name) ?? []
    components?.user = nil
    components?.password = nil
    components?.query = nil
    components?.fragment = nil
    let key = request?.value(forHTTPHeaderField: "X-Databricks-Omnigent-Slice-Key") ?? "none"
    let org = request?.value(forHTTPHeaderField: "X-Databricks-Org-Id") == nil ? "no" : "yes"
    let query = names.isEmpty ? "none" : names.joined(separator: ",")
    let tail = excerpt(of: body).map { " body=\($0)" } ?? ""
    return "HTTP \(status) \(request?.httpMethod ?? "GET") \(components?.string ?? "<no URL>") "
      + "key=\(key) query=\(query) org=\(org)\(tail)"
  }

  static func excerpt(of body: Data?) -> String? {
    guard let body, !body.isEmpty else { return nil }
    // A cut inside a multi-byte character must not lose the text before it.
    // swiftlint:disable:next optional_data_string_conversion
    let flat = String(decoding: body.prefix(bodyLimit * 4), as: UTF8.self)
      .split(whereSeparator: \.isNewline).joined(separator: " ")
    return flat.isEmpty ? nil : String(flat.prefix(bodyLimit))
  }
}

func logRefusedRequest(_ request: URLRequest?, status: Int, body: Data? = nil) {
  guard let line = RefusedRequestLine.make(request, status: status, body: body) else { return }
  servicesLogger.error("\(line, privacy: .public)")
}

// MARK: - SlowHTTPRead

enum SlowHTTPRead {
  static func record(_ task: URLSessionTask, metrics: URLSessionTaskMetrics) {
    let duration = metrics.taskInterval.duration
    guard duration >= 0.25, let request = task.originalRequest, request.httpMethod == "GET",
      let url = request.url, url.scheme == "http" || url.scheme == "https"
    else { return }
    let route = route(for: url)
    let status = (task.response as? HTTPURLResponse)?.statusCode
    let outcome = outcome(status: status, error: task.error)
    let tx = metrics.transactionMetrics.last
    let headers = milliseconds(from: tx?.requestEndDate, to: tx?.responseStartDate)
    let response = milliseconds(from: tx?.responseStartDate, to: tx?.responseEndDate)
    servicesLogger.notice(
      """
      Slow HTTP read route=\(route, privacy: .public) outcome=\(outcome, privacy: .public) \
      total_ms=\(Int(duration * 1_000)) last_header_wait_ms=\(headers) last_response_ms=\(response)
      """
    )
  }

  private static func milliseconds(from start: Date?, to end: Date?) -> Int {
    guard let start, let end, end >= start else { return -1 }
    return Int(end.timeIntervalSince(start) * 1_000)
  }

  private static func route(for url: URL) -> String {
    // Match from the end so hosted mounts and direct connections use the same labels.
    var segments = url.path(percentEncoded: true)
      .split(separator: "/", omittingEmptySubsequences: false).reversed().makeIterator()
    let keys = { URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
    switch (segments.next(), segments.next(), segments.next()) {
    case ("sidebar", "v1", _), ("projects", "sessions", "v1"), ("order", "projects", "v1"):
      return "sidebar"
    case ("sessions", "v1", _):
      let items = keys()
      if items.contains(where: { $0.name == "project" || $0.name == "pinned" }) { return "sidebar" }
      return items.contains(where: { $0.name == "search_query" }) ? "other" : "session-list"
    case ("items", let id?, "sessions") where !id.isEmpty && segments.next() == "v1":
      return "session-history"
    case (let id?, "sessions", "v1") where !id.isEmpty:
      return keys().contains(where: { $0.name == "include_items" }) ? "session-metadata" : "other"
    default: return "other"
    }
  }

  private static func outcome(status: Int?, error: (any Error)?) -> String {
    if let error { return (error as? URLError)?.code == .cancelled ? "cancelled" : "failed" }
    guard let status else { return "failed" }
    return status >= 400 ? "http-error" : "response"
  }
}
