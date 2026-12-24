import Foundation
import OmnigentViewTesting
import Security
import Testing
import WebKit

@testable import OmnigentBrowser

/// WebKit's dealloc destroys an internal object a subclass never built, so a fake must never die.
private func keepAlive(_ fake: NSObject) { _ = Unmanaged.passRetained(fake) }

final class FakeNavigationAction: WKNavigationAction {
  private let fakeRequest: URLRequest
  private let fakeDownload: Bool
  private let source: WKFrameInfo
  init(url: URL?, shouldDownload: Bool = false, source: WKFrameInfo = FakeFrame()) {
    fakeRequest = url.map { URLRequest(url: $0) } ?? URLRequest(url: URL(filePath: "/"))
    fakeDownload = shouldDownload
    self.source = source
    super.init()
    keepAlive(self)
  }
  override var request: URLRequest { fakeRequest }
  override var shouldPerformDownload: Bool { fakeDownload }
  override var sourceFrame: WKFrameInfo { source }
}

final class FakeFrame: WKFrameInfo {
  private let main: Bool
  private let fakeRequest: URLRequest
  init(main: Bool = true, url: URL = URL(filePath: "/")) {
    self.main = main
    fakeRequest = URLRequest(url: url)
    super.init()
    keepAlive(self)
  }
  override var isMainFrame: Bool { main }
  override var request: URLRequest { fakeRequest }
}

final class FakeNavigationResponse: WKNavigationResponse {
  private let fakeResponse: URLResponse
  private let mainFrame: Bool
  private let shows: Bool
  init(response: URLResponse, mainFrame: Bool = true, canShow: Bool = true) {
    fakeResponse = response
    self.mainFrame = mainFrame
    shows = canShow
    super.init()
    keepAlive(self)
  }
  override var response: URLResponse { fakeResponse }
  override var isForMainFrame: Bool { mainFrame }
  override var canShowMIMEType: Bool { shows }
}

// swiftlint:disable legacy_objc_type discouraged_optional_boolean
final class FakeWindowFeatures: WKWindowFeatures {
  private let size: CGSize?
  private let toolbars: Bool?
  init(size: CGSize? = nil, toolbars: Bool? = nil) {
    self.size = size
    self.toolbars = toolbars
    super.init()
    keepAlive(self)
  }
  override var width: NSNumber? { size.map { NSNumber(value: Double($0.width)) } }
  override var height: NSNumber? { size.map { NSNumber(value: Double($0.height)) } }
  override var toolbarsVisibility: NSNumber? { toolbars.map { NSNumber(value: $0) } }
}
// swiftlint:enable legacy_objc_type discouraged_optional_boolean

final class FakeOpenPanelParameters: WKOpenPanelParameters {
  private let directories: Bool
  private let multiple: Bool
  init(directories: Bool = false, multiple: Bool = false) {
    self.directories = directories
    self.multiple = multiple
    super.init()
    keepAlive(self)
  }
  override var allowsDirectories: Bool { directories }
  override var allowsMultipleSelection: Bool { multiple }
}

final class FakeProtectionSpace: URLProtectionSpace, @unchecked Sendable {
  private let trust: SecTrust?
  init(host: String = "a.example", port: Int = 8443, method: String, trust: SecTrust? = nil) {
    self.trust = trust
    super.init(
      host: host, port: port, protocol: "https", realm: "realm", authenticationMethod: method)
  }
  required init?(coder: NSCoder) {
    trust = nil
    super.init(coder: coder)
  }
  override var serverTrust: SecTrust? { trust }
}

final class SilentChallengeSender: NSObject, URLAuthenticationChallengeSender {
  func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
  func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
  func cancel(_ challenge: URLAuthenticationChallenge) {}
}

