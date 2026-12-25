#if os(macOS)
  public import AppKit

  /// A failure to drive an offscreen window.
  public enum OffscreenWindowError: Error, Equatable, CustomStringConvertible {
    /// AppKit declined to make an event.
    case eventUnavailable
    /// No view or menu item has this name.
    case notFound(String)
    /// A plain click opened a menu that stayed open.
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
  private final class AlwaysKeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
      frameRect
    }
  }
  private final class TestRootView: NSView {
    override var isFlipped: Bool { true }
    init(_ content: NSView) {
      super.init(frame: content.frame)
      (content.frame, content.autoresizingMask) = (bounds, [.width, .height])
      addSubview(content)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }
  /// Exercises real AppKit events off every display without taking the keyboard.
  @MainActor public final class OffscreenWindow<Content> {
    private static var origin: CGPoint { CGPoint(x: -20_000, y: -20_000) }
    /// The window holding the view.
    public let window: NSWindow
    /// The native root view in flipped top-left coordinates.
    public var host: NSView { root }
    private let root: NSView
    private var retainedController: NSViewController?
    private weak var hovered: NSView?
    /// Retains a controller while its view is mounted.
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
        ProcessInfo.processInfo.disableAutomaticTermination("Offscreen window tests")
        ProcessInfo.processInfo.disableSuddenTermination()
        app.setActivationPolicy(.accessory)
      }
      self.root = root
      let frame = CGRect(origin: Self.origin, size: CGSize(width: width, height: height))
      window = AlwaysKeyWindow(
        contentRect: frame, styleMask: styleMask, backing: .buffered, defer: false)
      window.setFrame(frame, display: false)
      (window.isReleasedWhenClosed, window.appearance, window.contentView) = (
        false, NSAppearance(named: appearance), root
      )
      _ = (window.orderFrontRegardless(), settle())
    }
    /// Removes the view from its window. Later events do nothing.
    public func close() {
      window.orderOut(nil)
      (window.contentView, retainedController) = (nil, nil)
      MainLoop.run(for: 0.01)
    }
    /// Clicks a point with a real mouse down and up.
    public func click(_ point: CGPoint, clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = [])
      throws
    {
      let stuck = try clickClosingMenus(
        point, clickCount: clickCount, modifiers: modifiers, after: Self.stuckMenuLimit)
      if let stuck, stuck.wasClosed { throw OffscreenWindowError.unexpectedMenu(stuck.menu.title) }
    }
    static var stuckMenuLimit: TimeInterval { 5 }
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
        nonisolated(unsafe) let cancel = {
          guard let menu, unsafe opened === menu else { return }
          unsafe wasClosed = true
          menu.cancelTrackingWithoutAnimation()
        }
        guard delay > 0 else {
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
        for closer in unsafe closers { closer.invalidate() }
      }
      try MenuTrackingLock.holding {
        let down = try mouseEvent(.leftMouseDown, point, clickCount, modifiers)
        let mouseUp = try mouseEvent(.leftMouseUp, point, clickCount, modifiers, delay: 0.03)
        let target = activeWindow
        target.makeKey()
        press(down, releasedBy: mouseUp, in: target) { unsafe opened != nil }
        NSApp.discardEvents(matching: .leftMouseUp, before: nil)
      }
      settle()
      return (unsafe opened).map { ($0, unsafe wasClosed) }
    }
    /// Double-clicks a point with two presses.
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
      for character in text { try press(keyCode: 0, characters: String(character)) }
    }
    /// Presses one key with the given virtual `keyCode`, `characters`, and `modifiers`.
    public func press(
      keyCode: UInt16, characters: String = "", modifiers: NSEvent.ModifierFlags = []
    ) throws {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard
          let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: activeWindow.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
        else { throw OffscreenWindowError.eventUnavailable }
        deliver(event, to: activeWindow)
      }
      settle(0.02)
    }
    /// Moves the pointer over a point, as hover tracking reports it.
    public func hover(_ point: CGPoint) throws {
      let event = try mouseEvent(.mouseMoved, point, 0, [])
      let hit = activeRoot.hitTest(activeRoot.convert(event.locationInWindow, from: nil))
      if hovered !== hit {
        try hovered?.mouseExited(with: mouseEvent(.mouseExited, point, 0, []))
        hovered = hit
        try hit?.mouseEntered(with: mouseEvent(.mouseEntered, point, 0, []))
      }
      _ = (hit?.mouseMoved(with: event), settle())
    }
    /// The presented sheet or dialog, or else the main window.
    public var activeWindow: NSWindow { window.attachedSheet ?? window }
    var activeRoot: NSView { activeWindow.contentView ?? host }
    /// Every view under the active window's content, in depth-first order.
    public var allViews: [NSView] { views { _ in true } }
    /// Visible views with non-zero opacity, in depth-first order.
    public var drawnViews: [NSView] {
      views { !$0.isHidden && $0.alphaValue != 0 && $0.layer?.opacity != 0 }
    }
    private func views(where isIncluded: (NSView) -> Bool) -> [NSView] {
      var (found, pending): ([NSView], [NSView]) = ([], [activeRoot])
      while let view = pending.popLast() {
        guard isIncluded(view) else { continue }
        _ = (found.append(view), pending.append(contentsOf: view.subviews.reversed()))
      }
      return found
    }
    /// The frames of controls in reading order.
    public var controlFrames: [CGRect] { controlFrames(including: { _ in false }) }
    /// Control frames in reading order, including views matched by `matches`.
    public func controlFrames(including matches: (NSView) -> Bool) -> [CGRect] {
      _ = (activeWindow.recalculateKeyViewLoop(), settle(0.02))
      let root = activeRoot
      let frames = drawnViews.filter {
        (Self.isControl($0) || matches($0)) && ($0 as? NSControl)?.isEnabled != false
      }.map { $0.convert($0.bounds, to: root) }.filter { !$0.isEmpty }
      return Self.readingOrder(Self.oneFramePerControl(frames))
    }
    private static func isControl(_ view: NSView) -> Bool {
      view is NSButton || view is NSSlider || view is NSSwitch || view is NSSegmentedControl
        || view is NSComboBox || view is NSStepper || view is NSColorWell
        || (view as? NSTextField)?.isEditable == true
    }
    private static func oneFramePerControl(_ frames: [CGRect]) -> [CGRect] {
      let byArea = frames.sorted { $0.width * $0.height > $1.width * $1.height }
      return byArea.reduce(into: []) { kept, frame in
        let dup = kept.contains { abs($0.minX - frame.minX) < 2 && abs($0.minY - frame.minY) < 2 }
        if !dup { kept.append(frame) }
      }
    }
    private static func readingOrder(_ frames: [CGRect]) -> [CGRect] {
      var rows: [[CGRect]] = []
      for frame in frames.sorted(by: { $0.midY < $1.midY }) {
        if let last = rows.last?.first, abs(last.midY - frame.midY) < 8 {
          rows[rows.count - 1].append(frame)
        } else {
          rows.append([frame])
        }
      }
      return rows.flatMap { $0.sorted { $0.minX < $1.minX } }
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
      _ = (owner.performActionForItem(at: index), settle())
    }
    private static func item(titled title: String, in menu: NSMenu) -> (NSMenu, Int)? {
      for (index, item) in menu.items.enumerated() {
        if item.title == title { return (menu, index) }
        if let sub = item.submenu, let found = self.item(titled: title, in: sub) { return found }
      }
      return nil
    }
  }
  extension OffscreenWindow {
    /// Clicks a point that opens a menu and returns the menu after closing it.
    public func openMenu(_ point: CGPoint) throws -> NSMenu {
      nonisolated(unsafe) var intercepted: NSMenu?
      let center = NotificationCenter.default
      let observer = center.addObserver(
        forName: SystemSideEffects.menuIntercepted, object: activeWindow, queue: nil
      ) { unsafe intercepted = $0.userInfo?["menu"] as? NSMenu }
      defer { center.removeObserver(observer) }
      let tracking = try clickClosingMenus(point, clickCount: 1, modifiers: [], after: 0)
      guard let menu = tracking?.menu ?? (unsafe intercepted) else {
        throw OffscreenWindowError.notFound("a menu")
      }
      return menu
    }
    /// The menu offered by `view` on secondary click.
    public func contextMenu(of view: NSView) throws -> NSMenu? {
      guard
        let event = NSEvent.mouseEvent(
          with: .rightMouseDown,
          location: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: activeWindow.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: 1)
      else { throw OffscreenWindowError.eventUnavailable }
      return view.menu(for: event)
    }
    /// Control frames once three consecutive reads agree, or the last read after `timeout`.
    public func restingControlFrames(timeout: TimeInterval = 2) -> [CGRect] {
      let deadline = Date().addingTimeInterval(timeout)
      var (frames, unchanged) = (controlFrames, 0)
      while unchanged < 2, Date() < deadline {
        settle(0.03)
        let latest = controlFrames
        (unchanged, frames) = (latest == frames ? unchanged + 1 : 0, latest)
      }
      return frames
    }
    private func layingOut(_ body: () -> Void) {
      _ = (host.layoutSubtreeIfNeeded(), body(), host.layoutSubtreeIfNeeded())
    }
    /// Runs the main run loop until the window is at rest, up to `seconds`.
    public func settle(_ seconds: TimeInterval = 0.1) {
      layingOut { MainLoop.settle(limit: seconds, windows: [window]) }
    }
    /// Settles the window while suspending between turns so ready main actor tasks run.
    public func settleTasks(limit: Duration = .milliseconds(100)) async {
      host.layoutSubtreeIfNeeded()
      await MainLoop.settleTasks(limit: limit, windows: [window])
      host.layoutSubtreeIfNeeded()
    }
    /// Runs the loop and suspends until `condition` holds, then settles the window.
    public func waitUntil(
      timeout: Duration = .seconds(10), idleRecheck: Duration? = nil, _ condition: () throws -> Bool
    ) async rethrows -> Bool {
      let held = try await MainLoop.waitUntil(
        timeout: timeout, windows: [window], idleRecheck: idleRecheck, condition)
      settle(0.1)
      return held
    }
    /// Runs the main run loop for all of `seconds`.
    public func run(for seconds: TimeInterval) { layingOut { MainLoop.run(for: seconds) } }
    func mouseEvent(
      _ type: NSEvent.EventType, _ point: CGPoint, _ clickCount: Int,
      _ modifiers: NSEvent.ModifierFlags, delay: TimeInterval = 0
    ) throws -> NSEvent {
      let location = activeRoot.convert(point, to: nil)
      let timestamp = ProcessInfo.processInfo.systemUptime + delay
      let event =
        if type == .mouseEntered || type == .mouseExited {
          unsafe NSEvent.enterExitEvent(
            with: type, location: location, modifierFlags: modifiers, timestamp: timestamp,
            windowNumber: activeWindow.windowNumber, context: nil, eventNumber: 1,
            trackingNumber: 0, userData: nil)
        } else {
          NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: modifiers, timestamp: timestamp,
            windowNumber: activeWindow.windowNumber, context: nil, eventNumber: 1,
            clickCount: clickCount, pressure: 1)
        }
      guard let event else { throw OffscreenWindowError.eventUnavailable }
      return event
    }
    func deliver(_ event: NSEvent, to target: NSWindow) {
      nonisolated(unsafe) let sent = event
      CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        MainActor.assumeIsolated { target.sendEvent(unsafe sent) }
        CFRunLoopStop(CFRunLoopGetMain())
      }
      _ = CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false)
    }
    /// Delivers a mouse down and release, posting the up during tracking when needed.
    public func press(
      _ down: NSEvent, releasedBy mouseUp: NSEvent, in target: NSWindow, isMenuOpen: () -> Bool
    ) {
      nonisolated(unsafe) let trackedUp = mouseUp
      nonisolated(unsafe) var posted = false
      let release = Timer(timeInterval: 0.01, repeats: true) { _ in
        MainActor.assumeIsolated {
          guard RunLoop.current.currentMode != .default, !(unsafe posted) else { return }
          unsafe posted = true
          NSApp.postEvent(unsafe trackedUp, atStart: false)
        }
      }
      _ = (RunLoop.main.add(release, forMode: .common), deliver(down, to: target))
      release.invalidate()
      guard !(unsafe posted), !isMenuOpen() else { return }
      _ = (MainLoop.settle(limit: 0.03, windows: [target]), deliver(mouseUp, to: target))
    }
  }
#endif
