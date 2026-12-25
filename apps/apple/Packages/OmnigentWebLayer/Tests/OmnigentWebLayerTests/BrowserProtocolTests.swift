import AppKit
import CoreGraphics
import Foundation
import OWLProtocol
import OmnigentInput
import Testing

@testable import OmnigentWebLayer

private typealias Err = WebLayerError
private typealias NavHist = WebNavigationHistory
private typealias ScriptVal = WebScriptValue

@Suite("OWL browser protocol, wire format, and hostile inputs")
struct BrowserProtocolTests {
  private func decJSON<Val: Decodable>(_ type: Val.Type, _ raw: String?) throws -> Val {
    try JSONDecoder().decode(type, from: Data(try #require(raw).utf8))
  }
  @Test func negotiationPoliciesBrowsingStateExtensionsAndDrag() async throws {
    let fix = ProtocolFixture()
    let view = fix.webView
    let minor = try WireDecoder(fix.session.helloAck().bytes).u64(.protocolMinor)
    #expect(OWL_PROTOCOL_MAJOR == 1 && OWL_PROTOCOL_MINOR == 7 && minor == 7)
    (view.status, view.popupPolicy) = (.waitingForHost, .block)
    view.navigationRules = WebNavigationRules(allow: ["example.com"], allowLoopback: true)
    view.hostReady()
    let rules = try decJSON(WebNavigationRules.self, fix.last(.viewCreate)?.string(.rules))
    #expect(fix.has(.viewCreate, .popupPolicy, OWLPopupPolicy.block) && rules.allowLoopback)
    #expect(rules.allow == ["example.com"] && rules.blockPrivateAddresses)
    (fix.sent, fix.session.hostMinor) = ([], 0)
    view.renderer.commitText("x", replacementRange: nil)
    #expect(!fix.session.supportsBrowserUI && fix.sent.isEmpty)
    fix.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    let hist = #"{"index":1,"entries":[{"url":"https://a.example/"},{"url":"https://b.example/"}]}"#
    try fix.feed(.navigationHistory, wire().string(.JSON, hist))
    try fix.feed(.faviconURLChanged, wire().string(.JSON, #"["https://a.example/i.png"]"#))
    try fix.feed(.audioStateChanged, wire().bool(.audible, true).bool(.muted, false))
    view.setAudioMuted(true)
    view.reload(ignoringCache: true)
    #expect(view.navigationHistory?.currentIndex == 1 && view.isAudible)
    let muteOK = fix.last(.setAudioMuted)?.bool(.muted) == true
    #expect(view.faviconURLs.count == 1 && muteOK && fix.last(.reload)?.bool(.ignoreCache) == true)
    let extDir = URL(filePath: "/tmp/Extensions/one", directoryHint: .isDirectory)
    let ext = ProtocolFixture(testConfig { $0.extensionDirectories = [extDir] })
    let extPaths = try WireDecoder(ext.session.helloAck().bytes).string(.extensionPaths)
    ext.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR_EXTENSIONS) - 1
    let noExt = try WireDecoder(ext.session.helloAck().bytes).string(.extensionPaths)
    #expect(extPaths == #"["/tmp/Extensions/one"]"# && noExt == nil)
    let extURL = wire().string(.URL, "com-okta-authenticator:/c")
    try ext.feed(.externalProtocol, extURL.string(.origin, "https://example.com"))
    #expect(ext.recorder.external.first?.url.scheme == "com-okta-authenticator")
    let (cap, dView) = (AgentDragCapture(), ext.webView)
    dView.agentDragCapture = cap
    let drag = #"{"data":{"items":[{"mimeType":"text/plain","data":"s"}],"dragOperationsMask":1}}"#
    try ext.feed(.agentDragIntercepted, wire().string(.JSON, drag))
    let items = try #require(try cap.data()).fields["items"] as? [[String: String]]
    #expect(items?.first?["data"] == "s")
    cap.event = #"{"data":{"items":[],"dragOperationsMask":1,"files":["s"]}}"#
    #expect(throws: Err.self) { _ = try cap.data() }
    ext.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR_AGENT_DRAG) - 1
    await #expect(throws: Err.self) {
      _ = try await dView.agentDrag(from: .zero, to: .zero) { .zero }
    }
  }
  @Test func promptsDownloadsAuthMenusPopupsAndNoDelegate() throws {
    let (fix, https) = (ProtocolFixture(), try #require(URL(string: "https://a.example/x")))
    let dlgEnc = wire(7).raw(.dialogKind, OWLDialogKind.prompt).string(.message, "N?")
    let dlg: WebDialogRequest = try fix.feedPick(.jsDialog, dlgEnc)
    dlg.accept(text: "ans")
    let dRep = try #require(fix.last(.dialogReply))
    dlg.cancel()
    #expect(dRep.u64(.promptID) == 7 && dRep.bool(.accepted) && dRep.string(.text) == "ans")
    #expect(fix.webView.lastError == .promptFinished("prompt 7"))
    let bits = OWLPermission.camera.rawValue | OWLPermission.microphone.rawValue
    let pEnc = wire(3).u64(.permissions, bits)
    let perm: WebPermissionRequest = try fix.feedPick(.permissionRequest, pEnc)
    perm.allow()
    let permOK = fix.last(.permissionReply)?.u64(.permissions) == bits
    #expect(perm.permissions == [.camera, .microphone] && permOK)
    let types = #"[{"filter":"image/*","extensions":["png"],"description":""}]"#
    let fcEnc = wire(4).raw(.fileChooserMode, OWLFileChooserMode.openMultiple)
    let fc1: WebFileChooserRequest = try fix.feedPick(
      .fileChooser, fcEnc.string(.acceptTypes, types))
    fc1.choose([URL(filePath: "/tmp/a b.png")])
    let fcPaths = fix.last(.fileChooserReply)?.string(.paths)
    #expect(fc1.mode == .openMultiple && fcPaths == #"["/tmp/a b.png"]"#)
    try fix.feedPick(.fileChooser, wire(5), WebFileChooserRequest.self).choose([https])
    let fcBad = fix.last(.fileChooserReply)?.bool(.accepted) == false
    try fix.feed(.fileChooser, wire(6).string(.acceptTypes, "bad"))
    let fcErr = fix.webView.lastError != nil
    let dl1: WebDownloadRequest = try fix.feedPick(.downloadRequest, wire(9).u64(.downloadID, 42))
    let dl2: WebDownloadRequest = try fix.feedPick(.downloadRequest, wire(10).u64(.downloadID, 42))
    let file = try #require(dl2.save(to: URL(filePath: "/tmp/f.zip")))
    #expect(fcBad && fcErr && dl1.save(to: https) == nil)
    for (rec, tot, exp): (Int64, Int64, Double) in [(-50, 100, 0), (50, 100, 0.5), (.max, 1, 1)] {
      let upd = wire().u64(.downloadID, 42).i64(.receivedBytes, rec).i64(.totalBytes, tot)
      try fix.feed(.downloadUpdated, upd)
      #expect(file.fractionCompleted == exp)
    }
    try file.cancel()
    #expect(fix.has(.downloadControl, .downloadCommand, OWLDownloadCommand.cancel))
    let done = wire().u64(.downloadID, 42).raw(.downloadState, OWLDownloadState.complete)
    try fix.feed(.downloadUpdated, done)
    #expect(throws: Err.self) { try file.cancel() }
    let authEnc = wire(11).string(.host, "intranet").u64(.port, 443)
    try fix.feedPick(.authRequest, authEnc, WebAuthRequest.self).respond(
      username: "u", password: "p")
    let certEnc = wire(12).double(.certValidStart, .nan).bool(.overridable, false)
    let cert: WebCertificateErrorRequest = try fix.feedPick(.certificateError, certEnc)
    cert.proceed()
    #expect(fix.last(.authReply)?.string(.username) == "u" && fix.last(.certificateReply) == nil)
    try fix.feed(.colorChooser, wire(.max))
    try fix.feed(.promptCancelled, wire(.max).string(.reason, "nav"))
    let emptyP = fix.webView.pendingPrompts.isEmpty
    try fix.feedPick(.colorChooser, wire(1), WebColorRequest.self).choose("#GGGGGG")
    #expect(cert.isFinished && fix.recorder.cancelled.first?.1 == "nav" && emptyP)
    #expect(fix.last(.colorReply)?.bool(.accepted) == false)
    let sub = #"{"id":110,"kind":"check","label":"S","enabled":true,"checked":true}"#
    let items =
      #"[{"id":5,"kind":"submenu","label":"M","enabled":true,"checked":false,"items":[\#(sub)]}]"#
    let params =
      #"{"x":10,"y":20,"linkURL":"","sourceURL":"","pageURL":"https://example.com/","frameURL":"","selectionText":"","isEditable":false,"mediaType":0,"editFlags":0}"#
    let menuEnc = wire(6).string(.menuItems, items).string(.menuParams, params)
    try fix.feedPick(.contextMenu, menuEnc, WebContextMenu.self).select(commandID: 110)
    #expect(fix.last(.contextMenuReply)?.i64(.commandID) == 110)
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
    let comp = try #require(fix.last(.imeSetComposition))
    let drag = WebDragData(text: "hi", paths: ["/tmp/a"])
    view.renderer.dragEntered(drag, at: CGPoint(x: 3, y: 4), operations: [.copy])
    let decDrag = try decJSON(WebDragData.self, fix.last(.dragEnter)?.string(.dragData))
    let kept = view.lastError == .navigationBlocked(url: URL(string: badURL), reason: "priv")
    #expect(kept && comp.i64(.replaceStart) == 1 && comp.i64(.replaceEnd) == 4 && decDrag == drag)
    var events: [WebViewEvent] = []
    (view.uiDelegate, view.onEvent) = (nil, { events.append($0) })
    try fix.feed(.permissionRequest, wire(1).u64(.permissions, 1))
    let denied = fix.has(.permissionReply, .permissionResult, OWLPermissionResult.deny)
    #expect(denied && events.contains { tag($0) == "featureBlocked" })
  }
  @Test func wireFormatHostileInputsAndScripts() throws {
    let enc = wire().u64(.width, 42).i64(.errorCode, -3).double(.scale, 2.5).bool(.visible, true)
      .string(.URL, "https://example.com/é").bytes(.PNG, [0, 1, 2, 255])
    let dec = try WireDecoder(enc.bytes)
    #expect(dec.u64(.width) == 42 && dec.i64(.errorCode) == -3 && dec.double(.scale) == 2.5)
    #expect(dec.bool(.visible) && dec.string(.URL) == "https://example.com/é")
    #expect(dec.data(.PNG) == Data([0, 1, 2, 255]))
    #expect(wire().string(.URL, "ab").bytes == [21, 0, 5, 0, 2, 0, 0, 0, 97, 98])
    let unk: [UInt8] = [0xFF, 0x7F, 1, 0, 8, 0, 0, 0] + [UInt8](repeating: 9, count: 8)
    let skip = try WireDecoder(wire().u64(.width, 7).bytes + unk + wire().u64(.height, 8).bytes)
    #expect(skip.u64(.width) == 7 && skip.u64(.height) == 8)
    #expect(throws: Err.self) { try dec.require(dec.u64(.URL), .URL, in: .viewResize) }
    func hdr(_ fld: OWLField, _ typ: OWLFieldType, _ len: UInt32) -> [UInt8] {
      [UInt8(fld.rawValue & 0xFF), UInt8(fld.rawValue >> 8), typ.rawValue, 0]
        + [0, 8, 16, 24].map { UInt8((len >> $0) & 0xFF) }
    }
    for badRaw in [Array(enc.bytes.dropLast()), hdr(.URL, .string, .max) + [1, 2, 3]] {
      #expect(throws: Err.self) { try WireDecoder(badRaw) }
    }
    let bad =
      hdr(.width, .uInt64, 7) + [UInt8](repeating: 1, count: 7) + hdr(.errorCode, .int64, 0)
      + hdr(.visible, .bool, 2) + [1, 1] + hdr(.title, .string, 3) + [0xFF, 0xFE, 0xC0]
    let mal = try WireDecoder(bad)
    let rep = try WireDecoder(wire().u64(.width, 1).u64(.width, 2).bytes)
    let ext = try WireDecoder(
      wire().u64(.width, .max).i64(.errorCode, .min).double(.scale, .nan).bytes)
    #expect(mal.u64(.width) == nil && mal.i64(.errorCode) == nil && mal.string(.title) == nil)
    #expect(mal.bool(.visible, missing: true) && rep.u64(.width) == 2 && ext.u64(.width) == .max)
    #expect(ext.i64(.errorCode) == .min && ext.double(.scale)?.isNaN == true)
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
    #expect(fix.recorder.requested.count == 7 && main.url == nil && main.estimatedProgress.isNaN)
    #expect(main.compositionCharacterRects.isEmpty && main.statistics.framesPresented == 1)
    fix.session.handle(try rawIncoming(target: main.id, major: 0))
    try fix.feed(.viewClosed)
    try fix.feed(.titleChanged, wire().string(.title, "late"))
    #expect(fix.session.lastProtocolError != nil && main.status == .closed && main.title.isEmpty)
    let ents = #"[{"url":"https://a.example/"},{"url":"http://[bad"},{"url":"https://c.example/"}]"#
    let clamped = try NavHist.parse(json: #"{"index":9223372036854775807,"entries":\#(ents)}"#)
    #expect(clamped.entries.count == 2 && clamped.currentIndex == 1)
    #expect(throws: Err.self) { try NavHist.parse(json: #"{"index":1e300,"entries":[]}"#) }
    func eval(_ res: String) throws -> ScriptVal {
      try ScriptVal.fromEvaluateResult(json: #"{"result":\#(res)}"#)
    }
    let objVal = try eval(#"{"type":"object","value":{"a":[true,null,"x"]}}"#)
    let infVal = try eval(#"{"unserializableValue":"Infinity"}"#)
    #expect(objVal == .object(["a": .array([.bool(true), .null, .string("x")])]))
    #expect(infVal == .number(.infinity))
    #expect(DevToolsJSON.failureMessage(#"{"message":"no target"}"#) == "no target")
    let winErr = Err.unsupportedScriptResult("Window")
    #expect(throws: winErr) { try eval(#"{"type":"object","className":"Window"}"#) }
    let boom =
      #"{"result":{"type":"object"},"exceptionDetails":{"exception":{"description":"boom"}}}"#
    #expect(throws: Err.scriptFailed("boom")) { try ScriptVal.fromEvaluateResult(json: boom) }
    let nested = String(repeating: "[", count: 50_000) + String(repeating: "]", count: 50_000)
    for badJSON in ["", "1", "[]", "{", "\u{0}", #"{"result":{"value":\#(nested)}}"#] {
      #expect(throws: Err.self) { try ScriptVal.fromEvaluateResult(json: badJSON) }
    }
    let key = UnhandledKey(
      keyCode: 32, modifiers: [.command, .shift], character: 85, unmodifiedCharacter: 117)
    let evt = try #require(InputTranslator.unhandledKeyEvent(key, template: nil, windowNumber: 0))
    #expect(evt.type == .keyDown && evt.keyCode == 32 && evt.charactersIgnoringModifiers == "u")
  }
}
