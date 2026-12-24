public import Foundation
import Network
public import OmnigentCoreFFI
import OmnigentPlatform
import Synchronization

/// Operations on the Mac workspace that owns this pairing.
public enum PairedWorkspaceRequest: Codable, Sendable {
  case identity
  case transport(PairedTransportRequest)
  case sandboxChrome(sessionID: String)
  case sessions
  case conversation(id: String)
  case send(id: String, text: String)
}

/// A snapshot or action result returned by the signed-in Mac.
public enum PairedWorkspaceReply: Codable, Sendable, Equatable {
  case identity(PairedWorkspaceIdentity)
  case sessions([Session], loaded: Bool)
  case conversation([Message], loaded: Bool)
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
      self.id = id
      self.title = title
      self.readOnly = readOnly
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
      self.id = id
      self.author = author
      self.text = text
    }
  }
}

/// Each exchange is bounded, cancellable and authenticated by the sharing session's TLS key.
enum PairedWorkspaceChannel {
  static let serviceType = "_omni-share._tcp"
  static let requestLimit = 128 * 1024
  static let chunkLimit = 64 * 1024
  static let transportLimit = 12 * 1024 * 1024
  static let httpBodyLimit = 64 * 1024 * 1024
  static let replyLimit = 8 * 1024 * 1024
  static let queue = DispatchQueue(label: "ai.omnigent.paired-workspace", qos: .userInitiated)

  static func exchange(
    _ request: PairedWorkspaceRequest, link: PhoneRelayLink, host: NWEndpoint.Host,
    route: PairedWorkspaceRoute = PairedWorkspaceRoute()
  ) async throws -> PairedWorkspaceReply {
    let channel = try PairedWorkspaceConnection(link: link, host: host, route: route)
    return try await withTaskCancellationHandler {
      defer { channel.cancel() }
      let connection = try await channel.open()
      let deadline = Task {
        let timeout: Duration = if case .identity = request { .seconds(8) } else { .seconds(30) }
        do { try await Task.sleep(for: timeout) } catch { return }
        connection.forceCancel()
      }
      defer { deadline.cancel() }
      try Task.checkCancellation()
      try await write(request, to: connection, limit: requestLimit)
      return try await read(PairedWorkspaceReply.self, from: connection, limit: replyLimit)
    } onCancel: {
      channel.cancel()
    }
  }

  @concurrent static func read<Value: Decodable & Sendable>(
    _ type: Value.Type, from connection: NWConnection, limit: Int
  ) async throws -> Value {
    let header = try await bytes(4, from: connection)
    let length = header.reduce(0) { ($0 << 8) | Int($1) }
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
    let size = UInt32(data.count)
    var framed = Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: size >> $0) })
    framed.append(data)
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
      connection.send(
        content: framed,
        completion: .contentProcessed { error in
          if let error { done.resume(throwing: error) } else { done.resume() }
        })
    }
  }

  private static func bytes(_ count: Int, from connection: NWConnection) async throws -> Data {
    var result = Data()
    while result.count < count {
      let remaining = min(64 * 1024, count - result.count)
      let bytes: Data = try await withCheckedThrowingContinuation { done in
        connection.receive(
          minimumIncompleteLength: 1, maximumLength: remaining,
          completion: { data, _, _, error in
            if let error {
              done.resume(throwing: error)
            } else if let data, !data.isEmpty {
              done.resume(returning: data)
            } else {
              done.resume(throwing: ChannelError.closed)
            }
          })
      }
      result.append(bytes)
    }
    return result
  }

  enum ChannelError: LocalizedError, Equatable {
    case closed, size, unreachable, pairing, localNetworkDenied, nearbyUnavailable, nearbyTimedOut
    case localTimeout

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

/// An endpoint preference lives only as long as the scanned route.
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

  func connected(to endpoint: NWEndpoint) {
    preferred.withLock { $0 = endpoint }
  }
}

/// Chooses a TLS channel before sending the first frame. Never replays an admitted request.
final class PairedWorkspaceConnection: Sendable {
  private let link: PhoneRelayLink
  private let route: PairedWorkspaceRoute
  private let endpoints: [NWEndpoint]
  private struct State {
    var current: NWConnection?
    var browser: NWBrowser?
    var cancelled = false
  }
  private let state = Mutex(State())

  convenience init(link: PhoneRelayLink, host: NWEndpoint.Host?, route: PairedWorkspaceRoute) throws
  {
    guard link.sharesAccount, let port = NWEndpoint.Port(rawValue: link.port) else {
      throw PairedWorkspaceChannel.ChannelError.closed
    }
    self.init(
      link: link, route: route,
      lan: .hostPort(host: host ?? .init(link.host), port: port),
      nearby: link.nearbyID.map {
        .service(
          name: $0.uuidString, type: PairedWorkspaceChannel.serviceType, domain: "local.",
          interface: nil)
      })
  }

