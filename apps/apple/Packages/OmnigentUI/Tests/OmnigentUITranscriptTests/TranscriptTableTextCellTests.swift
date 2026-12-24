#if os(macOS)
  import enum OmnigentCoreFFI.RowRole
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow {
    func visibleTranscriptButton(_ identifier: String) -> NSButton? {
      allViews.compactMap { $0 as? NSButton }.first {
        $0.accessibilityIdentifier() == identifier && !$0.isHiddenOrHasHiddenAncestor
      }
    }
  }

  let textCellWidth: CGFloat = 900

  @MainActor
  func textTableScreen(
    _ rows: [Row], actions: ConversationActions = ConversationActions(),
    environment: @escaping (inout NativeViewContext) -> Void = { _ in }
  ) async throws -> OffscreenWindow<NSView> {
    let conversation = LiveConversation(
      ConversationViewState(header: TranscriptFixture.header, rows: rows))
    let screen = transcriptScreen(
      { context in
        var values = context
        environment(&values)
        return TableTranscriptHost(conversation: conversation, actions: actions).makeView(
          in: values)
      },
      actions: actions, width: textCellWidth, height: 900)
    try await letTasksRun(screen, milliseconds: 200)
    return screen
  }

  @MainActor
  func tableController(of screen: OffscreenWindow<NSView>) throws -> TranscriptTableController {
    let driver = TranscriptScrollDriver(screen: screen)
    let table = try #require(driver.scrollView?.documentView as? NSTableView)
    return try #require(table.delegate as? TranscriptTableController)
  }

  @MainActor
  func textCell(_ id: String, in screen: OffscreenWindow<NSView>) throws
    -> TranscriptTableTextCell
  {
    let controller = try tableController(of: screen)
    let index = try #require(controller.model.index(of: id), "\(id) is a row")
    return try #require(
      controller.realizedCell(at: index) as? TranscriptTableTextCell, "\(id) is a text cell")
  }

  @MainActor
  func textCellEnvironment(_ transform: (inout NativeViewContext) -> Void = { _ in })
    -> TranscriptTableEnvironment
  {
    let environment = TranscriptTableEnvironment()
    var values = NativeViewContext()
    transform(&values)
    environment.values = values
    return environment
  }

  @MainActor
  func textCellStyle(_ environment: TranscriptTableEnvironment) -> TranscriptTableTextStyle {
    let style = TranscriptTableTextStyle(environment: environment)
    style.refresh()
    return style
  }

  @MainActor
  func textCellRow(_ message: Row, decoration: MessageDecoration = MessageDecoration())
    -> TranscriptTableRow
  {
    TranscriptTableRow(
      .segment(
        SegmentEntry(
          segment: .item(.message(message)), decorations: [message.id: decoration],
          duration: nil)))
  }

  /// Recycling, prewarm, rasterization and streaming transitions of AppKit message cells.
  @Suite("Transcript table text cells", .serialized)
  @MainActor
  struct TranscriptTableTextCellTests {
    static let width: CGFloat = 900

    init() {
      SystemSideEffects.reset()
    }

    private static let diagram = "Before\n\n```mermaid\ngraph TD\n  A --> B\n```"

    private func textStyle() -> TranscriptTableTextStyle {
      let environment = TranscriptTableEnvironment()
      environment.values = NativeViewContext()
      let style = TranscriptTableTextStyle(environment: environment)
      style.refresh()
      return style
    }

    private func row(_ message: Row) -> TranscriptTableRow {
      TranscriptTableRow(
        .segment(SegmentEntry(segment: .item(.message(message)), decorations: [:], duration: nil)))
    }

    private func streamingAnswer(_ text: String, id: String = "a-stream-native") -> Row {
      var answer = TranscriptFixture.answer(id, text, responseID: "r-stream-native")
      answer.isStreaming = true
      return answer
    }

    @Test("With runs drawn ahead, a cell shows the cached bitmap and recovers it after release")
    func rasterCell() throws {
      let style = textStyle()
      style.surface = .raster
      style.setScale(2)
      let answer = row(TranscriptFixture.answer("a-drawn", "Drawn ahead.\n\n- one\n- two"))
      let message = try #require(TranscriptTableTextMessage.make(answer, ramp: style.ramp))
      let run = try #require(message.runs.first)
      let document = MessageTextBlocksView.document(
        source: MessageTextSource(text: message.markdown, piece: run.id), blocks: run.blocks,
        linked: [], style: try #require(style.style), links: nil)
      let width = TranscriptTableTextMetrics(
        width: Self.width, layoutWidth: .regular, maxWidth: Theme.transcriptWidth
      ).columnWidth
      let drawn = MessageTextRaster.make(
        document.run, width: width, scale: 2, style: try #require(style.rasterStyle))
      MessageTextRasters.shared.store(
        drawn, for: MessageTextRasterKey(document: document.serial, width: width, scale: 2))
      let cell = TranscriptTableTextCell(style: style)
      cell.show(answer, version: 0, width: Self.width)
      #expect(cell.texts.isEmpty)
      guard case .raster(let view)? = cell.runs.first else {
        Issue.record("the run shows live")
        return
      }
      #expect(view.raster === drawn)
      cell.releaseBitmaps()
      #expect(view.isReleased)
      cell.show(answer, version: 0, width: Self.width)
      guard case .raster(let shown)? = cell.runs.first else {
        Issue.record("the run shows live once shown again")
        return
      }
      #expect(shown === view && shown.raster === drawn)
    }

    @Test("Queued prompts, settled text, a settled diagram and a streaming answer take text cells")
    func cellKinds() async throws {
      var streaming = TranscriptFixture.answer("a-live", "Streaming", responseID: "r-live")
      streaming.isStreaming = true
      var queued = TranscriptFixture.user("queued", "Follow up")
      queued.awaitingAgentSince = Date()
      let rows = [
        TranscriptFixture.user("u1", "Short?"),
        TranscriptFixture.answer("a1", "Yes.\n\n- one\n- two", responseID: "r1"),
        TranscriptFixture.answer("a-diagram", Self.diagram, responseID: "r-diagram"),
        streaming, queued,
      ]
      let window = try await textTableScreen(rows)
      defer { window.close() }
      let controller = try tableController(of: window)
      let expected: [String: TranscriptTableCellKind] = [
        "u1": .text(.userMessage), "a1": .text(.answer),
        "a-diagram": .text(.answer), "a-live": .text(.answer), "queued": .text(.userMessage),
        TranscriptTableRow.footerID: .native(.footer),
      ]
      for (id, kind) in expected {
        let index = try #require(controller.model.index(of: id))
        #expect(controller.cellKind(at: index) == kind, "\(id)")
        let cell = try #require(controller.realizedCell(at: index), "\(id) is on screen")
        #expect(cell.kind == kind && controller.model.height(at: index) == cell.idealHeight)
      }
    }

    @Test("A scroll hands answers past lookahead to prewarm, nearest first, and respects cell pool kinds")
    func prewarmAndCellPool() async throws {
      let prewarm = MessageTextPrewarm(limit: 3)
      prewarm.focus(at: 100, direction: 1)
      prewarm.prioritize(["a", "b", "c"], at: [400, 150, 60])
      #expect(prewarm.pendingTexts == ["b", "c", "a"])
      prewarm.focus(at: 500, direction: -1)
      #expect(prewarm.pendingTexts == ["a", "b", "c"])
      prewarm.prioritize(["d"], at: [450])
      #expect(prewarm.pendingTexts == ["d", "b", "c"])

      let style = textStyle()
      var pool = TranscriptTableCellPool()
      let text = TranscriptTableTextCell(style: style)
      text.show(row(TranscriptFixture.answer("a1")), version: 0, width: Self.width)
      pool.park(text)
      #expect(pool.take(id: "a1", kind: .text(.answer)) === text)
      pool.park(text)
      #expect(pool.take(id: "a1", kind: .hosted(.answer)) == nil)
      #expect(pool.take(id: "a2", kind: .text(.answer)) === text)
      #expect(pool.take(id: "a3", kind: .text(.userMessage)) == nil)
    }

    @Test("A scroll hands the answers past its lookahead to the prewarm, nearest first")
    func prewarmAhead() async throws {
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: TranscriptFixture.turns(30)))
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: Self.width)
      defer { window.close() }
      try await letTasksRun(window, milliseconds: 200)
      let driver = TranscriptScrollDriver(screen: window)
      let table = try #require(driver.scrollView?.documentView as? NSTableView)
      let controller = try #require(table.delegate as? TranscriptTableController)
      let top = driver.offset
      let viewport = try #require(driver.scrollView).contentView.bounds.height
      driver.move(to: top - 200)
      let reach = viewport * (TranscriptTableController.lookahead + 2)
      let ahead = table.rows(in: NSRect(x: 0, y: top - 200 - reach, width: 10, height: reach))
      let answers = (ahead.location..<(ahead.location + ahead.length)).filter {
        controller.model.rows[$0].kind == .answer
      }
      #expect(answers.count >= 2)
      for index in answers {
        #expect(controller.prewarmed[controller.model.rows[index].id] != nil)
      }
      let returning = controller.model.rows[try #require(answers.last)].id
      driver.move(to: max(0, top - reach * 2))
      #expect(controller.prewarmed[returning] == nil)
      driver.move(to: top)
      driver.move(to: top - 200)
      #expect(controller.prewarmed[returning] != nil)
    }

    @Test("A large table does not displace a prepared grid and overflowing tables keep raster cache")
    func prepareSmallGridAndOverflow() throws {
      let style = textStyle()
      func prepare(_ rows: String) throws -> Bool {
        let answer = row(TranscriptFixture.answer("a", "| Name | Value |\n| --- | --- |\n" + rows))
        let message = try #require(TranscriptTableTextMessage.make(answer, ramp: style.ramp))
        return TranscriptTableGridView.prepare(message, style: style, width: Self.width)
      }
      #expect(try prepare("| [Guide](https://example.com/guide) | 1 |"))
      let grid = try #require(style.spareGrid)
      #expect(try !prepare(String(repeating: "| Label | 2 |\n", count: 30)))
      #expect(style.spareGrid === grid)

      let rasterStyle = textStyle()
      rasterStyle.surface = .raster
      rasterStyle.setScale(2)
      let document = MessageTextFixture.document(
        "| Name | Date | Total |\n|---|---|---|\n| A | B | C |")
      let width: CGFloat = 80
      let key = MessageTextRasterKey(document: document.serial, width: width, scale: 2)
      let drawn = MessageTextRaster.make(
        document.run, width: width, scale: 2, style: try #require(rasterStyle.rasterStyle))
      try #require(drawn.overflows)
      MessageTextRasters.shared.store(drawn, for: key)
      let cell = TranscriptTableTextCell(style: rasterStyle)
      let run = cell.makeRun(
        document, raster: rasterStyle.raster(for: document, width: width), width: width)
      defer { run.release() }
      guard case .live = run else {
        Issue.record("Expected live scrollable table")
        return
      }
      #expect(MessageTextRasters.shared.raster(for: key) === drawn)
    }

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
      environment.values?.isDark = true
      await screen.settleTasks()
      #expect(column.content === original)
      root.content = cell
      #expect(await screen.waitUntil { column.context.isDark && column.content !== original })
    }

    @Test("Reused tables reset horizontal offset for new answers and share spare grids until mounted")
    func tableRecyclingAndCodeScroll() throws {
      let style = textStyle()
      let cell = TranscriptTableTextCell(style: style)
      let value = String(repeating: "description ", count: 8)
      let source = "| Summary | Notes |\n| --- | --- |\n| \(value) | \(value) |"
      let first = row(TranscriptFixture.answer("first", source))
      cell.show(first, version: 0, width: 340)
      let block = try #require(cell.runs.first?.view as? TranscriptTableGridView)
      block.grid.contentView.scroll(to: CGPoint(x: 85, y: 0))
      block.grid.reflectScrolledClipView(block.grid.contentView)
      #expect(block.grid.contentView.bounds.minX > 0)
      cell.show(first, version: 1, width: 350)
      #expect(block.grid.contentView.bounds.minX > 0)
      cell.show(row(TranscriptFixture.answer("second", source)), version: 1, width: 350)
      let next = try #require(cell.runs.first?.view as? TranscriptTableGridView)
      #expect(next.grid.contentView.bounds.minX == 0)

      let recycled = TranscriptTableTextCell(style: style)
      let tableSource = "| Name | Value |\n| --- | --- |\n| Before | 1 |"
      recycled.show(row(TranscriptFixture.answer("g1", tableSource)), version: 0, width: 340)
      let grid = try #require(recycled.runs.first?.view as? TranscriptTableGridView)
      recycled.releaseContent()
      #expect(style.spareGrid === grid)
      let other = TranscriptTableTextCell(style: style)
      other.show(
        row(TranscriptFixture.answer("g2", tableSource.replacingOccurrences(of: "Before", with: "After"))),
        version: 0, width: 340)
      #expect(other.runs.first?.view === grid)
      grid.grid.cells.mountFields()
      other.releaseContent()
      #expect(style.spareGrid == nil)

      let rasterStyle = textStyle()
      rasterStyle.surface = .raster
      rasterStyle.setScale(2)
      let codeCell = TranscriptTableTextCell(style: rasterStyle)
      let codeRow = row(TranscriptFixture.answer("code-scroll", "```swift\nlet value = 25\n```"))
      codeCell.show(codeRow, version: 0, width: Self.width)
      guard case .raster(let drawn)? = codeCell.runs.first else {
        Issue.record("Expected drawn code block")
        return
      }
      let codeBlock = try #require(drawn.document.run.chrome.keys.first)
      codeCell.showLive(drawn.document, block: codeBlock, wraps: false)
      let live = try #require(codeCell.texts.first)
      codeCell.releaseContent()
      codeCell.show(codeRow, version: 0, width: Self.width)
      #expect(codeCell.texts.first === live)
      #expect((live.chromeViews[codeBlock] as? MessageCodeHeaderView)?.wrapsLines == false)
    }

    @Test("Mounted and parked answers refresh environment lazily while retaining live links and focus")
    func mountedAndParkedEnvironment() async throws {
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
      values.isDark = true
      environment.values = relay.context(in: values)
      #expect(await screen.waitUntil { column.context.isDark })
    }

    @Test("Streaming formats closed paragraphs once, invalidates rewritten links, and keeps selection")
    func streamingPrefixAndTextEdits() throws {
      let palette = MessageTextPalette(
        MessageTextStyle(environment: NativeViewContext(), code: MessageCodeFont()))
      let renderer = MessageTextStreamBuilder(palette: palette)
      let source = "Read [this](https://example.org/first).\n\nSecond"
      let original = renderer.document(MarkdownParser.parse(source))
      let extra = source + " paragraph.\n\nLast"
      let appended = renderer.document(MarkdownParser.parse(extra))
      #expect(original.closedPrefix.origin != nil && original.closedPrefix.origin === appended.closedPrefix.origin)
      #expect(
        MessageTextDocument.unchangedPrefix(of: original, and: appended, upTo: .max)
          == original.tailStart)
      let revised = extra.replacingOccurrences(of: "/first", with: "/second")
      let rewritten = renderer.document(MarkdownParser.parse(revised))
      #expect(rewritten.closedPrefix.origin !== appended.closedPrefix.origin)
      #expect(MessageTextDocument.unchangedPrefix(of: appended, and: rewritten, upTo: .max) == 0)

      let intro = "# Heading\n\nRead [this](https://example.org).\n\n"
      let samples = [
        intro + "The first line",
        intro + "The first line grows\n\n```swift\nlet x = 1\n```\n\nAfter",
        "# Edited\n\nRead [that](https://example.com).\n\nShorter",
      ]
      let streamBuilder = MessageTextStreamBuilder(palette: palette)
      var firstDoc: MessageTextDocument?
      for (index, text) in samples.enumerated() {
        let blocks = MarkdownParser.parse(text)
        let built = streamBuilder.document(blocks)
        var full = MessageTextBuilder(palette: palette)
        full.lastBlockIsOpen = true
        let expected = full.document(blocks)
        #expect(built.text.string == expected.text.string && built.tailStart == expected.tailStart)
        if index == 0 {
          firstDoc = built
        } else {
          let previous = try #require(firstDoc)
          let old = try #require(
            unsafe previous.text.attribute(.messageAccessibility, at: 0, effectiveRange: nil)
              as? MessageAccessibilityMark)
          let current = try #require(
            unsafe built.text.attribute(.messageAccessibility, at: 0, effectiveRange: nil)
              as? MessageAccessibilityMark)
          #expect((old === current) == (index == 1))
        }
      }

      let environment = textCellEnvironment()
      let style = textCellStyle(environment)
      style.surface = .raster
      style.setScale(2)
      let cell = TranscriptTableTextCell(style: style)
      let selected = NSRange(location: 2, length: 4)
      cell.show(textCellRow(streamingAnswer("Stable paragraph.\n\nStreaming selection")), version: 0, width: textCellWidth)
      let view = try #require(cell.texts.first)
      view.textView.setSelectedRange(selected)
      cell.show(textCellRow(streamingAnswer("Stable paragraph.\n\nStreaming selection grows.")), version: 1, width: textCellWidth)
      #expect(cell.texts.first === view && view.textView.selectedRange() == selected)
      var settled = streamingAnswer("Stable paragraph.\n\nStreaming selection grows.")
      settled.isStreaming = false
      cell.show(textCellRow(settled), version: 2, width: textCellWidth)
      #expect(cell.texts.first === view && !view.isStreaming && view.textView.selectedRange() == selected)
      cell.show(textCellRow(streamingAnswer("Another answer", id: "a-stream-second")), version: 0, width: textCellWidth)
      #expect(cell.texts.first !== view && cell.texts.first?.textView.selectedRange().length == 0)
    }

    @Test("The realized answer transitions between preparing, native text, rich content, and streaming grids")
    func streamingTransitionsAndGrid() async throws {
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: [streamingAnswer("")]))
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: 520, height: 820)
      defer { screen.close() }
      try await letTasksRun(screen)
      let controller = try tableController(of: screen)
      let preparing = try textCell("a-stream-native", in: screen)
      #expect(preparing.runs.isEmpty)

      for (text, expected) in [
        ("Sending text", TranscriptTableCellKind.text(.answer)),
        ("Sending text\n\n```mermaid\ngraph TD\nA --> B\n```", .hosted(.answer)),
        ("Build results", .text(.answer)),
      ] {
        conversation.state.rows = [streamingAnswer(text)]
        conversation.state.revision += 1
        try await letTasksRun(screen)
        let index = try #require(controller.model.index(of: "a-stream-native"))
        let realized = try #require(controller.realizedCell(at: index))
        #expect(realized.kind == expected && controller.model.height(at: index) == realized.idealHeight)
      }

      let cell = try textCell("a-stream-native", in: screen)
      let intro = try #require(cell.texts.first)
      let selection = NSRange(location: 0, length: 5)
      intro.textView.setSelectedRange(selection)
      let heading = String(repeating: "Wide heading ", count: 8)
      let prefix = "Build results\n\n| \(heading) | Second |\n| --- | --- |\n| item | one |"
      conversation.state.rows = [streamingAnswer(prefix)]
      conversation.state.revision += 1
      try await letTasksRun(screen)
      let mixed = try textCell("a-stream-native", in: screen)
      let grid = try #require(mixed.runs.compactMap { $0.view as? TranscriptTableGridView }.first)
      grid.grid.contentView.scroll(to: NSPoint(x: 48, y: 0))
      grid.grid.reflectScrolledClipView(grid.grid.contentView)
      let offset = grid.grid.contentView.bounds.minX
      #expect(offset > 0)
      var settledRow = streamingAnswer(prefix + "\n| second | two |\n\nNotes follow.")
      settledRow.isStreaming = false
      conversation.state.rows = [settledRow]
      conversation.state.revision += 1
      try await letTasksRun(screen)
      let settled = try textCell("a-stream-native", in: screen)
      #expect(settled.runs[1].view === grid && grid.grid.contentView.bounds.minX == offset)
      #expect(settled.texts.first === intro && intro.textView.selectedRange() == selection)
    }
  }
#endif
