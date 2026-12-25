import AppKit
import CoreGraphics
import Darwin
import Foundation
import IOSurface
import OWLProtocol
import OWLProtocolCallers
import OmnigentInput
import OmnigentViewTesting
import QuartzCore
import Testing

@testable import OmnigentWebLayer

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
    let peer = unsafe try req(raw)
    defer { unsafe owl_channel_destroy(peer) }
    let sent = payload.withUnsafeBytes {
      unsafe owl_channel_send(
        peer, kind.rawValue, 0, 0, $0.baseAddress, $0.count, port, mach_msg_type_name_t(disp), 1000)
    }
    try #require(sent == KERN_SUCCESS)
  }
  func sendGarbage() throws {
    let port = unsafe owl_channel_receive_port(try req(channel.handle))
    let disp = mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)
    try #require(mach_port_insert_right(unsafe mach_task_self_, port, port, disp) == KERN_SUCCESS)
    let size = MemoryLayout<mach_msg_header_t>.size
    var hdr = mach_msg_header_t()
    (hdr.msgh_bits, hdr.msgh_size, hdr.msgh_remote_port, hdr.msgh_id) = (
      mach_msg_bits_t(MACH_MSG_TYPE_COPY_SEND), mach_msg_size_t(size), port, 1234
    )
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

