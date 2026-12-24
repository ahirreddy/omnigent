import CoreGraphics
import Foundation
import OmnigentViewTesting
import Security
import Testing
import WebKit

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
#endif

private typealias ActPol = WKNavigationActionPolicy
private typealias ResPol = WKNavigationResponsePolicy
private typealias ChalAns = (URLSession.AuthChallengeDisposition?, URLCredential?)

/// WebKit's dealloc destroys an internal object a subclass never built, so fakes stay alive.
private func fake<Obj: NSObject>(_ obj: Obj, _ edit: (Obj) -> Void = { _ in }) -> Obj {
  edit(obj)
  _ = Unmanaged.passRetained(obj)
  return obj
}
private final class FakeFrame: WKFrameInfo {
  var main = true
  override var isMainFrame: Bool { main }
  override var request: URLRequest { URLRequest(url: URL(filePath: "/")) }
}
private final class FakeNavigationAction: WKNavigationAction {
  var req = URLRequest(url: URL(filePath: "/"))
  var shouldDL = false
  let src: WKFrameInfo = fake(FakeFrame())
  override var request: URLRequest { req }
  override var shouldPerformDownload: Bool { shouldDL }
  override var sourceFrame: WKFrameInfo { src }
}
private final class FakeNavigationResponse: WKNavigationResponse {
  var res = URLResponse()
  var main = true
  var show = true
  override var response: URLResponse { res }
  override var isForMainFrame: Bool { main }
  override var canShowMIMEType: Bool { show }
}
// swiftlint:disable legacy_objc_type
private final class FakeWindowFeatures: WKWindowFeatures {
  var size: CGSize?
  override var width: NSNumber? { size.map { NSNumber(value: Double($0.width)) } }
  override var height: NSNumber? { size.map { NSNumber(value: Double($0.height)) } }
  override var toolbarsVisibility: NSNumber? { nil }
}
// swiftlint:enable legacy_objc_type
private final class FakeOpenPanelParameters: WKOpenPanelParameters {
  var multi = false
  override var allowsDirectories: Bool { false }
  override var allowsMultipleSelection: Bool { multi }
}
private final class FakeProtectionSpace: URLProtectionSpace, @unchecked Sendable {
  private let trust: SecTrust?
  init(_ method: String, _ trust: SecTrust? = nil) {
    self.trust = trust
    super.init(
      host: "a.example", port: 8443, protocol: "https", realm: "r", authenticationMethod: method)
  }
  required init?(coder: NSCoder) { nil }
  override var serverTrust: SecTrust? { trust }
}
private final class SilentChallengeSender: NSObject, URLAuthenticationChallengeSender {
  func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
  func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
  func cancel(_ challenge: URLAuthenticationChallenge) {}
}
private enum UntrustedCertificate {
  private static let b64 =
    "MIIC8jCCAdqgAwIBAgIUdXkLoaQpQBw25qJYVZpPK/IJLjowDQYJKoZIhvcNAQELBQAwGDEWMBQGA1UEAwwNb21uaWdl"
    + "bnQudGVzdDAgFw0yNjExMDkwOTI0NDRaGA8yMTI2MTAxNjA5MjQ0NFowGDEWMBQGA1UEAwwNb21uaWdlbnQudGVzdD"
    + "CCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAIWSp1Ly9UHBNMMzjS5dzYUwRm/WzdlFSbN4aEtyYC4eVEqU"
    + "b1PcHOR7wdSCYBTKJ56kIF/+cq23IZrlx0ubgUNTYTpioWAL31UxwLmk48Zh268+NCIoZjTV1fvxPOKJcDY/ysQZaa"
    + "fZql0nJgdZOrzylJ2lEY6QKEMvvub+461fTNDb3XO6skP2hLHJfy5LBRJ4nXDfJu3S7FyAskgvPoK49ea83YfOPiRt"
    + "TLj5DysKIFjXIv4u+aWkrOPHOLNY2V0KLnotHE5DSr4FGsB5g7xx+WY2QjcZ9owwosgLkP3abLTXdDwG0H+M4djOib"
    + "38EktnvCodU7VkP3m+D3WbHLkCAwEAAaMyMDAwHQYDVR0OBBYEFMi/tRXgimcEGpqBo2PiK+tSrXfgMA8GA1UdEwEB"
    + "/wQFMAMBAf8wDQYJKoZIhvcNAQELBQADggEBAHso0M0ccA6YTfc7F7/jTcY/PL+G/LNakPgU4zIdyTmeiE9f/diPA1"
    + "K5s9XgJ6gkuRCkSZJqtV5D6tXGuP/s0U7EQWt5BttxuDBRqmrussV/W14TR72nRkmp0A07vWPdFLw6GgPcdyvf7llS"
    + "nHjbEGPCOFmmjzMF37pfmrcFInbmSQeMwDtPbTUP/9Ea8YNJBoty8dfrq8vUn0zriOezJOZKtpiWdSoJde12LSnrre"
    + "iasACA4fJilA9Nx0/XciqFHuUnYYmBzfc4itHrlabpSRhL1LherEK9MmloiPF9GpXGDc7gA2l6Sg/aOIq3AjassI2T"
    + "Yy59phlmb3POvTAJb+8="
  static func trust() throws -> SecTrust {
    let raw = try #require(Data(base64Encoded: b64))
    let cert = try #require(SecCertificateCreateWithData(nil, raw as CFData))
    var trust: SecTrust?
    try #require(SecTrustCreateWithCertificates(cert, SecPolicyCreateBasicX509(), &trust) == 0)
    return try #require(trust)
  }
}
@MainActor
private final class Box<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
}
@MainActor
private func makeSysTab() throws -> (SystemBrowserTab, RecordingTabDelegate) {
  let rec = RecordingTabDelegate()
  let tab = try #require(
    try SystemBrowserEngine().makeTab(profile: .ephemeral("sys-\(UUID())"), initialURL: nil)
      as? SystemBrowserTab)
  tab.delegate = rec
  return (tab, rec)
}
@MainActor
private func loadHTML(_ tab: SystemBrowserTab, _ html: String) async throws {
  tab.webView.loadHTMLString(html, baseURL: URL(string: "https://a.example/"))
  try #require(try await waitUntil { tab.webView.url != nil && !tab.webView.isLoading })
}
@MainActor
private final class FrameCatcher: NSObject, WKUIDelegate {
  var frame: WKFrameInfo?
  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor @Sendable () -> Void
  ) {
    self.frame = frame
    completionHandler()
  }
}
@MainActor
private func fakeAction(_ url: URL, dlFlag: Bool = false) -> FakeNavigationAction {
  fake(FakeNavigationAction()) { ($0.req, $0.shouldDL) = (URLRequest(url: url), dlFlag) }
}
#if os(macOS)
  private final class FailingWebView: WKWebView {
    override func takeSnapshot(
      with snapshotConfiguration: WKSnapshotConfiguration?,
      completionHandler: @escaping @MainActor (NSImage?, (any Error)?) -> Void
    ) { completionHandler(nil, CocoaError(.featureUnsupported)) }
  }