enum UntrustedCertificate {
  private static let base64 =
    "MIIC8jCCAdqgAwIBAgIUdXkLoaQpQBw25qJYVZpPK/IJLjowDQYJKoZIhvcNAQELBQAwGDEWMBQGA1UEAwwNb21uaW"
    + "dlbnQudGVzdDAgFw0yNjExMDkwOTI0NDRaGA8yMTI2MTAxNjA5MjQ0NFowGDEWMBQGA1UEAwwNb21uaWdlbnQudGVz"
    + "dDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAIWSp1Ly9UHBNMMzjS5dzYUwRm/WzdlFSbN4aEtyYC4eVE"
    + "qUb1PcHOR7wdSCYBTKJ56kIF/+cq23IZrlx0ubgUNTYTpioWAL31UxwLmk48Zh268+NCIoZjTV1fvxPOKJcDY/ysQZ"
    + "aafZql0nJgdZOrzylJ2lEY6QKEMvvub+461fTNDb3XO6skP2hLHJfy5LBRJ4nXDfJu3S7FyAskgvPoK49ea83YfOPi"
    + "RtTLj5DysKIFjXIv4u+aWkrOPHOLNY2V0KLnotHE5DSr4FGsB5g7xx+WY2QjcZ9owwosgLkP3abLTXdDwG0H+M4djO"
    + "ib38EktnvCodU7VkP3m+D3WbHLkCAwEAAaMyMDAwHQYDVR0OBBYEFMi/tRXgimcEGpqBo2PiK+tSrXfgMA8GA1UdEw"
    + "EB/wQFMAMBAf8wDQYJKoZIhvcNAQELBQADggEBAHso0M0ccA6YTfc7F7/jTcY/PL+G/LNakPgU4zIdyTmeiE9f/diP"
    + "A1K5s9XgJ6gkuRCkSZJqtV5D6tXGuP/s0U7EQWt5BttxuDBRqmrussV/W14TR72nRkmp0A07vWPdFLw6GgPcdyvf7l"
    + "lSnHjbEGPCOFmmjzMF37pfmrcFInbmSQeMwDtPbTUP/9Ea8YNJBoty8dfrq8vUn0zriOezJOZKtpiWdSoJde12LSnr"
    + "reiasACA4fJilA9Nx0/XciqFHuUnYYmBzfc4itHrlabpSRhL1LherEK9MmloiPF9GpXGDc7gA2l6Sg/aOIq3AjassI"
    + "2TYy59phlmb3POvTAJb+8="

  static func trust() throws -> SecTrust {
    let data = try #require(Data(base64Encoded: base64))
    let certificate = try #require(SecCertificateCreateWithData(nil, data as CFData))
    var trust: SecTrust?
    try #require(SecTrustCreateWithCertificates(certificate, SecPolicyCreateBasicX509(), &trust) == errSecSuccess)
    return try #require(trust)
  }
}

@MainActor
final class SystemTabDelegate: BrowserTabDelegate {
  var requested: [BrowserPrompt] = []
  var cancelled: [BrowserPrompt] = []
  var opened: [BrowserPopup] = []
  var blocked: [BrowserBlockedPopup] = []
  var started: [BrowserDownload] = []
  var onPrompt: (BrowserPrompt) -> Void = { _ in }

  func tab(_ tab: any BrowserTab, didRequest prompt: BrowserPrompt) {
    requested.append(prompt)
    onPrompt(prompt)
  }
  func tab(_ tab: any BrowserTab, didCancel prompt: BrowserPrompt) { cancelled.append(prompt) }
  func tab(_ tab: any BrowserTab, didOpen popup: BrowserPopup) { opened.append(popup) }
  func tab(_ tab: any BrowserTab, didBlock popup: BrowserBlockedPopup) { blocked.append(popup) }
  func tab(_ tab: any BrowserTab, didStart download: BrowserDownload) { started.append(download) }
}

struct RefusingPolicy: BrowserURLPolicy {
  let host: String
  var rules: BrowserURLRules { BrowserURLRules() }
  func evaluate(_ url: URL) -> BrowserURLDecision {
    url.host == host ? .deny("not here") : .allow
  }
}

@MainActor
struct SystemTabFixture {
  let engine = SystemBrowserEngine()
  let delegate = SystemTabDelegate()
  let tab: SystemBrowserTab

  init() throws {
    #if os(macOS)
      SystemSideEffects.install()
    #endif
    let made = try engine.makeTab(
      profile: .ephemeral("system-\(UUID().uuidString)"), initialURL: nil)
    tab = try #require(made as? SystemBrowserTab)
    tab.delegate = delegate
  }

