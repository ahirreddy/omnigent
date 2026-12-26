#if os(iOS)
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private typealias CCtrl = TranscriptCollectionController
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
        ) = (env.locale, env.typeSize, env.focus, env.layoutWidth, env.appearance, env.voiceOver)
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
    let ctrl: CCtrl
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
    func isReading(_ anchor: CCtrl.ReadingAnchor) -> Bool {
      ctrl.readingAnchor().map { $0.id == anchor.id && abs($0.offset - anchor.offset) < 1 } ?? false
    }
  }
  @MainActor func withCollection(
    _ live: Live, acts: Acts = .init(), size: CGSize = dim(393, 852), env: Ctx = .init(),
    _ body: (CollectionScreen, CCtrl) async throws -> Void
  ) async throws {
    let surr = CollectionSurroundings()
    surr.layoutWidth = env.layoutWidth
    let win = try InProcessWindow(
      controller: CollectionHost(
        live: live, env: surr, acts: acts, base: env.setting(\.displayScale, 1)), width: size.width,
      height: size.height, horizontalSizeClass: env.layoutWidth == .regular ? .regular : .compact)
    defer { win.close() }
    await win.settle(.milliseconds(300))
    let list = try req(win.views(UICollectionView.self).first { $0.delegate is CCtrl })
    let ctrl = try req(list.delegate as? CCtrl)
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
    { _ = (live.prependPage(rows, hasMore: clear ? false : nil), await scr.settle()) }
    @Test func streamingStayPutPagingAndReopen() async throws {
      let detached = CCtrl()
      (detached.itemCount, _) = (1, detached.offsets.rebuild(count: 3) { _ in 44 })
      let detOK =
        detached.layout.layoutAttributesForElements(in: box(0, 0, 320, 400)).map(\.indexPath.item)
        == [0] && detached.layout.layoutAttributesForItem(at: IndexPath(item: 1, section: 0)) == nil
      let live = Live.session(turns: 20, hasMore: true)
      try await withCollection(live, acts: pagingActs) { scr, ctrl in
        let startOK = detOK && scr.isAtEnd && ctrl.follow.follows
        await scr.drag(to: scr.offset - 600)
        let anchor = try req(ctrl.readingAnchor())
        live.stream("streamed", "A reply\n\nwith\n\nparagraphs")
        await scr.settle(.milliseconds(40))
        let awayOK = !ctrl.follow.follows && scr.isReading(anchor) && ctrl.follow.pill.isShown
        try req(
          scr.window.views(UIButton.self).first { $0.accessibilityIdentifier == "jump-to-latest" }
        ).tap()
        for _ in 0..<20 where !scr.isAtEnd { await scr.settle(.milliseconds(100)) }
        let jumpOK = scr.isAtEnd && ctrl.follow.follows
        await scr.drag(to: 120)
        let (loaded, pageAnchor) = (log.take().contains("older"), try req(ctrl.readingAnchor()))
        await prepend(live, TFix.turns(4), on: scr)
        chk(startOK, awayOK, jumpOK, loaded, scr.isReading(pageAnchor), scr.offset > 400)
      }
      let (place, reopenConv) = (TranscriptReadingPlace(), Live.session(turns: 20))
      var (firstCtrl, saved): (CCtrl?, CCtrl.ReadingAnchor?) = (nil, nil)
      try await withCollection(reopenConv, env: ctx(\.transcriptReadingPlace, place)) { scr, ctrl in
        await scr.drag(to: scr.offset - 1_200)
        (firstCtrl, saved) = (ctrl, try req(ctrl.readingAnchor()))
        ctrl.setShown(false)
      }
      try await withCollection(reopenConv, env: ctx(\.transcriptReadingPlace, place)) { scr, ctrl in
        let reopenOK = ctrl !== firstCtrl && scr.isReading(try req(saved)) && !ctrl.follow.follows
        _ = (scr.env.focus.focus("u12", in: TFix.header.id), await scr.settle(.milliseconds(500)))
        chk(
          reopenOK, ctrl.model.index(of: "u12").map(ctrl.visibleRange.contains) == true,
          scr.env.focus.flashedRowID == "u12")
      }
    }
    @Test func recycledTablesUpdatesInsetsAndTools() async throws {
      let live = Live.session(turns: 16)
      live.state.rows.insert(TFix.answer("grid", "| Step | ms |\n| --- | ---: |\n| 6 | 37 |"), at: 0)
      try await withCollection(live) { scr, ctrl in
        let idx = try req(ctrl.model.index(of: "grid"))
        _ = (ctrl.measureKeeping(idx), ctrl.rebuildOffsets())
        scr.list.contentOffset.y = ctrl.frame(ofRow: idx).maxY + 10
        let rec = try req(ctrl.pool.take(id: "grid", kind: .text(.answer)))
        ctrl.prepareNextTable(above: true, until: .infinity)
        let parked = try req(ctrl.pool.parkedCell(for: "grid") as? TranscriptCollectionTextView)
        let cell = TranscriptCollectionCell(frame: .zero)
        ctrl.configure(cell, at: idx)
        await scr.drag(to: ctrl.maximumOffset / 2)
        let stepper = try req(
          scr.window.views(UIView.self).first {
            $0.accessibilityIdentifier == "transcript-message-stepper"
          })
        let (btns, before) = (try req(stepper.accessibilityElements as? [UIButton]), scr.offset)
        _ = (btns.first?.tap(), await scr.settle())
        let earlier = scr.offset
        let anchor = try req(ctrl.readingAnchor())
        let rowIdx = try req(ctrl.model.index(of: anchor.id))
        let beforeH = ctrl.model.height(at: rowIdx)
        scr.env.typeSize = .init(.accessibilityLarge)
        await scr.settle(.milliseconds(300))
        chk(
          parked !== rec, cell.host === parked, earlier < before - 10,
          ctrl.model.height(at: rowIdx) > beforeH * 1.2, ctrl.readingAnchor()?.id == anchor.id)
      }
      let (src, ctrl, pacer) = (
        Live.session(turns: 0), CCtrl(), TranscriptRowsPacer(interval: .zero)
      )
      let content = TranscriptTableInputs(
        state: TFix.conv([]),
        liveRows: LiveTranscriptRows { (rows: src.state.rows, revision: src.state.revision) },
        pacer: pacer, layout: Memo(), controller: ctrl, actions: .init(), rail: RailM(),
        keys: .init(), isCLI: false)
      let updates = TranscriptTableUpdates(controller: ctrl)
      let win = try InProcessWindow(view: ctrl.collectionView)
      defer { win.close() }
      _ = (updates.update(content, environment: .init()), pacer.hold(), src.append(TFix.user("second")))
      await win.settle()
      let heldOut = ctrl.model.index(of: "second") == nil
      _ = (pacer.release(), content.setShown(false), await win.settle())
      let shownIn = also({ content.setShown(true) }, ctrl.model.index(of: "second") != nil)
      _ = (updates.detach(), src.append(TFix.user("detached")), await win.settle())
      chk(heldOut, shownIn, ctrl.model.index(of: "detached") == nil)
      let (start, shellLive, args) = (
        epoch(1_700_000_000), Live.session(turns: 0), #"{"command":"printf hello\npwd"}"#
      )
      var running = TFix.toolCall(
        "last", summary: args, status: "in_progress", details: [det("arguments", args, code: true)])
      (running.createdAt, running.isStreaming) = (start, true)
      (shellLive.state.rows, shellLive.state.header.status) = (
        ["first", "second", "third", "fourth"].flatMap { toolPair($0) } + [running], .running
      )
      try await withCollection(shellLive) { scr, ctrl in
        let idx = try req(ctrl.model.index(of: "tool:last"))
        let shell = try req(ctrl.realizedHost(at: idx) as? TranscriptShellCell)
        let closed = ctrl.model.height(at: idx)
        _ = (shell.header.toggle.tap(), await scr.settle())
        var done = TFix.toolResult("last-result", callID: "last")
        (done.createdAt, done.text) = (start.addingTimeInterval(13), "hello")
        _ = (shellLive.append(done), await scr.settle())
        let copy = try req(shell.header.toggle.accessibilityCustomActions?.last)
        chk(
          ctrl.disclosures.madeChoice("tool-last") == true, ctrl.model.height(at: idx) > closed,
          copy.actionHandler?(copy) == true, UIPasteboard.general.string == "hello")
      }
      let (sumConv, opened) = (Live.session(turns: 0), HostLog())
      let readCall = TFix.toolCall(
        "read-one", title: "Read",
        details: [det("arguments", #"{"file_path":"/work/sample/App.swift"}"#, code: true)])
      (sumConv.state.rows, sumConv.state.header.status) = (
        [TFix.user("question")] + toolPair("first") + [readCall, TFix.toolResult("read-one-r", callID: "read-one")], .idle
      )
      let links = WorkspaceFileLinks(
        root: { "/work/sample" }, home: { nil }, listFolder: { _ in .init(files: []) },
        open: { opened.add($0.path) })
      try await withCollection(
        sumConv, env: ctx(\.workspaceFileLinks, links).setting(\.workspaceImageLinks, links)
      ) { scr, ctrl in
        let idx = try req(ctrl.model.rows.firstIndex { $0.toolGroup != nil })
        let sum = try req(ctrl.realizedHost(at: idx) as? TranscriptToolSummaryCell)
        let closed = ctrl.model.height(at: idx)
        _ = (sum.header.toggle.tap(), await scr.settle())
        let kids = try req(sum.subviews.compactMap { $0 as? TranscriptToolGroupChildren }.first)
        try req(kids.cards.compactMap { $0 as? TranscriptShellCell }.last).header.fileButton
          .tap()
        chk(ctrl.model.height(at: idx) > closed, opened.entries == ["App.swift"])
      }
    }
  }
#endif
