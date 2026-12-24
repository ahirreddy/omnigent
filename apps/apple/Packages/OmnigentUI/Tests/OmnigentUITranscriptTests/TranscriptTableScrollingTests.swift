#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private typealias DecisionCard = OmnigentUIComponents.DecisionCard

  @MainActor @Suite("Transcript table scrolling, paging, history and inline requests", .serialized)
  struct TranscriptTableScrollingTests {
    private typealias Fix = TranscriptFixture
    private static let (width, height): (CGFloat, CGFloat) = (900, 500)
    private let log = HostLog()
    init() { SystemSideEffects.reset() }
    private var pagingActions: ConversationActions {
      var actions = ConversationActions()
      actions.loadOlder = log.tap("older")
      return actions
    }
    private func withTable(
      _ conversation: LiveConversation, rows: LiveRowsSource? = nil,
      actions: ConversationActions = .init(), focus: TranscriptFocus? = nil,
      surfaces: DecisionSurfaces? = nil, surface: MessageTextSurface = .launchValue,
      waitOpening: Bool = false,
      _ body: (TranscriptScrollDriver, TranscriptTableController) async throws -> Void
    ) async throws {
      try await withTranscript(width: Self.width, height: Self.height) { ctx in
        TableTranscriptHost(conversation: conversation, actions: actions, rows: rows?.reader)
          .makeView(
            in: ctx.setting(\.transcriptFocus, focus).setting(\.decisionSurfaces, surfaces))
      } run: { window in
        if waitOpening {
          try await letOpeningEnd(window)
        } else {
          try await letTasksRun(window, milliseconds: 200)
        }
        let ctrl = try tableController(of: window)
        ctrl.textStyle.surface = surface
        try await body(TranscriptScrollDriver(screen: window), ctrl)
      }
    }
    private func prependPage(
      _ conv: LiveConversation, _ rows: [Row], hasMore: Bool? = nil,
      on window: OffscreenWindow<NSView>
    ) async throws {
      conv.prependPage(rows, hasMore: hasMore)
      try await letTasksRun(window)
    }
    private func scroll(
      _ window: OffscreenWindow<NSView>, _ driver: TranscriptScrollDriver, to offset: CGFloat
    ) throws {
      let scrollView = try #require(driver.scrollView)
      window.liveScroll(scrollView, began: true)
      driver.move(to: offset)
      window.liveScroll(scrollView, began: false)
    }
    private func isReading(
      _ anchor: TranscriptTableController.ReadingAnchor, _ controller: TranscriptTableController
    ) -> Bool {
      guard let now = controller.readingAnchor() else { return false }
      return now.id == anchor.id && abs(now.offset - anchor.offset) < 1
    }

    @Test func streamingEditsStayPutMeasureOnceAndScrollbarWidth() async throws {
      let conversation = LiveConversation.session(turns: 24)
      try await withTable(conversation) { driver, ctrl in
        let window = driver.screen
        #expect(driver.isAtEnd && ctrl.follow.follows)
        window.run(for: TranscriptTableController.prefetchDelay + 0.3)
        let (end, measured) = (driver.offset, ctrl.measurements)
        for step in 1...6 { try scroll(window, driver, to: end - CGFloat(step) * 150) }
        for step in 1...6 { try scroll(window, driver, to: end - 900 + CGFloat(step) * 150) }
        #expect(ctrl.measurements == measured)
        try scroll(window, driver, to: end - 600)
        #expect(!ctrl.follow.follows)
        let (anchor, offset) = (try #require(ctrl.readingAnchor()), driver.offset)
        conversation.stream("streamed", "A reply\n\nwith\n\nseveral\n\nparagraphs")
        try await letTasksRun(window)
        conversation.append(Fix.user("u-next", "And then?"))
        try await letTasksRun(window)
        #expect(
          abs(driver.offset - offset) < 1 && isReading(anchor, ctrl) && ctrl.follow.pill.isShown)
        ctrl.jumpToLatest()
        try await letTasksRun(window)
        #expect(driver.isAtEnd && ctrl.follow.follows)
        var reply = "First"
        for step in 0..<5 {
          reply += "\n\nParagraph \(step) growing while streaming."
          conversation.stream("streamed-2", reply)
          try await letTasksRun(window)
          #expect(driver.isAtEnd)
        }
        let streamedIdx = try #require(ctrl.model.index(of: "streamed-2"))
        #expect(!ctrl.model.needsMeasure(at: streamedIdx))
      }
      let editConv = LiveConversation.session(turns: 20)
      try await withTable(editConv, surface: .textKit) { driver, ctrl in
        let row = try #require(ctrl.model.index(of: "a18"))
        try scroll(driver.screen, driver, to: ctrl.tableView.rect(ofRow: row).minY + 8)
        let (anchor, cell) = (
          try #require(ctrl.readingAnchor()),
          try ctrl.cell("a18", as: TranscriptTableTextCell.self)
        )
        let raw = try #require(editConv.state.rows.firstIndex { $0.id == "a18" })
        let tail = try #require(ctrl.model.index(of: "a-last"))
        let version = ctrl.model.version(at: tail)
        editConv.state.rows[raw].text += "\n\nA correction"
        editConv.state.rows[editConv.state.rows.count - 1].text += " More output."
        editConv.state.revision += 1
        try await letTasksRun(driver.screen)
        #expect(
          anchor.id == "a18" && isReading(anchor, ctrl)
            && cell.message?.markdown.contains("A correction") == true
            && ctrl.model.version(at: tail) == version + 1)
      }
      let short = LiveConversation.session(turns: 0)
      try await withTable(short) { driver, ctrl in
        ctrl.scrollView.scrollerStyle = .legacy
        try await letOpeningEnd(driver.screen)
        let fullWidth = ctrl.model.width
        var columnWidths: [CGFloat] = []
        let obs = ctrl.column.observe(\.width, options: [.new]) { _, change in
          MainActor.assumeIsolated {
            guard let width = change.newValue else { return }
            columnWidths.append(width)
            if ctrl.model.width == width { #expect(!ctrl.tableView.isSettingFrameSize) }
          }
        }
        defer { obs.invalidate() }
        short.stream("a-last", String(repeating: "An update to the answer. \n", count: 100))
        try await letTasksRun(driver.screen, milliseconds: 200)
        let narrowWidth = ctrl.model.width
        #expect(narrowWidth < fullWidth && driver.isAtEnd)
        short.stream("a-last", "Done.")
        try await letTasksRun(driver.screen, milliseconds: 200)
        #expect(ctrl.model.width == fullWidth && columnWidths.contains(narrowWidth))
      }
    }

    @Test func pagingAnchorParkedCompletionAndReopenViewport() async throws {
      for surface in [MessageTextSurface.raster, .textKit] {
        let conversation = LiveConversation.session(hasMore: true)
        try await withTable(conversation, actions: pagingActions, surface: surface) {
          driver, ctrl in
          let window = driver.screen
          try scroll(window, driver, to: 120)
          let loadedOlder = log.take().contains("older")
          let anchor = try #require(ctrl.readingAnchor())
          conversation.state.isLoadingHistory = true
          try await letTasksRun(window)
          let stayedLoading = isReading(anchor, ctrl)
          try await prependPage(conversation, Fix.turns(4), on: window)
          let stayedPrepend = isReading(anchor, ctrl) && driver.offset > 400
          window.run(for: TranscriptTableController.prefetchDelay + 0.3)
          #expect(loadedOlder && stayedLoading && stayedPrepend && isReading(anchor, ctrl))
        }
      }
      for receivesPage in [true, false] {
        let (rowless, source) = (
          LiveConversation.rowless(hasMore: true), LiveRowsSource(Fix.turns(24, startingAt: 100))
        )
        rowless.state.isLoadingHistory = true
        try await withTable(rowless, rows: source, actions: pagingActions, surface: .textKit) {
          driver, ctrl in
          try scroll(driver.screen, driver, to: ctrl.minimumOffset)
          let clip = ctrl.clipView
          let midRow = ctrl.tableView.row(at: NSPoint(x: 1, y: clip.bounds.midY))
          try #require(midRow > 0 && midRow < ctrl.model.rows.count - 1)
          let id = ctrl.model.rows[midRow].id
          @MainActor func mountedPosition() throws -> CGFloat {
            let idx = try #require(ctrl.model.index(of: id))
            let view = try #require(ctrl.tableView.rowView(atRow: idx, makeIfNecessary: false))
            return view.convert(view.bounds, to: clip).minY - clip.bounds.midY
          }
          let original = try mountedPosition()
          (rowless.state.isLoadingHistory, rowless.state.historyReads) = (
            false, rowless.state.historyReads + 1
          )
          try #require(await driver.screen.waitUntil { ctrl.state?.isLoadingHistory == false })
          let posAfterDone = try mountedPosition()
          #expect(abs(posAfterDone - original) < 1)
          if receivesPage {
            source.prepend(Fix.turns(4))
            try #require(await driver.screen.waitUntil { ctrl.model.index(of: "u0") != nil })
            let posAfterPrepend = try mountedPosition()
            #expect(abs(posAfterPrepend - original) < 1)
          }
        }
      }
      for destination in ReturningDestination.allCases {
        let (mount, focus, place, conversation) = (
          EditedValue((shown: true, hidden: false)), TranscriptFocus(), TranscriptReadingPlace(),
          LiveConversation.session(turns: 32)
        )
        try await withTranscript(width: Self.width, height: Self.height) { ctx in
          let input = TableTranscriptHost(conversation: conversation, actions: .init())
          let base = ctx.setting(\.transcriptReadingPlace, place).setting(\.transcriptFocus, focus)
          return ObservedSlot {
            mount.value
          } apply: { vis, slot in
            guard vis.shown else {
              slot.content = nil
              return
            }
            let values = base.setting(\.isTabContentHidden, vis.hidden)
            slot.mount(
              make: { input.makeView(in: values) }, update: { input.update($0, in: values) })
            slot.isHidden = vis.hidden
          }
        } run: { window in
          try await letOpeningEnd(window)
          let original = try tableController(of: window)
          if destination != .end {
            original.show("u20", at: .top)
            original.move(to: original.clipView.bounds.minY + 10)
          }
          let reading = try #require(original.readingAnchor())
          mount.value = (shown: destination == .linkedWhileKept, hidden: true)
          try await letTasksRun(window)
          if destination == .linked || destination == .linkedWhileKept {
            focus.focus("u30", in: conversation.state.header.id)
          }
          mount.value = (shown: true, hidden: false)
          await Task.yield()
          window.settle(0.01)
          let reopened = try tableController(of: window)
          #expect(
            !reopened.needsFraming && (reopened === original) == (destination == .linkedWhileKept))
          switch destination {
          case .history: #expect(isReading(reading, reopened) && !reopened.follow.follows)
          case .end: #expect(reopened.isNearBottom && reopened.follow.follows)
          case .linked, .linkedWhileKept:
            let idx = try #require(reopened.model.index(of: "u30"))
            let middle =
              reopened.clipView.bounds.minY + reopened.insets.top + reopened.visibleHeight / 2
            #expect(abs(reopened.tableView.rect(ofRow: idx).midY - middle) < 2)
          }
        }
      }
    }

    @Test func prewarmSelectionAndRefill() async throws {
      let source = LiveRowsSource(Fix.turns(25, startingAt: 100))
      try await withTable(LiveConversation.rowless(hasMore: true), rows: source, surface: .textKit)
      { driver, ctrl in
        source.prepend(Fix.turns(100))
        let ready = await driver.screen.waitUntil { ctrl.model.index(of: "u0") != nil }
        try #require(ready)
        ctrl.jumpToLatest()
        let start = driver.offset
        for _ in 0..<40 {
          ctrl.isAdjusting = true
          ctrl.clipView.scroll(
            to: NSPoint(x: 0, y: max(ctrl.minimumOffset, ctrl.clipView.bounds.minY - 160)))
          ctrl.isAdjusting = false
          let center = NSPoint(x: 1, y: ctrl.clipView.bounds.midY)
          let row = ctrl.tableView.row(at: center)
          guard row >= 0 else { continue }
          let before = center.y - ctrl.tableView.rect(ofRow: row).minY
          ctrl.prewarmFromViewport()
          try #require(
            abs(before - (ctrl.clipView.bounds.midY - ctrl.tableView.rect(ofRow: row).minY)) < 1)
        }
        #expect(start - driver.offset > 1_000)
      }
      let focusedConv = LiveConversation.session(turns: 24, hasMore: true)
      try await withTable(focusedConv, actions: pagingActions, surface: .textKit) { driver, ctrl in
        try scroll(driver.screen, driver, to: driver.maximumOffset * 0.5)
        driver.screen.settle()
        let page = TranscriptTableChange(removed: 1..<1, inserted: 1..<5, changed: [])
        let isVisible = { (view: NSView) in
          view.convert(view.bounds, to: ctrl.tableView).intersects(ctrl.clipView.bounds)
        }
        let text = try #require(
          driver.screen.views(MessageTextKitView.self).first(where: isVisible)
            ?? driver.screen.views(MessageTextRasterView.self).first(where: isVisible)?
            .activate().textView)
        #expect(
          ctrl.canDeferPrependViewport(page)
            && driver.screen.window.makeFirstResponder(text) == true
            && !ctrl.canDeferPrependViewport(page))
        text.setSelectedRange(NSRange(location: 0, length: 1))
        let focusAnchor = try #require(ctrl.readingAnchor())
        try await prependPage(focusedConv, Fix.turns(2, startingAt: 4), on: driver.screen)
        #expect(
          isReading(focusAnchor, ctrl) && driver.screen.window.firstResponder === text
            && text.selectedRange() == NSRange(location: 0, length: 1))
      }
      _ = log.take()
      let refillConv = LiveConversation.session(turns: 60, hasMore: true)
      try await withTable(refillConv, actions: pagingActions) { driver, ctrl in
        try scroll(driver.screen, driver, to: ctrl.minimumOffset + ctrl.clipView.bounds.height * 3)
        #expect(log.entries == ["older"])
        let refillAnchor = try #require(ctrl.readingAnchor())
        refillConv.state.isLoadingHistory = true
        try await letTasksRun(driver.screen)
        try await prependPage(refillConv, [Fix.user("earlier", "Earlier")], on: driver.screen)
        #expect(isReading(refillAnchor, ctrl) && log.entries == ["older", "older"])
        refillConv.state.isLoadingHistory = true
        try await letTasksRun(driver.screen)
        (refillConv.state.isLoadingHistory, refillConv.state.historyReads) = (
          false, refillConv.state.historyReads + 1
        )
        try await letTasksRun(driver.screen)
        ctrl.checkOlderHistory()
        #expect(log.take() == ["older", "older"])
      }
    }

    @Test func linksDetachResizeAndTakeover() async throws {
      let focus = TranscriptFocus.linking(to: "u1")
      let linkConv = LiveConversation.rowless(hasMore: true)
      let linkSource = LiveRowsSource(Fix.turns(6, startingAt: 10))
      try await withTable(linkConv, rows: linkSource, actions: pagingActions, focus: focus) {
        driver, ctrl in
        let loadedOlder = await driver.screen.waitUntil { log.entries == ["older"] }
        #expect(loadedOlder)
        try await linkSource.readPage(
          Fix.turns(2, startingAt: 4), of: linkConv, hasMore: true, on: driver.screen)
        #expect(await driver.screen.waitUntil { log.entries == ["older", "older"] })
        try await linkSource.readPage(Fix.turns(2), of: linkConv, hasMore: false, on: driver.screen)
        #expect(await driver.screen.waitUntil { focus.flashedRowID == "u1" })
        let u1Index = try #require(ctrl.model.index(of: "u1"))
        #expect(
          focus.messageID(in: Fix.header.id) == nil
            && ctrl.tableView.rect(ofRow: u1Index).intersects(ctrl.clipView.bounds))
      }
      let srcA = LiveRowsSource([Fix.user("first")])
      let srcB = LiveRowsSource([Fix.user("second")])
      let (ctrl, pacer, layout, rail, keys) = (
        TranscriptTableController(), TranscriptRowsPacer(interval: .zero), TranscriptLayoutMemo(),
        TurnRailModel(), TranscriptTableKeys()
      )
      let updates = TranscriptTableUpdates(controller: ctrl)
      func inputs(_ id: String, _ src: LiveRowsSource) -> TranscriptTableInputs {
        var state = Fix.conv([])
        state.header.id = id
        return TranscriptTableInputs(
          state: state, liveRows: src.reader, pacer: pacer, layout: layout, controller: ctrl,
          actions: .init(), rail: rail, keys: keys, isCLI: false)
      }
      await withWindow(NSView()) { hostWin in
        updates.update(inputs("a", srcA), environment: NativeViewContext())
        srcA.prepend([Fix.user("old-page")])
        let next = inputs("b", srcB)
        updates.update(next, environment: NativeViewContext())
        #expect(ctrl.model.index(of: "first") == nil && ctrl.model.index(of: "second") != nil)
        srcB.prepend([Fix.user("new-page")])
        #expect(
          await hostWin.waitUntil {
            keys.hasUserMessages && rail.turns.map(\.id) == ["new-page", "second"]
          })
        next.setShown(false)
        srcB.prepend([Fix.user("hidden-page")])
        #expect(ctrl.model.index(of: "hidden-page") == nil)
        next.setShown(true)
        #expect(ctrl.model.index(of: "hidden-page") != nil)
        let pub = pacer.published
        updates.detach()
        srcB.prepend([Fix.user("after-detach")])
        let publishedAfterDetach = await hostWin.waitUntil { pacer.published > pub }
        #expect(publishedAfterDetach && ctrl.model.index(of: "after-detach") == nil)
      }
      try await withTable(LiveConversation.of(Fix.turns(8)), waitOpening: true) { driver, _ in
        try scroll(driver.screen, driver, to: driver.offset / 2)
        try await letTasksRun(driver.screen)
        let reading = try #require(try CommittedFrames(driver.screen).settled.lineAtMiddle?.text)
        for nextWidth in [700, Self.width] as [CGFloat] {
          driver.screen.window.setContentSize(NSSize(width: nextWidth, height: Self.height))
          try await letTasksRun(driver.screen, milliseconds: 300)
          let middle = try CommittedFrames(driver.screen).settled.lineAtMiddle?.text
          #expect(
            middle == reading
              && (nextWidth != 700
                || (driver.offset > 0 && driver.maximumOffset - driver.offset > 80))
          )
        }
      }
      _ = log.take()
      let takeSource = LiveRowsSource(Fix.turns(30, startingAt: 10))
      let takeConv = LiveConversation.rowless(hasMore: true)
      try await withTable(takeConv, rows: takeSource, actions: pagingActions) { driver, ctrl in
        let takeScroll = try #require(driver.scrollView)
        ctrl.jumpToTop()
        #expect(log.take() == ["older"])
        takeConv.state.isLoadingHistory = true
        try await letTasksRun(driver.screen)
        driver.screen.liveScroll(takeScroll, began: true)
        defer { driver.screen.liveScroll(takeScroll, began: false) }
        driver.move(to: driver.offset - 60)
        let takeAnchor = try #require(ctrl.readingAnchor())
        takeSource.prepend(Fix.turns(2, startingAt: 4))
        (takeConv.state.isLoadingHistory, takeConv.state.historyReads) = (
          false, takeConv.state.historyReads + 1
        )
        let arrived = await driver.screen.waitUntil { ctrl.model.index(of: "u4") != nil }
        #expect(arrived && !ctrl.position.seeksTop && isReading(takeAnchor, ctrl))
      }
    }

    enum ReturningDestination: CaseIterable { case history, end, linked, linkedWhileKept }

    @Test func foldRecyclingAndDecisionVisibility() async throws {
      let foldRows = (0..<30).flatMap { turn -> [Row] in
        [
          Fix.user("u\(turn)", "Question \(turn)"),
          Fix.toolCall("c\(turn)", summary: "ls step-\(turn)"),
          Fix.toolResult("o\(turn)", callID: "c\(turn)"),
          Fix.answer(
            "a\(turn)", (0..<6).map { "Line \($0) of \(turn)" }.joined(separator: "\n\n"),
            responseID: "r\(turn)"),
        ]
      }
      try await withTable(LiveConversation.of(foldRows)) { driver, ctrl in
        let foldRow = try #require(
          ctrl.model.rows.first { row in
            guard case .segment(let entry) = row.content,
              case .worked(_, _, let items, _) = entry.segment
            else { return false }
            return items.first?.id.contains("c29") == true
          })
        let foldIndex = try #require(ctrl.model.index(of: foldRow.id))
        let closedHeight = ctrl.model.height(at: foldIndex)
        let rect = ctrl.tableView.convert(
          ctrl.tableView.rect(ofRow: foldIndex), to: driver.screen.host)
        try driver.screen.click(CGPoint(x: rect.minX + 100, y: rect.minY + 20))
        try await letTasksRun(driver.screen)
        let openHeight = ctrl.model.height(at: foldIndex)
        let openedCell = try #require(ctrl.realizedCell(at: foldIndex))
        (ctrl.pool.parkedLimit, ctrl.pool.spareLimit) = (0, 1)
        driver.move(to: ctrl.minimumOffset)
        driver.screen.run(for: 0.2)
        ctrl.show(foldRow.id, at: .top)
        try await letTasksRun(driver.screen)
        let recycled = try #require(ctrl.realizedCell(at: foldIndex))
        #expect(
          openHeight > closedHeight + 20 && recycled !== openedCell
            && abs(recycled.idealHeight - openHeight) < 1)
      }
      let approval = DecisionCard(
        id: "card", carryingSessionId: Fix.header.id, title: "Apply?", detail: "Do it",
        kind: .approval)
      var approvalState = Fix.conv(Fix.turns(6))
      approvalState.decisions = [approval]
      let surfaces = DecisionSurfaces()
      try await withTable(LiveConversation(approvalState), surfaces: surfaces, waitOpening: true) {
        driver, ctrl in
        #expect(
          driver.isAtEnd && surfaces.visibility.onScreen == ["card"]
            && surfaces.visibility.approvable == ["card"])
        try scroll(driver.screen, driver, to: ctrl.minimumOffset)
        try await letTasksRun(driver.screen)
        #expect(surfaces.visibility.onScreen.isEmpty && surfaces.visibility.approvable.isEmpty)
      }
      let edgeConv = LiveConversation.of([Fix.user("u", "Question"), Fix.answer("a", "Answer")])
      try await withTable(edgeConv, actions: pagingActions) { driver, _ in
        try driver.screen.expectShows(hidden: ["Load earlier messages"])
        (edgeConv.state.hasMoreHistory, edgeConv.state.decisions) = (true, [approval])
        try await letTasksRun(driver.screen)
        try driver.screen.expectShows("Load earlier messages", "Apply?")
      }
      var termState = ConversationViewState(header: Fix.header, terminal: .ready)
      termState.decisions = [approval]
      try await withTranscript(width: Self.width, height: 600) { ctx in
        ConversationScreen(
          state: termState, composer: ComposerViewState(), draft: ComposerDraft(.constant("")),
          showsInspector: .constant(false), mode: .constant(.terminal), actions: .init(),
          composerActions: ComposerActions(send: {})
        ) { _ in NSTextField(labelWithString: "the terminal surface") }.makeView(in: ctx)
      } run: { termWin in
        let termShown = try await termWin.waitUntil { try termWin.shows("the terminal surface") }
        #expect(termShown && termWin.views(NSTextView.self).isEmpty)
        try termWin.expectShows("Apply?")
      }
    }

    @Test func inlineFormTabAndReadingPosition() async throws {
      let assistive = TranscriptTableTextCell.assistive
      defer { TranscriptTableTextCell.assistive = assistive }
      TranscriptTableTextCell.assistive.keyboardNavigates = { false }
      let form = DecisionCard(
        id: "form", carryingSessionId: Fix.header.id, title: "Name it", detail: "",
        kind: .form(fields: [FormField(key: "title", title: "Title", kind: .text, required: false)])
      )
      var formState = Fix.conv(Fix.turns(3, startingAt: 10))
      formState.decisions = [form]
      var formActions = ConversationActions()
      formActions.respond = { _, _ in Issue.record("Typing submitted the form") }
      try await withTable(
        LiveConversation(formState), actions: formActions, surfaces: DecisionSurfaces(),
        waitOpening: true
      ) { driver, ctrl in
        let formWin = driver.screen
        let cardCell = try #require(ctrl.realizedCell(at: ctrl.model.rows.count - 1))
        let outside = NSTextField(frame: NSRect(x: 2, y: 468, width: 70, height: 26))
        formWin.host.addSubview(outside)
        formWin.activeWindow.recalculateKeyViewLoop()
        formWin.settle()
        try #require(formWin.activeWindow.makeFirstResponder(outside))
        try formWin.pressTab()
        let editor = try #require(formWin.activeWindow.firstResponder as? NSTextView)
        try #require(editor.isDescendant(of: cardCell))
        try formWin.type("a")
        await formWin.settleTasks()
        driver.move(to: driver.offset - 8)
        await formWin.settleTasks()
        try formWin.type("b")
        await formWin.settleTasks()
        #expect(editor.string == "ab" && formWin.activeWindow.firstResponder === editor)
        try formWin.press(keyCode: 48, characters: "\u{19}", modifiers: .shift)
        #expect(formWin.activeWindow.firstResponder as? NSView === outside.currentEditor())
        try formWin.pressTab()
        #expect(formWin.activeWindow.firstResponder as? NSView === editor && editor.string == "ab")
      }
      let position = TranscriptReadingPosition()
      (position.topBeforePage, position.seeksTop) = ("row-9", true)
      #expect(
        position.pageEnded(sourceTop: "row-5", hasMore: true) == .readNext
          && position.pageEnded(sourceTop: "row-5", hasMore: false) == .arrive)
      position.endSeekingTop()
      position.seeksTop = true
      #expect(position.pageEnded(sourceTop: "row-9", hasMore: true) == .arrive)
    }

    @Test func historyJumpLinksAndFind() async throws {
      let conv = LiveConversation.of(Fix.turns(6, startingAt: 10), hasMore: true)
      try await withTable(conv, actions: pagingActions) { viewport, _ in
        let win = viewport.screen
        viewport.move(to: 0)
        try win.expectShows("Load earlier messages")
        let loadBtn = try #require(
          win.controlFrames.first { $0.width > 28 && $0.width < 400 && $0.minY < 100 })
        _ = log.take()
        try win.click(loadBtn.center)
        #expect(log.take() == ["older"])
        conv.state.isLoadingHistory = true
        try await letTasksRun(win)
        try win.expectShows("Loading earlier messages\u{2026}")
        try await prependPage(conv, Fix.turns(3), on: win)
        #expect(await win.waitUntil { viewport.offset > 200 })
        try win.expectShows("Question 10")
        viewport.move(to: viewport.offset - 50)
        let navButtons = try win.first(MacTranscriptNavigation.Buttons.self)
        try navButtons.hoveredByPointer(true, at: CGPoint(x: navButtons.bounds.midX, y: 40))
        await win.settleTasks(limit: .milliseconds(100))
        try win.click(CGPoint(x: Self.width / 2, y: 22))
        #expect(log.take() == ["older"])
        conv.state.isLoadingHistory = true
        try await letTasksRun(win)
        try await prependPage(conv, Fix.turns(1, startingAt: 1), hasMore: false, on: win)
        #expect(await win.waitUntil { viewport.offset < 30 })
      }
      let (emptyFocus, empty) = (TranscriptFocus.linking(to: "u10"), LiveConversation.of([]))
      try await withTable(empty, focus: emptyFocus) { driver, _ in
        try await Task.sleep(for: .milliseconds(250))
        try await letTasksRun(driver.screen)
        #expect(emptyFocus.messageID(in: Fix.header.id) == "u10")
        empty.append(contentsOf: Fix.turns(1, startingAt: 10))
        #expect(await driver.screen.waitUntil { emptyFocus.flashedRowID == "u10" })
      }
      let goneFocus = TranscriptFocus.linking(to: "gone")
      let goneConv = LiveConversation.rowless(hasMore: true)
      try await withTable(
        goneConv, rows: LiveRowsSource(Fix.turns(6, startingAt: 10)), actions: pagingActions,
        focus: goneFocus
      ) { driver, _ in
        let loadedOlder = await driver.screen.waitUntil { log.entries == ["older"] }
        #expect(loadedOlder)
        goneConv.state.isLoadingHistory = true
        try await letTasksRun(driver.screen)
        (goneConv.state.isLoadingHistory, goneConv.state.historyReads) = (
          false, goneConv.state.historyReads + 1
        )
        let cleared = await driver.screen.waitUntil {
          goneFocus.messageID(in: Fix.header.id) == nil
        }
        #expect(cleared && goneFocus.flashedRowID == nil && log.take() == ["older"])
      }
      let (findFocus, find) = (TranscriptFocus(), TranscriptFind())
      let live = LiveRowsSource([Row(id: "recent", role: .user, text: "a match")])
      find.query = "match"
      find.show()
      try await withTranscript(width: Self.width, height: 80) {
        TranscriptFindBar(
          find: find, state: LiveConversation.rowless(hasMore: true).state, liveRows: live.reader,
          loadOlder: pagingActions.loadOlder
        ).makeView(in: $0.setting(\.transcriptFocus, findFocus))
      } run: { findWin in
        let field = try findWin.firstSearch()
        let focused = await findWin.waitUntil {
          field.currentEditor() === findWin.window.firstResponder
        }
        let matched = await findWin.waitUntil {
          find.selected == "recent" && log.entries == ["older"]
        }
        #expect(focused && matched)
        live.prepend([Row(id: "older", role: .assistant, text: "another match")])
        let matchedOlder = await findWin.waitUntil { find.matches == ["older", "recent"] }
        #expect(matchedOlder && find.selected == "recent")
        find.step(forward: false)
        #expect(await findWin.waitUntil { findFocus.messageID(in: Fix.header.id) == "older" })
      }
    }
  }

  @Suite("Quoting, cross-message selection and context menus", .serialized)
  @MainActor struct TranscriptSelectionAndLinksTests {
    private typealias Fix = TranscriptFixture
    private func editor(containing word: String, in screen: OffscreenWindow<NSView>) throws
      -> MessageTextKitView
    {
      if let content = MessageTextFixture.contentViews(in: screen).first(where: {
        $0.textView.string.contains(word)
      }) {
        return content.textView
      }
      return try #require(
        screen.views(MessageTextRasterView.self).first { $0.document.text.string.contains(word) }
      ).activate().textView
    }
    fileprivate func point(at offset: Int, in editor: MessageTextKitView) throws -> CGPoint {
      let seg = try #require(
        SelectionWatcher.WatcherView.containerBounds(
          of: NSRange(location: offset, length: 1), in: editor))
      let inset = editor.textContainerOrigin
      return editor.convert(CGPoint(x: seg.minX + inset.x + 0.1, y: seg.midY + inset.y), to: nil)
    }
    private func drag(from start: CGPoint, to end: CGPoint, in screen: OffscreenWindow<NSView>)
      throws
    {
      screen.window.makeKey()
      NSApp.postEvent(try screen.mouseEvent(.leftMouseUp, location: end), atStart: true)
      NSApp.postEvent(try screen.mouseEvent(.leftMouseDragged, location: end), atStart: true)
      screen.window.sendEvent(try screen.mouseEvent(.leftMouseDown, location: start))
    }
    private func withConv(
      _ conv: LiveConversation, actions: ConversationActions, width: CGFloat, height: CGFloat,
      _ body: (OffscreenWindow<NSView>) async throws -> Void
    ) async throws {
      try await withTranscript(width: width, height: height) {
        TableTranscriptHost(conversation: conv, actions: actions).makeView(in: $0)
      } run: { screen in
        try await letOpeningEnd(screen)
        try await body(screen)
      }
    }

    @Test func crossMessagesBlocksAndCancellation() async throws {
      for width in [430, 900] {
        let log = HostLog()
        var actions = ConversationActions()
        (actions.replyWithSelection, actions.askInSideChat) = (log.tap("reply"), log.tap("ask"))
        let conv = LiveConversation.of([
          Fix.user("first", "Before α here"), Fix.answer("last", "After Ω tail"),
        ])
        try await withConv(conv, actions: actions, width: CGFloat(width), height: 550) { screen in
          let first = try editor(containing: "Before", in: screen)
          let last = try editor(containing: "After", in: screen)
          let reverse = width == 430
          try drag(
            from: try point(at: 7, in: reverse ? last : first),
            to: try point(at: 7, in: reverse ? first : last), in: screen)
          try await letTasksRun(screen)
          let (origin, expected) = (reverse ? last : first, "α here\nAfter Ω")
          #expect(
            screen.window.firstResponder === origin
              && origin.tryToPerform(#selector(NSText.copy(_:)), with: nil) == true
              && copiedText() == expected)
          try screen.click(
            try #require(
              screen.visibleTranscriptButton(reverse ? "selection-side-chat" : "selection-reply")))
          try await letTasksRun(screen)
          #expect(
            log.entries == [(reverse ? "ask " : "reply ") + expected]
              && first.selectedRange().length == 0 && last.selectedRange().length == 0)
        }
      }
      let wide = String(repeating: "wide", count: 35)
      let folded = Row(
        id: "folded", role: .user, text: "Shown preview\nPrivate", originSessionId: "peer")
      var blockActions = ConversationActions()
      blockActions.replyWithSelection = { _ in }
      let blockConv = LiveConversation.of([
        Fix.user("start", "Header first"), folded,
        Fix.answer("body", "| Label | Description |\n|---|---|\n| Item | \(wide) |\n\nLast phrase"),
      ])
      try await withConv(blockConv, actions: blockActions, width: 440, height: 700) { blockScreen in
        TranscriptScrollDriver(screen: blockScreen).move(to: 0)
        try await letTasksRun(blockScreen)
        let firstEd = try editor(containing: "Header", in: blockScreen)
        let lastEd = try editor(containing: "Last phrase", in: blockScreen)
        try drag(
          from: try point(at: 7, in: firstEd), to: try point(at: 4, in: lastEd), in: blockScreen)
        try await letTasksRun(blockScreen)
        #expect(
          firstEd.dragSelection?.text
            == "first\nShown preview\nLabel\tDescription\nItem\t\(wide)\nLast")
        firstEd.dragSelection?.clear()
      }
      try await withTranscript(width: 700, height: 260) { ctx in
        let stack = NativeStack(.horizontal, alignment: .fill)
        for text in ["First pane here", "Second pane there"] {
          stack.append(
            TranscriptView(
              state: Fix.conv([Fix.answer("row", text)]), actions: blockActions,
              scrollToLatestRequest: 0
            ).makeView(in: ctx), share: 1)
        }
        return stack
      } run: { panes in
        try await letOpeningEnd(panes)
        let paneOne = try editor(containing: "First", in: panes)
        let paneTwo = try editor(containing: "Second", in: panes)
        try drag(from: try point(at: 3, in: paneOne), to: try point(at: 5, in: paneTwo), in: panes)
        #expect(paneOne.dragSelection == nil && paneTwo.selectedRange().length == 0)
      }
      let switchConv = LiveConversation.of([
        Fix.answer("a", "Original row"), Fix.answer("b", "Last row"),
      ])
      try await withConv(switchConv, actions: blockActions, width: 450, height: 360) {
        switchScreen in
        let origEd = try editor(containing: "Original", in: switchScreen)
        let anchorPt = try point(at: 3, in: origEd)
        let history = try #require(
          TranscriptQuoteHistory(
            controller: try tableController(of: switchScreen), origin: origEd, anchor: 3))
        history.rememberViewport()
        switchConv.state.header = SessionHeader(id: "another-session", title: "Another")
        switchConv.state.revision += 1
        try await letTasksRun(switchScreen)
        #expect(history.needsVisibleOwner && history.visibleEnd(at: anchorPt) == nil)
      }
    }

    @Test func scrollToQuoteSelectionAndContextMenu() async throws {
      let messages = (0..<45).map { "Message \($0), drag this example text" }
      let conv = LiveConversation.of(
        messages.enumerated().map { Fix.answer("a\($0.offset)", $0.element) })
      let log = HostLog()
      var actions = ConversationActions()
      actions.replyWithSelection = { log.add($0) }
      for down in [false, true] {
        try await withConv(conv, actions: actions, width: down ? 900 : 430, height: 310) { screen in
          let driver = TranscriptScrollDriver(screen: screen)
          let scroll = try #require(driver.scrollView)
          screen.liveScroll(scroll, began: true)
          driver.move(to: driver.maximumOffset / 2)
          screen.liveScroll(scroll, began: false)
          try await letTasksRun(screen)
          let gesture = ScrollQuoteGesture(screen: screen, clip: scroll.contentView, down: down)
          let first = try #require(gesture.centerEditor())
          let (start, before) = (try #require(messages.firstIndex(of: first.string)), driver.offset)
          try gesture.run(from: try point(at: 4, in: first))
          try await letTasksRun(screen)
          let end = try #require(messages.firstIndex(of: gesture.finalText))
          try #require(
            (down ? driver.offset - before : before - driver.offset)
              > scroll.contentView.bounds.height && (down ? end > start + 1 : start > end + 1))
          let (low, high) = (min(start, end), max(start, end))
          let expected =
            ([String(messages[low].dropFirst(down ? 4 : 7))] + messages[(low + 1)..<high]
            + [String(messages[high].prefix(down ? 7 : 4))]).joined(separator: "\n")
          let selected = try #require(screen.window.firstResponder as? MessageTextKitView)
          let copiedOK =
            gesture.highlightedMultipleRows
            && selected.tryToPerform(#selector(NSText.copy(_:)), with: nil) == true
            && copiedText() == expected
          try screen.click(try #require(screen.visibleTranscriptButton("selection-reply")))
          try await letTasksRun(screen)
          #expect(
            copiedOK && log.take() == [expected.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
      }
      func announce(_ screen: OffscreenWindow<NSView>) async throws {
        NSApp.sendEvent(
          try #require(
            NSEvent.keyEvent(
              with: .keyUp, location: .zero, modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: screen.window.windowNumber, context: nil, characters: "",
              charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0)))
        try await letTasksRun(screen)
      }
      let slot = ViewSlot(NSView())
      try await withTranscript(width: 520, height: 400) { ctx in
        let host = NativeLayoutView(frame: .zero)
        let md = MessageMarkdown(
          text:
            "Characteristically deliberate paragraphs.\n\n- first\n- [x] second\n\n```swift\nlet a = 1\n```"
        ).makeView(in: ctx)
        host.addSubview(
          NativeScrollPane(
            content: NativeStack(
              .vertical, insets: .init(top: 60, leading: 40, trailing: 40), views: [md])))
        let popup = TranscriptSelectionPopup(frame: .zero)
        var vals = ctx
        vals.conversationActions.replyWithSelection = { log.add($0) }
        popup.apply(vals, feed: TranscriptScrollFeed())
        host.addSubview(popup)
        slot.content = host
        return slot
      } run: { screen in
        screen.window.makeFirstResponder(nil)
        screen.settle()
        let text = try #require(MessageTextFixture.contentViews(in: screen).first).textView
        let word = try #require(
          SelectionWatcher.WatcherView.containerBounds(
            of: NSRange(location: 0, length: 5), in: text))
        try screen.click(text.convert(word.center, to: screen.host), clickCount: 2)
        try await announce(screen)
        let focused = screen.window.firstResponder === text
        try screen.expectShows("Reply")
        try screen.clickControl(at: 0)
        try await letTasksRun(screen)
        try screen.expectShows(hidden: ["Reply"])
        let firstReply = log.entries == ["Characteristically"] && text.selectedRange().length == 0
        _ = screen.window.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: 0, length: text.string.utf16.count))
        try await announce(screen)
        let expected = "Characteristically deliberate paragraphs.\nfirst\nsecond\nlet a = 1"
        let pasteboard = SystemSideEffects.pasteboard
        let wrotePlain =
          text.writeSelection(to: pasteboard, types: text.writablePasteboardTypes) == true
          && pasteboard.string(forType: .string) == expected
          && pasteboard.data(forType: .rtf) == nil
        try screen.clickControl(at: 0)
        let lastReply = log.entries.last
        screen.window.setContentSize(NSSize(width: 600, height: 300))
        slot.show(
          MessageRowView(
            row: Fix.answer("a1", "Some words to right click."), decoration: MessageDecoration()
          ).makeView(in: .init()), on: screen)
        let rowText = try #require(MessageTextFixture.contentViews(in: screen).first).textView
        let clickPt = rowText.convert(CGPoint(x: 12, y: 8), to: screen.host)
        let rowMenu = try #require(try screen.contextMenu(at: clickPt))
        _ = screen.window.makeFirstResponder(rowText)
        rowText.setSelectedRange(NSRange(location: 0, length: 4))
        let textTitles = try #require(try screen.contextMenu(at: clickPt)).items.map(\.title)
        #expect(
          focused && firstReply && wrotePlain && lastReply == expected
            && rowMenu.items.map(\.title).contains("Copy Message ID") && textTitles.contains("Copy")
            && !textTitles.contains("Copy Message ID"))
      }
    }
  }

  @MainActor private final class ScrollQuoteGesture {
    let screen: OffscreenWindow<NSView>
    let clip: NSClipView
    let down: Bool
    var (ticks, finalText, highlightedMultipleRows) = (0, "", false)
    init(screen: OffscreenWindow<NSView>, clip: NSClipView, down: Bool) {
      (self.screen, self.clip, self.down) = (screen, clip, down)
    }
    func centerEditor() -> MessageTextKitView? {
      let viewport = clip.convert(clip.bounds, to: nil)
      return screen.views(MessageTextRasterView.self)
        .filter { viewport.contains($0.convert(CGPoint(x: 10, y: 8), to: nil)) }
        .min {
          abs($0.convert($0.bounds, to: nil).midY - viewport.midY)
            < abs($1.convert($1.bounds, to: nil).midY - viewport.midY)
        }?.activate().textView
    }
    func run(from start: CGPoint) throws {
      let viewport = clip.convert(clip.bounds, to: nil)
      let edge = CGPoint(
        x: start.x + 30, y: down ? viewport.minY - viewport.height * 2 : viewport.maxY + 65)
      let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.advance(at: edge) }
      }
      RunLoop.main.add(timer, forMode: .eventTracking)
      defer { timer.invalidate() }
      screen.window.makeKey()
      NSApp.postEvent(try screen.mouseEvent(.leftMouseDragged, location: edge), atStart: true)
      screen.window.sendEvent(try screen.mouseEvent(.leftMouseDown, location: start))
    }
    private func advance(at edge: CGPoint) {
      ticks += 1
      if MessageTextFixture.contentViews(in: screen).map(\.textView)
        .count(where: { $0.selectedRange().length > 0 }) > 1
      {
        highlightedMultipleRows = true
      }
      guard ticks >= 50 else {
        if let evt = try? screen.mouseEvent(.leftMouseDragged, location: edge) {
          NSApp.postEvent(evt, atStart: true)
        }
        return
      }
      var point = edge
      if let last = centerEditor(),
        let end = try? TranscriptSelectionAndLinksTests().point(at: 7, in: last)
      {
        (point, finalText) = (end, last.string)
      }
      if let evt = try? screen.mouseEvent(.leftMouseUp, location: point) {
        NSApp.postEvent(evt, atStart: true)
      }
    }
  }
#endif
