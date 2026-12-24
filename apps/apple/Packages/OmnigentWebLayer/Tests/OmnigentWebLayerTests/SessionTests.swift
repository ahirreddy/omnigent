import AppKit
import Darwin
import Foundation
import OWLProtocol
import Testing

@testable import OmnigentWebLayer

/// A shell-script stand-in for the web host with a unique Mach service name per session.
@MainActor
final class FakeHost {
  let root: URL
  let session: Session

  init(script: String, adjust: (inout SessionConfiguration) -> Void = { _ in }) throws {
    root = FileManager.default.temporaryDirectory.appending(path: "owl-tests-\(UUID().uuidString)")
    let app = root.appending(path: "\(SessionConfiguration.hostAppName).app")
    let directory = app.appending(path: "Contents/MacOS")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let executable = directory.appending(path: SessionConfiguration.hostAppName)
    try "#!/bin/sh\n\(script)\n".write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    var configuration = SessionConfiguration(
      hostAppURL: app, rootCacheURL: root.appending(path: "cache"))
    configuration.shutdownGrace = .milliseconds(100)
    adjust(&configuration)
    session = Session(configuration: configuration)
  }

  func cleanUp() {
    session.process?.kill()
    session.tearDownConnection()
    try? FileManager.default.removeItem(at: root)
  }

  func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1000 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }

  func hello(
    major: UInt64 = UInt64(OWL_PROTOCOL_MAJOR), header: UInt16 = UInt16(OWL_PROTOCOL_MAJOR),
    minor: UInt64 = UInt64(OWL_PROTOCOL_MINOR), token: String? = nil, pid: UInt64? = nil,
    withPort: Bool = true
  ) throws -> IncomingMessage {
    let fields = WireEncoder()
      .u64(.protocolMajor, major).u64(.protocolMinor, minor)
      .string(.token, token ?? session.token)
      .u64(.hostPID, pid ?? UInt64(session.process?.pid ?? 0))
    return IncomingMessage(
      kindValue: OWLMessageKind.hello.rawValue, request: 0, target: 0, protocolMajor: header,
      fields: try WireDecoder(fields.bytes), port: withPort ? try Self.sendRight() : nil)
  }

  static func sendRight() throws -> MachSendRight {
    try sendRightWithReceive().0
  }

  static func sendRightWithReceive() throws -> (MachSendRight, mach_port_t) {
    var name = mach_port_t(MACH_PORT_NULL)
    let task = unsafe mach_task_self_
    #expect(unsafe mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &name) == KERN_SUCCESS)
    #expect(
      mach_port_insert_right(task, name, name, mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND))
        == KERN_SUCCESS)
    return (MachSendRight(name: name), name)
  }

  static func fullPort() throws -> MachSendRight {
    let (right, port) = try sendRightWithReceive()
    var limits = mach_port_limits_t(mpl_qlimit: 1)
    let limited = withUnsafeMutablePointer(to: &limits) { pointer in
      unsafe pointer.withMemoryRebound(to: integer_t.self, capacity: 1) { info in
        unsafe mach_port_set_attributes(mach_task_self_, port, MACH_PORT_LIMITS_INFO, info, 1)
      }
    }
    #expect(limited == KERN_SUCCESS)
    var result = KERN_SUCCESS
    while result == KERN_SUCCESS {
      var header = mach_msg_header_t()
      header.msgh_bits = mach_msg_bits_t(MACH_MSG_TYPE_COPY_SEND)
      header.msgh_size = mach_msg_size_t(MemoryLayout<mach_msg_header_t>.size)
      header.msgh_remote_port = port
      result = unsafe mach_msg(
        &header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, header.msgh_size, 0,
        mach_port_t(MACH_PORT_NULL), 0, mach_port_t(MACH_PORT_NULL))
    }
    #expect(result == MACH_SEND_TIMED_OUT)
    return right
  }

  static func message(_ kind: OWLMessageKind, _ fields: WireEncoder = WireEncoder()) throws
    -> IncomingMessage
  {
    IncomingMessage(
      kindValue: kind.rawValue, request: 0, target: 0, protocolMajor: UInt16(OWL_PROTOCOL_MAJOR),
      fields: try WireDecoder(fields.bytes), port: nil)
  }
}

