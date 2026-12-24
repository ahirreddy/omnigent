public import Foundation
import Network
public import OmnigentCoreFFI
public import OmnigentPlatform
import Synchronization

/// The phone's selected Mac routes. A previously paired origin requires a fresh scan after launch.
public final class PhoneRelayRoutes: Sendable {
  /// The route selector shared by the phone’s account connections.
  public static let shared = PhoneRelayRoutes(defaults: .standard)

  private static let defaultsKey = "omnigent.phoneRelay.requiredOrigins"
  private static let reconnectMessage = "Scan the Mac sharing code to reconnect."
  private let defaults: UncheckedBox<UserDefaults>
  private let state: Mutex<State>
  private let workspaceHost: NWEndpoint.Host?

  private struct Installation {
    let id = UUID()
    let link: PhoneRelayLink
    let route = PairedWorkspaceRoute()
  }

  private struct State {
    var required: Set<String>
    var links: [String: Installation] = [:]
    var traffic: [Target: Traffic] = [:]

    mutating func revoke(_ origin: String) {
      for target in traffic.keys where target.matches(origin) {
        traffic.removeValue(forKey: target)?.cancel()
      }
    }
  }

  private struct Traffic {
    var http: [Bool: PooledSession] = [:]
    var requests: [UUID: @Sendable () -> Void] = [:]
    var streams: [WeakSession] = []

    func cancel() {
      for cancel in requests.values { cancel() }
      for stream in streams { stream.session?.invalidateAndCancel() }
    }
  }

  private struct WeakSession {
    weak var session: URLSession?
  }

  private final class PooledSession: Sendable {
    let session: URLSession
    init(_ session: URLSession) { self.session = session }
    deinit { session.invalidateAndCancel() }
  }

