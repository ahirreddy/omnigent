#if os(macOS)
  public import Foundation
  import Network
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
    @ObservationIgnored private var tunnels: [ObjectIdentifier: PhoneRelayTunnel] = [:]
    private let loopback: Bool

    /// Creates an inactive relay.
    public init() { loopback = false }
    init(loopback: Bool) { self.loopback = loopback }

    isolated deinit { stop() }

    /// Starts a sharing session with a fresh key, revoking any previous session.
    /// - Parameter serverURL: The HTTPS service the phone may reach.
    /// - Throws: A pairing or network error if sharing cannot start.
    public func start(serverURL: URL) throws {
      stop()
      do {
        let name: String
        if loopback {
          name = "relay.local"
        } else {
          guard let host = SCDynamicStoreCopyLocalHostName(nil) as String? else {
            throw RelayError.noLAN
          }
          name = host + ".local"
        }
        let provisional = try PhoneRelayLink(
          serverURL: serverURL, host: name, port: 1, key: PhoneRelayLink.generateKey())
        let target = try PhoneRelayTarget(serverURL, loopback: loopback)
        isStarting = true
        deadline = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(10)) } catch { return }
          self?.fail(RelayError.noLAN)
        }
        if loopback {
          try listen(provisional, target: target, interface: nil)
          return
        }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
          MainActor.assumeIsolated {
            guard let self, let monitor, self.monitor === monitor else { return }
            let interfaces = path.availableInterfaces
            if let previous = self.interface {
              if !interfaces.contains(previous) { self.fail(RelayError.noLAN) }
              return
            }
            guard let index = Self.listenerInterfaceIndex(in: interfaces.map(\.type))
            else {
              self.fail(RelayError.noLAN)
              return
            }
            do { try self.listen(provisional, target: target, interface: interfaces[index]) } catch
            {
              self.fail(error)
            }
          }
        }
        monitor.start(queue: .main)
      } catch {
        fail(error)
        throw error
      }
    }

    static func listenerInterfaceIndex(in available: [NWInterface.InterfaceType]) -> Int? {
      // A VPN can be the preferred internet route while the phone is reachable over Wi-Fi.
      available.firstIndex { $0 == .wifi || $0 == .wiredEthernet }
    }

    /// Closes the listener and every active tunnel and discards the pairing link.
    public func stop() {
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

    private func listen(
      _ provisional: PhoneRelayLink, target: PhoneRelayTarget, interface: NWInterface?
    ) throws {
      let parameters = NWParameters(tls: provisional.tlsOptions(), tcp: NWProtocolTCP.Options())
      parameters.acceptLocalOnly = true
      if let interface {
        parameters.requiredInterface = interface
      } else {
        parameters.requiredInterfaceType = .loopback
      }
      let listener = try NWListener(using: parameters)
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
            do {
              self.link = try PhoneRelayLink(
                serverURL: provisional.serverURL, host: provisional.host, port: port,
                key: provisional.key)
              self.isStarting = false
              self.deadline?.cancel()
              self.deadline = nil
            } catch { self.fail(error) }
          case .waiting(let error), .failed(let error): self.fail(error)
          case .cancelled: self.fail(RelayError.noLAN)
          default: break
          }
        }
      }
      listener.newConnectionHandler = { [weak self, weak listener] client in
        MainActor.assumeIsolated {
          guard let self, let listener, self.listener === listener, self.tunnels.count < 16 else {
            client.cancel()
            return
          }
          self.startTunnel(client, target: target, interface: interface)
        }
      }
      listener.start(queue: .main)
    }

    private func startTunnel(
      _ client: NWConnection, target: PhoneRelayTarget, interface: NWInterface?
    ) {
      let id = ObjectIdentifier(client)
      let tunnel = PhoneRelayTunnel(
        client: client, target: target, interface: interface,
        onRoute: { [weak self] allowed in
          self?.errorMessage = allowed ? nil : RelayError.upstreamRoute.localizedDescription
        }, onStop: { [weak self] in self?.tunnels[id] = nil })
      tunnels[id] = tunnel
      tunnel.start()
    }
  }

  enum RelayError: LocalizedError {
    case noLAN, upstreamRoute, invalidOrigin

    var errorDescription: String? {
      switch self {
      case .noLAN: "Connect this Mac to Wi-Fi or Ethernet and turn on phone sharing again."
      case .upstreamRoute:
        """
        Your phone reached this Mac. Sharing couldn’t reach the server over this interface. \
        If your workspace requires VPN, connect the phone to its workspace VPN, \
        then click Stop Sharing and scan the direct pairing code.
        """
      case .invalidOrigin: "Choose an HTTPS server with a valid host and port."
      }
    }
  }

  struct PhoneRelayTarget {
    let host: NWEndpoint.Host
    let port: NWEndpoint.Port
    let authority: String

    init(_ url: URL, loopback: Bool = false) throws {
      guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
        parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
        var hostname = url.host()?.lowercased(), !hostname.isEmpty,
        let number = UInt16(exactly: parts.port ?? 443), number > 0,
        let port = NWEndpoint.Port(rawValue: number)
      else { throw RelayError.invalidOrigin }
      if hostname.hasPrefix("["), hostname.hasSuffix("]") {
        hostname = String(hostname.dropFirst().dropLast())
      }
      authority = (hostname.contains(":") ? "[\(hostname)]" : hostname) + ":\(number)"
      host = loopback ? .ipv4(.loopback) : NWEndpoint.Host(hostname)
      self.port = port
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
