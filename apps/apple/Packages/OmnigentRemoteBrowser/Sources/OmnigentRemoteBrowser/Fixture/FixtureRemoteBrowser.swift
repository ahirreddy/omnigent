public import Foundation
public import OmnigentCoreFFI
import Synchronization

/// Errors from the fixture host.
nonisolated public enum FixtureRemoteBrowserError: Error, Hashable, Sendable,
  CustomStringConvertible
{
  /// The tab does not exist.
  case tabNotFound(String)

  /// A readable message.
  public var description: String {
    switch self {
    case .tabNotFound(let id): "The remote tab \(id) does not exist."
    }
  }
}

/// A stand-in remote browser host for previews, the playground, the gallery and tests: it keeps
/// tabs in memory and plays the recorded H.264 fixtures as their video. Tabs it does not know
/// (for example after a relaunch) attach and then close, as a host reports a tab that is gone.
public final class FixtureRemoteBrowser: RemoteBrowserConnecting {
  /// One host for the process, so tabs survive moving between windows.
  public static let shared = FixtureRemoteBrowser()

  private struct Tab: Sendable {
    var url: String
    var profile: String
  }

  private let tabs = Mutex<[String: Tab]>([:])
  private let profileList: [RemoteBrowserProfile]
  private let latency: Duration
  private let resources: Bundle

  /// Creates a host.
  /// - Parameters:
  ///   - profiles: The machine's profiles.
  ///   - latency: Simulated connect and request latency.
  public nonisolated convenience init(
    profiles: [RemoteBrowserProfile] = [
      RemoteBrowserProfile(name: "default", running: true),
      RemoteBrowserProfile(name: "work", running: false),
    ],
    latency: Duration = .milliseconds(120)
  ) {
    self.init(profiles: profiles, latency: latency, resources: .module)
  }

  /// A host playing the streams in `resources`, so a test can leave some out.
  nonisolated init(profiles: [RemoteBrowserProfile], latency: Duration, resources: Bundle) {
    profileList = profiles
    self.latency = latency
    self.resources = resources
  }

  /// Adds a tab directly, for scenarios that start with one open.
  /// - Parameters:
  ///   - id: The tab id.
  ///   - url: Its URL.
  ///   - profile: Its profile.
  public nonisolated func addTab(id: String, url: String, profile: String = "default") {
    tabs.withLock { $0[id] = Tab(url: url, profile: profile) }
  }

  /// The profiles.
  public nonisolated func profiles(sessionID: String) async throws -> [RemoteBrowserProfile] {
    try await Task.sleep(for: latency)
    return profileList
  }

  /// Creates a tab.
  public nonisolated func createTab(sessionID: String, url: String?, profile: String?)
    async throws -> RemoteBrowserTab
  {
    try await Task.sleep(for: latency)
    let id = "btab_" + UUID().uuidString.prefix(8).lowercased()
    let tab = Tab(url: url ?? "https://example.com/", profile: profile ?? "default")
    tabs.withLock { $0[id] = tab }
    let title = Self.title(for: tab.url)
    return RemoteBrowserTab(
      id: id, sessionId: sessionID, name: title, url: tab.url, title: title, loading: true,
      owner: .user, needsAttention: false, profile: tab.profile, createdBy: .user,
      canGoBack: false, canGoForward: false, thumbnailUrl: nil)
  }

  /// Closes a tab.
  public nonisolated func closeTab(sessionID: String, tabID: String) async throws {
    try await Task.sleep(for: latency)
    let removed = tabs.withLock { $0.removeValue(forKey: tabID) }
    guard removed != nil else { throw FixtureRemoteBrowserError.tabNotFound(tabID) }
  }

  /// Attaches to a tab.
  public nonisolated func attach(
    sessionID: String, tabID: String, mode: RemoteBrowserMode, hostID: String?,
    listener: any RemoteBrowserListener
  ) -> any RemoteBrowserDriverProtocol {
    let tab = tabs.withLock { $0[tabID] }
    var start = RemoteBrowserSnapshot.initial(url: tab?.url ?? "", profile: tab?.profile ?? "")
    start.nav?.title = tab.map { Self.title(for: $0.url) } ?? ""
    start.mode = mode
    return FixtureRemoteBrowserDriver(
      start: start, tabExists: tab != nil, latency: latency, resources: resources,
      listener: listener)
  }

