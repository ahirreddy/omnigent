#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentViewTesting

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
  @Suite("A view in an offscreen window takes real input", .serialized)
  struct OffscreenWindowTests {
    @Test("only the runner's loop itself is taken over, never one inside a test")
    func shieldChoosesItsLoop() {
      let drain = "libswift_Concurrency swift_task_asyncMainDrainQueue + 40"
      let job = "CoreFoundation __CFRUNLOOP_IS_SERVICING_THE_MAIN_DISPATCH_QUEUE__ + 16"
      #expect(RunnerLoopShield.isDirectlyOnRunnerLoop(callStack: ["timer", drain]))
      #expect(!RunnerLoopShield.isDirectlyOnRunnerLoop(callStack: ["timer", job, drain]))
      #expect(!RunnerLoopShield.isDirectlyOnRunnerLoop(callStack: ["timer", "completeTask"]))
    }

    @Test("a click reaches buttons and toggles, and typing reaches the focused field")
    func clicksAndTyping() throws {
      let taps = Taps()
      let screen = OffscreenWindow(controls(taps: taps), width: 200, height: 280)
      defer { screen.close() }
      #expect(!screen.window.occlusionState.contains(.visible) || screen.window.frame.minX < 0)
      try screen.click(CGPoint(x: 100, y: 20))
      try screen.click(CGPoint(x: 100, y: 60))
      try screen.click(CGPoint(x: 100, y: 140))
      try screen.click(CGPoint(x: 100, y: 180))
      try screen.type("hi")
      #expect(taps.log == ["default", "plain", "toggle true", "text h", "text hi"])
      #expect(throws: OffscreenWindowError.self) { try screen.clickControl(at: 99) }
    }

    @Test("transparent views are excluded from drawnViews")
    func drawnViews() {
      let shown = NSScrollView()
      let hidden = NSScrollView()
      hidden.alphaValue = 0
      let screen = OffscreenWindow(EventColumn([shown, hidden]), width: 200, height: 200)
      defer { screen.close() }
      #expect(screen.allViews.count { $0 is NSScrollView } == 2)
      #expect(screen.drawnViews.count { $0 is NSScrollView } == 1)
    }

    @Test("context and popup menus can be read and chosen from", .timeLimit(.minutes(1)))
    func menus() throws {
      let taps = Taps()
      let screen = OffscreenWindow(controls(taps: taps), width: 200, height: 280)
      defer { screen.close() }
      let context = try #require(try screen.contextMenu(at: CGPoint(x: 100, y: 220)))
      try screen.choose("Rename", in: context)
      let popup = try screen.openMenu(CGPoint(x: 100, y: 260))
      try screen.choose("Archive", in: popup)
      #expect(taps.log == ["rename", "archive"])
    }
  }
#endif
