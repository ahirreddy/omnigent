import AppKit
import CoreGraphics
import Foundation
import IOSurface
import OWLProtocol
import OWLProtocolCallers
import OmnigentInput
import QuartzCore
import Testing

@testable import OmnigentWebLayer

private final class OnScreenWindow: NSWindow {
  override var occlusionState: NSWindow.OcclusionState { .visible }
}

private final class ShortcutWindow: NSWindow {
  var shortcuts = 0
  var shortcut: (NSEvent) -> Void = { _ in }

  init() {
    super.init(
      contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    shortcuts += 1
    shortcut(event)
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
  var ran: Bool { runs > 0 }
  @objc func act() { runs += 1 }
}

@MainActor
@Suite("View commands and agent input")
struct WebViewCommandTests {
  @Test("Commands queue until live, replay on viewCreated, and reload recovers crashed sessions")
  func commandLifecycleAndReplay() throws {
    let fixture = ProtocolFixture()
    let url = try #require(URL(string: "https://a.example/"))
    let view = fixture.session.profile(identifier: "l", persistence: .ephemeral).makeWebView()
    view.status = .creating
    fixture.sent.removeAll()
    view.load(url)
    view.setZoomLevel(1)
    view.setFocused(true)
    view.setAudioMuted(true)
    #expect(fixture.sent.isEmpty && view.navigationPendingCreation)

    try fixture.receive(.viewCreated, target: view.id, WireEncoder())
    let replayed = fixture.sent.map(\.kind)
    #expect(view.status == .live && !view.navigationPendingCreation)
    #expect(replayed.contains(.navigate) && replayed.contains(.setZoom))
    #expect(replayed.contains(.setAudioMuted) && replayed.contains(.viewFocus))

    // Live commands send immediately and deduplicate identical focus/visibility.
    fixture.sent.removeAll()
    view.goBack()
    view.goForward()
    view.reload()
    view.updateGeometry(size: CGSize(width: CGFloat.nan, height: -5), scale: 0, screenOrigin: .zero)
    try view.showDevTools()
    #expect(fixture.sent.map(\.kind) == [.goBack, .goForward, .reload, .viewResize, .showDevTools])
    #expect(fixture.last(.viewResize)?.double(.height) == 1)

    fixture.session.state = .crashed(.notReady)
    fixture.webView.status = .unavailable(.notReady)
    fixture.webView.reload()
    #expect(fixture.webView.status == .waitingForHost)
  }

  @Test("Views stay hidden until shown in a window or marked rendersOffscreen")
  func visibilityAndOffscreenRendering() throws {
    let fixture = ProtocolFixture()
    let view = fixture.session.profile(identifier: "hidden", persistence: .ephemeral).makeWebView()
    #expect(!view.isVisible && fixture.last(.viewCreate)?.bool(.visible, missing: true) == false)
    try fixture.receive(.viewCreated, target: view.id, WireEncoder())

    view.rendersOffscreen = true
    #expect(view.isVisible && fixture.last(.viewVisibility)?.bool(.visible) == true)
    view.rendersOffscreen = false
    #expect(!view.isVisible)

    _ = NSApplication.shared
    let window = OnScreenWindow(
      contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = WebSurfaceView(webView: view)
    #expect(view.isVisible)
    window.contentView = nil
    #expect(!view.isVisible)
  }

  @Test("Agent input enforces live state, falls back on old hosts, and clamps IME ranges")
  func agentInputAndIMERanges() throws {
    let fixture = ProtocolFixture()
    let renderer = fixture.webView.renderer
    try renderer.agentClick(at: CGPoint(x: 3, y: 4), button: .right, clickCount: .min)
    try renderer.agentType("a\n😀")
    try renderer.agentInsertText("committed")
    #expect(fixture.last(.imeCommitText)?.bool(.agentInput) == true)

    fixture.session.hostMinor = 0
    fixture.sent.removeAll()
    try renderer.agentInsertText("a")
    #expect(fixture.sent.allSatisfy { $0.kind == .inputKey })

    fixture.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    let huge = NSRange(location: Int.max, length: 5)
    renderer.setComposition("x", selectedRange: huge, replacementRange: huge)
    #expect(fixture.last(.imeSetComposition) != nil)

    fixture.webView.status = .creating
    #expect(throws: WebLayerError.notReady) { try renderer.agentMove(to: .zero) }
    fixture.webView.close()
    #expect(throws: WebLayerError.viewClosed) { try renderer.agentPress(.enter) }
  }
}

@MainActor
@Suite("Unhandled keys and event timestamps", .serialized)
struct UnhandledKeyAndTimestampTests {
  private func mainMenu(_ item: NSMenuItem, target: MenuActionRecorder) -> () -> Void {
    item.target = target
    let submenu = NSMenu(title: "Edit")
    submenu.addItem(item)
    let holder = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    holder.submenu = submenu
    let menu = NSMenu()
    menu.addItem(holder)
    let previous = NSApp.mainMenu
    NSApp.mainMenu = menu
    return { NSApp.mainMenu = previous }
  }

  @Test("Unhandled shortcuts route to window/menu without looping; plain/modifier keys stop")
  func unhandledKeyRouting() throws {
    let window = ShortcutWindow()
    let host = HostedSurface(window: window)
    window.shortcut = { event in host.surface.keyDown(with: event) }
    let cmdA = try Offscreen.keyEvent(flags: .command, window: window)
    #expect(window.makeFirstResponder(host.surface) && host.surface.performKeyEquivalent(with: cmdA))
    host.fixture.sent.removeAll()
    try host.fixture.receive(
      .keyUnhandled,
      WireEncoder().u64(.nativeKeyCode, 0).u64(.modifiers, InputModifiers.command.rawValue)
        .u64(.character, 97).u64(.unmodifiedCharacter, 97))
    #expect(window.shortcuts == 1 && host.sink.keyDowns == 1 && host.fixture.sent.isEmpty)
    window.contentView = nil

    // Plain typed character and lone modifier key must not trigger menu items.
    let plainHost = HostedSurface()
    defer { plainHost.window.contentView = nil }
    let target = MenuActionRecorder()
    let globeItem = GlobeMenuItem(
      title: "Center", action: #selector(MenuActionRecorder.act), keyEquivalent: "c")
    globeItem.keyEquivalentModifierMask = [.control]
    let restore = mainMenu(globeItem, target: target)
    defer { restore() }

    plainHost.fixture.webView.renderer.forwardKeyEvent(
      try Offscreen.keyEvent(characters: "e", keyCode: 14, window: plainHost.window))
    try plainHost.fixture.receive(
      .keyUnhandled, WireEncoder().u64(.nativeKeyCode, 14).u64(.character, 101))
    #expect(!target.ran && plainHost.sink.keyDowns == 0)

    // Control-C without Globe skips Globe item; with Globe (.function) runs it.
    plainHost.fixture.webView.renderer.forwardKeyEvent(
      try Offscreen.keyEvent(characters: "c", keyCode: 8, flags: .control, window: plainHost.window))
    try plainHost.fixture.receive(
      .keyUnhandled,
      WireEncoder().u64(.nativeKeyCode, 8).u64(.modifiers, InputModifiers.control.rawValue)
        .u64(.character, 99).u64(.unmodifiedCharacter, 99))
    #expect(!target.ran && plainHost.sink.keyDowns == 1)

    plainHost.fixture.webView.renderer.forwardKeyEvent(
      try Offscreen.keyEvent(
        characters: "c", keyCode: 8, flags: [.control, .function], window: plainHost.window))
    try plainHost.fixture.receive(
      .keyUnhandled,
      WireEncoder().u64(.nativeKeyCode, 8)
        .u64(.modifiers, InputTranslator.modifiers([.control, .function]).rawValue)
        .u64(.character, 99).u64(.unmodifiedCharacter, 99))
    #expect(target.runs == 1)
  }

  @Test("User events carry timestamps, agent/zero events omit them, and C clamping is monotonic")
  func inputEventTimestamps() throws {
    let fixture = ProtocolFixture()
    let click = try #require(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 50.5, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    fixture.webView.renderer.forwardMouseEvent(click, location: .zero)
    #expect(fixture.last(.inputMouse)?.double(.eventTime) == 50.5)

    fixture.sent.removeAll()
    try fixture.webView.renderer.agentClick(at: .zero)
    #expect(fixture.sent.allSatisfy { $0.fields.double(.eventTime) == nil })

    #expect(owl_input_event_time_in_c(499.5, 500.0, 0) == 499.5)
    #expect(owl_input_event_time_in_c(500.001, 500.0, 0) == 500.0)
    #expect(owl_input_event_time_in_c(.nan, 500.0, 0) == 500.0)
    #expect(owl_input_event_time_in_c(100.0, 500.0, 400.0) == 400.0)
  }
}

@MainActor
@Suite("Layer host")
struct LayerHostTests {
  private func surface() throws -> IOSurfaceRef {
    let properties: [CFString: Any] = [
      kIOSurfaceWidth: 4, kIOSurfaceHeight: 4, kIOSurfaceBytesPerElement: 4,
      kIOSurfacePixelFormat: 0x4247_5241,
    ]
    return try #require(IOSurfaceCreate(properties as CFDictionary))
  }

  private func frame(
    id: UInt32, layer: OWLLayer = .page, visible: Bool = true
  ) throws -> SurfaceFrame {
    SurfaceFrame(
      surface: try surface(), surfaceID: id, layer: layer, pixelSize: CGSize(width: 800, height: 600),
      scale: 2, popupOrigin: .zero, popupVisible: visible)
  }

  @Test("IOSurface replacement, popup visibility, remote contexts, and host frame ACKs")
  func surfacesRemoteContextsAndFrameAcks() throws {
    let host = LayerHost()
    #expect(host.present(try frame(id: 1)).isEmpty && host.mode == .ioSurface)
    #expect(host.present(try frame(id: 2)) == [1])
    #expect(host.present(try frame(id: 5, layer: .popup)).isEmpty)
    #expect(host.present(try frame(id: 6, layer: .popup, visible: false)) == [5])
    #expect(host.setPopupVisible(false) == 6 && host.setPopupVisible(false) == nil)
    host.reset()
    #expect(host.mode == nil)

    #expect(LayerHost.isRemoteLayerSupported)
    try host.attachRemoteContext(.max)
    #expect(host.mode == .remoteLayer && host.rootLayer.sublayers?.count == 3)
    host.reset()
    #expect(host.rootLayer.sublayers?.count == 2)

    let fixture = ProtocolFixture()
    let ioSurface = try surface()
    for id: UInt64 in [1, 2] {
      fixture.session.handle(
        IncomingMessage(
          kindValue: OWLMessageKind.frame.rawValue, request: 0, target: fixture.webView.id,
          protocolMajor: 1,
          fields: try WireDecoder(
            WireEncoder().u64(.surfaceIndex, id).u64(.pixelWidth, 8).u64(.pixelHeight, 8).bytes),
          port: MachSendRight(name: IOSurfaceCreateMachPort(ioSurface))))
    }
    #expect(fixture.webView.statistics.framesPresented == 2)
    #expect(fixture.last(.frameAck)?.u64(.surfaceIndex) == 1)

    try fixture.receive(.frame, WireEncoder())
    #expect(
      fixture.webView.lastError == .renderingUnavailable("A frame arrived without its surface."))
  }
}
