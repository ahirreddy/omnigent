import Foundation
import OmnigentViewTesting
import Security
import Testing
import WebKit

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
#endif

@MainActor
@Suite("System tab navigation decisions", .serialized)
struct SystemTabNavigationTests {
  private func decide(_ tab: SystemBrowserTab, _ action: WKNavigationAction)
    -> WKNavigationActionPolicy?
  {
    var decided: WKNavigationActionPolicy?
    tab.webView(tab.webView, decidePolicyFor: action) { decided = $0 }
    return decided
  }

  @Test func actionAndResponsePolicies() throws {
    let fixture = try SystemTabFixture()
    let page = try testURL("https://a.example/")
    #expect(decide(fixture.tab, FakeNavigationAction(url: page)) == .allow)
    #expect(decide(fixture.tab, FakeNavigationAction(url: page, shouldDownload: true)) == .download)
    fixture.tab.urlPolicy = RefusingPolicy(host: "a.example")
    #expect(decide(fixture.tab, FakeNavigationAction(url: page)) == .cancel)
    #expect(fixture.tab.state.lastError == .navigationBlocked(url: page, reason: "not here"))

    func decideResponse(_ response: WKNavigationResponse) -> WKNavigationResponsePolicy? {
      var decided: WKNavigationResponsePolicy?
      fixture.tab.webView(fixture.tab.webView, decidePolicyFor: response) { decided = $0 }
      return decided
    }
    let plain = try #require(
      HTTPURLResponse(url: page, statusCode: 200, httpVersion: nil, headerFields: nil))
    let attachment = try #require(
      HTTPURLResponse(
        url: page, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Disposition": "Attachment; filename=a.zip"]))
    #expect(decideResponse(FakeNavigationResponse(response: plain)) == .allow)
    #expect(decideResponse(FakeNavigationResponse(response: attachment)) == .download)
    #expect(decideResponse(FakeNavigationResponse(response: plain, canShow: false)) == .download)
    #expect(decideResponse(FakeNavigationResponse(response: attachment, mainFrame: false)) == .allow)
  }

  #if os(macOS)
    @Test func externalLinksConfirmWithDelegateOrRefuseWithout() async throws {
      let fixture = try SystemTabFixture()
      defer { fixture.tab.close() }
      SystemSideEffects.reset()
      let link = try testURL("mailto:a@example.com")
      #expect(decide(fixture.tab, FakeNavigationAction(url: link)) == .cancel)
      guard case .dialog(let dialog)? = fixture.delegate.requested.first else {
        Issue.record("expected confirmation dialog")
        return
      }
      #expect(SystemSideEffects.record.openedURLs.isEmpty)
      dialog.accept()
      #expect(try await waitUntil { SystemSideEffects.record.openedURLs == [link] })

      fixture.tab.delegate = nil
      #expect(decide(fixture.tab, FakeNavigationAction(url: link)) == .cancel)
      guard case .featureUnsupported(_, .system)? = fixture.tab.state.lastError else {
        Issue.record("expected featureUnsupported without delegate")
        return
      }
    }
  #endif

  @Test func navigationFailuresCancellationAndProcessTermination() throws {
    let fixture = try SystemTabFixture()
    let tab = fixture.tab
    let url = try testURL("https://down.example/")
    let failed = NSError(
      domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost,
      userInfo: [NSURLErrorFailingURLErrorKey: url])
    tab.webView(tab.webView, didFailProvisionalNavigation: nil, withError: failed)
    guard case .navigationFailed(let reported, _, _)? = tab.state.lastError else {
      Issue.record("expected navigationFailed")
      return
    }
    #expect(reported == url)
    tab.webView(tab.webView, didStartProvisionalNavigation: nil)
    #expect(tab.state.lastError == nil)

    tab.webView(
      tab.webView, didFail: nil,
      withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
    #expect(tab.state.lastError == .navigationCancelled(url: nil))
    tab.state.lastError = nil
    tab.webView(
      tab.webView, didFail: nil,
      withError: NSError(
        domain: WKErrorDomain, code: SystemBrowserTab.frameLoadInterruptedByPolicyChange))
    #expect(tab.state.lastError == nil)

    tab.webViewWebContentProcessDidTerminate(tab.webView)
    guard case .contentProcessTerminated? = tab.state.lastError else {
      Issue.record("expected contentProcessTerminated")
      return
    }
  }
}

@MainActor
@Suite("System tab auth and certificate challenges", .serialized)
struct SystemTabChallengeTests {
  private final class AnswerBox {
    var disposition: URLSession.AuthChallengeDisposition?
    var credential: URLCredential?
  }