  /// A page title for a fixture URL: its host without `www.`.
  /// - Parameter url: The URL.
  /// - Returns: The title.
  public nonisolated static func title(for url: String) -> String {
    guard var host = URL(string: url)?.host(), !host.isEmpty else { return url }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    return host
  }
}

/// Plays a fixture stream as one attached tab: connects, sends a snapshot, then video at 15 fps
/// while visible; navigation animates progress, and a URL containing `small` switches to the
/// 640×400 stream (a format change). In control mode the user holds control from the start.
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
  private static let frameInterval = Duration.milliseconds(66)

  nonisolated init(
    start: RemoteBrowserSnapshot, tabExists: Bool, latency: Duration, resources: Bundle,
    listener: any RemoteBrowserListener
  ) {
    var snapshot = start
    snapshot.connection = .connecting
    let control = start.mode == .control
    snapshot.control = RemoteBrowserControl(
      owner: control ? .user : .agent, holder: control ? .this : .nobody, userId: nil,
      handoff: nil)
    snapshot.capabilities = RemoteBrowserCapabilities(
      viewportScope: true, mobileEmulation: true, edit: true, selection: true,
      scrollMetrics: true, touch: true)
    state = Mutex(State(snapshot: snapshot, tabExists: tabExists))
    self.latency = latency
    self.resources = resources
    self.listener = listener
  }

  /// What the driver received, oldest first, for tests and the gallery.
  public nonisolated var inputLog: [String] { state.withLock { $0.inputLog } }

  /// The recorded v1 host has no session-scoped pages.
  public nonisolated func chromeTab(action: ChromeBrowserAction) {}

  /// Connects and starts playing.
  public nonisolated func start() {
    let snapshot = state.withLock { state -> RemoteBrowserSnapshot? in
      guard !state.running else { return nil }
      state.running = true
      return state.snapshot
    }
    guard let snapshot else { return }
    listener.onState(snapshot: snapshot)
    let task = Task.detached { [self] in await play() }
    state.withLock { $0.playback = task }
  }

  /// Stops playing for good.
  public nonisolated func stop() {
    let (task, snapshot): (Task<Void, Never>?, RemoteBrowserSnapshot) = state.withLock { state in
      state.running = false
      state.snapshot.connection = .stopped
      defer { state.playback = nil }
      return (state.playback, state.snapshot)
    }
    task?.cancel()
    listener.onState(snapshot: snapshot)
  }

  /// Records the call; the fixture never waits to reconnect.
  public nonisolated func foreground() {
    log("foreground")
  }

  /// Pauses or resumes video.
  public nonisolated func setVisible(visible: Bool) {
    state.withLock {
      $0.visible = visible
      if visible { $0.frameIndex = 0 }
    }
  }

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
      listener.onNotice(
        notice: RemoteBrowserNotice(
          message: FixtureStreamError.missingResource("thumbnail_320x200.jpg").description,
          userFacing: false))
      return
    }
    do {
      listener.onStill(still: StillImage(kind: kind, ptsUs: 0, jpeg: try Data(contentsOf: url)))
    } catch {
      listener.onNotice(
        notice: RemoteBrowserNotice(message: String(describing: error), userFacing: false))
    }
  }

  /// Records clicks and changes the cursor by region.
  public nonisolated func mouse(input: MouseInput) throws {
    let cursor = input.y < 120 ? "pointer" : (input.x < 640 ? "text" : "default")
    let changed = state.withLock { state -> RemoteBrowserSnapshot? in
      if input.kind != .move {
        state.inputLog.append("mouse \(input.kind) \(Int(input.x)),\(Int(input.y))")
      }
      guard state.snapshot.cursor.keyword != cursor else { return nil }
      state.snapshot.cursor = RemoteBrowserCursor(keyword: cursor, custom: nil)
      return state.snapshot
    }
    if let changed { listener.onState(snapshot: changed) }
  }

  /// Records the key.
  public nonisolated func key(input: KeyInput) throws {
    log("key \(input.kind) \(input.key)")
  }

  /// Records the operation.
  public nonisolated func ime(input: ImeInput) throws {
    log("ime \(input.op) \(input.text ?? "")")
  }

  /// Navigates the fixture history.
  public nonisolated func nav(op command: NavOp, url: String?) throws {
    var streamError: FixtureStreamError?
    let snapshot = state.withLock { state in
      if Self.navigate(&state, command, url: url) {
        streamError = Self.switchStreamIfNeeded(&state, resources: resources)
      }
      return state.snapshot
    }
    listener.onState(snapshot: snapshot)
    if let streamError {
      listener.onNotice(
        notice: RemoteBrowserNotice(message: streamError.description, userFacing: false))
    }
  }

  /// Records the size; the fixture viewport is fixed.
  public nonisolated func resize(viewport: RemoteViewport) throws {
    log("resize \(viewport.width)x\(viewport.height)")
  }

  /// Records the wanted viewport and reports it applied, as a v1.1 host does.
  public nonisolated func setViewport(request: RemoteViewportRequest?) throws {
    let snapshot = state.withLock { state in
      let agent = state.snapshot.agentViewport ?? state.snapshot.viewport
      if let request {
        state.inputLog.append(
          "viewport \(request.viewport.width)x\(request.viewport.height) \(request.mobile)")
        state.snapshot.viewport = request.viewport
        state.snapshot.viewportScope = .control
        state.snapshot.mobile = request.mobile
        state.snapshot.agentViewport = agent
      } else {
        state.inputLog.append("viewport agent")
        state.snapshot.viewport = agent
        state.snapshot.viewportScope = .tab
        state.snapshot.mobile = .off
        state.snapshot.agentViewport = nil
      }
      return state.snapshot
    }
    listener.onState(snapshot: snapshot)
  }

  /// Records the command; copy and cut answer with a fixed selection.
  public nonisolated func edit(op command: RemoteEditOp, text: String?) throws {
    log("edit \(command)\(text.map { " \($0)" } ?? "")")
    if command == .copy || command == .cut {
      listener.onClipboard(op: command, text: "fixture selection")
    }
  }

  /// Records the touch.
  public nonisolated func touch(input: TouchInput) throws {
    log("touch \(input.kind) \(Int(input.x)),\(Int(input.y))")
  }

  /// Gives this client control.
  public nonisolated func takeControl() {
    setControl(RemoteBrowserControl(owner: .user, holder: .this, userId: nil, handoff: nil))
  }

  /// Hands control to the agent.
  public nonisolated func releaseControl() {
    setControl(RemoteBrowserControl(owner: .agent, holder: .nobody, userId: nil, handoff: nil))
  }

  /// Records the reply.
  public nonisolated func replyDialog(id: String, accept: Bool, text: String?) {
    log("dialog \(id) \(accept)")
  }

  /// Records the call.
  public nonisolated func updateSettings(update: RemoteBrowserSettingsUpdate) {
    log("settings")
  }

  private nonisolated func setControl(_ control: RemoteBrowserControl) {
    let snapshot = state.withLock {
      $0.snapshot.control = control
      return $0.snapshot
    }
    listener.onState(snapshot: snapshot)
  }

  private nonisolated func log(_ entry: String) {
    state.withLock { $0.inputLog.append(entry) }
  }

  private nonisolated func play() async {
    do {
      try await Task.sleep(for: latency)
    } catch {
      return  // Stopped while connecting.
    }
    guard connect() else { return }
    repeat {
      let (frame, progressed) = state.withLock { state in Self.tick(&state) }
      if let progressed { listener.onState(snapshot: progressed) }
      if let frame { listener.onVideo(frame: frame) }
    } while await Self.waitForNextFrame()
  }

  /// Waits one frame; false once the playback is cancelled.
  private nonisolated static func waitForNextFrame() async -> Bool {
    do {
      try await Task.sleep(for: frameInterval)
      return true
    } catch {
      return false
    }
  }

  /// Attaches, or reports the tab gone or the fixture unreadable; `true` when attached.
  private nonisolated func connect() -> Bool {
    guard state.withLock({ $0.tabExists }) else {
      let closed = state.withLock {
        $0.snapshot.connection = .closed(reason: .tabEnded(reason: .closed, detail: "tab_closed"))
        $0.running = false
        return $0.snapshot
      }
      listener.onState(snapshot: closed)
      listener.onClosed(reason: .closed)
      return false
    }
    do throws(FixtureStreamError) {
      let stream = try FixtureVideoStream(named: FixtureVideoStream.large, in: resources)
      let attached = state.withLock {
        $0.stream = $0.stream ?? stream
        $0.snapshot.connection = .attached(mode: $0.snapshot.mode ?? .view)
        $0.snapshot.viewport = Self.viewport(stream)
        return $0.snapshot
      }
      listener.onState(snapshot: attached)
      return true
    } catch {
      let failed = state.withLock {
        $0.snapshot.connection = .failed(
          failure: .unrecoverable(error: .InvalidState(message: error.description)),
          message: error.description, requiresSignIn: false)
        return $0.snapshot
      }
      listener.onState(snapshot: failed)
      return false
    }
  }
}

