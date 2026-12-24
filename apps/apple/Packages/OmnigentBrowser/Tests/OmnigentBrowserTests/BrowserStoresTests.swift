import Foundation
import Security
import Testing

@testable import OmnigentBrowser

func temporaryDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appending(
    path: "OmnigentBrowserTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

private func unwritablePath() throws -> URL {
  let blocker = try temporaryDirectory().appending(path: "blocker")
  try Data("a file".utf8).write(to: blocker)
  return blocker.appending(path: "store.json")
}

@MainActor
@Suite("Profiles store")
struct ProfileStoreTests {
  @Test func lifecyclePersistenceLookupReorderAndIsolation() throws {
    let file = try temporaryDirectory().appending(path: "profiles.json")
    let store = BrowserProfileStore(fileURL: file)
    #expect(store.profiles.map(\.name) == ["Personal"])
    #expect(store.defaultProfileID == store.profiles[0].id)

    let work = try store.create(name: "  Work ", color: .orange, avatar: .symbol("briefcase.fill"))
    #expect(work.name == "Work" && work.initials == "W")
    var renamed = work
    renamed.name = "Day Job"
    renamed.color = .teal
    renamed.avatar = .emoji("🛠")
    try store.update(renamed)
    try store.setDefault(work.id)

    let reloaded = BrowserProfileStore(fileURL: file)
    #expect(reloaded.profiles.map(\.name) == ["Personal", "Day Job"])
    #expect(reloaded.profile(id: work.id)?.avatar == .emoji("🛠"))
    #expect(reloaded.defaultProfileID == work.id)
    #expect(reloaded.profile(for: work.browserProfile)?.id == work.id)
    #expect(reloaded.profile(for: .ephemeral("nobody")) == nil)

    try reloaded.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
    #expect(reloaded.profiles.map(\.id) == [work.id, store.profiles[0].id])

    let first = store.profiles[0].browserProfile
    #expect(first != work.browserProfile && first.persistence == .persistent)
    #expect(first.storageKey != work.browserProfile.storageKey)
    #expect(BrowserUserProfile.isUserProfile(first))
    #expect(!BrowserUserProfile.isUserProfile(.ephemeral("agent:conversation")))
  }

  @Test func validationDeletionAndDefaultFallback() async throws {
    let store = BrowserProfileStore(fileURL: try temporaryDirectory().appending(path: "p.json"))
    #expect(throws: BrowserError.self) { try store.create(name: "   ", color: .red) }
    await #expect(throws: BrowserError.self) { try await store.delete(id: store.profiles[0].id) }
    let unknown = UUID(uuid: UUID_NULL)
    await #expect(throws: BrowserError.profileNotFound(unknown)) { try await store.delete(id: unknown) }
    #expect(throws: BrowserError.self) {
      try store.update(BrowserUserProfile(name: "Stranger", color: .blue))
    }

    let work = try store.create(name: "Work", color: .orange)
    try store.setDefault(work.id)
    try await store.delete(id: work.id)
    #expect(store.profiles.count == 1 && store.defaultProfileID == store.profiles[0].id)
  }

  @Test func damagedFileMovedAsideAndNewerVersionRejected() throws {
    let directory = try temporaryDirectory()
    let file = directory.appending(path: "profiles.json")
    try Data("{not json".utf8).write(to: file)
    let store = BrowserProfileStore(fileURL: file)
    #expect(store.lastError != nil && store.profiles.count == 1)
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(names.contains { $0.hasPrefix("profiles.json.damaged-") })

    let versioned = directory.appending(path: "v.json")
    try Data(#"{"version": 99, "value": [1]}"#.utf8).write(to: versioned)
    #expect(throws: BrowserError.restoreStateUnsupported(version: 99)) {
      _ = try BrowserPersistentFile<[Int]>(url: versioned, version: 1).load()
    }
  }
}

