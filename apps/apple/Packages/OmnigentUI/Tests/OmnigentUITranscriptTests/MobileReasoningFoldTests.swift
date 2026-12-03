#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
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
      let screen = try await collectionScreen(conversation, renderer: .textKit)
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
      conversation.state.rows[1] = thought("Review the [updated plan](https://example.com/plan).")
      conversation.state.revision += 1
      await screen.settle()
      #expect(screen.window.views(MobileReasoningFold.self).first === reasoning)
      #expect(reasoning.toggle === button)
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
      let screen = try await collectionScreen(conversation, renderer: .textKit)
      defer { screen.window.close() }
      let reasoning = try #require(screen.window.views(MobileReasoningFold.self).first)
      let button = reasoning.toggle
      #expect(button.accessibilityLabel == ReasoningRowView.title(isStreaming: true, duration: nil))
      #expect(button.accessibilityValue == "Expanded")
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      conversation.state.rows[1] = thought("The second input matches.", streaming: true)
      conversation.state.revision += 1
      await screen.settle()
      #expect(screen.window.views(MobileReasoningFold.self).first === reasoning)
      #expect(button.accessibilityValue == "Collapsed")
      #expect(screen.controller.disclosures.madeChoice("reasoning-thought") == false)
    }
  }
#endif
