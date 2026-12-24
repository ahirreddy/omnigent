import CoreMedia
import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Testing

@testable import OmnigentRemoteBrowser

/// The fixture host other tests and previews lean on: input recording, history, edits, and stills.
@MainActor
@Suite("Fixture remote browser driver")
struct FixtureDriverLogicTests {
  private func attached() async throws -> (RemoteBrowserStore, FixtureRemoteBrowserDriver) {
    let host = FixtureRemoteBrowser(latency: .milliseconds(1))
    host.addTab(id: "t", url: "https://example.com/")
    let store = RemoteBrowserStore(sessionID: "s", tabID: "t")
    store.pasteboard = MemoryPasteboard()
    store.attach(using: host, mode: .control, hostID: nil)
    #expect(try await eventually(seconds: 2) { store.canSendInput })
    return (store, try #require(store.fixtureDriver))
  }

  @Test("Input reaches the log, cursor follows pointer regions, and edits/stills/control work")
  func inputEditsAndControl() async throws {
    let (store, driver) = try await attached()
    store.send(
      MouseInput(
        kind: .down, x: 10, y: 10, button: .left, clicks: 1, modifiers: 0, dx: 0, dy: 0))
    #expect(driver.inputLog.contains("mouse down 10,10"))
    #expect(try await eventually(seconds: 2) { store.snapshot.cursor.keyword == "pointer" })
    store.send(
      MouseInput(kind: .move, x: 700, y: 500, button: nil, clicks: 0, modifiers: 0, dx: 0, dy: 0))
    #expect(try await eventually(seconds: 2) { store.snapshot.cursor.keyword == "default" })
    store.send(
      KeyInput(
        kind: .char, macKeyCode: nil, hidUsage: nil, code: nil, key: "a", text: "a", modifiers: 0,
        repeat: false))
    store.send(ImeInput(op: .commit, text: "\u{1F600}", selection: nil, replacement: nil))
    store.send(
      TouchInput(kind: .start, id: 1, x: 5, y: 6, radius: nil, pressure: nil, modifiers: 0))
    #expect(driver.inputLog.suffix(3) == ["key char a", "ime commit \u{1F600}", "touch start 5,6"])

    let board = try #require(store.pasteboard as? MemoryPasteboard)
    store.copy()
    #expect(try await eventually(seconds: 2) { board.text == "fixture selection" })
    board.text = "typed"
    store.paste()
    #expect(driver.inputLog.last == "edit paste typed")
    store.requestStill(.thumbnail)
    #expect(try await eventually(seconds: 2) { store.still?.jpeg.isEmpty == false })
    store.releaseControl()
    #expect(try await eventually(seconds: 2) { !store.canSendInput })
    store.takeControl()
    #expect(try await eventually(seconds: 2) { store.canSendInput })
    store.detach()
    #expect(try await eventually(seconds: 2) { store.snapshot.connection == .stopped })
  }

  @Test("History moves back and forward, and empty bounds stay put")
  func history() async throws {
    let (store, _) = try await attached()
    store.navigate(.back)
    store.navigate(.forward)
    #expect(store.navigation.url == "https://example.com/")
    #expect(store.submitAddress("https://one.example/"))
    #expect(try await eventually(seconds: 2) { store.navigation.url == "https://one.example/" })
    #expect(store.navigation.canGoBack)
    store.navigate(.back)
    #expect(try await eventually(seconds: 2) { store.navigation.url == "https://example.com/" })
    #expect(store.navigation.canGoForward)
    store.navigate(.forward)
    #expect(try await eventually(seconds: 2) { store.navigation.url == "https://one.example/" })
    store.navigate(.reload)
    store.navigate(.stop)
    #expect(try await eventually(seconds: 2) { !store.navigation.loading })
    store.detach()
  }
}

/// A temporary folder read as a resource bundle for missing/malformed fixture stream tests.
private struct FixtureFolder {
  let url = FileManager.default.temporaryDirectory
    .appending(path: "fixture-resources-\(UUID().uuidString)", directoryHint: .isDirectory)

