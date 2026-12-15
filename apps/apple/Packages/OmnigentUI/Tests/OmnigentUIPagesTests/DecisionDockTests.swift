#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Observation
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The conversation a dock shows, which a test changes as the app's store would.
  @MainActor @Observable
  final class DecisionDockModelHost {
    var state: ConversationViewState

    init(_ state: ConversationViewState) { self.state = state }
  }

  /// Every response and link the dock passes on.
  @MainActor
  final class DecisionDockLog {
    var responses: [String] = []
    var openedURLs: [URL] = []

    var actions: ConversationActions {
      ConversationActions(
        openURL: { [self] in openedURLs.append($0) },
        respond: { [self] card, response in responses.append("\(card.id):\(response.summary)") })
    }
  }

  /// A dock as the conversation screen hosts it.
  struct DecisionDockScreen {
    let host: DecisionDockModelHost
    let actions: ConversationActions
    var layoutWidth = LayoutWidth.regular
    var startsExpanded = false
    var surfaces: DecisionSurfaces?
    var drafts: DecisionDrafts?
    var owner: CommandReturnOwner?
    var rightToLeft = false

    func makeView() -> NSView {
      var values = NativeViewContext()
      values.layoutWidth = layoutWidth
      values.decisionDockStartsExpanded = startsExpanded
      values.commandReturnOwner = owner
      values.decisionSurfaces = surfaces
      values.decisionDrafts = drafts
      values.conversationActions = actions
      values.isRightToLeft = rightToLeft
      let slot = DecisionTestSurface {
        DecisionDock(state: host.state, actions: actions)
      } show: { dock, root in
        if let content = root.content {
          dock.update(content, in: values)
        } else {
          root.content = dock.makeView(in: values)
        }
      }
      let stack = NativeStack(views: [slot])
      stack.appendSpace()
      return stack
    }
  }

  extension ConversationViewState {
    /// A conversation holding only these requests.
    static func requests(
      _ cards: [DecisionCard], phases: [String: DecisionPhase] = [:], readOnly: Bool = false
    ) -> ConversationViewState {
      ConversationViewState(
        header: SessionHeader(id: "session", title: "Session", readOnly: readOnly),
        decisions: cards, decisionPhases: phases)
    }
  }

  /// Opens a dock offscreen over a conversation a test can change.
  @MainActor
  func openDock(
    _ state: ConversationViewState, log: DecisionDockLog, startsExpanded: Bool = false,
    surfaces: DecisionSurfaces? = nil, drafts: DecisionDrafts? = nil,
    owner: CommandReturnOwner? = nil
  ) -> (OffscreenWindow<NSView>, DecisionDockModelHost) {
    let host = DecisionDockModelHost(state)
    let screen = OffscreenWindow(
      DecisionDockScreen(
        host: host, actions: log.actions, startsExpanded: startsExpanded, surfaces: surfaces,
        drafts: drafts, owner: owner
      ).makeView())
    screen.settle()
    return (screen, host)
  }

  /// The dock above the composer: its compact rows, the expanded list, and what they send.
  @Suite("Decision dock", .serialized)
  @MainActor
  struct DecisionDockTests {
    private let log = DecisionDockLog()

    private func open(
      _ state: ConversationViewState, startsExpanded: Bool = false
    ) -> (OffscreenWindow<NSView>, DecisionDockModelHost) {
      openDock(state, log: log, startsExpanded: startsExpanded)
    }

    private func open(
      _ state: ConversationViewState, drafts: DecisionDrafts
    ) -> (OffscreenWindow<NSView>, DecisionDockModelHost) {
      openDock(state, log: log, drafts: drafts)
    }

    private func request(_ id: String, answered: Bool = false) -> DecisionCard {
      .sample(id: id, detail: "Do \(id)", answered: answered)
    }

    @Test("With no requests the dock shows nothing")
    func empty() throws {
      let (screen, _) = open(.requests([]))
      defer { screen.close() }
      #expect(screen.buttons.isEmpty)
      #expect(try !screen.shows("request"))
    }

    @Test("One request answers from its row, with no header over it")
    func oneRow() throws {
      let (screen, _) = open(.requests([request("one")]))
      defer { screen.close() }
      #expect(try screen.shows("Do one"))
      #expect(try !screen.shows("Show all"))
      #expect(try !screen.shows("request needs you"))
      // The row's own button, Reject, Approve.
      #expect(screen.buttons.count == 3)
      try screen.tapButton(1)
      try screen.tapButton(2)
      #expect(log.responses == ["one:Rejected", "one:Approved"])
    }

    @Test("Several requests get a headline, and each row answers its own")
    func severalRows() throws {
      let (screen, _) = open(.requests([request("one"), request("two")]))
      defer { screen.close() }
      #expect(try screen.shows("2 requests need you"))
      #expect(try screen.shows("Show all"))
      // Show all, then the open, Reject, Approve of each row.
      #expect(screen.buttons.count == 7)
      try screen.tapButton(6)
      #expect(log.responses == ["two:Approved"])
    }

    @Test("Question answers fit inside the chat pane", arguments: [220, 320, 900])
    func answersFitPane(width: Int) throws {
      let options = [
        "Review current changes", "Compare existing versions", "Keep the current behavior",
      ]
      let card = DecisionCard.sample(
        id: "focus", title: "Response requested", detail: "What next?",
        kind: .choice(answerKey: "focus", options: options))
      let screen = OffscreenWindow(
        DecisionDock(state: .requests([card]), actions: log.actions).makeView(in: .init()),
        width: CGFloat(width), height: 420)
      defer { screen.close() }
      let identifiers = options.indices.map { "dock-decision-option-focus-\($0)" }
      try screen.withAccessibilityTree {
        let frames = try identifiers.map { try screen.accessibilityFrame($0) }
        for frame in frames {
          #expect(frame.minX >= -1 && frame.maxX <= CGFloat(width) + 1, "\(width) pt: \(frame)")
        }
        let rows = Set(frames.map { $0.midY.rounded() })
        #expect(width == 900 ? rows.count == 1 : rows.count > 1)
      }
      for identifier in identifiers { try screen.clickElement(identifier) }
      #expect(log.responses == options.map { "focus:Answered: \($0)" })
    }

    @Test(
      "The focused approval action follows the same request through reflow and retry",
      arguments: [false, true])
    func nativeApprovalReflow(rightToLeft: Bool) throws {
      let cards = [request("one"), request("two")]
      let host = DecisionDockModelHost(.requests(cards))
      let screen = OffscreenWindow(
        DecisionDockScreen(host: host, actions: log.actions, rightToLeft: rightToLeft).makeView(),
        width: 800,
        height: 600)
      defer { screen.close() }
      screen.settle()
      let approveID = "dock-approval-approve-two"
      let leadID = "dock-decision-open-two"
      func button(_ id: String) throws -> NSButton {
        try #require(
          screen.allViews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == id
          })
      }
      let lead = try button(leadID)
      let approve = try button(approveID)
      #expect(
        screen.allViews.contains { $0 is MacApprovalSummaryView && lead.isDescendant(of: $0) })
      #expect(lead.frame.midY == approve.frame.midY)
      #expect(
        rightToLeft ? approve.frame.maxX <= lead.frame.minX : lead.frame.maxX <= approve.frame.minX)
      #expect(screen.window.makeFirstResponder(approve))
      screen.window.setContentSize(CGSize(width: 210, height: 600))
      host.state = .requests(cards, phases: ["two": .failed(message: "Try again")])
      screen.settle()
      #expect(try button(approveID) === approve)
      #expect(screen.window.firstResponder === approve)
      #expect(approve.frame.minY >= lead.frame.maxY)
      #expect(try screen.shows("Try again"))
      let before = log.responses.count
      try screen.clickElement(approveID)
      #expect(Array(log.responses.dropFirst(before)) == ["two:Approved"])
      host.state = .requests(cards, phases: ["two": .resolving])
      screen.settle()
      #expect(
        screen.allViews.compactMap { $0 as? NSButton }.allSatisfy {
          $0.accessibilityIdentifier() != approveID || $0.isHiddenOrHasHiddenAncestor
        })
    }

    @Test("An answered request sinks below a pending one and the headline counts them apart")
    func answeredSinks() throws {
      let (screen, _) = open(
        .requests(
          [request("done", answered: true), request("open")],
          phases: ["done": .answered(summary: "Approved")]))
      defer { screen.close() }
      #expect(try screen.shows("1 of 2 requests needs you"))
      #expect(try screen.shows("Approved"))
      // Show all, the pending row's three, then only the answered row's own button.
      #expect(screen.buttons.count == 5)
      try screen.tapButton(3)
      #expect(log.responses == ["open:Approved"])
    }

    @Test("Past three rows the rest are behind Show more, which opens the list")
    func showMore() throws {
      let cards = ["a", "b", "c", "d", "e"].map { request($0) }
      let (screen, _) = open(.requests(cards))
      defer { screen.close() }
      #expect(try screen.shows("5 requests need you"))
      #expect(try screen.shows("Show 2 more"))
      #expect(try !screen.shows("Do d"))
      try screen.tapButton(fromEnd: 0)
      #expect(try screen.shows("Collapse"))
      #expect(try screen.shows("Do e"))
    }

    @Test("Show all lists every request with the first in full; a row selects another")
    func expandAndSelect() throws {
      let cards = [
        request("one"), .command("swift test", id: "two"),
      ]
      let (screen, _) = open(.requests(cards))
      defer { screen.close() }
      try screen.tapButton(0)
      #expect(try screen.shows("Collapse"))
      #expect(try screen.shows("Approval required"))
      #expect(try !screen.shows("Command approval"))
      // Collapse, then the two rows.
      try screen.tapButton(2)
      #expect(try screen.shows("Command approval"))
      #expect(try screen.shows("$ swift test"))
      #expect(try !screen.shows("Approval required"))
      #expect(log.responses.isEmpty)
    }

    @Test("Answering from the expanded card names the selected request")
    func expandedAnswer() throws {
      let (screen, _) = open(.requests([request("one"), request("two")]))
      defer { screen.close() }
      try screen.tapButton(0)
      try screen.tapButton(2)
      // Collapse, the two rows, then Approve.
      try screen.tapButton(3)
      #expect(log.responses == ["two:Approved"])
    }

    @Test("Collapse returns to the rows, and stays there")
    func collapse() throws {
      let (screen, _) = open(.requests([request("one"), request("two")]), startsExpanded: true)
      defer { screen.close() }
      #expect(try screen.shows("Collapse"))
      try screen.tapButton(0)
      #expect(try screen.shows("Show all"))
      #expect(try !screen.shows("Collapse"))
    }

    @Test("One request opened from its row is shown without a list")
    func openOne() throws {
      let (screen, _) = open(.requests([.command("a\nb", id: "long")]))
      defer { screen.close() }
      #expect(try screen.shows("Review"))
      try screen.tapButton(1)
      #expect(try screen.shows("Command approval"))
      #expect(try screen.shows("Collapse"))
    }

    @Test("A read-only conversation can open a request but not answer it")
    func readOnly() throws {
      let (screen, _) = open(.requests([request("one")], readOnly: true))
      defer { screen.close() }
      try screen.clickEveryButton()
      #expect(log.responses.isEmpty)
    }

    @Test("A link in a request goes to the host")
    func openLink() throws {
      let card = DecisionCard.sample(
        id: "web", title: "Sign in",
        kind: .unsupported(reason: "In the browser", externalUrl: "https://a.test/ok"))
      let (screen, _) = open(.requests([card]), startsExpanded: true)
      defer { screen.close() }
      #expect(try screen.shows("Open approval page"))
      // Collapse, then Open approval page.
      try screen.tapButton(1)
      #expect(log.openedURLs == [URL(string: "https://a.test/ok")])
    }

    @Test("A link with no host handler falls to the system")
    func openLinkSystem() throws {
      SystemSideEffects.reset()
      let card = DecisionCard.sample(
        id: "web", title: "Sign in",
        kind: .unsupported(reason: "In the browser", externalUrl: "https://a.test/ok"))
      let screen = OffscreenWindow(
        DecisionDockScreen(
          host: DecisionDockModelHost(.requests([card])), actions: ConversationActions(),
          startsExpanded: true
        ).makeView())
      defer { screen.close() }
      screen.settle()
      try screen.tapButton(1)
      screen.settle(0.1)
      #expect(SystemSideEffects.record.openedURLs == [URL(string: "https://a.test/ok")])
    }

    @Test("A request's draft goes with it; another's stays")
    func draftsFollowCards() throws {
      let drafts = DecisionDrafts()
      var kept = FormDraft()
      kept.feedback = "kept"
      var dropped = FormDraft()
      dropped.feedback = "dropped"
      drafts.drafts = ["one": kept, "two": dropped]
      let (screen, host) = open(.requests([request("one"), request("two")]), drafts: drafts)
      defer { screen.close() }
      host.state = .requests([request("one")])
      screen.settle()
      #expect(drafts.drafts == ["one": kept])
    }

    @Test("A half-written reply survives moving between requests")
    func draftSurvivesSelection() throws {
      let cards: [DecisionCard] = [
        .sample(id: "one", detail: "Do one", acceptsFeedback: true), request("two"),
      ]
      let (screen, _) = open(.requests(cards), startsExpanded: true)
      defer { screen.close() }
      // Collapse, two rows, Approve, Reject, Tell the agent.
      try screen.tapButton(5)
      try screen.type("half", intoField: 0)
      try screen.tapButton(2)
      #expect(screen.fields.isEmpty)
      try screen.tapButton(1)
      #expect(screen.fields.first?.stringValue == "half")
    }
  }
#endif
