import AppKit
import CoreGraphics
import Foundation
import OWLProtocol
import OmnigentViewTesting
import Testing

@testable import OmnigentWebLayer

/// A view in a session that records what it would send to a 1.x host.
@MainActor
final class ProtocolFixture {
  let session: Session
  let webView: WebView
  let recorder = RecordingUIDelegate()
  var sent: [SentMessage] = []

  struct SentMessage {
    let kind: OWLMessageKind
    let target: UInt64
    let fields: WireDecoder
  }

  init(
    configuration: SessionConfiguration = SessionConfiguration(
      hostAppURL: URL(fileURLWithPath: "/nonexistent/Omnigent Web Host.app"),
      rootCacheURL: FileManager.default.temporaryDirectory)
  ) {
    SystemSideEffects.install()
    session = Session(configuration: configuration)
    webView = session.profile(identifier: "tests", persistence: .ephemeral).makeWebView()
    webView.status = .live
    webView.uiDelegate = recorder
    session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    session.state = .ready(
      HostInfo(
        pid: 1, cefVersion: "test", chromiumVersion: "test", protocolVersion: "1.1",
        renderMode: .ioSurface, spawnDuration: .zero, helloDuration: .zero, readyDuration: .zero,
        hostInitMilliseconds: 0))
    session.outgoingTap = { [weak self] kind, target, fields in
      self?.sent.append(SentMessage(kind: kind, target: target, fields: fields))
    }
  }

  func receive(_ kind: OWLMessageKind, target: UInt64? = nil, _ fields: WireEncoder) throws {
    let message = IncomingMessage(
      kindValue: kind.rawValue, request: 0, target: target ?? webView.id,
      protocolMajor: UInt16(OWL_PROTOCOL_MAJOR), fields: try WireDecoder(fields.bytes), port: nil)
    session.handle(message)
  }

  func last(_ kind: OWLMessageKind) -> WireDecoder? {
    sent.last { $0.kind == kind }?.fields
  }
}

@MainActor
final class RecordingUIDelegate: WebViewUIDelegate {
  var requested: [WebPrompt] = []
  var cancelled: [(WebPrompt, String)] = []
  var opened: [WebPopup] = []
  var blocked: [WebBlockedPopup] = []

  func webView(_ webView: WebView, didRequest prompt: WebPrompt) { requested.append(prompt) }
  func webView(_ webView: WebView, didCancel prompt: WebPrompt, reason: String) {
    cancelled.append((prompt, reason))
  }
  func webView(_ webView: WebView, didOpen popup: WebPopup) { opened.append(popup) }
  func webView(_ webView: WebView, didBlock popup: WebBlockedPopup) { blocked.append(popup) }
}

@MainActor
final class ExternalURLRecorder: WebViewUIDelegate {
  var external: [WebExternalURLRequest] = []

  func webView(_ webView: WebView, didRequest prompt: WebPrompt) {}
  func webView(_ webView: WebView, didCancel prompt: WebPrompt, reason: String) {}
  func webView(_ webView: WebView, didOpen popup: WebPopup) {}
  func webView(_ webView: WebView, didBlock popup: WebBlockedPopup) {}
  func webView(_ webView: WebView, wantsToOpenExternally request: WebExternalURLRequest) {
    external.append(request)
  }
}

