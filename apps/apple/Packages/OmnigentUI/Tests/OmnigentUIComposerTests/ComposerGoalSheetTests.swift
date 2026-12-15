#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The goal sheet. Its last buttons, in order: Clear, Pause or Resume, Cancel, then submit
  /// while it can be pressed: a disabled button isn't in `buttons`.
  @Suite("Composer: goal sheet", .serialized)
  @MainActor
  struct ComposerGoalSheetTests {
    private final class Log {
      var events: [String] = []
    }
    private let log = Log()

    private func open(_ state: GoalSheetState) -> OffscreenWindow<NSView> {
      let log = log
      return OffscreenWindow(
        GoalSheet(
          state: state,
          actions: GoalSheetActions(
            submit: { log.events.append("submit:\($0):\($1.map(String.init) ?? "none")") },
            setActive: { log.events.append("active:\($0)") },
            clear: { log.events.append("clear") },
            dismiss: { log.events.append("dismiss") })
        ).makeView(in: .init()))
    }

    private func objective(_ screen: OffscreenWindow<NSView>) throws -> NSTextView {
      try #require(
        screen.drawnViews.compactMap { $0 as? NSTextView }.first {
          $0.accessibilityIdentifier() == "goal-objective"
        })
    }

    private func enter(_ text: String, in screen: OffscreenWindow<NSView>) async throws {
      let editor = try objective(screen)
      try #require(screen.activeWindow.makeFirstResponder(editor))
      try screen.type(text)
      await screen.settleTasks()
      #expect(editor.string == text)
    }

    @Test("a new goal needs an objective, then saves it with its budget")
    func setGoal() async throws {
      let screen = open(GoalSheetState(mode: .managed(goal: nil)))
      defer { screen.close() }
      #expect(try screen.shows("Set a goal"))
      #expect(try screen.shows("Set Goal"))
      let withoutSave = screen.buttons.count
      try await enter("Ship it", in: screen)
      try screen.type("1,000", intoField: 0)
      await screen.settleTasks()
      #expect(screen.buttons.count == withoutSave + 1)
      try screen.tapButton(fromEnd: 0)
      #expect(log.events == ["submit:Ship it:1000"])
    }

    @Test("a budget that isn't a number blocks the save; none means no limit")
    func budget() async throws {
      let screen = open(GoalSheetState(mode: .managed(goal: nil)))
      defer { screen.close() }
      let withoutSave = screen.buttons.count
      try await enter("Ship it", in: screen)
      try screen.type("lots", intoField: 0)
      await screen.settleTasks()
      #expect(screen.buttons.count == withoutSave, "still no Save")
      let plain = open(GoalSheetState(mode: .managed(goal: nil)))
      defer { plain.close() }
      try await enter("Ship it", in: plain)
      try plain.tapButton(fromEnd: 0)
      #expect(log.events == ["submit:Ship it:none"])
    }

    @Test("Return saves and Esc cancels")
    func keyboard() async throws {
      let screen = open(GoalSheetState(mode: .managed(goal: nil)))
      defer { screen.close() }
      try await enter("Ship it", in: screen)
      #expect(try screen.pressShortcut(keyCode: 36, characters: "\r", modifiers: []))
      #expect(log.events == ["submit:Ship it:none"])
      #expect(try screen.pressShortcut(keyCode: 53, characters: "\u{1B}", modifiers: []))
      #expect(log.events.last == "dismiss")
    }

    @Test("a running goal shows its progress and offers Pause, Clear and Update")
    func runningGoal() throws {
      let goal = ComposerGoal(
        objective: "Ship it", status: "active", usage: "10 / 100 tokens", tokenBudget: 100,
        canPause: true)
      let screen = open(GoalSheetState(mode: .managed(goal: goal)))
      defer { screen.close() }
      #expect(try screen.shows("Goal"))
      #expect(try screen.shows("10 / 100 tokens"))
      #expect(try screen.shows("Update Goal"))
      #expect(try screen.shows("Clear Goal"))
      try screen.tapButton(fromEnd: 3)
      try screen.tapButton(fromEnd: 2)
      try screen.tapButton(fromEnd: 1)
      try screen.tapButton(fromEnd: 0)
      #expect(log.events == ["clear", "active:false", "dismiss", "submit:Ship it:100"])
    }

    @Test("A goal arriving after the sheet opens updates untouched fields and preserves an edit")
    func lateGoalWhileEditing() async throws {
      let screen = open(GoalSheetState(mode: .managed(goal: nil)))
      defer { screen.close() }
      try await enter("My new objective", in: screen)
      let goal = ComposerGoal(objective: "Remote objective", status: "paused", tokenBudget: 500)
      GoalSheet(
        state: GoalSheetState(mode: .managed(goal: goal)),
        actions: GoalSheetActions(submit: { _, _ in }, dismiss: {})
      ).update(try #require(screen.host.subviews.first), in: .init())
      await screen.settleTasks()
      #expect(try screen.shows("Paused"))
      #expect(try objective(screen).string == "My new objective")
      #expect(screen.fields.map(\.stringValue) == ["500"])
    }

    @Test("a paused goal offers Resume; one that can do neither offers only Clear")
    func pausedGoal() throws {
      let paused = open(
        GoalSheetState(
          mode: .managed(goal: ComposerGoal(objective: "O", status: "paused", canResume: true))))
      defer { paused.close() }
      #expect(try paused.shows("Resume"))
      try paused.tapButton(fromEnd: 2)
      #expect(log.events == ["active:true"])
      let done = open(
        GoalSheetState(mode: .managed(goal: ComposerGoal(objective: "O", status: "done"))))
      defer { done.close() }
      #expect(try done.shows("Clear Goal"))
      #expect(try !done.shows("Pause"))
      #expect(try !done.shows("Resume"))
      // Clear Goal, Cancel, Update Goal.
      try done.tapButton(fromEnd: 2)
      #expect(log.events == ["active:true", "clear"])
    }

    @Test("a /goal harness starts one by command, without a budget")
    func commandGoal() async throws {
      let screen = open(GoalSheetState(mode: .command(backend: "Claude")))
      defer { screen.close() }
      #expect(try screen.shows("Start a Claude goal"))
      #expect(try screen.shows("Start Goal"))
      #expect(!screen.drawnViews.contains { $0.accessibilityIdentifier() == "goal-token-budget" })
      try await enter("Done", in: screen)
      try screen.tapButton(fromEnd: 0)
      #expect(log.events == ["submit:Done:none"])
    }

    @Test("A reported Claude goal shows its status and clears through the command control")
    func reportedCommandGoal() throws {
      let goal = ComposerGoal(objective: "Finish the review", status: "active")
      let state = GoalSheetState(mode: .command(backend: "Claude", goal: goal))
      let screen = open(state)
      defer { screen.close() }
      #expect(try screen.shows("Claude goal"))
      #expect(try screen.shows("Active"))
      #expect(try !screen.shows("Pause"))
      #expect(try !screen.shows("Token budget"))
      #expect(try objective(screen).string == goal.objective)
      try screen.tapButton(fromEnd: 2)
      #expect(log.events == ["clear"])

      var readOnly = state
      readOnly.isReadOnly = true
      let viewer = open(readOnly)
      defer { viewer.close() }
      #expect(try viewer.shows("Active"))
      #expect(try !viewer.shows("Clear Goal"))
      #expect(viewer.buttons.count == 1)
    }

    @Test("while busy nothing saves, and a failure says why")
    func busyAndFailed() throws {
      let goal = ComposerGoal(objective: "O", status: "active", canPause: true)
      let screen = open(
        GoalSheetState(mode: .managed(goal: goal), isBusy: true, errorMessage: "No network."))
      defer { screen.close() }
      #expect(try screen.shows("No network."))
      #expect(screen.allViews.contains { $0 is NSProgressIndicator })
      try screen.tapButton(fromEnd: 0)
      #expect(log.events == ["dismiss"], "Cancel is all that's left")
    }

    @Test("a viewer who can only read the goal has no way to change it")
    func readOnly() throws {
      let goal = ComposerGoal(objective: "O", status: "active", canPause: true)
      let screen = open(GoalSheetState(mode: .managed(goal: goal), isReadOnly: true))
      defer { screen.close() }
      #expect(try screen.shows("Status"))
      #expect(try !screen.shows("Clear Goal"))
      #expect(try !screen.shows("Pause"))
    }
  }
#endif
