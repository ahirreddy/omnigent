#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// What the table transcript's rows keep across reused cells, and what an assistive client
  /// reads of them.
  @Suite("Transcript table rows", .serialized)
  @MainActor
  struct TranscriptTableRowStateTests {
    init() {
      SystemSideEffects.reset()
    }

    /// Turns of a question, a tool call and an answer: settled, each folds its tool work.
    private func session(turns: Int) -> LiveConversation {
      let rows = (0..<turns).flatMap { turn -> [Row] in
        [
          TranscriptFixture.user("u\(turn)", "Question \(turn)"),
          TranscriptFixture.toolCall("c\(turn)", summary: "ls step-\(turn)"),
          TranscriptFixture.toolResult("o\(turn)", callID: "c\(turn)"),
          TranscriptFixture.answer(
            "a\(turn)", (0..<6).map { "Line \($0) of answer \(turn)" }.joined(separator: "\n\n"),
            responseID: "r\(turn)"),
        ]
      }
      return LiveConversation(ConversationViewState(header: TranscriptFixture.header, rows: rows))
    }

    private func screen(_ conversation: LiveConversation) async throws -> (
      TranscriptScrollDriver, TranscriptTableController
    ) {
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        },
        width: 900, height: 500)
      try await letOpeningEnd(window)
      let driver = TranscriptScrollDriver(screen: window)
      return (driver, try #require(driver.tableController))
    }

    /// The Worked fold row of `turn` and the id of its first item.
    private func fold(of turn: Int, in controller: TranscriptTableController) throws -> (
      row: String, item: String
    ) {
      for row in controller.model.rows {
        guard case .segment(let entry) = row.content,
          case .worked(_, _, let items, _) = entry.segment,
          let first = items.first, first.id.contains("c\(turn)")
        else { continue }
        return (row.id, first.id)
      }
      throw OffscreenWindowError.notFound("the Worked fold of turn \(turn)")
    }

    @Test("A fold opened stays open when its cell goes to another row and the row comes back")
    func foldOutlivesItsCell() async throws {
      let (driver, controller) = try await screen(session(turns: 30))
      let window = driver.screen
      defer { window.close() }
      let fold = try fold(of: 29, in: controller)
      let index = try #require(controller.model.index(of: fold.row))
      let closed = controller.model.height(at: index)
      // The fold's title leads its row, in the transcript's column.
      let row = controller.tableView.convert(
        controller.tableView.rect(ofRow: index), to: window.host)
      try window.click(CGPoint(x: row.minX + 100, y: row.minY + 20))
      try await letTasksRun(window)
      #expect(controller.disclosures.choice("worked-\(fold.item)").isExpanded == true)
      // Open, it shows its tool's row under its title, and the table gives it the height.
      let open = controller.model.height(at: index)
      #expect(open > closed + 20, "\(closed) -> \(open)")
      let opened = try #require(controller.realizedCell(at: index))

      // Keep no cell for rows that leave: the fold's goes to another row.
      controller.pool.parkedLimit = 0
      controller.pool.spareLimit = 1
      driver.move(to: controller.minimumOffset)
      window.run(for: 0.2)
      controller.show(fold.row, at: .top)
      try await letTasksRun(window)
      let shown = try #require(controller.realizedCell(at: index))
      #expect(shown !== opened)
      #expect(abs(shown.idealHeight - open) < 1, "\(shown.idealHeight) for \(open)")
      #expect(abs(controller.model.height(at: index) - open) < 1)
    }

    @Test("A request card in the last row tells the conversation whether it is on screen")
    func inlineCardReportsItsPlace() async throws {
      let card = DecisionCard(
        id: "card", carryingSessionId: TranscriptFixture.header.id, title: "Approval requested",
        detail: "Do it", kind: .approval)
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(6))
      state.decisions = [card]
      let conversation = LiveConversation(state)
      let surfaces = DecisionSurfaces()
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context.setting(\.decisionSurfaces, surfaces))
        },
        width: 900, height: 500)
      defer { window.close() }
      try await letOpeningEnd(window)
      let driver = TranscriptScrollDriver(screen: window)
      let controller = try #require(driver.tableController)
      controller.jumpToLatest()
      try await letTasksRun(window)
      #expect(
        surfaces.visibility.onScreen == ["card"],
        "footer viewport \(String(describing: controller.tableViewport.footer))")
      #expect(surfaces.visibility.approvable == ["card"])

      let scroll = try #require(driver.scrollView)
      window.liveScroll(scroll, began: true)
      driver.move(to: controller.minimumOffset)
      window.liveScroll(scroll, began: false)
      try await letTasksRun(window)
      #expect(driver.offset < driver.maximumOffset - controller.visibleHeight)
      #expect(surfaces.visibility.onScreen.isEmpty)
      #expect(surfaces.visibility.approvable.isEmpty)

      window.liveScroll(scroll, began: true)
      driver.move(to: driver.maximumOffset)
      window.liveScroll(scroll, began: false)
      try await letTasksRun(window)
      #expect(surfaces.visibility.onScreen == ["card"])
      #expect(surfaces.visibility.approvable == ["card"])
    }

    @Test("An empty first or last row on screen shows what it gains: older history, a request")
    func edgeRowsShowWhatArrives() async throws {
      var actions = ConversationActions()
      actions.loadOlder = {}
      // Short enough that both edge rows are on screen.
      let rows = [TranscriptFixture.user("u", "Question"), TranscriptFixture.answer("a", "Answer")]
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: rows))
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: actions).makeView(in: context)
        }, width: 900,
        height: 500)
      defer { window.close() }
      try await letOpeningEnd(window)
      #expect(try !window.shows("Load earlier messages"))
      #expect(try !window.shows("Apply the change?"))

      conversation.state.hasMoreHistory = true
      conversation.state.decisions = [
        DecisionCard(
          id: "card", carryingSessionId: TranscriptFixture.header.id,
          title: "Apply the change?", detail: "Do it", kind: .approval)
      ]
      try await letTasksRun(window)
      #expect(try window.shows("Load earlier messages"))
      #expect(try window.shows("Apply the change?"))
    }

    @Test("Text selected in a row offers Reply, and a scroll of the table hides it")
    func selectionPopupHidesOnScroll() async throws {
      let log = HostLog()
      var actions = ConversationActions()
      actions.replyWithSelection = { log.add($0) }
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: session(turns: 6), actions: actions).makeView(
            in: context)
        }, width: 900,
        height: 500)
      defer { window.close() }
      try await letOpeningEnd(window)
      let driver = TranscriptScrollDriver(screen: window)
      let controller = try #require(driver.tableController)
      let index = try #require(controller.model.index(of: "a4"))
      controller.show("a4", at: .top)
      try await letTasksRun(window)
      let row = controller.tableView.convert(
        controller.tableView.rect(ofRow: index), to: window.host)
      // A word of the answer's first line, which leads its row in the column.
      try window.click(CGPoint(x: row.minX + 100, y: row.minY + 10), clickCount: 2)
      try await announceSelection(window)
      #expect(try window.shows("Reply"))
      driver.move(to: driver.offset - 80)
      try await letTasksRun(window)
      #expect(try !window.shows("Reply"))
    }

    /// The strings an assistive client reads under `element`, in reading order.
    private static func read(_ element: Any) -> [String] {
      guard let element = element as? NSObject else { return [] }
      var read: [String] = []
      for name in ["accessibilityLabel", "accessibilityValue"]
      where element.responds(to: NSSelectorFromString(name)) {
        if let text = element.value(forKey: name) as? String, !text.isEmpty { read.append(text) }
      }
      guard element.responds(to: NSSelectorFromString("accessibilityChildren")) else { return read }
      for child in element.value(forKey: "accessibilityChildren") as? [Any] ?? [] {
        read += Self.read(child)
      }
      return read
    }

    @Test("The transcript is a labelled scroll area whose rows are read in order")
    func rowsAsElements() async throws {
      let (driver, controller) = try await screen(session(turns: 4))
      let window = driver.screen
      defer { window.close() }
      let scrollView = try #require(driver.scrollView)
      #expect(scrollView.accessibilityIdentifier() == "transcript-\(TranscriptFixture.header.id)")
      #expect(scrollView.accessibilityLabel() == "Transcript")
      #expect(controller.tableView.accessibilityRole() == .group)
      try window.withAccessibilityTree {
        var read: [String] = []
        for _ in 0..<2 {
          read = Self.read(window.window)
          window.settle(0.3)
        }
        let question = read.firstIndex { $0.contains("Question 3") }
        let answer = read.firstIndex { $0.contains("Line 0 of answer 3") }
        let cells = controller.accessibilityRows().compactMap { $0 as? NSView }
        let shapes = cells.map { cell in
          let children = cell.accessibilityChildren()?.count ?? -1
          let role = cell.accessibilityRole()?.rawValue ?? "none"
          return "\(role) \(cell.isAccessibilityElement()) \(children)/\(cell.subviews.count)"
        }
        #expect(question != nil, "\(shapes): \(read.prefix(12))")
        #expect(answer != nil, "\(read.prefix(12))")
        if let question, let answer { #expect(question < answer) }
      }
    }

    @Test("An assistive client reads every row, those far above the window too")
    func assistiveClientReadsEveryRow() async throws {
      let (driver, controller) = try await screen(session(turns: 30))
      let window = driver.screen
      defer { window.close() }
      try window.withAccessibilityTree {
        var read: [String] = []
        for _ in 0..<2 {
          read = Self.read(window.window)
          window.settle(0.3)
        }
        #expect(controller.isReadByAssistiveClient)
        #expect(read.contains { $0.contains("Line 2 of answer 0") })
      }
      #expect(AssistiveClientNotice.isWritten)
    }

    @Test("Jump to latest is a button an assistive client finds by the stack's identifier")
    func jumpToLatestForAssistiveClients() async throws {
      let (driver, controller) = try await screen(session(turns: 8))
      let window = driver.screen
      defer { window.close() }
      let scrollView = try #require(driver.scrollView)
      window.liveScroll(scrollView, began: true)
      driver.move(to: controller.minimumOffset)
      window.liveScroll(scrollView, began: false)
      try await letTasksRun(window)
      #expect(controller.follow.pill.isShown)
      let (role, label) = try window.withAccessibilityTree {
        let pill = try window.accessibilityElement("jump-to-latest")
        return (
          pill.value(forKey: "accessibilityRole") as? String,
          pill.value(forKey: "accessibilityLabel") as? String
        )
      }
      #expect(role == NSAccessibility.Role.button.rawValue)
      #expect(label == "Jump to latest message")
      try window.clickElement("jump-to-latest")
      #expect(await window.waitUntil { abs(driver.offset - driver.maximumOffset) < 1 })
      #expect(controller.follow.follows)
    }
  }

  extension TranscriptTableRowStateTests {
    @Test("Scrolling up reveals native jump controls without covering the selected transcript text")
    func nativeJumpControls() async throws {
      let conversation = session(turns: 12)
      let (driver, controller) = try await screen(conversation)
      let window = driver.screen
      defer { window.close() }
      let scroll = try #require(driver.scrollView)
      let controls = try #require(
        window.allViews.compactMap { $0 as? MacTranscriptNavigation.Buttons }.first)
      func button(_ id: String) -> NSButton? {
        controls.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == id
        }
      }
      #expect(button("jump-to-latest")?.isHidden ?? true)
      window.liveScroll(scroll, began: true)
      driver.move(to: driver.maximumOffset / 2)
      window.liveScroll(scroll, began: false)
      try await letTasksRun(window)
      let top = try #require(button("transcript-jump-top"))
      let latest = try #require(button("jump-to-latest"))
      #expect(!top.isHidden && top.isEnabled && !latest.isHidden)
      #expect(top.accessibilityLabel() == "Jump to the first message")
      #expect(top.frame.midX == controls.bounds.midX)
      #expect(latest.frame.height >= Theme.Control.target)
      let middle = controls.convert(
        NSPoint(x: controls.bounds.midX, y: controls.bounds.midY), to: unsafe controls.superview)
      #expect(controls.hitTest(middle) == nil)
      conversation.append(TranscriptFixture.answer("new-answer", "Another reply"))
      #expect(await window.waitUntil { controller.follow.pill.hasUnseenOutput })
      try await letTasksRun(window)
      try window.withAccessibilityTree {
        let element = try window.accessibilityElement("jump-to-latest")
        #expect(element.value(forKey: "accessibilityValue") as? String == "New output")
      }
      try window.clickElement("transcript-jump-top")
      #expect(await window.waitUntil { abs(driver.offset - controller.minimumOffset) < 1 })
      #expect(await window.waitUntil { !top.isEnabled })
      try window.clickElement("jump-to-latest")
      #expect(await window.waitUntil { abs(driver.offset - driver.maximumOffset) < 1 })
      #expect(await window.waitUntil { latest.isHidden })
    }
  }
#endif