  init() throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  var bundle: Bundle {
    get throws { try #require(Bundle(url: url)) }
  }

  static func readAgain(_ folder: Self) throws -> Bundle {
    let copy = try Self()
    try FileManager.default.removeItem(at: copy.url)
    try FileManager.default.copyItem(at: folder.url, to: copy.url)
    return try copy.bundle
  }

  func addStream(_ name: String) throws {
    let recorded = SharedFixtures.directory.appending(path: "h264")
    for file in ["\(name).annexb", "\(name).frames.json"] {
      try FileManager.default.copyItem(
        at: recorded.appending(path: file), to: url.appending(path: file))
    }
  }

  func addUnreadable(_ file: String) throws {
    try FileManager.default.createDirectory(
      at: url.appending(path: file), withIntermediateDirectories: true)
  }

  func remove() {
    try? FileManager.default.removeItem(at: url)
  }
}

@MainActor
@Suite("Fixture host without its files", .serialized)
struct FixtureResourceFailureTests {
  private func driver(_ resources: Bundle, events: RecordingBrowserListener)
    -> any RemoteBrowserDriverProtocol
  {
    let host = FixtureRemoteBrowser(profiles: [], latency: .milliseconds(1), resources: resources)
    host.addTab(id: "t", url: "https://example.com/")
    return host.attach(sessionID: "s", tabID: "t", mode: .control, hostID: nil, listener: events)
  }

  @Test("missing or malformed fixture streams fail cleanly or report a notice")
  func missingAndMalformedStreams() async throws {
    let folder = try FixtureFolder()
    defer { folder.remove() }
    let name = FixtureVideoStream.large
    #expect(throws: FixtureStreamError.missingResource(name)) {
      try FixtureVideoStream(named: name, in: try folder.bundle)
    }

    let events = RecordingBrowserListener()
    let missingDriver = driver(try folder.bundle, events: events)
    defer { missingDriver.stop() }
    missingDriver.start()
    #expect(
      try await eventually(seconds: 2) {
        if case .failed = events.lastState?.connection { true } else { false }
      })
    if case .failed(_, let message, let requiresSignIn)? = events.lastState?.connection {
      #expect(message.contains(name) && !requiresSignIn)
    }

    try folder.addUnreadable("\(name).annexb")
    try folder.addUnreadable("\(name).frames.json")
    #expect {
      try FixtureVideoStream(named: name, in: try FixtureFolder.readAgain(folder))
    } throws: { error in
      if case .malformed = error as? FixtureStreamError { true } else { false }
    }
    #expect(throws: FixtureStreamError.self) {
      try FixtureVideoStream(
        annexB: Data(), index: Data("not json".utf8), streamID: 1, formatChanged: false)
    }
    let outside =
      #"{"width":1,"height":1,"frames":[{"index":0,"offset":0,"length":9,"keyframe":true,"pts_us":0}]}"#
    #expect(throws: FixtureStreamError.self) {
      try FixtureVideoStream(
        annexB: Data(), index: Data(outside.utf8), streamID: 1, formatChanged: false)
    }
  }

  @Test("navigating to the small stream without its files keeps playing and posts a notice")
  func noSmallStream() async throws {
    let folder = try FixtureFolder()
    defer { folder.remove() }
    try folder.addStream(FixtureVideoStream.large)
    let events = RecordingBrowserListener()
    let driver = driver(try folder.bundle, events: events)
    defer { driver.stop() }
    driver.start()
    #expect(
      try await eventually(seconds: 2) {
        if case .attached = events.lastState?.connection { true } else { false }
      })
    try driver.nav(op: .navigate, url: "https://small.example/")
    #expect(try await eventually(seconds: 2) { !events.noticeMessages.isEmpty })
    #expect(events.noticeMessages.first?.contains(FixtureVideoStream.small) == true)
    guard case .attached = events.lastState?.connection else {
      Issue.record("expected to stay attached")
      return
    }
  }
}

private struct DecoderDied: Error, CustomStringConvertible {
  var description: String { "the decoder died" }
}

@MainActor
@Suite("Decoder recovery")
struct DecoderRecoveryTests {
  private func renderer() throws -> (RemoteVideoRenderer, FixtureVideoStream) {
    let stream = try SharedFixtures.stream(FixtureVideoStream.large)
    let renderer = RemoteVideoRenderer()
    renderer.enqueue(stream.frames[0])
    #expect(renderer.framesEnqueued == 1)
    return (renderer, stream)
  }