@Suite("Host channel and session lifecycle", .serialized) struct SessionTests {
  @Test func channelDeliverySecurityPayloadsAuditAndFaults() async throws {
    let (list, (right, receive)) = (try ListeningChannel(), try makeSendRight())
    defer { withExtendedLifetime(right) {} }
    let tok = wire().string(.token, "secret").bytes
    try list.send(kind: .hello, payload: tok, port: receive, disp: MACH_MSG_TYPE_MAKE_SEND)
    #expect(await wait { list.msgs.count == 1 })
    let msg = try req(list.msgs.first)
    try list.sendGarbage()
    try list.send(kind: .pong, port: receive, disp: MACH_MSG_TYPE_MAKE_SEND_ONCE)
    let gotErrs = await wait { list.errs.count >= 2 }
    let inlineMax = Int(OWL_INLINE_PAYLOAD_MAX)
    let blobs = [inlineMax - 8, inlineMax, 1 << 20].map { size in
      (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ size) }
    }
    for blob in blobs { try list.send(kind: .evaluate, payload: wire().bytes(.PNG, blob).bytes) }
    let gotBlobs = await wait { list.msgs.count == 1 + blobs.count }
    _ = try (list.channel.expect(pid: 1), list.send(kind: .pong))
    let rej = await wait { list.errs.contains { $0.contains("Rejected") } }
    let svc = "ai.omnigent.tests.taken.\(UUID())"
    let first = try HostChannel.listen(serviceName: svc)
    defer { withExtendedLifetime(first) {} }
    let (peerCh, (peerRight, peerRecv)) = (try ListeningChannel(), try makeSendRight())
    _ = try (peerCh.channel.adoptPeer(peerRight), peerCh.channel.send(.ping))
    let dupPeer = bad(Err.self, try peerCh.channel.adoptPeer(try makeSendRight().0))
    destroyReceive(peerRecv)
    let died = await wait { peerCh.evts.contains { tag($0) == "peerDied" } }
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
      chk(res == KERN_RESOURCE_SHORTAGE, unsafe raw == nil)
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
    chk(
      msg.kind == .hello, msg.fields.string(.token) == "secret", msg.port != nil, gotErrs, gotBlobs,
      list.msgs.dropFirst().map { $0.fields.data(.PNG) } == blobs.map { Data($0) }, rej,
      list.msgs.count == 1 + blobs.count, bad(Err.self, try HostChannel.listen(serviceName: svc)),
      dupPeer, died, bad(Err.self, try peerCh.channel.send(.ping)), sender(bytes.count) == 4242,
      sender(bytes.count - 1) == -1)
  }
  @Test func launchFailuresCrashRecoveryGenerationsAndRestart() async throws {
    let config = testConfig()
    let sess = Session(configuration: config)
    let prof = sess.profile(identifier: "server:a", persistence: .persistent)
    let view = prof.makeWebView(initialURL: URL(string: "https://example.com"))
    await #expect(throws: Err.notReady) { try await view.evaluateJavaScript("1") }
    sess.start()
    chk(
      sess.profile(identifier: "server:a", persistence: .persistent) === prof,
      sess.profile(identifier: "server:a", persistence: .ephemeral) !== prof,
      sess.makeEphemeralProfile() !== sess.makeEphemeralProfile(), prof.storageKey.count == 32,
      view.status == .waitingForHost,
      sess.state == .failed(.hostNotBundled(path: config.hostAppURL.path)))
    try await withHost("exit 7") { host in
      let exView = host.session.profile(identifier: "a", persistence: .ephemeral).makeWebView()
      host.session.start()
      let exp = Err.hostExited(status: 7, reason: "exited")
      await chk(
        wait { host.session.state != .launching }, host.session.state == .failed(exp),
        exView.status == .unavailable(exp))
    }
    try await withHost(handshake: .milliseconds(50)) { host in
      host.session.start()
      await #expect(throws: Err.self) {
        try await host.session.waitUntilReady(timeout: .seconds(5))
      }
    }
    for make: (FakeHost) throws -> IncomingMessage in [
      { try $0.hello(withPort: false) }, { try $0.hello(major: 99) },
      { try $0.hello(token: "bad") }, { try $0.hello(pid: .max) },
      { _ in try incoming(.initFailed) },
    ] {
      try await withHost { host in
        _ = try (host.session.start(), host.session.handle(make(host)))
        await chk(wait { host.session.state != .launching }, tag(host.session.state) == "failed")
      }
    }
    try await withHost(ping: .milliseconds(10), hang: .milliseconds(30)) { host in
      var sent: [OWLMessageKind] = []
      let hView = host.session.profile(identifier: "p", persistence: .persistent).makeWebView()
      host.session.outgoingTap = { kind, _, _ in sent.append(kind) }
      host.session.start()
      _ = try (host.session.handle(host.hello()), host.session.handle(incoming(.ready)))
      chk(host.session.isReady, sent == [.profileCreate, .viewCreate])
      let hung = await wait {
        if case .crashed(.hostUnresponsive) = host.session.state { true } else { false }
      }
      chk(hung, tag(hView.status) == "unavailable")
    }
    try await withHost(ping: .milliseconds(10), hang: .seconds(30)) { host in
      let (right, receive) = try makeSendRight()
      _ = try (host.session.start(), host.session.handle(host.hello(port: right)))
      _ = try (host.session.handle(incoming(.ready)), destroyReceive(receive))
      #expect(
        await wait {
          host.session.state == .crashed(.channelFailed("The host closed its channel."))
        })
    }
    try await withHost("trap '' TERM; while :; do /bin/sleep 1; done") { host in
      host.session.restart()
      let first = try req(host.session.process)
      host.session.restart()
      let (second, exited) = try await (req(host.session.process), wait { !first.isRunning })
      host.session.shutdown()
      chk(first.pid != second.pid, exited, host.session.state == .stopped, !second.isRunning)
    }
    let fix = ProtocolFixture()
    let gen = fix.session.generation
    fix.session.handle(.failure(.notReady), generation: gen + 1)
    _ = try (fix.feed(.permissionRequest, wire(3)), fix.webView.hostBecameUnavailable(nil))
    let profile = fix.session.profile(identifier: "c", persistence: .ephemeral)
    let child = profile.makeWebView()
    _ = (profile.close(), fix.session.hostExited(status: 9, signaled: true, generation: gen))
    chk(
      fix.session.lastProtocolError == nil, fix.webView.pendingPrompts.isEmpty,
      fix.webView.status == .waitingForHost, profile.isClosed, child.status == .closed,
      fix.last(.profileDestroy) != nil,
      fix.session.state == .crashed(.hostExited(status: 9, reason: "killed by signal 9")))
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
        fix.session.handle(try rawIncoming(req: try req(fix.session.replies.keys.first), enc))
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
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let profile = storage.profile(identifier: "../../evil", persistence: .persistent)
    let deleted = try storage.deletePersistentStorage(identifier: "../../evil")
    try storage.sweepPendingDeletions()
    try "not json".write(to: storage.pendingDeletionsURL, atomically: true, encoding: .utf8)
    chk(
      evalVal == .number(2), pngVal == Data([1, 2]), isoVal == .number(2), navVal == .number(4),
      view.isolatedContexts["tools"] == 9, dir.lastPathComponent.hasPrefix("Profile-"),
      !dir.path.contains("evil"), deleted, profile.isClosed,
      !FileManager.default.fileExists(atPath: dir.path),
      bad(Err.self, try storage.sweepPendingDeletions()))
  }
}