  init(defaults: UserDefaults, workspaceHost: NWEndpoint.Host? = nil) {
    self.workspaceHost = workspaceHost
    self.defaults = UncheckedBox(defaults)
    state = Mutex(State(required: Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])))
  }

  /// Select a route before the core starts discovery or sign-in.
  public func install(_ link: PhoneRelayLink) throws {
    guard PhoneRelayLink.supportsUpstream(link.serverURL),
      let origin = PhoneRelayLink.origin(for: link.serverURL)
    else { throw PhoneRelayLink.LinkError.unsupportedServer }
    state.withLock { state in
      if state.required.insert(origin).inserted { persist(state.required) }
      state.revoke(origin)
      state.links[origin] = Installation(link: link)
    }
  }

  /// Drop live connections and keep this origin blocked until another scan.
  public func disconnect(serverURL: URL) { dropRoute(for: serverURL, forget: false) }

  /// Explicitly allow ordinary connections to a previously paired origin.
  public func forget(serverURL: URL) { dropRoute(for: serverURL, forget: true) }

  private func dropRoute(for serverURL: URL, forget: Bool) {
    guard let origin = PhoneRelayLink.origin(for: serverURL) else { return }
    state.withLock { state in
      guard forget ? (state.required.remove(origin) != nil) : state.required.contains(origin)
      else { return }
      state.links.removeValue(forKey: origin)
      state.revoke(origin)
      if forget { persist(state.required) }
    }
  }

  /// All paired origins, including ones awaiting a scan.
  public var pairedServerURLs: [URL] {
    state.withLock { $0.required.sorted().compactMap { URL(string: $0) } }
  }

  /// Whether the phone requires a Mac route for the server.
  public func isPaired(serverURL: URL) -> Bool {
    withOrigin(serverURL, default: false) { $0.required.contains($1) }
  }

  /// Whether the phone must scan a fresh code before sending requests.
  public func requiresPairing(serverURL: URL) -> Bool {
    withOrigin(serverURL, default: false) { $0.required.contains($1) && $0.links[$1] == nil }
  }

  private func withOrigin<T>(_ url: URL, default fallback: T, _ body: (State, String) -> T) -> T {
    guard let origin = PhoneRelayLink.origin(for: url) else { return fallback }
    return state.withLock { body($0, origin) }
  }

  /// Admits a paired workspace read or action under the same lock used by Disconnect and Forget.
  public func workspaceRequest(_ request: PairedWorkspaceRequest, through link: PhoneRelayLink)
    async throws -> PairedWorkspaceReply
  {
    guard let target = try Target(link.serverURL), link.sharesAccount else {
      throw TransportError.Other(message: "Invalid Mac workspace.")
    }
    return try await admit(for: target) { state in
      guard let installation = state.links[target.origin], installation.link == link else {
        throw TransportError.Offline(message: Self.reconnectMessage)
      }
      return Task {
        try await PairedWorkspaceChannel.exchange(
          request, link: link, host: workspaceHost ?? .init(link.host), route: installation.route)
      }
    }
  }

  private func persist(_ origins: Set<String>) {
    defaults.value.set(origins.sorted(), forKey: Self.defaultsKey)
  }

  func isRequestActive(_ id: UUID, for target: Target) -> Bool {
    state.withLock { $0.traffic[target]?.requests[id] != nil }
  }

  func removeRequest(_ id: UUID, for target: Target) {
    state.withLock { $0.traffic[target]?.requests[id] = nil }
  }

  struct Target: Hashable {
    let origin: String
    private let isPlaintext: Bool
    private let defaultSecureOrigin: String?
    private let hasRootDot: Bool

    init?(_ url: URL?) throws(TransportError) {
      guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        throw .Other(message: "Missing request URL.")
      }
      hasRootDot = parts.host?.hasSuffix(".") == true
      if hasRootDot, let host = parts.host { parts.host = String(host.dropLast()) }
      var defaultOrigin: String?
      switch parts.scheme?.lowercased() {
      case "https", "wss": isPlaintext = false
      case "http", "ws":
        isPlaintext = true
        parts.scheme = "https"
        if (parts.port ?? 80) == 80 {
          parts.port = nil
          defaultOrigin = parts.url.flatMap(PhoneRelayLink.origin(for:))
          parts.port = 80
        }
      default: return nil
      }
      guard let normalized = parts.url, let origin = PhoneRelayLink.origin(for: normalized) else {
        throw .Other(message: "Invalid server origin.")
      }
      self.origin = origin
      defaultSecureOrigin = defaultOrigin
    }

    func matches(_ selected: String) -> Bool {
      origin == selected || defaultSecureOrigin == selected
    }

    func validate(in required: Set<String>) throws(TransportError) {
      guard required.contains(origin) || defaultSecureOrigin.map(required.contains) == true else {
        return
      }
      if hasRootDot { throw .Tls(message: "Use the server name from the Mac sharing code.") }
      if isPlaintext { throw .Tls(message: "This paired server requires a secure connection.") }
    }
  }

  private static func configure(
    _ configuration: URLSessionConfiguration, origin: String, state: State
  ) throws(TransportError) {
    guard state.required.contains(origin) else { return }
    guard let link = state.links[origin]?.link, let port = NWEndpoint.Port(rawValue: link.port)
    else { throw .Offline(message: "Scan the Mac sharing code to reconnect to this server.") }
    guard !link.sharesAccount else {
      throw .Offline(message: "Open the paired Mac workspace to use its signed-in session.")
    }
    var proxy = ProxyConfiguration(
      httpCONNECTProxy: .hostPort(host: .init(link.host), port: port), tlsOptions: link.tlsOptions()
    )
    if let host = link.serverURL.host() { proxy.matchDomains = [host.lowercased()] }
    proxy.allowFailover = false
    configuration.proxyConfigurations = [proxy]
  }

  func perform(
    to target: Target, held: Bool,
    operation: @escaping @Sendable (URLSession) async throws -> (Data, URLResponse)
  ) async throws -> (Data, URLResponse) {
    try await admit(for: target) { state in
      try target.validate(in: state.required)
      let pool: PooledSession
      if let cached = state.traffic[target]?.http[held] {
        pool = cached
      } else {
        let timeout = held ? URLSessionHttpTransport.heldRequestTimeout : 30
        let configuration = URLSessionHttpTransport.makeConfiguration(timeout: timeout)
        try Self.configure(configuration, origin: target.origin, state: state)
        pool = PooledSession(URLSession(configuration: configuration))
        state.traffic[target, default: Traffic()].http[held] = pool
      }
      return Task {
        defer { withExtendedLifetime(pool) {} }
        try Task.checkCancellation()
        return try await operation(pool.session)
      }
    }
  }

  private func admit<Value: Sendable>(
    for target: Target, makeTask: (inout State) throws -> Task<Value, any Error>
  ) async throws -> Value {
    let id = UUID()
    let task = try state.withLock { state -> Task<Value, any Error> in
      let task = try makeTask(&state)
      state.traffic[target, default: Traffic()].requests[id] = { task.cancel() }
      return task
    }
    defer { removeRequest(id, for: target) }
    let value = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    // Rescanning even the same code retires requests admitted under its previous installation.
    guard isRequestActive(id, for: target) else { throw CancellationError() }
    try Task.checkCancellation()
    return value
  }

  static func openStreamingSession<Handle>(
    routes: PhoneRelayRoutes?, request: HttpRequest,
    delegate: any URLSessionDelegate, queue: OperationQueue,
    start: (URLSession, URLRequest) -> Handle
  ) throws(TransportError) -> Handle {
    let urlRequest = try URLSessionHttpTransport.makeURLRequest(request)
    let configuration = makeStatelessSessionConfiguration(
      requestTimeout: unlimitedSessionTimeout, resourceTimeout: unlimitedSessionTimeout)
    let makeSession = {
      URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
    }
    guard let routes, let target = try Target(urlRequest.url) else {
      return start(makeSession(), urlRequest)
    }
    return try routes.state.withLock { (state: inout State) throws(TransportError) in
      try target.validate(in: state.required)
      try configure(configuration, origin: target.origin, state: state)
      let session = makeSession()
      state.traffic[target, default: Traffic()].streams.removeAll { $0.session == nil }
      state.traffic[target, default: Traffic()].streams.append(WeakSession(session: session))
      return start(session, urlRequest)
    }
  }

  struct Workspace: Sendable {
    let link: PhoneRelayLink
    let routes: PhoneRelayRoutes
    let installation: UUID?

    init(_ link: PhoneRelayLink, routes: PhoneRelayRoutes) {
      self.link = link
      self.routes = routes
      installation = routes.withOrigin(link.serverURL, default: nil) { state, origin in
        let current = state.links[origin]
        return current?.link == link ? current?.id : nil
      }
    }

    func open(_ request: HttpRequest, kind: PairedTransportRequest.Kind) throws(TransportError)
      -> PhoneWorkspaceExchange
    {
      let scoped: PairedTransportRequest
      do {
        scoped = try PairedTransportRequest(
          request: request, kind: kind, serverURL: link.serverURL)
      } catch { throw TransportErrorMapping.map(error) }
      return try open(.transport(scoped), body: request.body)
    }

    func open(_ request: PairedWorkspaceRequest, body: Data? = nil) throws(TransportError)
      -> PhoneWorkspaceExchange
    {
      do {
        guard link.sharesAccount, let installation, let target = try Target(link.serverURL) else {
          throw TransportError.Offline(message: PhoneRelayRoutes.reconnectMessage)
        }
        let id = UUID()
        return try routes.state.withLock { state in
          guard let active = state.links[target.origin], active.id == installation else {
            throw TransportError.Offline(message: PhoneRelayRoutes.reconnectMessage)
          }
          let channel = try PairedWorkspaceConnection(
            link: link, host: routes.workspaceHost, route: active.route)
          state.traffic[target, default: Traffic()].requests[id] = { channel.cancel() }
          return PhoneWorkspaceExchange(
            request: request, body: body, channel: channel,
            routes: routes, target: target, id: id)
        }
      } catch { throw TransportErrorMapping.map(error) }
    }
  }
}

