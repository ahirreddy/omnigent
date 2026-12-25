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

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
#endif

private typealias RBStore = RemoteBrowserStore
private typealias RBTabs = RemoteBrowserTabs
private typealias RBConn = CoreRemoteBrowserConnector
private typealias RBSet = RemoteBrowserSettings
private typealias RBNot = RemoteBrowserNotice
private typealias CFrame = ChromeBrowserFrame
private typealias FixStr = FixtureVideoStream

nonisolated func chk(_ flags: Bool..., at loc: SourceLocation = #_sourceLocation) {
  for flag in flags { #expect(flag, sourceLocation: loc) }
}
nonisolated func req<Val>(_ val: Val?, at loc: SourceLocation = #_sourceLocation) throws -> Val {
  try #require(val, sourceLocation: loc)
}
nonisolated func bad<ErrType: Error, Out>(
  _ kind: ErrType.Type, _ act: @autoclosure () throws -> Out
) -> Bool { if case .failure(let err) = Result(catching: act) { err is ErrType } else { false } }
func wait(_ secs: Int = 2, step: Int = 10, _ check: () -> Bool) async throws -> Bool {
  let end = ContinuousClock.now + .seconds(secs)
  while ContinuousClock.now < end, !check() { try await Task.sleep(for: .milliseconds(step)) }
  return check()
}
func letTasksRun() async { for _ in 0..<40 { await Task.yield() } }
func pnt(_ xVal: CGFloat, _ yVal: CGFloat) -> CGPoint { CGPoint(x: xVal, y: yVal) }
func dim(_ wid: CGFloat, _ hgt: CGFloat) -> CGSize { CGSize(width: wid, height: hgt) }
func rng(_ loc: Int, _ len: Int) -> NSRange { NSRange(location: loc, length: len) }
func vpt(_ wid: UInt32, _ hgt: UInt32, _ dpr: Double = 1) -> RemoteViewport {
  RemoteViewport(width: wid, height: hgt, dpr: dpr)
}
func scrollM(_ off: Double, wid: Double = 400, hgt: Double = 700, cHgt: Double = 5000)
  -> RemoteScrollMetrics
{
  RemoteScrollMetrics(
    x: 0, y: off, contentWidth: wid, contentHeight: cHgt, viewportWidth: wid, viewportHeight: hgt)
}
func thumbJPEG() throws -> Data {
  try Data(
    contentsOf: try req(Bundle.module.url(forResource: "thumbnail_320x200", withExtension: "jpg")))
}
func rbStart(_ core: ClientCore, _ sid: String, _ tid: String, _ lst: any RemoteBrowserListener)
  -> RemoteBrowserDriver
{
  let drv = core.remoteBrowserAttach(
    sessionId: sid, tabId: tid, mode: .control, hostId: nil, listener: lst)
  drv.start()
  return drv
}
final class MemoryPasteboard: RemotePasteboard {
  var text: String?
  func write(_ text: String) { self.text = text }
  func read() -> String? { text }
}
enum SharedFixtures {
  static let dir: URL = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in
    url.deletingLastPathComponent()
  }.appending(path: "client-core/fixtures/remote_browser")
  static func stream(_ name: String, formatChanged: Bool = false) throws -> FixtureVideoStream {
    let base = dir.appending(path: "h264")
    return try FixtureVideoStream(
      annexB: Data(contentsOf: base.appending(path: "\(name).annexb")),
      index: Data(contentsOf: base.appending(path: "\(name).frames.json")), streamID: 1,
      formatChanged: formatChanged)
  }
}
nonisolated func makeHardwareDecoder(
  _ format: CMVideoFormatDescription, attributes: CFDictionary? = nil
) throws -> VTDecompressionSession {
  let spec =
    [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
  var sess: VTDecompressionSession?
  let err = unsafe VTDecompressionSessionCreate(
    allocator: nil, formatDescription: format, decoderSpecification: spec,
    imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &sess)
  guard err == noErr, let sess else { throw E2EError("no hardware decoder: \(err)") }
  return sess
}
func makeTestCore(
  http: any HttpTransport = URLSessionHttpTransport(),
  streams: any EventStreamTransport = URLSessionEventStreamTransport(),
  sockets: any WebSocketTransport = URLSessionWebSocketTransport(),
  entropy: any EntropySource = SystemEntropySource(),
  oidc: OidcRedirect = .loopback(path: "/oauth/callback")
) throws -> ClientCore {
  try ClientCore(
    http: http, streams: streams, sockets: sockets, clock: SystemClock(),
    scheduler: TaskScheduler(), secureStore: InMemorySecureStore(), entropy: entropy,
    config: HostConfig(urlPolicy: .development, oidcRedirect: oidc, databricks: nil))
}
#if os(macOS)
  enum MacEvents {
    static func mouse(_ type: NSEvent.EventType, at loc: CGPoint) throws -> NSEvent {
      try req(
        NSEvent.mouseEvent(
          with: type, location: loc, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
          eventNumber: 0, clickCount: 1, pressure: 1))
    }
    static func key(
      _ type: NSEvent.EventType = .keyDown, _ chars: String = "a", code: UInt16 = 0,
      flags: NSEvent.ModifierFlags = [], rep: Bool = false
    ) throws -> NSEvent {
      try req(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: rep,
          keyCode: code))
    }
    static func flags(code: UInt16, flags: CGEventFlags) throws -> NSEvent {
      let evt = try req(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      (evt.type, evt.flags) = (.flagsChanged, flags)
      return try req(NSEvent(cgEvent: evt))
    }
    static func scroll(_ deltaY: Int32, _ deltaX: Int32 = 0, at loc: CGPoint) throws -> NSEvent {
      let evt = try req(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: deltaY,
          wheel2: deltaX, wheel3: 0))
      evt.location = pnt(loc.x, try req(NSScreen.screens.first).frame.height - loc.y)
      return try req(NSEvent(cgEvent: evt))
    }
  }
