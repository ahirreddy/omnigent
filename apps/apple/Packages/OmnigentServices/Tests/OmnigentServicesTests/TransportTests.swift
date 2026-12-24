import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentServices

final class StubURLProtocol: URLProtocol {
  struct Reply: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data
  }
  static let reply = Mutex<Reply?>(nil)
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

@Suite(.serialized) struct TransportTests {
  private func sseReq(_ url: String) -> HttpRequest {
    httpReq("GET", url, headers: [.init(name: "Accept", value: "text/event-stream")])
  }
  private func wsReq(_ url: String) -> HttpRequest {
    httpReq("GET", url, headers: [.init(name: "Authorization", value: "Bearer test-token")])
  }

  @Test func httpTransportSessionsRedirectsUploadsImagesErrorsAndRedaction() async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [StubURLProtocol.self]
    let xport = URLSessionHttpTransport(session: URLSession(configuration: cfg))
    let json = Data(#"{"ok":true}"#.utf8)
    StubURLProtocol.reply.withLock {
      $0 = .init(status: 200, headers: ["Content-Type": "application/json"], body: json)
    }
    let okResp = try await xport.send(request: httpReq("GET", "http://127.0.0.1:6767/ok"))
    StubURLProtocol.reply.withLock {
      $0 = .init(status: 404, headers: [:], body: Data("missing".utf8))
    }
    let miss = try await xport.send(request: httpReq("GET", "http://127.0.0.1:6767/missing"))
    #expect(okResp.status == 200 && okResp.body == json)
    #expect(miss.status == 404 && String(bytes: miss.body, encoding: .utf8) == "missing")
    StubURLProtocol.reply.withLock { $0 = nil }
    for bad in ["http://127.0.0.1:1/plain", "not a url"] {
      await #expect(throws: TransportError.self) {
        _ = try await xport.send(request: httpReq("GET", bad))
      }
    }
    let isHeld = URLSessionHttpTransport.isHeldForTheUser
    for (method, path, exp) in [
      ("POST", "/v1/sessions/conv_a/events", true),
      ("POST", "/api/2.0/omnigent/v1/sessions/conv_a/events", true),
      ("GET", "/v1/sessions/conv_a/events", false), ("POST", "/v1/sessions", false),
    ] { #expect(isHeld(httpReq(method, "http://127.0.0.1:6767\(path)")) == exp) }
    let defCfg = URLSessionHttpTransport.makeDefaultSession().configuration
    let heldTimeout = URLSessionHttpTransport.makeHeldSession().configuration
      .timeoutIntervalForRequest
    #expect(
      heldTimeout == 86_400 && defCfg.httpCookieStorage == nil && !defCfg.httpShouldSetCookies)
    #expect(
      defCfg.urlCache == nil && !defCfg.waitsForConnectivity
        && defCfg.timeoutIntervalForRequest == 30)
    let srv = try await MockHTTPServer.start { _ in
      .complete(status: 307, headers: ["Location": "/elsewhere"], body: Data())
    }
    defer { srv.stop() }
    let upload = Data(repeating: 65, count: 256 * 1024)
    let fracs = Mutex<[Double]>([])
    let upResp = try await URLSessionHttpTransport().upload(
      httpReq("POST", srv.url(for: "/files"), body: upload)
    ) { val in fracs.withLock { $0.append(val) } }
    let sent = fracs.withLock { $0 }
    #expect(sent.last == 1 && sent == sent.sorted() && upResp.status == 307)
    #expect(srv.requests.map(\.path) == ["/files"] && srv.requests.first?.body == upload)
    let signed = try testURL("https://private-user-images.githubusercontent.com/fixture/original")
    let dest = PublicPullRequestImage.signedDestination
    let expSigned = "https://private-user-images.githubusercontent.com/fixture/chart?name=a"
    #expect(dest("chart?name=a", signed)?.absoluteString == expSigned)
    for bad in [
      "https://example.org/image", "http://private-user-images.githubusercontent.com/chart",
      "../chart",
    ] { #expect(dest(bad, signed) == nil) }
    StubURLProtocol.reply.withLock {
      $0 = .init(status: 200, headers: ["Content-Type": "image/png"], body: Data("bad".utf8))
    }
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
    var refused = URLRequest(
      url: try testURL("https://user:secret@example.test/v1/skills?session_id=conv_1&path=%2Fhome"))
    refused.setValue("host_a", forHTTPHeaderField: "X-Databricks-Omnigent-Slice-Key")
    refused.setValue("Bearer token-value", forHTTPHeaderField: "Authorization")
    let line = try #require(
      RefusedRequestLine.make(refused, status: 400, body: Data(#"{"error":"bad"}"#.utf8)))
    #expect(line.contains("HTTP 400 GET https://example.test/v1/skills key=host_a"))
    #expect(line.contains("query=session_id,path"))
    for hidden in ["conv_1", "secret", "token-value"] { #expect(!line.contains(hidden)) }
    #expect(RefusedRequestLine.make(refused, status: 200, body: Data("ok".utf8)) == nil)
  }

  @Test func eventStreamChunksRedirectsErrorsCancelAndDelegate() async throws {
    let (chunks, cont) = AsyncStream.makeStream(of: Data.self)
    let (cancelChunks, cancelCont) = AsyncStream.makeStream(of: Data.self)
    let srv = try await MockHTTPServer.start { req in
      switch req.path {
      case "/start": .complete(status: 302, headers: ["Location": "/elsewhere"], body: Data())
      case "/fail": .complete(status: 500, headers: [:], body: Data("boom".utf8))
      case "/cancel": .streaming(status: 200, headers: [:], chunks: cancelChunks)
      default:
        .streaming(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: chunks)
      }
    }
    defer { srv.stop() }
    let xport = URLSessionEventStreamTransport()
    let (sink, redirSink, errSink) = (RecordingByteSink(), RecordingByteSink(), RecordingByteSink())
    _ = try xport.startStream(request: sseReq(srv.url(for: "/v1/sessions/s1/stream")), sink: sink)
    let pieces = [Data("data: {\"text\":\"caf".utf8), Data("é\"}\n\n".utf8)]
    for piece in pieces { cont.yield(piece) }
    cont.finish()
    _ = try xport.startStream(request: sseReq(srv.url(for: "/start")), sink: redirSink)
    _ = try xport.startStream(request: sseReq(srv.url(for: "/fail")), sink: errSink)
    #expect(
      await eventually {
        [sink, redirSink, errSink].allSatisfy { $0.snapshot.last == .finish(nil) }
      })
    guard
      case .response(200, _) = sink.snapshot.first,
      case .response(302, _) = redirSink.snapshot.first,
      case .response(500, _) = errSink.snapshot.first
    else {
      Issue.record("unexpected responses")
      return
    }
    #expect(sink.body == pieces[0] + pieces[1] && errSink.body == Data("boom".utf8))
    #expect(!srv.requests.contains { $0.path == "/elsewhere" })
    let cancelSink = RecordingByteSink()
    let handle = try xport.startStream(request: sseReq(srv.url(for: "/cancel")), sink: cancelSink)
    cancelCont.yield(Data("before\n\n".utf8))
    #expect(await eventually { cancelSink.body == Data("before\n\n".utf8) })
    handle.cancel()
    cancelCont.yield(Data("after\n\n".utf8))
    cancelCont.finish()
    try await Task.sleep(for: .milliseconds(200))
    let gotFin = cancelSink.snapshot.contains { if case .finish = $0 { true } else { false } }
    #expect(cancelSink.body == Data("before\n\n".utf8) && !gotFin)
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
    #expect(
      await eventually {
        sink.snapshot.contains(.message(.text(text: "echo:hello")))
          && sink.snapshot.contains(.message(.binary(bytes: Data("echo:".utf8) + bin)))
      })
    try await wsSrv.sendClose(code: 4001, reason: "bye")
    #expect(await eventually { sink.snapshot.last == .ended(.closed(code: 4001, reason: "bye")) })
    await #expect(throws: TransportError.self) { try await handle.sendText(text: "too late") }
    let delSink = RecordingMessageSink()
    let task = URLSession(configuration: .ephemeral).webSocketTask(
      with: try testURL("ws://127.0.0.1:9/socket"))
    let del = SocketDelegate(sink: delSink)
    del.deliver(nil, from: task)
    del.deliver(.text(text: "late"), from: task)
    #expect(
      delSink.snapshot == [
        .ended(.failed(failure: .other(message: "Unsupported WebSocket frame type.")))
      ])
    let deny = try await MockHTTPServer.start { _ in
      .complete(status: 403, headers: [:], body: Data("forbidden".utf8))
    }
    let rejSink = RecordingMessageSink()
    let rejURL = deny.url(for: "/socket").replacingOccurrences(of: "http://", with: "ws://")
    _ = try xport.startSocket(request: wsReq(rejURL), sink: rejSink)
    #expect(await eventually { rejSink.snapshot == [.ended(.handshakeRejected(status: 403))] })
    #expect(deny.requests.first?.headers["authorization"] == "Bearer test-token")
    let deadPort = deny.port
    deny.stop()
    try await Task.sleep(for: .milliseconds(50))
    let (deadSSE, deadWS) = (RecordingByteSink(), RecordingMessageSink())
    _ = try URLSessionEventStreamTransport().startStream(
      request: sseReq("http://127.0.0.1:\(deadPort)/s"), sink: deadSSE)
    _ = try xport.startSocket(request: wsReq("ws://127.0.0.1:\(deadPort)/s"), sink: deadWS)
    #expect(await eventually { !deadSSE.snapshot.isEmpty && !deadWS.snapshot.isEmpty })
    guard
      case .finish(.offline?) = deadSSE.snapshot.last,
      case .ended(.failed(.offline)) = deadWS.snapshot.last
    else {
      Issue.record("expected offline")
      return
    }
  }
}