// MARK: State transitions

extension FixtureRemoteBrowserDriver {
  /// Applies a navigation to the fixture's history; `false` when nothing changed.
  private nonisolated static func navigate(_ state: inout State, _ command: NavOp, url: String?)
    -> Bool
  {
    guard var nav = state.snapshot.nav else { return false }
    switch command {
    case .navigate:
      state.back.append(nav.url)
      state.forward.removeAll()
      nav.url = url ?? nav.url
    case .back:
      guard let previous = state.back.popLast() else { return false }
      state.forward.append(nav.url)
      nav.url = previous
    case .forward:
      guard let next = state.forward.popLast() else { return false }
      state.back.append(nav.url)
      nav.url = next
    case .reload:
      break
    case .stop:
      nav.loading = false
      nav.progress = 1
      state.snapshot.nav = nav
      return false
    }
    nav.title = FixtureRemoteBrowser.title(for: nav.url)
    nav.loading = true
    nav.progress = 0.1
    nav.canGoBack = !state.back.isEmpty
    nav.canGoForward = !state.forward.isEmpty
    state.snapshot.nav = nav
    state.inputLog.append("nav \(command) \(url ?? "")")
    return true
  }

  /// Plays the small stream for URLs containing `small`, the large one otherwise.
  private nonisolated static func switchStreamIfNeeded(_ state: inout State, resources: Bundle)
    -> FixtureStreamError?
  {
    let wantsSmall = state.snapshot.nav?.url.contains("small") == true
    guard wantsSmall != (state.stream?.width == 640) else { return nil }
    state.streamID += 1
    state.frameIndex = 0
    do throws(FixtureStreamError) {
      state.stream = try FixtureVideoStream(
        named: wantsSmall ? FixtureVideoStream.small : FixtureVideoStream.large,
        streamID: state.streamID, formatChanged: true, in: resources)
      return nil
    } catch {
      return error
    }
  }

