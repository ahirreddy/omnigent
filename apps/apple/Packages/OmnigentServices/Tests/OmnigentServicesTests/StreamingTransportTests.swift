import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentServices

@Suite struct EventStreamTransportTests {
  private func request(_ url: String) -> HttpRequest {
    HttpRequest(
      method: "GET", url: url,
      headers: [HttpHeader(name: "Accept", value: "text/event-stream")], body: nil)
  }

  @Test func deliversResponseThenChunksExactlyAndFinishes() async throws {
    let (chunks, continuation) = AsyncStream.makeStream(of: Data.self)
    let server = try await MockHTTPServer.start { _ in
      .streaming(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: chunks)
    }
    defer { server.stop() }
    let sink = RecordingByteSink()

    _ = try URLSessionEventStreamTransport().startStream(
      request: request(server.url(for: "/v1/sessions/s1/stream")), sink: sink)

    let pieces = [Data("data: {\"text\":\"caf".utf8), Data("é\"}\n\n".utf8)]
    let expected = pieces.reduce(into: Data()) { $0.append($1) }
    for piece in pieces { continuation.yield(piece) }
    continuation.finish()

    #expect(await eventually { sink.snapshot.last == .finish(nil) })
    guard case .response(let status, _) = sink.snapshot.first else {
      Issue.record("expected response first: \(sink.snapshot)")
      return
    }
    #expect(status == 200 && sink.body == expected)
  }

  @Test func redirectAndServerErrorArriveAsResponsesWithoutFollowing() async throws {
    let server = try await MockHTTPServer.start { request in
      request.path == "/start"
        ? .complete(status: 302, headers: ["Location": "/elsewhere"], body: Data())
        : .complete(status: 500, headers: [:], body: Data("boom".utf8))
    }
    defer { server.stop() }

    let redirectSink = RecordingByteSink()
    _ = try URLSessionEventStreamTransport().startStream(
      request: request(server.url(for: "/start")), sink: redirectSink)
    #expect(await eventually { redirectSink.snapshot.last == .finish(nil) })
    guard case .response(302, _) = redirectSink.snapshot.first else {
      Issue.record("expected 302: \(redirectSink.snapshot)")
      return
    }
    #expect(server.requests.map(\.path) == ["/start"])

    let errorSink = RecordingByteSink()
    _ = try URLSessionEventStreamTransport().startStream(
      request: request(server.url(for: "/fail")), sink: errorSink)
    #expect(await eventually { errorSink.snapshot.last == .finish(nil) })
    guard case .response(500, _) = errorSink.snapshot.first else {
      Issue.record("expected 500: \(errorSink.snapshot)")
      return
    }
    #expect(errorSink.body == Data("boom".utf8))
  }

  @Test func cancelStopsDeliveryAndClosedPortFinishesOffline() async throws {
    let (chunks, continuation) = AsyncStream.makeStream(of: Data.self)
    let server = try await MockHTTPServer.start { _ in
      .streaming(status: 200, headers: [:], chunks: chunks)
    }
    defer { server.stop() }
    let sink = RecordingByteSink()
    let handle = try URLSessionEventStreamTransport().startStream(
      request: request(server.url(for: "/stream")), sink: sink)
    continuation.yield(Data("before\n\n".utf8))
    #expect(await eventually { sink.body == Data("before\n\n".utf8) })

    handle.cancel()
    continuation.yield(Data("after\n\n".utf8))
    continuation.finish()
    try await Task.sleep(for: .milliseconds(200))
    #expect(sink.body == Data("before\n\n".utf8))
    #expect(!sink.snapshot.contains { if case .finish = $0 { true } else { false } })

    let offlineSink = RecordingByteSink()
    let closed = try await closedPortURL(path: "/stream")
    _ = try URLSessionEventStreamTransport().startStream(request: request(closed), sink: offlineSink)
    #expect(await eventually { !offlineSink.snapshot.isEmpty })
    guard case .finish(.offline?) = offlineSink.snapshot.last else {
      Issue.record("expected offline finish: \(offlineSink.snapshot)")
      return
    }
  }

