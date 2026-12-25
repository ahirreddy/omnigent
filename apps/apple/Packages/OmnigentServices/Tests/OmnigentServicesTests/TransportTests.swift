import AuthenticationServices
import Foundation
import Network
import OmnigentCoreFFI
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentServices

final class StubURLProtocol: URLProtocol {
  struct Reply {
    let status: Int
    let headers: [String: String]
    let body: Data
  }
  static let reply = Mutex<Reply?>(nil)
  static func set(_ status: Int, _ hdrs: [String: String] = [:], _ body: Data = Data()) {
    reply.withLock { $0 = Reply(status: status, headers: hdrs, body: body) }
  }
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let tgt = request.url ?? URL(filePath: "/")
    if let rep = Self.reply.withLock({ $0 }),
      let resp = HTTPURLResponse(
        url: tgt, statusCode: rep.status, httpVersion: "HTTP/1.1", headerFields: rep.headers)
    {
      client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: rep.body)
    } else {
      let resp = URLResponse(
        url: tgt, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
      client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
    }
    client?.urlProtocolDidFinishLoading(self)
  }
}

@MainActor private final class FakeSignInSession: WebAuthenticationSessionRunning {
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
    configure?(ses)
    sessions.append(ses)
    return ses
  }
}

@Suite(.serialized) struct KeychainAndSettingsTests {
  @Test func keychainAndCredentialFilesEnforceIsolationPermissionsAndErrors() throws {
    typealias Store = KeychainSecureStore
    let mgr = FileManager.default
    func perms(_ url: URL) throws -> Int {
      let val = try mgr.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
      return try #require(val)
    }
    let svc = "ai.omnigent.tests.\(UUID().uuidString)"
    let store = Store(mode: .fileBased(build: "aaaa"), serviceName: { _ in svc })
    let other = Store(mode: .fileBased(build: "bbbb"), serviceName: { _ in svc })
    let key = SecureStoreKey(namespace: "oidc", account: "a")
    defer { for item in [store, other] { try? item.delete(key: key) } }
    let initial = try store.get(key: key)
    try store.set(key: key, value: utf8Data("one"))
    let isolated = try [store.get(key: key), other.get(key: key)]
    try store.set(key: key, value: utf8Data("two"))
    let updated = try store.get(key: key)
    try store.delete(key: key)
    try store.delete(key: key)
    #expect(store.service(for: "oidc") == "\(svc).build-aaaa" && initial == nil)
    #expect(isolated == [utf8Data("one"), nil] && updated == utf8Data("two"))
    #expect(try store.get(key: key) == nil)
    let dup = Store(
      mode: .fileBased(build: nil), serviceName: { _ in svc }, addItem: { _ in errSecDuplicateItem }
    )
    #expect(throws: SecureStoreError.self) { try dup.set(key: key, value: utf8Data("x")) }
    let raw = utf8Data("val")
    #expect(try Store.itemData(raw as CFData, of: "item") == raw)
    #expect(throws: SecureStoreError.self) { _ = try Store.itemData("txt" as CFString, of: "item") }
    let unavail =
      if case .Unavailable = Store.failure(errSecInteractionNotAllowed, operation: "r") {
        true
      } else { false }
    let otherErr =
      if case .Other = Store.failure(errSecParam, operation: "r") { true } else { false }
    #expect(unavail && otherErr)
    for (nsName, exp) in [
      ("databricks", "ai.omnigent.ios.databricks-oauth"), ("oidc", "ai.omnigent.ios.oidc"),
      ("accounts", "ai.omnigent.accounts"), ("other", "ai.omnigent.other"),
    ] { #expect(Store.defaultService(for: nsName) == exp) }
    let dir = mgr.temporaryDirectory.appending(path: "creds-\(UUID().uuidString)")
    defer { try? mgr.removeItem(at: dir) }
    let fileStore = CredentialFileStore(directory: dir)
    let acct = "https://workspace.example.com?o=42"
    let grant = SecureStoreKey(namespace: "databricks", account: acct)
    let oidc = SecureStoreKey(namespace: "oidc", account: acct)
    try fileStore.set(key: grant, value: utf8Data("first"))
    try fileStore.set(key: oidc, value: utf8Data("other"))
    try fileStore.set(key: grant, value: utf8Data("second"))
    let gotFiles = try [fileStore.get(key: grant), fileStore.get(key: oidc)]
    let files = try mgr.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    #expect(gotFiles == [utf8Data("second"), utf8Data("other")] && files.count == 2)
    #expect(try perms(dir) == 0o700)
    for file in files {
      #expect(try perms(file) == 0o600)
      #expect(!file.lastPathComponent.contains("example.com"))
    }
    try fileStore.delete(key: grant)
    try fileStore.delete(key: grant)
    #expect(try fileStore.get(key: grant) == nil)
    let left = try #require(mgr.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
    try mgr.setAttributes([.posixPermissions: 0o000], ofItemAtPath: left.path)
    defer { try? mgr.setAttributes([.posixPermissions: 0o600], ofItemAtPath: left.path) }
    #expect(throws: SecureStoreError.self) { try fileStore.get(key: oidc) }
    let blk = mgr.temporaryDirectory.appending(path: "blk-\(UUID().uuidString)")
    defer { try? mgr.removeItem(at: blk) }
    try Data().write(to: blk)
    #expect(throws: SecureStoreError.self) {
      try CredentialFileStore(directory: blk).set(key: oidc, value: utf8Data("x"))
    }
  }