  init(link: PhoneRelayLink, route: PairedWorkspaceRoute, lan: NWEndpoint, nearby: NWEndpoint?) {
    self.link = link
    self.route = route
    endpoints = route.endpoints(lan: lan, nearby: nearby)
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
    var failure = PairedWorkspaceChannel.ChannelError.unreachable
    var lanInterface: NWInterface?
    for target in endpoints {
      try Task.checkCancellation()
      let started = ContinuousClock.now
      var endpoint = target
      var timeout: Duration = endpoints.count == 1 ? .seconds(6) : .seconds(3)
      if case .service(let name, _, _, let interface) = target {
        if target != endpoints.first, interface == nil, let id = link.nearbyID,
          name == id.uuidString
        {
          if let match = try await discover(id, avoiding: lanInterface) {
            if match == endpoints.first { continue }
            endpoint = match
            failure = .nearbyTimedOut
          } else if failure != .localTimeout {
            failure = .nearbyUnavailable
          }
        } else {
          failure = .nearbyTimedOut
        }
        // Discovery and the handshake share the same nearby timeout.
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
          if path?.status == .satisfied,
            error as? PairedWorkspaceChannel.ChannelError == .unreachable
              || error as? NWError == .posix(.ETIMEDOUT)
          {
            failure = .localTimeout
          }
        }
      }
    }
    throw failure
  }

  private func checkForTerminalFailure(_ error: any Error, path: NWPath?) throws {
    if Task.isCancelled || state.withLock({ $0.cancelled }) { throw CancellationError() }
    if case NWError.tls = error { throw PairedWorkspaceChannel.ChannelError.pairing }
    if path?.unsatisfiedReason == .localNetworkDenied {
      throw PairedWorkspaceChannel.ChannelError.localNetworkDenied
    }
  }

  private func discover(_ id: UUID, avoiding lan: NWInterface?) async throws -> NWEndpoint? {
    let search = NearbyMacDiscovery(id: id)
    try state.withLock { state in
      guard !state.cancelled else { throw CancellationError() }
      state.browser = search.browser
    }
    defer { state.withLock { $0.browser = nil } }
    return try await search.find(alternativeTo: lan)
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
      case .ready:
        result.finish()
      case .failed(let error):
        result.finish(throwing: error)
      case .waiting(let error):
        // Bonjour can still resolve while the peer-to-peer link comes up.
        if case .tls = error { result.finish(throwing: error) }
      case .cancelled:
        result.finish(throwing: CancellationError())
      default: break
      }
    }
    let deadline = Task {
      do { try await Task.sleep(for: timeout) } catch { return }
      result.finish(throwing: PairedWorkspaceChannel.ChannelError.unreachable)
    }
    defer { deadline.cancel() }
    connection.start(queue: PairedWorkspaceChannel.queue)
    for try await _ in events {}
  }
}

