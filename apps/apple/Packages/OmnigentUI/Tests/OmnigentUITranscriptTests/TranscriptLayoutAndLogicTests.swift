import enum OmnigentCoreFFI.ActivityKind
import enum OmnigentCoreFFI.AttachmentKind
import enum OmnigentCoreFFI.DecisionKind
import enum OmnigentCoreFFI.DecisionResponse
import enum OmnigentCoreFFI.FieldKind
import enum OmnigentCoreFFI.PersistMode
import enum OmnigentCoreFFI.ReportedValue
import enum OmnigentCoreFFI.RowRole
import enum OmnigentCoreFFI.StartupDelivery
import enum OmnigentCoreFFI.TurnStatus
import struct OmnigentCoreFFI.Activity
import struct OmnigentCoreFFI.Attachment
import struct OmnigentCoreFFI.DetailSection
import struct OmnigentCoreFFI.EventSection
import struct OmnigentCoreFFI.QuestionReply
import struct OmnigentCoreFFI.SessionHeader
import struct OmnigentCoreFFI.SessionSettings
import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

@Suite("Transcript layout")
struct TranscriptLayoutTests {
  private func call(_ id: String, _ callID: String, kind: ActivityKind = .toolCall) -> Row {
    Row(id: id, role: .tool, activity: Activity(kind: kind, title: id), callId: callID)
  }

  @Test("groups consecutive tool calls, pairs results by call id, splits on activities and drops lifecycle")
  func groupsToolsAndLifecycle() throws {
    let rows = [
      Row(
        id: "res", role: .tool, activity: Activity(kind: .resource, title: "Terminal"),
        isActivityOnly: true),
      Row(id: "u1", role: .user, text: "Hi"),
      call("c1", "a"),
      call("c2", "b"),
      call("r1", "a", kind: .toolResult),
      Row(id: "think", role: .tool, activity: Activity(kind: .reasoning, title: "Reasoning")),
      call("r9", "zz", kind: .toolResult),
      Row(id: "a1", role: .assistant, text: "Done"),
    ]
    let items = TranscriptLayout.items(for: rows)
    #expect(items.map(\.id) == ["u1", "tools:c1", "think", "tools:r9", "a1"])
    guard case .tools(_, let entries) = items[1] else {
      Issue.record("expected a tool group")
      return
    }
    #expect(entries.map(\.id) == ["c1", "c2"])
    #expect(entries[0].result?.id == "r1" && !entries[0].isRunning)
    #expect(entries[1].result == nil && entries[1].isRunning)
  }

  @Test("a settled turn folds its tool work and keeps the final answer and errors visible")
  func workedFold() {
    let rows = [
      Row(id: "u", role: .user, text: "Hi"),
      Row(
        id: "c1", role: .tool, activity: Activity(kind: .toolCall, title: "Bash"), callId: "a",
        responseId: "r"),
      Row(
        id: "o1", role: .tool, activity: Activity(kind: .toolResult, title: "out"), callId: "a",
        responseId: "r"),
      Row(
        id: "think", role: .tool, activity: Activity(kind: .reasoning, title: "Reasoning"),
        responseId: "r"),
      Row(
        id: "err", role: .tool, activity: Activity(kind: .error, title: "Error", isFailure: true),
        responseId: "r"),
      Row(id: "a1", role: .assistant, text: "Done", responseId: "r"),
    ]
    let segments = TurnLayout.segments(TranscriptLayout.items(for: rows), isRunning: false)
    #expect(segments.map(\.id) == ["u", "worked:tools:c1", "err", "a1"])
    guard case .worked(_, let response, let items, let live) = segments[1] else {
      Issue.record("expected a Worked fold")
      return
    }
    #expect(response == "r" && items.map(\.id) == ["tools:c1", "think"] && !live)
  }

