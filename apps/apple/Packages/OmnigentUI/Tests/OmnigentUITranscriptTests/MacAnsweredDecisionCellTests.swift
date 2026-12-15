#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite("AppKit historical decision receipts", .serialized)
  struct MacAnsweredDecisionCellTests {
    private func receipt(
      _ details: [DetailSection], title: String = "Questions answered", id: String = "item:answer"
    ) -> Row {
      var row = TranscriptFixture.activityRow(
        .answeredDecision, id: id, title: title, status: "submitted", details: details)
      row.agent = "claude-native-ui"
      return row
    }

    private func cell(_ id: String, on screen: OffscreenWindow<NSView>) throws
      -> MacAnsweredDecisionCell
    {
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: id))
      return try #require(controller.realizedCell(at: index) as? MacAnsweredDecisionCell)
    }

    @Test("Restored question details are selectable and fit the hosted card when a pane narrows")
    func answeredQuestions() async throws {
      let text = "Keep the selected session open and compare the output."
      let row = receipt([.init(id: "question-0", title: "What next?", text: text, isCode: false)])
      let screen = try await textTableScreen([row])
      defer { screen.close() }
      let card = try cell(row.id, on: screen)
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let record = controller.model.rows[index]
      let fields = screen.drawnViews.compactMap { $0 as? NSTextField }.filter {
        $0.isDescendant(of: card)
      }
      let answer = try #require(fields.first { $0.stringValue == text })
      #expect(answer.isSelectable)
      #expect(fields.contains { $0.stringValue == "Claude Code" })
      #expect(
        !screen.drawnViews.contains {
          $0.isDescendant(of: card) && String(describing: type(of: $0)).contains("Hosting")
        })
      answer.selectText(nil)
      let editor = try #require(answer.currentEditor() as? NSTextView)
      editor.setSelectedRange(NSRange(location: 5, length: 3))
      for width in [textCellWidth, 270, 195] {
        card.show(record, version: controller.model.version(at: index), width: width)
        let hosted = hostedRowHeight(record, controller.environment, width: width)
        #expect(abs(card.idealHeight - hosted) <= 2)
        #expect(editor.selectedRange() == NSRange(location: 5, length: 3))
      }
    }

    @Test("A visible activity changes from hosted to native when its answer settles")
    func settlingAnswer() async throws {
      var row = receipt([
        .init(id: "question-0", title: "When?", text: "After review", isCode: false)
      ])
      row.isStreaming = true
      let conversation = LiveConversation(.init(header: TranscriptFixture.header, rows: [row]))
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: textCellWidth)
      defer { screen.close() }
      try await letTasksRun(screen)
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      #expect(controller.realizedCell(at: index)?.kind == .hosted(.activity))
      conversation.state.rows[0].isStreaming = false
      conversation.state.revision += 1
      #expect(
        await screen.waitUntil { controller.realizedCell(at: index) is MacAnsweredDecisionCell }
      )
    }

    @Test("Collapsed plans mount rich Markdown on demand, then release it when closed")
    func storedPlan() async throws {
      let row = receipt(
        [
          .init(
            id: "plan", title: "Plan", text: "## Restore session\n\nCheck the **account**.",
            isCode: false)
        ], title: "Plan approved")
      let screen = try await textTableScreen([row])
      defer { screen.close() }
      let card = try cell(row.id, on: screen)
      let control = try #require(
        screen.drawnViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "answered-plan-\(row.id)"
        })
      let closed = card.idealHeight
      #expect(!control.isAccessibilityExpanded())
      try screen.click(control)
      #expect(
        try await screen.waitUntil {
          try screen.shows("Restore session") && card.idealHeight > closed
        })
      #expect(control.isAccessibilityExpanded())
      let detail = try #require(
        screen.drawnViews.compactMap { $0 as? MacAnsweredDecisionDetail }.first)
      let markdown = try #require(
        detail.subviews.first {
          String(describing: type(of: $0)).contains("TranscriptTablePieceView")
        })
      #expect(markdown.intrinsicContentSize.height == NSView.noIntrinsicMetric)
      #expect(markdown.frame.height > 0)
      markdown.invalidateIntrinsicContentSize()
      await screen.settleTasks()
      #expect(card.idealHeight > closed)
      #expect(control.accessibilityPerformPress())
      screen.settle()
      #expect(card.idealHeight == closed)
      #expect(!detail.subviews.contains { $0 === markdown })
      #expect(try !screen.shows("Restore session"))
    }

    @Test("A receipt's session pill routes through the current conversation action")
    func taggedAnswer() async throws {
      let session = AnswerSession(id: "child", title: "Review", isSubagent: true)
      let tag = AnswerSessionTag(session: session, existing: [])
      let value = AnswerSessionTag.expand("Ask @Review first.", tags: [tag])
      let row = receipt([.init(id: "question-0", title: "Who?", text: value, isCode: false)])
      var opened: [String] = []
      let screen = try await textTableScreen(
        [row], actions: .init(openSession: { opened.append($0) }))
      defer { screen.close() }
      let card = try cell(row.id, on: screen)
      #expect(try screen.shows("@Review"))
      let bounds = card.convert(card.bounds, to: screen.host)
      let frame = try #require(
        screen.controlFrames.first { bounds.contains(CGPoint(x: $0.midX, y: $0.midY)) })
      try screen.click(CGPoint(x: frame.midX, y: frame.midY))
      #expect(opened == [session.id])
    }
  }
#endif
