public import Foundation

extension RemoteHostLauncher {
  /// How the local CLI selects an instance and remembers its hostname.
  nonisolated public struct InstanceNaming: Decodable, Sendable {
    let environmentVariable: String
    let directoryPrefix: String
    let hostnameFile: String
    let instanceMarkerFile: String?

    var isValid: Bool {
      let identifier = /^[A-Za-z_][A-Za-z0-9_]*$/
      let component = /^[.A-Za-z0-9_-]+$/
      return environmentVariable.wholeMatch(of: identifier) != nil
        && [directoryPrefix, hostnameFile, instanceMarkerFile].compactMap { $0 }.allSatisfy {
          $0 != "." && $0 != ".." && $0.wholeMatch(of: component) != nil
        }
    }

    static func accepts(_ name: String) -> Bool {
      name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
    }

    /// Known CLI instances on this Mac, including the unnamed default. Cache presence does
    /// not indicate that a machine is online or registered with a particular server.
    public func knownInstances(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws
      -> [(name: String, hostname: String)]
    {
      let manager = FileManager.default
      let entries = try manager.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)
      var result: [(name: String, hostname: String)] = []
      for directory in entries {
        let component = directory.lastPathComponent
        guard component == directoryPrefix || component.hasPrefix(directoryPrefix + "-") else {
          continue
        }
        let name = String(component.dropFirst(directoryPrefix.count + 1))
        guard component == directoryPrefix || !name.isEmpty, Self.accepts(name) else { continue }
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
        let file = directory.appending(path: hostnameFile)
        let remembered =
          instanceMarkerFile.map { manager.fileExists(atPath: directory.appending(path: $0).path) }
          == true
        do {
          let metadata = try file.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
          ])
          guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
            let size = metadata.fileSize, size <= 1024
          else { continue }
          let host = try String(contentsOf: file, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
          if RemoteHostLauncher.hostname(fromTerminalTitle: "omni-host:" + host) != nil {
            result.append((name, host))
          }
        } catch CocoaError.fileReadNoSuchFile {
          if remembered { result.append((name, "")) }
        } catch CocoaError.fileNoSuchFile {
          if remembered { result.append((name, "")) }
        }
      }
      return result.sorted { $0.name < $1.name }
    }
  }
}
