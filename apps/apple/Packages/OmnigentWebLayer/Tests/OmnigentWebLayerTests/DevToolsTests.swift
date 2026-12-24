import Darwin
import Foundation
import Synchronization
import Testing

@testable import OmnigentWebLayer

@Suite("Agent DevTools gate")
struct AgentDevToolsGateTests {
  nonisolated final class Upstream: Sendable {
    let sent = Mutex<[[String: String]]>([])

    func record(_ data: Data) {
      guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        Issue.record("The multiplexer wrote a message that is not a JSON object.")
        return
      }
      sent.withLock { $0.append(object.mapValues { String(describing: $0) }) }
    }
  }

  private func fixture(idle: Duration = .seconds(60))
    -> (gate: DevToolsGate, multiplexer: DevToolsMultiplexer, upstream: Upstream)
  {
    let upstream = Upstream()
    let multiplexer = DevToolsMultiplexer { upstream.record($0) }
    return (DevToolsGate(multiplexer: multiplexer, idleTimeout: idle), multiplexer, upstream)
  }

  @Test("Listener starts lazily, scopes secrets without leaking them, and closes on idle")
  func listenerSecretsAndIdleClose() async throws {
    let gate = fixture().gate
    defer { gate.close() }
    #expect(!gate.isListening)
    let first = try await gate.endpoint(scope: "conv_a")
    let other = try await gate.endpoint(scope: "conv_b")
    #expect(gate.isListening && first.port > 0 && first.path != other.path)
    #expect(try await gate.endpoint(scope: "conv_a") == first)
    let secret = String(first.path.dropFirst(DevToolsGate.pathPrefix.count))
    #expect(secret.count == 64 && !"\(first)".contains(secret))

    gate.close()
    #expect(!gate.isListening && gate.scope(forPath: first.path) == nil)
    #expect(try await gate.endpoint(scope: "conv_a").path != first.path)

    let short = fixture(idle: .milliseconds(200)).gate
    _ = try await short.endpoint(scope: "conv_a")
    #expect(await eventually { !short.isListening })
  }

  @Test("Unauthorized requests are refused; valid connections multiplex through the pipe")
  func refusalsAndMultiplexing() async throws {
    let parts = fixture()
    defer { parts.gate.close() }
    let endpoint = try await parts.gate.endpoint(scope: "conv_a")
    let port = endpoint.port
    let wrongSecret = DevToolsGate.pathPrefix + String(repeating: "0", count: 64)
    for (path, host, headers) in [
      (wrongSecret, "127.0.0.1", [String]()),
      ("/json/version", "127.0.0.1", []),
      (endpoint.path, "127.0.0.1", ["Origin: https://example.com"]),
      (endpoint.path, "evil.example", []),
    ] {
      let socket = try RawSocket(port: port)
      let status = try socket.upgrade(path: path, port: port, host: host, extraHeaders: headers)
      #expect(status.hasPrefix("HTTP/1.1 403"), "\(path) \(host)")
    }
    #expect(parts.upstream.sent.withLock { $0.isEmpty })

    let socket = try RawSocket(port: port)
    #expect(try socket.upgrade(path: endpoint.path, port: port).hasPrefix("HTTP/1.1 101"))
    try socket.sendText(#"{"id":7,"method":"Browser.getVersion"}"#)
    #expect(await eventually { parts.upstream.sent.withLock { $0.count } == 1 })
    let forwarded = parts.upstream.sent.withLock { $0[0] }
    let upstreamID = try #require(forwarded["id"].flatMap(Int.init))
    parts.multiplexer.upstreamMessage(
      Data(#"{"id":\#(upstreamID),"result":{"product":"Chrome"}}"#.utf8))
    let reply = try socket.readText()
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    #expect(object["id"] as? Int == 7 && parts.gate.connectionCount == 1)
  }

  private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<400 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }
}

/// Blocking loopback TCP client speaking minimal WebSocket for gate tests.
final class RawSocket {
  private let descriptor: Int32

  init(port: Int) throws {
    descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw POSIXError(.EMFILE) }
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    _ = unsafe setsockopt(
      descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(UInt16(port).bigEndian)
    address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
    let connected = withUnsafePointer(to: &address) { pointer in
      unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
        unsafe connect(descriptor, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard connected == 0 else {
      close(descriptor)
      throw POSIXError(.ECONNREFUSED)
    }
  }

  deinit { close(descriptor) }

  func upgrade(
    path: String, port: Int, host: String = "127.0.0.1", extraHeaders: [String] = []
  ) throws -> String {
    let lines =
      [
        "GET \(path) HTTP/1.1", "Host: \(host):\(port)", "Upgrade: websocket",
        "Connection: Upgrade", "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==",
        "Sec-WebSocket-Version: 13",
      ] + extraHeaders
    try write(Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8))
    var head: [UInt8] = []
    while !head.suffix(4).elementsEqual([13, 10, 13, 10]) { head += try read(1) }
    return (String(bytes: head, encoding: .utf8) ?? "").components(separatedBy: "\r\n")[0]
  }

  func sendText(_ text: String) throws {
    let payload = [UInt8](text.utf8)
    let mask: [UInt8] = [0x12, 0x34, 0x56, 0x78]
    var frame: [UInt8] = [0x81]
    if payload.count < 126 {
      frame.append(0x80 | UInt8(payload.count))
    } else {
      frame += [0x80 | 126, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)]
    }
    frame += mask
    frame += payload.enumerated().map { $0.element ^ mask[$0.offset % 4] }
    try write(Data(frame))
  }

  func readText() throws -> String {
    let header = try read(2)
    var length = Int(header[1] & 0x7F)
    if length == 126 {
      let ext = try read(2)
      length = Int(ext[0]) << 8 | Int(ext[1])
    } else if length == 127 {
      length = try read(8).reduce(0) { $0 << 8 | Int($1) }
    }
    return String(bytes: try read(length), encoding: .utf8) ?? ""
  }

  private func write(_ data: Data) throws {
    let written = unsafe data.withUnsafeBytes { unsafe Darwin.write(descriptor, $0.baseAddress, $0.count) }
    guard written == data.count else { throw POSIXError(.EPIPE) }
  }

  private func read(_ count: Int) throws -> [UInt8] {
    var bytes: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: max(count, 1))
    while bytes.count < count {
      let got = buffer.withUnsafeMutableBytes { unsafe Darwin.read(descriptor, $0.baseAddress, count - bytes.count) }
      guard got > 0 else { throw POSIXError(.ETIMEDOUT) }
      bytes += buffer[0..<got]
    }
    return bytes
  }
}