  /// One frame interval: advances loading progress and picks the next frame while visible.
  private nonisolated static func tick(_ state: inout State)
    -> (VideoFrame?, RemoteBrowserSnapshot?)
  {
    var progressed: RemoteBrowserSnapshot?
    if var nav = state.snapshot.nav, nav.loading {
      nav.progress = min(1, nav.progress + 0.15)
      nav.loading = nav.progress < 1
      state.snapshot.nav = nav
      state.snapshot.viewport = state.stream.map(viewport) ?? state.snapshot.viewport
      progressed = state.snapshot
    }
    guard state.visible, let stream = state.stream, !stream.frames.isEmpty else {
      return (nil, progressed)
    }
    let frame = stream.frames[state.frameIndex % stream.frames.count]
    state.frameIndex = (state.frameIndex + 1) % stream.frames.count
    return (frame, progressed)
  }

  private nonisolated static func viewport(_ stream: FixtureVideoStream) -> RemoteViewport {
    RemoteViewport(width: UInt32(stream.width), height: UInt32(stream.height), dpr: 1)
  }
}

/// Why a fixture stream could not load.
nonisolated public enum FixtureStreamError: Error, Hashable, Sendable, CustomStringConvertible {
  /// A resource is missing from the bundle.
  case missingResource(String)
  /// The index or stream is malformed.
  case malformed(String)

  /// A readable message.
  public var description: String {
    switch self {
    case .missingResource(let name): "The fixture \(name) is not in the bundle."
    case .malformed(let detail): "The fixture is malformed: \(detail)"
    }
  }
}

