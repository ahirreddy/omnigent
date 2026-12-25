#if os(iOS)
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension UIControl { func tap() { sendActions(for: .primaryActionTriggered) } }

  @MainActor @Observable final class CollectionSurroundings {
    var locale: Locale = .current
    var dock: CGFloat = 80
    var typeSize: InterfaceTextSize = .large
    var layoutWidth: LayoutWidth = .compact
    var appearance = TranscriptAppearance()
    var voiceOver = false
    let focus = TFocus()
  }

  final class CollectionHost: UIViewController {
    private let obs = NativeObservation()
    init(live: Live, env: CollectionSurroundings, acts: Acts, base: Ctx = .init()) {
      super.init(nibName: nil, bundle: nil)
      let list = TableTranscriptView(frame: .zero)
      view = list
      obs.start {
        var vals = base
        (
          vals.locale, vals.dynamicTypeSize, vals.transcriptFocus, vals.layoutWidth,
          vals.transcriptAppearance, vals.accessibilityVoiceOverEnabled
        ) = (
          env.locale, env.typeSize, env.focus, env.layoutWidth, env.appearance, env.voiceOver
        )
        return (
          TranscriptView(
            state: live.state, actions: acts, scrollToLatestRequest: live.scrollRequest), vals,
          env.dock
        )
      } deliver: { [weak self, weak list] snap in
        guard let self, let list else { return }
        additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: snap.2, right: 0)
        snap.0.update(list, in: snap.1.setting(\.presentationAnchor, list))
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }

  struct CollectionScreen {
    let window: InProcessWindow
    let list: UICollectionView
    let ctrl: TranscriptCollectionController
    let env: CollectionSurroundings
    var offset: CGFloat { list.contentOffset.y }
    var isAtEnd: Bool { abs(offset - ctrl.maximumOffset) < 1 }
    func settle(_ dur: Duration = .milliseconds(120)) async { await window.settle(dur) }
    func drag(to off: CGFloat) async {
      ctrl.scrollViewWillBeginDragging(list)
      list.contentOffset.y = off
      _ = (list.layoutIfNeeded(), ctrl.scrollViewDidEndDragging(list, willDecelerate: false))
      await settle()
    }
    func restUntilMeasured() async {
      await settle(.milliseconds(Int(TranscriptCollectionController.prefetchDelay * 1000) + 400))
      for _ in 0..<10 {
        let meas = ctrl.measurements
        await settle(.milliseconds(300))
        if ctrl.measurements == meas { return }
      }
    }
    func isReading(_ anchor: TranscriptCollectionController.ReadingAnchor) -> Bool {
      ctrl.readingAnchor().map { $0.id == anchor.id && abs($0.offset - anchor.offset) < 1 } ?? false
    }
  }

  @MainActor func withCollection(
    _ live: Live, acts: Acts = .init(), size: CGSize = CGSize(width: 393, height: 852),
    env: Ctx = .init(),
    _ body: (CollectionScreen, TranscriptCollectionController) async throws -> Void
  ) async throws {
    let surr = CollectionSurroundings()
    surr.layoutWidth = env.layoutWidth
    let win = try InProcessWindow(
      controller: CollectionHost(
        live: live, env: surr, acts: acts, base: env.setting(\.displayScale, 1)),
      width: size.width, height: size.height,
      horizontalSizeClass: env.layoutWidth == .regular ? .regular : .compact)
    defer { win.close() }
    await win.settle(.milliseconds(300))
    let list = try req(
      win.views(UICollectionView.self).first { $0.delegate is TranscriptCollectionController })
    let ctrl = try req(list.delegate as? TranscriptCollectionController)
    try await body(CollectionScreen(window: win, list: list, ctrl: ctrl, env: surr), ctrl)
  }

  @MainActor @Suite("Transcript collection scrolling and mobile tools", .serialized)
  struct TranscriptCollectionScrollingTests {
    private let log = HostLog()
    private var pagingActs: Acts {
      var acts = Acts()
      acts.loadOlder = log.tap("older")
      return acts
    }
    private func prepend(_ live: Live, _ rows: [Row], clear: Bool = false, on scr: CollectionScreen)
      async
    {
      live.prependPage(rows, hasMore: clear ? false : nil)
      await scr.settle()
    }
    @Test func streamingStayPutJumpAndMeasureOnce() async throws {
      let detached = TranscriptCollectionController()
      detached.itemCount = 1
      detached.offsets.rebuild(count: 3) { _ in 44 }
      let detOK =
        detached.layout.layoutAttributesForElements(in: CGRect(x: 0, y: 0, width: 320, height: 400))
        .map(\.indexPath.item) == [0]
        && detached.layout.layoutAttributesForItem(at: IndexPath(item: 1, section: 0)) == nil
      let live = Live.session(turns: 24)
      try await withCollection(live) { scr, ctrl in
        let startOK = detOK && scr.isAtEnd && ctrl.follow.follows
        await scr.restUntilMeasured()
        let (end, heights) = (
          scr.offset, ctrl.model.rows.map { ctrl.model.heights.measurement(of: $0.id) }
        )
        for step in 1...6 { await scr.drag(to: end - CGFloat(step) * 150) }
        for step in 1...6 { await scr.drag(to: end - 900 + CGFloat(step) * 150) }
        let hOK = ctrl.model.rows.indices.allSatisfy {
          heights[$0] == nil
            || ctrl.model.heights.measurement(of: ctrl.model.rows[$0].id) == heights[$0]
        }
        await scr.drag(to: end - 600)
        let anchor = try req(ctrl.readingAnchor())
        live.stream("streamed", "A reply\n\nwith\n\nseveral\n\nparagraphs")
        await scr.settle(.milliseconds(20))
        let stayed = scr.isReading(anchor)
        live.append(usr("u-next", "And then?"))
        await scr.settle()
        let awayOK =
          !ctrl.follow.follows && stayed && scr.isReading(anchor) && ctrl.follow.pill.isShown
        try req(
          scr.window.views(UIButton.self).first { $0.accessibilityIdentifier == "jump-to-latest" }
        ).tap()
        for _ in 0..<20 where !scr.isAtEnd { await scr.settle(.milliseconds(100)) }
        let (jumpOK, meas) = (scr.isAtEnd && ctrl.follow.follows, ctrl.measurements)
        var reply = "First"
        for step in 0..<4 {
          reply += "\n\nParagraph \(step) growing while streaming."
          live.stream("streamed-2", reply)
          await scr.settle(.milliseconds(60))
          #expect(scr.isAtEnd)
        }
        let streamOK =
          ctrl.measurements - meas <= 8
          && !ctrl.model.needsMeasure(at: try req(ctrl.model.index(of: "streamed-2")))
        await scr.drag(to: scr.offset - 600)
        await scr.restUntilMeasured()
        ctrl.jumpToLatest()
        let jumping = ctrl.isJumpingToEnd
        scr.env.dock = 60
        await scr.settle(.milliseconds(100))
        let dockOK = jumping && scr.isAtEnd && ctrl.follow.follows
        await scr.drag(to: scr.offset - 600)
        let start = scr.offset
        _ = (ctrl.jumpToLatest(), scr.list.setContentOffset(pos(0, start), animated: false))
        let midJump = !scr.isAtEnd
        await scr.settle(
          .milliseconds(Int(TranscriptCollectionController.jumpLanding * 1000) + 200))
        #expect(startOK && hOK && awayOK && jumpOK && streamOK && dockOK && midJump && scr.isAtEnd)
      }
    }
    @Test func pagingReopenLinksAndJumpToTop() async throws {
      for width in [LayoutWidth.compact, .regular] {
        let live = Live.session(hasMore: true)
        try await withCollection(
          live, acts: pagingActs, size: CGSize(width: width == .compact ? 393 : 1024, height: 852),
          env: Ctx().setting(\.layoutWidth, width)
        ) { scr, ctrl in
          await scr.drag(to: 120)
          let (loaded, anchor) = (log.take().contains("older"), try req(ctrl.readingAnchor()))
          live.state.isLoadingHistory = true
          await scr.settle()
          let stayed = scr.isReading(anchor)
          await prepend(live, turns(4), on: scr)
          #expect(loaded && stayed && scr.isReading(anchor) && scr.offset > 400)
        }
      }
      let (place, reopenConv) = (TranscriptReadingPlace(), Live.session(turns: 24))
      var (firstCtrl, saved):
        (TranscriptCollectionController?, TranscriptCollectionController.ReadingAnchor?) = (
          nil, nil
        )
      try await withCollection(reopenConv, env: Ctx().setting(\.transcriptReadingPlace, place)) {
        scr, ctrl in
        await scr.drag(to: scr.offset - 1_400)
        (firstCtrl, saved) = (ctrl, try req(ctrl.readingAnchor()))
        ctrl.setShown(false)
      }
      try await withCollection(reopenConv, env: Ctx().setting(\.transcriptReadingPlace, place)) {
        scr, ctrl in
        let reopenOK = ctrl !== firstCtrl && scr.isReading(try req(saved)) && !ctrl.follow.follows
        scr.env.focus.focus("u12", in: Fix.header.id)
        await scr.settle(.milliseconds(500))
        #expect(
          reopenOK && ctrl.visibleRowIDs.contains("u12") && scr.env.focus.flashedRowID == "u12")
      }
      let topConv = Live.session(turns: 35, hasMore: true)
      try await withCollection(topConv, acts: pagingActs) { scr, ctrl in
        ctrl.jumpToTop()
        await scr.drag(to: scr.offset - 300)
        let before = try req(ctrl.readingAnchor())
        await prepend(topConv, turns(2, from: 5), on: scr)
        let cancelTop = scr.isReading(before) && !ctrl.position.seeksTop && log.take() == ["older"]
        ctrl.jumpToTop()
        await prepend(topConv, turns(2, from: 1), clear: true, on: scr)
        #expect(cancelTop && abs(scr.offset - ctrl.minimumOffset) <= 1 && !ctrl.position.seeksTop)
      }
    }
    @Test func recycledTablesAndRowEnvironment() async throws {
      let live = Live.session(turns: 20)
      live.state.rows.insert(
        ans(
          "grid",
          "## Step 6\n\n| Step | Owner | ms |\n| --- | :---: | ---: |\n| 6 | [team](https://example.test/item/6) | 37 |"
        ), at: 0)
      try await withCollection(live) { scr, ctrl in
        let idx = try req(ctrl.model.index(of: "grid"))
        _ = (ctrl.measureKeeping(idx), ctrl.rebuildOffsets())
        scr.list.contentOffset.y = ctrl.frame(ofRow: idx).maxY + 10
        let (rec, meas) = (
          try req(ctrl.pool.take(id: "grid", kind: .text(.answer))), ctrl.measurements
        )
        ctrl.prepareNextTable(above: true, until: .infinity)
        let parked = try req(ctrl.pool.parkedCell(for: "grid") as? TranscriptCollectionTextView)
        let figs = try req(parked.figures)
        let cell = TranscriptCollectionCell(frame: .zero)
        _ = (ctrl.prepareNextTable(above: true, until: .infinity), ctrl.configure(cell, at: idx))
        #expect(
          parked !== rec && !figs.layer.needsLayout() && figs.height > 0 && cell.host === parked
            && ctrl.measurements == meas)
      }
      let (src, ctrl, pacer) = (
        Live.session(turns: 0), TranscriptCollectionController(),
        TranscriptRowsPacer(interval: .zero)
      )
      let content = TranscriptTableInputs(
        state: conv([]),
        liveRows: LiveTranscriptRows { (rows: src.state.rows, revision: src.state.revision) },
        pacer: pacer, layout: Memo(), controller: ctrl, actions: .init(), rail: RailM(),
        keys: .init(), isCLI: false)
      let (updates, win) = (
        TranscriptTableUpdates(controller: ctrl), try InProcessWindow(view: ctrl.collectionView)
      )
      defer { win.close() }
      _ = (updates.update(content, environment: .init()), pacer.hold(), src.append(usr("second")))
      await win.settle()
      let heldOut = ctrl.model.index(of: "second") == nil
      _ = (pacer.release(), content.setShown(false))
      await win.settle()
      let shownIn = also({ content.setShown(true) }, ctrl.model.index(of: "second") != nil)
      _ = (updates.detach(), src.append(usr("detached")))
      await win.settle()
      let (envSrc, events) = (TranscriptTableEnvironment(), HostLog())
      var vals = Ctx()
      envSrc.values = vals
      let rowEnv = TranscriptCollectionRowEnvironment(envSrc)
      func obs(_ name: String) {
        withObservationTracking {
          _ = rowEnv.values
        } onChange: {
          MainActor.assumeIsolated { events.add(name) }
        }
      }
      _ = (rowEnv.setMounted(true), obs("visible"), rowEnv.setMounted(false))
      (vals.layoutWidth, envSrc.values) = (.regular, vals)
      obs("cached")
      (vals.locale, envSrc.values) = (Locale(identifier: "ja"), vals)
      rowEnv.prepare()
      #expect(
        heldOut && shownIn && ctrl.model.index(of: "detached") == nil
          && events.entries == ["visible", "cached"] && rowEnv.values?.locale == vals.locale)
    }
    @Test func insetsStepperAndControls() async throws {
      try await withCollection(Live.session(turns: 40)) { scr, ctrl in
        let startEnd = scr.isAtEnd
        for dock in [420.0, 80.0] {
          scr.env.dock = dock
          await scr.settle()
        }
        let endDock = startEnd && scr.isAtEnd
        await scr.drag(to: ctrl.maximumOffset / 2)
        let stepper = try req(
          scr.window.views(UIView.self).first {
            $0.accessibilityIdentifier == "transcript-message-stepper"
          })
        let btns = try req(stepper.accessibilityElements as? [UIButton])
        let before = scr.offset
        btns.first?.tap()
        await scr.settle()
        let earlier = scr.offset
        btns.last?.tap()
        await scr.settle()
        let anchor = try req(ctrl.readingAnchor())
        scr.env.dock = 420
        await scr.settle()
        let stayed = scr.isReading(anchor)
        scr.env.dock = 80
        await scr.settle()
        #expect(endDock && earlier < before - 10 && scr.offset > earlier + 10 && stayed)
        for frame in [
          CGRect(x: 0, y: 0, width: 852, height: 393), CGRect(x: 0, y: 0, width: 393, height: 852),
        ] {
          scr.window.window.frame = frame
          await scr.settle()
          #expect(ctrl.readingAnchor()?.id == anchor.id)
        }
        let rowIdx = try req(ctrl.model.index(of: anchor.id))
        let beforeH = ctrl.model.height(at: rowIdx)
        scr.env.typeSize = .init(.accessibilityLarge)
        await scr.settle(.milliseconds(300))
        #expect(
          ctrl.model.height(at: rowIdx) > beforeH * 1.2 && ctrl.readingAnchor()?.id == anchor.id)
      }
      let foot = Live.session(turns: 1, hasMore: true)
      foot.state.header.status = .running
      try await withCollection(foot, acts: pagingActs) { scr, ctrl in
        let fIdx = try req(ctrl.model.index(of: TRow.footerID))
        let workID = (ctrl.realizedHost(at: fIdx) as? TranscriptWorkingFooterView)?
          .accessibilityIdentifier
        (foot.state.rows[foot.state.rows.count - 1].isStreaming, foot.state.revision) = (
          true, foot.state.revision + 1
        )
        await scr.settle()
        let spacer = try req(ctrl.realizedHost(at: fIdx) as? TranscriptWorkingFooterView)
        let olderBtn = try req(try scr.window.element("load-older-messages") as? UIButton)
        olderBtn.tap()
        let olderLog = log.take()
        foot.state.isLoadingHistory = true
        await scr.settle()
        let spinner = try scr.window.element("history-loading") is UIStackView
        (foot.state.hasMoreHistory, foot.state.isLoadingHistory) = (false, false)
        await scr.settle()
        #expect(
          workID == "transcript-working" && spacer.idealHeight == 1
            && spacer.accessibilityIdentifier == nil && olderLog == ["older"] && spinner
            && olderBtn.superview == nil)
      }
    }
    @Test func mobileShellAndToolSummary() async throws {
      let (start, live, args) = (
        epoch(1_700_000_000), Live.session(turns: 0), #"{"command":"printf hello\npwd"}"#
      )
      var running = Fix.toolCall(
        "last", summary: args, status: "in_progress", details: [det("arguments", args, code: true)])
      (running.createdAt, running.isStreaming) = (start, true)
      (live.state.rows, live.state.header.status) = (
        ["first", "second", "third", "fourth"].flatMap { toolPair($0) } + [running], .running
      )
      try await withCollection(live) { scr, ctrl in
        let idx = try req(ctrl.model.index(of: "tool:last"))
        let shell = try req(ctrl.realizedHost(at: idx) as? TranscriptCollectionShellView)
        let closed = ctrl.model.height(at: idx)
        shell.header.toggle.tap()
        await scr.settle()
        let opened =
          ctrl.disclosures.madeChoice("tool-last") == true && ctrl.model.height(at: idx) > closed
        var done = tRes("last-result", "last")
        (done.createdAt, done.text) = (start.addingTimeInterval(13), "hello")
        live.append(done)
        await scr.settle()
        let copy = try req(shell.header.toggle.accessibilityCustomActions?.last)
        #expect(
          opened && copy.actionHandler?(copy) == true && UIPasteboard.general.string == "hello")
      }
      let (sumConv, opened) = (Live.session(turns: 0), HostLog())
      let readCall = tCall(
        "read-one", "Read",
        dets: [det("arguments", #"{"file_path":"/work/sample/App.swift"}"#, code: true)])
      (sumConv.state.rows, sumConv.state.header.status) = (
        [usr("question")] + toolPair("first") + toolPair("second") + [
          readCall, tRes("read-one-r", "read-one"),
        ], .idle
      )
      let links = WorkspaceFileLinks(
        root: { "/work/sample" }, home: { nil }, listFolder: { _ in .init(files: []) },
        open: { opened.add($0.path) })
      try await withCollection(
        sumConv,
        env: Ctx().setting(\.workspaceFileLinks, links).setting(\.workspaceImageLinks, links)
      ) { scr, ctrl in
        let idx = try req(ctrl.model.rows.firstIndex { $0.toolGroup != nil })
        let sum = try req(ctrl.realizedHost(at: idx) as? TranscriptToolSummaryCell)
        let closed = ctrl.model.height(at: idx)
        sum.header.toggle.tap()
        await scr.settle()
        let kids = try req(sum.subviews.compactMap { $0 as? TranscriptToolGroupChildren }.first)
        try req(kids.cards.compactMap { $0 as? TranscriptToolChildCard }.last).header.fileButton
          .tap()
        #expect(
          ctrl.model.height(at: idx) > closed && opened.entries == ["App.swift"]
            && ctrl.disclosures.madeChoice("tool-read-one") == nil)
      }
    }
  }
#endif