  func load(_ html: String, base: String = "https://a.example/") async throws {
    tab.webView.loadHTMLString(html, baseURL: URL(string: base))
    try #require(try await waitUntil { tab.webView.url != nil && !tab.webView.isLoading })
  }
}

@MainActor
func waitUntil(
  timeout: Duration = .seconds(10), _ condition: () -> Bool
) async throws -> Bool {
  let clock = ContinuousClock()
  let deadline = clock.now + timeout
  while !condition() {
    if clock.now >= deadline { return false }
    try await Task.sleep(for: .milliseconds(20))
  }
  return true
}

@MainActor
@Suite("System engine and browsing", .serialized)
struct SystemEngineTests {
  #if os(macOS)
    init() { SystemSideEffects.install() }
  #endif

  private func writePage(_ name: String, title: String, body: String) throws -> URL {
    let url = try temporaryDirectory().appending(path: name)
    try "<!doctype html><title>\(title)</title><body>\(body)</body>".write(
      to: url, atomically: true, encoding: .utf8)
    return url
  }

  @Test func navigationHistoryRestoreAndBackForward() async throws {
    let engine = SystemBrowserEngine()
    let first = try writePage("one.html", title: "First Page", body: "<p id=t>hello</p>")
    let second = try writePage("two.html", title: "Second Page", body: "")
    let tab = try engine.makeTab(profile: .ephemeral("test-nav"), initialURL: first)
    defer { tab.close() }

    #expect(try await waitUntil { !tab.state.isLoading && tab.state.title == "First Page" })
    #expect(tab.state.url == first && !tab.state.canGoBack && tab.state.lastError == nil)

    tab.load(second)
    #expect(try await waitUntil { !tab.state.isLoading && tab.state.title == "Second Page" })
    #expect(tab.state.canGoBack && tab.navigationHistory.entries.map(\.title) == ["First Page", "Second Page"])
    let restoreData = try #require(tab.engineRestoreData)

    tab.goBack()
    #expect(try await waitUntil { tab.state.title == "First Page" && tab.state.canGoForward })
    tab.goForward()
    #expect(try await waitUntil { tab.state.title == "Second Page" })

    let restored = try engine.makeTab(profile: .ephemeral("test-nav"), initialURL: nil)
    defer { restored.close() }
    #expect(restored.restoreEngineState(restoreData))
    #expect(try await waitUntil { !restored.state.isLoading && restored.state.title == "Second Page" })
    restored.goBack()
    #expect(try await waitUntil { restored.state.title == "First Page" })
  }

