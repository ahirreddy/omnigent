#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Mac task progress", .serialized)
  struct MacTaskProgressTests {
    @Test("A segment jumps to its task in the mounted inspector")
    func inspectorJump() async throws {
      let rows = (1...50).map { number in
        TaskRowState(
          id: "step-\(number)", number: number, name: "Check \(number)",
          state: .ready, stateLabel: "Ready")
      }
      let state = TaskListState(summary: "Progress", fromPlan: true, rows: rows)
      let screen = OffscreenWindow(
        TasksPanel(
          content: TasksPanelContent(
            state: .loaded(state), perform: { _, _ in }, stop: {}, continuePlan: {},
            showInChat: { _ in }, retry: {}, shown: {})
        ).makeView(), width: 420, height: 400)
      defer { screen.close() }
      let strip = try #require(screen.allViews.compactMap { $0 as? MacTaskProgressView }.first)
      let button = strip.buttons[44]
      let identifier = "tasks-segment-step-45"
      #expect(button.accessibilityIdentifier() == identifier)
      _ = try screen.withAccessibilityTree { try screen.accessibilityElement(identifier) }
      #expect(button.accessibilityLabel() == "Task 45, Check 45: Ready")
      #expect(button.toolTip == "Task 45 of 50: Check 45 · Ready")
      #expect(screen.window.makeFirstResponder(button))
      try screen.press(keyCode: 49, characters: " ")
      await screen.settleTasks()
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      #expect(NSLocationInRange(45, table.rows(in: table.visibleRect)))
    }

    @Test("Retained workflow steps follow their run, reorder, direction, and available action")
    func runActions() throws {
      var run = WorkflowRunRowState(
        id: "run", sessionID: "first", title: "Release", startedAt: .now,
        glyph: .running, stateLabel: "Running")
      run.steps = [
        WorkflowStepState(id: "build", number: 1, name: "Build"),
        WorkflowStepState(id: "test", number: 2, name: "Test"),
      ]
      run.steps[0].action = TaskMenuItem(kind: .stop, title: "Stop")
      var calls: [String] = []
      var actions = WorkflowDetailActions()
      actions.openTask = { calls.append("\($0) \($1)") }
      actions.taskAction = { calls.append("\($0) \($1) \($2.rawValue)") }
      var context = NativeViewContext()
      let host = WorkflowRunStrip(run: run, actions: actions).makeView(in: context)
      let screen = OffscreenWindow(host, width: 240, height: 80)
      defer { screen.close() }
      let strip = try #require(screen.allViews.compactMap { $0 as? MacTaskProgressView }.first)
      let button = strip.buttons[0]
      #expect(button.frame.minX < strip.buttons[1].frame.minX)
      try screen.click(button)
      let stale = try #require(button.menu(for: NSEvent()))
      #expect(screen.window.makeFirstResponder(button))
      run.steps.reverse()
      run.id = "replacement"
      run.sessionID = "second"
      run.steps[1].action = TaskMenuItem(kind: .retry, title: "Retry")
      context.layoutDirection = .rightToLeft
      WorkflowRunStrip(run: run, actions: actions).update(host, in: context)
      screen.settle()
      #expect(strip.buttons[1] === button)
      #expect(screen.window.firstResponder === button)
      #expect(button.frame.minX < strip.buttons[0].frame.minX)
      #expect(button.accessibilityIdentifier() == "workflow-run-segment-replacement-build")
      #expect(button.accessibilityPerformPress())
      stale.performActionForItem(at: 0)
      let menu = try #require(button.menu(for: NSEvent()))
      #expect(menu.items.map(\.title) == ["Retry"])
      menu.performActionForItem(at: 0)
      #expect(calls == ["first build", "second build", "replacement build retry"])
    }
  }
#endif
