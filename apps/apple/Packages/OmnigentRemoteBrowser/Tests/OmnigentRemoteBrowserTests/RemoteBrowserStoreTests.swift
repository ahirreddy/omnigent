import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentRemoteBrowser

@MainActor
@Suite("Remote browser store over the fixture host")
struct StoreTests {
  @Test func attachesPlaysVideoNavigatesAndSwitchesStreams() async throws {
    let host = FixtureRemoteBrowser(latency: .milliseconds(5))
    host.addTab(id: "btab_1", url: "https://example.com/")
    let store = RemoteBrowserStore(sessionID: "conv_a", tabID: "btab_1")
    let renderer = RemoteVideoRenderer()
    store.renderer = renderer
    store.attach(using: host, mode: .control, hostID: nil)
    #expect(try await eventually(seconds: 2) { store.snapshot.connection == .attached(mode: .control) })
    #expect(store.snapshot.viewport == RemoteViewport(width: 1280, height: 800, dpr: 1))
    #expect(try await eventually(seconds: 2) { renderer.framesEnqueued > 2 })
    #expect(store.canSendInput && !store.submitAddress("   "))
    #expect(store.submitAddress("omnigent.ai/docs"))
    #expect(try await eventually(seconds: 2) { store.navigation.url == "https://omnigent.ai/docs" })
    #expect(store.navigation.canGoBack)

    store.submitAddress("https://example.com/small")
    #expect(try await eventually(seconds: 2) { renderer.videoSize == CGSize(width: 640, height: 400) })
    #expect(try await eventually(seconds: 2) { store.snapshot.viewport?.width == 640 })

    store.releaseControl()
    #expect(try await eventually(seconds: 2) { !store.canSendInput })
    store.detach()
    #expect(try await eventually(seconds: 2) { store.snapshot.connection == .stopped })
  }

  @Test func unknownTabEndsAndRegistryManagesLifecycle() async throws {
    let host = FixtureRemoteBrowser(latency: .milliseconds(5))
    let missing = RemoteBrowserStore(
      sessionID: "conv_a", tabID: "btab_gone", lastURL: "https://github.com/login")
    missing.attach(using: host, mode: .control, hostID: nil)
    #expect(try await eventually(seconds: 2) { missing.isEnded })
    #expect(missing.lastURL == "https://github.com/login")

    let tabs = RemoteBrowserTabs(connector: host)
    await tabs.loadProfiles(sessionID: "conv_a")
    #expect(tabs.profiles["conv_a"]?.map(\.name) == ["default", "work"])
    let opened = try #require(
      await tabs.open(sessionID: "conv_a", url: "https://example.com/", profile: "work"))
    #expect(try RemoteBrowserTabRecord(decoding: opened.record.encoded()) == opened.record)
    let store = tabs.store(sessionID: "conv_a", tabID: opened.tab.id, record: opened.record)
    #expect(tabs.store(sessionID: "conv_a", tabID: opened.tab.id, record: nil) === store)
    tabs.attach(store, mode: .control, hostID: nil)
    #expect(try await eventually(seconds: 2) { store.snapshot.connection == .attached(mode: .control) })
    try await tabs.close(sessionID: "conv_a", tabID: opened.tab.id)
    #expect(tabs.existingStore(sessionID: "conv_a", tabID: opened.tab.id) == nil)
    await #expect(throws: FixtureRemoteBrowserError.tabNotFound("btab_missing")) {
      try await tabs.close(sessionID: "conv_a", tabID: "btab_missing")
    }
  }
}

@MainActor
@Suite("Remote browser store logic")
struct RemoteBrowserStoreLogicTests {
  private let mouse = MouseInput(
    kind: .move, x: 1, y: 2, button: nil, clicks: 0, modifiers: 0, dx: 0, dy: 0)
  private let key = KeyInput(
    kind: .char, macKeyCode: nil, hidUsage: nil, code: nil, key: "a", text: "a", modifiers: 0,
    repeat: false)
  private let ime = ImeInput(op: .cancel, text: nil, selection: nil, replacement: nil)
  private let touch = TouchInput(
    kind: .cancel, id: 1, x: 0, y: 0, radius: nil, pressure: nil, modifiers: 0)