private final class OnScreenWindow: NSWindow {
  override var occlusionState: NSWindow.OcclusionState { .visible }
}
private final class ShortcutWindow: NSWindow {
  var (shortcuts, onShortcut) = (0, { (_: NSEvent) in })
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    shortcuts += 1
    onShortcut(event)
    return true
  }
}
nonisolated private final class GlobeMenuItem: NSMenuItem {
  override var keyEquivalentModifierMask: NSEvent.ModifierFlags {
    get { super.keyEquivalentModifierMask.union(.function) }
    set { super.keyEquivalentModifierMask = newValue }
  }
}
private final class MenuActionRecorder: NSObject {
  private(set) var runs = 0
  @objc func act() { runs += 1 }
}
private final class SilentResponder: NSResponder {
  var keyDowns = 0
  override func keyDown(with event: NSEvent) { keyDowns += 1 }
  override func keyUp(with event: NSEvent) {}
  override func noResponder(for eventSelector: Selector) {}
}
private final class FakeDragInfo: NSObject, NSDraggingInfo {
  let draggingPasteboard: NSPasteboard
  var draggingSourceOperationMask: NSDragOperation = [.copy, .move]
  let (draggingLocation, draggedImageLocation) = (NSPoint(x: 10, y: 20), NSPoint.zero)
  let draggingDestinationWindow: NSWindow? = nil
  let draggedImage: NSImage? = nil
  let draggingSource: Any? = nil
  let (draggingSequenceNumber, springLoadingHighlight) = (1, NSSpringLoadingHighlight.none)
  var draggingFormation: NSDraggingFormation = .none
  var (animatesToDestination, numberOfValidItemsForDrop) = (false, 1)
  init(pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }
  func slideDraggedImage(to screenPoint: NSPoint) {}
  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
    classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
  func resetSpringLoading() {}
}

private struct HostedSurf {
  let fix: ProtocolFixture
  let view: WebSurfaceView
  let win: NSWindow
  let sink: SilentResponder
}

