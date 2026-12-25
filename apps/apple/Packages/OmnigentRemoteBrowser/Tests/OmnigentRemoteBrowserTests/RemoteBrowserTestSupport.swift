import CoreGraphics
import CoreMedia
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
  let url = try #require(Bundle.module.url(forResource: "thumbnail_320x200", withExtension: "jpg"))
  return try Data(contentsOf: url)
}
func rbStart(
  _ core: ClientCore, _ sid: String, _ tid: String, _ lst: any RemoteBrowserListener
) -> RemoteBrowserDriver {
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
      try #require(
        NSEvent.mouseEvent(
          with: type, location: loc, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    static func key(
      _ type: NSEvent.EventType = .keyDown, _ chars: String = "a", code: UInt16 = 0,
      flags: NSEvent.ModifierFlags = [], rep: Bool = false
    ) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: rep,
          keyCode: code))
    }
    static func flags(code: UInt16, flags: CGEventFlags) throws -> NSEvent {
      let evt = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      (evt.type, evt.flags) = (.flagsChanged, flags)
      return try #require(NSEvent(cgEvent: evt))
    }
    static func scroll(_ deltaY: Int32, _ deltaX: Int32 = 0, at loc: CGPoint) throws -> NSEvent {
      let evt = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: deltaY,
          wheel2: deltaX, wheel3: 0))
      evt.location = pnt(loc.x, try #require(NSScreen.screens.first).frame.height - loc.y)
      return try #require(NSEvent(cgEvent: evt))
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
    connection: RemoteBrowserConnection = .attached(mode: .control),
    owner: ControlOwner = .user, holder: ControlHolder? = .this,
    viewport: RemoteViewport? = vpt(1000, 500), url: String? = "https://example.com/",
    edit: Bool = true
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
    lst?.onState(snapshot: snapshot)
    await letTasksRun()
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
    var calls: [String] = []
    var fail: (any Error & Sendable)?
    var sets: [RemoteBrowserSettingsUpdate] = []
    var mice: [MouseInput] = []
    var keys: [KeyInput] = []
    var ime: [ImeInput] = []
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
    var listeners: [any RemoteBrowserListener] = []
    var fail: (any Error & Sendable)?
    var closed: [String] = []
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
    try Task.checkCancellation()
    try check()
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
  private let state = Mutex<([RemoteBrowserSnapshot], [UInt32], [RemoteBrowserNotice])>(
    ([], [], []))
  var keyframeStreams: [UInt32] { state.withLock { $0.1 } }
  var lastState: RemoteBrowserSnapshot? { state.withLock { $0.0.last } }
  var noticeMessages: [String] { state.withLock { $0.2.map(\.message) } }
  func retryDelay(after failures: UInt32) -> UInt64? {
    state.withLock { box in
      box.0.reversed().compactMap {
        if case .reconnecting(_, failures, let delay) = $0.connection { delay } else { nil }
      }.first
    }
  }
  func onState(snapshot: RemoteBrowserSnapshot) { state.withLock { $0.0.append(snapshot) } }
  func onVideo(frame: VideoFrame) {
    if frame.keyframe { state.withLock { $0.1.append(frame.streamId) } }
  }
  func onStill(still: StillImage) {}
  func onChromeFrame(frame: ChromeBrowserFrame) {}
  func onClosed(reason: RemoteTabClosedReason?) {}
  func onNotice(notice: RemoteBrowserNotice) { state.withLock { $0.2.append(notice) } }
  func onClipboard(op operation: RemoteEditOp, text: String) {}
}
nonisolated struct E2EError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}
