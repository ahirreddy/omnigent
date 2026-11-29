#if os(macOS)
  public import Foundation

  /// An extension installed in one of Google Chrome's profiles.
  nonisolated public struct ChromeInstalledExtension: Identifiable, Hashable, Sendable {
    /// The extension ID.
    public let extensionID: String
    /// The Chrome profile folder it is in, such as "Default" or "Profile 2".
    public let profile: String
    /// The installed version's folder, inside Chrome's data. Read only.
    public let folder: URL
    /// Its manifest.
    public let manifest: BrowserExtensionManifest

    /// Unique per profile.
    public var id: String { "\(profile)/\(extensionID)" }
  }

  /// What a look through Google Chrome's profiles found.
  nonisolated public struct ChromeExtensionListing: Sendable, Hashable {
    /// The extensions, by name.
    public let extensions: [ChromeInstalledExtension]
    /// Extensions that could not be read, each with the reason.
    public let problems: [String]
  }

  /// Lists the extensions installed in Google Chrome, reading
  /// `<profile>/Extensions/<id>/<version>` under Chrome's data folder. It never writes there;
  /// the store copies the one the user picks.
  nonisolated public struct ChromeExtensionImporter: Sendable {
    /// Chrome's data folder.
    public let chromeDirectory: URL

    /// `~/Library/Application Support/Google/Chrome`.
    public static var standardDirectory: URL {
      FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/Google/Chrome", directoryHint: .isDirectory)
    }

    /// Creates an importer.
    /// - Parameter chromeDirectory: Chrome's data folder.
    public init(chromeDirectory: URL = Self.standardDirectory) {
      self.chromeDirectory = chromeDirectory
    }

    /// Whether Chrome's data folder exists.
    public var chromeIsInstalled: Bool {
      FileManager.default.fileExists(atPath: chromeDirectory.path)
    }

    /// Every extension in every profile, the newest installed version of each, by name.
    public func installedExtensions() -> ChromeExtensionListing {
      var found: [ChromeInstalledExtension] = []
      var problems: [String] = []
      for profile in folders(in: chromeDirectory)
      where profile == "Default" || profile.hasPrefix("Profile ") {
        let extensionsFolder = chromeDirectory.appending(
          path: "\(profile)/Extensions", directoryHint: .isDirectory)
        for id in folders(in: extensionsFolder) where Self.isExtensionID(id) {
          let versions = folders(
            in: extensionsFolder.appending(path: id, directoryHint: .isDirectory))
          guard let newest = versions.max(by: Self.versionOrder) else { continue }
          let folder = extensionsFolder.appending(
            path: "\(id)/\(newest)", directoryHint: .isDirectory)
          do {
            let manifest = try BrowserExtensionManifest.load(from: folder)
            found.append(
              ChromeInstalledExtension(
                extensionID: id, profile: profile, folder: folder, manifest: manifest))
          } catch {
            problems.append("\(profile)/\(id): \(error.localizedDescription)")
          }
        }
      }
      found.sort {
        ($0.manifest.name.localizedLowercase, $0.profile)
          < ($1.manifest.name.localizedLowercase, $1.profile)
      }
      return ChromeExtensionListing(extensions: found, problems: problems)
    }

    static func isExtensionID(_ name: String) -> Bool {
      name.count == 32 && name.allSatisfy { ("a"..."p").contains($0) }
    }

    /// Orders Chrome's version folders ("1.9.58_0") numerically.
    static func versionOrder(_ first: String, _ second: String) -> Bool {
      func numbers(_ text: String) -> [Int] {
        text.split { !$0.isNumber }.compactMap { Int($0) }
      }
      return numbers(first).lexicographicallyPrecedes(numbers(second))
    }

    /// Subfolder names; none when `url` cannot be read (no such profile, no extensions).
    private func folders(in url: URL) -> [String] {
      let manager = FileManager.default
      guard let names = try? manager.contentsOfDirectory(atPath: url.path) else { return [] }
      return names.filter { name in
        var directory: ObjCBool = false
        return !name.hasPrefix(".")
          && manager.fileExists(atPath: url.appending(path: name).path, isDirectory: &directory)
          && directory.boolValue
      }
      .sorted()
    }
  }
#endif
