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

private final class OnScreenWindow: NSWindow {
  override var occlusionState: NSWindow.OcclusionState { .visible }
}
private final class ShortcutWindow: NSWindow {
  var shortcuts = 0
  var onShortcut: (NSEvent) -> Void = { _ in }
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
  let draggingLocation = NSPoint(x: 10, y: 20)
  let draggedImageLocation = NSPoint.zero
  let draggingDestinationWindow: NSWindow? = nil
  let draggedImage: NSImage? = nil
  let draggingSource: Any? = nil
  let draggingSequenceNumber = 1
  var draggingFormation = NSDraggingFormation.none
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  let springLoadingHighlight = NSSpringLoadingHighlight.none
  init(pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }
  func slideDraggedImage(to screenPoint: NSPoint) {}
  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
    classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
  func resetSpringLoading() {}
}

@MainActor
private struct HostedSurface {
  let fix: ProtocolFixture
  let surface: WebSurfaceView
  let win: NSWindow
  let sink: SilentResponder
}

@MainActor
@Suite("Web surface, commands, input, layers, and freeze diagnostics", .serialized)
struct WebSurfaceTests {
  private let sec: UInt64 = 1_000_000_000
  private let box = CGRect(x: -60_000, y: -60_000, width: 400, height: 300)

  private func hosted(_ win: NSWindow? = nil) -> HostedSurface {
    SystemSideEffects.install()
    _ = NSApplication.shared
    let window =
      win ?? NSWindow(contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
    let fix = ProtocolFixture()
    let surface = WebSurfaceView(webView: fix.webView)
    let sink = SilentResponder()
    window.contentView = surface
    unsafe surface.nextResponder = sink
    fix.sent.removeAll()
    return HostedSurface(fix: fix, surface: surface, win: window, sink: sink)
  }

  private func keyEvt(
    _ chars: String = "a", code: UInt16 = 0, flags: NSEvent.ModifierFlags = [], win: NSWindow
  ) throws -> NSEvent {
    try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: win.windowNumber, context: nil, characters: chars,
        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
  }

  private func mouseEvt(_ type: NSEvent.EventType, time: TimeInterval = 0, win: NSWindow? = nil)
    throws -> NSEvent
  {
    try #require(
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: 5, y: 5), modifierFlags: [], timestamp: time,
        windowNumber: win?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
        pressure: 1))
  }

  private func installMenu(_ item: NSMenuItem, target: AnyObject?) -> () -> Void {
    item.target = target
    let (sub, holder, menu) = (
      NSMenu(title: "Edit"), NSMenuItem(title: "Edit", action: nil, keyEquivalent: ""), NSMenu()
    )
    sub.addItem(item)
    holder.submenu = sub
    menu.addItem(holder)
    let prev = NSApp.mainMenu
    NSApp.mainMenu = menu
    return { NSApp.mainMenu = prev }
  }

  private func ioSurface() throws -> IOSurfaceRef {
    let props: [CFString: Any] = [
      kIOSurfaceWidth: 4, kIOSurfaceHeight: 4, kIOSurfaceBytesPerElement: 4,
      kIOSurfacePixelFormat: 0x4247_5241,
    ]
    return try #require(IOSurfaceCreate(props as CFDictionary))
  }

  @Test func focusPointerKeyIMEDragAndEditingCommands() throws {
    let host = hosted()
    let (fix, surface, win) = (host.fix, host.surface, host.win)
    let view = fix.webView
    defer { win.contentView = nil }
    surface.setFrameSize(CGSize(width: 200, height: 100))
    let focused = win.makeFirstResponder(surface)
    #expect(view.size == CGSize(width: 200, height: 100) && focused && view.isFocused)
    surface.mouseDown(with: try mouseEvt(.leftMouseDown, win: win))
    surface.mouseUp(with: try mouseEvt(.leftMouseUp, win: win))
    surface.keyDown(with: try keyEvt(flags: .command, win: win))
    let mice = fix.sent.count { $0.kind == .inputMouse }
    #expect(mice == 2 && fix.sent.contains { $0.kind == .inputKey })
    let sel = wire().string(.text, "picked").i64(.rangeStart, 2).i64(.rangeEnd, 8)
    try fix.feed(.textSelectionChanged, sel)
    let rng = NSRange(location: 2, length: 6)
    let mirror = unsafe surface.attributedSubstring(forProposedRange: rng, actualRange: nil)
    #expect(surface.selectedRange() == rng && mirror?.string == "picked")
    let none = NSRange(location: NSNotFound, length: 0)
    surface.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
    #expect(surface.hasMarkedText() && fix.last(.imeSetComposition) != nil)
    surface.unmarkText()
    surface.insertText("か", replacementRange: none)
    #expect(fix.last(.imeCommitText) != nil)
    let board = NSPasteboard(name: NSPasteboard.Name("ai.omnigent.tests.\(UUID())"))
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("text", forType: .string)
    let info = FakeDragInfo(pasteboard: board)
    #expect(surface.draggingEntered(info) == .copy)
    try fix.feed(.dragCursor, wire().u64(.dragOperations, WebDragOperations.move.rawValue))
    let upd = surface.draggingUpdated(info)
    let drop = surface.performDragOperation(info)
    #expect(upd == .move && drop && fix.last(.dragDrop) != nil)
    fix.session.hostMinor = 0
    #expect(surface.draggingEntered(info).isEmpty)
    fix.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    for cmd in WebEditingCommand.allCases {
      #expect(owl_edit_command_is_known_in_c(cmd.wire.rawValue))
    }
    #expect(!owl_edit_command_is_known_in_c(0))
    let item = NSMenuItem(title: "copy:", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    let restore = installMenu(item, target: surface)
    defer { restore() }
    #expect(win.makeFirstResponder(nil) && !surface.validateUserInterfaceItem(item))
    #expect(win.makeFirstResponder(surface) && surface.validateUserInterfaceItem(item))
    fix.sent.removeAll()
    let cmdC = try keyEvt("c", code: 8, flags: .command, win: win)
    #expect(
      surface.performKeyEquivalent(with: cmdC) && fix.sent.allSatisfy { $0.kind == .inputKey })
    fix.sent.removeAll()
    let uhC = wire().u64(.nativeKeyCode, 8).u64(.modifiers, InputModifiers.command.rawValue)
      .u64(.character, 99).u64(.unmodifiedCharacter, 99)
    try fix.feed(.keyUnhandled, uhC)
    #expect(fix.sent.map(\.kind) == [.editCommand])
    #expect(fix.last(.editCommand)?.u64(.editCommand) == OWLEditCommand.copy.rawValue)
    fix.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR_EDITING) - 1
    fix.sent.removeAll()
    _ = NSApp.sendAction(#selector(NSText.copy(_:)), to: surface, from: nil)
    let blocked = if case .featureBlocked? = view.lastError { true } else { false }
    #expect(!surface.validateUserInterfaceItem(item) && blocked && fix.sent.isEmpty)
  }

  @Test func commandsVisibilityAgentInputUnhandledKeysAndLayerHost() throws {
    let fix = ProtocolFixture()
    let view = fix.session.profile(identifier: "l", persistence: .ephemeral).makeWebView()
    view.status = .creating
    fix.sent.removeAll()
    view.load(try #require(URL(string: "https://a.example/")))
    view.setZoomLevel(1)
    view.setFocused(true)
    #expect(fix.sent.isEmpty && view.navigationPendingCreation)
    try fix.feed(.viewCreated, target: view.id)
    let sentKinds = Set(fix.sent.map(\.kind))
    #expect(view.status == .live && sentKinds.isSuperset(of: [.navigate, .setZoom, .viewFocus]))
    fix.sent.removeAll()
    view.goBack()
    view.goForward()
    view.updateGeometry(size: CGSize(width: CGFloat.nan, height: -5), scale: 0, screenOrigin: .zero)
    try view.showDevTools()
    #expect(fix.sent.map(\.kind) == [.goBack, .goForward, .viewResize, .showDevTools])
    #expect(fix.last(.viewResize)?.double(.height) == 1)
    view.rendersOffscreen = true
    #expect(view.isVisible && fix.last(.viewVisibility)?.bool(.visible) == true)
    view.rendersOffscreen = false
    let onScr = OnScreenWindow(
      contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
    onScr.contentView = WebSurfaceView(webView: view)
    #expect(view.isVisible)
    onScr.contentView = nil
    #expect(!view.isVisible)
    let ren = fix.webView.renderer
    fix.sent.removeAll()
    try ren.agentClick(at: CGPoint(x: 3, y: 4), button: .right, clickCount: .min)
    try ren.agentInsertText("committed")
    #expect(fix.last(.imeCommitText)?.bool(.agentInput) == true)
    fix.session.hostMinor = 0
    fix.sent.removeAll()
    try ren.agentInsertText("a")
    #expect(fix.sent.allSatisfy { $0.kind == .inputKey })
    fix.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    fix.webView.status = .creating
    #expect(throws: WebLayerError.notReady) { try ren.agentMove(to: .zero) }
    fix.webView.close()
    #expect(throws: WebLayerError.viewClosed) { try ren.agentPress(.enter) }
    let sWin = ShortcutWindow(
      contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
    let sHost = hosted(sWin)
    sWin.onShortcut = { sHost.surface.keyDown(with: $0) }
    let cmdA = try keyEvt(flags: .command, win: sWin)
    let respOK = sWin.makeFirstResponder(sHost.surface)
    #expect(respOK && sHost.surface.performKeyEquivalent(with: cmdA))
    sHost.fix.sent.removeAll()
    let uhA = wire().u64(.nativeKeyCode, 0).u64(.modifiers, InputModifiers.command.rawValue)
      .u64(.character, 97).u64(.unmodifiedCharacter, 97)
    try sHost.fix.feed(.keyUnhandled, uhA)
    #expect(sWin.shortcuts == 1 && sHost.sink.keyDowns == 1 && sHost.fix.sent.isEmpty)
    sWin.contentView = nil
    let plain = hosted()
    defer { plain.win.contentView = nil }
    let target = MenuActionRecorder()
    let globe = GlobeMenuItem(
      title: "C", action: #selector(MenuActionRecorder.act), keyEquivalent: "c")
    globe.keyEquivalentModifierMask = [.control]
    let restore = installMenu(globe, target: target)
    defer { restore() }
    let ctrlFn = InputTranslator.modifiers([.control, .function]).rawValue
    func checkGlobe(_ flags: NSEvent.ModifierFlags, _ mods: UInt64, _ runs: Int) throws {
      plain.fix.webView.renderer.forwardKeyEvent(
        try keyEvt("c", code: 8, flags: flags, win: plain.win))
      let uhK = wire().u64(.nativeKeyCode, 8).u64(.modifiers, mods)
        .u64(.character, 99).u64(.unmodifiedCharacter, 99)
      try plain.fix.feed(.keyUnhandled, uhK)
      #expect(target.runs == runs && plain.sink.keyDowns == 1)
    }
    try checkGlobe(.control, InputModifiers.control.rawValue, 0)
    try checkGlobe([.control, .function], ctrlFn, 1)
    #expect(owl_input_event_time_in_c(499.5, 500, 0) == 499.5)
    #expect(owl_input_event_time_in_c(.nan, 500, 0) == 500)
    #expect(owl_input_event_time_in_c(100, 500, 400) == 400)
  }

  @Test func layerHostFreezeDiagnosticsRulesAndRendererTermination() throws {
    let host = LayerHost()
    func frame(_ id: UInt32, layer: OWLLayer = .page, vis: Bool = true) throws -> SurfaceFrame {
      SurfaceFrame(
        surface: try ioSurface(), surfaceID: id, layer: layer,
        pixelSize: CGSize(width: 800, height: 600), scale: 2, popupOrigin: .zero, popupVisible: vis)
    }
    let pres1 = host.present(try frame(1))
    let pres2 = host.present(try frame(2))
    let pop1 = host.present(try frame(5, layer: .popup))
    let pop2 = host.present(try frame(6, layer: .popup, vis: false))
    #expect(pres1.isEmpty && host.mode == .ioSurface && pres2 == [1] && pop1.isEmpty && pop2 == [5])
    #expect(host.setPopupVisible(false) == 6 && host.setPopupVisible(false) == nil)
    try host.attachRemoteContext(.max)
    #expect(host.mode == .remoteLayer && host.rootLayer.sublayers?.count == 3)
    host.reset()
    #expect(host.mode == nil && host.rootLayer.sublayers?.count == 2)
    let fFix = ProtocolFixture()
    let surf = try ioSurface()
    for id: UInt64 in [1, 2] {
      let fEnc = wire().u64(.surfaceIndex, id).u64(.pixelWidth, 8).u64(.pixelHeight, 8)
      let port = MachSendRight(name: IOSurfaceCreateMachPort(surf))
      fFix.session.handle(try incoming(.frame, target: fFix.webView.id, major: 1, fEnc, port: port))
    }
    try fFix.feed(.frame)
    let ackIdx = fFix.last(.frameAck)?.u64(.surfaceIndex)
    #expect(fFix.webView.statistics.framesPresented == 2 && ackIdx == 1)
    #expect(fFix.webView.lastError == .renderingUnavailable("A frame arrived without its surface."))
    let fix = ProtocolFixture()
    let sess = fix.session
    let view = fix.webView
    var nowNanos: UInt64 = 1_000_000_000_000
    sess.uptimeNanos = { nowNanos }
    view.url = URL(string: "https://example.com/secret/path?token=abc")
    view.setVisible(true)
    sess.freezeLines.removeAll()
    try fix.feed(.presented, wire().u64(.sequence, 1))
    view.renderer.forwardMouseEvent(try mouseEvt(.leftMouseDown, time: 50.5), location: .zero)
    #expect(fix.last(.inputMouse)?.double(.eventTime) == 50.5)
    nowNanos += 2_100_000_000
    sess.freezeTick()
    let line = try #require(sess.freezeLines.last)
    #expect(line.hasPrefix("kind=client-stall view=\(view.id) stalled_ms=2100 line=1 "))
    #expect(line.contains("site=example.com") && !line.contains("secret"))
    nowNanos += 400_000_000
    try fix.feed(.presented, wire().u64(.sequence, 1))
    sess.freezeTick()
    let recLine = "kind=client-recovered view=\(view.id) stalled_ms=2500 frames=2"
    #expect(sess.freezeLines.last == recLine)
    nowNanos += 4 * sec
    sess.freezeTick()
    #expect(sess.freezeLines.last?.hasPrefix("kind=client-timer-late ") == true)
    let hEnc = wire().u64(.healthKind, OWLHealthKind.viewStall.rawValue).string(
      .text, "kind=view-stall")
    try fix.feed(.healthReport, hEnc)
    let big = wire().u64(.healthKind, 99).string(.text, String(repeating: "x", count: 5000))
    try fix.feed(.healthReport, big)
    #expect(view.lastHostReport?.kindName == "view-stall" && sess.freezeLines.last?.count == 1010)
    try fix.feed(.healthReport, wire().u64(.healthKind, 1))
    #expect(sess.lastProtocolError != nil)
    let lateEvtM = try mouseEvt(.leftMouseDown, time: Double(nowNanos) / 1e9 - 1.5)
    view.renderer.forwardMouseEvent(lateEvtM, location: .zero)
    #expect(sess.freezeLines.last?.contains("kind=client-input-late ") == true)
    let channel = try HostChannel.listen(serviceName: "ai.omnigent.owl.test.\(UUID())")
    try channel.adoptPeer(try makeSendRight().0)
    sess.channel = channel
    defer { sess.tearDownConnection() }
    #expect(sess.freezeStateText(now: nowNanos).contains(" recv_queue=0 "))
    sess.outgoingTap = nil
    channel.invalidate()
    #expect(throws: WebLayerError.channelFailed("The channel is closed.")) {
      try sess.post(.ping, target: 0)
    }
    #expect(sess.freezeStateText(now: nowNanos).contains(" recv_queue=-1 send_failures=1 "))
  }

  @Test func freezeRulesHealthFormatAndRendererTermination() throws {
    let due = [0, 1.9, 2, 10, 30, 60, 120].map { owl_stall_lines_due($0, 2) }
    #expect(due == [0, 0, 1, 2, 3, 4, 5] && owl_stall_lines_due(.nan, 2) == 0)
    var episode = owl_stall_episode()
    let since = 100 * sec
    func step(_ atSec: Double, _ start: UInt64, _ act: UInt64, _ exp: OWLStallAction) {
      let res = owl_stall_advance(episode, UInt64(atSec * 1e9), start, 2, act, true)
      episode = res.episode
      #expect(res.action == exp)
    }
    step(102, since, 1, .report)
    step(110, since, 1, .none)
    step(130, since, 2, .report)
    step(131, 0, 0, .ended)
    var act = owl_view_activity()
    act.visible = true
    act.unanswered_input_nanos = 60 * sec
    let visReason = owl_view_stall_since(act).reason
    act.visible = false
    let hidReason = owl_view_stall_since(act).reason
    act = owl_view_activity()
    act.visible = true
    act.steady_since_nanos = 10 * sec
    act.last_frame_nanos = 14 * sec
    let steadyNone = owl_view_stall_since(act).reason == .none
    let wantsProbe = owl_view_wants_frames_probe(act, 16 * sec)
    act.frames_stopped_after_nanos = 14 * sec
    #expect(
      visReason == .input && hidReason == .inputWhileHidden && steadyNone && wantsProbe
        && owl_view_stall_since(act).reason == .framesStopped)
    let mKind = OWLMessageKind.inputMouse.rawValue
    let click = owl_input_class(mKind, OWLMouseKind.down.rawValue, 0, 0)
    let move = owl_input_class(mKind, OWLMouseKind.move.rawValue, 0, 0)
    #expect(
      click == .click && owl_input_expects_frame(.click) && move == .move
        && !owl_input_expects_frame(.move))
    var health = owl_view_health()
    health.now_nanos = 10_000_000_000
    health.has_browser = true
    health.visible = true
    withUnsafeMutableBytes(of: &health.site) { bytes in
      let site = unsafe bytes.bindMemory(to: CChar.self)
      unsafe owl_site_copy(site.baseAddress, site.count, "example.com/secret?token=abc")
    }
    var buf = [CChar](repeating: 0x7f, count: 640)
    let len = unsafe owl_view_health_format(&health, &buf, buf.count)
    let text = String(bytes: buf.prefix(len).map { UInt8(bitPattern: $0) }, encoding: .utf8)
    var small = [CChar](repeating: 0x7f, count: 32)
    let trunc = unsafe owl_view_health_format(&health, &small, small.count)
    #expect(len < buf.count && buf[len] == 0 && trunc == 31 && small[31] == 0)
    #expect(text?.contains("site=example.com ") == true && text?.contains("secret") == false)
    func checkTerm(_ status: Int64, _ code: Int64, _ msg: String, _ exp: String) throws {
      let fix = ProtocolFixture()
      let enc = wire().i64(.status, status).i64(.errorCode, code).string(.message, msg)
      try fix.feed(.rendererGone, enc)
      #expect(fix.webView.lastError == .rendererTerminated(exp))
    }
    try checkTerm(0, 256, "256", "It exited unexpectedly (exit code 1).")
    try checkTerm(2, 11, "11", "It crashed (signal 11: an invalid memory access).")
    try checkTerm(
      4, 2, "The helper is missing.", "It could not be launched (error 2). The helper is missing.")
    try checkTerm(9, 7, "7", "It ended with unrecognised status 9 (code 7).")
  }
}
