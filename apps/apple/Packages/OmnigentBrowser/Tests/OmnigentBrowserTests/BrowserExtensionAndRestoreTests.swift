import Foundation
import OmnigentViewTesting
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
  import ImageIO
  import UniformTypeIdentifiers
#endif

let testExtensionKey =
  "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA8Y4pe2PKwV7X5nmaVV+9Mf0yEzVwYKwXGX3fQl1q5AwdY4CVdYtLUFmjDezuJZZd27gZhU3RflcFNV0MJLqafdgkbfzYPcQXozAkqwqUPEh4z9kgsIN1rFPby9IZnnfiGAlZVp+QkQnq6h03JdLcxnDWt45Yd5bp5muEEO4J0fl7f3MTAKHXQwngMmPZjvHoYeVsOrwGU4cxD7x7TuB4kFCfW2GOSH0ewQlu/vCY5B99kgJrwYFFekcUnekZdw1cIMT+biAxYEqflHki34MnTZlpktBJ4k6vimzOgEWkgWGW2STO1Bz0A3ZLGiq2dIN5mdk6/7xIMy4aWnBqaIYmkwIDAQAB"
let testExtensionID = "emnmgokolidjklheaeaoghgihemjnjnk"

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

func genericManifest(name: String = "Generic Helper", key: String? = testExtensionKey) -> [String: Any] {
  var manifest: [String: Any] = [
    "manifest_version": 3, "name": name, "version": "2.1",
    "permissions": ["storage", "tabs", "clipboardWrite", "alarms"],
    "host_permissions": ["https://*/*"],
    "action": ["default_popup": "/ui/popup.html", "default_icon": ["32": "i32.png"]],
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

@MainActor
func makeEnvironment(
  directory: URL? = nil, provider: FakeProvider = FakeProvider(),
  engine: BrowserEngineKind = .chromium, extensions: BrowserExtensionStore? = nil
) throws -> (BrowserEnvironment, FakeProvider) {
  #if os(macOS)
    SystemSideEffects.install()
  #endif
  let defaults = try isolatedDefaults()
  let presenter = BrowserPromptPresenter(
    permissionStore: BrowserPermissionStore(defaults: defaults),
    credentialStore: InMemoryBrowserCredentialStore(),
    downloadSettings: BrowserDownloadSettings(defaults: defaults),
    downloadCenter: BrowserDownloadCenter())
  let environment = BrowserEnvironment(
    directory: try directory ?? temporaryDirectory(), provider: provider,
    preferences: BrowserPreferences(defaults: defaults, defaultEngine: engine),
    presenter: presenter, defaults: defaults, extensions: extensions)
  return (environment, provider)
}

@Suite("Extension manifests and permissions")
struct ExtensionManifestTests {
  @Test func loadsManifestLocalizationIDsAndShortcuts() throws {
    let folder = try writeExtension(genericManifest(), in: try temporaryDirectory())
    let manifest = try BrowserExtensionManifest.load(from: folder)
    #expect(manifest.name == "Generic Helper" && manifest.version == "2.1")
    #expect(manifest.popupPath == "ui/popup.html" && manifest.iconPath == "i32.png")
    #expect(manifest.commands.map(\.name) == ["_execute_action", "copy", "quiet"])
    #expect(manifest.commands[0].opensPopup && manifest.commands[0].shortcut?.display == "⌃⇧U")
    #expect(manifest.commands[1].shortcut?.display == "⌥G" && manifest.commands[2].shortcut == nil)

    var localized = genericManifest()
    localized["name"] = "__MSG_appName__"
    localized["default_locale"] = "en"
    let localizedFolder = try writeExtension(
      localized, in: try temporaryDirectory(),
      messages: ["AppName": ["message": "Localized Helper"]])
    #expect(try BrowserExtensionManifest.load(from: localizedFolder).name == "Localized Helper")

    #expect(BrowserExtensionID.from(publicKey: testExtensionKey) == testExtensionID)
    let keyless = try writeExtension(genericManifest(key: nil), in: try temporaryDirectory())
    let byPath = BrowserExtensionID.of(try BrowserExtensionManifest.load(from: keyless), in: keyless)
    #expect(byPath.count == 32 && byPath == BrowserExtensionID.from(folder: keyless))
    #expect(BrowserExtensionShortcut(chromeKey: "Ctrl+Shift+K")?.display == "⇧⌘K")
    #expect(BrowserExtensionShortcut(chromeKey: "Shift+K") == nil)
  }

  @Test func refusesUnsupportedManifestsAndUnsafePaths() throws {
    let theme = try writeExtension(
      ["manifest_version": 3, "name": "T", "version": "1", "theme": [:] as [String: Any]],
      in: try temporaryDirectory())
    #expect(throws: BrowserError.extensionFailed("Themes are not supported.")) {
      try BrowserExtensionManifest.load(from: theme)
    }
    let old = try writeExtension(
      ["manifest_version": 1, "name": "Old", "version": "1"], in: try temporaryDirectory())
    #expect(throws: BrowserError.self) { try BrowserExtensionManifest.load(from: old) }
    #expect(BrowserExtensionManifest.relativePath("../secret.html") == nil)
    #expect(BrowserExtensionManifest.relativePath("https://example.com/x.html") == nil)
    #expect(BrowserExtensionManifest.relativePath("/a/b.html") == "a/b.html")
  }

  @Test func permissionAndHostWarnings() throws {
    let folder = try writeExtension(genericManifest(), in: try temporaryDirectory())
    let manifest = try BrowserExtensionManifest.load(from: folder)
    #expect(
      BrowserExtensionPermissions.warnings(for: manifest) == [
        "Read and change all your data on all websites", "Read your browsing history",
        "Modify data you copy and paste",
      ])
    #expect(BrowserExtensionPermissions.quietPermissions(of: manifest) == ["storage", "alarms"])
    #expect(BrowserExtensionPermissions.readsEverySite(manifest))
    #expect(
      BrowserExtensionPermissions.hostWarning(["https://a.example/*", "*://*.b.example/*"])
        == "Read and change your data on a.example and *.b.example")
    #expect(
      BrowserExtensionPermissions.hostWarning((1...4).map { "https://s\($0).example/*" })
        == "Read and change your data on 4 sites")
  }
}

