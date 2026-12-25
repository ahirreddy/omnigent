public import Foundation
public import OmnigentCoreFFI
import Synchronization

nonisolated func exchange<Value>(_ slot: inout Value, _ next: Value) -> Value {
  defer { slot = next }
  return slot
}
/// Errors from the fixture host.
nonisolated public enum FixtureRemoteBrowserError: Error, Hashable, Sendable, CustomStringConvertible {
  case tabNotFound(String)
  /// A readable message.
  public var description: String {
    switch self {
    case .tabNotFound(let id): "The remote tab \(id) does not exist."
    }
  }
}
/// A stand-in remote browser host for previews, the playground, the gallery and tests.
public final class FixtureRemoteBrowser: RemoteBrowserConnecting {
  /// One host for the process, so tabs survive moving between windows.
  public static let shared = FixtureRemoteBrowser()
  private let tabs = Mutex<[String: (url: String, profile: String)]>([:])
  private let profileList: [RemoteBrowserProfile]
  private let latency: Duration
  private let resources: Bundle
  /// Creates a host.
  public nonisolated convenience init(profiles: [RemoteBrowserProfile] = [.init(name: "default", running: true), .init(name: "work", running: false)], latency: Duration = .milliseconds(120)) {
    self.init(profiles: profiles, latency: latency, resources: .module)
  }
  nonisolated init(profiles: [RemoteBrowserProfile], latency: Duration, resources: Bundle) { (profileList, self.latency, self.resources) = (profiles, latency, resources) }
  /// Adds a tab directly, for scenarios that start with one open.
  public nonisolated func addTab(id: String, url: String, profile: String = "default") { tabs.withLock { $0[id] = (url, profile) } }
  /// The profiles.
  public nonisolated func profiles(sessionID: String) async throws -> [RemoteBrowserProfile] {
    try await Task.sleep(for: latency)
    return profileList
  }
  /// Creates a tab.
  public nonisolated func createTab(sessionID: String, url: String?, profile: String?) async throws -> RemoteBrowserTab {
    try await Task.sleep(for: latency)
    let (id, tab) = ("btab_" + UUID().uuidString.prefix(8).lowercased(), (url: url ?? "https://example.com/", profile: profile ?? "default"))
    tabs.withLock { $0[id] = tab }
    let title = Self.title(for: tab.url)
    return RemoteBrowserTab(id: id, sessionId: sessionID, name: title, url: tab.url, title: title, loading: true, owner: .user, needsAttention: false, profile: tab.profile, createdBy: .user, canGoBack: false, canGoForward: false, thumbnailUrl: nil)
  }
  /// Closes a tab.
  public nonisolated func closeTab(sessionID: String, tabID: String) async throws {
    try await Task.sleep(for: latency)
    guard tabs.withLock({ $0.removeValue(forKey: tabID) }) != nil else { throw FixtureRemoteBrowserError.tabNotFound(tabID) }
  }
  /// Attaches to a tab.
  public nonisolated func attach(sessionID: String, tabID: String, mode: RemoteBrowserMode, hostID: String?, listener: any RemoteBrowserListener) -> any RemoteBrowserDriverProtocol {
    let tab = tabs.withLock { $0[tabID] }
    var start = RemoteBrowserSnapshot.initial(url: tab?.url ?? "", profile: tab?.profile ?? "")
    start.nav?.title = tab.map { Self.title(for: $0.url) } ?? ""
    start.mode = mode
    return FixtureRemoteBrowserDriver(start: start, tabExists: tab != nil, latency: latency, resources: resources, listener: listener)
  }
  /// A page title for a fixture URL: its host without `www.`.
  public nonisolated static func title(for url: String) -> String {
    guard var host = URL(string: url)?.host(), !host.isEmpty else { return url }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    return host
  }
}
/// Plays a fixture stream as one attached tab.
public final class FixtureRemoteBrowserDriver: RemoteBrowserDriverProtocol {
  private struct State: Sendable {
    var snapshot: RemoteBrowserSnapshot
    var tabExists: Bool
    var stream: FixtureVideoStream?
    var streamID: UInt32 = 1
    var frameIndex = 0
    var visible = true
    var running = false
    var playback: Task<Void, Never>?
    var back: [String] = []
    var forward: [String] = []
    var inputLog: [String] = []
  }
  private let state: Mutex<State>
  private let listener: any RemoteBrowserListener
  private let latency: Duration
  private let resources: Bundle
  nonisolated init(start: RemoteBrowserSnapshot, tabExists: Bool, latency: Duration, resources: Bundle, listener: any RemoteBrowserListener) {
    var (snap, ctrl) = (start, start.mode == .control)
    snap.connection = .connecting
    snap.control = RemoteBrowserControl(owner: ctrl ? .user : .agent, holder: ctrl ? .this : .nobody, userId: nil, handoff: nil)
    snap.capabilities = RemoteBrowserCapabilities(viewportScope: true, mobileEmulation: true, edit: true, selection: true, scrollMetrics: true, touch: true)
    state = Mutex(State(snapshot: snap, tabExists: tabExists))
    (self.latency, self.resources, self.listener) = (latency, resources, listener)
  }
  /// What the driver received, oldest first, for tests and the gallery.
  public nonisolated var inputLog: [String] { state.withLock { $0.inputLog } }
  /// The recorded v1 host has no session-scoped pages.
  public nonisolated func chromeTab(action: ChromeBrowserAction) {}
  /// Records the call; the fixture never waits to reconnect.
  public nonisolated func foreground() { log("foreground") }
  /// Records the key.
  public nonisolated func key(input: KeyInput) throws { log("key \(input.kind) \(input.key)") }
  /// Records the operation.
  public nonisolated func ime(input: ImeInput) throws { log("ime \(input.op) \(input.text ?? "")") }
  /// Records the size; the fixture viewport is fixed.
  public nonisolated func resize(viewport: RemoteViewport) throws { log("resize \(viewport.width)x\(viewport.height)") }
  /// Records the touch.
  public nonisolated func touch(input: TouchInput) throws { log("touch \(input.kind) \(Int(input.x)),\(Int(input.y))") }
  /// Gives this client control.
  public nonisolated func takeControl() { emitState { $0.snapshot.control = .init(owner: .user, holder: .this, userId: nil, handoff: nil) } }
  /// Hands control to the agent.
  public nonisolated func releaseControl() { emitState { $0.snapshot.control = .init(owner: .agent, holder: .nobody, userId: nil, handoff: nil) } }
  /// Records the reply.
  public nonisolated func replyDialog(id: String, accept: Bool, text: String?) { log("dialog \(id) \(accept)") }
  /// Records the call.
  public nonisolated func updateSettings(update: RemoteBrowserSettingsUpdate) { log("settings") }
  /// Connects and starts playing.
  public nonisolated func start() {
    guard let snap = state.withLock({ !exchange(&$0.running, true) ? $0.snapshot : nil }) else { return }
    listener.onState(snapshot: snap)
    let task = Task.detached { [self] in await play() }
    state.withLock { $0.playback = task }
  }
  /// Stops playing for good.
  public nonisolated func stop() {
    let (task, snap) = state.withLock { state -> (Task<Void, Never>?, RemoteBrowserSnapshot) in
      (state.running, state.snapshot.connection) = (false, .stopped)
      return (exchange(&state.playback, nil), state.snapshot)
    }
    task?.cancel()
    listener.onState(snapshot: snap)
  }
  /// Pauses or resumes video.
  public nonisolated func setVisible(visible: Bool) { state.withLock { ($0.visible, $0.frameIndex) = (visible, visible ? 0 : $0.frameIndex) } }
  /// Restarts the stream at its keyframe.
  public nonisolated func requestKeyframe(reason: KeyframeReason) {
    state.withLock {
      $0.frameIndex = 0
      $0.inputLog.append("keyframe \(reason)")
    }
  }
  /// Sends the fixture thumbnail.
  public nonisolated func requestStill(kind: StillKind) {
    guard let url = resources.url(forResource: "thumbnail_320x200", withExtension: "jpg") else {
      notice(FixtureStreamError.missingResource("thumbnail_320x200.jpg").description)
      return
    }
    do { listener.onStill(still: StillImage(kind: kind, ptsUs: 0, jpeg: try Data(contentsOf: url))) } catch { notice(String(describing: error)) }
  }
  /// Records clicks and changes the cursor by region.
  public nonisolated func mouse(input: MouseInput) throws {
    let cursor = input.y < 120 ? "pointer" : (input.x < 640 ? "text" : "default")
    if let changed = state.withLock({ state -> RemoteBrowserSnapshot? in
      if input.kind != .move { state.inputLog.append("mouse \(input.kind) \(Int(input.x)),\(Int(input.y))") }
      guard state.snapshot.cursor.keyword != cursor else { return nil }
      state.snapshot.cursor = RemoteBrowserCursor(keyword: cursor, custom: nil)
      return state.snapshot
    }) { listener.onState(snapshot: changed) }
  }
  /// Navigates the fixture history.
  public nonisolated func nav(op command: NavOp, url: String?) throws {
    var streamErr: FixtureStreamError?
    emitState { if Self.navigate(&$0, command, url: url) { streamErr = Self.switchStreamIfNeeded(&$0, resources: resources) } }
    if let streamErr { notice(streamErr.description) }
  }
  /// Records the wanted viewport and reports it applied, as a v1.1 host does.
  public nonisolated func setViewport(request: RemoteViewportRequest?) throws {
    emitState { state in
      let agent = state.snapshot.agentViewport ?? state.snapshot.viewport
      if let req = request {
        state.inputLog.append("viewport \(req.viewport.width)x\(req.viewport.height) \(req.mobile)")
        (state.snapshot.viewport, state.snapshot.viewportScope, state.snapshot.mobile, state.snapshot.agentViewport) = (req.viewport, .control, req.mobile, agent)
      } else {
        state.inputLog.append("viewport agent")
        (state.snapshot.viewport, state.snapshot.viewportScope, state.snapshot.mobile, state.snapshot.agentViewport) = (agent, .tab, .off, nil)
      }
    }
  }
  /// Records the command; copy and cut answer with a fixed selection.
  public nonisolated func edit(op command: RemoteEditOp, text: String?) throws {
    log("edit \(command)\(text.map { " \($0)" } ?? "")")
    if command == .copy || command == .cut { listener.onClipboard(op: command, text: "fixture selection") }
  }
  private nonisolated func notice(_ message: String) { listener.onNotice(notice: RemoteBrowserNotice(message: message, userFacing: false)) }
  private nonisolated func log(_ entry: String) { state.withLock { $0.inputLog.append(entry) } }
  private nonisolated func emitState(_ edit: (inout State) -> Void) {
    listener.onState(snapshot: state.withLock { state in
      edit(&state)
      return state.snapshot
    })
  }
  private nonisolated func play() async {
    guard (try? await Task.sleep(for: latency)) != nil, connect() else { return }
    repeat {
      let (frame, progressed) = state.withLock { Self.tick(&$0) }
      if let progressed { listener.onState(snapshot: progressed) }
      if let frame { listener.onVideo(frame: frame) }
    } while (try? await Task.sleep(for: .milliseconds(66))) != nil
  }
  private nonisolated func connect() -> Bool {
    guard state.withLock({ $0.tabExists }) else {
      emitState { ($0.snapshot.connection, $0.running) = (.closed(reason: .tabEnded(reason: .closed, detail: "tab_closed")), false) }
      listener.onClosed(reason: .closed)
      return false
    }
    do throws(FixtureStreamError) {
      let stream = try FixtureVideoStream(named: FixtureVideoStream.large, in: resources)
      emitState {
        ($0.stream, $0.snapshot.connection) = ($0.stream ?? stream, .attached(mode: $0.snapshot.mode ?? .view))
        $0.snapshot.viewport = RemoteViewport(width: UInt32(stream.width), height: UInt32(stream.height), dpr: 1)
      }
      return true
    } catch {
      emitState { $0.snapshot.connection = .failed(failure: .unrecoverable(error: .InvalidState(message: error.description)), message: error.description, requiresSignIn: false) }
      return false
    }
  }
  private nonisolated static func navigate(_ state: inout State, _ command: NavOp, url: String?) -> Bool {
    guard var nav = state.snapshot.nav else { return false }
    switch command {
    case .navigate:
      state.back.append(nav.url)
      state.forward.removeAll()
      nav.url = url ?? nav.url
    case .back:
      guard let prev = state.back.popLast() else { return false }
      state.forward.append(nav.url)
      nav.url = prev
    case .forward:
      guard let next = state.forward.popLast() else { return false }
      state.back.append(nav.url)
      nav.url = next
    case .reload: break
    case .stop:
      (nav.loading, nav.progress, state.snapshot.nav) = (false, 1, nav)
      return false
    }
    (nav.title, nav.loading, nav.progress, nav.canGoBack, nav.canGoForward) = (FixtureRemoteBrowser.title(for: nav.url), true, 0.1, !state.back.isEmpty, !state.forward.isEmpty)
    state.snapshot.nav = nav
    state.inputLog.append("nav \(command) \(url ?? "")")
    return true
  }
  private nonisolated static func switchStreamIfNeeded(_ state: inout State, resources: Bundle) -> FixtureStreamError? {
    let wantsSmall = state.snapshot.nav?.url.contains("small") == true
    guard wantsSmall != (state.stream?.width == 640) else { return nil }
    (state.streamID, state.frameIndex) = (state.streamID + 1, 0)
    do throws(FixtureStreamError) {
      state.stream = try FixtureVideoStream(named: wantsSmall ? FixtureVideoStream.small : FixtureVideoStream.large, streamID: state.streamID, formatChanged: true, in: resources)
      return nil
    } catch { return error }
  }
  private nonisolated static func tick(_ state: inout State) -> (VideoFrame?, RemoteBrowserSnapshot?) {
    var progressed: RemoteBrowserSnapshot?
    if var nav = state.snapshot.nav, nav.loading {
      nav.progress = min(1, nav.progress + 0.15)
      nav.loading = nav.progress < 1
      state.snapshot.nav = nav
      if let stream = state.stream { state.snapshot.viewport = RemoteViewport(width: UInt32(stream.width), height: UInt32(stream.height), dpr: 1) }
      progressed = state.snapshot
    }
    guard state.visible, let stream = state.stream, !stream.frames.isEmpty else { return (nil, progressed) }
    let frame = stream.frames[state.frameIndex % stream.frames.count]
    state.frameIndex = (state.frameIndex + 1) % stream.frames.count
    return (frame, progressed)
  }
}
/// Why a fixture stream could not load.
nonisolated public enum FixtureStreamError: Error, Hashable, Sendable, CustomStringConvertible {
  case missingResource(String)
  case malformed(String)
  /// A readable message.
  public var description: String {
    switch self {
    case .missingResource(let name): "The fixture \(name) is not in the bundle."
    case .malformed(let detail): "The fixture is malformed: \(detail)"
    }
  }
}
/// A recorded H.264 stream from `client-core/fixtures/remote_browser/h264`.
nonisolated public struct FixtureVideoStream: Sendable {
  /// The coded picture size.
  public var width: Int
  /// The coded picture height.
  public var height: Int
  /// Frames in order, the first a keyframe.
  public var frames: [VideoFrame]
  /// The 1280×800 stream (30 frames).
  public static let large = "testsrc_1280x800"
  /// The 640×400 stream, a format change after ``large``.
  public static let small = "testsrc_640x400"
  /// Loads a bundled stream.
  public init(named name: String, streamID: UInt32 = 1, formatChanged: Bool = false) throws(FixtureStreamError) {
    try self.init(named: name, streamID: streamID, formatChanged: formatChanged, in: .module)
  }
  init(named name: String, streamID: UInt32 = 1, formatChanged: Bool = false, in resources: Bundle) throws(FixtureStreamError) {
    guard let streamURL = resources.url(forResource: name, withExtension: "annexb"),
      let indexURL = resources.url(forResource: name + ".frames", withExtension: "json") else { throw .missingResource(name) }
    let (stream, index): (Data, Data)
    do { (stream, index) = (try Data(contentsOf: streamURL), try Data(contentsOf: indexURL)) } catch { throw .malformed(String(describing: error)) }
    try self.init(annexB: stream, index: index, streamID: streamID, formatChanged: formatChanged)
  }
  /// Parses a stream and its `.frames.json` index.
  public init(annexB: Data, index: Data, streamID: UInt32, formatChanged: Bool) throws(FixtureStreamError) {
    let manifest: Manifest
    do { manifest = try JSONDecoder().decode(Manifest.self, from: index) } catch { throw .malformed(String(describing: error)) }
    (width, height, frames) = (manifest.width, manifest.height, [])
    for entry in manifest.frames {
      guard entry.offset >= 0, entry.length > 0, entry.offset + entry.length <= annexB.count else { throw .malformed("frame \(entry.index) is outside the stream") }
      let start = annexB.startIndex + entry.offset
      frames.append(try Self.frame(annexB[start..<start + entry.length], entry: entry, streamID: streamID, formatChanged: formatChanged && entry.keyframe))
    }
    guard frames.first?.keyframe == true else { throw .malformed("the first frame is a delta") }
  }
  /// The NAL units of an Annex-B access unit, without start codes.
  public static func nalUnits(_ unit: Data) -> [Data] {
    let bytes = [UInt8](unit)
    var (starts, idx): ([(code: Int, payload: Int)], Int) = ([], 0)
    while idx + 3 <= bytes.count {
      if bytes[idx] == 0, bytes[idx + 1] == 0, bytes[idx + 2] == 1 {
        starts.append((idx > 0 && bytes[idx - 1] == 0 ? idx - 1 : idx, idx + 3))
        idx += 3
      } else { idx += 1 }
    }
    return starts.enumerated().map { pos, start in Data(bytes[start.payload..<(pos + 1 < starts.count ? starts[pos + 1].code : bytes.count)]) }
  }
  private static func frame(_ unit: Data, entry: FixtureFrameEntry, streamID: UInt32, formatChanged: Bool) throws(FixtureStreamError) -> VideoFrame {
    var (sps, pps): (Data?, Data?) = (nil, nil)
    var avcc = Data()
    for nal in nalUnits(unit) {
      guard let hdr = nal.first else { continue }
      switch hdr & 0x1F {
      case 7: sps = nal
      case 8: pps = nal
      case 6, 9: continue
      default:
        let len = UInt32(nal.count)
        avcc.append(contentsOf: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: len >> $0) })
        avcc.append(nal)
      }
    }
    var params: H264ParameterSets?
    if entry.keyframe {
      guard let sps, let pps else { throw .malformed("keyframe \(entry.index) has no SPS/PPS") }
      params = H264ParameterSets(sps: sps, pps: pps)
    }
    return VideoFrame(streamId: streamID, keyframe: entry.keyframe, ptsUs: entry.ptsMicroseconds, params: params, formatChanged: formatChanged, avcc: avcc)
  }
  private struct Manifest: Decodable {
    var width: Int
    var height: Int
    var frames: [FixtureFrameEntry]
  }
}
private nonisolated struct FixtureFrameEntry: Decodable {
  var index: Int
  var offset: Int
  var length: Int
  var keyframe: Bool
  var ptsMicroseconds: UInt64
  enum CodingKeys: String, CodingKey {
    case index, offset, length, keyframe
    case ptsMicroseconds = "pts_us"
  }
}
extension RemoteBrowserTabController {
  /// A local fixture with recorded video. Navigating to a URL containing "small" plays 640×400.
  public static func fixture(id: String = "btab_fixture", url: String = "https://example.com/") -> RemoteBrowserTabController {
    FixtureRemoteBrowser.shared.addTab(id: id, url: url)
    let store = RemoteBrowserStore(sessionID: "fixture", tabID: id)
    store.attach(using: FixtureRemoteBrowser.shared, mode: .control, hostID: nil)
    return RemoteBrowserTabController(store: store)
  }
}
