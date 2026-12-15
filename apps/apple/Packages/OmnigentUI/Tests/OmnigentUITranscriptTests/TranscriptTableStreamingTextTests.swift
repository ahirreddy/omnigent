#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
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
    @Test(
      "Streaming keeps open math and diagram blocks until their source or appearance changes",
      arguments: [MarkdownBlock.math("x"), .code(language: "mermaid", code: "graph TD\nA --> B")])
    func streamingFigureEnvironment(block: MarkdownBlock) async throws {
      let relay = TranscriptEnvironmentRelay()
      _ = relay.publish(ConversationActions())
      var values = NativeViewContext()
      values.markdownBlockIsOpen = true
      let environment = TranscriptTableEnvironment()
      environment.values = relay.context(in: values)
      let view = TranscriptTableBlockView.make(environment: environment)
      let screen = OffscreenWindow(view, width: textCellWidth, height: 240)
      defer { screen.close() }
      view.show(block, piece: 0, width: textCellWidth)
      let slot = try #require(view.subviews.first as? TranscriptPieceSlot)
      let original = try #require(slot.content as? RichBlockContent)
      environment.values = relay.context(in: values)
      await screen.settleTasks()
      #expect(slot.content === original)
      values.isDark = true
      environment.values = relay.context(in: values)
      #expect(await screen.waitUntil { slot.content !== original })
      let dark = try #require(slot.content as? RichBlockContent)
      view.show(.math("y"), piece: 0, width: textCellWidth)
      #expect(slot.content !== dark)
    }

    @Test(
      "Unchanged answers retain their content and still receive new links, focus and appearance")
    func mountedAnswerEnvironment() async throws {
      let relay = TranscriptEnvironmentRelay()
      let focus = TranscriptFocus()
      var values = NativeViewContext()
      values.transcriptFocus = focus
      var urls: [String] = []
      _ = relay.publish(ConversationActions(openURL: { _ in urls.append("old") }))
      let environment = TranscriptTableEnvironment()
      environment.values = relay.context(in: values)
      let cell = TranscriptTableFittedCell(environment: environment)
      let screen = OffscreenWindow(cell, width: textCellWidth, height: 240)
      defer { screen.close() }
      let message = Row(id: "earlier", role: .assistant, text: "Earlier answer")
      cell.show(textCellRow(message), version: 1, width: textCellWidth)
      let slot = try #require(cell.subviews.first as? TranscriptPieceSlot)
      let column = try #require(slot.content as? TranscriptRowColumn)
      let original = try #require(column.content)

      _ = relay.publish(ConversationActions(openURL: { urls.append($0.absoluteString) }))
      environment.values = relay.context(in: values)
      await screen.settleTasks()
      #expect(column.content === original)
      let url = try #require(URL(string: "https://example.test/article"))
      column.context.openURL(url)
      #expect(urls == [url.absoluteString])
      focus.flash(message.id)
      #expect(await screen.waitUntil { column.subviews.count == 2 })

      values.isDark = true
      environment.values = relay.context(in: values)
      #expect(await screen.waitUntil { column.context.isDark })
      _ = relay.publish(ConversationActions(openSession: { _ in }))
      environment.values = relay.context(in: values)
      #expect(await screen.waitUntil { column.context.conversationActions.openSession != nil })
    }

    @Test("An offscreen composite answer waits for display before refreshing its environment")
    func parkedAnswerEnvironment() async throws {
      let environment = textCellEnvironment()
      let cell = TranscriptTableFittedCell(environment: environment)
      let message = Row(id: "earlier", role: .assistant, text: "Earlier answer")
      cell.show(textCellRow(message), version: 1, width: textCellWidth)
      let slot = try #require(cell.subviews.first as? TranscriptPieceSlot)
      let column = try #require(slot.content as? TranscriptRowColumn)
      let original = try #require(column.content)
      let root = NativeSlot(frame: .zero)
      let screen = OffscreenWindow(root, width: textCellWidth, height: 240)
      defer { screen.close() }
      #expect(cell.idealHeight > 0)

      environment.values?.isDark = true
      await screen.settleTasks()
      #expect(column.content === original)
      root.content = cell
      #expect(await screen.waitUntil { column.context.isDark })
      #expect(column.content !== original)

      environment.values?.isDark = false
      #expect(await screen.waitUntil { !column.context.isDark })
      root.content = nil
      environment.values?.isDark = true
      await screen.settleTasks()
      let parked = try #require(column.content)
      environment.values?.isDark = false
      await screen.settleTasks()
      #expect(column.content === parked)
      root.content = cell
      #expect(await screen.waitUntil { !column.context.isDark })
    }
  }

  @MainActor
  extension TranscriptTableTextCellTests {
    @Test("Streaming formats a closed paragraph once and rebuilds it after a rewrite")
    func streamingFormattedPrefix() throws {
      let palette = MessageTextPalette(
        MessageTextStyle(environment: NativeViewContext(), code: MessageCodeFont()))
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
        MessageTextStyle(environment: NativeViewContext(), code: MessageCodeFont()))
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
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: textCellWidth, height: 900)
      defer { screen.close() }
      try await letTasksRun(screen)
      let controller = try tableController(of: screen)
      let preparing = try textCell("a-stream-native", in: screen)
      let status = try #require(preparing.accessoryViews.first as? TranscriptRespondingView)
      let glyph = try #require(status.subviews.first { $0 is LoopingLayerHost })
      #expect(glyph.frame.size == TypingIndicator.size)
      #expect(preparing.runs.isEmpty && status.accessory == .preparing)
      #expect(status.accessibilityLabel() == "Preparing a reply")
      #expect(status.frame.minY == 0 && status.lineHeight > 0)
      let grid = "| File | Status |\n| --- | --- |\n| source | Ready |"
      for (text, expected) in [
        ("Sending text", TranscriptTableCellKind.text(.answer)),
        ("Sending text\n\n```mermaid\ngraph TD\nA --> B\n```", .hosted(.answer)),
        (grid, .text(.answer)),
        ("Rewritten as text", .text(.answer)),
      ] {
        let answer = streamingAnswer(text)
        conversation.state.rows = [answer]
        conversation.state.revision += 1
        try await letTasksRun(screen)
        let index = try #require(controller.model.index(of: answer.id))
        let realized = try #require(controller.realizedCell(at: index))
        #expect(realized.kind == expected)
        if text == "Sending text" {
          #expect(realized === preparing && preparing.accessoryViews.first === status)
          #expect(status.accessibilityLabel() == "Responding")
          #expect(glyph.frame.size == LiveIndicator.size)
          #expect(preparing.texts.first?.textView.string == text)
        }
        if text == grid {
          let cell = try #require(realized as? TranscriptTableTextCell)
          #expect(cell.runs.count == 1 && cell.runs.first?.view is TranscriptTableGridView)
        }
        #expect(controller.model.height(at: index) == realized.idealHeight)
      }
    }

    private func streamingGridScreen(_ conversation: LiveConversation) -> OffscreenWindow<NSView> {
      transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: 520, height: 820)
    }

    @Test(
      "Streaming tables preserve the reader's text selection and horizontal scroll through settlement"
    )
    func streamingMarkdownGrid() async throws {
      let introduction = "Build results"
      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header, rows: [streamingAnswer(introduction)]))
      let screen = streamingGridScreen(conversation)
      defer { screen.close() }
      try await letTasksRun(screen)
      let cell = try textCell("a-stream-native", in: screen)
      let intro = try #require(cell.texts.first)
      let selection = NSRange(location: 0, length: 5)
      intro.textView.setSelectedRange(selection)
      func show(_ text: String, streaming: Bool = true) async throws -> TranscriptTableTextCell {
        var row = streamingAnswer(text)
        row.isStreaming = streaming
        conversation.state.rows = [row]
        conversation.state.revision += 1
        try await letTasksRun(screen)
        return try textCell(row.id, in: screen)
      }
      let heading = String(repeating: "Wide heading ", count: 8)
      let table = "| \(heading) | Second |\n| --- | --- |\n| item | one |"
      let prefix = introduction + "\n\n" + table
      let mixed = try await show(prefix)
      let grid = try #require(mixed.runs.compactMap { $0.view as? TranscriptTableGridView }.first)
      #expect(mixed.texts.first === intro)
      let horizontal = grid.grid
      horizontal.contentView.scroll(to: NSPoint(x: 48, y: 0))
      horizontal.reflectScrolledClipView(horizontal.contentView)
      let offset = horizontal.contentView.bounds.minX
      #expect(offset > 0)
      let extra = prefix + "\n| second | two |\n\nNotes follow."
      let appended = try await show(extra)
      #expect(appended.runs.count == 3)
      #expect(appended.runs[1].view === grid)
      #expect(grid.markdownTable?.rows.count == 2)
      #expect(horizontal.contentView.bounds.minX == offset)
      #expect(intro.textView.selectedRange() == selection)
      let tail = try #require(appended.texts.last)
      #expect(tail !== intro)
      tail.textView.setSelectedRange(selection)
      let status = try #require(appended.accessoryViews.first as? TranscriptRespondingView)
      #expect(status.accessory == .responding)
      let settled = try await show(extra, streaming: false)
      #expect(settled.runs[1].view === grid)
      #expect(horizontal.contentView.bounds.minX == offset)
      #expect(settled.texts.first === intro && settled.texts.last === tail)
      #expect(!intro.isStreaming && !tail.isStreaming)
      #expect(tail.textView.selectedRange() == selection)
      #expect(settled.accessoryViews.isEmpty)

    }

    private func streamingAnswer(_ text: String, id: String = "a-stream-native") -> Row {
      var answer = TranscriptFixture.answer(id, text, responseID: "r-stream-native")
      answer.isStreaming = true
      return answer
    }
  }
#endif