#endif

@MainActor
@Suite("System engine, bridge, input, downloads, and delegates", .serialized)
struct SystemEngineTests {
  #if os(macOS)
    private struct RemovalRefused: Error {}
    init() { SystemSideEffects.install() }
  #endif

  @Test func navigationRestoreJSBridgeInputAndData() async throws {
    let (dir, engine) = (try tmpDir(), SystemBrowserEngine())
    let (one, two) = (dir.appending(path: "1.html"), dir.appending(path: "2.html"))
    try "<title>One</title>".write(to: one, atomically: true, encoding: .utf8)
    try "<title>Two</title>".write(to: two, atomically: true, encoding: .utf8)
    let navTab = try engine.makeTab(profile: .ephemeral("nav"), initialURL: one)
    defer { navTab.close() }
    #expect(try await waitUntil { !navTab.state.isLoading && navTab.state.title == "One" })
    navTab.load(two)
    #expect(try await waitUntil { !navTab.state.isLoading && navTab.state.title == "Two" })
    let rData = try #require(navTab.engineRestoreData)
    let titles = navTab.navigationHistory.entries.map(\.title)
    #expect(navTab.state.canGoBack && titles == ["One", "Two"])
    let tab = try makeSysTab().0
    defer { tab.close() }
    let didRest = tab.restoreEngineState(rData)
    #expect(didRest)
    #expect(try await waitUntil { !tab.state.isLoading && tab.state.title == "Two" })
    tab.goBack()
    #expect(try await waitUntil { tab.state.title == "One" && tab.state.canGoForward })
    tab.load(dir.appending(path: "missing.html"))
    #expect(try await waitUntil { tab.state.lastError?.tag == "navigationFailed" })
    let input = tab.agentInput
    tab.setAudioMuted(true)
    input.prepareForAgent(viewport: CGSize(width: 400, height: 300))
    let html =
      "<link rel='icon' sizes='64x64' href='/b.png'><link rel='icon' sizes='32x32' href='/i.png'>"
      + #"<body style="margin:0"><p id=t>Needle</p><div style="height:3000px"></div>"#
      + #"<input id=a style="position:absolute;left:10px;top:10px;width:200px;height:30px"></body>"#
    try await loadHTML(tab, html)
    let bridged = try await waitUntil {
      tab.state.faviconURL?.lastPathComponent == "i.png" && !tab.bridgeFrames.isEmpty
    }
    #expect(bridged && tab.state.isMuted && !input.isRendererDirect && input.needsHostWindow)
    func eval(_ code: String) async throws -> BrowserScriptValue {
      try await tab.evaluateJavaScript(code)
    }
    #expect(try await eval("t.textContent") == .string("Needle"))
    let errMsg = BrowserError.scriptFailed(message: "Error: boom")
    await #expect(throws: errMsg) { try await eval("throw new Error('boom')") }
    let src = try #require(
      try await tab.viewSourceURL().absoluteString.split(separator: ",").last)
    let raw = try #require(Data(base64Encoded: String(src)))
    let hit = try await tab.find("Needle", forward: true, caseSensitive: true).matchFound
    let miss = try await tab.find("needle", forward: true, caseSensitive: true).matchFound
    tab.setZoomFactor(1.25)
    #expect(String(data: raw, encoding: .utf8)?.contains("Needle") == true)
    #expect(hit && !miss && tab.state.zoomFactor == 1.25)
    let noWin = BrowserError.printFailed("The page is not in a window.")
    #expect(throws: noWin) { try tab.printPage() }
    let noFocus = BrowserError.agentActionFailed("no element is focused")
    await #expect(throws: noFocus) { try await input.insertText("early") }
    try await input.click(at: CGPoint(x: 20, y: 20), clickCount: 1)
    try await input.insertText("he\\llo")
    let lis = "document.addEventListener('keydown',e=>{window.k=[e.key,e.metaKey,e.ctrlKey]});1"
    _ = try await eval(lis)
    try await input.press(.character("k"), modifiers: [.command, .control])
    try await input.scroll(at: CGPoint(x: 300, y: 200), deltaX: 0, deltaY: 120)
    let inp = try await eval("[a.value,window.k.join(),window.scrollY]")
    #expect(inp == .array([.string("he\\llo"), .string("k,true,true"), .number(120)]))
    let (frame, sub) = (fake(FakeFrame()), fake(FakeFrame()) { $0.main = false })
    tab.bridgeMessage(["type": "audio", "frame": "a", "audible": true], frame: frame)
    #expect(tab.state.isAudible)
    tab.bridgeMessage(["type": "gone", "frame": "a"], frame: frame)
    tab.bridgeMessage(
      ["type": "favicon", "frame": "s", "url": "https://sub.example/i"], frame: sub)
    #expect(!tab.state.isAudible && tab.state.faviconURL?.lastPathComponent == "i.png")
    tab.close()
    let closedRest = tab.restoreEngineState(Data())
    #expect(tab.state.isClosed && !closedRest)
    let closedErr = BrowserError.tabClosed
    #expect(throws: closedErr) { try tab.printPage() }
    await #expect(throws: closedErr) { try await eval("1") }
    await #expect(throws: closedErr) { try await input.click(at: .zero, clickCount: 1) }
    let prof = BrowserProfile.ephemeral("data-\(UUID())")
    let store = engine.dataStore(for: prof)
    let cProps: [HTTPCookiePropertyKey: Any] = [
      .name: "s", .value: "1", .domain: "a.example", .path: "/",
    ]
    await store.httpCookieStore.setCookie(try #require(HTTPCookie(properties: cProps)))
    try await engine.removeData(.cache, for: prof, since: Date(), origins: [])
    #expect(await store.httpCookieStore.allCookies().count == 1)
    try await engine.removeData(.cookies, for: prof, since: nil, origins: [])
    #expect(await store.httpCookieStore.allCookies().isEmpty)
    try await engine.deleteProfileData(prof)
    #expect(engine.dataStore(for: prof) !== store)
  }

