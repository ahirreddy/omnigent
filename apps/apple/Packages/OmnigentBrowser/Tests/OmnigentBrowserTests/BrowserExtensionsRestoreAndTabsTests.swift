import Foundation
import OmnigentViewTesting
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
  import ImageIO
#endif

private typealias ExtMan = BrowserExtensionManifest
private typealias ExtPerm = BrowserExtensionPermissions
private typealias ExtID = BrowserExtensionID
private typealias ExtStore = BrowserExtensionStore
private typealias Restore = BrowserTabRestoreState
private typealias NavHist = BrowserNavigationHistory
private typealias Placeholder = BrowserRestorePlaceholder

private let testExtKey =
  "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA8Y4pe2PKwV7X5nmaVV+9Mf0yEzVwYKwXGX3fQl1q5AwdY4CVdYtLUFmjDezuJZZd27gZhU3RflcFNV0MJLqafdgkbfzYPcQXozAkqwqUPEh4z9kgsIN1rFPby9IZnnfiGAlZVp+QkQnq6h03JdLcxnDWt45Yd5bp5muEEO4J0fl7f3MTAKHXQwngMmPZjvHoYeVsOrwGU4cxD7x7TuB4kFCfW2GOSH0ewQlu/vCY5B99kgJrwYFFekcUnekZdw1cIMT+biAxYEqflHki34MnTZlpktBJ4k6vimzOgEWkgWGW2STO1Bz0A3ZLGiq2dIN5mdk6/7xIMy4aWnBqaIYmkwIDAQAB"
private let testExtID = "emnmgokolidjklheaeaoghgihemjnjnk"

private func writeExt(
  _ manifest: [String: Any] = genericManifest(), in dir: URL? = nil, messages: [String: Any] = [:]
) throws -> URL {
  let (folder, mgr) = (try dir ?? tmpDir(), FileManager.default)
  try mgr.createDirectory(at: folder, withIntermediateDirectories: true)
  try JSONSerialization.data(withJSONObject: manifest).write(
    to: folder.appending(path: "manifest.json"))
  if !messages.isEmpty {
    let loc = folder.appending(path: "_locales/en")
    try mgr.createDirectory(at: loc, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: messages).write(
      to: loc.appending(path: "messages.json"))
  }
  return folder
}
private func genericManifest(name: String = "Helper", key: String? = testExtKey) -> [String: Any] {
  var man: [String: Any] = [
    "manifest_version": 3, "name": name, "version": "2.1",
    "permissions": ["storage", "tabs", "clipboardWrite"], "host_permissions": ["https://*/*"],
    "action": ["default_popup": "/ui/popup.html", "default_icon": ["32": "i32.png"]],
    "commands": [
      "_execute_action": ["suggested_key": ["default": "Ctrl+Shift+U", "mac": "MacCtrl+Shift+U"]],
      "quiet": ["description": "No key"],
    ],
  ]
  if let key { man["key"] = key }
  return man
}
private func sampleHistory() throws -> NavHist {
  let ent = BrowserNavigationEntry.init(url:title:)
  return NavHist(
    entries: [
      ent(try testURL("https://a.example/1"), "One"),
      ent(try testURL("https://b.example/2?x=1&y=a+b#f"), "Two"),
      ent(try testURL("https://c.example/3"), "Three"),
    ], currentIndex: 1)
}

