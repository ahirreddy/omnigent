#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// A request waiting on the reader in the table transcript's last row: where opening leaves
  /// the reader, and how the keyboard reaches its card.
  @Suite("Transcript table requests", .serialized)
  @MainActor
  struct TranscriptTableRequestTests {
    static let width: CGFloat = 900
    static let height: CGFloat = 500

    init() {
      SystemSideEffects.reset()
    }

    /// Three turns, the last too long to fit the window, waiting on `decisions`.
    private func state(_ decisions: [DecisionCard] = []) -> ConversationViewState {
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(3, startingAt: 10))
      state.decisions = decisions
      return state
    }

    private var approval: DecisionCard {
      DecisionCard(
        id: "card", carryingSessionId: TranscriptFixture.header.id, title: "Apply the change?",
        detail: "Do it", kind: .approval)
    }

    /// A form asking for one optional field, so Submit can be pressed at once.
    private var form: DecisionCard {
      DecisionCard(
        id: "card", carryingSessionId: TranscriptFixture.header.id, title: "Name the change",
        detail: "",
        kind: .form(fields: [FormField(key: "title", title: "Title", kind: .text, required: false)])
      )
    }

    /// The table over `state` in a window, reporting its inline cards to `surfaces`.
    private func screen(
      _ state: ConversationViewState, surfaces: DecisionSurfaces,
      actions: ConversationActions = ConversationActions()
    ) async throws -> (TranscriptScrollDriver, TranscriptTableController) {
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: LiveConversation(state), actions: actions).makeView(
            in: context.setting(\.decisionSurfaces, surfaces))
        },
        width: Self.width, height: Self.height)
      try await letOpeningEnd(window)
      let driver = TranscriptScrollDriver(screen: window)
      return (driver, try #require(driver.tableController))
    }

    @Test("Opening a session waiting on a request shows the request's actions, not its question")
    func opensAtThePendingRequest() async throws {
      // Without the request, the latest turn does not fit and opening frames its question.
      let (framedDriver, framed) = try await screen(state(), surfaces: DecisionSurfaces())
      framedDriver.screen.close()
      #expect(framed.readingAnchor()?.id == "u12")
      #expect(!framed.follow.follows)

      let surfaces = DecisionSurfaces()
      let (driver, controller) = try await screen(state([approval]), surfaces: surfaces)
      let window = driver.screen
      defer { window.close() }
      #expect(abs(driver.offset - driver.maximumOffset) < 1)
      #expect(controller.follow.follows)
      #expect(!controller.follow.pill.isShown)
      let approve = try window.withAccessibilityTree {
        try window.accessibilityFrame("approval-approve-card")
      }
      #expect(approve.minY >= 0 && approve.maxY <= Self.height, "Approve at \(approve)")
      #expect(surfaces.visibility.approvable == ["card"])
    }

    @Test("Scrolling and typing keep the same inline question editor focused")
    func inlineQuestionKeepsFocus() async throws {
      let surfaces = DecisionSurfaces()
      var actions = ConversationActions()
      actions.respond = { _, _ in Issue.record("Typing submitted the form") }
      let (driver, controller) = try await screen(
        state([form]), surfaces: surfaces, actions: actions)
      let window = driver.screen
      defer { window.close() }
      let card = try #require(controller.realizedCell(at: controller.model.rows.count - 1))
      let editor = try #require(
        window.allViews.compactMap { $0 as? NSTextView }.first { $0.isDescendant(of: card) })
      try #require(window.window.makeFirstResponder(editor))
      try window.type("a")
      await window.settleTasks()
      #expect(window.window.firstResponder === editor)
      let position = try #require(controller.tableViewport.footer)
      driver.move(to: driver.offset - 8)
      await window.settleTasks()
      #expect(controller.tableViewport.footer != position)
      #expect(surfaces.visibility.onScreen == [form.id])
      #expect(window.window.firstResponder === editor)
      // A conversation refresh republishes the environment even when the form is unchanged.
      let values = try #require(controller.environment.values)
      controller.environment.values = values
      await window.settleTasks()
      #expect(window.window.firstResponder === editor)
      try window.type("b")
      await window.settleTasks()
      #expect(editor.string == "ab")
      #expect(window.window.firstResponder === editor)
    }

    /// Presses Tab, or Shift-Tab, as the keyboard does; returns the view that then has it.
    private func tab(_ window: OffscreenWindow<NSView>, backward: Bool = false) throws -> NSView? {
      try window.press(
        keyCode: 48, characters: backward ? "\u{19}" : "\t", modifiers: backward ? .shift : [])
      return window.activeWindow.firstResponder as? NSView
    }

    @Test(
      "Tab reaches and leaves the request without editing its answer", arguments: [true, false])
    func tabReachesTheRequestCard(fullKeyboardAccess: Bool) async throws {
      let assistive = TranscriptTableTextCell.assistive
      defer { TranscriptTableTextCell.assistive = assistive }
      TranscriptTableTextCell.assistive.keyboardNavigates = { fullKeyboardAccess }
      var actions = ConversationActions()
      actions.respond = { _, _ in }
      let (driver, controller) = try await screen(
        state([form]), surfaces: DecisionSurfaces(), actions: actions)
      let window = driver.screen
      defer { window.close() }
      let last = controller.model.rows.count - 1
      let card = try #require(controller.realizedCell(at: last))
      let answer = try #require(controller.realizedCell(at: last - 1))
      // Give the isolated transcript a field to tab from and return to, like the composer.
      let outside = NSTextField(frame: NSRect(x: 2, y: Self.height - 32, width: 70, height: 26))
      window.host.addSubview(outside)
      window.activeWindow.recalculateKeyViewLoop()
      window.settle()
      try #require(window.activeWindow.makeFirstResponder(outside))

      if fullKeyboardAccess {
        let first = try tab(window)
        #expect(first?.isDescendant(of: answer) == true)
      }
      let editor = try #require(try tab(window) as? NSTextView)
      try #require(editor.isDescendant(of: card))
      try window.type("draft")
      let back = try tab(window, backward: true)
      if fullKeyboardAccess {
        #expect(back?.isDescendant(of: answer) == true)
      } else {
        #expect(back === outside.currentEditor())
      }
      let again = try tab(window)
      #expect(again === editor)
      var left = false
      for _ in 0..<8 where !left {
        let next = try tab(window)
        left = next != nil && next === outside.currentEditor()
      }
      #expect(left)
      let reverse = try tab(window, backward: true)
      #expect(reverse?.isDescendant(of: card) == true)
      #expect(editor.string == "draft")
    }
  }
#endif
