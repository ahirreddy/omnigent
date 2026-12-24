import AuthenticationServices
import Foundation
import Network
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentServices

@MainActor
private final class FakeSignInSession: WebAuthenticationSessionRunning {
  var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)?
  var prefersEphemeralWebBrowserSession = false
  let complete: @Sendable (URL?, (any Error)?) -> Void
  var startsSuccessfully = true
  var onStart: (@MainActor (FakeSignInSession) -> Void)?
  var cancelCount = 0
  init(complete: @escaping @Sendable (URL?, (any Error)?) -> Void) { self.complete = complete }
  func start() -> Bool {
    onStart?(self)
    return startsSuccessfully
  }
  func cancel() { cancelCount += 1 }
}

@MainActor
private final class AnchorAndBox: WebAuthenticationAnchorProviding {
  let anchor = ASPresentationAnchor()
  var sessions: [FakeSignInSession] = []
  var configure: (@MainActor (FakeSignInSession) -> Void)?
  func presentationAnchor() -> ASPresentationAnchor? { anchor }
  func make(
    url: URL, callback: WebAuthenticationCallback,
    completion: @escaping @Sendable (URL?, (any Error)?) -> Void
  ) -> any WebAuthenticationSessionRunning {
    let ses = FakeSignInSession(complete: completion)
    configure?(ses)
    sessions.append(ses)
    return ses
  }
}

@Suite struct HostAndAuthServicesTests {
  private func fetch(_ raw: String, method: String = "GET") async throws -> (Int, String) {
    var req = URLRequest(url: try testURL(raw))
    req.httpMethod = method
    let ses = URLSession(configuration: .ephemeral)
    defer { ses.finishTasksAndInvalidate() }
    let (data, resp) = try await ses.data(for: req)
    let code = try #require(resp as? HTTPURLResponse).statusCode
    return (code, String(bytes: data, encoding: .utf8) ?? "")
  }

  @Test func coreEntropyAndNetworkPath() async throws {
    let replies = [
      "/.well-known/omnigent.json": ManifestFixtures.localNoAuth,
      "/v1/info": #"{"single_user":true,"accounts_enabled":false}"#,
      "/v1/me": #"{"user_id":"local"}"#,
      "/v1/sessions": #"{"object":"list","data":[],"has_more":false}"#,
    ]
    let srv = try await MockHTTPServer.start { req in
      guard let txt = replies[req.path] else {
        return .complete(status: 404, headers: [:], body: Data())
      }
      return .complete(
        status: 200, headers: ["Content-Type": "application/json"], body: Data(txt.utf8))
    }
    defer { srv.stop() }
    let core = try ClientCore(
      http: URLSessionHttpTransport(), streams: URLSessionEventStreamTransport(),
      sockets: URLSessionWebSocketTransport(), clock: SystemClock(), scheduler: TaskScheduler(),
      secureStore: InMemorySecureStore(), entropy: SystemEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
    _ = try await core.discoverServer(serverUrl: srv.url(for: ""))
    let out = try await core.connect(serverUrl: srv.url(for: ""), expectedUserId: nil)
    let userID = if case .connected(let conn) = out { conn.userId } else { "" }
    #expect(userID == "local")
    #expect(
      await eventually {
        srv.requests.contains { $0.path == "/v1/sessions" }
          && srv.requests.contains { $0.path.hasSuffix("/updates") }
      })
    core.openSession(sessionId: "conv_a")
    #expect(await eventually { srv.requests.contains { $0.path == "/v1/sessions/conv_a/stream" } })
    core.closeSession(sessionId: "conv_a")
    let ent = SystemEntropySource()
    let (first, second, empty) = try (
      ent.randomBytes(len: 32), ent.randomBytes(len: 32), ent.randomBytes(len: 0)
    )
    let fail = SystemEntropySource(fill: { _ in errSecNotAvailable })
    let err = #expect(throws: EntropyError.self) { _ = try fail.randomBytes(len: 32) }
    let unavail = if case .Unavailable = err { true } else { false }
    let wifi = NetworkPath(isSatisfied: true, interfaces: ["en0"])
    let none = NetworkPath(isSatisfied: false, interfaces: [])
    let vpn = NetworkPath(isSatisfied: true, interfaces: ["en0", "utun3"])
    #expect(first.count == 32 && first != second && empty.isEmpty && unavail)
    #expect(!wifi.isReturn(after: nil) && wifi.isReturn(after: none) && vpn.isReturn(after: wifi))
    #expect(!wifi.isReturn(after: wifi) && !none.isReturn(after: wifi))
  }

