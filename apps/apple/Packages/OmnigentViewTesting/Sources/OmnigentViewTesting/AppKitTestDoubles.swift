#if os(macOS)
  public import AppKit

  /// Synthesizes AppKit `NSEvent`s for headless view and input tests.
  @MainActor public enum TestEvents {
    /// Creates a synthetic keyboard event.
    public static func key(
      _ type: NSEvent.EventType = .keyDown, characters: String = "a",
      ignoringModifiers: String? = nil, keyCode: UInt16 = 0, modifiers: NSEvent.ModifierFlags = [],
      isRepeat: Bool = false, window: NSWindow? = nil, timestamp: TimeInterval? = nil
    ) throws -> NSEvent {
      let time = timestamp ?? (window == nil ? 0 : ProcessInfo.processInfo.systemUptime)
      guard
        let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: modifiers, timestamp: time,
          windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
          charactersIgnoringModifiers: ignoringModifiers ?? characters, isARepeat: isRepeat,
          keyCode: keyCode)
      else { throw OffscreenWindowError.eventUnavailable }
      return event
    }
    /// Creates a synthetic mouse event.
    public static func mouse(
      _ type: NSEvent.EventType, at location: CGPoint = .zero,
      modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1, pressure: Float? = nil,
      window: NSWindow? = nil, timestamp: TimeInterval? = nil
    ) throws -> NSEvent {
      let defaultPressure: Float =
        (type == .leftMouseUp || type == .rightMouseUp || type == .otherMouseUp) ? 0 : 1
      let time = timestamp ?? (window == nil ? 0 : ProcessInfo.processInfo.systemUptime)
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: modifiers, timestamp: time,
          windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0,
          clickCount: clickCount, pressure: pressure ?? defaultPressure)
      else { throw OffscreenWindowError.eventUnavailable }
      return event
    }
    /// Creates a synthetic modifier `flagsChanged` event.
    public static func flags(keyCode: UInt16, flags: CGEventFlags) throws -> NSEvent {
      guard let cgEvent = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true)
      else { throw OffscreenWindowError.eventUnavailable }
      (cgEvent.type, cgEvent.flags) = (.flagsChanged, flags)
      guard let event = NSEvent(cgEvent: cgEvent) else {
        throw OffscreenWindowError.eventUnavailable
      }
      return event
    }
    /// Creates a synthetic scroll-wheel event.
    public static func scroll(
      deltaY: Int32, deltaX: Int32 = 0, units: CGScrollEventUnit = .pixel,
      at location: CGPoint? = nil
    ) throws -> NSEvent {
      guard
        let cgEvent = CGEvent(
          scrollWheelEvent2Source: nil, units: units, wheelCount: 2,
          wheel1: deltaY, wheel2: deltaX, wheel3: 0)
      else { throw OffscreenWindowError.eventUnavailable }
      if let location {
        guard let screen = NSScreen.screens.first else {
          throw OffscreenWindowError.eventUnavailable
        }
        cgEvent.location = CGPoint(x: location.x, y: screen.frame.height - location.y)
      }
      guard let event = NSEvent(cgEvent: cgEvent) else {
        throw OffscreenWindowError.eventUnavailable
      }
      return event
    }
    /// Creates a synthetic pointer enter or exit event.
    public static func enterExit(
      _ type: NSEvent.EventType, at location: CGPoint = .zero,
      modifiers: NSEvent.ModifierFlags = [], window: NSWindow? = nil,
      timestamp: TimeInterval? = nil
    ) throws -> NSEvent {
      let time = timestamp ?? (window == nil ? 0 : ProcessInfo.processInfo.systemUptime)
      guard
        let event = unsafe NSEvent.enterExitEvent(
          with: type, location: location, modifierFlags: modifiers, timestamp: time,
          windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 1,
          trackingNumber: 0, userData: nil)
      else { throw OffscreenWindowError.eventUnavailable }
      return event
    }
  }

  /// A minimal `NSDraggingInfo` test double for drag-and-drop tests.
  @MainActor public final class DraggingInfoStub: NSObject, NSDraggingInfo {
    /// The destination window receiving the drag.
    public let draggingDestinationWindow: NSWindow?
    /// The drag location in window coordinates.
    public let draggingLocation: NSPoint
    /// The pasteboard carrying dragged items.
    public let draggingPasteboard: NSPasteboard
    /// Operations offered by the drag source.
    public var draggingSourceOperationMask: NSDragOperation
    /// Location of the dragged image.
    public var draggedImageLocation: NSPoint
    /// The dragged image, if any.
    public var draggedImage: NSImage?
    /// The drag source object, if any.
    public var draggingSource: Any?
    /// Sequence number identifying this drag session.
    public var draggingSequenceNumber: Int { 1 }
    /// Visual formation of dragged items.
    public var draggingFormation: NSDraggingFormation = .none
    /// Whether the drag animates to its destination.
    public var animatesToDestination = false
    /// Number of valid items for the drop.
    public var numberOfValidItemsForDrop = 1
    /// Spring-loading highlight state.
    public var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    /// Creates a stub backed by an existing `pasteboard`.
    public init(
      pasteboard: NSPasteboard, window: NSWindow? = nil, location: NSPoint = NSPoint(x: 10, y: 20),
      sourceOperationMask: NSDragOperation = .every
    ) {
      (draggingPasteboard, draggingDestinationWindow, draggingLocation) = (
        pasteboard, window, location
      )
      (draggedImageLocation, draggingSourceOperationMask) = (location, sourceOperationMask)
    }
    /// Creates a stub with a private pasteboard populated with `string`.
    public convenience init(
      window: NSWindow?, location: NSPoint, string: String,
      sourceOperationMask: NSDragOperation = .every
    ) {
      let pasteboard = NSPasteboard(name: .init("DraggingInfoStub-\(UUID())"))
      _ = (pasteboard.clearContents(), pasteboard.setString(string, forType: .string))
      self.init(
        pasteboard: pasteboard, window: window, location: location,
        sourceOperationMask: sourceOperationMask)
    }
    /// No-op image slide.
    public func slideDraggedImage(to screenPoint: NSPoint) {}
    /// No-op item enumeration.
    public func enumerateDraggingItems(
      options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
      classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
      using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    /// No-op spring-loading reset.
    public func resetSpringLoading() {}
  }

  /// An `NSResponder` sink that absorbs unhandled key events without beeping, counting key-downs.
  @MainActor public final class SilentResponder: NSResponder {
    /// How many `keyDown(with:)` events reached this responder.
    public private(set) var keyDowns = 0
    /// Records the key-down without beeping.
    override public func keyDown(with event: NSEvent) { keyDowns += 1 }
    /// Absorbs the key-up without beeping.
    override public func keyUp(with event: NSEvent) {}
    /// Absorbs unhandled event selectors without beeping.
    override public func noResponder(for eventSelector: Selector) {}
  }

  extension NSMenu {
    /// Non-separator item titles at this menu level.
    public var titles: [String] { items.filter { !$0.isSeparatorItem }.map(\.title) }
    /// Every item title across this menu and its submenus, in depth-first order.
    public var allTitles: [String] {
      items.flatMap { [$0.title] + ($0.submenu?.allTitles ?? []) }
    }
  }

  @MainActor private func axAttr(_ name: String, of element: NSObject) -> Any? {
    element.responds(to: NSSelectorFromString(name)) ? element.value(forKey: name) : nil
  }
  /// Walks the accessibility tree starting from `roots`, stopping early when `visit` returns `true`.
  @MainActor public func axWalk(
    roots: [Any], includeLegacy: Bool = false, visit: (NSObject) -> Bool
  ) {
    var (pending, seen) = (roots, Set<ObjectIdentifier>())
    let legacy = NSSelectorFromString("accessibilityAttributeValue:")
    while let next = pending.popLast() {
      guard let obj = next as? NSObject, seen.insert(ObjectIdentifier(obj)).inserted else {
        continue
      }
      if visit(obj) { return }
      if let kids = axAttr("accessibilityChildren", of: obj) as? [Any] {
        pending.append(contentsOf: kids)
      } else if includeLegacy && obj.responds(to: legacy),
        let kids = unsafe obj.perform(legacy, with: "AXChildren")?.takeUnretainedValue() as? [Any]
      {
        pending.append(contentsOf: kids)
      }
    }
  }
  /// Collects accessibility identifier-to-label mappings under `root`.
  @MainActor public func axInfo(under root: NSObject) -> [String: String] {
    var map: [String: String] = [:]
    axWalk(roots: [root]) { obj in
      if let id = axAttr("accessibilityIdentifier", of: obj) as? String {
        map[id] = axAttr("accessibilityLabel", of: obj) as? String ?? ""
      }
      return false
    }
    return map
  }
  /// Mounts `view` in an ``OffscreenWindow``, runs `body`, and closes the window on exit.
  @MainActor public func withWindow<Res>(
    _ view: NSView, width: CGFloat = 700, height: CGFloat = 600,
    appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
    resetSideEffects: Bool = true, _ body: (OffscreenWindow<NSView>) throws -> Res
  ) rethrows -> Res {
    if resetSideEffects { SystemSideEffects.reset() }
    let screen = OffscreenWindow(
      view, width: width, height: height, appearance: appearance, styleMask: styleMask)
    defer { screen.close() }
    return try body(screen)
  }
  /// Async variant of ``withWindow(_:width:height:appearance:styleMask:resetSideEffects:_:)``.
  @MainActor public func withWindow<Res>(
    _ view: NSView, width: CGFloat = 700, height: CGFloat = 600,
    appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
    resetSideEffects: Bool = true, _ body: (OffscreenWindow<NSView>) async throws -> Res
  ) async rethrows -> Res {
    if resetSideEffects { SystemSideEffects.reset() }
    let screen = OffscreenWindow(
      view, width: width, height: height, appearance: appearance, styleMask: styleMask)
    defer { screen.close() }
    return try await body(screen)
  }

  extension OffscreenWindow {
    /// Every view of type `Found` under the active window's content, in depth-first order.
    public func views<Found: NSView>(_ type: Found.Type) -> [Found] {
      allViews.compactMap { $0 as? Found }
    }
    /// The first button in depth-first order whose `title` matches `title`.
    public func button(titled title: String) throws -> NSButton {
      guard let found = views(NSButton.self).first(where: { $0.title == title }) else {
        throw OffscreenWindowError.notFound(title)
      }
      return found
    }
    /// Editable plain text fields, excluding secure and search fields.
    public var textFields: [NSTextField] {
      views(NSTextField.self).filter {
        $0.isEditable && !($0 is NSSecureTextField || $0 is NSSearchField)
      }
    }
    /// All editable text fields (including secure and search fields) in top-to-bottom order.
    public var fields: [NSTextField] {
      let root = activeWindow.contentView
      return views(NSTextField.self).filter(\.isEditable).sorted {
        $0.convert($0.bounds, to: root).minY < $1.convert($1.bounds, to: root).minY
      }
    }
    /// Enables `AXEnhancedUserInterface` for the duration of `body` and settles afterward.
    public func withAccessibilityTree<Res>(_ body: () throws -> Res) throws -> Res {
      let set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
      _ = unsafe NSApp.perform(set, with: true, with: "AXEnhancedUserInterface")
      defer { _ = unsafe NSApp.perform(set, with: false, with: "AXEnhancedUserInterface") }
      let result = try body()
      settle(0.2)
      return result
    }
    private func findAX(_ id: String, roots: [Any], includeLegacy: Bool) throws -> NSObject {
      var found: NSObject?
      axWalk(roots: roots, includeLegacy: includeLegacy) { obj in
        guard axAttr("accessibilityIdentifier", of: obj) as? String == id else { return false }
        found = obj
        return true
      }
      guard let found else { throw OffscreenWindowError.notFound(id) }
      return found
    }
    /// Finds an accessibility element with identifier `id` in the active window.
    public func accessibilityElement(_ id: String) throws -> NSObject {
      try findAX(id, roots: [activeWindow.contentView ?? host], includeLegacy: true)
    }
    private func axFrame(of obj: NSObject, in view: NSView, win: NSWindow) throws -> CGRect {
      guard let raw = (axAttr("accessibilityFrame", of: obj) as? NSValue)?.rectValue else {
        throw OffscreenWindowError.notFound("accessibilityFrame")
      }
      return view.convert(win.convertFromScreen(raw), from: nil)
    }
    /// Returns the frame of accessibility element `id` in active-window content coordinates.
    public func accessibilityFrame(_ id: String) throws -> CGRect {
      try axFrame(
        of: accessibilityElement(id), in: activeWindow.contentView ?? host, win: activeWindow)
    }
    /// Clicks the center of accessibility element `id`.
    public func clickElement(_ id: String) throws {
      let frame = try withAccessibilityTree { try accessibilityFrame(id) }
      try click(CGPoint(x: frame.midX, y: frame.midY))
    }
    /// Returns the frame of accessibility element `id` under visible subviews in host coordinates.
    public func listElementFrame(_ id: String) throws -> CGRect {
      try axFrame(
        of: findAX(
          id, roots: allViews.filter { !$0.isHiddenOrHasHiddenAncestor }, includeLegacy: false),
        in: host, win: window)
    }
    /// Clicks the center of list accessibility element `id`.
    public func clickListElement(_ id: String) throws {
      let frame = try withAccessibilityTree { try listElementFrame(id) }
      try click(CGPoint(x: frame.midX, y: frame.midY))
    }
    /// Returns the center point of an accessibility element matching `target`.
    /// When `idOnly` is `true`, matches only `accessibilityIdentifier` and waits until the frame stabilizes.
    public func center(of target: String, idOnly: Bool = true) throws -> CGPoint {
      let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
      if idOnly { _ = unsafe NSApp.perform(setter, with: true, with: "AXEnhancedUserInterface") }
      defer {
        if idOnly { _ = unsafe NSApp.perform(setter, with: false, with: "AXEnhancedUserInterface") }
      }
      func find() throws -> CGPoint {
        guard let root = activeWindow.contentView else {
          throw OffscreenWindowError.notFound(target)
        }
        let win = activeWindow
        var (pending, seen): ([Any], Set<ObjectIdentifier>) = (
          idOnly ? [root] : Array(allViews.reversed()), []
        )
        while let next = pending.popLast() {
          guard let obj = next as? NSObject, seen.insert(ObjectIdentifier(obj)).inserted else {
            continue
          }
          var frame: CGRect?
          if idOnly {
            if axAttr("accessibilityIdentifier", of: obj) as? String == target {
              frame = (axAttr("accessibilityFrame", of: obj) as? NSValue)?.rectValue
            }
            pending.append(contentsOf: axAttr("accessibilityChildren", of: obj) as? [Any] ?? [])
          } else if let elem = obj as? any NSAccessibilityProtocol & NSObject {
            let vals = [
              elem.accessibilityIdentifier() ?? "", elem.accessibilityLabel() ?? "",
              elem.accessibilityValue().map { "\($0)" } ?? "",
            ]
            if vals.contains(target) { frame = elem.accessibilityFrame() }
            pending.append(contentsOf: (elem.accessibilityChildren() ?? []).reversed())
          }
          if let rect = frame.map({ root.convert(win.convertFromScreen($0), from: nil) }),
            idOnly || !rect.isEmpty
          {
            return CGPoint(x: rect.midX, y: rect.midY)
          }
        }
        throw OffscreenWindowError.notFound(target)
      }
      if !idOnly { return try find() }
      settle(0.2)
      let deadline = Date().addingTimeInterval(2)
      var point = try find()
      while Date() < deadline {
        settle(0.03)
        let latest = try find()
        if latest == point { break }
        point = latest
      }
      return point
    }
  }
#endif
