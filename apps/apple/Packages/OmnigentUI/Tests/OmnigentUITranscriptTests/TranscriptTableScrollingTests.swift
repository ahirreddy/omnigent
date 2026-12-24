#if os(macOS)
  import enum OmnigentCoreFFI.ActivityKind
  import enum OmnigentCoreFFI.DecisionKind
  import enum OmnigentCoreFFI.FieldKind
  import enum OmnigentCoreFFI.RowRole
  import enum OmnigentCoreFFI.TurnStatus
  import struct OmnigentCoreFFI.Activity
  import struct OmnigentCoreFFI.FormField
  import struct OmnigentCoreFFI.SessionHeader
  import AppKit
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The macOS table transcript: scroll-anchor preservation across streaming, prepends, resizing,
  /// reopening, cell recycling, and inline decision requests.
  @Suite("Transcript table scrolling", .serialized)
  @MainActor
  struct TranscriptTableScrollingTests {
    static let width: CGFloat = 900
    static let height: CGFloat = 500
    let log = HostLog()

    init() {
      SystemSideEffects.reset()
    }

    var pagingActions: ConversationActions {
      var actions = ConversationActions()
      let log = self.log
      actions.loadOlder = { log.add("older") }
      return actions
    }

    func session(turns: Int = 10, hasMore: Bool = false) -> LiveConversation {
      var rows = TranscriptFixture.turns(turns, startingAt: 10)
      rows += [
        TranscriptFixture.user("u-last", "Short?"),
        TranscriptFixture.answer("a-last", "Yes.", responseID: "r-last"),
      ]
      var state = ConversationViewState(header: TranscriptFixture.header, rows: rows)
      state.hasMoreHistory = hasMore
      return LiveConversation(state)
    }

    func screen(
      _ conversation: LiveConversation, rows: LiveRowsSource? = nil,
      actions: ConversationActions = ConversationActions(), focus: TranscriptFocus? = nil,
      surface: MessageTextSurface = .launchValue
    ) async throws -> (TranscriptScrollDriver, TranscriptTableController) {
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: actions, rows: rows?.reader)
            .makeView(in: context.setting(\.transcriptFocus, focus))
        },
        width: Self.width, height: Self.height)
      try await letTasksRun(window, milliseconds: 200)
      let driver = TranscriptScrollDriver(screen: window)
      let table = try #require(driver.scrollView?.documentView as? NSTableView)
      let controller = try #require(table.delegate as? TranscriptTableController)
      controller.textStyle.surface = surface
      return (driver, controller)
    }

    private func rest(_ window: OffscreenWindow<NSView>) {
      window.run(for: TranscriptTableController.prefetchDelay + 0.3)
    }

    func scroll(
      _ window: OffscreenWindow<NSView>, _ driver: TranscriptScrollDriver, to offset: CGFloat
    ) throws {
      let scrollView = try #require(driver.scrollView)
      window.liveScroll(scrollView, began: true)
      driver.move(to: offset)
      window.liveScroll(scrollView, began: false)
    }

    private func isAtEnd(_ driver: TranscriptScrollDriver) -> Bool {
      abs(driver.offset - driver.maximumOffset) < 1
    }

    private func shows(_ id: String, _ controller: TranscriptTableController) -> Bool {
      guard let index = controller.model.index(of: id) else { return false }
      return controller.tableView.rect(ofRow: index).intersects(controller.clipView.bounds)
    }

    func isReading(
      _ anchor: TranscriptTableController.ReadingAnchor, _ controller: TranscriptTableController
    ) -> Bool {
      guard let now = controller.readingAnchor() else { return false }
      return now.id == anchor.id && abs(now.offset - anchor.offset) < 1
    }

    @Test("Opening at a turn that fits follows the end, and a streamed reply keeps it in view")
    func followsStreaming() async throws {
      let conversation = session()
      let (driver, controller) = try await screen(conversation)
      let window = driver.screen
      defer { window.close() }
      #expect(isAtEnd(driver) && controller.follow.follows)
      var reply = "First"
      for step in 0..<6 {
        reply += "\n\nParagraph \(step) of a reply that keeps growing while it streams in."
        conversation.stream("streamed", reply)
        try await letTasksRun(window)
        #expect(isAtEnd(driver), "step \(step): \(driver.offset) of \(driver.maximumOffset)")
      }
      let row = try #require(controller.model.index(of: "streamed"))
      #expect(!controller.model.needsMeasure(at: row))
    }

    @Test("A reader who scrolled up stays put while output arrives; Jump to latest goes back")
    func readerStaysPut() async throws {
      let conversation = session()
      let (driver, controller) = try await screen(conversation)
      let window = driver.screen
      defer { window.close() }
      try scroll(window, driver, to: driver.offset - 600)
      #expect(!controller.follow.follows)
      let anchor = try #require(controller.readingAnchor())
      let offset = driver.offset
      conversation.stream("streamed", "A reply\n\nwith\n\nseveral\n\nparagraphs")
      try await letTasksRun(window)
      conversation.append(TranscriptFixture.user("u-next", "And then?"))
      try await letTasksRun(window)
      #expect(abs(driver.offset - offset) < 1 && isReading(anchor, controller))
      #expect(controller.follow.pill.isShown)
      controller.jumpToLatest()
      try await letTasksRun(window)
      #expect(isAtEnd(driver) && controller.follow.follows)
    }

    @Test("A corrected answer stays under the reader while the newest answer changes")
    func simultaneousSameIDEditsKeepReader() async throws {
      let conversation = session(turns: 20)
      let (driver, controller) = try await screen(conversation, surface: .textKit)
      let window = driver.screen
      defer { window.close() }
      let row = try #require(controller.model.index(of: "a18"))
      try scroll(window, driver, to: controller.tableView.rect(ofRow: row).minY + 8)
      let anchor = try #require(controller.readingAnchor())
      #expect(anchor.id == "a18")
      let cell = try #require(controller.realizedCell(at: row) as? TranscriptTableTextCell)
      let raw = try #require(conversation.state.rows.firstIndex { $0.id == "a18" })
      let tail = try #require(controller.model.index(of: "a-last"))
      let version = controller.model.version(at: tail)
      conversation.state.rows[raw].text += "\n\nA correction"
      conversation.state.rows[conversation.state.rows.count - 1].text += " More output."
      conversation.state.revision += 1
      try await letTasksRun(window)
      #expect(isReading(anchor, controller))
      #expect(cell.message?.markdown.contains("A correction") == true)
      #expect(controller.model.version(at: tail) == version + 1)
    }

    @Test(
      "Older rows landing above keep the reader on the row they were reading",
      arguments: [MessageTextSurface.raster, .textKit])
    func pagingKeepsPosition(_ surface: MessageTextSurface) async throws {
      let conversation = session(hasMore: true)
      let (driver, controller) = try await screen(
        conversation, actions: pagingActions, surface: surface)
      let window = driver.screen
      defer { window.close() }
      try scroll(window, driver, to: 120)
      #expect(log.entries.contains("older"))
      let anchor = try #require(controller.readingAnchor())
      conversation.state.isLoadingHistory = true
      try await letTasksRun(window)
      #expect(isReading(anchor, controller))
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(4), at: 0)
      conversation.state.revision += 1
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      try await letTasksRun(window)
      #expect(isReading(anchor, controller) && driver.offset > 400)
      rest(window)
      #expect(isReading(anchor, controller))
    }

    @Test(
      "Finishing a history read at the top keeps the visible message still",
      arguments: [true, false])
    func parkedHistoryCompletion(receivesPage: Bool) async throws {
      let conversation = LiveConversation.rowless(hasMore: true)
      conversation.state.isLoadingHistory = true
      let source = LiveRowsSource(TranscriptFixture.turns(24, startingAt: 100))
      let (driver, controller) = try await screen(
        conversation, rows: source, actions: pagingActions, surface: .textKit)
      let window = driver.screen
      defer { window.close() }
      let table = controller.tableView
      try scroll(window, driver, to: controller.minimumOffset)
      let clip = controller.clipView
      let row = table.row(at: NSPoint(x: 1, y: clip.bounds.midY))
      try #require(row > 0 && row < controller.model.rows.count - 1)
      let id = controller.model.rows[row].id
      func mountedPosition() throws -> CGFloat {
        let current = try #require(controller.model.index(of: id))
        let view = try #require(table.rowView(atRow: current, makeIfNecessary: false))
        return view.convert(view.bounds, to: clip).minY - clip.bounds.midY
      }
      let original = try mountedPosition()
      conversation.state.hasMoreHistory = true
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      try #require(await window.waitUntil { controller.state?.isLoadingHistory == false })
      #expect(abs(try mountedPosition() - original) < 1)
      if receivesPage {
        source.prepend(TranscriptFixture.turns(4))
        try #require(await window.waitUntil { controller.model.index(of: "u0") != nil })
        #expect(abs(try mountedPosition() - original) < 1)
      }
    }

    @Test("Warming older rows while scrolling up preserves the same text under the viewport")
    func warmingKeepsViewport() async throws {
      func turns(_ range: Range<Int>) -> [Row] {
        range.flatMap { turn in
          [
            TranscriptFixture.user("u\(turn)", "Please check step \(turn)"),
            TranscriptFixture.answer(
              "a\(turn)", "## Update \(turn)\n\nThe answer has a paragraph of scrolling text.",
              responseID: "r\(turn)"),
          ]
        }
      }
      let source = LiveRowsSource(turns(100..<125))
      let conversation = LiveConversation.rowless(hasMore: true)
      let (driver, controller) = try await screen(conversation, rows: source, surface: .textKit)
      source.prepend(turns(0..<100))
      try #require(await driver.screen.waitUntil { controller.model.index(of: "u0") != nil })
      controller.jumpToLatest()
      defer { driver.screen.close() }
      let table = controller.tableView
      let clip = controller.clipView
      let start = driver.offset
      for _ in 0..<60 {
        controller.isAdjusting = true
        clip.scroll(to: NSPoint(x: 0, y: max(controller.minimumOffset, clip.bounds.minY - 160)))
        controller.isAdjusting = false
        let center = NSPoint(x: 1, y: clip.bounds.midY)
        let row = table.row(at: center)
        guard row >= 0 else { continue }
        let before = center.y - table.rect(ofRow: row).minY
        controller.prewarmFromViewport()
        let after = clip.bounds.midY - table.rect(ofRow: row).minY
        try #require(abs(before - after) < 1)
      }
      #expect(start - driver.offset > 1_500)
    }

    @Test("Paging preserves a focused message editor's selection and accessibility readers")
    func prependViewportReaders() async throws {
      let conversation = session(turns: 24, hasMore: true)
      let (driver, controller) = try await screen(
        conversation, actions: pagingActions, surface: .textKit)
      let window = driver.screen
      defer { window.close() }
      try scroll(window, driver, to: driver.maximumOffset * 0.5)
      window.settle()
      let page = TranscriptTableChange(removed: 1..<1, inserted: 1..<5, changed: [])
      #expect(controller.canDeferPrependViewport(page))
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
      try await letTasksRun(window)
      #expect(isReading(anchor, controller) && window.window.firstResponder === text)
      #expect(text.selectedRange() == NSRange(location: 0, length: 1))
    }

    @Test(
      "A growing or shrinking reply takes the scrollbar width outside the table's height update")
    func scrollbarWidthAfterRowHeight() async throws {
      let conversation = session(turns: 0)
      let (driver, controller) = try await screen(conversation)
      defer { driver.screen.close() }
      controller.scrollView.scrollerStyle = .legacy
      try await letOpeningEnd(driver.screen)
      let fullWidth = controller.model.width
      var columnWidths: [CGFloat] = []
      let observation = controller.column.observe(\.width, options: [.new]) { _, change in
        MainActor.assumeIsolated {
          guard let width = change.newValue else { return }
          columnWidths.append(width)
          if controller.model.width == width { #expect(!controller.tableView.isSettingFrameSize) }
        }
      }
      defer { observation.invalidate() }
      conversation.stream("a-last", String(repeating: "An update to the answer. \n", count: 100))
      try await letTasksRun(driver.screen, milliseconds: 200)
      let narrowWidth = controller.model.width
      #expect(narrowWidth < fullWidth && abs(driver.offset - driver.maximumOffset) < 1)
      conversation.stream("a-last", "Done.")
      try await letTasksRun(driver.screen, milliseconds: 200)
      #expect(controller.model.width == fullWidth && columnWidths.contains(narrowWidth))
    }

    @Test("Scrolling refills several screens ahead and stops when a page does not advance")
    func refillsOlderHistoryAheadOfReading() async throws {
      let conversation = session(turns: 60, hasMore: true)
      let (driver, controller) = try await screen(conversation, actions: pagingActions)
      let window = driver.screen
      defer { window.close() }
      let top = controller.minimumOffset + controller.clipView.bounds.height * 3
      try scroll(window, driver, to: top)
      #expect(log.entries == ["older"])
      let anchor = try #require(controller.readingAnchor())
      conversation.state.isLoadingHistory = true
      try await letTasksRun(window)
      conversation.state.rows.insert(TranscriptFixture.user("earlier", "Earlier"), at: 0)
      conversation.state.revision += 1
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      try await letTasksRun(window)
      #expect(isReading(anchor, controller) && log.entries == ["older", "older"])
      conversation.state.isLoadingHistory = true
      try await letTasksRun(window)
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      try await letTasksRun(window)
      controller.checkOlderHistory()
      #expect(log.entries == ["older", "older"])
    }

    @Test("A page landing above a reader at the top keeps the rows they were reading in place")
    func pagingAtTheTopKeepsPosition() async throws {
      let conversation = session(hasMore: true)
      let (driver, controller) = try await screen(conversation, actions: pagingActions)
      let window = driver.screen
      defer { window.close() }
      try scroll(window, driver, to: controller.minimumOffset)
      let first = try #require(controller.model.rows.dropFirst().first?.id)
      conversation.state.isLoadingHistory = true
      try await letTasksRun(window)
      let below = controller.tableView.rect(ofRow: 1).minY - driver.offset
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(4), at: 0)
      conversation.state.revision += 1
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      try await letTasksRun(window)
      let index = try #require(controller.model.index(of: first))
      #expect(index > 1)
      #expect(abs(controller.tableView.rect(ofRow: index).minY - driver.offset - below) < 8)
    }

    @Test("Rows are measured once: scrolling back over them and a streamed delta measure little")
    func measuresOnce() async throws {
      let conversation = session(turns: 24)
      let (driver, controller) = try await screen(conversation)
      let window = driver.screen
      defer { window.close() }
      rest(window)
      let end = driver.offset
      let measured = controller.measurements
      for step in 1...6 { try scroll(window, driver, to: end - CGFloat(step) * 150) }
      for step in 1...6 { try scroll(window, driver, to: end - 900 + CGFloat(step) * 150) }
      #expect(controller.measurements == measured, "\(controller.measurements - measured) more")
      controller.jumpToLatest()
      conversation.stream("streamed", "One line")
      try await letTasksRun(window)
      conversation.stream("streamed", "One line\n\nand another")
      try await letTasksRun(window)
      #expect(controller.measurements - measured <= 4 && isAtEnd(driver))
    }

    @Test("Over live rows, a link to an older message reads pages until the table shows it")
    func liveMessageLinkPages() async throws {
      let focus = TranscriptFocus.linking(to: "u1")
      let conversation = LiveConversation.rowless(hasMore: true)
      let source = LiveRowsSource(TranscriptFixture.turns(6, startingAt: 10))
      let (driver, controller) = try await screen(
        conversation, rows: source, actions: pagingActions, focus: focus)
      let window = driver.screen
      defer { window.close() }
      #expect(await window.waitUntil { log.entries == ["older"] })
      try await source.readPage(
        TranscriptFixture.turns(2, startingAt: 4), of: conversation, hasMore: true, on: window)
      #expect(await window.waitUntil { log.entries == ["older", "older"] })
      try await source.readPage(
        TranscriptFixture.turns(2), of: conversation, hasMore: false, on: window)
      #expect(await window.waitUntil { focus.flashedRowID == "u1" })
      #expect(focus.messageID(in: TranscriptFixture.header.id) == nil && shows("u1", controller))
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
          controller: controller, actions: ConversationActions(), rail: rail, keys: keys,
          isCLI: false)
      }
      let window = transcriptScreen(NSView())
      defer { window.close() }
      updates.update(content(for: "a", from: source), environment: NativeViewContext())
      source.prepend([TranscriptFixture.user("old-page")])
      let next = content(for: "b", from: nextSource)
      updates.update(next, environment: NativeViewContext())
      #expect(controller.model.index(of: "first") == nil && controller.model.index(of: "second") != nil)
      nextSource.prepend([TranscriptFixture.user("new-page")])
      #expect(
        await window.waitUntil {
          keys.hasUserMessages && rail.turns.map(\.id) == ["new-page", "second"]
        })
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

    @Test("Resizing while reading earlier keeps the reader on what they were reading")
    func resizeWhileReading() async throws {
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: TranscriptFixture.turns(8)))
      let window = transcriptScreen(
        { context in
          LiveTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: Self.width, height: Self.height)
      defer { window.close() }
      try await letOpeningEnd(window)
      let driver = TranscriptScrollDriver(screen: window)
      let scrollView = try #require(driver.scrollView)
      window.liveScroll(scrollView, began: true)
      driver.move(to: driver.offset / 2)
      window.liveScroll(scrollView, began: false)
      try await letTasksRun(window)
      let reading = try #require(try CommittedFrames(window).settled.lineAtMiddle?.text)
      window.window.setContentSize(NSSize(width: 700, height: Self.height))
      try await letTasksRun(window, milliseconds: 300)
      #expect(driver.offset > 0 && driver.maximumOffset - driver.offset > 80)
      #expect(try CommittedFrames(window).settled.lineAtMiddle?.text == reading)
      window.window.setContentSize(NSSize(width: Self.width, height: Self.height))
      try await letTasksRun(window, milliseconds: 300)
      #expect(try CommittedFrames(window).settled.lineAtMiddle?.text == reading)
    }

    @Test("Taking over a paging jump shows older pages at the reader's anchor during the gesture")
    func scrollingTakesOverPagingJump() async throws {
      let rows = LiveRowsSource(TranscriptFixture.turns(30, startingAt: 10))
      let conversation = LiveConversation.rowless(hasMore: true)
      let (driver, controller) = try await screen(
        conversation, rows: rows, actions: pagingActions)
      let window = driver.screen
      defer { window.close() }
      let scrollView = try #require(driver.scrollView)
      controller.jumpToTop()
      #expect(log.entries == ["older"])
      conversation.state.isLoadingHistory = true
      try await letTasksRun(window)
      window.liveScroll(scrollView, began: true)
      defer { window.liveScroll(scrollView, began: false) }
      driver.move(to: driver.offset - 60)
      let anchor = try #require(controller.readingAnchor())
      rows.prepend(TranscriptFixture.turns(2, startingAt: 4))
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      #expect(await window.waitUntil { controller.model.index(of: "u4") != nil })
      #expect(!controller.position.seeksTop && isReading(anchor, controller))
    }

    enum ReturningDestination: CaseIterable {
      case history, end, linked, linkedWhileKept
    }

    @Observable final class ViewportMount {
      var shown = true
      var hidden = false
    }

    private final class EvictedChat: NativeSlot {
      private let watch = NativeObservation()

      func show(
        _ conversation: LiveConversation, mount: ViewportMount, in context: NativeViewContext
      ) {
        let input = TableTranscriptHost(conversation: conversation, actions: ConversationActions())
        watch.start {
          (mount.shown, mount.hidden)
        } deliver: { [weak self] visibility in
          guard let self else { return }
          if !visibility.0 {
            content = nil
            return
          }
          let values = context.setting(\.isTabContentHidden, visibility.1)
          if let content {
            input.update(content, in: values)
          } else {
            content = input.makeView(in: values)
          }
          isHidden = visibility.1
        }
      }
    }

    @Test(
      "A returning chat opens at its reading row, live end, or requested link",
      arguments: ReturningDestination.allCases)
    func reopenViewport(_ destination: ReturningDestination) async throws {
      let mount = ViewportMount()
      let focus = TranscriptFocus()
      let place = TranscriptReadingPlace()
      let conversation = session(turns: 32)
      let window = transcriptScreen(
        { context in
          let chat = EvictedChat(frame: .zero)
          chat.show(
            conversation, mount: mount,
            in: context.setting(\.transcriptReadingPlace, place).setting(\.transcriptFocus, focus))
          return chat
        }, width: Self.width, height: Self.height)
      defer { window.close() }
      try await letOpeningEnd(window)
      let original = try tableController(of: window)
      if destination != .end {
        original.show("u20", at: .top)
        original.move(to: original.clipView.bounds.minY + 10)
      }
      let reading = try #require(original.readingAnchor())
      mount.hidden = true
      if destination != .linkedWhileKept { mount.shown = false }
      try await letTasksRun(window)
      if destination == .linked || destination == .linkedWhileKept {
        focus.focus("u30", in: conversation.state.header.id)
      }
      mount.hidden = false
      mount.shown = true
      await Task.yield()
      window.settle(0.01)
      let reopened = try tableController(of: window)
      #expect(!reopened.needsFraming)
      #expect((reopened === original) == (destination == .linkedWhileKept))
      switch destination {
      case .history:
        #expect(isReading(reading, reopened) && !reopened.follow.follows)
      case .end:
        #expect(reopened.isNearBottom && reopened.follow.follows)
      case .linked, .linkedWhileKept:
        let index = try #require(reopened.model.index(of: "u30"))
        let target = reopened.tableView.rect(ofRow: index).midY
        #expect(
          abs(
            target
              - (reopened.clipView.bounds.minY + reopened.insets.top + reopened.visibleHeight / 2))
            < 2)
      }
    }
  }

  @Suite("Transcript table row state and requests", .serialized)
  @MainActor
  struct TranscriptTableRowStateTests {
    init() {
      SystemSideEffects.reset()
    }

    @Test("A fold opened stays open when its cell goes to another row and the row comes back")
    func foldOutlivesItsCell() async throws {
      let rows = (0..<30).flatMap { turn -> [Row] in
        [
          TranscriptFixture.user("u\(turn)", "Question \(turn)"),
          TranscriptFixture.toolCall("c\(turn)", summary: "ls step-\(turn)"),
          TranscriptFixture.toolResult("o\(turn)", callID: "c\(turn)"),
          TranscriptFixture.answer(
            "a\(turn)", (0..<6).map { "Line \($0) of answer \(turn)" }.joined(separator: "\n\n"),
            responseID: "r\(turn)"),
        ]
      }
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: rows))
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: 900, height: 500)
      defer { window.close() }
      try await letOpeningEnd(window)
      let driver = TranscriptScrollDriver(screen: window)
      let controller = try #require(driver.tableController)
      let foldRow = try #require(
        controller.model.rows.first { row in
          if case .segment(let entry) = row.content,
            case .worked(_, _, let items, _) = entry.segment,
            let first = items.first, first.id.contains("c29")
          {
            return true
          }
          return false
        })
      let index = try #require(controller.model.index(of: foldRow.id))
      let closed = controller.model.height(at: index)
      let rect = controller.tableView.convert(
        controller.tableView.rect(ofRow: index), to: window.host)
      try window.click(CGPoint(x: rect.minX + 100, y: rect.minY + 20))
      try await letTasksRun(window)
      let open = controller.model.height(at: index)
      #expect(open > closed + 20)
      let opened = try #require(controller.realizedCell(at: index))

      controller.pool.parkedLimit = 0
      controller.pool.spareLimit = 1
      driver.move(to: controller.minimumOffset)
      window.run(for: 0.2)
      controller.show(foldRow.id, at: .top)
      try await letTasksRun(window)
      let shown = try #require(controller.realizedCell(at: index))
      #expect(shown !== opened && abs(shown.idealHeight - open) < 1)
    }

    @Test("Inline decision cards report visibility, open at the request, and keep focus during scroll")
    func inlineDecisionVisibilityAndFocus() async throws {
      let approval = DecisionCard(
        id: "card", carryingSessionId: TranscriptFixture.header.id, title: "Apply the change?",
        detail: "Do it", kind: .approval)
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(6))
      state.decisions = [approval]
      let surfaces = DecisionSurfaces()
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: LiveConversation(state), actions: ConversationActions())
            .makeView(in: context.setting(\.decisionSurfaces, surfaces))
        }, width: 900, height: 500)
      defer { window.close() }
      try await letOpeningEnd(window)
      let driver = TranscriptScrollDriver(screen: window)
      let controller = try #require(driver.tableController)
      #expect(abs(driver.offset - driver.maximumOffset) < 1 && controller.follow.follows)
      #expect(surfaces.visibility.onScreen == ["card"] && surfaces.visibility.approvable == ["card"])

      let scroll = try #require(driver.scrollView)
      window.liveScroll(scroll, began: true)
      driver.move(to: controller.minimumOffset)
      window.liveScroll(scroll, began: false)
      try await letTasksRun(window)
      #expect(surfaces.visibility.onScreen.isEmpty && surfaces.visibility.approvable.isEmpty)

      let form = DecisionCard(
        id: "form", carryingSessionId: TranscriptFixture.header.id, title: "Name the change",
        detail: "",
        kind: .form(fields: [FormField(key: "title", title: "Title", kind: .text, required: false)]))
      var formState = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(3, startingAt: 10))
      formState.decisions = [form]
      let formSurfaces = DecisionSurfaces()
      var actions = ConversationActions()
      actions.respond = { _, _ in Issue.record("Typing submitted the form") }
      let formWindow = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: LiveConversation(formState), actions: actions).makeView(
            in: context.setting(\.decisionSurfaces, formSurfaces))
        }, width: 900, height: 500)
      defer { formWindow.close() }
      try await letOpeningEnd(formWindow)
      let formDriver = TranscriptScrollDriver(screen: formWindow)
      let formController = try #require(formDriver.tableController)
      let card = try #require(formController.realizedCell(at: formController.model.rows.count - 1))
      let editor = try #require(
        formWindow.allViews.compactMap { $0 as? NSTextView }.first { $0.isDescendant(of: card) })
      try #require(formWindow.window.makeFirstResponder(editor))
      try formWindow.type("a")
      await formWindow.settleTasks()
      formDriver.move(to: formDriver.offset - 8)
      await formWindow.settleTasks()
      try formWindow.type("b")
      await formWindow.settleTasks()
      #expect(editor.string == "ab" && formWindow.window.firstResponder === editor)
    }

    @Test("An empty first or last row on screen shows older history and requests when they arrive")
    func edgeRowsShowWhatArrives() async throws {
      var actions = ConversationActions()
      actions.loadOlder = {}
      let rows = [TranscriptFixture.user("u", "Question"), TranscriptFixture.answer("a", "Answer")]
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: rows))
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: actions).makeView(in: context)
        }, width: 900, height: 500)
      defer { window.close() }
      try await letOpeningEnd(window)
      #expect(try !window.shows("Load earlier messages"))
      conversation.state.hasMoreHistory = true
      conversation.state.decisions = [
        DecisionCard(
          id: "card", carryingSessionId: TranscriptFixture.header.id,
          title: "Apply the change?", detail: "Do it", kind: .approval)
      ]
      try await letTasksRun(window)
      #expect(try window.shows("Load earlier messages"))
      #expect(try window.shows("Apply the change?"))
    }

    private func tab(_ window: OffscreenWindow<NSView>, backward: Bool = false) throws -> NSView? {
      try window.press(
        keyCode: 48, characters: backward ? "\u{19}" : "\t", modifiers: backward ? .shift : [])
      return window.activeWindow.firstResponder as? NSView
    }

    @Test("Tab reaches and leaves an inline decision form without losing its draft")
    func tabReachesTheRequestCard() async throws {
      let assistive = TranscriptTableTextCell.assistive
      defer { TranscriptTableTextCell.assistive = assistive }
      TranscriptTableTextCell.assistive.keyboardNavigates = { false }
      let form = DecisionCard(
        id: "card", carryingSessionId: TranscriptFixture.header.id, title: "Name the change",
        detail: "",
        kind: .form(fields: [FormField(key: "title", title: "Title", kind: .text, required: false)]))
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(3, startingAt: 10))
      state.decisions = [form]
      var actions = ConversationActions()
      actions.respond = { _, _ in }
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: LiveConversation(state), actions: actions).makeView(
            in: context.setting(\.decisionSurfaces, DecisionSurfaces()))
        }, width: 900, height: 500)
      defer { window.close() }
      try await letOpeningEnd(window)
      let controller = try #require(TranscriptScrollDriver(screen: window).tableController)
      let card = try #require(controller.realizedCell(at: controller.model.rows.count - 1))
      let outside = NSTextField(frame: NSRect(x: 2, y: 468, width: 70, height: 26))
      window.host.addSubview(outside)
      window.activeWindow.recalculateKeyViewLoop()
      window.settle()
      try #require(window.activeWindow.makeFirstResponder(outside))
      let editor = try #require(try tab(window) as? NSTextView)
      try #require(editor.isDescendant(of: card))
      try window.type("draft")
      #expect(try tab(window, backward: true) === outside.currentEditor())
      #expect(try tab(window) === editor)
      #expect(editor.string == "draft")
    }

    @Test("In Terminal mode, a pending request still docks and the composer stays away")
    func terminalWithDecision() async throws {
      var state = ConversationViewState(header: TranscriptFixture.header, terminal: .ready)
      state.decisions = [
        DecisionCard(
          id: "d", carryingSessionId: TranscriptFixture.header.id, title: "Allow it?",
          detail: "A tool", kind: .approval)
      ]
      let window = transcriptScreen(
        { context in
          ConversationScreen(
            state: state, composer: ComposerViewState(), draft: ComposerDraft(.constant("")),
            showsInspector: .constant(false), mode: .constant(.terminal),
            actions: ConversationActions(), composerActions: ComposerActions(send: {})
          ) { _ in
            NSTextField(labelWithString: "the terminal surface")
          }.makeView(in: context)
        }, width: 900, height: 600)
      defer { window.close() }
      #expect(try await window.waitUntil { try window.shows("the terminal surface") })
      #expect(try window.shows("Allow it?"))
      #expect(!window.allViews.contains { $0 is NSTextView })
    }
  }
#endif
