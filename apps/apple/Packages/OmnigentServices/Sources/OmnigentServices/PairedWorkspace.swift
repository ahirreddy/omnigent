import Foundation
import Network
import OmnigentPlatform

/// Operations on the Mac workspace that owns this pairing.
public enum PairedWorkspaceRequest: Codable, Sendable {
  case identity
  case transport(PairedTransportRequest)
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
  static let requestLimit = 128 * 1024
  static let chunkLimit = 64 * 1024
  static let transportLimit = 12 * 1024 * 1024
  static let httpBodyLimit = 64 * 1024 * 1024
  static let replyLimit = 8 * 1024 * 1024
  static let queue = DispatchQueue(label: "ai.omnigent.paired-workspace", qos: .userInitiated)

  static func exchange(
    _ request: PairedWorkspaceRequest, link: PhoneRelayLink, host: NWEndpoint.Host
  ) async throws -> PairedWorkspaceReply {
    let connection = try connect(through: link, host: host)
    return try await withTaskCancellationHandler {
      defer { connection.cancel() }
      let deadline = Task {
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        connection.forceCancel()
      }
      defer { deadline.cancel() }
      try Task.checkCancellation()
      try await write(request, to: connection, limit: requestLimit)
      return try await read(PairedWorkspaceReply.self, from: connection, limit: replyLimit)
    } onCancel: {
      connection.forceCancel()
    }
  }

  static func connect(through link: PhoneRelayLink, host: NWEndpoint.Host? = nil) throws
    -> NWConnection
  {
    guard link.sharesAccount, let port = NWEndpoint.Port(rawValue: link.port) else {
      throw ChannelError.closed
    }
    let parameters = NWParameters(tls: link.tlsOptions(), tcp: NWProtocolTCP.Options())
    parameters.prohibitedInterfaceTypes = [.cellular]
    let connection = NWConnection(host: host ?? .init(link.host), port: port, using: parameters)
    connection.stateUpdateHandler = { [weak connection] state in
      switch state {
      case .waiting, .failed: connection?.forceCancel()
      default: break
      }
    }
    connection.start(queue: queue)
    return connection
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

  enum ChannelError: LocalizedError {
    case closed, size
    var errorDescription: String? {
      switch self {
      case .closed: "The Mac sharing connection closed."
      case .size: "The workspace response exceeds the sharing limit."
      }
    }
  }
}