@MainActor
@Suite("Session lifecycle and crash recovery", .serialized)
struct SessionLifecycleTests {
  @Test func missingHostProfileIdentityAndPreReadyErrors() async {
    let session = Session(
      configuration: SessionConfiguration(
        hostAppURL: URL(fileURLWithPath: "/nonexistent/Omnigent Web Host.app"),
        rootCacheURL: FileManager.default.temporaryDirectory))
    let persistent = session.profile(identifier: "server:a", persistence: .persistent)
    #expect(session.profile(identifier: "server:a", persistence: .persistent) === persistent)
    #expect(session.profile(identifier: "server:a", persistence: .ephemeral) !== persistent)
    #expect(session.makeEphemeralProfile() !== session.makeEphemeralProfile())
    #expect(persistent.storageKey.count == 32)
    let view = persistent.makeWebView(initialURL: URL(string: "https://example.com"))
    await #expect(throws: WebLayerError.notReady) { try await view.evaluateJavaScript("1") }

    session.start()
    guard case .failed(.hostNotBundled) = session.state else {
      Issue.record("expected hostNotBundled, got \(session.state)")
      return
    }
    #expect(view.status == .waitingForHost)
  }

  @Test func earlyExitHandshakeTimeoutsAndRefusalsFailLaunch() async throws {
    let exited = try FakeHost(script: "exit 7")
    defer { exited.cleanUp() }
    let view = exited.session.profile(identifier: "a", persistence: .ephemeral).makeWebView()
    exited.session.start()
    #expect(await exited.eventually { exited.session.state != .launching })
    #expect(exited.session.state == .failed(.hostExited(status: 7, reason: "exited")))
    #expect(view.status == .unavailable(.hostExited(status: 7, reason: "exited")))

    let silent = try FakeHost(script: "exec /bin/sleep 20") {
      $0.handshakeTimeout = .milliseconds(50)
    }
    defer { silent.cleanUp() }
    silent.session.start()
    await #expect(throws: WebLayerError.self) {
      try await silent.session.waitUntilReady(timeout: .seconds(5))
    }
    if case .failed(.hostTimedOut(let phase, _)) = silent.session.state {
      #expect(phase == "the handshake")
    } else {
      Issue.record("expected handshake timeout")
    }

