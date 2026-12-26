import CoreGraphics
import Foundation
import OmnigentTestPrimitives
import OmnigentViewTesting
import Security
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
  import ImageIO
  import UniformTypeIdentifiers
#else
  import UIKit
#endif

private typealias Cred = BrowserCredential
private typealias PSpace = BrowserProtectionSpace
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

@MainActor private final class FakeKeychain {
  var copyAnswer: (status: OSStatus, item: CFTypeRef?) = (errSecItemNotFound, nil)
  var (deleteStatus, order) = (errSecSuccess, [] as [String]), (copied, added) = ([] as [[String: Any]], [] as [[String: Any]])
  var calls: KeychainItemCalls {
    KeychainItemCalls(
      copyMatching: { [self] qry in
        copied.append(qry)
        return copyAnswer
      },
      add: { [self] item in _ = (added.append(item), order.append("add")); return errSecSuccess },
      delete: { [self] _ in order.append("delete"); return deleteStatus })
  }
}
#if os(macOS)
  private final class FailingCredentialStore: BrowserCredentialStore {
    func credential(for _: PSpace) throws(BErr) -> Cred? { throw .credentialStoreFailed("locked") }
    func save(_: Cred, for _: PSpace) throws(BErr) { throw .credentialStoreFailed("locked") }
    func removeCredential(for _: PSpace) throws(BErr) { throw .credentialStoreFailed("locked") }
  }
  @MainActor private struct SheetRig {
    let (pres, tab): (BrowserPromptPresenter, FakeTab), win: NSWindow
    init(creds: any BrowserCredentialStore = InMemoryBrowserCredentialStore()) throws {
      _ = (SystemSideEffects.install(), SystemSideEffects.reset())
      let prs = makePresenter(try isolatedDefaults(), creds: creds), fakeTab = FakeTab(kind: .system, profile: .server("sheets"))
      prs.downloadSettings.askBeforeDownload = true
      let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
      (window.isReleasedWhenClosed, window.contentView) = (false, fakeTab.platformView)
      (pres, tab, win) = (prs, fakeTab, window)
    }
  }
#endif

@MainActor @Suite("Browser stores, keychain, and prompt presenter", .serialized)
struct BrowserStoresTests {
  private func mkSpace(_ host: String, _ port: Int, _ sec: Bool) -> PSpace { PSpace(host: host, port: port, realm: "Staff", scheme: "basic", isProxy: false, isSecure: sec) }
  private func mkDLPrompt(_ name: String, _ ans: @escaping (URL?) -> Void) -> BrowserDownloadPrompt { BrowserDownloadPrompt(url: nil, suggestedName: name, mimeType: "", totalBytes: nil, answer: ans) }
  private func mkCert(_ over: Bool, _ ans: @escaping (Bool) -> Void = { _ in }) -> BrowserCertificatePrompt {
    BrowserCertificatePrompt(url: URL(string: "https://bad.test"), message: "u", errorCode: -202, subject: "", issuer: "", isOverridable: over, answer: ans)
  }