@MainActor
@Suite("Extension store")
struct ExtensionStoreTests {
  @Test func installsUnpackedPersistsAndRemovesSafely() throws {
    let directory = try temporaryDirectory()
    let folder = try writeExtension(genericManifest(), in: try temporaryDirectory())
    let store = BrowserExtensionStore(directory: directory)
    let candidate = try store.inspect(folder: folder, source: .unpacked)
    #expect(candidate.id == testExtensionID)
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
    #expect(reopened.enabledFolders.isEmpty && reopened.agentsMayUseExtensions)
    try reopened.remove(testExtensionID)
    #expect(reopened.extensions.isEmpty && FileManager.default.fileExists(atPath: folder.path))
  }

  @Test func importsCopyAndHandlesMissingOrInvalidFolders() throws {
    let directory = try temporaryDirectory()
    let chromeCopy = try writeExtension(genericManifest(), in: try temporaryDirectory())
    let store = BrowserExtensionStore(directory: directory)
    try store.install(try store.inspect(folder: chromeCopy, source: .chrome(profile: "Default")))
    let installed = try #require(store.extension(id: testExtensionID))
    #expect(installed.folder.path.hasSuffix("Extensions/\(testExtensionID)"))
    try store.remove(testExtensionID)
    #expect(!FileManager.default.fileExists(atPath: installed.folder.path))
    #expect(FileManager.default.fileExists(atPath: chromeCopy.path))

    let missingDir = try temporaryDirectory()
    let unpacked = try writeExtension(genericManifest(), in: try temporaryDirectory())
    let missingStore = BrowserExtensionStore(directory: missingDir)
    try missingStore.install(try missingStore.inspect(folder: unpacked, source: .unpacked))
    try missingStore.flush()
    try FileManager.default.removeItem(at: unpacked)
    let reopened = BrowserExtensionStore(directory: missingDir)
    #expect(reopened.extensions.first?.loads == false && reopened.enabledFolders.isEmpty)

    let badComma = try writeExtension(
      genericManifest(), in: try temporaryDirectory().appending(path: "a,b"))
    #expect(throws: BrowserError.self) { try store.inspect(folder: badComma, source: .unpacked) }
  }

