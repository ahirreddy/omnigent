public import Foundation
public import Observation

/// Where an installed extension came from.
nonisolated public enum BrowserExtensionSource: Codable, Hashable, Sendable {
  /// A folder the user chose; it loads from there, as Chrome's "Load unpacked" does.
  case unpacked
  /// Copied from Google Chrome's profile folder of this name into the app's own data.
  case chrome(profile: String)
}

/// One installed extension as saved in `extensions.json`.
nonisolated public struct BrowserExtensionRecord: Codable, Hashable, Sendable {
  /// The extension ID.
  public let id: String
  /// The folder Chromium loads.
  public var folderPath: String
  /// Where it came from.
  public var source: BrowserExtensionSource
  /// Whether the browser loads it.
  public var enabled: Bool
}

/// An installed extension: its record and, when its folder is still usable, its manifest.
nonisolated public struct BrowserExtension: Identifiable, Hashable, Sendable {
  /// What is saved.
  public let record: BrowserExtensionRecord
  /// The manifest; nil when the folder is gone or broken (`problem` says why).
  public let manifest: BrowserExtensionManifest?
  /// Why the extension cannot load.
  public let problem: String?

  /// The extension ID.
  public var id: String { record.id }
  /// The folder Chromium loads.
  public var folder: URL { URL(fileURLWithPath: record.folderPath, isDirectory: true) }
  /// Its name, or its ID while the manifest cannot be read.
  public var name: String { manifest?.name ?? id }
  /// Whether it is enabled and loadable.
  public var loads: Bool { record.enabled && manifest != nil }
  /// The icon file, when the manifest names one.
  public var iconURL: URL? { manifest?.iconPath.map { folder.appending(path: $0) } }
  /// The toolbar popup's address.
  public var popupURL: URL? { manifest?.popupPath.flatMap { pageURL($0) } }
  /// The options page's address.
  public var optionsURL: URL? { manifest?.optionsPath.flatMap { pageURL($0) } }

  /// A page of the extension, as Chromium addresses it.
  public func pageURL(_ path: String) -> URL? {
    URL(string: "chrome-extension://\(id)/\(path)")
  }
}

/// An extension the user picked, checked and ready to install once they confirm.
nonisolated public struct BrowserExtensionCandidate: Identifiable, Hashable, Sendable {
  /// The ID it will have.
  public let id: String
  /// Its folder now.
  public let folder: URL
  /// Its manifest.
  public let manifest: BrowserExtensionManifest
  /// Where it comes from.
  public let source: BrowserExtensionSource
  /// What it may do, in Chrome's words.
  public var warnings: [String] { BrowserExtensionPermissions.warnings(for: manifest) }
}

/// The Chrome extensions the browser loads: added unpacked or imported from Google Chrome,
/// enabled or not, saved in `extensions.json`. Chromium loads them at start-up, so a change
/// takes effect when the engine restarts. Imported extensions are copied into `Extensions/`;
/// Google Chrome's own files are only read.
@Observable
public final class BrowserExtensionStore {
  /// The installed extensions, in install order.
  public private(set) var extensions: [BrowserExtension] = []
  /// Whether agents driving browser tabs may reach extensions' pages, frames and scripts.
  public var agentsMayUseExtensions: Bool {
    didSet { save() }
  }
  /// The most recent failure to save or to read `extensions.json`.
  public private(set) var lastError: BrowserError?

  @ObservationIgnored private let directory: URL?
  @ObservationIgnored private let file: BrowserPersistentFile<Saved>?

  struct Saved: Codable {
    var extensions: [BrowserExtensionRecord]
    var agentsMayUseExtensions: Bool
  }

  /// Opens the store.
  /// - Parameter directory: The browser's folder (`BrowserEnvironment.directory`); nil keeps
  ///   everything in memory.
  public init(directory: URL?) {
    self.directory = directory
    file = directory.map { BrowserPersistentFile(url: Self.fileURL(in: $0), version: 1) }
    let (saved, error) = file?.loadMovingAsideIfDamaged() ?? (nil, nil)
    agentsMayUseExtensions = saved?.agentsMayUseExtensions ?? false
    lastError = error
    extensions = (saved?.extensions ?? []).map(Self.resolve)
    file?.onError = { [weak self] error in self?.lastError = error }
  }

  static func fileURL(in directory: URL) -> URL {
    directory.appending(path: "extensions.json")
  }

  /// Where imported extensions are copied.
  static func copiesURL(in directory: URL) -> URL {
    directory.appending(path: "Extensions", directoryHint: .isDirectory)
  }

  /// What the engine loads at start-up, read from `directory` without a store, so an engine
  /// that starts late sees the latest choice.
  /// - Parameter directory: The browser's folder.
  /// - Returns: The enabled, loadable folders and whether agents may use extensions.
  public static func launchSettings(directory: URL) -> (folders: [URL], agentsMayUse: Bool) {
    let store = BrowserExtensionStore(directory: directory)
    return (store.enabledFolders, store.agentsMayUseExtensions)
  }

