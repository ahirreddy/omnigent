import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#elseif os(iOS)
  import OmnigentViewTesting
  import UIKit
#endif

typealias Row = OmnigentUIComponents.Row
typealias DecisionCard = OmnigentUIComponents.DecisionCard
typealias Attachment = OmnigentCoreFFI.Attachment
typealias Live = LiveConversation
typealias Memo = TranscriptLayoutMemo
typealias Fix = TranscriptFixture
typealias Ctx = NativeViewContext
typealias Acts = ConversationActions
typealias Conv = ConversationViewState
typealias TModel = TranscriptTableModel
typealias TRow = TranscriptTableRow
typealias TDisc = TranscriptDisclosures
typealias TFocus = TranscriptFocus
typealias RailM = TurnRailModel

nonisolated func req<Val>(_ val: Val?, loc: SourceLocation = #_sourceLocation) throws -> Val {
  try #require(val, sourceLocation: loc)
}
nonisolated func also<Val>(
  _ act: () throws -> Void, _ val: @autoclosure () throws -> Val
) rethrows -> Val {
  try act()
  return try val()
}
nonisolated func det(_ id: String, _ txt: String, code: Bool = false) -> DetailSection {
  .init(id: id, title: id.capitalized, text: txt, isCode: code)
}
nonisolated func usr(_ id: String, _ txt: String = "A question") -> Row { Fix.user(id, txt) }
nonisolated func ans(_ id: String, _ txt: String = "An answer", _ rsp: String = "resp-1") -> Row {
  Fix.answer(id, txt, responseID: rsp)
}
nonisolated func tCall(
  _ id: String, _ title: String = "Bash", sum: String = "ls -la", dets: [DetailSection] = []
) -> Row { Fix.toolCall(id, title: title, summary: sum, details: dets) }
nonisolated func tRes(_ id: String, _ cid: String, out: String = "total 0", fail: Bool = false)
  -> Row
{ Fix.toolResult(id, callID: cid, output: out, isFailure: fail) }
nonisolated func actRow(
  _ kind: ActivityKind, _ id: String = "row", title: String = "Title", sum: String = "",
  dets: [DetailSection] = []
) -> Row { Fix.activityRow(kind, id: id, title: title, summary: sum, details: dets) }
nonisolated func conv(_ rows: [Row], status: TurnStatus = .idle, more: Bool = false) -> Conv {
  Fix.conv(rows, status: status, hasMore: more)
}
nonisolated func turns(_ cnt: Int, from first: Int = 0) -> [Row] {
  Fix.turns(cnt, startingAt: first)
}
nonisolated func rep(_ str: String, _ cnt: Int) -> String { String(repeating: str, count: cnt) }
nonisolated func rng(_ loc: Int, _ len: Int) -> NSRange { NSRange(location: loc, length: len) }
nonisolated func pos(_ xPos: CGFloat, _ yPos: CGFloat) -> CGPoint { CGPoint(x: xPos, y: yPos) }
nonisolated func epoch(_ sec: TimeInterval) -> Date { Date(timeIntervalSince1970: sec) }
nonisolated func makeTurns(_ range: Range<Int>) -> [TranscriptTurn] {
  range.map { .init(id: "u\($0)", text: "Turn \($0)") }
}
nonisolated func ptr<Elem>(_ arr: [Elem]) -> Int {
  arr.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) }
}
nonisolated func toolEntry(
  _ id: String, _ title: String = "Bash", args: String = "", out: String? = "total 0"
) -> ToolEntry {
  .init(
    call: tCall(id, title, dets: args.isEmpty ? [] : [det("arguments", args, code: true)]),
    result: out.map { tRes("\(id)-r", id, out: $0) })
}
nonisolated func toolPair(_ id: String, _ title: String = "Bash", out: String = "total 0") -> [Row]
{
  [tCall(id, title), tRes("\(id)-r", id, out: out)]
}
@MainActor func usageSection() -> EventSection {
  .init(
    id: "usage", title: "Usage", summary: "",
    details: [
      .init(id: "overview_cost", title: "Session cost", text: "$0.05"),
      .init(id: "overview_models", title: "Cost by model", text: "dear\t$0.05\nfree\t"),
      .init(id: "overview_tokens", title: "Tokens", text: "12400"),
    ])
}

@Suite("Native tool group disclosure across platforms")
@MainActor struct NativeToolGroupCrossPlatformTests {
  @Test func nativeGroupMembersAndDisclosure() throws {
    let (start, opened, env, disc) = (epoch(10), HostLog(), TranscriptTableEnvironment(), TDisc())
    var src =
      [usr("question")] + toolPair("read", "Read")
      + [tCall("search", "Grep"), tRes("search-output", "search", fail: true)]
    for idx in src.indices { src[idx].createdAt = start.addingTimeInterval(Double(idx)) }
    let row = try req(
      Memo().tableRows(for: conv(src), isCLI: false, offersOlder: false).first {
        $0.toolGroup != nil
      })
    var ents = try req(row.toolGroup).entries
    let links = WorkspaceFileLinks(
      root: { "/work/sample" }, home: { nil }, listFolder: { _ in .init(files: []) },
      open: { opened.add($0.path) })
    env.values = Ctx().setting(\.workspaceFileLinks, links)
    let kids = TranscriptToolGroupChildren(style: .init(environment: env), disclosures: disc)
    #if os(macOS)
      let scr = OffscreenWindow(NSView(), width: 300, height: 360)
      defer { scr.close() }
      kids.frame = scr.host.bounds
      scr.host.addSubview(kids)
      func tap(_ btn: NSButton) { btn.performClick(nil) }
    #else
      func tap(_ btn: UIButton) { btn.sendActions(for: .primaryActionTriggered) }
    #endif
    let args = det("arguments", #"{"file_path":"/work/sample/source.swift"}"#, code: true)
    ents[0].call = tCall("read", "Read", dets: [args])
    kids.show(ents, group: .init(id: "group", version: 0, width: 300), width: 300)
    let first = try req(kids.cards.first as? TranscriptToolChildCard)
    let initH = kids.idealHeight
    tap(first.header.fileButton)
    let fileOK = opened.entries == ["source.swift"] && disc.madeChoice("tool-read") == nil
    tap(first.header.toggle)
    let sum = TranscriptToolSummaryCell(style: .init(environment: .init()), disclosures: disc)
    sum.show(row, version: 0, width: 280)
    let closed = sum.idealHeight
    tap(sum.header.toggle)
    let reused = TranscriptToolSummaryCell(style: sum.style, disclosures: disc)
    reused.show(row, version: 0, width: 280)
    #expect(
      fileOK && disc.madeChoice("tool-read") == true && kids.idealHeight > initH
        && disc.madeChoice("tools-read") == true && sum.idealHeight > closed
        && reused.idealHeight > closed)
  }
}

