#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite("UIKit side questions", .serialized)
  struct TranscriptCollectionSideQuestionTests {
    @Test("A side question stays visible across folds while its linked answer arrives")
    func answerArrives() async throws {
      let session = collectionSession(turns: 0)
      let row = TranscriptFixture.activityRow(
        .sidechat, id: "aside", summary: "Working on it",
        details: [.init(id: "question", title: "Question", text: "Which **task**?")])
      session.state.rows = [
        TranscriptFixture.user("prompt"), TranscriptFixture.toolCall("call"), row,
        TranscriptFixture.answer("answer", "Done."),
      ]
      var opened: [Row] = []
      var actions = ConversationActions()
      actions.openSideChat = { opened.append($0) }
      let screen = try await collectionScreen(session, actions: actions)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: row.id))
      let cell = try #require(
        controller.realizedHost(at: index) as? TranscriptCollectionSideQuestion)
      #expect(cell.accessibilityIdentifier == "sidechat-aside")
      #expect(screen.window.shows("Working on it"))
      let prompt = try #require(
        screen.window.views(UITextView.self).first {
          $0.isDescendant(of: cell) && $0.text == "Which **task**?"
        })
      #expect(prompt.isSelectable && !prompt.isEditable)
      let selection = NSRange(location: 0, length: 5)
      prompt.selectedRange = selection
      let initialHeight = controller.model.height(at: index)
      session.state.rows[2].activity?.details.append(
        .init(
          id: "answer", title: "Answer",
          text: "See [the notes](https://example.org/notes).\n\nThe **first** one."))
      session.state.revision += 1
      await screen.settle()
      #expect(prompt.window != nil && prompt.selectedRange == selection)
      #expect(!screen.window.shows("Working on it"))
      let answer = try #require(
        screen.window.views(MessageTextSelectionView.self).first {
          $0.isDescendant(of: cell)
        })
      #expect(answer.text.contains("The first one."))
      #expect(answer.isSelectable && !answer.isEditable)
      #expect(controller.model.height(at: index) > initialHeight)
      #expect(controller.model.height(at: index) == cell.idealHeight(at: screen.list.bounds.width))
      try await screen.window.activate("sidechat-open-tab-aside")
      #expect(opened == [session.state.rows[2]])
    }

    @Test("A reused side question adapts its tab action, selection and rich fallback")
    func reuse() async throws {
      let style = textRowStyle {
        $0.dynamicTypeSize = .init(.accessibilityLarge)
        $0.layoutDirection = .rightToLeft
      }
      let cell = TranscriptCollectionSideQuestion(style: style)
      let window = try InProcessWindow(view: cell, width: 320, height: 720)
      defer { window.close() }
      func show(_ id: String, _ answer: String, width: CGFloat = 320) {
        let row = TranscriptFixture.activityRow(
          .sidechat, id: id, details: [.init(id: "answer", title: "Answer", text: answer)])
        let entry = SegmentEntry(segment: .item(.activity(row)), decorations: [:], duration: nil)
        cell.show(TranscriptTableRow(.segment(entry)), version: 0, width: width)
      }
      show("first", "Some **text**.")
      let button = try #require(
        window.views(UIButton.self).first {
          $0.accessibilityIdentifier == "sidechat-open-tab-first"
        })
      #expect(button.isHidden && !button.isEnabled)
      let answer = try #require(window.views(MessageTextSelectionView.self).first)
      let selection = NSRange(location: 0, length: 4)
      answer.selectedRange = selection
      show("first", "Some **text**.", width: 260)
      #expect(answer.window != nil && answer.selectedRange == selection)
      var values = try #require(style.environment.unobservedValues)
      values.conversationActions.openSideChat = { _ in Issue.record("Disabled action ran") }
      values.isEnabled = false
      style.environment.values = values
      await window.settle()
      #expect(!button.isHidden && !button.isEnabled)
      let title = try #require(window.views(UILabel.self).first { $0.text == "Side question" })
      #expect(button.frame.maxX <= title.frame.minX)
      show("rich", "```swift\nlet result = 3\n```")
      #expect(answer.window == nil)
      #expect(
        window.views(TranscriptPieceSlot.self).contains { $0.isDescendant(of: cell) })
      show("last", "Next.")
      #expect(
        !window.views(TranscriptPieceSlot.self).contains { $0.isDescendant(of: cell) }
      )
      #expect(window.views(MessageTextSelectionView.self).first?.selectedRange.length == 0)
    }
  }
#endif