@Suite("DevTools multiplexer and extension shield")
struct DevToolsMultiplexerAndShieldTests {
  nonisolated final class Wire: Sendable {
    let upstream = Mutex<[Data]>([])
    let received = Mutex<[UInt64: [Data]]>([:])
    let closed = Mutex<Set<String>>([])

    var upstreamIsEmpty: Bool { upstream.withLock { $0.isEmpty } }
    func lastUpstream() -> [String: Any] {
      DevToolsMultiplexer.object(upstream.withLock { $0.last ?? Data() })
    }
    func messages(_ client: UInt64) -> [[String: Any]] {
      received.withLock { $0[client] ?? [] }.map(DevToolsMultiplexer.object)
    }
    func lastReply(_ client: UInt64) -> [String: Any] {
      messages(client).last { $0["id"] != nil } ?? [:]
    }
  }

  private func json(_ object: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
  }

  private func client(_ mux: DevToolsMultiplexer, _ wire: Wire, scope: String) -> UInt64 {
    let box = Mutex<UInt64>(0)
    let id = mux.addClient(
      scope: scope,
      send: { data in
        let client = box.withLock { $0 }
        wire.received.withLock { $0[client, default: []].append(data) }
      },
      close: { wire.closed.withLock { _ = $0.insert(scope) } })
    box.withLock { $0 = id }
    return id
  }

  private func target(_ id: String, url: String = "https://example.com/", opener: String? = nil)
    -> [String: Any]
  {
    var info: [String: Any] = ["targetId": id, "type": "page", "url": url]
    if let opener { info["openerId"] = opener }
    return ["method": "Target.targetCreated", "params": ["targetInfo": info]]
  }

  private func attached(allowing: Bool = false) -> (DevToolsMultiplexer, Wire, UInt64) {
    let wire = Wire()
    let mux = DevToolsMultiplexer { data in wire.upstream.withLock { $0.append(data) } }
    mux.setAllowsExtensions(allowing)
    let agent = client(mux, wire, scope: "conv")
    mux.upstreamMessage(json(target("T1")))
    mux.setScope("conv", targets: ["T1"])
    mux.clientMessage(
      agent,
      json(["id": 1, "method": "Target.attachToTarget", "params": ["targetId": "T1", "flatten": true]]))
    let attachID = wire.lastUpstream()["id"] as? Int ?? 0
    mux.upstreamMessage(
      json([
        "method": "Target.attachedToTarget",
        "params": ["sessionId": "S1", "targetInfo": ["targetId": "T1", "type": "page"]],
      ]))
    mux.upstreamMessage(json(["id": attachID, "result": ["sessionId": "S1"]]))
    return (mux, wire, agent)
  }

