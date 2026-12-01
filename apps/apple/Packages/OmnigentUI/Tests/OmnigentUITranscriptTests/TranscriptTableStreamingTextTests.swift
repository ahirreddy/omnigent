#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  extension TranscriptTableTextCellTests {
    @Test("Streaming appends and rewrites keep selection and settle into the same editor")
    func streamingTextEdits() throws {
      let environment = textCellEnvironment()
      let style = textCellStyle(environment)
      style.surface = .raster
      style.setScale(2)
      let cell = TranscriptTableTextCell(style: style)
      let source = "Stable paragraph.\n\nStreaming selection"
      let selected = NSRange(location: 2, length: 4)
      let message = streamingAnswer(source)
      cell.show(textCellRow(message), version: 0, width: textCellWidth)
      let view = try #require(cell.texts.first)
      let status = try #require(cell.accessoryViews.first)
      view.textView.setSelectedRange(selected)
      for (version, text) in [source + " grows.", "**Changed** paragraph.\n\nReplacement"]
        .enumerated()
      {
        let next = streamingAnswer(text)
        cell.show(textCellRow(next), version: version + 1, width: textCellWidth)
        #expect(cell.texts.first === view)
        #expect(cell.accessoryViews.first === status)
        #expect(status.accessory == .responding)
        #expect(view.textView.selectedRange() == selected)
        var builder = MessageTextBuilder(palette: try #require(style.palette))
        builder.lastBlockIsOpen = true
        let expected = builder.document(MarkdownRenderMemo().blocks(for: text, isStreaming: true))
        #expect(view.textView.attributedString().isEqual(to: expected.text))
        let key = MessageTextDocumentKey(
          text: text, piece: 0, style: try #require(style.style), linked: [])
        #expect(MessageTextDocuments.shared.cached(key) == nil)
      }
      var settled = streamingAnswer("**Changed** paragraph.\n\nReplacement")
      settled.isStreaming = false
      cell.show(textCellRow(settled), version: 3, width: textCellWidth)
      #expect(cell.texts.first === view)
      #expect(!view.isStreaming)
      #expect(view.textView.selectedRange() == selected)
      #expect(cell.accessoryViews.isEmpty)
      let next = streamingAnswer("Another answer", id: "a-stream-second")
      cell.show(textCellRow(next), version: 0, width: textCellWidth)
      #expect(cell.texts.first !== view)
      #expect(cell.texts.first?.textView.selectedRange().length == 0)
    }

    @Test("The realized answer moves between preparing, native text and rich streaming content")
    func streamingTableTransitions() async throws {
      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header, rows: [streamingAnswer("")]))
      let screen = transcriptScreen(
        TextCellTableHost(conversation: conversation), width: textCellWidth, height: 900)
      defer { screen.close() }
      try await letTasksRun(screen)
      let controller = try tableController(of: screen)
      for (text, expected) in [
        ("Sending text", TranscriptTableCellKind.text(.answer)),
        ("Sending text\n\n```mermaid\ngraph TD\nA --> B\n```", .hosted(.answer)),
        ("Rewritten as text", .text(.answer)),
      ] {
        let answer = streamingAnswer(text)
        conversation.state.rows = [answer]
        conversation.state.revision += 1
        try await letTasksRun(screen)
        let index = try #require(controller.model.index(of: answer.id))
        let realized = try #require(controller.realizedCell(at: index))
        #expect(realized.kind == expected)
        #expect(controller.model.height(at: index) == realized.idealHeight)
      }
    }

    private func streamingAnswer(_ text: String, id: String = "a-stream-native") -> Row {
      var answer = TranscriptFixture.answer(id, text, responseID: "r-stream-native")
      answer.isStreaming = true
      return answer
    }
  }
#endif