  @Test func javascriptViewSourceFindAndPolicy() async throws {
    let fixture = try SystemTabFixture()
    defer { fixture.tab.close() }
    let refused = try testURL("https://a.example/")
    fixture.tab.urlPolicy = RefusingPolicy(host: "a.example")
    fixture.tab.load(refused)
    #expect(fixture.tab.state.lastError == .navigationBlocked(url: refused, reason: "not here"))
    fixture.tab.urlPolicy = nil

    try await fixture.load("<p id=t>Needle in a haystack</p>")
    #expect(
      try await fixture.tab.evaluateJavaScript("document.getElementById('t').textContent")
        == .string("Needle in a haystack"))
    await #expect(throws: BrowserError.scriptFailed(message: "Error: boom")) {
      try await fixture.tab.evaluateJavaScript("throw new Error('boom')")
    }

    let source = try await fixture.tab.viewSourceURL()
    let encoded = try #require(source.absoluteString.split(separator: ",").last)
    let decoded = try #require(Data(base64Encoded: String(encoded)))
    let text = try #require(String(data: decoded, encoding: .utf8))
    #expect(text.contains("Needle in a haystack"))

    #expect(try await fixture.tab.find("Needle", forward: true, caseSensitive: true).matchFound)
    #expect(try await !fixture.tab.find("needle", forward: true, caseSensitive: true).matchFound)
    fixture.tab.stopFinding()
    #expect(try await fixture.tab.evaluateJavaScript("window.getSelection().toString()") == .string(""))

    fixture.tab.setZoomFactor(1.25)
    fixture.tab.setAudioMuted(true)
    #expect(fixture.tab.state.zoomFactor == 1.25 && fixture.tab.state.isMuted)
    #expect(throws: BrowserError.self) { try fixture.tab.showDevTools() }
    #expect(throws: BrowserError.printFailed("The page is not in a window.")) {
      try fixture.tab.printPage()
    }
  }

  @Test func navigationFailureAndClosedTabRejectWork() async throws {
    let engine = SystemBrowserEngine()
    let missing = FileManager.default.temporaryDirectory.appending(
      path: "does-not-exist-\(UUID().uuidString).html")
    let failing = try engine.makeTab(profile: .ephemeral("test-fail"), initialURL: missing)
    defer { failing.close() }
    #expect(try await waitUntil { failing.state.lastError != nil })
    guard case .navigationFailed = failing.state.lastError else {
      Issue.record("expected navigationFailed")
      return
    }

    let fixture = try SystemTabFixture()
    try await fixture.load("<title>Stay</title>")
    fixture.tab.close()
    let url = fixture.tab.webView.url
    fixture.tab.load(try testURL("https://b.example/"))
    fixture.tab.setZoomFactor(2)
    #expect(fixture.tab.state.isClosed && fixture.tab.webView.url == url && fixture.tab.state.zoomFactor != 2)
    #expect(!fixture.tab.restoreEngineState(Data()))
    #expect(throws: BrowserError.tabClosed) { try fixture.tab.printPage() }
    await #expect(throws: BrowserError.tabClosed) { try await fixture.tab.evaluateJavaScript("1") }
    await #expect(throws: BrowserError.tabClosed) {
      try await fixture.tab.find("x", forward: true, caseSensitive: false)
    }
  }
}

@MainActor
@Suite("System tab bridge and data", .serialized)
struct SystemTabBridgeAndDataTests {
  @Test func bridgeReportsFaviconAudibleFramesAndMainFrameOnly() async throws {
    let fixture = try SystemTabFixture()
    defer { fixture.tab.close() }
    let tab = fixture.tab
    tab.setAudioMuted(true)
    try await fixture.load(
      "<link rel='icon' sizes='64x64' href='/big.png'><link rel='icon' sizes='32x32' href='/i.png'>"
    )
    #expect(try await waitUntil { tab.state.faviconURL?.absoluteString == "https://a.example/i.png" })
    #expect(try await waitUntil { !tab.bridgeFrames.isEmpty })
    #expect(tab.state.isMuted && tab.state.lastError == nil)

    let frame = FakeFrame()
    tab.bridgeMessage(["type": "audio", "frame": "a", "audible": true], frame: frame)
    tab.bridgeMessage(["type": "audio", "frame": "b", "audible": true], frame: frame)
    #expect(tab.state.isAudible)
    tab.bridgeMessage(["type": "audio", "frame": "a"], frame: frame)
    #expect(tab.state.isAudible)
    tab.bridgeMessage(["type": "gone", "frame": "b"], frame: frame)
    #expect(!tab.state.isAudible)

    tab.bridgeMessage(
      ["type": "favicon", "frame": "sub", "url": "https://sub.example/i.png"],
      frame: FakeFrame(main: false))
    #expect(tab.state.faviconURL?.absoluteString == "https://a.example/i.png")
    tab.bridgeMessage(["type": "unknown", "frame": "x"], frame: frame)
  }

  @Test func clearsEphemeralDataAndDeduplicatesQueuedStoreRemovals() async throws {
    let engine = SystemBrowserEngine()
    #if os(macOS)
      SystemSideEffects.install()
    #endif
    let profile = BrowserProfile.ephemeral("system-data-\(UUID().uuidString)")
    let store = engine.dataStore(for: profile)
    let cookie = try #require(
      HTTPCookie(properties: [.name: "session", .value: "1", .domain: "a.example", .path: "/"]))
    await store.httpCookieStore.setCookie(cookie)
    try await engine.removeData(.cache, for: profile, since: Date(), origins: [])
    #expect(await store.httpCookieStore.allCookies().count == 1)
    try await engine.removeData(.cookies, for: profile, since: nil, origins: [])
    #expect(await store.httpCookieStore.allCookies().isEmpty)
    try await engine.deleteProfileData(profile)
    #expect(engine.dataStore(for: profile) !== store)