#if os(macOS)
  typealias TCell = TranscriptTableTextCell
  typealias TCtrl = TranscriptTableController
  typealias TDrv = TranscriptScrollDriver
  typealias LRows = LiveRowsSource
  let textCellWidth: CGFloat = 900

  @MainActor func ctx(_ acts: Acts) -> Ctx { Ctx().setting(\.conversationActions, acts) }
  extension NSView {
    func frameIn(_ dst: NSView? = nil) -> CGRect { convert(bounds, to: dst) }
    var axID: String { accessibilityIdentifier() }
    var axLbl: String? { accessibilityLabel() }
    var axVal: String? { accessibilityValue() as? String }
    func axPress() -> Bool { accessibilityPerformPress() }
    func subviewsOf<View: NSView>(_ type: View.Type) -> [View] {
      subviews.compactMap { $0 as? View }
    }
  }
  extension NSScrollView {
    var scrollX: CGFloat { contentView.bounds.minX }
    var scrollY: CGFloat { contentView.bounds.minY }
  }
  extension LiveConversation {
    func sync(_ win: OffscreenWindow<NSView>, _ edit: (inout Conv) -> Void = { _ in }) async throws
    {
      edit(&state)
      state.revision += 1
      try await letTasksRun(win)
    }
    func finishLoad(_ win: OffscreenWindow<NSView>, page: [Row] = [], clearMore: Bool = false)
      async throws
    {
      state.isLoadingHistory = true
      try await letTasksRun(win)
      if !page.isEmpty {
        prependPage(page, hasMore: clearMore ? false : nil)
      } else {
        (state.isLoadingHistory, state.historyReads) = (false, state.historyReads + 1)
      }
      try await letTasksRun(win)
    }
  }
  extension TranscriptTableController {
    func idx(_ id: String) throws -> Int { try req(model.index(of: id)) }
    func rowH(_ row: Int) -> CGFloat { model.height(at: row) }
    func rowRect(_ row: Int) -> CGRect { tableView.rect(ofRow: row) }
    func workedFold() throws -> (Int, TranscriptTableFoldCell) {
      let row = try req(model.rows.firstIndex { $0.kind == .worked })
      return (row, try req(realizedCell(at: row) as? TranscriptTableFoldCell))
    }
    func isReading(_ anchor: ReadingAnchor) -> Bool {
      readingAnchor().map { $0.id == anchor.id && abs($0.offset - anchor.offset) < 1 } ?? false
    }
  }
  extension TranscriptScrollDriver {
    var win: OffscreenWindow<NSView> { screen }
    func run(_ msec: Int = 60) async throws { try await letTasksRun(screen, milliseconds: msec) }
    func drag(to offset: CGFloat) throws {
      let view = try req(scrollView)
      _ = (
        screen.liveScroll(view, began: true), move(to: offset),
        screen.liveScroll(view, began: false)
      )
    }
  }
  extension OffscreenWindow {
    func resize(_ width: CGFloat, _ height: CGFloat) {
      window.setContentSize(NSSize(width: width, height: height))
    }
    func focus(_ resp: NSResponder?) -> Bool { window.makeFirstResponder(resp) }
    func tap(_ view: NSView) async throws {
      try click(view)
      try await letTasksRun()
    }
    func visibleTranscriptButton(_ id: String) -> NSButton? {
      views(NSButton.self).first { $0.axID == id && !$0.isHiddenOrHasHiddenAncestor }
    }
  }
  extension UIStep {
    static func clk(_ view: NSView) -> Self { .act { try $0.click(view) } }
    static func resz(_ width: CGFloat, _ height: CGFloat) -> Self {
      .act { $0.resize(width, height) }
    }
    static func run(_ msec: Int = 60) -> Self {
      .act { try await letTasksRun($0, milliseconds: msec) }
    }
  }

  @MainActor func withTable(
    _ live: Live, rows: LRows? = nil, acts: Acts = .init(), env: Ctx = .init(),
    _ body: (TDrv, TCtrl) async throws -> Void
  ) async throws {
    try await withTranscript(width: textCellWidth, height: 500, actions: acts) { base in
      var vals = base
      if let focus = env.transcriptFocus { vals.transcriptFocus = focus }
      if let surf = env.decisionSurfaces { vals.decisionSurfaces = surf }
      if let links = env.taskMarkerLinks { vals.taskMarkerLinks = links }
      return TableTranscriptHost(conversation: live, actions: acts, rows: rows?.reader).makeView(
        in: vals)
    } run: { win in
      try await letTasksRun(win, milliseconds: 200)
      try await body(TDrv(screen: win), try tableController(of: win))
    }
  }
  @MainActor func withSizedTable(
    _ live: Live, _ width: CGFloat, _ height: CGFloat, acts: Acts = .init(),
    _ body: (TDrv, TCtrl) async throws -> Void
  ) async throws {
    try await withTranscript(width: width, height: height, actions: acts) {
      TableTranscriptHost(conversation: live, actions: acts).makeView(in: $0)
    } run: { win in
      try await letTasksRun(win, milliseconds: 200)
      try await body(TDrv(screen: win), try tableController(of: win))
    }
  }
  @MainActor func withRows(
    _ rows: [Row], acts: Acts = .init(), env: Ctx = .init(),
    _ body: (OffscreenWindow<NSView>, TCtrl) async throws -> Void
  ) async throws {
    try await withTranscript(width: textCellWidth, height: 900, actions: acts) { base in
      var vals = base
      if let links = env.taskMarkerLinks { vals.taskMarkerLinks = links }
      return TableTranscriptHost(conversation: Live.of(rows), actions: acts).makeView(in: vals)
    } run: { win in
      try await letTasksRun(win, milliseconds: 200)
      try await body(win, try tableController(of: win))
    }
  }
  @MainActor func tableController(of win: OffscreenWindow<NSView>) throws -> TCtrl {
    let table = try req(TDrv(screen: win).scrollView?.documentView as? NSTableView)
    return try req(table.delegate as? TCtrl)
  }
  @MainActor func textCell(_ id: String, in win: OffscreenWindow<NSView>) throws -> TCell {
    try tableController(of: win).cell(id, as: TCell.self)
  }
  @MainActor func textCellStyle(raster: Bool = false) -> TranscriptTableTextStyle {
    let env = TranscriptTableEnvironment()
    env.values = Ctx()
    let style = TranscriptTableTextStyle(environment: env)
    style.refresh()
    if raster {
      style.surface = .raster
      style.setScale(2)
    }
    return style
  }
  @MainActor func segRow(_ seg: TurnSegment, dec: [String: MessageDecoration] = [:]) -> TRow {
    TRow(.segment(.init(segment: seg, decorations: dec, duration: nil)))
  }
  @MainActor func textCellRow(_ msg: Row) -> TRow {
    segRow(.item(.message(msg)), dec: [msg.id: .init()])
  }

  @Suite("Transcript table text cells, recycling and streaming", .serialized)
  @MainActor struct TranscriptTableTextCellTests {
    init() { SystemSideEffects.reset() }
    private func streamRow(_ txt: String, _ id: String = "a-stream") -> Row {
      Row(id: id, role: .assistant, text: txt, isStreaming: true, responseId: "r-stream")
    }
    @Test func rasterCellKindsPrewarmAndPool() async throws {
      let style = textCellStyle(raster: true)
      let answer = textCellRow(ans("a-drawn", "Drawn.\n\n- one\n- two"))
      let msg = try req(TranscriptTableTextMessage.make(answer, ramp: style.ramp))
      let run = try req(msg.runs.first)
      let doc = MessageTextBlocksView.document(
        source: .init(text: msg.markdown, piece: run.id), blocks: run.blocks, linked: [],
        style: try req(style.style), links: nil)
      let colW = TranscriptTableTextMetrics(
        width: textCellWidth, layoutWidth: .regular, maxWidth: Theme.transcriptWidth
      ).columnWidth
      let drawn = MessageTextRaster.make(
        doc.run, width: colW, scale: 2, style: try req(style.rasterStyle))
      MessageTextRasters.shared.store(
        drawn, for: .init(document: doc.serial, width: colW, scale: 2))
      let cell = TCell(style: style)
      cell.show(answer, version: 0, width: textCellWidth)
      guard case .raster(let view)? = cell.runs.first else {
        Issue.record("expected raster run")
        return
      }
      let firstRaster = cell.texts.isEmpty && view.raster === drawn
      let released = also({ cell.releaseBitmaps() }, view.isReleased)
      cell.show(answer, version: 0, width: textCellWidth)
      var reused = false
      if case .raster(let shown)? = cell.runs.first {
        reused = shown === view && shown.raster === drawn
      }
      #expect(firstRaster && released && reused)
      var queued = usr("queued", "Follow up")
      queued.awaitingAgentSince = Date()
      let rows = [
        usr("u1", "Short?"), ans("a1", "Yes.\n\n- one\n- two", "r1"),
        ans("a-d", "Before\n\n```mermaid\ngraph TD\n  A --> B\n```", "rd"),
        streamRow("Live", "a-live"), queued,
      ]
      try await withRows(rows) { _, ctrl in
        let kinds: [(String, TranscriptTableCellKind)] = [
          ("u1", .text(.userMessage)), ("a1", .text(.answer)), ("a-d", .text(.answer)),
          ("a-live", .text(.answer)), ("queued", .text(.userMessage)),
          (TRow.footerID, .native(.footer)),
        ]
        for (id, kind) in kinds {
          let row = try ctrl.idx(id)
          let real = try req(ctrl.realizedCell(at: row))
          #expect(
            ctrl.cellKind(at: row) == kind && real.kind == kind
              && ctrl.rowH(row) == real.idealHeight)
        }
      }
      let (prewarm, pooled) = (MessageTextPrewarm(limit: 3), TCell(style: textCellStyle()))
      _ = (
        prewarm.focus(at: 100, direction: 1),
        prewarm.prioritize(["a", "b", "c"], at: [400, 150, 60])
      )
      let firstOrd = prewarm.pendingTexts
      _ = (prewarm.focus(at: 500, direction: -1), prewarm.prioritize(["d"], at: [450]))
      var pool = TranscriptTableCellPool()
      _ = (pooled.show(textCellRow(ans("a1")), version: 0, width: textCellWidth), pool.park(pooled))
      let hit = pool.take(id: "a1", kind: .text(.answer)) === pooled
      pool.park(pooled)
      #expect(
        firstOrd == ["b", "c", "a"] && prewarm.pendingTexts == ["d", "b", "c"] && hit
          && pool.take(id: "a1", kind: .hosted(.answer)) == nil
          && pool.take(id: "a2", kind: .text(.answer)) === pooled
          && pool.take(id: "a3", kind: .text(.userMessage)) == nil)
      try await withTable(Live.of(turns(30))) { drv, ctrl in
        let (top, viewH) = (drv.offset, try req(drv.scrollView).contentView.bounds.height)
        drv.move(to: top - 200)
        let reach = viewH * (TCtrl.lookahead + 2)
        let ahead = ctrl.tableView.rows(
          in: NSRect(x: 0, y: top - 200 - reach, width: 10, height: reach))
        let ansRows = (ahead.location..<(ahead.location + ahead.length)).filter {
          ctrl.model.rows[$0].kind == .answer
        }
        let ret = ctrl.model.rows[try req(ansRows.last)].id
        let warmed =
          ansRows.count >= 2 && ansRows.allSatisfy { ctrl.prewarmed[ctrl.model.rows[$0].id] != nil }
        let evicted = also({ drv.move(to: max(0, top - reach * 2)) }, ctrl.prewarmed[ret] == nil)
        _ = (drv.move(to: top), drv.move(to: top - 200))
        let prewarmOK = warmed && evicted && ctrl.prewarmed[ret] != nil
        #expect(prewarmOK)
      }
    }
    @Test func gridsOverflowAndCodeScroll() throws {
      let (style, rStyle) = (textCellStyle(), textCellStyle(raster: true))
      func prep(_ body: String) throws -> Bool {
        let row = textCellRow(ans("a", "| Name | Value |\n| --- | --- |\n" + body))
        return TranscriptTableGridView.prepare(
          try req(TranscriptTableTextMessage.make(row, ramp: style.ramp)), style: style,
          width: textCellWidth)
      }
      #expect(try prep("| [Guide](https://example.com/guide) | 1 |"))
      let prepared = try req(style.spareGrid)
      let prepOK = !(try prep(rep("| Label | 2 |\n", 30))) && style.spareGrid === prepared
      let tblDoc = MessageTextFixture.document(
        "| Name | Date | Total |\n|---|---|---|\n| A | B | C |")
      let key = MessageTextRasterKey(document: tblDoc.serial, width: 80, scale: 2)
      let drawn = MessageTextRaster.make(
        tblDoc.run, width: 80, scale: 2, style: try req(rStyle.rasterStyle))
      try #require(drawn.overflows)
      MessageTextRasters.shared.store(drawn, for: key)
      let overRun = TCell(style: rStyle).makeRun(
        tblDoc, raster: rStyle.raster(for: tblDoc, width: 80), width: 80)
      defer { overRun.release() }
      if case .live = overRun {} else { Issue.record("Expected live scrollable table") }
      let (cell, spare, other) = (TCell(style: style), TCell(style: style), TCell(style: style))
      let wide = rep("description ", 8)
      let src = "| Summary | Notes |\n| --- | --- |\n| \(wide) | \(wide) |"
      let firstRow = textCellRow(ans("first", src))
      cell.show(firstRow, version: 0, width: 340)
      let blk = try req(cell.runs.first?.view as? TranscriptTableGridView)
      _ = (blk.grid.scrollTo(pos(85, 0)), cell.show(firstRow, version: 1, width: 350))
      let keptX = blk.grid.scrollX > 0
      cell.show(textCellRow(ans("second", src)), version: 1, width: 350)
      let rec = try req(cell.runs.first?.view as? TranscriptTableGridView)
      let small = "| Name | Value |\n| --- | --- |\n| Before | 1 |"
      spare.show(textCellRow(ans("g1", small)), version: 0, width: 340)
      let grid = try req(spare.runs.first?.view as? TranscriptTableGridView)
      let parked = also({ spare.releaseContent() }, style.spareGrid === grid)
      other.show(
        textCellRow(ans("g2", small.replacingOccurrences(of: "Before", with: "After"))), version: 0,
        width: 340)
      let reused = other.runs.first?.view === grid
      _ = (grid.grid.cells.mountFields(), other.releaseContent())
      let codeCell = TCell(style: rStyle)
      let codeRow = textCellRow(ans("code", "```swift\nlet value = 25\n```"))
      codeCell.show(codeRow, version: 0, width: textCellWidth)
      guard case .raster(let drawnCode)? = codeCell.runs.first else {
        Issue.record("Expected drawn code")
        return
      }
      let codeBlk = try req(drawnCode.document.run.chrome.keys.first)
      codeCell.showLive(drawnCode.document, block: codeBlk, wraps: false)
      let live = try req(codeCell.texts.first)
      _ = (codeCell.releaseContent(), codeCell.show(codeRow, version: 0, width: textCellWidth))
      #expect(
        prepOK && style.spareGrid == nil && MessageTextRasters.shared.raster(for: key) === drawn
          && keptX && rec.grid.scrollX == 0 && parked && reused && codeCell.texts.first === live
          && (live.chromeViews[codeBlk] as? MessageCodeHeaderView)?.wrapsLines == false)
    }
    @Test func lazyEnvironmentStreamingSelectionAndTransitions() async throws {
      try await withSlot(width: textCellWidth, height: 240) { win in
        for fig in [MarkdownBlock.math("x"), .code(language: "mermaid", code: "graph TD\nA --> B")]
        {
          let (relay, env) = (TranscriptEnvironmentRelay(), TranscriptTableEnvironment())
          _ = relay.publish(Acts())
          var vals = Ctx().setting(\.markdownBlockIsOpen, true)
          env.values = relay.context(in: vals)
          let view = TranscriptTableBlockView.make(environment: env)
          _ = (win.show(view), view.show(fig, piece: 0, width: textCellWidth))
          let piece = try view.firstSubview(TranscriptPieceSlot.self)
          let orig = try req(piece.content as? RichBlockContent)
          env.values = relay.context(in: vals)
          await win.settleTasks()
          let kept = piece.content === orig
          vals.isDark = true
          env.values = relay.context(in: vals)
          let replaced = await win.waitUntil { piece.content !== orig }
          #expect(kept && replaced)
        }
        let (relay, env, urls) = (
          TranscriptEnvironmentRelay(), TranscriptTableEnvironment(), HostLog()
        )
        _ = relay.publish(Acts(openURL: { _ in urls.add("old") }))
        var vals = Ctx().setting(\.transcriptFocus, TFocus())
        env.values = relay.context(in: vals)
        let fitted = TranscriptTableFittedCell(environment: env)
        fitted.show(textCellRow(ans("e", "Earlier")), version: 1, width: textCellWidth)
        let col = try req(
          try fitted.firstSubview(TranscriptPieceSlot.self).content as? TranscriptRowColumn)
        let origCol = try req(col.content)
        win.show(NSView())
        vals.isDark = true
        env.values = relay.context(in: vals)
        await win.settleTasks()
        let keptOff = col.content === origCol
        win.show(fitted)
        let darkOK = await win.waitUntil { col.context.isDark && col.content !== origCol }
        let mounted = try req(col.content)
        _ = relay.publish(Acts(openURL: { urls.add($0.absoluteString) }))
        env.values = relay.context(in: vals)
        await win.settleTasks()
        let url = try reqURL("https://example.test/article")
        col.context.openURL(url)
        #expect(
          keptOff && darkOK && col.content === mounted && urls.entries == [url.absoluteString])
      }
      let (cell, sel) = (TCell(style: textCellStyle(raster: true)), rng(2, 4))
      cell.show(
        textCellRow(streamRow("Stable.\n\nStreaming selection")), version: 0, width: textCellWidth)
      let view = try req(cell.texts.first)
      view.textView.setSelectedRange(sel)
      cell.show(
        textCellRow(streamRow("Stable.\n\nStreaming selection grows.")), version: 1,
        width: textCellWidth)
      let keptLive = cell.texts.first === view && view.textView.selectedRange() == sel
      cell.show(
        textCellRow(ans("a-stream", "Stable.\n\nStreaming selection grows.", "r-stream")),
        version: 2, width: textCellWidth)
      let keptSet =
        cell.texts.first === view && !view.isStreaming && view.textView.selectedRange() == sel
      cell.show(textCellRow(streamRow("Other", "a-other")), version: 0, width: textCellWidth)
      #expect(
        keptLive && keptSet && cell.texts.first !== view
          && cell.texts.first?.textView.selectedRange().length == 0)
      let live = Live.of([streamRow("")])
      try await withSizedTable(live, 520, 820) { drv, ctrl in
        let (win, emptyRuns) = (drv.win, try textCell("a-stream", in: drv.win).runs.isEmpty)
        let phases: [(String, TranscriptTableCellKind)] = [
          ("Sending text", .text(.answer)),
          ("Sending text\n\n```mermaid\ngraph TD\nA --> B\n```", .hosted(.answer)),
          ("Build results", .text(.answer)),
        ]
        for (txt, kind) in phases {
          try await live.sync(win) { $0.rows = [streamRow(txt)] }
          let row = try ctrl.idx("a-stream")
          let real = try req(ctrl.realizedCell(at: row))
          #expect(real.kind == kind && ctrl.rowH(row) == real.idealHeight)
        }
        let intro = try req(try textCell("a-stream", in: win).texts.first)
        intro.textView.setSelectedRange(rng(0, 5))
        let pref =
          "Build results\n\n| \(rep("Wide heading ", 8)) | Second |\n| --- | --- |\n| item | one |"
        try await live.sync(win) { $0.rows = [streamRow(pref)] }
        let grid = try req(
          try textCell("a-stream", in: win).runs.compactMap { $0.view as? TranscriptTableGridView }
            .first)
        grid.grid.scrollTo(pos(48, 0))
        let offX = grid.grid.scrollX
        try await live.sync(win) {
          $0.rows = [ans("a-stream", pref + "\n| second | two |\n\nNotes follow.", "r-stream")]
        }
        let fin = try textCell("a-stream", in: win)
        #expect(
          emptyRuns && offX > 0 && fin.runs[1].view === grid && grid.grid.scrollX == offX
            && fin.texts.first === intro && intro.textView.selectedRange() == rng(0, 5))
      }
    }
  }

  @Suite("Transcript settings, session overview and turn rail", .serialized)
  @MainActor struct TranscriptSettingsOverviewAndRailTests {
    private final class RailHost: NativeLayoutView {
      private let obs = NativeObservation()
      private let surf = TurnRailSurface(frame: .zero)
      private var railH: CGFloat = 0
      init(
        name: EditedValue<String>, model: RailM, log: HostLog,
        older: @escaping @MainActor () -> Void
      ) {
        super.init(frame: .zero)
        addSubview(surf)
        obs.start {
          name.value
        } deliver: { [weak self] cur in
          guard let self else { return }
          let rail = TurnRail(
            model: model, jump: { log.add("\(cur) \($0)") }, preview: { "Reply to " + $0 },
            loadOlder: older)
          railH = rail.height
          _ = (surf.show(rail, environment: Ctx(view: self)), requestLayout())
        }
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      override func arrange(in rect: CGRect) {
        surf.place(in: CGRect(x: 0, y: 0, width: rect.width, height: railH))
      }
    }
    @Test func transcriptSettingsAndConversationScreen() async throws {
      let style = NativeValue.local("cli")
      let prefs = TranscriptPreferences(defaults: try makeScratchDefaults("transcript-settings"))
      prefs.style = .chat
      var env = Ctx().setting(\.windowTranscriptStyle, style)
      env.transcriptAppearance(from: prefs)
      let cliOn = env.transcriptAppearance.isCLI && env.transcriptWindow?.style == .cli
      style.value = ""
      env.transcriptAppearance(from: prefs)
      var stored = ""
      let (store, menu) = (TranscriptWindowStyleStore(), NSMenu())
      store.storage = NativeValue(get: { stored }, set: { stored = $0 })
      MacTabMenu.append(
        transcriptTitleMenuItems(
          .init(window: .init(style: .chat, preferences: prefs, window: store), openAppearance: nil)
        ),
        to: menu)
      try #require(menu.titles == ["Use CLI Style"])
      menu.performActionForItem(at: 0)
      let errDefs = try makeScratchDefaults("transcript-err")
      errDefs.set("invalid-style", forKey: TranscriptPreferences.styleKey)
      let errPrefs = TranscriptPreferences(defaults: errDefs)
      #expect(
        cliOn && !env.transcriptAppearance.isCLI && env.transcriptWindow?.style == .chat
          && stored == TranscriptStyle.cli.rawValue && prefs.style == .chat
          && errPrefs.readErrors.count == 1)
      let (sec, log, mode) = (
        TranscriptSettingsSection(preferences: errPrefs), HostLog(),
        NativeValue.local(SessionViewMode.chat)
      )
      let secView = sec.makeView(in: .init())
      var state = PreviewData.conversation
      state.terminal = .ready
      let draft = ComposerDraft(.local("Follow up"))
      var (comp, compActs) = (ComposerViewState(), ComposerActions(send: log.tap("send")))
      func makeScr() -> ConversationScreen {
        ConversationScreen(
          state: state, composer: comp, draft: draft, showsInspector: .constant(false), mode: mode,
          actions: .init(), composerActions: compActs,
          updateTerminal: { _, _ in log.add("update-terminal") },
          terminal: { _ in
            also({ log.add("make-terminal") }, NSTextField(labelWithString: "Live terminal"))
          })
      }
      try await withSlot(secView, width: 720, height: 520) { win in
        let view = makeScr().makeView()
        @MainActor func sync(_ next: SessionViewMode? = nil) {
          if let next { mode.value = next }
          _ = (makeScr().update(view, in: .init()), win.settle())
        }
        try await win.drive(
          .has(
            "Text size", "Chat shows your messages in bubbles on the right.",
            errPrefs.readErrors[0].description),
          .seg(1), .act { _ in sec.update(secView, in: .init()) }, .tick,
          .has("CLI font size", "CLI shows the conversation like a terminal."),
          .show(view), .exp(errPrefs.style == .cli && log.entries.isEmpty),
          .act { _ in sync(.terminal) }, .has("Live terminal"), .act { _ in sync() },
          .exp(log.take() == ["make-terminal", "update-terminal"]),
          .act { _ in sync(.chat) }, .not("Live terminal"))
      }
      makeScr().sendCommand()
      (comp.queue, comp.submitWithCommandReturn) = ([.init(id: "q1", text: "Queued")], false)
      (compActs.extras.queueDraft, compActs.extras.history.sendAllQueued) = (
        log.tap("queue-draft"), log.tap("send-all")
      )
      makeScr().sendCommand()
      var sum = try req(PreviewData.sessions.first)
      sum.isArchived = false
      state.summary = sum
      state.header.settings?.parentId = nil
      state.header.settings?.sideChatSourceId = nil
      var extras = ConversationExtras()
      extras.sessionActions.addNestedAgent = { log.add("nested:\($0.id)") }
      func chrome(_ cur: Conv, shared: Bool = false) -> SessionChrome {
        var ext = extras
        ext.menuContext.isShared = shared
        return SessionChrome(
          state: cur, extras: ext, actions: .init(), mode: .constant(.chat),
          showsInspector: .constant(false), inspectorTab: .constant(.files), fork: .constant(nil))
      }
      try req(chrome(state).addNestedAgentCommand)()
      var (arch, child) = (state, state)
      arch.summary?.isArchived = true
      child.header.settings?.parentId = "parent-1"
      #expect(
        log.take() == ["send", "queue-draft", "send-all", "nested:\(sum.id)"]
          && chrome(state, shared: true).addNestedAgentCommand == nil
          && chrome(arch).addNestedAgentCommand == nil && chrome(child).addNestedAgentCommand == nil
      )
    }
    @Test func sessionOverviewAndCostChip() async throws {
      let (native, docked) = (SessionOverviewListView(frame: .zero), NativeValue.local(false))
      var state = PreviewData.conversation
      state.sections = [usageSection()]
      let hiddenChip = SessionCostChip(state: state, costs: nil).makeView(in: .init()).isHidden
      let chipSlot = LiveSlot<NativeValue<Bool>?>(nil) { dock, env in
        SessionCostChip(state: state, costs: nil, docked: dock).makeView(
          in: env.setting(\.offersSessionOverview, true))
      }
      try await withSlot(native, width: 300, height: 240) { win in
        var rows = (0..<90).map {
          SessionOverviewRow(id: .agent("child-\($0)"), title: "Agent \($0)", value: "$0.01")
        }
        _ = (native.show(rows, environment: .init()), win.settle())
        let (scroll, table) = (try req(native.list.scrollView), native.list.tableView)
        _ = (scroll.scrollTo(pos(0, table.rect(ofRow: 40).minY + 5)), win.settle())
        let cell = try req(table.view(atColumn: 0, row: 40, makeIfNecessary: true))
        rows[40].value = "~$0.05"
        native.show(rows, environment: .init())
        let reusedOK =
          table.view(atColumn: 0, row: 40, makeIfNecessary: false) === cell
          && cell.axVal == "Estimated cost ~$0.05"
        rows.insert(.init(id: .tokens, title: "Tokens", value: "42"), at: 0)
        _ = (native.show(rows, environment: .init()), win.settle())
        let anchorOK = abs(scroll.scrollY - table.rect(ofRow: 41).minY - 5) < 1
        try await win.drive(
          .resz(200, 60), .show(chipSlot), .ctl(0), .wait,
          .exp(
            win.popoverViews.compactMap { $0 as? NSTableView }.first {
              $0.axID == "session-overview-table"
            }?.numberOfRows == 4),
          .act { chipSlot.show(docked, on: $0) }, .ctl(0),
          .exp(docked.value && win.popoverViews.isEmpty),
          .ctl(0), .exp(hiddenChip && reusedOK && anchorOK && !docked.value))
        try await withScratchDefaults("overview") { defs in
          let wideSlot = LiveSlot(false) { insp, _ in
            let chr = SessionChrome(
              state: PreviewData.conversation, extras: .init(), actions: .init(),
              mode: .constant(.chat),
              showsInspector: .constant(insp), inspectorTab: .constant(.files), fork: .constant(nil)
            )
            let side = WindowSidebarVisibility(defaults: defs)
            side.restore(isHidden: true)
            let env = Ctx().setting(\.offersSessionOverview, true).setting(\.settingsDefaults, defs)
              .setting(\.windowSidebarVisibility, side)
            return AppShell(
              sidebar: .init(list: .init(sessions: [])),
              selection: .constant(.session(chr.state.header.id)),
              searchText: .constant(""), actions: .init(sessions: .init())
            ) { _, inner in
              let view = SessionChromeView(content: NSView())
              view.update(chr, in: inner)
              return view
            }.makeView(in: env)
          }
          try await win.drive(
            .resz(1_280, 540), .act { await $0.showAsync(wideSlot) }, .has("Session overview"),
            .act { await wideSlot.showAsync(true, on: $0) }, .not("Session overview"))
        }
      }
    }
    @Test func turnRailInteractions() async throws {
      func tick(_ idx: Int) -> CGPoint {
        pos(Theme.Spacing.small + 8, TurnRail.fade + (CGFloat(idx) + 0.5) * TurnRail.pitch)
      }
      let (name, log, model) = (EditedValue("first"), HostLog(), RailM())
      var olderLoads = 0
      model.setTurns([
        .init(id: "u1", text: "Fix the bug"), .init(id: "u2", text: "And add tests"),
        .init(id: "u3", text: "Ship it"),
      ])
      try await withSlot(
        RailHost(name: name, model: model, log: log, older: { olderLoads += 1 }), width: 400,
        height: 300
      ) { win in
        let surf = try win.first(TurnRailSurface.self)
        @MainActor func shows(_ txt: String) -> Bool {
          win.drawnViews.compactMap { $0 as? NSTextField }.contains {
            $0.isDescendant(of: surf) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
              && $0.stringValue.contains(txt)
          }
        }
        @MainActor func hover(_ point: CGPoint?) throws {
          let loc = point.map {
            surf.convert(
              pos($0.x, win.host.isFlipped ? $0.y : win.host.bounds.height - $0.y), from: win.host)
          }
          _ = (try surf.hoveredByPointer(loc != nil, at: loc), win.settle())
        }
        try await win.drive(
          .act { try $0.click(tick(1)) }, .act { _ in name.value = "second" }, .run(),
          .act { try $0.click(tick(2)) }, .exp(log.take() == ["first u2", "second u3"]),
          .act { _ in (name.value, olderLoads) = ("first", 0) },
          .act { _ in model.setTurns(makeTurns(0..<80)) }, .run())
        let scroll = try win.first(TurnRailMacScroll.self)
        @MainActor func move(_ yPos: CGFloat) { _ = (scroll.scrollTo(pos(0, yPos)), win.settle()) }
        _ = (move(200), move(0))
        let noEarly = olderLoads == 0
        _ = (
          move(200), win.liveScroll(scroll, began: true), move(0),
          win.liveScroll(scroll, began: false)
        )
        try hover(tick(2))
        let hov2 = noEarly && olderLoads > 0 && shows("Turn 2") && shows("Reply to u2")
        scroll.scrollTo(pos(0, 10 * TurnRail.pitch))
        try await letTasksRun(win)
        let hov12 = shows("Turn 12") && !shows("Turn 2")
        try hover(nil)
        let cleared = !shows("Turn 12")
        _ = (
          win.resize(400, 400), model.setTurns(makeTurns(0..<512)), model.setActive("u256"),
          win.settle()
        )
        let ticks = { win.views(NSButton.self).filter { $0.axID.hasPrefix("turn-rail-tick-") } }
        let foc = try req(ticks().first { $0.axID == "turn-rail-tick-u256" })
        let (focOK, locFrame) = (win.focus(foc), foc.frame)
        _ = (model.setTurns(makeTurns(-50..<0) + model.turns), win.settle())
        try win.press(keyCode: 49, characters: " ")
        let railOK =
          hov2 && hov12 && cleared && focOK && ticks().count < 150 && foc.frame == locFrame
          && log.take() == ["first u256"]
        #expect(railOK)
      }
      let (hideM, sample) = (RailM(), makeTurns(0..<4))
      let nav = MacTranscriptNavigation.Buttons(frame: CGRect(x: 0, y: 0, width: 540, height: 320))
      let (surf, rail) = (
        nav.turns, TurnRail(model: hideM, jump: { _ in }, preview: { $0 }, loadOlder: {})
      )
      var env = Ctx().setting(\.layoutWidth, .regular)
      _ = (surf.mount(rail, in: nav, environment: env), hideM.setTurns(sample))
      let hitNil =
        surf.hitTest(pos(200, try surf.firstSubview(TurnRailMacScroll.self).frame.midY)) == nil
      let hidOne = also({ hideM.setTurns([sample[0]]) }, surf.isHidden && surf.subviews.isEmpty)
      let shown4 = also({ hideM.setTurns(sample) }, !surf.isHidden && surf.subviews.count == 1)
      env.layoutWidth = .compact
      surf.mount(rail, in: nav, environment: env)
      let compactOK =
        hitNil && hidOne && shown4 && hideM.surface == nil && surf.isHidden && surf.subviews.isEmpty
      #expect(compactOK)
    }
  }
