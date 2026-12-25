import Darwin
import Foundation
import OWLProtocol
import Testing

@testable import OmnigentWebLayer

private typealias Err = WebLayerError

private final class ListeningChannel {
  let channel: HostChannel
  var evts: [HostChannel.Event] = []
  private let svc = "ai.omnigent.tests.channel.\(UUID())"
  init() throws {
    channel = try HostChannel.listen(serviceName: svc)
    channel.onEvent = { [weak self] evt in self?.evts.append(evt) }
    channel.start()
  }
  func send(
    kind: OWLMessageKind, payload: [UInt8] = [], port: mach_port_t = mach_port_t(MACH_PORT_NULL),
    disp: Int32 = MACH_MSG_TYPE_COPY_SEND
  ) throws {
    var raw: OpaquePointer?
    try #require(unsafe owl_channel_connect(svc, &raw) == KERN_SUCCESS)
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
    try #require(mach_port_insert_right(unsafe mach_task_self_, port, port, disp) == KERN_SUCCESS)
    let size = MemoryLayout<mach_msg_header_t>.size
    var hdr = mach_msg_header_t()
    hdr.msgh_bits = mach_msg_bits_t(MACH_MSG_TYPE_COPY_SEND)
    (hdr.msgh_size, hdr.msgh_remote_port, hdr.msgh_id) = (mach_msg_size_t(size), port, 1234)
    var bytes = [UInt8](repeating: 0, count: size)
    let sent = bytes.withUnsafeMutableBytes { raw in
      unsafe raw.storeBytes(of: hdr, as: mach_msg_header_t.self)
      let base = unsafe raw.baseAddress?.assumingMemoryBound(to: mach_msg_header_t.self)
      let null = mach_port_t(MACH_PORT_NULL)
      return unsafe mach_msg(base, MACH_SEND_MSG, hdr.msgh_size, 0, null, 0, null)
    }
    try #require(sent == KERN_SUCCESS)
  }
  var msgs: [IncomingMessage] {
    evts.compactMap { if case .message(let val) = $0 { val } else { nil } }
  }
  var errs: [String] {
    evts.compactMap { if case .failure(let err) = $0 { err.localizedDescription } else { nil } }
  }
}

