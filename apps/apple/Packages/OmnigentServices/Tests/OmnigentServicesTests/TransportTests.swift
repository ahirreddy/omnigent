import AuthenticationServices
import Foundation
import Network
import OmnigentCoreFFI
import OmnigentPlatform
import Synchronization
import Testing

@testable import OmnigentServices

#if os(macOS)
  @testable import OmnigentTestSupport
#else
  import OmnigentTestSupport
#endif

private func chk(_ flags: Bool..., loc: SourceLocation = #_sourceLocation) {
  for ok in flags { #expect(ok, sourceLocation: loc) }
}
private func bad<Err: Error, Out>(
  _ err: Err.Type, loc: SourceLocation = #_sourceLocation, _ act: () throws -> Out
) { #expect(throws: err, sourceLocation: loc) { _ = try act() } }
private func bad<Err: Error & Equatable, Out>(
  _ err: Err, loc: SourceLocation = #_sourceLocation, _ act: () throws -> Out
) { #expect(throws: err, sourceLocation: loc) { _ = try act() } }
private func abad<Err: Error, Out>(
  _ err: Err.Type, loc: SourceLocation = #_sourceLocation, _ act: () async throws -> Out
) async { await #expect(throws: err, sourceLocation: loc) { _ = try await act() } }
private func abad<Err: Error & Equatable, Out>(
  _ err: Err, loc: SourceLocation = #_sourceLocation, _ act: () async throws -> Out
) async { await #expect(throws: err, sourceLocation: loc) { _ = try await act() } }
private func url(_ raw: String) throws -> URL { try #require(URL(string: raw)) }
private func dat(_ str: String) -> Data { Data(str.utf8) }
private func req(_ raw: String, _ verb: String = "GET", hdr: [HttpHeader] = [], body: Data? = nil)
  -> HttpRequest
{ .init(method: verb, url: raw, headers: hdr, body: body) }
private func resp(_ code: Int, _ body: String = "", _ hdrs: [String: String] = [:])
  -> MockHTTPServer.Response
{ .complete(status: code, headers: hdrs, body: dat(body)) }
private func withDefaults(_ body: (UserDefaults) async throws -> Void) async throws {
  let suite = "omnigent-svc-\(UUID().uuidString)"
  let defs = try #require(UserDefaults(suiteName: suite))
  defer { defs.removePersistentDomain(forName: suite) }
  try await body(defs)
}
@discardableResult private func eventually(_ cond: @Sendable () -> Bool) async -> Bool {
  let end = ContinuousClock.now + .seconds(5)
  while !cond(), ContinuousClock.now < end {
    guard (try? await Task.sleep(for: .milliseconds(10))) != nil else { break }
  }
  return cond()
}
private func sendNW(_ data: Data, to conn: NWConnection) async throws {
  try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
    conn.send(
      content: data,
      completion: .contentProcessed {
        if let err = $0 { cont.resume(throwing: err) } else { cont.resume() }
      })
  }
}
private final class ByteSinkSpy: ByteSinkReceiving, Sendable {
  enum Event: Sendable, Equatable {
    case response(status: UInt16, headers: [HttpHeader])
    case chunk(Data)
    case finish(ConnectionFailure?)
  }
  private let evts = Mutex<[Event]>([])
  var snap: [Event] { evts.withLock { $0 } }
  var body: Data { snap.reduce(into: Data()) { if case .chunk(let val) = $1 { $0.append(val) } } }
  private func add(_ evt: Event) { evts.withLock { $0.append(evt) } }
  func response(status: UInt16, headers: [HttpHeader]) {
    add(.response(status: status, headers: headers))
  }
  func chunk(bytes: Data) { add(.chunk(bytes)) }
  func finish(failure: ConnectionFailure?) { add(.finish(failure)) }
}
private final class MsgSinkSpy: MessageSinkReceiving, Sendable {
  enum Event: Sendable, Equatable {
    case opened
    case message(SocketMessage)
    case ended(SocketEnd)
  }
  private let evts = Mutex<[Event]>([])
  var snap: [Event] { evts.withLock { $0 } }
  private func add(_ evt: Event) { evts.withLock { $0.append(evt) } }
  func opened() { add(.opened) }
  func message(message: SocketMessage) { add(.message(message)) }
  func ended(end: SocketEnd) { add(.ended(end)) }
}
private final class StubURLProtocol: URLProtocol {
  static let reply = Mutex<(status: Int, headers: [String: String], body: Data)?>(nil)
  static func set(_ code: Int, _ hdrs: [String: String] = [:], _ body: Data = Data()) {
    reply.withLock { $0 = (code, hdrs, body) }
  }
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let (tgt, rep) = (request.url ?? URL(filePath: "/"), Self.reply.withLock { $0 })
    let res =
      rep.flatMap {
        HTTPURLResponse(
          url: tgt, statusCode: $0.status, httpVersion: "HTTP/1.1", headerFields: $0.headers)
      } ?? URLResponse(url: tgt, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
    client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
    if let body = rep?.body { client?.urlProtocol(self, didLoad: body) }
    client?.urlProtocolDidFinishLoading(self)
  }
}
@MainActor private final class FakeSignInSession: WebAuthenticationSessionRunning {
  var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)?
  var (prefersEphemeralWebBrowserSession, startsSuccessfully, cancelCount) = (false, true, 0)
  let complete: @Sendable (URL?, (any Error)?) -> Void
  var onStart: (@MainActor (FakeSignInSession) -> Void)?
  init(complete: @escaping @Sendable (URL?, (any Error)?) -> Void) { self.complete = complete }
  func start() -> Bool {
    onStart?(self)
    return startsSuccessfully
  }
  func cancel() { cancelCount += 1 }
}
@MainActor private final class AnchorAndBox: WebAuthenticationAnchorProviding {
  let anchor = ASPresentationAnchor()
  var sessions: [FakeSignInSession] = []
  var configure: (@MainActor (FakeSignInSession) -> Void)?
  func presentationAnchor() -> ASPresentationAnchor? { anchor }
  func make(
    url: URL, callback: WebAuthenticationCallback,
    completion: @escaping @Sendable (URL?, (any Error)?) -> Void
  ) -> any WebAuthenticationSessionRunning {
    let ses = FakeSignInSession(complete: completion)
    _ = (configure?(ses), sessions.append(ses))
    return ses
  }
}

@Suite(.serialized) struct KeychainAndSettingsTests {
  @Test func keychainAndCredentialFilesEnforceIsolationPermissionsAndErrors() throws {
    typealias Store = KeychainSecureStore
    let (mgr, svc) = (FileManager.default, "ai.omnigent.tests.\(UUID().uuidString)")
    let key = SecureStoreKey(namespace: "oidc", account: "a")
    func perms(_ loc: URL) throws -> Int {
      let val = try mgr.attributesOfItem(atPath: loc.path)[.posixPermissions] as? Int
      return try #require(val)
    }
    let store = Store(mode: .fileBased(build: "aaaa"), serviceName: { _ in svc })
    let other = Store(mode: .fileBased(build: "bbbb"), serviceName: { _ in svc })
    defer { for item in [store, other] { try? item.delete(key: key) } }
    let initial = try store.get(key: key)
    try store.set(key: key, value: dat("one"))
    let isolated = try [store.get(key: key), other.get(key: key)]
    try store.set(key: key, value: dat("two"))
    let updated = try store.get(key: key)
    for _ in 0..<2 { try store.delete(key: key) }
    let dup = Store(
      mode: .fileBased(build: nil), serviceName: { _ in svc }, addItem: { _ in errSecDuplicateItem }
    )
    bad(SecureStoreError.self) { try dup.set(key: key, value: dat("x")) }
    bad(SecureStoreError.self) { try Store.itemData("txt" as CFString, of: "item") }
    let dir = mgr.temporaryDirectory.appending(path: "creds-\(UUID().uuidString)")
    let blk = mgr.temporaryDirectory.appending(path: "blk-\(UUID().uuidString)")
    defer { for loc in [dir, blk] { try? mgr.removeItem(at: loc) } }
    let fileStore = CredentialFileStore(directory: dir)
    let acct = "https://workspace.example.com?o=42"
    let grant = SecureStoreKey(namespace: "databricks", account: acct)
    let oidc = SecureStoreKey(namespace: "oidc", account: acct)
    try fileStore.set(key: grant, value: dat("first"))
    try fileStore.set(key: oidc, value: dat("other"))
    try fileStore.set(key: grant, value: dat("second"))
    let gotFiles = try [fileStore.get(key: grant), fileStore.get(key: oidc)]
    let files = try mgr.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    for _ in 0..<2 { try fileStore.delete(key: grant) }
    let unavail =
      if case .Unavailable = Store.failure(errSecInteractionNotAllowed, operation: "r") {
        true
      } else { false }
    let otherErr =
      if case .Other = Store.failure(errSecParam, operation: "r") { true } else { false }
    try chk(
      store.service(for: "oidc") == "\(svc).build-aaaa", initial == nil,
      isolated == [dat("one"), nil], updated == dat("two"), store.get(key: key) == nil,
      Store.itemData(dat("val") as CFData, of: "item") == dat("val"), unavail, otherErr,
      [
        ("databricks", "ai.omnigent.ios.databricks-oauth"), ("oidc", "ai.omnigent.ios.oidc"),
        ("accounts", "ai.omnigent.accounts"), ("other", "ai.omnigent.other"),
      ].allSatisfy { Store.defaultService(for: $0.0) == $0.1 },
      gotFiles == [dat("second"), dat("other")], files.count == 2, perms(dir) == 0o700,
      files.allSatisfy {
        (try? perms($0)) == 0o600 && !$0.lastPathComponent.contains("example.com")
      }, fileStore.get(key: grant) == nil)
    let left = try #require(mgr.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
    try mgr.setAttributes([.posixPermissions: 0o000], ofItemAtPath: left.path)
    defer { try? mgr.setAttributes([.posixPermissions: 0o600], ofItemAtPath: left.path) }
    bad(SecureStoreError.self) { try fileStore.get(key: oidc) }
    try Data().write(to: blk)
    bad(SecureStoreError.self) {
      try CredentialFileStore(directory: blk).set(key: oidc, value: dat("x"))
    }
  }
  @Test func settingsStorageAndManagedPreferences() async throws {
    try await withDefaults { defs in
      let storage = UserDefaultsSettingsStorage(defaults: defs)
      for (key, val) in [
        ("omnigent.serverURL", "\"https://example.com\""), ("flags", "{\"a\":[1,true,\"x\"]}"),
        ("count", "42"),
      ] {
        try storage.set(key: key, value: val)
        #expect(try storage.get(key: key) == val)
      }
      #expect(defs.string(forKey: "omnigent.serverURL") == "https://example.com")
      for rem in [nil, "null"] as [String?] {
        _ = try (storage.set(key: "k", value: "\"v\""), storage.set(key: "k", value: rem))
        #expect(try storage.get(key: "k") == nil)
      }
      for raw in ["{not json", "[1, null]"] {
        bad(SettingsStorageError.self) { try storage.set(key: "k", value: raw) }
      }
      defs.set(Double.infinity, forKey: "omnigent.number")
      defs.set(Date(timeIntervalSince1970: 0), forKey: "date")
      for key in ["omnigent.number", "date"] {
        bad(SettingsStorageError.self) { try storage.get(key: key) }
      }
    }
    let dom = "ai.omnigent.mac"
    let vals: [String: any Sendable] = [
      "serverUrls": ["https://a.example", "https://b.example"], "enabled": true, "zero": false,
      "count": 1, "when": Date(timeIntervalSince1970: 0), "blob": Data([1, 2, 3]),
      "url": try url("https://example.com"),
    ]
    let managed = ManagedPreferencesSource(
      reader: { key, domain in
        guard domain == dom else { return nil }
        return vals[key]
      }, forced: { $1 == dom && $0 == "serverUrls" })
    chk(
      [
        ("serverUrls", dom, "[\"https://a.example\",\"https://b.example\"]" as String?),
        ("enabled", dom, "true"), ("zero", dom, "false"), ("count", dom, "1"),
        ("when", dom, "\"1970-01-01T00:00:00Z\""), ("blob", dom, "\"AQID\""), ("url", dom, nil),
        ("enabled", "ai.omnigent.other", nil),
      ].allSatisfy { managed.value(key: $0.0, domain: $0.1) == $0.2 },
      managed.isForced(key: "serverUrls", domain: dom), !managed.isForced(key: "count", domain: dom)
    )
    bad(ManagedPreferenceError.nonFiniteNumber) {
      try ManagedPreferencesSource.jsonText(for: Double.nan)
    }
  }
}

@Suite struct HostAndAuthServicesTests {
  private func fetch(_ raw: String, method: String = "GET") async throws -> (Int, String) {
    var request = URLRequest(url: try url(raw))
    request.httpMethod = method
    let ses = URLSession(configuration: .ephemeral)
    defer { ses.finishTasksAndInvalidate() }
    let (data, res) = try await ses.data(for: request)
    return (
      try #require(res as? HTTPURLResponse).statusCode, String(bytes: data, encoding: .utf8) ?? ""
    )
  }
  @Test func coreEntropyAndNetworkPath() async throws {
    let replies = [
      "/.well-known/omnigent.json": ManifestFixtures.localNoAuth,
      "/v1/info": #"{"single_user":true,"accounts_enabled":false}"#,
      "/v1/me": #"{"user_id":"local"}"#,
      "/v1/sessions": #"{"object":"list","data":[],"has_more":false}"#,
    ]
    let srv = try await MockHTTPServer.start {
      replies[$0.path].map { resp(200, $0, ["Content-Type": "application/json"]) } ?? resp(404)
    }
    defer { srv.stop() }
    let core = try ClientCore(
      http: URLSessionHttpTransport(), streams: URLSessionEventStreamTransport(),
      sockets: URLSessionWebSocketTransport(), clock: SystemClock(), scheduler: TaskScheduler(),
      secureStore: InMemorySecureStore(), entropy: SystemEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
    _ = try await core.discoverServer(serverUrl: srv.url(for: ""))
    let out = try await core.connect(serverUrl: srv.url(for: ""), expectedUserId: nil)
    let synced = await eventually {
      srv.requests.contains { $0.path == "/v1/sessions" }
        && srv.requests.contains { $0.path.hasSuffix("/updates") }
    }
    core.openSession(sessionId: "conv_a")
    let streamed = await eventually {
      srv.requests.contains { $0.path == "/v1/sessions/conv_a/stream" }
    }
    core.closeSession(sessionId: "conv_a")
    let ent = SystemEntropySource()
    let (first, second) = try (ent.randomBytes(len: 32), ent.randomBytes(len: 32))
    let empty = try ent.randomBytes(len: 0)
    let err = #expect(throws: EntropyError.self) {
      _ = try SystemEntropySource(fill: { _ in errSecNotAvailable }).randomBytes(len: 32)
    }
    let wifi = NetworkPath(isSatisfied: true, interfaces: ["en0"])
    let none = NetworkPath(isSatisfied: false, interfaces: [])
    let vpn = NetworkPath(isSatisfied: true, interfaces: ["en0", "utun3"])
    let uid = if case .connected(let conn) = out { conn.userId } else { "" }
    let unavail = if case .Unavailable = err { true } else { false }
    chk(
      uid == "local", synced, streamed, first.count == 32, first != second, empty.isEmpty, unavail,
      !wifi.isReturn(after: nil), wifi.isReturn(after: none), vpn.isReturn(after: wifi),
      !wifi.isReturn(after: wifi), !none.isReturn(after: wifi))
  }
  @Test func loopbackRedirectListener() async throws {
    typealias Lis = LoopbackRedirectListener
    typealias Err = LoopbackRedirectError
    typealias Line = Lis.RequestLine
    let (lis, can) = (Lis(), Lis())
    let redir = try await lis.start(path: "/oauth/callback")
    let wait = Task { try await lis.waitForCallback() }
    let (s404, _) = try await fetch("http://127.0.0.1:\(try #require(redir.port))/favicon.ico")
    let (s405, _) = try await fetch("\(redir.absoluteString)?code=x", method: "POST")
    let (s200, body) = try await fetch("\(redir.absoluteString)?code=late")
    let cbURL = try await wait.value
    await abad(Err.notStarted) { try await can.waitForCallback() }
    await abad(Err.self) { try await can.start(path: "/", host: "example.com") }
    let canPort = try #require((try await can.start(path: "/cb")).port)
    await abad(Err.alreadyStarted) { try await can.start(path: "/other") }
    let canWait = Task { try await can.waitForCallback() }
    canWait.cancel()
    await abad(Err.cancelled) { try await canWait.value }
    await abad((any Error).self) { try await fetch("http://127.0.0.1:\(canPort)/cb?code=a") }
    chk(
      s404 == 404, s405 == 405, s200 == 200, cbURL.query == "code=late",
      body.contains("You can close this window"),
      [
        ("GET /cb HTTP/1.1\r\n", nil), ("nonsense\r\n\r\n", Line(method: "", target: "")),
        ("GET /cb?x=1 HTTP/1.1\r\nHost: a\r\n\r\n", Line(method: "GET", target: "/cb?x=1")),
      ].allSatisfy { Lis.requestLine(in: dat($0.0)) == $0.1 },
      Lis.decision(
        for: Line(method: "GET", target: "/cb?code=1"), expectedPath: "/cb", port: nil,
        host: "localhost")
        == .refuse(status: 400, reason: "Bad Request", body: "Malformed request."))
  }
  @Test @MainActor func webAuthenticationPresenter() async throws {
    let (page, box) = (URL(filePath: "/authorize"), AnchorAndBox())
    let scheme = WebAuthenticationCallback.customScheme("ai.omnigent")
    let exp = try url("ai.omnigent:/cb?code=1")
    let auth = WebAuthenticationPresenter(makeSession: box.make)
    func run(ephemeral: Bool = false) async throws -> URL {
      try await auth.authenticate(
        url: page, callback: scheme, prefersEphemeralSession: ephemeral, anchorProvider: box)
    }
    box.configure = { $0.onStart = { $0.complete(exp, nil) } }
    chk(
      try await run(ephemeral: true) == exp,
      box.sessions.last?.prefersEphemeralWebBrowserSession == true)
    box.configure = { $0.startsSuccessfully = false }
    await abad(WebAuthenticationError.failed(message: "The sign-in session could not start.")) {
      try await run()
    }
    box.configure = {
      $0.onStart = { $0.complete(nil, ASWebAuthenticationSessionError(.canceledLogin)) }
    }
    await abad(WebAuthenticationError.cancelled) { try await run() }
    box.configure = nil
    let count = box.sessions.count
    let inFlight = Task { try await run() }
    while box.sessions.count == count { await Task.yield() }
    await abad(WebAuthenticationError.failed(message: "A sign-in is already in progress.")) {
      try await run()
    }
    inFlight.cancel()
    await abad(WebAuthenticationError.cancelled) { try await inFlight.value }
    box.configure = { $0.onStart = { $0.complete(exp, nil) } }
    chk(box.sessions.last?.cancelCount == 1, try await run() == exp)
  }
}

@Suite(.serialized) struct TransportTests {
  private func sseReq(_ raw: String) -> HttpRequest {
    req(raw, hdr: [.init(name: "Accept", value: "text/event-stream")])
  }
  private func wsReq(_ raw: String) -> HttpRequest {
    req(raw, hdr: [.init(name: "Authorization", value: "Bearer test-token")])
  }
  @Test func httpTransportSessionsRedirectsUploadsImagesErrorsAndRedaction() async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [StubURLProtocol.self]
    let xport = URLSessionHttpTransport(session: URLSession(configuration: cfg))
    let json = dat(#"{"ok":true}"#)
    StubURLProtocol.set(200, ["Content-Type": "application/json"], json)
    let okResp = try await xport.send(request: req("http://127.0.0.1:6767/ok"))
    StubURLProtocol.set(404, [:], dat("missing"))
    let miss = try await xport.send(request: req("http://127.0.0.1:6767/missing"))
    StubURLProtocol.reply.withLock { $0 = nil }
    for raw in ["http://127.0.0.1:1/plain", "not a url"] {
      await abad(TransportError.self) { try await xport.send(request: req(raw)) }
    }
    let srv = try await MockHTTPServer.start { _ in resp(307, "", ["Location": "/elsewhere"]) }
    defer { srv.stop() }
    let upload = Data(repeating: 65, count: 256 * 1024)
    let fracs = Mutex<[Double]>([])
    let upResp = try await URLSessionHttpTransport().upload(
      req(srv.url(for: "/files"), "POST", body: upload)
    ) { val in fracs.withLock { $0.append(val) } }
    let sent = fracs.withLock { $0 }
    let imgHost = "https://private-user-images.githubusercontent.com"
    let signed = try url("\(imgHost)/fixture/original")
    StubURLProtocol.set(200, ["Content-Type": "image/png"], dat("bad"))
    await abad(PublicPullRequestImage.Unavailable.self) {
      try await PublicPullRequestImage.read(UUID(), configuration: cfg)
    }
    let mapErr: (any Error) -> TransportError = TransportErrorMapping.map
    guard case .Offline = mapErr(URLError(.cannotConnectToHost)),
      case .Other = mapErr(URLError(.networkConnectionLost)),
      case .Timeout = mapErr(URLError(.timedOut)), case .Cancelled = mapErr(CancellationError()),
      case .Tls = mapErr(URLError(.serverCertificateUntrusted)),
      case .offline = TransportErrorMapping.connectionFailure(
        from: URLError(.networkConnectionLost))
    else {
      Issue.record("unexpected TransportErrorMapping")
      return
    }
    var refused = URLRequest(
      url: try url("https://user:secret@example.test/v1/skills?session_id=conv_1&path=%2Fhome"))
    refused.setValue("host_a", forHTTPHeaderField: "X-Databricks-Omnigent-Slice-Key")
    refused.setValue("Bearer token-value", forHTTPHeaderField: "Authorization")
    let line = try #require(
      RefusedRequestLine.make(refused, status: 400, body: dat(#"{"error":"bad"}"#)))
    let defCfg = URLSessionHttpTransport.makeDefaultSession().configuration
    let dest = PublicPullRequestImage.signedDestination
    chk(
      okResp.status == 200, okResp.body == json, miss.status == 404,
      String(bytes: miss.body, encoding: .utf8) == "missing",
      [
        ("POST", "/v1/sessions/conv_a/events", true),
        ("POST", "/api/2.0/omnigent/v1/sessions/conv_a/events", true),
        ("GET", "/v1/sessions/conv_a/events", false), ("POST", "/v1/sessions", false),
      ].allSatisfy {
        URLSessionHttpTransport.isHeldForTheUser(req("http://127.0.0.1:6767\($0.1)", $0.0)) == $0.2
      },
      URLSessionHttpTransport.makeHeldSession().configuration.timeoutIntervalForRequest == 86_400,
      defCfg.httpCookieStorage == nil, !defCfg.httpShouldSetCookies, defCfg.urlCache == nil,
      !defCfg.waitsForConnectivity, defCfg.timeoutIntervalForRequest == 30, sent.last == 1,
      sent == sent.sorted(), upResp.status == 307, srv.requests.map(\.path) == ["/files"],
      srv.requests.first?.body == upload,
      dest("chart?name=a", signed)?.absoluteString == "\(imgHost)/fixture/chart?name=a",
      [
        "https://example.org/image", "http://private-user-images.githubusercontent.com/chart",
        "../chart",
      ].allSatisfy { dest($0, signed) == nil },
      line.contains("HTTP 400 GET https://example.test/v1/skills key=host_a"),
      line.contains("query=session_id,path"),
      ["conv_1", "secret", "token-value"].allSatisfy { !line.contains($0) },
      RefusedRequestLine.make(refused, status: 200, body: dat("ok")) == nil)
  }
  @Test func eventStreamChunksRedirectsErrorsCancelAndDelegate() async throws {
    let (chunks, cont) = AsyncStream.makeStream(of: Data.self)
    let (cancelChunks, cancelCont) = AsyncStream.makeStream(of: Data.self)
    let routes: [String: MockHTTPServer.Response] = [
      "/start": resp(302, "", ["Location": "/elsewhere"]), "/fail": resp(500, "boom"),
      "/cancel": .streaming(status: 200, headers: [:], chunks: cancelChunks),
    ]
    let srv = try await MockHTTPServer.start {
      routes[$0.path]
        ?? .streaming(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: chunks)
    }
    defer { srv.stop() }
    let xport = URLSessionEventStreamTransport()
    let (sink, redirSink) = (ByteSinkSpy(), ByteSinkSpy())
    let (errSink, cancelSink) = (ByteSinkSpy(), ByteSinkSpy())
    _ = try xport.startStream(request: sseReq(srv.url(for: "/v1/sessions/s1/stream")), sink: sink)
    let pieces = [dat("data: {\"text\":\"caf"), dat("é\"}\n\n")]
    for piece in pieces { cont.yield(piece) }
    cont.finish()
    _ = try xport.startStream(request: sseReq(srv.url(for: "/start")), sink: redirSink)
    _ = try xport.startStream(request: sseReq(srv.url(for: "/fail")), sink: errSink)
    let allDone = await eventually {
      [sink, redirSink, errSink].allSatisfy { $0.snap.last == .finish(nil) }
    }
    let handle = try xport.startStream(request: sseReq(srv.url(for: "/cancel")), sink: cancelSink)
    cancelCont.yield(dat("before\n\n"))
    let gotBefore = await eventually { cancelSink.body == dat("before\n\n") }
    _ = (handle.cancel(), cancelCont.yield(dat("after\n\n")), cancelCont.finish())
    try await Task.sleep(for: .milliseconds(200))
    let (ses, dropSink) = (URLSession(configuration: .ephemeral), ByteSinkSpy())
    let loc = try url("http://127.0.0.1:9/v1/sessions/conv_1/stream")
    let res = try #require(
      HTTPURLResponse(url: loc, statusCode: 400, httpVersion: nil, headerFields: [:]))
    let dropDel = EventStreamDelegate(sink: dropSink)
    dropDel.cancel()
    let dropDisp = await withCheckedContinuation { done in
      dropDel.urlSession(ses, dataTask: ses.dataTask(with: loc), didReceive: res) {
        done.resume(returning: $0)
      }
    }
    let statuses = [sink, redirSink, errSink].compactMap {
      if case .response(let code, _) = $0.snap.first { code } else { nil }
    }
    chk(
      allDone, statuses == [200, 302, 500], sink.body == pieces[0] + pieces[1],
      errSink.body == dat("boom"), !srv.requests.contains { $0.path == "/elsewhere" }, gotBefore,
      cancelSink.body == dat("before\n\n"),
      !cancelSink.snap.contains { if case .finish = $0 { true } else { false } },
      dropDisp == .cancel, dropSink.snap.isEmpty)
  }
  @Test func webSocketExchangesClosesRejectionsOfflineAndDelegate() async throws {
    let (xport, sink) = (URLSessionWebSocketTransport(), MsgSinkSpy())
    let wsSrv = try await MockWebSocketServer.start(echoPrefix: "echo:")
    defer { wsSrv.stop() }
    let handle = try xport.startSocket(request: wsReq(wsSrv.url), sink: sink)
    #expect(await eventually { sink.snap.contains(.opened) })
    let bin = Data([0x6C, 0x73, 0x00, 0xFF])
    _ = try await (handle.sendText(text: "hello"), handle.sendBinary(bytes: bin))
    let echoed = await eventually {
      sink.snap.contains(.message(.text(text: "echo:hello")))
        && sink.snap.contains(.message(.binary(bytes: dat("echo:") + bin)))
    }
    try await wsSrv.sendClose(code: 4001, reason: "bye")
    let closed = await eventually { sink.snap.last == .ended(.closed(code: 4001, reason: "bye")) }
    await abad(TransportError.self) { try await handle.sendText(text: "too late") }
    let delSink = MsgSinkSpy()
    let task = URLSession(configuration: .ephemeral).webSocketTask(
      with: try url("ws://127.0.0.1:9/socket"))
    let del = SocketDelegate(sink: delSink)
    _ = (del.deliver(nil, from: task), del.deliver(.text(text: "late"), from: task))
    let deny = try await MockHTTPServer.start { _ in resp(403, "forbidden") }
    let rejSink = MsgSinkSpy()
    _ = try xport.startSocket(
      request: wsReq(deny.url(for: "/socket").replacingOccurrences(of: "http://", with: "ws://")),
      sink: rejSink)
    let rejected = await eventually { rejSink.snap == [.ended(.handshakeRejected(status: 403))] }
    let deadPort = deny.port
    _ = try await (deny.stop(), Task.sleep(for: .milliseconds(50)))
    let (deadSSE, deadWS) = (ByteSinkSpy(), MsgSinkSpy())
    _ = try URLSessionEventStreamTransport().startStream(
      request: sseReq("http://127.0.0.1:\(deadPort)/s"), sink: deadSSE)
    _ = try xport.startSocket(request: wsReq("ws://127.0.0.1:\(deadPort)/s"), sink: deadWS)
    let sawDead = await eventually { !deadSSE.snap.isEmpty && !deadWS.snap.isEmpty }
    let sseOff = if case .finish(.offline?) = deadSSE.snap.last { true } else { false }
    let wsOff = if case .ended(.failed(.offline)) = deadWS.snap.last { true } else { false }
    chk(
      echoed, closed,
      delSink.snap == [
        .ended(.failed(failure: .other(message: "Unsupported WebSocket frame type.")))
      ], rejected, deny.requests.first?.headers["authorization"] == "Bearer test-token", sawDead,
      sseOff, wsOff)
  }
}

@Suite struct PhoneRelayRoutesTests {
  @Test func proxyRoutingSecurityDowngradeRelaunchWorkspaceAndCancellation() async throws {
    try await withDefaults { defs in
      func send(_ routes: PhoneRelayRoutes, _ verb: String = "GET", _ raw: String) async throws {
        _ = try await URLSessionHttpTransport(routes: routes).send(request: req(raw, verb))
      }
      let routes = PhoneRelayRoutes(defaults: defs)
      let srv = try url("https://Example.test:443/mount?o=12345")
      let (sock, base) = try (url("wss://example.test/updates"), url("https://example.test"))
      let other = try url("https://example.test:8443")
      try routes.install(
        PhoneRelayLink(
          serverURL: srv, host: "relay.local", port: 4321, key: Data(repeating: 1, count: 32)))
      for (tgtURL, proxied) in [(srv, true), (other, false)] {
        let tgt = try #require(try PhoneRelayRoutes.Target(tgtURL))
        _ = try await routes.perform(to: tgt, held: false) {
          #expect($0.configuration.proxyConfigurations.count == (proxied ? 1 : 0))
          return (Data(), URLResponse())
        }
      }
      await abad(TransportError.Tls(message: "This paired server requires a secure connection.")) {
        try await send(routes, "GET", "http://example.test:80/v1/t")
      }
      let restored = PhoneRelayRoutes(defaults: defs)
      await abad(
        TransportError.Offline(message: "Scan the Mac sharing code to reconnect to this server.")
      ) { try await send(restored, "POST", "https://example.test/token") }
      restored.forget(serverURL: srv)
      let wsRoutes = PhoneRelayRoutes(defaults: defs)
      chk(
        routes.isPaired(serverURL: sock), !routes.isPaired(serverURL: other),
        restored.requiresPairing(serverURL: srv), wsRoutes.pairedServerURLs.isEmpty)
      func makeLink(_ shared: Bool = true) throws -> PhoneRelayLink {
        try PhoneRelayLink(
          serverURL: base, host: "desk.local", port: 4321, key: PhoneRelayLink.generateKey(),
          sharesAccount: shared)
      }
      let orig = try makeLink()
      try wsRoutes.install(orig)
      await abad(
        TransportError.Offline(
          message: "Open the paired Mac workspace to use its signed-in session.")
      ) { try await send(wsRoutes, "GET", base.absoluteString) }
      await abad(
        TransportError.Other(message: PairedTransportError.invalidRequest.localizedDescription)
      ) {
        try await URLSessionHttpTransport(pairedWorkspace: orig, routes: wsRoutes).send(
          request: req("https://other.test/v1/sessions"))
      }
      try wsRoutes.install(try makeLink())
      await abad(TransportError.Offline(message: "Scan the Mac sharing code to reconnect.")) {
        try await wsRoutes.workspaceRequest(.sessions, through: orig)
      }
      let tgt = try #require(try PhoneRelayRoutes.Target(base))
      try wsRoutes.install(try makeLink(false))
      await abad(CancellationError.self) {
        try await wsRoutes.perform(to: tgt, held: false) { _ in
          wsRoutes.disconnect(serverURL: base)
          return (dat("stale"), URLResponse())
        }
      }
    }
  }
}

#if os(macOS)
  private enum RelayHelloFixture {
    static func handshake(for name: String) -> [UInt8] {
      let vec: ([UInt8]) -> [UInt8] = {
        [UInt8($0.count >> 8), UInt8(truncatingIfNeeded: $0.count)] + $0
      }
      let hdr: [UInt8] = [3, 3] + [UInt8](repeating: 0, count: 32) + [0, 0, 2, 0x13, 1, 1, 0]
      return [1, 0] + vec(hdr + vec([0, 0] + vec(vec([0] + vec(Array(name.utf8))))))
    }
    static func record(_ raw: [UInt8]) -> Data {
      Data([22, 3, 1, UInt8(raw.count >> 8), UInt8(truncatingIfNeeded: raw.count)] + raw)
    }
  }

  @MainActor @Suite struct MacPhoneRelayTests {
    private func start(
      _ relay: MacPhoneRelay, _ loc: URL, workspace: MacPhoneRelay.Workspace? = nil
    ) async throws -> PhoneRelayLink {
      try relay.start(serverURL: loc, workspace: workspace)
      let end = ContinuousClock.now + .seconds(4)
      while relay.isStarting, ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(relay.errorMessage == nil)
      return try #require(relay.link)
    }
    private nonisolated static func echo(
      _ conn: NWConnection, onBytes: @escaping @Sendable (Int) -> Void
    ) {
      conn.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { data, _, eof, err in
        guard err == nil, let data, !data.isEmpty else {
          conn.cancel()
          return
        }
        onBytes(data.count)
        conn.send(
          content: data,
          completion: .contentProcessed {
            if eof || $0 != nil { conn.cancel() } else { echo(conn, onBytes: onBytes) }
          })
      }
    }
    private func connected(_ link: PhoneRelayLink) async throws -> NWConnection {
      let params = NWParameters(tls: link.tlsOptions(), tcp: NWProtocolTCP.Options())
      params.requiredInterfaceType = .loopback
      let conn = NWConnection(
        host: .ipv4(.loopback), port: try #require(.init(rawValue: link.port)), using: params)
      let queue = DispatchQueue(label: "ai.omnigent.test.phone-relay")
      queue.asyncAfter(deadline: .now() + 5) { [weak conn] in conn?.forceCancel() }
      return try await withCheckedThrowingContinuation { cont in
        conn.stateUpdateHandler = { state in
          let res: Result<NWConnection, NWError>? =
            switch state {
            case .ready: .success(conn)
            case .waiting(let err), .failed(let err): .failure(err)
            case .cancelled: .failure(.posix(.ECANCELED))
            default: nil
            }
          guard let res else { return }
          conn.stateUpdateHandler = nil
          if case .failure = res { conn.cancel() }
          cont.resume(with: res)
        }
        conn.start(queue: queue)
      }
    }
    private func read(_ client: NWConnection, until marker: Data? = nil) async throws -> Data {
      var out = Data()
      while out.count < 262_144 {
        let chunk: Data = try await withCheckedThrowingContinuation { cont in
          client.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { data, _, _, err in
            cont.resume(with: err.map { .failure($0) } ?? .success(data ?? Data()))
          }
        }
        if chunk.isEmpty { break }
        out.append(chunk)
        if marker == nil || marker.map(out.contains) == true { break }
      }
      return out
    }
    @Test func strictConnectClientHelloGatewayFrameAndRouteContainment() async throws {
      let target = try PhoneRelayTarget(try url("https://example.com/chat"))
      let good = "CONNECT EXAMPLE.COM:443 HTTP/1.1\r\nHost: example.com:443"
      let ipv6 = try PhoneRelayTarget(try url("https://[::1]:8443"))
      let (inspect, origin) = (PhoneRelayClientHello.inspect, "https://server.example")
      let msg = RelayHelloFixture.handshake(for: "SERVER.example")
      let head = RelayHelloFixture.record(Array(msg.prefix(20)))
      let tail = RelayHelloFixture.record(Array(msg.dropFirst(20)))
      let wrong = RelayHelloFixture.record(RelayHelloFixture.handshake(for: "other.example"))
      chk(
        target.permits(head: dat(good)),
        ipv6.permits(head: dat("CONNECT [::1]:8443 HTTP/1.1\r\nHost: [::1]:8443")),
        [
          "CONNECT example.com:444 HTTP/1.1\r\nHost: example.com:443",
          "CONNECT other.example.com:443 HTTP/1.1\r\nHost: example.com:443",
          "GET EXAMPLE.COM:443 HTTP/1.1\r\nHost: example.com:443",
          good + "\r\nHost: example.com:443", good + "\r\nTransfer-Encoding: chunked",
          good + "\r\nAuthorization: sample",
        ].allSatisfy { !target.permits(head: dat($0)) },
        inspect(head.prefix(3), "server.example") == .readThrough(5),
        inspect(head + tail + Data([23]), "server.example") == .allowed,
        inspect(wrong, "server.example") == .denied,
        inspect(dat("plain"), "server.example") == .denied,
        try PhoneRelayGateway.configured(
          for: origin, entries: [origin: "https://proxy.example:8443"])?.endpoint
          == .hostPort(host: "proxy.example", port: 8443))
      for raw in ["http://proxy.example", "https://proxy.example/path", "https://127.0.0.1"] {
        bad(RelayError.invalidGateway) {
          try PhoneRelayGateway.configured(for: origin, entries: [origin: raw])
        }
      }
      let denied = try await MockHTTPServer.start { _ in resp(403) }
      defer { denied.stop() }
      let remote = NWConnection(
        host: .ipv4(.loopback), port: try #require(.init(rawValue: denied.port)), using: .tcp)
      defer { remote.cancel() }
      remote.start(queue: .global())
      await abad(RelayError.gatewayDenied) {
        try await PhoneRelayGateway.open(remote, authority: "server.example:8443")
      }
      let base = try url("https://workspace.example/team")
      for route in [
        "//other.example/team/v1/sessions", "https://other.example/team/v1/sessions",
        "/team-b/v1/sessions", "/team/%2e%2E/secrets", "/team/v1/items?access_token=sample",
      ] {
        let cmd = try JSONDecoder().decode(
          PairedTransportRequest.self,
          from: dat(#"{"kind":"http","method":"GET","route":"\#(route)","headers":[]}"#))
        bad(PairedTransportError.invalidRequest) { try cmd.unsignedRequest(serverURL: base) }
      }
      let pipe = Pipe()
      try pipe.fileHandleForWriting.write(contentsOf: Data([66, 0, 128, 0, 1]))
      try pipe.fileHandleForWriting.close()
      bad(TransportError.self) { try SandboxChromeFrame.read(from: pipe.fileHandleForReading) }
    }
    @Test func pairedClientForwardsOnlyConfiguredServerAndWorkspaceEnforcesKeyAndSignOut()
      async throws
    {
      let body = Data((0..<32_768).map { UInt8(truncatingIfNeeded: $0) })
      let received = Mutex(0)
      let (listener, port) = try await ListenerStart.startLoopback(
        queueLabel: "test.phone-relay.echo"
      ) { box, queue in
        box.connection.start(queue: queue)
        Self.echo(box.connection) { count in received.withLock { $0 += count } }
      }
      defer { listener.cancel() }
      let srvURL = try url("https://server.example:\(port)")
      let relay = MacPhoneRelay(loopback: true)
      defer { relay.stop() }
      let link = try await start(relay, srvURL)
      let wrongKey = try PhoneRelayLink(
        serverURL: srvURL, host: link.host, port: link.port, key: PhoneRelayLink.generateKey())
      await abad(NWError.self) { try await self.connected(wrongKey).cancel() }
      let blocked = try await connected(link)
      defer { blocked.cancel() }
      try await sendNW(
        dat("CONNECT other.example:443 HTTP/1.1\r\nHost: other.example:443\r\n\r\n"), to: blocked)
      let blockedReply = try await read(blocked, until: dat("\r\n\r\n"))
      let blockedZero = received.withLock { $0 } == 0
      let (auth, client) = ("server.example:\(port)", try await connected(link))
      defer { client.cancel() }
      let hello = RelayHelloFixture.record(RelayHelloFixture.handshake(for: "server.example"))
      try await sendNW(
        dat("CONNECT \(auth) HTTP/1.1\r\nHost: \(auth)\r\n\r\n") + hello + body, to: client)
      let (res, rotated) = (try await read(client, until: body), try await start(relay, srvURL))
      do { #expect(try await read(client).isEmpty) } catch is NWError {}
      relay.stop()
      let stoppedOK = relay.link == nil && !relay.isStarting
      let active = Mutex(true)
      let exp = PairedWorkspaceReply.sessions(
        [.init(id: "first", title: "Shared", readOnly: false)], loaded: true)
      let wsURL = try url("https://server.example/one")
      let workspace = MacPhoneRelay.Workspace(
        available: { active.withLock { $0 } },
        handle: { if case .sessions = $0 { exp } else { .unavailable("no") } })
      let wsLink = try await start(relay, wsURL, workspace: workspace)
      let scan = try PhoneRelayLink(scanned: wsLink.qrText)
      let wrongWS = try PhoneRelayLink(
        serverURL: wsURL, host: wsLink.host, port: wsLink.port, key: PhoneRelayLink.generateKey(),
        sharesAccount: true)
      func exch(_ peer: PhoneRelayLink) async throws -> PairedWorkspaceReply {
        try await PairedWorkspaceChannel.exchange(.sessions, link: peer, host: .ipv4(.loopback))
      }
      await abad((any Error).self) { try await exch(wrongWS) }
      chk(
        blockedReply.starts(with: dat("HTTP/1.1 403")), blockedZero,
        res == dat("HTTP/1.1 200 Connection Established\r\n\r\n") + hello + body,
        received.withLock { $0 } == hello.count + body.count, rotated.key != link.key, stoppedOK,
        scan.sharesAccount, try await exch(scan) == exp)
      active.withLock { $0 = false }
      await abad((any Error).self) { try await exch(scan) }
      bad(RelayError.signedOut) { try relay.start(serverURL: wsURL, workspace: workspace) }
    }
    @Test func workspaceChunkedUploadFileScopeDenialsAndLiveRotation() async throws {
      let (base, server) = ("https://server.example/mount", try url("https://server.example/mount"))
      let (bytes, writer) = AsyncStream<Data>.makeStream()
      defer { writer.finish() }
      let upstream = try await MockHTTPServer.start { inc in
        if inc.path == "/events" {
          return .streaming(
            status: 200, headers: ["content-type": "text/event-stream"], chunks: bytes)
        }
        let hdrs =
          inc.path.hasSuffix("bad")
          ? [:] : ["X-Omnigent-File-Scope": "workspace", "Set-Cookie": "p=v"]
        return .complete(
          status: 200, headers: hdrs, body: inc.body.isEmpty ? dat("file") : inc.body)
      }
      let wsServer = try await MockWebSocketServer.start(echoPrefix: "echo ")
      let relay = MacPhoneRelay(loopback: true)
      defer { _ = (upstream.stop(), wsServer.stop(), relay.stop()) }
      let workspace = MacPhoneRelay.Workspace(
        available: { true },
        authorize: { kind, incoming in
          let path = try #require(URL(string: incoming.url)?.path)
          if path.hasSuffix("/v1/settings") {
            throw CoreError.Session(
              kind: .forbidden, message: "Denied", detail: nil, requiresSignIn: false,
              deliveryUncertain: false)
          }
          var out = incoming
          out.url =
            kind == .socket
            ? wsServer.url : upstream.url(for: path.hasSuffix("/stream") ? "/events" : path)
          if kind != .socket && !path.hasSuffix("/stream") {
            #expect(incoming.headers.isEmpty)
            out.headers.append(.init(name: "Authorization", value: "Mac fixture"))
          }
          return out
        }, handle: { _ in .unavailable("unused") })
      let link = try await start(relay, server, workspace: workspace)
      try await withDefaults { defs in
        let routes = PhoneRelayRoutes(defaults: defs, workspaceHost: .ipv4(.loopback))
        try routes.install(link)
        let http = URLSessionHttpTransport(pairedWorkspace: link, routes: routes)
        let sse = URLSessionEventStreamTransport(pairedWorkspace: link, routes: routes)
        let sock = URLSessionWebSocketTransport(pairedWorkspace: link, routes: routes)
        let upload = Data(repeating: 0xff, count: 2 * PairedWorkspaceChannel.chunkLimit + 1)
        let files = base + "/v1/sessions/one/resources/environments/env/filesystem/"
        let denyReq = req(base + "/v1/settings")
        let uploaded = try await http.send(
          request: req(
            base + "/v1/sessions/one/resources/files", "POST",
            hdr: [.init(name: "Authorization", value: "Phone")], body: upload))
        let file = try await http.send(request: req(files + "ok"))
        await abad(TransportError.self) { try await http.send(request: req(files + "bad")) }
        let denyStatus = try await http.send(request: denyReq).status
        let (denySSE, events) = (ByteSinkSpy(), ByteSinkSpy())
        let (denyWS, msgs) = (MsgSinkSpy(), MsgSinkSpy())
        let wss = "wss://server.example/mount/v1/"
        let denyS = try sse.startStream(request: denyReq, sink: denySSE)
        let denyW = try sock.startSocket(request: req(wss + "settings"), sink: denyWS)
        let stream = try sse.startStream(
          request: req(base + "/v1/sessions/one/stream"), sink: events)
        let liveWS = try sock.startSocket(request: req(wss + "sessions/updates"), sink: msgs)
        defer {
          for item in [denyS, stream] { item.cancel() }
          for item in [denyW, liveWS] { item.close(code: 1000, reason: "") }
        }
        let event = dat("data: ready\n\n")
        writer.yield(event)
        let deniedAndLive = await eventually {
          denySSE.snap == [.response(status: 403, headers: []), .finish(nil)]
            && denyWS.snap == [.ended(.handshakeRejected(status: 403))] && events.body == event
            && msgs.snap == [.opened]
        }
        try await liveWS.sendText(text: "hello")
        let gotEcho = await eventually { msgs.snap.last == .message(.text(text: "echo hello")) }
        _ = try await start(relay, server)
        let ended = await eventually {
          if case .ended = msgs.snap.last, case .finish = events.snap.last { true } else { false }
        }
        chk(
          uploaded.body == upload, file.body == dat("file"),
          !uploaded.headers.contains { $0.name.lowercased() == "set-cookie" },
          upstream.requests.first?.headers["authorization"] == "Mac fixture", denyStatus == 403,
          deniedAndLive, gotEcho, ended)
      }
    }
  }
#endif
