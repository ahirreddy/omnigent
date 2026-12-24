import AppKit
import Darwin
import Foundation
import OWLProtocol
import Testing

@testable import OmnigentWebLayer

@MainActor
private final class ListeningChannel {
  let channel: HostChannel
  var events: [HostChannel.Event] = []
  private let service = "ai.omnigent.tests.channel.\(UUID())"
  init() throws {
    channel = try HostChannel.listen(serviceName: service)
    channel.onEvent = { [weak self] evt in self?.events.append(evt) }
    channel.start()
  }
  func send(
    kind: OWLMessageKind, payload: [UInt8] = [], port: mach_port_t = mach_port_t(MACH_PORT_NULL),
    disp: Int32 = MACH_MSG_TYPE_COPY_SEND
  ) throws {
    var raw: OpaquePointer?
    let connOK = unsafe owl_channel_connect(service, &raw) == KERN_SUCCESS
    try #require(connOK)
    let peer = unsafe try #require(raw)
    defer { unsafe owl_channel_destroy(peer) }
    let sent = payload.withUnsafeBytes {
      unsafe owl_channel_send(
        peer, kind.rawValue, 0, 0, $0.baseAddress, $0.count, port, mach_msg_type_name_t(disp), 1000)
    }
    try #require(sent == KERN_SUCCESS)
  }
  func sendGarbage() throws {
    let port = unsafe owl_channel_receive_port(try #require(channel.handle))
    let disp = mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)
    let insOK = mach_port_insert_right(unsafe mach_task_self_, port, port, disp) == KERN_SUCCESS
    try #require(insOK)
    let size = MemoryLayout<mach_msg_header_t>.size
    var hdr = mach_msg_header_t()
    hdr.msgh_bits = mach_msg_bits_t(MACH_MSG_TYPE_COPY_SEND)
    hdr.msgh_size = mach_msg_size_t(size)
    hdr.msgh_remote_port = port
    hdr.msgh_id = 1234
    var bytes = [UInt8](repeating: 0, count: size)
    let sent = bytes.withUnsafeMutableBytes { raw in
      unsafe raw.storeBytes(of: hdr, as: mach_msg_header_t.self)
      let base = unsafe raw.baseAddress?.assumingMemoryBound(to: mach_msg_header_t.self)
      return unsafe mach_msg(
        base, MACH_SEND_MSG, hdr.msgh_size, 0, mach_port_t(MACH_PORT_NULL), 0,
        mach_port_t(MACH_PORT_NULL))
    }
    try #require(sent == KERN_SUCCESS)
  }
  var messages: [IncomingMessage] {
    events.compactMap { if case .message(let msg) = $0 { msg } else { nil } }
  }
  var failures: [String] {
    events.compactMap { if case .failure(let err) = $0 { err.localizedDescription } else { nil } }
  }
}

@MainActor
@Suite("Host channel and session lifecycle", .serialized)
struct SessionTests {
  private func connected(timeout: Duration = .seconds(30)) throws -> ProtocolFixture {
    let fix = ProtocolFixture(testConfig { $0.requestTimeout = timeout })
    let channel = try HostChannel.listen(serviceName: "ai.omnigent.owl.test.\(UUID())")
    try channel.adoptPeer(try makeSendRight().0)
    fix.session.channel = channel
    return fix
  }

