import Darwin
import Foundation
import OWLProtocol
import OmnigentViewTesting
import Testing

@testable import OmnigentWebLayer

func wait(tries: Int = 1000, step: Duration = .milliseconds(5), _ check: () -> Bool) async -> Bool {
  for _ in 0..<tries where !check() { try? await Task.sleep(for: step) }
  return check()
}
func wire() -> WireEncoder { WireEncoder() }
func wire(_ id: UInt64) -> WireEncoder { WireEncoder().u64(.promptID, id) }
func rng(_ loc: Int, _ len: Int) -> NSRange { NSRange(location: loc, length: len) }
func tag(_ val: Any) -> String { Mirror(reflecting: val).children.first?.label ?? "\(val)" }
extension WireEncoder {
  func raw<Val: RawRepresentable>(_ fld: OWLField, _ val: Val) -> Self
  where Val.RawValue == UInt64 { u64(fld, val.rawValue) }
}
func testConfig(
  host: URL = URL(filePath: "/nonexistent/Omnigent Web Host.app"),
  root: URL = FileManager.default.temporaryDirectory,
  _ adjust: (inout SessionConfiguration) -> Void = { _ in }
) -> SessionConfiguration {
  var cfg = SessionConfiguration(hostAppURL: host, rootCacheURL: root)
  adjust(&cfg)
  return cfg
}
func rawIncoming(
  _ kind: UInt16 = .max, target: UInt64 = 0, req: UInt64 = 0, major: UInt16 = 1,
  _ fields: WireEncoder = wire(), port: MachSendRight? = nil
) throws -> IncomingMessage {
  IncomingMessage(
    kindValue: kind, request: req, target: target, protocolMajor: major,
    fields: try WireDecoder(fields.bytes), port: port)
}
func incoming(
  _ kind: OWLMessageKind, target: UInt64 = 0, req: UInt64 = 0,
  major: UInt16 = UInt16(OWL_PROTOCOL_MAJOR), _ fields: WireEncoder = wire(),
  port: MachSendRight? = nil
) throws -> IncomingMessage {
  try rawIncoming(kind.rawValue, target: target, req: req, major: major, fields, port: port)
}
func makeSendRight() throws -> (MachSendRight, mach_port_t) {
  var (name, task) = (mach_port_t(MACH_PORT_NULL), unsafe mach_task_self_)
  let allocOK = unsafe mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &name) == KERN_SUCCESS
  let disp = mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)
  #expect(allocOK && mach_port_insert_right(task, name, name, disp) == KERN_SUCCESS)
  return (MachSendRight(name: name), name)
}
func destroyReceive(_ port: mach_port_t) {
  let right = mach_port_right_t(MACH_PORT_RIGHT_RECEIVE)
  #expect(mach_port_mod_refs(unsafe mach_task_self_, port, right, -1) == KERN_SUCCESS)
}
final class ProtocolFixture {
  let session: Session
  let webView: WebView
  let recorder = RecordingUIDelegate()
  var sent: [(kind: OWLMessageKind, fields: WireDecoder)] = []
  init(_ config: SessionConfiguration = testConfig()) {
    SystemSideEffects.install()
    session = Session(configuration: config)
    webView = session.profile(identifier: "tests", persistence: .ephemeral).makeWebView()
    (webView.status, webView.uiDelegate) = (.live, recorder)
    session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    session.state = .ready(
      HostInfo(
        pid: 1, cefVersion: "t", chromiumVersion: "t", protocolVersion: "1.1",
        renderMode: .ioSurface, spawnDuration: .zero, helloDuration: .zero, readyDuration: .zero,
        hostInitMilliseconds: 0))
    session.outgoingTap = { [weak self] kind, _, fields in self?.sent.append((kind, fields)) }
  }
  func feed(_ kind: OWLMessageKind, _ fields: WireEncoder = wire(), target: UInt64? = nil) throws {
    session.handle(try incoming(kind, target: target ?? webView.id, fields))
  }
  func last(_ kind: OWLMessageKind) -> WireDecoder? { sent.last { $0.kind == kind }?.fields }
  func has<Val: RawRepresentable>(_ kind: OWLMessageKind, _ fld: OWLField, _ val: Val) -> Bool
  where Val.RawValue == UInt64 { last(kind)?.u64(fld) == val.rawValue }
  func feedPick<Res: WebPromptRequest>(
    _ kind: OWLMessageKind, _ fields: WireEncoder, _ type: Res.Type = Res.self
  ) throws -> Res {
    try feed(kind, fields)
    return try #require(recorder.requested.last?.request as? Res)
  }
}
func makeConnected(timeout: Duration = .seconds(30)) throws -> ProtocolFixture {
  let fix = ProtocolFixture(testConfig { $0.requestTimeout = timeout })
  let chan = try HostChannel.listen(serviceName: "ai.omnigent.owl.test.\(UUID())")
  try chan.adoptPeer(try makeSendRight().0)
  fix.session.channel = chan
  return fix
}
final class RecordingUIDelegate: WebViewUIDelegate {
  var requested: [WebPrompt] = []
  var cancelled: [(WebPrompt, String)] = []
  var opened: [WebPopup] = []
  var external: [WebExternalURLRequest] = []
  func webView(_ view: WebView, didRequest item: WebPrompt) { requested.append(item) }
  func webView(_ view: WebView, didCancel item: WebPrompt, reason: String) {
    cancelled.append((item, reason))
  }
  func webView(_ view: WebView, didOpen popup: WebPopup) { opened.append(popup) }
  func webView(_ view: WebView, didBlock popup: WebBlockedPopup) {}
  func webView(_ view: WebView, wantsToOpenExternally req: WebExternalURLRequest) {
    external.append(req)
  }
}
struct FakeHost {
  let root: URL
  let session: Session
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
func withHost(
  _ script: String = "exec /bin/sleep 20", handshake: Duration? = nil, ping: Duration? = nil,
  hang: Duration? = nil, mode: RenderMode? = nil, devTools: Bool = false,
  _ body: (FakeHost) async throws -> Void
) async throws {
  let (mgr, name) = (FileManager.default, SessionConfiguration.hostAppName)
  let root = mgr.temporaryDirectory.appending(path: "owl-tests-\(UUID())")
  let app = root.appending(path: "\(name).app")
  let dir = app.appending(path: "Contents/MacOS")
  try mgr.createDirectory(at: dir, withIntermediateDirectories: true)
  let exe = dir.appending(path: name)
  try "#!/bin/sh\n\(script)\n".write(to: exe, atomically: true, encoding: .utf8)
  try mgr.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
  let cfg = testConfig(host: app, root: root.appending(path: "cache")) { cfg in
    (cfg.shutdownGrace, cfg.agentDevTools) = (.milliseconds(100), devTools)
    if let handshake { cfg.handshakeTimeout = handshake }
    if let ping { cfg.pingInterval = ping }
    if let hang { cfg.hangTimeout = hang }
    if let mode { cfg.renderMode = mode }
  }
  let host = FakeHost(root: root, session: Session(configuration: cfg))
  defer {
    host.session.process?.kill()
    host.session.tearDownConnection()
    try? mgr.removeItem(at: root)
  }
  try await body(host)
}
