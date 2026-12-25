import CoreFoundation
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
        responseId: rsp),
      ans("a\(idx)", "## Step \(idx)\n\nCalls `process(batch:)`.", rsp),
    ]
  }
}

@Suite("Transcript layout, turns, memoization and domain rules")
@MainActor struct TranscriptLayoutAndDomainTests {
  private let sampleRows = [
    usr("u1", "Fix the bug"), ans("a1", "Looking", "r1"), usr("u2", "And add tests"),
    Row(id: "a2", role: .assistant, text: "On it", isStreaming: true, responseId: "r2"),
  ]
  private func call(_ id: String, cid: String? = nil, title: String = "Bash", rsp: String? = "r")
    -> Row
  {
    Row(
      id: id, role: .tool, activity: .init(kind: .toolCall, title: title), callId: cid ?? id,
      responseId: rsp)
  }
  private func res(_ id: String, cid: String? = nil, rsp: String? = "r") -> Row {
    Row(
      id: "\(id)-result", role: .tool, activity: .init(kind: .toolResult, title: "Output"),
      callId: cid ?? id, responseId: rsp)
  }
  private func act(
    _ id: String, _ kind: ActivityKind, title: String, rsp: String? = "r", fail: Bool = false
  ) -> Row {
    Row(
      id: id, role: .tool, activity: .init(kind: kind, title: title, isFailure: fail),
      responseId: rsp)
  }
  private func segs(_ rows: [Row], run: Bool = false) -> [TurnSegment] {
    TurnLayout.segments(TranscriptLayout.items(for: rows), isRunning: run)
  }
  @Test func toolGroupingWorkedFoldsMarkersAndScale() throws {
    let grouped = TranscriptLayout.items(for: [
      Row(
        id: "res", role: .tool, activity: .init(kind: .resource, title: "Terminal"),
        isActivityOnly: true),
      usr("u1", "Hi"), call("c1", cid: "a", title: "c1", rsp: nil),
      call("c2", cid: "b", title: "c2", rsp: nil),
      Row(id: "r1", role: .tool, activity: .init(kind: .toolResult, title: "r1"), callId: "a"),
      act("think", .reasoning, title: "Reasoning", rsp: nil),
      Row(id: "r9", role: .tool, activity: .init(kind: .toolResult, title: "r9"), callId: "zz"),
      ans("a1", "Done", "r"),
    ])
    let settled = segs([
      usr("u", "Hi"), call("c1"), res("c1"), act("think", .reasoning, title: "Reasoning"),
      act("err", .error, title: "Error", fail: true), ans("a1", "Done", "r"),
    ])
    guard case .tools(_, let ents) = grouped[1],
      case .worked(_, let rsp, let items, let isLive) = settled[1]
    else {
      Issue.record("expected tool group and worked fold")
      return
    }
    var liveRows = [usr("u", "Hi"), call("c1", title: "Read", rsp: nil)]
    func lives(_ rows: [Row]) -> [Bool] {
      segs(rows, run: true).compactMap {
        if case .worked(_, _, _, let live) = $0 { live } else { nil }
      }
    }
    let live1 = lives(liveRows)
    liveRows.append(Row(id: "live", role: .assistant, text: "So far", isStreaming: true))
    let live2 = lives(liveRows)
    liveRows.append(call("c2", rsp: nil))
    let narr = segs([
      usr("u", "Hi"), call("c1", title: "Read"), ans("a1", "Looking.", "r"),
      call("c2"), ans("a2", "All green.", "r"), act("think", .reasoning, title: "Reasoning"),
    ])
    func toolIt(_ id: String, _ title: String) -> TranscriptItem {
      .tools(
        id: id,
        entries: [
          .init(
            call: Row(
              id: id, role: .assistant,
              activity: .init(kind: .toolCall, title: title, status: "completed")), result: nil)
        ])
    }
    let wrapped = TurnLayout.segments(
      [toolIt("t1", "shell"), .message(ans("a", "Done.")), toolIt("t2", "turn_diff")],
      isRunning: false)
    let notice = Fix.activityRow(
      .systemNotice, id: "n1", title: "Timer fired", status: "timer_fired")
    let noticed = segs([usr("u"), tCall("c1"), ans("a1"), notice, tCall("c2"), ans("a2")])
    var taskM = Fix.activityRow(
      .taskMarker, id: "task", title: "Started", summary: "Explore", status: "delegated",
      details: [det("session", "child-1", code: true)])
    taskM.responseId = "subagent_task"
    var timed = [tCall("first"), taskM, tCall("second"), ans("answer")]
    for (idx, sec) in [0.0, 4.0, 5.0, 10.0].enumerated() { timed[idx].createdAt = epoch(sec) }
    let durs = TurnLayout.workDurations(
      segs(timed), byResponse: ["resp-1": 10], timestamps: ["task": epoch(50)])
    let large = TranscriptLayout.items(
      for: (0..<3_000).map { idx in
        switch idx % 4 {
        case 0: usr("big_u\(idx)", "Question \(idx)")
        case 1: call("big_c\(idx)", cid: "big_call\(idx)", title: "Read", rsp: "resp_1")
        case 2: res("big_o\(idx)", cid: "big_call\(idx - 1)", rsp: "resp_1")
        default: ans("big_a\(idx)", "Step \(idx).")
        }
      })
    #expect(
      grouped.map(\.id) == ["u1", "tools:c1", "think", "tools:r9", "a1"]
        && ents.map(\.id) == ["c1", "c2"] && ents[0].result?.id == "r1" && !ents[0].isRunning
        && ents[1].result == nil && ents[1].isRunning
        && settled.map(\.id) == ["u", "worked:tools:c1", "err", "a1"] && rsp == "r"
        && items.map(\.id) == ["tools:c1", "think"] && !isLive && live1 == [true]
        && live2 == [false] && lives(liveRows) == [false, true]
        && narr.map(\.id) == ["u", "worked:tools:c1", "a1", "worked:tools:c2", "a2"]
        && narr[3].items.map(\.id) == ["tools:c2", "think"]
        && Memo.lastAnswerIDs(narr) == ["r": "a2"]
        && segs([usr("u", "Hi"), call("c1", title: "Read"), usr("u2", "Next")]).map(\.id) == [
          "u", "tools:c1", "u2",
        ]
        && wrapped.count == 2 && wrapped[0].items.map(\.id) == ["tools:t1", "tools:t2"]
        && noticed.map(\.id) == ["u", "worked:tools:c1", "a1", "n1", "worked:tools:c2", "a2"]
        && noticed.filter(\.isUserMessage).map(\.id) == ["u"]
        && durs == ["tools:first": 4, "tools:second": 6]
        && TranscriptLayout.items(
          for: toolPair("ok", "mcp__omnigent__sys_journal_write_status", out: #"{"ok": true}"#)
        ).isEmpty
        && TranscriptLayout.items(
          for: toolPair("err", "sys_journal_write_plan", out: #"{"error": "unknown"}"#)
        ).count == 1
        && Set(large.map(\.id)).count == large.count)
  }
  @Test func memoizationCLISteerAndRelay() throws {
    let (memo, dMemo) = (Memo(), Memo())
    var state = conv(sampleRows, status: .running)
    let first = memo.entries(for: state)
    _ = (
      memo.entries(for: conv(sampleRows, status: .running)), memo.blocks(for: state),
      memo.blocks(for: state)
    )
    let comps1 = memo.computations
    state.rows[3].text += " now"
    let orig = Row(
      id: "answer", role: .tool, text: "old", activity: .init(kind: .toolCall, title: "Run"))
    var upd = orig
    let eqCnt = Set([orig, upd]).count
    upd.text = "old output"
    upd.activity?.status = "done"
    upd.awaitingAgentSince = epoch(123)
    var dRows = benchRows(12)
    let lastIdx = dRows.count - 1
    for idx in dRows.indices {
      dRows[idx].createdAt = Date(timeIntervalSinceReferenceDate: 7e8 + Double(idx) * 30)
    }
    dRows[lastIdx].isStreaming = true
    var dState = conv(dRows, status: .running)
    dState.turnDurations = ["r3": 4]
    func full(_ cur: Conv) -> [CLIBlock] {
      CLILayout.blocks(
        TranscriptView.segments(for: cur), durations: cur.turnDurations, timestamps: cur.timestamps,
        isRunning: cur.header.status == .running)
    }
    _ = dMemo.entries(for: dState)
    #expect(
      comps1 == 1
        && first.map(\.segment) == TranscriptView.segments(for: conv(sampleRows, status: .running))
        && memo.entries(for: state).map(\.segment) == TranscriptView.segments(for: state)
        && memo.computations == 2 && eqCnt == 1 && orig.text == "old"
        && Set([orig, upd]).count == 2
        && dMemo.blocks(for: dState).map(\.block) == full(dState))
    for word in ["more", "words"] {
      dState.rows[lastIdx].text += " \(word)"
      let blks = dMemo.blocks(for: dState)
      #expect(
        dMemo.entries(for: dState).map(\.segment) == TranscriptView.segments(for: dState)
          && blks.map(\.block) == full(dState) && blks.contains { $0.id == "footer:a3" }
          && !blks.contains { $0.id == "footer:a12" })
    }
    dState.rows[1].activity?.status = "failed"
    dState.rows[lastIdx].isStreaming = false
    dState.header.status = .idle
    let lastID = dState.rows[lastIdx].id
    var steer = conv([
      usr("u1", "Fix"), ans("a1", "Start", "r1"), usr("u2", "Tests"), ans("a2", "Done", "r1"),
    ])
    steer.turnDurations = ["r1": 30]
    let sEnts = Memo().entries(for: steer)
    let (relay, opened) = (TranscriptEnvironmentRelay(), HostLog())
    var links: [URL] = []
    _ = relay.publish(
      Acts(
        openSession: { opened.add("first \($0)") },
        openURL: { _ in links.append(URL(filePath: "/old")) }))
    let openURL = relay.openURL
    let pub = relay.publish(
      Acts(openSession: { opened.add("second \($0)") }, openURL: { links.append($0) }))
    let url = try reqURL("https://example.com")
    _ = (pub.openSession?("child"), relay.actions.openSession?("tab"), openURL(url))
    var tState = conv(
      [
        usr("u1", "Checks"), call("c1", rsp: "r1"), res("c1", rsp: "r1"),
        Row(
          id: "a1", role: .assistant, text: "Green.", responseId: "r1",
          createdAt: epoch(1_700_000_000)),
      ], more: true)
    tState.turnDurations = ["r1": 9]
    let (chat, cli) = (
      Memo().tableRows(for: tState, isCLI: false, offersOlder: true),
      Memo().tableRows(for: tState, isCLI: true, offersOlder: false)
    )
    #expect(
      dMemo.prefixReuses == 2
        && dMemo.entries(for: dState).last?.decorations[lastID]?.showsActions == true
        && dMemo.blocks(for: dState).contains { $0.id == "footer:a12" }
        && sEnts.first { $0.id == "a1" }?.decorations["a1"]?.workedFor == nil
        && sEnts.first { $0.id == "a2" }?.decorations["a2"]?.workedFor == 30
        && relay.publications == 1 && opened.entries == ["second child", "second tab"]
        && links == [url]
        && chat.first?.id == TRow.headerID && chat.last?.id == TRow.footerID
        && chat.contains { $0.kind == .worked } && !chat.contains { $0.kind == .cliFooter }
        && cli.contains { $0.kind == .cliFooter })
    if case .header(let chatH) = chat.first?.content, case .header(let cliH) = cli.first?.content {
      #expect(
        (chatH.history, chatH.isCLI, cliH.history, cliH.isCLI) == (.offersOlder, false, .none, true)
      )
    } else {
      Issue.record("Expected Chat and CLI table headers")
    }
  }
  @Test func toolRunPresentationAndTiming() {
    let start = epoch(1_700_000_000)
    var rows = ["one", "two", "three", "four"].flatMap { [call($0), res($0)] } + [call("five")]
    rows[rows.count - 1].isStreaming = true
    rows[rows.count - 1].activity?.status = "in_progress"
    var (runs, reopen) = (ToolRunPresentation(), ToolRunPresentation())
    let live = runs.segments(for: rows, timestamps: [:], isRunning: true, now: start)
    let exp = ["tool-summary:one", "tool:three", "tool:four", "tool:five"]
    guard case .item(.toolFragment(.summary(let older))) = live.first,
      case .item(.toolFragment(.execution(let active))) = live.last
    else {
      Issue.record("Expected summary and active execution")
      return
    }
    rows += [ans("reply", "Done", "r"), res("five")]
    func pair(_ id: String, _ title: String = "Bash") -> ToolEntry {
      .init(call: call(id, title: title), result: res(id))
    }
    let ents =
      [
        ToolEntry(call: call("running"), result: nil), pair("first"),
        pair("route", "mcp__omnigent__sys_advise_models"), pair("second"),
        pair("send", "sys_session_send"),
      ] + ["a", "b", "c"].map { pair($0) }
    var wrong = res("one", rsp: "other")
    wrong.id = "unrelated"
    guard
      case .tools(_, let paired) = TranscriptLayout.items(for: [
        call("one"), wrong, res("one"), call("legacy", rsp: nil), res("legacy", rsp: nil),
      ]).first
    else {
      Issue.record("Expected tool group")
      return
    }
    var (firstT, secondT) = (pair("first"), pair("second"))
    firstT.call?.createdAt = start
    firstT.result?.createdAt = start.addingTimeInterval(3)
    secondT.call?.createdAt = start.addingTimeInterval(1)
    secondT.result?.createdAt = start.addingTimeInterval(4.5)
    #expect(
      live.map(\.id) == exp && older.map(\.id) == ["one", "two"]
        && ToolExecutionTime.duration(of: active, now: start.addingTimeInterval(1.5)) == 1.5
        && runs.segments(
          for: rows, timestamps: [:], isRunning: false, now: start.addingTimeInterval(2)
        ).map(\.id) == exp + ["reply"]
        && reopen.segments(for: rows, timestamps: [:], isRunning: false).first?.id
          == "worked:tools:one"
        && ToolRunPresentation.fragments(ents, showsTail: true).map(\.id) == [
          "tool:running", "tool-summary:first", "tool:route", "tool-summary:second", "tool:send",
          "tool:a", "tool:b", "tool:c",
        ]
        && paired.map { $0.result?.id } == ["one-result", "unrelated", "legacy-result"]
        && ToolGroupTiming([secondT, firstT])?.label(at: start.addingTimeInterval(8)) == "4.5s"
        && ([0, 0.5, 1.25, 12.8, 64, 3_725] as [Double]).map(ToolExecutionTime.label) == [
          "1ms", "500ms", "1.3s", "13s", "1m 4s", "1h 2m",
        ])
  }
  @Test func outboundDeliveryMessageActionsAndQuotes() throws {
    typealias OutMsg = OutboundSessionMessage
    func outbound(
      _ tool: String = "sys_session_message",
      args: String = #"{"session_id":"target","message":"First\nSecond"}"#, rec: String? = nil
    ) -> ToolEntry {
      ToolEntry(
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
    func outSt(
      _ tool: String = "sys_session_message",
      args: String = #"{"session_id":"target","message":"First\nSecond"}"#, rec: String
    ) -> OutMsg.Status? {
      OutMsg(entry: outbound(tool, args: args, rec: rec))?.status
    }
    let refOut = try req(OutMsg(entry: outbound(rec: #"{"denied":true,"reason":"Policy"}"#)))
    let callRow = try req(outbound().call)
    var outRuns = ToolRunPresentation()
    func segSt(_ segs: [TurnSegment]) -> OutMsg.Status? {
      if case .item(.toolFragment(.execution(let ent))) = segs.first {
        OutMsg(entry: ent)?.status
      } else {
        nil
      }
    }
    func kinds(_ row: Row, _ acts: Acts) -> [MessageActionItem.Kind] {
      MessageActionItem.items(for: row, actions: acts).map(\.kind)
    }
    let forking = Acts(
      forkFrom: { _ in },
      messageURL: { URL(string: "https://omnigent.example.com/c/s?message=\($0.id)") })
    let answer = ans("a1", "Done.", "resp_1")
    var (stream, prev, unanc) = (answer, answer, answer)
    (stream.isStreaming, prev.isEphemeral, unanc.responseId) = (true, true, nil)
    var (refused, editActs, quoteActs) = (Acts(), Acts(), Acts())
    let (edited, quotes) = (HostLog(), HostLog())
    (refused.forkUnavailableReason, editActs.editSentMessage, editActs.viewerID) = (
      "Only the owner", { edited.add($0.text) }, "ada"
    )
    (quoteActs.replyWithSelection, quoteActs.askInSideChat) = (
      { quotes.add("r:\($0)") }, { quotes.add("a:\($0)") }
    )
    let mine = Row(id: "u1", role: .user, text: "Fix it", author: "ada")
    let editItems = MessageActionItem.items(for: mine, actions: editActs)
    editItems[1].perform()
    var pending = mine
    pending.isEphemeral = true
    for item in MessageActionItem.quoteItems(for: ans("a1", "  Done.\n", "r1"), actions: quoteActs)
    { item.perform() }
    #expect(
      outSt("mcp__omnigent__sys_session_message", rec: #"{"queued":false}"#) == .sent
        && (refOut.status, refOut.error) == (.refused, "Policy")
        && outSt(rec: #"{"error":"Disconnected","queued":true}"#) == .unconfirmed
        && outSt(
          "sys_session_create", args: #"{"placement":"same_host","message":"Inspect"}"#,
          rec: #"{"conversation_id":"created"}"#) == .sent
        && outSt(
          "sys_session_create", args: #"{"placement":"child","message":"Work"}"#,
          rec: #"{"conversation_id":"nested"}"#) == nil
        && segSt(outRuns.segments(for: [callRow], timestamps: [:], isRunning: true)) == .sending
        && segSt(
          outRuns.segments(for: [callRow], timestamps: [:], isRunning: true, closesLastTurn: true))
          == .unconfirmed
        && [stream, prev, unanc, Row(id: "u1", role: .user, text: "Hi", responseId: "t1")]
          .allSatisfy { !kinds($0, forking).contains(.fork) }
        && [
          pending, Row(id: "u3", role: .user, text: "Hi", author: "grace"), usr("u4", "  "), answer,
        ].allSatisfy { !kinds($0, editActs).contains(.edit) }
        && kinds(answer, forking) == [.copy, .fork, .link]
        && !kinds(answer, .init()).contains(.fork)
        && MessageActionItem.items(for: answer, actions: refused).first { $0.kind == .fork }?
          .unavailableReason == "Only the owner"
        && Acts().menuSignature != refused.menuSignature && editItems.map(\.kind) == [.copy, .edit]
        && edited.entries == ["Fix it"]
        && kinds(mine, editActs.forwarding(to: { editActs })) == [.copy, .edit]
        && quotes.entries == ["r:Done.", "a:Done."]
        && MessageActionItem.quoteItems(for: stream, actions: quoteActs).isEmpty)
  }
  @Test func diffsFollowSubagentsLinksAndFind() throws {
    let writeArgs = #"{"file_path":"/tmp/n.md","content":"one\ntwo"}"#
    let (doc, font) = (
      ToolDiffDocument(), NativeFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    )
    let dLines = try req(DiffSummary.parse("@@ -1 +1 @@\n-previous\n+" + rep("👩🏽‍💻 next ", 24) + "\n"))
      .lines.dropFirst()
    let shown = doc.show(dLines, font: font, in: Ctx())
    let (ideal, narrow, repeated) = (
      doc.measure(wrappingAt: nil), doc.measure(wrappingAt: 125),
      doc.show(dLines, font: font, in: Ctx())
    )
    let plan = SmartRoutingPlan.read(
      arguments:
        #"{"tasks":[{"title":"Fix","agents":[{"agent":"codex"}]},{"title":"Docs","agents":[]}]}"#,
      output:
        #"{"recommendations":[{"title":"Fix","model":"example-opus-4","rationale":"Hard","agent":"claude"}]}"#
    )
    var (subState, follow) = (PreviewData.subagentConversation, TranscriptFollow())
    let preF =
      follow.contentChanged() && !follow.showsJumpToLatest
      && !follow.scrollPhaseChanged(isUserScrolling: true)
    follow.geometryChanged(isNearBottom: false)
    let awayF =
      !follow.scrollPhaseChanged(isUserScrolling: false) && follow.showsJumpToLatest
      && !follow.layoutGrew() && !follow.contentChanged() && follow.hasUnseenOutput
      && follow.jumpTitle == "New output"
    _ = follow.scrollPhaseChanged(isUserScrolling: true)
    follow.geometryChanged(isNearBottom: true)
    let backF = follow.scrollPhaseChanged(isUserScrolling: false) && !follow.showsJumpToLatest
    follow.jumpToLatest()
    subState.decisionPhases[PreviewData.subagentCommand.id] = .answered(summary: "Approved")
    let memo = Memo()
    var linkState = conv(sampleRows, status: .running)
    linkState.turnDurations = ["r1": 1]
    for isCLI in [false, true] {
      var model = TModel()
      _ = model.replaceRows(memo.tableRows(for: linkState, isCLI: isCLI, offersOlder: true))
      var older = linkState
      (older.rows, older.revision) = ([usr("earlier", "Earlier")] + older.rows, older.revision + 1)
      let ext = memo.tableRows(for: older, isCLI: isCLI, offersOlder: true)
      let ents = memo.entries(for: older)
      let cases: [(String, String?)] = [
        ("u1", "u1"), ("earlier", "earlier"), ("r1", "a1"), ("r2", "a2"), ("absent", nil),
      ]
      let linksOK = cases.allSatisfy {
        (model.directMessageID($0.0, in: ext) ?? TFocus.entryID(forMessage: $0.0, in: ents)) == $0.1
      }
      _ = model.replaceRows(ext)
      #expect(linksOK && model.directMessageID("earlier", in: ext) == "earlier")
    }
    let found = TranscriptFind.matchingRows(
      [
        usr("a", "CAFÉ"),
        Row(
          id: "b", role: .assistant,
          attachments: [.init(id: "file", kind: .file, title: "cafe.txt")]),
        actRow(.toolCall, "c", title: "Read", dets: [det("r", "café")]),
        Row(id: "d", role: .tool, text: "Cafe", isActivityOnly: true),
      ], query: "cafe")
    let find = TranscriptFind()
    find.show()
    find.query = "cafe"
    let firstSel = also(
      { _ = (find.accept(found, for: find.query), find.step(forward: false)) }, find.selected)
    let keptSel = also({ find.accept(["older"] + found, for: find.query) }, find.selected)
    let wrapSel = also({ find.step(forward: true) }, find.selected)
    let staleCnt = also({ find.accept([], for: "stale") }, find.matches.count)
    find.close()
    #expect(
      DiffSummary.parse(PreviewData.patch).map { ($0.added, $0.removed) == (4, 3) } == true
        && DiffSummary.parse("plain text") == nil
        && ToolEditDiff.diff(
          tool: "edit", arguments: #"{"path":"a.ts","oldText":"x","newText":"y"}"#, output: nil
        ).map { ($0.files, $0.added, $0.removed) == (["a.ts"], 1, 1) } == true
        && ToolEditDiff.diff(
          tool: "Write", arguments: writeArgs, output: "File created successfully at: /tmp/n.md")?
          .added == 2
        && ToolEditDiff.diff(tool: "sys_os_write", arguments: writeArgs, output: nil)?.added == 0
        && ToolFieldValue.fields(
          json: #"{"path":"a.swift","limit":20,"recursive":true,"note":null,"tags":["x","y"]}"#
        ).map(\.key) == ["limit", "note", "path", "recursive", "tags"]
        && ToolFieldOutput(" { \"count\": 1 } ")
          == .grid([.init(key: "count", value: .scalar("1"))])
        && shown && ideal.width > narrow.width && narrow.height > ideal.height && !repeated
        && (plan.isSized, plan.sizedCount, plan.tasks.first?.model) == (true, 1, "example-opus-4")
        && SmartRoutingPlan.shortModelName("example-sonnet-4") == "sonnet"
        && SubagentGroup(state: PreviewData.subagentConversation)?.children.first {
          $0.id == "sess_c3"
        }?.status == .needsYou
        && SubagentGroup.context(for: PreviewData.subagentCommand, in: subState)
          == "Subagent \u{00B7} Check migrations"
        && preF && awayF && backF && follow.contentChanged()
        && SubagentGroup(state: subState)?.children.first { $0.id == "sess_c3" }?.status == .working
        && found == ["a", "b", "c"]
        && (firstSel, keptSel, wrapSel, staleCnt) == ("c", "c", "older", 4)
        && find.matches.isEmpty && find.selected == nil)
  }
  @Test func designLogsFailuresPromptsAndOverview() throws {
    func designBlk(_ flds: [String], _ req: String) -> String {
      "\(req)\n\n---\n\((["[Design Mode \u{2014} modify this element in the browser preview]"] + flds).joined(separator: "\n"))\n---"
    }
    let quotedD = designBlk(["Element: <h1>", "CSS selector: h1"], "Earlier")
    let parsedD = DesignRequest.parse(
      designBlk(["Element: <CheckoutButton>", "CSS selector: button.primary"], "\(quotedD)\n\nNow"))
    func evt(_ idx: UInt64) -> ExecutionStreamEvent {
      .init(index: idx, receivedAt: epoch(0), compact: "{}", pretty: "{}")
    }
    let kept = ExecutionStreamLogView.merged([], (0..<600).map { evt(UInt64($0)) })
    let timeStr = ExecutionStreamLogView.time(epoch(1_793_502_799.5))
    func failSt(_ fail: String? = nil, _ err: String? = nil, _ row: String? = nil) -> Conv {
      var head = PreviewData.header
      head.failureMessage = fail
      return Conv(
        header: head,
        rows: row.map {
          [Fix.activityRow(.error, id: "failed", title: "Error", summary: $0, isFailure: true)]
        } ?? [], errorMessage: err)
    }
    let (sameF, bothF) = (
      TranscriptFailures(failSt("boom", "boom")),
      TranscriptFailures(failSt("turn", "session", "row"))
    )
    let prompt = UserPrompt.parse(
      "Fix this\n[Attached: src/main.rs:3-9]\n[Attached file: docs/]\n[Attached: /tmp/upload.png]\n"
    )
    let replies = [
      QuestionReply(question: "Color?", answer: "Blue"), QuestionReply(answer: "**Large**"),
    ]
    let repSrc = try req(QuestionReplyMarkdown.text(replies))
    let browser = BrowserTargetState(
      choice: .remote, localUnavailableReason: BrowserTargetState.ownerOnly)
    let ovRead = SessionOverviewReading(usageSection())
    let changes = ChangesList(
      files: [.init(path: "notes", status: .modified, linesAdded: 2, linesRemoved: 4)],
      totals: .init(modified: 1, linesAdded: 2, linesRemoved: 4))
    let child = EventSection(id: "child-row", title: "Reviewer", summary: "", sessionId: "child")
    let ovRows = SessionOverviewRow.rows(
      usage: ovRead, changes: changes, children: [child], tags: ["child": "~$0.02"],
      failure: "Offline")
    let emptyOv = SessionOverviewRow.rows(
      usage: .init(nil),
      changes: .init(
        files: [.init(path: "img.png", status: .created)],
        totals: .init(created: 1, linesAdded: 0, linesRemoved: 0)), children: [], tags: [:],
      failure: nil)
    #expect(
      parsedD.map {
        ($0.element, $0.subject) == ("button.primary", "<CheckoutButton> button.primary")
      } == true
        && DesignRequest.parse("Please fix") == nil
        && ExecutionStreamLogView.merged([evt(0), evt(1)], [evt(2)]).map(\.index) == [0, 1, 2]
        && ExecutionStreamLogView.merged([evt(0), evt(1)], [evt(0)]).map(\.index) == [0]
        && kept.count == ExecutionStreamLogView.limit && kept.first?.index == 100
        && timeStr.wholeMatch(of: /\d{2}:\d{2}:\d{2}\.\d{3}/) != nil && timeStr.hasSuffix(":19.500")
        && (sameF.turnFailure, sameF.sessionError) == ("boom", nil)
        && TranscriptFailures(failSt("boom", "boom", "boom")).turnFailure == nil
        && (bothF.turnFailure, bothF.sessionError) == ("turn", "session")
        && ErrorRowView.forkLabel(code: "workspace_missing")
          == "Continue in Another Directory\u{2026}"
        && ErrorRowView.forkLabel(code: "rate_limit_exceeded") == nil && prompt.text == "Fix this"
        && prompt.mentions == [
          .init(path: "src/main.rs:3-9", isFolder: false), .init(path: "docs", isFolder: true),
        ]
        && UserPrompt.collapsed(rep("a", 12_000)) == nil
        && UserPrompt.collapsed(rep("b", 12_001))?.count == 12_000
        && UserPrompt.runs("Before\n\n> first\n>\n> second\n\nReply\n```\n> code\n```").map(
          \.isQuote) == [false, true, false]
        && QuestionReplyMarkdown.replies(in: repSrc) == replies
        && !browser.allows(.local) && browser.allows(.remote) && browser.allows(.auto)
        && (ovRead.cost, ovRead.tokens) == ("$0.05", 12_400)
        && SessionOverviewReading.tokens(12_400) == "12.4K"
        && ovRows.map(\.id) == [
          .cost, .model("dear"), .model("free"), .tokens, .files, .lines, .agents,
          .agent("child-row"), .failure,
        ]
        && ovRows.first { $0.id == .agent("child-row") }?.spokenValue == "Estimated cost ~$0.02"
        && ovRows.first { $0.id == .lines }?.spokenValue == "+2, \u{2212}4"
        && emptyOv.map(\.id) == [.cost, .files] && emptyOv[0].value == "Unavailable")
    if case .paragraph(let quote) = MarkdownParser.parse(repSrc).first {
      #expect(quote.isQuestionReplyQuote && String(quote.characters) == "\u{21AA} Re: Color?")
    } else {
      Issue.record("expected quoted question")
    }
  }
}

@Suite("Transcript table model, pacer, navigation and turn rail logic")
@MainActor struct TranscriptTableModelAndPacerTests {
  @Observable final class PacerStore {
    var rows: [Row] = []
    var revision: UInt64 = 0
    func append(_ txt: String) {
      (rows, revision) = (
        rows + [Row(id: "r\(rows.count)", role: .assistant, text: txt)], revision + 1
      )
    }
    func prepend(_ id: String) { (rows, revision) = ([usr(id, id)] + rows, revision + 1) }
    var reader: LiveTranscriptRows { LiveTranscriptRows { (self.rows, self.revision) } }
  }
  private func rows(_ state: Conv, memo: Memo = Memo(), cli: Bool = false) -> TranscriptTableRows {
    memo.tableRows(for: state, isCLI: cli, offersOlder: true)
  }
  private func state(_ cnt: Int, from first: Int = 0) -> Conv { conv(turns(cnt, from: first)) }
  @Test func tableModelHeightsAndHistoryReuse() throws {
    var (model, cur) = (TModel(), state(2))
    _ = model.replaceRows(rows(cur))
    let setW = model.setWidth(600)
    let ansIdx = try req(model.index(of: "a1"))
    let est = model.provideHeight(at: ansIdx)
    let recOK = model.record(est + 80, at: ansIdx) && !model.record(est + 80, at: ansIdx)
    cur.rows[3].text += "\n\nMore"
    let (prevOrder, chg) = (model.ids, model.replaceRows(rows(cur)))
    let keptOrd = ptr(prevOrder) == ptr(model.ids)
    let qIdx = try req(model.index(of: "u1"))
    model.record(40, at: qIdx)
    let wOK =
      setW && recOK && keptOrd && chg.changed == [ansIdx] && !chg.orderChanged
      && model.needsMeasure(at: ansIdx) && !model.setWidth(600.2) && model.setWidth(480)
      && model.needsMeasure(at: qIdx)
    let allNeed = also(
      { model.invalidateHeights() }, model.rows.indices.allSatisfy { model.needsMeasure(at: $0) })
    _ = model.replaceRows(rows(state(1, from: 1)))
    #expect(
      wOK && allNeed && model.index(of: "a0") == nil && model.heights.measurement(of: "a0") == nil)
    for isCLI in [false, true] {
      let memo = Memo()
      var (cliConv, cliM) = (state(4), TModel())
      let initial = rows(cliConv, memo: memo, cli: isCLI)
      let hist = try req(initial.history)
      _ = cliM.replaceRows(initial)
      (cliConv.rows[7].text, cliConv.hasMoreHistory) = (cliConv.rows[7].text + " More.", true)
      let streamed = rows(cliConv, memo: memo, cli: isCLI)
      let sameH = streamed.history === hist && !cliM.replaceRows(streamed).orderChanged
      cliConv.rows[1].text += " Fix."
      let corr = rows(cliConv, memo: memo, cli: isCLI)
      let ansZero = try req(cliM.index(of: "a0"))
      #expect(sameH && corr.history !== hist && cliM.replaceRows(corr).changed.contains(ansZero))
    }
    var cross = state(3)
    cross.rows.insert(
      Row(id: "res", role: .tool, activity: .init(kind: .toolResult, title: "read"), callId: "c"),
      at: 1)
    let crossMemo = Memo()
    _ = rows(cross, memo: crossMemo)
    cross.rows.insert(
      contentsOf: [
        usr("earlier", "Read"),
        Row(id: "req", role: .tool, activity: .init(kind: .toolCall, title: "read"), callId: "c"),
      ], at: 0)
    let (page, full) = (rows(cross, memo: crossMemo), benchRows(8))
    var partial = conv(Array(full.dropFirst(6)))
    partial.turnDurations = ["r1": 22, "r2": 6, "r4": 10]
    let pMemo = Memo()
    let firstP = rows(partial, memo: pMemo)
    let prior = try req(firstP.history)
    var (partM, estM) = (TModel(), TModel())
    _ = partM.replaceRows(firstP)
    partial.rows = full
    let paged = rows(partial, memo: pMemo)
    _ = estM.replaceRows(rows(state(3, from: 5)))
    let prepend = estM.replaceRows(rows(state(5, from: 3)))
    _ = estM.setWidth(600)
    let (far, near) = (try req(estM.index(of: "a3")), try req(estM.index(of: "a7")))
    let given = estM.givenHeight(at: far)
    estM.record(estM.height(at: near) * 3, at: near)
    #expect(
      page.history?.retained == nil && Array(page) == Array(rows(cross))
        && paged.history?.retained?.identity === prior.identity
        && partM.replaceRows(paged).orderChanged
        && (prepend.removed, prepend.inserted) == (1..<1, 1..<5)
        && estM.height(at: far) > given * 2 && estM.provideHeight(at: far) == given)
  }
  @Test func offsetsIndexHeadersAndAccessibility() throws {
    var (estM, prewarm, offsets, rowIdx) = (
      TModel(), TranscriptPrewarmWindow(), TranscriptRowOffsets(), TranscriptRowIndex()
    )
    _ = estM.replaceRows(rows(state(5, from: 3)))
    let (idxA, idxB, idxC) = (
      try req(estM.index(of: "u3")), try req(estM.index(of: "a5")), try req(estM.index(of: "a7"))
    )
    prewarm.move(to: idxA..<(idxB + 1), in: estM)
    (prewarm["u3"], prewarm["a5"], prewarm["a7"]) = (1, 3, 2)
    prewarm.move(to: idxB..<(idxC + 1), in: estM)
    var heights = (0..<1025).map { CGFloat($0 % 17 + 1) * 0.5 }
    offsets.rebuild(count: heights.count) { heights[$0] }
    let changed = IndexSet([0, 3, 127, 512, heights.count - 1])
    for idx in changed { heights[idx] = idx.isMultiple(of: 2) ? 0.5 : 29 }
    var reads: [Int] = []
    offsets.update(changed) { idx in also({ reads.append(idx) }, heights[idx]) }
    #expect(
      prewarm["u3"] == nil && prewarm["a5"] == 3 && prewarm["a7"] == 2 && reads == Array(changed))
    for (rem, cnt) in [
      (1024..<1024, 4), (3..<3, 50), (500..<505, 2), (0..<heights.count + 51, 0), (0..<0, 3),
    ] {
      let safe = min(rem.lowerBound, heights.count)..<min(rem.upperBound, heights.count)
      let ins = safe.lowerBound..<(safe.lowerBound + cnt)
      heights.replaceSubrange(safe, with: ins.map { CGFloat($0 % 29 + 1) * 0.5 })
      offsets.replace(safe, with: ins) { heights[$0] }
      #expect(offsets.contentHeight == heights.reduce(0, +))
    }
    var expIDs: [String] = []
    for (rem, ins) in [
      (0..<0, ["h", "a", "b", "c", "f"]), (1..<1, ["earlier"]), (1..<2, ["merged", "older"]),
      (2..<6, []), (0..<0, ["z"]),
    ] {
      _ = (rowIdx.replace(rem, with: ins), expIDs.replaceSubrange(rem, with: ins))
      #expect(
        rowIdx.ids == expIDs
          && Set(expIDs).allSatisfy { rowIdx.index(of: $0) == expIDs.lastIndex(of: $0) })
    }
    var (hyd, hdrConv, hdrM) = (conv([]), state(3), TModel())
    (hyd.isHydrating, hdrConv.hasMoreHistory) = (true, true)
    let active = TranscriptTableFooter.Working(isBlocked: false, startedAt: epoch(10))
    let blocked = TranscriptTableFooter.Working(isBlocked: true, startedAt: nil)
    _ = (hdrM.replaceRows(rows(hdrConv)), hdrM.setWidth(600))
    let ansOne = try req(hdrM.index(of: "a1"))
    hdrM.record(142, at: ansOne)
    hdrConv.isLoadingHistory = true
    let loadChg = hdrM.replaceRows(rows(hdrConv))
    typealias THdr = TranscriptTableHeader
    typealias TFtr = TranscriptTableFooter
    #expect(
      THdr(history: .offersOlder).usesNativeHistoryCell
        && THdr(history: .loading, plan: .init(id: "plan", title: "Plan", summary: ""))
          .historyControl == nil
        && THdr(isCLI: false, history: .none, empty: hyd).usesNativeHistoryCell
        && !THdr(isCLI: true, history: .none, empty: hyd).usesNativeHistoryCell
        && TFtr(isCLI: false, working: active).usesNativeWorkingLine
        && !TFtr(isCLI: false, working: blocked).usesNativeWorkingLine
        && TFtr(isCLI: true, working: active).standaloneCLIWorking == active
        && !TFtr(isCLI: false, working: active, turnFailure: "Failed").usesNativeWorkingLine
        && loadChg.changed == [0] && !loadChg.orderChanged && hdrM.height(at: ansOne) == 142)
    #if os(macOS)
      var (acc, made, readsCnt): (TranscriptAccessibleHistory<String>, [String], Int) = (
        .init(), [], 0
      )
      let proxy: (String) -> String = { id in also({ made.append(id) }, "proxy:\(id)") }
      func read(_ lbl: String) -> String { also({ readsCnt += 1 }, lbl) }
      let kids1 = acc.children(
        ids: [TRow.headerID, "u1", "a1", TRow.footerID], mounted: [2: ["live-a1"]], makeProxy: proxy
      )
      let kids2 = acc.children(
        ids: [TRow.headerID, "u0", "u1", "a1", TRow.footerID], mounted: [3: ["live-a1"]],
        makeProxy: proxy)
      let lblOK =
        acc.label(for: "u1", version: 0, read: { read("First") }) == "First"
        && acc.label(for: "u1", version: 0, read: { read("Stale") }) == "First" && readsCnt == 1
        && acc.label(for: "u1", version: 1, read: { read("Next") }) == "Next" && readsCnt == 2
      acc.removed("u1")
      #expect(
        kids1 == ["proxy:u1", "live-a1"] && kids2 == ["proxy:u0", "proxy:u1", "live-a1"]
          && made == ["u1", "a1", "u0"] && lblOK
          && acc.label(for: "u1", version: 0, read: { read("Again") }) == "Again" && readsCnt == 3)
    #endif
  }
  @Test func rowsPacerBehavior() async throws {
    typealias Pacer = TranscriptRowsPacer
    func waitPub(_ pacer: Pacer, _ cnt: Int) async throws {
      for _ in 0..<500 where pacer.published < cnt { try await Task.sleep(for: .milliseconds(20)) }
    }
    let (store, pacer) = (PacerStore(), Pacer(interval: .milliseconds(40)))
    let rev0 = pacer.rows(from: store.reader).revision == 0
    for idx in 0..<5 { store.append("delta \(idx)") }
    try await waitPub(pacer, 1)
    try await Task.sleep(for: .milliseconds(120))
    #expect(rev0 && pacer.published == 1 && pacer.rows(from: store.reader).revision == 5)
    let pauses: [(() -> Void, () -> Void, String, Int, UInt64)] = [
      ({ pacer.setShown(false) }, { pacer.setShown(true) }, "hidden", 1, 6),
      ({ pacer.hold() }, { pacer.release() }, "held", 2, 7),
    ]
    for (pause, resume, lbl, pub, rev) in pauses {
      _ = (pause(), store.append(lbl))
      try await Task.sleep(for: .milliseconds(120))
      let held = pacer.published == pub
      resume()
      #expect(held && pacer.published == pub + 1 && pacer.rows(from: store.reader).revision == rev)
    }
    let (pageSt, pageP) = (PacerStore(), Pacer(interval: .seconds(60)))
    _ = (pageSt.append("first"), pageP.rows(from: pageSt.reader), pageSt.prepend("older"))
    pageP.showCompletedPage(from: pageSt.reader)
    try await waitPub(pageP, 1)
    let olderOK = pageP.rows(from: pageSt.reader).rows.first?.id == "older"
    _ = (pageP.hold(), pageSt.prepend("held"), pageP.showCompletedPage(from: pageSt.reader))
    let heldP = also({ pageP.release() }, pageP.published == 1)
    let (swP, old, next) = (Pacer(interval: .milliseconds(10)), PacerStore(), PacerStore())
    old.append("first")
    var cur = Conv(header: Fix.header)
    let firstSw = swP.state(cur, reading: old.reader).rows.map(\.text) == ["first"]
    _ = (swP.hold(), old.append("stale"), next.append("second"))
    cur.header.id = "second"
    let (mdSt, mdP) = (
      PacerStore(), Pacer(interval: .milliseconds(40), preparingLimit: .seconds(10))
    )
    _ = mdP.rows(from: mdSt.reader)
    let texts = (0..<3).map { "First page \($0) with `code` \(UUID())" }
    for txt in texts { mdSt.append(txt) }
    try await waitPub(mdP, 1)
    #expect(
      olderOK && heldP && pageP.rows(from: pageSt.reader).rows.first?.id == "held" && firstSw
        && swP.state(cur, reading: next.reader).rows.map(\.text) == ["second"]
        && swP.state(cur, reading: nil).rows.isEmpty && mdP.published == 1 && !mdP.isPreparing
        && texts.allSatisfy { MarkdownCache.shared.contains($0) })
  }
  @Test func navigationAndTurnRailLogic() async throws {
    var visited: [Int] = []
    let target = TranscriptNavigation.target(.previous, in: 1_000..<11_000, from: 9_997) { idx in
      also({ visited.append(idx) }, idx.isMultiple(of: 5))
    }
    var model = TModel()
    for start in [5, 3] {
      _ = model.replaceRows(rows(state(9 - start, from: start)))
      let six = try req(model.index(of: "a6"))
      #expect(
        model.rows.userMessage(.previous, from: six..<(six + 2)) == "u6"
          && model.rows.userMessage(.next, from: six..<(six + 2)) == "u7")
    }
    var atTop = true
    for off: CGFloat in [0, 6, 0, 7, 2, 5] {
      atTop = ScrollTopReveal.isAtTop(off, wasAtTop: atTop)
      #expect(atTop)
    }
    var bRows = benchRows(10)
    bRows[bRows.count - 1].isStreaming = true
    let memo = Memo()
    var bState = conv(bRows, status: .running)
    let firstPtr = ptr(memo.turns(for: bState))
    bState.rows[bState.rows.count - 1].text += " more"
    let samePtr = ptr(memo.turns(for: bState))
    bState.rows.append(usr("u11", "Next"))
    let prevEnts = memo.entries(for: conv([usr("u1", "Fix"), ans("a1", "Looking", "r1")]))
    #expect(
      target == 9_995 && visited == [9_996, 9_995]
        && ScrollTopReveal.change(delta: -20, isAtTop: false, isRevealed: false) == .reveal
        && ScrollTopReveal.change(delta: 20, isAtTop: false, isRevealed: true) == .hide
        && ScrollTopReveal.change(delta: -0.5, isAtTop: false, isRevealed: false) == .unchanged
        && samePtr == firstPtr
        && memo.turns(for: bState).last == TranscriptTurn(id: "u11", text: "Next")
        && RailM.responsePreview(after: "u1", in: prevEnts) == "Looking"
        && RailM.responsePreview(after: "missing", in: prevEnts).isEmpty)
    for round in 0..<40 {
      var order = (0..<Int.random(in: 0...30)).map { "r\($0)" }
      if round.isMultiple(of: 8), let dup = order.randomElement() { order.append(dup) }
      let trns = order.filter { _ in Bool.random() }.map { TranscriptTurn(id: $0, text: $0) }
      let vis = Set(order.filter { _ in Int.random(in: 0..<4) == 0 } + ["offscreen"])
      #expect(
        TurnPlaces(order: order, turns: trns).activeTurn(visible: vis)
          == RailM.activeTurn(order: order, turns: Set(trns.map(\.id)), visible: vis))
    }
    func rail(_ ids: Range<Int>, _ active: Int, _ hov: Bool = false) -> TurnRailContent {
      let rModel = RailM()
      rModel.setTurns(ids.map { .init(id: "\($0)", text: "Turn \($0)") })
      return .init(
        turns: rModel.turns, indices: rModel.indices, activeID: "\(active)",
        hoveredID: hov ? "0" : nil, jump: { _ in }, offsetChanged: { _ in }, loadOlder: {})
    }
    var follow = TurnRailFollow()
    let fCases: [(Range<Int>, Int, Bool, CGFloat, CGFloat, Bool, CGFloat?)] = [
      (0..<100, 50, false, 0, 0, false, nil), (0..<100, 50, false, 0, 288, false, 284),
      (0..<100, 99, false, 129, 288, false, 560), (0..<100, 0, false, 560, 288, false, 0),
      (0..<100, 80, true, 364, 288, false, nil), (0..<100, 90, false, 364, 288, true, nil),
      (-20..<100, 90, true, 100, 288, false, 100 + 20 * TurnRail.pitch),
    ]
    for item in fCases {
      #expect(
        follow.target(
          for: rail(item.0, item.1, item.2), offset: item.3, height: item.4, scrolling: item.5)
          == item.6)
    }
    let (pointer, locY) = (TurnRailPointer(), TurnRail.fade + 2.5 * TurnRail.pitch)
    var notes = 0
    pointer.changed = { notes += 1 }
    let hit2 = also(
      { pointer.move(to: locY) }, pointer.hit == .init(index: 2, centerY: locY) && notes == 1)
    pointer.scrolled(to: 10 * TurnRail.pitch)
    try await Task.sleep(for: .milliseconds(50))
    let hit12 = pointer.hit == .init(index: 12, centerY: locY) && notes == 2
    pointer.move(to: nil)
    #expect(hit2 && hit12 && pointer.hit == nil && notes == 3)
  }
}
