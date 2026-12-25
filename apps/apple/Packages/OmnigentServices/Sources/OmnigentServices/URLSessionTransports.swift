public import Foundation
import ImageIO
import Network
import OSLog
public import OmnigentCoreFFI
public import OmnigentPlatform
import Synchronization
import UniformTypeIdentifiers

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
func makeStatelessSessionConfiguration(
  from base: URLSessionConfiguration = .ephemeral, requestTimeout: TimeInterval,
  resourceTimeout: TimeInterval? = nil
) -> URLSessionConfiguration {
  base.timeoutIntervalForRequest = requestTimeout
  if let resourceTimeout { base.timeoutIntervalForResource = resourceTimeout }
  (base.waitsForConnectivity, base.httpShouldSetCookies, base.httpCookieAcceptPolicy) = (
    false, false, .never
  )
  (base.httpCookieStorage, base.urlCache, base.requestCachePolicy) = (
    nil, nil, .reloadIgnoringLocalCacheData
  )
  return base
}
func makeSerialOperationQueue(name: String) -> OperationQueue {
  let queue = OperationQueue()
  (queue.maxConcurrentOperationCount, queue.name) = (1, name)
  return queue
}
func afterDelay(_ duration: Duration, _ action: @escaping @Sendable () -> Void) -> Task<Void, Never>
{ Task { if (try? await Task.sleep(for: duration)) != nil { action() } } }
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
    // swiftlint:disable:next optional_data_string_conversion
    let flat = String(decoding: body.prefix(bodyLimit * 4), as: UTF8.self).split(
      whereSeparator: \.isNewline
    ).joined(separator: " ")
    return flat.isEmpty ? nil : String(flat.prefix(bodyLimit))
  }
}
func logRefusedRequest(_ request: URLRequest?, status: Int, body: Data? = nil) {
  if let line = RefusedRequestLine.make(request, status: status, body: body) {
    servicesLogger.error("\(line, privacy: .public)")
  }
}
enum SlowHTTPRead {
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
    var segments = url.path(percentEncoded: true).split(
      separator: "/", omittingEmptySubsequences: false
    ).reversed().makeIterator()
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
/// Anonymous reads for the canonical attachment GitHub shows on a PR.
nonisolated public enum PublicPullRequestImage {
  private static let limit = 10 * 1_024 * 1_024
  private static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]
  private static let imageTypes: Set<String> = [
    "image/png", "image/jpeg", "image/gif", "image/webp", "image/avif",
  ]
  struct Unavailable: LocalizedError {
    var errorDescription: String? { "The public attachment could not be loaded." }
  }
  /// Reads a provider asset anonymously, with bounded bytes and checked redirects.
  public static func read(_ asset: UUID) async throws -> Data {
    try await read(asset, configuration: .ephemeral)
  }
  static func read(_ asset: UUID, configuration: URLSessionConfiguration) async throws -> Data {
    let address = "https://github.com/user-attachments/assets/" + asset.uuidString.lowercased()
    guard let initial = URL(string: address) else { throw Unavailable() }
    _ = makeStatelessSessionConfiguration(
      from: configuration, requestTimeout: 15, resourceTimeout: 30)
    (configuration.urlCredentialStorage, configuration.httpAdditionalHeaders) = (nil, nil)
    let session = URLSession(
      configuration: configuration, delegate: PublicImageDelegate(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    do { return try await fetch(initial, session: session) } catch {
      try Task.checkCancellation()
      throw Unavailable()
    }
  }
  private static func fetch(_ initial: URL, session: URLSession) async throws -> Data {
    var current = initial
    let deadline = Date(timeIntervalSinceNow: 30)
    for hop in 0...3 {
      try Task.checkCancellation()
      let remaining = deadline.timeIntervalSinceNow
      guard remaining > 0 else { throw Unavailable() }
      var request = URLRequest(url: current, timeoutInterval: min(15, remaining))
      request.httpShouldHandleCookies = false
      request.setValue("image/*", forHTTPHeaderField: "Accept")
      request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
      let (bytes, reply) = try await session.bytes(for: request)
      defer { bytes.task.cancel() }
      guard let response = reply as? HTTPURLResponse else { throw Unavailable() }
      if redirectStatuses.contains(response.statusCode) {
        guard hop < 3, let location = response.value(forHTTPHeaderField: "Location"),
          let next = signedDestination(location, relativeTo: current)
        else { throw Unavailable() }
        current = next
        continue
      }
      return try await raster(from: bytes, response: response)
    }
    throw Unavailable()
  }
  private static func raster(from bytes: URLSession.AsyncBytes, response: HTTPURLResponse)
    async throws -> Data
  {
    if let declared = response.value(forHTTPHeaderField: "Content-Length") {
      guard let size = Int(declared), (0...limit).contains(size) else { throw Unavailable() }
    }
    let mime = response.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first?
      .trimmingCharacters(in: .whitespaces).lowercased()
    guard response.statusCode == 200, let mime, imageTypes.contains(mime),
      response.expectedContentLength <= Int64(limit),
      (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased()
        == "identity"
    else { throw Unavailable() }
    var data = Data()
    for try await byte in bytes {
      guard data.count < limit else { throw Unavailable() }
      data.append(byte)
    }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let format = CGImageSourceGetType(source), UTType(format as String)?.preferredMIMEType == mime
    else { throw Unavailable() }
    return data
  }
  static func signedDestination(_ location: String, relativeTo current: URL) -> URL? {
    let reference = String(location.prefix { $0 != "#" })
    let path = reference.prefix { $0 != "?" }.lowercased()
    guard !reference.isEmpty, reference.utf8.allSatisfy({ $0 > 0x20 && $0 != 0x7f }),
      !reference.contains("\\"),
      !["%2e", "%2f", "%5c"].contains(where: path.contains),
      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
      let result = URL(string: reference, relativeTo: current)?.absoluteURL,
      let parts = URLComponents(url: result, resolvingAgainstBaseURL: false),
      parts.scheme == "https",
      parts.percentEncodedHost == "private-user-images.githubusercontent.com", parts.user == nil,
      parts.password == nil, parts.port == nil
    else { return nil }
    return result
  }
}
nonisolated private final class PublicImageDelegate: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }
  func urlSession(
    _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
    completionHandler:
      @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    let trust =
      challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
    completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
  }
}
/// `HttpTransport` host implementation backed by `URLSession`.
public final class URLSessionHttpTransport: HttpTransport, Sendable {
  private let session: URLSession
  private let heldSession: URLSession
  private let routes: PhoneRelayRoutes?
  private let workspace: PhoneRelayRoutes.Workspace?
  private let redirectPolicy = RefuseRedirects()
  static let heldRequestTimeout: TimeInterval = 86_400
  /// Creates a transport.
  public init(session: URLSession? = nil, routes: PhoneRelayRoutes? = nil) {
    (self.routes, workspace) = (routes, nil)
    (self.session, heldSession) = (
      session ?? Self.makeDefaultSession(), session ?? Self.makeHeldSession()
    )
  }
  /// Creates an HTTP transport bound to this installation of the Mac workspace.
  public init(pairedWorkspace link: PhoneRelayLink, routes: PhoneRelayRoutes = .shared) {
    (self.routes, workspace) = (routes, PhoneRelayRoutes.Workspace(link, routes: routes))
    (session, heldSession) = (Self.makeDefaultSession(), Self.makeHeldSession())
  }
  /// The default session, except that it waits up to ``heldRequestTimeout`` for a reply.
  public static func makeHeldSession() -> URLSession {
    makeDefaultSession(timeout: heldRequestTimeout)
  }
  /// An ephemeral session with cookies and caching disabled.
  public static func makeDefaultSession(timeout: TimeInterval = 30) -> URLSession {
    URLSession(configuration: makeConfiguration(timeout: timeout))
  }
  static func makeConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
    makeStatelessSessionConfiguration(requestTimeout: timeout)
  }
  static func isHeldForTheUser(_ request: HttpRequest) -> Bool {
    guard request.method == "POST", let path = URLComponents(string: request.url)?.path else {
      return false
    }
    let tail = Array(path.split(separator: "/").suffix(4))
    return tail.count == 4 && tail[0] == "v1" && tail[1] == "sessions" && tail[3] == "events"
  }
  /// Sends `request` and returns the response, whatever its status.
  public func send(request: HttpRequest) async throws(TransportError) -> HttpResponse {
    try await perform(request, progress: nil)
  }
  /// Sends a multipart upload and reports the fraction of its body written to the connection.
  public func upload(_ request: HttpRequest, progress: @escaping @Sendable (Double) -> Void)
    async throws(TransportError) -> HttpResponse
  { try await perform(request, progress: progress) }
  private func perform(_ request: HttpRequest, progress: (@Sendable (Double) -> Void)?)
    async throws(TransportError) -> HttpResponse
  {
    let held = Self.isHeldForTheUser(request)
    if let workspace {
      return try await workspace.open(request, kind: .http).http(held: held, progress: progress)
    }
    var urlRequest = try Self.makeURLRequest(request)
    if held { urlRequest.timeoutInterval = Self.heldRequestTimeout }
    let prepared = urlRequest
    let (data, response): (Data, URLResponse)
    do {
      let operation: @Sendable (URLSession) async throws -> (Data, URLResponse) = { session in
        if let progress, let body = prepared.httpBody {
          var upload = prepared
          upload.httpBody = nil
          return try await session.upload(
            for: upload, from: body, delegate: RefuseRedirects(progress: progress))
        }
        return try await session.data(for: prepared, delegate: self.redirectPolicy)
      }
      if let routes, let target = try PhoneRelayRoutes.Target(urlRequest.url) {
        (data, response) = try await routes.perform(to: target, held: held, operation: operation)
      } else {
        (data, response) = try await operation(held ? heldSession : session)
      }
    } catch { throw TransportErrorMapping.map(error) }
    guard let http = response as? HTTPURLResponse else {
      throw .Other(
        message: "Expected an HTTP response from \(request.url), got \(type(of: response))")
    }
    logRefusedRequest(urlRequest, status: http.statusCode, body: data)
    return HttpResponse(
      status: UInt16(truncatingIfNeeded: http.statusCode), headers: Self.headers(from: http),
      body: data)
  }
  static func makeURLRequest(_ request: HttpRequest) throws(TransportError) -> URLRequest {
    guard let url = URL(string: request.url), url.scheme != nil else {
      throw .Other(message: "Invalid request URL: \(request.url)")
    }
    var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    (urlRequest.httpShouldHandleCookies, urlRequest.httpMethod, urlRequest.httpBody) = (
      false, request.method, request.body
    )
    for header in request.headers {
      urlRequest.addValue(header.value, forHTTPHeaderField: header.name)
    }
    return urlRequest
  }
  static func headers(from response: HTTPURLResponse) -> [HttpHeader] {
    response.allHeaderFields.map {
      HttpHeader(name: String(describing: $0.key), value: String(describing: $0.value))
    }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }
}
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  let progress: (@Sendable (Double) -> Void)?
  private let lastPercent = Mutex(-1)
  init(progress: (@Sendable (Double) -> Void)? = nil) { self.progress = progress }
  func urlSession(
    _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
  ) { SlowHTTPRead.record(task, metrics: metrics) }
  func urlSession(
    _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
    totalBytesSent: Int64, totalBytesExpectedToSend: Int64
  ) {
    guard let progress, totalBytesExpectedToSend > 0 else { return }
    let fraction = min(1, max(0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    let percent = Int(fraction * 100)
    let advanced = lastPercent.withLock { previous -> Bool in
      guard percent > previous else { return false }
      previous = percent
      return true
    }
    if advanced { progress(fraction) }
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }
}
/// `EventStreamTransport` host implementation that streams a response body with `URLSession`.
public final class URLSessionEventStreamTransport: EventStreamTransport, Sendable {
  private let routes: PhoneRelayRoutes?
  private let workspace: PhoneRelayRoutes.Workspace?
  /// Creates a transport.
  public init(routes: PhoneRelayRoutes? = nil) { (self.routes, workspace) = (routes, nil) }
  /// Creates an event stream transport bound to this installation of the Mac workspace.
  public init(pairedWorkspace link: PhoneRelayLink, routes: PhoneRelayRoutes = .shared) {
    (self.routes, workspace) = (routes, PhoneRelayRoutes.Workspace(link, routes: routes))
  }
  /// Starts a streaming request.
  public func openStream(request: HttpRequest, sink: ByteSink) throws(TransportError)
    -> any StreamHandle
  { try startStream(request: request, sink: sink) }
  func startStream(request: HttpRequest, sink: any ByteSinkReceiving) throws(TransportError)
    -> any StreamHandle
  {
    if let workspace {
      return PhoneWorkspaceStream(exchange: try workspace.open(request, kind: .events), sink: sink)
    }
    let delegate = EventStreamDelegate(sink: sink)
    return try PhoneRelayRoutes.openStreamingSession(
      routes: routes, request: request, delegate: delegate, queue: delegate.queue
    ) { session, urlRequest in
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
  init(session: URLSession, task: URLSessionDataTask, control: EventStreamDelegate) {
    (self.session, self.task, self.control) = (session, task, control)
  }
  func cancel() {
    control.cancel()
    task.cancel()
    session.invalidateAndCancel()
  }
}
final class EventStreamDelegate: NSObject, URLSessionDataDelegate, Sendable {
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
  let queue: OperationQueue
  private let state = Mutex(State())
  init(sink: any ByteSinkReceiving) {
    (self.sink, queue) = (sink, makeSerialOperationQueue(name: "ai.omnigent.event-stream"))
  }
  func cancel() { state.withLock { $0.cancelled = true } }
  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    guard isLive() else {
      completionHandler(.cancel)
      return
    }
    guard let http = response as? HTTPURLResponse else {
      completionHandler(.cancel)
      finish(
        with: .other(message: "Expected an HTTP response, got \(type(of: response))"),
        session: session)
      return
    }
    completionHandler(.allow)
    if http.statusCode >= 400 {
      state.withLock { $0.refusal = Refusal(request: dataTask.originalRequest, response: http) }
    } else {
      deliver(http)
    }
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let action = state.withLock { state -> (deliver: Refusal?, passthrough: Bool) in
      guard !state.cancelled, !state.finished else { return (nil, false) }
      guard state.refusal != nil else { return (nil, true) }
      state.refusal?.body.append(data)
      guard (state.refusal?.body.count ?? 0) >= RefusedRequestLine.bodyLimit * 4 else {
        return (nil, false)
      }
      return (state.refusal.take(), false)
    }
    if action.passthrough {
      sink.chunk(bytes: data)
    } else if let refusal = action.deliver {
      emitRefusal(refusal)
    }
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    if isLive(), let refusal = state.withLock({ $0.refusal.take() }) { emitRefusal(refusal) }
    finish(with: error.map(TransportErrorMapping.connectionFailure(from:)), session: session)
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }
  private func deliver(_ response: HTTPURLResponse) {
    sink.response(
      status: UInt16(truncatingIfNeeded: response.statusCode),
      headers: URLSessionHttpTransport.headers(from: response))
  }
  private func emitRefusal(_ refusal: Refusal) {
    logRefusedRequest(refusal.request, status: refusal.response.statusCode, body: refusal.body)
    deliver(refusal.response)
    if !refusal.body.isEmpty { sink.chunk(bytes: refusal.body) }
  }
  private func isLive() -> Bool { state.withLock { !$0.cancelled && !$0.finished } }
  private func finish(with failure: ConnectionFailure?, session: URLSession) {
    let deliver = state.withLock { state -> Bool in
      guard !state.finished else { return false }
      state.finished = true
      return !state.cancelled
    }
    session.finishTasksAndInvalidate()
    if deliver { sink.finish(failure: failure) }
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
  public init(pairedWorkspace link: PhoneRelayLink, routes: PhoneRelayRoutes = .shared) {
    (self.routes, workspace) = (routes, PhoneRelayRoutes.Workspace(link, routes: routes))
  }
  /// Starts a WebSocket upgrade.
  public func openSocket(request: HttpRequest, sink: MessageSink) throws(TransportError)
    -> any WebSocketHandle
  { try startSocket(request: request, sink: sink) }
  func startSocket(request: HttpRequest, sink: any MessageSinkReceiving) throws(TransportError)
    -> any WebSocketHandle
  {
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
    (self.session, self.task) = (session, task)
  }
  private func send(_ message: URLSessionWebSocketTask.Message) async throws(TransportError) {
    do { try await task.send(message) } catch { throw TransportErrorMapping.map(error) }
  }
  func sendText(text: String) async throws(TransportError) { try await send(.string(text)) }
  func sendBinary(bytes: Data) async throws(TransportError) { try await send(.data(bytes)) }
  func close(code: UInt16, reason: String) {
    let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: Int(code)) ?? .invalid
    task.cancel(with: closeCode, reason: reason.isEmpty ? nil : Data(reason.utf8))
  }
}
final class SocketDelegate: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate, Sendable
{
  struct State {
    var opened = false
    var ended = false
  }
  let sink: any MessageSinkReceiving
  let queue: OperationQueue
  private let state = Mutex(State())
  init(sink: any MessageSinkReceiving) {
    (self.sink, queue) = (sink, makeSerialOperationQueue(name: "ai.omnigent.websocket"))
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
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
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