  private func receive(_ space: URLProtectionSpace, on tab: SystemBrowserTab) -> AnswerBox {
    let box = AnswerBox()
    let challenge = URLAuthenticationChallenge(
      protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
      failureResponse: nil, error: nil, sender: SilentChallengeSender())
    tab.webView(tab.webView, didReceive: challenge) { disposition, credential in
      box.disposition = disposition
      box.credential = credential
    }
    return box
  }

  @Test func httpAuthAndUnhandledOrTrustedChallenges() throws {
    let fixture = try SystemTabFixture()
    defer { fixture.tab.close() }
    let space = FakeProtectionSpace(method: NSURLAuthenticationMethodHTTPBasic)
    let signedIn = receive(space, on: fixture.tab)
    guard case .authentication(let prompt)? = fixture.delegate.requested.last else {
      Issue.record("expected auth prompt")
      return
    }
    #expect(prompt.space.host == "a.example" && prompt.space.port == 8443 && prompt.space.isSecure)
    prompt.respond(BrowserCredential(username: "user", password: "test-password"))
    #expect(signedIn.disposition == .useCredential && signedIn.credential?.user == "user")
    #expect(signedIn.credential?.persistence == URLCredential.Persistence.none)

    let cancelled = receive(space, on: fixture.tab)
    guard case .authentication(let second)? = fixture.delegate.requested.last else {
      Issue.record("expected second auth prompt")
      return
    }
    second.cancel()
    #expect(cancelled.disposition == .cancelAuthenticationChallenge)

    let count = fixture.delegate.requested.count
    #expect(
      receive(FakeProtectionSpace(method: NSURLAuthenticationMethodClientCertificate), on: fixture.tab)
        .disposition == .performDefaultHandling)
    let trust = try UntrustedCertificate.trust()
    let chain = try #require(SecTrustCopyCertificateChain(trust))
    #expect(SecTrustSetAnchorCertificates(trust, chain) == errSecSuccess)
    #expect(
      receive(FakeProtectionSpace(method: NSURLAuthenticationMethodServerTrust, trust: trust), on: fixture.tab)
        .disposition == .performDefaultHandling)
    #expect(fixture.delegate.requested.count == count)
  }

  @Test func untrustedCertificateAsksAndRemembersOverride() throws {
    let fixture = try SystemTabFixture()
    defer { fixture.tab.close() }
    let trust = try UntrustedCertificate.trust()
    let space = FakeProtectionSpace(method: NSURLAuthenticationMethodServerTrust, trust: trust)

    let cancelled = receive(space, on: fixture.tab)
    guard case .certificateError(let first)? = fixture.delegate.requested.last else {
      Issue.record("expected certificate prompt")
      return
    }
    #expect(first.subject == "omnigent.test" && first.isOverridable)
    first.cancel()
    #expect(cancelled.disposition == .cancelAuthenticationChallenge && fixture.tab.certificateExceptions.isEmpty)

    let proceeded = receive(space, on: fixture.tab)
    guard case .certificateError(let second)? = fixture.delegate.requested.last else {
      Issue.record("expected certificate prompt")
      return
    }
    try second.proceed()
    #expect(proceeded.disposition == .useCredential)

    let count = fixture.delegate.requested.count
    #expect(receive(space, on: fixture.tab).disposition == .useCredential)
    #expect(fixture.delegate.requested.count == count)
  }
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

  static func frameOfPage(at base: String) async throws -> (WKFrameInfo, WKWebView) {
    let webView = WKWebView()
    let catcher = FrameCatcher()
    webView.uiDelegate = catcher
    webView.loadHTMLString("<p>page</p>", baseURL: URL(string: base))
    #expect(try await waitUntil { webView.url != nil && !webView.isLoading })
    _ = try await webView.evaluateJavaScript("alert('hello'); 1")
    #expect(try await waitUntil { catcher.frame != nil })
    return (try #require(catcher.frame), webView)
  }
}

@MainActor
private final class PromptAnswers {
  var seen: [BrowserDialogPrompt] = []
  var accept = true
  var text: String?
}

