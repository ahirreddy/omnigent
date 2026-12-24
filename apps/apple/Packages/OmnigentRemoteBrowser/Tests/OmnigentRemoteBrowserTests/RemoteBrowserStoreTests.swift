import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Synchronization
import Testing
import VideoToolbox

@testable import OmnigentRemoteBrowser

nonisolated struct LiveHost: Sendable {
  let server: String
  let sessionID: String
  let page: String
  static let current: Self? = {
    let env = ProcessInfo.processInfo.environment
    guard let server = env["OMNIGENT_E2E_SERVER_URL"],
      let sessionID = env["OMNIGENT_E2E_REMOTE_SESSION_ID"],
      let page = env["OMNIGENT_E2E_REMOTE_PAGE_URL"]
    else { return nil }
    return Self(server: server, sessionID: sessionID, page: page)
  }()
  @MainActor
  func withTab(
    using conn: any RemoteBrowserConnecting, url: String,
    _ body: (RemoteBrowserTab) async throws -> Void
  ) async throws {
    let tab = try await conn.createTab(sessionID: sessionID, url: url, profile: nil)
    func close() async throws {
      try await Task { try await conn.closeTab(sessionID: sessionID, tabID: tab.id) }.value
    }
    do { try await body(tab) } catch {
      do { try await close() } catch let err { Issue.record("close \(tab.id): \(err)") }
      throw error
    }
    try await close()
  }
}

