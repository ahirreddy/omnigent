#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptTableScrollingTests {
    @Test(
      "Finishing a history read at the top keeps the visible message still",
      arguments: [true, false], [true, false])
    func parkedHistoryCompletion(hasMore: Bool, receivesPage: Bool) async throws {
      let conversation = LiveConversation.rowless(hasMore: true)
      conversation.state.isLoadingHistory = true
      let source = LiveRowsSource(TranscriptFixture.turns(24, startingAt: 20))
      let (driver, controller) = try await screen(
        conversation, rows: source, actions: pagingActions, renderer: .textKit)
      let window = driver.screen
      defer { window.close() }
      try scroll(window, driver, to: controller.minimumOffset)
      let table = controller.tableView
      let clip = controller.clipView
      let cell = try #require(controller.realizedCell(at: 0) as? TranscriptTableHistoryCell)
      try #require(cell.subviews.contains { $0 is NSProgressIndicator && !$0.isHidden })
      let row = table.row(at: NSPoint(x: 1, y: clip.bounds.midY))
      try #require(row > 0 && row < controller.model.rows.count - 1)
      let id = controller.model.rows[row].id
      let original = table.rect(ofRow: row).minY - clip.bounds.midY
      func displacement() throws -> CGFloat {
        let current = try #require(controller.model.index(of: id))
        return table.rect(ofRow: current).minY - clip.bounds.midY - original
      }

      conversation.state.hasMoreHistory = hasMore
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      try #require(await window.waitUntil { controller.state?.isLoadingHistory == false })
      #expect(!cell.subviews.contains { $0 is NSProgressIndicator && !$0.isHidden })
      let button = cell.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden }
      if hasMore {
        let action = try #require(button)
        #expect(action.accessibilityIdentifier() == TranscriptTableHeader.History.loadIdentifier)
        let requests = log.entries.count
        action.performClick(nil)
        #expect(log.entries.count == requests + 1)
      } else {
        #expect(button == nil)
      }
      let beforePage = try displacement()
      #expect(abs(beforePage) < 1)
      if receivesPage {
        source.prepend(TranscriptFixture.turns(4, startingAt: 8))
        try #require(await window.waitUntil { controller.model.index(of: "u8") != nil })
        let afterPage = try displacement()
        #expect(abs(afterPage) < 1)
      } else {
        try scroll(window, driver, to: driver.maximumOffset / 2)
      }
      try scroll(window, driver, to: controller.minimumOffset)
      let header = try #require(controller.realizedCell(at: 0) as? TranscriptTableHistoryCell)
      #expect(table.rect(ofRow: 0).height == header.idealHeight)
    }

    @Test("Querying the clip's scroll limit leaves distant history unmeasured")
    func historyScrollLimit() async throws {
      let (driver, controller) = try await screen(session(turns: 48), renderer: .textKit)
      defer { driver.screen.close() }
      let clip = controller.clipView
      let row = try #require(controller.model.index(of: "u10"))
      try #require(clip.bounds.minY > clip.bounds.height * 2)
      controller.model.markStale([controller.model.rows[row].id])
      let count = controller.measurements
      var proposed = clip.bounds
      proposed.origin.y = -.infinity
      let limit = clip.constrainBoundsRect(proposed)
      #expect(controller.model.needsMeasure(at: row))

      clip.reflectsScroll = true
      controller.scrollView.reflectScrolledClipView(clip)
      #expect(clip.reflectsScroll)
      #expect(clip.constrainBoundsRect(limit) == limit)
      #expect(controller.measurements == count)
      clip.reflectsScroll = false
      let destination = clip.constrainBoundsRect(limit)
      clip.scroll(to: destination.origin)
      #expect(abs(clip.bounds.minY - destination.minY) < 1)
      #expect(!controller.model.needsMeasure(at: row))
    }

    @Test("Warming older rows preserves the same text under the viewport")
    func warmingKeepsViewport() async throws {
      func turns(_ range: Range<Int>) -> [Row] {
        range.flatMap { turn in
          [
            TranscriptFixture.user("u\(turn)", "Please check step \(turn)"),
            TranscriptFixture.answer(
              "a\(turn)",
              "## Update \(turn)\n\nThe answer has a paragraph of ordinary scrolling text.",
              responseID: "r\(turn)"),
          ]
        }
      }
      let source = LiveRowsSource(turns(100..<125))
      let conversation = LiveConversation.rowless(hasMore: true)
      let (driver, controller) = try await screen(conversation, rows: source, renderer: .textKit)
      source.prepend(turns(0..<100))
      try #require(await driver.screen.waitUntil { controller.model.index(of: "u0") != nil })
      controller.jumpToLatest()
      defer { driver.screen.close() }
      let table = controller.tableView
      let clip = controller.clipView
      let start = driver.offset
      for _ in 0..<100 {
        controller.isAdjusting = true
        clip.scroll(to: NSPoint(x: 0, y: max(controller.minimumOffset, clip.bounds.minY - 160)))
        controller.isAdjusting = false
        let center = NSPoint(x: 1, y: clip.bounds.midY)
        let row = table.row(at: center)
        guard row >= 0 else { continue }
        let before = center.y - table.rect(ofRow: row).minY
        controller.prewarmFromViewport()
        let after = clip.bounds.midY - table.rect(ofRow: row).minY
        try #require(abs(before - after) < 1, "Prewarming moved row \(row) by \(after - before) pt")
      }
      #expect(start - driver.offset > 2_000)
    }

    @Test("Replacing and detaching the native list routes only its current session's updates")
    func nativeUpdatesSwitchAndDetach() async throws {
      let source = LiveRowsSource([TranscriptFixture.user("first")])
      let nextSource = LiveRowsSource([TranscriptFixture.user("second")])
      let initialState = LiveConversation.rowless(hasMore: false).state
      let controller = TranscriptTableController()
      let pacer = TranscriptRowsPacer(interval: .zero)
      let updates = TranscriptTableUpdates(controller: controller)
      let layout = TranscriptLayoutMemo()
      let rail = TurnRailModel()
      let keys = TranscriptTableKeys()
      func content(for session: String, from source: LiveRowsSource) -> TranscriptTableInputs {
        var state = initialState
        state.header.id = session
        return TranscriptTableInputs(
          state: state, liveRows: source.reader, pacer: pacer, layout: layout,
          controller: controller,
          actions: ConversationActions(), rail: rail, keys: keys, isCLI: false)
      }
      let window = transcriptScreen(Color.clear)
      defer { window.close() }
      updates.update(content(for: "a", from: source), environment: EnvironmentValues())
      source.prepend([TranscriptFixture.user("old-page")])
      let next = content(for: "b", from: nextSource)
      updates.update(next, environment: EnvironmentValues())
      #expect(controller.model.index(of: "first") == nil)
      #expect(controller.model.index(of: "second") != nil)
      nextSource.prepend([TranscriptFixture.user("new-page")])
      #expect(
        await window.waitUntil {
          keys.hasUserMessages && rail.turns.map(\.id) == ["new-page", "second"]
        })
      #expect(controller.model.index(of: "new-page") != nil)
      #expect(controller.model.index(of: "old-page") == nil)

      next.setShown(false)
      nextSource.prepend([TranscriptFixture.user("hidden-page")])
      #expect(controller.model.index(of: "hidden-page") == nil)
      next.setShown(true)
      #expect(controller.model.index(of: "hidden-page") != nil)
      let published = pacer.published
      updates.detach()
      nextSource.prepend([TranscriptFixture.user("after-detach")])
      #expect(await window.waitUntil { pacer.published > published })
      #expect(controller.model.index(of: "after-detach") == nil)
    }

    @Test(
      "The native list preserves its reading anchor as older rows and the read completion arrive",
      arguments: [false, true])
    func nativeListReceivesHistory(completesRead: Bool) async throws {
      let source = LiveRowsSource(TranscriptFixture.turns(24, startingAt: 20))
      let conversation = LiveConversation.rowless(hasMore: true)
      let (driver, controller) = try await screen(conversation, rows: source)
      let window = driver.screen
      defer { window.close() }
      try scroll(window, driver, to: driver.offset / 2)
      let anchor = try #require(controller.readingAnchor())
      let page = TranscriptFixture.turns(2, startingAt: 4)
      if completesRead {
        try await source.readPage(page, of: conversation, hasMore: true, on: window)
      } else {
        source.prepend(page)
      }
      #expect(await window.waitUntil { controller.model.index(of: "u4") != nil })
      #expect(controller.state?.revision == source.revision)
      #expect(isReading(anchor, controller))
    }

    @Test(
      "An offscreen history control keeps the reader still and measures on returning to the top")
    func historyHeaderMeasuresOnApproach() async throws {
      let conversation = session(turns: 48, hasMore: true)
      let (driver, controller) = try await screen(
        conversation, actions: pagingActions, renderer: .textKit)
      let window = driver.screen
      defer { window.close() }
      try scroll(window, driver, to: driver.maximumOffset / 2)
      let anchor = try #require(controller.readingAnchor())
      let height = controller.model.height(at: 0)
      conversation.state.isLoadingHistory = true
      #expect(await window.waitUntil { controller.state?.isLoadingHistory == true })
      #expect(controller.model.height(at: 0) == height)
      #expect(controller.model.needsMeasure(at: 0))
      #expect(isReading(anchor, controller))

      try scroll(window, driver, to: 0)
      #expect(await window.waitUntil { !controller.model.needsMeasure(at: 0) })
      let cell = try #require(controller.realizedCell(at: 0) as? TranscriptTableHistoryCell)
      #expect(controller.model.height(at: 0) == cell.idealHeight)
      #expect(cell.subviews.contains { $0 is NSProgressIndicator && !$0.isHidden })
    }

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