@MainActor
@Suite("History store")
struct HistoryStoreTests {
  @Test func recordsDedupesSearchesAndUpdatesTitles() throws {
    let store = BrowserHistoryStore(fileURL: nil)
    let now = Date()
    store.recordVisit(
      url: try testURL("https://swift.org/"), title: "Swift", at: now.addingTimeInterval(-600))
    store.recordVisit(
      url: try testURL("https://swift.org/"), title: "Swift", at: now.addingTimeInterval(-300))
    store.recordVisit(url: try testURL("https://example.com/swift"), title: "Example", at: now)
    store.recordVisit(
      url: try testURL("https://example.com/swift"), title: "Example 2",
      at: now.addingTimeInterval(5))
    store.recordVisit(url: try testURL("about:blank"), title: "", at: now)
    #expect(store.visits.count == 3 && store.visits[0].title == "Example 2")
    let results = store.search("swi", now: now)
    #expect(results.first?.url == (try testURL("https://swift.org/")) && results.count == 2)
    #expect(
      store.search("example swift", now: now).map(\.url) == [
        try testURL("https://example.com/swift")
      ])

    let untitled = try testURL("https://a.example/")
    store.recordVisit(url: untitled, title: "", at: now.addingTimeInterval(10))
    store.updateTitle("Later", for: untitled)
    #expect(store.visits.first?.title == "Later")
  }

  @Test func groupsVisitsAcrossLocalMidnightAndClearsByTime() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let date = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 10)))
    let nextDay = try #require(calendar.date(byAdding: .day, value: 1, to: date))
    let url = try testURL("https://example.org/")
    let days = BrowserHistoryStore.visitsByDay(
      [
        BrowserHistoryVisit(url: url, title: "Morning", date: date),
        BrowserHistoryVisit(url: url, title: "After midnight", date: nextDay),
        BrowserHistoryVisit(url: url, title: "Before midnight", date: nextDay.addingTimeInterval(-1)),
      ], calendar: calendar)
    #expect(days.map(\.day) == [nextDay, date])
    #expect(
      days.map { $0.visits.map(\.title) } == [["After midnight"], ["Morning", "Before midnight"]])

    let file = try temporaryDirectory().appending(path: "history.json")
    let store = BrowserHistoryStore(fileURL: file)
    store.recordVisit(
      url: try testURL("https://old.example/"), title: "Old",
      at: Date().addingTimeInterval(-7_200))
    store.recordVisit(url: try testURL("https://new.example/"), title: "New", typed: true)
    try store.flush()
    let reloaded = BrowserHistoryStore(fileURL: file)
    #expect(reloaded.visits.map(\.title) == ["New", "Old"] && reloaded.visits[0].typed)
    reloaded.removeAll(since: Date().addingTimeInterval(-3_600))
    try reloaded.flush()
    #expect(BrowserHistoryStore(fileURL: file).visits.map(\.title) == ["Old"])
    #expect(reloaded.origins.map(\.absoluteString) == ["https://old.example"])
  }
}

@MainActor
@Suite("Bookmarks store")
struct BookmarkStoreTests {
  @Test func toggleMoveRenamePersistAndRefusals() throws {
    let file = try temporaryDirectory().appending(path: "bookmarks.json")
    let store = BrowserBookmarkStore(fileURL: file)
    let url = try testURL("https://swift.org/")
    #expect(try store.toggle(url: url, title: "Swift") && store.isBookmarked(url))
    let folder = try store.addFolder(title: "Docs")
    let inner = try store.addFolder(title: "Inner", to: folder.id)
    let bookmark = try #require(store.bookmark(for: url))
    try store.move(id: bookmark.id, to: folder.id)
    try store.update(id: folder.id, title: "Reference")

    let reloaded = BrowserBookmarkStore(fileURL: file)
    #expect(reloaded.bar.children?.map(\.title) == ["Reference"])
    #expect(reloaded.search("swift").count == 1)
    #expect(try !reloaded.toggle(url: url, title: "Swift") && !reloaded.isBookmarked(url))
    #expect(throws: BrowserError.self) { try reloaded.remove(id: reloaded.bar.id) }
    #expect(throws: BrowserError.self) { try reloaded.move(id: folder.id, to: inner.id) }
    #expect(throws: BrowserError.self) { try reloaded.move(id: folder.id, to: folder.id) }
    try reloaded.removeAll()
    #expect(reloaded.allBookmarks.isEmpty && reloaded.allFolders.count == 2)
  }

