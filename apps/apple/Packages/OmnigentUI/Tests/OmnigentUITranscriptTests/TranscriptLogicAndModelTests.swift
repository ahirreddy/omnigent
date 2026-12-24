import CoreFoundation
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

typealias Row = OmnigentUIComponents.Row

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

@MainActor private func benchRows(_ turns: Int) -> [Row] {
  (1...turns).flatMap { turn in
    let resp = "r\(turn)"
    return [
      Row(id: "u\(turn)", role: .user, text: "Step \(turn)", responseId: "t\(turn)"),
      Row(
        id: "c\(turn)", role: .tool, activity: .init(kind: .toolCall, title: "bash"),
        callId: "call\(turn)", responseId: resp),
      Row(
        id: "o\(turn)", role: .tool,
        activity: .init(kind: .toolResult, title: "bash", summary: "ok"), callId: "call\(turn)",
        responseId: resp),
      TranscriptFixture.answer(
        "a\(turn)", "## Step \(turn)\n\nCalls `process(batch:)`.", responseID: resp),
    ]
  }
}

@Suite("Transcript layout, turns, memoization and domain rules")
@MainActor struct TranscriptLayoutAndDomainTests {
  private typealias Fix = TranscriptFixture
  private let sampleRows = [
    Fix.user("u1", "Fix the bug"), Fix.answer("a1", "Looking", responseID: "r1"),
    Fix.user("u2", "And add tests"),
    Row(id: "a2", role: .assistant, text: "On it", isStreaming: true, responseId: "r2"),
  ]
  private func conv(_ rows: [Row], status: TurnStatus = .running) -> ConversationViewState {
    Fix.conv(rows, status: status)
  }
  private func call(
    _ id: String, callID: String? = nil, title: String = "Bash", resp: String? = "r"
  ) -> Row {
    Row(
      id: id, role: .tool, activity: .init(kind: .toolCall, title: title), callId: callID ?? id,
      responseId: resp)
  }
  private func res(_ id: String, callID: String? = nil, resp: String? = "r") -> Row {
    Row(
      id: "\(id)-result", role: .tool, activity: .init(kind: .toolResult, title: "Output"),
      callId: callID ?? id, responseId: resp)
  }
  private func act(
    _ id: String, _ kind: ActivityKind, title: String, resp: String? = "r", fail: Bool = false
  ) -> Row {
    Row(
      id: id, role: .tool, activity: .init(kind: kind, title: title, isFailure: fail),
      responseId: resp)
  }

