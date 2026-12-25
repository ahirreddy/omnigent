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

  private typealias MFix = MessageTextFixture
  @MainActor @Suite("Transcript table scrolling, paging, history and inline requests", .serialized)
  struct TranscriptTableScrollingTests {
    private static let (width, height): (CGFloat, CGFloat) = (900, 500)
    private let log = HostLog()
    init() { Side.reset() }
    private var pagingActs: Acts {
      var acts = Acts()
      return also({ acts.loadOlder = log.tap("older") }, acts)
    }
    @Test func streamingEditsStayPutMeasureOnceAndScrollbarWidth() async throws {
      let live = Live.session(turns: 24)
      try await withTable(live) { drv, ctrl in
        let startEnd = drv.isAtEnd && ctrl.follow.follows
        drv.win.run(for: TCtrl.prefetchDelay + 0.3)
        let (end, measured) = (drv.offset, ctrl.measurements)
        for step in 1...6 { try drv.drag(to: end - CGFloat(step) * 150) }
        for step in 1...6 { try drv.drag(to: end - 900 + CGFloat(step) * 150) }
        let onceOK = startEnd && ctrl.measurements == measured
        try drv.drag(to: end - 600)
        let (anchor, offset, unfollowed) = (
          try req(ctrl.readingAnchor()), drv.offset, !ctrl.follow.follows
        )
        live.stream("streamed", "A reply\n\nwith\n\nseveral\n\nparagraphs")
        _ = (try await drv.run(), live.append(usr("u-next", "And then?")), try await drv.run())
        let stayedOK =
          abs(drv.offset - offset) < 1 && ctrl.isReading(anchor) && ctrl.follow.pill.isShown
        _ = (ctrl.jumpToLatest(), try await drv.run())
        chk(onceOK, unfollowed, stayedOK, drv.isAtEnd, ctrl.follow.follows)
        var reply = "First"
        for step in 0..<5 {
          reply += "\n\nParagraph \(step) growing while streaming."
          _ = (live.stream("streamed-2", reply), try await drv.run(), chk(drv.isAtEnd))
        }
        chk(!ctrl.model.needsMeasure(at: try ctrl.idx("streamed-2")))
      }
      let editConv = Live.session(turns: 20)
      try await withTable(editConv) { drv, ctrl in
        ctrl.textStyle.surface = .textKit
        try drv.drag(to: ctrl.rowRect(try ctrl.idx("a18")).minY + 8)
        let (anchor, cell) = (try req(ctrl.readingAnchor()), try ctrl.cell("a18", as: TCell.self))
        let raw = try req(editConv.state.rows.firstIndex { $0.id == "a18" })
        let tail = try ctrl.idx("a-last")
        let ver = ctrl.model.version(at: tail)
        try await editConv.sync(drv.win) {
          $0.rows[raw].text += "\n\nA correction"
          $0.rows[$0.rows.count - 1].text += " More output."
        }
        chk(anchor.id == "a18", ctrl.isReading(anchor))
        chk(cell.message?.markdown.contains("A correction") == true)
        chk(ctrl.model.version(at: tail) == ver + 1)
      }
      let short = Live.session(turns: 0)
      try await withTable(short) { drv, ctrl in
        ctrl.scrollView.scrollerStyle = .legacy
        try await letOpeningEnd(drv.win)
        let fullW = ctrl.model.width
        var colW: [CGFloat] = []
        let obs = ctrl.column.observe(\.width, options: [.new]) { _, change in
          MainActor.assumeIsolated {
            guard let width = change.newValue else { return }
            colW.append(width)
            if ctrl.model.width == width { chk(!ctrl.tableView.isSettingFrameSize) }
          }
        }
        defer { obs.invalidate() }
        short.stream("a-last", rep("An update to the answer. \n", 100))
        try await drv.run(200)
        let (narrowW, narrowOK) = (ctrl.model.width, ctrl.model.width < fullW && drv.isAtEnd)
        _ = (short.stream("a-last", "Done."), try await drv.run(200))
        chk(narrowOK, ctrl.model.width == fullW, colW.contains(narrowW))
      }
    }
    @Test func pagingAnchorParkedCompletionAndReopenViewport() async throws {
      for surface in [MessageTextSurface.raster, .textKit] {
        let live = Live.session(hasMore: true)
        try await withTable(live, acts: pagingActs) { drv, ctrl in
          ctrl.textStyle.surface = surface
          try drv.drag(to: 120)
          let (loaded, anchor) = (log.take().contains("older"), try req(ctrl.readingAnchor()))
          live.state.isLoadingHistory = true
          try await drv.run()
          let stayedLoad = ctrl.isReading(anchor)
          _ = (live.prependPage(turns(4)), try await drv.run())
          let stayedPre = ctrl.isReading(anchor) && drv.offset > 400
          drv.win.run(for: TCtrl.prefetchDelay + 0.3)
          chk(loaded, stayedLoad, stayedPre, ctrl.isReading(anchor))
        }
      }
      for receivesPage in [true, false] {
        let (rowless, source) = (Live.rowless(hasMore: true), LRows(turns(24, from: 100)))
        rowless.state.isLoadingHistory = true
        try await withTable(rowless, rows: source, acts: pagingActs) { drv, ctrl in
          ctrl.textStyle.surface = .textKit
          try drv.drag(to: ctrl.minimumOffset)
          let clip = ctrl.clipView
          let midRow = ctrl.tableView.row(at: pos(1, clip.bounds.midY))
          try #require(midRow > 0 && midRow < ctrl.model.rows.count - 1)
          let id = ctrl.model.rows[midRow].id
          @MainActor func posY() throws -> CGFloat {
            let view = try req(
              ctrl.tableView.rowView(atRow: try ctrl.idx(id), makeIfNecessary: false))
            return view.frameIn(clip).minY - clip.bounds.midY
          }
          let orig = try posY()
          rowless.state.isLoadingHistory = false
          rowless.state.historyReads += 1
          try #require(await drv.win.waitUntil { ctrl.state?.isLoadingHistory == false })
          chk(abs(try posY() - orig) < 1)
          if receivesPage {
            source.prepend(turns(4))
            try #require(await drv.win.waitUntil { ctrl.model.index(of: "u0") != nil })
            chk(abs(try posY() - orig) < 1)
          }
        }
      }
      for dest in ReturningDestination.allCases {
        let (mount, focus, place) = (
          Val((shown: true, hidden: false)), TFocus(), TranscriptReadingPlace()
        )
        let live = Live.session(turns: 32)
        try await withTranscript(width: Self.width, height: Self.height) { base in
          let input = TableTranscriptHost(conversation: live, actions: .init())
          let ctxBase = base.setting(\.transcriptReadingPlace, place).setting(
            \.transcriptFocus, focus)
          return ObservedSlot {
            mount.value
          } apply: { vis, slot in
            guard vis.shown else {
              slot.content = nil
              return
            }
            let vals = ctxBase.setting(\.isTabContentHidden, vis.hidden)
            slot.mount({ input.makeView(in: vals) }, { input.update($0, in: vals) })
            slot.isHidden = vis.hidden
          }
        } run: { win in
          try await letOpeningEnd(win)
          let orig = try tableController(of: win)
          if dest != .end {
            _ = (orig.show("u20", at: .top), orig.move(to: orig.clipView.bounds.minY + 10))
          }
          let reading = try req(orig.readingAnchor())
          mount.value = (shown: dest == .linkedWhileKept, hidden: true)
          try await letTasksRun(win)
          if dest == .linked || dest == .linkedWhileKept {
            focus.focus("u30", in: live.state.header.id)
          }
          mount.value = (shown: true, hidden: false)
          _ = (await Task.yield(), win.settle(0.01))
          let reopened = try tableController(of: win)
          let baseOK = !reopened.needsFraming && (reopened === orig) == (dest == .linkedWhileKept)
          switch dest {
          case .history: chk(baseOK, reopened.isReading(reading), !reopened.follow.follows)
          case .end: chk(baseOK, reopened.isNearBottom, reopened.follow.follows)
          case .linked, .linkedWhileKept:
            let mid =
              reopened.clipView.bounds.minY + reopened.insets.top + reopened.visibleHeight / 2
            chk(baseOK, abs(reopened.rowRect(try reopened.idx("u30")).midY - mid) < 2)
          }
        }
      }
    }
    @Test func prewarmSelectionAndRefill() async throws {
      let source = LRows(turns(25, from: 100))
      try await withTable(Live.rowless(hasMore: true), rows: source) { drv, ctrl in
        ctrl.textStyle.surface = .textKit
        source.prepend(turns(100))
        try #require(await drv.win.waitUntil { ctrl.model.index(of: "u0") != nil })
        ctrl.jumpToLatest()
        let start = drv.offset
        for _ in 0..<40 {
          ctrl.isAdjusting = true
          ctrl.clipView.scroll(to: pos(0, max(ctrl.minimumOffset, ctrl.clipView.bounds.minY - 160)))
          ctrl.isAdjusting = false
          let center = pos(1, ctrl.clipView.bounds.midY)
          let row = ctrl.tableView.row(at: center)
          guard row >= 0 else { continue }
          let before = center.y - ctrl.rowRect(row).minY
          ctrl.prewarmFromViewport()
          try #require(abs(before - (ctrl.clipView.bounds.midY - ctrl.rowRect(row).minY)) < 1)
        }
        chk(start - drv.offset > 1_000)
      }
      let focConv = Live.session(turns: 24, hasMore: true)
      try await withTable(focConv, acts: pagingActs) { drv, ctrl in
        ctrl.textStyle.surface = .textKit
        _ = (try drv.drag(to: drv.maximumOffset * 0.5), drv.win.settle())
        let page = TranscriptTableChange(removed: 1..<1, inserted: 1..<5, changed: [])
        let isVis = { (view: NSView) in
          view.frameIn(ctrl.tableView).intersects(ctrl.clipView.bounds)
        }
        let txt = try req(
          drv.win.views(MessageTextKitView.self).first(where: isVis)
            ?? drv.win.views(MessageTextRasterView.self).first(where: isVis)?.activate().textView)
        let deferOK =
          ctrl.canDeferPrependViewport(page) && drv.win.focus(txt)
          && !ctrl.canDeferPrependViewport(page)
        txt.setSelectedRange(rng(0, 1))
        let anchor = try req(ctrl.readingAnchor())
        _ = (focConv.prependPage(turns(2, from: 4)), try await drv.run())
        chk(deferOK, ctrl.isReading(anchor), drv.win.responder === txt)
        chk(txt.selectedRange() == rng(0, 1))
      }
      _ = log.take()
      let refill = Live.session(turns: 60, hasMore: true)
      try await withTable(refill, acts: pagingActs) { drv, ctrl in
        try drv.drag(to: ctrl.minimumOffset + ctrl.clipView.bounds.height * 3)
        let (firstLoad, anchor) = (log.entries == ["older"], try req(ctrl.readingAnchor()))
        try await refill.finishLoad(drv.win, page: [usr("earlier", "Earlier")])
        let secondLoad = ctrl.isReading(anchor) && log.entries == ["older", "older"]
        _ = (try await refill.finishLoad(drv.win), ctrl.checkOlderHistory())
        chk(firstLoad, secondLoad, log.take() == ["older", "older"])
      }
    }
    @Test func linksDetachResizeAndTakeover() async throws {
      let (focus, linkConv, linkSrc) = (
        TFocus.linking(to: "u1"), Live.rowless(hasMore: true), LRows(turns(6, from: 10))
      )
      try await withTable(
        linkConv, rows: linkSrc, acts: pagingActs, env: ctx(\.transcriptFocus, focus)
      ) { drv, ctrl in
        let load1 = await drv.win.waitUntil { log.entries == ["older"] }
        try await linkSrc.readPage(turns(2, from: 4), of: linkConv, hasMore: true, on: drv.win)
        let load2 = await drv.win.waitUntil { log.entries == ["older", "older"] }
        try await linkSrc.readPage(turns(2), of: linkConv, hasMore: false, on: drv.win)
        let flashed = await drv.win.waitUntil { focus.flashedRowID == "u1" }
        chk(load1, load2, flashed, focus.messageID(in: TFix.header.id) == nil)
        chk(ctrl.rowRect(try ctrl.idx("u1")).intersects(ctrl.clipView.bounds))
      }
      let (srcA, srcB, ctrl) = (LRows([usr("first")]), LRows([usr("second")]), TCtrl())
      let (pacer, layout, rail, keys) = (
        TranscriptRowsPacer(interval: .zero), Memo(), RailM(), TranscriptTableKeys()
      )
      let updates = TranscriptTableUpdates(controller: ctrl)
      func inputs(_ id: String, _ src: LRows) -> TranscriptTableInputs {
        var state = conv([])
        state.header.id = id
        return .init(
          state: state, liveRows: src.reader, pacer: pacer, layout: layout, controller: ctrl,
          actions: .init(), rail: rail, keys: keys, isCLI: false)
      }
      await withWindow(NSView()) { win in
        _ = (updates.update(inputs("a", srcA), environment: Ctx()), srcA.prepend([usr("old-page")]))
        let next = inputs("b", srcB)
        updates.update(next, environment: Ctx())
        let switched = ctrl.model.index(of: "first") == nil && ctrl.model.index(of: "second") != nil
        srcB.prepend([usr("new-page")])
        let updated = await win.waitUntil {
          keys.hasUserMessages && rail.turns.map(\.id) == ["new-page", "second"]
        }
        _ = (next.setShown(false), srcB.prepend([usr("hidden-page")]))
        let hidOut = ctrl.model.index(of: "hidden-page") == nil
        next.setShown(true)
        let (shownIn, pub) = (ctrl.model.index(of: "hidden-page") != nil, pacer.published)
        _ = (updates.detach(), srcB.prepend([usr("after-detach")]))
        let pubGrew = await win.waitUntil { pacer.published > pub }
        chk(
          switched, updated, hidOut, shownIn, pubGrew, ctrl.model.index(of: "after-detach") == nil)
      }
      try await withTable(Live.of(turns(8))) { drv, _ in
        _ = (try await letOpeningEnd(drv.win), try drv.drag(to: drv.offset / 2))
        try await drv.run()
        let reading = try req(CommittedFrames(drv.win).settled.lineAtMiddle?.text)
        for nextW in [700, Self.width] as [CGFloat] {
          _ = (drv.win.resize(nextW, Self.height), try await drv.run(300))
          chk(try CommittedFrames(drv.win).settled.lineAtMiddle?.text == reading)
          chk(nextW != 700 || (drv.offset > 0 && drv.maximumOffset - drv.offset > 80))
        }
      }
      _ = log.take()
      let (takeSrc, takeConv) = (LRows(turns(30, from: 10)), Live.rowless(hasMore: true))
      try await withTable(takeConv, rows: takeSrc, acts: pagingActs) { drv, ctrl in
        let scroll = try req(drv.scrollView)
        ctrl.jumpToTop()
        let firstOlder = log.take() == ["older"]
        takeConv.state.isLoadingHistory = true
        _ = (try await drv.run(), drv.win.liveScroll(scroll, began: true))
        defer { drv.win.liveScroll(scroll, began: false) }
        drv.move(to: drv.offset - 60)
        let anchor = try req(ctrl.readingAnchor())
        takeSrc.prepend(turns(2, from: 4))
        takeConv.state.isLoadingHistory = false
        takeConv.state.historyReads += 1
        let arrived = await drv.win.waitUntil { ctrl.model.index(of: "u4") != nil }
        chk(firstOlder, arrived, !ctrl.position.seeksTop, ctrl.isReading(anchor))
      }
    }
    enum ReturningDestination: CaseIterable { case history, end, linked, linkedWhileKept }
    @Test func foldRecyclingAndDecisionVisibility() async throws {
      let foldRows = (0..<30).flatMap { turn -> [Row] in
        [
          usr("u\(turn)", "Question \(turn)"), tCall("c\(turn)", sum: "ls step-\(turn)"),
          tRes("o\(turn)", "c\(turn)"),
          ans(
            "a\(turn)", (0..<6).map { "Line \($0) of \(turn)" }.joined(separator: "\n\n"),
            "r\(turn)"),
        ]
      }
      try await withTable(Live.of(foldRows)) { drv, ctrl in
        let foldRow = try req(
          ctrl.model.rows.first {
            if case .segment(let ent) = $0.content, case .worked(_, _, let items, _) = ent.segment {
              items.first?.id.contains("c29") == true
            } else {
              false
            }
          })
        let foldIdx = try ctrl.idx(foldRow.id)
        let closedH = ctrl.rowH(foldIdx)
        let rect = ctrl.tableView.convert(ctrl.rowRect(foldIdx), to: drv.win.host)
        _ = (try drv.win.click(pos(rect.minX + 100, rect.minY + 20)), try await drv.run())
        let (openH, openedCell) = (ctrl.rowH(foldIdx), try req(ctrl.realizedCell(at: foldIdx)))
        (ctrl.pool.parkedLimit, ctrl.pool.spareLimit) = (0, 1)
        _ = (
          drv.move(to: ctrl.minimumOffset), drv.win.run(for: 0.2), ctrl.show(foldRow.id, at: .top)
        )
        try await drv.run()
        let recycled = try req(ctrl.realizedCell(at: foldIdx))
        chk(openH > closedH + 20, recycled !== openedCell, abs(recycled.idealHeight - openH) < 1)
      }
      let approval = DecisionCard(
        id: "card", carryingSessionId: TFix.header.id, title: "Apply?", detail: "Do it",
        kind: .approval)
      var appState = conv(turns(6))
      appState.decisions = [approval]
      let surfaces = DecisionSurfaces()
      try await withTable(Live(appState), env: ctx(\.decisionSurfaces, surfaces)) { drv, ctrl in
        try await letOpeningEnd(drv.win)
        let visOn =
          drv.isAtEnd && surfaces.visibility.onScreen == ["card"]
          && surfaces.visibility.approvable == ["card"]
        _ = (try drv.drag(to: ctrl.minimumOffset), try await drv.run())
        chk(visOn, surfaces.visibility.onScreen.isEmpty, surfaces.visibility.approvable.isEmpty)
      }
      let edgeConv = Live.of([usr("u", "Question"), ans("a", "Answer")])
      try await withTable(edgeConv, acts: pagingActs) { drv, _ in
        try await drv.win.drive(
          .not("Load earlier messages"),
          .run { (edgeConv.state.hasMoreHistory, edgeConv.state.decisions) = (true, [approval]) },
          .run(), .has("Load earlier messages", "Apply?"))
      }
      var termState = Conv(header: TFix.header, terminal: .ready)
      termState.decisions = [approval]
      try await withTranscript(width: Self.width, height: 600) { base in
        ConversationScreen(
          state: termState, composer: .init(), draft: .init(.constant("")),
          showsInspector: .constant(false), mode: .constant(.terminal), actions: .init(),
          composerActions: .init(send: {})
        ) { _ in lbl("the terminal surface") }.makeView(in: base)
      } run: { win in
        try await win.drive(
          .sees("the terminal surface"), .exp(win.views(NSTextView.self).isEmpty), .has("Apply?"))
      }
    }
    @Test func inlineFormTabAndReadingPosition() async throws {
      let assistive = TCell.assistive
      defer { TCell.assistive = assistive }
      TCell.assistive.keyboardNavigates = { false }
      let form = DecisionCard(
        id: "form", carryingSessionId: TFix.header.id, title: "Name it", detail: "",
        kind: .form(fields: [.init(key: "title", title: "Title", kind: .text, required: false)]))
      var (formState, formActs) = (conv(turns(3, from: 10)), Acts())
      formState.decisions = [form]
      formActs.respond = { _, _ in Issue.record("Typing submitted the form") }
      try await withTable(Live(formState), acts: formActs, env: ctx(\.decisionSurfaces, .init())) {
        drv, ctrl in
        let win = drv.win
        try await letOpeningEnd(win)
        let cardCell = try req(ctrl.realizedCell(at: ctrl.model.rows.count - 1))
        let outside = NSTextField(frame: box(2, 468, 70, 26))
        _ = (win.host.addSubview(outside), win.activeWindow.recalculateKeyViewLoop(), win.settle())
        try #require(win.activeWindow.makeFirstResponder(outside))
        try win.pressTab()
        let editor = try req(win.activeWindow.firstResponder as? NSTextView)
        try #require(editor.isDescendant(of: cardCell))
        try await win.drive(
          .type("a"), .wait, .run { drv.move(to: drv.offset - 8) }, .wait, .type("b"), .wait,
          .exp(editor.string == "ab" && win.activeWindow.firstResponder === editor),
          .key(48, "\u{19}", .shift),
          .exp(win.activeWindow.firstResponder as? NSView === outside.currentEditor()),
          .act { try $0.pressTab() },
          .exp(win.activeWindow.firstResponder as? NSView === editor && editor.string == "ab"))
      }
      let position = TranscriptReadingPosition()
      (position.topBeforePage, position.seeksTop) = ("row-9", true)
      let firstPos =
        position.pageEnded(sourceTop: "row-5", hasMore: true) == .readNext
        && position.pageEnded(sourceTop: "row-5", hasMore: false) == .arrive
      position.endSeekingTop()
      position.seeksTop = true
      chk(firstPos, position.pageEnded(sourceTop: "row-9", hasMore: true) == .arrive)
    }
    @Test func historyJumpLinksAndFind() async throws {
      let live = Live.of(turns(6, from: 10), hasMore: true)
      try await withTable(live, acts: pagingActs) { drv, _ in
        let win = drv.win
        _ = (drv.move(to: 0), try win.expectShows("Load earlier messages"))
        let loadBtn = try req(
          win.controlFrames.first { $0.width > 28 && $0.width < 400 && $0.minY < 100 })
        _ = (log.take(), try win.click(loadBtn.center))
        try await win.drive(
          log.got(["older"]), .run { live.state.isLoadingHistory = true }, .run(),
          .has("Loading earlier messages\u{2026}"), .run { live.prependPage(turns(3)) }, .run(),
          .til(drv.offset > 200), .has("Question 10"),
          .act { scr in
            drv.move(to: drv.offset - 50)
            let nav = try scr.first(MacTranscriptNavigation.Buttons.self)
            try nav.hoveredByPointer(true, at: pos(nav.bounds.midX, 40))
            await scr.settleTasks(limit: .milliseconds(100))
            try scr.click(pos(Self.width / 2, 22))
          }, log.got(["older"]),
          .act { try await live.finishLoad($0, page: turns(1, from: 1), clearMore: true) },
          .til(drv.offset < 30))
      }
      let (emptyFocus, empty) = (TFocus.linking(to: "u10"), Live.of([]))
      try await withTable(empty, env: ctx(\.transcriptFocus, emptyFocus)) { drv, _ in
        _ = (try await Task.sleep(for: .milliseconds(250)), try await drv.run())
        let kept = emptyFocus.messageID(in: TFix.header.id) == "u10"
        empty.append(contentsOf: turns(1, from: 10))
        let flashed = await drv.win.waitUntil { emptyFocus.flashedRowID == "u10" }
        chk(kept, flashed)
      }
      let (goneFocus, goneConv) = (TFocus.linking(to: "gone"), Live.rowless(hasMore: true))
      try await withTable(
        goneConv, rows: LRows(turns(6, from: 10)), acts: pagingActs,
        env: ctx(\.transcriptFocus, goneFocus)
      ) { drv, _ in
        let loaded = await drv.win.waitUntil { log.entries == ["older"] }
        try await goneConv.finishLoad(drv.win)
        let cleared = await drv.win.waitUntil { goneFocus.messageID(in: TFix.header.id) == nil }
        chk(loaded, cleared, goneFocus.flashedRowID == nil, log.take() == ["older"])
      }
      let (findFocus, find, src) = (TFocus(), TranscriptFind(), LRows([usr("recent", "a match")]))
      (find.query, _) = ("match", find.show())
      try await withTranscript(width: Self.width, height: 80) {
        TranscriptFindBar(
          find: find, state: Live.rowless(hasMore: true).state, liveRows: src.reader,
          loadOlder: pagingActs.loadOlder
        ).makeView(in: $0.setting(\.transcriptFocus, findFocus))
      } run: { win in
        let fld = try win.firstSearch()
        try await win.drive(
          .evn { fld.currentEditor() === $0.responder },
          .til(find.selected == "recent" && log.entries == ["older"]),
          .run { src.prepend([ans("older", "another match")]) },
          .til(find.matches == ["older", "recent"]), .exp(find.selected == "recent"),
          .run { find.step(forward: false) },
          .til(findFocus.messageID(in: TFix.header.id) == "older"))
      }
    }
  }
  @Suite("Quoting, cross-message selection and context menus", .serialized) @MainActor
  struct TranscriptSelectionAndLinksTests {
    private func editor(_ word: String, in win: Win) throws -> MessageTextKitView {
      if let view = MFix.contentViews(in: win).first(where: { $0.textView.string.contains(word) }) {
        return view.textView
      }
      return try req(
        win.views(MessageTextRasterView.self).first { $0.document.text.string.contains(word) }
      ).activate().textView
    }
    fileprivate func point(at off: Int, in view: MessageTextKitView) throws -> CGPoint {
      let seg = try req(SelectionWatcher.WatcherView.containerBounds(of: rng(off, 1), in: view))
      let ins = view.textContainerOrigin
      return view.convert(pos(seg.minX + ins.x + 0.1, seg.midY + ins.y), to: nil)
    }
    private func drag(from start: CGPoint, to end: CGPoint, in win: Win) throws {
      win.window.makeKey()
      NSApp.postEvent(try win.mouseEvent(.leftMouseUp, location: end), atStart: true)
      NSApp.postEvent(try win.mouseEvent(.leftMouseDragged, location: end), atStart: true)
      win.window.sendEvent(try win.mouseEvent(.leftMouseDown, location: start))
    }
    private func withConv(
      _ live: Live, _ acts: Acts, _ width: CGFloat, _ height: CGFloat,
      _ body: (Win) async throws -> Void
    ) async throws {
      try await withTable(live, width: width, height: height, acts: acts) { drv, _ in
        _ = (try await letOpeningEnd(drv.win), try await body(drv.win))
      }
    }
    @Test func crossMessagesBlocksAndCancellation() async throws {
      for width in [430, 900] {
        let log = HostLog()
        var acts = Acts()
        (acts.replyWithSelection, acts.askInSideChat) = (log.tap("reply"), log.tap("ask"))
        let live = Live.of([usr("first", "Before α here"), ans("last", "After Ω tail")])
        try await withConv(live, acts, CGFloat(width), 550) { win in
          let (first, last, rev) = (
            try editor("Before", in: win), try editor("After", in: win), width == 430
          )
          try drag(
            from: try point(at: 7, in: rev ? last : first),
            to: try point(at: 7, in: rev ? first : last), in: win)
          try await letTasksRun(win)
          let (origin, exp) = (rev ? last : first, "α here\nAfter Ω")
          let copiedOK =
            win.responder === origin && origin.tryToPerform(#selector(NSText.copy(_:)), with: nil)
            && copiedText() == exp
          try await win.tap(
            try req(win.visibleTranscriptButton(rev ? "selection-side-chat" : "selection-reply")))
          chk(copiedOK, log.entries == [(rev ? "ask " : "reply ") + exp])
          chk(first.selectedRange().length == 0, last.selectedRange().length == 0)
        }
      }
      let wide = rep("wide", 35)
      let folded = Row(
        id: "folded", role: .user, text: "Shown preview\nPrivate", originSessionId: "peer")
      var blkActs = Acts()
      blkActs.replyWithSelection = { _ in }
      let blkConv = Live.of([
        usr("start", "Header first"), folded,
        ans("body", "| Label | Description |\n|---|---|\n| Item | \(wide) |\n\nLast phrase"),
      ])
      try await withConv(blkConv, blkActs, 440, 700) { win in
        _ = (TDrv(screen: win).move(to: 0), try await letTasksRun(win))
        let (firstEd, lastEd) = (try editor("Header", in: win), try editor("Last phrase", in: win))
        try drag(from: point(at: 7, in: firstEd), to: point(at: 4, in: lastEd), in: win)
        try await letTasksRun(win)
        chk(
          firstEd.dragSelection?.text
            == "first\nShown preview\nLabel\tDescription\nItem\t\(wide)\nLast")
        firstEd.dragSelection?.clear()
      }
      try await withTranscript(width: 700, height: 260) { base in
        let stack = NativeStack(.horizontal, alignment: .fill)
        for txt in ["First pane here", "Second pane there"] {
          stack.append(
            TranscriptView(
              state: conv([ans("row", txt)]), actions: blkActs, scrollToLatestRequest: 0
            ).makeView(in: base), share: 1)
        }
        return stack
      } run: { panes in
        try await letOpeningEnd(panes)
        let (pane1, pane2) = (try editor("First", in: panes), try editor("Second", in: panes))
        try drag(from: point(at: 3, in: pane1), to: point(at: 5, in: pane2), in: panes)
        chk(pane1.dragSelection == nil, pane2.selectedRange().length == 0)
      }
      let swConv = Live.of([ans("a", "Original row"), ans("b", "Last row")])
      try await withConv(swConv, blkActs, 450, 360) { win in
        let origEd = try editor("Original", in: win)
        let anchorPt = try point(at: 3, in: origEd)
        let hist = try req(
          TranscriptQuoteHistory(
            controller: try tableController(of: win), origin: origEd, anchor: 3))
        hist.rememberViewport()
        try await swConv.sync(win) {
          $0.header = SessionHeader(id: "another-session", title: "Another")
        }
        chk(hist.needsVisibleOwner, hist.visibleEnd(at: anchorPt) == nil)
      }
    }
    @Test func scrollToQuoteSelectionAndContextMenu() async throws {
      let msgs = (0..<45).map { "Message \($0), drag this example text" }
      let live = Live.of(msgs.enumerated().map { ans("a\($0.offset)", $0.element) })
      let log = HostLog()
      var acts = Acts()
      acts.replyWithSelection = { log.add($0) }
      for down in [false, true] {
        try await withConv(live, acts, down ? 900 : 430, 310) { win in
          let drv = TDrv(screen: win)
          let scroll = try req(drv.scrollView)
          _ = (try drv.drag(to: drv.maximumOffset / 2), try await drv.run())
          let gest = ScrollQuoteGesture(screen: win, clip: scroll.contentView, down: down)
          let first = try req(gest.centerEditor())
          let (start, before) = (try req(msgs.firstIndex(of: first.string)), drv.offset)
          _ = (try gest.run(from: point(at: 4, in: first)), try await drv.run())
          let end = try req(msgs.firstIndex(of: gest.finalText))
          try #require(
            (down ? drv.offset - before : before - drv.offset) > scroll.contentView.bounds.height
              && (down ? end > start + 1 : start > end + 1))
          let (low, high) = (min(start, end), max(start, end))
          let exp =
            ([String(msgs[low].dropFirst(down ? 4 : 7))] + msgs[(low + 1)..<high] + [
              String(msgs[high].prefix(down ? 7 : 4))
            ]).joined(separator: "\n")
          let sel = try req(win.responder as? MessageTextKitView)
          let copiedOK =
            gest.highlightedMultipleRows && sel.tryToPerform(#selector(NSText.copy(_:)), with: nil)
            && copiedText() == exp
          try await win.tap(try req(win.visibleTranscriptButton("selection-reply")))
          chk(copiedOK, log.take() == [exp.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
      }
      func announce(_ win: Win) async throws {
        NSApp.sendEvent(
          try req(
            NSEvent.keyEvent(
              with: .keyUp, location: .zero, modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: win.window.windowNumber, context: nil, characters: "",
              charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0)))
        try await letTasksRun(win)
      }
      let slot = ViewSlot(NSView())
      try await withTranscript(width: 520, height: 400) { base in
        let (host, popup) = (NativeLayoutView(frame: .zero), TranscriptSelectionPopup(frame: .zero))
        let body = MessageMarkdown(
          text:
            "Characteristically deliberate paragraphs.\n\n- first\n- [x] second\n\n```swift\nlet a = 1\n```"
        ).makeView(in: base)
        host.addSubview(
          NativeScrollPane(
            content: NativeStack(
              .vertical, insets: .init(top: 60, leading: 40, trailing: 40), views: [body])))
        var vals = base
        vals.conversationActions.replyWithSelection = { log.add($0) }
        _ = (popup.apply(vals, feed: TranscriptScrollFeed()), host.addSubview(popup))
        return also({ slot.content = host }, slot)
      } run: { win in
        _ = (win.focus(nil), win.settle())
        let txt = try req(MFix.contentViews(in: win).first).textView
        let word = try req(SelectionWatcher.WatcherView.containerBounds(of: rng(0, 5), in: txt))
        let exp = "Characteristically deliberate paragraphs.\nfirst\nsecond\nlet a = 1"
        try await win.drive(
          .act { try $0.click(txt.convert(word.center, to: $0.host), clickCount: 2) },
          .act { try await announce($0) }, .exp(win.responder === txt), .has("Reply"), .ctl(0),
          .run(), .not("Reply"),
          .exp(log.entries == ["Characteristically"] && txt.selectedRange().length == 0),
          .act { _ = ($0.focus(txt), txt.setSelectedRange(rng(0, txt.string.utf16.count))) },
          .act { try await announce($0) },
          .exp(
            txt.writeSelection(to: Side.pasteboard, types: txt.writablePasteboardTypes)
              && copiedText() == exp && Side.pasteboard.data(forType: .rtf) == nil), .ctl(0),
          .exp(log.last == exp), .resz(600, 300),
          .act {
            slot.show(
              MessageRowView(row: ans("a1", "Some words to right click."), decoration: .init())
                .makeView(in: .init()), on: $0)
          })
        let rowTxt = try req(MFix.contentViews(in: win).first).textView
        let clickPt = rowTxt.convert(pos(12, 8), to: win.host)
        let rowMenu = try req(win.contextMenu(at: clickPt))
        _ = (win.focus(rowTxt), rowTxt.setSelectedRange(rng(0, 4)))
        let txtTitles = try req(win.contextMenu(at: clickPt)).items.map(\.title)
        chk(rowMenu.items.map(\.title).contains("Copy Message ID"), txtTitles.contains("Copy"))
        chk(!txtTitles.contains("Copy Message ID"))
      }
    }
  }
  @MainActor private final class ScrollQuoteGesture {
    let screen: Win
    let clip: NSClipView
    let down: Bool
    var (ticks, finalText, highlightedMultipleRows) = (0, "", false)
    init(screen: Win, clip: NSClipView, down: Bool) {
      (self.screen, self.clip, self.down) = (screen, clip, down)
    }
    func centerEditor() -> MessageTextKitView? {
      let viewRect = clip.frameIn()
      return screen.views(MessageTextRasterView.self).filter {
        viewRect.contains($0.convert(pos(10, 8), to: nil))
      }.min { abs($0.frameIn().midY - viewRect.midY) < abs($1.frameIn().midY - viewRect.midY) }?
      .activate().textView
    }
    func run(from start: CGPoint) throws {
      let viewRect = clip.frameIn()
      let edge = pos(start.x + 30, down ? viewRect.minY - viewRect.height * 2 : viewRect.maxY + 65)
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
      if MFix.contentViews(in: screen).map(\.textView).count(where: {
        $0.selectedRange().length > 0
      }) > 1 {
        highlightedMultipleRows = true
      }
      guard ticks >= 50 else {
        if let evt = try? screen.mouseEvent(.leftMouseDragged, location: edge) {
          NSApp.postEvent(evt, atStart: true)
        }
        return
      }
      var dest = edge
      if let last = centerEditor(),
        let end = try? TranscriptSelectionAndLinksTests().point(at: 7, in: last)
      {
        (dest, finalText) = (end, last.string)
      }
      if let evt = try? screen.mouseEvent(.leftMouseUp, location: dest) {
        NSApp.postEvent(evt, atStart: true)
      }
    }
  }
#endif
