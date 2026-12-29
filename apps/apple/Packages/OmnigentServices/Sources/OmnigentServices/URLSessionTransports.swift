public import Foundation
import Network
import OSLog
public import OmnigentCoreFFI
public import OmnigentPlatform
import Synchronization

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
final class UncheckedBox<Value>: @unchecked Sendable {
  let value: Value
  init(_ value: Value) { self.value = value }
}
let unlimitedSessionTimeout: TimeInterval = 60 * 60 * 24 * 365
let servicesLogger = Logger(subsystem: "ai.omnigent", category: "services")
let crlfDelimiter = Data("\r\n\r\n".utf8)
func exchange<Value>(_ slot: inout Value, _ next: Value) -> Value {
  defer { slot = next }
  return slot
}
func makeStatelessSessionConfiguration(from base: URLSessionConfiguration = .ephemeral, requestTimeout: TimeInterval, resourceTimeout: TimeInterval? = nil) -> URLSessionConfiguration {
  base.timeoutIntervalForRequest = requestTimeout
  if let resourceTimeout { base.timeoutIntervalForResource = resourceTimeout }
  (base.waitsForConnectivity, base.httpShouldSetCookies, base.httpCookieAcceptPolicy, base.httpCookieStorage, base.urlCache, base.requestCachePolicy) = (
    false, false, .never, nil, nil, .reloadIgnoringLocalCacheData)
  return base
}
func makeSerialOperationQueue(name: String) -> OperationQueue {
  let queue = OperationQueue()
  (queue.maxConcurrentOperationCount, queue.name) = (1, name)
  return queue
}
func afterDelay(_ duration: Duration, _ action: @escaping @Sendable () -> Void) -> Task<Void, Never> {
  Task { if (try? await Task.sleep(for: duration)) != nil { action() } }
}
func withDeadline<Value>(_ duration: Duration, onTimeout: @escaping @Sendable () -> Void, body: () async throws -> Value) async rethrows -> Value {
  let deadline = afterDelay(duration, onTimeout)
  defer { deadline.cancel() }
  return try await body()
}
func bigEndianBytes(_ value: UInt32) -> Data { Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }) }
func readBigEndianUInt(_ bytes: some Sequence<UInt8>) -> Int { bytes.reduce(0) { ($0 << 8) | Int($1) } }
private final class ReceiveWaiter: Sendable {
  private enum State {
    case idle, done
    case waiting(CheckedContinuation<Data, any Error>)
    case ready(Result<Data, any Error>)
  }
  private let state = Mutex(State.idle)
  func install(_ continuation: CheckedContinuation<Data, any Error>) -> Bool {
    let early = state.withLock { current -> Result<Data, any Error>? in
      if case .ready(let result) = exchange(&current, .waiting(continuation)) {
        current = .done
        return result
      }
      return nil
    }
    if let early {
      continuation.resume(with: early)
      return false
    }
    return true
  }
  @discardableResult
  func resume(with result: Result<Data, any Error>) -> Bool {
    let outcome = state.withLock { current -> (won: Bool, continuation: CheckedContinuation<Data, any Error>?) in
      switch current {
      case .idle:
        current = .ready(result)
        return (true, nil)
      case .waiting(let continuation):
        current = .done
        return (true, continuation)
      case .ready, .done:
        return (false, nil)
      }
    }
    outcome.continuation?.resume(with: result)
    return outcome.won
  }
}
extension NWConnection {
  func sendAsync(_ content: Data) async throws {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
      send(content: content, completion: .contentProcessed { err in if let err { done.resume(throwing: err) } else { done.resume() } })
    }
  }
  func receiveChunk(maximumLength: Int, onEOF errorOnEOF: any Error) async throws -> Data {
    let waiter = ReceiveWaiter()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { done in
        guard waiter.install(done) else { return }
        receive(minimumIncompleteLength: 1, maximumLength: maximumLength) { data, _, _, err in
          if let err { waiter.resume(with: .failure(err)) }
          else if let data, !data.isEmpty { waiter.resume(with: .success(data)) }
          else { waiter.resume(with: .failure(errorOnEOF)) }
        }
      }
    } onCancel: {
      if waiter.resume(with: .failure(CancellationError())) { self.cancel() }
    }
  }
}
class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}
/// Maps Foundation networking errors onto the core's `TransportError` and `ConnectionFailure`.
public enum TransportErrorMapping {
  /// Maps any error thrown while performing a request.
  public static func map(_ error: any Error) -> TransportError {
    switch error {
    case let err as TransportError: err
    case let err as PairedWorkspaceChannel.ChannelError: err.transportError
    case let err as PairedTransportError: .Other(message: err.localizedDescription)
    case is CancellationError: .Cancelled
    case let err as URLError: map(err)
    default: .Other(message: String(describing: error))
    }
  }
  /// Maps a `URLError` by code.
  public static func map(_ error: URLError) -> TransportError {
    let msg = error.localizedDescription
    return switch error.code {
    case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed: .Offline(message: msg)
    case .timedOut: .Timeout(message: msg)
    case .cancelled: .Cancelled
    case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection: .Tls(message: msg)
    default: .Other(message: "\(msg) (URLError \(error.code.rawValue))")
    }
  }
  /// Maps an error that ended a long-lived stream or socket.
  public static func connectionFailure(from error: any Error) -> ConnectionFailure {
    if let err = error as? URLError {
      switch err.code {
      case .userAuthenticationRequired, .userCancelledAuthentication: return .authenticationRequired(message: err.localizedDescription)
      case .networkConnectionLost: return .offline(message: err.localizedDescription)
      default: break
      }
    }
    return switch map(error) {
    case .Offline(let msg): .offline(message: msg)
    case .Timeout(let msg): .timeout(message: msg)
    case .Cancelled: .cancelled
    case .Tls(let msg): .tls(message: msg)
    case .Other(let msg): .other(message: msg)
    }
  }
}
enum RefusedRequestLine {
  static let bodyLimit = 200
  static func make(_ request: URLRequest?, status: Int, body: Data?) -> String? {
    guard status >= 400 else { return nil }
    let (urlText, query): (String, String) = request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }.map { raw in
      var parts = raw
      let names = parts.queryItems?.map(\.name) ?? []
      (parts.user, parts.password, parts.query, parts.fragment) = (nil, nil, nil, nil)
      return (parts.string ?? "<no URL>", names.isEmpty ? "none" : names.joined(separator: ","))
    } ?? ("<no URL>", "none")
    let key = request?.value(forHTTPHeaderField: "X-Databricks-Omnigent-Slice-Key") ?? "none"
    let org = request?.value(forHTTPHeaderField: "X-Databricks-Org-Id") == nil ? "no" : "yes"
    return "HTTP \(status) \(request?.httpMethod ?? "GET") \(urlText) key=\(key) query=\(query) org=\(org)\(excerpt(of: body).map { " body=\($0)" } ?? "")"
  }
  static func excerpt(of body: Data?) -> String? {
    guard let body, !body.isEmpty else { return nil }
    // swiftlint:disable:next optional_data_string_conversion
    let flat = String(decoding: body.prefix(bodyLimit * 4), as: UTF8.self).split(whereSeparator: \.isNewline).joined(separator: " ")
    return flat.isEmpty ? nil : String(flat.prefix(bodyLimit))
  }
}
func logRefusedRequest(_ request: URLRequest?, status: Int, body: Data? = nil) {
  if let line = RefusedRequestLine.make(request, status: status, body: body) { servicesLogger.error("\(line, privacy: .public)") }
}
enum SlowHTTPRead {
  static func record(_ task: URLSessionTask, metrics: URLSessionTaskMetrics) {
    let duration = metrics.taskInterval.duration
    guard duration >= 0.25, let req = task.originalRequest, req.httpMethod == "GET", let url = req.url, url.scheme == "http" || url.scheme == "https" else { return }
    let lastTx = metrics.transactionMetrics.last
    let (headers, body) = (millis(from: lastTx?.requestEndDate, to: lastTx?.responseStartDate), millis(from: lastTx?.responseStartDate, to: lastTx?.responseEndDate))
    let outcome = task.error.map { ($0 as? URLError)?.code == .cancelled ? "cancelled" : "failed" }
      ?? (task.response as? HTTPURLResponse).map { $0.statusCode >= 400 ? "http-error" : "response" } ?? "failed"
    servicesLogger.notice("Slow HTTP read route=\(route(for: url), privacy: .public) outcome=\(outcome, privacy: .public) total_ms=\(Int(duration * 1_000)) last_header_wait_ms=\(headers) last_response_ms=\(body)")
  }
  private static func millis(from start: Date?, to end: Date?) -> Int {
    guard let start, let end, end >= start else { return -1 }
    return Int(end.timeIntervalSince(start) * 1_000)
  }
  private static func route(for url: URL) -> String {
    var segs = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: false).reversed().makeIterator()
    let hasQuery: (Set<String>) -> Bool = { names in (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).contains { names.contains($0.name) } }
    return switch (segs.next(), segs.next(), segs.next()) {
    case ("sidebar", "v1", _), ("projects", "sessions", "v1"), ("order", "projects", "v1"): "sidebar"
    case ("sessions", "v1", _): hasQuery(["project", "pinned"]) ? "sidebar" : (hasQuery(["search_query"]) ? "other" : "session-list")
    case ("items", let id?, "sessions") where !id.isEmpty && segs.next() == "v1": "session-history"
    case (let id?, "sessions", "v1") where !id.isEmpty: hasQuery(["include_items"]) ? "session-metadata" : "other"
    default: "other"
    }
  }
}
/// `HttpTransport` host implementation backed by `URLSession`.
public final class URLSessionHttpTransport: HttpTransport, Sendable {
  private let session, heldSession: URLSession
  private let routes: PhoneRelayRoutes?
  private let workspace: PhoneRelayRoutes.Workspace?
  private let redirectPolicy = RefuseRedirects()
  static let heldRequestTimeout: TimeInterval = 86_400
  /// Creates a transport.
  public init(session: URLSession? = nil, routes: PhoneRelayRoutes? = nil) {
    (self.routes, workspace, self.session, heldSession) = (routes, nil, session ?? Self.makeDefaultSession(), session ?? Self.makeHeldSession())
  }
  /// Creates an HTTP transport bound to this installation of the Mac workspace.
  public init(pairedWorkspace link: PhoneRelayLink, routes: PhoneRelayRoutes = .shared) {
    (self.routes, workspace, session, heldSession) = (routes, PhoneRelayRoutes.Workspace(link, routes: routes), Self.makeDefaultSession(), Self.makeHeldSession())
  }
  /// The default session, except that it waits up to ``heldRequestTimeout`` for a reply.
  public static func makeHeldSession() -> URLSession { makeDefaultSession(timeout: heldRequestTimeout) }
  /// An ephemeral session with cookies and caching disabled.
  public static func makeDefaultSession(timeout: TimeInterval = 30) -> URLSession { URLSession(configuration: makeConfiguration(timeout: timeout)) }
  static func makeConfiguration(timeout: TimeInterval) -> URLSessionConfiguration { makeStatelessSessionConfiguration(requestTimeout: timeout) }
  static func isHeldForTheUser(_ request: HttpRequest) -> Bool {
    guard request.method == "POST", let path = URLComponents(string: request.url)?.path else { return false }
    let tail = Array(path.split(separator: "/").suffix(4))
    return tail.count == 4 && tail[0] == "v1" && tail[1] == "sessions" && tail[3] == "events"
  }
  /// Sends `request` and returns the response, whatever its status.
  public func send(request: HttpRequest) async throws(TransportError) -> HttpResponse { try await perform(request, progress: nil) }
  /// Sends a multipart upload and reports the fraction of its body written to the connection.
  public func upload(_ request: HttpRequest, progress: @escaping @Sendable (Double) -> Void) async throws(TransportError) -> HttpResponse {
    try await perform(request, progress: progress)
  }
  private func perform(_ request: HttpRequest, progress: (@Sendable (Double) -> Void)?) async throws(TransportError) -> HttpResponse {
    let held = Self.isHeldForTheUser(request)
    if let workspace { return try await workspace.open(request, kind: .http).http(held: held, progress: progress) }
    var urlReq = try Self.makeURLRequest(request)
    if held { urlReq.timeoutInterval = Self.heldRequestTimeout }
    let prepared = urlReq
    let (data, response): (Data, URLResponse)
    do {
      let run: @Sendable (URLSession) async throws -> (Data, URLResponse) = { session in
        guard let progress, let body = prepared.httpBody else { return try await session.data(for: prepared, delegate: self.redirectPolicy) }
        var upload = prepared
        upload.httpBody = nil
        return try await session.upload(for: upload, from: body, delegate: RefuseRedirects(progress: progress))
      }
      if let routes, let target = try PhoneRelayRoutes.Target(urlReq.url) { (data, response) = try await routes.perform(to: target, held: held, operation: run) }
      else { (data, response) = try await run(held ? heldSession : session) }
    } catch { throw TransportErrorMapping.map(error) }
    guard let http = response as? HTTPURLResponse else { throw .Other(message: "Expected an HTTP response from \(request.url), got \(type(of: response))") }
    logRefusedRequest(urlReq, status: http.statusCode, body: data)
    return HttpResponse(status: UInt16(truncatingIfNeeded: http.statusCode), headers: Self.headers(from: http), body: data)
  }
  static func makeURLRequest(_ request: HttpRequest) throws(TransportError) -> URLRequest {
    guard let url = URL(string: request.url), url.scheme != nil else { throw .Other(message: "Invalid request URL: \(request.url)") }
    var urlReq = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    (urlReq.httpShouldHandleCookies, urlReq.httpMethod, urlReq.httpBody) = (false, request.method, request.body)
    for header in request.headers { urlReq.addValue(header.value, forHTTPHeaderField: header.name) }
    return urlReq
  }
  static func headers(from response: HTTPURLResponse) -> [HttpHeader] {
    response.allHeaderFields.map { HttpHeader(name: String(describing: $0.key), value: String(describing: $0.value)) }
      .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }
}
private final class RefuseRedirects: NoRedirectDelegate, @unchecked Sendable {
  let progress: (@Sendable (Double) -> Void)?
  private let lastPercent = Mutex(-1)
  init(progress: (@Sendable (Double) -> Void)? = nil) { self.progress = progress }
  func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) { SlowHTTPRead.record(task, metrics: metrics) }
  func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
    guard let progress, totalBytesExpectedToSend > 0 else { return }
    let fraction = min(1, max(0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    let percent = Int(fraction * 100)
    if lastPercent.withLock({ prev in percent > prev ? (exchange(&prev, percent) != percent) : false }) { progress(fraction) }
  }
}
/// `EventStreamTransport` host implementation that streams a response body with `URLSession`.
public final class URLSessionEventStreamTransport: EventStreamTransport, Sendable {
  private let routes: PhoneRelayRoutes?
  private let workspace: PhoneRelayRoutes.Workspace?
  /// Creates a transport.
  public init(routes: PhoneRelayRoutes? = nil) { (self.routes, workspace) = (routes, nil) }
  /// Creates an event stream transport bound to this installation of the Mac workspace.
  public init(pairedWorkspace link: PhoneRelayLink, routes: PhoneRelayRoutes = .shared) { (self.routes, workspace) = (routes, PhoneRelayRoutes.Workspace(link, routes: routes)) }
  /// Starts a streaming request.
  public func openStream(request: HttpRequest, sink: ByteSink) throws(TransportError) -> any StreamHandle { try startStream(request: request, sink: sink) }
  func startStream(request: HttpRequest, sink: any ByteSinkReceiving) throws(TransportError) -> any StreamHandle {
    if let workspace { return PhoneWorkspaceStream(exchange: try workspace.open(request, kind: .events), sink: sink) }
    let delegate = EventStreamDelegate(sink: sink)
    return try PhoneRelayRoutes.openStreamingSession(routes: routes, request: request, delegate: delegate, queue: delegate.queue) { session, urlRequest in
      let task = session.dataTask(with: urlRequest)
      task.resume()
      return StreamHandleImpl(session: session, task: task, control: delegate)
    }
  }
}
private final class StreamHandleImpl: StreamHandle, Sendable {
  private let session: URLSession
  private let task: URLSessionDataTask
  private let control: EventStreamDelegate
  init(session: URLSession, task: URLSessionDataTask, control: EventStreamDelegate) { (self.session, self.task, self.control) = (session, task, control) }
  func cancel() {
    control.cancel()
    task.cancel()
    session.invalidateAndCancel()
  }
}
final class EventStreamDelegate: NoRedirectDelegate, URLSessionDataDelegate, @unchecked Sendable {
  struct State {
    var finished = false
    var cancelled = false
    var refusal: Refusal?
  }
  struct Refusal {
    let request: URLRequest?
    let response: HTTPURLResponse
    var body = Data()
  }
  let sink: any ByteSinkReceiving
  let queue = makeSerialOperationQueue(name: "ai.omnigent.event-stream")
  private let state = Mutex(State())
  init(sink: any ByteSinkReceiving) { self.sink = sink }
  func cancel() { state.withLock { $0.cancelled = true } }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
    guard state.withLock({ !$0.cancelled && !$0.finished }) else {
      completionHandler(.cancel)
      return
    }
    guard let http = response as? HTTPURLResponse else {
      completionHandler(.cancel)
      finish(.other(message: "Expected an HTTP response, got \(type(of: response))"), session)
      return
    }
    completionHandler(.allow)
    if http.statusCode >= 400 { state.withLock { $0.refusal = Refusal(request: dataTask.originalRequest, response: http) } } else { deliver(http) }
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let action = state.withLock { state -> (deliver: Refusal?, pass: Bool) in
      guard !state.cancelled, !state.finished else { return (nil, false) }
      guard state.refusal != nil else { return (nil, true) }
      state.refusal?.body.append(data)
      return (state.refusal?.body.count ?? 0) >= RefusedRequestLine.bodyLimit * 4 ? (state.refusal.take(), false) : (nil, false)
    }
    if action.pass { sink.chunk(bytes: data) } else if let refusal = action.deliver { emitRefusal(refusal) }
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    if let refusal = state.withLock({ !$0.cancelled && !$0.finished ? $0.refusal.take() : nil }) { emitRefusal(refusal) }
    finish(error.map(TransportErrorMapping.connectionFailure(from:)), session)
  }
  private func deliver(_ response: HTTPURLResponse) {
    sink.response(status: UInt16(truncatingIfNeeded: response.statusCode), headers: URLSessionHttpTransport.headers(from: response))
  }
  private func emitRefusal(_ refusal: Refusal) {
    logRefusedRequest(refusal.request, status: refusal.response.statusCode, body: refusal.body)
    deliver(refusal.response)
    if !refusal.body.isEmpty { sink.chunk(bytes: refusal.body) }
  }
  private func finish(_ failure: ConnectionFailure?, _ session: URLSession) {
    let ok = state.withLock { !exchange(&$0.finished, true) && !$0.cancelled }
    session.finishTasksAndInvalidate()
    if ok { sink.finish(failure: failure) }
  }
}
/// `WebSocketTransport` host implementation backed by `URLSessionWebSocketTask`.
public final class URLSessionWebSocketTransport: WebSocketTransport, Sendable {
  static let maximumMessageSize = 8 * 1024 * 1024
  private let routes: PhoneRelayRoutes?
  private let workspace: PhoneRelayRoutes.Workspace?
  /// Creates a transport.
  public init(routes: PhoneRelayRoutes? = nil) { (self.routes, workspace) = (routes, nil) }
  /// Creates a WebSocket transport bound to this installation of the Mac workspace.
  public init(pairedWorkspace link: PhoneRelayLink, routes: PhoneRelayRoutes = .shared) { (self.routes, workspace) = (routes, PhoneRelayRoutes.Workspace(link, routes: routes)) }
  /// Starts a WebSocket upgrade.
  public func openSocket(request: HttpRequest, sink: MessageSink) throws(TransportError) -> any WebSocketHandle { try startSocket(request: request, sink: sink) }
  func startSocket(request: HttpRequest, sink: any MessageSinkReceiving) throws(TransportError) -> any WebSocketHandle {
    if let workspace { return PhoneWorkspaceSocket(exchange: try workspace.open(request, kind: .socket), sink: sink) }
    let delegate = SocketDelegate(sink: sink)
    return try PhoneRelayRoutes.openStreamingSession(routes: routes, request: request, delegate: delegate, queue: delegate.queue) { session, urlRequest in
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
  init(session: URLSession, task: URLSessionWebSocketTask) { (self.session, self.task) = (session, task) }
  private func send(_ message: URLSessionWebSocketTask.Message) async throws(TransportError) {
    do { try await task.send(message) } catch { throw TransportErrorMapping.map(error) }
  }
  func sendText(text: String) async throws(TransportError) { try await send(.string(text)) }
  func sendBinary(bytes: Data) async throws(TransportError) { try await send(.data(bytes)) }
  func close(code: UInt16, reason: String) { task.cancel(with: .init(rawValue: Int(code)) ?? .invalid, reason: reason.isEmpty ? nil : Data(reason.utf8)) }
}
final class SocketDelegate: NoRedirectDelegate, URLSessionWebSocketDelegate, @unchecked Sendable {
  let sink: any MessageSinkReceiving
  let queue = makeSerialOperationQueue(name: "ai.omnigent.websocket")
  private let state = Mutex((opened: false, ended: false))
  init(sink: any MessageSinkReceiving) { self.sink = sink }
  func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
    queue.addOperation { [self] in
      guard state.withLock({ !$0.ended && !exchange(&$0.opened, true) }) else { return }
      sink.opened()
      receiveNext(webSocketTask)
    }
  }
  func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
    // swiftlint:disable:next optional_data_string_conversion
    let (code, text) = (UInt16(truncatingIfNeeded: closeCode.rawValue), String(decoding: reason ?? Data(), as: UTF8.self))
    queue.addOperation { [self] in end(.closed(code: code, reason: text), session: session) }
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    let response = task.response as? HTTPURLResponse
    queue.addOperation { [self] in
      if !state.withLock({ $0.opened }), let response, response.statusCode != 101 {
        logRefusedRequest(task.originalRequest, status: response.statusCode)
        return end(.handshakeRejected(status: UInt16(truncatingIfNeeded: response.statusCode)), session: session)
      }
      end(.failed(failure: error.map(TransportErrorMapping.connectionFailure(from:)) ?? .other(message: "The WebSocket ended without a close frame.")), session: session)
    }
  }
  private func receiveNext(_ task: URLSessionWebSocketTask) {
    task.receive { [self] result in
      queue.addOperation { [self] in
        guard case .success(let message) = result else { return }
        let frame: SocketMessage? = switch message {
        case .string(let text): .text(text: text)
        case .data(let bytes): .binary(bytes: bytes)
        @unknown default: nil
        }
        deliver(frame, from: task)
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
    let ok = state.withLock { !exchange(&$0.ended, true) }
    session?.finishTasksAndInvalidate()
    if ok { sink.ended(end: end) }
  }
}