  @Test func importsChromeSafariAndEdgeHTML() throws {
    let chrome = """
      <!DOCTYPE NETSCAPE-Bookmark-file-1><DL><p>
      <DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
      <DL><p><DT><A HREF="https://swift.org/">Swift &amp; Co</A>
      <DT><H3>News</H3><DL><p><DT><A HREF="https://news.example/">News</A></DL><p></DL><p>
      <DT><H3>Other</H3><DL><p>
      <DT><A HREF="https://other.example/a?b=1&amp;c=2">Other page</A>
      <DT><A HREF="javascript:alert(1)">Bookmarklet</A></DL><p></DL><p>
      """
    let store = BrowserBookmarkStore(fileURL: nil)
    #expect(try store.importHTML(Data(chrome.utf8)) == 4)
    #expect(store.bar.children?.map(\.title) == ["Swift & Co", "News"])
    #expect(
      store.other.children?.first?.children?.first?.children?.first?.url
        == (try testURL("https://other.example/a?b=1&c=2")))

    let safari = """
      <DT><H3 FOLDED>Favorites</H3><DL><p><DT><A HREF="https://apple.com/">Apple</A></DL><p>
      <DT><A HREF="https://webkit.org/">WebKit</A>
      """
    let second = BrowserBookmarkStore(fileURL: nil)
    #expect(try second.importHTML(Data(safari.utf8)) == 2)
    #expect(second.bar.children?.map(\.title) == ["Apple"])
    #expect(throws: BrowserError.self) { try second.importHTML(Data("hello".utf8)) }
  }
}

@Suite("Omnibox")
struct OmniboxTests {
  static let cases: [(String, String?)] = [
    ("example.com/path?q=1", "https://example.com/path?q=1"),
    ("localhost:8080/api", "http://localhost:8080/api"),
    ("192.168.1.10", "http://192.168.1.10"),
    ("about:blank", "about:blank"),
    ("swift concurrency", nil),
    ("javascript:alert(1)", nil),
  ]

  @Test(arguments: cases) func detectsURLsAndSearches(input: String, expected: String?) {
    #expect(BrowserOmnibox.likelyURL(input)?.absoluteString == expected)
  }

  @MainActor
  @Test func searchesCustomTemplateAndSuggestions() throws {
    let input = BrowserOmnibox.interpret("swift & c++", searchEngine: .duckDuckGo)
    #expect(
      input
        == .search(
          query: "swift & c++", url: try testURL("https://duckduckgo.com/?q=swift%20%26%20c%2B%2B"))
    )
    #expect(BrowserOmnibox.interpret("   ", searchEngine: .google) == nil)
    #expect(BrowserSearchEngine.isValidTemplate("https://search.example/?q=%s"))
    #expect(!BrowserSearchEngine.isValidTemplate("ftp://x/%s"))

    let settings = BrowserSettings(defaults: try isolatedDefaults())
    settings.searchEngineID = "custom"
    settings.customSearchTemplate = "invalid"
    #expect(settings.searchEngine.id == BrowserSearchEngine.google.id)
    settings.customSearchTemplate = "https://search.example/?q=%s"
    #expect(settings.searchEngine.id == "custom")

