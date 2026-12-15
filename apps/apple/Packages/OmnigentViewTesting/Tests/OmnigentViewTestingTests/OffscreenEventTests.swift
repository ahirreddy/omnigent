#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentViewTesting

  private final class MouseDownRecorder: NSView {
    var stack: [String] = []

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
      stack = Thread.callStackSymbols
    }
  }

  @MainActor
  private final class MenuItemTarget: NSObject {
    private let report: (String) -> Void

    init(report: @escaping (String) -> Void) {
      self.report = report
    }

    @objc func choose(_ item: NSMenuItem) {
      report(item.title)
    }
  }

  @MainActor
  private final class Log {
    var picked: Set<String> = []
    var hovered: [NSEvent.EventType] = []
    var deleted: [String] = []
  }

  private final class Rows: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    private let log: Log
    private let names = ["First", "Second"]
    private let withButton: Bool

    init(log: Log, withButton: Bool = false) {
      self.log = log
      self.withButton = withButton
      super.init(frame: CGRect(x: 0, y: 0, width: 280, height: 120))
      headerView = nil
      let column = NSTableColumn(identifier: .init("names"))
      column.width = 260
      addTableColumn(column)
      rowHeight = 32
      delegate = self
      dataSource = self
      reloadData()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int { withButton ? 1 : names.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      if withButton { return EventButton("In row") { [log] in log.deleted.append("row") } }
      return NSTextField(labelWithString: names[row])
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int)
      -> (any NSPasteboardWriting)?
    {
      let item = NSPasteboardItem()
      return item.setString(names[row], forType: .string) ? item : nil
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
      log.picked = Set(selectedRowIndexes.map { names[$0] })
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      let index = row(at: convert(event.locationInWindow, from: nil))
      guard names.indices.contains(index) else { return nil }
      let name = names[index]
      return eventMenu("Delete") { [log] in log.deleted.append(name) }
    }
  }

  @MainActor
  private func changingControls() -> NSView {
    let extra = EventButton("Extra")
    let hide = EventButton("Hide") { extra.removeFromSuperview() }
    let save = EventButton("Save")
    save.isEnabled = false
    let field = EventField("Name") { save.isEnabled = !$0.isEmpty }
    return EventColumn([field, save, hide, extra])
  }

  @MainActor
  private func borderedFixture(log: Log) -> NSView {
    let body = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
    let table = NSScrollView(frame: CGRect(x: 0, y: 160, width: 280, height: 120))
    table.documentView = Rows(log: log, withButton: true)
    body.addSubview(table)
    let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 280, height: 120))
    let button = EventButton("In scroll") { log.deleted.append("scrolled") }
    button.controlSize = .small
    scroll.documentView = EventColumn([button])
    body.addSubview(scroll)
    return body
  }

  private final class PointerView: NSView {
    private let log: Log

    init(log: Log, clicks: Int = 1) {
      self.log = log
      super.init(frame: .zero)
      let gesture = NSClickGestureRecognizer(target: self, action: #selector(tapped))
      gesture.numberOfClicksRequired = clicks
      addGestureRecognizer(gesture)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
          owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func tapped(_ gesture: NSClickGestureRecognizer) {
      log.deleted.append(gesture.numberOfClicksRequired == 2 ? "double" : "tap")
    }

    override func mouseEntered(with event: NSEvent) { log.hovered.append(event.type) }
    override func mouseExited(with event: NSEvent) { log.hovered.append(event.type) }
  }

  @MainActor
  @Suite("Offscreen events", .serialized)
  struct OffscreenEventTests {
    @Test("resting frames are the controls' frames once they stop moving, however long that takes")
    func restingFrames() {
      let screen = OffscreenWindow(
        EventColumn([EventButton("One"), EventButton("Two")]), width: 200, height: 200)
      defer { screen.close() }
      let resting = screen.restingControlFrames()
      #expect(resting.count == 2)
      #expect(resting == screen.controlFrames)
      // With no time to wait, the first read is what comes back.
      #expect(screen.restingControlFrames(timeout: 0) == resting)
    }

    @Test("an event runs in its own run loop, so stopping that loop can't stop the test runner's")
    func eventIsNested() throws {
      let recorder = MouseDownRecorder()
      let screen = OffscreenWindow(recorder, width: 200, height: 200)
      defer { screen.close() }
      try screen.click(CGPoint(x: 100, y: 100))
      // A test's stack ends at its task's async frames, so any run loop on it is a nested one.
      #expect(recorder.stack.contains { $0.contains("__CFRunLoopRun") })
    }

    @Test("clicking a list row with a drag source selects it")
    func draggableRow() throws {
      let log = Log()
      let screen = OffscreenWindow(Rows(log: log), width: 300, height: 200)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let row = table.convert(table.rect(ofRow: 1), to: screen.host)
      // On the row's text, where the drag source is.
      try screen.click(CGPoint(x: row.minX + 24, y: row.midY))
      #expect(log.picked == ["Second"])
    }

    @Test("an anchored AppKit popup is captured for the window that opened it")
    func anchoredMenu() throws {
      let anchor = MouseDownRecorder()
      let log = Log()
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

    @Test("a list row's context menu comes from the table around it")
    func rowContextMenu() throws {
      let log = Log()
      let screen = OffscreenWindow(Rows(log: log), width: 300, height: 200)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let row = table.convert(table.rect(ofRow: 0), to: screen.host)
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: row.midX, y: row.midY)))
      try screen.choose("Delete", in: menu)
      #expect(log.deleted == ["First"])
    }

    @Test("the control list follows controls enabling and going away")
    func controlsChange() throws {
      let screen = OffscreenWindow(changingControls(), width: 300, height: 300)
      defer { screen.close() }
      let before = screen.controlFrames.count
      try screen.clickControl(at: 0)
      try screen.type("a")
      let enabled = screen.controlFrames.count
      #expect(enabled == before + 1, "\(before) then \(enabled)")
      try screen.clickControl(at: 2)
      #expect(screen.controlFrames.count == enabled - 1)
    }

    @Test("bordered buttons in a list row and a scroll view are listed and clickable")
    func borderedInContainers() throws {
      let log = Log()
      let screen = OffscreenWindow(borderedFixture(log: log), width: 300, height: 300)
      defer { screen.close() }
      for index in screen.controlFrames.indices { try screen.clickControl(at: index) }
      #expect(Set(log.deleted) == ["row", "scrolled"], "\(log.deleted)")
    }

    @Test("a borderless button-style menu is listed and opens")
    func borderlessMenu() throws {
      let screen = OffscreenWindow(
        menuButton("More"),
        width: 200, height: 100)
      defer { screen.close() }
      let frame = try #require(screen.controlFrames.first)
      let menu = try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
      #expect(menu.items.map(\.title).contains("Item"))
    }

    @Test("a plain click whose menu stays open closes it and fails, rather than hanging the run")
    func plainClickOnAMenuFails() throws {
      let screen = OffscreenWindow(
        StuckMenuView(), width: 200, height: 100)
      defer { screen.close() }
      // While another app takes focus or tracks a menu of its own, this menu closes by itself and
      // the click passes: click again once that is over.
      var thrown: OffscreenWindowError?
      var started = Date()
      let deadline = Date(timeIntervalSinceNow: 30)
      while thrown == nil, Date() < deadline {
        started = Date()
        do {
          try screen.click(CGPoint(x: 100, y: 50))
          screen.settle(0.5)
        } catch let error as OffscreenWindowError {
          thrown = error
        }
      }
      #expect(thrown == .unexpectedMenu("Stuck"))
      #expect(Date().timeIntervalSince(started) < 15)
    }

    @Test("a click reaches a destructive button of any style")
    func destructiveButtons() throws {
      let log = Log()
      let screen = OffscreenWindow(
        EventColumn(
          ["Bordered", "Borderless", "Default"].map { title in
            let button = EventButton(title, bordered: title != "Borderless") {
              log.deleted.append(title.lowercased())
            }
            button.hasDestructiveAction = true
            return button
          }),
        width: 200, height: 150)
      defer { screen.close() }
      for index in screen.controlFrames.indices { try screen.clickControl(at: index) }
      #expect(log.deleted == ["bordered", "borderless", "default"])
    }

    @Test("a click reaches a tap gesture, once for each click")
    func clickReachesTapGesture() throws {
      let log = Log()
      let screen = OffscreenWindow(
        PointerView(log: log),
        width: 120, height: 80)
      defer { screen.close() }
      #expect(log.deleted.isEmpty)
      try screen.click(CGPoint(x: 60, y: 40))
      #expect(log.deleted == ["tap"])
      try screen.click(CGPoint(x: 60, y: 40))
      #expect(log.deleted == ["tap", "tap"])
    }

    @Test("a double click is two taps close together; one click is not")
    func doubleClick() throws {
      let log = Log()
      let screen = OffscreenWindow(
        PointerView(log: log, clicks: 2),
        width: 120, height: 80)
      defer { screen.close() }
      let middle = CGPoint(x: 60, y: 40)
      try screen.click(middle)
      #expect(log.deleted.isEmpty)
      screen.settle(NSEvent.doubleClickInterval + 0.1)
      try screen.doubleClick(middle)
      #expect(log.deleted == ["double"])
    }

    @Test("a stop queued as a synchronous test returns doesn't end the run")
    func stopAsSyncTestReturns() {
      let screen = OffscreenWindow(NSTextField(labelWithString: "Still"), width: 100, height: 100)
      // After close, whose run loop would otherwise take the stop.
      screen.close()
      CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        CFRunLoopStop(CFRunLoopGetMain())
      }
    }

    @Test("a click after a menu reaches a borderless button")
    func clickAfterMenu() throws {
      let log = Log()
      let screen = OffscreenWindow(
        EventColumn([
          menuButton("More"),
          EventButton("Remove", bordered: false) { log.deleted.append("remove") },
        ]),
        width: 200, height: 120)
      defer { screen.close() }
      let frames = screen.controlFrames
      _ = try screen.openMenu(CGPoint(x: frames[0].midX, y: frames[0].midY))
      try screen.clickControl(at: 1)
      #expect(log.deleted == ["remove"])
    }

    @Test("clicking a view found in the window clicks its middle")
    func clickingAView() throws {
      let log = Log()
      let screen = OffscreenWindow(
        EventButton("Whole window", bordered: false) { log.deleted.append("clicked") },
        width: 200, height: 100)
      defer { screen.close() }
      try screen.click(screen.host)
      #expect(log.deleted == ["clicked"])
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
      outer.addItem(withTitle: "Other", action: nil, keyEquivalent: "")
      outer.addItem(withTitle: "Folder", action: nil, keyEquivalent: "").submenu = inner

      try screen.choose("Deep", in: outer)
      #expect(chosen == ["Deep"])
      #expect(throws: OffscreenWindowError.notFound("Nowhere")) {
        try screen.choose("Nowhere", in: outer)
      }
    }

    @Test("opening a menu where there is none is an error")
    func noMenuToOpen() throws {
      let screen = OffscreenWindow(NSTextField(labelWithString: "Plain"), width: 100, height: 100)
      defer { screen.close() }
      #expect(throws: OffscreenWindowError.notFound("a menu")) {
        _ = try screen.openMenu(CGPoint(x: 50, y: 50))
      }
    }

    @Test("hovering a view reports entering it, and ending the hover reports leaving")
    func hover() throws {
      let log = Log()
      let screen = OffscreenWindow(PointerView(log: log), width: 200, height: 200)
      defer { screen.close() }
      try screen.hover(CGPoint(x: 100, y: 100))
      try screen.hover(CGPoint(x: 90, y: 80))
      #expect(log.hovered == [.mouseEntered])
      try screen.endHover()
      try screen.endHover()
      #expect(log.hovered == [.mouseEntered, .mouseExited])
    }
  }
#endif

#if os(macOS)
  /// Opens a context menu on a left click, which tracks until something closes it.
  private final class StuckMenuView: NSView {
    override func mouseDown(with event: NSEvent) {
      let menu = NSMenu(title: "Stuck")
      menu.addItem(withTitle: "Item", action: nil, keyEquivalent: "")
      NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
  }
#endif
