import Foundation
import Testing

@testable import OmnigentBrowser

/// A public key whose extension ID is known (the web layer proof's test extension uses it).
let testExtensionKey =
  "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA8Y4pe2PKwV7X5nmaVV+9Mf0yEzVwYKwXGX3fQl1q5AwdY4CVdYtLUFmjDezuJZZd27gZhU3RflcFNV0MJLqafdgkbfzYPcQXozAkqwqUPEh4z9kgsIN1rFPby9IZnnfiGAlZVp+QkQnq6h03JdLcxnDWt45Yd5bp5muEEO4J0fl7f3MTAKHXQwngMmPZjvHoYeVsOrwGU4cxD7x7TuB4kFCfW2GOSH0ewQlu/vCY5B99kgJrwYFFekcUnekZdw1cIMT+biAxYEqflHki34MnTZlpktBJ4k6vimzOgEWkgWGW2STO1Bz0A3ZLGiq2dIN5mdk6/7xIMy4aWnBqaIYmkwIDAQAB"
let testExtensionID = "emnmgokolidjklheaeaoghgihemjnjnk"

/// Writes an unpacked extension with `manifest` (and `messages` for its default locale).
func writeExtension(
  _ manifest: [String: Any], in folder: URL, messages: [String: Any] = [:]
) throws -> URL {
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try JSONSerialization.data(withJSONObject: manifest).write(
    to: folder.appending(path: "manifest.json"))
  if !messages.isEmpty {
    let locale = folder.appending(path: "_locales/en", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: locale, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: messages).write(
      to: locale.appending(path: "messages.json"))
  }
  return folder
}

func genericManifest(name: String = "Generic Helper", key: String? = testExtensionKey)
  -> [String: Any]
{
  var manifest: [String: Any] = [
    "manifest_version": 3, "name": name, "version": "2.1", "description": "Helps.",
    "permissions": ["storage", "tabs", "clipboardWrite", "alarms"],
    "host_permissions": ["https://*/*"],
    "action": [
      "default_popup": "/ui/popup.html", "default_title": "Helper",
      "default_icon": ["16": "i16.png", "32": "i32.png", "128": "i128.png"],
    ],
    "options_ui": ["page": "options.html"],
    "background": ["service_worker": "worker.js"],
    "content_scripts": [["matches": ["https://example.com/*"], "js": ["content.js"]]],
    "commands": [
      "_execute_action": ["suggested_key": ["default": "Ctrl+Shift+U", "mac": "MacCtrl+Shift+U"]],
      "copy": ["description": "Copy the address", "suggested_key": ["default": "Alt+G"]],
      "quiet": ["description": "No key"],
    ],
  ]
  if let key { manifest["key"] = key }
  return manifest
}

@Suite("Extension manifests")
struct ExtensionManifestTests {
  @Test func readsWhatTheAppNeeds() throws {
    let folder = try writeExtension(genericManifest(), in: try temporaryDirectory())
    let manifest = try BrowserExtensionManifest.load(from: folder)
    #expect(manifest.name == "Generic Helper")
    #expect(manifest.version == "2.1")
    #expect(manifest.permissions == ["storage", "tabs", "clipboardWrite", "alarms"])
    #expect(manifest.hostPatterns == ["https://*/*", "https://example.com/*"])
    #expect(manifest.popupPath == "ui/popup.html")
    #expect(manifest.actionTitle == "Helper")
    #expect(manifest.iconPath == "i32.png")
    #expect(manifest.optionsPath == "options.html")
    #expect(manifest.commands.map(\.name) == ["_execute_action", "copy", "quiet"])
    #expect(manifest.commands[0].opensPopup)
    #expect(manifest.commands[0].shortcut?.display == "⌃⇧U")
    #expect(manifest.commands[1].shortcut?.display == "⌥G")
    #expect(manifest.commands[2].shortcut == nil)
  }

  @Test func resolvesLocalizedNames() throws {
    var object = genericManifest()
    object["name"] = "__MSG_appName__"
    object["default_locale"] = "en"
    let folder = try writeExtension(
      object, in: try temporaryDirectory(), messages: ["AppName": ["message": "Localized Helper"]])
    #expect(try BrowserExtensionManifest.load(from: folder).name == "Localized Helper")
  }

