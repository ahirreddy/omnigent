public import Foundation
import Network
import OmnigentCoreFFI
public import OmnigentPlatform
import Synchronization

/// The phone's selected Mac routes. A previously paired origin requires a fresh scan after launch.
public final class PhoneRelayRoutes: Sendable {
  /// The route selector shared by the phone’s account connections.
  public static let shared = PhoneRelayRoutes(defaults: .standard)

  private static let defaultsKey = "omnigent.phoneRelay.requiredOrigins"
  private let defaults: DefaultsBox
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
    var http: [RequestKind: PooledSession] = [:]
    var requests: [UUID: @Sendable () -> Void] = [:]
    var streams: [WeakSession] = []

    func cancel() {
      for cancel in requests.values { cancel() }
      for stream in streams { stream.session?.invalidateAndCancel() }
    }
  }

  private enum RequestKind {
    case ordinary, held
  }

  private struct WeakSession {
    weak var session: URLSession?
  }

  /// The async request retains its pool until URLSession has finished creating and running its task.
  private final class PooledSession: Sendable {
    let session: URLSession
    init(_ session: URLSession) { self.session = session }
    deinit { session.invalidateAndCancel() }
  }

  init(defaults: UserDefaults, workspaceHost: NWEndpoint.Host? = nil) {
    self.workspaceHost = workspaceHost
    self.defaults = DefaultsBox(defaults: defaults)
    state = Mutex(State(required: Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])))
  }

  /// Select a route before the core starts discovery or sign-in.
  public func install(_ link: PhoneRelayLink) throws {
    guard PhoneRelayLink.supportsUpstream(link.serverURL),
      let origin = PhoneRelayLink.origin(for: link.serverURL)
    else {
      throw PhoneRelayLink.LinkError.unsupportedServer
    }
    state.withLock { state in
      if state.required.insert(origin).inserted { persist(state.required) }
      state.revoke(origin)
      state.links[origin] = Installation(link: link)
    }
  }

  /// Drop live connections and keep this origin blocked until another scan.
  public func disconnect(serverURL: URL) {
    guard let origin = PhoneRelayLink.origin(for: serverURL) else { return }
    state.withLock { state in
      guard state.required.contains(origin) else { return }
      state.links.removeValue(forKey: origin)
      state.revoke(origin)
    }
  }

  /// Explicitly allow ordinary connections to a previously paired origin.
  public func forget(serverURL: URL) {
    guard let origin = PhoneRelayLink.origin(for: serverURL) else { return }
    state.withLock { state in
      guard state.required.remove(origin) != nil else { return }
      state.links.removeValue(forKey: origin)
      state.revoke(origin)
      persist(state.required)
    }
  }

  /// All paired origins, including ones awaiting a scan.
  public var pairedServerURLs: [URL] {
    state.withLock { $0.required.sorted().compactMap { URL(string: $0) } }
  }

  /// Whether the phone requires a Mac route for the server.
  public func isPaired(serverURL: URL) -> Bool {
    guard let origin = PhoneRelayLink.origin(for: serverURL) else { return false }
    return state.withLock { $0.required.contains(origin) }
  }

  /// Whether the phone must scan a fresh code before sending requests.
  public func requiresPairing(serverURL: URL) -> Bool {
    guard let origin = PhoneRelayLink.origin(for: serverURL) else { return false }
    return state.withLock { $0.required.contains(origin) && $0.links[origin] == nil }
  }

  /// Admits a paired workspace read or action under the same lock used by Disconnect and Forget.
  public func workspaceRequest(_ request: PairedWorkspaceRequest, through link: PhoneRelayLink)
    async throws -> PairedWorkspaceReply
  {
    guard let target = try Target(link.serverURL), link.sharesAccount else {
      throw TransportError.Other(message: "Invalid Mac workspace.")
    }
    let id = UUID()
    let task = try state.withLock { state in
      guard let installation = state.links[target.origin], installation.link == link else {
        throw TransportError.Offline(message: "Scan the Mac sharing code to reconnect.")
      }
      let task = Task {
        try await PairedWorkspaceChannel.exchange(
          request, link: link, host: workspaceHost ?? .init(link.host), route: installation.route)
      }
      state.traffic[target, default: Traffic()].requests[id] = { task.cancel() }
      return task
    }
    return try await result(of: task, for: target, id: id)
  }

  private func persist(_ origins: Set<String>) {
    defaults.defaults.set(origins.sorted(), forKey: Self.defaultsKey)
  }

  /// HTTP and WS may run directly for unpaired servers. A paired server cannot downgrade to them.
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
      if isPlaintext {
        throw .Tls(message: "This paired server requires a secure connection.")
      }
    }
  }

  private static func configure(
    _ configuration: URLSessionConfiguration, origin: String, state: State
  ) throws(TransportError) {
    guard state.required.contains(origin) else { return }
    guard let link = state.links[origin]?.link, let port = NWEndpoint.Port(rawValue: link.port)
    else {
      throw .Offline(message: "Scan the Mac sharing code to reconnect to this server.")
    }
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
    let id = UUID()
    let origin = target.origin
    let task = try state.withLock { state in
      try target.validate(in: state.required)
      let kind: RequestKind = held ? .held : .ordinary
      let pool: PooledSession
      if let cached = state.traffic[target]?.http[kind] {
        pool = cached
      } else {
        let timeout = held ? URLSessionHttpTransport.heldRequestTimeout : 30
        let configuration = URLSessionHttpTransport.makeConfiguration(timeout: timeout)
        try Self.configure(configuration, origin: origin, state: state)
        pool = PooledSession(URLSession(configuration: configuration))
        state.traffic[target, default: Traffic()].http[kind] = pool
      }
      let task = Task {
        defer { withExtendedLifetime(pool) {} }
        try Task.checkCancellation()
        return try await operation(pool.session)
      }
      state.traffic[target, default: Traffic()].requests[id] = { task.cancel() }
      return task
    }
    return try await result(of: task, for: target, id: id)
  }

  private func result<Value: Sendable>(
    of task: Task<Value, any Error>, for target: Target, id: UUID
  ) async throws -> Value {
    defer { state.withLock { $0.traffic[target]?.requests[id] = nil } }
    let result = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    // Rescanning even the same code retires requests admitted under its previous installation.
    guard state.withLock({ $0.traffic[target]?.requests[id] != nil }) else {
      throw CancellationError()
    }
    try Task.checkCancellation()
    return result
  }

  /// Create and start a stream atomically with route selection so a simultaneous disconnect cancels it.
  static func withSession<Result>(
    routes: PhoneRelayRoutes?, url: URL?, configuration: URLSessionConfiguration,
    delegate: (any URLSessionDelegate, OperationQueue), start: (URLSession) -> Result
  ) throws(TransportError) -> Result {
    guard let routes, let target = try Target(url) else {
      return start(
        URLSession(configuration: configuration, delegate: delegate.0, delegateQueue: delegate.1))
    }
    let origin = target.origin
    return try routes.state.withLock { (state: inout State) throws(TransportError) in
      try target.validate(in: state.required)
      try configure(configuration, origin: origin, state: state)
      let session = URLSession(
        configuration: configuration, delegate: delegate.0, delegateQueue: delegate.1)
      state.traffic[target, default: Traffic()].streams.removeAll { $0.session == nil }
      state.traffic[target, default: Traffic()].streams.append(WeakSession(session: session))
      return start(session)
    }
  }
}

