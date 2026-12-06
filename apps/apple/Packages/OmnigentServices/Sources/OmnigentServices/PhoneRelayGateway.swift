#if os(macOS)
  import Foundation
  import Network
  import OmnigentPlatform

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
#endif