  @Test func downloadsAndHostLifecycle() async throws {
    let (tab, del) = try makeSysTab()
    defer { tab.close() }
    let dir = try tmpDir()
    let dataURL = try testURL("data:text/plain;base64,\(Data("hello".utf8).base64EncodedString())")
    let box = Box<WKDownload?>(nil)
    for _ in 0..<3 where box.value == nil {
      tab.webView.startDownload(using: URLRequest(url: dataURL)) { [weak tab] dlItem in
        guard let tab else { return }
        tab.webView(tab.webView, navigationAction: fakeAction(dataURL), didBecome: dlItem)
        box.value = dlItem
      }
      _ = try await waitUntil(steps: 150) { box.value != nil }
    }
    let dlObj = try #require(box.value)
    #expect(try await waitUntil { !del.requested.isEmpty })
    let dest = dir.appending(path: "a.txt")
    try del.last(BrowserDownloadPrompt.self).save(to: dest)
    let rec = try #require(del.started.first)
    #expect(try await waitUntil { rec.state == .complete })
    let body = try String(contentsOf: dest, encoding: .utf8)
    #expect(body == "hello" && tab.downloadTrackers.isEmpty)
    let tracker = SystemDownloadTracker(tab: tab, download: dlObj)
    let res = URLResponse(
      url: dest, mimeType: "application/zip", expectedContentLength: 10, textEncodingName: nil)
    tracker.download(dlObj, decideDestinationUsing: res, suggestedFilename: "f.zip") { _ in }
    try del.last(BrowserDownloadPrompt.self).save(to: dir.appending(path: "b.txt"))
    let tracked = try #require(del.started.last)
    tracker.download(dlObj, didFailWithError: BrowserError.downloadFailed("full"), resumeData: nil)
    #expect(Mirror(reflecting: tracked.state).children.first?.label == "failed")
    let cErr = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
    tracker.download(dlObj, didFailWithError: cErr, resumeData: nil)
    #expect(tracked.state == .cancelled)
    tracker.downloadDidFinish(dlObj)
    #expect(tracked.state == .complete && tracked.receivedBytes == 10)
    #expect(throws: BrowserError.self) { try tracked.cancel() }
    var gone: SystemBrowserTab? = try makeSysTab().0
    let orph = try SystemDownloadTracker(tab: #require(gone), download: dlObj)
    gone?.close()
    gone = nil
    var answered: URL? = dest
    orph.download(dlObj, decideDestinationUsing: res, suggestedFilename: "f.zip") { answered = $0 }
    #expect(answered == nil)
    #if os(macOS)
      let cfg = WKWebViewConfiguration()
      cfg.websiteDataStore = .nonPersistent()
      let failing = SystemBrowserTab(
        profile: .ephemeral("snap-\(UUID())"), configuration: cfg,
        makeWebView: { FailingWebView(frame: .zero, configuration: $0) })
      defer { failing.close() }
      await #expect {
        try await failing.takeSnapshotPNG()
      } throws: { ($0 as? BrowserError)?.tag == "snapshotFailed" }
      let (defs, key) = (try testDefaults(), SystemBrowserEngine.pendingRemovalKey)
      let (stuck, freed) = (UUID(), UUID())
      var attempts = 0
      let fail: @MainActor (UUID) throws -> Void = {
        if $0 == stuck {
          attempts += 1
          throw RemovalRefused()
        }
      }
      await SystemBrowserEngine.removeStore(
        stuck, remove: fail, retryDelay: .milliseconds(1), defaults: defs)
      #expect(attempts == 5 && defs.stringArray(forKey: key) == [stuck.uuidString])
      defs.set([stuck.uuidString, freed.uuidString, "bad"], forKey: key)
      await SystemBrowserEngine.removeQueuedStores(remove: fail, defaults: defs)
      #expect(defs.stringArray(forKey: key) == [stuck.uuidString])
      let needed = FakeTab(profile: .ephemeral("p"), agentMode: true)
      needed.recorder.needsHostWindow = true
      let dim = CGSize(width: 640, height: 480)
      let page = AgentPage(tab: needed, viewport: dim)
      let panel = try #require(needed.platformView.window as? NSPanel)
      #expect(panel.ignoresMouseEvents && !panel.canBecomeKey)
      #expect(needed.recorder.preparedViewport == dim)
      page.close()
      #expect(needed.state.isClosed && needed.platformView.window == nil)
    #endif
  }