  #if os(macOS)
    @Test func chromeImporterSelectsNewestVersionPerProfile() throws {
      let chrome = try temporaryDirectory()
      _ = try writeExtension(
        genericManifest(name: "Old Name"),
        in: chrome.appending(path: "Default/Extensions/\(testExtensionID)/1.9.9_0"))
      _ = try writeExtension(
        genericManifest(name: "Helper"),
        in: chrome.appending(path: "Default/Extensions/\(testExtensionID)/1.10.0_0"))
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

      let listing = ChromeExtensionImporter(chromeDirectory: chrome).installedExtensions()
      #expect(listing.extensions.map(\.manifest.name) == ["Another", "Helper"])
      #expect(listing.extensions[1].folder.lastPathComponent == "1.10.0_0")
      #expect(listing.problems.count == 1)
      #expect(ChromeExtensionImporter.versionOrder("1.9.58_0", "1.10.0_0"))
    }
  #endif
}

@Suite("Restore state")
struct RestoreStateTests {
  static func history() throws -> BrowserNavigationHistory {
    BrowserNavigationHistory(
      entries: [
        BrowserNavigationEntry(url: try testURL("https://a.example/one"), title: "One"),
        BrowserNavigationEntry(
          url: try testURL("https://b.example/two?x=1&y=a+b#frag"), title: "Two & more"),
        BrowserNavigationEntry(url: try testURL("https://c.example/three"), title: "Three"),
      ], currentIndex: 1)
  }

  @Test func codableRoundTripAndRejectsNewerVersion() throws {
    let state = BrowserTabRestoreState(
      profileID: UUID(), url: try testURL("https://b.example/two"), title: "Two",
      faviconPNG: Data([1, 2, 3]), history: try Self.history(),
      webKitInteractionState: Data([9, 9]), isPinned: true, isMuted: true)
    let decoded = try JSONDecoder().decode(
      BrowserTabRestoreState.self, from: try JSONEncoder().encode(state))
    #expect(decoded == state && decoded.history.currentIndex == 1)

    var json =
      try JSONSerialization.jsonObject(
        with: JSONEncoder().encode(BrowserTabRestoreState(profileID: UUID(), url: nil)))
      as? [String: Any] ?? [:]
    json["version"] = BrowserTabRestoreState.currentVersion + 1
    let data = try JSONSerialization.data(withJSONObject: json)
    #expect(
      throws: BrowserError.restoreStateUnsupported(
        version: BrowserTabRestoreState.currentVersion + 1)
    ) {
      _ = try JSONDecoder().decode(BrowserTabRestoreState.self, from: data)
    }
  }

  @Test func placeholdersNormalizeLimitLengthAndBuildRebuildScript() throws {
    let history = try Self.history()
    for entry in history.entries {
      let url = try testURL("about:blank\(BrowserRestorePlaceholder.fragment(for: entry))")
      #expect(BrowserRestorePlaceholder.isPlaceholder(url))
      #expect(BrowserRestorePlaceholder.entry(from: url) == entry)
    }
    let placeholder = try testURL(
      "about:blank\(BrowserRestorePlaceholder.fragment(for: history.entries[0]))")
    let raw = BrowserNavigationHistory(
      entries: [
        BrowserNavigationEntry(url: try testURL("about:blank"), title: ""),
        BrowserNavigationEntry(url: placeholder, title: "about:blank"),
        history.entries[1],
      ], currentIndex: 2)
    let saved = raw.normalizedForSaving()
    #expect(saved.entries == [history.entries[0], history.entries[1]] && saved.currentIndex == 1)

    let long = BrowserNavigationHistory(
      entries: try (0..<120).map {
        BrowserNavigationEntry(url: try testURL("https://x.example/\($0)"), title: "")
      }, currentIndex: 100)
    let trimmed = long.normalizedForSaving()
    #expect(trimmed.entries.count == BrowserNavigationHistory.maximumSavedEntries)
    #expect(trimmed.current?.url == (try testURL("https://x.example/100")))

    let script = try BrowserRestorePlaceholder.rebuildScript(for: history)
    #expect(script.contains("const target = 1;") && script.contains("history.pushState"))
  }
}

