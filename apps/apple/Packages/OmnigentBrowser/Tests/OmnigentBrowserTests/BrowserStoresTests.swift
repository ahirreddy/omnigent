import Foundation
import OmnigentViewTesting
import Security
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
  import UniformTypeIdentifiers
#endif

@MainActor
private final class FakeKeychain {
  var copyAnswer: (status: OSStatus, item: CFTypeRef?) = (errSecItemNotFound, nil)
  var deleteStatus = errSecSuccess
  var copied: [[String: Any]] = []
  var added: [[String: Any]] = []
  var order: [String] = []
  var calls: KeychainItemCalls {
    KeychainItemCalls(
      copyMatching: { [self] qry in
        copied.append(qry)
        return copyAnswer
      },
      add: { [self] item in
        added.append(item)
        order.append("add")
        return errSecSuccess
      },
      delete: { [self] _ in
        order.append("delete")
        return deleteStatus
      })
  }
}
#if os(macOS)
  private final class FailingCredentialStore: BrowserCredentialStore {
    func credential(for space: BrowserProtectionSpace) throws(BrowserError) -> BrowserCredential? {
      throw .credentialStoreFailed("locked")
    }
    func save(_ credential: BrowserCredential, for space: BrowserProtectionSpace)
      throws(BrowserError)
    { throw .credentialStoreFailed("locked") }
    func removeCredential(for space: BrowserProtectionSpace) throws(BrowserError) {
      throw .credentialStoreFailed("locked")
    }
  }
  @MainActor
  private struct SheetRig {
    let pres: BrowserPromptPresenter
    let tab: FakeTab
    let win: NSWindow
    init(creds: any BrowserCredentialStore = InMemoryBrowserCredentialStore()) throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      pres = makePresenter(try testDefaults(), creds: creds)
      pres.downloadSettings.askBeforeDownload = true
      tab = FakeTab(kind: .system, profile: .server("sheets"))
      win = NSWindow(
        contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 300),
        styleMask: [.borderless], backing: .buffered, defer: false)
      win.isReleasedWhenClosed = false
      win.contentView = tab.platformView
    }
  }
#endif

@MainActor
@Suite("Browser stores, keychain, and prompt presenter", .serialized)
struct BrowserStoresTests {
  private func mkSpace(_ host: String, _ port: Int, _ sec: Bool) -> BrowserProtectionSpace {
    BrowserProtectionSpace(
      host: host, port: port, realm: "Staff", scheme: "basic", isProxy: false, isSecure: sec)
  }
  private func mkDLPrompt(_ name: String, _ ans: @escaping (URL?) -> Void) -> BrowserDownloadPrompt
  {
    BrowserDownloadPrompt(url: nil, suggestedName: name, mimeType: "", totalBytes: nil, answer: ans)
  }
  private func mkCert(_ over: Bool, _ ans: @escaping (Bool) -> Void = { _ in })
    -> BrowserCertificatePrompt
  {
    BrowserCertificatePrompt(
      url: URL(string: "https://bad.test"), message: "u", errorCode: -202, subject: "", issuer: "",
      isOverridable: over, answer: ans)
  }

