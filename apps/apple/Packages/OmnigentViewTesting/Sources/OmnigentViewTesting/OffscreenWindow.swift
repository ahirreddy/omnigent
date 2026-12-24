#if os(macOS)
  public import AppKit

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

  private final class TestRootView: NSView {
    override var isFlipped: Bool { true }

    init(_ content: NSView) {
      super.init(frame: content.frame)
      content.frame = bounds
      content.autoresizingMask = [.width, .height]
      addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

  /// Exercises real AppKit events off every display without taking the keyboard.
  @MainActor
  public final class OffscreenWindow<Content> {
    /// Far past any display, so the window is never seen and takes no real clicks.
    private static var origin: CGPoint { CGPoint(x: -20_000, y: -20_000) }

    /// The window holding the view.
    public let window: NSWindow
    /// The native root view; click coordinates are in its flipped space, from the top left.
    public var host: NSView { root }
    private let root: NSView
    private var retainedController: NSViewController?
    private weak var hovered: NSView?

    /// Retains a controller while its view is mounted, including through asynchronous actions.
    public convenience init(
      controller: NSViewController, width: CGFloat = 800, height: CGFloat = 600,
      appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless]
    ) where Content == NSView {
      self.init(
        controller.view, width: width, height: height, appearance: appearance, styleMask: styleMask)
      retainedController = controller
    }

    /// Places the supplied control inside a flipped, window-sized event surface.
    public convenience init(
      _ view: NSView, width: CGFloat = 800, height: CGFloat = 600,
      appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless]
    ) where Content == NSView {
      self.init(
        root: TestRootView(view), width: width, height: height, appearance: appearance,
        styleMask: styleMask)
    }

    private init(
      root: NSView, width: CGFloat, height: CGFloat, appearance: NSAppearance.Name,
      styleMask: NSWindow.StyleMask
    ) {
      SystemSideEffects.install()
      let app = NSApplication.shared
      if app.activationPolicy() != .accessory {
        // AppKit would otherwise end the test process when its last window goes away.
        ProcessInfo.processInfo.disableAutomaticTermination("Offscreen window tests")
        ProcessInfo.processInfo.disableSuddenTermination()
        app.setActivationPolicy(.accessory)
      }
      self.root = root
      let frame = CGRect(origin: Self.origin, size: CGSize(width: width, height: height))
      window = AlwaysKeyWindow(
        contentRect: frame, styleMask: styleMask, backing: .buffered, defer: false)
      // A title bar would make the window taller than asked; the frame is the size.
      window.setFrame(frame, display: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: appearance)
      window.contentView = root
      window.orderFrontRegardless()
      settle()
    }

    /// Removes the view from its window. Later events do nothing.
    public func close() {
      window.orderOut(nil)
      window.contentView = nil
      retainedController = nil
      // AppKit queues run loop stops while windows change. Left for the test runner's own loop,
      // one would end the process early with exit code 0: a false pass.
      MainLoop.run(for: 0.01)
    }

    /// Clicks a point with a real mouse down and up.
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

    /// Clicks, closing any menu the click opens after `delay` (or immediately when zero).
    func clickClosingMenus(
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

    /// Double-clicks a point with two presses; not for AppKit controls that track the mouse.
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
    public func click(_ view: NSView) throws {
      let frame = view.convert(view.bounds, to: activeRoot)
      try click(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Sends text as key presses to whatever has focus.
    public func type(_ text: String) throws {
      for character in text {
        let characters = String(character)
        try press(keyCode: 0, characters: characters)
      }
    }

    /// Presses one key with the given virtual `keyCode`, `characters`, and `modifiers`.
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
    public func hover(_ point: CGPoint) throws {
      let event = try mouseEvent(.mouseMoved, point, 0, [])
      let location = activeRoot.convert(event.locationInWindow, from: nil)
      let hit = activeRoot.hitTest(location)
      if hovered !== hit {
        try hovered?.mouseExited(with: mouseEvent(.mouseExited, point, 0, []))
        hovered = hit
        try hit?.mouseEntered(with: mouseEvent(.mouseEntered, point, 0, []))
      }
      hit?.mouseMoved(with: event)
      settle()
    }

    /// The window events go to: a presented sheet or dialog, or else the main window.
    public var activeWindow: NSWindow { window.attachedSheet ?? window }

    /// The root of what events reach; coordinates are from its top left.
    var activeRoot: NSView { activeWindow.contentView ?? host }

    /// Every view under the active window's content, in depth-first order.
    public var allViews: [NSView] { views { _ in true } }

    /// The views nothing above them draws at no opacity, in depth-first order. A tab kept
    /// behind the shown one is hidden that way, so its views stay in ``allViews``.
    public var drawnViews: [NSView] {
      views { !$0.isHidden && $0.alphaValue != 0 && $0.layer?.opacity != 0 }
    }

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
      activeWindow.recalculateKeyViewLoop()
      settle(0.02)
      let root = activeRoot
      let shown = drawnViews.filter {
        (Self.isControl($0) || matches($0)) && ($0 as? NSControl)?.isEnabled != false
      }
      let frames = shown.map { $0.convert($0.bounds, to: root) }
      return Self.readingOrder(Self.oneFramePerControl(frames.filter { !$0.isEmpty }))
    }

    private static func isControl(_ view: NSView) -> Bool {
      view is NSButton || view is NSSlider || view is NSSwitch || view is NSSegmentedControl
        || view is NSComboBox || view is NSStepper || view is NSColorWell
        || (view as? NSTextField)?.isEditable == true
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
    public func clickControl(at index: Int) throws {
      let frames = controlFrames
      guard frames.indices.contains(index) else {
        throw OffscreenWindowError.notFound("control \(index) of \(frames.count)")
      }
      try click(CGPoint(x: frames[index].midX, y: frames[index].midY))
    }

    /// The menu a right click at a point would open, without opening it.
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
  }

  extension OffscreenWindow {
    /// Clicks a point that opens a `Menu`, and returns the menu after closing it at once.
    public func openMenu(_ point: CGPoint) throws -> NSMenu {
      nonisolated(unsafe) var intercepted: NSMenu?
      let center = NotificationCenter.default
      let observer = center.addObserver(
        forName: SystemSideEffects.menuIntercepted, object: activeWindow, queue: nil
      ) { note in
        unsafe intercepted = note.userInfo?["menu"] as? NSMenu
      }
      defer { center.removeObserver(observer) }
      let tracking = try clickClosingMenus(point, clickCount: 1, modifiers: [], after: 0)
      guard let menu = tracking?.menu ?? (unsafe intercepted) else {
        throw OffscreenWindowError.notFound("a menu")
      }
      return menu
    }

    /// The menu offered by `view` on secondary click.
    public func contextMenu(of view: NSView) throws -> NSMenu? {
      let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
      guard
        let event = NSEvent.mouseEvent(
          with: .rightMouseDown, location: view.convert(center, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: activeWindow.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
      else { throw OffscreenWindowError.eventUnavailable }
      return view.menu(for: event)
    }

    /// The controls' frames once three reads in a row agree, or the last read after `timeout`.
    public func restingControlFrames(timeout: TimeInterval = 2) -> [CGRect] {
      let deadline = Date().addingTimeInterval(timeout)
      var frames = controlFrames
      var unchanged = 0
      while unchanged < 2, Date() < deadline {
        settle(0.03)
        let latest = controlFrames
        unchanged = latest == frames ? unchanged + 1 : 0
        frames = latest
      }
      return frames
    }

    /// Runs the main run loop until the window is at rest, up to `seconds`.
    public func settle(_ seconds: TimeInterval = 0.1) {
      host.layoutSubtreeIfNeeded()
      MainLoop.settle(limit: seconds, windows: [window])
      host.layoutSubtreeIfNeeded()
    }

    /// Settles as ``settle(_:)`` does, suspending between turns so ready main actor tasks run.
    public func settleTasks(limit: Duration = .milliseconds(100)) async {
      host.layoutSubtreeIfNeeded()
      await MainLoop.settleTasks(limit: limit, windows: [window])
      host.layoutSubtreeIfNeeded()
    }

    /// Runs the loop and suspends until `condition` holds, then settles the window.
    public func waitUntil(
      timeout: Duration = .seconds(10), idleRecheck: Duration? = nil,
      _ condition: () throws -> Bool
    ) async rethrows -> Bool {
      let held = try await MainLoop.waitUntil(
        timeout: timeout, windows: [window], idleRecheck: idleRecheck, condition)
      // What made the condition hold, such as a model's change, is drawn before the test reads it.
      settle(0.1)
      return held
    }

    /// Runs the main run loop for all of `seconds`, for what needs real time to pass.
    public func run(for seconds: TimeInterval) {
      host.layoutSubtreeIfNeeded()
      MainLoop.run(for: seconds)
      host.layoutSubtreeIfNeeded()
    }

    func mouseEvent(
      _ type: NSEvent.EventType, _ point: CGPoint, _ clickCount: Int,
      _ modifiers: NSEvent.ModifierFlags, delay: TimeInterval = 0
    ) throws -> NSEvent {
      let location = activeRoot.convert(point, to: nil)
      let timestamp = ProcessInfo.processInfo.systemUptime + delay
      let event: NSEvent?
      if type == .mouseEntered || type == .mouseExited {
        // AppKit text views read the tracking number, which a mouseMoved event cannot supply.
        event = unsafe NSEvent.enterExitEvent(
          with: type, location: location, modifierFlags: modifiers, timestamp: timestamp,
          windowNumber: activeWindow.windowNumber, context: nil, eventNumber: 1,
          trackingNumber: 0, userData: nil)
      } else {
        event = NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: modifiers, timestamp: timestamp,
          windowNumber: activeWindow.windowNumber, context: nil, eventNumber: 1,
          clickCount: clickCount, pressure: 1)
      }
      guard let event else { throw OffscreenWindowError.eventUnavailable }
      return event
    }

    /// Sends an event from a run loop of its own so AppKit cannot stop the test runner's loop.
    func deliver(_ event: NSEvent, to target: NSWindow) {
      nonisolated(unsafe) let sent = event
      CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        MainActor.assumeIsolated { target.sendEvent(unsafe sent) }
        CFRunLoopStop(CFRunLoopGetMain())
      }
      _ = CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false)
    }

    /// Delivers a mouse down and its release, posting the up during tracking when a control tracks.
    public func press(
      _ down: NSEvent, releasedBy mouseUp: NSEvent, in target: NSWindow,
      isMenuOpen: () -> Bool
    ) {
      // Post only inside tracking, which takes the up from the queue; the timer waits out any
      // turn in the default mode, where nothing tracks.
      nonisolated(unsafe) let trackedUp = mouseUp
      nonisolated(unsafe) var posted = false
      let release = Timer(timeInterval: 0.01, repeats: true) { _ in
        MainActor.assumeIsolated {
          guard RunLoop.current.currentMode != .default, !(unsafe posted) else { return }
          unsafe posted = true
          NSApp.postEvent(unsafe trackedUp, atStart: false)
        }
      }
      RunLoop.main.add(release, forMode: .common)
      deliver(down, to: target)
      release.invalidate()
      // Tracking took the posted up; a menu that opened and closed within the down took it all.
      guard !(unsafe posted), !isMenuOpen() else { return }
      MainLoop.settle(limit: 0.03, windows: [target])
      deliver(mouseUp, to: target)
    }
  }
#endif