@MainActor
@Suite("Tab model", .serialized)
struct TabModelTests {
  @Test func restoreIsLazyAndRebuildsHistoryOnChromiumAndWebKit() async throws {
    let (environment, provider) = try makeEnvironment()
    let history = try RestoreStateTests.history()
    let state = BrowserTabRestoreState(
      profileID: environment.profiles.defaultProfileID, url: history.current?.url, title: "Two",
      history: history, isPinned: true)
    let model = environment.restoreTab(state)
    #expect(model.isPinned && !model.isActivated && provider.requests.isEmpty)
    #expect(model.snapshotForRestore() == state)

    model.activate()
    let tab = try #require(provider.engines[.chromium]?.tabs.first)
    #expect(tab.loads == [BrowserRestorePlaceholder.startURL] && model.isLoading)
    #expect(try await waitUntil { tab.scripts.contains { $0.contains("history.pushState") } })
    tab.history = BrowserNavigationHistory(
      entries: [
        BrowserNavigationEntry(
          url: try testURL(
            "about:blank\(BrowserRestorePlaceholder.fragment(for: history.entries[0]))"),
          title: ""),
        history.entries[1],
        BrowserNavigationEntry(
          url: try testURL(
            "about:blank\(BrowserRestorePlaceholder.fragment(for: history.entries[2]))"),
          title: ""),
      ], currentIndex: 1)
    tab.state.url = history.entries[1].url
    tab.state.title = history.entries[1].title
    #expect(try await waitUntil { !model.isLoading })
    #expect(model.snapshotForRestore().history == history)

    tab.state.url = tab.history.entries[0].url
    #expect(model.url == history.entries[0].url)
    #expect(try await waitUntil { tab.scripts.contains(BrowserRestorePlaceholder.replaceScript) })

    let (webKitEnv, webKitProvider) = try makeEnvironment(engine: .system)
    let webKitModel = webKitEnv.restoreTab(
      BrowserTabRestoreState(
        profileID: webKitEnv.profiles.defaultProfileID, url: history.current?.url,
        history: history, webKitInteractionState: Data([7, 7, 7])))
    webKitModel.activate()
    let webKitTab = try #require(webKitProvider.engines[.system]?.tabs.first)
    #expect(webKitTab.restoredData == Data([7, 7, 7]) && webKitTab.loads.isEmpty)
  }

  @Test func closeReopenZoomMuteAndOmnibox() async throws {
    let (environment, provider) = try makeEnvironment()
    let model = environment.makeTab(url: try testURL("https://zoom.example/a"))
    model.toggleMute()
    model.activate()
    let tab = try #require(provider.engines[.chromium]?.tabs.first)
    #expect(tab.state.isMuted && model.snapshotForRestore().isMuted)

    model.zoomIn()
    #expect(tab.state.zoomFactor == 1.1)
    let second = environment.makeTab(url: try testURL("https://zoom.example/c"))
    second.activate()
    let secondTab = try #require(provider.engines[.chromium]?.tabs.last)
    #expect(try await waitUntil { secondTab.state.zoomFactor == 1.1 })
    model.resetZoom()
    #expect(environment.zoom(for: model.profileID).factors.isEmpty)

    try model.submitOmnibox("example.org")
    try model.submitOmnibox("swift testing")
    #expect(tab.loads.last?.absoluteString == "https://www.google.com/search?q=swift%20testing")
    #expect(throws: BrowserError.self) { try model.submitOmnibox("  ") }

    let closedState = model.close()
    #expect(model.isClosed && environment.recentlyClosed.states.last == closedState)
    let reopened = try #require(environment.reopenClosedTab())
    #expect(reopened.id == closedState.id && environment.recentlyClosed.states.isEmpty)
  }