  private func attached(lastURL: String = "") -> (RemoteBrowserStore, RecordingConnector) {
    let connector = RecordingConnector()
    let store = RemoteBrowserStore(sessionID: "s", tabID: "t", lastURL: lastURL)
    store.pasteboard = MemoryPasteboard()
    store.attach(using: connector, mode: .control, hostID: nil)
    return (store, connector)
  }

  private func snapshot(
    connection: RemoteBrowserConnection = .attached(mode: .control),
    holder: ControlHolder? = .this, url: String? = "https://example.com/", edit: Bool = false
  ) -> RemoteBrowserSnapshot {
    var snapshot = RemoteBrowserSnapshot.initial(url: "", profile: "work")
    snapshot.connection = connection
    snapshot.nav = url.map {
      RemoteBrowserNav(
        url: $0, title: "", loading: true, progress: 0.5, canGoBack: false, canGoForward: false,
        faviconUrl: nil)
    }
    snapshot.control = holder.map {
      RemoteBrowserControl(owner: .unknown(value: ""), holder: $0, userId: nil, handoff: nil)
    }
    snapshot.capabilities.edit = edit
    return snapshot
  }

  private func send(
    _ state: RemoteBrowserSnapshot, to store: RemoteBrowserStore, via connector: RecordingConnector
  ) async throws {
    connector.listener?.onState(snapshot: state)
    #expect(try await eventually(seconds: 2) { store.snapshot == state })
  }

