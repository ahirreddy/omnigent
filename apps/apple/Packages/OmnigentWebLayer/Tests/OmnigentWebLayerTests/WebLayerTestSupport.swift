import AppKit
import Darwin
import Foundation
import OWLProtocol
import OmnigentViewTesting
import Testing

@testable import OmnigentWebLayer

func wait(tries: Int = 600, step: Duration = .milliseconds(5), _ check: () -> Bool) async -> Bool {
  for _ in 0..<tries {
    if check() { return true }
    try? await Task.sleep(for: step)
  }
  return check()
}

func wire() -> WireEncoder { WireEncoder() }

func testConfig(
  host: URL = URL(fileURLWithPath: "/nonexistent/Omnigent Web Host.app"),
  root: URL = FileManager.default.temporaryDirectory,
  _ adjust: (inout SessionConfiguration) -> Void = { _ in }
) -> SessionConfiguration {
  var cfg = SessionConfiguration(hostAppURL: host, rootCacheURL: root)
  adjust(&cfg)
  return cfg
}

func incoming(
  _ kind: OWLMessageKind, target: UInt64 = 0, req: UInt64 = 0,
  major: UInt16 = UInt16(OWL_PROTOCOL_MAJOR), _ fields: WireEncoder = WireEncoder(),
  port: MachSendRight? = nil
) throws -> IncomingMessage {
  let dec = try WireDecoder(fields.bytes)
  return IncomingMessage(
    kindValue: kind.rawValue, request: req, target: target, protocolMajor: major, fields: dec,
    port: port)
}

func makeSendRight() throws -> (MachSendRight, mach_port_t) {
  var name = mach_port_t(MACH_PORT_NULL)
  let task = unsafe mach_task_self_
  let allocOK = unsafe mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &name) == KERN_SUCCESS
  let disp = mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)
  #expect(allocOK && mach_port_insert_right(task, name, name, disp) == KERN_SUCCESS)
  return (MachSendRight(name: name), name)
}

func destroyReceive(_ port: mach_port_t) {
  let right = mach_port_right_t(MACH_PORT_RIGHT_RECEIVE)
  let modOK = mach_port_mod_refs(unsafe mach_task_self_, port, right, -1) == KERN_SUCCESS
  #expect(modOK)
}

@MainActor
final class ProtocolFixture {
  let session: Session
  let webView: WebView
  let recorder = RecordingUIDelegate()
  var sent: [(kind: OWLMessageKind, fields: WireDecoder)] = []
  init(_ config: SessionConfiguration = testConfig()) {
    SystemSideEffects.install()
    session = Session(configuration: config)
    webView = session.profile(identifier: "tests", persistence: .ephemeral).makeWebView()
    webView.status = .live
    webView.uiDelegate = recorder
    session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    let info = HostInfo(
      pid: 1, cefVersion: "t", chromiumVersion: "t", protocolVersion: "1.1", renderMode: .ioSurface,
      spawnDuration: .zero, helloDuration: .zero, readyDuration: .zero, hostInitMilliseconds: 0)
    session.state = .ready(info)
    session.outgoingTap = { [weak self] kind, _, fields in
      self?.sent.append((kind, fields))
    }
  }
  func feed(_ kind: OWLMessageKind, _ fields: WireEncoder = wire(), target: UInt64? = nil) throws {
    session.handle(try incoming(kind, target: target ?? webView.id, fields))
  }
  func last(_ kind: OWLMessageKind) -> WireDecoder? { sent.last { $0.kind == kind }?.fields }
  func pick<Res>(_ extract: (WebPrompt) -> Res?) throws -> Res {
    let value = recorder.requested.last.flatMap(extract)
    return try #require(value)
  }
}

@MainActor
final class RecordingUIDelegate: WebViewUIDelegate {
  var requested: [WebPrompt] = []
  var cancelled: [(WebPrompt, String)] = []
  var opened: [WebPopup] = []
  var external: [WebExternalURLRequest] = []
  func webView(_ webView: WebView, didRequest prompt: WebPrompt) { requested.append(prompt) }
  func webView(_ webView: WebView, didCancel prompt: WebPrompt, reason: String) {
    cancelled.append((prompt, reason))
  }
  func webView(_ webView: WebView, didOpen popup: WebPopup) { opened.append(popup) }
  func webView(_ webView: WebView, didBlock popup: WebBlockedPopup) {}
  func webView(_ webView: WebView, wantsToOpenExternally request: WebExternalURLRequest) {
    external.append(request)
  }
}

@MainActor
final class FakeHost {
  let root = FileManager.default.temporaryDirectory.appending(path: "owl-tests-\(UUID())")
  let session: Session
  init(
    script: String = "exec /bin/sleep 20", handshake: Duration? = nil, ping: Duration? = nil,
    hang: Duration? = nil, mode: RenderMode? = nil, devTools: Bool = false
  ) throws {
    let app = root.appending(path: "\(SessionConfiguration.hostAppName).app")
    let dir = app.appending(path: "Contents/MacOS")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let exe = dir.appending(path: SessionConfiguration.hostAppName)
    try "#!/bin/sh\n\(script)\n".write(to: exe, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
    session = Session(
      configuration: testConfig(host: app, root: root.appending(path: "cache")) { cfg in
        cfg.shutdownGrace = .milliseconds(100)
        if let handshake { cfg.handshakeTimeout = handshake }
        if let ping { cfg.pingInterval = ping }
        if let hang { cfg.hangTimeout = hang }
        if let mode { cfg.renderMode = mode }
        cfg.agentDevTools = devTools
      })
  }
  func cleanUp() {
    session.process?.kill()
    session.tearDownConnection()
    try? FileManager.default.removeItem(at: root)
  }
  func hello(
    major: UInt64 = UInt64(OWL_PROTOCOL_MAJOR), token: String? = nil, pid: UInt64? = nil,
    port: MachSendRight? = nil, withPort: Bool = true
  ) throws -> IncomingMessage {
    let enc = wire().u64(.protocolMajor, major).u64(.protocolMinor, UInt64(OWL_PROTOCOL_MINOR))
      .string(.token, token ?? session.token).u64(
        .hostPID, pid ?? UInt64(session.process?.pid ?? 0))
    return try incoming(.hello, enc, port: port ?? (withPort ? try makeSendRight().0 : nil))
  }
}

@MainActor
func withHost(
  _ script: String = "exec /bin/sleep 20", handshake: Duration? = nil, ping: Duration? = nil,
  hang: Duration? = nil, mode: RenderMode? = nil, devTools: Bool = false,
  _ body: (FakeHost) async throws -> Void
) async throws {
  let host = try FakeHost(
    script: script, handshake: handshake, ping: ping, hang: hang, mode: mode, devTools: devTools)
  defer { host.cleanUp() }
  try await body(host)
}
