#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptActivityRowTests {
    @Test("A side question shows both sides and opens in its own tab")
    func sideChat() throws {
      let log = HostLog()
      var actions = ConversationActions()
      actions.openSideChat = { log.add($0.id) }
      let row = TranscriptFixture.activityRow(
        .sidechat, summary: "Unused",
        details: [detail("question", "Why?"), detail("answer", "Because.")])
      let screen = transcriptScreen(
        { context in ActivityRowView(row: row).makeView(in: context) }, actions: actions)
      defer { screen.close() }
      #expect(try screen.shows("Side question"))
      #expect(try screen.shows("Why?"))
      #expect(try screen.shows("Because."))
      #expect(try !screen.shows("Unused"))
      try screen.clickControl(at: screen.controlFrames.count - 1)
      #expect(log.entries == ["row"])
    }

    @Test("A side question with no answer yet shows its summary, and no tab without a host")
    func sideChatPending() throws {
      let row = TranscriptFixture.activityRow(.sidechat, summary: "Thinking it over")
      let screen = transcriptScreen({ context in ActivityRowView(row: row).makeView(in: context) })
      defer { screen.close() }
      #expect(try screen.shows("Thinking it over"))
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("A side question stays outside Worked with its tab action, linked answer and table")
    func nativeSideQuestion() async throws {
      let answer = """
        See [the notes](https://example.com/notes).

        | Task | State |
        | ---- | ----- |
        | Test | Done |
        """
      let row = TranscriptFixture.activityRow(
        .sidechat, id: "aside", summary: "Unused",
        details: [
          .init(id: "question", title: "Question", text: "Which **task**?"),
          .init(id: "answer", title: "Answer", text: answer),
        ])
      var opened: [Row] = []
      let links = HostLog()
      var actions = ConversationActions()
      actions.openSideChat = { opened.append($0) }
      actions.openURL = { links.add($0.absoluteString) }
      let screen = try await textTableScreen(
        [
          TranscriptFixture.user("question"), TranscriptFixture.toolCall("call"), row,
          TranscriptFixture.answer("answer", "Done."),
        ], actions: actions)
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacActivityDisclosureCell)
      let card = try #require(cell.content as? MacSideQuestionActivity)
      #expect(card.accessibilityIdentifier() == "sidechat-aside")
      #expect(try screen.shows("Side question"))
      #expect(try !screen.shows("Unused"))
      let fields = card.subviews.compactMap { $0 as? NSTextField }
      #expect(fields.contains { $0.isSelectable && $0.stringValue == "Which **task**?" })
      let button = try #require(card.subviews.compactMap { $0 as? MacPressButton }.first)
      #expect(button.accessibilityIdentifier() == "sidechat-open-tab-aside")
      #expect(button.accessibilityLabel() == "Open in Tab")
      try screen.click(button)
      #expect(opened == [row])
      try verifySideAnswer(in: card, on: screen)
      #expect(links.entries == ["https://example.com/notes"])
      #expect(await screen.waitUntil { controller.model.height(at: index) == cell.idealHeight })
    }

    private func verifySideAnswer(
      in card: MacSideQuestionActivity, on screen: OffscreenWindow<NSView>
    ) throws {
      let body = try #require(card.subviews.compactMap { $0 as? MacSentMessageBody }.first)
      let grid = try #require(body.subviews.compactMap { $0 as? TranscriptTableGridView }.first)
      #expect(grid.markdownTable?.rows.first?.map { String($0.characters) } == ["Test", "Done"])
      let text = try #require(body.subviews.compactMap { $0 as? MessageTextContentView }.first)
      let link = try #require(text.linkRects.first)
      try screen.click(
        text.textView.convert(CGPoint(x: link.rect.midX, y: link.rect.midY), to: screen.host))
      text.textView.setSelectedRange(NSRange(location: 0, length: 3))
      screen.window.setContentSize(CGSize(width: 560, height: 740))
      screen.settle()
      #expect(text.isDescendant(of: card) && text.textView.selectedRange().length == 3)
      #expect(grid.frame.maxX <= body.bounds.width)
    }

    @Test(
      "A pending side question fills in its answer and keeps the tab action hidden without a host")
    func nativeSideQuestionPending() async throws {
      let pending = TranscriptFixture.activityRow(
        .sidechat, id: "pending", summary: "Working on it")
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: [pending]))
      let screen = transcriptScreen({ context in
        TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
          in: context)
      })
      defer { screen.close() }
      try await letTasksRun(screen)
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: pending.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacActivityDisclosureCell)
      let card = try #require(cell.content as? MacSideQuestionActivity)
      let button = try #require(card.subviews.compactMap { $0 as? MacPressButton }.first)
      #expect(button.isHidden && !button.accessibilityPerformPress())
      #expect(try screen.shows("Working on it"))
      let initial = cell.idealHeight
      conversation.state.rows[0].activity?.details = [
        .init(id: "question", title: "Question", text: "Why?"),
        .init(id: "answer", title: "Answer", text: "First **reason**.\n\nAnother one."),
      ]
      conversation.state.revision += 1
      #expect(await screen.waitUntil { controller.model.height(at: index) > initial })
      #expect(try !screen.shows("Working on it"))
      #expect(card.subviews.contains { $0 is MacSentMessageBody })
      #expect(controller.model.height(at: index) == cell.idealHeight)
    }

    @Test("Adaptive side questions mirror their header and still show a rich answer")
    func nativeSideQuestionAdaptive() async throws {
      let row = TranscriptFixture.activityRow(
        .sidechat,
        details: [
          .init(id: "question", title: "Question", text: "Why?"),
          .init(id: "answer", title: "Answer", text: "A **reason**."),
        ])
      var actions = ConversationActions()
      actions.openSideChat = { _ in Issue.record("Disabled tab action ran") }
      let screen = try await textTableScreen([row], actions: actions) {
        $0.layoutDirection = .rightToLeft
        $0.isEnabled = false
      }
      defer { screen.close() }
      let card = try #require(screen.allViews.compactMap { $0 as? MacSideQuestionActivity }.first)
      let button = try #require(card.subviews.compactMap { $0 as? MacPressButton }.first)
      let title = try #require(card.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(button.frame.maxX <= title.frame.minX && title.alignment == .right)
      #expect(!button.isHidden && !button.accessibilityPerformPress())
      #expect(try screen.shows("reason"))
      #expect(!card.subviews.contains { $0 is MacSentMessageBody })
    }
  }
#endif