@MainActor
@Suite("Browser extensions, restore state, and tab model", .serialized)
struct ExtensionsRestoreAndTabsTests {
  @Test func extensionsManifestsPermissionsStoreAndImporter() throws {
    let folder = try writeExt()
    let man = try ExtMan.load(from: folder)
    #expect(man.name == "Helper" && man.version == "2.1" && man.popupPath == "ui/popup.html")
    #expect(man.iconPath == "i32.png" && man.commands.map(\.name) == ["_execute_action", "quiet"])
    #expect(man.commands[0].opensPopup && man.commands[0].shortcut?.display == "⌃⇧U")
    #expect(man.commands[1].shortcut == nil)
    var loc = genericManifest()
    (loc["name"], loc["default_locale"]) = ("__MSG_appName__", "en")
    let locDir = try writeExt(loc, messages: ["AppName": ["message": "Local"]])
    #expect(try ExtMan.load(from: locDir).name == "Local")
    #expect(ExtID.from(publicKey: testExtKey) == testExtID)
    let keyless = try writeExt(genericManifest(key: nil))
    let byPath = ExtID.of(try ExtMan.load(from: keyless), in: keyless)
    #expect(byPath.count == 32 && byPath == ExtID.from(folder: keyless))
    #expect(BrowserExtensionShortcut(chromeKey: "Ctrl+Shift+K")?.display == "⇧⌘K")
    #expect(BrowserExtensionShortcut(chromeKey: "Shift+K") == nil)
    let theme = try writeExt([
      "manifest_version": 3, "name": "T", "version": "1", "theme": [String: Any](),
    ])
    #expect(throws: BrowserError.extensionFailed("Themes are not supported.")) {
      try ExtMan.load(from: theme)
    }
    let old = try writeExt(["manifest_version": 1, "name": "Old", "version": "1"])
    #expect(throws: BrowserError.self) { try ExtMan.load(from: old) }
    let (badRel, okRel) = (ExtMan.relativePath("../secret.html"), ExtMan.relativePath("/a/b.html"))
    #expect(badRel == nil && okRel == "a/b.html")
    let expWarns = [
      "Read and change all your data on all websites", "Read your browsing history",
      "Modify data you copy and paste",
    ]
    #expect(ExtPerm.warnings(for: man) == expWarns)
    #expect(ExtPerm.quietPermissions(of: man) == ["storage"] && ExtPerm.readsEverySite(man))
    let twoHost = ExtPerm.hostWarning(["https://a.example/*", "*://*.b.example/*"])
    #expect(twoHost == "Read and change your data on a.example and *.b.example")
    let (dir, mgr) = (try tmpDir(), FileManager.default)
    let store = ExtStore(directory: dir)
    try store.install(try store.inspect(folder: folder, source: .unpacked))
    let popURL = store.extension(id: testExtID)?.popupURL?.absoluteString
    #expect(store.enabledFolders == [folder.resolvingSymlinksInPath()])
    #expect(popURL == "chrome-extension://\(testExtID)/ui/popup.html")
    store.setEnabled(testExtID, false)
    store.agentsMayUseExtensions = true
    try store.flush()
    let reopened = ExtStore(directory: dir)
    #expect(reopened.extensions.map(\.id) == [testExtID] && reopened.enabledFolders.isEmpty)
    #expect(reopened.agentsMayUseExtensions)
    try reopened.remove(testExtID)
    #expect(reopened.extensions.isEmpty && mgr.fileExists(atPath: folder.path))
    let chrSrc = try writeExt()
    let chrExt = try reopened.inspect(folder: chrSrc, source: .chrome(profile: "Default"))
    try reopened.install(chrExt)
    let copied = try #require(reopened.extension(id: testExtID))
    #expect(copied.folder.path.hasSuffix("Extensions/\(testExtID)"))
    try reopened.remove(testExtID)
    #expect(!mgr.fileExists(atPath: copied.folder.path) && mgr.fileExists(atPath: chrSrc.path))
    let comma = try writeExt(in: try tmpDir().appending(path: "a,b"))
    #expect(throws: BrowserError.self) { try store.inspect(folder: comma, source: .unpacked) }
    #if os(macOS)
      let chrome = try tmpDir()
      let def = chrome.appending(path: "Default/Extensions/\(testExtID)")
      _ = try writeExt(genericManifest(name: "Old"), in: def.appending(path: "1.9_0"))
      _ = try writeExt(genericManifest(name: "New"), in: def.appending(path: "1.10_0"))
      let prof2 = chrome.appending(path: "Profile 2/Extensions")
      let (bID, dID) = (String(repeating: "b", count: 32), String(repeating: "d", count: 32))
      _ = try writeExt(genericManifest(name: "Other"), in: prof2.appending(path: "\(bID)/1_0"))
      try mgr.createDirectory(
        at: prof2.appending(path: "\(dID)/1_0"), withIntermediateDirectories: true)
      let list = ChromeExtensionImporter(chromeDirectory: chrome).installedExtensions()
      #expect(list.extensions.map(\.manifest.name) == ["New", "Other"])
      #expect(list.extensions[0].folder.lastPathComponent == "1.10_0" && list.problems.count == 1)
      #expect(ChromeExtensionImporter.versionOrder("1.9.58_0", "1.10.0_0"))
    #endif
  }

  @Test func restoreStatePlaceholdersAndLazyRebuild() async throws {
    func dec(_ raw: Data) throws -> Restore { try JSONDecoder().decode(Restore.self, from: raw) }
    let history = try sampleHistory()
    let state = Restore(
      profileID: UUID(), url: try testURL("https://b.example/2"), title: "Two",
      faviconPNG: Data([1, 2, 3]), history: history, webKitInteractionState: Data([9, 9]),
      isPinned: true, isMuted: true, engine: .chromium)
    let decoded = try dec(try JSONEncoder().encode(state))
    let legacy = try dec(Data(#"{"version":1,"id":"\#(UUID())","profileID":"\#(UUID())"}"#.utf8))
    #expect(decoded == state && decoded.engine == .chromium && legacy.engine == nil)
    let nextVer = Restore.currentVersion + 1
    let future = Data(#"{"version":\#(nextVer),"id":"\#(UUID())","profileID":"\#(UUID())"}"#.utf8)
    #expect(throws: BrowserError.restoreStateUnsupported(version: nextVer)) { _ = try dec(future) }
    func phURL(_ idx: Int) throws -> URL {
      try testURL("about:blank\(Placeholder.fragment(for: history.entries[idx]))")
    }
    let (ph0, ph1) = (try phURL(0), try phURL(1))
    let ph2 = try phURL(2)
    #expect(Placeholder.isPlaceholder(ph0) && Placeholder.entry(from: ph0) == history.entries[0])
    #expect(Placeholder.isPlaceholder(ph1) && Placeholder.entry(from: ph1) == history.entries[1])
    let ent = BrowserNavigationEntry.init(url:title:)
    let raw = NavHist(
      entries: [ent(try testURL("about:blank"), ""), ent(ph0, "about:blank"), history.entries[1]],
      currentIndex: 2)
    let saved = raw.normalizedForSaving()
    #expect(saved.entries == [history.entries[0], history.entries[1]] && saved.currentIndex == 1)
    let script = try Placeholder.rebuildScript(for: history)
    #expect(script.contains("const target = 1;") && script.contains("history.pushState"))
    let (env, prov) = try makeEnv()
    let rState = Restore(
      profileID: env.profiles.defaultProfileID, url: history.current?.url, title: "Two",
      history: history, isPinned: true)
    let model = env.restoreTab(rState)
    #expect(model.isPinned && !model.isActivated && prov.requests.isEmpty)
    #expect(model.snapshotForRestore() == rState)
    model.activate()
    let tab = try #require(prov.engines[.chromium]?.tabs.first)
    #expect(tab.loads == [Placeholder.startURL] && model.isLoading)
    tab.state.isLoading = true
    model.replacePlaceholder(ph0, in: tab)
    #expect(tab.scripts.isEmpty)
    tab.state.isLoading = false
    #expect(try await waitUntil { tab.scripts.contains { $0.contains("history.pushState") } })
    tab.history = NavHist(
      entries: [ent(ph0, ""), history.entries[1], ent(ph2, "")], currentIndex: 1)
    (tab.state.url, tab.state.title) = (history.entries[1].url, history.entries[1].title)
    #expect(try await waitUntil { !model.isLoading })
    #expect(model.snapshotForRestore().history == history)
    tab.state.url = ph0
    let replaced = try await waitUntil { tab.scripts.contains(Placeholder.replaceScript) }
    #expect(model.url == history.entries[0].url && replaced)
    let swapErr = BrowserError.scriptFailed(message: "no replace")
    tab.failure = swapErr
    tab.state.url = history.entries[1].url
    tab.state.url = ph0
    let gotErr = try await waitUntil { model.lastError == swapErr }
    #expect(model.title == history.entries[0].title && gotErr)
    #expect(tab.loads.last == history.entries[0].url)
    let (wkEnv, wkProv) = try makeEnv(engine: .system)
    let wkState = Restore(
      profileID: wkEnv.profiles.defaultProfileID, url: history.current?.url, history: history,
      webKitInteractionState: Data([7, 7, 7]))
    wkEnv.restoreTab(wkState).activate()
    let wkTab = try #require(wkProv.engines[.system]?.tabs.first)
    #expect(wkTab.restoredData == Data([7, 7, 7]) && wkTab.loads.isEmpty)
  }

  @Test func tabLifecycleZoomOmniboxProfilesDataAndImport() async throws {
    let (env, prov) = try makeEnv()
    let model = env.makeTab(url: try testURL("https://zoom.example/a"))
    model.toggleMute()
    model.activate()
    let tab = try #require(prov.engines[.chromium]?.tabs.first)
    model.zoomIn()
    #expect(tab.state.isMuted && model.snapshotForRestore().isMuted && tab.state.zoomFactor == 1.1)
    model.resetZoom()
    try model.submitOmnibox("example.org")
    try model.submitOmnibox("swift testing")
    #expect(env.zoom(for: model.profileID).factors.isEmpty)
    #expect(tab.loads.last?.absoluteString == "https://www.google.com/search?q=swift%20testing")
    #expect(throws: BrowserError.self) { try model.submitOmnibox("  ") }
    let closedState = model.close()
    let reopened = try #require(env.reopenClosedTab())
    #expect(model.isClosed && reopened.id == closedState.id && env.recentlyClosed.states.isEmpty)
    let work = try env.profiles.create(name: "Work", color: .orange)
    let workURL = try testURL("https://work.example/")
    let workModel = env.makeTab(profileID: work.id, url: workURL)
    workModel.activate()
    env.history(for: work.id).recordVisit(url: workURL, title: "W")
    try env.history(for: work.id).flush()
    try await env.profiles.delete(id: work.id)
    #expect(workModel.isClosed && env.history(for: work.id).visits.isEmpty)
    #expect(prov.engines[.chromium]?.deleted.contains(work.browserProfile) == true)
    let defID = env.profiles.defaultProfileID
    env.history(for: defID).recordVisit(url: workURL, title: "A")
    _ = try prov.engine(for: .chromium)
    try await env.clearBrowsingData(profileID: defID, types: [.history, .cookies], since: nil)
    #expect(env.history(for: defID).visits.isEmpty)
    #expect(prov.engines[.chromium]?.removed.first?.0 == .cookies)
    var imported = BrowserTabImport()
    imported.add([
      "https://example.org/s?code=x#tok", "https://example.org/s", "file:///p",
      "https://u:p@example.org", "javascript:void(0)",
    ])
    try imported.addBookmarks(Data(#"<DL><DT><A HREF="https://example.org/o">O</A></DL>"#.utf8))
    let impURLs = imported.pages.map(\.absoluteString)
    #expect(impURLs == ["https://example.org/s", "https://example.org/o"])
    let testProf = try env.profiles.create(name: "Testing", color: .blue)
    let source = env.makeTab(profileID: testProf.id)
    var opened: [BrowserTabModel] = []
    env.onOpenTab = { mod, _ in opened.append(mod) }
    imported.open([imported.pages[1]], in: env, beside: source)
    #expect(opened.map(\.profileID) == [testProf.id] && opened.map(\.url) == [imported.pages[1]])
  }

  #if os(macOS)
    private func openTab(_ env: BrowserEnvironment, _ prov: FakeProvider, _ raw: String) throws
      -> (BrowserTabModel, FakeTab)
    {
      let mod = env.makeTab(url: try testURL(raw))
      mod.activate()
      return (mod, try #require(prov.engines[.chromium]?.tabs.last))
    }

    @Test func conversationLinkRestoreFailuresPageCloseFindAndSync() async throws {
      let (env, prov) = try makeEnv()
      let link = try testURL("https://example.com/first#notes")
      let mod = env.makeTab(url: link)
      #expect(mod.urlForConversationLink == link)
      mod.activate()
      let tab = try #require(prov.engines[.chromium]?.tabs.first)
      (tab.state.url, tab.state.isLoading) = (nil, true)
      #expect(mod.urlForConversationLink == link)
      tab.state.isLoading = false
      #expect(mod.urlForConversationLink == nil)
      let redir = try testURL("https://example.com/next")
      tab.state.url = redir
      #expect(mod.urlForConversationLink == redir)
      tab.close()
      #expect(try await waitUntil { mod.isClosed })
      var asked: [UUID] = []
      env.onCloseTab = { asked.append($0.id) }
      let (handled, handledTab) = try openTab(env, prov, "https://a.example/")
      handledTab.close()
      let askedOK = try await waitUntil { asked == [handled.id] }
      #expect(askedOK && !handled.isClosed)
      let hist = try sampleHistory()
      func restorePair() throws -> (BrowserTabModel, FakeTab) {
        let rState = Restore(
          profileID: env.profiles.defaultProfileID, url: hist.current?.url, title: "Two",
          history: hist)
        let rMod = env.restoreTab(rState)
        rMod.activate()
        return (rMod, try #require(prov.engines[.chromium]?.tabs.last))
      }
      let (toMod, toTab) = try restorePair()
      toMod.restoreTimedOut(ObjectIdentifier(toTab))
      if case .navigationFailed(_, _, let msg)? = toMod.lastError {
        #expect(msg.contains("timed out") && toTab.loads.last == hist.current?.url)
      } else {
        Issue.record("expected timeout")
      }
      let (failMod, failTab) = try restorePair()
      let rebuildErr = BrowserError.scriptFailed(message: "rebuild failed")
      failTab.failure = rebuildErr
      (failTab.state.url, failTab.state.title) = (Placeholder.startURL, "start")
      let gotRebuild = try await waitUntil { failMod.lastError == rebuildErr }
      #expect(gotRebuild && failTab.loads.last == hist.current?.url)
      let target = try testURL("https://b.example/")
      let bHist = NavHist(
        entries: [BrowserNavigationEntry(url: target, title: "B")], currentIndex: 0)
      let state = Restore(
        profileID: env.profiles.defaultProfileID, url: target, title: "B",
        faviconPNG: try squarePNG(size: 8), history: bHist, isPinned: true, isMuted: true)
      let sleeping = env.makeTab(url: try testURL("about:blank"))
      let beforeTabs = prov.engines[.chromium]?.tabs.count ?? 0
      #expect(sleeping.displayTitle == "New Tab")
      sleeping.restore(from: state)
      #expect(sleeping.displayTitle == "B" && sleeping.url == target && sleeping.isPinned)
      #expect(sleeping.favicon != nil && (prov.engines[.chromium]?.tabs.count ?? 0) == beforeTabs)
      let (open, openTab) = try openTab(env, prov, "https://a.example/")
      open.restore(from: state)
      #expect(openTab.loads.last == target && openTab.state.isMuted)
      let fail = BrowserError.featureUnsupported(feature: "x", engine: .chromium)
      openTab.failure = fail
      for act in [{ open.showDevTools() }, { open.printPage() }, { open.viewSource() }] {
        act()
        #expect(try await waitUntil { open.lastError == fail })
        open.dismissError()
      }
      openTab.failure = nil
      openTab.findResult = BrowserFindResult(matchFound: true, matchCount: 2, activeMatch: 1)
      open.find.query = "cat"
      await open.findNext()
      #expect(open.find.result?.matchCount == 2 && openTab.commands.last == "find cat true false")
      open.find.query = ""
      await open.findNext()
      #expect(open.find.result == nil && openTab.commands.last == "stopFinding")
      openTab.scriptResult = .string("  needle \n")
      await open.showFindBarSeedingSelection()
      #expect(open.find.isVisible && open.find.query == "needle")
      #expect(BrowserFindModel.seed(fromSelection: "a\nb") == nil)
      openTab.failure = .tabNotReady
      await open.findNext()
      #expect(open.lastError == .tabNotReady && open.find.result == nil)
      let iconFile = try tmpDir().appending(path: "tab-icon.png")
      try squarePNG(size: 32).write(to: iconFile)
      openTab.state.faviconURL = iconFile
      #expect(try await waitUntil { open.favicon != nil })
      openTab.state.faviconURL = try tmpDir().appending(path: "gone.png")
      #expect(try await waitUntil { open.faviconError != nil })
      openTab.state.title = "After"
      let synced = try await waitUntil {
        env.history(for: open.profileID).visits.first?.title == "After"
      }
      #expect(synced)
    }

    @Test func popupRoutingQuitFlushErrorsAndFaviconLoader() async throws {
      let dir = try tmpDir()
      let (env, prov) = try makeEnv(directory: dir)
      let popURL = try testURL("https://a.example/popup")
      let popSize = CGSize(width: 300, height: 200)
      func makePopup(_ opener: any BrowserTab, _ prof: BrowserProfile) throws -> BrowserPopup {
        let newTab = try prov.engine(for: .chromium).makeTab(profile: prof, initialURL: nil)
        return BrowserPopup(
          tab: newTab, opener: opener, targetURL: popURL, disposition: .popup,
          requestedSize: popSize)
      }
      var opened: [(BrowserTabModel, BrowserTabOpenContext)] = []
      env.onOpenTab = { opened.append(($0, $1)) }
      let (mod, openerTab) = try openTab(env, prov, "https://a.example/")
      env.presenter.tab(openerTab, didOpen: try makePopup(openerTab, openerTab.profile))
      #expect(opened.last?.1.opener === mod && opened.last?.0.profileID == mod.profileID)
      #expect(opened.last?.1.requestedSize == popSize)
      let second = try env.profiles.create(name: "Second", color: .green, avatar: .initials)
      let stranger = FakeTab(profile: .ephemeral("stranger"))
      env.presenter.tab(stranger, didOpen: try makePopup(stranger, second.browserProfile))
      #expect(opened.last?.0.profileID == second.id && opened.last?.1.opener == nil)
      env.presenter.tab(stranger, didOpen: try makePopup(stranger, .ephemeral("unknown")))
      #expect(opened.last?.0.profileID == env.profiles.defaultProfileID)
      let defID = env.profiles.defaultProfileID
      let (url, mgr) = (try testURL("https://a.example/"), FileManager.default)
      env.history(for: defID).recordVisit(url: url, title: "A")
      NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
      let reloaded = try makeEnv(directory: dir).0
      #expect(reloaded.history(for: defID).visits.first?.url == url)
      try mgr.removeItem(at: dir)
      try Data("x".utf8).write(to: dir)
      defer { try? mgr.removeItem(at: dir) }
      env.history(for: defID).recordVisit(url: try testURL("https://b.example/"), title: "B")
      #expect(throws: BrowserError.self) { try env.flush() }
      let badMod = try makeEnv(directory: try unwritablePath("sub")).0.makeTab(url: url)
      badMod.toggleBookmark()
      #expect(badMod.lastError != nil)
      let large = try BrowserFavicon.normalized(try squarePNG(size: 256))
      let src = try #require(CGImageSourceCreateWithData(large.pngData as CFData, nil))
      let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
      #expect(img.width == 32)
      #expect(throws: BrowserError.self) { try BrowserFavicon.normalized(Data("<svg></svg>".utf8)) }
      let (loader, icon) = (BrowserFaviconLoader(), try tmpDir().appending(path: "favicon.png"))
      try squarePNG(size: 32).write(to: icon)
      let firstIcon = try await loader.favicon(at: icon)
      try mgr.removeItem(at: icon)
      #expect(try await loader.favicon(at: icon).pngData == firstIcon.pngData)
      let big = try tmpDir().appending(path: "big.png")
      try Data(repeating: 0, count: 1_000_001).write(to: big)
      let bigErr = BrowserError.snapshotFailed("The icon is larger than 1 MB.")
      await #expect(throws: bigErr) { try await loader.favicon(at: big) }
      let cfg = URLSessionConfiguration.ephemeral
      cfg.protocolClasses = [StatusURLProtocol.self]
      let notFound = try testURL("https://a.example/404")
      let err404 = BrowserError.navigationFailed(
        url: notFound, code: 404, message: "The icon request failed.")
      let httpLoader = BrowserFaviconLoader(session: URLSession(configuration: cfg))
      await #expect(throws: err404) { try await httpLoader.favicon(at: notFound) }
    }
  #endif
}

#if os(macOS)
  private final class StatusURLProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      let url = request.url ?? URL(filePath: "/")
      if let res = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil) {
        client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
      }
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
  }
#endif