    let history = BrowserHistoryStore(fileURL: nil)
    history.recordVisit(url: try testURL("https://swift.org/documentation"), title: "Swift Docs")
    let bookmarks = BrowserBookmarkStore(fileURL: nil)
    try bookmarks.add(url: try testURL("https://swift.org/blog"), title: "Swift Blog")
    let tabID = UUID()
    let open = BrowserOmniboxOpenTab(
      id: tabID, profileID: UUID(), title: "Swift Forums",
      url: try testURL("https://forums.swift.org/"))
    let suggestions = BrowserOmnibox.suggestions(
      for: "swift", searchEngine: .google, history: history, bookmarks: bookmarks, openTabs: [open])
    #expect(suggestions.map(\.kind) == [.search, .openTab(tabID), .bookmark, .history])
  }
}

@MainActor
@Suite("Store failures", .serialized)
struct StoreFailureTests {
  @Test func persistentFileErrorsAndDebouncedRecovery() async throws {
    let url = try unwritablePath()
    let file = BrowserPersistentFile<[String]>(url: url, version: 1, debounce: .milliseconds(5))
    var reported: BrowserError?
    file.onError = { reported = $0 }
    file.schedule(["value"])
    #expect(file.hasPendingWrite)
    #expect(try await waitUntil { reported != nil })
    #expect(file.lastError == reported && file.hasPendingWrite)
    #expect(throws: BrowserError.self) { try file.flush() }

    try FileManager.default.removeItem(at: url.deletingLastPathComponent())
    try file.flush()
    #expect(!file.hasPendingWrite && file.lastError == nil)
    #expect(try file.load() == ["value"])
  }

  @Test func profileAndBookmarkSaveFailuresReportErrors() throws {
    let profiles = BrowserProfileStore(fileURL: try unwritablePath())
    #expect(profiles.lastError != nil)
    #expect(throws: BrowserError.self) {
      try profiles.create(name: "Second", color: .green, avatar: .initials)
    }
    let bookmarks = BrowserBookmarkStore(fileURL: try unwritablePath())
    #expect(throws: BrowserError.self) {
      try bookmarks.add(url: try testURL("https://a.example/"), title: "A")
    }
    #expect(bookmarks.lastError != nil)
  }
}

@MainActor
private final class FakeKeychain {
  var copyAnswer: (status: OSStatus, item: CFTypeRef?) = (errSecItemNotFound, nil)
  var addStatus = errSecSuccess
  var deleteStatus = errSecSuccess
  private(set) var copied: [[String: Any]] = []
  private(set) var added: [[String: Any]] = []
  private(set) var deleted: [[String: Any]] = []
  private(set) var order: [String] = []
  var calls: KeychainItemCalls {
    KeychainItemCalls(
      copyMatching: { [self] query in copied.append(query); return copyAnswer },
      add: { [self] item in added.append(item); order.append("add"); return addStatus },
      delete: { [self] query in deleted.append(query); order.append("delete"); return deleteStatus })
  }
}

@MainActor
@Suite("Keychain credential store", .serialized)
struct KeychainStoreCallTests {
  private let secure = BrowserProtectionSpace(
    host: "a.example", port: 8443, realm: "Staff", scheme: "basic", isProxy: false, isSecure: true)
  private let plain = BrowserProtectionSpace(
    host: "b.example", port: 80, realm: "Open", scheme: "basic", isProxy: false, isSecure: false)

  private func store(_ keychain: FakeKeychain) -> KeychainBrowserCredentialStore {
    KeychainBrowserCredentialStore(itemDescription: "Tests", calls: keychain.calls)
  }

  @Test func lookupQueryAndStoredCredential() throws {
    let keychain = FakeKeychain()
    #expect(try store(keychain).credential(for: secure) == nil)
    #expect(try store(keychain).credential(for: plain) == nil)
    let first = try #require(keychain.copied.first)
    #expect(first[kSecAttrServer as String] as? String == "a.example")
    #expect(first[kSecAttrPort as String] as? Int == 8443)
    #expect(first[kSecAttrProtocol as String] as? String == kSecAttrProtocolHTTPS as String)
    #expect(
      keychain.copied[1][kSecAttrProtocol as String] as? String == kSecAttrProtocolHTTP as String)

