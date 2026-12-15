#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Questions with fixed answers, plans, requests the app can't answer, and the keyboard.
  @Suite("Decision card: questions and plans", .serialized)
  @MainActor
  struct DecisionChoiceCardTests {
    private let log = DecisionResponseLog()

    private func open(
      _ card: DecisionCard, model: DecisionCardModel = DecisionCardModel()
    ) -> OffscreenWindow<NSView> {
      let screen = OffscreenWindow(
        DecisionCardScreen(card: card, model: model, log: log).makeView())
      screen.settle()
      return screen
    }

    private var question: DecisionCard {
      .sample(
        title: "Response requested", detail: "Which focus?",
        kind: .choice(answerKey: "focus", options: ["Speed", "Memory", "Size"]))
    }

    @Test("Each answer sends itself")
    func everyAnswer() throws {
      for (index, answer) in ["Speed", "Memory", "Size"].enumerated() {
        log.responses = []
        let screen = open(question)
        defer { screen.close() }
        #expect(try screen.shows("Choose an option"))
        #expect(try screen.shows("Which focus?"))
        #expect(try screen.shows(answer))
        try screen.tapButton(index)
        #expect(log.responses == [.answer(value: answer)])
      }
    }

    @Test("Cancel declines the question, as the web does")
    func cancel() throws {
      let screen = open(question)
      defer { screen.close() }
      #expect(try screen.shows("Cancel"))
      try screen.tapButton(fromEnd: 0)
      #expect(log.responses == [.decline])
    }

    @Test("A read-only question offers no answer")
    func readOnly() throws {
      let screen = open(question, model: DecisionCardModel(isReadOnly: true))
      defer { screen.close() }
      #expect(try screen.shows("Speed"))
      try screen.clickEveryButton()
      #expect(log.responses.isEmpty)
    }

    // MARK: Plans

    private func plan(_ permissions: PermissionOptions = PermissionOptions()) -> DecisionCard {
      var options = permissions
      options.plan = "# Steps\n\nFirst do this."
      return .sample(title: "Review the plan", permissions: options)
    }

    @Test("A plan shows its text, and Approve plan approves it")
    func planApprove() throws {
      let screen = open(plan())
      defer { screen.close() }
      #expect(try screen.shows("Plan review"))
      #expect(try screen.shows("First do this."))
      #expect(try screen.shows("Approve plan"))
      try screen.tapButton(0)
      #expect(log.responses == [.approve])
    }

    @Test("A plan asks what should change, and sends that on rejecting it")
    func planFeedback() throws {
      var card = plan()
      card.acceptsFeedback = true
      let screen = open(card)
      defer { screen.close() }
      try screen.tapButton(2)
      #expect(try screen.shows("What should change about the plan?"))
      try screen.type("Fewer steps", intoField: 0)
      screen.settle(0.05)
      try screen.tapButton(fromEnd: 1)
      #expect(log.responses == [.declineWithFeedback(feedback: "Fewer steps")])
    }

    @Test("A plan offers auto mode alone, whichever flag allows it")
    func planAutoMode() throws {
      SystemSideEffects.reset()
      for (options, response) in [
        (PermissionOptions(allowAllEdits: true), DecisionResponse.approveAllEdits),
        (PermissionOptions(allowAutoMode: true), .approveAutoMode),
      ] {
        log.responses = []
        let screen = open(plan(options))
        defer { screen.close() }
        let menu = try screen.menu(at: 0)
        #expect(menuTitles(menu) == ["Approve and use auto mode for this session"])
        try screen.choose("Approve and use auto mode for this session", in: menu)
        screen.settle(0.3)
        #expect(log.responses == [response])
      }
    }

    // MARK: Unsupported

    @Test("A request the app can't answer says why and opens its page")
    func unsupported() throws {
      let card = DecisionCard.sample(
        title: "Sign in", detail: "Needs a browser",
        kind: .unsupported(reason: "Finish this in the browser", externalUrl: "https://a.test/ok"))
      let screen = open(card)
      defer { screen.close() }
      #expect(try screen.shows("Sign in"))
      #expect(try screen.shows("Needs a browser"))
      #expect(try screen.shows("Finish this in the browser"))
      #expect(try screen.shows("a.test"))
      // It's never opened on its own.
      #expect(log.openedURLs.isEmpty)
      try screen.tapButton(0)
      #expect(log.openedURLs == [URL(string: "https://a.test/ok")])
      #expect(log.responses.isEmpty)
    }

    @Test("An address that isn't safe to open isn't offered, nor is one that's missing")
    func unsupportedUnsafe() throws {
      for address in ["javascript:alert(1)", nil] {
        let card = DecisionCard.sample(
          title: "Sign in", kind: .unsupported(reason: "No way here", externalUrl: address))
        let screen = open(card)
        defer { screen.close() }
        #expect(try screen.shows("No way here"))
        #expect(try !screen.shows("Open approval page"))
        #expect(screen.buttons.isEmpty)
      }
    }

    @Test("Narrowing an approval wraps the same buttons without losing their actions")
    func wrappedApproval() throws {
      var card = plan()
      card.acceptsFeedback = true
      let content = DecisionCardView(card: card, respond: log.respond)
      let screen = OffscreenWindow(content.makeView(in: .init()), width: 680, height: 600)
      defer { screen.close() }
      screen.settle()
      func button(_ id: String) throws -> MacDecisionButton {
        try #require(
          screen.drawnViews.compactMap { $0 as? MacDecisionButton }.first {
            $0.accessibilityIdentifier() == id
          })
      }
      let approve = try button("decision-plan-approve-card")
      let feedback = try button("decision-plan-tell-agent-card")
      let root = try #require(screen.window.contentView)
      func middle(_ button: NSButton) -> CGFloat {
        button.convert(button.bounds, to: root).midY
      }
      #expect(abs(middle(approve) - middle(feedback)) < 2)
      screen.window.setContentSize(CGSize(width: 200, height: 600))
      screen.settle()
      #expect(try button("decision-plan-approve-card") === approve)
      #expect(middle(feedback) > middle(approve))
      try screen.click(approve)
      #expect(log.responses == [.approve])
    }

    // MARK: Command-Return

    private func shortcutScreen(
      _ owner: String?, isLive: Bool = true, card: DecisionCard = .sample(detail: "Do it")
    ) -> OffscreenWindow<NSView> {
      let root = DecisionCardScreen(card: card, model: DecisionCardModel(), log: log).makeView(
        in: NativeViewContext().decisionApproveShortcut(owner, isLive: isLive))
      let screen = OffscreenWindow(root)
      screen.settle()
      return screen
    }

    private func pressCommandReturn(_ screen: OffscreenWindow<NSView>) throws -> Bool {
      try screen.pressShortcut(
        keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
    }

    @Test("Command-Return approves the one card that owns it, and the button shows it")
    func shortcut() throws {
      let screen = shortcutScreen("card")
      defer { screen.close() }
      #expect(try screen.shows("\u{2318}\u{21A9}"))
      #expect(try pressCommandReturn(screen))
      #expect(log.responses == [.approve])
    }

    @Test("An ordinary Return does not approve a request that owns Command-Return")
    func plainReturn() throws {
      let screen = shortcutScreen("card")
      defer { screen.close() }
      _ = try screen.pressShortcut(keyCode: ComposerKey.returnKey, characters: "\r", modifiers: [])
      #expect(log.responses.isEmpty)
    }

    @Test("Command-Return does nothing on another card, or while the shortcut isn't live")
    func shortcutElsewhere() throws {
      for (owner, isLive) in [("other", true), ("card", false), (nil, true)] {
        let screen = shortcutScreen(owner, isLive: isLive)
        defer { screen.close() }
        #expect(try !screen.shows("\u{2318}\u{21A9}"))
        _ = try pressCommandReturn(screen)
        #expect(log.responses.isEmpty)
      }
    }

    @Test("While a reply is open Command-Return no longer approves")
    func shortcutWhileReplying() throws {
      let screen = shortcutScreen("card", card: .sample(detail: "Do it", acceptsFeedback: true))
      defer { screen.close() }
      try screen.tapButton(2)
      #expect(try !screen.shows("\u{2318}\u{21A9}"))
      _ = try pressCommandReturn(screen)
      #expect(log.responses.isEmpty)
    }
  }

  extension DecisionChoiceCardTests {
    @Test("The native answer is reachable at its visible center and by accessibility")
    func mountedOption() throws {
      let screen = open(question)
      defer { screen.close() }
      let button = try #require(
        screen.allViews.compactMap { $0 as? MacDecisionButton }.first {
          $0.accessibilityIdentifier() == "decision-option-card-1"
        })
      let root = try #require(screen.window.contentView)
      let center = unsafe button.convert(
        CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: root.superview)
      let hit = try #require(root.hitTest(center))
      #expect(hit === button || hit.isDescendant(of: button))
      #expect(button.accessibilityRole() == .button)
      #expect(button.accessibilityLabel() == "Memory" || button.accessibilityTitle() == "Memory")
      #expect(button.accessibilityPerformPress())
      #expect(log.responses == [.answer(value: "Memory")])
    }

    @Test("Native options retain the same buttons across updates and act on the current answers")
    func optionReuse() throws {
      let view = DecisionOptionsView(frame: CGRect(x: 0, y: 0, width: 240, height: 180))
      var environment = NativeViewContext()
      var earlier: [DecisionResponse] = []
      var latest: [DecisionResponse] = []
      view.update(
        DecisionOptions(options: ["One", "Two"], cardID: "first", expanded: true, enabled: true) {
          earlier.append($0)
        }, environment: environment)
      let second = try #require(view.subviews[1] as? NSButton)
      second.performClick(nil)
      #expect(earlier == [.answer(value: "Two")])
      let long = String(repeating: "Long answer ", count: 9)
      view.update(
        DecisionOptions(options: ["One", long], cardID: "next", expanded: true, enabled: false) {
          latest.append($0)
        }, environment: environment)
      #expect(view.subviews[1] === second)
      #expect(second.accessibilityIdentifier() == "decision-option-next-1")
      #expect(!second.isEnabled)
      second.performClick(nil)
      #expect(latest.isEmpty)
      #expect(view.size(at: 96).height > view.size(at: 240).height)
      environment.layoutDirection = .rightToLeft
      view.update(
        DecisionOptions(options: ["One", "New"], cardID: "next", expanded: false, enabled: true) {
          latest.append($0)
        }, environment: environment)
      view.layoutSubtreeIfNeeded()
      #expect(second.frame.maxX <= view.subviews[0].frame.minX)
      second.performClick(nil)
      #expect(latest == [.answer(value: "New")])
      #expect(earlier == [.answer(value: "Two")])
    }

    @Test("Releasing outside or after the answer changes cancels a pending click")
    func canceledPress() throws {
      let view = DecisionOptionsView(frame: CGRect(x: 0, y: 0, width: 180, height: 100))
      func show(_ title: String) {
        view.update(
          DecisionOptions(options: [title], cardID: "card", expanded: true, enabled: true) {
            log.responses.append($0)
          }, environment: NativeViewContext())
      }
      show("First")
      view.layoutSubtreeIfNeeded()
      let button = try #require(view.subviews.first as? MacDecisionButton)
      func event(_ type: NSEvent.EventType, horizontal: CGFloat) throws -> NSEvent {
        let location = button.convert(CGPoint(x: horizontal, y: button.bounds.midY), to: nil)
        return try #require(
          NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      }
      let down = try event(.leftMouseDown, horizontal: 10)
      button.mouseDown(with: down)
      button.mouseDragged(with: try event(.leftMouseDragged, horizontal: -10))
      button.mouseUp(with: try event(.leftMouseUp, horizontal: -10))
      button.mouseDown(with: down)
      show("Replacement")
      button.mouseUp(with: try event(.leftMouseUp, horizontal: 10))
      #expect(log.responses.isEmpty)
    }

  }
#endif
