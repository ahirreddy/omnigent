import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

/// One listed session, for reads that only need a row.
let singleSessionList = #"""
  {"object":"list","has_more":false,"data":[{"id":"conv_a","title":"A","status":"idle","created_at":1,"updated_at":2,"owner":"local","permission_level":4}]}
  """#

/// A performer answering with the bytes it was given.
@MainActor
private final class AnsweringPerformer: BrowserActionPerforming {
  let answer: Data

  init(answer: Data) { self.answer = answer }

  // swiftlint:disable:next async_without_await
  func perform(_ request: BrowserActionRequest) async throws -> Data { answer }
}

/// Canvas reads and the cap on saved spots.
@MainActor
@Suite("Canvas reads", .timeLimit(.minutes(1)))
struct CanvasLoadTests {
  private func positionsKey(_ key: String) -> String { "\(key).positions" }

  @Test("A first read that fails shows the failure; a later one keeps the cards on screen")
  func failures() async throws {
    let server = RouteServer()
    server.fail("/v1/sessions")
    let store = try await connectedStore(server)
    let canvas = try #require(store.canvas)
    await canvas.load(viewerID: "local")
    guard case .failed = canvas.sessions else {
      Issue.record("sessions: \(canvas.sessions)")
      return
    }

    server.route("/v1/sessions", .json(singleSessionList))
    await canvas.load(viewerID: "local")
    #expect(canvas.sessions.value?.map(\.id) == ["conv_a"])

    server.fail("/v1/sessions")
    await canvas.load(viewerID: "local")
    #expect(canvas.sessions.value?.map(\.id) == ["conv_a"])
    #expect(canvas.refreshError != nil)
    #expect(!canvas.isRefreshing)

    server.route("/v1/sessions", .json(singleSessionList))
    await canvas.load(viewerID: "local")
    #expect(canvas.refreshError == nil, "the next read that works clears it")
  }

  @Test("A first read paints the sidebar's rows and loads the rest; later reloads are silent")
  func previewThenSilent() async throws {
    let server = RouteServer()
    server.route("/v1/sessions", .json(singleSessionList))
    let core = try #require(try await connectedStore(server).core)
    let listed = try await core.canvasSessions(viewerId: "local")
    var gone = try #require(listed.first)
    gone.id = "conv_gone"
    let suite = "canvas-preview-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = "server-a"
    let canvas = CanvasStore(core: core, defaults: defaults)
    canvas.bind(key: key)

    let gate = server.hold("/v1/sessions")
    async let first: Void = canvas.load(viewerID: "local", preview: [gone] + listed)
    try await eventually("the preview") { canvas.isRefreshing && gate.arrivals > 0 }
    #expect(canvas.isPreview)
    #expect(canvas.sessions.value?.map(\.id) == ["conv_gone", "conv_a"])
    #expect(canvas.positions["conv_gone"] != nil)
    #expect(defaults.dictionary(forKey: positionsKey(key)) == nil, "nothing saved yet")
    let spot = canvas.positions["conv_a"]
    gate.release()
    await first
    #expect(!canvas.isPreview)
    #expect(!canvas.isRefreshing)
    #expect(canvas.positions["conv_a"] == spot, "a card on screen keeps its spot")
    #expect(canvas.saved.keys.sorted() == ["conv_a"])

    let again = server.hold("/v1/sessions")
    async let reload: Void = canvas.load(viewerID: "local")
    try await eventually("the reload") { again.arrivals > 0 }
    #expect(!canvas.isRefreshing, "a reload of the full list is silent, as the web's")
    again.release()
    await reload
  }

  @Test("a second Canvas page can still be on the wire while the first is visible")
  func intermediatePage() async throws {
    let server = RouteServer()
    let next = RouteGate()
    let firstPage = singleSessionList
    let http = FakeHttpTransport { request throws(TransportError) in
      let url = URLComponents(string: request.url)
      guard
        url?.queryItems?.contains(where: { $0.name == "visibility" && $0.value == "mine" }) == true
      else { return try await server.answer(request) }
      if url?.queryItems?.contains(where: { $0.name == "after" }) == true {
        await next.pass()
        return .json(firstPage.replacingOccurrences(of: "conv_a", with: "conv_b"))
      }
      return .json(
        firstPage.replacingOccurrences(
          of: #""has_more":false"#, with: #""has_more":true,"last_id":"conv_a""#))
    }
    let core = try ClientCore(
      http: http, streams: FakeEventStreamTransport(), sockets: FakeWebSocketTransport(),
      clock: SystemClock(), scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
      entropy: FixedEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
    let connection = ConnectionStore(core: core)
    await connection.connect(serverURL: "http://127.0.0.1:6767")
    let canvas = try #require(connection.canvas)
    async let read: Void = canvas.load(viewerID: "local")
    defer { next.release() }
    try await eventually("the first page is visible while the next waits") {
      next.arrivals > 0 && canvas.sessions.value?.map(\.id) == ["conv_a"]
    }
    #expect(canvas.isPreview && canvas.isRefreshing && canvas.saved.isEmpty)
    next.release()
    await read
    #expect(canvas.sessions.value?.map(\.id) == ["conv_a", "conv_b"])
    #expect(!canvas.isPreview && !canvas.isRefreshing)
  }

  @Test("Spots of sessions no longer listed go once the list is read; listed ones stay")
  func prunesGoneSpots() async throws {
    let server = RouteServer()
    server.route("/v1/sessions", .json(singleSessionList))
    let core = try #require(try await connectedStore(server).core)
    let suite = "canvas-prune-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = "server-a"
    defaults.set(["deleted": [480, 0], "conv_a": [960, 480]], forKey: positionsKey(key))

    let canvas = CanvasStore(core: core, defaults: defaults)
    canvas.bind(key: key)
    #expect(canvas.saved["deleted"] != nil, "kept until the list is read")
    await canvas.load(viewerID: "local")
    #expect(canvas.saved["deleted"] == nil)
    #expect(canvas.saved["conv_a"] != nil)
    let persisted = defaults.dictionary(forKey: positionsKey(key)) as? [String: [Int]]
    #expect(persisted?.keys.sorted() == ["conv_a"])
  }
}

/// Browser actions that don't get as far as the result.
@MainActor
@Suite("Browser action failures", .timeLimit(.minutes(1)))
struct BrowserActionFailureTests {
  private let claimPath = "/v1/sessions/conv_a/browser/action_claim/a1"
  private let request = BrowserActionRequest(
    sessionId: "conv_a", actionId: "a1", action: "navigate", argsJson: "{}")

  private func actions(_ server: RouteServer, answer: Data = Data("{}".utf8)) async throws
    -> BrowserActionStore
  {
    let store = try await connectedStore(server)
    let actions = try #require(store.browserActions)
    actions.performer = AnsweringPerformer(answer: answer)
    return actions
  }

  @Test("A claim that fails keeps the reason until it's dismissed, and nothing runs")
  func claimFails() async throws {
    let server = RouteServer()
    server.fail(claimPath, method: "POST", status: 403)
    let actions = try await actions(server)
    await actions.handle(request)
    #expect(actions.lastError != nil)
    actions.dismissError()
    #expect(actions.lastError == nil)
  }

  @Test("An engine answer that isn't text fails the action instead of posting garbage")
  func unreadableResult() async throws {
    let server = RouteServer()
    server.route(
      claimPath, method: "POST", .json(#"{"claimed":true,"claim_token":"tok_1"}"#))
    let actions = try await actions(server, answer: Data([0xFF, 0xFE]))
    await actions.handle(request)
    #expect(actions.lastError?.message.contains("not UTF-8") == true)
    #expect(server.requests(to: "/v1/sessions/conv_a/browser/action_result/a1").isEmpty)
  }

  @Test("A failure that can be written goes out as JSON; one that can't is an error")
  func failureJSON() throws {
    struct Unencodable: Encodable {
      func encode(to encoder: any Encoder) throws { throw CocoaError(.coderInvalidValue) }
    }
    let written = try BrowserActionStore.failureJSON(["ok": "no"]).get()
    #expect(written == #"{"ok":"no"}"#)
    guard case .failure(.InvalidState(let message)) = BrowserActionStore.failureJSON(Unencodable())
    else {
      Issue.record("expected the failure to be reported")
      return
    }
    #expect(message.contains("Could not encode"))
  }

  @Test("A browser action event reaches the handler; with none it's left for another client")
  func eventsReachTheHandler() async throws {
    let server = RouteServer()
    server.route(claimPath, method: "POST", .json(#"{"claimed":false}"#))
    let store = try await connectedStore(server)
    let actions = try #require(store.browserActions)
    actions.performer = AnsweringPerformer(answer: Data("{}".utf8))
    store.apply(
      .browserActionRequested(
        sessionId: "conv_a", actionId: "a1", action: "navigate", argsJson: "{}"))
    try await eventually("the claim") { !server.requests(to: claimPath).isEmpty }
  }
}