  @Test func profilesAndPersistenceFailures() async throws {
    let dir = try tmpDir()
    let file = dir.appending(path: "profiles.json")
    let store = BrowserProfileStore(fileURL: file)
    let first = store.profiles[0]
    #expect(store.profiles.map(\.name) == ["Personal"] && store.defaultProfileID == first.id)
    let work = try store.create(name: "  Work ", color: .orange, avatar: .symbol("briefcase.fill"))
    var renamed = work
    renamed.name = "Day Job"
    renamed.color = .teal
    renamed.avatar = .emoji("🛠")
    try store.update(renamed)
    try store.setDefault(work.id)
    let rel = BrowserProfileStore(fileURL: file)
    #expect(work.name == "Work" && work.initials == "W" && rel.defaultProfileID == work.id)
    #expect(rel.profiles.map(\.name) == ["Personal", "Day Job"])
    #expect(rel.profile(id: work.id)?.avatar == .emoji("🛠"))
    #expect(rel.profile(for: work.browserProfile)?.id == work.id)
    #expect(rel.profile(for: .ephemeral("x")) == nil)
    let prof = first.browserProfile
    #expect(prof.storageKey != work.browserProfile.storageKey)
    #expect(BrowserUserProfile.isUserProfile(prof))
    #expect(!BrowserUserProfile.isUserProfile(.ephemeral("agent:1")))
    #expect(throws: BrowserError.self) { try rel.create(name: "   ", color: .red) }
    let unknown = UUID(uuid: UUID_NULL)
    await #expect(throws: BrowserError.profileNotFound(unknown)) {
      try await rel.delete(id: unknown)
    }
    try await rel.delete(id: work.id)
    #expect(rel.profiles.count == 1 && rel.defaultProfileID == rel.profiles[0].id)
    await #expect(throws: BrowserError.self) { try await rel.delete(id: rel.profiles[0].id) }
    let dmgFile = dir.appending(path: "bad.json")
    try Data("{bad".utf8).write(to: dmgFile)
    let recovered = BrowserProfileStore(fileURL: dmgFile)
    let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    #expect(recovered.lastError != nil && names.contains { $0.hasPrefix("bad.json.damaged-") })
    let verFile = dir.appending(path: "v.json")
    try Data(#"{"version": 99, "value": [1]}"#.utf8).write(to: verFile)
    #expect(throws: BrowserError.restoreStateUnsupported(version: 99)) {
      _ = try BrowserPersistentFile<[Int]>(url: verFile, version: 1).load()
    }
    let unwritable = try unwritablePath()
    let pFile = BrowserPersistentFile<[String]>(
      url: unwritable, version: 1, debounce: .milliseconds(5))
    var reported: BrowserError?
    pFile.onError = { reported = $0 }
    pFile.schedule(["value"])
    let gotErr = try await waitUntil { reported != nil }
    #expect(pFile.hasPendingWrite && gotErr && pFile.lastError == reported)
    #expect(throws: BrowserError.self) { try pFile.flush() }
    try FileManager.default.removeItem(at: unwritable.deletingLastPathComponent())
    try pFile.flush()
    let loaded = try pFile.load()
    #expect(!pFile.hasPendingWrite && pFile.lastError == nil && loaded == ["value"])
  }

  @Test func historyBookmarksImportsAndOmnibox() throws {
    let dir = try tmpDir()
    let (hFile, bFile) = (dir.appending(path: "h.json"), dir.appending(path: "b.json"))
    let (hist, now) = (BrowserHistoryStore(fileURL: hFile), Date())
    let swiftURL = try testURL("https://swift.org/")
    let exURL = try testURL("https://example.com/swift")
    hist.recordVisit(url: swiftURL, title: "Swift", at: now.addingTimeInterval(-7_200))
    hist.recordVisit(url: swiftURL, title: "Swift", at: now.addingTimeInterval(-300))
    hist.recordVisit(url: exURL, title: "Example", typed: true, at: now)
    hist.recordVisit(url: exURL, title: "", typed: true, at: now.addingTimeInterval(5))
    hist.updateTitle("Example 2", for: exURL)
    hist.recordVisit(url: try testURL("about:blank"), title: "", at: now)
    #expect(hist.visits.count == 3 && hist.visits[0].title == "Example 2" && hist.visits[0].typed)
    #expect(hist.search("swi", now: now).first?.url == swiftURL)
    #expect(hist.search("example swift", now: now).map(\.url) == [exURL])
    let store = BrowserBookmarkStore(fileURL: bFile)
    let added = try store.toggle(url: swiftURL, title: "Swift")
    let folder = try store.addFolder(title: "Docs")
    let inner = try store.addFolder(title: "Inner", to: folder.id)
    try store.move(id: try #require(store.bookmark(for: swiftURL)).id, to: folder.id)
    try store.update(id: folder.id, title: "Ref")
    let bRel = BrowserBookmarkStore(fileURL: bFile)
    #expect(added && bRel.bar.children?.map(\.title) == ["Ref"] && bRel.search("swift").count == 1)
    let tabID = UUID()
    let open = BrowserOmniboxOpenTab(
      id: tabID, profileID: UUID(), title: "Swift Forums",
      url: try testURL("https://forums.swift.org/"))
    let sugg = BrowserOmnibox.suggestions(
      for: "swift", searchEngine: .google, history: hist, bookmarks: bRel, openTabs: [open])
    #expect(sugg.map(\.kind) == [.search, .openTab(tabID), .bookmark, .history])
    try hist.flush()
    let hRel = BrowserHistoryStore(fileURL: hFile)
    hRel.removeAll(since: now.addingTimeInterval(-3_600))
    try hRel.flush()
    #expect(BrowserHistoryStore(fileURL: hFile).visits.map(\.title) == ["Swift"])
    #expect(hRel.origins.map(\.absoluteString) == ["https://swift.org"])
    let untoggled = try bRel.toggle(url: swiftURL, title: "Swift")
    #expect(!untoggled && !bRel.isBookmarked(swiftURL))
    #expect(throws: BrowserError.self) { try bRel.remove(id: bRel.bar.id) }
    #expect(throws: BrowserError.self) { try bRel.move(id: folder.id, to: inner.id) }
    try bRel.removeAll()
    #expect(bRel.allBookmarks.isEmpty && bRel.allFolders.count == 2)
    let chrome =
      #"<DL><DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bar</H3><DL><DT><A HREF="https://swift.org/">"#
      + #"Swift &amp; Co</A><DT><H3>News</H3><DL><DT><A HREF="https://news.example/">N</A></DL></DL>"#
      + #"<DT><H3>Other</H3><DL><DT><A HREF="https://other.example/a?b=1&amp;c=2">O</A>"#
      + #"<DT><A HREF="javascript:alert(1)">BM</A></DL></DL>"#
    let imp = BrowserBookmarkStore(fileURL: nil)
    #expect(try imp.importHTML(Data(chrome.utf8)) == 4)
    let expNested = try testURL("https://other.example/a?b=1&c=2")
    #expect(imp.bar.children?.map(\.title) == ["Swift & Co", "News"])
    #expect(imp.other.children?.first?.children?.first?.children?.first?.url == expNested)
    #expect(throws: BrowserError.self) { try imp.importHTML(Data("hello".utf8)) }
    for (raw, exp): (String, String?) in [
      ("example.com/path?q=1", "https://example.com/path?q=1"),
      ("localhost:8080/api", "http://localhost:8080/api"), ("192.168.1.10", "http://192.168.1.10"),
      ("about:blank", "about:blank"), ("swift concurrency", nil), ("javascript:alert(1)", nil),
    ] { #expect(BrowserOmnibox.likelyURL(raw)?.absoluteString == exp) }
    let ddg = BrowserOmnibox.interpret("swift & c++", searchEngine: .duckDuckGo)
    let ddgURL = try testURL("https://duckduckgo.com/?q=swift%20%26%20c%2B%2B")
    #expect(ddg == .search(query: "swift & c++", url: ddgURL))
    #expect(BrowserOmnibox.interpret("   ", searchEngine: .google) == nil)
    let okTpl = BrowserSearchEngine.isValidTemplate("https://search.example/?q=%s")
    #expect(okTpl && !BrowserSearchEngine.isValidTemplate("ftp://x/%s"))
    let settings = BrowserSettings(defaults: try testDefaults())
    (settings.searchEngineID, settings.customSearchTemplate) = ("custom", "invalid")
    #expect(settings.searchEngine.id == BrowserSearchEngine.google.id)
    settings.customSearchTemplate = "https://search.example/?q=%s"
    #expect(settings.searchEngine.id == "custom")
  }

  @Test func keychainPermissionsDownloadsAndPresenterCore() throws {
    func attr(_ dict: [String: Any], _ key: CFString) -> Any? { dict[key as String] }
    let (secure, plain) = (mkSpace("a.example", 8443, true), mkSpace("b.example", 80, false))
    let keyc = FakeKeychain()
    let store = KeychainBrowserCredentialStore(itemDescription: "Tests", calls: keyc.calls)
    let miss = try store.credential(for: secure)
    let first = try #require(keyc.copied.first)
    #expect(miss == nil && attr(first, kSecAttrServer) as? String == "a.example")
    #expect(attr(first, kSecAttrProtocol) as? String == kSecAttrProtocolHTTPS as String)
    let rawItem: [String: Any] = [
      kSecAttrAccount as String: "owl", kSecValueData as String: Data("pässword".utf8),
    ]
    keyc.copyAnswer = (errSecSuccess, rawItem as CFDictionary)
    let gotCred = try store.credential(for: secure)
    #expect(gotCred == BrowserCredential(username: "owl", password: "pässword"))
    let cred = BrowserCredential(username: "owl", password: "pw")
    try store.save(cred, for: secure)
    let saved = try #require(keyc.added.first)
    #expect(keyc.order == ["delete", "add"] && attr(saved, kSecAttrAccount) as? String == "owl")
    keyc.deleteStatus = errSecAuthFailed
    #expect(throws: BrowserError.self) { try store.save(cred, for: secure) }
    keyc.deleteStatus = errSecItemNotFound
    try store.removeCredential(for: plain)
    for status in [errSecSuccess, errSecAuthFailed] {
      keyc.copyAnswer = (status, nil)
      #expect(throws: BrowserError.self) { _ = try store.credential(for: secure) }
    }
    let defs = try testDefaults()
    let permStore = BrowserPermissionStore(defaults: defs)
    let (srv, agt) = (BrowserProfile.server("s1"), BrowserProfile.ephemeral("agent:1"))
    permStore.record(.deny, for: [.camera, .microphone], origin: "https://a.test", profile: srv)
    permStore.record(.allow, for: .notifications, origin: "https://a.test", profile: agt)
    let reopened = BrowserPermissionStore(defaults: defs)
    #expect(reopened.decision(for: .camera, origin: "https://a.test", profile: srv) == .deny)
    #expect(reopened.decision(for: .notifications, origin: "https://a.test", profile: agt) == nil)
    reopened.reset(profile: srv)
    let norm = BrowserPermissionStore.origin(of: URL(string: "HTTPS://Meet.Example:8443/x?y"))
    #expect(reopened.decisions(for: srv).isEmpty && norm == "https://meet.example:8443")
    let (dlCfg, folder) = (BrowserDownloadSettings(defaults: defs), try tmpDir())
    defer { try? FileManager.default.removeItem(at: folder) }
    (dlCfg.directory, dlCfg.askBeforeDownload) = (folder, true)
    let reread = BrowserDownloadSettings(defaults: defs)
    #expect(reread.directory.path == folder.path && reread.askBeforeDownload)
    for (raw, safe) in [("../../etc/passwd", "passwd"), (".hidden", "hidden"), ("", "download")] {
      #expect(BrowserDownloadSettings.safeFileName(raw) == safe)
    }
    try Data().write(to: dlCfg.uniqueDestination(for: "report.pdf"))
    #expect(dlCfg.uniqueDestination(for: "report.pdf").lastPathComponent == "report 2.pdf")
    func mkDL(_ name: String) -> BrowserDownload {
      BrowserDownload(
        url: nil, suggestedName: name, destination: URL(filePath: "/tmp/\(name)"), engine: .system,
        totalBytes: nil, cancel: {})
    }
    let center = BrowserDownloadCenter()
    let (run, done) = (mkDL("a"), mkDL("b"))
    done.state = .complete
    center.add(run)
    center.add(done)
    #expect(center.hasActiveDownloads)
    center.clearFinished()
    #expect(center.items.map(\.id) == [run.id])
  }

  @Test func promptPresenterCore() throws {
    let (plain, folder) = (mkSpace("b.example", 80, false), try tmpDir())
    defer { try? FileManager.default.removeItem(at: folder) }
    let creds = InMemoryBrowserCredentialStore()
    let pres = makePresenter(try testDefaults(), creds: creds)
    let tab = FakeTab(kind: .system, profile: .server("s"))
    pres.permissionStore.record(
      .allow, for: .camera, origin: "https://a.test", profile: tab.profile)
    var permAns: BrowserPermissionAnswer?
    pres.tab(tab, didRequest: .permission(permPrompt { permAns = $0 }))
    pres.downloadSettings.directory = folder
    var dest: URL?
    pres.tab(tab, didRequest: .download(mkDLPrompt("a.zip") { dest = $0 }))
    var proceeded = true
    pres.tab(tab, didRequest: .certificateError(mkCert(true) { proceeded = $0 }))
    pres.allowsCertificateOverrides = false
    pres.resolveInterstitial(for: tab, proceed: true)
    #expect(permAns == .allow && dest == folder.appending(path: "a.zip"))
    #expect(!proceeded && pres.interstitial(for: tab) == nil)
    let auth = BrowserAuthPrompt(space: plain) { _ in }
    let cred = BrowserCredential(username: "u", password: "p")
    pres.rememberCredential(cred, for: auth, tab: FakeTab(kind: .system, profile: .ephemeral("e")))
    #expect(creds.credential(for: plain) == nil)
    pres.rememberCredential(cred, for: auth, tab: tab)
    #expect(creds.credential(for: plain) == cred)
    var once = 0
    let dlg = dlgPrompt(.confirm) { _, _ in once += 1 }
    dlg.accept()
    dlg.cancel()
    let withdrawn = BrowserColorPrompt(initialColor: "#000000") { _ in once += 1 }
    withdrawn.withdraw(reason: "navigated")
    withdrawn.choose("#ffffff")
    #expect(once == 1 && withdrawn.cancellationReason == "navigated")
  }

  #if os(macOS)
    @Test func macOSSheetsDialogsPermissionsAuthAndQueue() throws {
      let rig = try SheetRig()
      defer { rig.win.close() }
      let (pres, tab) = (rig.pres, rig.tab)
      var dlgAns: [String?] = []
      let origin = try testURL("https://a.example/")
      for kind: BrowserDialogKind in [.alert, .confirm, .prompt, .beforeUnload] {
        let dlg = dlgPrompt(kind, origin: origin, msg: "Hi", def: "typed") { acc, txt in
          dlgAns.append(acc ? txt ?? "ok" : nil)
        }
        pres.tab(tab, didRequest: .dialog(dlg))
      }
      #expect(dlgAns == ["ok", "ok", "typed", "ok"])
      var permAns: [BrowserPermissionAnswer] = []
      let askPerm = {
        let req = permPrompt([.camera, .microphone], origin: "https://a.example") {
          permAns.append($0)
        }
        pres.tab(tab, didRequest: .permission(req))
      }
      SystemSideEffects.answer(alert: .cancel)
      askPerm()
      let camDec = pres.permissionStore.decision(
        for: .camera, origin: "https://a.example", profile: tab.profile)
      #expect(camDec == nil)
      SystemSideEffects.reset()
      askPerm()
      let alerts = SystemSideEffects.record.alertMessages.count
      askPerm()
      let sameAlerts = SystemSideEffects.record.alertMessages.count == alerts
      #expect(permAns == [.dismiss, .allow, .allow] && sameAlerts)
      let space = mkSpace("site.example", 443, true)
      func askAuth(_ store: any BrowserCredentialStore) throws -> (
        BrowserCredential?, BrowserError?
      ) {
        let authRig = try SheetRig(creds: store)
        defer { authRig.win.close() }
        var got: BrowserCredential?
        let prompt = BrowserAuthPrompt(space: space) { got = $0 }
        authRig.pres.tab(authRig.tab, didRequest: .authentication(prompt))
        return (got, authRig.tab.state.lastError)
      }
      let memStore = InMemoryBrowserCredentialStore()
      let saved = BrowserCredential(username: "ada", password: "lovelace")
      memStore.save(saved, for: space)
      #expect(try askAuth(memStore).0 == saved)
      #expect(try askAuth(FailingCredentialStore()).1 == .credentialStoreFailed("locked"))
      var qAns: [String?] = []
      let color = BrowserColorPrompt(initialColor: "#000000") { qAns.append($0) }
      pres.tab(tab, didRequest: .color(color))
      let fin = dlgPrompt { _, _ in qAns.append("finished") }
      let wdr = dlgPrompt { _, _ in qAns.append("withdrawn") }
      let wait = dlgPrompt { _, _ in qAns.append("waiting") }
      for dlg in [fin, wdr, wait] { pres.tab(tab, didRequest: .dialog(dlg)) }
      fin.cancel()
      qAns.removeAll()
      pres.tab(tab, didCancel: .dialog(wdr))
      pres.tab(tab, didCancel: .color(color))
      NotificationCenter.default.post(
        name: NSWindow.willCloseNotification, object: NSColorPanel.shared)
      #expect(qAns == ["#000000", "waiting"])
      let chooser = BrowserFileChooserPrompt(
        mode: .open, allowedExtensions: ["png", "zzznotreal"],
        allowedMIMETypes: ["image/*", "application/pdf"], suggestedName: ""
      ) { _ in }
      let types = BrowserPromptPresenter.contentTypes(chooser)
      #expect(types.contains(.png) && types.contains(.image) && types.contains(.pdf))
      pres.downloadSettings.askBeforeDownload = false
      pres.downloadSettings.directory = try unwritablePath("sub")
      var dest: URL? = URL(filePath: "/tmp")
      pres.tab(tab, didRequest: .download(mkDLPrompt("f.zip") { dest = $0 }))
      #expect(dest == nil && tab.state.lastError?.tag == "downloadFailed")
      let cert = mkCert(false)
      pres.tab(tab, didRequest: .certificateError(cert))
      #expect(pres.interstitial(for: tab) != nil)
      pres.tab(tab, didCancel: .certificateError(cert))
      #expect(pres.interstitial(for: tab) == nil)
      let popTab = FakeTab(kind: .system, profile: tab.profile)
      let popup = BrowserPopup(
        tab: popTab, opener: tab, targetURL: try testURL("https://pop.example/"),
        disposition: .popup, requestedSize: CGSize(width: 320, height: 240))
      var handled = 0
      pres.onOpenPopup = { _ in handled += 1 }
      pres.tab(tab, didOpen: popup)
      #expect(handled == 1 && SystemSideEffects.record.shownWindowTitles.isEmpty)
      pres.onOpenPopup = nil
      pres.tab(tab, didOpen: popup)
      #expect(SystemSideEffects.record.shownWindowTitles.last == "pop.example")
      try #require(NSApp.windows.last { $0.title == "pop.example" }).close()
      #expect(popTab.state.isClosed)
      tab.platformView.removeFromSuperview()
      rig.win.contentView = nil
      var denied = 0
      pres.tab(tab, didRequest: .dialog(dlgPrompt { _, _ in denied += 1 }))
      #expect(denied == 1 && tab.state.lastError?.tag == "featureUnsupported")
    }
  #endif
}