  @Test func deletingProfileAndClearingDataReachEnginesAndStores() async throws {
    let (environment, provider) = try makeEnvironment()
    let work = try environment.profiles.create(name: "Work", color: .orange)
    let model = environment.makeTab(profileID: work.id, url: try testURL("https://work.example/"))
    model.activate()
    environment.history(for: work.id).recordVisit(
      url: try testURL("https://work.example/"), title: "W")
    try environment.history(for: work.id).flush()
    try await environment.profiles.delete(id: work.id)
    #expect(model.isClosed)
    #expect(provider.engines[.chromium]?.deleted.contains(work.browserProfile) == true)
    #expect(environment.history(for: work.id).visits.isEmpty)

    let defaultID = environment.profiles.defaultProfileID
    environment.history(for: defaultID).recordVisit(
      url: try testURL("https://a.example/"), title: "A")
    _ = try provider.engine(for: .chromium)
    try await environment.clearBrowsingData(
      profileID: defaultID, types: [.history, .cookies], since: nil)
    #expect(environment.history(for: defaultID).visits.isEmpty)
    #expect(provider.engines[.chromium]?.removed.first?.0 == .cookies)
  }

  @Test func tabImportFiltersAddressesAndOpensInInitiatingProfile() throws {
    var imported = BrowserTabImport()
    imported.add([
      "https://example.org/setup?code=secret#access_token", "https://example.org/setup",
      "file:///private", "https://name:password@example.org", "javascript:void(0)",
    ])
    let html = #"<DL><DT><A HREF="https://example.org/other">Other</A></DL>"#
    try imported.addBookmarks(Data(html.utf8))
    #expect(
      imported.pages.map(\.absoluteString) == [
        "https://example.org/setup", "https://example.org/other",
      ])
    let (environment, _) = try makeEnvironment()
    let profile = try environment.profiles.create(name: "Testing", color: .blue)
    let source = environment.makeTab(profileID: profile.id)
    var opened: [BrowserTabModel] = []
    environment.onOpenTab = { model, _ in opened.append(model) }
    imported.open([imported.pages[1]], in: environment, beside: source)
    #expect(opened.map(\.profileID) == [profile.id] && opened.map(\.url) == [imported.pages[1]])
  }
}

#if os(macOS)
  final class StatusURLProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      let url = request.url ?? URL(filePath: "/")
      let status = Int(url.lastPathComponent) ?? 200
      if let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: nil, headerFields: nil)
      {
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      }
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
  }

  func squarePNG(size: Int) throws -> Data {
    let representation = try #require(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(representation.representation(using: .png, properties: [:]))
  }

  @MainActor
  @Suite("Page icons", .serialized)
  struct FaviconTests {
    private func pixelWidth(of favicon: BrowserFavicon) throws -> Int {
      let source = try #require(CGImageSourceCreateWithData(favicon.pngData as CFData, nil))
      return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)).width
    }

  @Test func normalizesSizesAndLoaderCachesAndReportsFailures() async throws {
      let large = try BrowserFavicon.normalized(try squarePNG(size: 256))
      #expect(try pixelWidth(of: large) == 32)
      #expect(throws: BrowserError.self) {
        try BrowserFavicon.normalized(Data("<svg></svg>".utf8))
      }

      let loader = BrowserFaviconLoader()
      let file = try temporaryDirectory().appending(path: "favicon.png")
      try squarePNG(size: 32).write(to: file)
      let first = try await loader.favicon(at: file)
      try FileManager.default.removeItem(at: file)
      #expect(try await loader.favicon(at: file).pngData == first.pngData)

      let big = try temporaryDirectory().appending(path: "big.png")
      try Data(repeating: 0, count: 1_000_001).write(to: big)
      await #expect(throws: BrowserError.snapshotFailed("The icon is larger than 1 MB.")) {
        try await loader.favicon(at: big)
      }

      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [StatusURLProtocol.self]
      let url = try testURL("https://a.example/404")
      await #expect(
        throws: BrowserError.navigationFailed(
          url: url, code: 404, message: "The icon request failed.")
      ) { try await BrowserFaviconLoader(session: URLSession(configuration: configuration)).favicon(at: url) }
    }
  }
#endif