  @Test func loopbackRedirectListener() async throws {
    typealias Lis = LoopbackRedirectListener
    typealias Err = LoopbackRedirectError
    let lis = Lis()
    let redir = try await lis.start(path: "/oauth/callback")
    let wait = Task { try await lis.waitForCallback() }
    let rPort = try #require(redir.port)
    let (s404, _) = try await fetch("http://127.0.0.1:\(rPort)/favicon.ico")
    let (s405, _) = try await fetch("\(redir.absoluteString)?code=x", method: "POST")
    let (s200, body) = try await fetch("\(redir.absoluteString)?code=late")
    let cbURL = try await wait.value
    #expect(s404 == 404 && s405 == 405 && s200 == 200)
    #expect(body.contains("You can close this window") && cbURL.query == "code=late")
    let can = Lis()
    await #expect(throws: Err.notStarted) { _ = try await can.waitForCallback() }
    await #expect(throws: Err.self) { _ = try await can.start(path: "/", host: "example.com") }
    let canPort = try #require((try await can.start(path: "/cb")).port)
    await #expect(throws: Err.alreadyStarted) { _ = try await can.start(path: "/other") }
    let canWait = Task { try await can.waitForCallback() }
    canWait.cancel()
    await #expect(throws: Err.cancelled) { _ = try await canWait.value }
    await #expect(throws: (any Error).self) {
      _ = try await fetch("http://127.0.0.1:\(canPort)/cb?code=a")
    }
    typealias Line = Lis.RequestLine
    for (raw, exp) in [
      ("GET /cb HTTP/1.1\r\n", nil), ("nonsense\r\n\r\n", Line(method: "", target: "")),
      ("GET /cb?x=1 HTTP/1.1\r\nHost: a\r\n\r\n", Line(method: "GET", target: "/cb?x=1")),
    ] { #expect(Lis.requestLine(in: Data(raw.utf8)) == exp) }
    let badPort = Lis.decision(
      for: Line(method: "GET", target: "/cb?code=1"), expectedPath: "/cb", port: nil,
      host: "localhost")
    #expect(badPort == .refuse(status: 400, reason: "Bad Request", body: "Malformed request."))
  }

  @Test @MainActor func webAuthenticationPresenter() async throws {
    let page = URL(filePath: "/authorize")
    let scheme = WebAuthenticationCallback.customScheme("ai.omnigent")
    let exp = try testURL("ai.omnigent:/cb?code=1")
    let box = AnchorAndBox()
    let auth = WebAuthenticationPresenter(makeSession: box.make)
    func run(ephemeral: Bool = false) async throws -> URL {
      try await auth.authenticate(
        url: page, callback: scheme, prefersEphemeralSession: ephemeral, anchorProvider: box)
    }
    box.configure = { $0.onStart = { $0.complete(exp, nil) } }
    let first = try await run(ephemeral: true)
    #expect(first == exp && box.sessions.last?.prefersEphemeralWebBrowserSession == true)
    box.configure = { $0.startsSuccessfully = false }
    await #expect(
      throws: WebAuthenticationError.failed(message: "The sign-in session could not start.")
    ) { _ = try await run() }
    box.configure = {
      $0.onStart = { $0.complete(nil, ASWebAuthenticationSessionError(.canceledLogin)) }
    }
    await #expect(throws: WebAuthenticationError.cancelled) { _ = try await run() }
    box.configure = nil
    let count = box.sessions.count
    let inFlight = Task { try await run() }
    while box.sessions.count == count { await Task.yield() }
    await #expect(
      throws: WebAuthenticationError.failed(message: "A sign-in is already in progress.")
    ) { _ = try await run() }
    inFlight.cancel()
    await #expect(throws: WebAuthenticationError.cancelled) { _ = try await inFlight.value }
    #expect(box.sessions.last?.cancelCount == 1)
    box.configure = { $0.onStart = { $0.complete(exp, nil) } }
    #expect(try await run() == exp)
  }
}
