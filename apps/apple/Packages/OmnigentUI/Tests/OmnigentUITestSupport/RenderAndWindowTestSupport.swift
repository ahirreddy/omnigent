#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUIComponents

  /// Input a pointer or trackpad would cause, sent to a hosted view without moving the real pointer
  /// or starting a system drag.
  extension OffscreenWindow {
    /// Sends an event from a run loop of its own, as `OffscreenWindow` does for a click.
    func send(_ event: NSEvent, to window: NSWindow? = nil) {
      nonisolated(unsafe) let sent = event
      let target = window ?? activeWindow
      CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        MainActor.assumeIsolated { target.sendEvent(unsafe sent) }
        CFRunLoopStop(CFRunLoopGetMain())
      }
      _ = CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false)
    }

    /// Every view in the open popover, in depth-first order.
    var popoverViews: [NSView] {
      guard let root = popoverWindow?.contentView else { return [] }
      var found: [NSView] = []
      var pending = [root]
      while let view = pending.popLast() {
        found.append(view)
        pending.append(contentsOf: view.subviews.reversed())
      }
      return found
    }

    /// Clicks a point of the open popover's window with a real mouse down and up, as `click`
    /// does: a control that tracks the mouse inside its down sees the up, and any other gets it
    /// once the down returns, also when a busy main thread fired the up's timer first.
    func clickInPopover(at location: CGPoint) throws {
      guard let popover = popoverWindow else { throw OffscreenWindowError.notFound("popover") }
      func event(_ type: NSEvent.EventType, delay: TimeInterval) throws -> NSEvent {
        let made = NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime + delay,
          windowNumber: popover.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: 1)
        guard let made else { throw OffscreenWindowError.eventUnavailable }
        return made
      }
      let down = try event(.leftMouseDown, delay: 0)
      let mouseUp = try event(.leftMouseUp, delay: 0.03)
      popover.makeKey()
      press(down, releasedBy: mouseUp, in: popover) { false }
      // An up that tracking never took would end the next button's tracking early.
      NSApp.discardEvents(matching: .leftMouseUp, before: nil)
      settle(0.2)
    }

    /// Clicks the middle of a view in the open popover.
    func clickInPopover(_ view: NSView) throws {
      let frame = view.convert(view.bounds, to: nil)
      try clickInPopover(at: CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Presses at `start`, moves through to `end` and lets go, as a gesture sees a mouse drag.
    func dragGesture(from start: CGPoint, to end: CGPoint, steps: Int = 4) throws {
      let root = activeWindow.contentView ?? host
      func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
        let made = NSEvent.mouseEvent(
          with: type, location: root.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: activeWindow.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        guard let made else { throw OffscreenWindowError.eventUnavailable }
        return made
      }
      send(try event(.leftMouseDown, start))
      settle(0.02)
      for step in 1...steps {
        let fraction = CGFloat(step) / CGFloat(steps)
        let point = CGPoint(
          x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
        send(try event(.leftMouseDragged, point))
        settle(0.02)
      }
      send(try event(.leftMouseUp, end))
      settle()
    }
  }

  extension OffscreenWindow {
    /// The drop destinations under a point, innermost last.
    func dropDestinations(at point: CGPoint) -> [NSView] {
      let root = activeWindow.contentView ?? host
      return allViews.filter {
        !$0.registeredDraggedTypes.isEmpty && $0.convert($0.bounds, to: root).contains(point)
      }
    }

    /// Brings a drag carrying `text` over a point, as AppKit tells a destination it arrived.
    func dragEnters(_ text: String, at point: CGPoint) throws -> (NSView, DraggingInfoStub) {
      guard let destination = dropDestinations(at: point).last else {
        throw OffscreenWindowError.notFound("a drop destination")
      }
      let root = activeWindow.contentView ?? host
      let info = DraggingInfoStub(
        window: window, location: root.convert(point, to: nil), string: text)
      _ = destination.draggingEntered(info)
      settle(0.02)
      // Native sidebar cells accept on entry. NSView's default update requires a real drag session.
      if !(destination is MacSidebarProjectCell || destination is MacSidebarSessionCell
        || destination is MacSidebarHeadingCell)
      {
        _ = destination.draggingUpdated(info)
      }
      settle(0.02)
      return (destination, info)
    }

    /// Lets the drag go and waits for what it delivers.
    func dragDrops(_ arrival: (NSView, DraggingInfoStub)) async throws {
      let (destination, info) = arrival
      _ = destination.prepareForDragOperation(info)
      _ = destination.performDragOperation(info)
      try await letTasksRun(passes: 12)
      destination.concludeDragOperation(info)
      try await letTasksRun()
    }

    /// Drags `text` onto a point and lets go.
    func drop(_ text: String, at point: CGPoint) async throws {
      try await dragDrops(try dragEnters(text, at: point))
    }

    /// Tells a scroll view's observers a user scroll began or ended, as a trackpad gesture does.
    func liveScroll(_ scrollView: NSScrollView, began: Bool) {
      let name =
        began
        ? NSScrollView.willStartLiveScrollNotification : NSScrollView.didEndLiveScrollNotification
      NotificationCenter.default.post(name: name, object: scrollView)
      settle(0.03)
    }
  }

  /// A drag in progress as a drop destination is asked about it, with no drag session behind it.
  @MainActor
  final class DraggingInfoStub: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard: NSPasteboard
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(window: NSWindow?, location: NSPoint, string: String) {
      draggingDestinationWindow = window
      draggingLocation = location
      draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("DraggingInfoStub-\(UUID())"))
      draggingPasteboard.clearContents()
      draggingPasteboard.setString(string, forType: .string)
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}

    func enumerateDraggingItems(
      options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
      classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
      using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}

    func resetSpringLoading() {}
  }

  extension OffscreenWindow {
    /// The menu-style pickers and menus, in view order.
    var pickers: [NSPopUpButton] { allViews.compactMap { $0 as? NSPopUpButton } }

    /// Picks an item in the picker.
    func pick(_ title: String, in picker: NSView) throws {
      try choose(title, in: try openMenu(picker))
    }
  }

  extension OffscreenWindow {
    /// The popover this window opened. Events don't reach it, but what it shows can be read.
    var popoverWindow: NSWindow? {
      NSApp.windows.first { candidate in
        candidate.isVisible && String(describing: Swift.type(of: candidate)).contains("Popover")
          && candidate.parent == window
      }
    }
  }

  extension OffscreenWindow {
    /// Whether any text on screen contains this, for long lines.
    func shows(containing text: String) throws -> Bool {
      try shownText().contains { $0.contains(text) }
    }
  }

  /// Values a server or a corrupted store could send, which no parser or text view should crash on.
  nonisolated enum HostileData {
    static let unbroken = String(repeating: "W", count: 10_000)
    static let bidirectional =
      "\u{202E}مرحبا بالعالم שלום עולם 👩‍👩‍👧‍👦🏳️‍🌈 e\u{0301}\u{0327}\u{0323} Z\u{0334}\u{0335}\u{0336}"
    static let controlCharacters = "first line\nsecond\tline\r\n\n\t\ttail\u{0}end"
    static let samples = ["", bidirectional, controlCharacters, unbroken]
  }

  /// Builds TextKit message documents and reads their attributes.
  @MainActor
  enum MessageTextFixture {
    static let ramp = TypeRamp(body: TypeRamp.defaultBody)

    static var style: MessageTextStyle {
      MessageTextStyle(environment: NativeViewContext(), code: MessageCodeFont())
    }

    /// The document for all of `markdown`, as one text run.
    static func document(_ markdown: String) -> MessageTextDocument {
      var builder = MessageTextBuilder(palette: MessageTextPalette(style))
      return builder.document(MarkdownParser.parse(markdown))
    }

    /// Where `word` starts in `text`, after the first `after` when given.
    static func offset(of word: String, in text: NSAttributedString, after: String? = nil) -> Int {
      let string = text.string
      var start = string.startIndex
      if let after, let found = string.range(of: after) { start = found.upperBound }
      guard let found = string.range(of: word, range: start..<string.endIndex) else { return -1 }
      return string.utf16.distance(from: string.startIndex, to: found.lowerBound)
    }

    static func value<Value>(
      _ key: NSAttributedString.Key, at offset: Int, in text: NSAttributedString,
      as _: Value.Type
    ) -> Value? {
      guard offset >= 0, offset < text.length else { return nil }
      // Nothing reads the effective range back.
      return unsafe text.attribute(key, at: offset, effectiveRange: nil) as? Value
    }

    static func value<Value>(
      _ key: NSAttributedString.Key, at word: String, in text: NSAttributedString,
      as type: Value.Type
    ) -> Value? {
      value(key, at: offset(of: word, in: text), in: text, as: type)
    }

    static func font(at offset: Int, in text: NSAttributedString) -> NSFont? {
      value(.font, at: offset, in: text, as: NSFont.self)
    }

    static func font(at word: String, in text: NSAttributedString) -> NSFont? {
      font(at: offset(of: word, in: text), in: text)
    }

    static func paragraph(at offset: Int, in text: NSAttributedString) -> NSParagraphStyle? {
      value(.paragraphStyle, at: offset, in: text, as: NSParagraphStyle.self)
    }

    /// A font's weight, as its traits say.
    static func weight(of font: NSFont) -> CGFloat {
      let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
      return (traits?[.weight] as? CGFloat) ?? 0
    }

    /// The text views a screen shows, top to bottom.
    static func contentViews(in screen: OffscreenWindow<NSView>) -> [MessageTextContentView] {
      screen.allViews.compactMap { $0 as? MessageTextContentView }
        .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }
  }
#endif
