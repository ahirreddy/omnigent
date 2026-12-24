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

  private func mkURL(_ raw: String) throws -> URL { try #require(URL(string: raw)) }
  extension BrowserError {
    var tag: String { Mirror(reflecting: self).children.first?.label ?? "\(self)" }
  }
  @MainActor
  private final class RecordingTabDelegate: BrowserTabDelegate {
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
  nonisolated private struct DenyEverything: BrowserURLPolicy {
    var rules: BrowserURLRules { BrowserURLRules() }
    func evaluate(_ url: URL) -> BrowserURLDecision { .deny("refused") }
  }
  @MainActor
  private final class ChromiumTabFixture {
    let session: Session
    let engine: Eng
    let tab: Tab
    let rec = RecordingTabDelegate()
    let root: URL
    var sent: [(kind: OWLMessageKind, fields: WireDecoder)] = []
    var webView: WebView { tab.webView }
    init(withDelegate: Bool = true) throws {
      SystemSideEffects.install()
      root = FileManager.default.temporaryDirectory.appending(path: "owl-chr-\(UUID())")
      let cfg = SessionConfiguration(hostAppURL: root.appending(path: "a.app"), rootCacheURL: root)
      session = Session(configuration: cfg)
      engine = Eng.attach(to: session)
      session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
      session.state = .ready(
        HostInfo(
          pid: 1, cefVersion: "cef-test", chromiumVersion: "test", protocolVersion: "1.3",
          renderMode: .ioSurface, spawnDuration: .zero, helloDuration: .zero, readyDuration: .zero,
          hostInitMilliseconds: 0))
      let prof = BrowserProfile(identifier: "tests", persistence: .ephemeral)
      tab = try #require(engine.makeTab(profile: prof, initialURL: nil) as? Tab)
      tab.webView.status = .live
      if withDelegate { tab.delegate = rec }
      session.outgoingTap = { [weak self] kind, _, fields in self?.sent.append((kind, fields)) }
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    func recv(
      _ kind: OWLMessageKind, id: UInt64? = nil, target: UInt64? = nil,
      _ fill: (Wire) -> Wire = { $0 }
    ) throws {
      let wire = fill(id.map { Wire().u64(.promptID, $0) } ?? Wire())
      session.handle(
        IncomingMessage(
          kindValue: kind.rawValue, request: 0, target: target ?? webView.id,
          protocolMajor: UInt16(OWL_PROTOCOL_MAJOR), fields: try WireDecoder(wire.bytes), port: nil)
      )
    }
    func prompt<Prompt>(_ type: Prompt.Type = Prompt.self) throws -> Prompt {
      let last = try #require(rec.requested.last)
      return try #require(Mirror(reflecting: last).children.first?.value as? Prompt)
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
      #expect(alloc == KERN_SUCCESS && ins == KERN_SUCCESS)
      try chan.adoptPeer(MachSendRight(name: port))
      session.channel = chan
    }
    func answer(_ enc: Wire) async throws {
      #expect(await eventually { !self.session.replies.isEmpty })
      let reqID = try #require(session.replies.keys.min())
      session.handle(
        IncomingMessage(
          kindValue: .max, request: reqID, target: 0, protocolMajor: 1,
          fields: try WireDecoder(enc.bytes), port: nil))
    }
    func roundTrip<Value: Sendable>(
      _ enc: Wire, _ call: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
      let task = Task { try await call() }
      try await answer(enc)
      return try await task.value
    }
    func eventually(_ cond: () -> Bool) async -> Bool {
      for _ in 0..<500 where !cond() { try? await Task.sleep(for: .milliseconds(5)) }
      return cond()
    }
  }

  @MainActor
  @Suite("Chromium engine and tab", .serialized)
  struct ChromiumBrowserTests {
    private let profile = BrowserProfile(identifier: "tests", persistence: .ephemeral)
    private let mgr = FileManager.default
    private func cfg(_ host: URL) -> Cfg {
      Cfg(session: SessionConfiguration(hostAppURL: host, rootCacheURL: mgr.temporaryDirectory))
    }
    private func unavailTag(_ state: BrowserEngineAvailability) -> String? {
      if case .unavailable(let err) = state { err.tag } else { nil }
    }

    @Test func providerMappingAvailabilityAndHostStart() throws {
      let absent = URL(fileURLWithPath: "/nonexistent/Omnigent Web Host.app")
      let prov = DefaultBrowserEngineProvider.withChromium(configuration: cfg(absent))
      #expect(prov.offeredEngines == [.chromium, .system])
      #expect(prov.availability(of: .system) == .available)
      #expect(unavailTag(prov.availability(of: .chromium)) == "engineNotBundled")
      #expect(throws: BrowserError.self) { try prov.engine(for: .chromium) }
      let std = Cfg.standard().session
      #expect(std.hostAppURL.path.hasSuffix("Contents/Helpers/Omnigent Web Host.app"))
      #expect(std.renderMode == .remoteLayer && std.remoteDebuggingPort == 0)
      let exited = WebLayerError.hostExited(status: 9, reason: "killed")
      let launch = WebLayerError.launchFailed("a")
      let (lDesc, eDesc) = (launch.localizedDescription, exited.localizedDescription)
      let url = URL(string: "https://example.test/")
      let featErr = BrowserError.featureUnsupported(feature: "f (d)", engine: .chromium)
      let errs: [(WebLayerError, BrowserError)] = [
        (launch, .engineFailedToStart(.chromium, reason: lDesc)),
        (exited, .engineStopped(.chromium, reason: eDesc)),
        (.notReady, .tabNotReady), (.viewClosed, .tabClosed),
        (.scriptFailed("boom"), .scriptFailed(message: "boom")),
        (.navigationBlocked(url: url, reason: "r"), .navigationBlocked(url: url, reason: "r")),
        (.rendererTerminated("r"), .contentProcessTerminated(reason: "r")),
        (.devToolsFailed(method: "m", message: "e"), .devToolsFailed(method: "m", message: "e")),
        (.featureBlocked(feature: "f", detail: "d"), featErr),
      ]
      for (src, exp) in errs { #expect(Tab.convert(src) == exp) }
      #expect(Tab.convert(.navigationCancelled(url: nil)).isCancellation)
      let val: WebScriptValue = .object(["a": .array([.number(1), .null, .bool(true), .undefined])])
      let expArr: [BrowserScriptValue] = [.number(1), .null, .bool(true), .undefined]
      let rules = BrowserURLRules(allow: ["example.test"], deny: ["bad.test"], allowLoopback: true)
      let web = Tab.webRules(rules)
      #expect(Tab.convert(val) == .object(["a": .array(expArr)]) && Tab.webPolicy(.block) == .block)
      #expect(web.allow == rules.allow && web.deny == rules.deny && web.allowLoopback)
      let root = mgr.temporaryDirectory.appending(path: "owl-chr-\(UUID())")
      let name = SessionConfiguration.hostAppName
      let app = root.appending(path: "\(name).app")
      let macDir = app.appending(path: "Contents/MacOS")
      let exe = macDir.appending(path: name)
      try mgr.createDirectory(at: macDir, withIntermediateDirectories: true)
      defer { try? mgr.removeItem(at: root) }
      try "#!/bin/sh\nexit 1\n".write(to: exe, atomically: true, encoding: .utf8)
      try mgr.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
      #expect(Eng.availability(configuration: cfg(app)) == .available)
      let eng = try #require(try ChromiumEngineFactory(configuration: cfg(app)).start() as? Eng)
      defer { eng.session.shutdown() }
      #expect(eng.kind == .chromium && eng.session.configuration.hostAppURL == app)
      #expect(try ChromiumTabFixture().engine.hostVersion == "cef-test")
      setenv("APP_SANDBOX_CONTAINER_ID", "test", 1)
      defer { unsetenv("APP_SANDBOX_CONTAINER_ID") }
      var sbCfg = cfg(app)
      #expect(unavailTag(Eng.availability(configuration: sbCfg)) == "engineFailedToStart")
      sbCfg.session.disableSandbox = true
      #expect(Eng.availability(configuration: sbCfg) == .available)
      try mgr.setAttributes([.posixPermissions: 0o644], ofItemAtPath: exe.path)
      #expect(unavailTag(Eng.availability(configuration: cfg(app))) == "engineNotBundled")
    }

    @Test func dataRemovalProfileDeletionAndExtensions() async throws {
      let fix = try ChromiumTabFixture()
      let (extDir, folder) = (fix.root.appending(path: "ext"), fix.root.appending(path: "ext/g"))
      try mgr.createDirectory(at: folder, withIntermediateDirectories: true)
      let man = Data(#"{"manifest_version":3,"name":"Generic","version":"1"}"#.utf8)
      try man.write(to: folder.appending(path: "manifest.json"))
      let store = BrowserExtensionStore(directory: extDir)
      try store.install(try store.inspect(folder: folder, source: .unpacked))
      store.agentsMayUseExtensions = true
      try store.flush()
      let extCfg = Cfg(session: fix.session.configuration).withExtensions(from: extDir)
      Eng.applyExtensionSettings(extCfg, to: fix.session)
      #expect(fix.engine.loadedExtensionFolders == [folder.resolvingSymlinksInPath()])
      #expect(fix.session.agentsMayUseExtensions)
      fix.engine.setAgentsMayUseExtensions(false)
      #expect(!fix.session.agentsMayUseExtensions)
      let extID = String(repeating: "a", count: 32)
      await #expect(throws: BrowserError.self) {
        try await fix.engine.runExtensionCommand("probe", extensionID: extID, in: fix.tab)
      }
      try fix.connect()
      defer { fix.session.tearDownConnection() }
      let raw = [
        "https://a.test/p", "https://a.test/q", "http://b.test:8080/", "file:///etc/passwd",
      ]
      let origins = try raw.map(mkURL)
      let (eng, prof) = (fix.engine, profile)
      let remTask = Task {
        try await eng.removeData(
          [.cookies, .cache, .siteData], for: prof, since: nil, origins: origins)
      }
      for _ in 0..<4 { try await fix.answer(Wire().bool(.success, true).string(.JSON, "{}")) }
      try await remTask.value
      #expect(fix.session.replies.isEmpty)
      let err = BrowserError.devToolsFailed(method: "Network.clearBrowserCookies", message: "nope")
      await #expect(throws: err) {
        try await fix.roundTrip(Wire().string(.JSON, #"{"message":"nope"}"#)) {
          try await eng.removeData(.cookies, for: prof, since: nil, origins: [])
        }
      }
      try await eng.deleteProfileData(prof)
      #expect(fix.webView.status == .closed)
      let sibling = fix.root.appending(path: "keep-me")
      try mgr.createDirectory(at: sibling, withIntermediateDirectories: true)
      for name in ["persistent", "../keep-me"] {
        try await eng.deleteProfileData(BrowserProfile(identifier: name, persistence: .persistent))
      }
      #expect(mgr.fileExists(atPath: sibling.path))
      try Data("not json".utf8).write(to: fix.session.pendingDeletionsURL)
      await #expect(throws: BrowserError.self) {
        try await eng.deleteProfileData(BrowserProfile(identifier: "x", persistence: .persistent))
      }
    }

    @Test func navigationHistoryRequestsAgentInputAndClose() async throws {
      let fix = try ChromiumTabFixture()
      let (tab, view) = (fix.tab, fix.webView)
      let url = try mkURL("https://example.test/")
      tab.goBack()
      tab.goForward()
      tab.reload()
      tab.stopLoading()
      tab.stopFinding()
      tab.setAudioMuted(true)
      tab.load(url)
      let kinds = Set(fix.sent.map(\.kind))
      for kind: OWLMessageKind in [.goBack, .goForward, .reload, .stop, .navigate, .stopFind] {
        #expect(kinds.contains(kind), "\(kind)")
      }
      let didRestore = tab.restoreEngineState(Data([1]))
      #expect(tab.engineRestoreData == nil && !didRestore)
      #expect(tab.agentInput.isRendererDirect && !tab.agentInput.needsHostWindow)
      tab.setZoomFactor(1.44)
      #expect(abs(view.zoomLevel - 2) < 1e-9 && abs(tab.state.zoomFactor - 1.44) < 1e-9)
      tab.urlPolicy = DenyEverything()
      fix.sent.removeAll()
      tab.load(url)
      #expect(fix.sent.isEmpty)
      #expect(tab.state.lastError == .navigationBlocked(url: url, reason: "refused"))
      (tab.urlPolicy, tab.popupPolicy) = (nil, .block)
      #expect(view.navigationRules == nil && view.popupPolicy == .block)
      #expect(throws: BrowserError.invalidURL("view-source")) { try tab.viewSourceURL() }
      let (first, second) = (try mkURL("https://a.test/"), try mkURL("https://b.test/"))
      view.url = first
      #expect(try tab.viewSourceURL().absoluteString == "view-source:\(first.absoluteString)")
      let ents = [
        WebNavigationEntry(url: first, title: "A"), WebNavigationEntry(url: second, title: "B"),
      ]
      view.navigationHistory = WebNavigationHistory(entries: ents, currentIndex: 1)
      #expect(tab.navigationHistory.entries.map(\.url) == [first, second])
      let input = try #require(tab.agentInput as? ChromiumAgentInput)
      for key: BrowserAgentKey in [.enter, .arrowDown, .character("a")] {
        fix.sent.removeAll()
        try input.press(key, modifiers: [.shift, .command])
        #expect(!fix.sent.isEmpty, "\(key)")
      }
      try input.scroll(at: .zero, deltaX: 3, deltaY: -4)
      let wheel = try #require(fix.last(.inputMouse))
      #expect(wheel.double(.deltaX) == -3 && wheel.double(.deltaY) == 4)
      input.prepareForAgent(viewport: CGSize(width: 800, height: 600))
      #expect(view.rendersOffscreen && view.size == CGSize(width: 800, height: 600))
      fix.sent.removeAll()
      fix.session.hostMinor = 0
      try input.insertText("a\nb")
      try tab.showDevTools()
      #expect(fix.sent.contains { $0.kind == .inputKey } && fix.last(.showDevTools) != nil)
      fix.session.outgoingTap = nil
      await #expect(throws: BrowserError.tabNotReady) { _ = try await tab.evaluateJavaScript("1") }
      await #expect(throws: BrowserError.tabNotReady) { _ = try await tab.takeSnapshotPNG() }
      #expect(throws: BrowserError.tabNotReady) { try tab.showDevTools() }
      try fix.connect()
      defer { fix.session.tearDownConnection() }
      let okWire = Wire().bool(.success, true).string(.JSON, #"{"result":{"value":2}}"#)
      let gotVal = try await fix.roundTrip(okWire) { try await tab.evaluateJavaScript("1") }
      #expect(gotVal == .number(2))
      let evalErr = BrowserError.devToolsFailed(method: "Runtime.evaluate", message: "nope")
      let badWire = Wire().string(.JSON, #"{"message":"nope"}"#)
      await #expect(throws: evalErr) {
        _ = try await fix.roundTrip(badWire) { try await tab.evaluateJavaScript("1") }
      }
      let pngWire = Wire().bool(.success, true).bytes(.PNG, [1])
      let png = try await fix.roundTrip(pngWire) { try await tab.takeSnapshotPNG() }
      #expect(png == Data([1]))
      try fix.recv(.audioStateChanged) { $0.bool(.audible, true).bool(.muted, true) }
      tab.syncState()
      #expect(tab.state.isAudible && tab.state.isMuted)
      let lost = Task { try await tab.find("x", forward: false, caseSensitive: true) }
      #expect(await fix.eventually { view.pendingFind != nil })
      tab.close()
      tab.close()
      let lostRes = try await lost.value
      #expect(!lostRes.matchFound && tab.state.isClosed && view.status == .closed)
      let closedOps: [() throws -> Void] = [
        { try input.click(at: .zero, clickCount: 1) }, { try input.insertText("x") },
        { try input.press(.enter, modifiers: []) },
      ]
      for run in closedOps { #expect(throws: BrowserError.tabClosed) { try run() } }
    }

    @Test func promptsAuthCertChooserDownloadsAndPopups() throws {
      let fix = try ChromiumTabFixture()
      let (tab, rec) = (fix.tab, fix.rec)
      try fix.recv(.jsDialog, id: 1) { $0.u64(.dialogKind, OWLDialogKind.prompt.rawValue) }
      let dialog: BrowserDialogPrompt = try fix.prompt()
      #expect(dialog.kind == .prompt && tab.state.pendingPrompts.count == 1)
      dialog.accept(text: "ok")
      #expect(tab.state.pendingPrompts.isEmpty && fix.last(.dialogReply)?.string(.text) == "ok")
      let bits = OWLPermission.camera.rawValue | OWLPermission.microphone.rawValue
      try fix.recv(.permissionRequest, id: 3) {
        $0.string(.origin, "https://meet.test/").u64(.permissions, bits)
      }
      let perm: BrowserPermissionPrompt = try fix.prompt()
      perm.allow()
      #expect(perm.permissions.rawValue == bits)
      try fix.recv(.jsDialog, id: 9) { $0.u64(.dialogKind, 0) }
      let withdrawn: BrowserDialogPrompt = try fix.prompt()
      try fix.recv(.promptCancelled, id: 9) { $0.string(.reason, "nav") }
      #expect(withdrawn.isFinished && withdrawn.cancellationReason == "nav")
      #expect(rec.cancelled.count == 1)
      try fix.recv(.authRequest, id: 1) {
        $0.string(.origin, "https://a.test").string(.host, "a.test").bool(.isProxy, true)
      }
      let auth: BrowserAuthPrompt = try fix.prompt()
      auth.respond(BrowserCredential(username: "u", password: "p"))
      #expect(auth.space.isProxy && auth.space.isSecure)
      #expect(fix.last(.authReply)?.string(.username) == "u")
      try fix.recv(.certificateError, id: 2) {
        $0.string(.URL, "https://bad.test/").i64(.errorCode, -201).bool(.overridable, true)
      }
      try fix.prompt(BrowserCertificatePrompt.self).proceed()
      let acc = #"[{"filter":"image/*","extensions":["png"],"description":""}]"#
      try fix.recv(.fileChooser, id: 3) {
        $0.u64(.fileChooserMode, OWLFileChooserMode.openMultiple.rawValue).string(.acceptTypes, acc)
          .string(.defaultText, "/tmp/dir/name.txt")
      }
      let chooser: BrowserFileChooserPrompt = try fix.prompt()
      #expect(chooser.mode == .openMultiple && chooser.allowedExtensions == ["png"])
      #expect(chooser.allowedMIMETypes == ["image/*"] && chooser.suggestedName == "name.txt")
      let tmp = URL(fileURLWithPath: "/tmp/never")
      chooser.choose([tmp])
      try fix.recv(.downloadRequest, id: 1) {
        $0.u64(.downloadID, 42).string(.URL, "https://a.test/f").string(.suggestedName, "f")
          .i64(.totalBytes, 100)
      }
      try fix.prompt(BrowserDownloadPrompt.self).save(to: tmp)
      let dlItem = try #require(rec.downloads.first)
      func dlMsg(_ state: OWLDownloadState) -> Wire {
        Wire().u64(.downloadID, 42).i64(.receivedBytes, 50).u64(.downloadState, state.rawValue)
      }
      try fix.recv(.downloadUpdated) { _ in dlMsg(.inProgress) }
      #expect(dlItem.receivedBytes == 50 && dlItem.state == .inProgress)
      try dlItem.cancel()
      #expect(fix.last(.downloadControl) != nil)
      try fix.recv(.downloadUpdated) { _ in dlMsg(.complete) }
      #expect(dlItem.state == .complete && tab.state.pendingPrompts.isEmpty)
      #expect(throws: BrowserError.self) { try dlItem.cancel() }
      (tab.popupPolicy, tab.urlPolicy) = (.allow, DenyEverything())
      try fix.recv(.popupCreated, target: 1 << 48) {
        $0.u64(.openerID, fix.webView.id).string(.URL, "https://child.test/")
          .u64(.disposition, OWLDisposition.backgroundTab.rawValue)
      }
      let popup = try #require(rec.popups.last)
      #expect(popup.disposition == .backgroundTab && popup.tab.popupPolicy == .allow)
      #expect(popup.tab.urlPolicy != nil)
      try fix.recv(.popupBlocked) { $0.string(.URL, "https://ads.test/").string(.reason, "blk") }
      #expect(rec.blocked.first?.reason == "blk" && tab.state.lastBlockedPopup?.reason == "blk")
      let orphan = try ChromiumTabFixture(withDelegate: false)
      for (idx, kind) in [OWLMessageKind.jsDialog, .permissionRequest, .fileChooser].enumerated() {
        orphan.sent.removeAll()
        try orphan.recv(kind, id: UInt64(idx))
        #expect(!orphan.sent.isEmpty && orphan.tab.state.pendingPrompts.isEmpty, "\(kind)")
      }
      #expect(orphan.tab.state.lastError?.tag == "featureUnsupported")
      try orphan.recv(.popupCreated, target: 1 << 48) {
        $0.u64(.openerID, orphan.webView.id).string(.URL, "https://child.test/")
      }
      #expect(orphan.sent.last?.kind == .viewClose)
      #expect(orphan.tab.state.lastError?.tag == "popupBlocked")
    }
  }
#endif
