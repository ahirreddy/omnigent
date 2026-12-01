#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptTableScrollingTests {
    @Test(
      "Restoring a measured page defers offscreen sizing, and an unmeasured page sizes its landing",
      arguments: [false, true])
    func restoringHistoryViewport(hasStaleVisibleRow: Bool) async throws {
      let conversation = session(turns: 24)
      // The landing buffer needs a complete row beyond the visible range.
      for index in conversation.state.rows.indices
      where conversation.state.rows[index].role == .assistant {
        conversation.state.rows[index].text = "A short answer."
      }
      let (driver, controller) = try await screen(conversation, renderer: .textKit)
      let window = driver.screen
      defer { window.close() }
      try scroll(window, driver, to: driver.maximumOffset / 2)
      let anchor = try #require(controller.readingAnchor())
      let bounds = controller.clipView.bounds
      let visible = controller.tableView.rows(in: bounds)
      let landing = controller.tableView.rows(
        in: NSRect(
          x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height * 1.5))
      let offscreen = NSMaxRange(visible)
      try #require(visible.length > 1 && offscreen < NSMaxRange(landing))
      let first = visible.location + 1
      let rows = controller.model.rows
      controller.isAdjusting = true
      controller.move(to: controller.minimumOffset)
      controller.isAdjusting = false
      for index in visible.location..<NSMaxRange(visible) {
        controller.model.record(controller.model.height(at: index), at: index)
      }
      controller.model.markStale([rows[offscreen].id])
      if hasStaleVisibleRow { controller.model.markStale([rows[first].id]) }
      controller.restore(anchor, keepsViewport: true)
      #expect(isReading(anchor, controller))
      #expect(!controller.model.needsMeasure(at: first))
      #expect(controller.model.needsMeasure(at: offscreen) == !hasStaleVisibleRow)
    }

    @Test("Hovering an older turn previews its answer when live rows are supplied separately")
    func liveRowsPreview() async throws {
      let preview = "Reply from the older live turn"
      var rows = TranscriptFixture.turns(12, startingAt: 20)
      rows[1] = TranscriptFixture.answer("a20", preview, responseID: "r20")
      let (driver, _) = try await screen(
        LiveConversation.rowless(hasMore: false), rows: LiveRowsSource(rows), renderer: .textKit)
      let window = driver.screen
      defer { window.close() }
      let tick = try #require(
        window.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == TurnRailContent.identifier("u20")
        })
      let rect = tick.convert(tick.bounds, to: window.host)
      let point = CGPoint(
        x: rect.midX, y: window.host.isFlipped ? rect.midY : window.host.bounds.height - rect.midY)
      #expect(try !window.shows(preview))
      try window.hover(point)
      #expect(try window.shows(preview))
      try window.endHover()
      #expect(try !window.shows(preview))
    }

    @Test("Replacing the displayed turns at the same scroll position moves the rail selection")
    func replacedVisibleTurns() async throws {
      let conversation = session(turns: 14)
      let (driver, controller) = try await screen(conversation, renderer: .textKit)
      let window = driver.screen
      defer { window.close() }
      let prefix = TurnRailContent.identifier("")
      func selectedTurn() -> String? {
        window.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier().hasPrefix(prefix) && $0.isAccessibilitySelected()
        }?.accessibilityIdentifier()
      }
      controller.show("a15", at: .top)
      try await letTasksRun(window)
      let before = try #require(selectedTurn())
      let range = controller.visibleRange
      let oldID = String(before.dropFirst(prefix.count))
      let index = try #require(conversation.state.rows.firstIndex { $0.id == oldID })
      conversation.state.rows[index].id = "replaced-" + oldID
      conversation.state.revision += 1
      try await letTasksRun(window, milliseconds: 200)
      #expect(controller.visibleRange == range)
      #expect(selectedTurn() == TurnRailContent.identifier("replaced-" + oldID))
    }

    @Test("Scroll geometry measures after the table finishes resizing its row-height cache")
    func frameResizeLeavesMeasuringToScroll() async throws {
      let (driver, controller) = try await screen(session(turns: 30), renderer: .textKit)
      let window = driver.screen
      defer { window.close() }
      try scroll(window, driver, to: driver.maximumOffset * 0.5)
      window.settle()
      let table = controller.tableView
      table.postsFrameChangedNotifications = true
      controller.model.invalidateHeights()
      let target = NSPoint(x: 0, y: driver.maximumOffset * 0.2)
      let samples = HostLog()
      let observer = NotificationCenter.default.addObserver(
        forName: NSView.frameDidChangeNotification, object: table, queue: nil
      ) { _ in
        MainActor.assumeIsolated {
          let before = controller.measurements
          _ = controller.clipWillMove(to: target)
          samples.add(String(controller.measurements - before))
        }
      }
      let size = table.frame.size
      table.setFrameSize(NSSize(width: size.width, height: size.height + 1))
      NotificationCenter.default.removeObserver(observer)
      #expect(!samples.entries.isEmpty)
      #expect(samples.entries.allSatisfy { $0 == "0" })
      let before = controller.measurements
      _ = controller.clipWillMove(to: target)
      #expect(controller.measurements > before)
    }

    func expectVisibleRowContent(_ controller: TranscriptTableController) {
      let visible = controller.tableView.rows(in: controller.clipView.bounds.insetBy(dx: 0, dy: 2))
      #expect(visible.length > 0)
      for row in visible.location..<NSMaxRange(visible) {
        #expect(controller.realizedCell(at: row)?.shown?.id == controller.model.rows[row].id)
      }
    }

    @Test("Paging respects a focused message, accessibility readers and hidden windows")
    func prependViewportReaders() async throws {
      let conversation = session(turns: 24, hasMore: true)
      let (driver, controller) = try await screen(
        conversation, actions: pagingActions, renderer: .textKit)
      let window = driver.screen
      defer { window.close() }
      try scroll(window, driver, to: driver.maximumOffset * 0.5)
      window.settle()
      let page = TranscriptTableChange(removed: 1..<1, inserted: 1..<5, changed: [])
      #expect(controller.canDeferPrependViewport(page))
      var mixed = page
      mixed.changed = [4]
      #expect(!controller.canDeferPrependViewport(mixed))
      window.window.orderOut(nil)
      #expect(!controller.canDeferPrependViewport(page))
      window.window.orderFrontRegardless()

      let isVisible = { (view: NSView) in
        view.convert(view.bounds, to: controller.tableView).intersects(controller.clipView.bounds)
      }
      let views = window.allViews
      let text = try #require(
        views.compactMap { $0 as? MessageTextKitView }.first(where: isVisible)
          ?? views.compactMap { $0 as? MessageTextRasterView }.first(where: isVisible)?
          .activate().textView)
      #expect(window.window.makeFirstResponder(text))
      #expect(!controller.canDeferPrependViewport(page))
      text.setSelectedRange(NSRange(location: 0, length: 1))
      let anchor = try #require(controller.readingAnchor())
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(2, startingAt: 4), at: 0)
      conversation.state.revision += 1
      conversation.state.historyReads += 1
      window.settle()
      #expect(isReading(anchor, controller))
      #expect(window.window.firstResponder === text)
      #expect(text.selectedRange() == NSRange(location: 0, length: 1))

      _ = window.window.makeFirstResponder(nil)
      _ = controller.tableView.accessibilityChildren()
      #expect(controller.isReadByAssistiveClient)
      #expect(!controller.canDeferPrependViewport(page))
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(2), at: 0)
      conversation.state.revision += 1
      conversation.state.historyReads += 1
      window.settle()
      let elements = controller.tableView.accessibilityChildren() ?? []
      #expect(elements.compactMap { $0 as? TranscriptRowElement }.contains { $0.rowID == "u0" })
      #expect(isReading(anchor, controller))
    }
  }
#endif