  @Test("Chrome decodes frames with input scale, drops stale/bad JPEGs, and clears on hide/detach")
  func chromePicturesAndCommands() async throws {
    let url = try #require(
      Bundle.module.url(forResource: "thumbnail_320x200", withExtension: "jpg"))
    let jpeg = try Data(contentsOf: url)
    #expect(try await ChromePicture.decode(ChromeBrowserFrame(width: 320, height: 320, jpeg: jpeg)) == nil)
    await #expect(throws: ChromePicture.DecodeError.self) {
      try await ChromePicture.decode(ChromeBrowserFrame(width: 320, height: 200, jpeg: Data([0xff, 0xd8])))
    }

    let store = RemoteBrowserStore(sessionID: "s", tabID: RemoteBrowserTabs.chromeTabID)
    let connector = RecordingConnector()
    store.attach(using: connector, mode: .control, hostID: nil)
    let listener = try #require(connector.listener)
    listener.onState(snapshot: snapshot())
    listener.onChromeFrame(frame: ChromeBrowserFrame(width: 160, height: 100, jpeg: jpeg))
    #expect(try await eventually(seconds: 2) { store.picture != nil })
    #expect(store.picture?.image.width == 320 && store.picture?.viewport.width == 160)
    store.setVisible(false)
    #expect(store.picture == nil)
    store.setVisible(true)
    listener.onChromeFrame(frame: ChromeBrowserFrame(width: 320, height: 200, jpeg: jpeg))
    #expect(try await eventually(seconds: 2) { store.picture?.viewport.width == 320 })
    store.detach()
    #expect(store.picture == nil)

    var chrome = ChromeBrowserState(
      tabControls: false, selected: "a",
      pages: [
        ChromeBrowserPage(id: "a", title: "", url: "https://example.org/page"),
        ChromeBrowserPage(id: "b", title: "Other", url: "about:blank"),
      ])
    #expect(ChromePageCommand.menu(chrome).map(\.title) == ["example.org", "Other"])
    chrome.tabControls = true
    #expect(ChromePageCommand.menu(chrome).suffix(2).map(\.action) == [.new, .close(id: "a")])
  }

  @Test("Chrome receives composed text once on finish and never after cancel")
  func chromeComposition() async throws {
    let store = RemoteBrowserStore(sessionID: "s", tabID: RemoteBrowserTabs.chromeTabID)
    let connector = RecordingConnector()
    store.attach(using: connector, mode: .control, hostID: nil)
    defer { store.detach() }
    try await send(snapshot(), to: store, via: connector)
    let marked = ImeInput(op: .setComposition, text: "日", selection: nil, replacement: nil)
    let finish = ImeInput(op: .finish, text: nil, selection: nil, replacement: nil)
    store.send(marked)
    store.send(finish)
    store.send(finish)
    store.send(marked)
    store.send(ImeInput(op: .cancel, text: nil, selection: nil, replacement: nil))
    store.send(finish)
    #expect(connector.driver.ime.map(\.op) == [.commit])
    #expect(connector.driver.ime.map(\.text) == ["日"])
  }

  @Test("Only an attached control session held by this client may send input")
  func whoMaySend() async throws {
    let (store, connector) = attached()
    defer { store.detach() }
    let denied: [RemoteBrowserSnapshot] = [
      snapshot(holder: nil), snapshot(holder: .nobody), snapshot(holder: .other),
      snapshot(connection: .attached(mode: .view)), snapshot(connection: .connecting),
      snapshot(connection: .stopped),
    ]
    for state in denied {
      try await send(state, to: store, via: connector)
      #expect(!store.canSendInput)
      store.send(mouse)
      store.send(key)
      store.send(ime)
      store.send(touch)
      store.selectAll()
    }
    #expect(!connector.driver.log.contains("mouse"))
    #expect(!connector.driver.log.contains { $0.hasPrefix("edit") })

    try await send(snapshot(edit: true), to: store, via: connector)
    #expect(store.canSendInput && store.canEdit)
    store.send(mouse)
    store.send(key)
    store.send(ime)
    store.send(touch)
    #expect(connector.driver.log.suffix(4) == ["mouse", "key", "ime", "touch"])
  }

  @Test("Driver errors, host notices, and clipboard sync update store state")
  func noticesErrorsAndPasteboard() async throws {
    let (store, connector) = attached(lastURL: "https://saved/")
    defer { store.detach() }
    let board = MemoryPasteboard()
    store.pasteboard = board
    try await send(snapshot(url: nil), to: store, via: connector)
    #expect(store.navigation.url == "https://saved/")

    connector.driver.fail(
      with: CoreError.RemoteBrowser(kind: .invalidUrl, message: "Bad URL", requiresSignIn: false))
    store.navigate(.back)
    #expect(store.notice == "Bad URL")
    connector.driver.fail(with: nil)

    connector.listener?.onNotice(notice: RemoteBrowserNotice(message: "quiet", userFacing: false))
    connector.listener?.onNotice(notice: RemoteBrowserNotice(message: "loud", userFacing: true))
    #expect(try await eventually(seconds: 2) { store.notice == "loud" })

    store.paste()
    #expect(store.notice == "The pasteboard has no text to paste.")
    board.text = "hello"
    store.paste()
    store.copy()
    store.cut()
    #expect(connector.driver.log.suffix(3) == ["edit paste hello", "edit copy ", "edit cut "])
    connector.listener?.onClipboard(op: .copy, text: "from-remote")
    #expect(try await eventually(seconds: 2) { board.text == "from-remote" })
  }

  @Test("Lifecycle, visibility, renderer keyframes, and address submission")
  func lifecycleVisibilityAndRenderer() {
    let (store, connector) = attached()
    store.attach(using: connector, mode: .view, hostID: "")
    #expect(connector.attachCount == 1)
    let renderer = RemoteVideoRenderer()
    store.renderer = renderer
    #expect(connector.driver.log.last == "keyframe flush")
    renderer.requestKeyframe(.gap)
    #expect(connector.driver.log.last == "keyframe gap")

    store.setVisible(false)
    #expect(connector.driver.log.last == "visible false")
    store.setVisible(true)
    #expect(connector.driver.log.suffix(2) == ["visible true", "keyframe flush"])

    #expect(!store.submitAddress(" \n\t "))
    #expect(store.submitAddress("example.com"))
    #expect(connector.driver.log.last == "nav navigate https://example.com")

    store.detach()
    #expect(connector.driver.log.last == "stop")
    store.takeControl()
    #expect(connector.driver.log.last == "stop")
  }
}