@Suite("Web surface, commands, input, layers, and freeze diagnostics", .serialized)
struct WebSurfaceTests {
  private let sec: UInt64 = 1_000_000_000
  private let box = CGRect(x: -60_000, y: -60_000, width: 400, height: 300)
  private func mkWin<Win: NSWindow>(_ type: Win.Type = Win.self) -> Win {
    Win(contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
  }
  private func hosted(_ win: NSWindow? = nil) -> HostedSurf {
    _ = (SystemSideEffects.install(), NSApplication.shared)
    let (window, fix, sink) = (win ?? mkWin(), ProtocolFixture(), SilentResponder())
    let surface = WebSurfaceView(webView: fix.webView)
    (window.contentView, fix.sent) = (surface, [])
    unsafe surface.nextResponder = sink
    return HostedSurf(fix: fix, view: surface, win: window, sink: sink)
  }
  private func keyEvt(
    _ chars: String = "a", code: UInt16 = 0, flags: NSEvent.ModifierFlags = [], win: NSWindow
  ) throws -> NSEvent {
    try req(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: win.windowNumber, context: nil, characters: chars,
        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
  }
  private func mouseEvt(_ type: NSEvent.EventType, time: TimeInterval = 0, win: NSWindow? = nil)
    throws -> NSEvent
  {
    try req(
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: 5, y: 5), modifierFlags: [], timestamp: time,
        windowNumber: win?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
        pressure: 1))
  }
  private func uhKey(_ code: UInt64, _ mods: UInt64, _ char: UInt64) -> WireEncoder {
    wire().u64(.nativeKeyCode, code).u64(.modifiers, mods).u64(.character, char).u64(
      .unmodifiedCharacter, char)
  }
  private func installMenu(_ item: NSMenuItem, target: AnyObject?) -> () -> Void {
    let sub = NSMenu(title: "Edit")
    let holder = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    let (menu, prev) = (NSMenu(), NSApp.mainMenu)
    (item.target, holder.submenu) = (target, sub)
    _ = (sub.addItem(item), menu.addItem(holder))
    NSApp.mainMenu = menu
    return { NSApp.mainMenu = prev }
  }
  private func ioSurface() throws -> IOSurfaceRef {
    let props: [CFString: Any] = [
      kIOSurfaceWidth: 4, kIOSurfaceHeight: 4, kIOSurfaceBytesPerElement: 4,
      kIOSurfacePixelFormat: 0x4247_5241,
    ]
    return try req(IOSurfaceCreate(props as CFDictionary))
  }
  @Test func focusPointerKeyIMEDragAndEditingCommands() throws {
    let host = hosted()
    let (fix, surface, win, view) = (host.fix, host.view, host.win, host.fix.webView)
    defer { win.contentView = nil }
    surface.setFrameSize(CGSize(width: 200, height: 100))
    let focused = win.makeFirstResponder(surface)
    surface.mouseDown(with: try mouseEvt(.leftMouseDown, win: win))
    surface.mouseUp(with: try mouseEvt(.leftMouseUp, win: win))
    surface.keyDown(with: try keyEvt(flags: .command, win: win))
    let gotInput = fix.sent.count { $0.kind == .inputMouse } == 2 && fix.last(.inputKey) != nil
    try fix.feed(
      .textSelectionChanged, wire().string(.text, "picked").i64(.rangeStart, 2).i64(.rangeEnd, 8))
    let mirror = unsafe surface.attributedSubstring(forProposedRange: rng(2, 6), actualRange: nil)
    let none = rng(NSNotFound, 0)
    surface.setMarkedText("か", selectedRange: rng(1, 0), replacementRange: none)
    let hadMark = surface.hasMarkedText() && fix.last(.imeSetComposition) != nil
    _ = (surface.unmarkText(), surface.insertText("か", replacementRange: none))
    let board = NSPasteboard(name: NSPasteboard.Name("ai.omnigent.tests.\(UUID())"))
    defer { board.releaseGlobally() }
    _ = (board.clearContents(), board.setString("text", forType: .string))
    let info = FakeDragInfo(pasteboard: board)
    let entered = surface.draggingEntered(info)
    try fix.feed(.dragCursor, wire().raw(.dragOperations, WebDragOperations.move))
    let (upd, drop) = (surface.draggingUpdated(info), surface.performDragOperation(info))
    fix.session.hostMinor = 0
    let oldEnter = surface.draggingEntered(info)
    fix.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    let item = NSMenuItem(title: "copy:", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    let restore = installMenu(item, target: surface)
    defer { restore() }
    let unfocusedVal = win.makeFirstResponder(nil) && !surface.validateUserInterfaceItem(item)
    let focusedVal = win.makeFirstResponder(surface) && surface.validateUserInterfaceItem(item)
    fix.sent = []
    let keyOK = surface.performKeyEquivalent(
      with: try keyEvt("c", code: 8, flags: .command, win: win))
    let keyOnly = fix.sent.allSatisfy { $0.kind == .inputKey }
    fix.sent = []
    try fix.feed(.keyUnhandled, uhKey(8, InputModifiers.command.rawValue, 99))
    let copySent =
      fix.sent.map(\.kind) == [.editCommand]
      && fix.has(.editCommand, .editCommand, OWLEditCommand.copy)
    (fix.session.hostMinor, fix.sent) = (UInt64(OWL_PROTOCOL_MINOR_EDITING) - 1, [])
    _ = NSApp.sendAction(#selector(NSText.copy(_:)), to: surface, from: nil)
    chk(
      view.size == CGSize(width: 200, height: 100), focused, view.isFocused, gotInput,
      surface.selectedRange() == rng(2, 6), mirror?.string == "picked", hadMark,
      fix.last(.imeCommitText) != nil, entered == .copy, upd == .move, drop,
      fix.last(.dragDrop) != nil, oldEnter.isEmpty,
      WebEditingCommand.allCases.allSatisfy { owl_edit_command_is_known_in_c($0.wire.rawValue) },
      !owl_edit_command_is_known_in_c(0), unfocusedVal, focusedVal, keyOK, keyOnly, copySent,
      !surface.validateUserInterfaceItem(item), view.lastError.map(tag) == "featureBlocked",
      fix.sent.isEmpty)
  }
  @Test func commandsVisibilityAgentInputUnhandledKeysAndLayerHost() throws {
    let fix = ProtocolFixture()
    let view = fix.session.profile(identifier: "l", persistence: .ephemeral).makeWebView()
    (view.status, fix.sent) = (.creating, [])
    try view.load(req(URL(string: "https://a.example/")))
    _ = (view.setZoomLevel(1), view.setFocused(true))
    chk(fix.sent.isEmpty, view.navigationPendingCreation)
    try fix.feed(.viewCreated, target: view.id)
    let created = Set(fix.sent.map(\.kind))
    fix.sent = []
    _ = (view.goBack(), view.goForward())
    view.updateGeometry(size: CGSize(width: CGFloat.nan, height: -5), scale: 0, screenOrigin: .zero)
    try view.showDevTools()
    let (cmdKinds, resizeH) = (fix.sent.map(\.kind), fix.last(.viewResize)?.double(.height))
    view.rendersOffscreen = true
    let offVis = view.isVisible && fix.last(.viewVisibility)?.bool(.visible) == true
    view.rendersOffscreen = false
    let onScr = mkWin(OnScreenWindow.self)
    onScr.contentView = WebSurfaceView(webView: view)
    let scrVis = view.isVisible
    onScr.contentView = nil
    let ren = fix.webView.renderer
    fix.sent = []
    try ren.agentClick(at: CGPoint(x: 3, y: 4), button: .right, clickCount: .min)
    try ren.agentInsertText("committed")
    let agentCommit = fix.last(.imeCommitText)?.bool(.agentInput) == true
    (fix.session.hostMinor, fix.sent) = (0, [])
    try ren.agentInsertText("a")
    let fallbackKey = fix.sent.allSatisfy { $0.kind == .inputKey }
    (fix.session.hostMinor, fix.webView.status) = (UInt64(OWL_PROTOCOL_MINOR), .creating)
    let notReadyOK = bad(Err.notReady, try ren.agentMove(to: .zero))
    fix.webView.close()
    let closedOK = bad(Err.viewClosed, try ren.agentPress(.enter))
    let sWin = mkWin(ShortcutWindow.self)
    let sHost = hosted(sWin)
    let (sFix, sSurf, sSink) = (sHost.fix, sHost.view, sHost.sink)
    sWin.onShortcut = { sSurf.keyDown(with: $0) }
    let perfOK =
      try sWin.makeFirstResponder(sSurf)
      && sSurf.performKeyEquivalent(with: keyEvt(flags: .command, win: sWin))
    sFix.sent = []
    try sFix.feed(.keyUnhandled, uhKey(0, InputModifiers.command.rawValue, 97))
    sWin.contentView = nil
    let (pHost, target) = (hosted(), MenuActionRecorder())
    let (pFix, pWin, pSink) = (pHost.fix, pHost.win, pHost.sink)
    defer { pWin.contentView = nil }
    let globe = GlobeMenuItem(
      title: "C", action: #selector(MenuActionRecorder.act), keyEquivalent: "c")
    globe.keyEquivalentModifierMask = [.control]
    let restore = installMenu(globe, target: target)
    defer { restore() }
    let ctrlFn = InputTranslator.modifiers([.control, .function]).rawValue
    for (flags, mods, runs) in [
      (NSEvent.ModifierFlags.control, InputModifiers.control.rawValue, 0),
      ([.control, .function], ctrlFn, 1),
    ] {
      pFix.webView.renderer.forwardKeyEvent(try keyEvt("c", code: 8, flags: flags, win: pWin))
      try pFix.feed(.keyUnhandled, uhKey(8, mods, 99))
      chk(target.runs == runs, pSink.keyDowns == 1)
    }
    chk(
      view.status == .live, created.isSuperset(of: [.navigate, .setZoom, .viewFocus]),
      cmdKinds == [.goBack, .goForward, .viewResize, .showDevTools], resizeH == 1, offVis, scrVis,
      !view.isVisible, agentCommit, fallbackKey, notReadyOK, closedOK, perfOK, sWin.shortcuts == 1,
      sSink.keyDowns == 1, sFix.sent.isEmpty, owl_input_event_time_in_c(499.5, 500, 0) == 499.5,
      owl_input_event_time_in_c(.nan, 500, 0) == 500,
      owl_input_event_time_in_c(100, 500, 400) == 400)
  }
  @Test func layerHostFreezeDiagnosticsRulesAndRendererTermination() throws {
    let host = LayerHost()
    func frame(_ id: UInt32, _ layer: OWLLayer = .page, vis: Bool = true) throws -> SurfaceFrame {
      SurfaceFrame(
        surface: try ioSurface(), surfaceID: id, layer: layer,
        pixelSize: CGSize(width: 800, height: 600), scale: 2, popupOrigin: .zero, popupVisible: vis)
    }
    let (pres1, pres2) = (host.present(try frame(1)), host.present(try frame(2)))
    let pop1 = host.present(try frame(5, .popup))
    let pop2 = host.present(try frame(6, .popup, vis: false))
    let ioMode = host.mode == .ioSurface
    let (hidPop, hidAgain) = (host.setPopupVisible(false), host.setPopupVisible(false))
    try host.attachRemoteContext(.max)
    let remOK = host.mode == .remoteLayer && host.rootLayer.sublayers?.count == 3
    host.reset()
    let (fFix, surf) = (ProtocolFixture(), try ioSurface())
    for id: UInt64 in [1, 2] {
      let fEnc = wire().u64(.surfaceIndex, id).u64(.pixelWidth, 8).u64(.pixelHeight, 8)
      let port = MachSendRight(name: IOSurfaceCreateMachPort(surf))
      fFix.session.handle(try incoming(.frame, target: fFix.webView.id, major: 1, fEnc, port: port))
    }
    try fFix.feed(.frame)
    let fix = try makeConnected()
    defer { fix.session.tearDownConnection() }
    let (sess, view) = (fix.session, fix.webView)
    var nowNanos: UInt64 = 1_000_000_000_000
    func tick(_ add: UInt64) {
      nowNanos += add
      sess.freezeTick()
    }
    (sess.uptimeNanos, view.url, sess.freezeLines) = (
      { nowNanos }, URL(string: "https://example.com/secret/path?token=abc"), []
    )
    _ = try (view.setVisible(true), fix.feed(.presented, wire().u64(.sequence, 1)))
    view.renderer.forwardMouseEvent(try mouseEvt(.leftMouseDown, time: 50.5), location: .zero)
    let evtTime = fix.last(.inputMouse)?.double(.eventTime)
    tick(2_100_000_000)
    let line = try req(sess.freezeLines.last)
    nowNanos += 400_000_000
    _ = try (fix.feed(.presented, wire().u64(.sequence, 1)), sess.freezeTick())
    let recLine = sess.freezeLines.last
    tick(4 * sec)
    let timerLine = sess.freezeLines.last
    try fix.feed(
      .healthReport,
      wire().raw(.healthKind, OWLHealthKind.viewStall).string(.text, "kind=view-stall"))
    try fix.feed(
      .healthReport, wire().u64(.healthKind, 99).string(.text, String(repeating: "x", count: 5000)))
    let bigLen = sess.freezeLines.last?.count
    try fix.feed(.healthReport, wire().u64(.healthKind, 1))
    view.renderer.forwardMouseEvent(
      try mouseEvt(.leftMouseDown, time: Double(nowNanos) / 1e9 - 1.5), location: .zero)
    let (lateLine, stateOpen) = (sess.freezeLines.last, sess.freezeStateText(now: nowNanos))
    sess.outgoingTap = nil
    sess.channel?.invalidate()
    chk(
      pres1.isEmpty, ioMode, pres2 == [1], pop1.isEmpty, pop2 == [5], hidPop == 6, hidAgain == nil,
      remOK, host.mode == nil, host.rootLayer.sublayers?.count == 2,
      fFix.webView.statistics.framesPresented == 2, fFix.last(.frameAck)?.u64(.surfaceIndex) == 1,
      fFix.webView.lastError == .renderingUnavailable("A frame arrived without its surface."),
      evtTime == 50.5, line.hasPrefix("kind=client-stall view=\(view.id) stalled_ms=2100 line=1 "),
      line.contains("site=example.com"), !line.contains("secret"),
      recLine == "kind=client-recovered view=\(view.id) stalled_ms=2500 frames=2",
      timerLine?.hasPrefix("kind=client-timer-late ") == true,
      view.lastHostReport?.kindName == "view-stall", bigLen == 1010, sess.lastProtocolError != nil,
      lateLine?.contains("kind=client-input-late ") == true, stateOpen.contains(" recv_queue=0 "),
      bad(Err.channelFailed("The channel is closed."), try sess.post(.ping, target: 0)),
      sess.freezeStateText(now: nowNanos).contains(" recv_queue=-1 send_failures=1 "))
  }
  @Test func freezeRulesHealthFormatAndRendererTermination() throws {
    let due = [0, 1.9, 2, 10, 30, 60, 120].map { owl_stall_lines_due($0, 2) }
    var (episode, since) = (owl_stall_episode(), 100 * sec)
    for (atSec, start, act, exp) in [
      (102.0, since, UInt64(1), OWLStallAction.report), (110, since, 1, .none),
      (130, since, 2, .report), (131, 0, 0, .ended),
    ] {
      let res = owl_stall_advance(episode, UInt64(atSec * 1e9), start, 2, act, true)
      episode = res.episode
      #expect(res.action == exp)
    }
    var act = owl_view_activity()
    (act.visible, act.unanswered_input_nanos) = (true, 60 * sec)
    let visReason = owl_view_stall_since(act).reason
    act.visible = false
    let hidReason = owl_view_stall_since(act).reason
    act = owl_view_activity()
    (act.visible, act.steady_since_nanos, act.last_frame_nanos) = (true, 10 * sec, 14 * sec)
    let steadyNone = owl_view_stall_since(act).reason == .none
    let wantsProbe = owl_view_wants_frames_probe(act, 16 * sec)
    act.frames_stopped_after_nanos = 14 * sec
    let mKind = OWLMessageKind.inputMouse.rawValue
    let click = owl_input_class(mKind, OWLMouseKind.down.rawValue, 0, 0)
    let move = owl_input_class(mKind, OWLMouseKind.move.rawValue, 0, 0)
    var health = owl_view_health()
    (health.now_nanos, health.has_browser, health.visible) = (10_000_000_000, true, true)
    withUnsafeMutableBytes(of: &health.site) { bytes in
      let site = unsafe bytes.bindMemory(to: CChar.self)
      unsafe owl_site_copy(site.baseAddress, site.count, "example.com/secret?token=abc")
    }
    var (buf, small) = ([CChar](repeating: 0x7f, count: 640), [CChar](repeating: 0x7f, count: 32))
    let len = unsafe owl_view_health_format(&health, &buf, buf.count)
    let trunc = unsafe owl_view_health_format(&health, &small, small.count)
    let text = String(bytes: buf.prefix(len).map { UInt8(bitPattern: $0) }, encoding: .utf8)
    chk(
      due == [0, 0, 1, 2, 3, 4, 5], owl_stall_lines_due(.nan, 2) == 0, visReason == .input,
      hidReason == .inputWhileHidden, steadyNone, wantsProbe,
      owl_view_stall_since(act).reason == .framesStopped, click == .click,
      owl_input_expects_frame(.click), move == .move, !owl_input_expects_frame(.move),
      len < buf.count, buf[len] == 0, trunc == 31, small[31] == 0,
      text?.contains("site=example.com ") == true, text?.contains("secret") == false)
    let miss = "It could not be launched (error 2). The helper is missing."
    for (status, code, msg, exp) in [
      (Int64(0), Int64(256), "256", "It exited unexpectedly (exit code 1)."),
      (2, 11, "11", "It crashed (signal 11: an invalid memory access)."),
      (4, 2, "The helper is missing.", miss),
      (9, 7, "7", "It ended with unrecognised status 9 (code 7)."),
    ] {
      let fix = ProtocolFixture()
      try fix.feed(
        .rendererGone, wire().i64(.status, status).i64(.errorCode, code).string(.message, msg))
      #expect(fix.webView.lastError == .rendererTerminated(exp))
    }
  }
}
