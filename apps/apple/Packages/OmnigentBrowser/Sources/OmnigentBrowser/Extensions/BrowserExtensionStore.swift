internal import CryptoKit
public import Foundation
public import Observation

/// An engine that runs Chrome extensions (Chromium). It loads them when it starts, so changes
/// take a restart; their toolbar popups are ordinary tabs at the popup's address.
public protocol BrowserExtensionEngine: AnyObject {
  /// The extension folders the engine loaded when it last started.
  var loadedExtensionFolders: [URL] { get }
  /// Restarts the engine with `folders` loaded. Open pages reload.
  func restart(loadingExtensions folders: [URL])
  /// Lets agents reach extensions' pages, frames and content scripts, or keeps them out.
  func setAgentsMayUseExtensions(_ allowed: Bool)
  /// Runs an extension's keyboard command, as its shortcut would in Chrome, in `tab`'s profile.
  /// - Throws: When the extension's worker cannot be reached or its listener throws.
  func runExtensionCommand(_ command: String, extensionID: String, in tab: any BrowserTab)
    async throws(BrowserError)
}

extension BrowserEngineProvider {
  /// The engine running extensions, if it has started; never starts one.
  public var runningExtensionEngine: (any BrowserExtensionEngine)? {
    runningEngine(for: .chromium) as? any BrowserExtensionEngine
  }
}

