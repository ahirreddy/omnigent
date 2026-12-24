#if os(macOS)
  import CoreGraphics
  import Darwin
  import Foundation
  import OWLProtocol
  import OmnigentBrowser
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentBrowserChromium
  @testable import OmnigentWebLayer

  /// A tab of an engine whose session looks ready but has no host. What the tab would send
  /// is recorded, and host messages are delivered by hand.
  @MainActor
  final class ChromiumTabFixture {
    struct Sent {
      let kind: OWLMessageKind
      let target: UInt64
      let fields: WireDecoder
    }

    let session: Session
    let engine: ChromiumBrowserEngine
    let tab: ChromiumBrowserTab
    let recorder = RecordingTabDelegate()
    let root: URL
    var sent: [Sent] = []

    var webView: WebView { tab.webView }
    func agentInput() throws -> ChromiumAgentInput { try #require(tab.agentInput as? ChromiumAgentInput) }

    init(withDelegate: Bool = true) throws {
      SystemSideEffects.install()
      root = FileManager.default.temporaryDirectory.appending(path: "owl-chromium-tests-\(UUID().uuidString)")
      session = Session(configuration: SessionConfiguration(hostAppURL: root.appending(path: "absent.app"), rootCacheURL: root))
      engine = ChromiumBrowserEngine.attach(to: session)
      session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
      session.state = .ready(
        HostInfo(
          pid: 1, cefVersion: "cef-test", chromiumVersion: "test", protocolVersion: "1.3",
          renderMode: .ioSurface, spawnDuration: .zero, helloDuration: .zero, readyDuration: .zero,
          hostInitMilliseconds: 0))
      let made = engine.makeTab(profile: BrowserProfile(identifier: "tests", persistence: .ephemeral), initialURL: nil)
      tab = try #require(made as? ChromiumBrowserTab)
      tab.webView.status = .live
      if withDelegate { tab.delegate = recorder }
      session.outgoingTap = { [weak self] kind, target, fields in
        self?.sent.append(Sent(kind: kind, target: target, fields: fields))
      }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func receive(_ kind: OWLMessageKind, target: UInt64? = nil, _ fields: WireEncoder) throws {
      session.handle(
        IncomingMessage(
          kindValue: kind.rawValue, request: 0, target: target ?? webView.id,
          protocolMajor: UInt16(OWL_PROTOCOL_MAJOR), fields: try WireDecoder(fields.bytes), port: nil))
    }

    func last(_ kind: OWLMessageKind) -> WireDecoder? { sent.last { $0.kind == kind }?.fields }

    func connect() throws {
      session.outgoingTap = nil
      let channel = try HostChannel.listen(
        serviceName: "ai.omnigent.owl.test.\(getpid()).\(UUID().uuidString.prefix(8))")
      var name = mach_port_t(MACH_PORT_NULL)
      #expect(mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &name) == KERN_SUCCESS)
      #expect(
        mach_port_insert_right(mach_task_self_, name, name, mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND))
          == KERN_SUCCESS)
      try channel.adoptPeer(MachSendRight(name: name))
      session.channel = channel
    }

    func answer(_ fields: WireEncoder) async throws {
      #expect(await eventually { !self.session.replies.isEmpty })
      let id = try #require(session.replies.keys.min())
      session.handle(
        IncomingMessage(
          kindValue: .max, request: id, target: 0, protocolMajor: 1,
          fields: try WireDecoder(fields.bytes), port: nil))
    }

    func eventually(_ condition: () -> Bool) async -> Bool {
      for _ in 0..<500 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
      }
      return condition()
    }
  }

  @MainActor
  final class RecordingTabDelegate: BrowserTabDelegate {
    var requested: [BrowserPrompt] = []
    var cancelled: [BrowserPrompt] = []
    var popups: [BrowserPopup] = []
    var blocked: [BrowserBlockedPopup] = []
    var downloads: [BrowserDownload] = []

    func tab(_ tab: any BrowserTab, didRequest prompt: BrowserPrompt) { requested.append(prompt) }
    func tab(_ tab: any BrowserTab, didCancel prompt: BrowserPrompt) { cancelled.append(prompt) }
    func tab(_ tab: any BrowserTab, didOpen popup: BrowserPopup) { popups.append(popup) }
    func tab(_ tab: any BrowserTab, didBlock popup: BrowserBlockedPopup) { blocked.append(popup) }
    func tab(_ tab: any BrowserTab, didStart download: BrowserDownload) {
      downloads.append(download)
    }
  }

  nonisolated struct DenyEverything: BrowserURLPolicy {
    var rules: BrowserURLRules { BrowserURLRules() }
    func evaluate(_ url: URL) -> BrowserURLDecision { .deny("refused in a test") }
  }

  @MainActor
  @Suite("Chromium tab")
  struct ChromiumTabTests {
    @Test func navigationCommandsZoomAndPolicies() throws {
      let fixture = try ChromiumTabFixture()
      let tab = fixture.tab
      tab.goBack()
      tab.goForward()
      tab.reload()
      tab.reload(ignoringCache: true)
      tab.stopLoading()
      tab.stopFinding()
      tab.setAudioMuted(true)
      let url = try #require(URL(string: "https://example.test/"))
      tab.load(url)
      let kinds = Set(fixture.sent.map(\.kind))
      for kind: OWLMessageKind in [.goBack, .goForward, .reload, .stop, .navigate, .stopFind] {
        #expect(kinds.contains(kind), "\(kind)")
      }
      #expect(tab.engineRestoreData == nil && !tab.restoreEngineState(Data([1, 2])))
      #expect(tab.agentInput.isRendererDirect && !tab.agentInput.needsHostWindow)

      tab.setZoomFactor(1.44)
      #expect(abs(fixture.webView.zoomLevel - 2) < 1e-9)
      #expect(abs(tab.state.zoomFactor - 1.44) < 1e-9)

      tab.urlPolicy = DenyEverything()
      #expect(fixture.webView.navigationRules != nil)
      fixture.sent.removeAll()
      tab.load(url)
      #expect(fixture.sent.isEmpty)
      #expect(tab.state.lastError == .navigationBlocked(url: url, reason: "refused in a test"))
      tab.urlPolicy = nil
      tab.popupPolicy = .block
      #expect(fixture.webView.navigationRules == nil && fixture.webView.popupPolicy == .block)
    }

    @Test func historyFallbackReportedHistoryAndViewSource() throws {
      let fixture = try ChromiumTabFixture()
      #expect(fixture.tab.navigationHistory == .empty)
      #expect(throws: BrowserError.invalidURL("view-source")) {
        try fixture.tab.viewSourceURL()
      }
      let first = try #require(URL(string: "https://a.test/"))
      let second = try #require(URL(string: "https://b.test/"))
      fixture.webView.url = first
      fixture.webView.title = "A"
      #expect(fixture.tab.navigationHistory.entries.map(\.url) == [first])
      #expect(
        try fixture.tab.viewSourceURL().absoluteString == "view-source:\(first.absoluteString)")

      fixture.webView.navigationHistory = WebNavigationHistory(
        entries: [
          WebNavigationEntry(url: first, title: "A"), WebNavigationEntry(url: second, title: "B"),
        ], currentIndex: 1)
      let history = fixture.tab.navigationHistory
      #expect(history.entries.map(\.url) == [first, second] && history.currentIndex == 1)
    }

    @Test func requestsConvertRepliesAndNotReadyErrors() async throws {
      let fixture = try ChromiumTabFixture()
      try fixture.tab.showDevTools()
      #expect(fixture.last(.showDevTools) != nil)

      fixture.session.outgoingTap = nil
      await #expect(throws: BrowserError.tabNotReady) { _ = try await fixture.tab.evaluateJavaScript("1") }
      await #expect(throws: BrowserError.tabNotReady) { _ = try await fixture.tab.takeSnapshotPNG() }
      await #expect(throws: BrowserError.printFailed("The page is not in a window.")) {
        try await fixture.tab.printPage()
      }
      #expect(throws: BrowserError.tabNotReady) { try fixture.tab.showDevTools() }

      try fixture.connect()
      defer { fixture.session.tearDownConnection() }
      let tab = fixture.tab
      let good = Task { try await tab.evaluateJavaScript("1") }
      try await fixture.answer(WireEncoder().bool(.success, true).string(.JSON, #"{"result":{"value":2}}"#))
      #expect(try await good.value == .number(2))

      let bad = Task { try await tab.evaluateJavaScript("1") }
      try await fixture.answer(WireEncoder().string(.JSON, #"{"message":"nope"}"#))
      await #expect(throws: BrowserError.devToolsFailed(method: "Runtime.evaluate", message: "nope")) {
        try await bad.value
      }

      let png = Task { try await tab.takeSnapshotPNG() }
      try await fixture.answer(WireEncoder().bool(.success, true).bytes(.PNG, [1]))
      #expect(try await png.value == Data([1]))

      let lost = Task { try await tab.find("x", forward: false, caseSensitive: true) }
      #expect(await fixture.eventually { fixture.webView.pendingFind != nil })
      tab.close()
      #expect(try await lost.value.matchFound == false)
    }

    @Test func closingAndHostAudioState() throws {
      let fixture = try ChromiumTabFixture()
      try fixture.receive(
        .audioStateChanged, WireEncoder().bool(.audible, true).bool(.muted, true))
      fixture.tab.syncState()
      #expect(fixture.tab.state.isAudible && fixture.tab.state.isMuted)

      fixture.tab.close()
      fixture.tab.close()
      #expect(fixture.tab.state.isClosed && fixture.webView.status == .closed)
      #expect(throws: BrowserError.tabClosed) { try fixture.agentInput().insertText("x") }
    }
  }

  @MainActor
  @Suite("Chromium agent input")
  struct ChromiumAgentInputTests {
    @Test func keysScrollViewportAndLegacyTextFallback() throws {
      let fixture = try ChromiumTabFixture()
      let input = try fixture.agentInput()
      for key: BrowserAgentKey in [.enter, .tab, .escape, .backspace, .arrowDown, .character("a")] {
        fixture.sent.removeAll()
        try input.press(key, modifiers: [.shift, .command])
        #expect(!fixture.sent.isEmpty, "\(key)")
      }
      try input.scroll(at: .zero, deltaX: 3, deltaY: -4)
      let wheel = try #require(fixture.last(.inputMouse))
      #expect(wheel.double(.deltaX) == -3 && wheel.double(.deltaY) == 4)

      input.prepareForAgent(viewport: CGSize(width: 800, height: 600))
      #expect(fixture.webView.rendersOffscreen)
      #expect(fixture.webView.size == CGSize(width: 800, height: 600))

      fixture.sent.removeAll()
      fixture.session.hostMinor = 0
      try input.insertText("a\nb")
      #expect(fixture.sent.contains { $0.kind == .inputKey })
      #expect(!fixture.sent.contains { $0.kind == .imeCommitText })
    }

    @Test func inputAfterCloseReportsClosedTab() throws {
      var fixture: ChromiumTabFixture? = try ChromiumTabFixture()
      let input = try #require(try fixture?.agentInput())
      fixture?.tab.close()
      fixture = nil
      #expect(throws: BrowserError.tabClosed) { try input.click(at: .zero, clickCount: 1) }
      #expect(throws: BrowserError.tabClosed) { try input.insertText("x") }
      #expect(throws: BrowserError.tabClosed) { try input.press(.enter, modifiers: []) }
    }
  }

  @MainActor
  private func lastPrompt(_ fixture: ChromiumTabFixture) throws -> BrowserPrompt {
    try #require(fixture.recorder.requested.last)
  }

  @MainActor
  @Suite("Chromium prompts, downloads, and popups")
  struct ChromiumBridgeEventTests {
    @Test func dialogsPermissionsAndCancellation() throws {
      let fixture = try ChromiumTabFixture()
      try fixture.receive(
        .jsDialog, WireEncoder().u64(.promptID, 1).u64(.dialogKind, OWLDialogKind.prompt.rawValue))
      guard case .dialog(let prompt) = try lastPrompt(fixture) else {
        Issue.record("expected dialog")
        return
      }
      #expect(prompt.kind == .prompt && fixture.tab.state.pendingPrompts.count == 1)
      prompt.accept(text: "ok")
      #expect(fixture.tab.state.pendingPrompts.isEmpty && fixture.last(.dialogReply)?.string(.text) == "ok")

      let bits = OWLPermission.camera.rawValue | OWLPermission.microphone.rawValue
      try fixture.receive(
        .permissionRequest,
        WireEncoder().u64(.promptID, 3).string(.origin, "https://meet.test/").u64(.permissions, bits)
      )
      guard case .permission(let permission) = try lastPrompt(fixture) else {
        Issue.record("expected permission")
        return
      }
      #expect(permission.permissions.rawValue == bits)
      permission.allow()
      #expect(fixture.tab.state.pendingPrompts.isEmpty)

      try fixture.receive(.jsDialog, WireEncoder().u64(.promptID, 9).u64(.dialogKind, 0))
      guard case .dialog(let withdrawn) = try lastPrompt(fixture) else {
        Issue.record("expected dialog")
        return
      }
      try fixture.receive(
        .promptCancelled, WireEncoder().u64(.promptID, 9).string(.reason, "nav"))
      #expect(withdrawn.isFinished && withdrawn.cancellationReason == "nav")
      #expect(fixture.recorder.cancelled.count == 1 && fixture.tab.state.pendingPrompts.isEmpty)
    }

    @Test func authCertificateFileChooserAndNoDelegateRefusal() throws {
      let fixture = try ChromiumTabFixture()
      try fixture.receive(
        .authRequest,
        WireEncoder().u64(.promptID, 1).string(.origin, "https://a.test").string(.host, "a.test")
          .bool(.isProxy, true))
      guard case .authentication(let auth) = try lastPrompt(fixture) else {
        Issue.record("expected auth")
        return
      }
      #expect(auth.space.isProxy && auth.space.isSecure)
      auth.respond(BrowserCredential(username: "u", password: "p"))
      #expect(fixture.last(.authReply)?.string(.username) == "u")

      try fixture.receive(
        .certificateError,
        WireEncoder().u64(.promptID, 2).string(.URL, "https://bad.test/").i64(.errorCode, -201)
          .bool(.overridable, true))
      guard case .certificateError(let cert) = try lastPrompt(fixture) else {
        Issue.record("expected certificate error")
        return
      }
      try cert.proceed()
      #expect(fixture.tab.state.pendingPrompts.isEmpty)

      let accept = #"[{"filter":"image/*","extensions":["png"],"description":""}]"#
      try fixture.receive(
        .fileChooser,
        WireEncoder().u64(.promptID, 3).u64(.fileChooserMode, OWLFileChooserMode.openMultiple.rawValue)
          .string(.acceptTypes, accept).string(.defaultText, "/tmp/dir/name.txt"))
      guard case .fileChooser(let chooser) = try lastPrompt(fixture) else {
        Issue.record("expected file chooser")
        return
      }
      #expect(
        chooser.mode == .openMultiple && chooser.allowedExtensions == ["png"]
          && chooser.allowedMIMETypes == ["image/*"] && chooser.suggestedName == "name.txt")
      chooser.choose([URL(fileURLWithPath: "/tmp/never-read")])
      #expect(fixture.tab.state.pendingPrompts.isEmpty)

      let orphan = try ChromiumTabFixture(withDelegate: false)
      for (offset, kind) in [OWLMessageKind.jsDialog, .permissionRequest, .fileChooser].enumerated() {
        orphan.sent.removeAll()
        try orphan.receive(kind, WireEncoder().u64(.promptID, UInt64(offset)))
        #expect(!orphan.sent.isEmpty && orphan.tab.state.pendingPrompts.isEmpty, "\(kind)")
      }
      guard case .featureUnsupported = orphan.tab.state.lastError else {
        Issue.record("expected refused prompt to report featureUnsupported")
        return
      }
    }

    @Test func downloadsMirrorLifecycleAndPopupsInheritPolicies() throws {
      let fixture = try ChromiumTabFixture()
      try fixture.receive(
        .downloadRequest,
        WireEncoder().u64(.promptID, 1).u64(.downloadID, 42).string(.URL, "https://a.test/f")
          .string(.suggestedName, "f").i64(.totalBytes, 100))
      guard case .download(let prompt) = try lastPrompt(fixture) else {
        Issue.record("expected download")
        return
      }
      prompt.save(to: URL(fileURLWithPath: "/tmp/never-written"))
      let download = try #require(fixture.recorder.downloads.first)
      try fixture.receive(
        .downloadUpdated,
        WireEncoder().u64(.downloadID, 42).i64(.receivedBytes, 50)
          .u64(.downloadState, OWLDownloadState.inProgress.rawValue))
      #expect(download.receivedBytes == 50 && download.state == .inProgress)
      try download.cancel()
      #expect(fixture.last(.downloadControl) != nil)
      try fixture.receive(
        .downloadUpdated,
        WireEncoder().u64(.downloadID, 42).i64(.receivedBytes, 50)
          .u64(.downloadState, OWLDownloadState.complete.rawValue))
      #expect(download.state == .complete)
      #expect(throws: BrowserError.self) { try download.cancel() }

      fixture.tab.popupPolicy = .allow
      fixture.tab.urlPolicy = DenyEverything()
      try fixture.receive(
        .popupCreated, target: 1 << 48,
        WireEncoder().u64(.openerID, fixture.webView.id).string(.URL, "https://child.test/")
          .u64(.disposition, OWLDisposition.backgroundTab.rawValue))
      let popup = try #require(fixture.recorder.popups.last)
      #expect(popup.disposition == .backgroundTab && popup.tab.popupPolicy == .allow)
      #expect(popup.tab.urlPolicy != nil)

      try fixture.receive(
        .popupBlocked, WireEncoder().string(.URL, "https://ads.test/").string(.reason, "blocked"))
      #expect(fixture.recorder.blocked.first?.reason == "blocked")
      #expect(fixture.tab.state.lastBlockedPopup?.reason == "blocked")

      let noDelegate = try ChromiumTabFixture(withDelegate: false)
      try noDelegate.receive(
        .popupCreated, target: 1 << 48,
        WireEncoder().u64(.openerID, noDelegate.webView.id).string(.URL, "https://child.test/"))
      #expect(noDelegate.sent.last?.kind == .viewClose)
      guard case .popupBlocked = noDelegate.tab.state.lastError else {
        Issue.record("expected popupBlocked")
        return
      }
    }
  }
#endif
