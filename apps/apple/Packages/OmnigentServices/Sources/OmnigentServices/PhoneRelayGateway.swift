#if os(macOS)
  import Foundation
  import Network
  import OmnigentPlatform

  enum PhoneRelayHandshake {
    case proxy, workspace

    private static let service = "omnigent-phone-relay/1"

    func request(authority: String) -> Data {
      switch self {
      case .proxy:
        return Data("CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n\r\n".utf8)
      case .workspace:
        let path = "/.well-known/omnigent-phone-relay"
        return Data(
          "GET \(path) HTTP/1.1\r\nHost: \(authority)\r\nConnection: Upgrade\r\nUpgrade: \(Self.service)\r\n\r\n"
            .utf8)
      }
    }

    func accepts(_ head: Data) -> Bool {
      guard let response = String(data: head, encoding: .ascii) else { return false }
      let lines = response.components(separatedBy: "\r\n")
      guard let line = lines.first else { return false }
      let fields = line.split(separator: " ", maxSplits: 2)
      guard fields.count >= 2 else { return false }
      switch self {
      case .proxy:
        return ["HTTP/1.0", "HTTP/1.1"].contains(fields[0]) && fields[1] == "200"
      case .workspace:
        guard fields[0] == "HTTP/1.1", fields[1] == "101" else { return false }
        return Self.hasWorkspaceUpgrade(lines.dropFirst())
      }
    }

    private static func hasWorkspaceUpgrade(_ fields: ArraySlice<String>) -> Bool {
      var upgrades: [String] = []
      var includesUpgrade = false
      for field in fields {
        let parts = field.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let value = parts[1].trimmingCharacters(in: .whitespaces).lowercased()
        switch parts[0].lowercased() {
        case "upgrade": upgrades.append(value)
        case "connection":
          includesUpgrade =
            includesUpgrade
            || value.split(separator: ",").contains {
              $0.trimmingCharacters(in: .whitespaces) == "upgrade"
            }
        default: continue
        }
      }
      return upgrades == [Self.service] && includesUpgrade
    }
  }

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
    static func open(
      _ connection: NWConnection, authority: String, handshake: PhoneRelayHandshake = .proxy
    ) async throws {
      let request = handshake.request(authority: authority)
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
          guard end.upperBound == head.endIndex, handshake.accepts(head[..<end.lowerBound]) else {
            throw RelayError.gatewayDenied
          }
          return
        }
      }
      throw RelayError.gatewayDenied
    }

  }
#endif