  @Test func settingsStorageAndManagedPreferences() async throws {
    try await withDefaults { defs in
      let storage = UserDefaultsSettingsStorage(defaults: defs)
      for (key, val) in [
        ("omnigent.serverURL", "\"https://example.com\""),
        ("flags", "{\"a\":[1,true,\"x\"]}"), ("count", "42"),
      ] {
        try storage.set(key: key, value: val)
        #expect(try storage.get(key: key) == val)
      }
      #expect(defs.string(forKey: "omnigent.serverURL") == "https://example.com")
      for rem in [nil, "null"] as [String?] {
        try storage.set(key: "k", value: "\"v\"")
        try storage.set(key: "k", value: rem)
        #expect(try storage.get(key: "k") == nil)
      }
      for bad in ["{not json", "[1, null]"] {
        #expect(throws: SettingsStorageError.self) { try storage.set(key: "k", value: bad) }
      }
      defs.set(Double.infinity, forKey: "omnigent.number")
      defs.set(Date(timeIntervalSince1970: 0), forKey: "date")
      for key in ["omnigent.number", "date"] {
        #expect(throws: SettingsStorageError.self) { try storage.get(key: key) }
      }
    }
    let dom = "ai.omnigent.mac"
    let vals: [String: any Sendable] = [
      "serverUrls": ["https://a.example", "https://b.example"], "enabled": true, "zero": false,
      "count": 1, "when": Date(timeIntervalSince1970: 0), "blob": Data([1, 2, 3]),
      "url": try testURL("https://example.com"),
    ]
    let managed = ManagedPreferencesSource(
      reader: { key, domain in
        guard domain == dom else { return nil }
        return vals[key]
      },
      forced: { $1 == dom && $0 == "serverUrls" })
    #expect(
      [
        ("serverUrls", dom, "[\"https://a.example\",\"https://b.example\"]" as String?),
        ("enabled", dom, "true"), ("zero", dom, "false"), ("count", dom, "1"),
        ("when", dom, "\"1970-01-01T00:00:00Z\""), ("blob", dom, "\"AQID\""), ("url", dom, nil),
        ("enabled", "ai.omnigent.other", nil),
      ].allSatisfy { managed.value(key: $0.0, domain: $0.1) == $0.2 })
    #expect(managed.isForced(key: "serverUrls", domain: dom))
    #expect(!managed.isForced(key: "count", domain: dom))
    #expect(throws: ManagedPreferenceError.nonFiniteNumber) {
      _ = try ManagedPreferencesSource.jsonText(for: Double.nan)
    }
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
      replies[req.path].map { mockResp(200, $0, ["Content-Type": "application/json"]) }
        ?? mockResp(404)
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
    let first = try ent.randomBytes(len: 32)
    let second = try ent.randomBytes(len: 32)
    let empty = try ent.randomBytes(len: 0)
    let err = #expect(throws: EntropyError.self) {
      _ = try SystemEntropySource(fill: { _ in errSecNotAvailable }).randomBytes(len: 32)
    }
    let unavail = if case .Unavailable = err { true } else { false }
    let wifi = NetworkPath(isSatisfied: true, interfaces: ["en0"])
    let none = NetworkPath(isSatisfied: false, interfaces: [])
    let vpn = NetworkPath(isSatisfied: true, interfaces: ["en0", "utun3"])
    #expect(synced && streamed && first.count == 32 && first != second && empty.isEmpty && unavail)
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
    #expect(s404 == 404 && s405 == 405 && s200 == 200 && cbURL.query == "code=late")
    #expect(body.contains("You can close this window"))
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
    ] { #expect(Lis.requestLine(in: utf8Data(raw)) == exp) }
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

@Suite(.serialized) struct TransportTests {
  private func sseReq(_ url: String) -> HttpRequest {
    httpReq(url, headers: [.init(name: "Accept", value: "text/event-stream")])
  }
  private func wsReq(_ url: String) -> HttpRequest {
    httpReq(url, headers: [.init(name: "Authorization", value: "Bearer test-token")])
  }

  @Test func httpTransportSessionsRedirectsUploadsImagesErrorsAndRedaction() async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [StubURLProtocol.self]
    let xport = URLSessionHttpTransport(session: URLSession(configuration: cfg))
    let json = utf8Data(#"{"ok":true}"#)
    StubURLProtocol.set(200, ["Content-Type": "application/json"], json)
    let okResp = try await xport.send(request: httpReq("http://127.0.0.1:6767/ok"))
    StubURLProtocol.set(404, [:], utf8Data("missing"))
    let miss = try await xport.send(request: httpReq("http://127.0.0.1:6767/missing"))
    #expect(okResp.status == 200 && okResp.body == json)
    #expect(miss.status == 404 && String(bytes: miss.body, encoding: .utf8) == "missing")
    StubURLProtocol.reply.withLock { $0 = nil }
    for bad in ["http://127.0.0.1:1/plain", "not a url"] {
      await #expect(throws: TransportError.self) { _ = try await xport.send(request: httpReq(bad)) }
    }
    let isHeld = URLSessionHttpTransport.isHeldForTheUser
    let heldCases = [
      ("POST", "/v1/sessions/conv_a/events", true),
      ("POST", "/api/2.0/omnigent/v1/sessions/conv_a/events", true),
      ("GET", "/v1/sessions/conv_a/events", false), ("POST", "/v1/sessions", false),
    ]
    let defCfg = URLSessionHttpTransport.makeDefaultSession().configuration
    let heldSec = URLSessionHttpTransport.makeHeldSession().configuration.timeoutIntervalForRequest
    #expect(
      heldCases.allSatisfy { isHeld(httpReq("http://127.0.0.1:6767\($0.1)", $0.0)) == $0.2 }
        && heldSec == 86_400 && defCfg.httpCookieStorage == nil && !defCfg.httpShouldSetCookies
        && defCfg.urlCache == nil && !defCfg.waitsForConnectivity
        && defCfg.timeoutIntervalForRequest == 30)
    let srv = try await MockHTTPServer.start { _ in mockResp(307, "", ["Location": "/elsewhere"]) }
    defer { srv.stop() }
    let upload = Data(repeating: 65, count: 256 * 1024)
    let fracs = Mutex<[Double]>([])
    let upResp = try await URLSessionHttpTransport().upload(
      httpReq(srv.url(for: "/files"), "POST", body: upload)
    ) { val in fracs.withLock { $0.append(val) } }
    let sent = fracs.withLock { $0 }
    #expect(sent.last == 1 && sent == sent.sorted() && upResp.status == 307)
    #expect(srv.requests.map(\.path) == ["/files"] && srv.requests.first?.body == upload)
    let imgHost = "https://private-user-images.githubusercontent.com"
    let signed = try testURL("\(imgHost)/fixture/original")
    let dest = PublicPullRequestImage.signedDestination
    let badImgs = [
      "https://example.org/image", "http://private-user-images.githubusercontent.com/chart",
      "../chart",
    ]
    #expect(
      dest("chart?name=a", signed)?.absoluteString == "\(imgHost)/fixture/chart?name=a"
        && badImgs.allSatisfy { dest($0, signed) == nil })
    StubURLProtocol.set(200, ["Content-Type": "image/png"], utf8Data("bad"))
    await #expect(throws: PublicPullRequestImage.Unavailable.self) {
      try await PublicPullRequestImage.read(UUID(), configuration: cfg)
    }
    let mapErr: (any Error) -> TransportError = TransportErrorMapping.map
    guard
      case .Offline = mapErr(URLError(.cannotConnectToHost)),
      case .Other = mapErr(URLError(.networkConnectionLost)),
      case .Timeout = mapErr(URLError(.timedOut)), case .Cancelled = mapErr(CancellationError()),
      case .Tls = mapErr(URLError(.serverCertificateUntrusted)),
      case .offline = TransportErrorMapping.connectionFailure(
        from: URLError(.networkConnectionLost))
    else {
      Issue.record("unexpected TransportErrorMapping")
      return
    }
    let reqURL = try testURL(
      "https://user:secret@example.test/v1/skills?session_id=conv_1&path=%2Fhome")
    var refused = URLRequest(url: reqURL)
    refused.setValue("host_a", forHTTPHeaderField: "X-Databricks-Omnigent-Slice-Key")
    refused.setValue("Bearer token-value", forHTTPHeaderField: "Authorization")
    let line = try #require(
      RefusedRequestLine.make(refused, status: 400, body: utf8Data(#"{"error":"bad"}"#)))
    #expect(
      line.contains("HTTP 400 GET https://example.test/v1/skills key=host_a")
        && line.contains("query=session_id,path")
        && ["conv_1", "secret", "token-value"].allSatisfy { !line.contains($0) }
        && RefusedRequestLine.make(refused, status: 200, body: utf8Data("ok")) == nil)
  }

  @Test func eventStreamChunksRedirectsErrorsCancelAndDelegate() async throws {
    let (chunks, cont) = AsyncStream.makeStream(of: Data.self)
    let (cancelChunks, cancelCont) = AsyncStream.makeStream(of: Data.self)
    let routes: [String: MockHTTPServer.Response] = [
      "/start": mockResp(302, "", ["Location": "/elsewhere"]),
      "/fail": mockResp(500, "boom"),
      "/cancel": .streaming(status: 200, headers: [:], chunks: cancelChunks),
    ]
    let srv = try await MockHTTPServer.start { req in
      routes[req.path]
        ?? .streaming(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: chunks)
    }
    defer { srv.stop() }
    let xport = URLSessionEventStreamTransport()
    let (sink, redirSink, errSink) = (RecordingByteSink(), RecordingByteSink(), RecordingByteSink())
    _ = try xport.startStream(request: sseReq(srv.url(for: "/v1/sessions/s1/stream")), sink: sink)
    let pieces = [utf8Data("data: {\"text\":\"caf"), utf8Data("é\"}\n\n")]
    for piece in pieces { cont.yield(piece) }
    cont.finish()
    _ = try xport.startStream(request: sseReq(srv.url(for: "/start")), sink: redirSink)
    _ = try xport.startStream(request: sseReq(srv.url(for: "/fail")), sink: errSink)
    let allDone = await eventually {
      [sink, redirSink, errSink].allSatisfy { $0.snapshot.last == .finish(nil) }
    }
    let statuses = [sink, redirSink, errSink].compactMap {
      if case .response(let code, _) = $0.snapshot.first { code } else { nil }
    }
    #expect(allDone && statuses == [200, 302, 500] && sink.body == pieces[0] + pieces[1])
    #expect(errSink.body == utf8Data("boom") && !srv.requests.contains { $0.path == "/elsewhere" })
    let cancelSink = RecordingByteSink()
    let handle = try xport.startStream(request: sseReq(srv.url(for: "/cancel")), sink: cancelSink)
    cancelCont.yield(utf8Data("before\n\n"))
    let gotBefore = await eventually { cancelSink.body == utf8Data("before\n\n") }
    handle.cancel()
    cancelCont.yield(utf8Data("after\n\n"))
    cancelCont.finish()
    try await Task.sleep(for: .milliseconds(200))
    let gotFin = cancelSink.snapshot.contains { if case .finish = $0 { true } else { false } }
    let ses = URLSession(configuration: .ephemeral)
    let url = try testURL("http://127.0.0.1:9/v1/sessions/conv_1/stream")
    let resp = try #require(
      HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: [:]))
    let dropSink = RecordingByteSink()
    let dropDel = EventStreamDelegate(sink: dropSink)
    dropDel.cancel()
    let dropDisp = await withCheckedContinuation { res in
      dropDel.urlSession(ses, dataTask: ses.dataTask(with: url), didReceive: resp) {
        res.resume(returning: $0)
      }
    }
    #expect(gotBefore && cancelSink.body == utf8Data("before\n\n") && !gotFin)
    #expect(dropDisp == .cancel && dropSink.snapshot.isEmpty)
  }

  @Test func webSocketExchangesClosesRejectionsOfflineAndDelegate() async throws {
    let xport = URLSessionWebSocketTransport()
    let wsSrv = try await MockWebSocketServer.start(echoPrefix: "echo:")
    defer { wsSrv.stop() }
    let sink = RecordingMessageSink()
    let handle = try xport.startSocket(request: wsReq(wsSrv.url), sink: sink)
    #expect(await eventually { sink.snapshot.contains(.opened) })
    let bin = Data([0x6C, 0x73, 0x00, 0xFF])
    try await handle.sendText(text: "hello")
    try await handle.sendBinary(bytes: bin)
    let echoed = await eventually {
      sink.snapshot.contains(.message(.text(text: "echo:hello")))
        && sink.snapshot.contains(.message(.binary(bytes: utf8Data("echo:") + bin)))
    }
    try await wsSrv.sendClose(code: 4001, reason: "bye")
    let closed = await eventually {
      sink.snapshot.last == .ended(.closed(code: 4001, reason: "bye"))
    }
    #expect(echoed && closed)
    await #expect(throws: TransportError.self) { try await handle.sendText(text: "too late") }
    let delSink = RecordingMessageSink()
    let task = URLSession(configuration: .ephemeral).webSocketTask(
      with: try testURL("ws://127.0.0.1:9/socket"))
    let del = SocketDelegate(sink: delSink)
    del.deliver(nil, from: task)
    del.deliver(.text(text: "late"), from: task)
    let badFrame = SocketEnd.failed(failure: .other(message: "Unsupported WebSocket frame type."))
    #expect(delSink.snapshot == [.ended(badFrame)])
    let deny = try await MockHTTPServer.start { _ in mockResp(403, "forbidden") }
    let rejSink = RecordingMessageSink()
    let rejURL = deny.url(for: "/socket").replacingOccurrences(of: "http://", with: "ws://")
    _ = try xport.startSocket(request: wsReq(rejURL), sink: rejSink)
    let rejected = await eventually {
      rejSink.snapshot == [.ended(.handshakeRejected(status: 403))]
    }
    #expect(rejected && deny.requests.first?.headers["authorization"] == "Bearer test-token")
    let deadPort = deny.port
    deny.stop()
    try await Task.sleep(for: .milliseconds(50))
    let (deadSSE, deadWS) = (RecordingByteSink(), RecordingMessageSink())
    _ = try URLSessionEventStreamTransport().startStream(
      request: sseReq("http://127.0.0.1:\(deadPort)/s"), sink: deadSSE)
    _ = try xport.startSocket(request: wsReq("ws://127.0.0.1:\(deadPort)/s"), sink: deadWS)
    let sawDead = await eventually { !deadSSE.snapshot.isEmpty && !deadWS.snapshot.isEmpty }
    let sseOff = if case .finish(.offline?) = deadSSE.snapshot.last { true } else { false }
    let wsOff = if case .ended(.failed(.offline)) = deadWS.snapshot.last { true } else { false }
    #expect(sawDead && sseOff && wsOff)
  }
}
