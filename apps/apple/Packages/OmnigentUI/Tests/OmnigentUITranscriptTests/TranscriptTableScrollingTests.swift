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
    @Test func streamingStayPutAndInPlaceEdits() async throws {
      let live = Live.session(turns: 20)
      try await withTable(live) { drv, ctrl in
        let startEnd = drv.isAtEnd && ctrl.follow.follows
        try drv.drag(to: drv.offset - 600)
        let (anchor, offset, unfollowed) = (
          try req(ctrl.readingAnchor()), drv.offset, !ctrl.follow.follows
        )
        live.stream("streamed", "A reply\n\nwith\n\nseveral\n\nparagraphs")
        _ = (try await drv.run(), live.append(TFix.user("u-next", "And then?")), try await drv.run())
        let stayedOK =
          abs(drv.offset - offset) < 1 && ctrl.isReading(anchor) && ctrl.follow.pill.isShown
        _ = (ctrl.jumpToLatest(), try await drv.run())
        chk(startEnd, unfollowed, stayedOK, drv.isAtEnd, ctrl.follow.follows)
        var reply = "First"
        for step in 0..<3 {
          reply += "\n\nParagraph \(step) growing."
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
        try await editConv.sync(drv.win) { $0.rows[raw].text += "\n\nA correction" }
        chk(
          anchor.id == "a18", ctrl.isReading(anchor),
          cell.message?.markdown.contains("A correction") == true)
      }
    }
    @Test func pagingAnchorReopenSelectionAndRefill() async throws {
      let live = Live.session(hasMore: true)
      try await withTable(live, acts: pagingActs) { drv, ctrl in
        ctrl.textStyle.surface = .textKit
        try drv.drag(to: 120)
        let (loaded, anchor) = (log.take().contains("older"), try req(ctrl.readingAnchor()))
        live.state.isLoadingHistory = true
        try await drv.run()
        let stayedLoad = ctrl.isReading(anchor)
        _ = (live.prependPage(TFix.turns(4)), try await drv.run())
        chk(loaded, stayedLoad, ctrl.isReading(anchor), drv.offset > 400)
      }
      let (rowless, source) = (Live.rowless(hasMore: true), LRows(TFix.turns(20, startingAt: 100)))
      rowless.state.isLoadingHistory = true
      try await withTable(rowless, rows: source, acts: pagingActs) { drv, ctrl in
        ctrl.textStyle.surface = .textKit
        try drv.drag(to: ctrl.minimumOffset)
        let anchor = try req(ctrl.readingAnchor())
        (rowless.state.isLoadingHistory, rowless.state.historyReads) = (false, 1)
        try #require(await drv.win.waitUntil { ctrl.state?.isLoadingHistory == false })
        source.prepend(TFix.turns(4))
        try #require(await drv.win.waitUntil { ctrl.model.index(of: "u0") != nil })
        chk(ctrl.isReading(anchor))
      }
      for dest in ReturningDestination.allCases {
        let (mount, focus, place) = (Val(true), TFocus(), TranscriptReadingPlace())
        let reopenLive = Live.session(turns: 24)
        try await withTranscript(width: Self.width, height: Self.height) { base in
          let input = TableTranscriptHost(conversation: reopenLive, actions: .init())
          let ctxBase = base.setting(\.transcriptReadingPlace, place).setting(
            \.transcriptFocus, focus)
          return ObservedSlot {
            mount.value
          } apply: { shown, slot in
            if shown {
              slot.mount({ input.makeView(in: ctxBase) }, { input.update($0, in: ctxBase) })
            } else {
              slot.content = nil
            }
          }
        } run: { win in
          try await letOpeningEnd(win)
          let orig = try tableController(of: win)
          if dest != .end {
            _ = (orig.show("u20", at: .top), orig.move(to: orig.clipView.bounds.minY + 10))
          }
          let reading = try req(orig.readingAnchor())
          mount.value = false
          try await letTasksRun(win)
          if dest == .linked { focus.focus("u30", in: reopenLive.state.header.id) }
          mount.value = true
          _ = (await Task.yield(), win.settle(0.01))
          let reopened = try tableController(of: win)
          switch dest {
          case .history: chk(reopened.isReading(reading), !reopened.follow.follows)
          case .end: chk(reopened.isNearBottom, reopened.follow.follows)
          case .linked:
            chk(reopened.rowRect(try reopened.idx("u30")).intersects(reopened.clipView.bounds))
          }
        }
      }
      let focConv = Live.session(turns: 20, hasMore: true)
      try await withTable(focConv, acts: pagingActs) { drv, ctrl in
        ctrl.textStyle.surface = .textKit
        _ = (try drv.drag(to: drv.maximumOffset * 0.5), drv.win.settle())
        let txt = try req(
          drv.win.views(MessageTextKitView.self).first {
            $0.frameIn(ctrl.tableView).intersects(ctrl.clipView.bounds)
          })
        _ = (drv.win.focus(txt), txt.setSelectedRange(rng(0, 1)))
        let anchor = try req(ctrl.readingAnchor())
        _ = (focConv.prependPage(TFix.turns(2, startingAt: 4)), try await drv.run())
        chk(ctrl.isReading(anchor), drv.win.responder === txt, txt.selectedRange() == rng(0, 1))
      }
      _ = log.take()
      let refill = Live.session(turns: 40, hasMore: true)
      try await withTable(refill, acts: pagingActs) { drv, ctrl in
        try drv.drag(to: ctrl.minimumOffset + ctrl.clipView.bounds.height * 3)
        let (firstLoad, anchor) = (log.entries == ["older"], try req(ctrl.readingAnchor()))
        try await refill.finishLoad(drv.win, page: [TFix.user("earlier", "Earlier")])
        chk(firstLoad, ctrl.isReading(anchor), log.take() == ["older", "older"])
      }
    }
    @Test func linksUpdatesTakeoverAndFind() async throws {
      let (focus, linkConv, linkSrc) = (
        TFocus.linking(to: "u1"), Live.rowless(hasMore: true), LRows(TFix.turns(6, startingAt: 10))
      )
      try await withTable(
        linkConv, rows: linkSrc, acts: pagingActs, env: ctx(\.transcriptFocus, focus)
      ) { drv, ctrl in
        let load1 = await drv.win.waitUntil { log.entries == ["older"] }
        try await linkSrc.readPage(TFix.turns(2), of: linkConv, hasMore: false, on: drv.win)
        let flashed = await drv.win.waitUntil { focus.flashedRowID == "u1" }
        chk(
          load1, flashed, focus.messageID(in: TFix.header.id) == nil,
          ctrl.rowRect(try ctrl.idx("u1")).intersects(ctrl.clipView.bounds))
      }
      let (srcA, srcB, ctrl) = (LRows([TFix.user("first")]), LRows([TFix.user("second")]), TCtrl())
      let (pacer, layout, rail, keys) = (
        TranscriptRowsPacer(interval: .zero), Memo(), RailM(), TranscriptTableKeys()
      )
      let updates = TranscriptTableUpdates(controller: ctrl)
      func inputs(_ id: String, _ src: LRows) -> TranscriptTableInputs {
        var state = TFix.conv([])
        state.header.id = id
        return .init(
          state: state, liveRows: src.reader, pacer: pacer, layout: layout, controller: ctrl,
          actions: .init(), rail: rail, keys: keys, isCLI: false)
      }
      await withWindow(NSView()) { win in
        _ = (updates.update(inputs("a", srcA), environment: Ctx()), srcA.prepend([TFix.user("old-page")]))
        let next = inputs("b", srcB)
        updates.update(next, environment: Ctx())
        let switched = ctrl.model.index(of: "first") == nil && ctrl.model.index(of: "second") != nil
        srcB.prepend([TFix.user("new-page")])
        let updated = await win.waitUntil {
          keys.hasUserMessages && rail.turns.map(\.id) == ["new-page", "second"]
        }
        _ = (next.setShown(false), srcB.prepend([TFix.user("hidden-page")]))
        let hidOut = ctrl.model.index(of: "hidden-page") == nil
        next.setShown(true)
        let (shownIn, pub) = (ctrl.model.index(of: "hidden-page") != nil, pacer.published)
        _ = (updates.detach(), srcB.prepend([TFix.user("after-detach")]))
        let pubGrew = await win.waitUntil { pacer.published > pub }
        chk(
          switched, updated, hidOut, shownIn, pubGrew, ctrl.model.index(of: "after-detach") == nil)
      }
      _ = log.take()
      let (takeSrc, takeConv) = (LRows(TFix.turns(20, startingAt: 10)), Live.rowless(hasMore: true))
      try await withTable(takeConv, rows: takeSrc, acts: pagingActs) { drv, ctrl in
        let scroll = try req(drv.scrollView)
        ctrl.jumpToTop()
        let firstOlder = log.take() == ["older"]
        takeConv.state.isLoadingHistory = true
        _ = (try await drv.run(), drv.win.liveScroll(scroll, began: true))
        defer { drv.win.liveScroll(scroll, began: false) }
        drv.move(to: drv.offset - 60)
        let anchor = try req(ctrl.readingAnchor())
        takeSrc.prepend(TFix.turns(2, startingAt: 4))
        (takeConv.state.isLoadingHistory, takeConv.state.historyReads) = (false, 1)
        let arrived = await drv.win.waitUntil { ctrl.model.index(of: "u4") != nil }
        chk(firstOlder, arrived, !ctrl.position.seeksTop, ctrl.isReading(anchor))
      }
      let (findFocus, find, src) = (TFocus(), TranscriptFind(), LRows([TFix.user("recent", "a match")]))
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
          .run { src.prepend([TFix.answer("older", "another match")]) },
          .til(find.matches == ["older", "recent"]), .run { find.step(forward: false) },
          .til(findFocus.messageID(in: TFix.header.id) == "older"))
      }
    }
    enum ReturningDestination: CaseIterable { case history, end, linked }
    @Test func foldRecyclingDecisionsFormsAndHistory() async throws {
      let foldRows = (0..<24).flatMap { turn -> [Row] in
        [
          TFix.user("u\(turn)", "Question \(turn)"), TFix.toolCall("c\(turn)", summary: "ls step-\(turn)"),
          TFix.toolResult("o\(turn)", callID: "c\(turn)"), TFix.answer("a\(turn)", rep("Line of \(turn)\n\n", 5), responseID: "r\(turn)"),
        ]
      }
      try await withTable(Live.of(foldRows)) { drv, ctrl in
        let foldRow = try req(
          ctrl.model.rows.first {
            if case .segment(let ent) = $0.content, case .worked(_, _, let items, _) = ent.segment {
              items.first?.id.contains("c23") == true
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
      var appState = TFix.conv(TFix.turns(6))
      appState.decisions = [approval]
      let surfaces = DecisionSurfaces()
      try await withTable(Live(appState), env: ctx(\.decisionSurfaces, surfaces)) { drv, ctrl in
        try await letOpeningEnd(drv.win)
        let visOn = drv.isAtEnd && surfaces.visibility.onScreen == ["card"]
        _ = (try drv.drag(to: ctrl.minimumOffset), try await drv.run())
        chk(visOn, surfaces.visibility.onScreen.isEmpty)
      }
      let assistive = TCell.assistive
      defer { TCell.assistive = assistive }
      TCell.assistive.keyboardNavigates = { false }
      let form = DecisionCard(
        id: "form", carryingSessionId: TFix.header.id, title: "Name it", detail: "",
        kind: .form(fields: [.init(key: "title", title: "Title", kind: .text, required: false)]))
      var (formState, formActs) = (TFix.conv(TFix.turns(2, startingAt: 10)), Acts())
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
          .exp(editor.string == "ab" && win.activeWindow.firstResponder === editor))
      }
      let live = Live.of(TFix.turns(4, startingAt: 10), hasMore: true)
      try await withTable(live, acts: pagingActs) { drv, _ in
        let win = drv.win
        _ = (drv.move(to: 0), try win.expectShows("Load earlier messages"))
        let loadBtn = try req(
          win.controlFrames.first { $0.width > 28 && $0.width < 400 && $0.minY < 100 })
        _ = (log.take(), try win.click(loadBtn.center))
        try await win.drive(
          log.got(["older"]), .run { live.prependPage(TFix.turns(3)) }, .run(), .til(drv.offset > 200),
          .has("Question 10"))
      }
      let position = TranscriptReadingPosition()
      (position.topBeforePage, position.seeksTop) = ("row-9", true)
      chk(
        position.pageEnded(sourceTop: "row-5", hasMore: true) == .readNext,
        position.pageEnded(sourceTop: "row-5", hasMore: false) == .arrive)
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
    private func point(at off: Int, in view: MessageTextKitView) throws -> CGPoint {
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
    @Test func crossMessagesBlocksPopupAndContextMenu() async throws {
      let log = HostLog()
      var acts = Acts()
      acts.replyWithSelection = log.tap("reply")
      let live = Live.of([TFix.user("first", "Before α here"), TFix.answer("last", "After Ω tail")])
      try await withConv(live, acts, 900, 550) { win in
        let (first, last) = (try editor("Before", in: win), try editor("After", in: win))
        try drag(from: point(at: 7, in: first), to: point(at: 7, in: last), in: win)
        try await letTasksRun(win)
        let exp = "α here\nAfter Ω"
        let copiedOK =
          win.responder === first && first.tryToPerform(#selector(NSText.copy(_:)), with: nil)
          && copiedText() == exp
        try await win.tap(try req(win.visibleTranscriptButton("selection-reply")))
        chk(copiedOK, log.take() == ["reply " + exp], first.selectedRange().length == 0)
      }
      let folded = Row(
        id: "folded", role: .user, text: "Shown preview\nPrivate", originSessionId: "peer")
      let blkConv = Live.of([
        TFix.user("start", "Header first"), folded,
        TFix.answer("body", "| Label | Val |\n|---|---|\n| Item | A |\n\nLast phrase"),
      ])
      try await withConv(blkConv, acts, 440, 700) { win in
        _ = (TDrv(screen: win).move(to: 0), try await letTasksRun(win))
        let (firstEd, lastEd) = (try editor("Header", in: win), try editor("Last phrase", in: win))
        try drag(from: point(at: 7, in: firstEd), to: point(at: 4, in: lastEd), in: win)
        try await letTasksRun(win)
        chk(firstEd.dragSelection?.text == "first\nShown preview\nLabel\tVal\nItem\tA\nLast")
        firstEd.dragSelection?.clear()
      }
      try await withTranscript(width: 700, height: 260) { base in
        let stack = NativeStack(.horizontal, alignment: .fill)
        for txt in ["First pane here", "Second pane there"] {
          stack.append(
            TranscriptView(
              state: TFix.conv([TFix.answer("row", txt)]), actions: acts, scrollToLatestRequest: 0
            ).makeView(in: base), share: 1)
        }
        return stack
      } run: { panes in
        try await letOpeningEnd(panes)
        let (pane1, pane2) = (try editor("First", in: panes), try editor("Second", in: panes))
        try drag(from: point(at: 3, in: pane1), to: point(at: 5, in: pane2), in: panes)
        chk(pane1.dragSelection == nil, pane2.selectedRange().length == 0)
      }
      let slot = ViewSlot(NSView())
      try await withTranscript(width: 520, height: 400) { base in
        let (host, popup) = (NativeLayoutView(frame: .zero), TranscriptSelectionPopup(frame: .zero))
        let body = MessageMarkdown(
          text: "Characteristically deliberate.\n\n- [x] second\n\n```swift\nlet a = 1\n```"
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
        let exp = "Characteristically deliberate.\nsecond\nlet a = 1"
        try await win.drive(
          .act { try $0.click(txt.convert(word.center, to: $0.host), clickCount: 2) },
          .act {
            NSApp.sendEvent(
              try req(
                NSEvent.keyEvent(
                  with: .keyUp, location: .zero, modifierFlags: [],
                  timestamp: ProcessInfo.processInfo.systemUptime,
                  windowNumber: $0.window.windowNumber, context: nil, characters: "",
                  charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0)))
            try await letTasksRun($0)
          }, .has("Reply"), .ctl(0), .run(), .not("Reply"),
          .exp(log.take() == ["Characteristically"] && txt.selectedRange().length == 0),
          .act {
            _ = ($0.focus(txt), txt.setSelectedRange(rng(0, txt.string.utf16.count)))
            chk(
              txt.writeSelection(to: Side.pasteboard, types: txt.writablePasteboardTypes),
              copiedText() == exp, Side.pasteboard.data(forType: .rtf) == nil)
            slot.show(
              MessageRowView(row: TFix.answer("a1", "Some words to right click."), decoration: .init())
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
#endif
