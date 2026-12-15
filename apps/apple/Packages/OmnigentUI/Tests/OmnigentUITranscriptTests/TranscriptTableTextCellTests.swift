#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Settled messages in the table transcript drawn as TextKit text in AppKit cells: how they
  /// size and measure, which rows they take, the answers laid out ahead, and their reuse.
  @Suite("Transcript table text cells", .serialized)
  @MainActor
  struct TranscriptTableTextCellTests {
    static let width: CGFloat = 900

    init() {
      SystemSideEffects.reset()
    }

    private static let diagram = "Before\n\n```mermaid\ngraph TD\n  A --> B\n```"

    /// The style a text cell draws in, read from a chat environment with TextKit chosen.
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

    @Test("An answer's height is its text's TextKit measurement plus the row's spacing")
    func answerSizing() throws {
      let style = textStyle()
      #expect(style.isEnabled)
      let cell = TranscriptTableTextCell(style: style)
      let answer = row(
        TranscriptFixture.answer("a1", "## Step\n\nA paragraph with `code`.\n\n- one\n- two"))
      for width in [Self.width, 600] {
        cell.show(answer, version: 0, width: width)
        let text = try #require(cell.texts.first)
        let metrics = TranscriptTableTextMetrics(
          width: width, layoutWidth: .regular, maxWidth: Theme.transcriptWidth)
        let measured = text.measurement(for: metrics.columnWidth)
        #expect(text.frame.minX == metrics.columnX)
        #expect(text.frame.width == metrics.columnWidth)
        #expect(
          cell.idealHeight
            == (measured.height + Theme.Spacing.small + Theme.Spacing.row).rounded(.up))
      }
      // Each width laid out once; showing it again lays out nothing.
      let passes = try #require(cell.texts.first).layoutPasses
      cell.show(answer, version: 0, width: 600)
      #expect(try #require(cell.texts.first).layoutPasses == passes)
    }

    @Test("With runs drawn ahead, a cell shows the drawing at its height, no live text view")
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
      #expect(
        cell.idealHeight
          == (drawn.size.height + Theme.Spacing.small + Theme.Spacing.row).rounded(.up))
      // Off screen the cell lets the bitmap go; shown again, it takes the cached one back.
      cell.releaseBitmaps()
      #expect(view.isReleased)
      cell.show(answer, version: 0, width: Self.width)
      guard case .raster(let shown)? = cell.runs.first else {
        Issue.record("the run shows live once shown again")
        return
      }
      #expect(shown === view)
      #expect(shown.raster === drawn)
    }

    @Test("With runs drawn ahead, a short prompt is drawn at once instead of shown live")
    func shortRunDrawsNow() throws {
      let style = textStyle()
      style.surface = .raster
      style.setScale(2)
      let cell = TranscriptTableTextCell(style: style)
      cell.show(row(TranscriptFixture.user("u-short", "Short?")), version: 0, width: Self.width)
      #expect(cell.texts.isEmpty)
      guard case .raster(let view)? = cell.runs.first else {
        Issue.record("the prompt shows live")
        return
      }
      #expect(view.raster.size.usedWidth < 100)
    }

    @Test("A user's prompt hugs its text in a bubble at the column's trailing edge")
    func promptSizing() throws {
      let cell = TranscriptTableTextCell(style: textStyle())
      cell.show(row(TranscriptFixture.user("u1", "Short?")), version: 0, width: Self.width)
      let text = try #require(cell.texts.first)
      let metrics = TranscriptTableTextMetrics(
        width: Self.width, layoutWidth: .regular, maxWidth: Theme.transcriptWidth)
      let bubble = try #require(cell.subviews.first { $0 is TranscriptTableBubbleView })
      #expect(abs(bubble.frame.maxX - (metrics.columnX + metrics.columnWidth)) < 0.5)
      #expect(text.frame.width < metrics.promptWidth(.regular) / 2)
      #expect(bubble.frame.width == text.frame.width + 2 * Theme.Spacing.large)
      #expect(
        cell.idealHeight
          == (bubble.frame.height + Theme.Spacing.extraSmall + Theme.Spacing.row).rounded(.up))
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
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: rows))
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: Self.width, height: 900)
      defer { window.close() }
      try await letTasksRun(window, milliseconds: 200)
      let driver = TranscriptScrollDriver(screen: window)
      let table = try #require(driver.scrollView?.documentView as? NSTableView)
      let controller = try #require(table.delegate as? TranscriptTableController)
      let expected: [String: TranscriptTableCellKind] = [
        "u1": .text(.userMessage), "a1": .text(.answer),
        "a-diagram": .text(.answer), "a-live": .text(.answer), "queued": .text(.userMessage),
        TranscriptTableRow.footerID: .native(.footer),
      ]
      for (id, kind) in expected {
        let index = try #require(controller.model.index(of: id))
        #expect(controller.cellKind(at: index) == kind, "\(id)")
        let cell = try #require(controller.realizedCell(at: index), "\(id) is on screen")
        #expect(cell.kind == kind, "\(id)")
        // The table lays the row out at the height its cell measured.
        #expect(controller.model.height(at: index) == cell.idealHeight, "\(id)")
      }
      let diagramRow = try #require(controller.model.index(of: "a-diagram"))
      let diagram = try #require(
        controller.realizedCell(at: diagramRow) as? TranscriptTableTextCell)
      // Live or drawn ahead, as the surface the run is chosen.
      #expect(diagram.runs.count { $0.document != nil } == 1, "the text before the diagram")
      let hostsBlock = diagram.runs.contains {
        if case .block = $0 { return true }
        return false
      }
      #expect(hostsBlock)
    }

    @Test("A scroll hands the answers past its lookahead to the prewarm, nearest first")
    func prewarmAhead() async throws {
      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header, rows: TranscriptFixture.turns(30)))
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
      // The rows from the viewport's top up through the lookahead and the prewarm's reach.
      let reach = viewport * (TranscriptTableController.lookahead + 2)
      let ahead = table.rows(in: NSRect(x: 0, y: top - 200 - reach, width: 10, height: reach))
      let answers = (ahead.location..<(ahead.location + ahead.length)).filter {
        controller.model.rows[$0].kind == .answer
      }
      #expect(answers.count >= 2)
      for index in answers {
        #expect(controller.prewarmed[controller.model.rows[index].id] != nil, "row \(index)")
      }
      let returning = controller.model.rows[try #require(answers.last)].id
      driver.move(to: max(0, top - reach * 2))
      #expect(controller.prewarmed[returning] == nil)
      driver.move(to: top)
      driver.move(to: top - 200)
      #expect(controller.prewarmed[returning] != nil)
    }

    @Test("Idle measuring leaves answers to the prewarm, then measures every row in reach")
    func idleMeasuringWaitsForPrewarm() async throws {
      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header, rows: TranscriptFixture.turns(30, startingAt: 200)))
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
      window.run(
        for: TranscriptTableController.prefetchDelay + TranscriptTableController.prewarmPatience
          + 1)
      let shown = try #require(driver.scrollView).contentView.bounds
      let reach = shown.insetBy(
        dx: 0, dy: -shown.height * TranscriptTableController.prefetchReach)
      for index in controller.model.rows.indices {
        let rect = table.rect(ofRow: index)
        guard rect.minY >= reach.minY, rect.maxY <= reach.maxY else { continue }
        #expect(!controller.model.needsMeasure(at: index), "row \(index)")
      }
    }

    @Test("Answers asked for ahead go nearest the reader first, those behind a moving one last")
    func prioritizeOrder() {
      let prewarm = MessageTextPrewarm(limit: 3)
      prewarm.focus(at: 100, direction: 1)
      prewarm.prioritize(["a", "b", "c"], at: [400, 150, 60])
      // Ahead of the reader: b 50 points, a 300; c is 40 behind, which counts as 120.
      #expect(prewarm.pendingTexts == ["b", "c", "a"])
      prewarm.focus(at: 500, direction: -1)
      #expect(prewarm.pendingTexts == ["a", "b", "c"], "scrolling up from 500")
      // Past the limit the oldest ask goes.
      prewarm.prioritize(["d"], at: [450])
      #expect(prewarm.pendingTexts == ["d", "b", "c"])
    }

    @Test("A parked cell goes back to its row only as the same kind of cell")
    func poolByKind() {
      let style = textStyle()
      var pool = TranscriptTableCellPool()
      let text = TranscriptTableTextCell(style: style)
      text.show(row(TranscriptFixture.answer("a1")), version: 0, width: Self.width)
      pool.park(text)
      #expect(pool.take(id: "a1", kind: .text(.answer)) === text)
      pool.park(text)
      // The row now shows hosted (it streams again, say): its text cell becomes a spare.
      #expect(pool.take(id: "a1", kind: .hosted(.answer)) == nil)
      #expect(pool.take(id: "a2", kind: .text(.answer)) === text)
      #expect(pool.take(id: "a3", kind: .text(.userMessage)) == nil)
    }
  }

  extension TranscriptTableTextCellTests {
    @Test("Reusing a table for a different answer starts at its leading column")
    func reusedTablePosition() throws {
      let cell = TranscriptTableTextCell(style: textStyle())
      let value = String(repeating: "description ", count: 8)
      let source = "| Summary | Notes |\n| --- | --- |\n| \(value) | \(value) |"
      let first = row(TranscriptFixture.answer("first", source))
      cell.show(first, version: 0, width: 340)
      let block = try #require(cell.runs.first?.view as? TranscriptTableGridView)
      let scroll = block.grid
      scroll.contentView.scroll(to: CGPoint(x: 85, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      #expect(scroll.contentView.bounds.minX > 0)
      cell.show(first, version: 1, width: 350)
      #expect(scroll.contentView.bounds.minX > 0)
      cell.show(row(TranscriptFixture.answer("second", source)), version: 1, width: 350)
      let next = try #require(cell.runs.first?.view as? TranscriptTableGridView)
      #expect(next.grid.contentView.bounds.minX == 0)
    }

    @Test("A measured table can lend its grid to a different row until its fields mount")
    func recycledTable() throws {
      let style = textStyle()
      let cell = TranscriptTableTextCell(style: style)
      let source = "| Name | Value |\n| --- | --- |\n| Before | 1 |"
      cell.show(row(TranscriptFixture.answer("first", source)), version: 0, width: 340)
      let grid = try #require(cell.runs.first?.view as? TranscriptTableGridView)
      cell.releaseContent()
      #expect(style.spareGrid === grid)
      let other = TranscriptTableTextCell(style: style)
      let changed = source.replacingOccurrences(of: "Before", with: "After")
      other.show(row(TranscriptFixture.answer("second", changed)), version: 0, width: 340)
      #expect(other.runs.first?.view === grid)
      grid.grid.cells.mountFields()
      let values = grid.grid.cells.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
      #expect(values.contains("After") && !values.contains("Before"))
      other.releaseContent()
      #expect(style.spareGrid == nil)
    }

    @Test("A large table does not displace a prepared grid during a scroll")
    func prepareSmallGrid() throws {
      let style = textStyle()
      func prepare(_ rows: String) throws -> Bool {
        let answer = row(TranscriptFixture.answer("a", "| Name | Value |\n| --- | --- |\n" + rows))
        let message = try #require(TranscriptTableTextMessage.make(answer, ramp: style.ramp))
        return TranscriptTableGridView.prepare(message, style: style, width: Self.width)
      }
      #expect(try prepare("| [Guide](https://example.com/guide) | 1 |"))
      let grid = try #require(style.spareGrid)
      let first = grid.markdownTable
      #expect(try !prepare(String(repeating: "| Label | 2 |\n", count: 30)))
      #expect(try !prepare("| Label | " + String(repeating: "word ", count: 2000) + " |"))
      #expect(style.spareGrid === grid)
      #expect(grid.markdownTable == first)
    }

    @Test("A recycled code row keeps its horizontal scrolling mode")
    func recycledCodeRemainsLive() throws {
      let style = textStyle()
      style.surface = .raster
      style.setScale(2)
      let cell = TranscriptTableTextCell(style: style)
      let answer = row(TranscriptFixture.answer("code-scroll", "```swift\nlet value = 25\n```"))
      cell.show(answer, version: 0, width: Self.width)
      guard case .raster(let drawn)? = cell.runs.first else {
        Issue.record("Expected a drawn code block before enabling horizontal scrolling")
        return
      }
      let block = try #require(drawn.document.run.chrome.keys.first)
      cell.showLive(drawn.document, block: block, wraps: false)
      let live = try #require(cell.texts.first)
      cell.releaseContent()
      cell.show(answer, version: 0, width: Self.width)
      #expect(cell.texts.first === live)
      #expect((live.chromeViews[block] as? MessageCodeHeaderView)?.wrapsLines == false)
    }

    @Test("Reusing a wide table keeps the cached overflow measurement")
    func reuseOverflowingTable() throws {
      let style = textStyle()
      style.surface = .raster
      style.setScale(2)
      let document = MessageTextFixture.document(
        "| Name | Date | Total |\n|---|---|---|\n| A | B | C |")
      let width: CGFloat = 80
      let key = MessageTextRasterKey(document: document.serial, width: width, scale: 2)
      let drawn = MessageTextRaster.make(
        document.run, width: width, scale: 2, style: try #require(style.rasterStyle))
      try #require(drawn.overflows)
      MessageTextRasters.shared.store(drawn, for: key)
      let cell = TranscriptTableTextCell(style: style)
      let run = cell.makeRun(
        document, raster: style.raster(for: document, width: width), width: width)
      defer { run.release() }
      guard case .live = run else {
        Issue.record("Expected a live, horizontally scrollable table")
        return
      }
      #expect(MessageTextRasters.shared.raster(for: key) === drawn)
    }
  }

  extension TranscriptTableScrollingTests {
    @Test("Scrolling prepares the next grid even with cached text", arguments: [false, true])
    func approachingGrid(warmed: Bool) async throws {
      let conversation = session(turns: 40)
      let text = "| Name | Value |\n| --- | --- |\n| [Guide](https://example.com/guide) | 1 |"
      conversation.state.rows.insert(TranscriptFixture.answer("grid", text), at: 20)
      let (driver, controller) = try await screen(conversation)
      defer { driver.screen.close() }
      let index = try #require(controller.model.index(of: "grid"))
      let scroller = try #require(driver.scrollView)
      if warmed { controller.prewarmAnswers(in: controller.tableView.rect(ofRow: index)) }
      driver.screen.liveScroll(scroller, began: true)
      controller.prewarmAnswers(in: controller.tableView.rect(ofRow: index), scrolling: true)
      let grid = try #require(controller.textStyle.spareGrid)
      _ = controller.measureAhead(index)
      let cell = try #require(controller.pool.parkedCell(for: "grid") as? TranscriptTableTextCell)
      #expect(cell.runs.first?.view === grid)
      driver.screen.liveScroll(scroller, began: false)
    }
  }
#endif