/// What the app needs from a Chrome extension's `manifest.json`: its name and version, what it
/// may do, its toolbar action, options page and keyboard commands. `__MSG_name__` strings are
/// resolved from `_locales`.
nonisolated public struct BrowserExtensionManifest: Sendable, Hashable {
  /// The extension's name.
  public let name: String
  /// Its version string.
  public let version: String
  /// Its description.
  public let summary: String
  /// 2 or 3.
  public let manifestVersion: Int
  /// The base64 public key that fixes the extension's ID, when the manifest has one.
  public let key: String?
  /// API permissions (`storage`, `tabs`, ...), required ones only.
  public let permissions: [String]
  /// Host patterns it may read and change: `host_permissions` (or MV2 host permissions) and
  /// the pages its content scripts run on.
  public let hostPatterns: [String]
  /// The toolbar popup's path inside the extension, when its action has one.
  public let popupPath: String?
  /// The action's tooltip.
  public let actionTitle: String?
  /// The icon to show, relative to the folder: the action's or the extension's, about 32 px.
  public let iconPath: String?
  /// The options page, relative to the folder.
  public let optionsPath: String?
  /// Its keyboard commands.
  public let commands: [BrowserExtensionCommand]

  /// The name of `manifest.json`'s command that opens the action's popup, in MV3 and MV2.
  public static let actionCommands: Set<String> = [
    "_execute_action", "_execute_browser_action", "_execute_page_action",
  ]

  /// Reads `folder/manifest.json`.
  /// - Parameter folder: An unpacked extension.
  /// - Returns: The manifest.
  /// - Throws: `.extensionFailed` when there is no usable manifest, or it is a theme or an app.
  public static func load(from folder: URL) throws(BrowserError) -> Self {
    let file = folder.appending(path: "manifest.json")
    let data: Data
    do {
      data = try Data(contentsOf: file)
    } catch {
      throw .extensionFailed("\(folder.lastPathComponent) has no readable manifest.json.")
    }
    let object: [String: Any]
    do {
      // Chrome accepts comments in manifests; JSON5 parsing does too.
      object =
        try JSONSerialization.jsonObject(with: data, options: [.json5Allowed])
        as? [String: Any] ?? [:]
    } catch {
      throw .extensionFailed(
        "\(folder.lastPathComponent)/manifest.json is not valid JSON: \(error.localizedDescription)"
      )
    }
    return try Self(object: object, messages: Self.messages(folder: folder, object: object))
  }

  /// Builds a manifest from its parsed JSON and its default locale's messages.
  init(object: [String: Any], messages: [String: String]) throws(BrowserError) {
    func text(_ value: Any?) -> String? {
      (value as? String).map { Self.localized($0, messages: messages) }
    }
    guard object["theme"] == nil else {
      throw .extensionFailed("Themes are not supported.")
    }
    guard object["app"] == nil else {
      throw .extensionFailed("Chrome apps are not supported.")
    }
    guard let name = text(object["name"]), !name.isEmpty,
      let version = object["version"] as? String, !version.isEmpty
    else {
      throw .extensionFailed("The manifest needs a name and a version.")
    }
    let manifestVersion = object["manifest_version"] as? Int ?? 0
    guard manifestVersion == 2 || manifestVersion == 3 else {
      throw .extensionFailed("\(name) uses manifest version \(manifestVersion); 2 or 3 is needed.")
    }
    self.name = name
    self.version = version
    self.manifestVersion = manifestVersion
    summary = text(object["description"]) ?? ""
    key = object["key"] as? String
    let declared = object["permissions"] as? [String] ?? []
    let hosts = manifestVersion == 3 ? object["host_permissions"] as? [String] ?? [] : []
    let scripts = (object["content_scripts"] as? [[String: Any]] ?? [])
      .flatMap { $0["matches"] as? [String] ?? [] }
    permissions = declared.filter { !Self.isHostPattern($0) }
    hostPatterns = Self.unique(hosts + declared.filter(Self.isHostPattern) + scripts)
    let action =
      (object["action"] ?? object["browser_action"] ?? object["page_action"]) as? [String: Any]
    popupPath = (action?["default_popup"] as? String).flatMap(Self.relativePath)
    actionTitle = text(action?["default_title"])
    iconPath = Self.icon(action?["default_icon"]) ?? Self.icon(object["icons"])
    let optionsUI = (object["options_ui"] as? [String: Any])?["page"] as? String
    optionsPath = (optionsUI ?? object["options_page"] as? String).flatMap(Self.relativePath)
    commands = (object["commands"] as? [String: Any] ?? [:]).compactMap { name, value in
      guard let command = value as? [String: Any] else { return nil }
      let keys = command["suggested_key"] as? [String: Any] ?? [:]
      let key = (keys["mac"] ?? keys["default"]) as? String
      return BrowserExtensionCommand(
        name: name, summary: text(command["description"]) ?? "",
        shortcut: key.flatMap(BrowserExtensionShortcut.init(chromeKey:)))
    }
    .sorted { $0.name < $1.name }
  }

  /// Whether a `permissions` entry is a host pattern rather than an API name.
  static func isHostPattern(_ entry: String) -> Bool {
    entry == "<all_urls>" || entry.contains("://")
  }

  /// A path inside the extension, without a leading slash; nil when it would leave the folder.
  static func relativePath(_ path: String) -> String? {
    let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
    let parts = trimmed.split(separator: "/")
    guard !trimmed.isEmpty, !parts.contains(".."), !trimmed.contains("://") else { return nil }
    return trimmed
  }

  /// The icon nearest 32 px from a `{"16": "a.png", ...}` dictionary or a single path.
  private static func icon(_ value: Any?) -> String? {
    if let path = value as? String { return relativePath(path) }
    guard let sizes = value as? [String: Any] else { return nil }
    let ranked = sizes.compactMap { size, path -> (Int, String)? in
      guard let pixels = Int(size), let path = path as? String else { return nil }
      return (abs(pixels - 32) * (pixels < 32 ? 2 : 1), path)
    }
    return ranked.min { $0.0 < $1.0 }.flatMap { relativePath($0.1) }
  }

  private static func unique(_ values: [String]) -> [String] {
    var seen: Set<String> = []
    return values.filter { seen.insert($0).inserted }
  }

  /// Replaces `__MSG_key__` with the message's text, as Chrome does (keys ignore case).
  static func localized(_ text: String, messages: [String: String]) -> String {
    guard text.hasPrefix("__MSG_"), text.hasSuffix("__"), text.count > 8 else { return text }
    let key = String(text.dropFirst(6).dropLast(2)).lowercased()
    return messages[key] ?? text
  }

  /// The default locale's messages, keyed by lowercased name. A missing or damaged messages
  /// file leaves `__MSG_` names as they are, which the user then sees.
  private static func messages(folder: URL, object: [String: Any]) -> [String: String] {
    var result: [String: String] = [:]
    for locale in [object["default_locale"] as? String, "en"].compactMap(\.self) {
      let file = folder.appending(path: "_locales/\(locale)/messages.json")
      guard let data = FileManager.default.contents(atPath: file.path),
        let parsed = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])
          as? [String: Any]
      else { continue }
      for (key, value) in parsed {
        if let message = (value as? [String: Any])?["message"] as? String,
          result[key.lowercased()] == nil
        {
          result[key.lowercased()] = message
        }
      }
    }
    return result
  }
}

