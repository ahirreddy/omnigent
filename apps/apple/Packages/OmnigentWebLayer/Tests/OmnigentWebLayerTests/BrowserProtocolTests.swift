import AppKit
import CoreGraphics
import Darwin
import Foundation
import OWLProtocol
import OmnigentInput
import OmnigentViewTesting
import Synchronization
import Testing

@testable import OmnigentWebLayer

typealias Err = WebLayerError
private typealias NavHist = WebNavigationHistory
private typealias ScriptVal = WebScriptValue

nonisolated func chk(_ flags: Bool..., at loc: SourceLocation = #_sourceLocation) {
  for flag in flags { #expect(flag, sourceLocation: loc) }
}
nonisolated func req<Val>(_ val: Val?, at loc: SourceLocation = #_sourceLocation) throws -> Val {
  try #require(val, sourceLocation: loc)
}
nonisolated func bad<ErrType: Error, Out>(
  _ kind: ErrType.Type, _ act: @autoclosure () throws -> Out
) -> Bool { if case .failure(let err) = Result(catching: act) { err is ErrType } else { false } }
nonisolated func bad<ErrType: Error & Equatable, Out>(
  _ err: ErrType, _ act: @autoclosure () throws -> Out
) -> Bool {
  if case .failure(let got) = Result(catching: act) { (got as? ErrType) == err } else { false }
}
func wait(tries: Int = 1000, step: Duration = .milliseconds(5), _ check: () -> Bool) async -> Bool {
  for _ in 0..<tries where !check() { try? await Task.sleep(for: step) }
  return check()
}
func wire() -> WireEncoder { WireEncoder() }
func wire(_ id: UInt64) -> WireEncoder { WireEncoder().u64(.promptID, id) }
func rng(_ loc: Int, _ len: Int) -> NSRange { NSRange(location: loc, length: len) }
func tag(_ val: Any) -> String { Mirror(reflecting: val).children.first?.label ?? "\(val)" }
extension WireEncoder {
  func raw<Val: RawRepresentable>(_ fld: OWLField, _ val: Val) -> Self
  where Val.RawValue == UInt64 { u64(fld, val.rawValue) }
}
func testConfig(
  host: URL = URL(filePath: "/nonexistent/Omnigent Web Host.app"),
  root: URL = FileManager.default.temporaryDirectory,
  _ adjust: (inout SessionConfiguration) -> Void = { _ in }
) -> SessionConfiguration {
  var cfg = SessionConfiguration(hostAppURL: host, rootCacheURL: root)
  adjust(&cfg)
  return cfg
}
func rawIncoming(
  _ kind: UInt16 = .max, target: UInt64 = 0, req reqID: UInt64 = 0, major: UInt16 = 1,
  _ fields: WireEncoder = wire(), port: MachSendRight? = nil
) throws -> IncomingMessage {
  IncomingMessage(
    kindValue: kind, request: reqID, target: target, protocolMajor: major,
    fields: try WireDecoder(fields.bytes), port: port)
}
func incoming(
  _ kind: OWLMessageKind, target: UInt64 = 0, req reqID: UInt64 = 0,
  major: UInt16 = UInt16(OWL_PROTOCOL_MAJOR), _ fields: WireEncoder = wire(),
  port: MachSendRight? = nil
) throws -> IncomingMessage {
  try rawIncoming(kind.rawValue, target: target, req: reqID, major: major, fields, port: port)
}
func makeSendRight() throws -> (MachSendRight, mach_port_t) {
  var (name, task) = (mach_port_t(MACH_PORT_NULL), unsafe mach_task_self_)
  let allocOK = unsafe mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &name) == KERN_SUCCESS
  let disp = mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)
  chk(allocOK, mach_port_insert_right(task, name, name, disp) == KERN_SUCCESS)
  return (MachSendRight(name: name), name)
}
func destroyReceive(_ port: mach_port_t) {
  let right = mach_port_right_t(MACH_PORT_RIGHT_RECEIVE)
  #expect(mach_port_mod_refs(unsafe mach_task_self_, port, right, -1) == KERN_SUCCESS)
}
final class ProtocolFixture {
  let (session, webView): (Session, WebView)
  let recorder = RecordingUIDelegate()
  var sent: [(kind: OWLMessageKind, fields: WireDecoder)] = []
  init(_ config: SessionConfiguration = testConfig()) {
    SystemSideEffects.install()
    let sess = Session(configuration: config)
    let view = sess.profile(identifier: "tests", persistence: .ephemeral).makeWebView()
    (session, webView) = (sess, view)
    (webView.status, webView.uiDelegate, session.hostMinor) = (
      .live, recorder, UInt64(OWL_PROTOCOL_MINOR)
    )
    session.state = .ready(
      HostInfo(
        pid: 1, cefVersion: "t", chromiumVersion: "t", protocolVersion: "1.1",
        renderMode: .ioSurface, spawnDuration: .zero, helloDuration: .zero, readyDuration: .zero,
        hostInitMilliseconds: 0))
    session.outgoingTap = { [weak self] kind, _, fields in self?.sent.append((kind, fields)) }
  }
  func feed(_ kind: OWLMessageKind, _ fields: WireEncoder = wire(), target: UInt64? = nil) throws {
    session.handle(try incoming(kind, target: target ?? webView.id, fields))
  }
  func last(_ kind: OWLMessageKind) -> WireDecoder? { sent.last { $0.kind == kind }?.fields }
  func has<Val: RawRepresentable>(_ kind: OWLMessageKind, _ fld: OWLField, _ val: Val) -> Bool
  where Val.RawValue == UInt64 { last(kind)?.u64(fld) == val.rawValue }
  func feedPick<Res: WebPromptRequest>(
    _ kind: OWLMessageKind, _ fields: WireEncoder, _ type: Res.Type = Res.self
  ) throws -> Res {
    try feed(kind, fields)
    return try req(recorder.requested.last?.request as? Res)
  }
}
func makeConnected(timeout: Duration = .seconds(30)) throws -> ProtocolFixture {
  let fix = ProtocolFixture(testConfig { $0.requestTimeout = timeout })
  let chan = try HostChannel.listen(serviceName: "ai.omnigent.owl.test.\(UUID())")
  try chan.adoptPeer(try makeSendRight().0)
  fix.session.channel = chan
  return fix
}
final class RecordingUIDelegate: WebViewUIDelegate {
  var (requested, opened) = ([] as [WebPrompt], [] as [WebPopup])
  var (cancelled, external) = ([] as [(WebPrompt, String)], [] as [WebExternalURLRequest])
  func webView(_ view: WebView, didRequest item: WebPrompt) { requested.append(item) }
  func webView(_ view: WebView, didCancel item: WebPrompt, reason: String) {
    cancelled.append((item, reason))
  }
  func webView(_ view: WebView, didOpen popup: WebPopup) { opened.append(popup) }
  func webView(_ view: WebView, didBlock popup: WebBlockedPopup) {}
  func webView(_ view: WebView, wantsToOpenExternally req: WebExternalURLRequest) {
    external.append(req)
  }
}
struct FakeHost {
  let (root, session): (URL, Session)
  func hello(
    major: UInt64 = UInt64(OWL_PROTOCOL_MAJOR), token: String? = nil, pid: UInt64? = nil,
    port: MachSendRight? = nil, withPort: Bool = true
  ) throws -> IncomingMessage {
    let enc = wire().u64(.protocolMajor, major).u64(.protocolMinor, UInt64(OWL_PROTOCOL_MINOR))
      .string(.token, token ?? session.token).u64(
        .hostPID, pid ?? UInt64(session.process?.pid ?? 0))
    return try incoming(.hello, enc, port: port ?? (withPort ? try makeSendRight().0 : nil))
  }
}
func withHost(
  _ script: String = "exec /bin/sleep 20", handshake: Duration? = nil, ping: Duration? = nil,
  hang: Duration? = nil, mode: RenderMode? = nil, devTools: Bool = false,
  _ body: (FakeHost) async throws -> Void
) async throws {
  let (mgr, name) = (FileManager.default, SessionConfiguration.hostAppName)
  let root = mgr.temporaryDirectory.appending(path: "owl-tests-\(UUID())")
  let app = root.appending(path: "\(name).app")
  let dir = app.appending(path: "Contents/MacOS")
  try mgr.createDirectory(at: dir, withIntermediateDirectories: true)
  let exe = dir.appending(path: name)
  try "#!/bin/sh\n\(script)\n".write(to: exe, atomically: true, encoding: .utf8)
  try mgr.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
  let cfg = testConfig(host: app, root: root.appending(path: "cache")) { cfg in
    (cfg.shutdownGrace, cfg.agentDevTools) = (.milliseconds(100), devTools)
    if let handshake { cfg.handshakeTimeout = handshake }
    if let ping { cfg.pingInterval = ping }
    if let hang { cfg.hangTimeout = hang }
    if let mode { cfg.renderMode = mode }
  }
  let host = FakeHost(root: root, session: Session(configuration: cfg))
  defer {
    _ = (host.session.process?.kill(), host.session.tearDownConnection())
    try? mgr.removeItem(at: root)
  }
  try await body(host)
}

