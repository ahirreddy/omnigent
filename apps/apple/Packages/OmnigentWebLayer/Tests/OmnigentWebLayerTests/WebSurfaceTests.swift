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

private typealias Err = WebLayerError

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

@Suite("Web surface, commands, input, layers, and freeze diagnostics", .serialized)
struct WebSurfaceTests {
  private let sec: UInt64 = 1_000_000_000
  private let box = CGRect(x: -60_000, y: -60_000, width: 400, height: 300)
  private func mkWin<Win: NSWindow>(_ type: Win.Type = Win.self) -> Win {
    Win(contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
  }
  private func hosted(_ win: NSWindow? = nil) -> (
    ProtocolFixture, WebSurfaceView, NSWindow, SilentResponder
  ) {
    SystemSideEffects.install()
    _ = NSApplication.shared
    let (window, fix, sink) = (win ?? mkWin(), ProtocolFixture(), SilentResponder())
    let surface = WebSurfaceView(webView: fix.webView)
    window.contentView = surface
    unsafe surface.nextResponder = sink
    fix.sent = []
    return (fix, surface, window, sink)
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
  private func uhKey(_ code: UInt64, _ mods: UInt64, _ char: UInt64) -> WireEncoder {
    wire().u64(.nativeKeyCode, code).u64(.modifiers, mods).u64(.character, char)
      .u64(.unmodifiedCharacter, char)
  }
  private func installMenu(_ item: NSMenuItem, target: AnyObject?) -> () -> Void {
    let (sub, holder, menu, prev) = (
      NSMenu(title: "Edit"), NSMenuItem(title: "Edit", action: nil, keyEquivalent: ""), NSMenu(),
      NSApp.mainMenu
    )
    (item.target, holder.submenu) = (target, sub)
    sub.addItem(item)
    menu.addItem(holder)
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
    let (fix, surface, win, _) = hosted()
    let view = fix.webView
    defer { win.contentView = nil }
    surface.setFrameSize(CGSize(width: 200, height: 100))
    let focused = win.makeFirstResponder(surface)
    #expect(view.size == CGSize(width: 200, height: 100) && focused && view.isFocused)
    surface.mouseDown(with: try mouseEvt(.leftMouseDown, win: win))
    surface.mouseUp(with: try mouseEvt(.leftMouseUp, win: win))
    surface.keyDown(with: try keyEvt(flags: .command, win: win))
    #expect(fix.sent.count { $0.kind == .inputMouse } == 2 && fix.last(.inputKey) != nil)
    let sel = wire().string(.text, "picked").i64(.rangeStart, 2).i64(.rangeEnd, 8)
    try fix.feed(.textSelectionChanged, sel)
    let mirror = unsafe surface.attributedSubstring(forProposedRange: rng(2, 6), actualRange: nil)
    #expect(surface.selectedRange() == rng(2, 6) && mirror?.string == "picked")
    let none = rng(NSNotFound, 0)
    surface.setMarkedText("か", selectedRange: rng(1, 0), replacementRange: none)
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
    try fix.feed(.dragCursor, wire().raw(.dragOperations, WebDragOperations.move))
    let (upd, drop) = (surface.draggingUpdated(info), surface.performDragOperation(info))
    #expect(upd == .move && drop && fix.last(.dragDrop) != nil)
    fix.session.hostMinor = 0
    #expect(surface.draggingEntered(info).isEmpty)
    fix.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    let allKnown = WebEditingCommand.allCases.allSatisfy {
      owl_edit_command_is_known_in_c($0.wire.rawValue)
    }
    #expect(allKnown && !owl_edit_command_is_known_in_c(0))
    let item = NSMenuItem(title: "copy:", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    let restore = installMenu(item, target: surface)
    defer { restore() }
    #expect(win.makeFirstResponder(nil) && !surface.validateUserInterfaceItem(item))
    #expect(win.makeFirstResponder(surface) && surface.validateUserInterfaceItem(item))
    fix.sent = []
    let cmdC = try keyEvt("c", code: 8, flags: .command, win: win)
    let keyOK = surface.performKeyEquivalent(with: cmdC)
    #expect(keyOK && fix.sent.allSatisfy { $0.kind == .inputKey })
    fix.sent = []
    try fix.feed(.keyUnhandled, uhKey(8, InputModifiers.command.rawValue, 99))
    let copyCmd = fix.has(.editCommand, .editCommand, OWLEditCommand.copy)
    #expect(fix.sent.map(\.kind) == [.editCommand] && copyCmd)
    (fix.session.hostMinor, fix.sent) = (UInt64(OWL_PROTOCOL_MINOR_EDITING) - 1, [])
    _ = NSApp.sendAction(#selector(NSText.copy(_:)), to: surface, from: nil)
    let blocked = view.lastError.map(tag) == "featureBlocked"
    #expect(!surface.validateUserInterfaceItem(item) && blocked && fix.sent.isEmpty)
  }
  @Test func commandsVisibilityAgentInputUnhandledKeysAndLayerHost() throws {
    let fix = ProtocolFixture()
    let view = fix.session.profile(identifier: "l", persistence: .ephemeral).makeWebView()
    (view.status, fix.sent) = (.creating, [])
    view.load(try #require(URL(string: "https://a.example/")))
    view.setZoomLevel(1)
    view.setFocused(true)
    #expect(fix.sent.isEmpty && view.navigationPendingCreation)
    try fix.feed(.viewCreated, target: view.id)
    let created = Set(fix.sent.map(\.kind))
    #expect(view.status == .live && created.isSuperset(of: [.navigate, .setZoom, .viewFocus]))
    fix.sent = []
    view.goBack()
    view.goForward()
    view.updateGeometry(size: CGSize(width: CGFloat.nan, height: -5), scale: 0, screenOrigin: .zero)
    try view.showDevTools()
    #expect(fix.sent.map(\.kind) == [.goBack, .goForward, .viewResize, .showDevTools])
    #expect(fix.last(.viewResize)?.double(.height) == 1)
    view.rendersOffscreen = true
    #expect(view.isVisible && fix.last(.viewVisibility)?.bool(.visible) == true)
    view.rendersOffscreen = false
    let onScr = mkWin(OnScreenWindow.self)
    onScr.contentView = WebSurfaceView(webView: view)
    #expect(view.isVisible)
    onScr.contentView = nil
    #expect(!view.isVisible)
    let ren = fix.webView.renderer
    fix.sent = []
    try ren.agentClick(at: CGPoint(x: 3, y: 4), button: .right, clickCount: .min)
    try ren.agentInsertText("committed")
    #expect(fix.last(.imeCommitText)?.bool(.agentInput) == true)
    (fix.session.hostMinor, fix.sent) = (0, [])
    try ren.agentInsertText("a")
    #expect(fix.sent.allSatisfy { $0.kind == .inputKey })
    (fix.session.hostMinor, fix.webView.status) = (UInt64(OWL_PROTOCOL_MINOR), .creating)
    #expect(throws: Err.notReady) { try ren.agentMove(to: .zero) }
    fix.webView.close()
    #expect(throws: Err.viewClosed) { try ren.agentPress(.enter) }
    let sWin = mkWin(ShortcutWindow.self)
    let (sFix, sSurf, _, sSink) = hosted(sWin)
    sWin.onShortcut = { sSurf.keyDown(with: $0) }
    let cmdA = try keyEvt(flags: .command, win: sWin)
    #expect(sWin.makeFirstResponder(sSurf) && sSurf.performKeyEquivalent(with: cmdA))
    sFix.sent = []
    try sFix.feed(.keyUnhandled, uhKey(0, InputModifiers.command.rawValue, 97))
    #expect(sWin.shortcuts == 1 && sSink.keyDowns == 1 && sFix.sent.isEmpty)
    sWin.contentView = nil
    let ((pFix, _, pWin, pSink), target) = (hosted(), MenuActionRecorder())
    defer { pWin.contentView = nil }
    let actSel = #selector(MenuActionRecorder.act)
    let globe = GlobeMenuItem(title: "C", action: actSel, keyEquivalent: "c")
    globe.keyEquivalentModifierMask = [.control]
    let restore = installMenu(globe, target: target)
    defer { restore() }
    let ctrlFn = InputTranslator.modifiers([.control, .function]).rawValue
    for (flags, mods, runs): (NSEvent.ModifierFlags, UInt64, Int) in [
      (.control, InputModifiers.control.rawValue, 0), ([.control, .function], ctrlFn, 1),
    ] {
      let evt = try keyEvt("c", code: 8, flags: flags, win: pWin)
      pFix.webView.renderer.forwardKeyEvent(evt)
      try pFix.feed(.keyUnhandled, uhKey(8, mods, 99))
      #expect(target.runs == runs && pSink.keyDowns == 1)
    }
    let tOk = owl_input_event_time_in_c(499.5, 500, 0) == 499.5
    let tNan = owl_input_event_time_in_c(.nan, 500, 0) == 500
    #expect(tOk && tNan && owl_input_event_time_in_c(100, 500, 400) == 400)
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
    #expect(pres1.isEmpty && host.mode == .ioSurface && pres2 == [1] && pop1.isEmpty && pop2 == [5])
    #expect(host.setPopupVisible(false) == 6 && host.setPopupVisible(false) == nil)
    try host.attachRemoteContext(.max)
    #expect(host.mode == .remoteLayer && host.rootLayer.sublayers?.count == 3)
    host.reset()
    #expect(host.mode == nil && host.rootLayer.sublayers?.count == 2)
    let (fFix, surf) = (ProtocolFixture(), try ioSurface())
    for id: UInt64 in [1, 2] {
      let fEnc = wire().u64(.surfaceIndex, id).u64(.pixelWidth, 8).u64(.pixelHeight, 8)
      let port = MachSendRight(name: IOSurfaceCreateMachPort(surf))
      fFix.session.handle(try incoming(.frame, target: fFix.webView.id, major: 1, fEnc, port: port))
    }
    try fFix.feed(.frame)
    let ack = fFix.last(.frameAck)?.u64(.surfaceIndex)
    #expect(fFix.webView.statistics.framesPresented == 2 && ack == 1)
    #expect(fFix.webView.lastError == .renderingUnavailable("A frame arrived without its surface."))
    let fix = try makeConnected()
    defer { fix.session.tearDownConnection() }
    let (sess, view) = (fix.session, fix.webView)
    var nowNanos: UInt64 = 1_000_000_000_000
    func tick(_ add: UInt64) {
      nowNanos += add
      sess.freezeTick()
    }
    sess.uptimeNanos = { nowNanos }
    view.url = URL(string: "https://example.com/secret/path?token=abc")
    view.setVisible(true)
    sess.freezeLines = []
    try fix.feed(.presented, wire().u64(.sequence, 1))
    view.renderer.forwardMouseEvent(try mouseEvt(.leftMouseDown, time: 50.5), location: .zero)
    #expect(fix.last(.inputMouse)?.double(.eventTime) == 50.5)
    tick(2_100_000_000)
    let line = try #require(sess.freezeLines.last)
    #expect(line.hasPrefix("kind=client-stall view=\(view.id) stalled_ms=2100 line=1 "))
    #expect(line.contains("site=example.com") && !line.contains("secret"))
    nowNanos += 400_000_000
    try fix.feed(.presented, wire().u64(.sequence, 1))
    sess.freezeTick()
    let rec = "kind=client-recovered view=\(view.id) stalled_ms=2500 frames=2"
    #expect(sess.freezeLines.last == rec)
    tick(4 * sec)
    #expect(sess.freezeLines.last?.hasPrefix("kind=client-timer-late ") == true)
    let hEnc = wire().raw(.healthKind, OWLHealthKind.viewStall).string(.text, "kind=view-stall")
    try fix.feed(.healthReport, hEnc)
    let big = wire().u64(.healthKind, 99).string(.text, String(repeating: "x", count: 5000))
    try fix.feed(.healthReport, big)
    #expect(view.lastHostReport?.kindName == "view-stall" && sess.freezeLines.last?.count == 1010)
    try fix.feed(.healthReport, wire().u64(.healthKind, 1))
    #expect(sess.lastProtocolError != nil)
    let late = try mouseEvt(.leftMouseDown, time: Double(nowNanos) / 1e9 - 1.5)
    view.renderer.forwardMouseEvent(late, location: .zero)
    #expect(sess.freezeLines.last?.contains("kind=client-input-late ") == true)
    #expect(sess.freezeStateText(now: nowNanos).contains(" recv_queue=0 "))
    sess.outgoingTap = nil
    sess.channel?.invalidate()
    #expect(throws: Err.channelFailed("The channel is closed.")) { try sess.post(.ping, target: 0) }
    #expect(sess.freezeStateText(now: nowNanos).contains(" recv_queue=-1 send_failures=1 "))
  }
  @Test func freezeRulesHealthFormatAndRendererTermination() throws {
    let due = [0, 1.9, 2, 10, 30, 60, 120].map { owl_stall_lines_due($0, 2) }
    #expect(due == [0, 0, 1, 2, 3, 4, 5] && owl_stall_lines_due(.nan, 2) == 0)
    var (episode, since) = (owl_stall_episode(), 100 * sec)
    for (atSec, start, act, exp): (Double, UInt64, UInt64, OWLStallAction) in [
      (102, since, 1, .report), (110, since, 1, .none), (130, since, 2, .report),
      (131, 0, 0, .ended),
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
    #expect(visReason == .input && hidReason == .inputWhileHidden && steadyNone && wantsProbe)
    #expect(owl_view_stall_since(act).reason == .framesStopped)
    let mKind = OWLMessageKind.inputMouse.rawValue
    let click = owl_input_class(mKind, OWLMouseKind.down.rawValue, 0, 0)
    let move = owl_input_class(mKind, OWLMouseKind.move.rawValue, 0, 0)
    #expect(click == .click && owl_input_expects_frame(.click) && move == .move)
    #expect(!owl_input_expects_frame(.move))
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
    #expect(len < buf.count && buf[len] == 0 && trunc == 31 && small[31] == 0)
    #expect(text?.contains("site=example.com ") == true && text?.contains("secret") == false)
    let miss = "It could not be launched (error 2). The helper is missing."
    for (status, code, msg, exp): (Int64, Int64, String, String) in [
      (0, 256, "256", "It exited unexpectedly (exit code 1)."),
      (2, 11, "11", "It crashed (signal 11: an invalid memory access)."),
      (4, 2, "The helper is missing.", miss),
      (9, 7, "7", "It ended with unrecognised status 9 (code 7)."),
    ] {
      let fix = ProtocolFixture()
      let enc = wire().i64(.status, status).i64(.errorCode, code).string(.message, msg)
      try fix.feed(.rendererGone, enc)
      #expect(fix.webView.lastError == .rendererTerminated(exp))
    }
  }
}
