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
typealias Acts = ConversationActions
typealias Conv = ConversationViewState
typealias TModel = TranscriptTableModel
typealias TRow = TranscriptTableRow
typealias TDisc = TranscriptDisclosures
typealias TFocus = TranscriptFocus
typealias RailM = TurnRailModel
nonisolated func det(_ id: String, _ txt: String, code: Bool = false) -> DetailSection {
  .init(id: id, title: id.capitalized, text: txt, isCode: code)
}
nonisolated func usr(_ id: String, _ txt: String = "A question") -> Row { TFix.user(id, txt) }
nonisolated func ans(_ id: String, _ txt: String = "An answer", _ rsp: String = "resp-1") -> Row {
  TFix.answer(id, txt, responseID: rsp)
}
nonisolated func tCall(
  _ id: String, _ title: String = "Bash", sum: String = "ls -la", dets: [DetailSection] = []
) -> Row { TFix.toolCall(id, title: title, summary: sum, details: dets) }
nonisolated func tRes(_ id: String, _ cid: String, out: String = "total 0", fail: Bool = false)
  -> Row
{ TFix.toolResult(id, callID: cid, output: out, isFailure: fail) }
nonisolated func actRow(
  _ kind: ActivityKind, _ id: String = "row", title: String = "Title", sum: String = "",
  dets: [DetailSection] = []
) -> Row { TFix.activityRow(kind, id: id, title: title, summary: sum, details: dets) }
nonisolated func conv(_ rows: [Row], status: TurnStatus = .idle, more: Bool = false) -> Conv {
  TFix.conv(rows, status: status, hasMore: more)
}
nonisolated func turns(_ cnt: Int, from first: Int = 0) -> [Row] {
  TFix.turns(cnt, startingAt: first)
}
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
{ [tCall(id, title), tRes("\(id)-r", id, out: out)] }
@MainActor func usageSection() -> EventSection {
  evtSec(
    "usage", "Usage", "", ("overview_cost", "Session cost", "$0.05"),
    ("overview_models", "Cost by model", "dear\t$0.05\nfree\t"),
    ("overview_tokens", "Tokens", "12400"))
}
@Suite("Native tool group disclosure across platforms") @MainActor
struct NativeToolGroupCrossPlatformTests {
  @Test func nativeGroupMembersAndDisclosure() throws {
    let (opened, env, disc) = (HostLog(), TranscriptTableEnvironment(), TDisc())
    let src = [usr("question")] + toolPair("read", "Read") + toolPair("search", "Grep")
    let row = try req(
      Memo().tableRows(for: conv(src), isCLI: false, offersOlder: false).first {
        $0.toolGroup != nil
      })
    var ents = try req(row.toolGroup).entries
    let links = WorkspaceFileLinks(
      root: { "/work/sample" }, home: { nil }, listFolder: { _ in .init(files: []) },
      open: { opened.add($0.path) })
    env.values = ctx(\.workspaceFileLinks, links)
    let kids = TranscriptToolGroupChildren(style: .init(environment: env), disclosures: disc)
    #if os(macOS)
      let scr = Win(NSView(), width: 300, height: 360)
      defer { scr.close() }
      (kids.frame, _) = (scr.host.bounds, scr.host.addSubview(kids))
      func tap(_ btn: NSButton) { btn.performClick(nil) }
    #else
      func tap(_ btn: UIButton) { btn.sendActions(for: .primaryActionTriggered) }
    #endif
    let args = det("arguments", #"{"file_path":"/work/sample/source.swift"}"#, code: true)
    ents[0].call = tCall("read", "Read", dets: [args])
    kids.show(ents, group: .init(id: "group", version: 0, width: 300), width: 300)
    let (first, initH) = (try req(kids.cards.first as? TranscriptToolChildCard), kids.idealHeight)
    tap(first.header.fileButton)
    let fileOK = opened.entries == ["source.swift"] && disc.madeChoice("tool-read") == nil
    tap(first.header.toggle)
    let sum = TranscriptToolSummaryCell(style: .init(environment: .init()), disclosures: disc)
    sum.show(row, version: 0, width: 280)
    let closed = sum.idealHeight
    tap(sum.header.toggle)
    chk(
      fileOK, disc.madeChoice("tool-read") == true, kids.idealHeight > initH,
      disc.madeChoice("tools-read") == true, sum.idealHeight > closed)
  }
}
#if os(macOS)
  typealias TCell = TranscriptTableTextCell
  typealias TCtrl = TranscriptTableController
  typealias TDrv = TranscriptScrollDriver
  typealias LRows = LiveRowsSource
  private typealias TEnv = TranscriptTableEnvironment
  private typealias TGrid = TranscriptTableGridView
  private typealias TMsg = TranscriptTableTextMessage
  let textCellWidth: CGFloat = 900
  @MainActor func ctx(_ acts: Acts) -> Ctx { ctx(\.conversationActions, acts) }
  extension LiveConversation {
    func sync(_ win: Win, _ edit: (inout Conv) -> Void = { _ in }) async throws {
      edit(&state)
      state.revision += 1
      try await letTasksRun(win)
    }
    func finishLoad(_ win: Win, page: [Row] = [], clearMore: Bool = false) async throws {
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
    var win: Win { screen }
    func run(_ msec: Int = 60) async throws { try await letTasksRun(screen, milliseconds: msec) }
    func drag(to offset: CGFloat) throws {
      let view = try req(scrollView)
      _ = (screen.liveScroll(view, began: true), move(to: offset))
      screen.liveScroll(view, began: false)
    }
  }
  extension OffscreenWindow {
    func visibleTranscriptButton(_ id: String) -> NSButton? {
      views(NSButton.self).first { $0.axID == id && $0.isVis }
    }
  }
  @MainActor func withTable(
    _ live: Live, width: CGFloat = textCellWidth, height: CGFloat = 500, rows: LRows? = nil,
    acts: Acts = .init(), env: Ctx = .init(), _ body: (TDrv, TCtrl) async throws -> Void
  ) async throws {
    try await withTranscript(width: width, height: height, actions: acts) { base in
      var vals = base
      if let focus = env.transcriptFocus { vals.transcriptFocus = focus }
      if let surf = env.decisionSurfaces { vals.decisionSurfaces = surf }
      if let links = env.taskMarkerLinks { vals.taskMarkerLinks = links }
      return TableTranscriptHost(conversation: live, actions: acts, rows: rows?.reader)
        .makeView(in: vals)
    } run: { win in
      try await letTasksRun(win, milliseconds: 200)
      try await body(TDrv(screen: win), tableController(of: win))
    }
  }
  @MainActor func withRows(
    _ rows: [Row], acts: Acts = .init(), env: Ctx = .init(),
    _ body: (Win, TCtrl) async throws -> Void
  ) async throws {
    try await withTable(Live.of(rows), height: 900, acts: acts, env: env) { drv, ctrl in
      try await body(drv.win, ctrl)
    }
  }
  @MainActor func tableController(of win: Win) throws -> TCtrl {
    let tbl = try req(TDrv(screen: win).scrollView?.documentView as? NSTableView)
    return try req(tbl.delegate as? TCtrl)
  }
  @MainActor func textCell(_ id: String, in win: Win) throws -> TCell {
    try tableController(of: win).cell(id, as: TCell.self)
  }
  @MainActor func textCellStyle(raster: Bool = false) -> TranscriptTableTextStyle {
    let env = TEnv()
    env.values = Ctx()
    let style = TranscriptTableTextStyle(environment: env)
    style.refresh()
    if raster { (style.surface, _) = (.raster, style.setScale(2)) }
    return style
  }
  @MainActor func segRow(_ seg: TurnSegment, dec: [String: MessageDecoration] = [:]) -> TRow {
    TRow(.segment(.init(segment: seg, decorations: dec, duration: nil)))
  }
  @MainActor func textCellRow(_ msg: Row) -> TRow {
    segRow(.item(.message(msg)), dec: [msg.id: .init()])
  }
  @Suite("Transcript table text cells, recycling and streaming", .serialized) @MainActor
  struct TranscriptTableTextCellTests {
    init() { Side.reset() }
    private func streamRow(_ txt: String, _ id: String = "a-stream") -> Row {
      Row(id: id, role: .assistant, text: txt, isStreaming: true, responseId: "r-stream")
    }
    @Test func rasterCellKindsPrewarmPoolAndGrids() async throws {
      let (style, rStyle) = (textCellStyle(), textCellStyle(raster: true))
      let answer = textCellRow(ans("a-drawn", "Drawn.\n\n- one\n- two"))
      let cell = TCell(style: rStyle)
      cell.show(answer, version: 0, width: textCellWidth)
      let firstView = cell.runs.first?.view as? MessageTextRasterView
      let released = also({ cell.releaseBitmaps() }, firstView?.isReleased == true)
      cell.show(answer, version: 0, width: textCellWidth)
      try await withRows([usr("u1", "Short?"), ans("a1", "Yes.\n\n- one", "r1")]) { _, ctrl in
        for (id, kind): (String, TranscriptTableCellKind) in [
          ("u1", .text(.userMessage)), ("a1", .text(.answer)), (TRow.footerID, .native(.footer)),
        ] {
          let row = try ctrl.idx(id)
          let real = try req(ctrl.realizedCell(at: row))
          chk(ctrl.cellKind(at: row) == kind, real.kind == kind, ctrl.rowH(row) == real.idealHeight)
        }
      }
      let (prewarm, pooled) = (MessageTextPrewarm(limit: 3), TCell(style: style))
      prewarm.focus(at: 100, direction: 1)
      prewarm.prioritize(["a", "b", "c"], at: [400, 150, 60])
      var pool = TranscriptTableCellPool()
      _ = (pooled.show(textCellRow(ans("a1")), version: 0, width: textCellWidth), pool.park(pooled))
      let hit = pool.take(id: "a1", kind: .text(.answer)) === pooled
      pool.park(pooled)
      let tblDoc = MessageTextFixture.document("| A | B | C |\n|---|---|---|\n| 1 | 2 | 3 |")
      let tblDrawn = MessageTextRaster.make(
        tblDoc.run, width: 80, scale: 2, style: try req(rStyle.rasterStyle))
      let overRun = TCell(style: rStyle).makeRun(tblDoc, raster: tblDrawn, width: 80)
      defer { overRun.release() }
      if case .live = overRun {} else { Issue.record("Expected live scrollable table") }
      let (spare, other) = (TCell(style: style), TCell(style: style))
      let small = "| Name | Value |\n| --- | --- |\n| Before | 1 |"
      spare.show(textCellRow(ans("g1", small)), version: 0, width: 340)
      let grid = try req(spare.runs.first?.view as? TGrid)
      let parked = also({ spare.releaseContent() }, style.spareGrid === grid)
      other.show(textCellRow(ans("g2", small)), version: 0, width: 340)
      let codeCell = TCell(style: rStyle)
      codeCell.show(
        textCellRow(ans("code", "```swift\nlet v = 1\n```")), version: 0, width: textCellWidth)
      let drawnCode = try req(codeCell.runs.first?.view as? MessageTextRasterView)
      let codeBlk = try req(drawnCode.document.run.chrome.keys.first)
      codeCell.showLive(drawnCode.document, block: codeBlk, wraps: false)
      chk(
        firstView != nil, released, cell.runs.first?.view === firstView,
        prewarm.pendingTexts == ["b", "c", "a"], hit,
        pool.take(id: "a1", kind: .hosted(.answer)) == nil,
        pool.take(id: "a2", kind: .text(.answer)) === pooled, parked,
        other.runs.first?.view === grid,
        (codeCell.texts.first?.chromeViews[codeBlk] as? MessageCodeHeaderView)?.wrapsLines == false)
    }
    @Test func lazyEnvironmentStreamingSelectionAndTransitions() async throws {
      try await withSlot(width: textCellWidth, height: 240) { win in
        let (relay, env, urls) = (TranscriptEnvironmentRelay(), TEnv(), HostLog())
        _ = relay.publish(Acts(openURL: { _ in urls.add("old") }))
        var vals = ctx(\.markdownBlockIsOpen, true).setting(\.transcriptFocus, TFocus())
        env.values = relay.context(in: vals)
        let blockView = TranscriptTableBlockView.make(environment: env)
        _ = (win.show(blockView), blockView.show(.math("x"), piece: 0, width: textCellWidth))
        let piece = try blockView.firstSubview(TranscriptPieceSlot.self)
        let origBlock = try req(piece.content as? RichBlockContent)
        let fitted = TranscriptTableFittedCell(environment: env)
        fitted.show(textCellRow(ans("e", "Earlier")), version: 1, width: textCellWidth)
        let col = try req(
          fitted.firstSubview(TranscriptPieceSlot.self).content as? TranscriptRowColumn)
        let origCol = try req(col.content)
        vals.isDark = true
        env.values = relay.context(in: vals)
        let blockReplaced = await win.waitUntil { piece.content !== origBlock }
        let keptOff = col.content === origCol
        win.show(fitted)
        let darkOK = await win.waitUntil { col.context.isDark && col.content !== origCol }
        _ = relay.publish(Acts(openURL: { urls.add($0.absoluteString) }))
        env.values = relay.context(in: vals)
        await win.settleTasks()
        let url = try reqURL("https://example.test/article")
        col.context.openURL(url)
        chk(blockReplaced, keptOff, darkOK, urls.entries == [url.absoluteString])
      }
      let (cell, sel) = (TCell(style: textCellStyle(raster: true)), rng(2, 4))
      cell.show(textCellRow(streamRow("Stable.\n\nSelection")), version: 0, width: textCellWidth)
      let view = try req(cell.texts.first)
      view.textView.setSelectedRange(sel)
      cell.show(
        textCellRow(ans("a-stream", "Stable.\n\nSelection grows.", "r-stream")), version: 1,
        width: textCellWidth)
      let keptSet =
        cell.texts.first === view && !view.isStreaming && view.textView.selectedRange() == sel
      cell.show(textCellRow(streamRow("Other", "a-other")), version: 0, width: textCellWidth)
      chk(keptSet, cell.texts.first !== view)
      let live = Live.of([streamRow("")])
      try await withTable(live, width: 520, height: 820) { drv, ctrl in
        for (txt, kind): (String, TranscriptTableCellKind) in [
          ("Sending text", .text(.answer)),
          ("Sending text\n\n```mermaid\ngraph TD\nA --> B\n```", .hosted(.answer)),
          ("Build results", .text(.answer)),
        ] {
          try await live.sync(drv.win) { $0.rows = [streamRow(txt)] }
          let row = try ctrl.idx("a-stream")
          let real = try req(ctrl.realizedCell(at: row))
          chk(real.kind == kind, ctrl.rowH(row) == real.idealHeight)
        }
      }
    }
  }
  @Suite("Transcript settings, session overview and turn rail", .serialized) @MainActor
  struct TranscriptSettingsOverviewAndRailTests {
    @Test func transcriptSettingsOverviewAndTurnRail() async throws {
      let errDefs = try makeDefs("transcript-err")
      errDefs.set("invalid-style", forKey: TranscriptPreferences.styleKey)
      let errPrefs = TranscriptPreferences(defaults: errDefs)
      let sec = TranscriptSettingsSection(preferences: errPrefs)
      let (log, mode, secView) = (HostLog(), nval(SessionViewMode.chat), sec.makeView(in: .init()))
      var state = PData.conversation
      (state.terminal, state.sections) = (.ready, [usageSection()])
      let draft = ComposerDraft(.local("Follow up"))
      var (comp, compActs) = (ComposerViewState(), ComposerActions(send: log.tap("send")))
      func makeScr() -> ConversationScreen {
        ConversationScreen(
          state: state, composer: comp, draft: draft, showsInspector: .constant(false), mode: mode,
          actions: .init(), composerActions: compActs,
          updateTerminal: { _, _ in log.add("update-terminal") },
          terminal: { _ in also({ log.add("make-terminal") }, lbl("Live terminal")) })
      }
      let (native, docked) = (SessionOverviewListView(frame: .zero), nval(false))
      let chipSlot = LiveSlot<NativeValue<Bool>?>(nil) { dock, env in
        SessionCostChip(state: state, costs: nil, docked: dock)
          .makeView(in: env.setting(\.offersSessionOverview, true))
      }
      let (model, olderLoads) = (RailM(), Val(0))
      model.setTurns([
        .init(id: "u1", text: "Fix"), .init(id: "u2", text: "Test"), .init(id: "u3", text: "Ship"),
      ])
      let surf = TurnRailSurface(frame: .zero)
      let rail = TurnRail(
        model: model, jump: { log.add("jump \($0)") }, preview: { "Reply to " + $0 },
        loadOlder: { olderLoads.value += 1 })
      func tick(_ idx: Int) -> CGPoint {
        pos(Theme.Spacing.small + 8, TurnRail.fade + (CGFloat(idx) + 0.5) * TurnRail.pitch)
      }
      try await withSlot(secView, width: 720, height: 520) { win in
        let view = makeScr().makeView()
        @MainActor func sync(_ next: SessionViewMode? = nil) {
          if let next { mode.value = next }
          _ = (makeScr().update(view, in: .init()), win.settle())
        }
        var rows = [SessionOverviewRow(id: .agent("c0"), title: "Agent 0", value: "$0.01")]
        try await win.drive(
          .has("Text size", errPrefs.readErrors[0].description), .seg(1),
          .run { sec.update(secView, in: .init()) }, .tick, .has("CLI font size"), .show(view),
          .run { sync(.terminal) }, .has("Live terminal"), .run { sync() },
          log.got(["make-terminal", "update-terminal"]), .run { sync(.chat) },
          .not("Live terminal"), .resz(300, 240), .show(native),
          .run { native.show(rows, environment: .init()) }, .tick)
        let table = native.list.tableView
        let cell = try req(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        rows[0].value = "~$0.05"
        native.show(rows, environment: .init())
        let reusedOK =
          table.view(atColumn: 0, row: 0, makeIfNecessary: false) === cell
          && cell.axVal == "Estimated cost ~$0.05"
        surf.show(rail, environment: Ctx(view: win.host))
        surf.frame = box(0, 0, 400, rail.height)
        try await win.drive(
          .resz(200, 60), .show(chipSlot), .ctl(0), .wait,
          .exp(
            win.popoverViews.compactMap { $0 as? NSTableView }
              .first { $0.axID == "session-overview-table" }?.numberOfRows == 4),
          .act { chipSlot.show(docked, on: $0) }, .ctl(0),
          .exp(docked.value && win.popoverViews.isEmpty), .ctl(0),
          .exp(reusedOK && !docked.value), .resz(400, 300), .show(surf),
          .act { try $0.click(tick(1)) }, log.got(["jump u2"]),
          .run { model.setTurns(makeTurns(0..<60)) }, .run())
        let scroll = try win.first(TurnRailMacScroll.self)
        _ = (
          scroll.scrollTo(pos(0, 200)), win.settle(), win.liveScroll(scroll, began: true),
          scroll.scrollTo(.zero), win.settle(), win.liveScroll(scroll, began: false)
        )
        chk(olderLoads.value > 0)
      }
      makeScr().sendCommand()
      (comp.queue, comp.submitWithCommandReturn) = ([.init(id: "q1", text: "Queued")], false)
      (compActs.extras.queueDraft, compActs.extras.history.sendAllQueued) = (
        log.tap("queue-draft"), log.tap("send-all")
      )
      makeScr().sendCommand()
      var sum = try req(PData.sessions.first)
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
      chk(
        log.take() == ["send", "queue-draft", "send-all", "nested:\(sum.id)"],
        chrome(state, shared: true).addNestedAgentCommand == nil)
    }
  }
#elseif os(iOS)
  @Suite("Mobile session overview and turn rail", .serialized) @MainActor
  struct MobileOverviewAndTurnRailTests {
    @Test func mobileOverviewCostsAndTurnRail() async throws {
      var rows = [
        SessionOverviewRow(id: .cost, title: "Session cost", value: "$12"),
        .init(id: .agents, title: "Sub-agents"),
        .init(id: .agent("child-0"), title: "Agent 0", value: "~$0.10"),
      ]
      let host = MobileSessionOverviewTable(rows: rows).makeView()
      let scr = try InProcessWindow(view: host, width: 300, height: 360)
      defer { scr.close() }
      await scr.settle()
      let table = try req(scr.views(UITableView.self).first)
      let tgt = IndexPath(row: 0, section: 1)
      let cell = try req(table.cellForRow(at: tgt))
      rows[2].value = "$0.28"
      _ = (host.apply(MobileSessionOverviewTable(rows: rows), in: .init()), await scr.settle())
      let updOK = table.cellForRow(at: tgt) === cell && cell.accessibilityValue == "Cost $0.28"
      var state = PData.conversation
      state.sections = [
        usageSection(),
        .init(id: "child-1", title: "Sub-agent", summary: "", sessionId: "child-session"),
      ]
      let costWin = try InProcessWindow(
        view: SessionOverviewView(
          state: state, costs: .init { .success(["child-session": "~$0.04"]) }, close: {}
        ).makeView(in: .init()), width: 320, height: 420)
      defer { costWin.close() }
      await costWin.settle(.milliseconds(200))
      let costOK =
        try req(costWin.views(UITableView.self).first)
        .cellForRow(at: IndexPath(row: 0, section: 1))?.accessibilityValue
        == "Estimated cost ~$0.04"
      let (parent, surf, model) = (
        UIView(frame: box(0, 0, 600, 400)), TurnRailSurface(frame: .zero), RailM()
      )
      let src = TurnRail(model: model, jump: { _ in }, preview: { $0 }, loadOlder: {})
      var env = ctx(\.layoutWidth, .regular)
      _ = (surf.mount(src, in: parent, environment: env), model.setTurns(makeTurns(0..<10)))
      let hitOK =
        surf.point(inside: pos(8, 200), with: nil) && !surf.point(inside: pos(80, 200), with: nil)
      env.layoutWidth = .compact
      surf.mount(src, in: parent, environment: env)
      let scroll = TurnRailMobileScroll()
      let win = try InProcessWindow(view: scroll, width: TurnRail.width, height: 288)
      defer { win.close() }
      let (doc, jumps, rModel) = (
        try req(win.views(TurnRailMobileTicks.self).first), HostLog(), RailM()
      )
      rModel.setTurns([
        .init(id: "dup", text: "First"), .init(id: "mid", text: "Middle"),
        .init(id: "dup", text: "Second"),
      ])
      scroll.show(
        .init(
          turns: rModel.turns, indices: rModel.indices, activeID: "mid", hoveredID: nil,
          jump: { jumps.add($0) }, offsetChanged: { _ in }, loadOlder: {}),
        enabled: true, reduceMotion: true)
      scroll.layoutIfNeeded()
      let third = try req(doc.accessibilityElement(at: 2) as? UIAccessibilityElement)
      chk(
        updOK, costOK, hitOK, surf.superview == nil, doc.accessibilityElementCount() == 3,
        third.accessibilityActivate(), jumps.entries == ["dup"])
    }
  }
#endif