  @Test func channelDeliverySecurityPayloadsAuditAndFaults() async throws {
    let list = try ListeningChannel()
    let (right, receive) = try makeSendRight()
    defer { withExtendedLifetime(right) {} }
    let tok = wire().string(.token, "secret").bytes
    try list.send(kind: .hello, payload: tok, port: receive, disp: MACH_MSG_TYPE_MAKE_SEND)
    #expect(await wait { list.messages.count == 1 })
    let firstMsg = try #require(list.messages.first)
    #expect(
      firstMsg.kind == .hello && firstMsg.fields.string(.token) == "secret" && firstMsg.port != nil)
    try list.sendGarbage()
    try list.send(kind: .pong, port: receive, disp: MACH_MSG_TYPE_MAKE_SEND_ONCE)
    let failedTwo = await wait { list.failures.count >= 2 }
    #expect(failedTwo && list.messages.count == 1)
    let inlineMax = Int(OWL_INLINE_PAYLOAD_MAX)
    let blobs = [inlineMax - 8, inlineMax, 1 << 20].map { size in
      (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ size) }
    }
    for blob in blobs { try list.send(kind: .evaluate, payload: wire().bytes(.PNG, blob).bytes) }
    #expect(await wait { list.messages.count == 1 + blobs.count })
    #expect(list.messages.dropFirst().map { $0.fields.data(.PNG) } == blobs.map { Data($0) })
    list.channel.expect(pid: 1)
    try list.send(kind: .pong)
    let rejected = await wait { list.failures.contains { $0.contains("Rejected") } }
    #expect(rejected && list.messages.count == 1 + blobs.count)
    let svc = "ai.omnigent.tests.taken.\(UUID())"
    let first = try HostChannel.listen(serviceName: svc)
    defer { withExtendedLifetime(first) {} }
    #expect(throws: WebLayerError.self) { try HostChannel.listen(serviceName: svc) }
    let peerCh = try ListeningChannel()
    let (peerRight, peerRecv) = try makeSendRight()
    try peerCh.channel.adoptPeer(peerRight)
    #expect(throws: WebLayerError.self) { try peerCh.channel.adoptPeer(try makeSendRight().0) }
    try peerCh.channel.send(.ping)
    destroyReceive(peerRecv)
    #expect(
      await wait { peerCh.events.contains { if case .peerDied = $0 { true } else { false } } })
    #expect(throws: WebLayerError.self) { try peerCh.channel.send(.ping) }
    for (listen, fault) in [
      (true, OWL_CHANNEL_FAULT_QUEUE_LIMIT), (true, OWL_CHANNEL_FAULT_ALLOC),
      (false, OWL_CHANNEL_FAULT_ALLOCATE_PORT), (false, OWL_CHANNEL_FAULT_ARM_DEAD_NAME),
    ] {
      var raw: OpaquePointer?
      owl_channel_inject_fault(fault)
      let name = listen ? "ai.omnigent.tests.f.\(UUID())" : svc
      let res =
        listen
        ? unsafe owl_channel_create_listener(name, &raw) : unsafe owl_channel_connect(name, &raw)
      let rawNil = unsafe raw == nil
      #expect(res == KERN_RESOURCE_SHORTAGE && rawNil)
    }
    let hdrSize = MemoryLayout<mach_msg_header_t>.size
    let trlSize = MemoryLayout<mach_msg_audit_trailer_t>.size
    var hdr = mach_msg_header_t()
    hdr.msgh_size = mach_msg_size_t(hdrSize)
    var trl = mach_msg_audit_trailer_t()
    trl.msgh_trailer_size = mach_msg_trailer_size_t(trlSize)
    trl.msgh_audit.val.5 = 4242
    var bytes = [UInt8](repeating: 0, count: hdrSize + trlSize)
    func sender(_ cap: Int) -> pid_t {
      bytes.withUnsafeMutableBytes { raw in
        unsafe raw.storeBytes(of: hdr, as: mach_msg_header_t.self)
        unsafe raw.storeBytes(of: trl, toByteOffset: hdrSize, as: mach_msg_audit_trailer_t.self)
        return unsafe raw.baseAddress.map { unsafe owl_audit_sender($0, cap) } ?? 0
      }
    }
    #expect(sender(bytes.count) == 4242 && sender(bytes.count - 1) == -1)
  }

  @Test func launchFailuresCrashRecoveryGenerationsAndRestart() async throws {
    let config = testConfig()
    let session = Session(configuration: config)
    let persistent = session.profile(identifier: "server:a", persistence: .persistent)
    #expect(session.profile(identifier: "server:a", persistence: .persistent) === persistent)
    #expect(session.profile(identifier: "server:a", persistence: .ephemeral) !== persistent)
    let ephA = session.makeEphemeralProfile()
    let ephB = session.makeEphemeralProfile()
    #expect(ephA !== ephB && persistent.storageKey.count == 32)
    let view = persistent.makeWebView(initialURL: URL(string: "https://example.com"))
    await #expect(throws: WebLayerError.notReady) { try await view.evaluateJavaScript("1") }
    session.start()
    #expect(
      session.state == .failed(.hostNotBundled(path: config.hostAppURL.path))
        && view.status == .waitingForHost)
    try await withHost("exit 7") { host in
      let exView = host.session.profile(identifier: "a", persistence: .ephemeral).makeWebView()
      host.session.start()
      #expect(await wait(tries: 1000) { host.session.state != .launching })
      let exp = WebLayerError.hostExited(status: 7, reason: "exited")
      #expect(host.session.state == .failed(exp) && exView.status == .unavailable(exp))
    }
    try await withHost(handshake: .milliseconds(50)) { host in
      host.session.start()
      await #expect(throws: WebLayerError.self) {
        try await host.session.waitUntilReady(timeout: .seconds(5))
      }
    }
    for make: (FakeHost) throws -> IncomingMessage in [
      { try $0.hello(withPort: false) }, { try $0.hello(major: 99) },
      { try $0.hello(token: "bad") },
      { try $0.hello(pid: .max) }, { _ in try incoming(.initFailed) },
    ] {
      try await withHost { host in
        host.session.start()
        host.session.handle(try make(host))
        #expect(await wait(tries: 1000) { host.session.state != .launching })
        let failed = if case .failed = host.session.state { true } else { false }
        #expect(failed)
      }
    }
    try await withHost(ping: .milliseconds(10), hang: .milliseconds(30)) { host in
      var sent: [OWLMessageKind] = []
      let hView = host.session.profile(identifier: "p", persistence: .persistent).makeWebView()
      host.session.outgoingTap = { kind, _, _ in sent.append(kind) }
      host.session.start()
      host.session.handle(try host.hello())
      host.session.handle(try incoming(.ready))
      #expect(host.session.isReady && sent == [.profileCreate, .viewCreate])
      #expect(
        await wait(tries: 1000) {
          if case .crashed(.hostUnresponsive) = host.session.state { true } else { false }
        })
      let unavail = if case .unavailable = hView.status { true } else { false }
      #expect(unavail)
    }
    try await withHost(ping: .milliseconds(10), hang: .seconds(30)) { host in
      let (right, receive) = try makeSendRight()
      host.session.start()
      host.session.handle(try host.hello(port: right))
      host.session.handle(try incoming(.ready))
      destroyReceive(receive)
      let dropped = WebLayerError.channelFailed("The host closed its channel.")
      #expect(await wait(tries: 1000) { host.session.state == .crashed(dropped) })
    }
    try await withHost("trap '' TERM; while :; do /bin/sleep 1; done") { host in
      host.session.restart()
      let first = try #require(host.session.process)
      host.session.restart()
      let second = try #require(host.session.process)
      let exited = await wait(tries: 1000) { !first.isRunning }
      host.session.shutdown()
      #expect(
        first.pid != second.pid && exited && host.session.state == .stopped && !second.isRunning)
    }
    let fix = ProtocolFixture()
    let gen = fix.session.generation
    fix.session.handle(.failure(.notReady), generation: gen + 1)
    #expect(fix.session.lastProtocolError == nil)
    fix.session.hostExited(status: 9, signaled: true, generation: gen)
    #expect(fix.session.state == .crashed(.hostExited(status: 9, reason: "killed by signal 9")))
    let live = ProtocolFixture()
    try live.feed(.permissionRequest, wire().u64(.promptID, 3))
    live.webView.hostBecameUnavailable(nil)
    let profile = live.session.profile(identifier: "c", persistence: .ephemeral)
    let child = profile.makeWebView()
    profile.close()
    #expect(live.webView.pendingPrompts.isEmpty && live.webView.status == .waitingForHost)
    #expect(profile.isClosed && child.status == .closed && live.last(.profileDestroy) != nil)
    try await withHost(mode: .remoteLayer) { host in
      host.session.remoteLayerSupported = { false }
      host.session.start()
      #expect(host.session.requestedMode == .ioSurface)
    }
  }

  @Test func requestsIsolatedWorldsAndProfileStorage() async throws {
    let fix = try connected()
    defer { fix.session.tearDownConnection() }
    func run<Res: Sendable>(
      _ replies: [WireEncoder], _ call: @escaping () async throws -> Res
    ) async throws -> Res {
      let task = Task { try await call() }
      for enc in replies {
        #expect(await wait { !fix.session.replies.isEmpty })
        let id = try #require(fix.session.replies.keys.first)
        let msg = IncomingMessage(
          kindValue: .max, request: id, target: 0, protocolMajor: 1,
          fields: try WireDecoder(enc.bytes), port: nil)
        fix.session.handle(msg)
      }
      return try await task.value
    }
    func okJSON(_ json: String) -> WireEncoder { wire().bool(.success, true).string(.JSON, json) }
    let evalVal = try await run([okJSON(#"{"result":{"value":2}}"#)]) {
      try await fix.webView.evaluateJavaScript("1")
    }
    let pngVal = try await run([wire().bool(.success, true).bytes(.PNG, [1, 2])]) {
      try await fix.webView.snapshotPNG()
    }
    #expect(evalVal == .number(2) && pngVal == Data([1, 2]))
    let tree = okJSON(#"{"frameTree":{"frame":{"id":"F1","url":"https://a.example/"}}}"#)
    let stale = wire().string(.JSON, #"{"message":"Cannot find context with specified id"}"#)
    let isoVal = try await run([
      tree, okJSON(#"{"executionContextId":7}"#), okJSON(#"{"result":{"value":2}}"#),
    ]) {
      try await fix.webView.evaluateIsolatedJavaScript("1", worldName: "tools")
    }
    let navVal = try await run([
      stale, tree, okJSON(#"{"executionContextId":9}"#), okJSON(#"{"result":{"value":4}}"#),
    ]) {
      try await fix.webView.evaluateIsolatedJavaScript("3", worldName: "tools")
    }
    #expect(
      isoVal == .number(2) && navVal == .number(4) && fix.webView.isolatedContexts["tools"] == 9)
    let pending = Task { try await fix.webView.snapshotPNG() }
    #expect(await wait { !fix.session.replies.isEmpty })
    fix.session.failReplies(.viewClosed)
    await #expect(throws: WebLayerError.viewClosed) { try await pending.value }
    let timedOut = try connected(timeout: .milliseconds(10))
    defer { timedOut.session.tearDownConnection() }
    await #expect(throws: WebLayerError.self) { try await timedOut.webView.snapshotPNG() }
    let root = FileManager.default.temporaryDirectory.appending(path: "owl-tests-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = Session(configuration: testConfig(root: root))
    let dir = storage.storageDirectory(forProfileIdentifier: "../../evil")
    #expect(dir.lastPathComponent.hasPrefix("Profile-") && !dir.path.contains("evil"))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let profile = storage.profile(identifier: "../../evil", persistence: .persistent)
    let deleted = try storage.deletePersistentStorage(identifier: "../../evil")
    #expect(deleted && profile.isClosed && !FileManager.default.fileExists(atPath: dir.path))
    try storage.sweepPendingDeletions()
    try "not json".write(to: storage.pendingDeletionsURL, atomically: true, encoding: .utf8)
    #expect(throws: WebLayerError.self) { try storage.sweepPendingDeletions() }
  }
}