private nonisolated final class E2EDecoder: RemoteBrowserListener {
  struct Sample {
    let time: ContinuousClock.Instant
    let key: Bool
    let green: Bool
    let red: Bool
    let light: Bool
    let text: Bool
  }
  struct Box {
    var params: H264ParameterSets?
    var fmt: CMVideoFormatDescription?
    var sess: VTDecompressionSession?
    var snap: RemoteBrowserSnapshot?
    var frames: [Sample] = []
    var hwReport: HardwareDecodeReport?
    var errors: [String] = []
    var closed = false
  }
  let state = Mutex(Box())
  var title: String { state.withLock { $0.snap?.nav?.title ?? "" } }
  func onState(snapshot: RemoteBrowserSnapshot) { state.withLock { $0.snap = snapshot } }
  func onVideo(frame: VideoFrame) {
    state.withLock { box in
      do { box.frames.append(try Self.decode(frame, &box)) } catch { box.errors.append("\(error)") }
    }
  }
  func onStill(still: StillImage) {}
  func onChromeFrame(frame: ChromeBrowserFrame) {}
  func onClosed(reason: RemoteTabClosedReason?) { state.withLock { $0.closed = true } }
  func onNotice(notice: RemoteBrowserNotice) {}
  func onClipboard(op operation: RemoteEditOp, text: String) {}
  @MainActor
  func waitFrame(after start: ContinuousClock.Instant, secs: Int, _ pred: (Sample) -> Bool)
    async throws
  {
    let ok = try await wait(secs, poll: .milliseconds(1)) {
      state.withLock { $0.frames.contains { $0.time > start && pred($0) } }
    }
    guard ok else { throw E2EError("no matching frame") }
  }
  private static func decode(_ frame: VideoFrame, _ box: inout Box) throws -> Sample {
    if frame.keyframe, let sets = frame.params, sets != box.params {
      let fmt = try H264SampleBuffers.formatDescription(sets)
      if let old = box.sess { VTDecompressionSessionInvalidate(old) }
      let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
      box.sess = try makeHardwareDecoder(fmt, attributes: attrs)
      box.fmt = fmt
      box.params = sets
      box.hwReport = HardwareDecodeReport.probe(fmt)
    }
    guard let fmt = box.fmt, let sess = box.sess else { throw E2EError("delta before key") }
    let sample = try H264SampleBuffers.sampleBuffer(
      avcc: frame.avcc, format: fmt, presentationMicroseconds: frame.ptsUs)
    let out = Mutex<Result<Sample, E2EError>?>(nil)
    let err = VTDecompressionSessionDecodeFrame(
      sess, sampleBuffer: sample, flags: [], infoFlagsOut: nil
    ) { status, _, buf, _, _ in
      guard status == noErr, let buf else {
        out.withLock { $0 = .failure(E2EError("decode \(status)")) }
        return
      }
      CVPixelBufferLockBaseAddress(buf, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
      let (wPix, hPix) = (CVPixelBufferGetWidth(buf), CVPixelBufferGetHeight(buf))
      let (row, scale) = (CVPixelBufferGetBytesPerRow(buf), Double(wPix) / 1280)
      let base = unsafe CVPixelBufferGetBaseAddress(buf)
      func rgb(_ cssX: Double, _ cssY: Double) -> [Int] {
        guard let base = unsafe base else { return [-1, -1, -1] }
        let off = min(hPix - 1, Int(cssY * scale)) * row + min(wPix - 1, Int(cssX * scale)) * 4
        let ptr = unsafe base.advanced(by: off).assumingMemoryBound(to: UInt8.self)
        return unsafe [Int(ptr[2]), Int(ptr[1]), Int(ptr[0])]
      }
      let boxPx = rgb(1050, 190)
      let bgPx = rgb(1150, 600)
      let text = stride(from: 54.0, through: 100, by: 1).contains {
        rgb($0, 70).allSatisfy { $0 < 80 }
      }
      let green = boxPx[1] > boxPx[0] + 60 && boxPx[1] > boxPx[2] + 30
      let red = boxPx[0] > boxPx[1] + 60 && boxPx[0] > boxPx[2] + 60
      let sample = Sample(
        time: .now, key: frame.keyframe, green: green, red: red,
        light: bgPx[0] > 230 && bgPx[1] > 230, text: text)
      out.withLock { $0 = .success(sample) }
    }
    guard err == noErr, let res = out.withLock({ $0 }) else { throw E2EError("DecodeFrame \(err)") }
    return try res.get()
  }
}

@MainActor
@Suite("Remote browser store, tabs, Chrome transport, settings, and E2E", .serialized)
struct RemoteBrowserStoreTests {
  nonisolated private func mouseIn(
    _ kind: MouseKind, _ cssX: Double, _ cssY: Double, btn: MouseButton? = nil, clicks: UInt8 = 0,
    mods: UInt32 = 0
  ) -> MouseInput {
    MouseInput(
      kind: kind, x: cssX, y: cssY, button: btn, clicks: clicks, modifiers: mods, dx: 0, dy: 0)
  }
  nonisolated private func keyIn(
    _ kind: KeyKind, _ key: String, _ text: String? = nil, code: UInt16? = nil
  )
    -> KeyInput
  {
    KeyInput(
      kind: kind, macKeyCode: code, hidUsage: nil, code: nil, key: key, text: text, modifiers: 0,
      repeat: false)
  }
  nonisolated private func imeIn(_ opKind: ImeOp, _ text: String? = nil) -> ImeInput {
    ImeInput(op: opKind, text: text, selection: nil, replacement: nil)
  }
  private func connectedCore(
    sockets: any WebSocketTransport = FakeWebSocketTransport(),
    info: String = #"{"single_user":true,"accounts_enabled":false}"#,
    url: String = "http://127.0.0.1:6767"
  ) async throws -> (ClientCore, FakeHttpTransport) {
    let res = "/v1/sessions/s/resources"
    let tab =
      #"{"id":"t","type":"browser","session_id":"s","name":"P","metadata":{"url":"https://example.com/"}}"#
    let http = FakeHttpTransport(routes: [
      "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth), "/v1/info": .json(info),
      "/v1/me": .json(#"{"user_id":"local"}"#),
      "/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
      "\(res)/browser_profiles": .json(#"{"data":[{"name":"work","running":true}]}"#),
      "\(res)/browsers": .json(tab), "\(res)/browsers/t": .json(#"{"deleted":true,"id":"t"}"#),
    ])
    let core = try makeTestCore(
      http: http, streams: FakeEventStreamTransport(), sockets: sockets,
      entropy: FixedEntropySource(), oidc: .none)
    guard case .connected = try await core.connect(serverUrl: url, expectedUserId: nil) else {
      throw E2EError("not connected")
    }
    return (core, http)
  }

  @Test func fixtureDriverVideoHistoryStillsAndResources() async throws {
    let host = FixtureRemoteBrowser(latency: .milliseconds(1))
    host.addTab(id: "btab_1", url: "https://example.com/")
    let store = RemoteBrowserStore(sessionID: "conv_a", tabID: "btab_1")
    let ren = RemoteVideoRenderer()
    store.renderer = ren
    store.attach(using: host, mode: .control, hostID: nil)
    #expect(try await wait { store.canSendInput && ren.framesEnqueued > 2 })
    store.send(mouseIn(.down, 10, 10, btn: .left, clicks: 1))
    #expect(try await wait { store.snapshot.cursor.keyword == "pointer" })
    store.requestStill(.thumbnail)
    #expect(try await wait { store.still?.jpeg.isEmpty == false })
    #expect(!store.submitAddress(" \n ") && store.submitAddress("omnigent.ai/docs"))
    #expect(
      try await wait {
        store.navigation.url == "https://omnigent.ai/docs" && store.navigation.canGoBack
      })
    store.navigate(.back)
    #expect(
      try await wait {
        store.navigation.url == "https://example.com/" && store.navigation.canGoForward
      })
    store.submitAddress("https://example.com/small")
    #expect(try await wait { ren.videoSize == CGSize(width: 640, height: 400) })
    store.releaseControl()
    #expect(try await wait { !store.canSendInput })
    store.takeControl()
    #expect(try await wait { store.canSendInput })
    store.detach()
    #expect(try await wait { store.snapshot.connection == .stopped })
    let gone = RemoteBrowserStore(
      sessionID: "conv_a", tabID: "btab_gone", lastURL: "https://example.com/l")
    gone.attach(using: host, mode: .control, hostID: nil)
    let ended = try await wait { gone.isEnded }
    #expect(ended && gone.lastURL == "https://example.com/l")
    let tab = try #require(
      await RemoteBrowserTabs(connector: host).open(
        sessionID: "conv_a", url: "https://example.com/", profile: "work"))
    #expect(try RemoteBrowserTabRecord(decoding: tab.record.encoded()) == tab.record)
    let dir = FileManager.default.temporaryDirectory.appending(
      path: "fix-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let bundle = try #require(Bundle(url: dir))
    #expect(throws: FixtureStreamError.missingResource(FixtureVideoStream.large)) {
      try FixtureVideoStream(named: FixtureVideoStream.large, in: bundle)
    }
    let badIdx =
      #"{"width":1,"height":1,"frames":[{"index":0,"offset":0,"length":9,"keyframe":true,"pts_us":0}]}"#
    for idx in ["not json", badIdx] {
      #expect(throws: FixtureStreamError.self) {
        try FixtureVideoStream(
          annexB: Data(), index: Data(idx.utf8), streamID: 1, formatChanged: false)
      }
    }
  }

  @Test func chromePicturesCompositionGatingNoticesAndLifecycle() async throws {
    let url = try #require(
      Bundle.module.url(forResource: "thumbnail_320x200", withExtension: "jpg"))
    let jpeg = try Data(contentsOf: url)
    let wrongDim = try await ChromePicture.decode(
      ChromeBrowserFrame(width: 320, height: 320, jpeg: jpeg))
    #expect(wrongDim == nil)
    await #expect(throws: ChromePicture.DecodeError.self) {
      try await ChromePicture.decode(
        ChromeBrowserFrame(width: 320, height: 200, jpeg: Data([0xff, 0xd8])))
    }
    let chrome = HostedStore(tabID: RemoteBrowserTabs.chromeTabID)
    await chrome.hostSends(HostedStore.snapshot())
    chrome.connector.listener?.onChromeFrame(
      frame: ChromeBrowserFrame(width: 160, height: 100, jpeg: jpeg))
    #expect(
      try await wait {
        chrome.store.picture?.image.width == 320 && chrome.store.picture?.viewport.width == 160
      })
    chrome.store.setVisible(false)
    #expect(chrome.store.picture == nil)
    for ime in [
      imeIn(.setComposition, "日"), imeIn(.finish), imeIn(.setComposition, "日"), imeIn(.cancel),
      imeIn(.finish),
    ] { chrome.store.send(ime) }
    let cDrv = chrome.connector.driver
    #expect(cDrv.ime.map(\.op) == [.commit] && cDrv.ime.map(\.text) == ["日"])
    chrome.finish()
    let pages = ChromeBrowserState(
      tabControls: true, selected: "a",
      pages: [
        ChromeBrowserPage(id: "a", title: "", url: "https://example.org/p"),
        ChromeBrowserPage(id: "b", title: "Other", url: "about:blank"),
      ])
    let menu = ChromePageCommand.menu(pages)
    #expect(
      menu.prefix(2).map(\.title) == ["example.org", "Other"]
        && menu.suffix(2).map(\.action) == [.new, .close(id: "a")])
    let hosted = HostedStore(lastURL: "https://saved/")
    defer { hosted.finish() }
    let (store, conn, drv) = (hosted.store, hosted.connector, hosted.connector.driver)
    for state in [
      HostedStore.snapshot(holder: nil), HostedStore.snapshot(holder: .other),
      HostedStore.snapshot(connection: .attached(mode: .view)),
      HostedStore.snapshot(connection: .connecting),
    ] {
      await hosted.hostSends(state)
      store.send(mouseIn(.move, 1, 2))
      store.selectAll()
      #expect(!store.canSendInput)
    }
    #expect(!drv.log.contains("mouse") && !drv.log.contains { $0.hasPrefix("edit") })
    await hosted.hostSends(HostedStore.snapshot(url: nil, edit: true))
    #expect(store.canSendInput && store.canEdit && store.navigation.url == "https://saved/")
    store.send(mouseIn(.move, 1, 2))
    store.send(keyIn(.char, "a", "a"))
    store.send(imeIn(.cancel))
    store.send(
      TouchInput(kind: .cancel, id: 1, x: 0, y: 0, radius: nil, pressure: nil, modifiers: 0))
    #expect(drv.log.suffix(4) == ["mouse", "key", "ime", "touch"])
    drv.fail(
      with: CoreError.RemoteBrowser(kind: .invalidUrl, message: "Bad URL", requiresSignIn: false))
    store.navigate(.back)
    #expect(store.notice == "Bad URL")
    drv.fail(with: nil)
    conn.listener?.onNotice(notice: RemoteBrowserNotice(message: "quiet", userFacing: false))
    conn.listener?.onNotice(notice: RemoteBrowserNotice(message: "loud", userFacing: true))
    #expect(try await wait { store.notice == "loud" })
    let board = try #require(store.pasteboard as? MemoryPasteboard)
    store.cut()
    conn.listener?.onClipboard(op: .copy, text: "from-remote")
    let copied = try await wait { board.text == "from-remote" }
    #expect(copied && drv.log.contains("edit cut "))
    let ren = RemoteVideoRenderer()
    store.renderer = ren
    ren.requestKeyframe(.gap)
    store.setVisible(false)
    store.setVisible(true)
    #expect(
      drv.log.suffix(4) == ["keyframe gap", "visible false", "visible true", "keyframe flush"])
    store.detach()
    #expect(drv.log.last == "stop")
  }

  @Test func tabsRegistryAndStreamSettings() async throws {
    for id in [RemoteBrowserTabs.chromeTabID, RemoteBrowserTabs.sandboxTabID] {
      let conn = RecordingConnector()
      let tabs = RemoteBrowserTabs(connector: conn)
      tabs.backend = .chrome
      await tabs.loadProfiles(sessionID: "s")
      let store = tabs.store(sessionID: "s", tabID: id, record: nil)
      tabs.attach(store, mode: .control, hostID: nil)
      #expect(tabs.profiles.isEmpty && store.isChrome && store.viewportMode == .fitWindow)
      try await tabs.close(sessionID: "s", tabID: id)
      #expect(tabs.existingStore(sessionID: "s", tabID: id) == nil && conn.closedTabs.isEmpty)
    }
    let conn = RecordingConnector()
    let tabs = RemoteBrowserTabs(connector: conn)
    await tabs.loadProfiles(sessionID: "s")
    #expect(tabs.profiles["s"]?.map(\.name) == ["work"] && tabs.lastError == nil)
    conn.fail(
      with: CoreError.RemoteBrowser(kind: .runnerUnavailable, message: "503", requiresSignIn: false)
    )
    let badOpen = await tabs.open(sessionID: "s", url: "::", profile: nil)
    #expect(tabs.lastError?.contains("Can’t reach") == true && badOpen == nil)
    conn.fail(with: nil)
    let opened = try #require(
      await tabs.open(sessionID: "s", url: "https://example.com/", profile: "work"))
    let first = tabs.store(sessionID: "s", tabID: "a", record: nil)
    #expect(
      opened.tab.url == "https://example.com/"
        && tabs.store(sessionID: "s", tabID: "a", record: nil) === first)
    tabs.attach(first, mode: .control, hostID: nil)
    tabs.attach(tabs.store(sessionID: "s", tabID: "b", record: nil), mode: .view, hostID: nil)
    tabs.detach(sessionID: "s", tabID: "a")
    tabs.detachAll()
    _ = tabs.store(sessionID: "s", tabID: "c", record: nil)
    try await tabs.close(sessionID: "s", tabID: "c")
    #expect(tabs.existingStore(sessionID: "s", tabID: "b") == nil && conn.closedTabs == ["c"])
    let hosted = HostedStore()
    defer { hosted.finish() }
    var state = HostedStore.snapshot()
    state.settings = RemoteBrowserSettings(maxFps: 15, quality: .medium, scale: 1, codec: .auto)
    state.codecs = ["h264", "jpeg"]
    await hosted.hostSends(state)
    let (store, drv) = (hosted.store, hosted.connector.driver)
    func check(_ change: RemoteStreamChange, _ edit: (inout RemoteBrowserSettings) -> Void) async {
      store.changeStream(change)
      #expect(store.pendingStreamChange == change)
      if var settings = state.settings {
        edit(&settings)
        state.settings = settings
      }
      await hosted.hostSends(state)
      #expect(store.pendingStreamChange == nil && change.matches(store.liveStreamSettings))
    }
    await check(.frameRate(60)) { $0.maxFps = 60 }
    await check(.quality(.high)) { $0.quality = .high }
    await check(.scale(0.5)) { $0.scale = 0.5 }
    await check(.codec(.jpeg)) { $0.codec = .jpeg }
    #expect(
      drv.settings.map(\.maxFps) == [60, nil, nil, nil]
        && drv.settings.map(\.codec) == [nil, nil, nil, .jpeg])
    store.inspectStream(true)
    store.inspectStream(true)
    store.inspectStream(false)
    #expect(drv.settings.last?.stats == true)
    store.inspectStream(false)
    #expect(drv.settings.last?.stats == false)
    state.codecs = ["jpeg", "future"]
    await hosted.hostSends(state)
    store.changeStream(.codec(.h264))
    #expect(store.snapshot.offeredCodecs == [.auto, .jpeg] && store.pendingStreamChange == nil)
    store.changeStream(.codec(.jpeg))
    hosted.connector.listener?.onNotice(
      notice: RemoteBrowserNotice(message: "Codec unavailable", userFacing: true))
    await letTasksRun()
    #expect(store.notice == "Codec unavailable" && store.pendingStreamChange == nil)
  }

  @Test func coreConnectorChromeTransportAndRestCalls() async throws {
    let sockets = FakeWebSocketTransport()
    let info = #"{"single_user":true,"accounts_enabled":false,"features":{"chrome_browser":true}}"#
    let (chromeCore, _) = try await connectedCore(sockets: sockets, info: info)
    let backend = try await chromeCore.remoteBrowserBackend()
    #expect(backend == .chrome)
    let store = RemoteBrowserStore(sessionID: "s", tabID: RemoteBrowserTabs.chromeTabID)
    let ren = RemoteVideoRenderer()
    var width: Int?
    ren.showPicture = { img, _ in width = img?.width }
    store.renderer = ren
    store.attach(using: CoreRemoteBrowserConnector(core: chromeCore), mode: .control, hostID: nil)
    defer { store.detach() }
    let path = "/v1/sessions/s/resources/chrome_browser/attach"
    try #require(
      try await wait(5) { sockets.openedSockets.contains { $0.request.url.hasSuffix(path) } })
    let sock = try #require(sockets.openedSockets.first { $0.request.url.hasSuffix(path) })
    sock.sink.opened()
    sock.sink.message(message: .text(text: #"{"type":"state","title":"Example","tab_id":"one"}"#))
    sock.sink.message(message: .text(text: #"{"type":"ready","read_only":false}"#))
    let thumb = try #require(
      Bundle.module.url(forResource: "thumbnail_320x200", withExtension: "jpg"))
    let hdr = Data(#"{"seq":7,"width":320,"height":200}"#.utf8)
    let bin = try Data([0, 0, 0, UInt8(hdr.count)]) + hdr + Data(contentsOf: thumb)
    sock.sink.message(message: .binary(bytes: bin))
    try #require(try await wait(5) { width == 320 && !sock.handle.sentTexts.isEmpty })
    let firstText = try #require(sock.handle.sentTexts.first)
    let ack = try #require(
      try JSONSerialization.jsonObject(with: Data(firstText.utf8)) as? [String: Any])
    #expect(
      store.navigation.title == "Example" && store.canSendInput
        && ack["type"] as? String == "frame_ack")
    store.setVisible(false)
    #expect(try await wait(5) { !sock.handle.closes.isEmpty })
    store.setVisible(true)
    #expect(
      try await wait(5) { sockets.openedSockets.count { $0.request.url.hasSuffix(path) } == 2 })
    await #expect(throws: CoreError.self) {
      try await CoreRemoteBrowserConnector(core: try makeTestCore()).profiles(sessionID: "s")
    }
    let (restCore, http) = try await connectedCore()
    let rest = CoreRemoteBrowserConnector(core: restCore)
    await #expect(throws: CoreError.self) { try await rest.profiles(sessionID: "missing") }
    let names = try await rest.profiles(sessionID: "s").map(\.name)
    let created = try await rest.createTab(sessionID: "s", url: nil, profile: nil)
    try await rest.closeTab(sessionID: "s", tabID: "t")
    #expect(names == ["work"] && created.id == "t" && http.requests.last?.method == "DELETE")
  }

  @Test func loopbackReconnectBackoffAndTabCleanup() async throws {
    let server = try await MockWebSocketServer.start()
    defer { server.stop() }
    let (core, _) = try await connectedCore(
      sockets: URLSessionWebSocketTransport(), url: "http://127.0.0.1:\(server.port)")
    defer { core.shutdown() }
    let evts = RecordingBrowserListener()
    let drv = core.remoteBrowserAttach(
      sessionId: "session", tabId: "btab_7f3a9c2e", mode: .control, hostId: nil, listener: evts)
    drv.start()
    defer { drv.stop() }
    let dir = SharedFixtures.directory
    let hello = try String(
      contentsOf: dir.appending(path: "messages/host_to_client/hello.json"), encoding: .utf8)
    let idr = try Data(contentsOf: dir.appending(path: "binary_frames/h264_idr.bin"))
    func hellos() -> Int { server.receivedTexts.count { $0.contains(#""type":"hello""#) } }
    try #require(try await wait(5) { hellos() == 1 })
    try await server.sendText(hello)
    try await server.sendBinary(idr)
    try #require(try await wait(5) { evts.keyframeStreams == [7] })
    var prevDelay: UInt64 = 0
    for fail in 1...2 {
      let dropped = ContinuousClock.now
      if fail == 1 {
        try await server.sendClose(code: 1012, reason: "host restarting")
      } else {
        server.disconnectClients()
      }
      try #require(try await wait(5) { hellos() == fail + 1 })
      let delay = try #require(evts.retryDelay(after: UInt32(fail)))
      #expect(delay > prevDelay && ContinuousClock.now - dropped >= .milliseconds(delay))
      prevDelay = delay
    }
    try await server.sendText(hello)
    try await server.sendBinary(idr)
    let rejoined = try await wait(5) {
      evts.lastState?.connection == .attached(mode: .control) && evts.keyframeStreams == [7, 7]
    }
    #expect(rejoined && evts.noticeMessages.isEmpty)
    try await server.sendClose(code: 4404, reason: "tab_closed")
    try #require(
      try await wait(5) { if case .closed = evts.lastState?.connection { true } else { false } })
  }

  @Test(.enabled(if: LiveHost.current != nil)) func liveHostEndToEnd() async throws {
    let live = try #require(LiveHost.current)
    let core = try makeTestCore()
    defer { core.shutdown() }
    guard case .connected = try await core.connect(serverUrl: live.server, expectedUserId: nil)
    else { throw E2EError("not connected") }
    var closing: (E2EDecoder, RemoteBrowserDriver)?
    defer { closing?.1.stop() }
    try await live.withTab(using: CoreRemoteBrowserConnector(core: core), url: live.page) { tab in
      let lst = E2EDecoder()
      let drv = core.remoteBrowserAttach(
        sessionId: live.sessionID, tabId: tab.id, mode: .control, hostId: nil, listener: lst)
      drv.start()
      defer { drv.stop() }
      func click(_ cssX: Double, _ cssY: Double) throws {
        let down = mouseIn(
          .down, cssX, cssY, btn: .left, clicks: 1, mods: RemoteModifiers.leftButton.rawValue)
        try drv.mouse(input: down)
        try drv.mouse(input: mouseIn(.up, cssX, cssY, btn: .left, clicks: 1))
      }
      try #require(try await wait(30) { lst.title == "RB test page" })
      try await lst.waitFrame(after: .now - .seconds(60), secs: 20) { $0.green && $0.light }
      let hwReport = try #require(lst.state.withLock { $0.hwReport })
      #expect(hwReport.usingHardware)
      drv.takeControl()
      #expect(try await wait(10) { lst.state.withLock { $0.snap?.control?.holder == .this } })
      let wasRed = try #require(lst.state.withLock { $0.frames.last }).red
      let clickAt = ContinuousClock.now
      try click(1050, 190)
      try await lst.waitFrame(after: clickAt, secs: 5) { $0.red != wasRed }
      try click(300, 70)
      let typeAt = ContinuousClock.now
      for (char, code) in zip("hello", [UInt16(4), 14, 37, 37, 31]) {
        for (kind, txt) in [
          (KeyKind.rawKeyDown, String?.none), (.char, String(char)), (.keyUp, nil),
        ] { try drv.key(input: keyIn(kind, String(char), txt, code: code)) }
      }
      #expect(try await wait(10) { lst.title == "RB test page | typed:hello" })
      try await lst.waitFrame(after: typeAt, secs: 5) { $0.text }
      try click(150, 207)
      #expect(try await wait(10) { lst.title == "RB second page" })
      try drv.nav(op: .back, url: nil)
      #expect(try await wait(10) { lst.title.hasPrefix("RB test page") })
      drv.releaseControl()
      #expect(try await wait(10) { lst.state.withLock { $0.snap?.control?.owner == .agent } })
      #expect(lst.state.withLock { $0.errors.isEmpty })
      drv.stop()
      let again = E2EDecoder()
      let againDrv = core.remoteBrowserAttach(
        sessionId: live.sessionID, tabId: tab.id, mode: .control, hostId: nil, listener: again)
      againDrv.start()
      closing = (again, againDrv)
      #expect(try await wait(20) { again.state.withLock { $0.frames.first?.key == true } })
    }
    #expect(try await wait(20) { closing?.0.state.withLock { $0.closed } == true })
  }
}