  @Test func refusesThemesAppsAndBrokenManifests() throws {
    let theme = try writeExtension(
      ["manifest_version": 3, "name": "T", "version": "1", "theme": [:] as [String: Any]],
      in: try temporaryDirectory())
    #expect(throws: BrowserError.extensionFailed("Themes are not supported.")) {
      try BrowserExtensionManifest.load(from: theme)
    }
    let old = try writeExtension(
      ["manifest_version": 1, "name": "Old", "version": "1"], in: try temporaryDirectory())
    #expect(throws: BrowserError.self) { try BrowserExtensionManifest.load(from: old) }
    let empty = try temporaryDirectory()
    #expect(throws: BrowserError.self) { try BrowserExtensionManifest.load(from: empty) }
  }

  @Test func pathsStayInsideTheExtension() {
    #expect(BrowserExtensionManifest.relativePath("../secret.html") == nil)
    #expect(BrowserExtensionManifest.relativePath("https://example.com/x.html") == nil)
    #expect(BrowserExtensionManifest.relativePath("/a/b.html") == "a/b.html")
  }

  @Test func idsMatchChromes() throws {
    #expect(BrowserExtensionID.from(publicKey: testExtensionKey) == testExtensionID)
    #expect(BrowserExtensionID.from(publicKey: "") == nil)
    let folder = try writeExtension(genericManifest(key: nil), in: try temporaryDirectory())
    let manifest = try BrowserExtensionManifest.load(from: folder)
    let byPath = BrowserExtensionID.of(manifest, in: folder)
    #expect(byPath.count == 32 && byPath.allSatisfy { ("a"..."p").contains($0) })
    #expect(byPath == BrowserExtensionID.from(folder: folder))
    #expect(byPath != BrowserExtensionID.from(folder: folder.appending(path: "other")))
  }

  @Test func shortcutsReadChromesMacSyntax() {
    #expect(BrowserExtensionShortcut(chromeKey: "Ctrl+Shift+K")?.display == "⇧⌘K")
    #expect(BrowserExtensionShortcut(chromeKey: "Command+Comma")?.display == "⌘,")
    #expect(BrowserExtensionShortcut(chromeKey: "MacCtrl+Up")?.display == "⌃↑")
    #expect(BrowserExtensionShortcut(chromeKey: "Shift+K") == nil)
    #expect(BrowserExtensionShortcut(chromeKey: "Ctrl+MediaNextTrack") == nil)
    #expect(BrowserExtensionShortcut(chromeKey: "Hyper+K") == nil)
  }
}

@Suite("Extension permissions")
struct ExtensionPermissionTests {
  @Test func warnsLikeChrome() throws {
    let folder = try writeExtension(genericManifest(), in: try temporaryDirectory())
    let manifest = try BrowserExtensionManifest.load(from: folder)
    #expect(
      BrowserExtensionPermissions.warnings(for: manifest) == [
        "Read and change all your data on all websites", "Read your browsing history",
        "Modify data you copy and paste",
      ])
    #expect(BrowserExtensionPermissions.quietPermissions(of: manifest) == ["storage", "alarms"])
    #expect(BrowserExtensionPermissions.readsEverySite(manifest))
  }

  @Test func namesFewSitesAndCountsMany() {
    let permissions = BrowserExtensionPermissions.self
    #expect(permissions.hostWarning([]) == nil)
    #expect(
      permissions.hostWarning(["https://a.example/*"]) == "Read and change your data on a.example")
    #expect(
      permissions.hostWarning(["https://a.example/*", "*://*.b.example/*", "http://a.example/x"])
        == "Read and change your data on a.example and *.b.example")
    #expect(
      permissions.hostWarning((1...4).map { "https://s\($0).example/*" })
        == "Read and change your data on 4 sites")
    #expect(
      permissions.hostWarning(["<all_urls>"]) == "Read and change all your data on all websites")
  }
}

@MainActor
@Suite("Extension store")
struct ExtensionStoreTests {
  @Test func installsUnpackedInPlaceAndPersists() throws {
    let directory = try temporaryDirectory()
    let folder = try writeExtension(genericManifest(), in: try temporaryDirectory())
    let store = BrowserExtensionStore(directory: directory)
    let candidate = try store.inspect(folder: folder, source: .unpacked)
    #expect(candidate.id == testExtensionID)
    #expect(candidate.warnings.first == "Read and change all your data on all websites")
    try store.install(candidate)
    #expect(store.enabledFolders == [folder.resolvingSymlinksInPath()])
    #expect(
      store.extension(id: testExtensionID)?.popupURL?.absoluteString
        == "chrome-extension://\(testExtensionID)/ui/popup.html")
    store.setEnabled(testExtensionID, false)
    store.agentsMayUseExtensions = true
    try store.flush()