    let item: [String: Any] = [
      kSecAttrAccount as String: "owl", kSecValueData as String: Data("pässword".utf8),
    ]
    keychain.copyAnswer = (errSecSuccess, item as CFDictionary)
    #expect(
      try store(keychain).credential(for: secure)
        == BrowserCredential(username: "owl", password: "pässword"))
  }

  @Test func saveReplacesAndPropagatesErrors() throws {
    let keychain = FakeKeychain()
    try store(keychain).save(BrowserCredential(username: "owl", password: "pw"), for: secure)
    #expect(keychain.order == ["delete", "add"])
    let item = try #require(keychain.added.first)
    #expect(item[kSecAttrAccount as String] as? String == "owl")
    #expect(item[kSecValueData as String] as? Data == Data("pw".utf8))

    let failing = FakeKeychain()
    failing.deleteStatus = errSecAuthFailed
    #expect(throws: BrowserError.self) {
      try store(failing).save(BrowserCredential(username: "owl", password: "pw"), for: secure)
    }
    #expect(failing.added.isEmpty)

    let missing = FakeKeychain()
    missing.deleteStatus = errSecItemNotFound
    try store(missing).removeCredential(for: plain)
    #expect(missing.deleted.count == 1)
  }

  @Test func malformedAndRefusedLookupsThrow() {
    for item: CFTypeRef? in [nil, [kSecAttrAccount as String: "owl"] as CFDictionary] {
      let keychain = FakeKeychain()
      keychain.copyAnswer = (errSecSuccess, item)
      #expect(throws: BrowserError.self) { _ = try store(keychain).credential(for: secure) }
    }
    let refused = FakeKeychain()
    refused.copyAnswer = (errSecAuthFailed, nil)
    #expect(throws: BrowserError.self) { _ = try store(refused).credential(for: secure) }
  }
}

