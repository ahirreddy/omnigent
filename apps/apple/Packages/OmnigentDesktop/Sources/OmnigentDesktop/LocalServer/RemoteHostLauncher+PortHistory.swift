public import Foundation

private nonisolated struct MappingCache: Decodable {
  let instances: [String: [String: Entry]]
  struct Entry: Decodable {
    let localPort: UInt16?
    let decidedAt: String?
  }
}

extension RemoteHostLauncher {
  /// A previous port assignment for a remote service.
  nonisolated public struct PortMapping: Sendable {
    /// Port on this Mac.
    public let local: UInt16
    /// Port on the host.
    public let remote: UInt16
    fileprivate let date: String?
  }

  /// A provider's on-disk record of earlier port mappings.
  nonisolated public struct PortHistory: Decodable, Sendable {
    let relativePath: String
    let defaultKey: String
    let namedPrefix: String

    var isValid: Bool {
      !relativePath.isEmpty && !relativePath.hasPrefix("/")
        && !relativePath.split(separator: "/").contains("..")
        && !defaultKey.isEmpty && !namedPrefix.isEmpty
    }

    /// Returns the selected instance's saved mappings, newest first.
    @concurrent public func mappings(
      for name: String, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws
      -> [PortMapping]
    {
      let data: Data
      do { data = try Data(contentsOf: home.appending(path: relativePath)) } catch CocoaError
        .fileReadNoSuchFile
      { return [] }
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      let cache = try decoder.decode(MappingCache.self, from: data)
      let key = name.isEmpty ? defaultKey : namedPrefix + name
      let ports = cache.instances[key] ?? [:]
      return ports.compactMap { (key, entry) -> PortMapping? in
        guard let remote = UInt16(key), remote > 0, let local = entry.localPort, local > 0 else {
          return nil
        }
        return PortMapping(local: local, remote: remote, date: entry.decidedAt)
      }.sorted { left, right in
        if left.date == right.date { return left.remote < right.remote }
        return (left.date ?? "") > (right.date ?? "")
      }
    }
  }
}
