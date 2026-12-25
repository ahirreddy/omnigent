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

  private typealias Wire = WireEncoder
  private typealias Tab = ChromiumBrowserTab
  private typealias Eng = ChromiumBrowserEngine
  private typealias Cfg = ChromiumConfiguration
  private typealias BErr = BrowserError

  private nonisolated func chk(_ flags: Bool..., at loc: SourceLocation = #_sourceLocation) {
    for flag in flags { #expect(flag, sourceLocation: loc) }
  }
  private func mkURL(_ raw: String) throws -> URL { try #require(URL(string: raw)) }
  private func wire(_ id: UInt64) -> Wire { Wire().u64(.promptID, id) }
  extension BrowserError {
    var tag: String { Mirror(reflecting: self).children.first?.label ?? "\(self)" }
  }
  @MainActor private final class RecordingTabDelegate: BrowserTabDelegate {
    var (requested, cancelled) = ([] as [BrowserPrompt], [] as [BrowserPrompt])
    var (popups, blocked) = ([] as [BrowserPopup], [] as [BrowserBlockedPopup])
    var downloads: [BrowserDownload] = []
    func tab(_ tab: any BrowserTab, didRequest prompt: BrowserPrompt) { requested.append(prompt) }
    func tab(_ tab: any BrowserTab, didCancel prompt: BrowserPrompt) { cancelled.append(prompt) }
    func tab(_ tab: any BrowserTab, didOpen popup: BrowserPopup) { popups.append(popup) }
    func tab(_ tab: any BrowserTab, didBlock popup: BrowserBlockedPopup) { blocked.append(popup) }
    func tab(_ tab: any BrowserTab, didStart dlItem: BrowserDownload) { downloads.append(dlItem) }
  }
  nonisolated private struct DenyEverything: BrowserURLPolicy {
    var rules: BrowserURLRules { BrowserURLRules() }
    func evaluate(_ url: URL) -> BrowserURLDecision { .deny("refused") }
  }
  @MainActor private final class ChromiumTabFixture {
    let (session, engine): (Session, Eng)
    let tab: Tab
    let rec = RecordingTabDelegate()
    let root = FileManager.default.temporaryDirectory.appending(path: "owl-chr-\(UUID())")
    var sent: [(kind: OWLMessageKind, fields: WireDecoder)] = []
    var webView: WebView { tab.webView }
    init(withDelegate: Bool = true) throws {
      SystemSideEffects.install()
      let cfg = SessionConfiguration(hostAppURL: root.appending(path: "a.app"), rootCacheURL: root)
      let sess = Session(configuration: cfg)
      let eng = Eng.attach(to: sess)
      sess.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
      sess.state = .ready(
        HostInfo(
          pid: 1, cefVersion: "cef-test", chromiumVersion: "test", protocolVersion: "1.3",
          renderMode: .ioSurface, spawnDuration: .zero, helloDuration: .zero, readyDuration: .zero,
          hostInitMilliseconds: 0))
      (session, engine, tab) = (
        sess, eng, try #require(eng.makeTab(profile: .ephemeral("tests"), initialURL: nil) as? Tab)
      )
      tab.webView.status = .live
      if withDelegate { tab.delegate = rec }
      session.outgoingTap = { [weak self] kind, _, fields in self?.sent.append((kind, fields)) }
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    func feed(_ kind: UInt16, req reqID: UInt64 = 0, target: UInt64 = 0, _ enc: Wire) throws {
      session.handle(
        IncomingMessage(
          kindValue: kind, request: reqID, target: target,
          protocolMajor: UInt16(OWL_PROTOCOL_MAJOR), fields: try WireDecoder(enc.bytes), port: nil))
    }
    func recv(_ kind: OWLMessageKind, _ enc: Wire = Wire(), target: UInt64? = nil) throws {
      try feed(kind.rawValue, target: target ?? webView.id, enc)
    }
    func recvPrompt<Val>(_ kind: OWLMessageKind, _ enc: Wire, _ type: Val.Type = Val.self) throws
      -> Val
    {
      try recv(kind, enc)
      let last = try #require(rec.requested.last)
      return try #require(Mirror(reflecting: last).children.first?.value as? Val)
    }
    func last(_ kind: OWLMessageKind) -> WireDecoder? { sent.last { $0.kind == kind }?.fields }
    func connect() throws {
      session.outgoingTap = nil
      let svc = "ai.omnigent.owl.test.\(getpid()).\(UUID().uuidString.prefix(8))"
      let chan = try HostChannel.listen(serviceName: svc)
      var port = mach_port_t(MACH_PORT_NULL)
      let alloc = mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &port)
      let send = mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)
      let ins = mach_port_insert_right(mach_task_self_, port, port, send)
      chk(alloc == KERN_SUCCESS, ins == KERN_SUCCESS)
      try chan.adoptPeer(MachSendRight(name: port))
      session.channel = chan
    }
    func answer(_ enc: Wire) async throws {
      #expect(await eventually { !self.session.replies.isEmpty })
      try feed(.max, req: try #require(session.replies.keys.min()), enc)
    }
    func trip<Value: Sendable>(_ enc: Wire, _ call: @escaping @MainActor () async throws -> Value)
      async throws -> Value
    {
      let task = Task { try await call() }
      try await answer(enc)
      return try await task.value
    }
    func eventually(_ cond: () -> Bool) async -> Bool {
      for _ in 0..<500 where !cond() { try? await Task.sleep(for: .milliseconds(5)) }
      return cond()
    }
  }

  @MainActor @Suite("Chromium engine and tab", .serialized) struct ChromiumBrowserTests {
    private let profile = BrowserProfile.ephemeral("tests")
    private let mgr = FileManager.default
    private func cfg(_ host: URL) -> Cfg {
      Cfg(session: SessionConfiguration(hostAppURL: host, rootCacheURL: mgr.temporaryDirectory))
    }
    private func unavailTag(_ state: BrowserEngineAvailability) -> String? {
      if case .unavailable(let err) = state { err.tag } else { nil }
    }

    @Test func providerMappingAvailabilityAndHostStart() throws {
      let absent = URL(filePath: "/nonexistent/Omnigent Web Host.app")
      let prov = DefaultBrowserEngineProvider.withChromium(configuration: cfg(absent))
      let std = Cfg.standard().session
      let launch = WebLayerError.launchFailed("a")
      let exited = WebLayerError.hostExited(status: 9, reason: "killed")
      let url = URL(string: "https://example.test/")
      let val: WebScriptValue = .object(["a": .array([.number(1), .null, .bool(true), .undefined])])
      let expArr: [BrowserScriptValue] = [.number(1), .null, .bool(true), .undefined]
      let rules = BrowserURLRules(allow: ["example.test"], deny: ["bad.test"], allowLoopback: true)
      let (web, name) = (Tab.webRules(rules), SessionConfiguration.hostAppName)
      let root = mgr.temporaryDirectory.appending(path: "owl-chr-\(UUID())")
      let app = root.appending(path: "\(name).app")
      let exe = app.appending(path: "Contents/MacOS/\(name)")
      try mgr.createDirectory(
        at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
      defer { try? mgr.removeItem(at: root) }
      try "#!/bin/sh\nexit 1\n".write(to: exe, atomically: true, encoding: .utf8)
      try mgr.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
      let eng = try #require(try ChromiumEngineFactory(configuration: cfg(app)).start() as? Eng)
      defer { eng.session.shutdown() }
      setenv("APP_SANDBOX_CONTAINER_ID", "test", 1)
      defer { unsetenv("APP_SANDBOX_CONTAINER_ID") }
      var sbCfg = cfg(app)
      let sbFail = unavailTag(Eng.availability(configuration: sbCfg)) == "engineFailedToStart"
      sbCfg.session.disableSandbox = true
      try chk(
        prov.offeredEngines == [.chromium, .system], prov.availability(of: .system) == .available,
        unavailTag(prov.availability(of: .chromium)) == "engineNotBundled",
        std.hostAppURL.path.hasSuffix("Contents/Helpers/Omnigent Web Host.app"),
        std.renderMode == .remoteLayer, std.remoteDebuggingPort == 0,
        Tab.convert(.navigationCancelled(url: nil)).isCancellation,
        Tab.convert(val) == .object(["a": .array(expArr)]), Tab.webPolicy(.block) == .block,
        web.allow == rules.allow, web.deny == rules.deny, web.allowLoopback,
        Eng.availability(configuration: cfg(app)) == .available, eng.kind == .chromium,
        eng.session.configuration.hostAppURL == app,
        ChromiumTabFixture().engine.hostVersion == "cef-test", sbFail,
        Eng.availability(configuration: sbCfg) == .available)
      #expect(throws: BErr.self) { try prov.engine(for: .chromium) }
      for (src, exp): (WebLayerError, BErr) in [
        (launch, .engineFailedToStart(.chromium, reason: launch.localizedDescription)),
        (exited, .engineStopped(.chromium, reason: exited.localizedDescription)),
        (.notReady, .tabNotReady), (.viewClosed, .tabClosed),
        (.scriptFailed("boom"), .scriptFailed(message: "boom")),
        (.navigationBlocked(url: url, reason: "r"), .navigationBlocked(url: url, reason: "r")),
        (.rendererTerminated("r"), .contentProcessTerminated(reason: "r")),
        (.devToolsFailed(method: "m", message: "e"), .devToolsFailed(method: "m", message: "e")),
        (
          .featureBlocked(feature: "f", detail: "d"),
          .featureUnsupported(feature: "f (d)", engine: .chromium)
        ),
      ] { #expect(Tab.convert(src) == exp) }
      try mgr.setAttributes([.posixPermissions: 0o644], ofItemAtPath: exe.path)
      #expect(unavailTag(Eng.availability(configuration: cfg(app))) == "engineNotBundled")
    }

    @Test func dataRemovalProfileDeletionAndExtensions() async throws {
      let fix = try ChromiumTabFixture()
      let (extDir, folder) = (fix.root.appending(path: "ext"), fix.root.appending(path: "ext/g"))
      try mgr.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data(#"{"manifest_version":3,"name":"Generic","version":"1"}"#.utf8).write(
        to: folder.appending(path: "manifest.json"))
      let store = BrowserExtensionStore(directory: extDir)
      try store.install(try store.inspect(folder: folder, source: .unpacked))
      store.agentsMayUseExtensions = true
      try store.flush()
      Eng.applyExtensionSettings(
        Cfg(session: fix.session.configuration).withExtensions(from: extDir), to: fix.session)
      chk(
        fix.engine.loadedExtensionFolders == [folder.resolvingSymlinksInPath()],
        fix.session.agentsMayUseExtensions)
      fix.engine.setAgentsMayUseExtensions(false)
      #expect(!fix.session.agentsMayUseExtensions)
      let extID = String(repeating: "a", count: 32)
      await #expect(throws: BErr.self) {
        try await fix.engine.runExtensionCommand("probe", extensionID: extID, in: fix.tab)
      }
      try fix.connect()
      defer { fix.session.tearDownConnection() }
      let origins = try [
        "https://a.test/p", "https://a.test/q", "http://b.test:8080/", "file:///etc/passwd",
      ].map(mkURL)
      let (eng, prof, sibling) = (fix.engine, profile, fix.root.appending(path: "keep-me"))
      let remTask = Task {
        try await eng.removeData(
          [.cookies, .cache, .siteData], for: prof, since: nil, origins: origins)
      }
      for _ in 0..<4 { try await fix.answer(Wire().bool(.success, true).string(.JSON, "{}")) }
      try await remTask.value
      #expect(fix.session.replies.isEmpty)
      let err = BErr.devToolsFailed(method: "Network.clearBrowserCookies", message: "nope")
      await #expect(throws: err) {
        try await fix.trip(Wire().string(.JSON, #"{"message":"nope"}"#)) {
          try await eng.removeData(.cookies, for: prof, since: nil, origins: [])
        }
      }
      try await eng.deleteProfileData(prof)
      #expect(fix.webView.status == .closed)
      try mgr.createDirectory(at: sibling, withIntermediateDirectories: true)
      for name in ["persistent", "../keep-me"] {
        try await eng.deleteProfileData(BrowserProfile(identifier: name, persistence: .persistent))
      }
      #expect(mgr.fileExists(atPath: sibling.path))
      try Data("not json".utf8).write(to: fix.session.pendingDeletionsURL)
      await #expect(throws: BErr.self) {
        try await eng.deleteProfileData(BrowserProfile(identifier: "x", persistence: .persistent))
      }
    }

    @Test func navigationHistoryRequestsAgentInputAndClose() async throws {
      let fix = try ChromiumTabFixture()
      let (tab, view, url) = (fix.tab, fix.webView, try mkURL("https://example.test/"))
      for act in [tab.goBack, tab.goForward, tab.reload, tab.stopLoading, tab.stopFinding] { act() }
      _ = (tab.setAudioMuted(true), tab.load(url))
      let kinds = Set(fix.sent.map(\.kind))
      tab.setZoomFactor(1.44)
      chk(
        [OWLMessageKind.goBack, .goForward, .reload, .stop, .navigate, .stopFind].allSatisfy(
          kinds.contains), tab.engineRestoreData == nil, !tab.restoreEngineState(Data([1])),
        tab.agentInput.isRendererDirect, !tab.agentInput.needsHostWindow,
        abs(view.zoomLevel - 2) < 1e-9, abs(tab.state.zoomFactor - 1.44) < 1e-9)
      (tab.urlPolicy, fix.sent) = (DenyEverything(), [])
      tab.load(url)
      chk(fix.sent.isEmpty, tab.state.lastError == .navigationBlocked(url: url, reason: "refused"))
      (tab.urlPolicy, tab.popupPolicy) = (nil, .block)
      let (first, second) = (try mkURL("https://a.test/"), try mkURL("https://b.test/"))
      let input = try #require(tab.agentInput as? ChromiumAgentInput)
      #expect(throws: BErr.invalidURL("view-source")) { try tab.viewSourceURL() }
      view.url = first
      view.navigationHistory = WebNavigationHistory(
        entries: [
          WebNavigationEntry(url: first, title: "A"), WebNavigationEntry(url: second, title: "B"),
        ], currentIndex: 1)
      for key: BrowserAgentKey in [.enter, .arrowDown, .character("a")] {
        fix.sent = []
        try input.press(key, modifiers: [.shift, .command])
        #expect(!fix.sent.isEmpty)
      }
      try input.scroll(at: .zero, deltaX: 3, deltaY: -4)
      let wheel = try #require(fix.last(.inputMouse))
      input.prepareForAgent(viewport: CGSize(width: 800, height: 600))
      (fix.sent, fix.session.hostMinor) = ([], 0)
      _ = try (input.insertText("a\nb"), tab.showDevTools())
      try chk(
        view.navigationRules == nil, view.popupPolicy == .block,
        tab.viewSourceURL().absoluteString == "view-source:\(first.absoluteString)",
        tab.navigationHistory.entries.map(\.url) == [first, second], wheel.double(.deltaX) == -3,
        wheel.double(.deltaY) == 4, view.rendersOffscreen,
        view.size == CGSize(width: 800, height: 600), fix.sent.contains { $0.kind == .inputKey },
        fix.last(.showDevTools) != nil)
      fix.session.outgoingTap = nil
      await #expect(throws: BErr.tabNotReady) { _ = try await tab.evaluateJavaScript("1") }
      await #expect(throws: BErr.tabNotReady) { _ = try await tab.takeSnapshotPNG() }
      #expect(throws: BErr.tabNotReady) { try tab.showDevTools() }
      try fix.connect()
      defer { fix.session.tearDownConnection() }
      let okWire = Wire().bool(.success, true).string(.JSON, #"{"result":{"value":2}}"#)
      #expect(try await fix.trip(okWire) { try await tab.evaluateJavaScript("1") } == .number(2))
      let evalErr = BErr.devToolsFailed(method: "Runtime.evaluate", message: "nope")
      await #expect(throws: evalErr) {
        _ = try await fix.trip(Wire().string(.JSON, #"{"message":"nope"}"#)) {
          try await tab.evaluateJavaScript("1")
        }
      }
      let pngWire = Wire().bool(.success, true).bytes(.PNG, [1])
      #expect(try await fix.trip(pngWire) { try await tab.takeSnapshotPNG() } == Data([1]))
      try fix.recv(.audioStateChanged, Wire().bool(.audible, true).bool(.muted, true))
      tab.syncState()
      let lost = Task { try await tab.find("x", forward: false, caseSensitive: true) }
      chk(tab.state.isAudible, tab.state.isMuted, await fix.eventually { view.pendingFind != nil })
      _ = (tab.close(), tab.close())
      let lostRes = try await lost.value
      chk(!lostRes.matchFound, tab.state.isClosed, view.status == .closed)
      for act: () throws -> Void in [
        { try input.click(at: .zero, clickCount: 1) }, { try input.insertText("x") },
        { try input.press(.enter, modifiers: []) },
      ] { #expect(throws: BErr.tabClosed) { try act() } }
    }

    @Test func promptsAuthCertChooserDownloadsAndPopups() throws {
      let fix = try ChromiumTabFixture()
      let (tab, rec, tmp) = (fix.tab, fix.rec, URL(filePath: "/tmp/never"))
      let dialog: BrowserDialogPrompt = try fix.recvPrompt(
        .jsDialog, wire(1).u64(.dialogKind, OWLDialogKind.prompt.rawValue))
      chk(dialog.kind == .prompt, tab.state.pendingPrompts.count == 1)
      dialog.accept(text: "ok")
      let bits = OWLPermission.camera.rawValue | OWLPermission.microphone.rawValue
      let perm: BrowserPermissionPrompt = try fix.recvPrompt(
        .permissionRequest, wire(3).string(.origin, "https://meet.test/").u64(.permissions, bits))
      perm.allow()
      let wdr: BrowserDialogPrompt = try fix.recvPrompt(.jsDialog, wire(9).u64(.dialogKind, 0))
      try fix.recv(.promptCancelled, wire(9).string(.reason, "nav"))
      let auth: BrowserAuthPrompt = try fix.recvPrompt(
        .authRequest,
        wire(1).string(.origin, "https://a.test").string(.host, "a.test").bool(.isProxy, true))
      auth.respond(BrowserCredential(username: "u", password: "p"))
      let cEnc = wire(2).string(.URL, "https://bad.test/").i64(.errorCode, -201).bool(
        .overridable, true)
      try fix.recvPrompt(.certificateError, cEnc, BrowserCertificatePrompt.self).proceed()
      let acc = #"[{"filter":"image/*","extensions":["png"],"description":""}]"#
      let fcEnc = wire(3).u64(.fileChooserMode, OWLFileChooserMode.openMultiple.rawValue).string(
        .acceptTypes, acc
      ).string(.defaultText, "/tmp/dir/name.txt")
      let chooser: BrowserFileChooserPrompt = try fix.recvPrompt(.fileChooser, fcEnc)
      chooser.choose([tmp])
      let dlEnc = wire(1).u64(.downloadID, 42).string(.URL, "https://a.test/f").string(
        .suggestedName, "f"
      ).i64(.totalBytes, 100)
      try fix.recvPrompt(.downloadRequest, dlEnc, BrowserDownloadPrompt.self).save(to: tmp)
      let dlItem = try #require(rec.downloads.first)
      func dlWire(_ state: OWLDownloadState) -> Wire {
        Wire().u64(.downloadID, 42).i64(.receivedBytes, 50).u64(.downloadState, state.rawValue)
      }
      try fix.recv(.downloadUpdated, dlWire(.inProgress))
      chk(
        fix.last(.dialogReply)?.string(.text) == "ok", perm.permissions.rawValue == bits,
        wdr.isFinished, wdr.cancellationReason == "nav", rec.cancelled.count == 1,
        auth.space.isProxy, auth.space.isSecure, fix.last(.authReply)?.string(.username) == "u",
        chooser.mode == .openMultiple, chooser.allowedExtensions == ["png"],
        chooser.allowedMIMETypes == ["image/*"], chooser.suggestedName == "name.txt",
        dlItem.receivedBytes == 50, dlItem.state == .inProgress)
      _ = try (dlItem.cancel(), fix.recv(.downloadUpdated, dlWire(.complete)))
      chk(
        fix.last(.downloadControl) != nil, dlItem.state == .complete,
        tab.state.pendingPrompts.isEmpty)
      #expect(throws: BErr.self) { try dlItem.cancel() }
      (tab.popupPolicy, tab.urlPolicy) = (.allow, DenyEverything())
      let popEnc = Wire().u64(.openerID, fix.webView.id).string(.URL, "https://child.test/").u64(
        .disposition, OWLDisposition.backgroundTab.rawValue)
      try fix.recv(.popupCreated, popEnc, target: 1 << 48)
      let popup = try #require(rec.popups.last)
      let orphan = try ChromiumTabFixture(withDelegate: false)
      try fix.recv(.popupBlocked, Wire().string(.URL, "https://ads.test/").string(.reason, "blk"))
      chk(
        popup.disposition == .backgroundTab, popup.tab.popupPolicy == .allow,
        popup.tab.urlPolicy != nil, rec.blocked.first?.reason == "blk",
        tab.state.lastBlockedPopup?.reason == "blk")
      for (idx, kind) in [OWLMessageKind.jsDialog, .permissionRequest, .fileChooser].enumerated() {
        orphan.sent = []
        try orphan.recv(kind, wire(UInt64(idx)))
        chk(!orphan.sent.isEmpty, orphan.tab.state.pendingPrompts.isEmpty)
      }
      #expect(orphan.tab.state.lastError?.tag == "featureUnsupported")
      let oPop = Wire().u64(.openerID, orphan.webView.id).string(.URL, "https://child.test/")
      try orphan.recv(.popupCreated, oPop, target: 1 << 48)
      chk(orphan.sent.last?.kind == .viewClose, orphan.tab.state.lastError?.tag == "popupBlocked")
    }
  }
#endif
