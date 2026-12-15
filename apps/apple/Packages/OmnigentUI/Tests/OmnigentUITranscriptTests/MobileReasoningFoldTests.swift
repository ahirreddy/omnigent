#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite(.serialized)
  struct MobileReasoningFoldTests {
    private func thought(_ source: String, streaming: Bool = false) -> Row {
      TranscriptFixture.activityRow(
        .reasoning, id: "thought", summary: "Checking the inputs.",
        details: [.init(id: "summary", title: "Thought", text: source)], isStreaming: streaming)
    }

    @Test("A reopened thought retains its disclosure choice and renders the latest Markdown")
    func settledThought() async throws {
      let conversation = LiveConversation(
        .init(
          header: TranscriptFixture.header,
          rows: [
            TranscriptFixture.user("question"), thought("Review **the first plan**."),
            TranscriptFixture.answer("answer", "The inputs match.", responseID: "reply"),
          ]))
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      let fold = try #require(screen.window.views(TranscriptCollectionFoldView.self).first)
      fold.button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      let reasoning = try #require(screen.window.views(MobileReasoningFold.self).first)
      let button = reasoning.toggle
      #expect(button.accessibilityIdentifier == "reasoning-toggle-thought")
      #expect(button.accessibilityLabel == "Thinking: Checking the inputs.")
      #expect(button.accessibilityValue == "Collapsed")
      let compact = reasoning.height
      try #require(button.accessibilityActivate())
      await screen.settle()
      #expect(button.accessibilityValue == "Expanded")
      #expect(reasoning.height > compact)
      #expect(screen.controller.disclosures.madeChoice("reasoning-thought") == true)
      let field = try #require(
        reasoning.subviews.compactMap { $0 as? MessageTextSelectionView }.first)
      #expect(field.text == "Review the first plan.")
      conversation.state.rows[1] = thought("Review the [updated plan](https://example.com/plan).")
      conversation.state.revision += 1
      await screen.settle()
      #expect(screen.window.views(MobileReasoningFold.self).first === reasoning)
      #expect(reasoning.toggle === button)
      #expect(field.superview === reasoning && field.text == "Review the updated plan.")
      #expect(
        MessageTextDocument.links(in: field.textStorage).first?.url.absoluteString
          == "https://example.com/plan")
      fold.button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      fold.button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      let reopened = try #require(screen.window.views(MobileReasoningFold.self).first)
      #expect(reopened.toggle.accessibilityValue == "Expanded")
      #expect(reopened.height > compact)
    }

    @Test("Live reasoning follows the stream until the reader closes it")
    func liveChoice() async throws {
      let conversation = LiveConversation(
        .init(
          header: TranscriptFixture.header,
          rows: [
            TranscriptFixture.user("question"),
            thought("Checking the first input.", streaming: true),
          ]))
      conversation.state.header.status = .running
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      let reasoning = try #require(screen.window.views(MobileReasoningFold.self).first)
      let button = reasoning.toggle
      #expect(button.accessibilityLabel == ReasoningRowView.title(isStreaming: true, duration: nil))
      #expect(button.accessibilityValue == "Expanded")
      let field = try #require(
        reasoning.subviews.compactMap { $0 as? MessageTextSelectionView }.first)
      let initialHeight = reasoning.height
      let selection = NSRange(location: 0, length: 8)
      field.selectedRange = selection
      conversation.state.rows[1] = thought(
        "Checking the first input.\n\nReview **the second**.", streaming: true)
      conversation.state.revision += 1
      await screen.settle()
      #expect(field.superview === reasoning && reasoning.height > initialHeight)
      #expect(field.textStorage.string.contains("Review the second."))
      #expect(field.selectedRange == selection)
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(field.superview == nil)
      conversation.state.rows[1] = thought("The second input matches.", streaming: true)
      conversation.state.revision += 1
      await screen.settle()
      #expect(screen.window.views(MobileReasoningFold.self).first === reasoning)
      #expect(button.accessibilityValue == "Collapsed")
      #expect(screen.controller.disclosures.madeChoice("reasoning-thought") == false)
    }
  }
#endif
