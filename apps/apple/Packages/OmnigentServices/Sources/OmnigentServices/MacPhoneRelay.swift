#if os(macOS)
  public import Foundation
  import Network
  public import OmnigentCoreFFI
  public import Observation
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
    fileprivate func publish(_ provisional: PhoneRelayLink, port: UInt16) throws {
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

    fileprivate static func pairingHost(on interface: String) throws -> String {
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
#endif