  @Test("a failed decoder reports why, asks for one keyframe, and drops deltas until it arrives")
  func failedDecoder() throws {
    let (renderer, stream) = try renderer()
    var requests: [KeyframeReason] = []
    renderer.requestKeyframe = { requests.append($0) }
    renderer.recover(failed: true, error: DecoderDied(), needsFlush: true)
    #expect(renderer.lastError == "the decoder died")
    #expect(requests == [.decoderError])
    renderer.recover(failed: true, error: nil, needsFlush: false)
    #expect(renderer.lastError == "unknown decoder error")
    #expect(requests == [.decoderError])
    renderer.enqueue(stream.frames[1])
    #expect(renderer.framesEnqueued == 1)
    renderer.enqueue(stream.frames[0])
    #expect(renderer.framesEnqueued == 2)
    #expect(renderer.lastError == nil)
  }

  @Test("a required flush asks for a keyframe without calling it an error")
  func requiredFlush() throws {
    let (renderer, _) = try renderer()
    var requests: [KeyframeReason] = []
    renderer.requestKeyframe = { requests.append($0) }
    renderer.recover(failed: false, error: nil, needsFlush: false)
    #expect(requests.isEmpty)
    renderer.recover(failed: false, error: nil, needsFlush: true)
    #expect(requests == [.flush])
    #expect(renderer.lastError == nil)
  }

  @Test("an unsupported format reports that no hardware decoder session was made")
  func noHardwareDecoder() throws {
    var format: CMVideoFormatDescription?
    let made = unsafe CMVideoFormatDescriptionCreate(
      allocator: nil, codecType: 0x7878_7878, width: 16, height: 16, extensions: nil,
      formatDescriptionOut: &format)
    #expect(made == noErr)
    let report = HardwareDecodeReport.probe(try #require(format))
    #expect(!report.sessionCreated && !report.usingHardware && report.status != noErr)
  }
}

/// Video and input end to end: live server when env vars are set, plus loopback reconnect/cleanup.
@MainActor
@Suite("Remote browser end to end", .serialized)
struct RemoteBrowserE2ETests {
  private let toggleBox = (x: 1050.0, y: 190.0)

  @Test(.enabled(if: LiveHost.current != nil)) func videoInputNavigationAndControl() async throws {
    let live = try #require(LiveHost.current)
    let core = try Self.core()
    defer { core.shutdown() }
    let phase = try await core.connect(serverUrl: live.server, expectedUserId: nil)
    guard case .connected = phase else { throw E2EError("not connected: \(phase)") }
    let connector = CoreRemoteBrowserConnector(core: core)
    var closing: E2ESession?
    defer { closing?.driver.stop() }
    try await live.withTab(using: connector, url: live.page) { tab in
      let session = E2ESession(core: core, sessionID: live.sessionID, tabID: tab.id)
      defer { session.driver.stop() }

      try await session.waitForPage()
      let hardware = try #require(session.listener.hardware)
      #expect(hardware.usingHardware, "\(hardware)")

      session.driver.takeControl()
      #expect(try await eventually(seconds: 10) { session.holdsControl })
      let wasRed = try #require(session.listener.frames.last).box.isRed
      let clickStart = ContinuousClock.now
      try session.click(x: toggleBox.x, y: toggleBox.y)
      _ = try await session.frame(after: clickStart, seconds: 5) { $0.box.isRed != wasRed }

      try session.click(x: 300, y: 70)
      let typeStart = ContinuousClock.now
      try session.type("hello", macKeyCodes: [4, 14, 37, 37, 31])
      #expect(try await eventually(seconds: 10) { session.title == "RB test page | typed:hello" })
      _ = try await session.frame(after: typeStart, seconds: 5) { $0.fieldHasText }

      try session.click(x: 150, y: 207)
      #expect(try await eventually(seconds: 10) { session.title == "RB second page" })
      try session.driver.nav(op: .back, url: nil)
      #expect(try await eventually(seconds: 10) { session.title.hasPrefix("RB test page") })

      session.driver.releaseControl()
      #expect(
        try await eventually(seconds: 10) {
          session.listener.snapshot?.control?.owner == .agent
            && session.listener.snapshot?.control?.holder == .nobody
        })
      #expect(session.listener.errors.isEmpty, "decode errors: \(session.listener.errors)")

      session.driver.stop()
      let again = E2ESession(core: core, sessionID: live.sessionID, tabID: tab.id)
      closing = again
      #expect(try await eventually(seconds: 20) { again.listener.frames.first?.keyframe == true })
    }
    #expect(try await eventually(seconds: 20) { closing?.listener.closed != nil })
  }