nonisolated final class ScriptedConnector: RemoteBrowserConnecting {
  let driver = RecordingBrowserDriver()
  private let fixture = FixtureRemoteBrowser(latency: .zero)
  private let failure = Mutex<(any Error & Sendable)?>(nil)
  private let closed = Mutex<[String]>([])

  var closedTabs: [String] { closed.withLock { $0 } }
  func fail(with error: (any Error & Sendable)?) { failure.withLock { $0 = error } }

  private func check() throws {
    if let error = failure.withLock({ $0 }) { throw error }
  }

  func profiles(sessionID: String) throws -> [RemoteBrowserProfile] {
    try check()
    return [RemoteBrowserProfile(name: "work", running: true)]
  }

  func createTab(sessionID: String, url: String?, profile: String?) async throws
    -> RemoteBrowserTab
  {
    try check()
    return try await fixture.createTab(sessionID: sessionID, url: url, profile: profile)
  }

  func closeTab(sessionID: String, tabID: String) throws {
    try Task.checkCancellation()
    try check()
    closed.withLock { $0.append(tabID) }
  }

  func attach(
    sessionID: String, tabID: String, mode: RemoteBrowserMode, hostID: String?,
    listener: any RemoteBrowserListener
  ) -> any RemoteBrowserDriverProtocol {
    driver
  }
}

@Suite("The connection's remote tabs")
struct RemoteBrowserTabsTests {
  @Test(
    "A Chrome viewer attaches and detaches without touching legacy tabs or profiles",
    arguments: [RemoteBrowserTabs.chromeTabID, RemoteBrowserTabs.sandboxTabID])
  func chromeSession(id: String) async throws {
    let connector = ScriptedConnector()
    let tabs = RemoteBrowserTabs(connector: connector)
    tabs.backend = .chrome
    await tabs.loadProfiles(sessionID: "s")
    #expect(tabs.profiles.isEmpty)
    let store = tabs.store(sessionID: "s", tabID: id, record: nil)
    tabs.attach(store, mode: .control, hostID: nil)
    #expect(store.isChrome && store.viewportMode == .fitWindow)
    try await tabs.close(sessionID: "s", tabID: id)
    #expect(tabs.existingStore(sessionID: "s", tabID: id) == nil)
    #expect(connector.driver.log.contains("stop") && connector.closedTabs.isEmpty)
  }

  @Test("profiles, open failures, detach vs close, and detachAll")
  func tabsOperations() async throws {
    let connector = ScriptedConnector()
    let tabs = RemoteBrowserTabs(connector: connector)
    await tabs.loadProfiles(sessionID: "s")
    #expect(tabs.profiles["s"]?.map(\.name) == ["work"] && tabs.lastError == nil)

    connector.fail(
      with: CoreError.RemoteBrowser(
        kind: .runnerUnavailable, message: "HTTP 503", requiresSignIn: false))
    await tabs.loadProfiles(sessionID: "s")
    #expect(tabs.lastError?.contains("Can’t reach") == true)
    #expect(await tabs.open(sessionID: "s", url: "::", profile: nil) == nil)

    connector.fail(with: nil)
    let opened = try #require(
      await tabs.open(sessionID: "s", url: "https://example.com/", profile: "work"))
    #expect(opened.tab.url == "https://example.com/" && tabs.lastError == nil)