/// A recorded H.264 stream from `client-core/fixtures/remote_browser/h264`, converted to the
/// frames the core delivers (AVCC, SPS/PPS split out, AUD and SEI dropped). In the app the core
/// does this conversion; this copy exists only to play fixtures without it.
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
  /// - Parameters:
  ///   - name: ``large`` or ``small``.
  ///   - streamID: The stream id to stamp on its frames.
  ///   - formatChanged: Mark the keyframe as a format change.
  /// - Throws: ``FixtureStreamError``.
  public init(named name: String, streamID: UInt32 = 1, formatChanged: Bool = false)
    throws(FixtureStreamError)
  {
    try self.init(named: name, streamID: streamID, formatChanged: formatChanged, in: .module)
  }

  /// Loads a stream from `resources`.
  init(named name: String, streamID: UInt32 = 1, formatChanged: Bool = false, in resources: Bundle)
    throws(FixtureStreamError)
  {
    guard let streamURL = resources.url(forResource: name, withExtension: "annexb"),
      let indexURL = resources.url(forResource: name + ".frames", withExtension: "json")
    else { throw .missingResource(name) }
    let stream: Data
    let index: Data
    do {
      stream = try Data(contentsOf: streamURL)
      index = try Data(contentsOf: indexURL)
    } catch {
      throw .malformed(String(describing: error))
    }
    try self.init(
      annexB: stream, index: index, streamID: streamID, formatChanged: formatChanged)
  }

  /// Parses a stream and its `.frames.json` index.
  /// - Parameters:
  ///   - annexB: The elementary stream.
  ///   - index: The index JSON.
  ///   - streamID: The stream id.
  ///   - formatChanged: Mark the keyframe as a format change.
  /// - Throws: ``FixtureStreamError/malformed(_:)``.
  public init(annexB: Data, index: Data, streamID: UInt32, formatChanged: Bool)
    throws(FixtureStreamError)
  {
    let manifest: Manifest
    do {
      manifest = try JSONDecoder().decode(Manifest.self, from: index)
    } catch {
      throw .malformed(String(describing: error))
    }
    width = manifest.width
    height = manifest.height
    frames = []
    for entry in manifest.frames {
      guard entry.offset >= 0, entry.length > 0, entry.offset + entry.length <= annexB.count else {
        throw .malformed("frame \(entry.index) is outside the stream")
      }
      let start = annexB.startIndex + entry.offset
      let unit = annexB[start..<start + entry.length]
      frames.append(
        try Self.frame(
          unit, entry: entry, streamID: streamID, formatChanged: formatChanged && entry.keyframe))
    }
    guard frames.first?.keyframe == true else { throw .malformed("the first frame is a delta") }
  }

  /// The NAL units of an Annex-B access unit, without start codes.
  /// - Parameter unit: The access unit.
  /// - Returns: The NAL units.
  public static func nalUnits(_ unit: Data) -> [Data] {
    let bytes = [UInt8](unit)
    var starts: [(code: Int, payload: Int)] = []
    var index = 0
    while index + 3 <= bytes.count {
      if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
        let code = index > 0 && bytes[index - 1] == 0 ? index - 1 : index
        starts.append((code, index + 3))
        index += 3
      } else {
        index += 1
      }
    }
    return starts.enumerated().map { position, start in
      let end = position + 1 < starts.count ? starts[position + 1].code : bytes.count
      return Data(bytes[start.payload..<end])
    }
  }

  private static func frame(
    _ unit: Data, entry: FixtureFrameEntry, streamID: UInt32, formatChanged: Bool
  ) throws(FixtureStreamError) -> VideoFrame {
    var sps: Data?
    var pps: Data?
    var avcc = Data()
    for nal in nalUnits(unit) {
      guard let header = nal.first else { continue }
      switch header & 0x1F {
      case 7: sps = nal
      case 8: pps = nal
      case 6, 9: continue  // SEI and access unit delimiters are not decoded.
      default:
        let length = UInt32(nal.count)
        avcc.append(contentsOf: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: length >> $0) })
        avcc.append(nal)
      }
    }
    var parameterSets: H264ParameterSets?
    if entry.keyframe {
      guard let sps, let pps else { throw .malformed("keyframe \(entry.index) has no SPS/PPS") }
      parameterSets = H264ParameterSets(sps: sps, pps: pps)
    }
    return VideoFrame(
      streamId: streamID, keyframe: entry.keyframe, ptsUs: entry.ptsMicroseconds,
      params: parameterSets, formatChanged: formatChanged, avcc: avcc)
  }

  private struct Manifest: Decodable {
    var width: Int
    var height: Int
    var frames: [FixtureFrameEntry]
  }
}

/// One access unit in a fixture's `.frames.json`.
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
  public static func fixture(
    id: String = "btab_fixture", url: String = "https://example.com/"
  ) -> RemoteBrowserTabController {
    FixtureRemoteBrowser.shared.addTab(id: id, url: url)
    let store = RemoteBrowserStore(sessionID: "fixture", tabID: id)
    store.attach(using: FixtureRemoteBrowser.shared, mode: .control, hostID: nil)
    return RemoteBrowserTabController(store: store)
  }
}