  @Test func anUnexpectedCloseBacksOffAndResumesVideoOnTheSameDriver() async throws {
    let server = try await MockWebSocketServer.start()
    defer { server.stop() }
    let core = try loopbackCore()
    defer { core.shutdown() }
    let phase = try await core.connect(
      serverUrl: "http://127.0.0.1:\(server.port)", expectedUserId: nil)
    guard case .connected = phase else { throw E2EError("not connected: \(phase)") }
    let events = RecordingBrowserListener()
    let driver = core.remoteBrowserAttach(
      sessionId: "session", tabId: "btab_7f3a9c2e", mode: .control, hostId: nil, listener: events)
    driver.start()
    defer { driver.stop() }
    let fixtures = SharedFixtures.directory
    let hello = try String(
      contentsOf: fixtures.appending(path: "messages/host_to_client/hello.json"), encoding: .utf8)
    let keyframe = try Data(contentsOf: fixtures.appending(path: "binary_frames/h264_idr.bin"))
    func hellos() -> Int { server.receivedTexts.filter { $0.contains(#""type":"hello""#) }.count }
    try #require(try await eventually(seconds: 5) { hellos() == 1 })
    try await server.sendText(hello)
    try await server.sendBinary(keyframe)
    try #require(try await eventually(seconds: 5) { events.keyframeStreams == [7] })
    var previousDelay: UInt64 = 0
    for failure in 1...2 {
      let disconnected = ContinuousClock.now
      if failure == 1 {
        try await server.sendClose(code: 1012, reason: "host restarting")
      } else {
        server.disconnectClients()
      }
      try #require(try await eventually(seconds: 5) { hellos() == failure + 1 })
      let delay = try #require(events.retryDelay(after: UInt32(failure)))
      #expect(delay > previousDelay)
      #expect(ContinuousClock.now - disconnected >= .milliseconds(delay))
      previousDelay = delay
    }
    try await server.sendText(hello)
    try await server.sendBinary(keyframe)
    try #require(
      try await eventually(seconds: 5) {
        events.lastState?.connection == .attached(mode: .control)
          && events.keyframeStreams == [7, 7]
      })
    #expect(events.noticeMessages.isEmpty)
    try await server.sendClose(code: 4404, reason: "tab_closed")
    try #require(
      try await eventually(seconds: 5) {
        if case .closed = events.lastState?.connection { return true }
        return false
      })
  }

  @Test func onlyTheCreatedTabsAreClosedOnSuccessAndOnFailure() async throws {
    let live = LiveHost(server: "", sessionID: "session", page: "about:blank")
    let connector = ScriptedConnector()
    var owned: [String] = []
    try await live.withTab(using: connector, url: live.page) { tab in owned.append(tab.id) }
    let interrupted = Task {
      try await live.withTab(using: connector, url: live.page) { tab in
        owned.append(tab.id)
        try await Task.sleep(for: .seconds(30))
      }
    }
    try #require(try await eventually(seconds: 5) { owned.count == 2 })
    interrupted.cancel()
    await #expect(throws: CancellationError.self) { try await interrupted.value }
    #expect(connector.closedTabs == owned)
    #expect(Set(owned).count == 2)
  }

  static func core(
    http: any HttpTransport = URLSessionHttpTransport(),
    streams: any EventStreamTransport = URLSessionEventStreamTransport()
  ) throws -> ClientCore {
    try ClientCore(
      http: http, streams: streams,
      sockets: URLSessionWebSocketTransport(), clock: SystemClock(), scheduler: TaskScheduler(),
      secureStore: InMemorySecureStore(), entropy: SystemEntropySource(),
      config: HostConfig(
        urlPolicy: .development, oidcRedirect: .loopback(path: "/oauth/callback"),
        databricks: nil))
  }

  private func loopbackCore() throws -> ClientCore {
    let http = FakeHttpTransport(routes: [
      "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth),
      "/v1/info": .json(#"{"single_user":true,"accounts_enabled":false}"#),
      "/v1/me": .json(#"{"user_id":"local"}"#),
      "/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
    ])
    return try Self.core(http: http, streams: FakeEventStreamTransport())
  }
}

@MainActor
struct E2ESession {
  let listener = E2EDecodingListener()
  let driver: RemoteBrowserDriver

  init(core: ClientCore, sessionID: String, tabID: String) {
    driver = core.remoteBrowserAttach(
      sessionId: sessionID, tabId: tabID, mode: .control, hostId: nil, listener: listener)
    driver.start()
  }

  var title: String { listener.snapshot?.nav?.title ?? "" }

  var holdsControl: Bool {
    let control = listener.snapshot?.control
    return control?.owner == .user && control?.holder == .this
  }

  func waitForPage() async throws {
    guard
      try await eventually(seconds: 30, {
        listener.snapshot?.connection == .attached(mode: .control) && title == "RB test page"
      })
    else {
      throw E2EError("the page did not load; titles \(listener.titles)")
    }
    _ = try await frame(after: .now - .seconds(60), seconds: 20) {
      $0.box.isGreen && $0.background.red > 230 && $0.background.green > 230
    }
  }

  func click(x cssX: Double, y cssY: Double) throws {
    let held = RemoteModifiers.leftButton.rawValue
    for (kind, modifiers) in [(MouseKind.down, held), (MouseKind.up, 0)] {
      try driver.mouse(
        input: MouseInput(
          kind: kind, x: cssX, y: cssY, button: .left, clicks: 1, modifiers: modifiers, dx: 0, dy: 0
        ))
    }
  }

  func type(_ text: String, macKeyCodes: [UInt16]) throws {
    for (character, code) in zip(text, macKeyCodes) {
      let key = String(character)
      for (kind, typed) in [(KeyKind.rawKeyDown, String?.none), (.char, key), (.keyUp, nil)] {
        try driver.key(
          input: KeyInput(
            kind: kind, macKeyCode: code, hidUsage: nil, code: nil, key: key, text: typed,
            modifiers: 0, repeat: false))
      }
    }
  }

  func frame(
    after start: ContinuousClock.Instant, seconds: Int,
    where matches: (DecodedFrame) -> Bool
  ) async throws -> DecodedFrame {
    var found: DecodedFrame?
    _ = try await eventually(seconds: seconds, poll: .milliseconds(1)) {
      found = listener.frames.first { $0.decodedAt > start && matches($0) }
      return found != nil
    }
    guard let found else {
      throw E2EError("no matching frame; last \(String(describing: listener.frames.last))")
    }
    return found
  }
}

/// Polls `condition` until it holds or `seconds` pass.
@MainActor
func eventually(
  seconds: Int, poll: Duration = .milliseconds(10), _ condition: () -> Bool
) async throws -> Bool {
  let deadline = ContinuousClock.now + .seconds(seconds)
  while ContinuousClock.now < deadline {
    if condition() { return true }
    try await Task.sleep(for: poll)
  }
  return condition()
}

nonisolated struct LiveHost: Sendable {
  let server: String
  let sessionID: String
  let page: String

  static let current: Self? = {
    let environment = ProcessInfo.processInfo.environment
    guard let server = environment["OMNIGENT_E2E_SERVER_URL"],
      let sessionID = environment["OMNIGENT_E2E_REMOTE_SESSION_ID"],
      let page = environment["OMNIGENT_E2E_REMOTE_PAGE_URL"]
    else { return nil }
    return Self(server: server, sessionID: sessionID, page: page)
  }()

  @MainActor
  func withTab(
    using connector: any RemoteBrowserConnecting, url: String,
    _ body: (RemoteBrowserTab) async throws -> Void
  ) async throws {
    let tab = try await connector.createTab(sessionID: sessionID, url: url, profile: nil)
    func close() async throws {
      try await Task { try await connector.closeTab(sessionID: sessionID, tabID: tab.id) }.value
    }
    do {
      try await body(tab)
    } catch {
      do {
        try await close()
      } catch let cleanupError {
        Issue.record("Could not close remote tab \(tab.id): \(cleanupError)")
      }
      throw error
    }
    try await close()
  }
}