@MainActor
@Suite("System tab prompts and popups", .serialized)
struct SystemTabPromptAndPopupTests {
  @Test func javaScriptDialogsReturnAnswersToPage() async throws {
    let fixture = try SystemTabFixture()
    defer { fixture.tab.close() }
    try await fixture.load("<p>page</p>")
    let answers = PromptAnswers()
    fixture.delegate.onPrompt = { prompt in
      guard case .dialog(let dialog) = prompt else { return }
      answers.seen.append(dialog)
      switch (dialog.kind, answers.accept) {
      case (.prompt, true): dialog.accept(text: answers.text)
      case (_, true): dialog.accept()
      case (_, false): dialog.cancel()
      }
    }
    _ = try await fixture.tab.evaluateJavaScript("alert('careful')")
    #expect(answers.seen.last?.kind == .alert && answers.seen.last?.message == "careful")
    #expect(try await fixture.tab.evaluateJavaScript("confirm('really?')") == .bool(true))
    answers.text = "typed"
    #expect(try await fixture.tab.evaluateJavaScript("prompt('name?', 'initial')") == .string("typed"))
    answers.accept = false
    #expect(try await fixture.tab.evaluateJavaScript("prompt('name?') === null") == .bool(true))
    #expect(fixture.tab.state.pendingPrompts.isEmpty)
  }

  @Test func mediaCaptureAndFileChooserMapPermissionsAndModes() async throws {
    let fixture = try SystemTabFixture()
    defer { fixture.tab.close() }
    let (frame, keepAlive) = try await FrameCatcher.frameOfPage(at: "https://a.example:8443/")
    defer { withExtendedLifetime(keepAlive) {} }

    var decision: WKPermissionDecision?
    fixture.tab.webView(
      fixture.tab.webView, requestMediaCapturePermissionFor: frame.securityOrigin,
      initiatedByFrame: frame, type: .cameraAndMicrophone
    ) { decision = $0 }
    guard case .permission(let permission)? = fixture.delegate.requested.last else {
      Issue.record("expected permission prompt")
      return
    }
    #expect(permission.permissions == [.camera, .microphone])
    permission.allow()
    #expect(decision == .grant)

    #if os(macOS)
      var chosen: [URL] = []
      fixture.tab.webView(
        fixture.tab.webView,
        runOpenPanelWith: FakeOpenPanelParameters(multiple: true), initiatedByFrame: frame
      ) { chosen = $0 ?? [] }
      guard case .fileChooser(let chooser)? = fixture.delegate.requested.last else {
        Issue.record("expected file chooser")
        return
      }
      #expect(chooser.mode == .openMultiple)
      let file = [URL(filePath: "/tmp/a.txt")]
      chooser.choose(file)
      #expect(chosen == file)
    #endif
  }

  @Test func noDelegateDeniesAndClosingWithdrawsOpenPrompts() async throws {
    let fixture = try SystemTabFixture()
    try await fixture.load("<p>page</p>")
    let tab = fixture.tab
    var scriptEnded = false
    Task {
      _ = try? await tab.evaluateJavaScript("alert('wait'); 1")
      scriptEnded = true
    }
    #expect(try await waitUntil { !fixture.delegate.requested.isEmpty })
    tab.close()
    #expect(fixture.delegate.cancelled.count == 1 && tab.state.pendingPrompts.isEmpty)
    #expect(try await waitUntil(timeout: .seconds(3)) { scriptEnded })

    let orphan = try SystemTabFixture()
    defer { orphan.tab.close() }
    orphan.tab.delegate = nil
    var denied = false
    orphan.tab.present(
      .permission(BrowserPermissionPrompt(origin: "o", permissions: .camera) { denied = ($0 == .deny) })
    )
    #expect(denied)
    guard case .featureUnsupported(_, .system)? = orphan.tab.state.lastError else {
      Issue.record("expected featureUnsupported without delegate")
      return
    }
  }

  @Test func popupsEnforcePolicyDispositionsAndSelfClose() throws {
    func open(
      _ fixture: SystemTabFixture, url: String = "https://a.example/popup",
      features: WKWindowFeatures = FakeWindowFeatures()
    ) throws -> WKWebView? {
      let configuration = WKWebViewConfiguration()
      configuration.websiteDataStore = .nonPersistent()
      return fixture.tab.webView(
        fixture.tab.webView, createWebViewWith: configuration,
        for: FakeNavigationAction(url: try testURL(url)), windowFeatures: features)
    }

    let fixture = try SystemTabFixture()
    defer { fixture.tab.close() }
    fixture.tab.popupPolicy = .block
    #expect(try open(fixture) == nil && fixture.delegate.blocked.count == 1)

    fixture.tab.popupPolicy = .allow
    fixture.tab.urlPolicy = RefusingPolicy(host: "a.example")
    #expect(try open(fixture) == nil && fixture.delegate.opened.isEmpty)
    guard case .navigationBlocked? = fixture.tab.state.lastError else {
      Issue.record("expected navigationBlocked")
      return
    }

    fixture.tab.urlPolicy = RefusingPolicy(host: "other.example")
    #expect(try open(fixture) != nil)
    #expect(fixture.delegate.opened.last?.disposition == .foregroundTab)
    #expect((fixture.delegate.opened.last?.tab as? SystemBrowserTab)?.urlPolicy != nil)

    let size = CGSize(width: 300, height: 200)
    #expect(try open(fixture, features: FakeWindowFeatures(size: size)) != nil)
    #expect(fixture.delegate.opened.last?.disposition == .popup)
    #expect(fixture.delegate.opened.last?.requestedSize == size)

    fixture.tab.webViewDidClose(fixture.tab.webView)
    #expect(fixture.tab.state.isClosed && fixture.tab.webView.uiDelegate == nil)
  }
}