    let cases: [(FakeHost) throws -> IncomingMessage] = [
      { try $0.hello(withPort: false) },
      { try $0.hello(major: 99) },
      { try $0.hello(token: "stolen") },
      { try $0.hello(pid: .max) },
      { _ in try FakeHost.message(.ready) },
      { _ in try FakeHost.message(.initFailed) },
    ]
    for make in cases {
      let host = try FakeHost(script: "exec /bin/sleep 20")
      defer { host.cleanUp() }
      host.session.start()
      host.session.handle(try make(host))
      #expect(await host.eventually { host.session.state != .launching })
      guard case .failed = host.session.state else {
        Issue.record("expected failed launch, got \(host.session.state)")
        continue
      }
    }
  }

  @Test func handshakeToReadyWatchdogHangChannelDropAndRestartShutdown() async throws {
    let host = try FakeHost(script: "exec /bin/sleep 20") {
      $0.pingInterval = .milliseconds(10)
      $0.hangTimeout = .milliseconds(30)
    }
    defer { host.cleanUp() }
    var sent: [OWLMessageKind] = []
    let view = host.session.profile(identifier: "p", persistence: .persistent).makeWebView()
    host.session.outgoingTap = { kind, _, _ in sent.append(kind) }
    host.session.start()
    host.session.handle(try host.hello())
    host.session.handle(try FakeHost.message(.ready))
    #expect(host.session.isReady && sent == [.profileCreate, .viewCreate])
    #expect(await host.eventually { if case .crashed = host.session.state { true } else { false } })
    guard case .crashed(.hostUnresponsive) = host.session.state, case .unavailable = view.status
    else {
      Issue.record("expected hang crash")
      return
    }

    // Channel closed while process still runs is caught as a crash.
    let drop = try FakeHost(script: "exec /bin/sleep 20") {
      $0.pingInterval = .milliseconds(10)
      $0.hangTimeout = .seconds(30)
    }
    defer { drop.cleanUp() }
    let (right, receive) = try FakeHost.sendRightWithReceive()
    drop.session.start()
    let hello = try drop.hello(withPort: false)
    drop.session.handle(
      IncomingMessage(
        kindValue: hello.kindValue, request: 0, target: 0, protocolMajor: hello.protocolMajor,
        fields: hello.fields, port: right))
    drop.session.handle(try FakeHost.message(.ready))
    #expect(
      mach_port_mod_refs(
        unsafe mach_task_self_, receive, mach_port_right_t(MACH_PORT_RIGHT_RECEIVE), -1)
        == KERN_SUCCESS)
    #expect(
      await drop.eventually {
        drop.session.state == .crashed(.channelFailed("The host closed its channel."))
      })

    // Restart spawns a fresh process; shutdown kills even a SIGTERM-ignoring host.
    let stubborn = try FakeHost(script: "trap '' TERM; while :; do /bin/sleep 1; done")
    defer { stubborn.cleanUp() }
    stubborn.session.restart()
    let first = try #require(stubborn.session.process)
    stubborn.session.restart()
    let second = try #require(stubborn.session.process)
    #expect(first.pid != second.pid)
    #expect(await stubborn.eventually { !first.isRunning })
    stubborn.session.shutdown()
    #expect(stubborn.session.state == .stopped && !second.isRunning)
  }

  @Test func generationsHostErrorsProfileCloseAndPromptWithdrawal() throws {
    let fixture = ProtocolFixture()
    let current = fixture.session.generation
    fixture.session.handle(.failure(.notReady), generation: current + 1)
    #expect(fixture.session.lastProtocolError == nil)
    fixture.session.hostExited(status: 9, signaled: true, generation: current)
    #expect(fixture.session.state == .crashed(.hostExited(status: 9, reason: "killed by signal 9")))

    let live = ProtocolFixture()
    try live.receive(.permissionRequest, WireEncoder().u64(.promptID, 3))
    live.webView.hostBecameUnavailable(nil)
    #expect(live.webView.pendingPrompts.isEmpty && live.webView.status == .waitingForHost)

    let profile = live.session.profile(identifier: "c", persistence: .ephemeral)
    let child = profile.makeWebView()
    profile.close()
    #expect(profile.isClosed && child.status == .closed && live.last(.profileDestroy) != nil)

    // Non-executable host fails launch; missing remote layers falls back to IOSurface.
    let fallback = try FakeHost(script: "exec /bin/sleep 20") { $0.renderMode = .remoteLayer }
    defer { fallback.cleanUp() }
    fallback.session.remoteLayerSupported = { false }
    fallback.session.start()
    #expect(fallback.session.requestedMode == .ioSurface)
  }
}

@MainActor
@Suite("Session requests and profile storage", .serialized)
struct SessionRequestAndStorageTests {
  private func connected(timeout: Duration = .seconds(30)) throws -> ProtocolFixture {
    var config = SessionConfiguration(
      hostAppURL: URL(fileURLWithPath: "/nonexistent"),
      rootCacheURL: FileManager.default.temporaryDirectory)
    config.requestTimeout = timeout
    let fixture = ProtocolFixture(configuration: config)
    let channel = try HostChannel.listen(
      serviceName: "ai.omnigent.owl.test.\(getpid()).\(UUID().uuidString.prefix(8))")
    try channel.adoptPeer(try FakeHost.sendRight())
    fixture.session.channel = channel
    return fixture
  }

