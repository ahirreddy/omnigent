#if os(macOS)
  public import AppKit
  public import SwiftUI

  /// A failure to drive an offscreen window.
  public enum OffscreenWindowError: Error, Equatable, CustomStringConvertible {
    /// AppKit declined to make an event.
    case eventUnavailable
    /// No view or menu item has this name.
    case notFound(String)
    /// A plain click opened a menu that stayed open, which would have held the test forever.
    case unexpectedMenu(String)

    /// A sentence saying what failed.
    public var description: String {
      switch self {
      case .eventUnavailable: "AppKit could not create the event."
      case .notFound(let name): "Nothing is named \(name)."
      case .unexpectedMenu(let title):
        "The click opened the menu \"\(title)\" and it stayed open; use openMenu for menus."
      }
    }
  }

  /// A window that believes it is key without ever taking the keyboard or activating the app.
  private final class AlwaysKeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }

    /// A test that gives the window a title bar keeps it off every display; AppKit would pull the
    /// title bar onto one.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
      frameRect
    }
  }

  /// Hosts a SwiftUI view off every display and drives it with real AppKit events, so a test runs
  /// the same hit testing, focus and key handling as the app without a UI test.
  ///
  /// Clicks reach `Button`s of any style, `Toggle`s, text fields, menus, tap gestures and presented
  /// sheets: while a sheet is up, every call here acts on it. `doubleClick` reaches a two-tap
  /// gesture and `hover` reaches `onHover`. Dialogs and alerts answer at once through
  /// `SystemSideEffects`.
  @MainActor
  public final class OffscreenWindow<Content: View> {
    /// Far past any display, so the window is never seen and takes no real clicks.
    private static var origin: CGPoint { CGPoint(x: -20_000, y: -20_000) }

    /// The window holding the view.
    public let window: NSWindow
    /// The hosting view; click coordinates are in its flipped space, from the top left.
    public let host: NSHostingView<Content>

    /// Puts the view on its window and lays it out.
    /// - Parameters:
    ///   - view: The view under test.
    ///   - width: The window's width.
    ///   - height: The window's height.
    ///   - appearance: Light or dark, set here so a result never follows the system's setting.
    ///   - styleMask: The window's style; a title bar gives a toolbar and a title somewhere to go.
    ///   - sceneBridging: What the view hands its window, such as its toolbar; SwiftUI's default
    ///     when `nil`.
    public init(
      _ view: Content, width: CGFloat = 800, height: CGFloat = 600,
      appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
      sceneBridging: NSHostingSceneBridgingOptions? = nil
    ) {
      SystemSideEffects.install()
      let app = NSApplication.shared
      if app.activationPolicy() != .accessory {
        // AppKit would otherwise end the test process when its last window goes away.
        ProcessInfo.processInfo.disableAutomaticTermination("Offscreen window tests")
        ProcessInfo.processInfo.disableSuddenTermination()
        app.setActivationPolicy(.accessory)
      }
      host = NSHostingView(rootView: view)
      // The test chooses the size; the view's ideal size would otherwise resize the window.
      host.sizingOptions = []
      if let sceneBridging { host.sceneBridgingOptions = sceneBridging }
      let frame = CGRect(origin: Self.origin, size: CGSize(width: width, height: height))
      window = AlwaysKeyWindow(
        contentRect: frame, styleMask: styleMask, backing: .buffered, defer: false)
      // A title bar would make the window taller than asked; the frame is the size.
      window.setFrame(frame, display: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: appearance)
      window.contentView = host
      window.orderFrontRegardless()
      settle()
    }

    /// Removes the view from its window. Later events do nothing.
    public func close() {
      window.orderOut(nil)
      window.contentView = nil
      // AppKit queues run loop stops while windows change. Left for the test runner's own loop,
      // one would end the process early with exit code 0: a false pass.
      MainLoop.run(for: 0.01)
    }

    /// Clicks a point with a real mouse down and up.
    /// - Parameters:
    ///   - point: The point, from the top left of the view.
    ///   - clickCount: How many clicks the event reports.
    ///   - modifiers: Keys held during the click.
    /// - Throws: `OffscreenWindowError` when AppKit declines an event.
    public func click(
      _ point: CGPoint, clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = []
    ) throws {
      // A menu that closes on its own is fine; one still tracking would hold the run forever.
      let stuck = try clickClosingMenus(
        point, clickCount: clickCount, modifiers: modifiers, after: Self.stuckMenuLimit)
      if let stuck, stuck.wasClosed { throw OffscreenWindowError.unexpectedMenu(stuck.menu.title) }
    }

    /// How long a plain click's menu may track before the click closes it and fails.
    static var stuckMenuLimit: TimeInterval { 5 }

    /// Clicks, closing a menu the click opens if it is still tracking `delay` after it opened,
    /// or, for a `delay` of zero, as soon as its tracking loop runs.
    /// - Returns: The menu the click opened, if any, and whether this closed it.
    private func clickClosingMenus(
      _ point: CGPoint, clickCount: Int, modifiers: NSEvent.ModifierFlags, after delay: TimeInterval
    ) throws -> (menu: NSMenu, wasClosed: Bool)? {
      nonisolated(unsafe) var opened: NSMenu?
      nonisolated(unsafe) var wasClosed = false
      nonisolated(unsafe) var closers: [Timer] = []
      let center = NotificationCenter.default
      let observer = center.addObserver(
        forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
      ) { note in
        let menu = note.object as? NSMenu
        unsafe opened = menu
        // Canceling before the tracking loop starts would be lost.
        nonisolated(unsafe) let cancel = {
          guard let menu, unsafe opened === menu else { return }
          unsafe wasClosed = true
          menu.cancelTrackingWithoutAnimation()
        }
        guard delay > 0 else {
          // The block runs in the tracking loop's first pass; a timer would fire late in a VM.
          let tracking = CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString)
          CFRunLoopPerformBlock(CFRunLoopGetMain(), tracking.rawValue) {
            MainActor.assumeIsolated { unsafe cancel() }
          }
          CFRunLoopWakeUp(CFRunLoopGetMain())
          return
        }
        let close = Timer(timeInterval: delay, repeats: false) { _ in
          MainActor.assumeIsolated { unsafe cancel() }
        }
        RunLoop.main.add(close, forMode: .common)
        unsafe closers.append(close)
      }
      defer {
        center.removeObserver(observer)
        // A menu that closed by itself leaves its closer scheduled; a settle would wait for it.
        for closer in unsafe closers { closer.invalidate() }
      }
      try MenuTrackingLock.holding {
        let down = try mouseEvent(.leftMouseDown, point, clickCount, modifiers)
        let mouseUp = try mouseEvent(.leftMouseUp, point, clickCount, modifiers, delay: 0.03)
        let target = activeWindow
        // A destructive button ignores a first mouse; keying an inactive app's window steals nothing.
        target.makeKey()
        press(down, releasedBy: mouseUp, in: target) { unsafe opened != nil }
        // Tracking that ended early, as a closing menu's does, leaves the posted up queued. A
        // later button's tracking would end on it, and that button's action would never run.
        NSApp.discardEvents(matching: .leftMouseUp, before: nil)
      }
      settle()
      guard let menu = unsafe opened else { return nil }
      return (menu, unsafe wasClosed)
    }

    /// Double-clicks a point as a hand does: two presses a fraction of a second apart, with no
    /// pause for layout between them. Not for an AppKit control that tracks the mouse itself.
    /// - Parameter point: The point, from the top left of the view.
    /// - Throws: `OffscreenWindowError` when AppKit declines an event.
    public func doubleClick(_ point: CGPoint) throws {
      let target = activeWindow
      target.makeKey()
      for (count, delay) in [(1, 0.0), (2, 0.08)] {
        deliver(try mouseEvent(.leftMouseDown, point, count, [], delay: delay), to: target)
        deliver(try mouseEvent(.leftMouseUp, point, count, [], delay: delay + 0.02), to: target)
      }
      settle()
    }

    /// Clicks the middle of a view found in the window.
    /// - Parameter view: A view in this window.
    /// - Throws: `OffscreenWindowError` when AppKit declines an event.
    public func click(_ view: NSView) throws {
      let frame = view.convert(view.bounds, to: activeRoot)
      try click(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Sends text as key presses to whatever has focus.
    /// - Parameter text: The characters to type.
    /// - Throws: `OffscreenWindowError` when AppKit declines an event.
    public func type(_ text: String) throws {
      for character in text {
        let characters = String(character)
        try press(keyCode: 0, characters: characters)
      }
    }

    /// Presses one key.
    /// - Parameters:
    ///   - keyCode: The virtual key code, such as 36 for Return and 53 for Escape.
    ///   - characters: The characters the key makes.
    ///   - modifiers: Keys held with it.
    /// - Throws: `OffscreenWindowError` when AppKit declines an event.
    public func press(
      keyCode: UInt16, characters: String = "", modifiers: NSEvent.ModifierFlags = []
    ) throws {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: modifiers,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: activeWindow.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: keyCode)
        guard let event else { throw OffscreenWindowError.eventUnavailable }
        deliver(event, to: activeWindow)
      }
      settle(0.02)
    }

    /// Moves the pointer over a point, as hover tracking reports it.
    /// - Parameter point: The point, from the top left of the view.
    /// - Throws: `OffscreenWindowError` when AppKit declines the event.
    public func hover(_ point: CGPoint) throws {
      let event = try mouseEvent(.mouseMoved, point, 0, [])
      host.mouseEntered(with: event)
      host.mouseMoved(with: event)
      settle()
    }

    /// Ends a hover: the pointer left the window.
    /// - Throws: `OffscreenWindowError` when AppKit declines the event.
    public func endHover() throws {
      host.mouseExited(with: try mouseEvent(.mouseMoved, .zero, 0, []))
      settle()
    }

    /// The window events go to: a presented sheet or dialog, or else the main window.
    public var activeWindow: NSWindow { window.attachedSheet ?? window }

    /// The root of what events reach; coordinates are from its top left.
    private var activeRoot: NSView { activeWindow.contentView ?? host }

    /// Every view under the active window's content, in depth-first order.
    public var allViews: [NSView] { views { _ in true } }

    /// The views nothing above them draws at no opacity, in depth-first order. A tab kept
    /// behind the shown one is hidden that way, so its views stay in ``allViews``.
    public var drawnViews: [NSView] { views { $0.alphaValue != 0 && $0.layer?.opacity != 0 } }

    /// The views under the active window's content, leaving out what is under a view that
    /// `isIncluded` rejects.
    private func views(where isIncluded: (NSView) -> Bool) -> [NSView] {
      var found: [NSView] = []
      var pending: [NSView] = [activeRoot]
      while let view = pending.popLast() {
        guard isIncluded(view) else { continue }
        found.append(view)
        pending.append(contentsOf: view.subviews.reversed())
      }
      return found
    }

    /// The frames of the controls in reading order, top to bottom and then left to right: every
    /// button of any style, toggle, menu and field, including those inside a scroll view.
    public var controlFrames: [CGRect] { controlFrames(including: { _ in false }) }

    /// Includes app-owned controls with the same visibility, ordering and frame deduplication.
    public func controlFrames(including matches: (NSView) -> Bool) -> [CGRect] {
      // SwiftUI rebuilds its focus proxies only with the key view loop, so a control that just
      // became enabled or went away would otherwise be listed wrongly.
      activeWindow.recalculateKeyViewLoop()
      settle(0.02)
      let root = activeRoot
      // A lazy stack keeps the controls of a row it dropped, hidden, until it needs them again.
      let shown = allViews.filter {
        (Self.isControl($0) || matches($0)) && !$0.isHiddenOrHasHiddenAncestor
      }
      let frames = shown.map { $0.convert($0.bounds, to: root) }
      return Self.readingOrder(Self.oneFramePerControl(frames.filter { !$0.isEmpty }))
    }

    /// SwiftUI keeps a focus proxy for most controls and hosts the rest in AppKit, some in both.
    private static func isControl(_ view: NSView) -> Bool {
      let name = String(describing: Swift.type(of: view))
      return name == "KeyViewProxy" || name == "SwiftUIAppKitButton"
        || name.hasPrefix("_NSCoreHostingView<AppKit") || view is NSPopUpButton
    }

    /// One control's views share a top left corner; its largest frame includes its label.
    private static func oneFramePerControl(_ frames: [CGRect]) -> [CGRect] {
      var kept: [CGRect] = []
      for frame in frames.sorted(by: { $0.width * $0.height > $1.width * $1.height }) {
        let isSameControl = kept.contains {
          abs($0.minX - frame.minX) < 2 && abs($0.minY - frame.minY) < 2
        }
        if !isSameControl { kept.append(frame) }
      }
      return kept
    }

    /// Controls centered on one line differ by a few points, so they group into a row first.
    private static func readingOrder(_ frames: [CGRect]) -> [CGRect] {
      var rows: [[CGRect]] = []
      for frame in frames.sorted(by: { $0.midY < $1.midY }) {
        if let last = rows.last?.first, abs(last.midY - frame.midY) < 8 {
          rows[rows.count - 1].append(frame)
        } else {
          rows.append([frame])
        }
      }
      return rows.flatMap { row in row.sorted { $0.minX < $1.minX } }
    }

    /// Clicks the middle of a control by its position in `controlFrames`.
    /// - Parameter index: The control's position.
    /// - Throws: `OffscreenWindowError` when no control has that position.
    public func clickControl(at index: Int) throws {
      let frames = controlFrames
      guard frames.indices.contains(index) else {
        throw OffscreenWindowError.notFound("control \(index) of \(frames.count)")
      }
      try click(CGPoint(x: frames[index].midX, y: frames[index].midY))
    }

    /// Clicks a point that opens a `Menu`, and returns the menu after closing it at once.
    /// - Parameter point: The point, from the top left of the view.
    /// - Returns: The menu; pass it to `choose(_:in:)` to run an item.
    /// - Throws: `OffscreenWindowError` when the click opened no menu.
    public func openMenu(_ point: CGPoint) throws -> NSMenu {
      guard let opened = try clickClosingMenus(point, clickCount: 1, modifiers: [], after: 0)
      else {
        throw OffscreenWindowError.notFound("a menu")
      }
      return opened.menu
    }

    /// The menu a right click at a point would open, without opening it.
    /// - Parameter point: The point, from the top left of the view.
    /// - Returns: The context menu, or `nil` when the point has none.
    /// - Throws: `OffscreenWindowError` when AppKit declines the event.
    public func contextMenu(at point: CGPoint) throws -> NSMenu? {
      let event = try mouseEvent(.rightMouseDown, point, 1, [])
      var view: NSView? = unsafe host.hitTest(host.convert(point, to: host.superview))
      // A list row's menu belongs to the table around the row's views.
      while let current = view {
        if let menu = current.menu(for: event) { return menu }
        view = unsafe current.superview
      }
      return nil
    }

    /// Runs a menu item's action, as choosing it does.
    /// - Parameters:
    ///   - title: The item's title, at any depth.
    ///   - menu: The menu to search.
    /// - Throws: `OffscreenWindowError` when no item has that title.
    public func choose(_ title: String, in menu: NSMenu) throws {
      guard let (owner, index) = Self.item(titled: title, in: menu) else {
        throw OffscreenWindowError.notFound(title)
      }
      owner.performActionForItem(at: index)
      settle()
    }

    private static func item(titled title: String, in menu: NSMenu) -> (NSMenu, Int)? {
      for (index, item) in menu.items.enumerated() {
        if item.title == title { return (menu, index) }
        if let submenu = item.submenu, let found = self.item(titled: title, in: submenu) {
          return found
        }
      }
      return nil
    }

    private func mouseEvent(
      _ type: NSEvent.EventType, _ point: CGPoint, _ clickCount: Int,
      _ modifiers: NSEvent.ModifierFlags, delay: TimeInterval = 0
    ) throws -> NSEvent {
      let event = NSEvent.mouseEvent(
        with: type, location: activeRoot.convert(point, to: nil), modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime + delay,
        windowNumber: activeWindow.windowNumber, context: nil, eventNumber: 1,
        clickCount: clickCount,
        pressure: 1)
      guard let event else { throw OffscreenWindowError.eventUnavailable }
      return event
    }
  }
#endif