#if os(macOS)
  private final class FailingWebView: WKWebView {
    override func takeSnapshot(
      with snapshotConfiguration: WKSnapshotConfiguration?,
      completionHandler: @escaping @MainActor (NSImage?, (any Error)?) -> Void
    ) {
      completionHandler(nil, CocoaError(.featureUnsupported))
    }
  }

  private struct RemovalRefused: Error {}

  @MainActor
  @Suite("System tab failures and agent host panel", .serialized)
  struct SystemTabFailureAndPanelTests {
    @Test func snapshotAndBridgeFailures() async throws {
      let configuration = WKWebViewConfiguration()
      configuration.websiteDataStore = .nonPersistent()
      let failingTab = SystemBrowserTab(
        profile: .ephemeral("snapshot-\(UUID().uuidString)"), configuration: configuration,
        makeWebView: { FailingWebView(frame: .zero, configuration: $0) })
      defer { failingTab.close() }
      await #expect {
        try await failingTab.takeSnapshotPNG()
      } throws: { error in
        if case .snapshotFailed = error as? BrowserError { true } else { false }
      }

      let fixture = try SystemTabFixture()
      defer { fixture.tab.close() }
      try await fixture.load("<p>Page</p>")
      #expect(try await !fixture.tab.find("", forward: true, caseSensitive: false).matchFound)
      #expect(try await waitUntil { !fixture.tab.bridgeFrames.isEmpty })
      _ = try await fixture.tab.webView.evaluateJavaScript(
        "globalThis.__omnigentBrowser.setMuted = () => { throw new Error('boom') }; true",
        in: nil, contentWorld: SystemPageBridge.world)
      fixture.tab.setAudioMuted(true)
      #expect(
        try await waitUntil {
          guard case .scriptFailed(let message) = fixture.tab.state.lastError else { return false }
          return message.hasPrefix("Muting failed: ")
        })
    }

    @Test func storeRemovalRetriesAndQueuesPersistentFailures() async throws {
      let defaults = try isolatedDefaults()
      let stuck = UUID()
      var attempts = 0
      await SystemBrowserEngine.removeStore(
        stuck,
        remove: { _ in
          attempts += 1
          throw RemovalRefused()
        }, retryDelay: .milliseconds(1), defaults: defaults)
      #expect(attempts == 5)
      #expect(defaults.stringArray(forKey: SystemBrowserEngine.pendingRemovalKey) == [stuck.uuidString])

      let freed = UUID()
      defaults.set([stuck.uuidString, freed.uuidString], forKey: SystemBrowserEngine.pendingRemovalKey)
      await SystemBrowserEngine.removeQueuedStores(
        remove: { id in if id == stuck { throw RemovalRefused() } }, defaults: defaults)
      #expect(defaults.stringArray(forKey: SystemBrowserEngine.pendingRemovalKey) == [stuck.uuidString])
    }

    @Test func agentHostPanelCreatedOnlyWhenNeeded() throws {
      OffscreenWindow(NSView()).close()
      let needed = AgentFakeTab(profile: .ephemeral("panel"))
      needed.recorder.needsHostWindow = true
      let viewport = CGSize(width: 640, height: 480)
      let page = AgentPage(tab: needed, viewport: viewport)
      let panel = try #require(needed.platformView.window as? NSPanel)
      #expect(panel.ignoresMouseEvents && !panel.canBecomeKey)
      #expect(panel.styleMask.contains(.nonactivatingPanel))
      #expect(needed.recorder.preparedViewport == viewport)
      page.close()
      #expect(needed.state.isClosed && needed.platformView.window == nil)

      let offscreen = AgentFakeTab(profile: .ephemeral("no-panel"))
      let headless = AgentPage(tab: offscreen, viewport: CGSize(width: 10, height: 10))
      #expect(offscreen.platformView.window == nil)
      headless.close()
      #expect(offscreen.state.isClosed)
    }
  }
#endif