/// One of an extension's keyboard commands.
nonisolated public struct BrowserExtensionCommand: Sendable, Hashable, Identifiable {
  /// The command's name in the manifest, such as `_execute_action`.
  public let name: String
  /// Its description.
  public let summary: String
  /// The suggested shortcut for the Mac, when there is one the app can use.
  public let shortcut: BrowserExtensionShortcut?

  /// The name.
  public var id: String { name }
  /// Whether the command opens the action's popup.
  public var opensPopup: Bool { BrowserExtensionManifest.actionCommands.contains(name) }
}

/// A shortcut from `suggested_key`, as Chrome reads it on the Mac: `Ctrl` and `Command` are
/// Command, `MacCtrl` is Control, `Alt` is Option.
nonisolated public struct BrowserExtensionShortcut: Sendable, Hashable {
  /// The key: a lowercased letter or digit, or a named key (`up`, `space`, `comma`, ...).
  public let key: String
  /// Command.
  public let command: Bool
  /// Control.
  public let control: Bool
  /// Option.
  public let option: Bool
  /// Shift.
  public let shift: Bool

  static let namedKeys: [String: String] = [
    "comma": ",", "period": ".", "space": " ", "up": "↑", "down": "↓", "left": "←",
    "right": "→", "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟", "delete": "⌦",
    "insert": "Insert",
  ]

  /// Parses Chrome's `suggested_key` syntax, such as `MacCtrl+Shift+Y`; nil when the key is one
  /// the app does not map (media keys) or there is no modifier.
  public init?(chromeKey: String) {
    let parts = chromeKey.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
    guard let last = parts.last?.lowercased(), parts.count >= 2 else { return nil }
    var command = false
    var control = false
    var option = false
    var shift = false
    for modifier in parts.dropLast() {
      switch modifier.lowercased() {
      case "ctrl", "command": command = true
      case "macctrl": control = true
      case "alt": option = true
      case "shift": shift = true
      default: return nil
      }
    }
    let isCharacter =
      last.count == 1 && (last.first?.isLetter == true || last.first?.isNumber == true)
    guard isCharacter || Self.namedKeys[last] != nil, command || control || option else {
      return nil
    }
    self.key = last
    self.command = command
    self.control = control
    self.option = option
    self.shift = shift
  }

  /// The shortcut as the menu bar shows it, such as ⌃⇧Y.
  public var display: String {
    let modifiers =
      (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
    return modifiers + (Self.namedKeys[key] ?? key.uppercased())
  }
}

/// Chrome extension IDs: 32 letters `a` to `p`, the first 128 bits of a SHA-256 hash in a
/// hexadecimal alphabet shifted to letters.
nonisolated public enum BrowserExtensionID {
  /// The ID a manifest `key` (base64 SubjectPublicKeyInfo) gives, or nil when it is not base64.
  public static func from(publicKey: String) -> String? {
    guard let data = Data(base64Encoded: publicKey, options: .ignoreUnknownCharacters),
      !data.isEmpty
    else { return nil }
    return encode(SHA256.hash(data: data))
  }

  /// The ID Chrome gives an unpacked extension without a key: a hash of its folder's real path.
  public static func from(folder: URL) -> String {
    encode(SHA256.hash(data: Data(folder.resolvingSymlinksInPath().path.utf8)))
  }

  /// The ID of the extension in `folder` with `manifest`.
  public static func of(_ manifest: BrowserExtensionManifest, in folder: URL) -> String {
    manifest.key.flatMap(from(publicKey:)) ?? from(folder: folder)
  }

  private static func encode(_ digest: SHA256.Digest) -> String {
    let letters = Array("abcdefghijklmnop")
    return digest.prefix(16).map { byte in
      String([letters[Int(byte >> 4)], letters[Int(byte & 0x0f)]])
    }
    .joined()
  }
}

/// What an extension may do, worded like Chrome's install dialog, so the user decides with the
/// same information Chrome gives.
nonisolated public enum BrowserExtensionPermissions {
  /// Chrome's warning for each API permission that has one, in Chrome's words where it has
  /// them. Permissions without a warning (storage, alarms, ...) are listed as they are.
  static let apiWarnings: [String: String] = [
    "bookmarks": "Read and change your bookmarks",
    "browsingData": "Delete your browsing data",
    "clipboardRead": "Read data you copy and paste",
    "clipboardWrite": "Modify data you copy and paste",
    "contentSettings":
      "Change your settings that control websites' access to features such as cookies, "
      + "JavaScript, camera and microphone",
    "debugger": "Access the page debugger backend",
    "declarativeNetRequest": "Block content on any page",
    "declarativeNetRequestFeedback": "Read your browsing history",
    "desktopCapture": "Capture content of your screen",
    "downloads": "Manage your downloads",
    "geolocation": "Detect your physical location",
    "history": "Read and change your browsing history",
    "management": "Manage your apps, extensions, and themes",
    "nativeMessaging": "Communicate with cooperating native applications",
    "notifications": "Display notifications",
    "privacy": "Change your privacy-related settings",
    "proxy": "Read and change all your data on all websites",
    "tabCapture": "Capture content of your screen",
    "tabGroups": "View and manage your tab groups",
    "tabs": "Read your browsing history",
    "topSites": "Read a list of your most frequently visited websites",
    "webNavigation": "Read your browsing history",
  ]

  /// Patterns that reach every site.
  static let everySite: Set<String> = [
    "<all_urls>", "*://*/*", "http://*/*", "https://*/*", "*://*/", "http://*/", "https://*/",
  ]

  /// The warnings to show before installing, most far-reaching first.
  /// - Parameter manifest: The extension's manifest.
  /// - Returns: One sentence per thing it may do.
  public static func warnings(for manifest: BrowserExtensionManifest) -> [String] {
    var warnings: [String] = []
    if let hosts = hostWarning(manifest.hostPatterns) { warnings.append(hosts) }
    for permission in manifest.permissions {
      if let warning = apiWarnings[permission], !warnings.contains(warning) {
        warnings.append(warning)
      }
    }
    return warnings
  }

  /// The API permissions that carry no warning of their own, for the details list.
  public static func quietPermissions(of manifest: BrowserExtensionManifest) -> [String] {
    manifest.permissions.filter { apiWarnings[$0] == nil }
  }

  /// Whether the extension can read and change every site.
  public static func readsEverySite(_ manifest: BrowserExtensionManifest) -> Bool {
    manifest.hostPatterns.contains { everySite.contains($0) || host(of: $0) == "*" }
  }

  static func hostWarning(_ patterns: [String]) -> String? {
    guard !patterns.isEmpty else { return nil }
    if patterns.contains(where: { everySite.contains($0) || host(of: $0) == "*" }) {
      return "Read and change all your data on all websites"
    }
    var hosts: [String] = []
    for pattern in patterns {
      guard let host = host(of: pattern), !hosts.contains(host) else { continue }
      hosts.append(host)
    }
    switch hosts.count {
    case 0: return nil
    case 1: return "Read and change your data on \(hosts[0])"
    case 2, 3:
      return "Read and change your data on "
        + hosts.dropLast().joined(separator: ", ") + " and \(hosts[hosts.count - 1])"
    default: return "Read and change your data on \(hosts.count) sites"
    }
  }

  /// The host of a match pattern (`*.example.com` included), or nil for a malformed one.
  static func host(of pattern: String) -> String? {
    guard let range = pattern.range(of: "://") else { return nil }
    let rest = pattern[range.upperBound...]
    let host = rest.prefix { $0 != "/" && $0 != ":" }
    return host.isEmpty ? nil : String(host)
  }
}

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

#if os(macOS)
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