    let defaults = try isolatedDefaults()
    let identifier = UUID()
    SystemBrowserEngine.queueStoreRemoval(identifier, defaults: defaults)
    SystemBrowserEngine.queueStoreRemoval(identifier, defaults: defaults)
    #expect(
      defaults.stringArray(forKey: SystemBrowserEngine.pendingRemovalKey)
        == [identifier.uuidString])
    defaults.set(["not a uuid"], forKey: SystemBrowserEngine.pendingRemovalKey)
    await SystemBrowserEngine.removeQueuedStores(defaults: defaults)
    #expect(defaults.stringArray(forKey: SystemBrowserEngine.pendingRemovalKey)?.isEmpty == true)
  }
}

@MainActor
@Suite("System agent input", .serialized)
struct SystemAgentInputTests {
  private let page = """
    <body style="margin:0">
    <form id=f onsubmit="event.preventDefault(); window.submitted = true">
    <input id=a style="position:absolute;left:10px;top:10px;width:200px;height:30px">
    </form>
    <button id=b style="position:absolute;left:10px;top:60px;width:100px;height:30px"
      onclick="window.clicks = (window.clicks||0)+1">Go</button>
    <div style="height:3000px"></div>
    </body>
    """

  private func agentFixture() async throws -> SystemTabFixture {
    let fixture = try SystemTabFixture()
    fixture.tab.agentInput.prepareForAgent(viewport: CGSize(width: 400, height: 300))
    try await fixture.load(page)
    return fixture
  }

  @Test func clickTypingAndFormSubmission() async throws {
    let fixture = try await agentFixture()
    defer { fixture.tab.close() }
    let tab = fixture.tab
    let input = tab.agentInput
    #expect(!input.isRendererDirect && input.needsHostWindow)

    await #expect(throws: BrowserError.agentActionFailed("no element is focused")) {
      try await input.insertText("early")
    }
    try await input.click(at: CGPoint(x: 20, y: 70), clickCount: 1)
    #expect(try await tab.evaluateJavaScript("window.clicks") == .number(1))
    await #expect(throws: BrowserError.self) {
      try await input.click(at: CGPoint(x: 9000, y: 9000), clickCount: 1)
    }

    try await input.click(at: CGPoint(x: 20, y: 20), clickCount: 1)
    try await input.insertText("he\\llo")
    try await input.press(.character("!"), modifiers: [])
    try await input.press(.backspace, modifiers: [])
    #expect(try await tab.evaluateJavaScript("document.getElementById('a').value") == .string("he\\llo"))
    try await input.press(.enter, modifiers: [.shift])
    #expect(try await tab.evaluateJavaScript("window.submitted") == .bool(true))
  }

  @Test func pageHandledShortcutScrollAndClosedTab() async throws {
    let fixture = try await agentFixture()
    defer { fixture.tab.close() }
    let tab = fixture.tab
    _ = try await tab.evaluateJavaScript(
      "document.addEventListener('keydown', e => { window.key = [e.key, e.metaKey, e.ctrlKey]; e.preventDefault() }); true"
    )
    try await tab.agentInput.click(at: CGPoint(x: 20, y: 20), clickCount: 1)
    try await tab.agentInput.press(.character("k"), modifiers: [.command, .control])
    #expect(try await tab.evaluateJavaScript("window.key.join()") == .string("k,true,true"))
    try await tab.agentInput.scroll(at: CGPoint(x: 300, y: 200), deltaX: 0, deltaY: 120)
    #expect(try await tab.evaluateJavaScript("window.scrollY") == .number(120))

    var closedTab: SystemBrowserTab? = try SystemTabFixture().tab
    let input = try SystemAgentInput(tab: #require(closedTab))
    closedTab?.close()
    closedTab = nil
    await #expect(throws: BrowserError.tabClosed) {
      try await input.click(at: .zero, clickCount: 1)
    }
  }
}

@MainActor
private final class DownloadStart {
  var download: WKDownload?