extension PhoneRelayRoutes {
  /// A phone session keeps the installation it opened, even if the same code is scanned again.
  struct Workspace: Sendable {
    let link: PhoneRelayLink
    let routes: PhoneRelayRoutes
    let installation: UUID?

    init(_ link: PhoneRelayLink, routes: PhoneRelayRoutes) {
      self.link = link
      self.routes = routes
      installation = PhoneRelayLink.origin(for: link.serverURL).flatMap { origin in
        routes.state.withLock { state in
          let current = state.links[origin]
          return current?.link == link ? current?.id : nil
        }
      }
    }

    func open(_ request: HttpRequest, kind: PairedTransportRequest.Kind) throws(TransportError)
      -> PhoneWorkspaceExchange
    {
      do {
        let scoped = try PairedTransportRequest(
          request: request, kind: kind, serverURL: link.serverURL)
        return try open(.transport(scoped), body: request.body)
      } catch let error as PairedTransportError {
        throw .Other(message: error.localizedDescription)
      } catch {
        throw TransportErrorMapping.map(error)
      }
    }

    func open(_ request: PairedWorkspaceRequest, body: Data? = nil) throws(TransportError)
      -> PhoneWorkspaceExchange
    {
      do {
        guard link.sharesAccount, let installation, let target = try Target(link.serverURL) else {
          throw TransportError.Offline(message: "Scan the Mac sharing code to reconnect.")
        }
        let id = UUID()
        return try routes.state.withLock { state in
          guard let active = state.links[target.origin], active.id == installation else {
            throw TransportError.Offline(message: "Scan the Mac sharing code to reconnect.")
          }
          let channel = try PairedWorkspaceConnection(
            link: link, host: routes.workspaceHost, route: active.route)
          state.traffic[target, default: Traffic()].requests[id] = { channel.cancel() }
          return PhoneWorkspaceExchange(
            request: request, body: body, channel: channel,
            isActive: { routes.state.withLock { $0.traffic[target]?.requests[id] != nil } },
            remove: { routes.state.withLock { $0.traffic[target]?.requests[id] = nil } })
        }
      } catch let error as PairedTransportError {
        throw .Other(message: error.localizedDescription)
      } catch {
        throw TransportErrorMapping.map(error)
      }
    }
  }
}