  @Test func refusedDelegateBuffersBodyAndDropsEventsAfterCancel() async throws {
    let session = URLSession(configuration: .ephemeral)
    let url = try #require(URL(string: "http://127.0.0.1:9/v1/sessions/conv_1/stream"))
    let task = session.dataTask(with: url)
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: [:]))
    let sink = RecordingByteSink()
    let delegate = EventStreamDelegate(sink: sink)
    let disposition = await withCheckedContinuation { continuation in
      delegate.urlSession(session, dataTask: task, didReceive: response) {
        continuation.resume(returning: $0)
      }
    }
    #expect(disposition == .allow && sink.snapshot.isEmpty)

    let body = Data(#"{"error":{"code":"wrong_replica"}}"#.utf8)
    delegate.urlSession(session, dataTask: task, didReceive: body)
    delegate.urlSession(session, task: task, didCompleteWithError: nil)
    #expect(sink.snapshot == [.response(status: 400, headers: []), .chunk(body), .finish(nil)])

    let cancelled = RecordingByteSink()
    let cancelledDelegate = EventStreamDelegate(sink: cancelled)
    cancelledDelegate.cancel()
    let cancelDisposition = await withCheckedContinuation { continuation in
      cancelledDelegate.urlSession(session, dataTask: task, didReceive: response) {
        continuation.resume(returning: $0)
      }
    }
    #expect(cancelDisposition == .cancel && cancelled.snapshot.isEmpty)
  }
}

@Suite struct WebSocketTransportTests {
  private func request(_ url: String) -> HttpRequest {
    HttpRequest(
      method: "GET", url: url,
      headers: [HttpHeader(name: "Authorization", value: "Bearer test-token")], body: nil)
  }

  @Test func exchangesTextAndBinaryFramesAndDeliversServerClose() async throws {
    let server = try await MockWebSocketServer.start(echoPrefix: "echo:")
    defer { server.stop() }
    let sink = RecordingMessageSink()
    let handle = try URLSessionWebSocketTransport().startSocket(
      request: request(server.url), sink: sink)

    #expect(await eventually { sink.snapshot.contains(.opened) })
    try await handle.sendText(text: "hello")
    let binary = Data([0x6C, 0x73, 0x00, 0xFF])
    try await handle.sendBinary(bytes: binary)
    #expect(
      await eventually {
        sink.snapshot.contains(.message(.text(text: "echo:hello")))
          && sink.snapshot.contains(.message(.binary(bytes: Data("echo:".utf8) + binary)))
      })

    try await server.sendClose(code: 4001, reason: "bye")
    #expect(await eventually { sink.snapshot.last == .ended(.closed(code: 4001, reason: "bye")) })
    await #expect(throws: TransportError.self) { try await handle.sendText(text: "too late") }
  }

  @Test func clientCloseEndsOnceAndUnknownFrameTerminatesOnce() async throws {
    let server = try await MockWebSocketServer.start()
    defer { server.stop() }
    let sink = RecordingMessageSink()
    let handle = try URLSessionWebSocketTransport().startSocket(
      request: request(server.url), sink: sink)
    #expect(await eventually { sink.snapshot.contains(.opened) })
    handle.close(code: 1001, reason: "reconnecting")
    #expect(
      await eventually {
        sink.snapshot.filter { if case .ended = $0 { true } else { false } }.count == 1
      })

    let delegateSink = RecordingMessageSink()
    let session = URLSession(configuration: .ephemeral)
    let task = session.webSocketTask(with: try #require(URL(string: "ws://127.0.0.1:9/socket")))
    let delegate = SocketDelegate(sink: delegateSink)
    delegate.deliver(nil, from: task)
    delegate.deliver(.text(text: "late"), from: task)
    #expect(
      delegateSink.snapshot == [
        .ended(.failed(failure: .other(message: "Unsupported WebSocket frame type.")))
      ])
  }

  @Test func handshakeRejectionAndClosedPortReportFailure() async throws {
    let server = try await MockHTTPServer.start { _ in
      .complete(status: 403, headers: [:], body: Data("forbidden".utf8))
    }
    defer { server.stop() }
    let rejectedSink = RecordingMessageSink()
    let url = server.url(for: "/socket").replacingOccurrences(of: "http://", with: "ws://")
    _ = try URLSessionWebSocketTransport().startSocket(request: request(url), sink: rejectedSink)
    #expect(await eventually { rejectedSink.snapshot == [.ended(.handshakeRejected(status: 403))] })
    #expect(server.requests.first?.headers["authorization"] == "Bearer test-token")

    let offlineSink = RecordingMessageSink()
    let closed = try await closedPortURL(path: "/socket")
      .replacingOccurrences(of: "http://", with: "ws://")
    _ = try URLSessionWebSocketTransport().startSocket(request: request(closed), sink: offlineSink)
    #expect(await eventually { !offlineSink.snapshot.isEmpty })
    guard case .ended(.failed(.offline)) = offlineSink.snapshot.last else {
      Issue.record("expected offline end: \(offlineSink.snapshot)")
      return
    }
  }
}
