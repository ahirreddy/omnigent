public import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform
import Synchronization

/// `EventStreamTransport` host implementation that streams a response body with `URLSession`.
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
  public func openStream(request: HttpRequest, sink: ByteSink) throws(TransportError)
    -> any StreamHandle
  { try startStream(request: request, sink: sink) }

  func startStream(
    request: HttpRequest, sink: any ByteSinkReceiving
  ) throws(TransportError) -> any StreamHandle {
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
    self.sink = sink
    queue = makeSerialOperationQueue(name: "ai.omnigent.event-stream")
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
      // A refusal that keeps sending has said enough once the log's excerpt is full.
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
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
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
