import Darwin
import Foundation
import Synchronization
import Testing

@testable import OmnigentWebLayer

private final class RawSocket {
  private let desc: Int32
  private let port: Int
  init(port: Int) throws {
    (self.port, desc) = (port, socket(AF_INET, SOCK_STREAM, 0))
    guard desc >= 0 else { throw POSIXError(.EMFILE) }
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    let tLen = socklen_t(MemoryLayout<timeval>.size)
    let len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = unsafe setsockopt(desc, SOL_SOCKET, SO_RCVTIMEO, &timeout, tLen)
    var addr = sockaddr_in(
      sin_len: UInt8(len), sin_family: sa_family_t(AF_INET),
      sin_port: in_port_t(UInt16(port).bigEndian),
      sin_addr: in_addr(s_addr: INADDR_LOOPBACK.bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    let ok = withUnsafePointer(to: &addr) {
      unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { unsafe connect(desc, $0, len) }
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
    let (body, mask): ([UInt8], [UInt8]) = ([UInt8](text.utf8), [0x12, 0x34, 0x56, 0x78])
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
    var (out, done) = ([UInt8](repeating: 0, count: count), 0)
    while done < count {
      let got = out.withUnsafeMutableBytes {
        unsafe Darwin.read(desc, $0.baseAddress?.advanced(by: done), count - done)
      }
      guard got > 0 else { throw POSIXError(.ETIMEDOUT) }
      done += got
    }
    return out
  }
}
private nonisolated final class MuxFixture: Sendable {
  final class Box: Sendable {
    let raw = Mutex<([Data], [UInt64: [Data]], Set<String>)>(([], [:], []))
  }
  let box = Box()
  let mux: DevToolsMultiplexer
  init() {
    let shared = box
    mux = DevToolsMultiplexer { data in shared.raw.withLock { $0.0.append(data) } }
  }
  var upCount: Int { box.raw.withLock { $0.0.count } }
  var lastUp: [String: Any] {
    DevToolsMultiplexer.object(box.raw.withLock { $0.0.last ?? Data() })
  }
  var lastID: Int { lastUp["id"] as? Int ?? 0 }
  func msgs(_ cli: UInt64) -> [[String: Any]] {
    box.raw.withLock { $0.1[cli] ?? [] }.map(DevToolsMultiplexer.object)
  }
  func reply(_ cli: UInt64) -> [String: Any] { msgs(cli).last { $0["id"] != nil } ?? [:] }
  func res(_ cli: UInt64, _ key: String) -> Any? { (reply(cli)["result"] as? [String: Any])?[key] }
  func param(_ key: String) -> Any? { (lastUp["params"] as? [String: Any])?[key] }
  func sendUp(_ raws: String...) { for raw in raws { mux.upstreamMessage(Data(raw.utf8)) } }
  @discardableResult
  func req(_ cli: UInt64, _ id: Int, _ method: String, _ extra: String = "") -> Int {
    mux.clientMessage(cli, Data(#"{"id":\#(id),"method":"\#(method)"\#(extra)}"#.utf8))
    return lastID
  }
  func blocked(_ cli: UInt64, _ method: String, _ extra: String = "") -> Bool {
    req(cli, 2, method, extra)
    return reply(cli)["error"] != nil
  }
  func add(_ scope: String) -> UInt64 {
    let cid = Mutex<UInt64>(0)
    let box = self.box
    let id = mux.addClient(
      scope: scope,
      send: { data in box.raw.withLock { $0.1[cid.withLock { $0 }, default: []].append(data) } },
      close: { box.raw.withLock { _ = $0.2.insert(scope) } })
    cid.withLock { $0 = id }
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
    let uBit = url.isEmpty ? "" : #","url":"\#(url)""#
    let wBit = outer.isEmpty ? "" : #","waitingForDebugger":true"#
    let sBit = outer.isEmpty ? "" : #","sessionId":"\#(outer)""#
    let info = #"{"targetId":"\#(tid)","type":"\#(kind)"\#(uBit)}"#
    let par = #"{"sessionId":"\#(sid)"\#(wBit),"targetInfo":\#(info)}"#
    sendUp(#"{"method":"Target.attachedToTarget"\#(sBit),"params":\#(par)}"#)
  }
  static func attached(allowing: Bool = false) -> (MuxFixture, UInt64) {
    let fix = MuxFixture()
    fix.mux.setAllowsExtensions(allowing)
    let agent = fix.add("conv")
    fix.target("T1")
    fix.mux.setScope("conv", targets: ["T1"])
    let att = #","params":{"targetId":"T1","flatten":true}"#
    let id = fix.req(agent, 1, "Target.attachToTarget", att)
    fix.attach("T1")
    fix.sendUp(#"{"id":\#(id),"result":{"sessionId":"S1"}}"#)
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
    let (first, other) = (
      try await gate.endpoint(scope: "conv_a"), try await gate.endpoint(scope: "conv_b")
    )
    let secret = String(first.path.dropFirst(DevToolsGate.pathPrefix.count))
    #expect(gate.isListening && first.path != other.path && secret.count == 64)
    #expect(!"\(first)".contains(secret))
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
    #expect(try sock.upgrade(first.path).hasPrefix("HTTP/1.1 101"))
    try sock.sendText(#"{"id":7,"method":"Browser.getVersion"}"#)
    #expect(await wait(step: .milliseconds(10)) { fix.upCount == 1 })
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
    let (owner, stranger) = (fix.add("conv_a"), fix.add("conv_b"))
    let (idA, idB) = (
      fix.req(owner, 1, "Browser.getVersion"), fix.req(stranger, 1, "Browser.getVersion")
    )
    fix.sendUp(#"{"id":\#(idB),"result":{"num":2}}"#, #"{"id":\#(idA),"result":{"num":1}}"#)
    #expect(fix.res(owner, "num") as? Int == 1 && fix.res(stranger, "num") as? Int == 2)
    for method in ["Browser.close", "Storage.getCookies", "Target.createTarget"] {
      #expect(fix.blocked(owner, method))
    }
    for tid in ["T1", "OTHER"] { fix.target(tid) }
    fix.mux.setScope("conv_a", targets: ["T1"])
    fix.req(owner, 3, "Target.setDiscoverTargets", #","params":{"discover":true}"#)
    fix.target("POPUP", opener: "T1")
    fix.req(owner, 4, "Target.getTargets")
    #expect((fix.res(owner, "targetInfos") as? [Any])?.count == 2)
    let att = #","params":{"targetId":"T1","flatten":true}"#
    #expect(fix.blocked(stranger, "Target.attachToTarget", att))
    fix.req(owner, 5, "Target.attachToTarget", att)
    fix.attach("T1")
    #expect(fix.blocked(stranger, "Runtime.evaluate", #","sessionId":"S1""#))
    fix.mux.removeClient(owner)
    #expect(fix.lastUp["method"] as? String == "Target.detachFromTarget")
    fix.mux.upstreamClosed()
    #expect(fix.box.raw.withLock { $0.2 } == ["conv_b"] && fix.mux.clientCount == 0)
    let (shield, agent) = MuxFixture.attached()
    func ctx(_ id: Int, _ orig: String, _ uid: String) -> String {
      let body = #"{"id":\#(id),"origin":"\#(orig)","uniqueId":"\#(uid)"}"#
      return
        #"{"method":"Runtime.executionContextCreated","sessionId":"S1","params":{"context":\#(body)}}"#
    }
    let extCtx = ctx(7, "chrome-extension://abc", "ext")
    shield.sendUp(ctx(1, "https://example.com", "p"), extCtx)
    let evts = shield.msgs(agent).count {
      $0["method"] as? String == "Runtime.executionContextCreated"
    }
    let evalExt = #","sessionId":"S1","params":{"expression":"1","contextId":7}"#
    let navExt = #","sessionId":"S1","params":{"url":"chrome-extension://abc/o.html"}"#
    #expect(evts == 1 && shield.blocked(agent, "Runtime.evaluate", evalExt))
    #expect(shield.blocked(agent, "Page.navigate", navExt))
    let isoPar = #","sessionId":"S1","params":{"frameId":"F"}"#
    let isoID = shield.req(agent, 3, "Page.createIsolatedWorld", isoPar)
    shield.sendUp(#"{"id":\#(isoID),"result":{"executionContextId":42}}"#)
    let evalIso = #","sessionId":"S1","params":{"expression":"1","contextId":42}"#
    shield.req(agent, 4, "Runtime.evaluate", evalIso)
    #expect(shield.param("contextId") as? Int == 42)
    shield.attach(
      "F1", sid: "C1", outer: "S1", url: "chrome-extension://abc/f.html", kind: "iframe")
    #expect(shield.lastUp["method"] as? String == "Target.detachFromTarget")
    let (allowed, allowedAgent) = MuxFixture.attached(allowing: true)
    allowed.sendUp(extCtx)
    allowed.req(allowedAgent, 2, "Runtime.evaluate", evalExt)
    #expect(allowed.param("contextId") as? Int == 7)
    let app = MuxFixture()
    let reply = Task {
      let res = try await app.mux.appRequest(
        "Target.attachToTarget", ["targetId": "W1", "flatten": true])
      return (res["result"] as? [String: Any])?["sessionId"] as? String
    }
    while app.upCount == 0 { await Task.yield() }
    app.sendUp(#"{"id":\#(app.lastID),"result":{"sessionId":"A1"}}"#)
    #expect(try await reply.value == "A1")
    await #expect(throws: AppRequestError.timedOut) {
      _ = try await app.mux.appRequest("Target.getTargets", timeout: .milliseconds(50))
    }
    let gone = Task { _ = try await app.mux.appRequest("Target.getTargets") }
    while app.upCount < 3 { await Task.yield() }
    app.mux.upstreamClosed()
    await #expect(throws: AppRequestError.browserGone) { try await gone.value }
  }
  @Test func pipeRoundTripFdIsolationAndSessionLaunch() async throws {
    var spare: [Int32] = [-1, -1]
    #expect(unsafe Darwin.pipe(&spare) == 0)
    defer { for desc in spare { close(desc) } }
    let pipe = try DevToolsPipe()
    let script =
      "[ -e /dev/fd/\(spare[1]) ] && exit 3; "
      + #"while IFS= read -r -d '' m <&3; do printf 'echo:%s\0' "$m" >&4; done"#
    let proc = try HostProcess(
      executable: URL(filePath: "/bin/bash"), arguments: ["-c", script],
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
      #expect(await wait { FileManager.default.fileExists(atPath: args.path) })
      let argsText = try String(contentsOf: args, encoding: .utf8)
      let hasPipes = FileManager.default.fileExists(atPath: dir.appending(path: "pipes").path)
      #expect(argsText.contains("--owl-devtools-pipe") && hasPipes)
      #expect(!host.session.isAgentDevToolsListening)
      await #expect(throws: WebLayerError.notReady) {
        try await host.session.agentDevToolsEndpoint(scope: "conv_a")
      }
    }
  }
}
