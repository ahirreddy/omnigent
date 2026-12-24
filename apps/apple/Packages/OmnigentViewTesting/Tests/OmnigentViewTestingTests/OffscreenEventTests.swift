#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentViewTesting

  private final class MouseDownRecorder: NSView {
    var stack: [String] = []
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { stack = Thread.callStackSymbols }
  }

  @MainActor
  private final class MenuItemTarget: NSObject {
    private let report: (String) -> Void
    init(report: @escaping (String) -> Void) { self.report = report }
    @objc func choose(_ item: NSMenuItem) { report(item.title) }
  }

  @MainActor
  private final class EventLog {
    var picked: Set<String> = []
    var actions: [String] = []
  }

  private final class PointerView: NSView {
    private let log: EventLog

    init(log: EventLog, clicks: Int = 1) {
      self.log = log
      super.init(frame: .zero)
      let gesture = NSClickGestureRecognizer(target: self, action: #selector(tapped))
      gesture.numberOfClicksRequired = clicks
      addGestureRecognizer(gesture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func tapped(_ gesture: NSClickGestureRecognizer) {
      log.actions.append(gesture.numberOfClicksRequired == 2 ? "double" : "tap")
    }
  }

  private final class StuckMenuView: NSView {
    override func mouseDown(with event: NSEvent) {
      let menu = NSMenu(title: "Stuck")
      menu.addItem(withTitle: "Item", action: nil, keyEquivalent: "")
      NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
  }

  @MainActor
  @Suite("Offscreen events", .serialized)
  struct OffscreenEventTests {
    @Test("an event runs in its own run loop, so stopping that loop can't stop the test runner's")
    func eventIsNested() throws {
      let recorder = MouseDownRecorder()
      let screen = OffscreenWindow(recorder, width: 200, height: 200)
      defer { screen.close() }
      try screen.click(CGPoint(x: 100, y: 100))
      #expect(recorder.stack.contains { $0.contains("__CFRunLoopRun") })
    }

    @Test("an anchored AppKit popup is captured and chosen from")
    func anchoredMenu() throws {
      let anchor = MouseDownRecorder()
      let log = EventLog()
      let target = MenuItemTarget { log.picked.insert($0) }
      let menu = NSMenu()
      menu.addItem(
        withTitle: "Choose", action: #selector(MenuItemTarget.choose(_:)), keyEquivalent: ""
      ).target = target
      let screen = OffscreenWindow(
        EventColumn([
          anchor,
          EventButton("Open choices") { menu.popUp(positioning: nil, at: .zero, in: anchor) },
        ]), width: 240, height: 160)
      defer { screen.close() }
      let frame = try #require(screen.controlFrames.first)
      let opened = try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
      #expect(opened === menu)
      try screen.choose("Choose", in: opened)
      #expect(log.picked == ["Choose"])
    }

    @Test("a plain click whose menu stays open closes it and fails, rather than hanging the run")
    func plainClickOnAMenuFails() throws {
      let screen = OffscreenWindow(StuckMenuView(), width: 200, height: 100)
      defer { screen.close() }
      var thrown: OffscreenWindowError?
      let deadline = Date(timeIntervalSinceNow: 30)
      while thrown == nil, Date() < deadline {
        do {
          try screen.click(CGPoint(x: 100, y: 50))
          screen.settle(0.5)
        } catch let error as OffscreenWindowError {
          thrown = error
        }
      }
      #expect(thrown == .unexpectedMenu("Stuck"))
    }

    @Test("a double click fires a double-click gesture while a single click does not")
    func doubleClick() throws {
      let log = EventLog()
      let screen = OffscreenWindow(PointerView(log: log, clicks: 2), width: 120, height: 80)
      defer { screen.close() }
      let middle = CGPoint(x: 60, y: 40)
      try screen.click(middle)
      #expect(log.actions.isEmpty)
      screen.settle(NSEvent.doubleClickInterval + 0.1)
      try screen.doubleClick(middle)
      #expect(log.actions == ["double"])
    }

    @Test("a menu item is found at any depth, and a missing one is an error")
    func choosingMenuItems() throws {
      let screen = OffscreenWindow(NSTextField(labelWithString: "Menus"), width: 100, height: 100)
      defer { screen.close() }
      var chosen: [String] = []
      let target = MenuItemTarget { chosen.append($0) }
      let inner = NSMenu(title: "Inner")
      let item = inner.addItem(
        withTitle: "Deep", action: #selector(MenuItemTarget.choose(_:)), keyEquivalent: "")
      item.target = target
      let outer = NSMenu(title: "Outer")
      outer.addItem(withTitle: "Folder", action: nil, keyEquivalent: "").submenu = inner

      try screen.choose("Deep", in: outer)
      #expect(chosen == ["Deep"])
      #expect(throws: OffscreenWindowError.notFound("Nowhere")) {
        try screen.choose("Nowhere", in: outer)
      }
    }
  }
#endif