@MainActor
@Suite("OWL browser protocol")
struct BrowserProtocolTests {
  @Test func versionNegotiationAndViewCreatePolicies() throws {
    #expect(OWL_PROTOCOL_MAJOR == 1 && OWL_PROTOCOL_MINOR == 7)
    let fixture = ProtocolFixture()
    #expect(try WireDecoder(fixture.session.helloAck().bytes).u64(.protocolMinor) == 7)
    #expect(fixture.session.supportsBrowserUI)

    fixture.webView.status = .waitingForHost
    fixture.webView.popupPolicy = .block
    fixture.webView.navigationRules = WebNavigationRules(
      allow: ["example.com"], allowLoopback: true)
    fixture.webView.hostReady()
    let create = try #require(fixture.last(.viewCreate))
    #expect(create.u64(.popupPolicy) == OWLPopupPolicy.block.rawValue)
    let rules = try JSONDecoder().decode(
      WebNavigationRules.self, from: Data(try #require(create.string(.rules)).utf8))
    #expect(rules.allow == ["example.com"] && rules.blockPrivateAddresses && rules.allowLoopback)

    fixture.sent.removeAll()
    fixture.session.hostMinor = 0
    #expect(!fixture.session.supportsBrowserUI)
    fixture.webView.renderer.commitText("x", replacementRange: nil)
    #expect(fixture.sent.isEmpty)
  }

  @Test func dialogPermissionAndFileChooserPromptsRoundTrip() throws {
    let fixture = ProtocolFixture()
    try fixture.receive(
      .jsDialog,
      WireEncoder().u64(.promptID, 7).u64(.dialogKind, OWLDialogKind.prompt.rawValue)
        .string(.origin, "https://example.com").string(.message, "Name?").string(.defaultText, "owl"))
    guard case .dialog(let dialog)? = fixture.recorder.requested.last else {
      Issue.record("no dialog")
      return
    }
    dialog.accept(text: "answer")
    let dialogReply = try #require(fixture.last(.dialogReply))
    #expect(dialogReply.u64(.promptID) == 7 && dialogReply.bool(.accepted))
    #expect(dialogReply.string(.text) == "answer")
    dialog.cancel()
    #expect(fixture.webView.lastError == .promptFinished("prompt 7"))

    let bits = OWLPermission.camera.rawValue | OWLPermission.microphone.rawValue
    try fixture.receive(
      .permissionRequest,
      WireEncoder().u64(.promptID, 3).string(.origin, "https://meet.example").u64(.permissions, bits))
    guard case .permission(let perm)? = fixture.recorder.requested.last else {
      Issue.record("no permission")
      return
    }
    #expect(perm.permissions == [.camera, .microphone])
    perm.allow()
    #expect(fixture.last(.permissionReply)?.u64(.permissions) == bits)

    try fixture.receive(
      .fileChooser,
      WireEncoder().u64(.promptID, 4).u64(.fileChooserMode, OWLFileChooserMode.openMultiple.rawValue)
        .string(.acceptTypes, #"[{"filter":"image/*","extensions":["png"],"description":""}]"#))
    guard case .fileChooser(let chooser)? = fixture.recorder.requested.last else {
      Issue.record("no chooser")
      return
    }
    #expect(chooser.mode == .openMultiple && chooser.acceptTypes.first?.extensions == ["png"])
    chooser.choose([URL(fileURLWithPath: "/tmp/a b.png")])
    #expect(fixture.last(.fileChooserReply)?.string(.paths) == #"["/tmp/a b.png"]"#)

    try fixture.receive(
      .fileChooser, WireEncoder().u64(.promptID, 5).string(.acceptTypes, "not json"))
    guard case .channelFailed(let message)? = fixture.webView.lastError else {
      Issue.record("expected channelFailed")
      return
    }
    #expect(message.contains("AcceptTypes"))
  }

  @Test func downloadsAuthCertsWithdrawalAndDelegateAbsence() throws {
    let fixture = ProtocolFixture()
    try fixture.receive(
      .downloadRequest,
      WireEncoder().u64(.promptID, 9).u64(.downloadID, 42).string(.URL, "https://x.test/f.zip")
        .i64(.totalBytes, 100))
    guard case .download(let request)? = fixture.recorder.requested.last else {
      Issue.record("no download")
      return
    }
    let download = try #require(request.save(to: URL(fileURLWithPath: "/tmp/f.zip")))
    try fixture.receive(
      .downloadUpdated,
      WireEncoder().u64(.downloadID, 42).i64(.receivedBytes, 50).i64(.totalBytes, 100)
        .u64(.downloadState, OWLDownloadState.inProgress.rawValue))
    #expect(download.fractionCompleted == 0.5)
    try download.cancel()
    #expect(fixture.last(.downloadControl)?.u64(.downloadCommand) == OWLDownloadCommand.cancel.rawValue)
    try fixture.receive(
      .downloadUpdated,
      WireEncoder().u64(.downloadID, 42).u64(.downloadState, OWLDownloadState.complete.rawValue))
    #expect(throws: WebLayerError.self) { try download.cancel() }

    try fixture.receive(
      .authRequest,
      WireEncoder().u64(.promptID, 11).string(.host, "intranet").u64(.port, 443).string(.realm, "Corp"))
    guard case .authentication(let auth)? = fixture.recorder.requested.last else {
      Issue.record("no auth")
      return
    }
    auth.respond(username: "u", password: "p")
    #expect(fixture.last(.authReply)?.string(.username) == "u")

    try fixture.receive(.jsDialog, WireEncoder().u64(.promptID, 2))
    try fixture.receive(.promptCancelled, WireEncoder().u64(.promptID, 2).string(.reason, "nav"))
    #expect(fixture.recorder.cancelled.first?.1 == "nav" && fixture.webView.pendingPrompts.isEmpty)

    fixture.webView.uiDelegate = nil
    var events: [WebViewEvent] = []
    fixture.webView.onEvent = { events.append($0) }
    try fixture.receive(.permissionRequest, WireEncoder().u64(.promptID, 1).u64(.permissions, 1))
    #expect(fixture.last(.permissionReply)?.u64(.permissionResult) == OWLPermissionResult.deny.rawValue)
    #expect(events.contains { if case .featureBlocked = $0 { true } else { false } })
  }

  @Test func contextMenuPopupsNavigationBlocksIMEAndDragProtocol() throws {
    let fixture = ProtocolFixture()
    let items = #"""
      [{"id":100,"kind":"command","label":"Back","enabled":false,"checked":false},
       {"id":5,"kind":"submenu","label":"More","enabled":true,"checked":false,
        "items":[{"id":110,"kind":"check","label":"Spell","enabled":true,"checked":true}]}]
      """#
    let params = #"""
      {"x":10,"y":20,"linkURL":"https://l.test/","sourceURL":"","pageURL":"https://p.test/",
       "frameURL":"","selectionText":"","isEditable":false,"mediaType":0,"editFlags":0}
      """#
    try fixture.receive(
      .contextMenu,
      WireEncoder().u64(.promptID, 6).double(.X, 10).double(.Y, 20).string(.menuItems, items)
        .string(.menuParams, params))
    guard case .contextMenu(let menu)? = fixture.recorder.requested.last else {
      Issue.record("no menu")
      return
    }
    menu.select(commandID: 110)
    #expect(fixture.last(.contextMenuReply)?.i64(.commandID) == 110)

    let popupID: UInt64 = 1 << 48
    try fixture.receive(
      .popupCreated, target: popupID,
      WireEncoder().u64(.openerID, fixture.webView.id).string(.URL, "https://child.test/")
        .u64(.disposition, OWLDisposition.popup.rawValue).double(.width, 400).double(.height, 300))
    let popup = try #require(fixture.recorder.opened.first)
    #expect(popup.webView.id == popupID && popup.opener === fixture.webView)
    try fixture.receive(.popupCreated, target: popupID + 1, WireEncoder().u64(.openerID, 999))
    #expect(fixture.sent.last?.kind == .viewClose && fixture.sent.last?.target == popupID + 1)

    try fixture.receive(
      .navigationBlocked, WireEncoder().string(.URL, "http://10.0.0.1/").string(.reason, "private"))
    try fixture.receive(
      .loadError, WireEncoder().i64(.errorCode, -3).string(.URL, "http://10.0.0.1/"))
    guard case .navigationBlocked(_, let reason)? = fixture.webView.lastError else {
      Issue.record("abort replaced navigationBlocked")
      return
    }
    #expect(reason == "private")

    fixture.webView.renderer.setComposition(
      "日本", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: 1, length: 3))
    let composition = try #require(fixture.last(.imeSetComposition))
    #expect(composition.i64(.replaceStart) == 1 && composition.i64(.replaceEnd) == 4)
    try fixture.webView.renderer.agentInsertText("typed")
    #expect(fixture.last(.imeCommitText)?.bool(.agentInput) == true)

    fixture.webView.renderer.dragEntered(
      WebDragData(text: "hi", paths: ["/tmp/a"]), at: CGPoint(x: 3, y: 4), operations: [.copy])
    let enter = try #require(fixture.last(.dragEnter))
    let decoded = try JSONDecoder().decode(
      WebDragData.self, from: Data(try #require(enter.string(.dragData)).utf8))
    #expect(decoded == WebDragData(text: "hi", paths: ["/tmp/a"]))
  }

  @Test func browsingStateExtensionsSignInAndAgentDrag() async throws {
    let fixture = ProtocolFixture()
    try fixture.receive(
      .navigationHistory,
      WireEncoder().string(
        .JSON,
        #"{"index":1,"entries":[{"url":"https://a.example/","title":"A"},{"url":"https://b.example/","title":"B"}]}"#
      ))
    #expect(fixture.webView.navigationHistory?.currentIndex == 1)
    try fixture.receive(
      .faviconURLChanged, WireEncoder().string(.JSON, #"["https://a.example/icon.png"]"#))
    try fixture.receive(.audioStateChanged, WireEncoder().bool(.audible, true).bool(.muted, false))
    #expect(fixture.webView.faviconURLs.count == 1 && fixture.webView.isAudible)

    fixture.webView.setAudioMuted(true)
    fixture.webView.reload(ignoringCache: true)
    #expect(fixture.last(.setAudioMuted)?.bool(.muted) == true)
    #expect(fixture.last(.reload)?.bool(.ignoreCache) == true)
    fixture.session.hostMinor = 1
    fixture.sent.removeAll()
    fixture.webView.sendMuted()
    #expect(fixture.sent.isEmpty)

    var config = SessionConfiguration(
      hostAppURL: URL(fileURLWithPath: "/nonexistent/Omnigent Web Host.app"),
      rootCacheURL: FileManager.default.temporaryDirectory)
    config.extensionDirectories = [URL(fileURLWithPath: "/tmp/Extensions/one", isDirectory: true)]
    let extFixture = ProtocolFixture(configuration: config)
    #expect(
      try WireDecoder(extFixture.session.helloAck().bytes).string(.extensionPaths)
        == #"["/tmp/Extensions/one"]"#)
    extFixture.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR_EXTENSIONS) - 1
    #expect(try WireDecoder(extFixture.session.helloAck().bytes).string(.extensionPaths) == nil)

    let extRecorder = ExternalURLRecorder()
    extFixture.webView.uiDelegate = extRecorder
    try extFixture.receive(
      .externalProtocol,
      WireEncoder().string(.URL, "com-okta-authenticator:/challenge")
        .string(.origin, "https://example.okta.com/signin"))
    #expect(extRecorder.external.first?.url.scheme == "com-okta-authenticator")

    let capture = AgentDragCapture()
    extFixture.webView.agentDragCapture = capture
    let dragEvent =
      #"{"data":{"items":[{"mimeType":"text/plain","data":"sample"}],"dragOperationsMask":1}}"#
    try extFixture.receive(.agentDragIntercepted, WireEncoder().string(.JSON, dragEvent))
    let accepted = try #require(try capture.data())
    #expect((accepted.fields["items"] as? [[String: String]])?.first?["data"] == "sample")
    capture.event = #"{"data":{"items":[],"dragOperationsMask":1,"files":["sample"]}}"#
    #expect(throws: WebLayerError.self) { _ = try capture.data() }

    extFixture.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR_AGENT_DRAG) - 1
    await #expect(throws: WebLayerError.self) {
      _ = try await extFixture.webView.agentDrag(from: .zero, to: .zero) { .zero }
    }
  }
}