  @Test("in the live turn the steps still growing are open; steps an answer followed are closed")
  func liveTurn() {
    var rows = [
      Row(id: "u", role: .user, text: "Hi"),
      Row(id: "c1", role: .tool, activity: Activity(kind: .toolCall, title: "Read"), callId: "a"),
    ]
    func lives(_ rows: [Row]) -> [Bool] {
      TurnLayout.segments(TranscriptLayout.items(for: rows), isRunning: true).compactMap {
        if case .worked(_, _, _, let live) = $0 { live } else { nil }
      }
    }
    #expect(lives(rows) == [true])
    rows.append(Row(id: "live", role: .assistant, text: "So far", isStreaming: true))
    #expect(lives(rows) == [false])
    rows.append(
      Row(id: "c2", role: .tool, activity: Activity(kind: .toolCall, title: "Bash"), callId: "b"))
    #expect(lives(rows) == [false, true])
  }

  @Test("3,000 rows lay out quickly with unique, stable ids")
  func largeTranscript() {
    let state = PreviewData.largeConversation(count: 3_000)
    let items = TranscriptLayout.items(for: state.rows)
    #expect(Set(items.map(\.id)).count == items.count)
    #expect(items.map(\.id) == TranscriptLayout.items(for: state.rows).map(\.id))
  }
}

@Suite("Transcript layout and environment stay stable between changes")
@MainActor
struct TranscriptMemoTests {
  static func conversation(rows: [Row], status: TurnStatus = .running) -> ConversationViewState {
    ConversationViewState(
      header: SessionHeader(id: "sess", title: "Memo", status: status), rows: rows)
  }

  static let rows = [
    Row(id: "u1", role: .user, text: "Fix the bug"),
    Row(id: "a1", role: .assistant, text: "Looking", responseId: "r1"),
    Row(id: "u2", role: .user, text: "And add tests"),
    Row(id: "a2", role: .assistant, text: "On it", isStreaming: true, responseId: "r2"),
  ]

  static func fullBlocks(_ state: ConversationViewState) -> [CLIBlock] {
    CLILayout.blocks(
      TranscriptView.segments(for: state), durations: state.turnDurations,
      timestamps: state.timestamps, isRunning: state.header.status == .running)
  }

  @Test("the same rows reuse the layout; a streamed delta recomputes it")
  func layoutComputedOncePerChange() {
    let memo = TranscriptLayoutMemo()
    var state = Self.conversation(rows: Self.rows)
    let first = memo.entries(for: state)
    _ = memo.entries(for: Self.conversation(rows: Self.rows))
    _ = memo.blocks(for: state)
    _ = memo.blocks(for: state)
    #expect(memo.computations == 1)
    #expect(first.map(\.segment) == TranscriptView.segments(for: state))

    state.rows[3].text += " now"
    let streamed = memo.entries(for: state)
    #expect(memo.computations == 2)
    #expect(streamed.map(\.segment) == TranscriptView.segments(for: state))
  }

  @Test("row copies and independently decoded rows preserve value equality across edits")
  func rowSnapshotEquality() {
    func decode() -> Row {
      Row(id: "answer", role: .tool, text: "old", activity: Activity(kind: .toolCall, title: "Run"))
    }
    let original = decode()
    var updated = original
    #expect(Set([original, updated, decode()]).count == 1)
    updated.text += " output"
    updated.activity?.status = "done"
    updated.awaitingAgentSince = Date(timeIntervalSince1970: 123)
    #expect(original.text == "old" && original.activity?.status == nil)
    #expect(Set([original, updated]).count == 2)
    var decoded = decode()
    decoded.activity?.status = "done"
    decoded.text = "old output"
    decoded.awaitingAgentSince = updated.awaitingAgentSince
    #expect(Set([updated, decoded]).count == 1)
  }

  @Test("a streamed delta folds only the open turn, and matches a full rebuild")
  func deltaReusesSettledTurns() {
    var rows = TranscriptBenchmarks.rows(turns: 12)
    rows[rows.count - 1].isStreaming = true
    let memo = TranscriptLayoutMemo()
    var state = Self.conversation(rows: rows)
    _ = memo.entries(for: state)
    for word in ["more", "words", "here"] {
      state.rows[state.rows.count - 1].text += " \(word)"
      #expect(memo.entries(for: state).map(\.segment) == TranscriptView.segments(for: state))
    }
    #expect(memo.prefixReuses == 3)

    state.rows[1].activity?.status = "failed"
    #expect(memo.entries(for: state).map(\.segment) == TranscriptView.segments(for: state))
    #expect(memo.prefixReuses == 3)
    state.rows[state.rows.count - 1].isStreaming = false
    state.header.status = .idle
    let settled = memo.entries(for: state)
    let lastID = state.rows[state.rows.count - 1].id
    #expect(settled.last?.decorations[lastID]?.showsActions == true)
  }

