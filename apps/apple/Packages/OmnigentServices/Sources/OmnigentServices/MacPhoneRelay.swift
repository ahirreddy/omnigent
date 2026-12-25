#if os(macOS)
  import Darwin
  public import Foundation
  import Network
  public import Observation
  public import OmnigentCoreFFI
  public import OmnigentPlatform
  import Synchronization
  import SystemConfiguration
  /// Shares a single HTTPS origin with a paired phone while Settings has sharing enabled.
  @Observable @MainActor public final class MacPhoneRelay {
    /// The scannable pairing link for the active listener.
    public private(set) var link: PhoneRelayLink?
    /// A sharing failure to display in Settings.
    public private(set) var errorMessage: String?
    /// Whether sharing is waiting for a LAN interface or listener.
    public private(set) var isStarting = false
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
        (self.authorize, self.sandbox, self.available, self.handle) = (
          authorize, sandbox, available, handle
        )
      }
    }
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var interface: NWInterface?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var policyWatch: Task<Void, Never>?
    @ObservationIgnored private var tunnels: [ObjectIdentifier: PhoneRelayTunnel] = [:]
    @ObservationIgnored private var workspace: Workspace?
    @ObservationIgnored private var exchanges:
      [ObjectIdentifier: (NWConnection, Task<Void, Never>)] = [:]
    private let loopback: Bool
    private let gatewayPolicy: (String) throws -> PhoneRelayGateway?
    /// Creates an inactive relay.
    public convenience init() { self.init(loopback: false) }
    init(
      loopback: Bool,
      gatewayPolicy: @escaping (String) throws -> PhoneRelayGateway? = {
        try PhoneRelayGateway.managed(for: $0)
      }
    ) { (self.loopback, self.gatewayPolicy) = (loopback, gatewayPolicy) }
    isolated deinit { stop() }
    /// Starts a sharing session with a fresh key, revoking any previous session.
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
          if (try? await Task.sleep(for: .seconds(10))) != nil { self?.fail(RelayError.noLAN) }
        }
        if loopback {
          try listen(serverURL, target: target, interface: nil)
        } else {
          listenOnLAN(serverURL, target: target)
        }
      } catch {
        fail(error)
        throw error
      }
    }
    /// Closes the listener and every active tunnel and discards the pairing link.
    public func stop() {
      policyWatch?.cancel()
      deadline?.cancel()
      monitor?.pathUpdateHandler = nil
      monitor?.cancel()
      listener?.newConnectionHandler = nil
      listener?.stateUpdateHandler = nil
      listener?.cancel()
      (policyWatch, deadline, monitor, listener, interface, workspace) = (
        nil, nil, nil, nil, nil, nil
      )
      for (connection, task) in exchanges.values {
        connection.forceCancel()
        task.cancel()
      }
      exchanges.removeAll()
      let active = tunnels.values
      tunnels.removeAll()
      for tunnel in active { tunnel.stop() }
      (link, errorMessage, isStarting) = (nil, nil, false)
    }
    private func catching(_ body: () throws -> Void) { do { try body() } catch { fail(error) } }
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
            if let link = self.link { self.catching { try self.publish(link, port: link.port) } }
            return
          }
          // A VPN can be the preferred internet route while the phone is reachable over Wi-Fi.
          guard
            let chosen = interfaces.first(where: { $0.type == .wifi || $0.type == .wiredEthernet })
          else {
            self.fail(RelayError.noLAN)
            return
          }
          self.catching { try self.listen(serverURL, target: target, interface: chosen) }
        }
      }
      monitor.start(queue: .main)
    }
    private func fail(_ error: any Error) {
      stop()
      errorMessage = error.localizedDescription
    }
    private func watchGateway(_ target: PhoneRelayTarget) {
      policyWatch = Task { [weak self] in
        while !Task.isCancelled {
          guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
          do {
            if self?.workspace?.available() == false { throw RelayError.signedOut }
            if try target.gatewayIsCurrent() { continue }
            self?.fail(RelayError.gatewayChanged)
          } catch { self?.fail(error) }
          return
        }
      }
    }
    private static func makeListener(for provisional: PhoneRelayLink, interface: NWInterface?)
      throws -> NWListener
    {
      let nearbyID = provisional.nearbyID
      let parameters = NWParameters(tls: provisional.tlsOptions(), tcp: NWProtocolTCP.Options())
      parameters.acceptLocalOnly = true
      if nearbyID != nil {
        // Pinning the Wi-Fi adapter by name excludes the peer-to-peer interface.
        (parameters.requiredInterfaceType, parameters.includePeerToPeer) = (.wifi, true)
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
    private func listen(_ serverURL: URL, target: PhoneRelayTarget, interface: NWInterface?) throws
    {
      let host = try interface.map { try Self.pairingHost(on: $0.name) } ?? "relay.local"
      let nearbyID = workspace != nil && interface?.type == .wifi ? UUID() : nil
      let provisional = try PhoneRelayLink(
        serverURL: serverURL, host: host, port: 1, key: PhoneRelayLink.generateKey(),
        sharesAccount: workspace != nil, nearbyID: nearbyID)
      let listener = try Self.makeListener(for: provisional, interface: interface)
      (self.listener, self.interface) = (listener, interface)
      listener.stateUpdateHandler = { [weak self, weak listener] state in
        MainActor.assumeIsolated {
          guard let self, let listener, self.listener === listener else { return }
          switch state {
          case .ready:
            guard let port = listener.port?.rawValue else {
              self.fail(RelayError.noLAN)
              return
            }
            self.catching { try self.publish(provisional, port: port) }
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
      exchanges[id] = (
        client,
        Task { [weak self] in
          await exchange.serve()
          client.cancel()
          self?.exchanges[id] = nil
        }
      )
    }
    private func startTunnel(_ client: NWConnection, target: PhoneRelayTarget) {
      let id = ObjectIdentifier(client)
      let tunnel = PhoneRelayTunnel(
        client: client, target: target,
        onRoute: { [weak self] in self?.errorMessage = $0?.localizedDescription },
        onStop: { [weak self] in self?.tunnels[id] = nil })
      tunnels[id] = tunnel
      tunnel.start()
    }
    private func publish(_ provisional: PhoneRelayLink, port: UInt16) throws {
      let host = try interface.map { try Self.pairingHost(on: $0.name) } ?? provisional.host
      guard link?.host != host || link?.port != port else { return }
      link = try PhoneRelayLink(
        serverURL: provisional.serverURL, host: host, port: port, key: provisional.key,
        sharesAccount: provisional.sharesAccount, nearbyID: provisional.nearbyID)
      deadline?.cancel()
      (isStarting, deadline) = (false, nil)
    }
    private static func pairingHost(on interface: String) throws -> String {
      let addresses = [kSCEntNetIPv4, kSCEntNetIPv6].flatMap { family -> [String] in
        let key = SCDynamicStoreKeyCreateNetworkInterfaceEntity(
          nil, kSCDynamicStoreDomainState, interface as CFString, family)
        return (SCDynamicStoreCopyValue(nil, key) as? [String: Any])?["Addresses"] as? [String]
          ?? []
      }
      if let address = PhoneRelayLink.preferredLANAddress(in: addresses) { return address }
      guard let name = SCDynamicStoreCopyLocalHostName(nil) as String? else {
        throw RelayError.noLAN
      }
      return name + ".local"
    }
  }
  enum RelayError: LocalizedError, Equatable {
    case noLAN, serverUnreachable, invalidOrigin, invalidGateway, gatewayDenied, gatewayChanged,
      signedOut, managedWorkspace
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
    func gatewayIsCurrent() throws -> Bool { try gatewayPolicy(origin) == gateway }
    func connection() -> NWConnection {
      gateway.map { NWConnection(to: $0.endpoint, using: .tls) }
        // The LAN binding belongs to the phone listener. macOS routes this connection to the server.
        ?? NWConnection(host: host, port: port, using: .tcp)
    }
    init(
      _ url: URL, loopback: Bool = false,
      gatewayPolicy: @escaping (String) throws -> PhoneRelayGateway? = {
        try PhoneRelayGateway.managed(for: $0)
      }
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
      (self.hostname, self.port, self.origin, self.gatewayPolicy) = (
        hostname, port, origin, gatewayPolicy
      )
      authority = (hostname.contains(":") ? "[\(hostname)]" : hostname) + ":\(number)"
      host = loopback ? .ipv4(.loopback) : NWEndpoint.Host(hostname)
      gateway = try gatewayPolicy(origin)
    }
    func permits(head: Data) -> Bool {
      guard let text = String(data: head, encoding: .ascii) else { return false }
      let lines = text.components(separatedBy: "\r\n")
      guard let request = lines.first?.components(separatedBy: " "), request.count == 3,
        request[0] == "CONNECT", request[1].lowercased() == authority, request[2] == "HTTP/1.1"
      else { return false }
      var hasHost = false
      for field in lines.dropFirst() {
        guard let colon = field.firstIndex(of: ":"), colon != field.startIndex else { return false }
        let (name, value) = (field[..<colon], field[field.index(after: colon)...])
        guard
          name.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
              || "!#$%&'*+-.^_\u{60}|~".utf8.contains($0)
          }), value.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) })
        else { return false }
        switch name.lowercased() {
        case "host":
          guard !hasHost, value.trimmingCharacters(in: .whitespaces).lowercased() == authority
          else { return false }
          hasHost = true
        case "content-length", "transfer-encoding", "proxy-authorization", "authorization":
          return false
        default: break
        }
      }
      return hasHost
    }
  }
  enum PhoneRelayClientHello {
    enum Result: Equatable {
      case readThrough(Int)
      case allowed, denied
    }
    static func inspect(_ data: Data, hostname: String) -> Result {
      let bytes = Array(data)
      var (offset, handshake) = (0, [UInt8]())
      // A normal ClientHello spans one or two records. Bound both storage and parsing work.
      for _ in 0..<32 {
        guard bytes.count >= offset + 5 else { return .readThrough(offset + 5) }
        let length = readBigEndianUInt(bytes[(offset + 3)..<(offset + 5)])
        guard bytes[offset] == 22, bytes[offset + 1] == 3, bytes[offset + 2] <= 3,
          (1...16_384).contains(length), handshake.count + length <= 65_535
        else { return .denied }
        let end = offset + 5 + length
        guard bytes.count >= end else { return .readThrough(end) }
        handshake.append(contentsOf: bytes[(offset + 5)..<end])
        offset = end
        guard handshake.first == 1 else { return .denied }
        if handshake.count < 4 { continue }
        let size = 4 + readBigEndianUInt(handshake[1..<4])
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
        vector(&fields, width: 1) != nil, var extensions = vector(&fields, width: 2), fields.isEmpty
      else { return false }
      var found = false
      while !extensions.isEmpty {
        guard let type = number(&extensions, width: 2), var value = vector(&extensions, width: 2)
        else { return false }
        if type == 0 {
          guard !found, var names = vector(&value, width: 2), value.isEmpty, names.popFirst() == 0,
            let name = vector(&names, width: 2), names.isEmpty,
            String(bytes: name, encoding: .ascii)?.lowercased() == hostname
          else { return false }
          found = true
        }
      }
      return found
    }
    private static func number(_ bytes: inout ArraySlice<UInt8>, width: Int) -> Int? {
      guard bytes.count >= width else { return nil }
      defer { bytes = bytes.dropFirst(width) }
      return readBigEndianUInt(bytes.prefix(width))
    }
    private static func vector(_ bytes: inout ArraySlice<UInt8>, width: Int) -> ArraySlice<UInt8>? {
      guard let size = number(&bytes, width: width), bytes.count >= size else { return nil }
      defer { bytes = bytes.dropFirst(size) }
      return bytes.prefix(size)
    }
  }
  struct PhoneRelayGateway: Equatable {
    static let preference = "phoneRelayHTTPSProxies"
    let endpoint: NWEndpoint
    static func managed(for origin: String, defaults: UserDefaults = .standard) throws -> Self? {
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
    static func open(_ connection: NWConnection, authority: String) async throws {
      try await connection.sendAsync(
        Data("CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n\r\n".utf8))
      var head = Data()
      while head.count < 8192 {
        head.append(
          try await connection.receiveChunk(
            maximumLength: 8192 - head.count, onEOF: RelayError.gatewayDenied))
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
      guard let line = String(data: head, encoding: .ascii)?.components(separatedBy: "\r\n").first
      else { return false }
      let fields = line.split(separator: " ", maxSplits: 2)
      return fields.count >= 2 && ["HTTP/1.0", "HTTP/1.1"].contains(fields[0]) && fields[1] == "200"
    }
  }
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
      onRoute: @escaping @MainActor (RelayError?) -> Void, onStop: @escaping @MainActor () -> Void
    ) { (self.client, self.target, self.onRoute, self.onStop) = (client, target, onRoute, onStop) }
    func start() {
      deadline = Task { [weak self] in
        guard (try? await Task.sleep(for: .seconds(10))) != nil, let self else { return }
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
      deadline?.cancel()
      (stopped, deadline) = (true, nil)
      if gracefully { client.cancel() } else { client.forceCancel() }
      upstream?.forceCancel()
      onStop()
    }
    private var connectionError: RelayError {
      target.gateway == nil ? .serverUnreachable : .gatewayDenied
    }
    private func receiveClient(
      min: Int, max: Int,
      onData: @escaping @Sendable @MainActor (PhoneRelayTunnel, Data, Bool) -> Void
    ) {
      client.receive(minimumIncompleteLength: min, maximumLength: max) {
        [weak self] data, _, eof, error in
        Task { @MainActor in
          guard let self, !self.stopped else { return }
          guard error == nil, let data, !data.isEmpty else {
            self.stop()
            return
          }
          onData(self, data, eof)
        }
      }
    }
    private func readHead() {
      receiveClient(min: 1, max: Self.maxHead - head.count) { tunnel, data, eof in
        let searchStart = max(0, tunnel.head.count - 3)
        tunnel.head.append(data)
        if let separator = tunnel.head.range(
          of: Data("\r\n\r\n".utf8), in: searchStart..<tunnel.head.count)
        {
          guard tunnel.target.permits(head: tunnel.head[..<separator.lowerBound]) else {
            tunnel.reject("403 Forbidden")
            return
          }
          let earlyBytes = Data(tunnel.head[separator.upperBound...])
          tunnel.head = Data()
          tunnel.connect(earlyBytes, eof: eof)
        } else if tunnel.head.count == Self.maxHead || eof {
          tunnel.reject("400 Bad Request")
        } else {
          tunnel.readHead()
        }
      }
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
          switch state {
          case .ready: await self.acceptUpstream(remote, earlyBytes: earlyBytes, eof: eof)
          case .waiting: if self.deadline == nil { self.stop() }
          case .failed:
            self.onRoute(self.connectionError)
            if self.sentConnectResponse { self.stop() } else { self.reject("502 Bad Gateway") }
          default: break
          }
        }
      }
      remote.start(queue: Self.queue)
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
      case .denied: stop()
      case .allowed: startCopying(bytes, eof: eof, remote: remote)
      case .readThrough(let count):
        guard !eof else {
          stop()
          return
        }
        let remaining = count - bytes.count
        receiveClient(min: remaining, max: remaining) { tunnel, more, ended in
          tunnel.verifyServerName(bytes + more, eof: ended, remote: remote)
        }
      }
    }
    private func startCopying(_ bytes: Data, eof: Bool, remote: NWConnection) {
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
      _ data: Data?, eof: Bool, from source: NWConnection, to destination: NWConnection,
      finished: @escaping @Sendable (Bool) -> Void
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
  @MainActor struct MacWorkspaceExchange {
    private typealias Channel = PairedWorkspaceChannel
    let client: NWConnection
    let serverURL: URL
    let workspace: MacPhoneRelay.Workspace
    let target: PhoneRelayTarget
    private func check() throws {
      try Task.checkCancellation()
      guard workspace.available() else { throw RelayError.signedOut }
      guard try target.gatewayIsCurrent() else { throw RelayError.gatewayChanged }
    }
    private func cancelAfter(_ timeout: Duration) -> Task<Void, Never> {
      afterDelay(timeout) { [client] in client.forceCancel() }
    }
    private func readFrame(limit: Int = Channel.requestLimit) async throws -> PairedTransportFrame {
      try await Channel.read(PairedTransportFrame.self, from: client, limit: limit)
    }
    func serve() async {
      let deadline = cancelAfter(.seconds(30))
      defer { deadline.cancel() }
      do {
        let request = try await Channel.read(
          PairedWorkspaceRequest.self, from: client, limit: Channel.requestLimit)
        try check()
        switch request {
        case .sandboxChrome(let sessionID):
          guard let sandbox = workspace.sandbox else {
            try await write(.rejected(status: 403))
            return
          }
          deadline.cancel()
          let frames = MacWorkspaceFrames(requiresFileScope: false)
          let socket = sandbox.chrome.start(
            sessionID: sessionID, accountID: sandbox.accountID, sink: frames)
          try await pump(kind: .socket, stream: nil, socket: socket, frames: frames, held: false)
        case .transport(let command):
          do { try await run(command, received: { deadline.cancel() }) } catch {
            try check()
            try await write(.failure("The Mac could not complete this workspace request."))
          }
        default:
          let reply = await workspace.handle(request)
          try check()
          try await Channel.write(reply, to: client, limit: Channel.replyLimit)
        }
      } catch {
        // An invalid frame, closed channel or policy change terminates this peer.
        client.forceCancel()
      }
    }
    private func run(_ command: PairedTransportRequest, received: () -> Void) async throws {
      guard let authorize = workspace.authorize else { throw RelayError.signedOut }
      var request = try command.unsignedRequest(serverURL: serverURL)
      if let length = command.bodyLength, length > 0 { request.body = try await readBody(length) }
      try check()
      let authorized: HttpRequest
      do { authorized = try await authorize(command.kind, request) } catch CoreError.Session(
        .forbidden, _, _, false, false)
      {
        try check()
        if command.kind == .socket {
          try await write(.rejected(status: 403))
        } else {
          try await write(.response(status: 403, headers: []))
          try check()
          try await write(.finished)
        }
        return
      }
      try check()
      received()
      let frames = MacWorkspaceFrames(requiresFileScope: command.readsWorkspaceFiles(on: serverURL))
      let stream =
        command.kind == .socket
        ? nil : try URLSessionEventStreamTransport().startStream(request: authorized, sink: frames)
      let socket =
        command.kind == .socket
        ? try URLSessionWebSocketTransport().startSocket(request: authorized, sink: frames) : nil
      try await pump(
        kind: command.kind, stream: stream, socket: socket, frames: frames,
        held: URLSessionHttpTransport.isHeldForTheUser(authorized))
    }
    private func readBody(_ length: Int) async throws -> Data {
      var data = Data()
      while data.count < length {
        let part = try await readFrame()
        try check()
        guard case .bytes(let bytes) = part, !bytes.isEmpty,
          bytes.count <= min(length - data.count, Channel.chunkLimit)
        else { throw PairedTransportError.invalidFrame }
        data.append(bytes)
      }
      guard case .finished = try await readFrame() else { throw PairedTransportError.invalidFrame }
      return data
    }
    private func pump(
      kind: PairedTransportRequest.Kind, stream: (any StreamHandle)?,
      socket: (any WebSocketHandle)?, frames: MacWorkspaceFrames, held: Bool
    ) async throws {
      let opening = cancelAfter(.seconds(held ? URLSessionHttpTransport.heldRequestTimeout : 30))
      defer { opening.cancel() }
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await forwardUpstream(frames, kind: kind, opening: opening) }
        group.addTask { try await receiveFromPhone(socket) }
        defer {
          group.cancelAll()
          frames.stop()
          stream?.cancel()
          socket?.close(code: 1001, reason: "")
          client.cancel()
        }
        try await group.next()
      }
    }
    private func forwardUpstream(
      _ frames: MacWorkspaceFrames, kind: PairedTransportRequest.Kind, opening: Task<Void, Never>
    ) async throws {
      var bodySize = 0
      for await frame in frames.stream {
        try check()
        if kind != .http { opening.cancel() }
        if kind == .http, case .bytes(let bytes) = frame {
          bodySize += bytes.count
          guard bodySize <= Channel.httpBodyLimit else {
            try await write(.failure("The reply exceeds the shared workspace size limit."))
            return
          }
        }
        try await write(frame)
        frames.acceptNext()
      }
    }
    func write(_ frame: PairedTransportFrame) async throws {
      let deadline = cancelAfter(.seconds(30))
      defer { deadline.cancel() }
      try await Channel.write(frame, to: client, limit: Channel.transportLimit)
    }
    private func receiveFromPhone(_ socket: (any WebSocketHandle)?) async throws {
      let maxSize = URLSessionWebSocketTransport.maximumMessageSize
      while true {
        let frame = try await readFrame(limit: socket == nil ? 1 : Channel.transportLimit)
        try check()
        guard let socket else { throw PairedTransportError.invalidFrame }
        switch frame {
        case .text(let text):
          guard text.value.utf8.count <= maxSize else { throw Channel.ChannelError.size }
          try await socket.sendText(text: text.value)
        case .binary(let bytes):
          guard bytes.count <= maxSize else { throw Channel.ChannelError.size }
          try await socket.sendBinary(bytes: bytes)
        case .closed(let code, let reason):
          let validCode =
            (1000...1003).contains(code) || (1007...1014).contains(code)
            || (3000...4999).contains(code)
          guard validCode, reason.utf8.count <= 123 else { throw PairedTransportError.invalidFrame }
          socket.close(code: code, reason: reason)
          return
        default: throw PairedTransportError.invalidFrame
        }
      }
    }
  }
  private final class MacWorkspaceFrames: ByteSinkReceiving, MessageSinkReceiving, Sendable {
    let stream: AsyncStream<PairedTransportFrame>
    private let continuation: AsyncStream<PairedTransportFrame>.Continuation
    private let credit = DispatchSemaphore(value: 1)
    private let stopped = Mutex(false)
    private let requiresFileScope: Bool
    private var isStopped: Bool { stopped.withLock { $0 } }
    init(requiresFileScope: Bool) {
      self.requiresFileScope = requiresFileScope
      (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(1))
    }
    func stop() {
      stopped.withLock { $0 = true }
      continuation.finish()
      credit.signal()
    }
    func acceptNext() { credit.signal() }
    private func put(_ frame: PairedTransportFrame) {
      guard !isStopped else { return }
      credit.wait()
      guard !isStopped else { return }
      continuation.yield(frame)
    }
    func response(status: UInt16, headers: [HttpHeader]) {
      if requiresFileScope, (200..<300).contains(status),
        headers.filter({ $0.name.lowercased() == "x-omnigent-file-scope" }).map(\.value)
          != ["workspace"]
      {
        put(.failure("The server could not confirm that the file is inside this workspace."))
        stop()
        return
      }
      put(.response(status: status, headers: PairedTransportHeader.response(headers)))
    }
    func chunk(bytes: Data) {
      var offset = bytes.startIndex
      while offset < bytes.endIndex, !isStopped {
        let end = min(bytes.endIndex, offset + PairedWorkspaceChannel.chunkLimit)
        put(.bytes(bytes.subdata(in: offset..<end)))
        offset = end
      }
    }
    func finish(failure: ConnectionFailure?) {
      put(failure.map { .failure(Self.message(for: $0)) } ?? .finished)
      continuation.finish()
    }
    func opened() { put(.opened) }
    func message(message: SocketMessage) {
      switch message {
      case .text(let text): put(.text(text))
      case .binary(let bytes): put(.binary(bytes))
      }
    }
    func ended(end: SocketEnd) {
      switch end {
      case .closed(let code, let reason): put(.closed(code: code, reason: reason))
      case .handshakeRejected(let status): put(.rejected(status: status))
      case .failed(let failure): put(.failure(Self.message(for: failure)))
      }
      continuation.finish()
    }
    private static func message(for failure: ConnectionFailure) -> String {
      switch failure {
      case .authenticationRequired: "The server requires the Mac to sign in again."
      case .timeout: "The shared workspace request timed out."
      case .tls: "The Mac could not establish a secure connection to this server."
      case .offline: "The Mac lost its connection to the shared workspace."
      case .cancelled: "The shared workspace request was cancelled."
      case .other: "The shared workspace connection failed."
      }
    }
  }
  /// Launches a private Chrome viewer through the Mac user’s sandbox CLI.
  public final class MacSandboxChrome: SandboxChromeTransport {
    /// The provider that the local executable can manage.
    public var provider: String { executable.lastPathComponent }
    let executable: URL
    let resolve: @Sendable (String, String) async throws -> String?
    init(executable: URL, resolve: @escaping @Sendable (String, String) async throws -> String?) {
      (self.executable, self.resolve) = (executable, resolve)
    }
    /// Available to the standalone Mac build when the local CLI is installed.
    public static func installed(core: ClientCore) -> Self? {
      MacSandboxCLI.executable.map { executable in
        Self(executable: executable) {
          try await core.sandboxChromeHost(
            sessionId: $0, accountId: $1, provider: executable.lastPathComponent)
        }
      }
    }
    /// The shared driver sends only Chrome viewer messages, never workspace headers.
    public func openSandboxChrome(sessionId: String, accountId: String, sink: MessageSink)
      throws(TransportError) -> any WebSocketHandle
    { start(sessionID: sessionId, accountID: accountId, sink: sink) }
    func start(sessionID: String, accountID: String, sink: any MessageSinkReceiving)
      -> any WebSocketHandle
    {
      let socket = SandboxChromeSocket()
      Task {
        do {
          guard let name = try await resolve(sessionID, accountID) else {
            socket.end(4462, sink: sink)
            return
          }
          DispatchQueue.global(qos: .userInitiated).async { [executable] in
            socket.run(executable: executable, name: name, sink: sink)
          }
        } catch { socket.end(4462, sink: sink) }
      }
      return socket
    }
  }
  private final class SandboxChromeSocket: WebSocketHandle {
    private struct State {
      var stopped = false
      var process: Process?
      var input: FileHandle?
    }
    private struct Status: Decodable {
      let name: String
      let state: String
    }
    private let state = Mutex(State())
    private let writer = DispatchQueue(label: "ai.omnigent.sandbox.input", qos: .userInitiated)
    private static let command = #"""
      runner=$(readlink -f "$(command -v omnigent)") || exit 1
      exec "$(dirname "$runner")/python3" -I -B -c "$1"
      """#
    func run(executable: URL, name: String, sink: any MessageSinkReceiving) {
      var failure: UInt16 = 4461
      do {
        guard try active(executable, name: name) else {
          failure = 4462
          throw CancellationError()
        }
        failure = 4460
        guard let url = Bundle.module.url(forResource: "sandbox_chrome", withExtension: "py") else {
          throw CancellationError()
        }
        let script = try String(contentsOf: url, encoding: .utf8)
        failure = 4463
        let (input, output) = (Pipe(), Pipe())
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
          throw CancellationError()
        }
        let process = try launch(
          executable, ["ssh", "--quiet", name, "--", "sh", "-c", Self.command, "chrome", script],
          input: input, output: output)
        let deadline = timeout(process, seconds: 25)
        defer { deadline.cancel() }
        var opened = false
        while !state.withLock({ $0.stopped }) {
          let frame = try SandboxChromeFrame.read(from: output.fileHandleForReading)
          if case .closed(let code) = frame {
            end(code, sink: sink)
            return
          }
          if !opened {
            deadline.cancel()
            (opened, failure) = (true, 1006)
            sink.opened()
          }
          if case .message(let message) = frame { sink.message(message: message) }
        }
      } catch { end(failure, sink: sink) }
    }
    private func active(_ executable: URL, name: String) throws -> Bool {
      let output = Pipe()
      let process = try launch(
        executable, ["status", "--quiet", name, "--json"], input: nil, output: output)
      let deadline = timeout(process, seconds: 10)
      defer { deadline.cancel() }
      let data = try output.fileHandleForReading.readToEnd() ?? Data()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw TransportError.Offline(message: "Sandbox status failed.")
      }
      let host = try MacSandboxCLI.decodeStatus(Status.self, from: data, executable: executable)
      return host.name == name && host.state == "ACTIVE"
    }
    private func launch(_ executable: URL, _ arguments: [String], input: Pipe?, output: Pipe)
      throws -> Process
    {
      let process = Process()
      (process.executableURL, process.arguments, process.standardOutput, process.standardError) = (
        executable, arguments, output, FileHandle.nullDevice
      )
      process.standardInput = input.map { $0 as Any } ?? FileHandle.nullDevice
      guard !state.withLock({ $0.stopped }) else { throw CancellationError() }
      try process.run()
      let cancelled = state.withLock { state -> Bool in
        if state.stopped { return true }
        (state.process, state.input) = (process, input?.fileHandleForWriting)
        return false
      }
      if cancelled {
        if process.isRunning { process.terminate() }
        throw CancellationError()
      }
      return process
    }
    private func timeout(_ process: Process, seconds: Int) -> DispatchWorkItem {
      let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
      DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(seconds), execute: deadline)
      return deadline
    }
    func end(_ code: UInt16, sink: any MessageSinkReceiving) {
      if stop() { sink.ended(end: .closed(code: code, reason: "")) }
    }
    func close(code: UInt16, reason: String) { _ = stop() }
    private func stop() -> Bool {
      let previous = state.withLock { state -> State in
        defer { state = State(stopped: true) }
        return state
      }
      if let process = previous.process {
        writer.async {
          do { try previous.input?.close() } catch { if process.isRunning { process.terminate() } }
        }
        _ = timeout(process, seconds: previous.input == nil ? 0 : 2)
      }
      return !previous.stopped
    }
    func sendText(text: String) async throws(TransportError) {
      let bytes = try SandboxChromeFrame.control(text)
      let sent = await withCheckedContinuation { continuation in
        writer.async { [self] in
          let ok =
            state.withLock { $0.input }.map { (try? $0.write(contentsOf: bytes)) != nil } ?? false
          continuation.resume(returning: ok)
        }
      }
      guard sent else { throw .Offline(message: "The sandbox viewer disconnected.") }
    }
    func sendBinary(bytes: Data) throws(TransportError) {
      throw .Other(message: "Chrome accepts text controls only.")
    }
  }
  enum SandboxChromeFrame {
    case message(SocketMessage)
    case closed(UInt16)
    private static let invalid = TransportError.Other(message: "Invalid sandbox viewer frame.")
    static func control(_ text: String) throws(TransportError) -> Data {
      let utf8 = Data(text.utf8)
      guard !utf8.isEmpty, utf8.count <= 1024 * 1024 else { throw invalid }
      return bigEndianBytes(UInt32(utf8.count)) + utf8
    }
    static func read(from output: FileHandle) throws -> Self {
      let header = try read(5, from: output)
      let length = readBigEndianUInt(header.dropFirst())
      guard length > 0, length <= URLSessionWebSocketTransport.maximumMessageSize else {
        throw invalid
      }
      let bytes = try read(length, from: output)
      switch header.first {
      case 84:
        guard let text = String(data: bytes, encoding: .utf8) else { throw invalid }
        return .message(.text(text: text))
      case 66: return .message(.binary(bytes: bytes))
      case 67 where length == 2:
        return .closed(UInt16(truncatingIfNeeded: readBigEndianUInt(bytes)))
      default: throw invalid
      }
    }
    private static func read(_ length: Int, from output: FileHandle) throws -> Data {
      var data = Data()
      data.reserveCapacity(length)
      while data.count < length {
        guard let next = try output.read(upToCount: length - data.count), !next.isEmpty else {
          throw invalid
        }
        data.append(next)
      }
      return data
    }
  }
#endif