  @Test func delegatePoliciesErrorsExternalLinksAndChallenges() async throws {
    let (tab, del) = try makeSysTab()
    defer { tab.close() }
    let page = try testURL("https://a.example/")
    func decAct(_ url: URL, dlFlag: Bool = false) -> ActPol? {
      var res: ActPol?
      tab.webView(tab.webView, decidePolicyFor: fakeAction(url, dlFlag: dlFlag)) { res = $0 }
      return res
    }
    func decRes(_ hdr: [String: String] = [:], main: Bool = true, show: Bool = true) throws
      -> ResPol?
    {
      let nav = fake(FakeNavigationResponse())
      let fields = hdr.isEmpty ? nil : hdr
      nav.res = try #require(
        HTTPURLResponse(url: page, statusCode: 200, httpVersion: nil, headerFields: fields))
      (nav.main, nav.show) = (main, show)
      var ans: ResPol?
      tab.webView(tab.webView, decidePolicyFor: nav) { ans = $0 }
      return ans
    }
    func chal(_ method: String, _ trust: SecTrust? = nil) -> Box<ChalAns> {
      let box = Box<ChalAns>((nil, nil))
      let req = URLAuthenticationChallenge(
        protectionSpace: FakeProtectionSpace(method, trust), proposedCredential: nil,
        previousFailureCount: 0, failureResponse: nil, error: nil, sender: SilentChallengeSender())
      tab.webView(tab.webView, didReceive: req) { box.value = ($0, $1) }
      return box
    }
    #expect(decAct(page) == .allow && decAct(page, dlFlag: true) == .download)
    tab.urlPolicy = RefusingPolicy(host: "a.example")
    #expect(decAct(page) == .cancel)
    #expect(tab.state.lastError == .navigationBlocked(url: page, reason: "not here"))
    tab.urlPolicy = nil
    let att = ["Content-Disposition": "Attachment; filename=a.zip"]
    let (pPlain, pAtt) = (try decRes(), try decRes(att))
    let (pHide, pSub) = (try decRes(show: false), try decRes(att, main: false))
    #expect(pPlain == .allow && pAtt == .download && pHide == .download && pSub == .allow)
    let down = try testURL("https://down.example/")
    let err = NSError(
      domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost,
      userInfo: [NSURLErrorFailingURLErrorKey: down])
    tab.webView(tab.webView, didFailProvisionalNavigation: nil, withError: err)
    if case .navigationFailed(let rep, _, _) = tab.state.lastError { #expect(rep == down) }
    tab.webView(tab.webView, didStartProvisionalNavigation: nil)
    let inter = NSError(
      domain: WKErrorDomain, code: SystemBrowserTab.frameLoadInterruptedByPolicyChange)
    tab.webView(tab.webView, didFail: nil, withError: inter)
    #expect(tab.state.lastError == nil)
    tab.webViewWebContentProcessDidTerminate(tab.webView)
    #expect(tab.state.lastError?.tag == "contentProcessTerminated")
    let basic = NSURLAuthenticationMethodHTTPBasic
    let srvTrust = NSURLAuthenticationMethodServerTrust
    let signed = chal(basic)
    let prompt: BrowserAuthPrompt = try del.last()
    prompt.respond(BrowserCredential(username: "user", password: "pw"))
    #expect(prompt.space.host == "a.example" && prompt.space.isSecure)
    #expect(signed.value.0 == .useCredential && signed.value.1?.user == "user")
    let authCancel = chal(basic)
    try del.last(BrowserAuthPrompt.self).cancel()
    #expect(authCancel.value.0 == .cancelAuthenticationChallenge)
    let count = del.requested.count
    let trusted = try UntrustedCertificate.trust()
    let chain = try #require(SecTrustCopyCertificateChain(trusted))
    #expect(SecTrustSetAnchorCertificates(trusted, chain) == errSecSuccess)
    let okTrust = chal(srvTrust, trusted)
    #expect(okTrust.value.0 == .performDefaultHandling && del.requested.count == count)
    let badTrust = try UntrustedCertificate.trust()
    let certCancel = chal(srvTrust, badTrust)
    let firstCert: BrowserCertificatePrompt = try del.last()
    firstCert.cancel()
    #expect(firstCert.isOverridable && certCancel.value.0 == .cancelAuthenticationChallenge)
    let certProc = chal(srvTrust, badTrust)
    try del.last(BrowserCertificatePrompt.self).proceed()
    let after = del.requested.count
    let cached = chal(srvTrust, badTrust)
    #expect(certProc.value.0 == .useCredential && cached.value.0 == .useCredential)
    #expect(del.requested.count == after)
    #if os(macOS)
      SystemSideEffects.reset()
      let link = try testURL("mailto:a@example.com")
      #expect(decAct(link) == .cancel && SystemSideEffects.record.openedURLs.isEmpty)
      try del.last(BrowserDialogPrompt.self).accept()
      #expect(try await waitUntil { SystemSideEffects.record.openedURLs == [link] })
      tab.delegate = nil
      #expect(decAct(link) == .cancel && tab.state.lastError?.tag == "featureUnsupported")
    #endif
  }