@Suite("Host channel and session lifecycle", .serialized)
struct SessionTests {
  @Test func channelDeliverySecurityPayloadsAuditAndFaults() async throws {
    let (list, (right, receive)) = (try ListeningChannel(), try makeSendRight())
    defer { withExtendedLifetime(right) {} }
    let tok = wire().string(.token, "secret").bytes
    try list.send(kind: .hello, payload: tok, port: receive, disp: MACH_MSG_TYPE_MAKE_SEND)
    #expect(await wait { list.msgs.count == 1 })
    let msg = try #require(list.msgs.first)
    #expect(msg.kind == .hello && msg.fields.string(.token) == "secret" && msg.port != nil)
    try list.sendGarbage()
    try list.send(kind: .pong, port: receive, disp: MACH_MSG_TYPE_MAKE_SEND_ONCE)
    #expect(await wait { list.errs.count >= 2 } && list.msgs.count == 1)
    let inlineMax = Int(OWL_INLINE_PAYLOAD_MAX)
    let blobs = [inlineMax - 8, inlineMax, 1 << 20].map { size in
      (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ size) }
    }
    for blob in blobs { try list.send(kind: .evaluate, payload: wire().bytes(.PNG, blob).bytes) }
    #expect(await wait { list.msgs.count == 1 + blobs.count })
    #expect(list.msgs.dropFirst().map { $0.fields.data(.PNG) } == blobs.map { Data($0) })
    list.channel.expect(pid: 1)
    try list.send(kind: .pong)
    let rej = await wait { list.errs.contains { $0.contains("Rejected") } }
    #expect(rej && list.msgs.count == 1 + blobs.count)
    let svc = "ai.omnigent.tests.taken.\(UUID())"
    let first = try HostChannel.listen(serviceName: svc)
    defer { withExtendedLifetime(first) {} }
    #expect(throws: Err.self) { try HostChannel.listen(serviceName: svc) }
    let (peerCh, (peerRight, peerRecv)) = (try ListeningChannel(), try makeSendRight())
    try peerCh.channel.adoptPeer(peerRight)
    #expect(throws: Err.self) { try peerCh.channel.adoptPeer(try makeSendRight().0) }
    try peerCh.channel.send(.ping)
    destroyReceive(peerRecv)
    #expect(await wait { peerCh.evts.contains { tag($0) == "peerDied" } })
    #expect(throws: Err.self) { try peerCh.channel.send(.ping) }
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
      #expect(res == KERN_RESOURCE_SHORTAGE && (unsafe raw == nil))
    }
    let hdrSize = MemoryLayout<mach_msg_header_t>.size
    let trlSize = MemoryLayout<mach_msg_audit_trailer_t>.size
    var (hdr, trl) = (mach_msg_header_t(), mach_msg_audit_trailer_t())
    hdr.msgh_size = mach_msg_size_t(hdrSize)
    (trl.msgh_trailer_size, trl.msgh_audit.val.5) = (mach_msg_trailer_size_t(trlSize), 4242)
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
    let sess = Session(configuration: config)
    let prof = sess.profile(identifier: "server:a", persistence: .persistent)
    #expect(sess.profile(identifier: "server:a", persistence: .persistent) === prof)
    #expect(sess.profile(identifier: "server:a", persistence: .ephemeral) !== prof)
    let ephDiff = sess.makeEphemeralProfile() !== sess.makeEphemeralProfile()
    let view = prof.makeWebView(initialURL: URL(string: "https://example.com"))
    await #expect(throws: Err.notReady) { try await view.evaluateJavaScript("1") }
    sess.start()
    #expect(ephDiff && prof.storageKey.count == 32 && view.status == .waitingForHost)
    #expect(sess.state == .failed(.hostNotBundled(path: config.hostAppURL.path)))
    try await withHost("exit 7") { host in
      let exView = host.session.profile(identifier: "a", persistence: .ephemeral).makeWebView()
      host.session.start()
      let exp = Err.hostExited(status: 7, reason: "exited")
      let done = await wait { host.session.state != .launching }
      #expect(done && host.session.state == .failed(exp) && exView.status == .unavailable(exp))
    }
    try await withHost(handshake: .milliseconds(50)) { host in
      host.session.start()
      let hSess = host.session
      await #expect(throws: Err.self) { try await hSess.waitUntilReady(timeout: .seconds(5)) }
    }
    for make: (FakeHost) throws -> IncomingMessage in [
      { try $0.hello(withPort: false) }, { try $0.hello(major: 99) },
      { try $0.hello(token: "bad") }, { try $0.hello(pid: .max) },
      { _ in try incoming(.initFailed) },
    ] {
      try await withHost { host in
        host.session.start()
        host.session.handle(try make(host))
        let done = await wait { host.session.state != .launching }
        #expect(done && tag(host.session.state) == "failed")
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
      let hung = await wait {
        if case .crashed(.hostUnresponsive) = host.session.state { true } else { false }
      }
      #expect(hung && tag(hView.status) == "unavailable")
    }
    try await withHost(ping: .milliseconds(10), hang: .seconds(30)) { host in
      let (right, receive) = try makeSendRight()
      host.session.start()
      host.session.handle(try host.hello(port: right))
      host.session.handle(try incoming(.ready))
      destroyReceive(receive)
      let dropped = Err.channelFailed("The host closed its channel.")
      #expect(await wait { host.session.state == .crashed(dropped) })
    }
    try await withHost("trap '' TERM; while :; do /bin/sleep 1; done") { host in
      host.session.restart()
      let first = try #require(host.session.process)
      host.session.restart()
      let second = try #require(host.session.process)
      let exited = await wait { !first.isRunning }
      host.session.shutdown()
      #expect(first.pid != second.pid && exited && host.session.state == .stopped)
      #expect(!second.isRunning)
    }
    let fix = ProtocolFixture()
    let gen = fix.session.generation
    fix.session.handle(.failure(.notReady), generation: gen + 1)
    try fix.feed(.permissionRequest, wire(3))
    fix.webView.hostBecameUnavailable(nil)
    let profile = fix.session.profile(identifier: "c", persistence: .ephemeral)
    let child = profile.makeWebView()
    profile.close()
    #expect(fix.session.lastProtocolError == nil && fix.webView.pendingPrompts.isEmpty)
    #expect(fix.webView.status == .waitingForHost && profile.isClosed && child.status == .closed)
    #expect(fix.last(.profileDestroy) != nil)
    fix.session.hostExited(status: 9, signaled: true, generation: gen)
    #expect(fix.session.state == .crashed(.hostExited(status: 9, reason: "killed by signal 9")))
    try await withHost(mode: .remoteLayer) { host in
      host.session.remoteLayerSupported = { false }
      host.session.start()
      #expect(host.session.requestedMode == .ioSurface)
    }
  }
  @Test func requestsIsolatedWorldsAndProfileStorage() async throws {
    let fix = try makeConnected()
    defer { fix.session.tearDownConnection() }
    func run<Res: Sendable>(_ replies: [WireEncoder], _ call: @escaping () async throws -> Res)
      async throws -> Res
    {
      let task = Task { try await call() }
      for enc in replies {
        #expect(await wait { !fix.session.replies.isEmpty })
        fix.session.handle(try rawIncoming(req: try #require(fix.session.replies.keys.first), enc))
      }
      return try await task.value
    }
    func ok(_ json: String) -> WireEncoder { wire().bool(.success, true).string(.JSON, json) }
    let view = fix.webView
    let evalVal = try await run([ok(#"{"result":{"value":2}}"#)]) {
      try await view.evaluateJavaScript("1")
    }
    let pngVal = try await run([wire().bool(.success, true).bytes(.PNG, [1, 2])]) {
      try await view.snapshotPNG()
    }
    #expect(evalVal == .number(2) && pngVal == Data([1, 2]))
    let tree = ok(#"{"frameTree":{"frame":{"id":"F1","url":"https://a.example/"}}}"#)
    let stale = wire().string(.JSON, #"{"message":"Cannot find context with specified id"}"#)
    let iso1 = [tree, ok(#"{"executionContextId":7}"#), ok(#"{"result":{"value":2}}"#)]
    let iso2 = [stale, tree, ok(#"{"executionContextId":9}"#), ok(#"{"result":{"value":4}}"#)]
    let isoVal = try await run(iso1) {
      try await view.evaluateIsolatedJavaScript("1", worldName: "tools")
    }
    let navVal = try await run(iso2) {
      try await view.evaluateIsolatedJavaScript("3", worldName: "tools")
    }
    #expect(isoVal == .number(2) && navVal == .number(4) && view.isolatedContexts["tools"] == 9)
    let pending = Task { try await view.snapshotPNG() }
    #expect(await wait { !fix.session.replies.isEmpty })
    fix.session.failReplies(.viewClosed)
    await #expect(throws: Err.viewClosed) { try await pending.value }
    let timedOut = try makeConnected(timeout: .milliseconds(10))
    defer { timedOut.session.tearDownConnection() }
    await #expect(throws: Err.self) { try await timedOut.webView.snapshotPNG() }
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
    #expect(throws: Err.self) { try storage.sweepPendingDeletions() }
  }
}