    let first = tabs.store(sessionID: "s", tabID: "a", record: nil)
    let second = tabs.store(sessionID: "s", tabID: "b", record: nil)
    tabs.attach(first, mode: .control, hostID: nil)
    tabs.attach(second, mode: .view, hostID: nil)
    tabs.detach(sessionID: "s", tabID: "a")
    #expect(tabs.existingStore(sessionID: "s", tabID: "a") == nil && connector.closedTabs.isEmpty)
    tabs.detachAll()
    #expect(tabs.existingStore(sessionID: "s", tabID: "b") == nil && connector.closedTabs.isEmpty)

    _ = tabs.store(sessionID: "s", tabID: "c", record: nil)
    try await tabs.close(sessionID: "s", tabID: "c")
    #expect(connector.closedTabs == ["c"])
  }
}

@Suite("The server's remote browser calls")
struct CoreConnectorTests {
  private func connectedCore(sockets: FakeWebSocketTransport, info: String) async throws
    -> (ClientCore, FakeHttpTransport)
  {
    let resources = "/v1/sessions/s/resources"
    let tab = """
      {"id":"t","type":"browser","session_id":"s","name":"Page","metadata":{"url":"https://a.test/"}}
      """
    let http = FakeHttpTransport(routes: [
      "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth),
      "/v1/info": .json(info),
      "/v1/me": .json(#"{"user_id":"local"}"#),
      "/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
      "\(resources)/browser_profiles": .json(#"{"data":[{"name":"work","running":true}]}"#),
      "\(resources)/browsers": .json(tab),
      "\(resources)/browsers/t": .json(#"{"deleted":true,"id":"t"}"#),
    ])
    let core = try ClientCore(
      http: http, streams: FakeEventStreamTransport(), sockets: sockets,
      clock: SystemClock(), scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
      entropy: FixedEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
    _ = try await core.connect(serverUrl: "http://127.0.0.1:6767", expectedUserId: nil)
    return (core, http)
  }

  @Test("Chrome frames flow through WebSocket attach, ack on socket, and reconnect on visibility")
  func chromeTransport() async throws {
    let sockets = FakeWebSocketTransport()
    let (core, _) = try await connectedCore(
      sockets: sockets,
      info: #"{"single_user":true,"accounts_enabled":false,"features":{"chrome_browser":true}}"#)
    #expect(try await core.remoteBrowserBackend() == .chrome)
    let store = RemoteBrowserStore(sessionID: "s", tabID: RemoteBrowserTabs.chromeTabID)
    let renderer = RemoteVideoRenderer()
    var width: Int?
    renderer.showPicture = { image, _ in width = image?.width }
    store.renderer = renderer
    store.attach(using: CoreRemoteBrowserConnector(core: core), mode: .control, hostID: nil)
    defer { store.detach() }
    let path = "/v1/sessions/s/resources/chrome_browser/attach"
    try #require(
      try await eventually(seconds: 5) {
        sockets.openedSockets.contains { $0.request.url.hasSuffix(path) }
      })
    let socket = try #require(sockets.openedSockets.first { $0.request.url.hasSuffix(path) })
    socket.sink.opened()
    socket.sink.message(message: .text(text: #"{"type":"state","title":"Example","tab_id":"one"}"#))
    socket.sink.message(message: .text(text: #"{"type":"ready","read_only":false}"#))
    let url = try #require(
      Bundle.module.url(forResource: "thumbnail_320x200", withExtension: "jpg"))
    let info = Data(#"{"seq":7,"width":320,"height":200}"#.utf8)
    let frame = try Data([0, 0, 0, UInt8(info.count)]) + info + Data(contentsOf: url)
    socket.sink.message(message: .binary(bytes: frame))
    try #require(
      try await eventually(seconds: 5) { width == 320 && !socket.handle.sentTexts.isEmpty })
    #expect(store.navigation.title == "Example" && store.canSendInput)
    let ack = try #require(socket.handle.sentTexts.first)
    let value = try #require(
      try JSONSerialization.jsonObject(with: Data(ack.utf8)) as? [String: Any])
    #expect(value["type"] as? String == "frame_ack" && value["seq"] as? Int == 7)
    store.setVisible(false)
    #expect(try await eventually(seconds: 5) { !socket.handle.closes.isEmpty })
    store.setVisible(true)
    #expect(
      try await eventually(seconds: 5) {
        sockets.openedSockets.filter { $0.request.url.hasSuffix(path) }.count == 2
      })
  }

  @Test("REST calls carry server answers when connected and fail as CoreError when disconnected")
  func restCalls() async throws {
    let disconnected = try ClientCore(
      http: FakeHttpTransport { _ throws(TransportError) in
        HttpResponse(status: 404, headers: [], body: Data(#"{"detail":"not found"}"#.utf8))
      },
      streams: FakeEventStreamTransport(), sockets: FakeWebSocketTransport(),
      clock: SystemClock(), scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
      entropy: FixedEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
    await #expect(throws: CoreError.self) {
      try await CoreRemoteBrowserConnector(core: disconnected).profiles(sessionID: "s")
    }

    let (core, http) = try await connectedCore(
      sockets: FakeWebSocketTransport(), info: #"{"single_user":true,"accounts_enabled":false}"#)
    let connector = CoreRemoteBrowserConnector(core: core)
    #expect(try await connector.profiles(sessionID: "s").map(\.name) == ["work"])
    let created = try await connector.createTab(sessionID: "s", url: nil, profile: nil)
    #expect(created.id == "t" && created.url == "https://a.test/")
    try await connector.closeTab(sessionID: "s", tabID: "t")
    #expect(http.requests.last?.method == "DELETE")
  }
}

@MainActor
@Suite("Remote browser hostile data")
struct RemoteBrowserHostileDataTests {
  @Test("Undecodable video asks for a keyframe and nonsense frames never trap")
  func badAndNonsenseVideo() throws {
    func frame(
      keyframe: Bool = false, params: H264ParameterSets? = nil, avcc: Data = Data(),
      pts: UInt64 = 0, formatChanged: Bool = false
    ) -> VideoFrame {
      VideoFrame(
        streamId: .max, keyframe: keyframe, ptsUs: pts, params: params,
        formatChanged: formatChanged, avcc: avcc)
    }
    let renderer = RemoteVideoRenderer()
    var requested: [KeyframeReason] = []
    renderer.requestKeyframe = { requested.append($0) }
    renderer.enqueue(frame())
    renderer.enqueue(frame(keyframe: true, params: H264ParameterSets(sps: Data([0xFF]), pps: Data())))
    #expect(renderer.framesEnqueued == 0 && renderer.lastError != nil)
    #expect(requested.contains(.decoderError))

    let sets = try #require(try FixtureVideoStream(named: FixtureVideoStream.small).frames.first?.params)
    renderer.enqueue(
      frame(keyframe: true, params: sets, avcc: Data(repeating: 0xFF, count: 16), pts: .max))
    renderer.enqueue(frame(avcc: Data(), pts: 0))
    #expect(renderer.videoSize == CGSize(width: 640, height: 400))
  }

  @Test("Hostile viewport sizes, stored preferences, and IME ranges clamp safely")
  func hostileSizesPreferencesAndIME() throws {
    for size in [
      CGSize(width: CGFloat.nan, height: CGFloat.nan),
      CGSize(width: CGFloat.infinity, height: -1), CGSize.zero,
    ] {
      for scale in [Double.nan, .infinity, -1, 0] {
        if let request = RemoteViewportMode.fitWindow.request(viewSize: size, screenScale: scale) {
          #expect(request.viewport.width <= 3840 && request.viewport.height <= 3840)
        }
      }
    }
    let huge = RemoteViewportSize(width: .max, height: .min, dpr: .infinity).viewport
    #expect(huge.width == 3840 && huge.height == 200 && huge.dpr == 3)

    let defaults = try #require(UserDefaults(suiteName: "RemoteBrowserHostile.\(UUID())"))
    for text in ["", "null", #"{"exploded":{}}"#, #"{"fixed":{"_0":{"width":1e300}}}"#] {
      defaults.set(text, forKey: RemoteViewportModeDefaults.key)
      #expect(RemoteViewportModeDefaults.load(defaults) == .keep)
    }
    #expect(ImeRange(NSRange(location: NSNotFound, length: 0)) == nil)
    #expect(ImeRange(NSRange(location: -1, length: 0)) == nil)
    let clamped = ImeRange(NSRange(location: Int(UInt32.max) + 5, length: 5))
    #expect(clamped?.start == .max && clamped?.end == .max)
  }
}

@MainActor
@Suite("Remote tab video settings", .serialized)
struct RemoteStreamSettingsTests {
  private func snapshot() -> RemoteBrowserSnapshot {
    var snapshot = HostedStore.snapshot()
    snapshot.settings = RemoteBrowserSettings(maxFps: 15, quality: .medium, scale: 1, codec: .auto)
    snapshot.codecs = ["h264", "jpeg"]
    return snapshot
  }

  @Test("Each control sends only its changed field and clears pending once confirmed")
  func settings() async throws {
    let hosted = HostedStore()
    defer { hosted.finish() }
    var state = snapshot()
    await hosted.hostSends(state)
    let store = hosted.store
    let driver = hosted.connector.driver
    for change: RemoteStreamChange in [.frameRate(60), .quality(.high), .scale(0.5), .codec(.jpeg)] {
      let before = store.liveStreamSettings
      store.changeStream(change)
      #expect(store.pendingStreamChange == change && store.liveStreamSettings == before)
      switch change {
      case .frameRate: state.settings?.maxFps = 60
      case .quality: state.settings?.quality = .high
      case .scale: state.settings?.scale = 0.5
      case .codec: state.settings?.codec = .jpeg
      }
      await hosted.hostSends(state)
      #expect(store.pendingStreamChange == nil && change.matches(store.liveStreamSettings))
    }
    #expect(driver.settings.map(\.maxFps) == [60, nil, nil, nil])
    #expect(driver.settings.map(\.codec) == [nil, nil, nil, .jpeg])
  }

  @Test("Observers may toggle stats, while lost control, reconnect, or notices discard pending edits")
  func permissions() async throws {
    let hosted = HostedStore()
    defer { hosted.finish() }
    let store = hosted.store
    let driver = hosted.connector.driver
    var state = snapshot()
    await hosted.hostSends(state)
    store.changeStream(.quality(.high))
    state.control?.holder = .other
    await hosted.hostSends(state)
    #expect(store.pendingStreamChange == nil)

    store.inspectStream(true)
    store.inspectStream(true)
    store.inspectStream(false)
    #expect(driver.settings.last?.stats == true)
    store.inspectStream(false)
    #expect(driver.settings.last?.stats == false)

    state.connection = .connecting
    await hosted.hostSends(state)
    #expect(store.liveStreamSettings == nil)
    state = snapshot()
    state.codecs = ["jpeg", "future"]
    await hosted.hostSends(state)
    #expect(store.snapshot.offeredCodecs == [.auto, .jpeg])
    store.changeStream(.codec(.h264))
    #expect(store.pendingStreamChange == nil)

    store.changeStream(.codec(.jpeg))
    hosted.connector.listener?.onNotice(
      notice: RemoteBrowserNotice(message: "Codec unavailable", userFacing: true))
    await letTasksRun()
    #expect(store.notice == "Codec unavailable" && store.pendingStreamChange == nil)
  }
}