  @Test("IDs renumber per client, targets/sessions stay scoped, and refused methods block")
  func scopingIdsDiscoveryAndCleanup() {
    let wire = Wire()
    let mux = DevToolsMultiplexer { data in wire.upstream.withLock { $0.append(data) } }
    mux.start()
    let owner = client(mux, wire, scope: "conv_a")
    let stranger = client(mux, wire, scope: "conv_b")

    mux.clientMessage(owner, json(["id": 1, "method": "Browser.getVersion"]))
    let idA = wire.lastUpstream()["id"] as? Int
    mux.clientMessage(stranger, json(["id": 1, "method": "Browser.getVersion"]))
    let idB = wire.lastUpstream()["id"] as? Int
    #expect(idA != idB)
    mux.upstreamMessage(json(["id": idB ?? 0, "result": ["n": 2]]))
    mux.upstreamMessage(json(["id": idA ?? 0, "result": ["n": 1]]))
    #expect((wire.lastReply(owner)["result"] as? [String: Any])?["n"] as? Int == 1)
    #expect((wire.lastReply(stranger)["result"] as? [String: Any])?["n"] as? Int == 2)

    for method in ["Browser.close", "Storage.getCookies", "Target.createTarget"] {
      mux.clientMessage(owner, json(["id": 2, "method": method]))
      #expect(wire.lastReply(owner)["error"] != nil)
    }

    mux.upstreamMessage(json(target("T1")))
    mux.upstreamMessage(json(target("OTHER")))
    mux.setScope("conv_a", targets: ["T1"])
    mux.clientMessage(
      owner, json(["id": 3, "method": "Target.setDiscoverTargets", "params": ["discover": true]]))
    mux.upstreamMessage(json(target("POPUP", opener: "T1")))
    mux.clientMessage(owner, json(["id": 4, "method": "Target.getTargets"]))
    let infos = (wire.lastReply(owner)["result"] as? [String: Any])?["targetInfos"] as? [Any]
    #expect(infos?.count == 2)

    let attachT1 = json([
      "id": 5, "method": "Target.attachToTarget", "params": ["targetId": "T1", "flatten": true],
    ])
    mux.clientMessage(stranger, attachT1)
    #expect(wire.lastReply(stranger)["error"] != nil)
    mux.clientMessage(owner, attachT1)
    mux.upstreamMessage(
      json([
        "method": "Target.attachedToTarget",
        "params": ["sessionId": "S1", "targetInfo": ["targetId": "T1", "type": "page"]],
      ]))
    mux.clientMessage(stranger, json(["id": 7, "method": "Runtime.evaluate", "sessionId": "S1"]))
    #expect(wire.lastReply(stranger)["error"] != nil)

    mux.removeClient(owner)
    #expect(wire.lastUpstream()["method"] as? String == "Target.detachFromTarget")
    mux.upstreamClosed()
    #expect(wire.closed.withLock { $0 } == ["conv_b"] && mux.clientCount == 0)
  }

  @Test("Extension shield hides content-script worlds, blocks extension pages, and detaches iframes")
  func extensionShield() {
    let (mux, wire, agent) = attached()
    let extContext: [String: Any] = [
      "method": "Runtime.executionContextCreated", "sessionId": "S1",
      "params": ["context": ["id": 7, "origin": "chrome-extension://abc", "uniqueId": "ext"]],
    ]
    mux.upstreamMessage(
      json([
        "method": "Runtime.executionContextCreated", "sessionId": "S1",
        "params": ["context": ["id": 1, "origin": "https://example.com", "uniqueId": "page"]],
      ]))
    mux.upstreamMessage(json(extContext))
    let shown = wire.messages(agent).filter {
      $0["method"] as? String == "Runtime.executionContextCreated"
    }
    #expect(shown.count == 1)

    let evalExt = json([
      "id": 2, "method": "Runtime.evaluate", "sessionId": "S1",
      "params": ["expression": "1", "contextId": 7],
    ])
    mux.clientMessage(agent, evalExt)
    #expect(wire.lastReply(agent)["error"] != nil)

    mux.clientMessage(
      agent,
      json([
        "id": 3, "method": "Page.createIsolatedWorld", "sessionId": "S1",
        "params": ["frameId": "F"],
      ]))
    mux.upstreamMessage(
      json(["id": wire.lastUpstream()["id"] as? Int ?? 0, "result": ["executionContextId": 42]]))
    mux.clientMessage(
      agent,
      json([
        "id": 4, "method": "Runtime.evaluate", "sessionId": "S1",
        "params": ["expression": "1", "contextId": 42],
      ]))
    #expect((wire.lastUpstream()["params"] as? [String: Any])?["contextId"] as? Int == 42)

    mux.clientMessage(
      agent,
      json([
        "id": 5, "method": "Page.navigate", "sessionId": "S1",
        "params": ["url": "chrome-extension://abc/options.html"],
      ]))
    #expect(wire.lastReply(agent)["error"] != nil)

    mux.upstreamMessage(
      json([
        "method": "Target.attachedToTarget", "sessionId": "S1",
        "params": [
          "sessionId": "C1", "waitingForDebugger": true,
          "targetInfo": [
            "targetId": "F1", "type": "iframe", "url": "chrome-extension://abc/frame.html",
          ],
        ],
      ]))
    #expect(wire.lastUpstream()["method"] as? String == "Target.detachFromTarget")

    let (allowedMux, allowedWire, allowedAgent) = attached(allowing: true)
    allowedMux.upstreamMessage(json(extContext))
    allowedMux.clientMessage(allowedAgent, evalExt)
    #expect((allowedWire.lastUpstream()["params"] as? [String: Any])?["contextId"] as? Int == 7)
  }

