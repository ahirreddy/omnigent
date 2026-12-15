#if os(macOS) && DEBUG
  import AppKit
  import Observation
  import OmnigentViewTesting
  import QuartzCore
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Where the table transcript keeps its reader through a new width, a hidden tab and the bars
  /// over it.
  @Suite("Transcript table resizing", .serialized)
  @MainActor
  struct TranscriptTableResizeTests {
    private static let wide: CGFloat = 900
    private static let narrow: CGFloat = 480
    private static let height: CGFloat = 600

    /// Answers of a few long paragraphs, so a narrower pane makes every row taller.
    private func session() -> LiveConversation {
      let paragraph = String(repeating: "A reasonably long line of the answer. ", count: 30)
      let rows = (0..<30).flatMap { index in
        [
          TranscriptFixture.user("u\(index)", "Question \(index)"),
          TranscriptFixture.answer(
            "a\(index)",
            Array(repeating: paragraph, count: 1 + index % 3).joined(separator: "\n\n"),
            responseID: "r\(index)"),
        ]
      }
      return LiveConversation(ConversationViewState(header: TranscriptFixture.header, rows: rows))
    }

    private func open(_ width: PaneWidth, _ tab: TabVisibility = TabVisibility()) async throws
      -> (TranscriptScrollDriver, TranscriptTableController)
    {
      let window = transcriptScreen(
        { context in
          KeptTranscriptView(
            conversation: session(), width: width, tab: tab, table: true, in: context)
        },
        width: Self.wide + 100, height: Self.height)
      try await letOpeningEnd(window)
      let driver = TranscriptScrollDriver(screen: window)
      let controller = try #require(driver.tableController)
      // The reader goes to the middle of the conversation, which stops following.
      let scrollView = try #require(driver.scrollView)
      window.liveScroll(scrollView, began: true)
      driver.move(to: driver.maximumOffset / 2)
      window.liveScroll(scrollView, began: false)
      window.run(for: TranscriptTableController.prefetchDelay + 0.3)
      return (driver, controller)
    }

    /// How far the middle anchor's point is from the viewport's middle, in points.
    private func drift(
      of anchor: TranscriptTableController.MiddleAnchor, _ controller: TranscriptTableController
    ) throws -> CGFloat {
      let index = try #require(controller.model.index(of: anchor.id))
      let rect = controller.tableView.rect(ofRow: index)
      return abs(rect.minY + anchor.fraction * rect.height - controller.readingMiddle)
    }

    @Test("A narrower or wider pane keeps the point under the viewport's middle there")
    func widthKeepsTheMiddle() async throws {
      let width = PaneWidth(Self.wide)
      let (driver, controller) = try await open(width)
      let window = driver.screen
      defer { window.close() }
      for next in [Self.narrow, Self.wide, Self.narrow + 120] {
        let anchor = try #require(controller.middleAnchor())
        width.value = next
        try await letTasksRun(window)
        #expect(abs(controller.model.width - next) < 1)
        #expect(try drift(of: anchor, controller) < 2, "at \(next)")
        #expect(!controller.follow.follows)
      }
    }

    @Test("Only the next resize width is prepared for a settled answer, until reuse")
    func prepareNextWidth() async throws {
      let style = textCellStyle(textCellEnvironment())
      style.surface = .raster
      style.setScale(2)
      style.setLiveResizing(true)
      let cell = TranscriptTableTextCell(style: style)
      let screen = OffscreenWindow(NSView(), width: 700, height: 500)
      defer { screen.close() }
      let answer = textCellRow(
        TranscriptFixture.answer(
          "long", String(repeating: "A longer answer to resize. ", count: 65)))
      cell.show(answer, version: 0, width: 650)
      cell.show(answer, version: 0, width: 640)
      #expect(cell.nextResizeWidth == nil)
      screen.host.addSubview(cell)
      cell.show(answer, version: 0, width: 638)
      let next = style.metrics(width: 638 - TranscriptTableTextStyle.liveResizeSnap).columnWidth
      let prediction = { [weak target = cell.nextResizeWidth] in target?.width }
      #expect(prediction() == next)
      let document = try #require(cell.runs.first?.document)
      let ready = await screen.waitUntil(idleRecheck: .milliseconds(20)) {
        style.raster(for: document, width: next) != nil
      }
      #expect(ready)
      cell.show(answer, version: 0, width: 640)
      #expect(prediction() == nil)
      #expect(cell.nextResizeWidth?.width == style.metrics(width: 672).columnWidth)
      cell.show(textCellRow(TranscriptFixture.answer("other", "New row")), version: 0, width: 650)
      #expect(cell.nextResizeWidth == nil)
    }

    @Test("Dragging a workspace divider holds text widths and restores the exact reading position")
    func splitDrag() async throws {
      let width = PaneWidth(500)
      let (driver, controller) = try await open(width)
      let window = driver.screen
      defer { window.close() }
      let anchor = try #require(controller.middleAnchor())
      let overlay = WorkspaceDividerOverlay(frame: window.host.bounds)
      window.host.addSubview(overlay)
      overlay.update(
        .classic(0.5), source: .classic(0.5), color: .separatorColor,
        drag: { _, share in width.value = 1000 * share }, commit: { _, _ in })
      let end = CGPoint(x: 595, y: 300)
      try window.dragGesture(from: CGPoint(x: 500, y: 300), through: [end], releases: false)
      await window.settleTasks()
      let dragged = controller.model.width
      #expect(dragged > 550)
      #expect(controller.widthHolds.contains(.columnMotion))
      #expect(controller.heldTextDiffers(at: dragged))
      #expect(try drift(of: anchor, controller) < 2)

      try window.sendMouse(.leftMouseUp, end)
      window.run(for: TranscriptTableController.columnMotionQuiet + 0.2)
      #expect(controller.widthHolds.isEmpty)
      #expect(!controller.heldTextDiffers(at: dragged))
      #expect(try drift(of: anchor, controller) < 2)
      width.value = 540
      try await letTasksRun(window)
      #expect(controller.widthHolds.isEmpty)
    }

    @Test("A reader at the top stays there through a new width; one following stays at the end")
    func widthKeepsTheEnds() async throws {
      let width = PaneWidth(Self.wide)
      let (driver, controller) = try await open(width)
      let window = driver.screen
      defer { window.close() }
      driver.move(to: controller.minimumOffset)
      width.value = Self.narrow
      try await letTasksRun(window)
      #expect(abs(driver.offset - controller.minimumOffset) < 1)

      controller.jumpToLatest()
      window.settle()
      width.value = Self.wide
      try await letTasksRun(window)
      #expect(abs(driver.offset - driver.maximumOffset) < 1)
      #expect(controller.follow.follows)
    }

    @Test("A tall answer covering the new viewport needs no neighboring rows measured")
    func tallAnswerCoversViewport() async throws {
      let (driver, controller) = try await open(PaneWidth(Self.narrow))
      defer { driver.screen.close() }
      let index = try #require(controller.model.index(of: "a14"))
      let next = controller.model.rows[index + 1].id
      controller.model.markStale(["a14", next])
      controller.measureAround("a14", centeredAt: 0.5)
      #expect(controller.model.height(at: index) > controller.clipView.bounds.height)
      #expect(!controller.model.needsMeasure(at: index))
      #expect(controller.model.needsMeasure(at: index + 1))
      controller.measureAround("a14", centeredAt: 0.99)
      #expect(!controller.model.needsMeasure(at: index + 1))
    }

    @Test("A hidden tab takes no width and measures nothing; shown, it keeps the reader's place")
    func hiddenTabHoldsItsWidth() async throws {
      let width = PaneWidth(Self.wide)
      let tab = TabVisibility()
      let (driver, controller) = try await open(width, tab)
      let window = driver.screen
      defer { window.close() }
      let anchor = try #require(controller.middleAnchor())
      let measured = controller.measurements
      let hiding = HangTrace.tallies()

      tab.isHidden = true
      try await letTasksRun(window)
      for next in [Self.narrow, Self.narrow + 100, Self.narrow + 200] {
        width.value = next
        try await letTasksRun(window)
      }
      window.run(for: TranscriptTableController.prefetchDelay + 0.3)
      #expect(abs(controller.model.width - Self.wide) < 1)
      #expect(controller.measurements == measured)
      #expect(HangTrace.tallies().count("transcript width", since: hiding) == 0)

      let showing = HangTrace.tallies()
      tab.isHidden = false
      try await letTasksRun(window)
      #expect(abs(controller.model.width - (Self.narrow + 200)) < 1)
      #expect(HangTrace.tallies().count("transcript width", since: showing) == 1)
      #expect(try drift(of: anchor, controller) < 2)
    }

    @Test("The rows fade out across the bars over them")
    func softEdges() async throws {
      let (driver, controller) = try await open(PaneWidth(Self.wide))
      let window = driver.screen
      defer { window.close() }
      let scrollView = try #require(driver.scrollView as? TranscriptTableScrollView)
      #expect(scrollView.layer?.mask == nil)

      controller.setInsets(ContentInsets(top: 30, leading: 0, bottom: 120, trailing: 0))
      window.settle()
      let mask = try #require(scrollView.layer?.mask as? CAGradientLayer)
      let height = Double(scrollView.bounds.height)
      let locations = try #require(mask.locations).map(\.doubleValue)
      // The layer's unit space runs up from the bottom of a view that is not flipped.
      let (first, last): (Double, Double) = scrollView.isFlipped ? (30, 120) : (120, 30)
      let expected = [0, first / height, 1 - last / height, 1]
      #expect(zip(locations, expected).allSatisfy { abs($0 - $1) < 0.001 }, "\(locations)")
      #expect(mask.colors?.count == 4)

      controller.setInsets(ContentInsets())
      window.settle()
      #expect(scrollView.layer?.mask == nil)
    }
  }
#endif
