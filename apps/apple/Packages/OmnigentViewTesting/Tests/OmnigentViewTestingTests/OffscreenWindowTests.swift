#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentViewTesting

  /// A lazy stack whose one row changes identity.
  @MainActor
  private func swappedRows() -> NSView {
    let swap = EventButton("Swap")
    let scroll = NSScrollView()
    let column = EventColumn([swap, scroll])
    let oldRow = EventButton("first")
    let newRow = EventButton("second")
    scroll.documentView = EventColumn([oldRow, newRow])
    newRow.isHidden = true
    swap.performAction = { _ in
      oldRow.isHidden = true
      newRow.frame = oldRow.frame
      newRow.isHidden = false
    }
    return column
  }

  @MainActor
  private func shownAndHidden() -> NSView {
    let shown = NSScrollView()
    shown.documentView = NSTextField(labelWithString: "shown")
    let hidden = NSScrollView()
    hidden.documentView = NSTextField(labelWithString: "hidden")
    hidden.alphaValue = 0
    return EventColumn([shown, hidden])
  }

  @MainActor
  private final class Taps {
    var log: [String] = []
  }

  @MainActor
  private func controls(taps: Taps) -> NSView {
    let toggle = EventButton("Switch")
    toggle.setButtonType(.switch)
    toggle.performAction = { taps.log.append("toggle \($0.state == .on)") }
    let context = NSView()
    context.menu = eventMenu("Rename") { taps.log.append("rename") }
    return EventColumn([
      EventButton("Default") { taps.log.append("default") },
      EventButton("Plain", bordered: false) { taps.log.append("plain") },
      NSView(), toggle,
      EventField("Field") { taps.log.append("text \($0)") }, context,
      menuButton("Actions", item: "Archive") { taps.log.append("archive") },
    ])
  }

  @MainActor
  private func everyStyle(taps: Taps) -> NSView {
    let scroll = NSScrollView()
    let scrolled = EventButton("Scrolled", bordered: false) { taps.log.append("scrolled") }
    scrolled.frame = CGRect(x: 0, y: 0, width: 180, height: 28)
    scroll.documentView = scrolled
    let row = NSView()
    for (index, title) in ["Left", "Middle", "Right"].enumerated() {
      let button = EventButton(title, bordered: index == 2) { taps.log.append(title.lowercased()) }
      button.frame = CGRect(x: 88 * index, y: 0, width: 84, height: 28)
      row.addSubview(button)
    }
    let check = EventButton("Check") { taps.log.append("check") }
    check.setButtonType(.switch)
    let press = EventButton("Press") { taps.log.append("press") }
    press.setButtonType(.toggle)
    return EventColumn(
      [
        scroll, row, check, press, menuButton("Menu") { taps.log.append("item") },
        EventField("Field"),
      ], width: 300)
  }

  @MainActor
  @Suite("A view in an offscreen window takes real input", .serialized)
  struct OffscreenWindowTests {
    @Test("Leaving a text view delivers a tracking event to AppKit")
    func hoverOverText() throws {
      let text = NSTextView(frame: .zero)
      text.string = "Selectable text"
      let screen = OffscreenWindow(text, width: 180, height: 80)
      defer { screen.close() }
      let point = CGPoint(x: 20, y: 10)
      try screen.hover(point)
      try screen.hover(CGPoint(x: -10, y: -10))
      try screen.hover(point)
      try screen.endHover()
      #expect(text.string == "Selectable text")
    }

    @Test("the runner's loop keeps going after a stop while a test is suspended")
    func stopWhileSuspended() async throws {
      let screen = OffscreenWindow(NSTextField(labelWithString: "Still"), width: 100, height: 100)
      defer { screen.close() }
      // Long enough for the shield's retry to find the runner's loop.
      try await Task.sleep(for: .milliseconds(60))
      CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        CFRunLoopStop(CFRunLoopGetMain())
      }
      CFRunLoopWakeUp(CFRunLoopGetMain())
      try await Task.sleep(for: .milliseconds(20))
      #expect(screen.window.isVisible, "the process is still here to check")
    }

    @Test("only the runner's loop itself is taken over, never one inside a test")
    func shieldChoosesItsLoop() {
      let drain = "libswift_Concurrency swift_task_asyncMainDrainQueue + 40"
      let job = "CoreFoundation __CFRUNLOOP_IS_SERVICING_THE_MAIN_DISPATCH_QUEUE__ + 16"
      #expect(RunnerLoopShield.isDirectlyOnRunnerLoop(callStack: ["timer", drain]))
      #expect(!RunnerLoopShield.isDirectlyOnRunnerLoop(callStack: ["timer", job, drain]))
      #expect(!RunnerLoopShield.isDirectlyOnRunnerLoop(callStack: ["timer", "completeTask"]))
    }

    @Test("a window doesn't animate: the animation's end would stop the test runner's run loop")
    func windowsDontAnimate() {
      let screen = OffscreenWindow(NSTextField(labelWithString: "Still"), width: 100, height: 100)
      defer { screen.close() }
      #expect(screen.window.animationBehavior == .none)
    }

    @Test("a window given a title bar, for its toolbar, stays off every display")
    func titledStaysOffscreen() {
      let screen = OffscreenWindow(NSTextField(labelWithString: "Still"), width: 300, height: 200)
      defer { screen.close() }
      let frame = screen.window.frame
      screen.window.styleMask = [.titled, .resizable, .fullSizeContentView]
      screen.settle()
      #expect(screen.window.frame == frame)
    }

    @Test("a window made with a title bar is the size asked for, off every display")
    func titledFromTheStart() {
      let screen = OffscreenWindow(
        NSView(), width: 300, height: 200, styleMask: [.titled, .fullSizeContentView])
      defer { screen.close() }
      #expect(screen.window.frame.size == CGSize(width: 300, height: 200))
      #expect(screen.window.frame.maxX < 0)
      #expect(screen.window.styleMask.contains([.titled, .fullSizeContentView]))
    }

    @Test("opening a menu where there is none is an error")
    func noMenu() {
      let screen = OffscreenWindow(NSTextField(labelWithString: "Still"), width: 100, height: 100)
      defer { screen.close() }
      #expect(throws: OffscreenWindowError.notFound("a menu")) {
        try screen.openMenu(CGPoint(x: 50, y: 50))
      }
    }

    @Test("a click reaches each kind of control")
    func clicks() throws {
      let taps = Taps()
      let screen = OffscreenWindow(controls(taps: taps), width: 200, height: 280)
      defer { screen.close() }
      #expect(!screen.window.occlusionState.contains(.visible) || screen.window.frame.minX < 0)
      try screen.click(CGPoint(x: 100, y: 20))
      try screen.click(CGPoint(x: 100, y: 60))
      try screen.click(CGPoint(x: 100, y: 100))
      try screen.click(CGPoint(x: 100, y: 140))
      #expect(taps.log == ["default", "plain", "toggle true"])
    }

    @Test("typing reaches the focused field and controls are found in order")
    func typing() throws {
      let taps = Taps()
      let screen = OffscreenWindow(controls(taps: taps), width: 200, height: 280)
      defer { screen.close() }
      try screen.click(CGPoint(x: 100, y: 180))
      try screen.type("hi")
      #expect(taps.log == ["text h", "text hi"])
      try screen.clickControl(at: 0)
      #expect(taps.log.last == "default")
      #expect(throws: OffscreenWindowError.self) { try screen.clickControl(at: 99) }
    }

    @Test("controls of every style are listed once, in reading order")
    func controlOrder() throws {
      let taps = Taps()
      let screen = OffscreenWindow(everyStyle(taps: taps), width: 300, height: 260)
      defer { screen.close() }
      let frames = screen.controlFrames
      #expect(frames.count == 8, "\(frames)")
      for index in [0, 1, 2, 3, 4, 5] { try screen.clickControl(at: index) }
      #expect(taps.log == ["scrolled", "left", "middle", "right", "check", "press"])
      let menu = try screen.openMenu(CGPoint(x: frames[6].midX, y: frames[6].midY))
      #expect(menu.items.map(\.title).contains("Item"))
      try screen.click(CGPoint(x: frames[7].midX, y: frames[7].midY))
      try screen.type("a")
      #expect(screen.window.firstResponder is NSText)
    }

    @Test("the controls of a row kept hidden for reuse aren't listed")
    func droppedRowControls() throws {
      let screen = OffscreenWindow(swappedRows(), width: 300, height: 200)
      defer { screen.close() }
      #expect(screen.controlFrames.count == 2, "the swap button and the row's")
      try screen.clickControl(at: 0)
      #expect(screen.controlFrames.count == 2, "\(screen.controlFrames)")
    }

    @Test("a view drawn at no opacity is among all the views and not among the drawn ones")
    func drawnViews() {
      let screen = OffscreenWindow(shownAndHidden(), width: 200, height: 200)
      defer { screen.close() }
      #expect(screen.allViews.count { $0 is NSScrollView } == 2)
      #expect(screen.drawnViews.count { $0 is NSScrollView } == 1)
    }

    @Test("a context menu can be read and chosen from without opening it")
    func contextMenu() throws {
      let taps = Taps()
      let screen = OffscreenWindow(controls(taps: taps), width: 200, height: 280)
      defer { screen.close() }
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: 100, y: 220)))
      #expect(menu.items.map(\.title) == ["Rename"])
      try screen.choose("Rename", in: menu)
      #expect(taps.log == ["rename"])
    }

    @Test("a menu opens, closes at once and can be chosen from", .timeLimit(.minutes(1)))
    func menu() throws {
      let taps = Taps()
      let screen = OffscreenWindow(controls(taps: taps), width: 200, height: 280)
      defer { screen.close() }
      let menu = try screen.openMenu(CGPoint(x: 100, y: 260))
      #expect(menu.items.map(\.title).contains("Archive"))
      try screen.choose("Archive", in: menu)
      #expect(taps.log == ["archive"])
    }
  }
#endif