  @Test func profilesAndPersistenceFailures() async throws {
    let dir = try makeTempDir("btest"), file = dir.appending(path: "profiles.json"), store = BrowserProfileStore(fileURL: file), first = store.profiles[0]
    let work = try store.create(name: "  Work ", color: .orange, avatar: .symbol("briefcase.fill"))
    var renamed = work
    (renamed.name, renamed.color, renamed.avatar) = ("Day Job", .teal, .emoji("🛠"))
    _ = try (store.update(renamed), store.setDefault(work.id))
    let (rel, unknown) = (BrowserProfileStore(fileURL: file), UUID(uuid: UUID_NULL))
    chk(
      store.profiles.map(\.name) == ["Personal", "Day Job"], store.defaultProfileID == work.id, work.name == "Work", work.initials == "W",
      rel.defaultProfileID == work.id, rel.profiles.map(\.name) == ["Personal", "Day Job"], rel.profile(id: work.id)?.avatar == .emoji("🛠"),
      rel.profile(for: work.browserProfile)?.id == work.id, rel.profile(for: .ephemeral("x")) == nil, first.browserProfile.storageKey != work.browserProfile.storageKey,
      BrowserUserProfile.isUserProfile(first.browserProfile), !BrowserUserProfile.isUserProfile(.ephemeral("agent:1")), bad(BErr.self, try rel.create(name: "   ", color: .red)))
    await #expect(throws: BErr.profileNotFound(unknown)) { try await rel.delete(id: unknown) }
    try await rel.delete(id: work.id)
    chk(rel.profiles.count == 1, rel.defaultProfileID == rel.profiles[0].id)
    await #expect(throws: BErr.self) { try await rel.delete(id: rel.profiles[0].id) }
    let (dmgFile, verFile, unwritable) = (dir.appending(path: "bad.json"), dir.appending(path: "v.json"), try unwritablePath())
    _ = try (put("{bad", dmgFile), put(#"{"version": 99, "value": [1]}"#, verFile))
    let recovered = BrowserProfileStore(fileURL: dmgFile), pFile = BrowserPersistentFile<[String]>(url: unwritable, version: 1, debounce: .milliseconds(5))
    var reported: BErr?
    pFile.onError = { reported = $0 }
    pFile.schedule(["value"])
    let (names, gotErr) = (try FileManager.default.contentsOfDirectory(atPath: dir.path), await eventually(timeout: .seconds(10), step: .milliseconds(20)) { reported != nil })
    chk(recovered.lastError != nil, names.contains { $0.hasPrefix("bad.json.damaged-") }, gotErr, pFile.lastError == reported, bad(BErr.self, try pFile.flush()))
    #expect(throws: BErr.restoreStateUnsupported(version: 99)) { _ = try BrowserPersistentFile<[Int]>(url: verFile, version: 1).load() }
    try FileManager.default.removeItem(at: unwritable.deletingLastPathComponent())
    try pFile.flush()
    chk(pFile.lastError == nil, try pFile.load() == ["value"])
  }

  @Test func historyBookmarksImportsAndOmnibox() throws {
    let dir = try makeTempDir("btest"), (hFile, bFile, now) = (dir.appending(path: "h.json"), dir.appending(path: "b.json"), Date())
    let (hist, swiftURL, exURL) = (BrowserHistoryStore(fileURL: hFile), try reqURL("https://swift.org/"), try reqURL("https://example.com/swift"))
    hist.recordVisit(url: swiftURL, title: "Swift", at: now.addingTimeInterval(-7_200))
    hist.recordVisit(url: swiftURL, title: "Swift", at: now.addingTimeInterval(-300))
    hist.recordVisit(url: exURL, title: "Example", typed: true, at: now)
    hist.recordVisit(url: exURL, title: "", typed: true, at: now.addingTimeInterval(5))
    hist.updateTitle("Example 2", for: exURL)
    hist.recordVisit(url: try reqURL("about:blank"), title: "", at: now)
    let store = BrowserBookmarkStore(fileURL: bFile), added = try store.toggle(url: swiftURL, title: "Swift")
    try store.importHTML(Data(#"<DL><DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bar</H3><DL><DT><H3>Docs</H3><DL><DT><H3>Inner</H3><DL></DL></DL></DL></DL>"#.utf8))
    let folder = try req(store.bar.children?.first(where: \.isFolder)), inner = try req(folder.children?.first)
    try store.move(id: try req(store.bookmark(for: swiftURL)).id, to: folder.id)
    _ = try (store.update(id: folder.id, title: "Ref"), hist.flush())
    let (bRel, hRel, tabID) = (BrowserBookmarkStore(fileURL: bFile), BrowserHistoryStore(fileURL: hFile), UUID())
    let open = BrowserOmniboxOpenTab(id: tabID, profileID: UUID(), title: "Swift Forums", url: try reqURL("https://forums.swift.org/"))
    let sugg = BrowserOmnibox.suggestions(for: "swift", searchEngine: .google, history: hist, bookmarks: bRel, openTabs: [open])
    _ = try (hRel.removeAll(since: now.addingTimeInterval(-3_600)), hRel.flush())
    let chrome = #"<DL><DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bar</H3><DL><DT><A HREF="https://swift.org/">Swift &amp; Co</A><DT><H3>News</H3><DL><DT><A HREF="https://news.example/">N</A></DL></DL><DT><H3>Other</H3><DL><DT><A HREF="https://other.example/a?b=1&amp;c=2">O</A><DT><A HREF="javascript:alert(1)">BM</A></DL></DL>"#
    let (imp, settings) = (BrowserBookmarkStore(fileURL: nil), BrowserSettings(defaults: try isolatedDefaults()))
    (settings.searchEngineID, settings.customSearchTemplate) = ("custom", "invalid")
    try chk(
      hist.visits.count == 3, hist.visits[0].title == "Example 2", hist.visits[0].typed, hist.search("swi", now: now).first?.url == swiftURL,
      hist.search("example swift", now: now).map(\.url) == [exURL], added, bRel.bar.children?.map(\.title) == ["Ref"], bRel.search("swift").count == 1,
      sugg.map(\.kind) == [.search, .openTab(tabID), .bookmark, .history], BrowserHistoryStore(fileURL: hFile).visits.map(\.title) == ["Swift"],
      hRel.origins.map(\.absoluteString) == ["https://swift.org"], !bRel.toggle(url: swiftURL, title: "Swift"), !bRel.isBookmarked(swiftURL),
      bad(BErr.self, try bRel.remove(id: bRel.bar.id)), bad(BErr.self, try bRel.move(id: folder.id, to: inner.id)))
    try bRel.removeAll()
    try chk(
      bRel.allBookmarks.isEmpty, bRel.bar.children?.isEmpty == true, bRel.other.children?.isEmpty == true, imp.importHTML(Data(chrome.utf8)) == 4, imp.bar.children?.map(\.title) == ["Swift & Co", "News"],
      imp.other.children?.first?.children?.first?.children?.first?.url == reqURL("https://other.example/a?b=1&c=2"),
      bad(BErr.self, try imp.importHTML(Data("hello".utf8))),
      BrowserOmnibox.interpret("swift & c++", searchEngine: .duckDuckGo) == .search(query: "swift & c++", url: try reqURL("https://duckduckgo.com/?q=swift%20%26%20c%2B%2B")),
      BrowserOmnibox.interpret("   ", searchEngine: .google) == nil, BrowserSearchEngine.isValidTemplate("https://search.example/?q=%s"),
      !BrowserSearchEngine.isValidTemplate("ftp://x/%s"), settings.searchEngine.id == BrowserSearchEngine.google.id)
    for (raw, exp): (String, String?) in [("example.com/path?q=1", "https://example.com/path?q=1"), ("localhost:8080/api", "http://localhost:8080/api"), ("192.168.1.10", "http://192.168.1.10"), ("about:blank", "about:blank"), ("swift concurrency", nil), ("javascript:alert(1)", nil)] {
      #expect(BrowserOmnibox.likelyURL(raw)?.absoluteString == exp)
    }
    settings.customSearchTemplate = "https://search.example/?q=%s"
    #expect(settings.searchEngine.id == "custom")
  }

  @Test func keychainPermissionsDownloadsAndPresenterCore() throws {
    func attr(_ dict: [String: Any], _ key: CFString) -> Any? { dict[key as String] }
    let (secure, plain, keyc) = (mkSpace("a.example", 8443, true), mkSpace("b.example", 80, false), FakeKeychain())
    let store = KeychainBrowserCredentialStore(itemDescription: "Tests", calls: keyc.calls)
    let (miss, first) = (try store.credential(for: secure), try req(keyc.copied.first))
    keyc.copyAnswer = (errSecSuccess, [kSecAttrAccount as String: "owl", kSecValueData as String: Data("pässword".utf8)] as CFDictionary)
    let cred = Cred(username: "owl", password: "pw")
    try chk(miss == nil, attr(first, kSecAttrServer) as? String == "a.example", attr(first, kSecAttrProtocol) as? String == kSecAttrProtocolHTTPS as String, store.credential(for: secure) == Cred(username: "owl", password: "pässword"))
    try store.save(cred, for: secure)
    chk(keyc.order == ["delete", "add"], attr(try req(keyc.added.first), kSecAttrAccount) as? String == "owl")
    keyc.deleteStatus = errSecAuthFailed
    #expect(bad(BErr.self, try store.save(cred, for: secure)))
    keyc.deleteStatus = errSecItemNotFound
    try store.removeCredential(for: plain)
    for status in [errSecSuccess, errSecAuthFailed] {
      keyc.copyAnswer = (status, nil)
      #expect(bad(BErr.self, try store.credential(for: secure)))
    }
    let (defs, folder) = (try isolatedDefaults(), try makeTempDir("btest"))
    defer { try? FileManager.default.removeItem(at: folder) }
    let (permStore, srv, agt) = (BrowserPermissionStore(defaults: defs), BProf.server("s1"), BProf.ephemeral("agent:1"))
    permStore.record(.deny, for: [.camera, .microphone], origin: "https://a.test", profile: srv)
    permStore.record(.allow, for: .notifications, origin: "https://a.test", profile: agt)
    let (reopened, dlCfg) = (BrowserPermissionStore(defaults: defs), BrowserDownloadSettings(defaults: defs))
    (dlCfg.directory, dlCfg.askBeforeDownload) = (folder, true)
    let reread = BrowserDownloadSettings(defaults: defs)
    try Data().write(to: dlCfg.uniqueDestination(for: "report.pdf"))
    func mkDL(_ name: String) -> BrowserDownload { BrowserDownload(url: nil, suggestedName: name, destination: URL(filePath: "/tmp/\(name)"), engine: .system, totalBytes: nil, cancel: {}) }
    let (center, runDL, done) = (BrowserDownloadCenter(), mkDL("a"), mkDL("b"))
    done.state = .complete
    _ = (center.add(runDL), center.add(done))
    let (creds, pres, tab) = (InMemoryBrowserCredentialStore(), makePresenter(try isolatedDefaults()), FakeTab(kind: .system, profile: .server("s")))
    let presCreds = makePresenter(try isolatedDefaults(), creds: creds)
    pres.downloadSettings.directory = folder
    var (permAns, dest, proceeded, once) = (nil as BrowserPermissionAnswer?, nil as URL?, true, 0)
    let (auth, crd) = (BrowserAuthPrompt(space: plain) { _ in }, Cred(username: "u", password: "p"))
    let (dlg, withdrawn) = (dlgPrompt(.confirm) { _, _ in once += 1 }, BrowserColorPrompt(initialColor: "#000000") { _ in once += 1 })
    pres.permissionStore.record(.allow, for: .camera, origin: "https://a.test", profile: tab.profile)
    pres.tab(tab, didRequest: .permission(permPrompt { permAns = $0 }))
    pres.tab(tab, didRequest: .download(mkDLPrompt("a.zip") { dest = $0 }))
    pres.tab(tab, didRequest: .certificateError(mkCert(true) { proceeded = $0 }))
    pres.allowsCertificateOverrides = false
    pres.resolveInterstitial(for: tab, proceed: true)
    chk(
      reopened.decision(for: .camera, origin: "https://a.test", profile: srv) == .deny, reopened.decision(for: .notifications, origin: "https://a.test", profile: agt) == nil,
      BrowserPermissionStore.origin(of: URL(string: "HTTPS://Meet.Example:8443/x?y")) == "https://meet.example:8443", reread.directory.path == folder.path,
      reread.askBeforeDownload, dlCfg.uniqueDestination(for: "report.pdf").lastPathComponent == "report 2.pdf",
      permAns == .allow, dest == folder.appending(path: "a.zip"), !proceeded, pres.interstitial(for: tab) == nil)
    for (raw, safe) in [("../../etc/passwd", "passwd"), (".hidden", "hidden"), ("", "download")] { #expect(BrowserDownloadSettings.safeFileName(raw) == safe) }
    _ = (reopened.reset(profile: srv), center.clearFinished(), presCreds.rememberCredential(crd, for: auth, tab: FakeTab(kind: .system, profile: .ephemeral("e"))))
    chk(reopened.decisions(for: srv).isEmpty, center.items.map(\.id) == [runDL.id], creds.credential(for: plain) == nil)
    _ = (presCreds.rememberCredential(crd, for: auth, tab: tab), dlg.accept(), dlg.cancel(), withdrawn.withdraw(reason: "navigated"), withdrawn.choose("#ffffff"))
    chk(creds.credential(for: plain) == crd, once == 1, withdrawn.cancellationReason == "navigated")
  }

  #if os(macOS)
    @Test func macOSSheetsDialogsPermissionsAuthAndQueue() throws {
      let rig = try SheetRig()
      defer { rig.win.close() }
      let (pres, tab, origin) = (rig.pres, rig.tab, try reqURL("https://a.example/"))
      func reqP(_ prompt: BrowserPrompt) { pres.tab(tab, didRequest: prompt) }
      var (dlgAns, qAns, permAns) = ([] as [String?], [] as [String?], [] as [BrowserPermissionAnswer])
      for kind: BrowserDialogKind in [.alert, .confirm, .prompt, .beforeUnload] {
        reqP(.dialog(dlgPrompt(kind, origin: origin, msg: "Hi", def: "typed") { dlgAns.append($0 ? $1 ?? "ok" : nil) }))
      }
      let askPerm = { reqP(.permission(permPrompt([.camera, .microphone], origin: "https://a.example") { permAns.append($0) })) }
      _ = (SystemSideEffects.answer(alert: .cancel), askPerm())
      let camDec = pres.permissionStore.decision(for: .camera, origin: "https://a.example", profile: tab.profile)
      _ = (SystemSideEffects.reset(), askPerm())
      let alerts = SystemSideEffects.record.alertMessages.count
      askPerm()
      let (space, memStore, saved) = (mkSpace("site.example", 443, true), InMemoryBrowserCredentialStore(), Cred(username: "ada", password: "lovelace"))
      memStore.save(saved, for: space)
      func askAuth(_ store: any BrowserCredentialStore) throws -> (Cred?, BErr?) {
        let authRig = try SheetRig(creds: store)
        defer { authRig.win.close() }
        var got: Cred?
        authRig.pres.tab(authRig.tab, didRequest: .authentication(BrowserAuthPrompt(space: space) { got = $0 }))
        return (got, authRig.tab.state.lastError)
      }
      let (color, fin, wdr, queued) = (BrowserColorPrompt(initialColor: "#000000") { qAns.append($0) }, dlgPrompt { _, _ in qAns.append("finished") }, dlgPrompt { _, _ in qAns.append("withdrawn") }, dlgPrompt { _, _ in qAns.append("waiting") })
      reqP(.color(color))
      for dlg in [fin, wdr, queued] { reqP(.dialog(dlg)) }
      fin.cancel()
      qAns = []
      _ = (pres.tab(tab, didCancel: .dialog(wdr)), pres.tab(tab, didCancel: .color(color)))
      NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: NSColorPanel.shared)
      let types = BrowserPromptPresenter.contentTypes(BrowserFileChooserPrompt(mode: .open, allowedExtensions: ["png", "zzznotreal"], allowedMIMETypes: ["image/*", "application/pdf"], suggestedName: "") { _ in })
      (pres.downloadSettings.askBeforeDownload, pres.downloadSettings.directory) = (false, try unwritablePath("sub"))
      var (dest, handled, denied) = (URL(filePath: "/tmp") as URL?, 0, 0)
      let (cert, popTab) = (mkCert(false), FakeTab(kind: .system, profile: tab.profile))
      let popup = BrowserPopup(tab: popTab, opener: tab, targetURL: try reqURL("https://pop.example/"), disposition: .popup, requestedSize: dim(320, 240))
      pres.onOpenPopup = { _ in handled += 1 }
      reqP(.download(mkDLPrompt("f.zip") { dest = $0 }))
      try chk(
        dlgAns == ["ok", "ok", "typed", "ok"], camDec == nil, permAns == [.dismiss, .allow, .allow], SystemSideEffects.record.alertMessages.count == alerts,
        askAuth(memStore).0 == saved, askAuth(FailingCredentialStore()).1 == .credentialStoreFailed("locked"), qAns == ["#000000", "waiting"],
        types.contains(.png), types.contains(.image), types.contains(.pdf), dest == nil, tab.state.lastError?.tag == "downloadFailed")
      reqP(.certificateError(cert))
      #expect(pres.interstitial(for: tab) != nil)
      _ = (pres.tab(tab, didCancel: .certificateError(cert)), pres.tab(tab, didOpen: popup))
      chk(pres.interstitial(for: tab) == nil, handled == 1, SystemSideEffects.record.shownWindowTitles.isEmpty)
      (pres.onOpenPopup, _) = (nil, pres.tab(tab, didOpen: popup))
      #expect(SystemSideEffects.record.shownWindowTitles.last == "pop.example")
      try req(NSApp.windows.last { $0.title == "pop.example" }).close()
      _ = (tab.platformView.removeFromSuperview(), rig.win.contentView = nil, reqP(.dialog(dlgPrompt { _, _ in denied += 1 })))
      chk(popTab.state.isClosed, denied == 1, tab.state.lastError?.tag == "featureUnsupported")
    }
  #endif
}

private func writeExt(_ manifest: [String: Any] = genericManifest(), in dir: URL? = nil, messages: [String: Any] = [:]) throws -> URL {
  let folder = try dir ?? makeTempDir("btest")
  try mkDir(folder)
  try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appending(path: "manifest.json"))
  if !messages.isEmpty {
    let loc = folder.appending(path: "_locales/en")
    try mkDir(loc)
    try JSONSerialization.data(withJSONObject: messages).write(to: loc.appending(path: "messages.json"))
  }
  return folder
}
private func genericManifest(name: String = "Helper", key: String? = testExtKey) -> [String: Any] {
  var man: [String: Any] = [
    "manifest_version": 3, "name": name, "version": "2.1", "permissions": ["storage", "tabs", "clipboardWrite"], "host_permissions": ["https://*/*"],
    "action": ["default_popup": "/ui/popup.html", "default_icon": ["32": "i32.png"]],
    "commands": ["_execute_action": ["suggested_key": ["default": "Ctrl+Shift+U", "mac": "MacCtrl+Shift+U"]], "quiet": ["description": "No key"]],
  ]
  if let key { man["key"] = key }
  return man
}
private func sampleHistory() throws -> NavHist {
  let ent = BrowserNavigationEntry.init(url:title:)
  return NavHist(entries: [ent(try reqURL("https://a.example/1"), "One"), ent(try reqURL("https://b.example/2?x=1&y=a+b#f"), "Two"), ent(try reqURL("https://c.example/3"), "Three")], currentIndex: 1)
}

@MainActor @Suite("Browser extensions, restore state, and tab model", .serialized)
struct ExtensionsRestoreAndTabsTests {
  @Test func extensionsManifestsPermissionsStoreAndImporter() throws {
    let (folder, dir, mgr) = (try writeExt(), try makeTempDir("btest"), FileManager.default), man = try ExtMan.load(from: folder)
    var loc = genericManifest()
    (loc["name"], loc["default_locale"]) = ("__MSG_appName__", "en")
    let (locDir, keyless) = (try writeExt(loc, messages: ["AppName": ["message": "Local"]]), try writeExt(genericManifest(key: nil)))
    let byPath = ExtID.of(try ExtMan.load(from: keyless), in: keyless)
    let (theme, old) = (try writeExt(["manifest_version": 3, "name": "T", "version": "1", "theme": [:] as [String: Any]]), try writeExt(["manifest_version": 1, "name": "Old", "version": "1"]))
    let store = ExtStore(directory: dir)
    try store.install(try store.inspect(folder: folder, source: .unpacked))
    let (popURL, enabledNow) = (store.extension(id: testExtID)?.popupURL?.absoluteString, store.enabledFolders)
    _ = try (store.setEnabled(testExtID, false), store.agentsMayUseExtensions = true, store.flush())
    let (reopened, chrSrc, comma) = (ExtStore(directory: dir), try writeExt(), try writeExt(in: try makeTempDir("btest").appending(path: "a,b")))
    try chk(
      man.name == "Helper", man.version == "2.1", man.popupPath == "ui/popup.html", man.iconPath == "i32.png", man.commands.map(\.name) == ["_execute_action", "quiet"],
      man.commands[0].opensPopup, man.commands[0].shortcut?.display == "⌃⇧U", man.commands[1].shortcut == nil, ExtMan.load(from: locDir).name == "Local",
      ExtID.from(publicKey: testExtKey) == testExtID, byPath.count == 32, byPath == ExtID.from(folder: keyless),
      BrowserExtensionShortcut(chromeKey: "Ctrl+Shift+K")?.display == "⇧⌘K", BrowserExtensionShortcut(chromeKey: "Shift+K") == nil,
      bad(BErr.extensionFailed("Themes are not supported."), try ExtMan.load(from: theme)), bad(BErr.self, try ExtMan.load(from: old)),
      ExtMan.relativePath("../secret.html") == nil, ExtMan.relativePath("/a/b.html") == "a/b.html",
      ExtPerm.warnings(for: man) == ["Read and change all your data on all websites", "Read your browsing history", "Modify data you copy and paste"],
      ExtPerm.quietPermissions(of: man) == ["storage"],
      ExtPerm.hostWarning(["https://a.example/*", "*://*.b.example/*"]) == "Read and change your data on a.example and *.b.example",
      enabledNow == [folder.resolvingSymlinksInPath()], popURL == "chrome-extension://\(testExtID)/ui/popup.html",
      reopened.extensions.map(\.id) == [testExtID], reopened.enabledFolders.isEmpty, reopened.agentsMayUseExtensions, bad(BErr.self, try store.inspect(folder: comma, source: .unpacked)))
    try reopened.remove(testExtID)
    chk(reopened.extensions.isEmpty, mgr.fileExists(atPath: folder.path))
    try reopened.install(try reopened.inspect(folder: chrSrc, source: .chrome(profile: "Default")))
    let copied = try req(reopened.extension(id: testExtID))
    #expect(copied.folder.path.hasSuffix("Extensions/\(testExtID)"))
    try reopened.remove(testExtID)
    chk(!mgr.fileExists(atPath: copied.folder.path), mgr.fileExists(atPath: chrSrc.path))
    #if os(macOS)
      let chrome = try makeTempDir("btest"), def = chrome.appending(path: "Default/Extensions/\(testExtID)"), prof2 = chrome.appending(path: "Profile 2/Extensions")
      let (bID, dID) = (String(repeating: "b", count: 32), String(repeating: "d", count: 32))
      for (name, path) in [("Old", def.appending(path: "1.9_0")), ("New", def.appending(path: "1.10_0")), ("Other", prof2.appending(path: "\(bID)/1_0"))] { _ = try writeExt(genericManifest(name: name), in: path) }
      try mkDir(prof2.appending(path: "\(dID)/1_0"))
      let list = ChromeExtensionImporter(chromeDirectory: chrome).installedExtensions()
      chk(list.extensions.map(\.manifest.name) == ["New", "Other"], list.extensions[0].folder.lastPathComponent == "1.10_0", list.problems.count == 1, ChromeExtensionImporter.versionOrder("1.9.58_0", "1.10.0_0"))
    #endif
  }

  @Test func restoreStatePlaceholdersAndLazyRebuild() async throws {
    func dec(_ raw: Data) throws -> Restore { try JSONDecoder().decode(Restore.self, from: raw) }
    let (history, nextVer, ent) = (try sampleHistory(), Restore.currentVersion + 1, BrowserNavigationEntry.init(url:title:))
    let state = Restore(profileID: UUID(), url: try reqURL("https://b.example/2"), title: "Two", faviconPNG: Data([1, 2, 3]), history: history, webKitInteractionState: Data([9, 9]), isPinned: true, isMuted: true, engine: .chromium)
    let (decoded, legacy) = try (dec(JSONEncoder().encode(state)), dec(Data(#"{"version":1,"id":"\#(UUID())","profileID":"\#(UUID())"}"#.utf8)))
    let future = Data(#"{"version":\#(nextVer),"id":"\#(UUID())","profileID":"\#(UUID())"}"#.utf8)
    func phURL(_ idx: Int) throws -> URL { try reqURL("about:blank\(Placeholder.fragment(for: history.entries[idx]))") }
    let (ph0, ph1, ph2) = try (phURL(0), phURL(1), phURL(2))
    let saved = NavHist(entries: [ent(try reqURL("about:blank"), ""), ent(ph0, "about:blank"), history.entries[1]], currentIndex: 2).normalizedForSaving()
    let (script, (env, prov)) = (try Placeholder.rebuildScript(for: history), try makeEnv())
    let rState = Restore(profileID: env.profiles.defaultProfileID, url: history.current?.url, title: "Two", history: history, isPinned: true)
    let model = env.restoreTab(rState)
    chk(
      decoded == state, decoded.engine == .chromium, legacy.engine == nil, bad(BErr.restoreStateUnsupported(version: nextVer), try dec(future)),
      Placeholder.isPlaceholder(ph0), Placeholder.entry(from: ph0) == history.entries[0], Placeholder.isPlaceholder(ph1), Placeholder.entry(from: ph1) == history.entries[1],
      saved.entries == [history.entries[0], history.entries[1]], saved.currentIndex == 1, script.contains("const target = 1;"), script.contains("history.pushState"),
      model.isPinned, !model.isActivated, prov.requests.isEmpty, model.snapshotForRestore() == rState)
    model.activate()
    let tab = try prov.tab()
    chk(tab.loads == [Placeholder.startURL], model.isLoading)
    (tab.state.isLoading, _) = (true, model.replacePlaceholder(ph0, in: tab))
    chk(tab.scripts.isEmpty)
    tab.state.isLoading = false
    try await waitFor(step: .milliseconds(20)) { tab.scripts.contains { $0.contains("history.pushState") } }
    (tab.history, tab.state.url, tab.state.title) = (NavHist(entries: [ent(ph0, ""), history.entries[1], ent(ph2, "")], currentIndex: 1), history.entries[1].url, history.entries[1].title)
    try await waitFor(step: .milliseconds(20)) { !model.isLoading }
    #expect(model.snapshotForRestore().history == history)
    tab.state.url = ph0
    try await waitFor(step: .milliseconds(20)) { tab.scripts.contains(Placeholder.replaceScript) }
    #expect(model.url == history.entries[0].url)
    let swapErr = BErr.scriptFailed(message: "no replace")
    (tab.failure, tab.state.url) = (swapErr, history.entries[1].url)
    tab.state.url = ph0
    let (wkEnv, wkProv) = try makeEnv(engine: .system)
    wkEnv.restoreTab(Restore(profileID: wkEnv.profiles.defaultProfileID, url: history.current?.url, history: history, webKitInteractionState: Data([7, 7, 7]))).activate()
    let wkTab = try wkProv.tab(.system)
    try await waitFor(step: .milliseconds(20)) { model.lastError == swapErr }
    chk(model.title == history.entries[0].title, tab.loads.last == history.entries[0].url, wkTab.restoredData == Data([7, 7, 7]), wkTab.loads.isEmpty)
  }

  @Test func tabLifecycleZoomOmniboxProfilesDataAndImport() async throws {
    let (env, prov) = try makeEnv(), model = env.makeTab(url: try reqURL("https://zoom.example/a"))
    _ = (model.toggleMute(), model.activate())
    let (tab, work, workURL) = try (prov.tab(), env.profiles.create(name: "Work", color: .orange), reqURL("https://work.example/"))
    let (workModel, defID) = (env.makeTab(profileID: work.id, url: workURL), env.profiles.defaultProfileID)
    _ = (workModel.activate(), env.history(for: work.id).recordVisit(url: workURL, title: "W"))
    try env.history(for: work.id).flush()
    _ = (env.history(for: defID).recordVisit(url: workURL, title: "A"), try prov.engine(for: .chromium))
    var imported = BrowserTabImport()
    imported.add(["https://example.org/s?code=x#tok", "https://example.org/s", "file:///p", "https://u:p@example.org", "javascript:void(0)"])
    try imported.addBookmarks(Data(#"<DL><DT><A HREF="https://example.org/o">O</A></DL>"#.utf8))
    let testProf = try env.profiles.create(name: "Testing", color: .blue), source = env.makeTab(profileID: testProf.id)
    var opened: [BrowserTabModel] = []
    env.onOpenTab = { mod, _ in opened.append(mod) }
    model.zoomIn()
    chk(tab.state.isMuted, model.snapshotForRestore().isMuted, tab.state.zoomFactor == 1.1)
    _ = try (model.resetZoom(), model.submitOmnibox("example.org"), model.submitOmnibox("swift testing"))
    let (closedState, reopened) = try (model.close(), req(env.reopenClosedTab()))
    chk(env.zoom(for: model.profileID).factors.isEmpty, tab.loads.last?.absoluteString == "https://www.google.com/search?q=swift%20testing", bad(BErr.self, try model.submitOmnibox("  ")), model.isClosed, reopened.id == closedState.id, env.recentlyClosed.states.isEmpty)
    try await env.profiles.delete(id: work.id)
    try await env.clearBrowsingData(profileID: defID, types: [.history, .cookies], since: nil)
    imported.open([imported.pages[1]], in: env, beside: source)
    chk(workModel.isClosed, env.history(for: work.id).visits.isEmpty, prov.engines[.chromium]?.deleted.contains(work.browserProfile) == true, env.history(for: defID).visits.isEmpty, prov.engines[.chromium]?.removed.first?.0 == .cookies, imported.pages.map(\.absoluteString) == ["https://example.org/s", "https://example.org/o"], opened.map(\.profileID) == [testProf.id], opened.map(\.url) == [imported.pages[1]])
  }

  #if os(macOS)
    @Test func conversationLinkRestoreFailuresPageCloseFindAndSync() async throws {
      let ((env, prov), link, redir) = (try makeEnv(), try reqURL("https://example.com/first#notes"), try reqURL("https://example.com/next"))
      let mod = env.makeTab(url: link)
      _ = (chk(mod.urlForConversationLink == link), mod.activate())
      let tab = try prov.tab()
      (tab.state.url, tab.state.isLoading) = (nil, true)
      chk(mod.urlForConversationLink == link)
      tab.state.isLoading = false
      chk(mod.urlForConversationLink == nil)
      tab.state.url = redir
      var asked: [UUID] = []
      env.onCloseTab = { asked.append($0.id) }
      let ((handled, handledTab), hist) = (try openTab(env, prov), try sampleHistory())
      func restorePair() throws -> (BrowserTabModel, FakeTab) {
        let rMod = env.restoreTab(Restore(profileID: env.profiles.defaultProfileID, url: hist.current?.url, title: "Two", history: hist))
        rMod.activate()
        return (rMod, try prov.tab(last: true))
      }
      let ((toMod, toTab), (failMod, failTab)) = (try restorePair(), try restorePair())
      toMod.restoreTimedOut(ObjectIdentifier(toTab))
      let timedOut = if case .navigationFailed(_, _, let msg) = toMod.lastError { msg.contains("timed out") } else { false }
      let rebuildErr = BErr.scriptFailed(message: "rebuild failed"), target = try reqURL("https://b.example/")
      (failTab.failure, failTab.state.url, failTab.state.title) = (rebuildErr, Placeholder.startURL, "start")
      let state = Restore(profileID: env.profiles.defaultProfileID, url: target, title: "B", faviconPNG: try squarePNG(size: 8), history: NavHist(entries: [BrowserNavigationEntry(url: target, title: "B")], currentIndex: 0), isPinned: true, isMuted: true)
      let sleeping = env.makeTab(url: try reqURL("about:blank")), beforeTabs = prov.engines[.chromium]?.tabs.count ?? 0
      _ = (chk(mod.urlForConversationLink == redir), tab.close(), handledTab.close())
      try await waitFor(step: .milliseconds(20)) { mod.isClosed && asked == [handled.id] && failMod.lastError == rebuildErr }
      chk(!handled.isClosed, timedOut, toTab.loads.last == hist.current?.url, failTab.loads.last == hist.current?.url, sleeping.displayTitle == "New Tab")
      sleeping.restore(from: state)
      chk(sleeping.displayTitle == "B", sleeping.url == target, sleeping.isPinned, sleeping.favicon != nil, (prov.engines[.chromium]?.tabs.count ?? 0) == beforeTabs)
      let (open, openTabObj) = try openTab(env, prov), fail = BErr.featureUnsupported(feature: "x", engine: .chromium)
      open.restore(from: state)
      chk(openTabObj.loads.last == target, openTabObj.state.isMuted)
      openTabObj.failure = fail
      for act in [open.showDevTools, open.printPage, open.viewSource] {
        act()
        try await waitFor(step: .milliseconds(20)) { open.lastError == fail }
        open.dismissError()
      }
      (openTabObj.failure, openTabObj.findResult, open.find.query) = (nil, BrowserFindResult(matchFound: true, matchCount: 2, activeMatch: 1), "cat")
      await open.findNext()
      chk(open.find.result?.matchCount == 2, openTabObj.commands.last == "find cat true false")
      open.find.query = ""
      await open.findNext()
      chk(open.find.result == nil, openTabObj.commands.last == "stopFinding")
      openTabObj.scriptResult = .string("  needle \n")
      open.findSeedingSelection()
      try await waitFor(step: .milliseconds(20)) { open.find.query == "needle" }
      chk(open.find.isVisible, open.find.query == "needle", BrowserFindModel.seed(fromSelection: "a\nb") == nil)
      openTabObj.failure = .tabNotReady
      await open.findNext()
      let iconFile = try makeTempDir("btest").appending(path: "tab-icon.png")
      try squarePNG(size: 32).write(to: iconFile)
      openTabObj.state.faviconURL = iconFile
      chk(open.lastError == .tabNotReady, open.find.result == nil)
      try await waitFor(step: .milliseconds(20)) { open.favicon != nil }
      openTabObj.state.faviconURL = try makeTempDir("btest").appending(path: "gone.png")
      try await waitFor(step: .milliseconds(20)) { open.faviconError != nil }
      openTabObj.state.title = "After"
      try await waitFor(step: .milliseconds(20)) { env.history(for: open.profileID).visits.first?.title == "After" }
    }

    @Test func popupRoutingQuitFlushErrorsAndFaviconLoader() async throws {
      let dir = try makeTempDir("btest"), (env, prov) = try makeEnv(directory: dir), (popURL, popSize) = (try reqURL("https://a.example/popup"), dim(300, 200))
      func makePopup(_ opener: AnyTab, _ prof: BProf) throws -> BrowserPopup {
        BrowserPopup(tab: try prov.engine(for: .chromium).makeTab(profile: prof, initialURL: nil), opener: opener, targetURL: popURL, disposition: .popup, requestedSize: popSize)
      }
      var opened: [(BrowserTabModel, BrowserTabOpenContext)] = []
      env.onOpenTab = { opened.append(($0, $1)) }
      let (mod, openerTab) = try openTab(env, prov), second = try env.profiles.create(name: "Second", color: .green, avatar: .initials)
      let (stranger, defID, url, mgr) = (FakeTab(profile: .ephemeral("stranger")), env.profiles.defaultProfileID, try reqURL("https://a.example/"), FileManager.default)
      env.presenter.tab(openerTab, didOpen: try makePopup(openerTab, openerTab.profile))
      chk(opened.last?.1.opener === mod, opened.last?.0.profileID == mod.profileID, opened.last?.1.requestedSize == popSize)
      env.presenter.tab(stranger, didOpen: try makePopup(stranger, second.browserProfile))
      chk(opened.last?.0.profileID == second.id, opened.last?.1.opener == nil)
      env.presenter.tab(stranger, didOpen: try makePopup(stranger, .ephemeral("unknown")))
      env.history(for: defID).recordVisit(url: url, title: "A")
      NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
      chk(opened.last?.0.profileID == defID, try makeEnv(directory: dir).0.history(for: defID).visits.first?.url == url)
      _ = try (mgr.removeItem(at: dir), put("x", dir))
      defer { try? mgr.removeItem(at: dir) }
      env.history(for: defID).recordVisit(url: try reqURL("https://b.example/"), title: "B")
      let badMod = try makeEnv(directory: try unwritablePath("sub")).0.makeTab(url: url)
      badMod.toggleBookmark()
      let large = try BrowserFavicon.normalized(try squarePNG(size: 256)), src = try req(CGImageSourceCreateWithData(large.pngData as CFData, nil))
      let (loader, icon, big) = (BrowserFaviconLoader(), try makeTempDir("btest").appending(path: "favicon.png"), try makeTempDir("btest").appending(path: "big.png"))
      try squarePNG(size: 32).write(to: icon)
      let firstIcon = try await loader.favicon(at: icon), cfg = URLSessionConfiguration.ephemeral, notFound = try reqURL("https://a.example/404")
      StubURLProtocol.set(404)
      defer { StubURLProtocol.clear() }
      cfg.protocolClasses = [StubURLProtocol.self]
      _ = try (mgr.removeItem(at: icon), Data(repeating: 0, count: 1_000_001).write(to: big))
      try await chk(bad(BErr.self, try env.flush()), badMod.lastError != nil, req(CGImageSourceCreateImageAtIndex(src, 0, nil)).width == 32, bad(BErr.self, try BrowserFavicon.normalized(Data("<svg></svg>".utf8))), loader.favicon(at: icon).pngData == firstIcon.pngData)
      await #expect(throws: BErr.snapshotFailed("The icon is larger than 1 MB.")) { try await loader.favicon(at: big) }
      await #expect(throws: BErr.navigationFailed(url: notFound, code: 404, message: "The icon request failed.")) { try await BrowserFaviconLoader(session: URLSession(configuration: cfg)).favicon(at: notFound) }
    }
  #endif
}

private typealias Req = AgentBrowserActionRequest
private typealias Val = AgentJSONValue
private typealias Rules = BrowserURLRules
private typealias Cap = BrowserDesignCapture
private typealias Pick = BrowserDesignPicker
private typealias View = BrowserDesignViewport
private let visibleBtn = #"{"x":1,"y":1,"width":5,"height":5,"editable":false,"tag":"button"}"#

extension AgentBrowserController {
  fileprivate func run(_ act: String, _ args: [String: Val] = [:], conv: String = "conv_1") async -> AgentBrowserActionResult {
    await perform(Req(actionID: "baction_\(act)", action: act, args: args, conversationID: conv))
  }
}

@MainActor @Suite("Agent browser controller, WebKit, and URL rules", .serialized)
struct AgentBrowserTests {
  private func agentEng() -> FakeEngine { FakeEngine(.chromium, agentMode: true) }
  private func actReq(_ action: String, _ args: [String: Val] = [:]) -> Req { Req(actionID: "baction_\(action)", action: action, args: args, conversationID: "conv_1") }
  private func makeAgent(_ eng: FakeEngine? = nil, _ policy: any BrowserURLPolicy = Rules(), msec: Int = 2000) -> AgentBrowserController {
    AgentBrowserController(provider: eng ?? agentEng(), engine: .chromium, urlPolicy: policy, actionTimeout: .milliseconds(msec))
  }
  private func jsonRT<Item: Codable & Equatable>(_ val: Item) throws -> Bool { try JSONDecoder().decode(Item.self, from: try JSONEncoder().encode(val)) == val }

  @Test func navigatePolicyValidationWireAndURLRules() async throws {
    let (rules, deniedEng, okEng) = (Rules(allow: ["example.com"]), agentEng(), agentEng())
    let denied = await makeAgent(deniedEng, rules).run("navigate", ["url": "https://evil.test/"]), deniedTab = try req(deniedEng.tabs.first)
    let loaded = await makeAgent(okEng).run("navigate", ["url": "https://example.com/"]), okTab = try req(okEng.tabs.first)
    okTab.state.lastError = .navigationFailed(url: nil, code: -105, message: "name not resolved")
    let failed = await makeAgent(okEng).run("wait_for_load")
    for (badReq, msg): (Req, String) in [(actReq("frobnicate"), "Unknown browser action: frobnicate"), (actReq("click", ["ref": .number(-1)]), "ref must be a positive integer"), (actReq("type", ["ref": .number(1)]), "text is required"), (actReq("navigate", ["url": "not a url"]), "absolute URL")] {
      let res = await makeAgent().perform(badReq)
      chk(!res.ok, res.error?.contains(msg) == true)
    }
    let ref = AgentElementTarget.ref(1, snapshotID: nil)
    for (item, exp): (Req, AdvancedBrowserAction) in [
      (actReq("click", ["ref": .number(1), "button": "right", "double_click": .bool(true)]), .click(ref, .right, count: 2)),
      (actReq("press_key", ["key": "Shift+Tab"]), .press(.tab, .shift, nil)), (actReq("drag", ["start_ref": .number(1), "end_selector": "#d"]), .drag(ref, .selector("#d"))),
      (actReq("scroll", ["direction": "down", "amount": .number(9)]), .scroll(nil, .down, amount: 9)), (actReq("go_back"), .history(.back)),
    ] { #expect(try AdvancedBrowserAction.parse(action: item.action, args: item.args) == exp) }
    let parsed = try Req(eventJSON: Data(#"{"type":"browser.action_request","action_id":"b1","action":"type","args":{"ref":2,"text":"hi"}}"#.utf8), conversationID: "conv")
    let (failData, val) = (try AgentBrowserActionResult.failure("boom").jsonData(), Val.object(["n": .null, "b": .bool(true), "x": .number(1.5), "a": .array(["a"])]))
    func allow(_ rls: Rules, _ raw: String) throws -> Bool { rls.evaluate(try reqURL(raw)) == .allow }
    let (def, custom) = (Rules(), Rules(allow: ["example.com", "*.docs.test"], deny: ["admin.example.com"], allowLoopback: true))
    try chk(
      !denied.ok, denied.error?.contains("not on the allow list") == true, deniedTab.loads.isEmpty, deniedTab.urlPolicy?.rules == rules, loaded.ok,
      loaded.data["final_url"] == "https://example.com/", okTab.urlPolicy?.rules == Rules(), !failed.ok, failed.error?.contains("name not resolved") == true,
      parsed.actionID == "b1", parsed.args["text"] == "hi", bad(BErr.self, try Req(eventJSON: Data(#"{"type":"ui.open_file","action_id":"b","action":"x"}"#.utf8), conversationID: "c")),
      String(bytes: failData, encoding: .utf8) == #"{"error":"boom","ok":false}"#, jsonRT(val), allow(Rules(schemes: [], blockPrivateAddresses: false), "file:///tmp/x.html"), jsonRT(custom))
    for (raw, exp) in [("https://example.com/p", true), ("http://93.184.216.34/", true), ("about:blank", true), ("http://[2606:4700::1111]/", true), ("file:///etc/passwd", false), ("javascript:alert(1)", false), ("http://localhost:8080/", false), ("http://[::1]/", false), ("http://169.254.169.254/m", false), ("http://10.1.2.3/", false), ("http://[fd00::1]/", false), ("http://[::ffff:10.0.0.1]/", false)] {
      #expect(try allow(def, raw) == exp)
    }
    for (raw, exp) in [("https://www.example.com/", true), ("https://docs.test/", true), ("https://admin.example.com/", false), ("https://other.test/", false), ("http://127.0.0.1:3000/", true), ("http://10.0.0.1/", false)] {
      #expect(try allow(custom, raw) == exp)
    }
  }

  @Test func snapshotClickTypePressScrollEvaluateAndRecovery() async throws {
    let eng = agentEng(), agent = makeAgent(eng)
    eng.configure = { $0.respond = { #expect($0.contains("window.__omni_refs__ = new Map()")); return .string(#"{"snapshot_id":"snap-1","url":"https://example.com/","title":"T","tree":"- button \"Go\" [ref=1]"}"#) } }
    let (snap, tab) = try await (agent.run("snapshot"), req(eng.tabs.first)), rec = tab.recorder
    tab.respond = { _ in .string(#"{"x":40,"y":25,"width":80,"height":30,"editable":false,"tag":"button"}"#) }
    let clicked = await agent.run("click", ["ref": .number(3), "snapshot_id": "snap-9"])
    tab.respond = { _ in .string(#"{"error":"ref 3 not in snapshot — call browser_snapshot again"}"#) }
    let stale = await agent.run("click", ["ref": .number(3)])
    func typeResp(_ val: String) -> (String) throws(BErr) -> SVal {
      { script in script.contains("scrollIntoView") ? .string(#"{"x":10,"y":12,"width":200,"height":20,"editable":true,"tag":"input"}"#) : script.contains("hasValue") ? .string(#"{"value":"\#(val)","hasValue":true}"#) : script.contains("focused") ? .string(#"{"focused":true}"#) : .undefined }
    }
    tab.respond = typeResp("hello agent")
    let typed = await agent.run("type", ["selector": "#name", "text": "hello agent"])
    tab.respond = typeResp("")
    let missing = await agent.run("type", ["selector": "#name", "text": "hello"])
    tab.respond = { _ in .string(#"{"x":640,"y":400}"#) }
    let (pressed, scrolled, shot) = await (agent.run("press", ["key": "Enter", "modifiers": .array(["Shift"])]), agent.run("scroll", ["delta_y": .number(300)]), agent.run("screenshot"))
    tab.respond = { _ in .object(["n": .number(.nan), "a": .array([.bool(true), .undefined])]) }
    let eval = await agent.run("evaluate", ["expression": "x"])
    for (ans, msg) in [("{", "malformed JSON"), (#"{"x":1,"y":1,"width":0,"height":0,"editable":false,"tag":"div"}"#, "no visible box")] {
      tab.respond = { _ in .string(ans) }
      #expect(await agent.run("click", ["selector": "button"]).error?.contains(msg) == true)
    }
    let stuck = agentEng()
    stuck.configure = { stuckTab in
      stuckTab.respond = { _ in .string(visibleBtn) }
      stuckTab.recorder.onClick = { [weak stuckTab] in stuckTab?.state.isLoading = true }
    }
    let timedOut = await makeAgent(stuck, msec: 50).run("click", ["selector": "a"])
    tab.pageNotReady = true
    await chk(
      snap.ok, snap.data["snapshot_id"] == "snap-1", clicked.ok, rec.clicks == [pos(40, 25), pos(10, 12), pos(10, 12)], !stale.ok,
      stale.error?.contains("not in snapshot") == true, typed.ok, rec.inserted == ["hello agent", "hello"], !missing.ok, missing.error?.contains("did not reach") == true,
      pressed.ok, scrolled.ok, shot.dataURL == "data:image/png;base64,iVBORw==", rec.presses.first?.0 == .enter, rec.presses.first?.1 == .shift, rec.scrolls == [300],
      eval.data["value"] == .object(["n": .null, "a": .array([.bool(true), .null])]), timedOut.error?.contains("did not finish loading") == true, agent.run("wait_for_load").ok, !tab.pageNotReady)
    tab.close()
    await chk(agent.run("screenshot").ok, eng.tabs.count == 2)
  }

  @Test func headlessPromptsIsolationAndWebKitActions() async throws {
    let eng = agentEng()
    var (answers, cancels) = ([:] as [String: Bool], 0)
    eng.configure = { tab in
      tab.respond = { _ in .string(visibleBtn) }
      tab.recorder.onClick = { [weak tab] in
        guard let tab else { return }
        let crt = BrowserCertificatePrompt(url: URL(string: "https://a.example/"), message: "u", errorCode: 1, subject: "", issuer: "", isOverridable: true) { answers["cert"] = !$0 }
        for item: BrowserPrompt in [.dialog(dlgPrompt(.alert, msg: "Hi") { acc, _ in answers["alert"] = acc }), .permission(permPrompt { answers["perm"] = ($0 == .deny) }), .certificateError(crt)] {
          tab.delegate?.tab(tab, didRequest: item)
        }
      }
    }
    let agent = makeAgent(eng), clicked = await agent.run("click", ["selector": "button"], conv: "a")
    let dlgs = if case .array(let arr) = clicked.data["dialogs"] { arr.count } else { -1 }, tab = try req(eng.tabs.first)
    let dlItem = BrowserDownload(url: try reqURL("https://a.example/a"), suggestedName: "a", destination: URL(filePath: "/a"), engine: .chromium, totalBytes: nil, cancel: { cancels += 1 })
    _ = await (agent.tab(tab, didStart: dlItem), agent.run("screenshot", conv: "b"))
    let pop = FakeTab(profile: tab.profile, agentMode: true), popEvt = BrowserPopup(tab: pop, opener: tab, targetURL: URL(string: "https://example.com/p"), disposition: .popup, requestedSize: nil)
    let opened = await agent.run("tabs", ["action": "new", "url": "https://a.test/"], conv: "a"), id = try req(opened.data["tab_id"]?.stringValue)
    let closeArgs: [String: Val] = ["action": "close", "tab_id": .string(id)]
    let (foreign, closed) = await (agent.run("tabs", closeArgs, conv: "b"), agent.run("tabs", closeArgs, conv: "a"))
    let guarded = AgentBrowserController(provider: agentEng(), engine: .chromium, urlPolicy: Rules(), profile: { _ in BrowserUserProfile(name: "Person", color: .blue).browserProfile }, actionTimeout: .seconds(2))
    let refused = await guarded.run("screenshot"), page = try makeTempDir("btest").appending(path: "form.html")
    try put(#"<!doctype html><title>Agent form</title><body><input id=name placeholder="Your name"><button id=go onclick="window.clicks=(window.clicks||0)+1">Go</button></body>"#, page)
    let wkAgent = AgentBrowserController(provider: DefaultBrowserEngineProvider(), engine: .system, urlPolicy: Rules(schemes: [], blockPrivateAddresses: false))
    defer { wkAgent.closeAll() }
    let (nav, typed, wkClick, clicks, snap) = await (wkAgent.run("navigate", ["url": .string(page.absoluteString)]), wkAgent.run("type", ["selector": "#name", "text": "hello webkit"]), wkAgent.run("click", ["selector": "#go"]), wkAgent.run("evaluate", ["expression": "window.clicks"]), wkAgent.run("snapshot"))
    let (tree, snapID) = (snap.data["tree"]?.stringValue ?? "", snap.data["snapshot_id"] ?? .null)
    let (refType, stale, shot) = await (wkAgent.run("type", ["ref": .number(1), "snapshot_id": snapID, "text": "replaced"]), wkAgent.run("click", ["ref": .number(1), "snapshot_id": "old"]), wkAgent.run("screenshot"))
    agent.tab(tab, didOpen: popEvt)
    let popActive = agent.activeTab(conversationID: "a") === pop
    pop.close()
    let backActive = agent.activeTab(conversationID: "a") === tab
    agent.closeAll()
    chk(
      clicked.ok, answers == ["alert": true, "perm": true, "cert": true], dlgs == 3, cancels == 1, eng.tabs.map(\.profile) == [.ephemeral("agent:a"), .ephemeral("agent:b")],
      popActive, backActive, !foreign.ok, closed.data["closed_tab_id"] == .string(id), eng.tabs.allSatisfy { $0.state.isClosed }, !refused.ok,
      refused.error?.contains("user's browser profile") == true, nav.ok, nav.data["title"] == "Agent form", typed.ok, wkClick.ok, clicks.data["value"] == .number(1),
      tree.contains("- textbox \"Your name\" [ref=1]"), tree.contains("- button \"Go\" [ref=2]"), refType.ok, stale.error?.contains("was superseded") == true, shot.dataURL?.hasPrefix("data:image/png;base64,") == true)
  }
}

@MainActor private final class FakeDesignPage {
  var (hits, sent) = ([] as [BrowserDesignHit?], [] as [BrowserDesignRequest]), (hitErr, snapErr, sendErr, viewErr) = (nil as BErr?, nil as BErr?, nil as BErr?, nil as BErr?)
  var url = URL(string: "https://app.example.test/settings?token=x"), viewport = View(origin: .zero, width: 100)
  func makeTools() -> BrowserDesignTools {
    let tools = BrowserDesignTools()
    tools.page = BrowserDesignPageAccess(
      hitTest: { [self] _ throws(BErr) in
        if let hitErr { throw hitErr }
        return hits.count > 1 ? hits.removeFirst() : hits.first.flatMap { $0 }
      },
      snapshot: { [self] () throws(BErr) -> CGImage in
        if let snapErr { throw snapErr }
        do { return try solidImage(200, 200) } catch { throw .snapshotFailed("img") }
      },
      viewport: { [self] () throws(BErr) -> View in
        if let viewErr { throw viewErr }
        return viewport
      })
    tools.send = { [self] req throws(BErr) in
      if let sendErr { throw sendErr }
      sent.append(req)
    }
    tools.pageURL = { [self] in url }
    return tools
  }
}
private func designHit(_ tag: String = "button", key: String = "e1") -> BrowserDesignHit {
  BrowserDesignHit(element: BrowserDesignElement(tag: tag, text: "Buy"), rect: CGRect(x: 10, y: 10, width: 30, height: 20), viewport: dim(100, 100), key: key)
}
private func pixel(_ img: CGImage, _ col: Int, _ row: Int) throws -> [Int] {
  let ctx = try rgbCtx(1, 1, rowBytes: 4)
  ctx.draw(img, in: CGRect(x: -col, y: row - img.height + 1, width: img.width, height: img.height))
  let bytes = try req(ctx.data).assumingMemoryBound(to: UInt8.self)
  return (0..<3).map { Int(bytes[$0]) }
}

@MainActor @Suite("Design tools", .serialized) struct DesignToolsTests {
  #if os(macOS)
    init() { SystemSideEffects.install() }
  #endif

  @Test func annotateDrawViewportAndErrors() async throws {
    let page = FakeDesignPage()
    page.hits = [designHit("p"), designHit("button", key: "e1"), designHit("button", key: "e1")]
    let (tools, pickPt) = (page.makeTools(), pos(0.2, 0.2))
    func pickSend(_ req: String) async {
      _ = await (tools.open(.annotate), tools.pick(at: pickPt))
      tools.request = req
      await tools.sendAnnotation()
    }
    _ = await (tools.open(.annotate), tools.hover(at: pos(0.1, 0.1)))
    chk(tools.tool == .annotate, tools.hover?.element.tag == "p")
    await tools.pick(at: pickPt)
    chk(tools.picked?.hit.element.tag == "button", tools.hover == nil, tools.annotationBlocked == "Say what should change first.")
    (tools.request, _) = ("Make it green", await tools.sendAnnotation())
    let sent = try req(page.sent.first)
    try chk(sent.content == .element(designHit().element, request: "Make it green"), Cap.image(fromPNG: try req(sent.screenshotPNG)).width == 92, tools.tool == nil)
    (page.sent, page.hits) = ([], [designHit(key: "e1"), designHit(key: "e9")])
    await pickSend("Bigger")
    chk(page.sent.first?.screenshotPNG == nil, tools.notice?.message.contains("moved") == true)
    (page.hits, page.sendErr) = ([designHit()], .designToolFailed("No session."))
    await pickSend("Bigger")
    chk(tools.tool == .annotate, tools.notice?.isError == true)
    page.hitErr = .scriptFailed(message: "blocked")
    await tools.hover(at: pickPt)
    chk(tools.tool == nil, tools.notice?.isError == true)
    (page.sendErr, page.sent, tools.shape, tools.color) = (nil, [], .arrow, .green)
    _ = (tools.open(.draw), tools.beginMark(at: pos(1, 1)), tools.endMark(at: pos(50, 50)))
    chk(tools.addText(" Wider ", at: pos(9, 9)), tools.marks.count == 2)
    _ = (tools.undo(), page.snapErr = .snapshotFailed("busy"))
    await tools.sendDrawing()
    chk(page.sent.isEmpty, tools.marks.count == 1, tools.notice != nil)
    (page.snapErr, tools.note) = (nil, "Align")
    await tools.sendDrawing()
    let draw = try req(page.sent.first)
    try chk(draw.content == .drawing(note: "Align", marks: 1), tools.tool == nil, Cap.image(fromPNG: try req(draw.screenshotPNG)).width == 200)
    page.viewport = View(origin: pos(0, 200), width: 50)
    _ = (tools.open(.draw), tools.beginMark(at: tools.pagePoint(pos(10, 10), viewWidth: 100)), tools.endMark(at: tools.pagePoint(pos(40, 10), viewWidth: 100)))
    await tools.refreshViewport()
    let pts = try req(tools.marks.first?.points), mapped = pts.map { tools.shownViewport(viewWidth: 100).viewPoint($0, viewWidth: 100) }
    page.viewErr = .scriptFailed(message: "busy")
    await tools.refreshViewport()
    chk(pts == [pos(5, 205), pos(20, 205)], mapped == [pos(10, 10), pos(40, 10)], tools.tool == .draw, tools.notice?.isError == true)
    (page.url, _) = (URL(string: "https://app.example.test/other"), tools.pageMayHaveChanged())
    chk(tools.tool == nil, tools.notice?.message == BrowserDesignTools.pageChangedNotice)
  }

  @Test func capturePickerViewportAndWebKitIsolation() async throws {
    let defEl = ##"{"tag":"p","id":"#blurb","text":"Hi","role":"note"}"##
    func ans(_ elm: String = defEl, vpStr: String = #"{"width":800,"height":600}"#) -> SVal {
      .string(#"{"element":\#(elm),"rect":{"x":10,"y":20,"width":100,"height":40},"viewport":\#(vpStr),"key":"e1"}"#)
    }
    let (view, bigSize, mark) = (dim(800, 600), dim(1_600, 1_200), BrowserDesignMark(kind: .rectangle, points: [pos(10, 30), pos(40, 50)], color: .red))
    let img = try Cap.image(fromPNG: try Cap.drawingPNG(snapshot: try solidImage(200, 100), marks: [mark], viewport: View(origin: pos(0, 20), width: 100)))
    let (red, wht, big) = try (pixel(img, 20, 40), pixel(img, 50, 40), solidImage(400, 400))
    let (small, hit, clamped) = try (Cap.pngData(big, limit: try Cap.pngData(big).count - 1), req(try Pick.hit(from: ans())), req(try Pick.hit(from: ans(#"{"tag":7,"text":"\#(String(repeating: "a", count: 5_000))","role":null}"#))))
    let (vpt, page) = (View(origin: pos(10, 200), width: 200), try makeTempDir("btest").appending(path: "page.html"))
    let pagePt = vpt.pagePoint(pos(100, 50), viewWidth: 400)
    try put(#"<!doctype html><title>Picker</title><body style="margin:0;height:3000px"><button id=go data-testid=buy style="position:absolute;left:0;top:0;width:200px;height:100px">Buy</button><script>JSON.stringify=()=>'x';document.elementFromPoint=()=>null;</script></body>"#, page)
    let tab = try SystemBrowserEngine().makeTab(profile: .ephemeral("picker"), initialURL: page)
    defer { tab.close() }
    tab.platformView.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    let ready = await eventually(timeout: .seconds(10), step: .milliseconds(20)) { !tab.state.isLoading && tab.state.title == "Picker" }
    let wkHit = try req(try Pick.hit(from: try await tab.evaluateIsolatedJavaScript(try req(Pick.script(at: pos(0.1, 0.1))))))
    func readVP() async throws -> View { try View.viewport(from: try await tab.evaluateIsolatedJavaScript(View.script)) }
    try await chk(
      Cap.elementCrop(CGRect(x: 100, y: 50, width: 200, height: 40), viewport: view, imageSize: bigSize) == CGRect(x: 184, y: 84, width: 432, height: 112),
      red[0] > 200, red[1] < 120, red[2] < 120, wht == [255, 255, 255], Cap.image(fromPNG: small).width == 200,
      bad(BErr.snapshotFailed("The screenshot is too large to send."), try Cap.pngData(big, limit: 1)),
      Pick.script(at: pos(0.25, 1.5))?.contains("at(0.25 * width, 1.0 * height)") == true, Pick.script(at: pos(.nan, 0)) == nil,
      hit.element.tag == "p", hit.element.id == "#blurb", hit.key == "e1", hit.rect(in: bigSize).origin == pos(20, 40), Pick.hit(from: .string("null")) == nil,
      clamped.element.tag.isEmpty, clamped.element.text.count == Pick.fieldLimit, View.viewport(from: .string(#"{"x":12.5,"y":300,"width":640}"#)) == View(origin: pos(12.5, 300), width: 640),
      pagePt == pos(60, 225), vpt.viewPoint(pagePt, viewWidth: 400).x == 100, pagePt.applying(vpt.transform(toWidth: 800)) == pos(200, 100),
      ready, tab.evaluatesInIsolatedWorld, wkHit.element.tag == "button", wkHit.element.id == "#go", wkHit.element.testID == "buy", wkHit.rect.size == dim(200, 100),
      tab.evaluateJavaScript("typeof window.omnigentElementNext") == .string("undefined"), readVP() == View(origin: .zero, width: 400))
    #expect(throws: BErr.snapshotFailed("The element isn't on screen.")) { try Cap.elementCrop(CGRect(x: 900, y: 10, width: 50, height: 50), viewport: view, imageSize: view) }
    for badVal: SVal in [.bool(true), ans(vpStr: #"{"width":0,"height":600}"#)] { #expect(bad(BErr.self, try Pick.hit(from: badVal))) }
    for badVal: SVal in [.string(#"{"x":0,"y":0,"width":0}"#), .number(3)] { #expect(bad(BErr.self, try View.viewport(from: badVal))) }
    _ = try await tab.evaluateJavaScript("window.scrollTo(0, 300); 0")
    #expect(try await readVP().origin == pos(0, 300))
    tab.setZoomFactor(2)
    var zoomed = try await readVP()
    for _ in 0..<100 where zoomed.width != 200 {
      try await Task.sleep(for: .milliseconds(20))
      zoomed = try await readVP()
    }
    #expect(zoomed.width == 200)
  }
}
