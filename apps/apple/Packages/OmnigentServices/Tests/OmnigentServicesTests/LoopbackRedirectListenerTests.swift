import Foundation
import Network
import Testing

@testable import OmnigentServices

@Suite struct LoopbackRedirectListenerTests {
  private func url(_ string: String) throws -> URL { try #require(URL(string: string)) }

  private func get(_ url: URL) async throws -> (Int, String) {
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(from: url)
    let status = try #require(response as? HTTPURLResponse).statusCode
    return (status, String(bytes: data, encoding: .utf8) ?? "")
  }

  private func connect(to redirect: URL) throws -> NWConnection {
    let port = try #require(redirect.port)
    let endpointPort = try #require(NWEndpoint.Port(rawValue: UInt16(port)))
    let connection = NWConnection(host: "127.0.0.1", port: endpointPort, using: .tcp)
    connection.start(queue: .global())
    return connection
  }

  private func send(_ connection: NWConnection, _ text: String) async throws {
    try await withCheckedThrowingContinuation { continuation in
      connection.send(
        content: Data(text.utf8),
        completion: .contentProcessed(continuation.resumeOnSend))
    }
  }

  @Test func receivesCallbackAndAssemblesFragmentedRequests() async throws {
    let listener = LoopbackRedirectListener()
    let redirect = try await listener.start(path: "/cb")
    let waiter = Task { try await listener.waitForCallback() }
    let connection = try connect(to: redirect)
    defer { connection.cancel() }

    try await send(connection, "GET /cb?code=spl")
    try await Task.sleep(for: .milliseconds(50))
    try await send(connection, "it&state=xyz HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")

    let callback = try await waiter.value
    #expect(callback.query == "code=split&state=xyz")
  }

  @Test func ignoresUnmatchedPathsAndMethodsUntilValidCallbackArrives() async throws {
    let listener = LoopbackRedirectListener()
    let redirect = try await listener.start(path: "/oauth/callback")
    let waiter = Task { try await listener.waitForCallback() }
    let port = try #require(redirect.port)

    let (missing, _) = try await get(url("http://127.0.0.1:\(port)/favicon.ico"))
    #expect(missing == 404)

    var post = URLRequest(url: try url("\(redirect.absoluteString)?code=x"))
    post.httpMethod = "POST"
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    let (_, postResponse) = try await session.data(for: post)
    #expect((postResponse as? HTTPURLResponse)?.statusCode == 405)

    let (ok, body) = try await get(url("\(redirect.absoluteString)?code=late"))
    #expect(ok == 200)
    #expect(body.contains("You can close this window"))
    #expect(try await waiter.value.query == "code=late")
  }

  @Test func lifecycleErrorsAndCancellation() async throws {
    let unstarted = LoopbackRedirectListener()
    await #expect(throws: LoopbackRedirectError.notStarted) {
      _ = try await unstarted.waitForCallback()
    }
    await #expect(throws: LoopbackRedirectError.self) {
      _ = try await unstarted.start(path: "/", host: "example.com")
    }

    let listener = LoopbackRedirectListener()
    let redirect = try await listener.start(path: "/cb")
    await #expect(throws: LoopbackRedirectError.alreadyStarted) {
      _ = try await listener.start(path: "/other")
    }
    let waiter = Task { try await listener.waitForCallback() }
    waiter.cancel()
    await #expect(throws: LoopbackRedirectError.cancelled) {
      _ = try await waiter.value
    }
    let port = try #require(redirect.port)
    await #expect(throws: (any Error).self) {
      _ = try await get(url("http://127.0.0.1:\(port)/cb?code=after"))
    }
  }

  @Test func portInUseFailsStartAndWait() async throws {
    let holder = LoopbackRedirectListener()
    defer { holder.cancel() }
    let heldPort = try #require((try await holder.start(path: "/cb")).port)
    let port = try #require(NWEndpoint.Port(rawValue: UInt16(heldPort)))
    let listener = LoopbackRedirectListener(makeListener: { try NWListener(using: $0, on: port) })
    await #expect(throws: LoopbackRedirectError.self) {
      _ = try await listener.start(path: "/cb")
    }
    await #expect(throws: LoopbackRedirectError.self) {
      _ = try await listener.waitForCallback()
    }
  }

  @Test func parsesRequestLinesAndDecidesStatusCodes() throws {
    typealias Line = LoopbackRedirectListener.RequestLine
    #expect(LoopbackRedirectListener.requestLine(in: Data("GET /cb HTTP/1.1\r\n".utf8)) == nil)
    #expect(
      LoopbackRedirectListener.requestLine(in: Data("GET /cb?x=1 HTTP/1.1\r\nHost: a\r\n\r\n".utf8))
        == Line(method: "GET", target: "/cb?x=1"))
    #expect(
      LoopbackRedirectListener.requestLine(in: Data("nonsense\r\n\r\n".utf8))
        == Line(method: "", target: ""))

    func decide(_ line: Line, port: UInt16? = 8_080) -> LoopbackRedirectListener.RequestDecision {
      LoopbackRedirectListener.decision(
        for: line, expectedPath: "/cb", port: port, host: "localhost")
    }
    #expect(
      decide(Line(method: "POST", target: "/cb"))
        == .refuse(status: 405, reason: "Method Not Allowed", body: "Method not allowed."))
    #expect(
      decide(Line(method: "GET", target: "/cb/more?code=1"))
        == .refuse(status: 404, reason: "Not Found", body: "Not found."))
    #expect(
      decide(Line(method: "GET", target: "/cb?code=1"), port: nil)
        == .refuse(status: 400, reason: "Bad Request", body: "Malformed request."))
    #expect(
      decide(Line(method: "GET", target: "/cb?code=1"))
        == .complete(try url("http://localhost:8080/cb?code=1")))
  }
}

extension CheckedContinuation where T == Void, E == any Error {
  func resumeOnSend(_ error: NWError?) {
    if let error { resume(throwing: error) } else { resume() }
  }
}