#elseif os(iOS)
  @Suite("Mobile session overview and turn rail", .serialized)
  @MainActor struct MobileOverviewAndTurnRailTests {
    @Test func mobileOverviewCostsAndTurnRail() async throws {
      var rows =
        [
          SessionOverviewRow(id: .cost, title: "Session cost", value: "$12"),
          .init(id: .agents, title: "Sub-agents"),
        ]
        + (0..<100).map {
          SessionOverviewRow(id: .agent("child-\($0)"), title: "Agent \($0)", value: "~$0.10")
        }
      let host = MobileSessionOverviewTable(rows: rows).makeView()
      let scr = try InProcessWindow(view: host, width: 300, height: 360)
      defer { scr.close() }
      await scr.settle()
      let (table, tgt) = (
        try req(scr.views(UITableView.self).first), IndexPath(row: 60, section: 1)
      )
      table.setContentOffset(pos(0, table.rectForRow(at: tgt).minY + 3), animated: false)
      await scr.settle()
      let (cell, parked) = (try req(table.cellForRow(at: tgt)), table.contentOffset.y)
      rows[62].value = "$0.28"
      host.apply(MobileSessionOverviewTable(rows: rows), in: .init())
      await scr.settle()
      let updOK =
        table.cellForRow(at: tgt) === cell && cell.accessibilityValue == "Cost $0.28"
        && abs(table.contentOffset.y - parked) < 1
      rows.insert(.init(id: .model("example"), title: "Example model", value: "$0.15"), at: 1)
      host.apply(MobileSessionOverviewTable(rows: rows), in: .init())
      await scr.settle()
      #expect(updOK && abs(table.rectForRow(at: tgt).minY + 3 - table.contentOffset.y) < 2)
      var state = PreviewData.conversation
      state.sections = [
        usageSection(),
        .init(id: "child-1", title: "Sub-agent", summary: "", sessionId: "child-session"),
      ]
      let cases: [(AgentCostSource, (UITableView) -> Bool)] = [
        (
          .init { .success(["child-session": "~$0.04"]) },
          {
            $0.cellForRow(at: IndexPath(row: 0, section: 1))?.accessibilityValue
              == "Estimated cost ~$0.04"
          }
        ),
        (
          .init { .failure(LogReadFailure(message: "Timeout")) },
          { $0.numberOfRows(inSection: 1) == 2 }
        ),
      ]
      for (src, chk) in cases {
        let win = try InProcessWindow(
          view: SessionOverviewView(state: state, costs: src, close: {}).makeView(in: .init()),
          width: 320, height: 420)
        defer { win.close() }
        await win.settle(.milliseconds(200))
        #expect(chk(try req(win.views(UITableView.self).first)))
      }
      let (parent, surf, model) = (
        UIView(frame: CGRect(x: 0, y: 0, width: 600, height: 400)), TurnRailSurface(frame: .zero),
        RailM()
      )
      let src = TurnRail(model: model, jump: { _ in }, preview: { $0 }, loadOlder: {})
      var env = Ctx().setting(\.layoutWidth, .regular)
      _ = (
        surf.mount(src, in: parent, environment: env),
        model.setTurns((0..<10).map { .init(id: "\($0)", text: "Turn \($0)") })
      )
      let hitOK =
        surf.point(inside: pos(8, 200), with: nil) && !surf.point(inside: pos(80, 200), with: nil)
      env.layoutWidth = .compact
      surf.mount(src, in: parent, environment: env)
      let scroll = TurnRailMobileScroll()
      let win = try InProcessWindow(view: scroll, width: TurnRail.width, height: 288)
      defer { win.close() }
      let (doc, jumps) = (try req(win.views(TurnRailMobileTicks.self).first), HostLog())
      func show(_ items: [TranscriptTurn], _ active: String) {
        let rModel = RailM()
        rModel.setTurns(items)
        scroll.show(
          .init(
            turns: rModel.turns, indices: rModel.indices, activeID: active, hoveredID: nil,
            jump: { jumps.add($0) }, offsetChanged: { _ in }, loadOlder: {}), enabled: true,
          reduceMotion: true)
        scroll.layoutIfNeeded()
      }
      show((0..<1500).map { .init(id: "\($0)", text: "Turn \($0)") }, "750")
      let dist = try req(doc.accessibilityElement(at: 1490) as? UIAccessibilityElement)
      show((-100..<1500).map { .init(id: "\($0)", text: "Turn \($0)") }, "750")
      let pagedOK =
        doc.index(ofAccessibilityElement: dist) == 1590 && win.views(UIButton.self).count < 50
        && dist.accessibilityActivate() && jumps.entries == ["1490"]
      show(
        [
          .init(id: "dup", text: "First"), .init(id: "mid", text: "Middle"),
          .init(id: "dup", text: "Second"),
        ], "mid")
      let (first, third) = (
        try req(doc.accessibilityElement(at: 0) as? UIAccessibilityElement),
        try req(doc.accessibilityElement(at: 2) as? UIAccessibilityElement)
      )
      #expect(
        hitOK && surf.superview == nil && model.surface == nil && pagedOK
          && doc.accessibilityElementCount() == 3 && first !== third
          && doc.index(ofAccessibilityElement: first) == 0
          && doc.index(ofAccessibilityElement: third) == 2)
    }
  }
#endif