  @Test func toolGroupingWorkedFoldsMarkersAndScale() throws {
    let grouped = TranscriptLayout.items(for: [
      Row(
        id: "res", role: .tool, activity: .init(kind: .resource, title: "Terminal"),
        isActivityOnly: true), Fix.user("u1", "Hi"),
      call("c1", callID: "a", title: "c1", resp: nil),
      call("c2", callID: "b", title: "c2", resp: nil),
      Row(id: "r1", role: .tool, activity: .init(kind: .toolResult, title: "r1"), callId: "a"),
      act("think", .reasoning, title: "Reasoning", resp: nil),
      Row(id: "r9", role: .tool, activity: .init(kind: .toolResult, title: "r9"), callId: "zz"),
      Fix.answer("a1", "Done", responseID: "r"),
    ])
    let settled = TurnLayout.segments(
      TranscriptLayout.items(for: [
        Fix.user("u", "Hi"), call("c1"), res("c1"), act("think", .reasoning, title: "Reasoning"),
        act("err", .error, title: "Error", fail: true), Fix.answer("a1", "Done", responseID: "r"),
      ]), isRunning: false)
    guard case .tools(_, let entries) = grouped[1],
      case .worked(_, let resp, let items, let isLive) = settled[1]
    else {
      Issue.record("expected tool group and worked fold")
      return
    }
    var liveRows = [Fix.user("u", "Hi"), call("c1", title: "Read", resp: nil)]
    func lives(_ rows: [Row]) -> [Bool] {
      TurnLayout.segments(TranscriptLayout.items(for: rows), isRunning: true).compactMap {
        if case .worked(_, _, _, let live) = $0 { live } else { nil }
      }
    }
    let liveOne = lives(liveRows)
    liveRows.append(Row(id: "live", role: .assistant, text: "So far", isStreaming: true))
    let liveTwo = lives(liveRows)
    liveRows.append(call("c2", resp: nil))
    let narrated = TurnLayout.segments(
      TranscriptLayout.items(for: [
        Fix.user("u", "Hi"), call("c1", title: "Read"),
        Fix.answer("a1", "Looking.", responseID: "r"), call("c2"),
        Fix.answer("a2", "All green.", responseID: "r"),
        act("think", .reasoning, title: "Reasoning"),
      ]), isRunning: false)
    func toolItem(_ id: String, _ title: String) -> TranscriptItem {
      .tools(
        id: id,
        entries: [
          ToolEntry(
            call: Row(
              id: id, role: .assistant,
              activity: .init(kind: .toolCall, title: title, status: "completed")), result: nil)
        ])
    }
    let wrapped = TurnLayout.segments(
      [toolItem("t1", "shell"), .message(Fix.answer("a", "Done.")), toolItem("t2", "turn_diff")],
      isRunning: false)
    let notice = Fix.activityRow(
      .systemNotice, id: "n1", title: "Timer fired", status: "timer_fired")
    let noticed = TurnLayout.segments(
      TranscriptLayout.items(for: [
        Fix.user("u"), Fix.toolCall("c1"), Fix.answer("a1"), notice, Fix.toolCall("c2"),
        Fix.answer("a2"),
      ]), isRunning: false)
    var taskMarker = Fix.activityRow(
      .taskMarker, id: "task", title: "Started", summary: "Explore", status: "delegated",
      details: [.init(id: "session", title: "Session", text: "child-1", isCode: true)])
    taskMarker.responseId = "subagent_task"
    var timed = [Fix.toolCall("first"), taskMarker, Fix.toolCall("second"), Fix.answer("answer")]
    for (idx, sec) in [0.0, 4.0, 5.0, 10.0].enumerated() {
      timed[idx].createdAt = Date(timeIntervalSince1970: sec)
    }
    let durations = TurnLayout.workDurations(
      TurnLayout.segments(TranscriptLayout.items(for: timed), isRunning: false),
      byResponse: ["resp-1": 10], timestamps: ["task": Date(timeIntervalSince1970: 50)])
    let large = TranscriptLayout.items(
      for: (0..<3_000).map { idx in
        switch idx % 4 {
        case 0: Fix.user("big_u\(idx)", "Question \(idx)")
        case 1: call("big_c\(idx)", callID: "big_call\(idx)", title: "Read", resp: "resp_1")
        case 2: res("big_o\(idx)", callID: "big_call\(idx - 1)", resp: "resp_1")
        default: Fix.answer("big_a\(idx)", "Step \(idx).")
        }
      })
    #expect(
      grouped.map(\.id) == ["u1", "tools:c1", "think", "tools:r9", "a1"]
        && entries.map(\.id) == ["c1", "c2"] && entries[0].result?.id == "r1"
        && !entries[0].isRunning && entries[1].result == nil && entries[1].isRunning
        && settled.map(\.id) == ["u", "worked:tools:c1", "err", "a1"] && resp == "r"
        && items.map(\.id) == ["tools:c1", "think"] && !isLive && liveOne == [true]
        && liveTwo == [false] && lives(liveRows) == [false, true]
        && narrated.map(\.id) == ["u", "worked:tools:c1", "a1", "worked:tools:c2", "a2"]
        && narrated[3].items.map(\.id) == ["tools:c2", "think"]
        && TranscriptLayoutMemo.lastAnswerIDs(narrated) == ["r": "a2"]
        && TurnLayout.segments(
          TranscriptLayout.items(for: [
            Fix.user("u", "Hi"), call("c1", title: "Read"), Fix.user("u2", "Next"),
          ]), isRunning: false
        ).map(\.id) == ["u", "tools:c1", "u2"] && wrapped.count == 2
        && wrapped[0].items.map(\.id) == ["tools:t1", "tools:t2"]
        && noticed.map(\.id) == ["u", "worked:tools:c1", "a1", "n1", "worked:tools:c2", "a2"]
        && noticed.filter(\.isUserMessage).map(\.id) == ["u"]
        && durations == ["tools:first": 4, "tools:second": 6]
        && TranscriptLayout.items(for: [
          Fix.toolCall("ok", title: "mcp__omnigent__sys_journal_write_status", status: "completed"),
          Fix.toolResult("ok-r", callID: "ok", output: "{\"ok\": true}"),
        ]).isEmpty
        && TranscriptLayout.items(for: [
          Fix.toolCall("err", title: "sys_journal_write_plan", status: "completed"),
          Fix.toolResult("err-r", callID: "err", output: "{\"error\": \"unknown\"}"),
        ]).count == 1 && Set(large.map(\.id)).count == large.count)
  }

  @Test func memoizationCLISteerAndRelay() throws {
    let memo = TranscriptLayoutMemo()
    var state = conv(sampleRows)
    let first = memo.entries(for: state)
    _ = (memo.entries(for: conv(sampleRows)), memo.blocks(for: state), memo.blocks(for: state))
    let initialComps = memo.computations
    state.rows[3].text += " now"
    let original = Row(
      id: "answer", role: .tool, text: "old", activity: .init(kind: .toolCall, title: "Run"))
    var updated = original
    let eqSetCount = Set([original, updated]).count
    updated.text += " output"
    updated.activity?.status = "done"
    updated.awaitingAgentSince = Date(timeIntervalSince1970: 123)
    var deltaRows = benchRows(12)
    for idx in deltaRows.indices {
      deltaRows[idx].createdAt = Date(timeIntervalSinceReferenceDate: 7e8 + Double(idx) * 30)
    }
    deltaRows[deltaRows.count - 1].isStreaming = true
    let deltaMemo = TranscriptLayoutMemo()
    var deltaState = conv(deltaRows)
    deltaState.turnDurations = ["r3": 4]
    func fullBlocks(_ state: ConversationViewState) -> [CLIBlock] {
      CLILayout.blocks(
        TranscriptView.segments(for: state), durations: state.turnDurations,
        timestamps: state.timestamps, isRunning: state.header.status == .running)
    }
    _ = deltaMemo.entries(for: deltaState)
    #expect(
      initialComps == 1 && first.map(\.segment) == TranscriptView.segments(for: conv(sampleRows))
        && memo.entries(for: state).map(\.segment) == TranscriptView.segments(for: state)
        && memo.computations == 2 && eqSetCount == 1 && original.text == "old"
        && Set([original, updated]).count == 2
        && deltaMemo.blocks(for: deltaState).map(\.block) == fullBlocks(deltaState))
    for word in ["more", "words"] {
      deltaState.rows[deltaState.rows.count - 1].text += " \(word)"
      let blocks = deltaMemo.blocks(for: deltaState)
      #expect(
        deltaMemo.entries(for: deltaState).map(\.segment)
          == TranscriptView.segments(for: deltaState)
          && blocks.map(\.block) == fullBlocks(deltaState)
          && blocks.contains { $0.id == "footer:a3" } && !blocks.contains { $0.id == "footer:a12" })
    }
    deltaState.rows[1].activity?.status = "failed"
    deltaState.rows[deltaState.rows.count - 1].isStreaming = false
    deltaState.header.status = .idle
    let lastID = deltaState.rows[deltaState.rows.count - 1].id
    var steerState = conv(
      [
        Fix.user("u1", "Fix"), Fix.answer("a1", "Start", responseID: "r1"), Fix.user("u2", "Tests"),
        Fix.answer("a2", "Done", responseID: "r1"),
      ], status: .idle)
    steerState.turnDurations = ["r1": 30]
    let steerEntries = TranscriptLayoutMemo().entries(for: steerState)
    let relay = TranscriptEnvironmentRelay()
    var (opened, links): ([String], [URL]) = ([], [])
    _ = relay.publish(
      ConversationActions(
        openSession: { opened.append("first \($0)") },
        openURL: { _ in links.append(URL(filePath: "/old")) }))
    let openURL = relay.openURL
    let published = relay.publish(
      ConversationActions(
        openSession: { opened.append("second \($0)") }, openURL: { links.append($0) }))
    published.openSession?("child")
    relay.actions.openSession?("tab")
    let url = try reqURL("https://example.com")
    openURL(url)
    var tableState = Fix.conv(
      [
        Fix.user("u1", "Checks"), call("c1", resp: "r1"), res("c1", resp: "r1"),
        Row(
          id: "a1", role: .assistant, text: "Green.", responseId: "r1",
          createdAt: Date(timeIntervalSince1970: 1_700_000_000)),
      ], hasMore: true)
    tableState.turnDurations = ["r1": 9]
    let chat = TranscriptLayoutMemo().tableRows(for: tableState, isCLI: false, offersOlder: true)
    let cli = TranscriptLayoutMemo().tableRows(for: tableState, isCLI: true, offersOlder: false)
    #expect(
      deltaMemo.prefixReuses == 2
        && deltaMemo.entries(for: deltaState).last?.decorations[lastID]?.showsActions == true
        && deltaMemo.blocks(for: deltaState).contains { $0.id == "footer:a12" }
        && steerEntries.first { $0.id == "a1" }?.decorations["a1"]?.workedFor == nil
        && steerEntries.first { $0.id == "a2" }?.decorations["a2"]?.workedFor == 30
        && relay.publications == 1 && opened == ["second child", "second tab"] && links == [url]
        && chat.first?.id == TranscriptTableRow.headerID
        && chat.last?.id == TranscriptTableRow.footerID && chat.contains { $0.kind == .worked }
        && !chat.contains { $0.kind == .cliFooter } && cli.contains { $0.kind == .cliFooter })
    if case .header(let chatHdr) = chat.first?.content,
      case .header(let cliHdr) = cli.first?.content
    {
      #expect(
        chatHdr.history == .offersOlder && !chatHdr.isCLI && cliHdr.history == .none && cliHdr.isCLI
      )
    } else {
      Issue.record("Expected Chat and CLI table headers")
    }
  }

  @Test func toolRunPresentationAndTiming() {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    var rows = ["one", "two", "three", "four"].flatMap { [call($0), res($0)] } + [call("five")]
    rows[rows.count - 1].isStreaming = true
    rows[rows.count - 1].activity?.status = "in_progress"
    var (runs, reopened) = (ToolRunPresentation(), ToolRunPresentation())
    let live = runs.segments(for: rows, timestamps: [:], isRunning: true, now: start)
    let expected = ["tool-summary:one", "tool:three", "tool:four", "tool:five"]
    guard case .item(.toolFragment(.summary(let older))) = live.first,
      case .item(.toolFragment(.execution(let active))) = live.last
    else {
      Issue.record("Expected summary and active execution")
      return
    }
    rows += [Fix.answer("reply", "Done", responseID: "r"), res("five")]
    let entries =
      [
        ToolEntry(call: call("running"), result: nil),
        ToolEntry(call: call("first"), result: res("first")),
        ToolEntry(
          call: call("route", title: "mcp__omnigent__sys_advise_models"), result: res("route")),
        ToolEntry(call: call("second"), result: res("second")),
        ToolEntry(call: call("send", title: "sys_session_send"), result: res("send")),
      ] + ["a", "b", "c"].map { ToolEntry(call: call($0), result: res($0)) }
    var wrong = res("one", resp: "other")
    wrong.id = "unrelated"
    guard
      case .tools(_, let paired) = TranscriptLayout.items(for: [
        call("one"), wrong, res("one"), call("legacy", resp: nil), res("legacy", resp: nil),
      ]).first
    else {
      Issue.record("Expected tool group")
      return
    }
    var firstTimed = ToolEntry(call: call("first"), result: res("first"))
    var secondTimed = ToolEntry(call: call("second"), result: res("second"))
    firstTimed.call?.createdAt = start
    firstTimed.result?.createdAt = start.addingTimeInterval(3)
    secondTimed.call?.createdAt = start.addingTimeInterval(1)
    secondTimed.result?.createdAt = start.addingTimeInterval(4.5)
    #expect(
      live.map(\.id) == expected && older.map(\.id) == ["one", "two"]
        && ToolExecutionTime.duration(of: active, now: start.addingTimeInterval(1.5)) == 1.5
        && runs.segments(
          for: rows, timestamps: [:], isRunning: false, now: start.addingTimeInterval(2)
        ).map(\.id) == expected + ["reply"]
        && reopened.segments(for: rows, timestamps: [:], isRunning: false).first?.id
          == "worked:tools:one"
        && ToolRunPresentation.fragments(entries, showsTail: true).map(\.id) == [
          "tool:running", "tool-summary:first", "tool:route", "tool-summary:second", "tool:send",
          "tool:a", "tool:b", "tool:c",
        ] && paired.map { $0.result?.id } == ["one-result", "unrelated", "legacy-result"]
        && ToolGroupTiming([secondTimed, firstTimed])?.label(at: start.addingTimeInterval(8))
          == "4.5s"
        && ([0, 0.5, 1.25, 12.8, 64, 3_725] as [Double]).map(ToolExecutionTime.label) == [
          "1ms", "500ms", "1.3s", "13s", "1m 4s", "1h 2m",
        ])
  }

  @Test func outboundDeliveryMessageActionsAndQuotes() throws {
    func outbound(
      _ tool: String = "sys_session_message",
      args: String = #"{"session_id":"target","message":"First\nSecond"}"#, receipt: String? = nil
    ) -> ToolEntry {
      let callRow = Row(
        id: "send", role: .tool,
        activity: .init(
          kind: .toolCall, title: tool,
          details: [.init(id: "session-message-input", title: "Msg", text: args)]), callId: "send",
        responseId: "r")
      let resRow = receipt.map {
        Row(
          id: "done", role: .tool,
          activity: .init(
            kind: .toolResult, title: "Out",
            details: [.init(id: "session-message-receipt", title: "Msg", text: $0)]),
          callId: "send", responseId: "r")
      }
      return ToolEntry(call: callRow, result: resRow)
    }
    let (refusedOut, callRow) = (
      try #require(
        OutboundSessionMessage(entry: outbound(receipt: #"{"denied":true,"reason":"Policy"}"#))),
      try #require(outbound().call)
    )
    var outRuns = ToolRunPresentation()
    func outStatus(_ segs: [TurnSegment]) -> OutboundSessionMessage.Status? {
      guard case .item(.toolFragment(.execution(let entry))) = segs.first else { return nil }
      return OutboundSessionMessage(entry: entry)?.status
    }
    let forking = ConversationActions(
      forkFrom: { _ in },
      messageURL: { URL(string: "https://omnigent.example.com/c/s?message=\($0.id)") })
    let answer = Fix.answer("a1", "Done.", responseID: "resp_1")
    var (streaming, preview, unanchored) = (answer, answer, answer)
    (streaming.isStreaming, preview.isEphemeral, unanchored.responseId) = (true, true, nil)
    var (refused, editActions, quoteActions) = (
      ConversationActions(), ConversationActions(), ConversationActions()
    )
    var (edited, quotes): ([String], [String]) = ([], [])
    refused.forkUnavailableReason = "Only the owner"
    (editActions.editSentMessage, editActions.viewerID) = ({ edited.append($0.text) }, "ada")
    (quoteActions.replyWithSelection, quoteActions.askInSideChat) = (
      { quotes.append("r:\($0)") }, { quotes.append("a:\($0)") }
    )
    let mine = Row(id: "u1", role: .user, text: "Fix it", author: "ada")
    let editItems = MessageActionItem.items(for: mine, actions: editActions)
    editItems[1].perform()
    var pending = mine
    pending.isEphemeral = true
    for item in MessageActionItem.quoteItems(
      for: Fix.answer("a1", "  Done.\n", responseID: "r1"), actions: quoteActions)
    { item.perform() }
    #expect(
      OutboundSessionMessage(
        entry: outbound("mcp__omnigent__sys_session_message", receipt: #"{"queued":false}"#))?
        .status == .sent && refusedOut.status == .refused && refusedOut.error == "Policy"
        && OutboundSessionMessage(
          entry: outbound(receipt: #"{"error":"Disconnected","queued":true}"#))?.status
          == .unconfirmed
        && OutboundSessionMessage(
          entry: outbound(
            "sys_session_create", args: #"{"placement":"same_host","message":"Inspect"}"#,
            receipt: #"{"conversation_id":"created"}"#))?.status == .sent
        && OutboundSessionMessage(
          entry: outbound(
            "sys_session_create", args: #"{"placement":"child","message":"Work"}"#,
            receipt: #"{"conversation_id":"nested"}"#)) == nil
        && outStatus(outRuns.segments(for: [callRow], timestamps: [:], isRunning: true)) == .sending
        && outStatus(
          outRuns.segments(for: [callRow], timestamps: [:], isRunning: true, closesLastTurn: true))
          == .unconfirmed
        && [
          streaming, preview, unanchored, Row(id: "u1", role: .user, text: "Hi", responseId: "t1"),
        ].allSatisfy {
          !MessageActionItem.items(for: $0, actions: forking).map(\.kind).contains(.fork)
        }
        && [
          pending, Row(id: "u3", role: .user, text: "Hi", author: "grace"),
          Row(id: "u4", role: .user, text: "  "), answer,
        ].allSatisfy {
          !MessageActionItem.items(for: $0, actions: editActions).map(\.kind).contains(.edit)
        }
        && MessageActionItem.items(for: answer, actions: forking).map(\.kind) == [
          .copy, .fork, .link,
        ]
        && !MessageActionItem.items(for: answer, actions: .init()).map(\.kind).contains(.fork)
        && MessageActionItem.items(for: answer, actions: refused).first { $0.kind == .fork }?
          .unavailableReason == "Only the owner"
        && ConversationActions().menuSignature != refused.menuSignature
        && editItems.map(\.kind) == [.copy, .edit] && edited == ["Fix it"]
        && MessageActionItem.items(for: mine, actions: editActions.forwarding(to: { editActions }))
          .map(\.kind) == [.copy, .edit]
        && quotes == ["r:Done.", "a:Done."]
        && MessageActionItem.quoteItems(for: streaming, actions: quoteActions).isEmpty)
  }

  @Test func diffsFollowSubagentsLinksAndFind() throws {
    let patch = try #require(DiffSummary.parse(PreviewData.patch))
    let editDiff = try #require(
      ToolEditDiff.diff(
        tool: "edit", arguments: #"{"path":"a.ts","oldText":"x","newText":"y"}"#, output: nil))
    let (writeArgs, doc, font) = (
      #"{"file_path":"/tmp/n.md","content":"one\ntwo"}"#, ToolDiffDocument(),
      NativeFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    )
    let diffSample = try #require(
      DiffSummary.parse(
        "@@ -1 +1 @@\n-previous\n+" + String(repeating: "👩🏽‍💻 next ", count: 24) + "\n"))
    let shown = doc.show(diffSample.lines.dropFirst(), font: font, in: NativeViewContext())
    let (ideal, narrow) = (doc.measure(wrappingAt: nil), doc.measure(wrappingAt: 125))
    let repeated = doc.show(diffSample.lines.dropFirst(), font: font, in: NativeViewContext())
    let plan = SmartRoutingPlan.read(
      arguments:
        #"{"tasks":[{"title":"Fix","agents":[{"agent":"codex"}]},{"title":"Docs","agents":[]}]}"#,
      output:
        #"{"recommendations":[{"title":"Fix","model":"example-opus-4","rationale":"Hard","agent":"claude"}]}"#
    )
    var (subState, follow) = (PreviewData.subagentConversation, TranscriptFollow())
    let preFollow =
      follow.contentChanged() == true && !follow.showsJumpToLatest
      && follow.scrollPhaseChanged(isUserScrolling: true) == false
    follow.geometryChanged(isNearBottom: false)
    let awayFollow =
      follow.scrollPhaseChanged(isUserScrolling: false) == false && follow.showsJumpToLatest
      && !follow.layoutGrew() && follow.contentChanged() == false && follow.hasUnseenOutput
      && follow.jumpTitle == "New output"
    _ = follow.scrollPhaseChanged(isUserScrolling: true)
    follow.geometryChanged(isNearBottom: true)
    let backFollow =
      follow.scrollPhaseChanged(isUserScrolling: false) == true && !follow.showsJumpToLatest
    follow.jumpToLatest()
    subState.decisionPhases[PreviewData.subagentCommand.id] = .answered(summary: "Approved")
    let memo = TranscriptLayoutMemo()
    var linkState = conv(sampleRows)
    linkState.turnDurations = ["r1": 1]
    for isCLI in [false, true] {
      var model = TranscriptTableModel()
      _ = model.replaceRows(memo.tableRows(for: linkState, isCLI: isCLI, offersOlder: true))
      var older = linkState
      older.rows.insert(Fix.user("earlier", "Earlier"), at: 0)
      older.revision += 1
      let (extended, entries) = (
        memo.tableRows(for: older, isCLI: isCLI, offersOlder: true), memo.entries(for: older)
      )
      let linksOK =
        ([
          ("u1", "u1"), ("earlier", "earlier"), ("r1", "a1"), ("r2", "a2"), ("absent", nil),
        ] as [(String, String?)]).allSatisfy {
          (model.directMessageID($0.0, in: extended)
            ?? TranscriptFocus.entryID(forMessage: $0.0, in: entries)) == $0.1
        }
      _ = model.replaceRows(extended)
      #expect(linksOK && model.directMessageID("earlier", in: extended) == "earlier")
    }
    let found = TranscriptFind.matchingRows(
      [
        Fix.user("a", "CAFÉ"),
        Row(
          id: "b", role: .assistant,
          attachments: [.init(id: "file", kind: .file, title: "cafe.txt")]),
        Row(
          id: "c", role: .tool,
          activity: .init(
            kind: .toolCall, title: "Read", details: [.init(id: "r", title: "Out", text: "café")])),
        Row(id: "d", role: .tool, text: "Cafe", isActivityOnly: true),
      ], query: "cafe")
    let find = TranscriptFind()
    find.show()
    find.query = "cafe"
    find.accept(found, for: find.query)
    find.step(forward: false)
    let firstSel = find.selected
    find.accept(["older"] + found, for: find.query)
    let keptSel = find.selected
    find.step(forward: true)
    let wrappedSel = find.selected
    find.accept([], for: "stale")
    let staleCount = find.matches.count
    find.close()
    #expect(
      patch.added == 4 && patch.removed == 3 && DiffSummary.parse("plain text") == nil
        && editDiff.files == ["a.ts"] && editDiff.added == 1 && editDiff.removed == 1
        && ToolEditDiff.diff(
          tool: "Write", arguments: writeArgs, output: "File created successfully at: /tmp/n.md")?
          .added == 2
        && ToolEditDiff.diff(tool: "sys_os_write", arguments: writeArgs, output: nil)?.added == 0
        && ToolFieldValue.fields(
          json: #"{"path":"a.swift","limit":20,"recursive":true,"note":null,"tags":["x","y"]}"#
        ).map(\.key) == ["limit", "note", "path", "recursive", "tags"]
        && ToolFieldOutput(" { \"count\": 1 } ")
          == .grid([ToolField(key: "count", value: .scalar("1"))])
        && shown && ideal.width > narrow.width && narrow.height > ideal.height && !repeated
        && plan.isSized && plan.sizedCount == 1 && plan.tasks.first?.model == "example-opus-4"
        && SmartRoutingPlan.shortModelName("example-sonnet-4") == "sonnet"
        && SubagentGroup(state: PreviewData.subagentConversation)?.children
          .first { $0.id == "sess_c3" }?.status == .needsYou
        && SubagentGroup.context(for: PreviewData.subagentCommand, in: subState)
          == "Subagent \u{00B7} Check migrations"
        && preFollow && awayFollow && backFollow
        && follow.contentChanged() == true
        && SubagentGroup(state: subState)?.children.first { $0.id == "sess_c3" }?.status == .working
        && found == ["a", "b", "c"] && firstSel == "c" && keptSel == "c" && wrappedSel == "older"
        && staleCount == 4 && find.matches.isEmpty && find.selected == nil)
  }

  @Test func designLogsFailuresPromptsAndOverview() throws {
    func designBlock(_ fields: [String], asking request: String) -> String {
      let header = "[Design Mode \u{2014} modify this element in the browser preview]"
      return "\(request)\n\n---\n\(([header] + fields).joined(separator: "\n"))\n---"
    }
    let quotedDesign = designBlock(["Element: <h1>", "CSS selector: h1"], asking: "Earlier")
    let parsedDesign = try #require(
      DesignRequest.parse(
        designBlock(
          ["Element: <CheckoutButton>", "CSS selector: button.primary"],
          asking: "\(quotedDesign)\n\nNow")))
    func evt(_ idx: UInt64) -> ExecutionStreamEvent {
      ExecutionStreamEvent(
        index: idx, receivedAt: Date(timeIntervalSince1970: 0), compact: "{}", pretty: "{}")
    }
    let kept = ExecutionStreamLogView.merged([], (0..<600).map { evt(UInt64($0)) })
    let timeStr = ExecutionStreamLogView.time(Date(timeIntervalSince1970: 1_793_502_799.5))
    func failState(failure: String? = nil, error: String? = nil, row: String? = nil)
      -> ConversationViewState
    {
      var header = PreviewData.header
      header.failureMessage = failure
      let rows = row.map {
        [Fix.activityRow(.error, id: "failed", title: "Error", summary: $0, isFailure: true)]
      }
      return ConversationViewState(header: header, rows: rows ?? [], errorMessage: error)
    }
    let sameFail = TranscriptFailures(failState(failure: "boom", error: "boom"))
    let bothFail = TranscriptFailures(failState(failure: "turn", error: "session", row: "row"))
    let prompt = UserPrompt.parse(
      "Fix this\n[Attached: src/main.rs:3-9]\n[Attached file: docs/]\n[Attached: /tmp/upload.png]\n"
    )
    let replies = [
      QuestionReply(question: "Color?", answer: "Blue"), QuestionReply(answer: "**Large**"),
    ]
    let replySource = try #require(QuestionReplyMarkdown.text(replies))
    let sharedBrowser = BrowserTargetState(
      choice: .remote, localUnavailableReason: BrowserTargetState.ownerOnly)
    let overview = SessionOverviewReading(
      EventSection(
        id: "usage", title: "Usage", summary: "",
        details: [
          .init(id: "overview_cost", title: "Session cost", text: "$0.05"),
          .init(id: "overview_models", title: "Cost by model", text: "dear\t$0.05\nfree\t"),
          .init(id: "overview_tokens", title: "Tokens", text: "12400"),
        ]))
    let changes = ChangesList(
      files: [ChangedFile(path: "notes", status: .modified, linesAdded: 2, linesRemoved: 4)],
      totals: ChangeTotals(modified: 1, linesAdded: 2, linesRemoved: 4))
    let child = EventSection(id: "child-row", title: "Reviewer", summary: "", sessionId: "child")
    let ovRows = SessionOverviewRow.rows(
      usage: overview, changes: changes, children: [child], tags: ["child": "~$0.02"],
      failure: "Offline")
    let emptyOv = SessionOverviewRow.rows(
      usage: SessionOverviewReading(nil),
      changes: ChangesList(
        files: [ChangedFile(path: "img.png", status: .created)],
        totals: ChangeTotals(created: 1, linesAdded: 0, linesRemoved: 0)), children: [], tags: [:],
      failure: nil)
    #expect(
      parsedDesign.element == "button.primary"
        && parsedDesign.subject == "<CheckoutButton> button.primary"
        && DesignRequest.parse("Please fix") == nil
        && ExecutionStreamLogView.merged([evt(0), evt(1)], [evt(2)]).map(\.index) == [0, 1, 2]
        && ExecutionStreamLogView.merged([evt(0), evt(1)], [evt(0)]).map(\.index) == [0]
        && kept.count == ExecutionStreamLogView.limit && kept.first?.index == 100
        && timeStr.wholeMatch(of: /\d{2}:\d{2}:\d{2}\.\d{3}/) != nil && timeStr.hasSuffix(":19.500")
        && sameFail.turnFailure == "boom" && sameFail.sessionError == nil
        && TranscriptFailures(failState(failure: "boom", error: "boom", row: "boom")).turnFailure
          == nil
        && bothFail.turnFailure == "turn" && bothFail.sessionError == "session"
        && ErrorRowView.forkLabel(code: "workspace_missing")
          == "Continue in Another Directory\u{2026}"
        && ErrorRowView.forkLabel(code: "rate_limit_exceeded") == nil && prompt.text == "Fix this"
        && prompt.mentions == [
          .init(path: "src/main.rs:3-9", isFolder: false), .init(path: "docs", isFolder: true),
        ] && UserPrompt.collapsed(String(repeating: "a", count: 12_000)) == nil
        && UserPrompt.collapsed(String(repeating: "b", count: 12_001))?.count == 12_000
        && UserPrompt.runs("Before\n\n> first\n>\n> second\n\nReply\n```\n> code\n```")
          .map(\.isQuote) == [false, true, false]
        && QuestionReplyMarkdown.replies(in: replySource) == replies
        && !sharedBrowser.allows(.local) && sharedBrowser.allows(.remote)
        && sharedBrowser.allows(.auto) && overview.cost == "$0.05" && overview.tokens == 12_400
        && SessionOverviewReading.tokens(12_400) == "12.4K"
        && ovRows.map(\.id) == [
          .cost, .model("dear"), .model("free"), .tokens, .files, .lines, .agents,
          .agent("child-row"), .failure,
        ] && ovRows.first { $0.id == .agent("child-row") }?.spokenValue == "Estimated cost ~$0.02"
        && ovRows.first { $0.id == .lines }?.spokenValue == "+2, \u{2212}4"
        && emptyOv.map(\.id) == [.cost, .files] && emptyOv[0].value == "Unavailable")
    if case .paragraph(let quote) = MarkdownParser.parse(replySource).first {
      #expect(quote.isQuestionReplyQuote && String(quote.characters) == "\u{21AA} Re: Color?")
    } else {
      Issue.record("expected quoted question")
    }
  }
}

@Suite("Transcript table model, pacer, navigation and turn rail logic")
@MainActor struct TranscriptTableModelAndPacerTests {
  private typealias Fix = TranscriptFixture
  @Observable final class PacerStore {
    var rows: [Row] = []
    var revision: UInt64 = 0
    func append(_ text: String) {
      rows.append(Row(id: "r\(rows.count)", role: .assistant, text: text))
      revision += 1
    }
    var reader: LiveTranscriptRows { LiveTranscriptRows { (self.rows, self.revision) } }
  }
  private func rows(
    _ state: ConversationViewState, memo: TranscriptLayoutMemo = TranscriptLayoutMemo(),
    isCLI: Bool = false
  ) -> TranscriptTableRows { memo.tableRows(for: state, isCLI: isCLI, offersOlder: true) }
  private func state(turns: Int, startingAt first: Int = 0) -> ConversationViewState {
    Fix.conv(Fix.turns(turns, startingAt: first))
  }

  @Test func tableModelHeightsAndHistoryReuse() throws {
    var (model, conversation) = (TranscriptTableModel(), state(turns: 2))
    _ = model.replaceRows(rows(conversation))
    #expect(model.setWidth(600) == true)
    let answer = try #require(model.index(of: "a1"))
    let estimate = model.provideHeight(at: answer)
    #expect(
      model.record(estimate + 80, at: answer) == true
        && model.record(estimate + 80, at: answer) == false)
    conversation.rows[3].text += "\n\nMore"
    let (prevOrder, change) = (model.ids, model.replaceRows(rows(conversation)))
    let keptOrder = prevOrder.withUnsafeBufferPointer { prev in
      model.ids.withUnsafeBufferPointer {
        Int(bitPattern: $0.baseAddress) == Int(bitPattern: prev.baseAddress)
      }
    }
    let question = try #require(model.index(of: "u1"))
    model.record(40, at: question)
    #expect(
      keptOrder && change.changed == [answer] && !change.orderChanged
        && model.needsMeasure(at: answer) && model.setWidth(600.2) == false
        && model.setWidth(480) == true && model.needsMeasure(at: question))
    model.invalidateHeights()
    let allNeedMeasure = model.rows.indices.allSatisfy { model.needsMeasure(at: $0) }
    _ = model.replaceRows(rows(state(turns: 1, startingAt: 1)))
    #expect(
      allNeedMeasure && model.index(of: "a0") == nil && model.heights.measurement(of: "a0") == nil)
    for isCLI in [false, true] {
      let memo = TranscriptLayoutMemo()
      var (conv, cliModel) = (state(turns: 4), TranscriptTableModel())
      let initial = rows(conv, memo: memo, isCLI: isCLI)
      let history = try #require(initial.history)
      _ = cliModel.replaceRows(initial)
      (conv.rows[7].text, conv.hasMoreHistory) = (conv.rows[7].text + " More.", true)
      let streamed = rows(conv, memo: memo, isCLI: isCLI)
      #expect(streamed.history === history && !cliModel.replaceRows(streamed).orderChanged)
      conv.rows[1].text += " Fix."
      let corrected = rows(conv, memo: memo, isCLI: isCLI)
      let answerZero = try #require(cliModel.index(of: "a0"))
      #expect(
        corrected.history !== history
          && cliModel.replaceRows(corrected).changed.contains(answerZero))
    }
    var crossing = state(turns: 3)
    crossing.rows.insert(
      Row(id: "res", role: .tool, activity: .init(kind: .toolResult, title: "read"), callId: "c"),
      at: 1)
    let crossMemo = TranscriptLayoutMemo()
    _ = rows(crossing, memo: crossMemo)
    crossing.rows.insert(
      contentsOf: [
        Fix.user("earlier", "Read"),
        Row(id: "req", role: .tool, activity: .init(kind: .toolCall, title: "read"), callId: "c"),
      ], at: 0)
    let (page, full) = (rows(crossing, memo: crossMemo), benchRows(8))
    var partial = Fix.conv(Array(full.dropFirst(6)))
    partial.turnDurations = ["r1": 22, "r2": 6, "r4": 10]
    let partialMemo = TranscriptLayoutMemo()
    let firstPage = rows(partial, memo: partialMemo)
    let prior = try #require(firstPage.history)
    var (partialModel, estModel) = (TranscriptTableModel(), TranscriptTableModel())
    _ = partialModel.replaceRows(firstPage)
    partial.rows = full
    let paged = rows(partial, memo: partialMemo)
    _ = estModel.replaceRows(rows(state(turns: 3, startingAt: 5)))
    let prepend = estModel.replaceRows(rows(state(turns: 5, startingAt: 3)))
    _ = estModel.setWidth(600)
    let (far, near) = (
      try #require(estModel.index(of: "a3")), try #require(estModel.index(of: "a7"))
    )
    let given = estModel.givenHeight(at: far)
    estModel.record(estModel.height(at: near) * 3, at: near)
    #expect(
      page.history?.retained == nil && Array(page) == Array(rows(crossing))
        && paged.history?.retained?.identity === prior.identity
        && partialModel.replaceRows(paged).orderChanged && prepend.removed == 1..<1
        && prepend.inserted == 1..<5 && estModel.height(at: far) > given * 2
        && estModel.provideHeight(at: far) == given)
  }

  @Test func offsetsIndexHeadersAndAccessibility() throws {
    var (estModel, prewarm, offsets, rowIndex) = (
      TranscriptTableModel(), TranscriptPrewarmWindow(), TranscriptRowOffsets(),
      TranscriptRowIndex()
    )
    _ = estModel.replaceRows(rows(state(turns: 5, startingAt: 3)))
    let (idxA, idxB, idxC) = (
      try #require(estModel.index(of: "u3")), try #require(estModel.index(of: "a5")),
      try #require(estModel.index(of: "a7"))
    )
    prewarm.move(to: idxA..<(idxB + 1), in: estModel)
    (prewarm["u3"], prewarm["a5"], prewarm["a7"]) = (1, 3, 2)
    prewarm.move(to: idxB..<(idxC + 1), in: estModel)
    var heights = (0..<1025).map { CGFloat($0 % 17 + 1) * 0.5 }
    offsets.rebuild(count: heights.count) { heights[$0] }
    let changed = IndexSet([0, 3, 127, 512, heights.count - 1])
    for idx in changed { heights[idx] = idx.isMultiple(of: 2) ? 0.5 : 29 }
    var reads: [Int] = []
    offsets.update(changed) {
      reads.append($0)
      return heights[$0]
    }
    #expect(
      prewarm["u3"] == nil && prewarm["a5"] == 3 && prewarm["a7"] == 2 && reads == Array(changed))
    for (removed, count) in [
      (1024..<1024, 4), (3..<3, 50), (500..<505, 2), (0..<heights.count + 51, 0), (0..<0, 3),
    ] {
      let safe = min(removed.lowerBound, heights.count)..<min(removed.upperBound, heights.count)
      let inserted = safe.lowerBound..<(safe.lowerBound + count)
      heights.replaceSubrange(safe, with: inserted.map { CGFloat($0 % 29 + 1) * 0.5 })
      offsets.replace(safe, with: inserted) { heights[$0] }
      #expect(offsets.contentHeight == heights.reduce(0, +))
    }
    var expectedIDs: [String] = []
    for (rem, ins) in [
      (0..<0, ["h", "a", "b", "c", "f"]), (1..<1, ["earlier"]), (1..<2, ["merged", "older"]),
      (2..<6, []), (0..<0, ["z"]),
    ] {
      rowIndex.replace(rem, with: ins)
      expectedIDs.replaceSubrange(rem, with: ins)
      #expect(
        rowIndex.ids == expectedIDs
          && Set(expectedIDs).allSatisfy { rowIndex.index(of: $0) == expectedIDs.lastIndex(of: $0) }
      )
    }
    var (hydrating, headerConv, headerModel) = (
      Fix.conv([]), state(turns: 3), TranscriptTableModel()
    )
    (hydrating.isHydrating, headerConv.hasMoreHistory) = (true, true)
    let active = TranscriptTableFooter.Working(
      isBlocked: false, startedAt: Date(timeIntervalSince1970: 10))
    let blocked = TranscriptTableFooter.Working(isBlocked: true, startedAt: nil)
    _ = headerModel.replaceRows(rows(headerConv))
    _ = headerModel.setWidth(600)
    let answerOne = try #require(headerModel.index(of: "a1"))
    headerModel.record(142, at: answerOne)
    headerConv.isLoadingHistory = true
    let loadChange = headerModel.replaceRows(rows(headerConv))
    #expect(
      TranscriptTableHeader(history: .offersOlder).usesNativeHistoryCell
        && TranscriptTableHeader(
          history: .loading, plan: EventSection(id: "plan", title: "Plan", summary: "")
        ).historyControl == nil
        && TranscriptTableHeader(isCLI: false, history: .none, empty: hydrating)
          .usesNativeHistoryCell
        && !TranscriptTableHeader(isCLI: true, history: .none, empty: hydrating)
          .usesNativeHistoryCell
        && TranscriptTableFooter(isCLI: false, working: active).usesNativeWorkingLine
        && !TranscriptTableFooter(isCLI: false, working: blocked).usesNativeWorkingLine
        && TranscriptTableFooter(isCLI: true, working: active).standaloneCLIWorking == active
        && !TranscriptTableFooter(isCLI: false, working: active, turnFailure: "Failed")
          .usesNativeWorkingLine
        && loadChange.changed == [0] && !loadChange.orderChanged
        && headerModel.height(at: answerOne) == 142)
    #if os(macOS)
      var acc = TranscriptAccessibleHistory<String>()
      var (created, readsCount): ([String], Int) = ([], 0)
      let makeProxy: (String) -> String = {
        created.append($0)
        return "proxy:\($0)"
      }
      func read(_ label: String) -> String {
        readsCount += 1
        return label
      }
      let kidsOne = acc.children(
        ids: [TranscriptTableRow.headerID, "u1", "a1", TranscriptTableRow.footerID],
        mounted: [2: ["live-a1"]], makeProxy: makeProxy)
      let kidsTwo = acc.children(
        ids: [TranscriptTableRow.headerID, "u0", "u1", "a1", TranscriptTableRow.footerID],
        mounted: [3: ["live-a1"]], makeProxy: makeProxy)
      let labelsOK =
        acc.label(for: "u1", version: 0, read: { read("First") }) == "First"
        && acc.label(for: "u1", version: 0, read: { read("Stale") }) == "First" && readsCount == 1
        && acc.label(for: "u1", version: 1, read: { read("Next") }) == "Next" && readsCount == 2
      acc.removed("u1")
      #expect(
        kidsOne == ["proxy:u1", "live-a1"] && kidsTwo == ["proxy:u0", "proxy:u1", "live-a1"]
          && created == ["u1", "a1", "u0"] && labelsOK
          && acc.label(for: "u1", version: 0, read: { read("Again") }) == "Again" && readsCount == 3
      )
    #endif
  }

  @Test func rowsPacerBehavior() async throws {
    func waitPublished(_ pacer: TranscriptRowsPacer, _ count: Int) async throws {
      for _ in 0..<500 where pacer.published < count {
        try await Task.sleep(for: .milliseconds(20))
      }
    }
    let (store, pacer) = (PacerStore(), TranscriptRowsPacer(interval: .milliseconds(40)))
    #expect(pacer.rows(from: store.reader).revision == 0)
    for idx in 0..<5 { store.append("delta \(idx)") }
    try await waitPublished(pacer, 1)
    try await Task.sleep(for: .milliseconds(120))
    #expect(pacer.published == 1 && pacer.rows(from: store.reader).revision == 5)
    pacer.setShown(false)
    store.append("hidden")
    try await Task.sleep(for: .milliseconds(120))
    #expect(pacer.published == 1)
    pacer.setShown(true)
    #expect(pacer.published == 2 && pacer.rows(from: store.reader).revision == 6)
    pacer.hold()
    store.append("held")
    try await Task.sleep(for: .milliseconds(120))
    #expect(pacer.published == 2)
    pacer.release()
    #expect(pacer.published == 3 && pacer.rows(from: store.reader).revision == 7)
    let (pageStore, pagePacer) = (PacerStore(), TranscriptRowsPacer(interval: .seconds(60)))
    pageStore.append("first")
    _ = pagePacer.rows(from: pageStore.reader)
    pageStore.rows.insert(Fix.user("older", "older"), at: 0)
    pageStore.revision += 1
    pagePacer.showCompletedPage(from: pageStore.reader)
    try await waitPublished(pagePacer, 1)
    #expect(pagePacer.rows(from: pageStore.reader).rows.first?.id == "older")
    pagePacer.hold()
    pageStore.rows.insert(Fix.user("held", "held"), at: 0)
    pageStore.revision += 1
    pagePacer.showCompletedPage(from: pageStore.reader)
    #expect(pagePacer.published == 1)
    pagePacer.release()
    #expect(pagePacer.rows(from: pageStore.reader).rows.first?.id == "held")
    let (switchPacer, old, next) = (
      TranscriptRowsPacer(interval: .milliseconds(10)), PacerStore(), PacerStore()
    )
    old.append("first")
    var state = ConversationViewState(header: Fix.header)
    #expect(switchPacer.state(state, reading: old.reader).rows.map(\.text) == ["first"])
    switchPacer.hold()
    old.append("stale")
    next.append("second")
    state.header.id = "second"
    let (mdStore, mdPacer) = (
      PacerStore(), TranscriptRowsPacer(interval: .milliseconds(40), preparingLimit: .seconds(10))
    )
    _ = mdPacer.rows(from: mdStore.reader)
    let texts = (0..<3).map { "First page \($0) with `code` \(UUID())" }
    for text in texts { mdStore.append(text) }
    try await waitPublished(mdPacer, 1)
    #expect(
      switchPacer.state(state, reading: next.reader).rows.map(\.text) == ["second"]
        && switchPacer.state(state, reading: nil).rows.isEmpty && mdPacer.published == 1
        && !mdPacer.isPreparing && texts.allSatisfy { MarkdownCache.shared.contains($0) })
  }

  @Test func navigationAndTurnRailLogic() async throws {
    var visited: [Int] = []
    let target = TranscriptNavigation.target(.previous, in: 1_000..<11_000, from: 9_997) {
      visited.append($0)
      return $0.isMultiple(of: 5)
    }
    var model = TranscriptTableModel()
    for start in [5, 3] {
      _ = model.replaceRows(rows(state(turns: 9 - start, startingAt: start)))
      let answerSix = try #require(model.index(of: "a6"))
      #expect(
        model.rows.userMessage(.previous, from: answerSix..<(answerSix + 2)) == "u6"
          && model.rows.userMessage(.next, from: answerSix..<(answerSix + 2)) == "u7")
    }
    var atTop = true
    for offset: CGFloat in [0, 6, 0, 7, 2, 5] {
      atTop = ScrollTopReveal.isAtTop(offset, wasAtTop: atTop)
      #expect(atTop)
    }
    var benchRows = benchRows(10)
    benchRows[benchRows.count - 1].isStreaming = true
    let memo = TranscriptLayoutMemo()
    var benchState = Fix.conv(benchRows, status: .running)
    let firstPtr = memo.turns(for: benchState).withUnsafeBufferPointer {
      Int(bitPattern: $0.baseAddress)
    }
    benchState.rows[benchState.rows.count - 1].text += " more"
    let samePtr = memo.turns(for: benchState).withUnsafeBufferPointer {
      Int(bitPattern: $0.baseAddress)
    }
    benchState.rows.append(Fix.user("u11", "Next"))
    let previewEntries = memo.entries(
      for: Fix.conv([Fix.user("u1", "Fix"), Fix.answer("a1", "Looking", responseID: "r1")]))
    #expect(
      target == 9_995 && visited == [9_996, 9_995]
        && ScrollTopReveal.change(delta: -20, isAtTop: false, isRevealed: false) == .reveal
        && ScrollTopReveal.change(delta: 20, isAtTop: false, isRevealed: true) == .hide
        && ScrollTopReveal.change(delta: -0.5, isAtTop: false, isRevealed: false) == .unchanged
        && samePtr == firstPtr
        && memo.turns(for: benchState).last == TranscriptTurn(id: "u11", text: "Next")
        && TurnRailModel.responsePreview(after: "u1", in: previewEntries) == "Looking"
        && TurnRailModel.responsePreview(after: "missing", in: previewEntries).isEmpty)
    for round in 0..<40 {
      var order = (0..<Int.random(in: 0...30)).map { "r\($0)" }
      if round.isMultiple(of: 8), let repeated = order.randomElement() { order.append(repeated) }
      let turns = order.filter { _ in Bool.random() }.map { TranscriptTurn(id: $0, text: $0) }
      let visible = Set(order.filter { _ in Int.random(in: 0..<4) == 0 } + ["offscreen"])
      #expect(
        TurnPlaces(order: order, turns: turns).activeTurn(visible: visible)
          == TurnRailModel.activeTurn(order: order, turns: Set(turns.map(\.id)), visible: visible))
    }
    func rail(_ ids: Range<Int>, active: Int, hovering: Bool = false) -> TurnRailContent {
      let railModel = TurnRailModel()
      railModel.setTurns(ids.map { TranscriptTurn(id: String($0), text: "Turn \($0)") })
      return TurnRailContent(
        turns: railModel.turns, indices: railModel.indices, activeID: String(active),
        hoveredID: hovering ? "0" : nil, jump: { _ in }, offsetChanged: { _ in }, loadOlder: {})
    }
    var follow = TurnRailFollow()
    for (range, active, hovering, offset, height, scrolling, expected):
      (Range<Int>, Int, Bool, CGFloat, CGFloat, Bool, CGFloat?) in [
        (0..<100, 50, false, 0, 0, false, nil), (0..<100, 50, false, 0, 288, false, 284),
        (0..<100, 99, false, 129, 288, false, 560), (0..<100, 0, false, 560, 288, false, 0),
        (0..<100, 80, true, 364, 288, false, nil), (0..<100, 90, false, 364, 288, true, nil),
        (-20..<100, 90, true, 100, 288, false, 100 + 20 * TurnRail.pitch),
      ]
    {
      #expect(
        follow.target(
          for: rail(range, active: active, hovering: hovering), offset: offset, height: height,
          scrolling: scrolling) == expected)
    }
    let (pointer, locY) = (TurnRailPointer(), TurnRail.fade + 2.5 * TurnRail.pitch)
    var notes = 0
    pointer.changed = { notes += 1 }
    pointer.move(to: locY)
    #expect(pointer.hit == TurnRailPointer.Hit(index: 2, centerY: locY) && notes == 1)
    pointer.scrolled(to: 10 * TurnRail.pitch)
    try await Task.sleep(for: .milliseconds(50))
    #expect(pointer.hit == TurnRailPointer.Hit(index: 12, centerY: locY) && notes == 2)
    pointer.move(to: nil)
    #expect(pointer.hit == nil && notes == 3)
  }
}
