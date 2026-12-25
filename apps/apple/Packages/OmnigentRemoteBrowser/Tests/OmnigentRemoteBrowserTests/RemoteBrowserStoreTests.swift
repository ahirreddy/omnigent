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

private typealias RBStore = RemoteBrowserStore
private typealias RBTabs = RemoteBrowserTabs
private typealias RBConn = CoreRemoteBrowserConnector
private typealias RBSet = RemoteBrowserSettings
private typealias RBNot = RemoteBrowserNotice
private typealias CFrame = ChromeBrowserFrame
private typealias FixStr = FixtureVideoStream

nonisolated struct LiveHost: Sendable {
  let server: String
  let sessionID: String
  let page: String
  static let current: Self? = {
    let env = ProcessInfo.processInfo.environment
    guard let srv = env["OMNIGENT_E2E_SERVER_URL"],
      let sid = env["OMNIGENT_E2E_REMOTE_SESSION_ID"],
      let url = env["OMNIGENT_E2E_REMOTE_PAGE_URL"]
    else { return nil }
    return Self(server: srv, sessionID: sid, page: url)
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
  var title: String { read { $0.snap?.nav?.title ?? "" } }
  func read<Val: Sendable>(_ get: (Box) -> Val) -> Val { state.withLock { get($0) } }
  func onState(snapshot: RemoteBrowserSnapshot) { state.withLock { $0.snap = snapshot } }
  func onVideo(frame: VideoFrame) {
    state.withLock { box in
      do { box.frames.append(try Self.decode(frame, &box)) } catch { box.errors.append("\(error)") }
    }
  }
  func onStill(still: StillImage) {}
  func onChromeFrame(frame: CFrame) {}
  func onClosed(reason: RemoteTabClosedReason?) { state.withLock { $0.closed = true } }
  func onNotice(notice: RBNot) {}
  func onClipboard(op operation: RemoteEditOp, text: String) {}
  @MainActor
  func waitFrame(after start: ContinuousClock.Instant, secs: Int, _ pred: (Sample) -> Bool)
    async throws
  {
    let ok = try await wait(secs, step: 1) {
      read { $0.frames.contains { $0.time > start && pred($0) } }
    }
    guard ok else { throw E2EError("no matching frame") }
  }
  private static func decode(_ frame: VideoFrame, _ box: inout Box) throws -> Sample {
    if frame.keyframe, let sets = frame.params, sets != box.params {
      let fmt = try H264SampleBuffers.formatDescription(sets)
      if let old = box.sess { VTDecompressionSessionInvalidate(old) }
      let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
      box.sess = try makeHardwareDecoder(fmt, attributes: attrs)
      (box.fmt, box.params, box.hwReport) = (fmt, sets, HardwareDecodeReport.probe(fmt))
    }
    guard let fmt = box.fmt, let sess = box.sess else { throw E2EError("delta before key") }
    let smp = try H264SampleBuffers.sampleBuffer(
      avcc: frame.avcc, format: fmt, presentationMicroseconds: frame.ptsUs)
    let out = Mutex<Result<Sample, E2EError>?>(nil)
    let err = VTDecompressionSessionDecodeFrame(
      sess, sampleBuffer: smp, flags: [], infoFlagsOut: nil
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
      let (boxPx, bgPx) = (rgb(1050, 190), rgb(1150, 600))
      let text = stride(from: 54.0, through: 100, by: 1).contains {
        rgb($0, 70).allSatisfy { $0 < 80 }
      }
      let green = boxPx[1] > boxPx[0] + 60 && boxPx[1] > boxPx[2] + 30
      let red = boxPx[0] > boxPx[1] + 60 && boxPx[0] > boxPx[2] + 60
      let smp = Sample(
        time: .now, key: frame.keyframe, green: green, red: red,
        light: bgPx[0] > 230 && bgPx[1] > 230, text: text)
      out.withLock { $0 = .success(smp) }
    }
    guard err == noErr, let res = out.withLock({ $0 }) else { throw E2EError("DecodeFrame \(err)") }
    return try res.get()
  }
}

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
  ) -> KeyInput {
    KeyInput(
      kind: kind, macKeyCode: code, hidUsage: nil, code: nil, key: key, text: text, modifiers: 0,
      repeat: false)
  }
  nonisolated private func imeIn(_ opKind: ImeOp, _ text: String? = nil) -> ImeInput {
    ImeInput(op: opKind, text: text, selection: nil, replacement: nil)
  }
  private func rbErr(_ kind: RemoteBrowserErrorKind, _ msg: String) -> CoreError {
    .RemoteBrowser(kind: kind, message: msg, requiresSignIn: false)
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
    let (store, ren) = (RBStore(sessionID: "conv_a", tabID: "btab_1"), RemoteVideoRenderer())
    store.renderer = ren
    store.attach(using: host, mode: .control, hostID: nil)
    #expect(try await wait { store.canSendInput && ren.framesEnqueued > 2 })
    store.send(mouseIn(.down, 10, 10, btn: .left, clicks: 1))
    #expect(try await wait { store.snapshot.cursor.keyword == "pointer" })
    store.requestStill(.thumbnail)
    #expect(try await wait { store.still?.jpeg.isEmpty == false })
    #expect(!store.submitAddress(" \n ") && store.submitAddress("omnigent.ai/docs"))
    let nav = { store.navigation }
    #expect(try await wait { nav().url == "https://omnigent.ai/docs" && nav().canGoBack })
    store.navigate(.back)
    #expect(try await wait { nav().url == "https://example.com/" && nav().canGoForward })
    store.submitAddress("https://example.com/small")
    #expect(try await wait { ren.videoSize == dim(640, 400) })
    store.releaseControl()
    #expect(try await wait { !store.canSendInput })
    store.takeControl()
    #expect(try await wait { store.canSendInput })
    store.detach()
    #expect(try await wait { store.snapshot.connection == .stopped })
    let gone = RBStore(sessionID: "conv_a", tabID: "btab_gone", lastURL: "https://example.com/l")
    gone.attach(using: host, mode: .control, hostID: nil)
    let ended = try await wait { gone.isEnded }
    #expect(ended && gone.lastURL == "https://example.com/l")
    let rec = try #require(
      await RBTabs(connector: host).open(
        sessionID: "conv_a", url: "https://example.com/", profile: "work")
    ).record
    #expect(try RemoteBrowserTabRecord(decoding: rec.encoded()) == rec)
    let dir = FileManager.default.temporaryDirectory.appending(path: "fix-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(throws: FixtureStreamError.missingResource(FixStr.large)) {
      try FixStr(named: FixStr.large, in: try #require(Bundle(url: dir)))
    }
    let badIdx =
      #"{"width":1,"height":1,"frames":[{"index":0,"offset":0,"length":9,"keyframe":true,"pts_us":0}]}"#
    for idx in ["not json", badIdx] {
      #expect(throws: FixtureStreamError.self) {
        try FixStr(annexB: Data(), index: Data(idx.utf8), streamID: 1, formatChanged: false)
      }
    }
  }

  @Test func chromePicturesCompositionGatingNoticesAndLifecycle() async throws {
    let jpeg = try thumbJPEG()
    #expect(try await ChromePicture.decode(CFrame(width: 320, height: 320, jpeg: jpeg)) == nil)
    await #expect(throws: ChromePicture.DecodeError.self) {
      try await ChromePicture.decode(CFrame(width: 320, height: 200, jpeg: Data([0xff, 0xd8])))
    }
    let chrome = HostedStore(tabID: RBTabs.chromeTabID)
    await chrome.hostSends(HostedStore.snap())
    chrome.lst?.onChromeFrame(frame: CFrame(width: 160, height: 100, jpeg: jpeg))
    let pic = { chrome.store.picture }
    #expect(try await wait { pic()?.image.width == 320 && pic()?.viewport.width == 160 })
    chrome.store.setVisible(false)
    #expect(chrome.store.picture == nil)
    for ime in [
      imeIn(.setComposition, "日"), imeIn(.finish), imeIn(.setComposition, "日"), imeIn(.cancel),
      imeIn(.finish),
    ] { chrome.store.send(ime) }
    #expect(chrome.drv.ime.map(\.op) == [.commit] && chrome.drv.ime.map(\.text) == ["日"])
    chrome.finish()
    let pages = ChromeBrowserState(
      tabControls: true, selected: "a",
      pages: [
        ChromeBrowserPage(id: "a", title: "", url: "https://example.org/p"),
        ChromeBrowserPage(id: "b", title: "Other", url: "about:blank"),
      ])
    let menu = ChromePageCommand.menu(pages)
    #expect(menu.prefix(2).map(\.title) == ["example.org", "Other"])
    #expect(menu.suffix(2).map(\.action) == [.new, .close(id: "a")])
    let hosted = HostedStore(lastURL: "https://saved/")
    defer { hosted.finish() }
    let (store, drv) = (hosted.store, hosted.drv)
    for state in [
      HostedStore.snap(holder: nil), HostedStore.snap(holder: .other),
      HostedStore.snap(connection: .attached(mode: .view)),
      HostedStore.snap(connection: .connecting),
    ] {
      await hosted.hostSends(state)
      store.send(mouseIn(.move, 1, 2))
      store.selectAll()
      #expect(!store.canSendInput)
    }
    #expect(!drv.log.contains("mouse") && !drv.log.contains { $0.hasPrefix("edit") })
    await hosted.hostSends(HostedStore.snap(url: nil, edit: true))
    #expect(store.canSendInput && store.canEdit && store.navigation.url == "https://saved/")
    store.send(mouseIn(.move, 1, 2))
    store.send(keyIn(.char, "a", "a"))
    store.send(imeIn(.cancel))
    let touch = TouchInput(
      kind: .cancel, id: 1, x: 0, y: 0, radius: nil, pressure: nil, modifiers: 0)
    store.send(touch)
    #expect(drv.log.suffix(4) == ["mouse", "key", "ime", "touch"])
    drv.fail(with: rbErr(.invalidUrl, "Bad URL"))
    store.navigate(.back)
    #expect(store.notice == "Bad URL")
    drv.fail(with: nil)
    hosted.lst?.onNotice(notice: RBNot(message: "quiet", userFacing: false))
    hosted.lst?.onNotice(notice: RBNot(message: "loud", userFacing: true))
    #expect(try await wait { store.notice == "loud" })
    let board = try #require(store.pasteboard as? MemoryPasteboard)
    store.cut()
    hosted.lst?.onClipboard(op: .copy, text: "from-remote")
    let copied = try await wait { board.text == "from-remote" }
    #expect(copied && drv.log.contains("edit cut "))
    let ren = RemoteVideoRenderer()
    store.renderer = ren
    ren.requestKeyframe(.gap)
    for vis in [false, true] { store.setVisible(vis) }
    let expLog = ["keyframe gap", "visible false", "visible true", "keyframe flush"]
    #expect(drv.log.suffix(4) == expLog)
    store.detach()
    #expect(drv.log.last == "stop")
  }

  @Test func tabsRegistryAndStreamSettings() async throws {
    for id in [RBTabs.chromeTabID, RBTabs.sandboxTabID] {
      let conn = RecordingConnector()
      let tabs = RBTabs(connector: conn)
      tabs.backend = .chrome
      await tabs.loadProfiles(sessionID: "s")
      let store = tabs.store(sessionID: "s", tabID: id, record: nil)
      tabs.attach(store, mode: .control, hostID: nil)
      #expect(tabs.profiles.isEmpty && store.isChrome && store.viewportMode == .fitWindow)
      try await tabs.close(sessionID: "s", tabID: id)
      #expect(tabs.existingStore(sessionID: "s", tabID: id) == nil && conn.closedTabs.isEmpty)
    }
    let conn = RecordingConnector()
    let tabs = RBTabs(connector: conn)
    await tabs.loadProfiles(sessionID: "s")
    #expect(tabs.profiles["s"]?.map(\.name) == ["work"] && tabs.lastError == nil)
    conn.fail(with: rbErr(.runnerUnavailable, "503"))
    let badOpen = await tabs.open(sessionID: "s", url: "::", profile: nil)
    #expect(tabs.lastError?.contains("Can’t reach") == true && badOpen == nil)
    conn.fail(with: nil)
    let opened = try #require(
      await tabs.open(sessionID: "s", url: "https://example.com/", profile: "work"))
    let first = tabs.store(sessionID: "s", tabID: "a", record: nil)
    let same = tabs.store(sessionID: "s", tabID: "a", record: nil) === first
    #expect(opened.tab.url == "https://example.com/" && same)
    tabs.attach(first, mode: .control, hostID: nil)
    tabs.attach(tabs.store(sessionID: "s", tabID: "b", record: nil), mode: .view, hostID: nil)
    tabs.detach(sessionID: "s", tabID: "a")
    tabs.detachAll()
    _ = tabs.store(sessionID: "s", tabID: "c", record: nil)
    try await tabs.close(sessionID: "s", tabID: "c")
    #expect(tabs.existingStore(sessionID: "s", tabID: "b") == nil && conn.closedTabs == ["c"])
    let hosted = HostedStore()
    defer { hosted.finish() }
    var (state, sets) = (
      HostedStore.snap(), RBSet(maxFps: 15, quality: .medium, scale: 1, codec: .auto)
    )
    (state.settings, state.codecs) = (sets, ["h264", "jpeg"])
    await hosted.hostSends(state)
    let (store, drv) = (hosted.store, hosted.drv)
    let changes: [(RemoteStreamChange, (inout RBSet) -> Void)] = [
      (.frameRate(60), { $0.maxFps = 60 }), (.quality(.high), { $0.quality = .high }),
      (.scale(0.5), { $0.scale = 0.5 }), (.codec(.jpeg), { $0.codec = .jpeg }),
    ]
    for (change, edit) in changes {
      store.changeStream(change)
      #expect(store.pendingStreamChange == change)
      edit(&sets)
      state.settings = sets
      await hosted.hostSends(state)
      #expect(store.pendingStreamChange == nil && change.matches(store.liveStreamSettings))
    }
    let fpsOK = drv.settings.map(\.maxFps) == [60, nil, nil, nil]
    #expect(fpsOK && drv.settings.map(\.codec) == [nil, nil, nil, .jpeg])
    for flag in [true, true, false] { store.inspectStream(flag) }
    #expect(drv.settings.last?.stats == true)
    store.inspectStream(false)
    #expect(drv.settings.last?.stats == false)
    state.codecs = ["jpeg", "future"]
    await hosted.hostSends(state)
    store.changeStream(.codec(.h264))
    #expect(store.snapshot.offeredCodecs == [.auto, .jpeg] && store.pendingStreamChange == nil)
    store.changeStream(.codec(.jpeg))
    hosted.lst?.onNotice(notice: RBNot(message: "Codec unavailable", userFacing: true))
    await letTasksRun()
    #expect(store.notice == "Codec unavailable" && store.pendingStreamChange == nil)
  }

  @Test func coreConnectorChromeTransportAndRestCalls() async throws {
    let sockets = FakeWebSocketTransport()
    let info = #"{"single_user":true,"accounts_enabled":false,"features":{"chrome_browser":true}}"#
    let (chromeCore, _) = try await connectedCore(sockets: sockets, info: info)
    #expect(try await chromeCore.remoteBrowserBackend() == .chrome)
    let (store, ren) = (RBStore(sessionID: "s", tabID: RBTabs.chromeTabID), RemoteVideoRenderer())
    var width: Int?
    (ren.showPicture, store.renderer) = ({ img, _ in width = img?.width }, ren)
    store.attach(using: RBConn(core: chromeCore), mode: .control, hostID: nil)
    defer { store.detach() }
    let path = "/v1/sessions/s/resources/chrome_browser/attach"
    let opened = { sockets.openedSockets.filter { $0.request.url.hasSuffix(path) } }
    try #require(try await wait(5) { !opened().isEmpty })
    let sock = try #require(opened().first)
    sock.sink.opened()
    sock.sink.message(message: .text(text: #"{"type":"state","title":"Example","tab_id":"one"}"#))
    sock.sink.message(message: .text(text: #"{"type":"ready","read_only":false}"#))
    let hdr = Data(#"{"seq":7,"width":320,"height":200}"#.utf8)
    let bin = try Data([0, 0, 0, UInt8(hdr.count)]) + hdr + thumbJPEG()
    sock.sink.message(message: .binary(bytes: bin))
    try #require(try await wait(5) { width == 320 && !sock.handle.sentTexts.isEmpty })
    let rawAck = Data(try #require(sock.handle.sentTexts.first).utf8)
    let ack = try #require(try JSONSerialization.jsonObject(with: rawAck) as? [String: Any])
    let ackOK = ack["type"] as? String == "frame_ack"
    #expect(store.navigation.title == "Example" && store.canSendInput && ackOK)
    store.setVisible(false)
    #expect(try await wait(5) { !sock.handle.closes.isEmpty })
    store.setVisible(true)
    #expect(try await wait(5) { opened().count == 2 })
    let fresh = try makeTestCore()
    await #expect(throws: CoreError.self) { try await RBConn(core: fresh).profiles(sessionID: "s") }
    let (restCore, http) = try await connectedCore()
    let rest = RBConn(core: restCore)
    await #expect(throws: CoreError.self) { try await rest.profiles(sessionID: "missing") }
    let names = try await rest.profiles(sessionID: "s").map(\.name)
    let created = try await rest.createTab(sessionID: "s", url: nil, profile: nil)
    try await rest.closeTab(sessionID: "s", tabID: "t")
    #expect(names == ["work"] && created.id == "t" && http.requests.last?.method == "DELETE")
  }

  @Test func loopbackReconnectBackoffAndTabCleanup() async throws {
    let server = try await MockWebSocketServer.start()
    defer { server.stop() }
    let wsURL = "http://127.0.0.1:\(server.port)"
    let (core, _) = try await connectedCore(sockets: URLSessionWebSocketTransport(), url: wsURL)
    defer { core.shutdown() }
    let evts = RecordingBrowserListener()
    let drv = rbStart(core, "session", "btab_7f3a9c2e", evts)
    defer { drv.stop() }
    let dir = SharedFixtures.dir
    let helloPath = dir.appending(path: "messages/host_to_client/hello.json")
    let hello = try String(contentsOf: helloPath, encoding: .utf8)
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
    let closed = try await wait(5) {
      if case .closed = evts.lastState?.connection { true } else { false }
    }
    try #require(closed)
  }

  @Test(.enabled(if: LiveHost.current != nil)) func liveHostEndToEnd() async throws {
    let (live, core) = (try #require(LiveHost.current), try makeTestCore())
    defer { core.shutdown() }
    guard case .connected = try await core.connect(serverUrl: live.server, expectedUserId: nil)
    else { throw E2EError("not connected") }
    var closing: (E2EDecoder, RemoteBrowserDriver)?
    defer { closing?.1.stop() }
    try await live.withTab(using: RBConn(core: core), url: live.page) { tab in
      let lst = E2EDecoder()
      let drv = rbStart(core, live.sessionID, tab.id, lst)
      defer { drv.stop() }
      let leftMod = RemoteModifiers.leftButton.rawValue
      func click(_ cssX: Double, _ cssY: Double) throws {
        try drv.mouse(input: mouseIn(.down, cssX, cssY, btn: .left, clicks: 1, mods: leftMod))
        try drv.mouse(input: mouseIn(.up, cssX, cssY, btn: .left, clicks: 1))
      }
      try #require(try await wait(30) { lst.title == "RB test page" })
      try await lst.waitFrame(after: .now - .seconds(60), secs: 20) { $0.green && $0.light }
      #expect(try #require(lst.read { $0.hwReport }).usingHardware)
      drv.takeControl()
      #expect(try await wait(10) { lst.read { $0.snap?.control?.holder == .this } })
      let wasRed = try #require(lst.read { $0.frames.last }).red
      let clickAt = ContinuousClock.now
      try click(1050, 190)
      try await lst.waitFrame(after: clickAt, secs: 5) { $0.red != wasRed }
      try click(300, 70)
      let typeAt = ContinuousClock.now
      for (char, code) in zip("hello", [UInt16(4), 14, 37, 37, 31]) {
        let keys: [(KeyKind, String?)] = [(.rawKeyDown, nil), (.char, String(char)), (.keyUp, nil)]
        for (kind, txt) in keys { try drv.key(input: keyIn(kind, String(char), txt, code: code)) }
      }
      #expect(try await wait(10) { lst.title == "RB test page | typed:hello" })
      try await lst.waitFrame(after: typeAt, secs: 5) { $0.text }
      try click(150, 207)
      #expect(try await wait(10) { lst.title == "RB second page" })
      try drv.nav(op: .back, url: nil)
      #expect(try await wait(10) { lst.title.hasPrefix("RB test page") })
      drv.releaseControl()
      #expect(try await wait(10) { lst.read { $0.snap?.control?.owner == .agent } })
      #expect(lst.read { $0.errors.isEmpty })
      drv.stop()
      let again = E2EDecoder()
      closing = (again, rbStart(core, live.sessionID, tab.id, again))
      #expect(try await wait(20) { again.read { $0.frames.first?.key == true } })
    }
    #expect(try await wait(20) { closing?.0.read { $0.closed } == true })
  }
}