@MainActor
@Suite("Permissions, downloads, and prompt presenter")
struct PermissionsDownloadsAndPresenterTests {
  @Test func permissionStoreIsolatesEphemeralAndNormalizesOrigins() throws {
    let defaults = try isolatedDefaults()
    let store = BrowserPermissionStore(defaults: defaults)
    let server = BrowserProfile.server("s1")
    let agent = BrowserProfile.ephemeral("agent:1")
    store.record(.deny, for: [.camera, .microphone], origin: "https://a.test", profile: server)
    store.record(.allow, for: .notifications, origin: "https://a.test", profile: agent)
    #expect(store.decision(for: .camera, origin: "https://a.test", profile: server) == .deny)
    #expect(store.decision(for: .notifications, origin: "https://a.test", profile: agent) == .allow)

    let reopened = BrowserPermissionStore(defaults: defaults)
    #expect(reopened.decision(for: .camera, origin: "https://a.test", profile: server) == .deny)
    #expect(reopened.decision(for: .notifications, origin: "https://a.test", profile: agent) == nil)
    reopened.reset(profile: server)
    #expect(reopened.decisions(for: server).isEmpty)
    #expect(
      BrowserPermissionStore.origin(of: URL(string: "HTTPS://Meet.Example:8443/x?y"))
        == "https://meet.example:8443")
  }

  @Test func downloadSettingsSafeUniqueDestinationsAndCenter() throws {
    let defaults = try isolatedDefaults()
    let settings = BrowserDownloadSettings(defaults: defaults)
    let folder = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    settings.directory = folder
    settings.askBeforeDownload = true
    let reread = BrowserDownloadSettings(defaults: defaults)
    #expect(reread.directory.path == folder.path && reread.askBeforeDownload)
    #expect(BrowserDownloadSettings.safeFileName("../../etc/passwd") == "passwd")
    #expect(BrowserDownloadSettings.safeFileName(".hidden") == "hidden")
    #expect(BrowserDownloadSettings.safeFileName("") == "download")
    let first = settings.uniqueDestination(for: "report.pdf")
    try Data().write(to: first)
    #expect(settings.uniqueDestination(for: "report.pdf").lastPathComponent == "report 2.pdf")

    let center = BrowserDownloadCenter()
    let running = BrowserDownload(
      url: nil, suggestedName: "a", destination: URL(filePath: "/tmp/a"), engine: .system,
      totalBytes: nil, cancel: {})
    let done = BrowserDownload(
      url: nil, suggestedName: "b", destination: URL(filePath: "/tmp/b"), engine: .system,
      totalBytes: nil, cancel: {})
    done.state = .complete
    center.add(running)
    center.add(done)
    #expect(center.hasActiveDownloads)
    center.clearFinished()
    #expect(center.items.map(\.id) == [running.id])
  }

  @Test func presenterHandlesRememberedPermissionsDownloadsCertificatesAndCredentials() throws {
    let defaults = try isolatedDefaults()
    let credentials = InMemoryBrowserCredentialStore()
    let presenter = BrowserPromptPresenter(
      permissionStore: BrowserPermissionStore(defaults: defaults), credentialStore: credentials,
      downloadSettings: BrowserDownloadSettings(defaults: defaults),
      downloadCenter: BrowserDownloadCenter())
    let tab = FakeTab(kind: .system, profile: .server("s"), initialURL: nil)

    presenter.permissionStore.record(.allow, for: .camera, origin: "https://a.test", profile: tab.profile)
    var permissionAnswer: BrowserPermissionAnswer?
    presenter.tab(
      tab,
      didRequest: .permission(
        BrowserPermissionPrompt(origin: "https://a.test", permissions: .camera) { permissionAnswer = $0 }))
    #expect(permissionAnswer == .allow)

    let folder = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    presenter.downloadSettings.directory = folder
    var destination: URL?
    presenter.tab(
      tab,
      didRequest: .download(
        BrowserDownloadPrompt(url: URL(string: "https://x.test/a.zip"), suggestedName: "a.zip", mimeType: "", totalBytes: nil) {
          destination = $0
        }))
    #expect(destination == folder.appending(path: "a.zip"))

    var proceeded = true
    let cert = BrowserCertificatePrompt(
      url: URL(string: "https://bad.test"), message: "untrusted", errorCode: -202, subject: "",
      issuer: "", isOverridable: true) { proceeded = $0 }
    presenter.tab(tab, didRequest: .certificateError(cert))
    presenter.allowsCertificateOverrides = false
    presenter.resolveInterstitial(for: tab, proceed: true)
    #expect(!proceeded && presenter.interstitial(for: tab) == nil)

    let space = BrowserProtectionSpace(host: "h", port: 80, realm: "r", scheme: "basic", isProxy: false, isSecure: false)
    let auth = BrowserAuthPrompt(space: space) { _ in }
    let credential = BrowserCredential(username: "u", password: "p")
    presenter.rememberCredential(credential, for: auth, tab: FakeTab(kind: .system, profile: .ephemeral("e"), initialURL: nil))
    #expect(credentials.credential(for: space) == nil)
    presenter.rememberCredential(credential, for: auth, tab: tab)
    #expect(credentials.credential(for: space) == credential)
  }

  @Test func promptsAnswerOnlyOnce() {
    var answers = 0
    let dialog = BrowserDialogPrompt(
      kind: .confirm, origin: nil, message: "", defaultText: ""
    ) { _, _ in answers += 1 }
    dialog.accept()
    dialog.cancel()
    #expect(answers == 1)
    let withdrawn = BrowserColorPrompt(initialColor: "#000000") { _ in answers += 1 }
    withdrawn.withdraw(reason: "navigated")
    withdrawn.choose("#ffffff")
    #expect(answers == 1 && withdrawn.cancellationReason == "navigated")
  }
}