  @Test("CLI blocks keep the settled turns' blocks across deltas and match a full rebuild")
  func cliBlocksReuseSettledTurns() {
    var rows = TranscriptBenchmarks.rows(turns: 12)
    for index in rows.indices {
      rows[index].createdAt = Date(timeIntervalSinceReferenceDate: 7e8 + Double(index) * 30)
    }
    rows[rows.count - 1].isStreaming = true
    let memo = TranscriptLayoutMemo()
    var state = Self.conversation(rows: rows)
    state.turnDurations = ["r3": 4]
    #expect(memo.blocks(for: state).map(\.block) == Self.fullBlocks(state))
    for word in ["more", "words"] {
      state.rows[state.rows.count - 1].text += " \(word)"
      let blocks = memo.blocks(for: state)
      #expect(blocks.map(\.block) == Self.fullBlocks(state))
      #expect(blocks.contains { $0.id == "footer:a3" } && !blocks.contains { $0.id == "footer:a12" })
    }
    #expect(memo.prefixReuses == 2)
    state.rows[state.rows.count - 1].isStreaming = false
    state.header.status = .idle
    #expect(memo.blocks(for: state).contains { $0.id == "footer:a12" })
  }

  @Test("a steer inside a response keeps its Worked for on the answer after it")
  func steerDecoratesAcrossTheMessage() {
    let rows = [
      Row(id: "u1", role: .user, text: "Fix it"),
      Row(id: "a1", role: .assistant, text: "Starting", responseId: "r1"),
      Row(id: "u2", role: .user, text: "Also the tests"),
      Row(id: "a2", role: .assistant, text: "Done", responseId: "r1"),
    ]
    var state = Self.conversation(rows: rows, status: .idle)
    state.turnDurations = ["r1": 30]
    let entries = TranscriptLayoutMemo().entries(for: state)
    #expect(entries.first { $0.id == "a1" }?.decorations["a1"]?.workedFor == nil)
    #expect(entries.first { $0.id == "a2" }?.decorations["a2"]?.workedFor == 30)
  }

  @Test("environment relay preserves identity and forwards latest actions and links")
  func relayForwardsLatestActions() throws {
    let relay = TranscriptEnvironmentRelay()
    var opened: [String] = []
    var links: [URL] = []
    _ = relay.publish(
      ConversationActions(
        openSession: { opened.append("first \($0)") },
        openURL: { _ in links.append(URL(filePath: "/old")) }))
    let openURL = relay.openURL
    let published = relay.publish(
      ConversationActions(
        openSession: { opened.append("second \($0)") }, openURL: { links.append($0) }))
    #expect(relay.publications == 1)
    published.openSession?("child")
    relay.actions.openSession?("tab")
    let url = try #require(URL(string: "https://example.com"))
    openURL(url)
    #expect(opened == ["second child", "second tab"] && links == [url])
  }
}

@Suite("Turn folds, trailing wrap-up and markers")
struct TranscriptTurnStructureTests {
  private typealias Fixture = TranscriptFixture

  private func marker(_ id: String, _ kind: ActivityKind = .subagentMarker) -> Row {
    var row = Fixture.activityRow(
      kind, id: id, title: "Started", summary: "Explore auth", status: "delegated",
      details: [DetailSection(id: "session", title: "Session", text: "child-1", isCode: true)])
    row.responseId = "subagent_\(id)"
    return row
  }

  private func segments(_ rows: [Row], isRunning: Bool = false) -> [TurnSegment] {
    TurnLayout.segments(TranscriptLayout.items(for: rows), isRunning: isRunning)
  }