// MARK: - PhoneWorkspaceExchange

final class PhoneWorkspaceExchange: Sendable {
  private typealias Channel = PairedWorkspaceChannel
  private let request: PairedWorkspaceRequest
  private let body: Data?
  private let channel: PairedWorkspaceConnection
  private let routes: PhoneRelayRoutes
  private let target: PhoneRelayRoutes.Target
  private let id: UUID

  init(
    request: PairedWorkspaceRequest, body: Data?, channel: PairedWorkspaceConnection,
    routes: PhoneRelayRoutes, target: PhoneRelayRoutes.Target, id: UUID
  ) {
    self.request = request
    self.body = body
    self.channel = channel
    self.routes = routes
    self.target = target
    self.id = id
  }

  private var isActive: Bool { routes.isRequestActive(id, for: target) }

  func cancel() {
    routes.removeRequest(id, for: target)
    channel.cancel()
  }

  func checkActive() throws {
    try Task.checkCancellation()
    guard isActive else { throw CancellationError() }
  }

  func start(progress: (@Sendable (Double) -> Void)? = nil) async throws {
    try checkActive()
    let connection = try await channel.open()
    try checkActive()
    try await Channel.write(request, to: connection, limit: Channel.transportLimit)
    guard let body, !body.isEmpty else { return }
    var offset = body.startIndex
    while offset < body.endIndex {
      let next = min(offset + Channel.chunkLimit, body.endIndex)
      try await write(.bytes(body.subdata(in: offset..<next)))
      offset = next
      progress?(Double(offset - body.startIndex) / Double(body.count))
    }
    try await write(.finished)
  }

  func write(_ frame: PairedTransportFrame) async throws {
    try checkActive()
    try await Channel.write(frame, to: channel.connection, limit: Channel.transportLimit)
  }

