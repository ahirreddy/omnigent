public import Foundation
public import Observation
import OmnigentDeepLinks

/// A host’s verified server identity and the local SSH destination used to reach it.
nonisolated public struct SSHHostRecord: Codable, Hashable, Identifiable, Sendable {
  /// Server URL, including its mount.
  public let server: String
  /// The server’s host identifier.
  public let hostID: String
  /// The user’s verified SSH alias.
  public var destination: String
  /// The user explicitly allowed local forwarded previews for this host.
  public var trusted: Bool
  /// Identity within the local registry.
  public var id: String { server + "\n" + hostID }
}

/// User-owned grants for forwarded web previews, scoped to a verified server and host.
@Observable public final class TrustedSSHHosts {
  /// App-wide registry shared between windows.
  public static let shared = TrustedSSHHosts()
  /// The confirmed SSH hosts, including ones awaiting a grant.
  public private(set) var records: [SSHHostRecord]
  private let defaults: UserDefaults
  private static let key = "OmnigentVerifiedSSHHosts"

  /// Restores the user’s confirmed hosts and grants.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    records =
      defaults.data(forKey: Self.key).flatMap {
        try? JSONDecoder().decode([SSHHostRecord].self, from: $0)
      } ?? []
  }

  /// The confirmed hosts on the selected server.
  public func records(for server: URL) -> [SSHHostRecord] {
    guard let target = SSHHostConnection.normalized(server) else { return [] }
    return records.filter { $0.server == target }
  }

  /// Records a successful server-specific identity check. Changing the SSH alias expires the original grant.
  public func record(server: URL, hostID: String, destination: String) {
    guard let target = SSHHostConnection.normalized(server),
      hostID.range(of: #"^[0-9a-fA-F]{32}$"#, options: .regularExpression) != nil
    else { return }
    let row = SSHHostRecord(
      server: target, hostID: hostID.lowercased(), destination: destination, trusted: false)
    if let index = records.firstIndex(where: { $0.id == row.id }) {
      guard records[index].destination != destination else { return }
      records[index] = row
    } else {
      records.append(row)
    }
    persist()
  }

  /// Grants or revokes trust for this particular destination.
  public func setTrusted(_ trusted: Bool, for record: SSHHostRecord) {
    guard
      let index = records.firstIndex(where: {
        $0.id == record.id && $0.destination == record.destination
      })
    else { return }
    records[index].trusted = trusted
    persist()
  }

  /// Removes the saved destination and its trust grant.
  public func forget(_ record: SSHHostRecord) {
    records.removeAll { $0.id == record.id && $0.destination == record.destination }
    persist()
  }

  /// Checks a human-selected, already forwarded local preview against the current grant.
  public func permits(_ url: URL, for record: SSHHostRecord) -> Bool {
    guard
      records.contains(where: {
        $0.id == record.id && $0.destination == record.destination && $0.trusted
      }),
      let origin = try? ServerOrigin(url: url), origin.isLoopback,
      url.user == nil, url.password == nil
    else { return false }
    return true
  }

  private func persist() {
    if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.key) }
  }
}
