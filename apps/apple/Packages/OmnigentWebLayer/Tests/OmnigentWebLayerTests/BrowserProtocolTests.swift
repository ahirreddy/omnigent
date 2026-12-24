import AppKit
import CoreGraphics
import Foundation
import OWLProtocol
import OmnigentInput
import Testing

@testable import OmnigentWebLayer

@MainActor
@Suite("OWL browser protocol, wire format, and hostile inputs")
struct BrowserProtocolTests {
  @Test func negotiationPoliciesBrowsingStateExtensionsAndDrag() async throws {
    let fix = ProtocolFixture()
    let minor = try WireDecoder(fix.session.helloAck().bytes).u64(.protocolMinor)
    #expect(OWL_PROTOCOL_MAJOR == 1 && OWL_PROTOCOL_MINOR == 7 && minor == 7)
    fix.webView.status = .waitingForHost
    fix.webView.popupPolicy = .block
    fix.webView.navigationRules = WebNavigationRules(allow: ["example.com"], allowLoopback: true)
    fix.webView.hostReady()
    let create = try #require(fix.last(.viewCreate))
    let rawRules = try #require(create.string(.rules))
    let rules = try JSONDecoder().decode(WebNavigationRules.self, from: Data(rawRules.utf8))
    #expect(create.u64(.popupPolicy) == OWLPopupPolicy.block.rawValue)
    #expect(rules.allow == ["example.com"] && rules.blockPrivateAddresses && rules.allowLoopback)
    fix.sent.removeAll()
    fix.session.hostMinor = 0
    fix.webView.renderer.commitText("x", replacementRange: nil)
    #expect(!fix.session.supportsBrowserUI && fix.sent.isEmpty)
    fix.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    let hist = #"{"index":1,"entries":[{"url":"https://a.example/"},{"url":"https://b.example/"}]}"#
    try fix.feed(.navigationHistory, wire().string(.JSON, hist))
    try fix.feed(.faviconURLChanged, wire().string(.JSON, #"["https://a.example/i.png"]"#))
    try fix.feed(.audioStateChanged, wire().bool(.audible, true).bool(.muted, false))
    fix.webView.setAudioMuted(true)
    fix.webView.reload(ignoringCache: true)
    #expect(fix.webView.navigationHistory?.currentIndex == 1 && fix.webView.isAudible)
    #expect(fix.webView.faviconURLs.count == 1 && fix.last(.setAudioMuted)?.bool(.muted) == true)
    #expect(fix.last(.reload)?.bool(.ignoreCache) == true)
    let extDir = URL(fileURLWithPath: "/tmp/Extensions/one", isDirectory: true)
    let ext = ProtocolFixture(testConfig { $0.extensionDirectories = [extDir] })
    let extPaths = try WireDecoder(ext.session.helloAck().bytes).string(.extensionPaths)
    ext.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR_EXTENSIONS) - 1
    let noExt = try WireDecoder(ext.session.helloAck().bytes).string(.extensionPaths)
    #expect(extPaths == #"["/tmp/Extensions/one"]"# && noExt == nil)
    let extURL = wire().string(.URL, "com-okta-authenticator:/c").string(
      .origin, "https://example.com")
    try ext.feed(.externalProtocol, extURL)
    #expect(ext.recorder.external.first?.url.scheme == "com-okta-authenticator")
    let cap = AgentDragCapture()
    ext.webView.agentDragCapture = cap
    let drag = #"{"data":{"items":[{"mimeType":"text/plain","data":"s"}],"dragOperationsMask":1}}"#
    try ext.feed(.agentDragIntercepted, wire().string(.JSON, drag))
    let got = try #require(try cap.data())
    #expect((got.fields["items"] as? [[String: String]])?.first?["data"] == "s")
    cap.event = #"{"data":{"items":[],"dragOperationsMask":1,"files":["s"]}}"#
    #expect(throws: WebLayerError.self) { _ = try cap.data() }
    ext.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR_AGENT_DRAG) - 1
    await #expect(throws: WebLayerError.self) {
      _ = try await ext.webView.agentDrag(from: .zero, to: .zero) { .zero }
    }
  }

  @Test func promptsDownloadsAuthMenusPopupsAndNoDelegate() throws {
    let fix = ProtocolFixture()
    let https = try #require(URL(string: "https://a.example/x"))
    let dlgEnc = wire().u64(.promptID, 7).u64(.dialogKind, OWLDialogKind.prompt.rawValue)
    try fix.feed(.jsDialog, dlgEnc.string(.message, "N?"))
    let dlg = try fix.pick { if case .dialog(let val) = $0 { val } else { nil } }
    dlg.accept(text: "ans")
    let dRep = try #require(fix.last(.dialogReply))
    dlg.cancel()
    #expect(dRep.u64(.promptID) == 7 && dRep.bool(.accepted) && dRep.string(.text) == "ans")
    #expect(fix.webView.lastError == .promptFinished("prompt 7"))
    let bits = OWLPermission.camera.rawValue | OWLPermission.microphone.rawValue
    try fix.feed(.permissionRequest, wire().u64(.promptID, 3).u64(.permissions, bits))
    let perm = try fix.pick { if case .permission(let val) = $0 { val } else { nil } }
    perm.allow()
    #expect(perm.permissions == [.camera, .microphone])
    #expect(fix.last(.permissionReply)?.u64(.permissions) == bits)
    let types = #"[{"filter":"image/*","extensions":["png"],"description":""}]"#
    let mode = OWLFileChooserMode.openMultiple.rawValue
    let fcEnc = wire().u64(.promptID, 4).u64(.fileChooserMode, mode).string(.acceptTypes, types)
    try fix.feed(.fileChooser, fcEnc)
    let fc1 = try fix.pick { if case .fileChooser(let val) = $0 { val } else { nil } }
    fc1.choose([URL(fileURLWithPath: "/tmp/a b.png")])
    #expect(
      fc1.mode == .openMultiple
        && fix.last(.fileChooserReply)?.string(.paths) == #"["/tmp/a b.png"]"#)
    try fix.feed(.fileChooser, wire().u64(.promptID, 5))
    try fix.pick { if case .fileChooser(let val) = $0 { val } else { nil } }.choose([https])
    #expect(fix.last(.fileChooserReply)?.bool(.accepted) == false)
    try fix.feed(.fileChooser, wire().u64(.promptID, 6).string(.acceptTypes, "bad"))
    #expect(fix.webView.lastError != nil)
    try fix.feed(.downloadRequest, wire().u64(.promptID, 9).u64(.downloadID, 42))
    let dl1 = try fix.pick { if case .download(let val) = $0 { val } else { nil } }
    #expect(dl1.save(to: https) == nil)
    try fix.feed(.downloadRequest, wire().u64(.promptID, 10).u64(.downloadID, 42))
    let dl2 = try fix.pick { if case .download(let val) = $0 { val } else { nil } }
    let file = try #require(dl2.save(to: URL(fileURLWithPath: "/tmp/f.zip")))
    func prog(_ rec: Int64, _ tot: Int64, _ exp: Double) throws {
      let upd = wire().u64(.downloadID, 42).i64(.receivedBytes, rec).i64(.totalBytes, tot)
      try fix.feed(.downloadUpdated, upd)
      #expect(file.fractionCompleted == exp)
    }
    try prog(-50, 100, 0)
    try prog(50, 100, 0.5)
    try prog(.max, 1, 1)
    try file.cancel()
    #expect(fix.last(.downloadControl)?.u64(.downloadCommand) == OWLDownloadCommand.cancel.rawValue)
    let done = wire().u64(.downloadID, 42).u64(.downloadState, OWLDownloadState.complete.rawValue)
    try fix.feed(.downloadUpdated, done)
    #expect(throws: WebLayerError.self) { try file.cancel() }
    try fix.feed(.authRequest, wire().u64(.promptID, 11).string(.host, "intranet").u64(.port, 443))
    let auth = try fix.pick { if case .authentication(let val) = $0 { val } else { nil } }
    auth.respond(username: "u", password: "p")
    #expect(fix.last(.authReply)?.string(.username) == "u")
    let certEnc = wire().u64(.promptID, 12).double(.certValidStart, .nan).bool(.overridable, false)
    try fix.feed(.certificateError, certEnc)
    let cert = try fix.pick { if case .certificateError(let val) = $0 { val } else { nil } }
    cert.proceed()
    #expect(fix.last(.certificateReply) == nil && cert.isFinished)
    try fix.feed(.colorChooser, wire().u64(.promptID, .max))
    try fix.feed(.promptCancelled, wire().u64(.promptID, .max).string(.reason, "nav"))
    #expect(fix.recorder.cancelled.first?.1 == "nav" && fix.webView.pendingPrompts.isEmpty)
    try fix.feed(.colorChooser, wire().u64(.promptID, 1))
    try fix.pick { if case .color(let val) = $0 { val } else { nil } }.choose("#GGGGGG")
    #expect(fix.last(.colorReply)?.bool(.accepted) == false)
    let sub = #"{"id":110,"kind":"check","label":"S","enabled":true,"checked":true}"#
    let items =
      #"[{"id":5,"kind":"submenu","label":"M","enabled":true,"checked":false,"items":[\#(sub)]}]"#
    let params =
      #"{"x":10,"y":20,"linkURL":"","sourceURL":"","pageURL":"https://example.com/","frameURL":"","selectionText":"","isEditable":false,"mediaType":0,"editFlags":0}"#
    let menuEnc = wire().u64(.promptID, 6).string(.menuItems, items).string(.menuParams, params)
    try fix.feed(.contextMenu, menuEnc)
    try fix.pick { if case .contextMenu(let val) = $0 { val } else { nil } }.select(commandID: 110)
    #expect(fix.last(.contextMenuReply)?.i64(.commandID) == 110)
  }

  @Test func popupsBlockedNavIMEDragAndNoDelegate() throws {
    let fix = ProtocolFixture()
    let popID: UInt64 = 1 << 48
    let popEnc = wire().u64(.openerID, fix.webView.id).u64(
      .disposition, OWLDisposition.popup.rawValue)
    try fix.feed(.popupCreated, popEnc, target: popID)
    #expect(fix.recorder.opened.first?.webView.id == popID)
    for (badID, enc) in [(popID + 1, wire().u64(.openerID, 999)), (fix.webView.id, popEnc)] {
      fix.sent.removeAll()
      try fix.feed(.popupCreated, enc, target: badID)
      #expect(
        badID == fix.webView.id ? fix.recorder.opened.count == 1 : fix.last(.viewClose) != nil)
    }
    try fix.feed(
      .navigationBlocked, wire().string(.URL, "http://10.0.0.1/").string(.reason, "priv"))
    try fix.feed(.loadError, wire().i64(.errorCode, -3).string(.URL, "http://10.0.0.1/"))
    let kept =
      if case .navigationBlocked(_, "priv")? = fix.webView.lastError { true } else { false }
    fix.webView.renderer.setComposition(
      "日本", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: 1, length: 3))
    let comp = try #require(fix.last(.imeSetComposition))
    let drag = WebDragData(text: "hi", paths: ["/tmp/a"])
    fix.webView.renderer.dragEntered(drag, at: CGPoint(x: 3, y: 4), operations: [.copy])
    let rawDrag = try #require(fix.last(.dragEnter)?.string(.dragData))
    let decDrag = try JSONDecoder().decode(WebDragData.self, from: Data(rawDrag.utf8))
    #expect(kept && comp.i64(.replaceStart) == 1 && comp.i64(.replaceEnd) == 4 && decDrag == drag)
    fix.webView.uiDelegate = nil
    var events: [WebViewEvent] = []
    fix.webView.onEvent = { events.append($0) }
    try fix.feed(.permissionRequest, wire().u64(.promptID, 1).u64(.permissions, 1))
    #expect(fix.last(.permissionReply)?.u64(.permissionResult) == OWLPermissionResult.deny.rawValue)
    #expect(events.contains { if case .featureBlocked = $0 { true } else { false } })
  }

  @Test func wireFormatHostileInputsAndScripts() throws {
    let enc = wire().u64(.width, 42).i64(.errorCode, -3).double(.scale, 2.5).bool(.visible, true)
      .string(.URL, "https://example.com/é").bytes(.PNG, [0, 1, 2, 255])
    let dec = try WireDecoder(enc.bytes)
    #expect(dec.u64(.width) == 42 && dec.i64(.errorCode) == -3 && dec.double(.scale) == 2.5)
    #expect(
      dec.bool(.visible) && dec.string(.URL) == "https://example.com/é"
        && dec.data(.PNG) == Data([0, 1, 2, 255]))
    #expect(wire().string(.URL, "ab").bytes == [21, 0, 5, 0, 2, 0, 0, 0, 97, 98])
    let unk: [UInt8] = [0xFF, 0x7F, 1, 0, 8, 0, 0, 0] + [UInt8](repeating: 9, count: 8)
    let skip = try WireDecoder(wire().u64(.width, 7).bytes + unk + wire().u64(.height, 8).bytes)
    #expect(skip.u64(.width) == 7 && skip.u64(.height) == 8)
    #expect(throws: WebLayerError.self) { try WireDecoder(Array(enc.bytes.dropLast())) }
    #expect(throws: WebLayerError.self) { try dec.require(dec.u64(.URL), .URL, in: .viewResize) }
    func hdr(_ field: OWLField, _ type: OWLFieldType, _ len: UInt32) -> [UInt8] {
      let tag = field.rawValue
      return [
        UInt8(tag & 0xFF), UInt8(tag >> 8), type.rawValue, 0, UInt8(len & 0xFF),
        UInt8((len >> 8) & 0xFF), UInt8((len >> 16) & 0xFF), UInt8(len >> 24),
      ]
    }
    #expect(throws: WebLayerError.self) { try WireDecoder(hdr(.URL, .string, .max) + [1, 2, 3]) }
    let bad =
      hdr(.width, .uInt64, 7) + [UInt8](repeating: 1, count: 7) + hdr(.errorCode, .int64, 0)
      + hdr(.visible, .bool, 2) + [1, 1] + hdr(.title, .string, 3) + [0xFF, 0xFE, 0xC0]
    let mal = try WireDecoder(bad)
    #expect(mal.u64(.width) == nil && mal.i64(.errorCode) == nil)
    #expect(mal.bool(.visible, missing: true) && mal.string(.title) == nil)
    let rep = try WireDecoder(wire().u64(.width, 1).u64(.width, 2).bytes)
    let ext = try WireDecoder(
      wire().u64(.width, .max).i64(.errorCode, .min).double(.scale, .nan).bytes)
    #expect(
      rep.u64(.width) == 2 && ext.u64(.width) == .max && ext.i64(.errorCode) == .min
        && ext.double(.scale)?.isNaN == true)
    let fix = ProtocolFixture()
    for kind: OWLMessageKind in [
      .jsDialog, .permissionRequest, .fileChooser, .downloadRequest, .authRequest,
      .certificateError, .contextMenu, .colorChooser,
    ] { try? fix.feed(kind) }
    try fix.feed(.urlChanged, wire().string(.URL, "http://[bad"))
    try fix.feed(.loadProgress, wire().double(.progress, .nan))
    try fix.feed(.imeCompositionChanged, wire().string(.rects, "not json"))
    try fix.feed(.textSelectionChanged, wire().i64(.rangeStart, -1).i64(.rangeEnd, .max))
    try fix.feed(.presented, wire().u64(.hostTimestampNanos, .max).u64(.droppedFrames, .max))
    #expect(
      fix.recorder.requested.count == 7 && fix.webView.url == nil
        && fix.webView.estimatedProgress.isNaN)
    #expect(
      fix.webView.compositionCharacterRects.isEmpty && fix.webView.statistics.framesPresented == 1)
    let badMsg = IncomingMessage(
      kindValue: .max, request: 0, target: fix.webView.id, protocolMajor: 0,
      fields: try WireDecoder([]), port: nil)
    fix.session.handle(badMsg)
    try fix.feed(.viewClosed)
    try fix.feed(.titleChanged, wire().string(.title, "late"))
    #expect(
      fix.session.lastProtocolError != nil && fix.webView.status == .closed
        && fix.webView.title.isEmpty)
    let entries =
      #"[{"url":"https://a.example/"},{"url":"http://[bad"},{"url":"https://c.example/"}]"#
    let clamped = try WebNavigationHistory.parse(
      json: #"{"index":9223372036854775807,"entries":\#(entries)}"#)
    #expect(clamped.entries.count == 2 && clamped.currentIndex == 1)
    #expect(throws: WebLayerError.self) {
      try WebNavigationHistory.parse(json: #"{"index":1e300,"entries":[]}"#)
    }
    func eval(_ res: String) throws -> WebScriptValue {
      try WebScriptValue.fromEvaluateResult(json: #"{"result":\#(res)}"#)
    }
    let objVal = try eval(#"{"type":"object","value":{"a":[true,null,"x"]}}"#)
    let infVal = try eval(#"{"unserializableValue":"Infinity"}"#)
    #expect(objVal == .object(["a": .array([.bool(true), .null, .string("x")])]))
    #expect(
      infVal == .number(.infinity)
        && DevToolsJSON.failureMessage(#"{"message":"no target"}"#) == "no target")
    #expect(throws: WebLayerError.unsupportedScriptResult("Window")) {
      try eval(#"{"type":"object","className":"Window"}"#)
    }
    let boom =
      #"{"result":{"type":"object"},"exceptionDetails":{"exception":{"description":"boom"}}}"#
    #expect(throws: WebLayerError.scriptFailed("boom")) {
      try WebScriptValue.fromEvaluateResult(json: boom)
    }
    let nested = String(repeating: "[", count: 50_000) + String(repeating: "]", count: 50_000)
    for badJSON in ["", "1", "[]", "{", "\u{0}", #"{"result":{"value":\#(nested)}}"#] {
      #expect(throws: WebLayerError.self) { try WebScriptValue.fromEvaluateResult(json: badJSON) }
    }
    let key = UnhandledKey(
      keyCode: 32, modifiers: [.command, .shift], character: 85, unmodifiedCharacter: 117)
    let evt = try #require(InputTranslator.unhandledKeyEvent(key, template: nil, windowNumber: 0))
    #expect(evt.type == .keyDown && evt.keyCode == 32 && evt.charactersIgnoringModifiers == "u")
  }
}