  func read(limit: Int = PairedWorkspaceChannel.transportLimit) async throws -> PairedTransportFrame
  {
    try checkActive()
    let frame: PairedTransportFrame
    do {
      frame = try await Channel.read(
        PairedTransportFrame.self, from: channel.connection, limit: limit)
    } catch {
      try checkActive()
      throw error
    }
    try checkActive()
    if case .failure(let message) = frame { throw TransportError.Other(message: message) }
    return frame
  }

  static var unexpectedFrame: TransportError {
    .Other(message: "The Mac sent an unexpected workspace transport frame.")
  }

  private func response() async throws -> (UInt16, [HttpHeader]) {
    guard case .response(let status, let headers) = try await read(limit: Channel.requestLimit),
      (100...599).contains(status)
    else { throw Self.unexpectedFrame }
    return (status, headers.map(\.httpHeader))
  }

  private func readBody(_ receive: (Data) throws -> Void) async throws {
    while true {
      switch try await read(limit: Channel.requestLimit) {
      case .bytes(let bytes) where (1...Channel.chunkLimit).contains(bytes.count):
        try receive(bytes)
      case .finished: return
      default: throw Self.unexpectedFrame
      }
    }
  }

  func http(held: Bool, progress: (@Sendable (Double) -> Void)?) async throws(TransportError)
    -> HttpResponse
  {
    let interval = Duration.seconds(held ? URLSessionHttpTransport.heldRequestTimeout : 30)
    let deadline = Mutex<ContinuousClock.Instant?>(.now + interval)
    let activity: @Sendable () -> Void = {
      deadline.withLock { if $0 != nil { $0 = .now + interval } }
    }
    let timeout = Task { await enforce(deadline) }
    defer {
      timeout.cancel()
      cancel()
    }
    do {
      return try await withTaskCancellationHandler {
        try await start {
          activity()
          progress?($0)
        }
        let (status, headers) = try await response()
        activity()
        var body = Data()
        try await readBody { bytes in
          activity()
          guard bytes.count <= Channel.httpBodyLimit - body.count else {
            throw Channel.ChannelError.size
          }
          body.append(bytes)
        }
        try checkActive()
        return HttpResponse(status: status, headers: headers, body: body)
      } onCancel: {
        self.cancel()
      }
    } catch {
      if deadline.withLock({ $0 == nil }) {
        throw .Timeout(message: "The Mac workspace request timed out.")
      }
      if Task.isCancelled || !isActive { throw .Cancelled }
      throw TransportErrorMapping.map(error)
    }
  }

  private func enforce(_ deadline: borrowing Mutex<ContinuousClock.Instant?>) async {
    while let next = deadline.withLock({ $0 }) {
      guard (try? await Task.sleep(until: next, clock: .continuous)) != nil else { return }
      let expired = deadline.withLock { deadline -> Bool in
        guard let due = deadline, due <= .now else { return false }
        deadline = nil
        return true
      }
      if expired {
        channel.cancel()
        return
      }
    }
  }

  func stream(to sink: any ByteSinkReceiving) async throws {
    try await start()
    let (status, headers) = try await response()
    sink.response(status: status, headers: headers)
    try await readBody { sink.chunk(bytes: $0) }
  }
}

final class PhoneWorkspaceStream: StreamHandle, Sendable {
  private let reader: Task<Void, Never>
  private let exchange: PhoneWorkspaceExchange

  init(exchange: PhoneWorkspaceExchange, sink: any ByteSinkReceiving) {
    self.exchange = exchange
    reader = Task {
      defer { exchange.cancel() }
      let failure: ConnectionFailure?
      do {
        try await exchange.stream(to: sink)
        failure = nil
      } catch { failure = TransportErrorMapping.connectionFailure(from: error) }
      if !Task.isCancelled { sink.finish(failure: failure) }
    }
  }

  func cancel() {
    reader.cancel()
    exchange.cancel()
  }

  deinit { cancel() }
}

// MARK: - PhoneWorkspaceSocket & PairedSandboxChrome

/// Uses this pairing's authenticated Mac for both the session check and sandbox access.
public final class PairedSandboxChrome: SandboxChromeTransport {
  private let workspace: PhoneRelayRoutes.Workspace

  /// Opens exchanges only through this pairing.
  public init(link: PhoneRelayLink, routes: PhoneRelayRoutes = .shared) {
    workspace = PhoneRelayRoutes.Workspace(link, routes: routes)
  }