  /// The folders of every enabled extension that can load.
  public var enabledFolders: [URL] {
    extensions.filter(\.loads).map(\.folder)
  }

  /// The extension with `id`.
  public func `extension`(id: String) -> BrowserExtension? {
    extensions.first { $0.id == id }
  }

  /// Checks an extension folder before the user confirms installing it.
  /// - Parameters:
  ///   - folder: The unpacked extension.
  ///   - source: Where it comes from.
  /// - Returns: The candidate, with its ID and permissions.
  /// - Throws: `.extensionFailed` when the folder holds no usable extension.
  public func inspect(folder: URL, source: BrowserExtensionSource) throws(BrowserError)
    -> BrowserExtensionCandidate
  {
    let real = folder.resolvingSymlinksInPath()
    let manifest = try BrowserExtensionManifest.load(from: real)
    if case .unpacked = source { try Self.checkLoadable(real) }
    return BrowserExtensionCandidate(
      id: BrowserExtensionID.of(manifest, in: real), folder: real, manifest: manifest,
      source: source)
  }

  /// Installs a confirmed candidate, enabled, replacing an earlier copy with the same ID.
  /// Imported extensions are copied into the app's data first.
  /// - Parameter candidate: What `inspect` returned.
  /// - Throws: `.storageFailed` when the copy fails.
  public func install(_ candidate: BrowserExtensionCandidate) throws(BrowserError) {
    var folder = candidate.folder
    var id = candidate.id
    if case .chrome = candidate.source {
      guard let directory else {
        throw .storageFailed("This browser keeps no files, so it cannot copy an extension.")
      }
      folder = try Self.copy(candidate.folder, to: Self.copiesURL(in: directory), id: id)
      id = BrowserExtensionID.of(candidate.manifest, in: folder)
    }
    let record = BrowserExtensionRecord(
      id: id, folderPath: folder.path, source: candidate.source, enabled: true)
    let installed = Self.resolve(record)
    if let index = extensions.firstIndex(where: { $0.id == id }) {
      extensions[index] = installed
    } else {
      extensions.append(installed)
    }
    save()
  }

  /// Turns an extension on or off.
  public func setEnabled(_ id: String, _ enabled: Bool) {
    guard let index = extensions.firstIndex(where: { $0.id == id }) else { return }
    var record = extensions[index].record
    record.enabled = enabled
    extensions[index] = Self.resolve(record)
    save()
  }

  /// Removes an extension, and the app's copy of an imported one. Folders added unpacked stay.
  /// - Throws: `.storageFailed` when the copy cannot be deleted.
  public func remove(_ id: String) throws(BrowserError) {
    guard let index = extensions.firstIndex(where: { $0.id == id }) else { return }
    let removed = extensions.remove(at: index)
    save()
    guard case .chrome = removed.record.source, let directory,
      removed.folder.resolvingSymlinksInPath().path.hasPrefix(
        Self.copiesURL(in: directory).resolvingSymlinksInPath().path + "/")
    else { return }
    do {
      try FileManager.default.removeItem(at: removed.folder)
    } catch {
      throw .storageFailed(
        "Could not delete \(removed.folder.path): \(error.localizedDescription)")
    }
  }

  /// Writes pending changes now.
  public func flush() throws(BrowserError) {
    try file?.flush()
  }

  private func save() {
    file?.schedule(
      Saved(
        extensions: extensions.map(\.record), agentsMayUseExtensions: agentsMayUseExtensions))
  }

  private static func resolve(_ record: BrowserExtensionRecord) -> BrowserExtension {
    let folder = URL(fileURLWithPath: record.folderPath, isDirectory: true)
    do {
      try checkLoadable(folder)
      return BrowserExtension(
        record: record, manifest: try BrowserExtensionManifest.load(from: folder), problem: nil)
    } catch {
      return BrowserExtension(record: record, manifest: nil, problem: error.localizedDescription)
    }
  }

  /// Chromium's `load-extension` switch is a comma-separated list of absolute paths.
  private static func checkLoadable(_ folder: URL) throws(BrowserError) {
    guard !folder.path.contains(",") else {
      throw .extensionFailed(
        "Chromium cannot load an extension from a folder whose path has a comma: \(folder.path)")
    }
  }

  /// Copies `source` to `parent/id`, replacing what is there.
  private static func copy(_ source: URL, to parent: URL, id: String) throws(BrowserError) -> URL {
    let destination = parent.appending(path: id, directoryHint: .isDirectory)
    let manager = FileManager.default
    do {
      try manager.createDirectory(at: parent, withIntermediateDirectories: true)
      if manager.fileExists(atPath: destination.path) {
        try manager.removeItem(at: destination)
      }
      try manager.copyItem(at: source, to: destination)
    } catch {
      throw .storageFailed(
        "Could not copy the extension into \(parent.path): \(error.localizedDescription)")
    }
    return destination.resolvingSymlinksInPath()
  }
}
