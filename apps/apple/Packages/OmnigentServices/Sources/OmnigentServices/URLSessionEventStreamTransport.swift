public import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform
import Synchronization

/// `EventStreamTransport` host implementation that streams a response body with `URLSession`.
///
/// Every stream gets its own ephemeral session and delegate. The session is invalidated when
/// the stream ends or is cancelled, so none outlives its request. The delegate runs on a serial
/// queue, so sink callbacks arrive in order. Redirects are refused and every status is delivered
/// as a response. There is no request timeout: the core's stall watchdog owns liveness.
public final class URLSessionEventStreamTransport: EventStreamTransport, Sendable {
  private let routes: PhoneRelayRoutes?
  private let workspace: PhoneRelayRoutes.Workspace?

  /// Creates a transport.
  public init(routes: PhoneRelayRoutes? = nil) {
    self.routes = routes
    workspace = nil
  }

  /// Creates an event stream transport bound to this installation of the Mac workspace.
  public init(pairedWorkspace link: PhoneRelayLink, routes: PhoneRelayRoutes = .shared) {
    self.routes = routes
    workspace = PhoneRelayRoutes.Workspace(link, routes: routes)
  }

  /// Starts a streaming request.
  /// - Parameters:
  ///   - request: The request built by the core.
  ///   - sink: Receives the response, chunks and the final outcome.
  /// - Returns: A handle that cancels the stream.
  /// - Throws: `TransportError` when the request cannot be started.
  public func openStream(request: HttpRequest, sink: ByteSink) throws(TransportError)
    -> any StreamHandle
  {
    try startStream(request: request, sink: sink)
  }

  /// An ephemeral configuration with cookies and caching disabled and no request timeout.
  /// - Returns: A new configuration.
  static func makeStreamConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = unlimitedInterval
    configuration.timeoutIntervalForResource = unlimitedInterval
    configuration.waitsForConnectivity = false
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    return configuration
  }

  /// Starts the stream, delivering events to any receiver. Shared by the public `open`.
  func startStream(
    request: HttpRequest, sink: any ByteSinkReceiving
  ) throws(TransportError) -> any StreamHandle {
    if let workspace {
      return PhoneWorkspaceStream(exchange: try workspace.open(request, kind: .events), sink: sink)
    }
    let urlRequest = try URLSessionHttpTransport.makeURLRequest(request)
    let delegate = EventStreamDelegate(sink: sink)
    return try PhoneRelayRoutes.withSession(
      routes: routes, url: urlRequest.url, configuration: Self.makeStreamConfiguration(),
      delegate: (delegate, delegate.queue)
    ) { session in
      let task = session.dataTask(with: urlRequest)
      task.resume()
      return StreamHandleImpl(session: session, task: task, control: delegate)
    }
  }
}

/// The interval used for "no timeout": one year, which URLSession treats as effectively
/// unbounded for these long-lived requests.
private let unlimitedInterval: TimeInterval = 60 * 60 * 24 * 365

/// Cancels one stream.
private final class StreamHandleImpl: StreamHandle, Sendable {
  private let session: URLSession
  private let task: URLSessionDataTask
  private let control: EventStreamDelegate

  init(session: URLSession, task: URLSessionDataTask, control: EventStreamDelegate) {
    self.session = session
    self.task = task
    self.control = control
  }

  func cancel() {
    control.cancel()
    task.cancel()
    session.invalidateAndCancel()
  }
}

/// Routes one stream's delegate callbacks to its sink, in order, on the serial `queue`. A refusal
/// (4xx or 5xx) is held until its body's start has arrived, so the log can say why the server
/// refused: the core drops a refused stream as soon as it sees the status.
final class EventStreamDelegate: NSObject, URLSessionDataDelegate, Sendable {
  struct State {
    var finished = false
    var cancelled = false
    var refusal: Refusal?
  }

  /// A refused response not yet handed to the sink, and the start of its body.
  struct Refusal {
    let request: URLRequest?
    let response: HTTPURLResponse
    var body = Data()
  }

  let sink: any ByteSinkReceiving
  let queue: OperationQueue
  private let state = Mutex(State())

  init(sink: any ByteSinkReceiving) {
    self.sink = sink
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    queue.name = "ai.omnigent.event-stream"
    self.queue = queue
  }

  func cancel() {
    state.withLock { $0.cancelled = true }
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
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
    guard http.statusCode >= 400 else {
      deliver(http)
      return
    }
    state.withLock {
      $0.refusal = Refusal(request: dataTask.originalRequest, response: http)
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard isLive() else { return }
    let held = state.withLock { state -> Bool in
      guard state.refusal != nil else { return false }
      state.refusal?.body.append(data)
      return true
    }
    guard held else {
      sink.chunk(bytes: data)
      return
    }
    // A refusal that keeps sending has said enough once the log's excerpt is full.
    let isEnough = state.withLock {
      ($0.refusal?.body.count ?? 0) >= RefusedRequestLine.bodyLimit * 4
    }
    if isEnough { deliverRefusal() }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: (any Error)?
  ) {
    if isLive() { deliverRefusal() }
    finish(with: error.map(TransportErrorMapping.connectionFailure(from:)), session: session)
  }

  private func deliver(_ response: HTTPURLResponse) {
    sink.response(
      status: UInt16(truncatingIfNeeded: response.statusCode),
      headers: URLSessionHttpTransport.headers(from: response))
  }

  /// Logs a held refusal with what its body said, then hands the sink the response and the
  /// bytes held so far, in the order they arrived.
  private func deliverRefusal() {
    guard let refusal = state.withLock({ $0.refusal.take() }) else { return }
    logRefusedRequest(
      refusal.request, status: refusal.response.statusCode, body: refusal.body)
    deliver(refusal.response)
    if !refusal.body.isEmpty { sink.chunk(bytes: refusal.body) }
  }

  /// Refuses every redirect, so the 3xx is delivered as the response.
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  /// Whether callbacks may still reach the sink: not cancelled and not finished.
  private func isLive() -> Bool {
    state.withLock { !$0.cancelled && !$0.finished }
  }

  /// Delivers the end of the stream exactly once, unless the stream was cancelled. Invalidates
  /// the session, which releases this delegate.
  private func finish(with failure: ConnectionFailure?, session: URLSession) {
    let deliver = state.withLock { state -> Bool in
      guard !state.finished else { return false }
      state.finished = true
      return !state.cancelled
    }
    session.finishTasksAndInvalidate()
    guard deliver else { return }
    sink.finish(failure: failure)
  }
}