  @Test func delegateDialogsPermissionsChooserPopupsAndWithdrawal() async throws {
    let (tab, del) = try makeSysTab()
    defer { tab.close() }
    try await loadHTML(tab, "<p>p</p>")
    var seen: [BrowserDialogPrompt] = []
    var accept = true
    var replyText: String?
    del.onPrompt = { prompt in
      guard let dlg: BrowserDialogPrompt = prompt.payload() else { return }
      seen.append(dlg)
      if accept { dlg.accept(text: dlg.kind == .prompt ? replyText : nil) } else { dlg.cancel() }
    }
    func eval(_ code: String) async throws -> BrowserScriptValue {
      try await tab.evaluateJavaScript(code)
    }
    _ = try await eval("alert('careful')")
    #expect(seen.last?.kind == .alert && seen.last?.message == "careful")
    #expect(try await eval("confirm('really?')") == .bool(true))
    replyText = "typed"
    #expect(try await eval("prompt('name?', 'init')") == .string("typed"))
    accept = false
    let nilPrompt = try await eval("prompt('name?') === null")
    #expect(nilPrompt == .bool(true) && tab.state.pendingPrompts.isEmpty)
    del.onPrompt = { _ in }
    let (cap, prevUI) = (FrameCatcher(), tab.webView.uiDelegate)
    tab.webView.uiDelegate = cap
    _ = try await eval("alert('hi'); 1")
    tab.webView.uiDelegate = prevUI
    let frame = try #require(cap.frame)
    var permDec: WKPermissionDecision?
    tab.webView(
      tab.webView, requestMediaCapturePermissionFor: frame.securityOrigin,
      initiatedByFrame: frame, type: .cameraAndMicrophone
    ) { permDec = $0 }
    let perm: BrowserPermissionPrompt = try del.last()
    perm.allow()
    #expect(perm.permissions == [.camera, .microphone] && permDec == .grant)
    #if os(macOS)
      var chosen: [URL] = []
      let panel = fake(FakeOpenPanelParameters()) { $0.multi = true }
      tab.webView(tab.webView, runOpenPanelWith: panel, initiatedByFrame: frame) {
        chosen = $0 ?? []
      }
      let chooser: BrowserFileChooserPrompt = try del.last()
      let file = [URL(filePath: "/tmp/a.txt")]
      chooser.choose(file)
      #expect(chooser.mode == .openMultiple && chosen == file)
    #endif
    func openPopup(_ size: CGSize? = nil) throws -> WKWebView? {
      let cfg = WKWebViewConfiguration()
      cfg.websiteDataStore = .nonPersistent()
      let feat = fake(FakeWindowFeatures()) { $0.size = size }
      let act = fakeAction(try testURL("https://a.example/popup"))
      return tab.webView(tab.webView, createWebViewWith: cfg, for: act, windowFeatures: feat)
    }
    tab.popupPolicy = .block
    let blkPop = try openPopup()
    #expect(blkPop == nil && del.blocked.count == 1)
    (tab.popupPolicy, tab.urlPolicy) = (.allow, RefusingPolicy(host: "a.example"))
    let deniedPop = try openPopup()
    #expect(deniedPop == nil && tab.state.lastError?.tag == "navigationBlocked")
    tab.urlPolicy = RefusingPolicy(host: "other.example")
    _ = try openPopup()
    #expect(del.opened.last?.disposition == .foregroundTab)
    let size = CGSize(width: 300, height: 200)
    _ = try openPopup(size)
    #expect(del.opened.last?.disposition == .popup && del.opened.last?.requestedSize == size)
    let prevReq = del.requested.count
    var scriptEnded = false
    Task {
      _ = try? await eval("alert('wait'); 1")
      scriptEnded = true
    }
    #expect(try await waitUntil { del.requested.count > prevReq })
    tab.close()
    #expect(del.cancelled.count == 1 && tab.state.pendingPrompts.isEmpty)
    #expect(try await waitUntil(steps: 150) { scriptEnded })
    let orphan = try makeSysTab().0
    orphan.delegate = nil
    var denied = false
    orphan.present(.permission(permPrompt(origin: "o") { denied = ($0 == .deny) }))
    #expect(denied && orphan.state.lastError?.tag == "featureUnsupported")
    orphan.webViewDidClose(orphan.webView)
    #expect(orphan.state.isClosed && orphan.webView.uiDelegate == nil)
  }
}