  @Test("narration stays visible, trailing wrap-up joins work, and no-message turns stay open")
  func turnFoldingAndWrapUp() {
    func tool(_ id: String, _ title: String) -> Row {
      Row(
        id: id, role: .tool, activity: Activity(kind: .toolCall, title: title), callId: id,
        responseId: "r")
    }
    let rows = [
      Row(id: "u", role: .user, text: "Hi"),
      tool("c1", "Read"),
      Row(id: "a1", role: .assistant, text: "Looking at the tests next.", responseId: "r"),
      tool("c2", "Bash"),
      Row(id: "a2", role: .assistant, text: "All green.", responseId: "r"),
      Row(
        id: "think", role: .tool, activity: Activity(kind: .reasoning, title: "Reasoning"),
        responseId: "r"),
    ]
    let folded = segments(rows)
    #expect(folded.map(\.id) == ["u", "worked:tools:c1", "a1", "worked:tools:c2", "a2"])
    #expect(folded[3].items.map(\.id) == ["tools:c2", "think"])
    #expect(TranscriptLayoutMemo.lastAnswerIDs(folded) == ["r": "a2"])

    let noAnswer = segments([Row(id: "u", role: .user, text: "Hi"), tool("c1", "Read"), Row(id: "u2", role: .user, text: "Next")])
    #expect(noAnswer.map(\.id) == ["u", "tools:c1", "u2"])

    var diffActivity = Activity(kind: .toolCall, title: "turn_diff", summary: "")
    diffActivity.status = "completed"
    let turnDiff = TranscriptItem.tools(
      id: "t2", entries: [ToolEntry(call: Row(id: "t2", role: .assistant, activity: diffActivity), result: nil)])
    let shell = TranscriptItem.tools(
      id: "t1", entries: [ToolEntry(call: Row(id: "t1", role: .assistant, activity: Activity(kind: .toolCall, title: "shell", summary: "", status: "completed")), result: nil)])
    let answer = TranscriptItem.message(Row(id: "a", role: .assistant, text: "Done."))
    let wrapped = TurnLayout.segments([shell, answer, turnDiff], isRunning: false)
    #expect(wrapped.count == 2 && wrapped[0].items.map(\.id) == ["tools:t1", "tools:t2"])
  }

  @Test("notices start turns, subagent markers fold with work, and task stretches time independently")
  func markersAndJournalWrites() {
    let notice = Fixture.activityRow(
      .systemNotice, id: "n1", title: "Timer t1 fired", status: "timer_fired")
    let noticed = segments([
      Fixture.user("u"), Fixture.toolCall("c1"), Fixture.answer("a1"), notice,
      Fixture.toolCall("c2"), Fixture.answer("a2"),
    ])
    #expect(noticed.map(\.id) == ["u", "worked:tools:c1", "a1", "n1", "worked:tools:c2", "a2"])
    #expect(noticed.filter(\.isUserMessage).map(\.id) == ["u"])

    var timed = [
      Fixture.toolCall("first"), marker("task", .taskMarker),
      Fixture.toolCall("second"), Fixture.answer("answer"),
    ]
    for (index, time) in [0.0, 4.0, 5.0, 10.0].enumerated() {
      timed[index].createdAt = Date(timeIntervalSince1970: time)
    }
    let durations = TurnLayout.workDurations(
      segments(timed), byResponse: ["resp-1": 10], timestamps: ["task": Date(timeIntervalSince1970: 50)])
    #expect(durations == ["tools:first": 4, "tools:second": 6])

    let accepted = [
      Fixture.toolCall("call-ok", title: "mcp__omnigent__sys_journal_write_status", status: "completed"),
      Fixture.toolResult("res-ok", callID: "call-ok", output: "{\"ok\": true}"),
    ]
    let rejected = [
      Fixture.toolCall("call-err", title: "sys_journal_write_plan", status: "completed"),
      Fixture.toolResult("res-err", callID: "call-err", output: "{\"error\": \"unknown step\"}"),
    ]
    #expect(TranscriptLayout.items(for: accepted).isEmpty)
    #expect(TranscriptLayout.items(for: rejected).count == 1)
  }
}