// MARK: - PairedWorkspaceTransport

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
    self.sandboxChromeProvider = sandboxChromeProvider
    baseURL = server.baseUrl
    name = server.serverName
    userID = server.userId
    accountID = server.accountId
    if case .unsupported(let value) = server.mode {
      unsupportedMode = value
    } else {
      unsupportedMode = nil
    }
    mode =
      switch server.mode {
      case .localSingleUser: "localSingleUser"
      case .accounts: "accounts"
      case .oidc: "oidc"
      case .proxy: "proxy"
      case .unsupported: "unsupported"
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

/// Origin-free request sent over one authenticated sharing connection.
public struct PairedTransportRequest: Codable, Sendable {
  /// The upstream protocol selected by the phone's core.
  public enum Kind: String, Codable, Sendable {
    case http, events, socket
  }

  let kind: Kind
  private let method: String
  private let route: String
  private let headers: [PairedTransportHeader]
  let bodyLength: Int?

  init(request: HttpRequest, kind: Kind, serverURL: URL) throws {
    guard let url = URL(string: request.url, encodingInvalidCharacters: false),
      PhoneRelayLink.origin(for: url) == PhoneRelayLink.origin(for: serverURL),
      url.scheme?.lowercased() == (kind == .socket ? "wss" : "https"),
      url.fragment == nil, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { throw PairedTransportError.invalidRequest }
    self.kind = kind
    method = request.method
    route = parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
    headers = request.headers.filter {
      PairedTransportHeader.requestNames.contains($0.name.lowercased())
    }
    .map(PairedTransportHeader.init)
    bodyLength = request.body?.count
    _ = try unsignedRequest(serverURL: serverURL)
  }

  /// Rebuild the authority from the selected Mac workspace even for a hand-crafted frame.
  func unsignedRequest(serverURL: URL) throws -> HttpRequest {
    guard
      let base = URLComponents(url: serverURL, resolvingAgainstBaseURL: false),
      var parts = URLComponents(string: route),
      parts.scheme == nil, parts.host == nil, parts.fragment == nil, route.hasPrefix("/"),
      !route.hasPrefix("//"), route.utf8.count <= 32 * 1024,
      validPath(parts.percentEncodedPath, mount: base.percentEncodedPath),
      parts.queryItems?.contains(where: { Self.privateQueryNames.contains($0.name.lowercased()) })
        != true,
      headers.count <= 32, headers.allSatisfy(\.isValidRequestHeader),
      (0...PairedWorkspaceChannel.httpBodyLimit).contains(bodyLength ?? 0),
      ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"].contains(method),
      kind == .http || (method == "GET" && bodyLength == nil)
    else { throw PairedTransportError.invalidRequest }
    parts.scheme = kind == .socket ? "wss" : "https"
    parts.host = base.host
    parts.port = base.port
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
    let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    return segments.allSatisfy { segment in
      guard let value = segment.removingPercentEncoding else { return false }
      return !value.isEmpty && value != "." && value != ".."
        && !value.contains(where: { "/\\%?#".contains($0) || $0.isNewline })
        && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
  }
}

struct PairedTransportHeader: Codable, Sendable {
  let name: String
  let value: String

  init(_ header: HttpHeader) {
    name = header.name
    value = header.value
  }

  var httpHeader: HttpHeader { HttpHeader(name: name, value: value) }

  static let requestNames: Set<String> = [
    "accept", "content-type", "connect-protocol-version", "if-match", "if-none-match", "range",
    "last-event-id",
    "x-omnigent-timezone", "x-omnigent-background-session-titles",
    "x-omnigent-codex-goal-read", "x-omnigent-hold-when-host-offline",
  ]

  var isValidRequestHeader: Bool {
    Self.requestNames.contains(name.lowercased()) && value.utf8.count <= 8192
      && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }

  static func response(_ headers: [HttpHeader]) -> [Self] {
    let names = [
      "content-type", "content-length", "content-disposition", "content-range", "accept-ranges",
      "etag", "last-modified", "retry-after", "x-omnigent-file-scope",
    ]
    return headers.filter { names.contains($0.name.lowercased()) }.map(Self.init)
  }
}

/// Both peers write complete length-prefixed frames. Only sockets accept inbound frames after opening.
enum PairedTransportFrame: Codable, Sendable {
  case response(status: UInt16, headers: [PairedTransportHeader])
  case bytes(Data)
  case finished
  case opened
  case text(PairedSocketText)
  case binary(Data)
  case closed(code: UInt16, reason: String)
  case rejected(status: UInt16)
  case failure(String)

  static func text(_ value: String) -> Self { .text(PairedSocketText(value)) }
}

/// JSON escaping can expand a terminal control byte sixfold. Bound its wire size just like binary frames.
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

// MARK: - NearbyMacDiscovery

/// Look for the service named in the camera confirmation on a different Wi-Fi path.
struct NearbyMacDiscovery: Sendable {
  let browser: NWBrowser
  private let id: UUID

  init(id: UUID) {
    self.id = id
    let parameters = NWParameters.tcp
    parameters.includePeerToPeer = true
    parameters.requiredInterfaceType = .wifi
    browser = NWBrowser(
      for: .bonjour(type: PairedWorkspaceChannel.serviceType, domain: "local."), using: parameters)
  }

  func find(alternativeTo lan: NWInterface?) async throws -> NWEndpoint? {
    let (events, result) = AsyncStream<[NWInterface]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    browser.browseResultsChangedHandler = { [id] services, _ in
      let interfaces = services.flatMap { service -> [NWInterface] in
        guard case .service(let name, _, _, _) = service.endpoint, UUID(uuidString: name) == id
        else { return [] }
        return service.interfaces.filter { $0.type == .wifi }
      }
      result.yield(interfaces)
    }
    browser.stateUpdateHandler = { state in
      switch state {
      case .cancelled, .failed: result.finish()
      default: break
      }
    }
    let deadline = Task {
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      result.finish()
    }
    defer {
      deadline.cancel()
      result.finish()
      browser.cancel()
    }
    browser.start(queue: PairedWorkspaceChannel.queue)
    var fallback: NWEndpoint?
    for await interfaces in events {
      fallback = Self.endpoint(id: id, interfaces: interfaces, avoiding: lan)
      if case .service(_, _, _, .some) = fallback { break }
    }
    try Task.checkCancellation()
    return fallback
  }

  static func endpoint(id: UUID, interfaces: [NWInterface], avoiding lan: NWInterface?)
    -> NWEndpoint?
  {
    guard !interfaces.isEmpty else { return nil }
    // If only the original route is visible, let Bonjour resolve any path that appears later.
    let alternate = lan.flatMap { failed in interfaces.first { $0 != failed } }
    return .service(
      name: id.uuidString, type: PairedWorkspaceChannel.serviceType, domain: "local.",
      interface: alternate)
  }
}