  private func answer(_ fixture: ProtocolFixture, _ fields: WireEncoder) async throws {
    #expect(await fixture.eventually { !fixture.session.replies.isEmpty })
    let id = try #require(fixture.session.replies.keys.first)
    fixture.session.handle(
      IncomingMessage(
        kindValue: .max, request: id, target: 0, protocolMajor: 1,
        fields: try WireDecoder(fields.bytes), port: nil))
  }

  @Test func evaluateSnapshotDevToolsIsolatedWorldsAndRequestFailures() async throws {
    let fixture = try connected()
    defer { fixture.session.tearDownConnection() }

    let eval = Task { try await fixture.webView.evaluateJavaScript("1") }
    try await answer(
      fixture, WireEncoder().bool(.success, true).string(.JSON, #"{"result":{"value":2}}"#))
    #expect(try await eval.value == .number(2))

    let png = Task { try await fixture.webView.snapshotPNG() }
    try await answer(fixture, WireEncoder().bool(.success, true).bytes(.PNG, [1, 2]))
    #expect(try await png.value == Data([1, 2]))

    let devTools = { (json: String) in WireEncoder().bool(.success, true).string(.JSON, json) }
    let frameTree = #"{"frameTree":{"frame":{"id":"F1","url":"https://a.example/"}}}"#
    let isolated = Task {
      try await fixture.webView.evaluateIsolatedJavaScript("1", worldName: "tools")
    }
    try await answer(fixture, devTools(frameTree))
    try await answer(fixture, devTools(#"{"executionContextId":7}"#))
    try await answer(fixture, devTools(#"{"result":{"type":"number","value":2}}"#))
    #expect(try await isolated.value == .number(2) && fixture.webView.isolatedContexts["tools"] == 7)

    // Stale context after navigation recreates the isolated world.
    let afterNav = Task {
      try await fixture.webView.evaluateIsolatedJavaScript("3", worldName: "tools")
    }
    try await answer(
      fixture, WireEncoder().string(.JSON, #"{"message":"Cannot find context with specified id"}"#))
    try await answer(fixture, devTools(frameTree))
    try await answer(fixture, devTools(#"{"executionContextId":9}"#))
    try await answer(fixture, devTools(#"{"result":{"value":4}}"#))
    #expect(try await afterNav.value == .number(4) && fixture.webView.isolatedContexts["tools"] == 9)

    let pending = Task { try await fixture.webView.snapshotPNG() }
    #expect(await fixture.eventually { !fixture.session.replies.isEmpty })
    fixture.session.failReplies(.viewClosed)
    await #expect(throws: WebLayerError.viewClosed) { try await pending.value }

    let timedOut = try connected(timeout: .milliseconds(10))
    defer { timedOut.session.tearDownConnection() }
    await #expect(throws: WebLayerError.self) { try await timedOut.webView.snapshotPNG() }
  }

  @Test func profileStorageDeletionSanitizesPathsQueuesAndRejectsCorruptQueues() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "owl-tests-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let session = Session(
      configuration: SessionConfiguration(
        hostAppURL: URL(fileURLWithPath: "/nonexistent"), rootCacheURL: root))
    let directory = session.storageDirectory(forProfileIdentifier: "../../evil")
    #expect(directory.lastPathComponent.hasPrefix("Profile-") && !directory.path.contains("evil"))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let profile = session.profile(identifier: "../../evil", persistence: .persistent)
    #expect(try session.deletePersistentStorage(identifier: "../../evil"))
    #expect(profile.isClosed && !FileManager.default.fileExists(atPath: directory.path))
    try session.sweepPendingDeletions()

    try "not json".write(to: session.pendingDeletionsURL, atomically: true, encoding: .utf8)
    #expect(throws: WebLayerError.self) { try session.sweepPendingDeletions() }
  }
}