  /// The Mac resolves the account and host for this session.
  public func openSandboxChrome(sessionId: String, accountId: String, sink: MessageSink)
    throws(TransportError) -> any WebSocketHandle
  { try start(sessionID: sessionId, sink: sink) }

  func start(sessionID: String, sink: any MessageSinkReceiving) throws(TransportError)
    -> any WebSocketHandle
  {
    PhoneWorkspaceSocket(
      exchange: try workspace.open(.sandboxChrome(sessionID: sessionID)), sink: sink)
  }
}

final class PhoneWorkspaceSocket: WebSocketHandle, Sendable {
  private let output: WorkspaceSocketOutput

  init(exchange: PhoneWorkspaceExchange, sink: any MessageSinkReceiving) {
    let output = WorkspaceSocketOutput(exchange: exchange)
    self.output = output
    Task {
      let end: SocketEnd
      do {
        try await exchange.start()
        end = try await Self.receive(exchange, sink: sink, output: output)
      } catch { end = .failed(failure: TransportErrorMapping.connectionFailure(from: error)) }
      sink.ended(end: output.finish(end))
      exchange.cancel()
    }
  }

  private static func receive(
    _ exchange: PhoneWorkspaceExchange, sink: any MessageSinkReceiving,
    output: WorkspaceSocketOutput
  ) async throws -> SocketEnd {
    switch try await exchange.read() {
    case .closed(let code, let reason): return .closed(code: code, reason: reason)
    case .rejected(let status): return .handshakeRejected(status: status)
    case .opened:
      try output.open()
      sink.opened()
    default: throw PhoneWorkspaceExchange.unexpectedFrame
    }
    let maxSize = URLSessionWebSocketTransport.maximumMessageSize
    while true {
      switch try await exchange.read() {
      case .text(let text) where text.value.utf8.count <= maxSize:
        sink.message(message: .text(text: text.value))
      case .binary(let bytes) where bytes.count <= maxSize:
        sink.message(message: .binary(bytes: bytes))
      case .closed(let code, let reason): return .closed(code: code, reason: reason)
      default: throw PhoneWorkspaceExchange.unexpectedFrame
      }
    }
  }

  func sendText(text: String) async throws(TransportError) {
    try await output.send(.text(text), size: text.utf8.count)
  }

  func sendBinary(bytes: Data) async throws(TransportError) {
    try await output.send(.binary(bytes), size: bytes.count)
  }

  func close(code: UInt16, reason: String) { output.close(code: code, reason: reason) }

  deinit { output.close(code: 1001, reason: "") }
}

private final class WorkspaceSocketOutput: Sendable {
  private struct State {
    var open = false
    var closed: SocketEnd?
    var lastWrite: Task<Void, any Error>?
  }

  private let state = Mutex(State())
  private let exchange: PhoneWorkspaceExchange

  init(exchange: PhoneWorkspaceExchange) { self.exchange = exchange }

  func open() throws {
    try state.withLock {
      guard $0.closed == nil else { throw CancellationError() }
      $0.open = true
    }
  }

  func finish(_ end: SocketEnd) -> SocketEnd {
    state.withLock {
      let result = $0.closed ?? end
      $0.closed = result
      $0.lastWrite = nil
      return result
    }
  }

  func send(_ frame: PairedTransportFrame, size: Int) async throws(TransportError) {
    guard size <= URLSessionWebSocketTransport.maximumMessageSize else {
      throw .Other(message: "The workspace socket message is too large.")
    }
    do {
      let write = try state.withLock { state -> Task<Void, any Error> in
        guard state.open, state.closed == nil else {
          throw TransportError.Other(message: "The workspace socket is not open.")
        }
        let previous = state.lastWrite
        let write = Task { [exchange] in
          try await previous?.value
          try await exchange.write(frame)
        }
        state.lastWrite = write
        return write
      }
      try await withTaskCancellationHandler {
        try await write.value
      } onCancel: {
        self.exchange.cancel()
      }
    } catch { throw TransportErrorMapping.map(error) }
  }

  func close(code: UInt16, reason: String) {
    state.withLock { state in
      guard state.closed == nil else { return }
      state.closed = .closed(code: code, reason: reason)
      guard state.open else {
        exchange.cancel()
        return
      }
      let previous = state.lastWrite
      Task { [exchange] in
        let deadline = afterDelay(.seconds(2)) { exchange.cancel() }
        defer {
          deadline.cancel()
          exchange.cancel()
        }
        do {
          try await previous?.value
          try await exchange.write(.closed(code: code, reason: reason))
        } catch {
          // Closing the connection also tells the Mac to release its upstream socket.
          return
        }
      }
    }
  }
}