#endif
struct HostedStore {
  let connector = RecordingConnector()
  let store: RemoteBrowserStore
  var drv: RecordingBrowserDriver { connector.driver }
  var lst: (any RemoteBrowserListener)? { connector.listener }
  var driverCalls: [String] { drv.log }
  init(lastURL: String = "", mode: RemoteViewportMode = .keep, tabID: String = "t") {
    #if os(macOS)
      SystemSideEffects.install()
    #endif
    UserDefaults.standard.removeObject(forKey: RemoteViewportModeDefaults.key)
    store = RemoteBrowserStore(sessionID: "s", tabID: tabID, lastURL: lastURL)
    store.pasteboard = MemoryPasteboard()
    store.attach(using: connector, mode: .control, hostID: nil)
    store.viewportMode = mode
  }
  func finish() {
    store.detach()
    UserDefaults.standard.removeObject(forKey: RemoteViewportModeDefaults.key)
  }
  static func snap(
    connection: RemoteBrowserConnection = .attached(mode: .control), owner: ControlOwner = .user,
    holder: ControlHolder? = .this, viewport: RemoteViewport? = vpt(1000, 500),
    url: String? = "https://example.com/", edit: Bool = true
  ) -> RemoteBrowserSnapshot {
    var res = RemoteBrowserSnapshot.initial(url: "", profile: "work")
    (res.connection, res.viewport, res.capabilities.edit) = (connection, viewport, edit)
    res.nav = url.map {
      RemoteBrowserNav(
        url: $0, title: "", loading: true, progress: 0.5, canGoBack: false, canGoForward: false,
        faviconUrl: nil)
    }
    res.control = holder.map {
      RemoteBrowserControl(owner: owner, holder: $0, userId: nil, handoff: nil)
    }
    return res
  }
  func hostSends(_ snapshot: RemoteBrowserSnapshot) async {
    _ = await (lst?.onState(snapshot: snapshot), letTasksRun())
  }
}
func inControl(_ snapshot: RemoteBrowserSnapshot = HostedStore.snap()) async -> (
  HostedStore, RemoteBrowserView
) {
  let hosted = HostedStore()
  let view = RemoteBrowserView(store: hosted.store)
  view.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
  await hosted.hostSends(snapshot)
  return (hosted, view)
}
nonisolated final class RecordingBrowserDriver: RemoteBrowserDriverProtocol {
  private struct State {
    var (calls, fail) = ([] as [String], nil as (any Error & Sendable)?)
    var (sets, mice) = ([] as [RemoteBrowserSettingsUpdate], [] as [MouseInput])
    var (keys, ime) = ([] as [KeyInput], [] as [ImeInput])
  }
  private let state = Mutex(State())
  var log: [String] { state.withLock { $0.calls } }
  var settings: [RemoteBrowserSettingsUpdate] { state.withLock { $0.sets } }
  var mice: [MouseInput] { state.withLock { $0.mice } }
  var keys: [KeyInput] { state.withLock { $0.keys } }
  var ime: [ImeInput] { state.withLock { $0.ime } }
  func fail(with error: (any Error & Sendable)?) { state.withLock { $0.fail = error } }
  private func rec(_ call: String) { state.withLock { $0.calls.append(call) } }
  private func push(_ call: String, _ edit: (inout State) -> Void = { _ in }) throws {
    let err: (any Error & Sendable)? = state.withLock {
      edit(&$0)
      $0.calls.append(call)
      return $0.fail
    }
    if let err { throw err }
  }
  func start() { rec("start") }
  func chromeTab(action: ChromeBrowserAction) { rec("chrome \(action)") }
  func stop() { rec("stop") }
  func foreground() { rec("foreground") }
  func setVisible(visible: Bool) { rec("visible \(visible)") }
  func requestKeyframe(reason: KeyframeReason) { rec("keyframe \(reason)") }
  func requestStill(kind: StillKind) { rec("still \(kind)") }
  func takeControl() { rec("take") }
  func releaseControl() { rec("release") }
  func replyDialog(id: String, accept: Bool, text: String?) { rec("dialog \(id)") }
  func updateSettings(update: RemoteBrowserSettingsUpdate) {
    try? push("settings") { $0.sets.append(update) }
  }
  func mouse(input: MouseInput) throws { try push("mouse") { $0.mice.append(input) } }
  func key(input: KeyInput) throws { try push("key") { $0.keys.append(input) } }
  func ime(input: ImeInput) throws { try push("ime") { $0.ime.append(input) } }
  func touch(input: TouchInput) throws { try push("touch") }
  func nav(op kind: NavOp, url: String?) throws { try push("nav \(kind) \(url ?? "")") }
  func resize(viewport: RemoteViewport) throws { try push("resize") }
  func setViewport(request: RemoteViewportRequest?) throws { try push("viewport") }
  func edit(op kind: RemoteEditOp, text: String?) throws { try push("edit \(kind) \(text ?? "")") }
}
nonisolated final class RecordingConnector: RemoteBrowserConnecting {
  private struct State {
    var (listeners, closed) = ([] as [any RemoteBrowserListener], [] as [String])
    var fail: (any Error & Sendable)?
  }
  let driver = RecordingBrowserDriver()
  private let fixture = FixtureRemoteBrowser(latency: .zero)
  private let state = Mutex(State())
  var listener: (any RemoteBrowserListener)? { state.withLock { $0.listeners.last } }
  var closedTabs: [String] { state.withLock { $0.closed } }
  func fail(with error: (any Error & Sendable)?) { state.withLock { $0.fail = error } }
  private func check() throws { if let err = state.withLock({ $0.fail }) { throw err } }
  func profiles(sessionID: String) throws -> [RemoteBrowserProfile] {
    try check()
    return [RemoteBrowserProfile(name: "work", running: true)]
  }
  func createTab(sessionID: String, url: String?, profile: String?) async throws -> RemoteBrowserTab
  {
    try check()
    return try await fixture.createTab(sessionID: sessionID, url: url, profile: profile)
  }
  func closeTab(sessionID: String, tabID: String) throws {
    _ = try (Task.checkCancellation(), check())
    state.withLock { $0.closed.append(tabID) }
  }
  func attach(
    sessionID: String, tabID: String, mode: RemoteBrowserMode, hostID: String?,
    listener: any RemoteBrowserListener
  ) -> any RemoteBrowserDriverProtocol {
    state.withLock { $0.listeners.append(listener) }
    return driver
  }
}
nonisolated final class RecordingBrowserListener: RemoteBrowserListener {
  private struct Box {
    var (snaps, keys) = ([] as [RemoteBrowserSnapshot], [] as [UInt32])
    var notes: [RemoteBrowserNotice] = []
  }
  private let state = Mutex(Box())
  var keyframeStreams: [UInt32] { state.withLock { $0.keys } }
  var lastState: RemoteBrowserSnapshot? { state.withLock { $0.snaps.last } }
  var noticeMessages: [String] { state.withLock { $0.notes.map(\.message) } }
  func retryDelay(after failures: UInt32) -> UInt64? {
    state.withLock { box in
      box.snaps.reversed().compactMap {
        if case .reconnecting(_, failures, let delay) = $0.connection { delay } else { nil }
      }.first
    }
  }
  func onState(snapshot: RemoteBrowserSnapshot) { state.withLock { $0.snaps.append(snapshot) } }
  func onVideo(frame: VideoFrame) {
    if frame.keyframe { state.withLock { $0.keys.append(frame.streamId) } }
  }
  func onStill(still: StillImage) {}
  func onChromeFrame(frame: ChromeBrowserFrame) {}
  func onClosed(reason: RemoteTabClosedReason?) {}
  func onNotice(notice: RemoteBrowserNotice) { state.withLock { $0.notes.append(notice) } }
  func onClipboard(op operation: RemoteEditOp, text: String) {}
}
nonisolated struct E2EError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}
nonisolated struct LiveHost: Sendable {
  let server: String
  let sessionID: String
  let page: String
  static let current: Self? = {
    let env = ProcessInfo.processInfo.environment
    guard let srv = env["OMNIGENT_E2E_SERVER_URL"], let sid = env["OMNIGENT_E2E_REMOTE_SESSION_ID"],
      let url = env["OMNIGENT_E2E_REMOTE_PAGE_URL"]
    else { return nil }
    return Self(server: srv, sessionID: sid, page: url)
  }()
  @MainActor func withTab(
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
    var (params, fmt) = (nil as H264ParameterSets?, nil as CMVideoFormatDescription?)
    var (sess, snap) = (nil as VTDecompressionSession?, nil as RemoteBrowserSnapshot?)
    var (frames, errors) = ([] as [Sample], [] as [String])
    var (hwReport, closed) = (nil as HardwareDecodeReport?, false)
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
  @MainActor func waitFrame(
    after start: ContinuousClock.Instant, secs: Int, _ pred: (Sample) -> Bool
  ) async throws {
    guard
      try await wait(secs, step: 1, { read { $0.frames.contains { $0.time > start && pred($0) } } })
    else { throw E2EError("no matching frame") }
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
    let ready = try await wait { store.canSendInput && ren.framesEnqueued > 2 }
    _ = (store.send(mouseIn(.down, 10, 10, btn: .left, clicks: 1)), store.requestStill(.thumbnail))
    try await chk(
      ready,
      wait { store.snapshot.cursor.keyword == "pointer" && store.still?.jpeg.isEmpty == false },
      !store.submitAddress(" \n "), store.submitAddress("omnigent.ai/docs"),
      wait { store.navigation.url == "omnigent.ai/docs" && store.navigation.canGoBack })
    store.navigate(.back)
    #expect(
      try await wait {
        store.navigation.url == "https://example.com/" && store.navigation.canGoForward
      })
    store.submitAddress("https://example.com/small")
    #expect(try await wait { ren.videoSize == dim(640, 400) })
    store.releaseControl()
    #expect(try await wait { !store.canSendInput })
    store.takeControl()
    #expect(try await wait { store.canSendInput })
    store.detach()
    let gone = RBStore(sessionID: "conv_a", tabID: "btab_gone", lastURL: "https://example.com/l")
    gone.attach(using: host, mode: .control, hostID: nil)
    let rec = try req(
      await RBTabs(connector: host).open(
        sessionID: "conv_a", url: "https://example.com/", profile: "work")
    ).record
    let dir = FileManager.default.temporaryDirectory.appending(path: "fix-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await chk(
      wait { store.snapshot.connection == .stopped }, wait { gone.isEnded },
      gone.lastURL == "https://example.com/l",
      RemoteBrowserTabRecord(decoding: rec.encoded()) == rec)
    #expect(throws: FixtureStreamError.missingResource(FixStr.large)) {
      try FixStr(named: FixStr.large, in: try req(Bundle(url: dir)))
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
    let picOK = try await wait {
      chrome.store.picture?.image.width == 320 && chrome.store.picture?.viewport.width == 160
    }
    chrome.store.setVisible(false)
    for ime in [
      imeIn(.setComposition, "日"), imeIn(.finish), imeIn(.setComposition, "日"), imeIn(.cancel),
      imeIn(.finish),
    ] { chrome.store.send(ime) }
    chrome.finish()
    let menu = ChromePageCommand.menu(
      ChromeBrowserState(
        tabControls: true, selected: "a",
        pages: [
          ChromeBrowserPage(id: "a", title: "", url: "https://example.org/p"),
          ChromeBrowserPage(id: "b", title: "Other", url: "about:blank"),
        ]))
    let hosted = HostedStore(lastURL: "https://saved/")
    defer { hosted.finish() }
    let (store, drv) = (hosted.store, hosted.drv)
    for state in [
      HostedStore.snap(holder: nil), HostedStore.snap(holder: .other),
      HostedStore.snap(connection: .attached(mode: .view)),
      HostedStore.snap(connection: .connecting),
    ] {
      await hosted.hostSends(state)
      _ = (store.send(mouseIn(.move, 1, 2)), store.selectAll(), chk(!store.canSendInput))
    }
    let noGated = !drv.log.contains("mouse") && !drv.log.contains { $0.hasPrefix("edit") }
    await hosted.hostSends(HostedStore.snap(url: nil, edit: true))
    let touch = TouchInput(
      kind: .cancel, id: 1, x: 0, y: 0, radius: nil, pressure: nil, modifiers: 0)
    _ = (store.send(mouseIn(.move, 1, 2)), store.send(keyIn(.char, "a", "a")))
    _ = (store.send(imeIn(.cancel)), store.send(touch))
    let sentFour = Array(drv.log.suffix(4))
    _ = (drv.fail(with: rbErr(.invalidUrl, "Bad URL")), store.navigate(.back))
    let badNotice = store.notice
    drv.fail(with: nil)
    hosted.lst?.onNotice(notice: RBNot(message: "quiet", userFacing: false))
    hosted.lst?.onNotice(notice: RBNot(message: "loud", userFacing: true))
    let gotLoud = try await wait { store.notice == "loud" }
    let board = try req(store.pasteboard as? MemoryPasteboard)
    _ = (store.cut(), hosted.lst?.onClipboard(op: .copy, text: "from-remote"))
    let (copied, ren) = try await (wait { board.text == "from-remote" }, RemoteVideoRenderer())
    store.renderer = ren
    _ = (ren.requestKeyframe(.gap), store.setVisible(false), store.setVisible(true))
    let visLog = Array(drv.log.suffix(4))
    store.detach()
    chk(
      picOK, chrome.store.picture == nil, chrome.drv.ime.map(\.op) == [.commit],
      chrome.drv.ime.map(\.text) == ["日"], menu.prefix(2).map(\.title) == ["example.org", "Other"],
      menu.suffix(2).map(\.action) == [.new, .close(id: "a")], noGated, store.canSendInput,
      store.canEdit, store.navigation.url == "https://saved/",
      sentFour == ["mouse", "key", "ime", "touch"], badNotice == "Bad URL", gotLoud, copied,
      drv.log.contains("edit cut "),
      visLog == ["keyframe gap", "visible false", "visible true", "keyframe flush"],
      drv.log.last == "stop")
  }

  @Test func tabsRegistryAndStreamSettings() async throws {
    for id in [RBTabs.chromeTabID, RBTabs.sandboxTabID] {
      let conn = RecordingConnector()
      let tabs = RBTabs(connector: conn)
      tabs.backend = .chrome
      await tabs.loadProfiles(sessionID: "s")
      let store = tabs.store(sessionID: "s", tabID: id, record: nil)
      tabs.attach(store, mode: .control, hostID: nil)
      chk(tabs.profiles.isEmpty, store.isChrome, store.viewportMode == .fitWindow)
      try await tabs.close(sessionID: "s", tabID: id)
      chk(tabs.existingStore(sessionID: "s", tabID: id) == nil, conn.closedTabs.isEmpty)
    }
    let conn = RecordingConnector()
    let tabs = RBTabs(connector: conn)
    await tabs.loadProfiles(sessionID: "s")
    chk(tabs.profiles["s"]?.map(\.name) == ["work"], tabs.lastError == nil)
    conn.fail(with: rbErr(.runnerUnavailable, "503"))
    let badOpen = await tabs.open(sessionID: "s", url: "::", profile: nil)
    chk(tabs.lastError?.contains("Can’t reach") == true, badOpen == nil)
    conn.fail(with: nil)
    let opened = try req(
      await tabs.open(sessionID: "s", url: "https://example.com/", profile: "work"))
    let first = tabs.store(sessionID: "s", tabID: "a", record: nil)
    let same = tabs.store(sessionID: "s", tabID: "a", record: nil) === first
    tabs.attach(first, mode: .control, hostID: nil)
    tabs.attach(tabs.store(sessionID: "s", tabID: "b", record: nil), mode: .view, hostID: nil)
    _ = (tabs.detach(sessionID: "s", tabID: "a"), tabs.detachAll())
    _ = tabs.store(sessionID: "s", tabID: "c", record: nil)
    try await tabs.close(sessionID: "s", tabID: "c")
    let hosted = HostedStore()
    defer { hosted.finish() }
    var state = HostedStore.snap()
    var sets = RBSet(maxFps: 15, quality: .medium, scale: 1, codec: .auto)
    (state.settings, state.codecs) = (sets, ["h264", "jpeg"])
    await hosted.hostSends(state)
    let (store, drv) = (hosted.store, hosted.drv)
    for (change, edit): (RemoteStreamChange, (inout RBSet) -> Void) in [
      (.frameRate(60), { $0.maxFps = 60 }), (.quality(.high), { $0.quality = .high }),
      (.scale(0.5), { $0.scale = 0.5 }), (.codec(.jpeg), { $0.codec = .jpeg }),
    ] {
      store.changeStream(change)
      #expect(store.pendingStreamChange == change)
      edit(&sets)
      state.settings = sets
      await hosted.hostSends(state)
      chk(store.pendingStreamChange == nil, change.matches(store.liveStreamSettings))
    }
    let fpsOK = drv.settings.map(\.maxFps) == [60, nil, nil, nil]
    let codecOK = drv.settings.map(\.codec) == [nil, nil, nil, .jpeg]
    for flag in [true, true, false] { store.inspectStream(flag) }
    let statsOn = drv.settings.last?.stats == true
    store.inspectStream(false)
    let statsOff = drv.settings.last?.stats == false
    state.codecs = ["jpeg", "future"]
    _ = await (hosted.hostSends(state), store.changeStream(.codec(.h264)))
    let offeredOK =
      store.snapshot.offeredCodecs == [.auto, .jpeg] && store.pendingStreamChange == nil
    store.changeStream(.codec(.jpeg))
    hosted.lst?.onNotice(notice: RBNot(message: "Codec unavailable", userFacing: true))
    await letTasksRun()
    chk(
      opened.tab.url == "https://example.com/", same,
      tabs.existingStore(sessionID: "s", tabID: "b") == nil, conn.closedTabs == ["c"], fpsOK,
      codecOK, statsOn, statsOff, offeredOK, store.notice == "Codec unavailable",
      store.pendingStreamChange == nil)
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
    let sock = try req(opened().first)
    sock.sink.opened()
    sock.sink.message(message: .text(text: #"{"type":"state","title":"Example","tab_id":"one"}"#))
    sock.sink.message(message: .text(text: #"{"type":"ready","read_only":false}"#))
    let hdr = Data(#"{"seq":7,"width":320,"height":200}"#.utf8)
    let bin = try Data([0, 0, 0, UInt8(hdr.count)]) + hdr + thumbJPEG()
    sock.sink.message(message: .binary(bytes: bin))
    try #require(try await wait(5) { width == 320 && !sock.handle.sentTexts.isEmpty })
    let rawAck = Data(try req(sock.handle.sentTexts.first).utf8)
    let ack = try req(try JSONSerialization.jsonObject(with: rawAck) as? [String: Any])
    store.setVisible(false)
    let closedVis = try await wait(5) { !sock.handle.closes.isEmpty }
    store.setVisible(true)
    let (reopened, fresh) = try await (wait(5) { opened().count == 2 }, makeTestCore())
    await #expect(throws: CoreError.self) { try await RBConn(core: fresh).profiles(sessionID: "s") }
    let (restCore, http) = try await connectedCore()
    let rest = RBConn(core: restCore)
    await #expect(throws: CoreError.self) { try await rest.profiles(sessionID: "missing") }
    let names = try await rest.profiles(sessionID: "s").map(\.name)
    let created = try await rest.createTab(sessionID: "s", url: nil, profile: nil)
    try await rest.closeTab(sessionID: "s", tabID: "t")
    chk(
      store.navigation.title == "Example", store.canSendInput,
      ack["type"] as? String == "frame_ack", closedVis, reopened, names == ["work"],
      created.id == "t", http.requests.last?.method == "DELETE")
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
    let hello = try String(
      contentsOf: dir.appending(path: "messages/host_to_client/hello.json"), encoding: .utf8)
    let idr = try Data(contentsOf: dir.appending(path: "binary_frames/h264_idr.bin"))
    func hellos() -> Int { server.receivedTexts.count { $0.contains(#""type":"hello""#) } }
    try #require(try await wait(5) { hellos() == 1 })
    _ = try await (server.sendText(hello), server.sendBinary(idr))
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
      let delay = try req(evts.retryDelay(after: UInt32(fail)))
      chk(delay > prevDelay, ContinuousClock.now - dropped >= .milliseconds(delay))
      prevDelay = delay
    }
    _ = try await (server.sendText(hello), server.sendBinary(idr))
    let rejoined = try await wait(5) {
      evts.lastState?.connection == .attached(mode: .control) && evts.keyframeStreams == [7, 7]
    }
    chk(rejoined, evts.noticeMessages.isEmpty)
    try await server.sendClose(code: 4404, reason: "tab_closed")
    try #require(
      try await wait(5) { if case .closed = evts.lastState?.connection { true } else { false } })
  }

  @Test(.enabled(if: LiveHost.current != nil)) func liveHostEndToEnd() async throws {
    let (live, core) = (try req(LiveHost.current), try makeTestCore())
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
      #expect(try req(lst.read { $0.hwReport }).usingHardware)
      drv.takeControl()
      #expect(try await wait(10) { lst.read { $0.snap?.control?.holder == .this } })
      let (wasRed, clickAt) = try (req(lst.read { $0.frames.last }).red, ContinuousClock.now)
      try click(1050, 190)
      try await lst.waitFrame(after: clickAt, secs: 5) { $0.red != wasRed }
      try click(300, 70)
      let typeAt = ContinuousClock.now
      for (char, code) in zip("hello", [UInt16(4), 14, 37, 37, 31]) {
        for (kind, txt): (KeyKind, String?) in [
          (.rawKeyDown, nil), (.char, String(char)), (.keyUp, nil),
        ] { try drv.key(input: keyIn(kind, String(char), txt, code: code)) }
      }
      #expect(try await wait(10) { lst.title == "RB test page | typed:hello" })
      _ = try await (lst.waitFrame(after: typeAt, secs: 5) { $0.text }, click(150, 207))
      #expect(try await wait(10) { lst.title == "RB second page" })
      try drv.nav(op: .back, url: nil)
      #expect(try await wait(10) { lst.title.hasPrefix("RB test page") })
      drv.releaseControl()
      try await chk(
        wait(10) { lst.read { $0.snap?.control?.owner == .agent } }, lst.read { $0.errors.isEmpty })
      drv.stop()
      let again = E2EDecoder()
      closing = (again, rbStart(core, live.sessionID, tab.id, again))
      #expect(try await wait(20) { again.read { $0.frames.first?.key == true } })
    }
    #expect(try await wait(20) { closing?.0.read { $0.closed } == true })
  }
}
