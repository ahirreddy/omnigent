public import Foundation

extension RemoteHostLauncher {
  /// Home-relative sources for a provider's configured hosts and SSH aliases.
  nonisolated public struct AliasDiscovery: Decodable, Sendable {
    let configPath: String
    let sshDirectory: String
    let prefix: String

    var isValid: Bool {
      [configPath, sshDirectory].allSatisfy { path in
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
      } && prefix.wholeMatch(of: /^[A-Za-z0-9][A-Za-z0-9_-]*$/) != nil
    }

    private func accepts(_ stem: String) -> Bool {
      guard stem == prefix || stem.hasPrefix(prefix + "-") || stem.hasPrefix(prefix + "_") else {
        return false
      }
      return stem.wholeMatch(of: /^[A-Za-z0-9_.-]+$/) != nil
    }

    /// Reads exact SSH destinations for the configured instances, ignoring other namespaces.
    @concurrent public func configuredAliases(
      home: URL = FileManager.default.homeDirectoryForCurrentUser,
      parse: @Sendable (String) throws -> [String]
    ) async throws -> Set<String> {
      let source: String
      do {
        source = try String(contentsOf: home.appending(path: configPath), encoding: .utf8)
      } catch CocoaError.fileReadNoSuchFile { return [] } catch CocoaError.fileNoSuchFile {
        return []
      }
      let keys = try parse(source)
      return Set(keys.filter(accepts).map { $0 + ".ssh" })
    }

    /// Maps SSH configuration filenames to their modification dates without reading their contents.
    @concurrent public func sshAliases(
      home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws -> [String: Date] {
      let files: [URL]
      do {
        files = try FileManager.default.contentsOfDirectory(
          at: home.appending(path: sshDirectory), includingPropertiesForKeys: nil)
      } catch CocoaError.fileReadNoSuchFile { return [:] } catch CocoaError.fileNoSuchFile {
        return [:]
      }
      var result: [String: Date] = [:]
      for file in files
      where file.pathExtension == "ssh" && accepts(file.deletingPathExtension().lastPathComponent) {
        do {
          let values = try file.resolvingSymlinksInPath().resourceValues(forKeys: [
            .isRegularFileKey, .contentModificationDateKey,
          ])
          if values.isRegularFile == true {
            result[file.lastPathComponent] = values.contentModificationDate
          }
        } catch CocoaError.fileReadNoSuchFile { continue } catch CocoaError.fileNoSuchFile {
          continue
        }
      }
      return result
    }
  }
}