  @Test("App requests share the pipe, time out, and fail if the browser exits")
  func appRequestsShareThePipe() async throws {
    let wire = Wire()
    let mux = DevToolsMultiplexer { data in wire.upstream.withLock { $0.append(data) } }
    let reply = Task {
      let result = try await mux.appRequest(
        "Target.attachToTarget", ["targetId": "W1", "flatten": true])
      return (result["result"] as? [String: Any])?["sessionId"] as? String
    }
    while wire.upstream.withLock({ $0.isEmpty }) { await Task.yield() }
    let reqID = wire.lastUpstream()["id"] as? Int ?? 0
    mux.upstreamMessage(json(["id": reqID, "result": ["sessionId": "A1"]]))
    #expect(try await reply.value == "A1")

    await #expect(throws: AppRequestError.timedOut) {
      _ = try await mux.appRequest("Target.getTargets", timeout: .milliseconds(50))
    }
    let gone = Task { _ = try await mux.appRequest("Target.getTargets") }
    while wire.upstream.withLock({ $0.count }) < 3 { await Task.yield() }
    mux.upstreamClosed()
    await #expect(throws: AppRequestError.browserGone) { try await gone.value }
  }
}

@Suite("DevTools pipe")
struct DevToolsPipeTests {
  @Test("Child reads fd 3 and answers on fd 4; unnamed fds stay closed")
  func pipeRoundTripAndFdIsolation() async throws {
    let pipe = try DevToolsPipe()
    let echo = #"while IFS= read -r -d '' message <&3; do printf 'echo:%s\0' "$message" >&4; done"#
    let process = try HostProcess(
      executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", echo],
      descriptors: pipe.childDescriptors)
    defer { process.kill() }
    pipe.closeChildEnds()
    let received = Mutex<[String]>([])
    let closed = Mutex(false)
    pipe.start(
      onMessage: { data in
        received.withLock { $0.append(String(bytes: data, encoding: .utf8) ?? "") }
      },
      onClose: { closed.withLock { $0 = true } })
    pipe.send(Data(#"{"id":1}"#.utf8))
    pipe.send(Data(#"{"id":2}"#.utf8))
    #expect(await eventually { received.withLock { $0.count } == 2 })
    #expect(received.withLock { $0 } == [#"echo:{"id":1}"#, #"echo:{"id":2}"#])
    process.kill()
    #expect(await eventually { closed.withLock { $0 } })

    var spare: [Int32] = [-1, -1]
    #expect(unsafe Darwin.pipe(&spare) == 0)
    defer {
      close(spare[0])
      close(spare[1])
    }
    let checker = try HostProcess(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "[ -e /dev/fd/\(spare[1]) ] && exit 3; exit 0"])
    let status = Mutex<Int32?>(nil)
    checker.onExit = { code, _ in status.withLock { $0 = code } }
    #expect(await eventually { status.withLock { $0 } != nil })
    #expect(status.withLock { $0 } == 0)
  }

  @Test("Session with agentDevTools passes the pipe flag and fds without opening a listener")
  func sessionLaunchesWithThePipe() async throws {
    let report =
      #"d=$(dirname "$0"); [ -e /dev/fd/3 ] && [ -e /dev/fd/4 ] && touch "$d/pipes"; "#
      + #"echo "$*" > "$d/args.part" && mv "$d/args.part" "$d/args"; exec /bin/sleep 20"#
    let host = try FakeHost(script: report) { $0.agentDevTools = true }
    defer { host.cleanUp() }
    host.session.start()
    let macOS = "\(SessionConfiguration.hostAppName).app/Contents/MacOS"
    let hostArgs = host.root.appending(path: "\(macOS)/args")
    #expect(await host.eventually { FileManager.default.fileExists(atPath: hostArgs.path) })
    #expect(try String(contentsOf: hostArgs, encoding: .utf8).contains("--owl-devtools-pipe"))
    #expect(FileManager.default.fileExists(atPath: host.root.appending(path: "\(macOS)/pipes").path))
    #expect(host.session.devTools != nil && !host.session.isAgentDevToolsListening)
    await #expect(throws: WebLayerError.notReady) {
      try await host.session.agentDevToolsEndpoint(scope: "conv_a")
    }
  }

  private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<500 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }
}
