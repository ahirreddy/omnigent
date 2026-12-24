import Darwin
import Foundation
import Synchronization
import Testing

@testable import OmnigentWebLayer

private final class RawSocket {
  private let desc: Int32
  private let port: Int
  init(port: Int) throws {
    self.port = port
    desc = socket(AF_INET, SOCK_STREAM, 0)
    guard desc >= 0 else { throw POSIXError(.EMFILE) }
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    let tLen = socklen_t(MemoryLayout<timeval>.size)
    _ = unsafe setsockopt(desc, SOL_SOCKET, SO_RCVTIMEO, &timeout, tLen)
    let len = socklen_t(MemoryLayout<sockaddr_in>.size)
    var addr = sockaddr_in(
      sin_len: UInt8(len), sin_family: sa_family_t(AF_INET),
      sin_port: in_port_t(UInt16(port).bigEndian),
      sin_addr: in_addr(s_addr: INADDR_LOOPBACK.bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    let ok = withUnsafePointer(to: &addr) { ptr in
      unsafe ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { unsafe connect(desc, $0, len) }
    }
    guard ok == 0 else {
      close(desc)
      throw POSIXError(.ECONNREFUSED)
    }
  }
  deinit { close(desc) }
  func upgrade(_ path: String, host: String = "127.0.0.1", extra: String = "") throws -> String {
    let req =
      "GET \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nUpgrade: websocket\r\n"
      + "Connection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
      + "Sec-WebSocket-Version: 13\r\n\(extra)\r\n"
    try write(Data(req.utf8))
    var head: [UInt8] = []
    while !head.suffix(4).elementsEqual([13, 10, 13, 10]) { head += try read(1) }
    return (String(bytes: head, encoding: .utf8) ?? "").components(separatedBy: "\r\n")[0]
  }
  func sendText(_ text: String) throws {
    let body = [UInt8](text.utf8)
    let mask: [UInt8] = [0x12, 0x34, 0x56, 0x78]
    let masked = body.enumerated().map { $0.element ^ mask[$0.offset % 4] }
    try write(Data([0x81, 0x80 | UInt8(body.count)] + mask + masked))
  }
  func readText() throws -> String {
    String(bytes: try read(Int((try read(2))[1] & 0x7F)), encoding: .utf8) ?? ""
  }
  private func write(_ data: Data) throws {
    let sent = unsafe data.withUnsafeBytes { unsafe Darwin.write(desc, $0.baseAddress, $0.count) }
    guard sent == data.count else { throw POSIXError(.EPIPE) }
  }
  private func read(_ count: Int) throws -> [UInt8] {
    var out = [UInt8](repeating: 0, count: count)
    var done = 0
    while done < count {
      let got = out.withUnsafeMutableBytes { raw in
        unsafe Darwin.read(desc, raw.baseAddress?.advanced(by: done), count - done)
      }
      guard got > 0 else { throw POSIXError(.ETIMEDOUT) }
      done += got
    }
    return out
  }
}

private nonisolated final class LockedBox<Value: Sendable>: Sendable {
  private let mutex: Mutex<Value>
  init(_ value: Value) { mutex = Mutex(value) }
  func withLock<R>(_ body: (inout sending Value) throws -> sending R) rethrows -> sending R {
    try mutex.withLock(body)
  }
}

private nonisolated final class MuxFixture: Sendable {
  let upstream: LockedBox<[Data]>
  let received = Mutex<[UInt64: [Data]]>([:])
  let closed = Mutex<Set<String>>([])
  let mux: DevToolsMultiplexer
  init() {
    let upList = LockedBox<[Data]>([])
    upstream = upList
    mux = DevToolsMultiplexer { data in upList.withLock { $0.append(data) } }
  }
  var lastUp: [String: Any] { DevToolsMultiplexer.object(upstream.withLock { $0.last ?? Data() }) }
  var lastID: Int { lastUp["id"] as? Int ?? 0 }
  func msgs(_ cli: UInt64) -> [[String: Any]] {
    received.withLock { $0[cli] ?? [] }.map(DevToolsMultiplexer.object)
  }
  func reply(_ cli: UInt64) -> [String: Any] { msgs(cli).last { $0["id"] != nil } ?? [:] }
  func sendUp(_ raw: String) { mux.upstreamMessage(Data(raw.utf8)) }
  func req(_ cli: UInt64, _ id: Int, _ method: String, _ extra: String = "") {
    mux.clientMessage(cli, Data(#"{"id":\#(id),"method":"\#(method)"\#(extra)}"#.utf8))
  }
  func add(_ scope: String) -> UInt64 {
    let box = Mutex<UInt64>(0)
    let id = mux.addClient(
      scope: scope,
      send: { data in self.received.withLock { $0[box.withLock { $0 }, default: []].append(data) }
      },
      close: { self.closed.withLock { _ = $0.insert(scope) } })
    box.withLock { $0 = id }
    return id
  }
  func target(_ id: String, opener: String? = nil) {
    let ext = opener.map { #","openerId":"\#($0)""# } ?? ""
    let info = #"{"targetId":"\#(id)","type":"page","url":"https://example.com/"\#(ext)}"#
    sendUp(#"{"method":"Target.targetCreated","params":{"targetInfo":\#(info)}}"#)
  }
  func attach(
    _ tid: String, sid: String = "S1", outer: String = "", url: String = "", kind: String = "page"
  ) {
    let urlBit = url.isEmpty ? "" : #","url":"\#(url)""#
    let info = #"{"targetId":"\#(tid)","type":"\#(kind)"\#(urlBit)}"#
    let waitBit = outer.isEmpty ? "" : #","waitingForDebugger":true"#
    let sessBit = outer.isEmpty ? "" : #","sessionId":"\#(outer)""#
    let par = #"{"sessionId":"\#(sid)"\#(waitBit),"targetInfo":\#(info)}"#
    sendUp(#"{"method":"Target.attachedToTarget"\#(sessBit),"params":\#(par)}"#)
  }
  static func attached(allowing: Bool = false) -> (MuxFixture, UInt64) {
    let fix = MuxFixture()
    fix.mux.setAllowsExtensions(allowing)
    let agent = fix.add("conv")
    fix.target("T1")
    fix.mux.setScope("conv", targets: ["T1"])
    fix.req(agent, 1, "Target.attachToTarget", #","params":{"targetId":"T1","flatten":true}"#)
    fix.attach("T1")
    fix.sendUp(#"{"id":\#(fix.lastID),"result":{"sessionId":"S1"}}"#)
    return (fix, agent)
  }
}

@Suite("Agent DevTools gate, multiplexer, and pipe")
struct DevToolsTests {
  @Test func gateLifecycleRefusalsAndMultiplexing() async throws {
    let fix = MuxFixture()
    let gate = DevToolsGate(multiplexer: fix.mux, idleTimeout: .seconds(60))
    defer { gate.close() }
    #expect(!gate.isListening)
    let first = try await gate.endpoint(scope: "conv_a")
    let other = try await gate.endpoint(scope: "conv_b")
    let secret = String(first.path.dropFirst(DevToolsGate.pathPrefix.count))
    #expect(
      gate.isListening && first.path != other.path && secret.count == 64
        && !"\(first)".contains(secret))
    let wrong = DevToolsGate.pathPrefix + String(repeating: "0", count: 64)
    for (path, host, extra) in [
      (wrong, "127.0.0.1", ""), ("/json/version", "127.0.0.1", ""),
      (first.path, "127.0.0.1", "Origin: https://example.com\r\n"),
      (first.path, "evil.example", ""),
    ] {
      let status = try RawSocket(port: first.port).upgrade(path, host: host, extra: extra)
      #expect(status.hasPrefix("HTTP/1.1 403"))
    }
    let sock = try RawSocket(port: first.port)
    let upg = try sock.upgrade(first.path)
    #expect(upg.hasPrefix("HTTP/1.1 101"))
    try sock.sendText(#"{"id":7,"method":"Browser.getVersion"}"#)
    #expect(await wait(step: .milliseconds(10)) { fix.upstream.withLock { $0.count } == 1 })
    fix.sendUp(#"{"id":\#(fix.lastID),"result":{"product":"Chrome"}}"#)
    let raw = try JSONSerialization.jsonObject(with: Data(try sock.readText().utf8))
    #expect((raw as? [String: Any])?["id"] as? Int == 7 && gate.connectionCount == 1)
    gate.close()
    let rotated = try await gate.endpoint(scope: "conv_a")
    #expect(gate.scope(forPath: first.path) == nil && rotated.path != first.path)
    let short = DevToolsGate(multiplexer: MuxFixture().mux, idleTimeout: .milliseconds(200))
    _ = try await short.endpoint(scope: "conv_a")
    #expect(await wait(step: .milliseconds(10)) { !short.isListening })
  }

  @Test func multiplexerScopingShieldAndAppRequests() async throws {
    let fix = MuxFixture()
    fix.mux.start()
    let owner = fix.add("conv_a")
    let stranger = fix.add("conv_b")
    fix.req(owner, 1, "Browser.getVersion")
    let idA = fix.lastID
    fix.req(stranger, 1, "Browser.getVersion")
    fix.sendUp(#"{"id":\#(fix.lastID),"result":{"num":2}}"#)
    fix.sendUp(#"{"id":\#(idA),"result":{"num":1}}"#)
    #expect((fix.reply(owner)["result"] as? [String: Any])?["num"] as? Int == 1)
    #expect((fix.reply(stranger)["result"] as? [String: Any])?["num"] as? Int == 2)
    for method in ["Browser.close", "Storage.getCookies", "Target.createTarget"] {
      fix.req(owner, 2, method)
      #expect(fix.reply(owner)["error"] != nil)
    }
    fix.target("T1")
    fix.target("OTHER")
    fix.mux.setScope("conv_a", targets: ["T1"])
    fix.req(owner, 3, "Target.setDiscoverTargets", #","params":{"discover":true}"#)
    fix.target("POPUP", opener: "T1")
    fix.req(owner, 4, "Target.getTargets")
    let infos = (fix.reply(owner)["result"] as? [String: Any])?["targetInfos"] as? [Any]
    #expect(infos?.count == 2)
    let att = #","params":{"targetId":"T1","flatten":true}"#
    fix.req(stranger, 5, "Target.attachToTarget", att)
    #expect(fix.reply(stranger)["error"] != nil)
    fix.req(owner, 5, "Target.attachToTarget", att)
    fix.attach("T1")
    fix.req(stranger, 7, "Runtime.evaluate", #","sessionId":"S1""#)
    #expect(fix.reply(stranger)["error"] != nil)
    fix.mux.removeClient(owner)
    #expect(fix.lastUp["method"] as? String == "Target.detachFromTarget")
    fix.mux.upstreamClosed()
    #expect(fix.closed.withLock { $0 } == ["conv_b"] && fix.mux.clientCount == 0)
    let (shield, agent) = MuxFixture.attached()
    func ctx(_ id: Int, _ orig: String, _ uid: String) -> String {
      let body = #"{"id":\#(id),"origin":"\#(orig)","uniqueId":"\#(uid)"}"#
      return
        #"{"method":"Runtime.executionContextCreated","sessionId":"S1","params":{"context":\#(body)}}"#
    }
    let extCtx = ctx(7, "chrome-extension://abc", "ext")
    shield.sendUp(ctx(1, "https://example.com", "p"))
    shield.sendUp(extCtx)
    #expect(
      shield.msgs(agent).count { $0["method"] as? String == "Runtime.executionContextCreated" } == 1
    )
    let evalExt = #","sessionId":"S1","params":{"expression":"1","contextId":7}"#
    for (method, extra) in [
      ("Runtime.evaluate", evalExt),
      ("Page.navigate", #","sessionId":"S1","params":{"url":"chrome-extension://abc/o.html"}"#),
    ] {
      shield.req(agent, 2, method, extra)
      #expect(shield.reply(agent)["error"] != nil)
    }
    shield.req(agent, 3, "Page.createIsolatedWorld", #","sessionId":"S1","params":{"frameId":"F"}"#)
    shield.sendUp(#"{"id":\#(shield.lastID),"result":{"executionContextId":42}}"#)
    let evalIso = #","sessionId":"S1","params":{"expression":"1","contextId":42}"#
    shield.req(agent, 4, "Runtime.evaluate", evalIso)
    #expect((shield.lastUp["params"] as? [String: Any])?["contextId"] as? Int == 42)
    shield.attach(
      "F1", sid: "C1", outer: "S1", url: "chrome-extension://abc/f.html", kind: "iframe")
    #expect(shield.lastUp["method"] as? String == "Target.detachFromTarget")
    let (allowed, allowedAgent) = MuxFixture.attached(allowing: true)
    allowed.sendUp(extCtx)
    allowed.req(allowedAgent, 2, "Runtime.evaluate", evalExt)
    #expect((allowed.lastUp["params"] as? [String: Any])?["contextId"] as? Int == 7)
    let app = MuxFixture()
    let reply = Task {
      let res = try await app.mux.appRequest(
        "Target.attachToTarget", ["targetId": "W1", "flatten": true])
      return (res["result"] as? [String: Any])?["sessionId"] as? String
    }
    while app.upstream.withLock({ $0.isEmpty }) { await Task.yield() }
    app.sendUp(#"{"id":\#(app.lastID),"result":{"sessionId":"A1"}}"#)
    let sid = try await reply.value
    #expect(sid == "A1")
    await #expect(throws: AppRequestError.timedOut) {
      _ = try await app.mux.appRequest("Target.getTargets", timeout: .milliseconds(50))
    }
    let gone = Task { _ = try await app.mux.appRequest("Target.getTargets") }
    while app.upstream.withLock({ $0.count }) < 3 { await Task.yield() }
    app.mux.upstreamClosed()
    await #expect(throws: AppRequestError.browserGone) { try await gone.value }
  }

  @Test func pipeRoundTripFdIsolationAndSessionLaunch() async throws {
    var spare: [Int32] = [-1, -1]
    let pipeOK = unsafe Darwin.pipe(&spare) == 0
    #expect(pipeOK)
    defer {
      close(spare[0])
      close(spare[1])
    }
    let pipe = try DevToolsPipe()
    let script =
      "[ -e /dev/fd/\(spare[1]) ] && exit 3; "
      + #"while IFS= read -r -d '' m <&3; do printf 'echo:%s\0' "$m" >&4; done"#
    let proc = try HostProcess(
      executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", script],
      descriptors: pipe.childDescriptors)
    defer { proc.kill() }
    pipe.closeChildEnds()
    let recv = Mutex<[String]>([])
    let closed = Mutex(false)
    pipe.start(
      onMessage: { data in recv.withLock { $0.append(String(bytes: data, encoding: .utf8) ?? "") }
      },
      onClose: { closed.withLock { $0 = true } })
    pipe.send(Data(#"{"id":1}"#.utf8))
    let gotOne = await wait(step: .milliseconds(10)) { recv.withLock { $0.count } == 1 }
    #expect(gotOne && recv.withLock { $0 } == [#"echo:{"id":1}"#])
    proc.kill()
    #expect(await wait(step: .milliseconds(10)) { closed.withLock { $0 } })
    let report =
      #"d=$(dirname "$0"); [ -e /dev/fd/3 ] && [ -e /dev/fd/4 ] && touch "$d/pipes"; "#
      + #"echo "$*" > "$d/args.part" && mv "$d/args.part" "$d/args"; exec /bin/sleep 20"#
    try await withHost(report, devTools: true) { host in
      host.session.start()
      let dir = host.root.appending(path: "\(SessionConfiguration.hostAppName).app/Contents/MacOS")
      let args = dir.appending(path: "args")
      #expect(await wait(tries: 1000) { FileManager.default.fileExists(atPath: args.path) })
      let argsText = try String(contentsOf: args, encoding: .utf8)
      let hasPipes = FileManager.default.fileExists(atPath: dir.appending(path: "pipes").path)
      #expect(
        argsText.contains("--owl-devtools-pipe") && hasPipes
          && !host.session.isAgentDevToolsListening)
      await #expect(throws: WebLayerError.notReady) {
        try await host.session.agentDevToolsEndpoint(scope: "conv_a")
      }
    }
  }
}
