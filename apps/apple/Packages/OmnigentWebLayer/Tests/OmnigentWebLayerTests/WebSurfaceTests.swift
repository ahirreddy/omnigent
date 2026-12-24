import AppKit
import Foundation
import OWLProtocol
import OWLProtocolCallers
import OmnigentInput
import OmnigentViewTesting
import Testing

@testable import OmnigentWebLayer

/// Hosts views in a never-shown window for offscreen behavioral tests.
@MainActor
enum Offscreen {
  static func window(size: CGSize = CGSize(width: 400, height: 300)) -> NSWindow {
    SystemSideEffects.install()
    _ = NSApplication.shared
    return NSWindow(
      contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
  }

  static func keyEvent(
    _ type: NSEvent.EventType = .keyDown, characters: String = "a", keyCode: UInt16 = 0,
    flags: NSEvent.ModifierFlags = [], window: NSWindow? = nil
  ) throws -> NSEvent {
    let event = NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: flags, timestamp: 0,
      windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
    guard let event else { throw WebLayerError.invalidArgument("NSEvent was refused") }
    return event
  }

  static func mouseEvent(_ type: NSEvent.EventType, window: NSWindow? = nil) throws -> NSEvent {
    let event = NSEvent.mouseEvent(
      with: type, location: CGPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0,
      windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
      pressure: 1)
    guard let event else { throw WebLayerError.invalidArgument("NSEvent was refused") }
    return event
  }
}

/// Ends a responder chain without beeping.
final class SilentResponder: NSResponder {
  var keyDowns = 0
  override func keyDown(with event: NSEvent) { keyDowns += 1 }
  override func keyUp(with event: NSEvent) {}
  override func noResponder(for eventSelector: Selector) {}
}

/// A page surface in a far-offscreen window with a silent responder behind it.
@MainActor
struct HostedSurface {
  let fixture = ProtocolFixture()
  let surface: WebSurfaceView
  let window: NSWindow
  let sink = SilentResponder()

  init(window: NSWindow = Offscreen.window()) {
    self.window = window
    window.setFrameOrigin(CGPoint(x: -60_000, y: -60_000))
    surface = WebSurfaceView(webView: fixture.webView)
    window.contentView = surface
    unsafe surface.nextResponder = sink
    fixture.sent.removeAll()
  }
}

final class FakeDragInfo: NSObject, NSDraggingInfo {
  let draggingPasteboard: NSPasteboard
  var draggingSourceOperationMask: NSDragOperation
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

  init(pasteboard: NSPasteboard, operations: NSDragOperation = [.copy, .move]) {
    draggingPasteboard = pasteboard
    draggingSourceOperationMask = operations
  }

  func slideDraggedImage(to screenPoint: NSPoint) {}
  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
    classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
  func resetSpringLoading() {}
}

private final class RecordingDragSurface: WebSurfaceView {
  var startedItems: [NSDraggingItem] = []