@Suite("Decisions, sub-agents, follow state and tool parsing")
struct TranscriptDomainLogicTests {
  @Test("decision forms validate locally, build typed values, and flag standing permissions")
  func decisionForms() {
    let fields = PreviewData.formFields
    var draft = FormDraft()
    #expect(draft.localProblem(for: fields) == "Enter PR title.")
    draft.text["title"] = "Coalesce refreshes"
    draft.booleans["draft"] = false
    draft.selected["base"] = ["main"]
    draft.custom["base"] = "hotfix"
    draft.selected["labels"] = ["tests", "auth"]
    draft.text["reviewers"] = "two"
    #expect(draft.localProblem(for: fields) == "Reviewers must be a whole number.")
    draft.text["reviewers"] = "2"
    #expect(draft.localProblem(for: fields) == nil)
    let values = draft.values(for: fields)
    #expect(values["base"] == .text(value: "hotfix") && values["reviewers"] == .integer(value: 2))
    #expect(DecisionResponse.approvePersist(mode: .always).changesStandingPermissions)
    #expect(!DecisionResponse.approve.changesStandingPermissions)
    var state = PreviewData.conversation
    state.decisions = [PreviewData.answered, PreviewData.choice]
    #expect(state.pendingDecisions.map(\.id) == [PreviewData.choice.id])
  }

