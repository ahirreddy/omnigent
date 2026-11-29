import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentRemoteBrowser

/// Real WebSocket upgrades, close frames and timers with the host's recorded wire messages.
extension RemoteBrowserE2ETests {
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

  private func loopbackCore() throws -> ClientCore {
    let http = FakeHttpTransport(routes: [
      "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth),
      "/v1/info": .json(#"{"single_user":true,"accounts_enabled":false}"#),
      "/v1/me": .json(#"{"user_id":"local"}"#),
      "/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
    ])
    return try Self.core(http: http, streams: FakeEventStreamTransport())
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
}
