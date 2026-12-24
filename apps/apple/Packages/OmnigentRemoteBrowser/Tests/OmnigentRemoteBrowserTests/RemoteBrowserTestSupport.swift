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
#else
  import UIKit
#endif

@MainActor
func wait(_ secs: Int = 2, poll: Duration = .milliseconds(10), _ check: () -> Bool) async throws
  -> Bool
{
  let end = ContinuousClock.now + .seconds(secs)
  while ContinuousClock.now < end {
    if check() { return true }
    try await Task.sleep(for: poll)
  }
  return check()
}

@MainActor
func letTasksRun() async { for _ in 0..<40 { await Task.yield() } }

final class MemoryPasteboard: RemotePasteboard {
  var text: String?
  func write(_ text: String) { self.text = text }
  func read() -> String? { text }
}

enum SharedFixtures {
  static let directory: URL = {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<7 { url.deleteLastPathComponent() }
    return url.appending(path: "client-core/fixtures/remote_browser")
  }()
  static func stream(_ name: String, formatChanged: Bool = false) throws -> FixtureVideoStream {
    let dir = directory.appending(path: "h264")
    return try FixtureVideoStream(
      annexB: Data(contentsOf: dir.appending(path: "\(name).annexb")),
      index: Data(contentsOf: dir.appending(path: "\(name).frames.json")), streamID: 1,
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

@MainActor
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

@MainActor
struct HostedStore {
  let connector = RecordingConnector()
  let store: RemoteBrowserStore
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
  var driverCalls: [String] { connector.driver.log }
  func finish() {
    store.detach()
    UserDefaults.standard.removeObject(forKey: RemoteViewportModeDefaults.key)
  }
  static func snapshot(
    connection: RemoteBrowserConnection = .attached(mode: .control),
    owner: ControlOwner = .user, holder: ControlHolder? = .this,
    viewport: RemoteViewport? = RemoteViewport(width: 1000, height: 500, dpr: 1),
    url: String? = "https://example.com/", edit: Bool = true
  ) -> RemoteBrowserSnapshot {
    var snap = RemoteBrowserSnapshot.initial(url: "", profile: "work")
    snap.connection = connection
    snap.nav = url.map {
      RemoteBrowserNav(
        url: $0, title: "", loading: true, progress: 0.5, canGoBack: false, canGoForward: false,
        faviconUrl: nil)
    }
    snap.control = holder.map {
      RemoteBrowserControl(owner: owner, holder: $0, userId: nil, handoff: nil)
    }
    snap.viewport = viewport
    snap.capabilities.edit = edit
    return snap
  }
  func hostSends(_ snapshot: RemoteBrowserSnapshot) async {
    connector.listener?.onState(snapshot: snapshot)
    await letTasksRun()
  }
}

@MainActor
func inControl(
  _ snapshot: RemoteBrowserSnapshot = HostedStore.snapshot()
) async -> (HostedStore, RemoteBrowserView) {
  let hosted = HostedStore()
  let view = RemoteBrowserView(store: hosted.store)
  view.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
  await hosted.hostSends(snapshot)
  return (hosted, view)
}

nonisolated final class RecordingBrowserDriver: RemoteBrowserDriverProtocol {
  private struct State {
    var calls: [String] = []
    var failure: (any Error & Sendable)?
    var settings: [RemoteBrowserSettingsUpdate] = []
    var mice: [MouseInput] = []
    var keys: [KeyInput] = []
    var ime: [ImeInput] = []
  }
  private let state = Mutex(State())
  var log: [String] { state.withLock { $0.calls } }
  var settings: [RemoteBrowserSettingsUpdate] { state.withLock { $0.settings } }
  var mice: [MouseInput] { state.withLock { $0.mice } }
  var keys: [KeyInput] { state.withLock { $0.keys } }
  var ime: [ImeInput] { state.withLock { $0.ime } }
  func fail(with error: (any Error & Sendable)?) { state.withLock { $0.failure = error } }
  private func rec(_ call: String) { state.withLock { $0.calls.append(call) } }
  private func recThrow(_ call: String, _ edit: (inout State) -> Void = { _ in }) throws {
    if let err: (any Error & Sendable) = state.withLock({ box in
      edit(&box)
      box.calls.append(call)
      return box.failure
    }) {
      throw err
    }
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
    state.withLock {
      $0.settings.append(update)
      $0.calls.append("settings")
    }
  }
  func mouse(input: MouseInput) throws { try recThrow("mouse") { $0.mice.append(input) } }
  func key(input: KeyInput) throws { try recThrow("key") { $0.keys.append(input) } }
  func ime(input: ImeInput) throws { try recThrow("ime") { $0.ime.append(input) } }
  func touch(input: TouchInput) throws { try recThrow("touch") }
  func nav(op operation: NavOp, url: String?) throws {
    try recThrow("nav \(operation) \(url ?? "")")
  }
  func resize(viewport: RemoteViewport) throws { try recThrow("resize") }
  func setViewport(request: RemoteViewportRequest?) throws { try recThrow("viewport") }
  func edit(op operation: RemoteEditOp, text: String?) throws {
    try recThrow("edit \(operation) \(text ?? "")")
  }
}

nonisolated final class RecordingConnector: RemoteBrowserConnecting {
  private struct State {
    var listeners: [any RemoteBrowserListener] = []
    var failure: (any Error & Sendable)?
    var closed: [String] = []
  }
  let driver = RecordingBrowserDriver()
  private let fixture = FixtureRemoteBrowser(latency: .zero)
  private let state = Mutex(State())
  var listener: (any RemoteBrowserListener)? { state.withLock { $0.listeners.last } }
  var closedTabs: [String] { state.withLock { $0.closed } }
  func fail(with error: (any Error & Sendable)?) { state.withLock { $0.failure = error } }
  private func check() throws { if let err = state.withLock({ $0.failure }) { throw err } }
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
  private struct State {
    var states: [RemoteBrowserSnapshot] = []
    var keyframes: [UInt32] = []
    var notices: [RemoteBrowserNotice] = []
  }
  private let state = Mutex(State())
  var keyframeStreams: [UInt32] { state.withLock { $0.keyframes } }
  var lastState: RemoteBrowserSnapshot? { state.withLock { $0.states.last } }
  var noticeMessages: [String] { state.withLock { $0.notices.map(\.message) } }
  func retryDelay(after failures: UInt32) -> UInt64? {
    state.withLock {
      $0.states.reversed().compactMap {
        if case .reconnecting(_, failures, let delay) = $0.connection { delay } else { nil }
      }.first
    }
  }
  func onState(snapshot: RemoteBrowserSnapshot) { state.withLock { $0.states.append(snapshot) } }
  func onVideo(frame: VideoFrame) {
    if frame.keyframe { state.withLock { $0.keyframes.append(frame.streamId) } }
  }
  func onStill(still: StillImage) {}
  func onChromeFrame(frame: ChromeBrowserFrame) {}
  func onClosed(reason: RemoteTabClosedReason?) {}
  func onNotice(notice: RemoteBrowserNotice) { state.withLock { $0.notices.append(notice) } }
  func onClipboard(op operation: RemoteEditOp, text: String) {}
}

nonisolated struct E2EError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}