  @Test("sidebar sections, completions, approval modes and inspector sections parse cleanly")
  func sidebarAndCompletions() throws {
    let sections = SidebarSections.sections(PreviewData.sidebar)
    #expect(sections.map(\.title) == ["Pinned", "Projects", "Shared", "Sessions"])
    let slash = ComposerCompletions(draft: "/re", commands: PreviewData.slashCommands, mentions: [])
    #expect(slash.items.map(\.title) == ["/review"] && slash.applying(slash.items[0]) == "/review ")
    var modes = PreviewData.claudeModes
    #expect(modes.next?.label == "Auto-edit")
    modes.selectedID = "auto"
    #expect(modes.next?.label == "Ask first")
    let state = PreviewData.conversation
    let todos = SectionReading.todos(try #require(state.section("todos")))
    #expect(todos.map(\.state) == [.completed, .completed, .inProgress, .pending])
    let usage = SectionReading.usage(try #require(state.section("usage")))
    #expect(usage.contextTokens == 84_200)
  }

  @Test("smart routing plan sizes tasks and sub-agent groups track mirrored requests")
  func smartRoutingAndSubagents() throws {
    let arguments = #"""
      {"tasks":[{"title":"Fix login","agents":[{"agent":"codex"},{"agent":"claude"}]},
                {"title":"Write docs","agents":[]}]}
      """#
    let output = #"""
      {"recommendations":[{"title":"Fix login","model":"databricks-claude-opus-4",
                            "rationale":"Hard bug","agent":"claude"}]}
      """#
    let plan = SmartRoutingPlan.read(arguments: arguments, output: output)
    #expect(plan.isSized && plan.sizedCount == 1 && plan.tasks.first?.model == "databricks-claude-opus-4")
    #expect(SmartRoutingPlan.shortModelName("databricks-claude-sonnet-4") == "sonnet")

    var state = PreviewData.subagentConversation
    let blocked = try #require(SubagentGroup(state: state)?.children.first { $0.id == "sess_c3" })
    #expect(blocked.status == .needsYou)
    #expect(
      SubagentGroup.context(for: PreviewData.subagentCommand, in: state)
        == "Subagent \u{00B7} Check migrations")
    state.decisionPhases[PreviewData.subagentCommand.id] = .answered(summary: "Approved")
    #expect(SubagentGroup(state: state)?.children.first { $0.id == "sess_c3" }?.status == .working)
  }

  @Test("TranscriptFollow pauses when scrolled up, marks unseen output, and resumes at bottom")
  func transcriptFollowStateMachine() {
    var follow = TranscriptFollow()
    #expect(follow.contentChanged() && !follow.showsJumpToLatest)
    #expect(follow.scrollPhaseChanged(isUserScrolling: true) == false)
    follow.geometryChanged(isNearBottom: false)
    #expect(follow.scrollPhaseChanged(isUserScrolling: false) == false)
    #expect(follow.showsJumpToLatest && !follow.layoutGrew())
    #expect(!follow.contentChanged() && follow.hasUnseenOutput && follow.jumpTitle == "New output")
    _ = follow.scrollPhaseChanged(isUserScrolling: true)
    follow.geometryChanged(isNearBottom: true)
    #expect(follow.scrollPhaseChanged(isUserScrolling: false) && !follow.showsJumpToLatest)
    follow.jumpToLatest()
    #expect(follow.contentChanged() == true)
  }

  @Test("tool diffs, fields and ToolDiffDocument parse patches, JSON objects and refit widths")
  @MainActor
  func toolDiffsAndFields() throws {
    let patch = try #require(DiffSummary.parse(PreviewData.patch))
    #expect(patch.added == 4 && patch.removed == 3)
    let editArgs = #"{"path": "a.ts", "oldText": "x", "newText": "y"}"#
    let editDiff = try #require(ToolEditDiff.diff(tool: "edit", arguments: editArgs, output: nil))
    #expect(editDiff.files == ["a.ts"] && editDiff.added == 1 && editDiff.removed == 1)
    let writeArgs = #"{"file_path": "/tmp/n.md", "content": "one\ntwo"}"#
    #expect(
      ToolEditDiff.diff(tool: "Write", arguments: writeArgs, output: "File created successfully at: /tmp/n.md")?.added == 2)
    #expect(ToolEditDiff.diff(tool: "sys_os_write", arguments: writeArgs, output: nil)?.added == 0)

    let fields = ToolFieldValue.fields(
      json: #"{"path":"a.swift","limit":20,"recursive":true,"note":null,"tags":["x","y"]}"#)
    #expect(fields.map(\.key) == ["limit", "note", "path", "recursive", "tags"])
    #expect(ToolFieldOutput(" { \"count\": 1 } ") == .grid([ToolField(key: "count", value: .scalar("1"))]))

    let document = ToolDiffDocument()
    let font = NativeFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    let sample = try #require(
      DiffSummary.parse("@@ -1 +1 @@\n-previous\n+" + String(repeating: "👩🏽‍💻 next ", count: 24) + "\n"))
    let lines = sample.lines.dropFirst()
    #expect(document.show(lines, font: font, in: NativeViewContext()))
    let ideal = document.measure(wrappingAt: nil)
    let narrow = document.measure(wrappingAt: 125)
    #expect(ideal.width > narrow.width && narrow.height > ideal.height)
    #expect(!document.show(lines, font: font, in: NativeViewContext()))
    #expect(DiffSummary.parse("plain text with no hunks") == nil)
  }

  @Test("TranscriptPrewarmWindow retains in-range row versions and evicts scrolled-out or removed rows")
  @MainActor
  func prewarmWindowEvictionAndVersionTracking() throws {
    var model = TranscriptTableModel()
    let rows = TranscriptFixture.turns(6)
    let state = ConversationViewState(header: TranscriptFixture.header, rows: rows)
    _ = model.replaceRows(
      TranscriptLayoutMemo().tableRows(for: state, isCLI: false, offersOlder: false))

    var window = TranscriptPrewarmWindow()
    let u0 = try #require(model.index(of: "u0"))
    let a2 = try #require(model.index(of: "a2"))
    let a5 = try #require(model.index(of: "a5"))
    window.move(to: u0..<(a2 + 1), in: model)
    window["u0"] = 1
    window["a2"] = 3
    window["a5"] = 2

    window.move(to: a2..<(a5 + 1), in: model)
    #expect(window["u0"] == nil)
    #expect(window["a2"] == 3 && window["a5"] == 2)

    let shorter = ConversationViewState(
      header: TranscriptFixture.header, rows: Array(rows.prefix(6)))
    _ = model.replaceRows(
      TranscriptLayoutMemo().tableRows(for: shorter, isCLI: false, offersOlder: false))
    window.move(to: u0..<(a2 + 1), in: model)
    #expect(window["a2"] == 3 && window["a5"] == nil)
  }

  @Test("TranscriptLayoutMemo builds distinct Chat and CLI table row sequences with header/footer invariants")
  @MainActor
  func tableRowsChatVsCLIStructure() throws {
    let finished = Date(timeIntervalSince1970: 1_700_000_000)
    let rows = [
      Row(id: "u1", role: .user, text: "Run checks"),
      Row(
        id: "c1", role: .tool, activity: Activity(kind: .toolCall, title: "Bash"), callId: "c1",
        responseId: "r1"),
      Row(
        id: "o1", role: .tool, activity: Activity(kind: .toolResult, title: "Output"), callId: "c1",
        responseId: "r1"),
      Row(id: "a1", role: .assistant, text: "All green.", responseId: "r1", createdAt: finished),
    ]
    var state = ConversationViewState(
      header: TranscriptFixture.header, rows: rows, hasMoreHistory: true)
    state.turnDurations = ["r1": 9]
    let memo = TranscriptLayoutMemo()

    let chat = memo.tableRows(for: state, isCLI: false, offersOlder: true)
    #expect(chat.first?.id == TranscriptTableRow.headerID && chat.last?.id == TranscriptTableRow.footerID)
    #expect(chat.contains { $0.kind == .worked } && !chat.contains { $0.kind == .cliFooter })
    if case .header(let header) = chat.first?.content {
      #expect(header.history == .offersOlder && !header.isCLI)
    } else {
      Issue.record("Expected table header")
    }

    let cli = memo.tableRows(for: state, isCLI: true, offersOlder: false)
    #expect(cli.first?.id == TranscriptTableRow.headerID && cli.last?.id == TranscriptTableRow.footerID)
    #expect(cli.contains { $0.kind == .cliFooter })
    if case .header(let header) = cli.first?.content {
      #expect(header.history == .none && header.isCLI)
    } else {
      Issue.record("Expected CLI table header")
    }
  }
}

/// Shared multi-turn transcript fixtures for transcript tests.
@MainActor
enum TranscriptBenchmarks {
  enum Content { case mixed, nativeScroll }

  static func answer(_ turn: Int, content: Content = .mixed) -> String {
    var parts = [
      "## Step \(turn)",
      "The handler calls `process(batch:)` once per item, which is quadratic; batching fixes it. "
        + "See [the note](https://example.com/design).",
      "- Moved parsing out of the loop\n- Kept the API\n  - nested *detail*\n- Added a test",
    ]
    if turn.isMultiple(of: 2) {
      let lines = (0..<(40 + turn % 60)).map { "  var field\($0): [String: Int] = [\"k\": \($0)]" }
      parts.append("```swift\nstruct Model\(turn) {\n\(lines.joined(separator: "\n"))\n}\n```")
    }
    if turn.isMultiple(of: 3) {
      let rows = (0..<8).map { index in
        let team = "team-\(index % 4)"
        let owner =
          content == .nativeScroll ? "[\(team)](https://example.test/item/\(index))" : team
        return "| \(index) | \(owner) | done | \(index * 37) | `item_\(index)` |"
      }
      parts.append(
        "| Step | Owner | Status | ms | Notes |\n| --- | :---: | --- | ---: | --- |\n"
          + rows.joined(separator: "\n"))
    }
    if turn.isMultiple(of: 4) { parts.append("- [x] reproduce\n- [ ] ship") }
    if content == .mixed && turn.isMultiple(of: 5) {
      parts.append("Cost \\(O(n \\log n)\\):\n\n$$\nT(n) = 2T(n/2) + n\n$$")
    }
    if content == .mixed && turn.isMultiple(of: 7) {
      parts.append("```mermaid\ngraph TD\n  A --> B\n```")
    }
    return parts.joined(separator: "\n\n")
  }

  static func rows(turns: Int, startingAt first: Int = 1, content: Content = .mixed) -> [Row] {
    (first..<(first + turns)).flatMap { turn -> [Row] in
      let response = "r\(turn)"
      return [
        Row(id: "u\(turn)", role: .user, text: "Look at step \(turn)", responseId: "t\(turn)"),
        Row(
          id: "c\(turn)", role: .tool, activity: Activity(kind: .toolCall, title: "bash"),
          callId: "call\(turn)", responseId: response),
        Row(
          id: "o\(turn)", role: .tool,
          activity: Activity(kind: .toolResult, title: "bash", summary: "ok"),
          callId: "call\(turn)", responseId: response),
        Row(
          id: "a\(turn)", role: .assistant, text: answer(turn, content: content),
          responseId: response),
      ]
    }
  }

  static func conversation(_ rows: [Row], running: Bool) -> ConversationViewState {
    ConversationViewState(
      header: SessionHeader(id: "bench", title: "Bench", status: running ? .running : .idle),
      rows: rows)
  }
}