  override func beginDraggingSession(
    with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource
  ) -> NSDraggingSession {
    startedItems = items
    return NSDraggingSession()
  }
}

@MainActor
@Suite("Web surface behavior and editing", .serialized)
struct WebSurfaceTests {
  @Test("Focus, geometry, pointer/key forwarding, and NSTextInputClient composition")
  func focusPointerKeyAndIME() throws {
    let host = HostedSurface()
    let (fixture, surface, window) = (host.fixture, host.surface, host.window)
    defer { window.contentView = nil }

    surface.setFrameSize(CGSize(width: 200, height: 100))
    #expect(fixture.webView.size == CGSize(width: 200, height: 100))
    #expect(window.makeFirstResponder(surface) && fixture.webView.isFocused)

    surface.mouseDown(with: try Offscreen.mouseEvent(.leftMouseDown, window: window))
    surface.mouseUp(with: try Offscreen.mouseEvent(.leftMouseUp, window: window))
    surface.keyDown(with: try Offscreen.keyEvent(flags: .command, window: window))
    #expect(fixture.sent.filter { $0.kind == .inputMouse }.count == 2)
    #expect(fixture.sent.contains { $0.kind == .inputKey })

    // NSTextInputClient mirrors selection and forwards IME composition/commit.
    try fixture.receive(
      .textSelectionChanged,
      WireEncoder().string(.text, "picked").i64(.rangeStart, 2).i64(.rangeEnd, 8))
    #expect(surface.selectedRange() == NSRange(location: 2, length: 6))
    let mirrored = unsafe surface.attributedSubstring(
      forProposedRange: NSRange(location: 2, length: 6), actualRange: nil)
    #expect(mirrored?.string == "picked")
    surface.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(surface.hasMarkedText() && fixture.last(.imeSetComposition) != nil)
    surface.unmarkText()
    surface.insertText("か", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(fixture.last(.imeCommitText) != nil)

    // Key equivalents go to the page first; unhandled ones fall back to responder chain.
    let shortcut = try Offscreen.keyEvent(flags: .command, window: window)
    #expect(surface.performKeyEquivalent(with: shortcut))
    try fixture.receive(
      .keyUnhandled,
      WireEncoder().u64(.nativeKeyCode, 0).u64(.modifiers, InputModifiers.command.rawValue))
    #expect(host.sink.keyDowns == 1)
  }

  @Test("Drag-and-drop bridges pasteboard data into the page and starts/ends page drags")
  func dragAndDropBridge() throws {
    let host = HostedSurface()
    let (fixture, surface, window) = (host.fixture, host.surface, host.window)
    defer { window.contentView = nil }

    let board = NSPasteboard(name: NSPasteboard.Name("ai.omnigent.tests.\(UUID())"))
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("text", forType: .string)
    board.setString("https://a.example/", forType: .URL)
    let info = FakeDragInfo(pasteboard: board)
    #expect(surface.draggingEntered(info) == .copy)
    try fixture.receive(
      .dragCursor, WireEncoder().u64(.dragOperations, WebDragOperations.move.rawValue))
    #expect(surface.draggingUpdated(info) == .move)
    #expect(surface.performDragOperation(info) && fixture.last(.dragDrop) != nil)

    fixture.session.hostMinor = 0
    #expect(surface.draggingEntered(info).isEmpty)

    let dragSurface = RecordingDragSurface(webView: fixture.webView)
    fixture.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR)
    dragSurface.lastMouseDown = try Offscreen.mouseEvent(.leftMouseDown)
    dragSurface.beginPageDrag(
      WebDragStart(data: WebDragData(text: "t"), operations: .copy, location: .zero, image: nil))
    #expect(dragSurface.startedItems.count == 1)
    dragSurface.draggingSession(NSDraggingSession(), endedAt: .zero, operation: .copy)
    #expect(dragSurface.pageDrag == nil && fixture.last(.dragSourceEnded) != nil)
  }

  @Test("Protocol 1.6 editing commands validate focus/host version and run after unhandled shortcuts")
  func editingCommandsAndShortcutFallback() throws {
    for command in WebEditingCommand.allCases {
      #expect(owl_edit_command_is_known_in_c(command.wire.rawValue))
    }
    #expect(!owl_edit_command_is_known_in_c(0) && !owl_edit_command_is_known_in_c(9))

    let host = HostedSurface()
    let (fixture, surface, window) = (host.fixture, host.surface, host.window)
    defer { window.contentView = nil }

    let copyItem = NSMenuItem(
      title: "copy:", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    copyItem.target = surface
    #expect(!surface.validateUserInterfaceItem(copyItem))
    #expect(window.makeFirstResponder(surface))
    #expect(surface.validateUserInterfaceItem(copyItem))

    let submenu = NSMenu(title: "Edit")
    submenu.addItem(copyItem)
    let holder = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    holder.submenu = submenu
    let menu = NSMenu()
    menu.addItem(holder)
    let previous = NSApp.mainMenu
    NSApp.mainMenu = menu
    defer { NSApp.mainMenu = previous }

    fixture.sent.removeAll()
    let cmdC = try Offscreen.keyEvent(characters: "c", keyCode: 8, flags: .command, window: window)
    #expect(surface.performKeyEquivalent(with: cmdC))
    #expect(fixture.sent.allSatisfy { $0.kind == .inputKey })

    fixture.sent.removeAll()
    try fixture.receive(
      .keyUnhandled,
      WireEncoder().u64(.nativeKeyCode, 8).u64(.modifiers, InputModifiers.command.rawValue)
        .u64(.character, 99).u64(.unmodifiedCharacter, 99))
    #expect(fixture.sent.map(\.kind) == [.editCommand])
    #expect(fixture.last(.editCommand)?.u64(.editCommand) == OWLEditCommand.copy.rawValue)

    // Older hosts disable editing commands and report featureBlocked if invoked directly.
    fixture.session.hostMinor = UInt64(OWL_PROTOCOL_MINOR_EDITING) - 1
    #expect(!surface.validateUserInterfaceItem(copyItem))
    fixture.sent.removeAll()
    _ = NSApp.sendAction(#selector(NSText.copy(_:)), to: surface, from: nil)
    #expect(fixture.sent.isEmpty)
    if case .featureBlocked? = fixture.webView.lastError {
    } else {
      Issue.record("expected featureBlocked")
    }
  }
}