@Suite("OWL browser protocol, wire format, and hostile inputs") struct BrowserProtocolTests {
  private func decJSON<Val: Decodable>(_ type: Val.Type, _ raw: String?) throws -> Val {
    try JSONDecoder().decode(type, from: Data(try req(raw).utf8))
  }
  @Test func negotiationPoliciesBrowsingStateExtensionsAndDrag() async throws {
    let fix = ProtocolFixture()
    let view = fix.webView
    let minor = try WireDecoder(fix.session.helloAck().bytes).u64(.protocolMinor)
    (view.status, view.popupPolicy) = (.waitingForHost, .block)
    view.navigationRules = WebNavigationRules(allow: ["example.com"], allowLoopback: true)
    view.hostReady()
    let rules = try decJSON(WebNavigationRules.self, fix.last(.viewCreate)?.string(.rules))
    (fix.sent, fix.session.hostMinor) = ([], 0)
    view.renderer.commitText("x", replacementRange: nil)
    let noUI = !fix.session.supportsBrowserUI && fix.sent.isEmpty
    fix.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    let hist = #"{"index":1,"entries":[{"url":"https://a.example/"},{"url":"https://b.example/"}]}"#
    try fix.feed(.navigationHistory, wire().string(.JSON, hist))
    try fix.feed(.faviconURLChanged, wire().string(.JSON, #"["https://a.example/i.png"]"#))
    try fix.feed(.audioStateChanged, wire().bool(.audible, true).bool(.muted, false))
    _ = (view.setAudioMuted(true), view.reload(ignoringCache: true))
    let extDir = URL(filePath: "/tmp/Extensions/one", directoryHint: .isDirectory)
    let ext = ProtocolFixture(testConfig { $0.extensionDirectories = [extDir] })
    let extPaths = try WireDecoder(ext.session.helloAck().bytes).string(.extensionPaths)
    ext.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR_EXTENSIONS) - 1
    let noExt = try WireDecoder(ext.session.helloAck().bytes).string(.extensionPaths)
    let extURL = wire().string(.URL, "com-okta-authenticator:/c")
    try ext.feed(.externalProtocol, extURL.string(.origin, "https://example.com"))
    let (cap, dView) = (AgentDragCapture(), ext.webView)
    dView.agentDragCapture = cap
    let drag = #"{"data":{"items":[{"mimeType":"text/plain","data":"s"}],"dragOperationsMask":1}}"#
    try ext.feed(.agentDragIntercepted, wire().string(.JSON, drag))
    let items = try req(try cap.data()).fields["items"] as? [[String: String]]
    cap.event = #"{"data":{"items":[],"dragOperationsMask":1,"files":["s"]}}"#
    ext.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR_AGENT_DRAG) - 1
    chk(
      OWL_PROTOCOL_MAJOR == 1, OWL_PROTOCOL_MINOR == 7, minor == 7,
      fix.has(.viewCreate, .popupPolicy, OWLPopupPolicy.block), rules.allowLoopback,
      rules.allow == ["example.com"], rules.blockPrivateAddresses, noUI,
      view.navigationHistory?.currentIndex == 1, view.isAudible, view.faviconURLs.count == 1,
      fix.last(.setAudioMuted)?.bool(.muted) == true, fix.last(.reload)?.bool(.ignoreCache) == true,
      extPaths == #"["/tmp/Extensions/one"]"#, noExt == nil,
      ext.recorder.external.first?.url.scheme == "com-okta-authenticator",
      items?.first?["data"] == "s", bad(Err.self, try cap.data()))
    await #expect(throws: Err.self) {
      _ = try await dView.agentDrag(from: .zero, to: .zero) { .zero }
    }
  }
  @Test func promptsDownloadsAuthMenusPopupsAndNoDelegate() throws {
    let (fix, https) = (ProtocolFixture(), try req(URL(string: "https://a.example/x")))
    let dlgEnc = wire(7).raw(.dialogKind, OWLDialogKind.prompt).string(.message, "N?")
    let dlg: WebDialogRequest = try fix.feedPick(.jsDialog, dlgEnc)
    dlg.accept(text: "ans")
    let dRep = try req(fix.last(.dialogReply))
    dlg.cancel()
    let dlgDone = fix.webView.lastError == .promptFinished("prompt 7")
    let bits = OWLPermission.camera.rawValue | OWLPermission.microphone.rawValue
    let perm: WebPermissionRequest = try fix.feedPick(
      .permissionRequest, wire(3).u64(.permissions, bits))
    perm.allow()
    let types = #"[{"filter":"image/*","extensions":["png"],"description":""}]"#
    let fcEnc = wire(4).raw(.fileChooserMode, OWLFileChooserMode.openMultiple).string(
      .acceptTypes, types)
    let fc1: WebFileChooserRequest = try fix.feedPick(.fileChooser, fcEnc)
    fc1.choose([URL(filePath: "/tmp/a b.png")])
    let fcPaths = fix.last(.fileChooserReply)?.string(.paths)
    try fix.feedPick(.fileChooser, wire(5), WebFileChooserRequest.self).choose([https])
    let fcBad = fix.last(.fileChooserReply)?.bool(.accepted) == false
    try fix.feed(.fileChooser, wire(6).string(.acceptTypes, "bad"))
    let fcErr = fix.webView.lastError != nil
    let dl1: WebDownloadRequest = try fix.feedPick(.downloadRequest, wire(9).u64(.downloadID, 42))
    let dl2: WebDownloadRequest = try fix.feedPick(.downloadRequest, wire(10).u64(.downloadID, 42))
    let file = try req(dl2.save(to: URL(filePath: "/tmp/f.zip")))
    for (rec, tot, exp) in [(Int64(-50), Int64(100), 0.0), (50, 100, 0.5), (.max, 1, 1)] {
      try fix.feed(
        .downloadUpdated, wire().u64(.downloadID, 42).i64(.receivedBytes, rec).i64(.totalBytes, tot)
      )
      #expect(file.fractionCompleted == exp)
    }
    try file.cancel()
    let dlCancelOK = fix.has(.downloadControl, .downloadCommand, OWLDownloadCommand.cancel)
    try fix.feed(
      .downloadUpdated, wire().u64(.downloadID, 42).raw(.downloadState, OWLDownloadState.complete))
    let authEnc = wire(11).string(.host, "intranet").u64(.port, 443)
    try fix.feedPick(.authRequest, authEnc, WebAuthRequest.self).respond(
      username: "u", password: "p")
    let certEnc = wire(12).double(.certValidStart, .nan).bool(.overridable, false)
    let cert: WebCertificateErrorRequest = try fix.feedPick(.certificateError, certEnc)
    cert.proceed()
    let noCertRep = fix.last(.certificateReply) == nil
    try fix.feed(.colorChooser, wire(.max))
    try fix.feed(.promptCancelled, wire(.max).string(.reason, "nav"))
    let emptyP = fix.webView.pendingPrompts.isEmpty
    try fix.feedPick(.colorChooser, wire(1), WebColorRequest.self).choose("#GGGGGG")
    let sub = #"{"id":110,"kind":"check","label":"S","enabled":true,"checked":true}"#
    let items =
      #"[{"id":5,"kind":"submenu","label":"M","enabled":true,"checked":false,"items":[\#(sub)]}]"#
    let params =
      #"{"x":10,"y":20,"linkURL":"","sourceURL":"","pageURL":"https://example.com/","frameURL":"","selectionText":"","isEditable":false,"mediaType":0,"editFlags":0}"#
    try fix.feedPick(
      .contextMenu, wire(6).string(.menuItems, items).string(.menuParams, params),
      WebContextMenu.self
    ).select(commandID: 110)
    chk(
      dRep.u64(.promptID) == 7, dRep.bool(.accepted), dRep.string(.text) == "ans", dlgDone,
      perm.permissions == [.camera, .microphone],
      fix.last(.permissionReply)?.u64(.permissions) == bits, fc1.mode == .openMultiple,
      fcPaths == #"["/tmp/a b.png"]"#, fcBad, fcErr, dl1.save(to: https) == nil, dlCancelOK,
      bad(Err.self, try file.cancel()), fix.last(.authReply)?.string(.username) == "u", noCertRep,
      cert.isFinished, fix.recorder.cancelled.first?.1 == "nav", emptyP,
      fix.last(.colorReply)?.bool(.accepted) == false,
      fix.last(.contextMenuReply)?.i64(.commandID) == 110)
  }
  @Test func popupsBlockedNavIMEDragAndNoDelegate() throws {
    let fix = ProtocolFixture()
    let (view, popID): (WebView, UInt64) = (fix.webView, 1 << 48)
    let popEnc = wire().u64(.openerID, view.id).raw(.disposition, OWLDisposition.popup)
    try fix.feed(.popupCreated, popEnc, target: popID)
    #expect(fix.recorder.opened.first?.webView.id == popID)
    for (badID, enc) in [(popID + 1, wire().u64(.openerID, 999)), (view.id, popEnc)] {
      fix.sent = []
      try fix.feed(.popupCreated, enc, target: badID)
      #expect(badID == view.id ? fix.recorder.opened.count == 1 : fix.last(.viewClose) != nil)
    }
    let badURL = "http://10.0.0.1/"
    try fix.feed(.navigationBlocked, wire().string(.URL, badURL).string(.reason, "priv"))
    try fix.feed(.loadError, wire().i64(.errorCode, -3).string(.URL, badURL))
    view.renderer.setComposition("日本", selectedRange: rng(2, 0), replacementRange: rng(1, 3))
    let comp = try req(fix.last(.imeSetComposition))
    let drag = WebDragData(text: "hi", paths: ["/tmp/a"])
    view.renderer.dragEntered(drag, at: CGPoint(x: 3, y: 4), operations: [.copy])
    let decDrag = try decJSON(WebDragData.self, fix.last(.dragEnter)?.string(.dragData))
    var events: [WebViewEvent] = []
    (view.uiDelegate, view.onEvent) = (nil, { events.append($0) })
    try fix.feed(.permissionRequest, wire(1).u64(.permissions, 1))
    chk(
      view.lastError == .navigationBlocked(url: URL(string: badURL), reason: "priv"),
      comp.i64(.replaceStart) == 1, comp.i64(.replaceEnd) == 4, decDrag == drag,
      fix.has(.permissionReply, .permissionResult, OWLPermissionResult.deny),
      events.contains { tag($0) == "featureBlocked" })
  }
  @Test func wireFormatHostileInputsAndScripts() throws {
    let enc = wire().u64(.width, 42).i64(.errorCode, -3).double(.scale, 2.5).bool(.visible, true)
      .string(.URL, "https://example.com/é").bytes(.PNG, [0, 1, 2, 255])
    let dec = try WireDecoder(enc.bytes)
    let unk: [UInt8] = [0xFF, 0x7F, 1, 0, 8, 0, 0, 0] + [UInt8](repeating: 9, count: 8)
    let skip = try WireDecoder(wire().u64(.width, 7).bytes + unk + wire().u64(.height, 8).bytes)
    func hdr(_ fld: OWLField, _ typ: OWLFieldType, _ len: UInt32) -> [UInt8] {
      [UInt8(fld.rawValue & 0xFF), UInt8(fld.rawValue >> 8), typ.rawValue, 0]
        + [0, 8, 16, 24].map { UInt8((len >> $0) & 0xFF) }
    }
    let badBytes =
      hdr(.width, .uInt64, 7) + [UInt8](repeating: 1, count: 7) + hdr(.errorCode, .int64, 0)
      + hdr(.visible, .bool, 2) + [1, 1] + hdr(.title, .string, 3) + [0xFF, 0xFE, 0xC0]
    let mal = try WireDecoder(badBytes)
    let rep = try WireDecoder(wire().u64(.width, 1).u64(.width, 2).bytes)
    let ext = try WireDecoder(
      wire().u64(.width, .max).i64(.errorCode, .min).double(.scale, .nan).bytes)
    let fix = ProtocolFixture()
    let main = fix.webView
    for (kind, pay): (OWLMessageKind, WireEncoder) in [
      (.jsDialog, wire()), (.permissionRequest, wire()), (.fileChooser, wire()),
      (.downloadRequest, wire()), (.authRequest, wire()), (.certificateError, wire()),
      (.contextMenu, wire()), (.colorChooser, wire()),
      (.urlChanged, wire().string(.URL, "http://[bad")),
      (.loadProgress, wire().double(.progress, .nan)),
      (.imeCompositionChanged, wire().string(.rects, "not json")),
      (.textSelectionChanged, wire().i64(.rangeStart, -1).i64(.rangeEnd, .max)),
      (.presented, wire().u64(.hostTimestampNanos, .max).u64(.droppedFrames, .max)),
    ] { try? fix.feed(kind, pay) }
    fix.session.handle(try rawIncoming(target: main.id, major: 0))
    _ = try (fix.feed(.viewClosed), fix.feed(.titleChanged, wire().string(.title, "late")))
    let ents = #"[{"url":"https://a.example/"},{"url":"http://[bad"},{"url":"https://c.example/"}]"#
    let clamped = try NavHist.parse(json: #"{"index":9223372036854775807,"entries":\#(ents)}"#)
    func eval(_ res: String) throws -> ScriptVal {
      try ScriptVal.fromEvaluateResult(json: #"{"result":\#(res)}"#)
    }
    let boom =
      #"{"result":{"type":"object"},"exceptionDetails":{"exception":{"description":"boom"}}}"#
    let nested = String(repeating: "[", count: 50_000) + String(repeating: "]", count: 50_000)
    let key = UnhandledKey(
      keyCode: 32, modifiers: [.command, .shift], character: 85, unmodifiedCharacter: 117)
    let evt = try req(InputTranslator.unhandledKeyEvent(key, template: nil, windowNumber: 0))
    try chk(
      dec.u64(.width) == 42, dec.i64(.errorCode) == -3, dec.double(.scale) == 2.5,
      dec.bool(.visible), dec.string(.URL) == "https://example.com/é",
      dec.data(.PNG) == Data([0, 1, 2, 255]),
      wire().string(.URL, "ab").bytes == [21, 0, 5, 0, 2, 0, 0, 0, 97, 98], skip.u64(.width) == 7,
      skip.u64(.height) == 8, bad(Err.self, try dec.require(dec.u64(.URL), .URL, in: .viewResize)),
      bad(Err.self, try WireDecoder(Array(enc.bytes.dropLast()))),
      bad(Err.self, try WireDecoder(hdr(.URL, .string, .max) + [1, 2, 3])), mal.u64(.width) == nil,
      mal.i64(.errorCode) == nil, mal.string(.title) == nil, mal.bool(.visible, missing: true),
      rep.u64(.width) == 2, ext.u64(.width) == .max, ext.i64(.errorCode) == .min,
      ext.double(.scale)?.isNaN == true, fix.recorder.requested.count == 7, main.url == nil,
      main.estimatedProgress.isNaN, main.compositionCharacterRects.isEmpty,
      main.statistics.framesPresented == 1, fix.session.lastProtocolError != nil,
      main.status == .closed, main.title.isEmpty, clamped.entries.count == 2,
      clamped.currentIndex == 1,
      bad(Err.self, try NavHist.parse(json: #"{"index":1e300,"entries":[]}"#)),
      eval(#"{"type":"object","value":{"a":[true,null,"x"]}}"#)
        == .object(["a": .array([.bool(true), .null, .string("x")])]),
      eval(#"{"unserializableValue":"Infinity"}"#) == .number(.infinity),
      DevToolsJSON.failureMessage(#"{"message":"no target"}"#) == "no target",
      bad(
        Err.unsupportedScriptResult("Window"), try eval(#"{"type":"object","className":"Window"}"#)),
      bad(Err.scriptFailed("boom"), try ScriptVal.fromEvaluateResult(json: boom)),
      evt.type == .keyDown, evt.keyCode == 32, evt.charactersIgnoringModifiers == "u")
    for badJSON in ["", "1", "[]", "{", "\u{0}", #"{"result":{"value":\#(nested)}}"#] {
      #expect(bad(Err.self, try ScriptVal.fromEvaluateResult(json: badJSON)))
    }
  }
}

private final class RawSocket {
  private let (desc, port): (Int32, Int)
  init(port: Int) throws {
    (self.port, desc) = (port, socket(AF_INET, SOCK_STREAM, 0))
    guard desc >= 0 else { throw POSIXError(.EMFILE) }
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    let tLen = socklen_t(MemoryLayout<timeval>.size)
    let len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = unsafe setsockopt(desc, SOL_SOCKET, SO_RCVTIMEO, &timeout, tLen)
    var addr = sockaddr_in(
      sin_len: UInt8(len), sin_family: sa_family_t(AF_INET),
      sin_port: in_port_t(UInt16(port).bigEndian),
      sin_addr: in_addr(s_addr: INADDR_LOOPBACK.bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    let ok = withUnsafePointer(to: &addr) {
      unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { unsafe connect(desc, $0, len) }
    }
    guard ok == 0 else {
      close(desc)
      throw POSIXError(.ECONNREFUSED)
    }
  }
  deinit { close(desc) }
  func upgrade(_ path: String, host: String = "127.0.0.1", extra: String = "") throws -> String {
    let req =
      "GET \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nUpgrade: websocket\r\n"
      + "Connection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
      + "Sec-WebSocket-Version: 13\r\n\(extra)\r\n"
    try write(Data(req.utf8))
    var head: [UInt8] = []
    while !head.suffix(4).elementsEqual([13, 10, 13, 10]) { head += try read(1) }
    return (String(bytes: head, encoding: .utf8) ?? "").components(separatedBy: "\r\n")[0]
  }
  func sendText(_ text: String) throws {
    let (body, mask): ([UInt8], [UInt8]) = ([UInt8](text.utf8), [0x12, 0x34, 0x56, 0x78])
    let masked = body.enumerated().map { $0.element ^ mask[$0.offset % 4] }
    try write(Data([0x81, 0x80 | UInt8(body.count)] + mask + masked))
  }
  func readText() throws -> String {
    String(bytes: try read(Int((try read(2))[1] & 0x7F)), encoding: .utf8) ?? ""
  }
  private func write(_ data: Data) throws {
    let sent = unsafe data.withUnsafeBytes { unsafe Darwin.write(desc, $0.baseAddress, $0.count) }
    guard sent == data.count else { throw POSIXError(.EPIPE) }
  }
  private func read(_ count: Int) throws -> [UInt8] {
    var (out, done) = ([UInt8](repeating: 0, count: count), 0)
    while done < count {
      let got = out.withUnsafeMutableBytes {
        unsafe Darwin.read(desc, $0.baseAddress?.advanced(by: done), count - done)
      }
      guard got > 0 else { throw POSIXError(.ETIMEDOUT) }
      done += got
    }
    return out
  }
}
private nonisolated final class MuxFixture: Sendable {
  final class Box: Sendable {
    let raw = Mutex<([Data], [UInt64: [Data]], Set<String>)>(([], [:], []))
  }
  let (box, mux): (Box, DevToolsMultiplexer)
  init() {
    let shared = Box()
    (box, mux) = (shared, DevToolsMultiplexer { data in shared.raw.withLock { $0.0.append(data) } })
  }
  var upCount: Int { box.raw.withLock { $0.0.count } }
  var lastUp: [String: Any] { DevToolsMultiplexer.object(box.raw.withLock { $0.0.last ?? Data() }) }
  var lastID: Int { lastUp["id"] as? Int ?? 0 }
  func msgs(_ cli: UInt64) -> [[String: Any]] {
    box.raw.withLock { $0.1[cli] ?? [] }.map(DevToolsMultiplexer.object)
  }
  func reply(_ cli: UInt64) -> [String: Any] { msgs(cli).last { $0["id"] != nil } ?? [:] }
  func res(_ cli: UInt64, _ key: String) -> Any? { (reply(cli)["result"] as? [String: Any])?[key] }
  func param(_ key: String) -> Any? { (lastUp["params"] as? [String: Any])?[key] }
  func sendUp(_ raws: String...) { for raw in raws { mux.upstreamMessage(Data(raw.utf8)) } }
  @discardableResult func sendReq(_ cli: UInt64, _ id: Int, _ method: String, _ extra: String = "")
    -> Int
  {
    mux.clientMessage(cli, Data(#"{"id":\#(id),"method":"\#(method)"\#(extra)}"#.utf8))
    return lastID
  }
  func blocked(_ cli: UInt64, _ method: String, _ extra: String = "") -> Bool {
    sendReq(cli, 2, method, extra)
    return reply(cli)["error"] != nil
  }
  func add(_ scope: String) -> UInt64 {
    let cid = Mutex<UInt64>(0)
    let box = self.box
    let id = mux.addClient(
      scope: scope,
      send: { data in box.raw.withLock { $0.1[cid.withLock { $0 }, default: []].append(data) } },
      close: { box.raw.withLock { _ = $0.2.insert(scope) } })
    cid.withLock { $0 = id }
    return id
  }
  func target(_ id: String, opener: String? = nil) {
    let ext = opener.map { #","openerId":"\#($0)""# } ?? ""
    let info = #"{"targetId":"\#(id)","type":"page","url":"https://example.com/"\#(ext)}"#
    sendUp(#"{"method":"Target.targetCreated","params":{"targetInfo":\#(info)}}"#)
  }
  func attach(
    _ tid: String, sid: String = "S1", outer: String = "", url: String = "", kind: String = "page"
  ) {
    let uBit = url.isEmpty ? "" : #","url":"\#(url)""#
    let wBit = outer.isEmpty ? "" : #","waitingForDebugger":true"#
    let sBit = outer.isEmpty ? "" : #","sessionId":"\#(outer)""#
    let info = #"{"targetId":"\#(tid)","type":"\#(kind)"\#(uBit)}"#
    let par = #"{"sessionId":"\#(sid)"\#(wBit),"targetInfo":\#(info)}"#
    sendUp(#"{"method":"Target.attachedToTarget"\#(sBit),"params":\#(par)}"#)
  }
  static func attached(allowing: Bool = false) -> (MuxFixture, UInt64) {
    let fix = MuxFixture()
    fix.mux.setAllowsExtensions(allowing)
    let agent = fix.add("conv")
    _ = (fix.target("T1"), fix.mux.setScope("conv", targets: ["T1"]))
    let id = fix.sendReq(
      agent, 1, "Target.attachToTarget", #","params":{"targetId":"T1","flatten":true}"#)
    _ = (fix.attach("T1"), fix.sendUp(#"{"id":\#(id),"result":{"sessionId":"S1"}}"#))
    return (fix, agent)
  }
}

@Suite("Agent DevTools gate, multiplexer, and pipe") struct DevToolsTests {
  @Test func gateLifecycleRefusalsAndMultiplexing() async throws {
    let fix = MuxFixture()
    let gate = DevToolsGate(multiplexer: fix.mux, idleTimeout: .seconds(60))
    defer { gate.close() }
    #expect(!gate.isListening)
    let first = try await gate.endpoint(scope: "conv_a")
    let other = try await gate.endpoint(scope: "conv_b")
    let secret = String(first.path.dropFirst(DevToolsGate.pathPrefix.count))
    let wrong = DevToolsGate.pathPrefix + String(repeating: "0", count: 64)
    for (path, host, extra) in [
      (wrong, "127.0.0.1", ""), ("/json/version", "127.0.0.1", ""),
      (first.path, "127.0.0.1", "Origin: https://example.com\r\n"),
      (first.path, "evil.example", ""),
    ] {
      #expect(
        try RawSocket(port: first.port).upgrade(path, host: host, extra: extra).hasPrefix(
          "HTTP/1.1 403"))
    }
    let sock = try RawSocket(port: first.port)
    let upOK = try sock.upgrade(first.path).hasPrefix("HTTP/1.1 101")
    try sock.sendText(#"{"id":7,"method":"Browser.getVersion"}"#)
    #expect(await wait(step: .milliseconds(10)) { fix.upCount == 1 })
    fix.sendUp(#"{"id":\#(fix.lastID),"result":{"product":"Chrome"}}"#)
    let raw = try JSONSerialization.jsonObject(with: Data(try sock.readText().utf8))
    let countBefore = gate.connectionCount
    gate.close()
    let rotated = try await gate.endpoint(scope: "conv_a")
    let short = DevToolsGate(multiplexer: MuxFixture().mux, idleTimeout: .milliseconds(200))
    _ = try await short.endpoint(scope: "conv_a")
    await chk(
      gate.isListening, first.path != other.path, secret.count == 64, !"\(first)".contains(secret),
      upOK, (raw as? [String: Any])?["id"] as? Int == 7, countBefore == 1,
      gate.scope(forPath: first.path) == nil, rotated.path != first.path,
      wait(step: .milliseconds(10)) { !short.isListening })
  }
  @Test func multiplexerScopingShieldAndAppRequests() async throws {
    let fix = MuxFixture()
    fix.mux.start()
    let (owner, stranger) = (fix.add("conv_a"), fix.add("conv_b"))
    let idA = fix.sendReq(owner, 1, "Browser.getVersion")
    let idB = fix.sendReq(stranger, 1, "Browser.getVersion")
    fix.sendUp(#"{"id":\#(idB),"result":{"num":2}}"#, #"{"id":\#(idA),"result":{"num":1}}"#)
    for tid in ["T1", "OTHER"] { fix.target(tid) }
    fix.mux.setScope("conv_a", targets: ["T1"])
    fix.sendReq(owner, 3, "Target.setDiscoverTargets", #","params":{"discover":true}"#)
    _ = (fix.target("POPUP", opener: "T1"), fix.sendReq(owner, 4, "Target.getTargets"))
    let att = #","params":{"targetId":"T1","flatten":true}"#
    let strBlockedAtt = fix.blocked(stranger, "Target.attachToTarget", att)
    _ = (fix.sendReq(owner, 5, "Target.attachToTarget", att), fix.attach("T1"))
    let strBlockedEval = fix.blocked(stranger, "Runtime.evaluate", #","sessionId":"S1""#)
    fix.mux.removeClient(owner)
    let detachMethod = fix.lastUp["method"] as? String
    fix.mux.upstreamClosed()
    let (shield, agent) = MuxFixture.attached()
    func ctx(_ id: Int, _ orig: String, _ uid: String) -> String {
      let body = #"{"id":\#(id),"origin":"\#(orig)","uniqueId":"\#(uid)"}"#
      return
        #"{"method":"Runtime.executionContextCreated","sessionId":"S1","params":{"context":\#(body)}}"#
    }
    let extCtx = ctx(7, "chrome-extension://abc", "ext")
    shield.sendUp(ctx(1, "https://example.com", "p"), extCtx)
    let evts = shield.msgs(agent).count {
      $0["method"] as? String == "Runtime.executionContextCreated"
    }
    let evalExt = #","sessionId":"S1","params":{"expression":"1","contextId":7}"#
    let navExt = #","sessionId":"S1","params":{"url":"chrome-extension://abc/o.html"}"#
    let isoID = shield.sendReq(
      agent, 3, "Page.createIsolatedWorld", #","sessionId":"S1","params":{"frameId":"F"}"#)
    shield.sendUp(#"{"id":\#(isoID),"result":{"executionContextId":42}}"#)
    shield.sendReq(
      agent, 4, "Runtime.evaluate", #","sessionId":"S1","params":{"expression":"1","contextId":42}"#
    )
    let isoCtx = shield.param("contextId") as? Int
    shield.attach(
      "F1", sid: "C1", outer: "S1", url: "chrome-extension://abc/f.html", kind: "iframe")
    let (allowed, allowedAgent) = MuxFixture.attached(allowing: true)
    _ = (allowed.sendUp(extCtx), allowed.sendReq(allowedAgent, 2, "Runtime.evaluate", evalExt))
    chk(
      fix.res(owner, "num") as? Int == 1, fix.res(stranger, "num") as? Int == 2,
      ["Browser.close", "Storage.getCookies", "Target.createTarget"].allSatisfy {
        fix.blocked(owner, $0)
      }, (fix.res(owner, "targetInfos") as? [Any])?.count == 2, strBlockedAtt, strBlockedEval,
      detachMethod == "Target.detachFromTarget", fix.box.raw.withLock { $0.2 } == ["conv_b"],
      fix.mux.clientCount == 0, evts == 1, shield.blocked(agent, "Runtime.evaluate", evalExt),
      shield.blocked(agent, "Page.navigate", navExt), isoCtx == 42,
      shield.lastUp["method"] as? String == "Target.detachFromTarget",
      allowed.param("contextId") as? Int == 7)
    let app = MuxFixture()
    let reply = Task {
      let res = try await app.mux.appRequest(
        "Target.attachToTarget", ["targetId": "W1", "flatten": true])
      return (res["result"] as? [String: Any])?["sessionId"] as? String
    }
    while app.upCount == 0 { await Task.yield() }
    app.sendUp(#"{"id":\#(app.lastID),"result":{"sessionId":"A1"}}"#)
    #expect(try await reply.value == "A1")
    await #expect(throws: AppRequestError.timedOut) {
      _ = try await app.mux.appRequest("Target.getTargets", timeout: .milliseconds(50))
    }
    let gone = Task { _ = try await app.mux.appRequest("Target.getTargets") }
    while app.upCount < 3 { await Task.yield() }
    app.mux.upstreamClosed()
    await #expect(throws: AppRequestError.browserGone) { try await gone.value }
  }
  @Test func pipeRoundTripFdIsolationAndSessionLaunch() async throws {
    var spare: [Int32] = [-1, -1]
    #expect(unsafe Darwin.pipe(&spare) == 0)
    defer { for desc in spare { close(desc) } }
    let pipe = try DevToolsPipe()
    let script =
      "[ -e /dev/fd/\(spare[1]) ] && exit 3; "
      + #"while IFS= read -r -d '' m <&3; do printf 'echo:%s\0' "$m" >&4; done"#
    let proc = try HostProcess(
      executable: URL(filePath: "/bin/bash"), arguments: ["-c", script],
      descriptors: pipe.childDescriptors)
    defer { proc.kill() }
    pipe.closeChildEnds()
    let recv = Mutex<[String]>([])
    let closed = Mutex(false)
    pipe.start(
      onMessage: { data in recv.withLock { $0.append(String(bytes: data, encoding: .utf8) ?? "") }
      }, onClose: { closed.withLock { $0 = true } })
    pipe.send(Data(#"{"id":1}"#.utf8))
    let gotOne = await wait(step: .milliseconds(10)) { recv.withLock { $0.count } == 1 }
    proc.kill()
    await chk(
      gotOne, recv.withLock { $0 } == [#"echo:{"id":1}"#],
      wait(step: .milliseconds(10)) { closed.withLock { $0 } })
    let report =
      #"d=$(dirname "$0"); [ -e /dev/fd/3 ] && [ -e /dev/fd/4 ] && touch "$d/pipes"; "#
      + #"echo "$*" > "$d/args.part" && mv "$d/args.part" "$d/args"; exec /bin/sleep 20"#
    try await withHost(report, devTools: true) { host in
      host.session.start()
      let dir = host.root.appending(path: "\(SessionConfiguration.hostAppName).app/Contents/MacOS")
      let args = dir.appending(path: "args")
      #expect(await wait { FileManager.default.fileExists(atPath: args.path) })
      let argsText = try String(contentsOf: args, encoding: .utf8)
      let hasPipes = FileManager.default.fileExists(atPath: dir.appending(path: "pipes").path)
      chk(
        argsText.contains("--owl-devtools-pipe"), hasPipes, !host.session.isAgentDevToolsListening)
      await #expect(throws: WebLayerError.notReady) {
        try await host.session.agentDevToolsEndpoint(scope: "conv_a")
      }
    }
  }
}
