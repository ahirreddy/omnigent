public import Foundation
import Observation
public import OmnigentCoreFFI
import Synchronization

private final class Rendezvous<Value: Sendable>: Sendable {
  private let state = Mutex<([Value], [CheckedContinuation<Value, Never>])>(([], []))
  func push(_ value: Value) {
    let waiter: CheckedContinuation<Value, Never>? = state.withLock {
      if $0.1.isEmpty {
        $0.0.append(value)
        return nil
      }
      return $0.1.removeFirst()
    }
    waiter?.resume(returning: value)
  }
  func next() async -> Value {
    await withCheckedContinuation { cont in
      let ready: Value? = state.withLock {
        if $0.0.isEmpty {
          $0.1.append(cont)
          return nil
        }
        return $0.0.removeFirst()
      }
      if let ready { cont.resume(returning: ready) }
    }
  }
}
/// A stream opened on a ``FakeEventStreamTransport``.
public struct OpenedEventStream: Sendable {
  /// The request the core asked to open.
  public let request: HttpRequest
  /// The sink the test drives.
  public let sink: ByteSink
  /// The handle the core cancels.
  public let handle: FakeStreamHandle
}
/// `EventStreamTransport` that records opens and hands each sink to the test.
public final class FakeEventStreamTransport: EventStreamTransport, Sendable {
  private let opens = Rendezvous<OpenedEventStream>()
  private let recorded = Mutex<[OpenedEventStream]>([])
  /// Creates a fake transport.
  public init() {}
  /// Every stream opened so far, in order.
  public var openedStreams: [OpenedEventStream] { recorded.withLock { $0 } }
  /// Waits for the next stream the core opens, and returns its request and sink.
  public func waitForOpen() async -> (HttpRequest, ByteSink) {
    let opened = await opens.next()
    return (opened.request, opened.sink)
  }
  /// Waits for the next stream the core opens, with its handle.
  public func waitForOpenedStream() async -> OpenedEventStream { await opens.next() }
  /// Records the stream and hands its sink to the test.
  public func openStream(request: HttpRequest, sink: ByteSink) throws(TransportError)
    -> any StreamHandle
  {
    let handle = FakeStreamHandle()
    let opened = OpenedEventStream(request: request, sink: sink, handle: handle)
    _ = (recorded.withLock { $0.append(opened) }, opens.push(opened))
    return handle
  }
}
/// Records cancellation of one fake stream.
public final class FakeStreamHandle: StreamHandle, Sendable {
  private let cancels = Mutex(0)
  /// Creates a handle that has not been cancelled.
  public init() {}
  /// How many times the core cancelled this stream.
  public var cancelCount: Int { cancels.withLock { $0 } }
  /// Counts one cancellation.
  public func cancel() { cancels.withLock { $0 += 1 } }
}
/// Scriptable `HttpTransport` that records every request and answers from a handler.
public final class FakeHttpTransport: HttpTransport, Sendable {
  /// Produces the response for one request.
  public typealias Handler = @Sendable (HttpRequest) async throws(TransportError) -> HttpResponse
  private let handler: Handler
  private let recorded = Mutex<[HttpRequest]>([])
  /// Creates a transport that answers every request with `handler`.
  public init(handler: @escaping Handler) { self.handler = handler }
  /// Serves fixed responses keyed by URL path; any other path is answered with 404.
  public convenience init(routes: [String: HttpResponse]) {
    self.init { request throws(TransportError) in
      guard let path = URLComponents(string: request.url)?.path else {
        throw .Other(message: "FakeHttpTransport could not parse URL \(request.url)")
      }
      return routes[path] ?? HttpResponse(status: 404, headers: [], body: Data("not found".utf8))
    }
  }
  /// Fails every request with `error`.
  public convenience init(failingWith error: TransportError) {
    self.init { _ throws(TransportError) in throw error }
  }
  /// Every request received so far, in order.
  public var requests: [HttpRequest] { recorded.withLock { $0 } }
  /// Records `request` and answers it with the handler.
  public func send(request: HttpRequest) async throws(TransportError) -> HttpResponse {
    recorded.withLock { $0.append(request) }
    return try await handler(request)
  }
}
extension HttpResponse {
  /// A JSON response with `Content-Type: application/json`.
  public static func json(_ body: String, status: UInt16 = 200) -> HttpResponse {
    HttpResponse(
      status: status, headers: [HttpHeader(name: "Content-Type", value: "application/json")],
      body: Data(body.utf8))
  }
}
/// `/.well-known/omnigent.json` bodies in the shape served by `omnigent/server/app.py`.
public enum ManifestFixtures {
  /// A local server with sign-in disabled.
  public static let localNoAuth =
    #"{"manifest_version":1,"server_version":"0.42.0","min_desktop_version":null,"ui":{"server_picker":"sidebar"},"auth":{"mode":"none","session_cookie":null,"native_redirect_uris":null},"server_name":"Local Omnigent"}"#
  /// An OIDC server without a display name.
  public static let oidc =
    #"{"manifest_version":1,"server_version":"0.42.0","min_desktop_version":null,"ui":{"server_picker":"sidebar"},"auth":{"mode":"oidc","session_cookie":"__Host-ap_session","native_redirect_uris":["ai.omnigent.android:/oauth/callback","ai.omnigent.ios:/oauth/callback"]},"server_name":null}"#
}
/// A socket opened on a ``FakeWebSocketTransport``.
public struct OpenedWebSocket: Sendable {
  /// The upgrade request the core asked to open.
  public let request: HttpRequest
  /// The sink the test drives.
  public let sink: MessageSink
  /// The handle the core sends and closes through.
  public let handle: FakeWebSocketHandle
}
/// `WebSocketTransport` that records connects and hands each sink to the test.
public final class FakeWebSocketTransport: WebSocketTransport, Sendable {
  private let connects = Rendezvous<OpenedWebSocket>()
  private let recorded = Mutex<[OpenedWebSocket]>([])
  private let connectFailure = Mutex<TransportError?>(nil)
  /// Creates a fake with no failures configured.
  public init() {}
  /// Every socket opened so far, in order.
  public var openedSockets: [OpenedWebSocket] { recorded.withLock { $0 } }
  /// Makes every later `connect` fail with `error`.
  public func failConnects(with error: TransportError?) { connectFailure.withLock { $0 = error } }
  /// Waits for the next socket the core opens, with its handle.
  public func waitForOpenedSocket() async -> OpenedWebSocket { await connects.next() }
  /// Records the socket and hands its sink to the test.
  public func openSocket(request: HttpRequest, sink: MessageSink) throws(TransportError)
    -> any WebSocketHandle
  {
    if let failure = connectFailure.withLock({ $0 }) { throw failure }
    let handle = FakeWebSocketHandle()
    let opened = OpenedWebSocket(request: request, sink: sink, handle: handle)
    _ = (recorded.withLock { $0.append(opened) }, connects.push(opened))
    return handle
  }
}
/// Records what the core sent and closed on one fake socket.
public final class FakeWebSocketHandle: WebSocketHandle, Sendable {
  /// One recorded close call.
  public struct Close: Sendable, Equatable {
    /// The close code.
    public let code: UInt16
    /// The close reason.
    public let reason: String
  }
  private struct State {
    var texts: [String] = []
    var binaries: [Data] = []
    var closes: [Close] = []
  }
  private let state = Mutex(State())
  /// Creates a handle with nothing sent.
  public init() {}
  /// The text frames the core sent, in order.
  public var sentTexts: [String] { state.withLock { $0.texts } }
  /// The binary frames the core sent, in order.
  public var sentBinaries: [Data] { state.withLock { $0.binaries } }
  /// The close calls the core made, in order.
  public var closes: [Close] { state.withLock { $0.closes } }
  /// Records the text frame.
  public func sendText(text: String) throws(TransportError) {
    state.withLock { $0.texts.append(text) }
  }
  /// Records the binary frame.
  public func sendBinary(bytes: Data) throws(TransportError) {
    state.withLock { $0.binaries.append(bytes) }
  }
  /// Records the close call.
  public func close(code: UInt16, reason: String) {
    state.withLock { $0.closes.append(Close(code: code, reason: reason)) }
  }
}
/// Holds requests to one route until the test releases them.
public final class RouteGate: Sendable {
  private struct State {
    var arrivals = 0
    var isOpen = false
    var waiters: [CheckedContinuation<Void, Never>] = []
  }
  private let state = Mutex(State())
  /// Creates a closed gate.
  public init() {}
  /// Requests that reached the gate so far.
  public var arrivals: Int { state.withLock { $0.arrivals } }
  /// Waits here until the gate is released; returns at once after that.
  public func pass() async {
    await withCheckedContinuation { cont in
      let open = state.withLock {
        $0.arrivals += 1
        if $0.isOpen { return true }
        $0.waiters.append(cont)
        return false
      }
      if open { cont.resume() }
    }
  }
  /// Lets through every request waiting at the gate, and every later one.
  public func release() {
    let waiters = state.withLock {
      $0.isOpen = true
      defer { $0.waiters = [] }
      return $0.waiters
    }
    for waiter in waiters { waiter.resume() }
  }
}
/// Whether `change` notifies an observation tracker that executed `read`.
public func observationNotifies(_ read: () -> Void, when change: () -> Void) -> Bool {
  let notified = Mutex(false)
  withObservationTracking(read) { notified.withLock { $0 = true } }
  change()
  return notified.withLock { $0 }
}