    let reopened = BrowserExtensionStore(directory: directory)
    #expect(reopened.extensions.map(\.id) == [testExtensionID])
    #expect(reopened.enabledFolders.isEmpty)
    #expect(reopened.agentsMayUseExtensions)
    let launch = BrowserExtensionStore.launchSettings(directory: directory)
    #expect(launch.folders.isEmpty && launch.agentsMayUse)

    try reopened.remove(testExtensionID)
    #expect(reopened.extensions.isEmpty)
    #expect(FileManager.default.fileExists(atPath: folder.path), "an unpacked folder stays")
  }

  @Test func importsACopyAndRemovesOnlyTheCopy() throws {
    let directory = try temporaryDirectory()
    let chromeCopy = try writeExtension(genericManifest(), in: try temporaryDirectory())
    let store = BrowserExtensionStore(directory: directory)
    try store.install(try store.inspect(folder: chromeCopy, source: .chrome(profile: "Default")))
    let installed = try #require(store.extension(id: testExtensionID))
    #expect(installed.folder.path.hasSuffix("Extensions/\(testExtensionID)"))
    #expect(installed.folder.path != chromeCopy.resolvingSymlinksInPath().path)
    #expect(
      FileManager.default.fileExists(atPath: installed.folder.appending(path: "manifest.json").path)
    )

    // Importing again replaces the copy instead of adding a second entry.
    try store.install(try store.inspect(folder: chromeCopy, source: .chrome(profile: "Default")))
    #expect(store.extensions.count == 1)

    try store.remove(testExtensionID)
    #expect(!FileManager.default.fileExists(atPath: installed.folder.path))
    #expect(FileManager.default.fileExists(atPath: chromeCopy.path), "Chrome's folder stays")
  }

  @Test func aMissingFolderShowsWhyAndDoesNotLoad() throws {
    let directory = try temporaryDirectory()
    let folder = try writeExtension(genericManifest(), in: try temporaryDirectory())
    let store = BrowserExtensionStore(directory: directory)
    try store.install(try store.inspect(folder: folder, source: .unpacked))
    try store.flush()
    try FileManager.default.removeItem(at: folder)
    let reopened = BrowserExtensionStore(directory: directory)
    let item = try #require(reopened.extensions.first)
    #expect(item.manifest == nil && item.problem != nil && !item.loads)
    #expect(reopened.enabledFolders.isEmpty)
  }

  @Test func refusesFoldersChromiumCannotLoad() throws {
    let folder = try writeExtension(
      genericManifest(), in: try temporaryDirectory().appending(path: "a,b"))
    let store = BrowserExtensionStore(directory: nil)
    #expect(throws: BrowserError.self) { try store.inspect(folder: folder, source: .unpacked) }
  }
}

#if os(macOS)
  @Suite("Import from Google Chrome")
  struct ChromeImportTests {
    @Test func listsTheNewestVersionInEachProfileAndReportsBrokenOnes() throws {
      let chrome = try temporaryDirectory()
      let id = testExtensionID
      _ = try writeExtension(
        genericManifest(name: "Old Name"),
        in: chrome.appending(path: "Default/Extensions/\(id)/1.9.9_0"))
      _ = try writeExtension(
        genericManifest(name: "Helper"),
        in: chrome.appending(path: "Default/Extensions/\(id)/1.10.0_0"))
      _ = try writeExtension(
        genericManifest(name: "Another"),
        in: chrome.appending(
          path: "Profile 2/Extensions/\("a".padding(toLength: 32, withPad: "b", startingAt: 0))/1_0"
        ))
      try FileManager.default.createDirectory(
        at: chrome.appending(
          path: "Profile 2/Extensions/\("c".padding(toLength: 32, withPad: "d", startingAt: 0))/1_0"
        ),
        withIntermediateDirectories: true)
      _ = try writeExtension(
        genericManifest(name: "Ignored"),
        in: chrome.appending(path: "System Profile/Extensions/\(id)/1_0"))

      let listing = ChromeExtensionImporter(chromeDirectory: chrome).installedExtensions()
      #expect(listing.extensions.map(\.manifest.name) == ["Another", "Helper"])
      #expect(listing.extensions.map(\.profile) == ["Profile 2", "Default"])
      #expect(listing.extensions[1].folder.lastPathComponent == "1.10.0_0")
      #expect(listing.problems.count == 1)
    }

    @Test func versionFoldersOrderNumerically() {
      #expect(ChromeExtensionImporter.versionOrder("1.9.58_0", "1.10.0_0"))
      #expect(!ChromeExtensionImporter.versionOrder("2.0_0", "1.99_0"))
    }
  }
#endif