  func begin(on tab: SystemBrowserTab, url: URL) {
    tab.webView.startDownload(using: URLRequest(url: url)) { [weak tab] download in
      guard let tab else { return }
      tab.webView(
        tab.webView, navigationAction: FakeNavigationAction(url: url), didBecome: download)
      self.download = download
    }
  }
}

@MainActor
@Suite("System tab downloads", .serialized)
struct SystemTabDownloadTests {
  private func tempDestination() -> URL {
    FileManager.default.temporaryDirectory
      .appending(path: "system-download-\(UUID().uuidString).txt")
  }

  private func startDownload(_ fixture: SystemTabFixture, text: String) async throws -> WKDownload {
    let url = try testURL("data:text/plain;base64,\(Data(text.utf8).base64EncodedString())")
    for _ in 0..<3 {
      let start = DownloadStart()
      start.begin(on: fixture.tab, url: url)
      if try await waitUntil(timeout: .seconds(3), { start.download != nil }),
        let download = start.download
      {
        return download
      }
    }
    throw BrowserError.downloadFailed("WebKit never started the download.")
  }

  @Test func savesFileAndDeclinesDownload() async throws {
    let fixture = try SystemTabFixture()
    defer { fixture.tab.close() }
    let destination = tempDestination()
    defer { try? FileManager.default.removeItem(at: destination) }
    _ = try await startDownload(fixture, text: "file contents")
    #expect(try await waitUntil { !fixture.delegate.requested.isEmpty })
    guard case .download(let prompt)? = fixture.delegate.requested.last else {
      Issue.record("expected download prompt")
      return
    }
    prompt.save(to: destination)
    let record = try #require(fixture.delegate.started.first)
    #expect(try await waitUntil { record.state == .complete })
    #expect(try String(contentsOf: destination, encoding: .utf8) == "file contents")
    #expect(fixture.tab.downloadTrackers.isEmpty)

    let before = fixture.delegate.requested.count
    _ = try await startDownload(fixture, text: "unwanted")
    #expect(try await waitUntil { fixture.delegate.requested.count > before })
    guard case .download(let declined)? = fixture.delegate.requested.last else {
      Issue.record("expected second download prompt")
      return
    }
    declined.cancel()
    #expect(fixture.delegate.started.count == 1 && fixture.tab.downloadTrackers.isEmpty)
  }

  @Test func trackerHandlesFailuresCancellationFinishAndGoneTab() async throws {
    let fixture = try SystemTabFixture()
    defer { fixture.tab.close() }
    let download = try await startDownload(fixture, text: "x")
    let tracker = SystemDownloadTracker(tab: fixture.tab, download: download)
    let response = URLResponse(
      url: try testURL("https://a.example/file.zip"), mimeType: "application/zip",
      expectedContentLength: 10, textEncodingName: nil)
    let ignore: @MainActor @Sendable (URL?) -> Void = { _ in }
    tracker.download(download, decideDestinationUsing: response, suggestedFilename: "file.zip", completionHandler: ignore)
    guard case .download(let prompt)? = fixture.delegate.requested.last else { Issue.record("expected download prompt"); return }
    prompt.save(to: tempDestination())
    let record = try #require(fixture.delegate.started.last)

    tracker.download(download, didFailWithError: BrowserError.downloadFailed("disk full"), resumeData: nil)
    guard case .failed = record.state else { Issue.record("expected failed state"); return }
    tracker.download(download, didFailWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled), resumeData: nil)
    #expect(record.state == .cancelled)
    tracker.downloadDidFinish(download)
    #expect(record.state == .complete && record.receivedBytes == 10)
    #expect(throws: BrowserError.self) { try record.cancel() }

    var gone: SystemTabFixture? = try SystemTabFixture()
    let orphanDownload = try await startDownload(try #require(gone), text: "x")
    let orphanTracker = try SystemDownloadTracker(tab: #require(gone?.tab), download: orphanDownload)
    gone?.tab.close()
    gone = nil
    var answeredDestination: URL? = tempDestination()
    orphanTracker.download(orphanDownload, decideDestinationUsing: response, suggestedFilename: "f") {
      answeredDestination = $0
    }
    #expect(answeredDestination == nil)
  }
}
