import CoreFoundation
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif
@MainActor private func benchRows(_ cnt: Int) -> [Row] {
  (1...cnt).flatMap { idx in
    let rsp = "r\(idx)"
    return [
      Row(id: "u\(idx)", role: .user, text: "Step \(idx)", responseId: "t\(idx)"),
      Row(
        id: "c\(idx)", role: .tool, activity: .init(kind: .toolCall, title: "bash"),
        callId: "call\(idx)", responseId: rsp),
      Row(
        id: "o\(idx)", role: .tool,
        activity: .init(kind: .toolResult, title: "bash", summary: "ok"), callId: "call\(idx)",
        responseId: rsp), TFix.answer("a\(idx)", "## Step \(idx)\n\nCalls `process(batch:)`.", responseID: rsp),
    ]
  }
}
@Suite("Transcript layout, turns, memoization and domain rules") @MainActor
struct TranscriptLayoutAndDomainTests {
  private let sampleRows = [
    TFix.user("u1", "Fix the bug"), TFix.answer("a1", "Looking", responseID: "r1"), TFix.user("u2", "And add tests"),
    Row(id: "a2", role: .assistant, text: "On it", isStreaming: true, responseId: "r2"),
  ]
  private func call(_ id: String, cid: String? = nil, title: String = "Bash", rsp: String? = "r")
    -> Row
  {
    .init(
      id: id, role: .tool, activity: .init(kind: .toolCall, title: title), callId: cid ?? id,
      responseId: rsp)
  }
  private func res(_ id: String, cid: String? = nil, rsp: String? = "r") -> Row {
    .init(
      id: "\(id)-result", role: .tool, activity: .init(kind: .toolResult, title: "Output"),
      callId: cid ?? id, responseId: rsp)
  }
  @Test func toolGroupingWorkedFoldsMemoizationAndRelay() throws {
    let grouped = TranscriptLayout.items(for: [
      Row(
        id: "res", role: .tool, activity: .init(kind: .resource, title: "Terminal"),
        isActivityOnly: true), TFix.user("u1", "Hi"), call("c1", cid: "a", title: "c1", rsp: nil),
      call("c2", cid: "b", title: "c2", rsp: nil),
      Row(id: "r1", role: .tool, activity: .init(kind: .toolResult, title: "r1"), callId: "a"),
      TFix.answer("a1", "Done", responseID: "r"),
    ])
    let settled = TurnLayout.segments(TranscriptLayout.items(for: [
      TFix.user("u", "Hi"), call("c1"), res("c1"),
      Row(id: "think", role: .tool, activity: .init(kind: .reasoning, title: "R"), responseId: "r"),
      Row(
        id: "err", role: .tool, activity: .init(kind: .error, title: "E", isFailure: true),
        responseId: "r"), TFix.answer("a1", "Done", responseID: "r"),
    ]), isRunning: false)
    guard case .tools(_, let ents) = grouped[1],
      case .worked(_, let rsp, let wItems, let isLive) = settled[1]
    else {
      Issue.record("expected tool group and worked fold")
      return
    }
    let notice = TFix.activityRow(
      .systemNotice, id: "n1", title: "Timer fired", status: "timer_fired")
    let noticed = TurnLayout.segments(
      TranscriptLayout.items(for: [TFix.user("u"), TFix.toolCall("c1"), TFix.answer("a1"), notice, TFix.toolCall("c2"), TFix.answer("a2")]),
      isRunning: false)
    var taskM = TFix.activityRow(
      .taskMarker, id: "task", title: "Started", summary: "Explore", status: "delegated",
      details: [det("session", "child-1", code: true)])
    taskM.responseId = "subagent_task"
    var timed = [TFix.toolCall("first"), taskM, TFix.toolCall("second"), TFix.answer("answer")]
    for (idx, sec) in [0.0, 4.0, 5.0, 10.0].enumerated() { timed[idx].createdAt = epoch(sec) }
    let (memo, dMemo) = (Memo(), Memo())
    var state = TFix.conv(sampleRows, status: .running)
    _ = (memo.entries(for: state), memo.entries(for: TFix.conv(sampleRows, status: .running)))
    let comps1 = memo.computations
    state.rows[3].text += " now"
    var dRows = benchRows(4)
    let lastIdx = dRows.count - 1
    dRows[lastIdx].isStreaming = true
    var dState = TFix.conv(dRows, status: .running)
    dState.turnDurations = ["r3": 4]
    _ = dMemo.entries(for: dState)
    dState.rows[lastIdx].text += " more"
    let streamBlks = dMemo.blocks(for: dState)
    let reused = dMemo.prefixReuses
    (dState.rows[lastIdx].isStreaming, dState.header.status) = (false, .idle)
    var steer = TFix.conv([
      TFix.user("u1", "Fix"), TFix.answer("a1", "Start", responseID: "r1"), TFix.user("u2", "Tests"), TFix.answer("a2", "Done", responseID: "r1"),
    ])
    steer.turnDurations = ["r1": 30]
    let sEnts = Memo().entries(for: steer)
    let (relay, opened) = (TranscriptEnvironmentRelay(), HostLog())
    var links: [URL] = []
    _ = relay.publish(
      Acts(
        openSession: { opened.add("old \($0)") },
        openURL: { _ in links.append(URL(filePath: "/x")) }))
    let openURL = relay.openURL
    let pub = relay.publish(
      Acts(openSession: { opened.add("new \($0)") }, openURL: { links.append($0) }))
    let url = try reqURL("https://example.com")
    _ = (pub.openSession?("child"), openURL(url))
    let tState = TFix.conv(
      [TFix.user("u1", "Checks"), call("c1", rsp: "r1"), res("c1", rsp: "r1"), TFix.answer("a1", "Ok", responseID: "r1")],
      hasMore: true)
    let chat = Memo().tableRows(for: tState, isCLI: false, offersOlder: true)
    let cli = Memo().tableRows(for: tState, isCLI: true, offersOlder: false)
    chk(
      grouped.map(\.id) == ["u1", "tools:c1", "a1"], ents.map(\.id) == ["c1", "c2"],
      !ents[0].isRunning, ents[1].isRunning,
      settled.map(\.id) == ["u", "worked:tools:c1", "err", "a1"], rsp == "r",
      wItems.map(\.id) == ["tools:c1", "think"], !isLive,
      noticed.map(\.id) == ["u", "worked:tools:c1", "a1", "n1", "worked:tools:c2", "a2"],
      TurnLayout.workDurations(
        TurnLayout.segments(TranscriptLayout.items(for: timed), isRunning: false),
        byResponse: ["resp-1": 10], timestamps: ["task": epoch(50)])
        == ["tools:first": 4, "tools:second": 6],
      TranscriptLayout.items(for: toolPair("ok", "mcp__omnigent__sys_journal_write_status", out: #"{"ok": true}"#))
        .isEmpty,
      comps1 == 1, memo.entries(for: state).map(\.segment) == TranscriptView.segments(for: state),
      memo.computations == 2, reused == 1, streamBlks.contains { $0.id == "footer:a3" },
      !streamBlks.contains { $0.id == "footer:a4" },
      dMemo.blocks(for: dState).contains { $0.id == "footer:a4" },
      sEnts.first { $0.id == "a1" }?.decorations["a1"]?.workedFor == nil,
      sEnts.first { $0.id == "a2" }?.decorations["a2"]?.workedFor == 30,
      relay.publications == 1, opened.entries == ["new child"], links == [url],
      chat.contains { $0.kind == .worked }, !chat.contains { $0.kind == .cliFooter },
      cli.contains { $0.kind == .cliFooter })
  }
  @Test func toolRunsOutboundActionsAndQuotes() throws {
    let start = epoch(1_700_000_000)
    var rows = ["one", "two", "three", "four"].flatMap { [call($0), res($0)] } + [call("five")]
    rows[rows.count - 1].isStreaming = true
    rows[rows.count - 1].activity?.status = "in_progress"
    var (runs, reopen) = (ToolRunPresentation(), ToolRunPresentation())
    let live = runs.segments(for: rows, timestamps: [:], isRunning: true, now: start)
    guard case .item(.toolFragment(.summary(let older))) = live.first,
      case .item(.toolFragment(.execution(let active))) = live.last
    else {
      Issue.record("Expected summary and active execution")
      return
    }
    rows += [TFix.answer("reply", "Done", responseID: "r"), res("five")]
    var firstT = ToolEntry(call: call("first"), result: res("first"))
    firstT.call?.createdAt = start
    firstT.result?.createdAt = start.addingTimeInterval(3)
    typealias OutMsg = OutboundSessionMessage
    func outbound(
      _ tool: String = "sys_session_message",
      args: String = #"{"session_id":"target","message":"First"}"#, rec: String? = nil
    ) -> ToolEntry {
      .init(
        call: Row(
          id: "send", role: .tool,
          activity: .init(
            kind: .toolCall, title: tool, details: [det("session-message-input", args)]),
          callId: "send", responseId: "r"),
        result: rec.map {
          Row(
            id: "done", role: .tool,
            activity: .init(
              kind: .toolResult, title: "Out", details: [det("session-message-receipt", $0)]),
            callId: "send", responseId: "r")
        })
    }
    let refOut = try req(OutMsg(entry: outbound(rec: #"{"denied":true,"reason":"Policy"}"#)))
    var outRuns = ToolRunPresentation()
    let callRow = try req(outbound().call)
    let forking = Acts(
      forkFrom: { _ in },
      messageURL: { URL(string: "https://omnigent.example.com/c/s?message=\($0.id)") })
    let answer = TFix.answer("a1", "Done.", responseID: "resp_1")
    var (stream, refused, editActs, quoteActs) = (answer, Acts(), Acts(), Acts())
    let (edited, quotes) = (HostLog(), HostLog())
    (
      stream.isStreaming, refused.forkUnavailableReason, editActs.editSentMessage, editActs.viewerID
    ) =
      (true, "Only the owner", { edited.add($0.text) }, "ada")
    (quoteActs.replyWithSelection, quoteActs.askInSideChat) = (quotes.tap("r"), quotes.tap("a"))
    let editItems = MessageActionItem.items(
      for: Row(id: "u1", role: .user, text: "Fix it", author: "ada"), actions: editActs)
    editItems[1].perform()
    for item in MessageActionItem.quoteItems(for: TFix.answer("a1", "  Done.\n", responseID: "r1"), actions: quoteActs)
    { item.perform() }
    chk(
      live.map(\.id) == ["tool-summary:one", "tool:three", "tool:four", "tool:five"],
      older.map(\.id) == ["one", "two"],
      ToolExecutionTime.duration(of: active, now: start.addingTimeInterval(1.5)) == 1.5,
      reopen.segments(for: rows, timestamps: [:], isRunning: false).first?.id == "worked:tools:one",
      ToolGroupTiming([firstT])?.label(at: start.addingTimeInterval(8)) == "3.0s",
      ([0.5, 1.25, 64, 3_725] as [Double]).map(ToolExecutionTime.label) == [
        "500ms", "1.3s", "1m 4s", "1h 2m",
      ],
      OutMsg(entry: outbound("mcp__omnigent__sys_session_message", rec: #"{"queued":false}"#))?
        .status == .sent, (refOut.status, refOut.error) == (.refused, "Policy"),
      OutMsg(entry: outbound(rec: #"{"error":"Disconnected","queued":true}"#))?.status
        == .unconfirmed,
      outRuns.segments(for: [callRow], timestamps: [:], isRunning: true).first.flatMap {
        seg -> OutMsg? in
        guard case .item(.toolFragment(.execution(let ent))) = seg else { return nil }
        return OutMsg(entry: ent)
      }?.status == .sending,
      MessageActionItem.items(for: answer, actions: forking).map(\.kind) == [.copy, .fork, .link],
      !MessageActionItem.items(for: stream, actions: forking).map(\.kind).contains(.fork),
      MessageActionItem.items(for: answer, actions: refused).first { $0.kind == .fork }?
        .unavailableReason == "Only the owner",
      editItems.map(\.kind) == [.copy, .edit], edited.entries == ["Fix it"],
      quotes.entries == ["r Done.", "a Done."])
  }
  @Test func diffsFollowSubagentsFindPromptsAndOverview() throws {
    let writeArgs = #"{"file_path":"/tmp/n.md","content":"one\ntwo"}"#
    let doc = ToolDiffDocument()
    let font = NativeFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    let dLines = try req(DiffSummary.parse("@@ -1 +1 @@\n-previous\n+" + rep("👩🏽‍💻 next ", 20) + "\n"))
      .lines.dropFirst()
    let shown = doc.show(dLines, font: font, in: Ctx())
    let (ideal, narrow) = (doc.measure(wrappingAt: nil), doc.measure(wrappingAt: 125))
    let plan = SmartRoutingPlan.read(
      arguments: #"{"tasks":[{"title":"Fix","agents":[{"agent":"codex"}]}]}"#,
      output:
        #"{"recommendations":[{"title":"Fix","model":"example-opus-4","rationale":"Hard","agent":"claude"}]}"#
    )
    var (subState, follow) = (PData.subagentConversation, TranscriptFollow())
    _ = (
      follow.scrollPhaseChanged(isUserScrolling: true), follow.geometryChanged(isNearBottom: false)
    )
    let awayF =
      !follow.scrollPhaseChanged(isUserScrolling: false) && follow.showsJumpToLatest
      && !follow.contentChanged() && follow.hasUnseenOutput
    subState.decisionPhases[PData.subagentCommand.id] = .answered(summary: "Approved")
    let found = TranscriptFind.matchingRows(
      [
        TFix.user("a", "CAFÉ"),
        Row(
          id: "b", role: .assistant, attachments: [.init(id: "f", kind: .file, title: "cafe.txt")]),
        Row(id: "d", role: .tool, text: "Cafe", isActivityOnly: true),
      ], query: "cafe")
    let find = TranscriptFind()
    (find.query, _) = ("cafe", find.show())
    let firstSel = also(
      { _ = (find.accept(found, for: "cafe"), find.step(forward: false)) }, find.selected)
    find.close()
    func failSt(_ fail: String?, _ err: String?, _ row: String? = nil) -> Conv {
      var head = PData.header
      head.failureMessage = fail
      return Conv(
        header: head,
        rows: row.map {
          [TFix.activityRow(.error, id: "f", title: "E", summary: $0, isFailure: true)]
        } ?? [],
        errorMessage: err)
    }
    let prompt = UserPrompt.parse("Fix this\n[Attached: src/main.rs:3-9]\n[Attached file: docs/]\n")
    let replies = [QuestionReply(question: "Color?", answer: "Blue"), .init(answer: "**Large**")]
    let repSrc = try req(QuestionReplyMarkdown.text(replies))
    let ovRead = SessionOverviewReading(usageSection())
    let ovRows = SessionOverviewRow.rows(
      usage: ovRead,
      changes: WorkspaceChanges(
        files: [
          WorkspaceChangedFile(
            path: "notes", status: .modified, size: nil, modifiedAt: nil, linesAdded: 2,
            linesRemoved: 4)
        ],
        totals: WorkspaceChangeTotals(
          created: 0, modified: 1, deleted: 0, linesAdded: 2, linesRemoved: 4),
        hasMore: false),
      children: [EventSection(id: "child-row", title: "Reviewer", summary: "", sessionId: "child")],
      tags: ["child": "~$0.02"], failure: "Offline")
    chk(
      DiffSummary.parse(PData.patch).map { ($0.added, $0.removed) == (4, 3) } == true,
      ToolEditDiff.diff(
        tool: "edit", arguments: #"{"path":"a.ts","oldText":"x","newText":"y"}"#, output: nil
      )
      .map { ($0.files, $0.added, $0.removed) == (["a.ts"], 1, 1) } == true,
      ToolEditDiff.diff(
        tool: "Write", arguments: writeArgs, output: "File created successfully at: /tmp/n.md")?
        .added == 2,
      ToolFieldOutput(" { \"count\": 1 } ") == .grid([.init(key: "count", value: .scalar("1"))]),
      shown, ideal.width > narrow.width, narrow.height > ideal.height,
      (plan.isSized, plan.tasks.first?.model) == (true, "example-opus-4"),
      SmartRoutingPlan.shortModelName("example-sonnet-4") == "sonnet",
      SubagentGroup(state: PData.subagentConversation)?.children.first { $0.id == "sess_c3" }?
        .status == .needsYou,
      SubagentGroup(state: subState)?.children.first { $0.id == "sess_c3" }?.status == .working,
      awayF, found == ["a", "b"], firstSel == "b", find.selected == nil,
      DesignRequest.parse(
        "Now\n\n---\n[Design Mode \u{2014} modify this element in the browser preview]\nElement: <Btn>\nCSS selector: button.primary\n---"
      )?.element == "button.primary",
      ExecutionStreamLogView.merged(
        [],
        (0..<600).map {
          .init(index: UInt64($0), receivedAt: epoch(0), compact: "{}", pretty: "{}")
        }
      )
      .count == ExecutionStreamLogView.limit,
      TranscriptFailures(failSt("boom", "boom")).sessionError == nil,
      TranscriptFailures(failSt("boom", "boom", "boom")).turnFailure == nil,
      ErrorRowView.forkLabel(code: "workspace_missing") == "Continue in Another Directory\u{2026}",
      prompt.text == "Fix this", prompt.mentions.count == 2,
      UserPrompt.collapsed(rep("b", 12_001))?.count == 12_000,
      QuestionReplyMarkdown.replies(in: repSrc) == replies,
      !BrowserTargetState(choice: .remote, localUnavailableReason: BrowserTargetState.ownerOnly)
        .allows(.local),
      (ovRead.cost, ovRead.tokens) == ("$0.05", 12_400),
      ovRows.first { $0.id == .agent("child-row") }?.spokenValue == "Estimated cost ~$0.02")
  }
}
@Suite("Transcript table model, pacer, navigation and turn rail logic") @MainActor
struct TranscriptTableModelAndPacerTests {
  @Observable final class PacerStore {
    var rows: [Row] = []
    var revision: UInt64 = 0
    func append(_ txt: String) {
      rows.append(Row(id: "r\(rows.count)", role: .assistant, text: txt))
      revision += 1
    }
    func prepend(_ id: String) { (rows, revision) = ([TFix.user(id, id)] + rows, revision + 1) }
    var reader: LiveTranscriptRows { .init { (self.rows, self.revision) } }
  }
  private func rows(_ state: Conv, memo: Memo = Memo()) -> TranscriptTableRows {
    memo.tableRows(for: state, isCLI: false, offersOlder: true)
  }
  @Test func tableModelHeightsOffsetsPacerAndTurnRail() async throws {
    var (model, cur) = (TModel(), TFix.conv(TFix.turns(2)))
    _ = model.replaceRows(rows(cur))
    let (setW, ansIdx) = (model.setWidth(600), try req(model.index(of: "a1")))
    let est = model.provideHeight(at: ansIdx)
    let recOK = model.record(est + 80, at: ansIdx) && !model.record(est + 80, at: ansIdx)
    cur.rows[3].text += "\n\nMore"
    let (prevOrder, chg) = (model.ids, model.replaceRows(rows(cur)))
    let keptOrd = ptr(prevOrder) == ptr(model.ids)
    let memo = Memo()
    var (histConv, histM) = (TFix.conv(TFix.turns(4)), TModel())
    let initial = rows(histConv, memo: memo)
    let hist = try req(initial.history)
    _ = histM.replaceRows(initial)
    histConv.rows[7].text += " More."
    let sameH = rows(histConv, memo: memo).history === hist
    histConv.rows[1].text += " Fix."
    let corrChanged = rows(histConv, memo: memo).history !== hist
    var (offsets, rowIdx) = (TranscriptRowOffsets(), TranscriptRowIndex())
    var heights: [CGFloat] = [10, 20, 30, 40, 50]
    offsets.rebuild(count: heights.count) { heights[$0] }
    heights[2] = 60
    offsets.update(IndexSet(integer: 2)) { heights[$0] }
    heights.replaceSubrange(1..<3, with: [15, 25, 35])
    offsets.replace(1..<3, with: 1..<4) { heights[$0] }
    _ = (
      rowIdx.replace(0..<0, with: ["h", "a", "b", "f"]), rowIdx.replace(1..<1, with: ["earlier"])
    )
    let (store, pacer) = (PacerStore(), TranscriptRowsPacer(interval: .milliseconds(30)))
    _ = pacer.rows(from: store.reader)
    for idx in 0..<3 { store.append("d\(idx)") }
    for _ in 0..<200 where pacer.published < 1 { try await Task.sleep(for: .milliseconds(10)) }
    let pub1 = pacer.published == 1 && pacer.rows(from: store.reader).revision == 3
    _ = (pacer.hold(), store.append("held"), try await Task.sleep(for: .milliseconds(60)))
    let held = pacer.published == 1
    pacer.release()
    var navModel = TModel()
    _ = navModel.replaceRows(rows(TFix.conv(TFix.turns(4, startingAt: 5))))
    let six = try req(navModel.index(of: "a6"))
    var follow = TurnRailFollow()
    let rModel = RailM()
    rModel.setTurns((0..<100).map { .init(id: "\($0)", text: "Turn \($0)") })
    let rContent = TurnRailContent(
      turns: rModel.turns, indices: rModel.indices, activeID: "50", hoveredID: nil, jump: { _ in },
      offsetChanged: { _ in }, loadOlder: {})
    let (pointer, locY) = (TurnRailPointer(), TurnRail.fade + 2.5 * TurnRail.pitch)
    let hit2 = also({ pointer.move(to: locY) }, pointer.hit == .init(index: 2, centerY: locY))
    _ = (pointer.scrolled(to: 10 * TurnRail.pitch), try await Task.sleep(for: .milliseconds(50)))
    let hit12 = pointer.hit == .init(index: 12, centerY: locY)
    pointer.move(to: nil)
    chk(
      setW, recOK, keptOrd, chg.changed == [ansIdx], sameH, corrChanged,
      offsets.contentHeight == heights.reduce(0, +), rowIdx.index(of: "a") == 2,
      TranscriptTableHeader(history: .offersOlder).usesNativeHistoryCell,
      TranscriptTableFooter(isCLI: false, working: .init(isBlocked: false, startedAt: epoch(10)))
        .usesNativeWorkingLine, pub1, held, pacer.published == 2,
      TranscriptNavigation.target(.previous, in: 1_000..<11_000, from: 9_997) {
        $0.isMultiple(of: 5)
      } == 9_995, navModel.rows.userMessage(.previous, from: six..<(six + 2)) == "u6",
      navModel.rows.userMessage(.next, from: six..<(six + 2)) == "u7",
      ScrollTopReveal.change(delta: -20, isAtTop: false, isRevealed: false) == .reveal,
      follow.target(for: rContent, offset: 0, height: 288, scrolling: false) == 284, hit2, hit12,
      pointer.hit == nil)
    #if os(macOS)
      let acc = TranscriptAccessibleHistory<String>()
      let kids = acc.children(
        ids: [TRow.headerID, "u1", "a1", TRow.footerID], mounted: [2: ["live-a1"]],
        makeProxy: { "proxy:\($0)" })
      chk(
        kids == ["proxy:u1", "live-a1"],
        acc.label(for: "u1", version: 0, read: { "First" }) == "First",
        acc.label(for: "u1", version: 1, read: { "Next" }) == "Next")
    #endif
  }
}
