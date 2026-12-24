#if os(macOS)
  public import Foundation
  import Network
  public import Observation
  public import OmnigentCoreFFI
  public import OmnigentPlatform
  import SystemConfiguration

  /// Shares a single HTTPS origin with a paired phone while Settings has sharing enabled.
  @Observable @MainActor public final class MacPhoneRelay {
    /// The scannable pairing link for the active listener.
    public private(set) var link: PhoneRelayLink?
    /// A sharing failure to display in Settings.
    public private(set) var errorMessage: String?
    /// Whether sharing is waiting for a LAN interface or listener.
    public private(set) var isStarting = false

    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var interface: NWInterface?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var policyWatch: Task<Void, Never>?
    @ObservationIgnored private var tunnels: [ObjectIdentifier: PhoneRelayTunnel] = [:]
    /// A workspace is bound to the exact signed-in connection selected when sharing began.
    public struct Workspace {
      let authorize:
        (@MainActor (PairedTransportRequest.Kind, HttpRequest) async throws -> HttpRequest)?
      let available: @MainActor () -> Bool
      let sandbox: (chrome: MacSandboxChrome, accountID: String)?
      let handle: @MainActor (PairedWorkspaceRequest) async -> PairedWorkspaceReply
      /// Binds requests and liveness checks to one account.
      public init(
        available: @escaping @MainActor () -> Bool,
        sandbox: (chrome: MacSandboxChrome, accountID: String)? = nil,
        authorize: (
          @MainActor (PairedTransportRequest.Kind, HttpRequest) async throws -> HttpRequest
        )? = nil,
        handle: @escaping @MainActor (PairedWorkspaceRequest) async -> PairedWorkspaceReply
      ) {
        self.authorize = authorize
        self.sandbox = sandbox
        self.available = available
        self.handle = handle
      }
    }
    @ObservationIgnored private var workspace: Workspace?
    @ObservationIgnored private var exchanges:
      [ObjectIdentifier: (NWConnection, Task<Void, Never>)] = [:]
    private let loopback: Bool
    private let gatewayPolicy: (String) throws -> PhoneRelayGateway?

    /// Creates an inactive relay.
    public convenience init() { self.init(loopback: false) }
    init(
      loopback: Bool,
      gatewayPolicy: @escaping (String) throws -> PhoneRelayGateway? = PhoneRelayGateway.managed(
        for:)
    ) {
      self.loopback = loopback
      self.gatewayPolicy = gatewayPolicy
    }

    isolated deinit { stop() }

    /// Starts a sharing session with a fresh key, revoking any previous session.
    /// - Parameters:
    ///   - serverURL: The selected HTTPS workspace.
    ///   - workspace: The signed-in Mac session exposed by this listener.
    /// - Throws: A pairing or network error if sharing cannot start.
    public func start(serverURL: URL, workspace: Workspace? = nil) throws {
      stop()
      do {
        guard workspace?.available() != false else { throw RelayError.signedOut }
        self.workspace = workspace
        guard PhoneRelayLink.supportsUpstream(serverURL) else {
          throw PhoneRelayLink.LinkError.unsupportedServer
        }
        let target = try PhoneRelayTarget(
          serverURL, loopback: loopback, gatewayPolicy: gatewayPolicy)
        if workspace != nil, target.gateway != nil { throw RelayError.managedWorkspace }
        watchGateway(target)
        isStarting = true
        deadline = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(10)) } catch { return }
          self?.fail(RelayError.noLAN)
        }
        if loopback {
          try listen(serverURL, target: target, interface: nil)
          return
        }
        listenOnLAN(serverURL, target: target)
      } catch {
        fail(error)
        throw error
      }
    }

    private func listenOnLAN(_ serverURL: URL, target: PhoneRelayTarget) {
      let monitor = NWPathMonitor()
      self.monitor = monitor
      monitor.pathUpdateHandler = { [weak self, weak monitor] path in
        MainActor.assumeIsolated {
          guard let self, let monitor, self.monitor === monitor else { return }
          let interfaces = path.availableInterfaces
          if let previous = self.interface {
            guard interfaces.contains(previous) else {
              self.fail(RelayError.noLAN)
              return
            }
            if let link = self.link {
              do { try self.publish(link, port: link.port) } catch { self.fail(error) }
            }
            return
          }
          guard let index = Self.listenerInterfaceIndex(in: interfaces.map(\.type))
          else {
            self.fail(RelayError.noLAN)
            return
          }
          do { try self.listen(serverURL, target: target, interface: interfaces[index]) } catch {
            self.fail(error)
          }
        }
      }
      monitor.start(queue: .main)
    }

    static func listenerInterfaceIndex(in available: [NWInterface.InterfaceType]) -> Int? {
      // A VPN can be the preferred internet route while the phone is reachable over Wi-Fi.
      available.firstIndex { $0 == .wifi || $0 == .wiredEthernet }
    }

    /// Closes the listener and every active tunnel and discards the pairing link.
    public func stop() {
      policyWatch?.cancel()
      policyWatch = nil
      deadline?.cancel()
      deadline = nil
      monitor?.pathUpdateHandler = nil
      monitor?.cancel()
      monitor = nil
      listener?.newConnectionHandler = nil
      listener?.stateUpdateHandler = nil
      listener?.cancel()
      listener = nil
      interface = nil
      workspace = nil
      for (connection, task) in exchanges.values {
        connection.forceCancel()
        task.cancel()
      }
      exchanges.removeAll()
      let active = tunnels.values
      tunnels.removeAll()
      for tunnel in active { tunnel.stop() }
      link = nil
      errorMessage = nil
      isStarting = false
    }

    private func fail(_ error: any Error) {
      stop()
      errorMessage = error.localizedDescription
    }

    private func watchGateway(_ target: PhoneRelayTarget) {
      policyWatch = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          do {
            if self?.workspace?.available() == false { throw RelayError.signedOut }
            if try target.gatewayIsCurrent() { continue }
            self?.fail(RelayError.gatewayChanged)
          } catch { self?.fail(error) }
          return
        }
      }
    }

    private static func makeListener(
      for provisional: PhoneRelayLink, interface: NWInterface?
    ) throws -> NWListener {
      let nearbyID = provisional.nearbyID
      let parameters = NWParameters(tls: provisional.tlsOptions(), tcp: NWProtocolTCP.Options())
      parameters.acceptLocalOnly = true
      if nearbyID != nil {
        // Pinning the Wi-Fi adapter by name excludes the peer-to-peer interface.
        parameters.requiredInterfaceType = .wifi
        parameters.includePeerToPeer = true
      } else if let interface {
        parameters.requiredInterface = interface
      } else {
        parameters.requiredInterfaceType = .loopback
      }
      let listener = try NWListener(using: parameters)
      if let nearbyID {
        listener.service = NWListener.Service(
          name: nearbyID.uuidString, type: PairedWorkspaceChannel.serviceType, domain: "local.")
      }
      return listener
    }

    private func listen(
      _ serverURL: URL, target: PhoneRelayTarget, interface: NWInterface?
    ) throws {
      let host = try interface.map { try Self.pairingHost(on: $0.name) } ?? "relay.local"
      let nearbyID = workspace != nil && interface?.type == .wifi ? UUID() : nil
      let provisional = try PhoneRelayLink(
        serverURL: serverURL, host: host, port: 1, key: PhoneRelayLink.generateKey(),
        sharesAccount: workspace != nil, nearbyID: nearbyID)
      let listener = try Self.makeListener(for: provisional, interface: interface)
      self.listener = listener
      self.interface = interface
      listener.stateUpdateHandler = { [weak self, weak listener] state in
        MainActor.assumeIsolated {
          guard let self, let listener, self.listener === listener else { return }
          switch state {
          case .ready:
            guard let port = listener.port?.rawValue else {
              self.fail(RelayError.noLAN)
              return
            }
            do { try self.publish(provisional, port: port) } catch { self.fail(error) }
          case .waiting(let error), .failed(let error): self.fail(error)
          case .cancelled: self.fail(RelayError.noLAN)
          default: break
          }
        }
      }
      listener.newConnectionHandler = { [weak self, weak listener] client in
        MainActor.assumeIsolated {
          guard let self, let listener, self.listener === listener,
            self.tunnels.count + self.exchanges.count < 16
          else {
            client.cancel()
            return
          }
          if let workspace = self.workspace {
            self.serve(client, workspace: workspace, target: target, serverURL: serverURL)
          } else {
            self.startTunnel(client, target: target)
          }
        }
      }
      listener.start(queue: .main)
    }

    private func serve(
      _ client: NWConnection, workspace: Workspace, target: PhoneRelayTarget, serverURL: URL
    ) {
      let id = ObjectIdentifier(client)
      client.start(queue: PairedWorkspaceChannel.queue)
      let exchange = MacWorkspaceExchange(
        client: client, serverURL: serverURL, workspace: workspace, target: target)
      let task = Task { [weak self] in
        await exchange.serve()
        client.cancel()
        self?.exchanges[id] = nil
      }
      exchanges[id] = (client, task)
    }

    private func startTunnel(
      _ client: NWConnection, target: PhoneRelayTarget
    ) {
      let id = ObjectIdentifier(client)
      let tunnel = PhoneRelayTunnel(
        client: client, target: target,
        onRoute: { [weak self] error in self?.errorMessage = error?.localizedDescription },
        onStop: { [weak self] in self?.tunnels[id] = nil })
      tunnels[id] = tunnel
      tunnel.start()
    }
  }

  extension MacPhoneRelay {
    private func publish(_ provisional: PhoneRelayLink, port: UInt16) throws {
      let host = try interface.map { try Self.pairingHost(on: $0.name) } ?? provisional.host
      guard link?.host != host || link?.port != port else { return }
      link = try PhoneRelayLink(
        serverURL: provisional.serverURL, host: host, port: port,
        key: provisional.key, sharesAccount: provisional.sharesAccount,
        nearbyID: provisional.nearbyID)
      isStarting = false
      deadline?.cancel()
      deadline = nil
    }

    private static func pairingHost(on interface: String) throws -> String {
      let addresses = [kSCEntNetIPv4, kSCEntNetIPv6].flatMap { family -> [String] in
        let key = SCDynamicStoreKeyCreateNetworkInterfaceEntity(
          nil, kSCDynamicStoreDomainState, interface as CFString, family)
        let state = SCDynamicStoreCopyValue(nil, key) as? [String: Any]
        return state?["Addresses"] as? [String] ?? []
      }
      if let address = PhoneRelayLink.preferredLANAddress(in: addresses) { return address }
      guard let name = SCDynamicStoreCopyLocalHostName(nil) as String? else {
        throw RelayError.noLAN
      }
      return name + ".local"
    }
  }

  enum RelayError: LocalizedError, Equatable {
    case noLAN, serverUnreachable, invalidOrigin, invalidGateway, gatewayDenied,
      gatewayChanged, signedOut, managedWorkspace

    var errorDescription: String? {
      switch self {
      case .signedOut: "Sign in on this Mac and start sharing again."
      case .managedWorkspace: "This workspace requires the managed phone proxy."
      case .noLAN: "Connect this Mac to Wi-Fi or Ethernet and turn on phone sharing again."
      case .serverUnreachable:
        "This Mac could not reach the selected server. Check the Mac’s connection and VPN."
      case .invalidOrigin: "Choose an HTTPS server with a valid host and port."
      case .invalidGateway: "The managed phone sharing proxy address is invalid."
      case .gatewayDenied: "The workspace proxy could not open a connection to this server."
      case .gatewayChanged: "The workspace phone sharing policy changed. Start sharing again."
      }
    }
  }

  @MainActor struct PhoneRelayTarget {
    let host: NWEndpoint.Host
    let port: NWEndpoint.Port
    let hostname: String
    let authority: String
    let origin: String
    let gateway: PhoneRelayGateway?
    private let gatewayPolicy: (String) throws -> PhoneRelayGateway?

    func gatewayIsCurrent() throws -> Bool {
      try gatewayPolicy(origin) == gateway
    }

    func connection() -> NWConnection {
      if let gateway { return NWConnection(to: gateway.endpoint, using: .tls) }
      // The LAN binding belongs to the phone listener. macOS routes this connection to the server.
      return NWConnection(host: host, port: port, using: .tcp)
    }

    init(
      _ url: URL, loopback: Bool = false,
      gatewayPolicy: @escaping (String) throws -> PhoneRelayGateway? = PhoneRelayGateway.managed(
        for:)
    ) throws {
      guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
        parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
        var hostname = url.host()?.lowercased(), !hostname.isEmpty,
        let number = UInt16(exactly: parts.port ?? 443), number > 0,
        let port = NWEndpoint.Port(rawValue: number), let origin = PhoneRelayLink.origin(for: url)
      else { throw RelayError.invalidOrigin }
      if hostname.hasPrefix("["), hostname.hasSuffix("]") {
        hostname = String(hostname.dropFirst().dropLast())
      }
      self.hostname = hostname
      authority = (hostname.contains(":") ? "[\(hostname)]" : hostname) + ":\(number)"
      host = loopback ? .ipv4(.loopback) : NWEndpoint.Host(hostname)
      self.port = port
      self.origin = origin
      self.gatewayPolicy = gatewayPolicy
      gateway = try gatewayPolicy(origin)
    }

    func permits(head: Data) -> Bool {
      guard let text = String(data: head, encoding: .ascii) else { return false }
      let lines = text.components(separatedBy: "\r\n")
      guard let line = lines.first else { return false }
      let request = line.components(separatedBy: " ")
      guard request.count == 3, request[0] == "CONNECT", request[1].lowercased() == authority,
        request[2] == "HTTP/1.1"
      else { return false }
      var hasHost = false
      for field in lines.dropFirst() {
        guard let colon = field.firstIndex(of: ":"), colon != field.startIndex else { return false }
        let name = field[..<colon]
        let value = field[field.index(after: colon)...]
        guard
          name.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0)
              || (48...57).contains($0) || "!#$%&'*+-.^_\u{60}|~".utf8.contains($0)
          }),
          value.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) })
        else { return false }
        switch name.lowercased() {
        case "host":
          guard !hasHost, value.trimmingCharacters(in: .whitespaces).lowercased() == authority
          else {
            return false
          }
          hasHost = true
        case "content-length", "transfer-encoding", "proxy-authorization", "authorization":
          return false
        default: break
        }
      }
      return hasHost
    }
  }

  // MARK: - PhoneRelayClientHello

  /// Checks the TLS server name before the Mac forwards bytes to a potentially shared HTTPS address.
  enum PhoneRelayClientHello {
    enum Result: Equatable {
      case readThrough(Int)
      case allowed, denied
    }

    static func inspect(_ data: Data, hostname: String) -> Result {
      let bytes = Array(data)
      var offset = 0
      var handshake = [UInt8]()
      // A normal ClientHello spans one or two records. Bound both storage and parsing work.
      for _ in 0..<32 {
        guard bytes.count >= offset + 5 else { return .readThrough(offset + 5) }
        let length = Int(bytes[offset + 3]) * 256 + Int(bytes[offset + 4])
        guard bytes[offset] == 22, bytes[offset + 1] == 3, bytes[offset + 2] <= 3,
          (1...16_384).contains(length), handshake.count + length <= 65_535
        else { return .denied }
        let end = offset + 5 + length
        guard bytes.count >= end else { return .readThrough(end) }
        handshake.append(contentsOf: bytes[(offset + 5)..<end])
        offset = end
        guard handshake.first == 1 else { return .denied }
        if handshake.count < 4 { continue }
        let size = 4 + Int(handshake[1]) * 65_536 + Int(handshake[2]) * 256 + Int(handshake[3])
        guard size <= 65_535, handshake.count <= size else { return .denied }
        if handshake.count == size {
          return matches(handshake.dropFirst(4), hostname: hostname) ? .allowed : .denied
        }
      }
      return .denied
    }

    private static func matches(_ body: ArraySlice<UInt8>, hostname: String) -> Bool {
      var fields = body.dropFirst(34)  // legacy version and random
      guard vector(&fields, width: 1) != nil, vector(&fields, width: 2) != nil,
        vector(&fields, width: 1) != nil, var extensions = vector(&fields, width: 2),
        fields.isEmpty
      else { return false }
      var found = false
      while !extensions.isEmpty {
        guard let type = number(&extensions, width: 2),
          var value = vector(&extensions, width: 2)
        else { return false }
        if type == 0 {
          guard !found, var names = vector(&value, width: 2), value.isEmpty,
            names.popFirst() == 0, let name = vector(&names, width: 2), names.isEmpty,
            String(bytes: name, encoding: .ascii)?.lowercased() == hostname
          else { return false }
          found = true
        }
      }
      return found
    }

    private static func number(_ bytes: inout ArraySlice<UInt8>, width: Int) -> Int? {
      guard bytes.count >= width else { return nil }
      let value = bytes.prefix(width).reduce(0) { $0 * 256 + Int($1) }
      bytes = bytes.dropFirst(width)
      return value
    }

    private static func vector(_ bytes: inout ArraySlice<UInt8>, width: Int) -> ArraySlice<UInt8>? {
      guard let size = number(&bytes, width: width), bytes.count >= size else { return nil }
      let value = bytes.prefix(size)
      bytes = bytes.dropFirst(size)
      return value
    }
  }

  // MARK: - PhoneRelayGateway

  /// The organization's HTTPS proxy for a particular paired server.
  struct PhoneRelayGateway: Equatable {
    static let preference = "phoneRelayHTTPSProxies"
    let endpoint: NWEndpoint

    static func managed(for origin: String) throws -> Self? {
      try managed(for: origin, defaults: .standard)
    }

    static func managed(for origin: String, defaults: UserDefaults) throws -> Self? {
      guard defaults.objectIsForced(forKey: preference) else { return nil }
      return try configured(for: origin, entries: defaults.object(forKey: preference))
    }

    static func configured(for origin: String, entries: Any?) throws -> Self? {
      guard let entries = entries as? [String: String] else { throw RelayError.invalidGateway }
      guard let address = entries[origin] else { return nil }
      guard let url = URL(string: address, encodingInvalidCharacters: false),
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
        parts.path.isEmpty || parts.path == "/", parts.query == nil,
        PhoneRelayLink.supportsUpstream(url), let host = url.host(),
        let number = UInt16(exactly: parts.port ?? 443),
        let port = NWEndpoint.Port(rawValue: number)
      else { throw RelayError.invalidGateway }
      return Self(endpoint: .hostPort(host: .init(host), port: port))
    }

    /// The caller supplies the already validated authority, never headers from the phone.
    static func open(_ connection: NWConnection, authority: String) async throws {
      let request = Data("CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n\r\n".utf8)
      try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
        connection.send(
          content: request,
          completion: .contentProcessed { error in
            if let error { done.resume(throwing: error) } else { done.resume() }
          })
      }
      var head = Data()
      while head.count < 8192 {
        let remaining = 8192 - head.count
        let part: Data = try await withCheckedThrowingContinuation { done in
          connection.receive(
            minimumIncompleteLength: 1, maximumLength: remaining,
            completion: { data, _, _, error in
              if let error {
                done.resume(throwing: error)
              } else if let data, !data.isEmpty {
                done.resume(returning: data)
              } else {
                done.resume(throwing: RelayError.gatewayDenied)
              }
            })
        }
        head.append(part)
        if let end = head.range(of: Data("\r\n\r\n".utf8)) {
          guard end.upperBound == head.endIndex, accepts(head[..<end.lowerBound]) else {
            throw RelayError.gatewayDenied
          }
          return
        }
      }
      throw RelayError.gatewayDenied
    }

    static func accepts(_ head: Data) -> Bool {
      guard let response = String(data: head, encoding: .ascii),
        let line = response.components(separatedBy: "\r\n").first
      else { return false }
      let fields = line.split(separator: " ", maxSplits: 2)
      return fields.count >= 2 && ["HTTP/1.0", "HTTP/1.1"].contains(fields[0]) && fields[1] == "200"
    }
  }

  // MARK: - PhoneRelayTunnel

  /// One authenticated CONNECT session. Network.framework applies backpressure in each direction.
  @MainActor final class PhoneRelayTunnel {
    private static let queue = DispatchQueue(label: "ai.omnigent.phone-relay", qos: .utility)
    private static let maxHead = 8192
    private let client: NWConnection
    private let target: PhoneRelayTarget
    private let onRoute: @MainActor (RelayError?) -> Void
    private let onStop: @MainActor () -> Void
    private var upstream: NWConnection?
    private var deadline: Task<Void, Never>?
    private var head = Data()
    private var sentConnectResponse = false
    private var stopped = false
    private var finishedDirections = 0

    init(
      client: NWConnection, target: PhoneRelayTarget,
      onRoute: @escaping @MainActor (RelayError?) -> Void,
      onStop: @escaping @MainActor () -> Void
    ) {
      self.client = client
      self.target = target
      self.onRoute = onRoute
      self.onStop = onStop
    }

    func start() {
      deadline = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        guard let self else { return }
        if upstream != nil, !sentConnectResponse { onRoute(connectionError) }
        stop()
      }
      client.stateUpdateHandler = { [weak self] state in
        switch state {
        case .failed, .waiting, .cancelled: Task { @MainActor in self?.stop() }
        default: break
        }
      }
      client.start(queue: Self.queue)
      readHead()
    }

    func stop(gracefully: Bool = false) {
      guard !stopped else { return }
      stopped = true
      deadline?.cancel()
      deadline = nil
      if gracefully { client.cancel() } else { client.forceCancel() }
      upstream?.forceCancel()
      onStop()
    }

    private func readHead() {
      let remaining = Self.maxHead - head.count
      client.receive(
        minimumIncompleteLength: 1, maximumLength: remaining,
        completion: { [weak self] data, _, eof, error in
          Task { @MainActor in
            guard let self, !self.stopped else { return }
            guard error == nil, let data, !data.isEmpty else {
              self.stop()
              return
            }
            let searchStart = max(0, self.head.count - 3)
            self.head.append(data)
            if let separator = self.head.range(
              of: Data("\r\n\r\n".utf8), in: searchStart..<self.head.count)
            {
              guard self.target.permits(head: self.head[..<separator.lowerBound]) else {
                self.reject("403 Forbidden")
                return
              }
              let earlyBytes = Data(self.head[separator.upperBound...])
              self.head = Data()
              self.connect(earlyBytes, eof: eof)
            } else if self.head.count == Self.maxHead || eof {
              self.reject("400 Bad Request")
            } else {
              self.readHead()
            }
          }
        })
    }

    private func reject(_ status: String) {
      upstream?.forceCancel()
      upstream = nil
      client.send(
        content: Data("HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8),
        contentContext: .finalMessage, isComplete: true,
        completion: .contentProcessed { [weak self] error in
          Task { @MainActor in self?.stop(gracefully: error == nil) }
        })
    }

    private func connect(_ earlyBytes: Data, eof: Bool) {
      let remote = target.connection()
      upstream = remote
      remote.stateUpdateHandler = { [weak self, weak remote] state in
        Task { @MainActor in
          guard let self, let remote, self.upstream === remote, !self.stopped else { return }
          await self.upstreamChanged(state, remote: remote, earlyBytes: earlyBytes, eof: eof)
        }
      }
      remote.start(queue: Self.queue)
    }

    private func upstreamChanged(
      _ state: NWConnection.State, remote: NWConnection, earlyBytes: Data, eof: Bool
    ) async {
      switch state {
      case .ready:
        await self.acceptUpstream(remote, earlyBytes: earlyBytes, eof: eof)
      case .waiting:
        // Network.framework can resume a pending connection within the handshake deadline.
        if self.deadline == nil { self.stop() }
      case .failed:
        self.onRoute(connectionError)
        if self.sentConnectResponse { self.stop() } else { self.reject("502 Bad Gateway") }
      default: break
      }
    }

    private var connectionError: RelayError {
      target.gateway == nil ? .serverUnreachable : .gatewayDenied
    }

    private func acceptUpstream(_ remote: NWConnection, earlyBytes: Data, eof: Bool) async {
      do {
        if target.gateway != nil {
          try await PhoneRelayGateway.open(remote, authority: target.authority)
        }
        guard !stopped, upstream === remote else { return }
        guard try target.gatewayIsCurrent() else { throw RelayError.gatewayChanged }
      } catch {
        guard !stopped, upstream === remote else { return }
        onRoute(error as? RelayError ?? connectionError)
        reject("502 Bad Gateway")
        return
      }
      onRoute(nil)
      beginForwarding(remote, earlyBytes: earlyBytes, eof: eof)
    }

    private func beginForwarding(_ remote: NWConnection, earlyBytes: Data, eof: Bool) {
      sentConnectResponse = true
      client.send(
        content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8),
        completion: .contentProcessed { [weak self] error in
          Task { @MainActor in
            guard let self, !self.stopped else { return }
            guard error == nil else {
              self.stop()
              return
            }
            self.verifyServerName(earlyBytes, eof: eof, remote: remote)
          }
        })
    }

    private func verifyServerName(_ bytes: Data, eof: Bool, remote: NWConnection) {
      switch PhoneRelayClientHello.inspect(bytes, hostname: target.hostname) {
      case .denied:
        stop()
      case .allowed:
        startCopying(bytes, eof: eof, remote: remote)
      case .readThrough(let count):
        guard !eof else {
          stop()
          return
        }
        let remaining = count - bytes.count
        client.receive(
          minimumIncompleteLength: remaining, maximumLength: remaining,
          completion: { [weak self] more, _, ended, error in
            Task { @MainActor in
              guard let self, !self.stopped else { return }
              guard error == nil, let more, !more.isEmpty else {
                self.stop()
                return
              }
              self.verifyServerName(bytes + more, eof: ended, remote: remote)
            }
          })
      }
    }

    private func startCopying(_ bytes: Data, eof: Bool, remote: NWConnection) {
      let client = self.client
      let finished: @Sendable (Bool) -> Void = { [weak self] succeeded in
        Task { @MainActor in
          guard let self, !self.stopped else { return }
          self.finishedDirections += 1
          if !succeeded || self.finishedDirections == 2 { self.stop(gracefully: succeeded) }
        }
      }
      Self.copy(from: remote, to: client, finished: finished)
      Self.forward(bytes, eof: eof, from: client, to: remote, finished: finished)
      deadline?.cancel()
      deadline = nil
    }

    private nonisolated static func copy(
      from source: NWConnection, to destination: NWConnection,
      finished: @escaping @Sendable (Bool) -> Void
    ) {
      source.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { data, _, eof, error in
        guard error == nil, eof || data?.isEmpty == false else {
          finished(false)
          return
        }
        forward(data, eof: eof, from: source, to: destination, finished: finished)
      }
    }

    private nonisolated static func forward(
      _ data: Data?, eof: Bool, from source: NWConnection,
      to destination: NWConnection, finished: @escaping @Sendable (Bool) -> Void
    ) {
      destination.send(
        content: data, contentContext: eof ? .finalMessage : .defaultMessage, isComplete: true,
        completion: .contentProcessed { error in
          if error != nil {
            finished(false)
          } else if eof {
            finished(true)
          } else {
            copy(from: source, to: destination, finished: finished)
          }
        })
    }
  }
#endif
