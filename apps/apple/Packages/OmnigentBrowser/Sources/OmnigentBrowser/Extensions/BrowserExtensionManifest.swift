internal import CryptoKit
public import Foundation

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
