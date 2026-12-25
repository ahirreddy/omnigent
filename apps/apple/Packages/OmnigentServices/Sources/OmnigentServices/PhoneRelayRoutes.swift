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
  private struct WeakSession { weak var session: URLSession? }
  private final class PooledSession: Sendable {
    let session: URLSession
    init(_ session: URLSession) { self.session = session }
    deinit { session.invalidateAndCancel() }
  }
  init(defaults: UserDefaults, workspaceHost: NWEndpoint.Host? = nil) {
    (self.workspaceHost, self.defaults) = (workspaceHost, UncheckedBox(defaults))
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
    state.withLock { $0.required.sorted().compactMap(URL.init(string:)) }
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
    PhoneRelayLink.origin(for: url).map { origin in state.withLock { body($0, origin) } }
      ?? fallback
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
        (isPlaintext, parts.scheme) = (true, "https")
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
      (self.origin, defaultSecureOrigin) = (origin, defaultOrigin)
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
    let value = try await withTaskCancellationHandler(
      operation: { try await task.value }, onCancel: { task.cancel() })
    // Rescanning even the same code retires requests admitted under its previous installation.
    guard isRequestActive(id, for: target) else { throw CancellationError() }
    try Task.checkCancellation()
    return value
  }
  static func openStreamingSession<Handle>(
    routes: PhoneRelayRoutes?, request: HttpRequest, delegate: any URLSessionDelegate,
    queue: OperationQueue, start: (URLSession, URLRequest) -> Handle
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
      (self.link, self.routes) = (link, routes)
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
        scoped = try PairedTransportRequest(request: request, kind: kind, serverURL: link.serverURL)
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
            request: request, body: body, channel: channel, routes: routes, target: target, id: id)
        }
      } catch { throw TransportErrorMapping.map(error) }
    }
  }
}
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
    (self.request, self.body, self.channel) = (request, body, channel)
    (self.routes, self.target, self.id) = (routes, target, id)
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
      return try await withTaskCancellationHandler(
        operation: {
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
        }, onCancel: { self.cancel() })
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
      ($0.closed, $0.lastWrite) = (result, nil)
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
      try await withTaskCancellationHandler(
        operation: { try await write.value }, onCancel: { self.exchange.cancel() })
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
        } catch { return }
      }
    }
  }
}
/// Operations on the Mac workspace that owns this pairing.
public enum PairedWorkspaceRequest: Codable, Sendable {
  case identity
  case transport(PairedTransportRequest)
  case sandboxChrome(sessionID: String)
  case sessions
  case
    conversation(id: String)
  case send(id: String, text: String)
}
/// A snapshot or action result returned by the signed-in Mac.
public enum PairedWorkspaceReply: Codable, Sendable, Equatable {
  case identity(PairedWorkspaceIdentity)
  case sessions([Session], loaded: Bool)
  case
    conversation([Message], loaded: Bool)
  case sent
  case unavailable(String)
  /// A session visible to the account that enabled sharing.
  public struct Session: Codable, Identifiable, Sendable, Equatable {
    /// Stable identity in the Mac workspace.
    public let id: String
    /// Current session title.
    public let title: String
    /// Whether the account can only read this session.
    public let readOnly: Bool
    /// Creates a session list entry.
    public init(id: String, title: String, readOnly: Bool) {
      (self.id, self.title, self.readOnly) = (id, title, readOnly)
    }
  }
  /// A text entry in a shared conversation.
  public struct Message: Codable, Identifiable, Sendable, Equatable {
    /// Stable identity in the Mac workspace.
    public let id: String
    /// Display name for the message author.
    public let author: String
    /// Visible message text.
    public let text: String
    /// Creates a transcript entry.
    public init(id: String, author: String, text: String) {
      (self.id, self.author, self.text) = (id, author, text)
    }
  }
}
enum PairedWorkspaceChannel {
  static let serviceType = "_omni-share._tcp"
  static let requestLimit = 128 * 1024
  static let chunkLimit = 64 * 1024
  static let transportLimit = 12 * 1024 * 1024
  static let httpBodyLimit = 64 * 1024 * 1024
  static let replyLimit = 8 * 1024 * 1024
  static let queue = DispatchQueue(label: "ai.omnigent.paired-workspace", qos: .userInitiated)
  static func nearbyEndpoint(id: UUID, interface: NWInterface? = nil) -> NWEndpoint {
    .service(name: id.uuidString, type: serviceType, domain: "local.", interface: interface)
  }
  static func exchange(
    _ request: PairedWorkspaceRequest, link: PhoneRelayLink, host: NWEndpoint.Host,
    route: PairedWorkspaceRoute = PairedWorkspaceRoute()
  ) async throws -> PairedWorkspaceReply {
    let channel = try PairedWorkspaceConnection(link: link, host: host, route: route)
    return try await withTaskCancellationHandler(
      operation: {
        defer { channel.cancel() }
        let connection = try await channel.open()
        let timeout: Duration = if case .identity = request { .seconds(8) } else { .seconds(30) }
        let deadline = afterDelay(timeout) { connection.forceCancel() }
        defer { deadline.cancel() }
        try Task.checkCancellation()
        try await write(request, to: connection, limit: requestLimit)
        return try await read(PairedWorkspaceReply.self, from: connection, limit: replyLimit)
      }, onCancel: { channel.cancel() })
  }
  @concurrent static func read<Value: Decodable & Sendable>(
    _ type: Value.Type, from connection: NWConnection, limit: Int
  ) async throws -> Value {
    let length = readBigEndianUInt(try await bytes(4, from: connection))
    guard (1...limit).contains(length) else { throw ChannelError.size }
    return try JSONDecoder().decode(type, from: await bytes(length, from: connection))
  }
  @concurrent static func write<Value: Encodable & Sendable>(
    _ value: Value, to connection: NWConnection, limit: Int
  ) async throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let data = try encoder.encode(value)
    guard data.count <= limit else { throw ChannelError.size }
    try await connection.sendAsync(bigEndianBytes(UInt32(data.count)) + data)
  }
  private static func bytes(_ count: Int, from connection: NWConnection) async throws -> Data {
    var result = Data()
    while result.count < count {
      result.append(
        try await connection.receiveChunk(
          maximumLength: min(64 * 1024, count - result.count), onEOF: ChannelError.closed))
    }
    return result
  }
  enum ChannelError: LocalizedError, Equatable {
    case closed, size, unreachable, pairing, localNetworkDenied, nearbyUnavailable, nearbyTimedOut,
      localTimeout
    var transportError: TransportError {
      switch self {
      case .unreachable, .localNetworkDenied, .nearbyUnavailable, .nearbyTimedOut, .localTimeout:
        .Offline(message: localizedDescription)
      case .pairing: .Tls(message: localizedDescription)
      case .closed, .size: .Other(message: localizedDescription)
      }
    }
    var errorDescription: String? {
      switch self {
      case .closed: "The Mac sharing connection closed."
      case .size: "The workspace response exceeds the sharing limit."
      case .unreachable:
        "Couldn’t reach your Mac. Keep it nearby with Wi-Fi and sharing on. Check Local Network access for Omnigent in Settings."
      case .localNetworkDenied:
        "Allow Omnigent in Settings → Privacy & Security → Local Network, then retry."
      case .nearbyUnavailable:
        "Couldn’t find this Mac nearby. Check Wi-Fi on both devices. If sharing restarted, scan the new code."
      case .nearbyTimedOut:
        "Found your Mac nearby, but couldn’t connect. Check that your network allows devices to communicate."
      case .localTimeout:
        "The connection to your Mac timed out. Use the same Wi-Fi network on both devices and check that it allows them to communicate. Then tap Retry."
      case .pairing:
        "Couldn’t verify the Mac. Disconnect and scan the current sharing code on your Mac."
      }
    }
  }
}
final class PairedWorkspaceRoute: Sendable {
  private let preferred = Mutex<NWEndpoint?>(nil)
  func endpoints(lan: NWEndpoint, nearby: NWEndpoint?) -> [NWEndpoint] {
    guard let nearby else { return [lan] }
    let first = preferred.withLock { $0 }
    if first == nearby { return [nearby, lan] }
    if let first, case .service(let name, let type, let domain, .some) = first,
      NWEndpoint.service(name: name, type: type, domain: domain, interface: nil) == nearby
    {
      return [first, lan, nearby]
    }
    return [lan, nearby]
  }
  func connected(to endpoint: NWEndpoint) { preferred.withLock { $0 = endpoint } }
}
final class PairedWorkspaceConnection: Sendable {
  private typealias Channel = PairedWorkspaceChannel
  private struct State {
    var current: NWConnection?
    var browser: NWBrowser?
    var cancelled = false
  }
  private let link: PhoneRelayLink
  private let route: PairedWorkspaceRoute
  private let endpoints: [NWEndpoint]
  private let state = Mutex(State())
  init(link: PhoneRelayLink, host: NWEndpoint.Host?, route: PairedWorkspaceRoute) throws {
    guard link.sharesAccount, let port = NWEndpoint.Port(rawValue: link.port) else {
      throw Channel.ChannelError.closed
    }
    (self.link, self.route) = (link, route)
    endpoints = route.endpoints(
      lan: .hostPort(host: host ?? .init(link.host), port: port),
      nearby: link.nearbyID.map { Channel.nearbyEndpoint(id: $0) })
  }
  func cancel() {
    let pending = state.withLock { state in
      state.cancelled = true
      return (connection: state.current, browser: state.browser)
    }
    pending.connection?.forceCancel()
    pending.browser?.cancel()
  }
  var connection: NWConnection {
    get throws {
      guard let current = state.withLock({ $0.cancelled ? nil : $0.current }) else {
        throw CancellationError()
      }
      return current
    }
  }
  func open() async throws -> NWConnection {
    var (failure, lanInterface): (Channel.ChannelError, NWInterface?) = (.unreachable, nil)
    for target in endpoints {
      try Task.checkCancellation()
      let started = ContinuousClock.now
      var (endpoint, timeout): (NWEndpoint, Duration) = (
        target, endpoints.count == 1 ? .seconds(6) : .seconds(3)
      )
      if case .service(let name, _, _, let interface) = target {
        if target != endpoints.first, interface == nil, let id = link.nearbyID,
          name == id.uuidString
        {
          if let match = try await discover(id, avoiding: lanInterface) {
            if match == endpoints.first { continue }
            (endpoint, failure) = (match, .nearbyTimedOut)
          } else if failure != .localTimeout {
            failure = .nearbyUnavailable
          }
        } else {
          failure = .nearbyTimedOut
        }
        timeout = .seconds(8) - (ContinuousClock.now - started)
      }
      let candidate = try makeCandidate(endpoint)
      do {
        try await Self.waitForTLS(candidate, timeout: timeout)
        try Task.checkCancellation()
        let ready = try connection
        route.connected(to: endpoint)
        return ready
      } catch {
        let path = candidate.currentPath
        candidate.forceCancel()
        try checkForTerminalFailure(error, path: path)
        if case .hostPort = target {
          lanInterface = path?.availableInterfaces.first { $0.type == .wifi }
          let timedOut =
            error as? Channel.ChannelError == .unreachable
            || error as? NWError == .posix(.ETIMEDOUT)
          if path?.status == .satisfied, timedOut { failure = .localTimeout }
        }
      }
    }
    throw failure
  }
  private func checkForTerminalFailure(_ error: any Error, path: NWPath?) throws {
    if Task.isCancelled || state.withLock({ $0.cancelled }) { throw CancellationError() }
    if case NWError.tls = error { throw Channel.ChannelError.pairing }
    if path?.unsatisfiedReason == .localNetworkDenied {
      throw Channel.ChannelError.localNetworkDenied
    }
  }
  private func discover(_ id: UUID, avoiding lan: NWInterface?) async throws -> NWEndpoint? {
    let parameters = NWParameters.tcp
    (parameters.includePeerToPeer, parameters.requiredInterfaceType) = (true, .wifi)
    let browser = NWBrowser(
      for: .bonjour(type: Channel.serviceType, domain: "local."), using: parameters)
    try state.withLock { state in
      guard !state.cancelled else { throw CancellationError() }
      state.browser = browser
    }
    let (events, result) = AsyncStream<[NWInterface]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    browser.browseResultsChangedHandler = { services, _ in
      let interfaces = services.flatMap { service -> [NWInterface] in
        guard case .service(let name, _, _, _) = service.endpoint, UUID(uuidString: name) == id
        else { return [] }
        return service.interfaces.filter { $0.type == .wifi }
      }
      result.yield(interfaces)
    }
    browser.stateUpdateHandler = {
      if case .cancelled = $0 { result.finish() } else if case .failed = $0 { result.finish() }
    }
    let deadline = afterDelay(.seconds(3)) { result.finish() }
    defer {
      deadline.cancel()
      result.finish()
      browser.cancel()
      state.withLock { $0.browser = nil }
    }
    browser.start(queue: Channel.queue)
    var fallback: NWEndpoint?
    for await interfaces in events where !interfaces.isEmpty {
      let alternate = lan.flatMap { failed in interfaces.first { $0 != failed } }
      fallback = Channel.nearbyEndpoint(id: id, interface: alternate)
      if alternate != nil { break }
    }
    try Task.checkCancellation()
    return fallback
  }
  private func makeCandidate(_ endpoint: NWEndpoint) throws -> NWConnection {
    let parameters = NWParameters(tls: link.tlsOptions(), tcp: NWProtocolTCP.Options())
    parameters.prohibitedInterfaceTypes = [.cellular]
    if case .service(_, _, _, let interface) = endpoint {
      parameters.includePeerToPeer = true
      if let interface {
        parameters.requiredInterface = interface
      } else {
        parameters.requiredInterfaceType = .wifi
      }
    }
    let candidate = NWConnection(to: endpoint, using: parameters)
    try state.withLock { state in
      guard !state.cancelled else { throw CancellationError() }
      state.current = candidate
    }
    return candidate
  }
  private static func waitForTLS(_ connection: NWConnection, timeout: Duration) async throws {
    let (events, result) = AsyncThrowingStream<Void, any Error>.makeStream()
    connection.stateUpdateHandler = { state in
      switch state {
      case .ready: result.finish()
      case .failed(let error): result.finish(throwing: error)
      case .waiting(let error): if case .tls = error { result.finish(throwing: error) }
      case .cancelled: result.finish(throwing: CancellationError())
      default: break
      }
    }
    let deadline = afterDelay(timeout) { result.finish(throwing: Channel.ChannelError.unreachable) }
    defer { deadline.cancel() }
    connection.start(queue: Channel.queue)
    for try await _ in events {}
  }
}
/// Account metadata supplied by the Mac that authenticated the pairing.
public struct PairedWorkspaceIdentity: Codable, Sendable, Equatable {
  private let baseURL: String
  private let name: String?
  private let userID: String
  private let accountID: String
  private let mode: String
  private let unsupportedMode: String?
  /// Older sharing hosts omit this capability.
  public let sandboxChromeProvider: String?
  /// Copies the display and account identity fields from the core.
  public init(server: ConnectedServer, sandboxChromeProvider: String? = nil) {
    (self.sandboxChromeProvider, baseURL, name, userID, accountID) = (
      sandboxChromeProvider, server.baseUrl, server.serverName, server.userId, server.accountId
    )
    (mode, unsupportedMode) =
      switch server.mode {
      case .localSingleUser: ("localSingleUser", nil)
      case .accounts: ("accounts", nil)
      case .oidc: ("oidc", nil)
      case .proxy: ("proxy", nil)
      case .unsupported(let value): ("unsupported", value)
      }
  }
  /// The signed-in identity to use for this phone workspace.
  public var connectedServer: ConnectedServer {
    let authentication: AuthenticationMode =
      switch mode {
      case "localSingleUser": .localSingleUser
      case "accounts": .accounts
      case "oidc": .oidc
      case "proxy": .proxy
      default: .unsupported(mode: unsupportedMode ?? mode)
      }
    return ConnectedServer(
      baseUrl: baseURL, serverName: name, userId: userID, accountId: accountID, mode: authentication
    )
  }
}
private func hasControlCharacters(_ text: String) -> Bool {
  text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
}
/// Origin-free request sent over one authenticated sharing connection.
public struct PairedTransportRequest: Codable, Sendable {
  /// The upstream protocol selected by the phone's core.
  public enum Kind: String, Codable, Sendable {
    case http, events, socket
    var scheme: String { self == .socket ? "wss" : "https" }
  }
  let kind: Kind
  private let method: String
  private let route: String
  private let headers: [PairedTransportHeader]
  let bodyLength: Int?
  init(request: HttpRequest, kind: Kind, serverURL: URL) throws {
    guard let url = URL(string: request.url, encodingInvalidCharacters: false),
      PhoneRelayLink.origin(for: url) == PhoneRelayLink.origin(for: serverURL),
      url.scheme?.lowercased() == kind.scheme, url.fragment == nil,
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { throw PairedTransportError.invalidRequest }
    (self.kind, method, bodyLength) = (kind, request.method, request.body?.count)
    route = parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
    headers = request.headers.filter {
      PairedTransportHeader.requestNames.contains($0.name.lowercased())
    }.map(PairedTransportHeader.init)
    _ = try unsignedRequest(serverURL: serverURL)
  }
  func unsignedRequest(serverURL: URL) throws -> HttpRequest {
    guard let base = URLComponents(url: serverURL, resolvingAgainstBaseURL: false),
      var parts = URLComponents(string: route),
      parts.scheme == nil, parts.host == nil, parts.fragment == nil, route.hasPrefix("/"),
      !route.hasPrefix("//"), route.utf8.count <= 32 * 1024,
      validPath(parts.percentEncodedPath, mount: base.percentEncodedPath),
      parts.queryItems?.contains(where: { Self.privateQueryNames.contains($0.name.lowercased()) })
        != true, headers.count <= 32, headers.allSatisfy(\.isValidRequestHeader),
      (0...PairedWorkspaceChannel.httpBodyLimit).contains(bodyLength ?? 0),
      ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"].contains(method),
      kind == .http || (method == "GET" && bodyLength == nil)
    else { throw PairedTransportError.invalidRequest }
    (parts.scheme, parts.host, parts.port) = (kind.scheme, base.host, base.port)
    guard let url = parts.url,
      PhoneRelayLink.origin(for: url) == PhoneRelayLink.origin(for: serverURL)
    else { throw PairedTransportError.invalidRequest }
    return HttpRequest(
      method: method, url: url.absoluteString, headers: headers.map(\.httpHeader),
      body: bodyLength == nil ? nil : Data())
  }
  func readsWorkspaceFiles(on serverURL: URL) -> Bool {
    guard kind == .http, method == "GET",
      let path = URLComponents(string: route)?.percentEncodedPath
    else { return false }
    let mountCount = serverURL.pathComponents.filter { $0 != "/" }.count
    let parts = Array(path.split(separator: "/").dropFirst(mountCount))
    return parts.count >= 7 && parts[0] == "v1" && parts[1] == "sessions" && parts[3] == "resources"
      && parts[4] == "environments" && parts[6] == "filesystem"
  }
  private static let privateQueryNames: Set<String> = [
    "o", "authorization", "token", "access_token", "refresh_token", "id_token", "api_key",
    "password",
  ]
  private func validPath(_ path: String, mount: String) -> Bool {
    let prefix = mount.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard prefix.isEmpty || path.hasPrefix("/" + prefix + "/") else { return false }
    return path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
      guard let value = $0.removingPercentEncoding else { return false }
      return !value.isEmpty && value != "." && value != ".."
        && !value.contains(where: { "/\\%?#".contains($0) || $0.isNewline })
        && !hasControlCharacters(value)
    }
  }
}
struct PairedTransportHeader: Codable, Sendable {
  let name: String
  let value: String
  init(_ header: HttpHeader) { (name, value) = (header.name, header.value) }
  var httpHeader: HttpHeader { HttpHeader(name: name, value: value) }
  static let requestNames: Set<String> = [
    "accept", "content-type", "connect-protocol-version", "if-match", "if-none-match", "range",
    "last-event-id", "x-omnigent-timezone", "x-omnigent-background-session-titles",
    "x-omnigent-codex-goal-read", "x-omnigent-hold-when-host-offline",
  ]
  private static let responseNames: Set<String> = [
    "content-type", "content-length", "content-disposition", "content-range", "accept-ranges",
    "etag", "last-modified", "retry-after", "x-omnigent-file-scope",
  ]
  var isValidRequestHeader: Bool {
    Self.requestNames.contains(name.lowercased()) && value.utf8.count <= 8192
      && !hasControlCharacters(value)
  }
  static func response(_ headers: [HttpHeader]) -> [Self] {
    headers.filter { responseNames.contains($0.name.lowercased()) }.map(Self.init)
  }
}
enum PairedTransportFrame: Codable, Sendable {
  case response(status: UInt16, headers: [PairedTransportHeader])
  case bytes(Data)
  case finished, opened
  case
    text(PairedSocketText)
  case binary(Data)
  case closed(code: UInt16, reason: String)
  case
    rejected(status: UInt16)
  case failure(String)
  static func text(_ value: String) -> Self { .text(PairedSocketText(value)) }
}
struct PairedSocketText: Codable, Sendable {
  let value: String
  init(_ value: String) { self.value = value }
  init(from decoder: any Decoder) throws {
    let data = try decoder.singleValueContainer().decode(Data.self)
    guard data.count <= URLSessionWebSocketTransport.maximumMessageSize,
      let text = String(data: data, encoding: .utf8)
    else { throw PairedTransportError.invalidFrame }
    value = text
  }
  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(Data(value.utf8))
  }
}
enum PairedTransportError: LocalizedError {
  case invalidRequest, invalidFrame
  var errorDescription: String? {
    switch self {
    case .invalidRequest: "The request is outside the shared workspace."
    case .invalidFrame: "The paired device sent an unexpected transport frame."
    }
  }
}
