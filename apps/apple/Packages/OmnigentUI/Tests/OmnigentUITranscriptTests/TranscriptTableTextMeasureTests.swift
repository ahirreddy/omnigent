#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Settled messages far from view, measured from their runs' laid-out sizes with no views.
  @Suite("Transcript table text measuring", .serialized)
  @MainActor
  struct TranscriptTableTextMeasureTests {
    static let width: CGFloat = 900
    private static let diagram = "Before\n\n```mermaid\ngraph TD\n  A --> B\n```"

    init() {
      SystemSideEffects.reset()
    }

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

    /// Measures a block in a hosting view of its own.
    private func blockHeight(_ style: TranscriptTableTextStyle)
      -> (MarkdownBlock, Int, CGFloat) -> CGFloat
    {
      { block, piece, width in
        let view = TranscriptTableBlockView.make(environment: style.environment)
        view.show(block, piece: piece, width: width)
        return view.idealHeight
      }
    }

    @Test("A row far from view measures from its runs' sizes as tall as its cell shows it")
    func measuredFromSizes() throws {
      let style = textStyle()
      let worked = TranscriptFixture.answer(
        "a-worked", "## Step\n\nA paragraph with `code`.\n\n```swift\nlet a = 1\n```\n\n- one")
      var decoration = MessageDecoration()
      decoration.workedFor = 12
      let rows = [
        TranscriptTableRow(
          .segment(
            SegmentEntry(
              segment: .item(.message(worked)), decorations: [worked.id: decoration],
              duration: nil))),
        row(TranscriptFixture.user("u-far", "A question that is short.")),
        row(TranscriptFixture.answer("a-diagram-far", Self.diagram)),
      ]
      for shown in rows {
        let message = try #require(TranscriptTableTextMessage.make(shown, ramp: style.ramp))
        let measured = try #require(
          TranscriptTableTextCell.measuredHeight(
            of: message, style: style, width: Self.width, blockHeight: blockHeight(style)))
        let cell = TranscriptTableTextCell(style: style)
        cell.show(shown, version: 0, width: Self.width)
        #expect(measured == cell.idealHeight, "\(shown.id)")
      }
    }

    @Test("A text cell shows its typeset inline math, and a far row measures with it")
    func inlineMath() throws {
      let style = textStyle()
      let answer = row(
        TranscriptFixture.answer("a-math", "The ratio \\(x_i^2 + 1\\) grows with each step."))
      let message = try #require(TranscriptTableTextMessage.make(answer, ramp: style.ramp))
      let tex = try #require(message.runs.first?.inlineMath.first)
      // KaTeX's image for it, as the renderer would have typeset it.
      let context = try #require(
        unsafe CGContext(
          data: nil, width: 60, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      let image = try #require(context.makeImage())
      MessageTextTypesetMath.shared.store(
        RenderedRichBlock(
          image: image, scale: 2, size: CGSize(width: 30, height: 18), baseline: 14),
        for: TranscriptTableTextCell.mathRequest(tex, ramp: style.ramp))
      let cell = TranscriptTableTextCell(style: style)
      cell.show(answer, version: 0, width: Self.width)
      #expect(cell.runs.first?.document?.text.string.contains("\u{FFFC}") == true)
      let measured = try #require(
        TranscriptTableTextCell.measuredHeight(
          of: message, style: style, width: Self.width, blockHeight: blockHeight(style)))
      #expect(measured == cell.idealHeight)
    }

    @Test("A run shown live before its drawing takes the drawing once it arrives")
    func liveRunTakesItsDrawing() throws {
      let style = textStyle()
      style.surface = .raster
      style.setScale(2)
      let long = (0..<40).map { "Line \($0) of a long answer, drawn ahead later." }
        .joined(separator: "\n\n")
      let answer = row(TranscriptFixture.answer("a-long", long))
      let cell = TranscriptTableTextCell(style: style)
      cell.show(answer, version: 0, width: Self.width)
      guard case .live(let live)? = cell.runs.first else {
        Issue.record("a long run with no drawing shows live")
        return
      }
      let height = cell.idealHeight
      let width = TranscriptTableTextMetrics(
        width: Self.width, layoutWidth: .regular, maxWidth: Theme.transcriptWidth
      ).columnWidth
      let drawn = MessageTextRaster.make(
        live.document.run, width: width, scale: 2, style: try #require(style.rasterStyle))
      MessageTextRasters.shared.store(
        drawn, for: MessageTextRasterKey(document: live.document.serial, width: width, scale: 2))
      cell.show(answer, version: 0, width: Self.width)
      guard case .raster(let view)? = cell.runs.first else {
        Issue.record("the run stays live")
        return
      }
      #expect(view.raster === drawn)
      #expect(cell.idealHeight == height)
    }

    @Test("A message's actions keep their buttons when shown again alike, as a hover is")
    func actionsKeepTheirButtons() throws {
      let view = TranscriptMessageActionsView()
      let answer = TranscriptFixture.answer("a-actions", "An answer.")
      view.show(
        MessageActionItem.items(for: answer, actions: ConversationActions()), timestamp: nil)
      let buttons = view.subviews.compactMap { $0 as? NSButton }
      #expect(!buttons.isEmpty)
      view.show(
        MessageActionItem.items(for: answer, actions: ConversationActions()), timestamp: nil)
      #expect(view.subviews.compactMap { $0 as? NSButton } == buttons)
      view.show(
        MessageActionItem.items(for: answer, actions: ConversationActions()),
        timestamp: Date(timeIntervalSince1970: 0))
      let shown = view.subviews.compactMap { $0 as? NSButton }
      #expect(shown.count == buttons.count)
      #expect(view.frame.width > 0)
    }

    @Test("A live resize lays text out at snapped widths, and at the exact one once it ends")
    func liveResize() async throws {
      let metrics = { (width: CGFloat, snap: CGFloat) in
        TranscriptTableTextMetrics(
          width: width, layoutWidth: .regular, maxWidth: Theme.transcriptWidth, snap: snap)
      }
      #expect(metrics(500, 32).columnWidth == 448)
      #expect(metrics(900, 32).columnWidth == Theme.transcriptWidth, "a full column is exact")
      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header, rows: TranscriptFixture.turns(3)))
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: 520, height: 700)
      defer { window.close() }
      try await letTasksRun(window, milliseconds: 200)
      let driver = TranscriptScrollDriver(screen: window)
      let scrollView = try #require(driver.scrollView)
      let table = try #require(scrollView.documentView as? NSTableView)
      let controller = try #require(table.delegate as? TranscriptTableController)
      /// The widths the answers on screen lay their text out at.
      func answerWidths() -> [CGFloat] {
        controller.model.rows.indices.compactMap { index in
          guard controller.model.rows[index].kind == .answer,
            let cell = controller.realizedCell(at: index) as? TranscriptTableTextCell
          else { return nil }
          return cell.runs.first?.view.frame.width
        }
      }
      controller.liveResizeChanged(true)
      for step in 1...5 {
        scrollView.setFrameSize(
          NSSize(width: 520 - CGFloat(step) * 3, height: scrollView.frame.height))
        window.settle(0.02)
        let widths = answerWidths()
        #expect(!widths.isEmpty)
        #expect(widths.allSatisfy { $0.truncatingRemainder(dividingBy: 32) == 0 }, "\(widths)")
      }
      controller.liveResizeChanged(false)
      window.settle(0.05)
      let exact = metrics(controller.model.width, 0).columnWidth
      #expect(answerWidths().allSatisfy { $0 == exact }, "\(answerWidths()) at \(exact)")
      for index in controller.model.rows.indices where controller.realizedCell(at: index) != nil {
        #expect(!controller.model.needsMeasure(at: index), "row \(index)")
      }
    }
  }

  extension TranscriptTableTextMeasureTests {
    private struct ResizingPiece: TranscriptTablePieceContent {
      let width: CGFloat
      let pane: TranscriptPane

      func makeView(reusing previous: NativeView?) -> NativeView {
        SizedContent(NSView(), width: width, height: pane.dock)
      }
    }

    @Test("Rich content reports new heights after display and drops pending changes on reuse")
    func fittedPiece() async {
      let screen = OffscreenWindow(NSView(), width: 400, height: 250)
      defer { screen.close() }
      let pane = TranscriptPane(width: 300, dock: 36)
      let piece = TranscriptTablePieceView(rootView: ResizingPiece(width: pane.width, pane: pane))
      screen.host.addSubview(piece)
      var changes = 0
      piece.sizeChanged = { [weak piece] in
        guard let piece else { return }
        changes += 1
        piece.frame = CGRect(origin: .zero, size: piece.idealSize)
      }
      piece.frame = CGRect(origin: .zero, size: piece.idealSize)
      await screen.settleTasks()
      #expect(changes == 0 && piece.frame.height == 36)
      pane.dock = 104
      await screen.settleTasks()
      #expect(changes == 1 && piece.frame.height == 104)
      pane.dock = 150
      piece.layoutSubtreeIfNeeded()
      let next = TranscriptPane(width: 140, dock: 48)
      piece.present(ResizingPiece(width: next.width, pane: next))
      piece.frame = CGRect(origin: .zero, size: piece.idealSize)
      await screen.settleTasks()
      #expect(changes == 1 && piece.frame.size == CGSize(width: 140, height: 48))
    }

    @Test("Cached display math shares its measured height, exposes TeX and scrolls wide equations")
    func cachedDisplayMath() async throws {
      let style = textStyle()
      let tex = Array(repeating: #"x_i^2 + \frac{1}{2}"#, count: 10).joined(separator: " + ")
      let request = RichBlockRequest(kind: .math(display: true, size: style.ramp.body), source: tex)
      let rendered = try await RichBlockRenderer.shared.render(request)
      let answer = row(TranscriptFixture.answer("a-equation", "$$\n\(tex)\n$$"))
      let message = try #require(TranscriptTableTextMessage.make(answer, ramp: style.ramp))
      let cell = TranscriptTableTextCell(style: style)
      let window = OffscreenWindow(NSView(), width: 400, height: 250)
      defer { window.close() }
      window.host.addSubview(cell)
      cell.show(answer, version: 0, width: 400)
      let math = try #require(cell.runs.compactMap { $0.view as? TranscriptTableMathView }.first)
      let scroll = try #require(math.subviews.compactMap { $0 as? InnerScrollView }.first)
      let image = try #require(scroll.documentView as? NSImageView)
      #expect(image.image?.isTemplate == true && image.image?.size == rendered.size)
      #expect(image.contentTintColor == style.palette?.text)
      #expect(math.accessibilityLabel() == "Math" && math.accessibilityValue() as? String == tex)
      #expect(math.toolTip == tex && image.toolTip == tex)
      let menu = try #require(image.menu)
      #expect(menu.item(at: 0)?.title == "Copy TeX")
      menu.performActionForItem(at: 0)
      #expect(NSPasteboard.general.string(forType: .string) == tex)
      #expect(math.accessibilityCustomActions()?.map(\.name) == ["Copy TeX"])
      math.layoutSubtreeIfNeeded()
      #expect(image.frame.width > scroll.contentView.bounds.width)
      scroll.contentView.scroll(to: CGPoint(x: 40, y: 0))
      #expect(scroll.contentView.bounds.minX > 0)
      let measured = try #require(
        TranscriptTableTextCell.measuredHeight(
          of: message, style: style, width: 400,
          blockHeight: { _, _, _ in
            Issue.record("Cached display math allocated a hosting view for measurement")
            return 0
          }))
      #expect(measured == cell.idealHeight)
      let other = #"y = \sqrt{x}"#
      _ = try await RichBlockRenderer.shared.render(.init(kind: request.kind, source: other))
      cell.show(
        row(TranscriptFixture.answer("small-equation", "$$\n\(other)\n$$")), version: 1, width: 400)
      #expect(cell.runs.contains { $0.view === math })
      #expect(math.subviews.allSatisfy { !($0 is NSScrollView) } && math.toolTip == other)
      #expect(math.imageAlignment == .alignCenter && math.image != nil)
      menu.performActionForItem(at: 0)
      #expect(NSPasteboard.general.string(forType: .string) == other)
      var changed = style.environment.values ?? NativeViewContext()
      changed.dynamicTypeSize = .init(scale: 40.0 / 17)
      style.environment.values = changed
      style.refresh()
      cell.show(answer, version: 2, width: 400)
      #expect(cell.runs.contains { $0.view is TranscriptTableBlockView })
    }

    @Test("A cold equation keeps the reading position as it typesets in a recycled transcript")
    func coldDisplayMathAnchor() async throws {
      let tex = #"\frac{\frac{7}{11}}{\frac{13}{17}}"#
      let request = RichBlockRequest(
        kind: .math(display: true, size: TypeRamp.defaultBody), source: tex)
      #expect(RichBlockRenderer.shared.cached(request) == nil)
      let answers = (0..<30).map { TranscriptFixture.answer("math-step-\($0)", "Step \($0)") }
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: answers))
      let host = TableTranscriptHost(conversation: conversation, actions: ConversationActions())
      var context = NativeViewContext()
      context.flattensGlass = true
      let list = host.makeView(in: context)
      let screen = transcriptScreen(list, width: 500, height: 320)
      defer { screen.close() }
      try await letOpeningEnd(screen)
      let driver = TranscriptScrollDriver(screen: screen)
      let table = try #require(driver.scrollView?.documentView as? NSTableView)
      let controller = try #require(table.delegate as? TranscriptTableController)
      let index = try #require(controller.model.index(of: "math-step-14"))
      controller.readerScrolled()
      driver.move(to: table.rect(ofRow: index).minY - 20)
      let anchor = try #require(controller.readingAnchor())
      conversation.state.rows[14] = TranscriptFixture.answer("math-step-14", "$$\n\(tex)\n$$")
      conversation.state.revision += 1
      // Capture the uncached row before the asynchronous typesetter can finish.
      host.update(list, in: context)
      list.layoutSubtreeIfNeeded()
      let cold = try #require(controller.realizedCell(at: index) as? TranscriptTableTextCell)
      #expect(cold.runs.contains { $0.view is TranscriptTableBlockView })
      _ = try await RichBlockRenderer.shared.render(request)
      await screen.settleTasks()
      let end = try #require(controller.readingAnchor())
      #expect(end.id == anchor.id && abs(end.offset - anchor.offset) < 1)
      let cell = try #require(controller.realizedCell(at: index) as? TranscriptTableTextCell)
      let previous = cell.idealHeight
      let shown = try #require(cell.shown)
      cell.show(controller.model.rows[index], version: shown.version + 1, width: shown.width)
      #expect(cell.runs.contains { $0.view is TranscriptTableMathView })
      #expect(abs(cell.idealHeight - previous) <= 1)
    }
  }
#endif
