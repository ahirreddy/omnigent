#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptTableModelTests {
    @Test("Working and responding share a leading glyph column and fit narrow or mirrored rows")
    func turnStatusColumns() {
      for width: CGFloat in [0, 3, 7, 26, 32, 320] {
        for glyphWidth: CGFloat in [7, 26] {
          let left = TranscriptTurnStatusColumn(
            originX: 8, width: width, glyphWidth: glyphWidth, rightToLeft: false)
          let right = TranscriptTurnStatusColumn(
            originX: 8, width: width, glyphWidth: glyphWidth, rightToLeft: true)
          #expect(left.glyphX == 8 && right.captionX == 8)
          #expect(right.glyphX + right.glyphWidth == 8 + width)
          #expect(left.captionX + left.captionWidth == 8 + width)
          #expect(right.captionWidth == left.captionWidth)
          #expect(left.glyphWidth == min(glyphWidth, width))
          #expect(left.glyphX + left.glyphWidth <= left.captionX)
          #expect(right.captionX + right.captionWidth <= right.glyphX)
        }
      }
    }

  }

  @MainActor
  extension TranscriptTableTextCellTests {
    @Test("Streaming formats a closed paragraph once and rebuilds it after a rewrite")
    func streamingFormattedPrefix() throws {
      let palette = MessageTextPalette(
        MessageTextStyle(environment: EnvironmentValues(), code: MessageCodeFont()))
      let renderer = MessageTextStreamBuilder(palette: palette)
      let intro = "# Heading\n\nRead [this](https://example.org).\n\n"
      let samples = [
        intro + "The first line",
        intro + "The first line grows\n\n```swift\nlet x = 1",
        intro + "The first line grows\n\n```swift\nlet x = 1\n```\n\nAfter",
        "# Edited\n\nRead [that](https://example.com).\n\nShorter",
        "One line", "",
      ]
      var first: MessageTextDocument?
      for (index, source) in samples.enumerated() {
        let blocks = MarkdownParser.parse(source)
        let result = renderer.document(blocks)
        var full = MessageTextBuilder(palette: palette)
        full.lastBlockIsOpen = true
        let expected = full.document(blocks)
        #expect(result.text.string == expected.text.string)
        #expect(result.tailStart == expected.tailStart)
        #expect(result.topInset == expected.topInset)
        #expect(result.hasWideBlocks == expected.hasWideBlocks)
        #expect(Set(result.chrome.keys) == Set(expected.chrome.keys))
        #expect(result.links.map(\.url) == expected.links.map(\.url))
        #expect(result.links.map(\.range) == expected.links.map(\.range))
        for position in 0..<expected.text.length {
          for key in [NSAttributedString.Key.font, .foregroundColor, .paragraphStyle] {
            let actual =
              unsafe result.text.attribute(key, at: position, effectiveRange: nil) as? NSObject
            let wanted =
              unsafe expected.text.attribute(key, at: position, effectiveRange: nil) as? NSObject
            #expect(actual == wanted)
          }
        }
        if index == 0 {
          first = result
        } else if index <= 3 {
          let original = try #require(first)
          let old = try #require(
            unsafe original.text.attribute(.messageAccessibility, at: 0, effectiveRange: nil)
              as? MessageAccessibilityMark)
          let current = try #require(
            unsafe result.text.attribute(.messageAccessibility, at: 0, effectiveRange: nil)
              as? MessageAccessibilityMark)
          #expect((old === current) == (index < 3))
          #expect(original.text.string.hasSuffix("The first line"))
        }
      }
    }

    @Test("Closing more blocks preserves their origin and rewriting a closed link replaces it")
    func formattedPrefixOrigin() {
      let palette = MessageTextPalette(
        MessageTextStyle(environment: EnvironmentValues(), code: MessageCodeFont()))
      let renderer = MessageTextStreamBuilder(palette: palette)
      let source = "Read [this](https://example.org/first).\n\nSecond"
      let original = renderer.document(MarkdownParser.parse(source))
      let extra = source + " paragraph.\n\nLast"
      let appended = renderer.document(MarkdownParser.parse(extra))
      #expect(original.closedPrefix.origin != nil)
      #expect(original.closedPrefix.origin === appended.closedPrefix.origin)
      #expect(
        MessageTextDocument.unchangedPrefix(of: original, and: appended, upTo: .max)
          == original.tailStart)

      let revised = extra.replacingOccurrences(of: "/first", with: "/second")
      let rewritten = renderer.document(MarkdownParser.parse(revised))
      #expect(rewritten.text.string == appended.text.string)
      #expect(rewritten.links.map(\.url) != appended.links.map(\.url))
      #expect(rewritten.closedPrefix.origin !== appended.closedPrefix.origin)
      #expect(MessageTextDocument.unchangedPrefix(of: appended, and: rewritten, upTo: .max) == 0)
      let next = renderer.document(MarkdownParser.parse(revised + " words"))
      #expect(next.closedPrefix.origin === rewritten.closedPrefix.origin)
      #expect(
        MessageTextDocument.unchangedPrefix(of: rewritten, and: next, upTo: .max)
          == rewritten.tailStart)

      let fresh = MessageTextStreamBuilder(palette: palette).document(MarkdownParser.parse(revised))
      #expect(fresh.closedPrefix.origin !== next.closedPrefix.origin)
    }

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
      let status = try #require(cell.accessoryViews.first as? TranscriptRespondingView)
      #expect(status.isAccessibilityElement())
      #expect(status.accessibilityLabel() == "Responding")
      let glyph = try #require(status.subviews.first { $0 is LoopingLayerHost })
      let label = try #require(status.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(glyph.frame.minX < label.frame.minX)
      #expect(status.idealSize.height == status.frame.height)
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
