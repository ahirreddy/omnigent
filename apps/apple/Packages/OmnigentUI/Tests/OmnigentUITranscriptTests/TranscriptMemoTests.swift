import Foundation
import SwiftUI
import Testing

@testable import OmnigentUIComponents

/// The transcript computes its folded layout once per change, and keeps its environment values
/// stable, so unchanged rows skip re-rendering while output streams.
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

  @Test("the same rows reuse the layout; a streamed delta recomputes it")
  func layoutComputedOncePerChange() {
    let memo = TranscriptLayoutMemo()
    var state = Self.conversation(rows: Self.rows)
    let first = memo.entries(for: state)
    // A new state value with equal rows, as every parent update builds.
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
    #expect(original.text == "old")
    #expect(original.activity?.status == nil)
    #expect(original.awaitingAgentSince == nil)
    #expect(Set([original, updated]).count == 2)
    var decoded = decode()
    decoded.activity?.status = "done"
    decoded.text = "old output"
    decoded.awaitingAgentSince = updated.awaitingAgentSince
    #expect(Set([updated, decoded]).count == 1)
  }

  @Test("editing a projected row preserves its snapshot and all of its public fields")
  func editedRowFields() {
    let original = Row(id: "original", role: .user)
    let attachment = Attachment(id: "file", kind: .file, title: "Readme")
    let reply = QuestionReply(question: "Continue?", answer: "Yes")
    let date = Date(timeIntervalSince1970: 100)
    let activity = Activity(kind: .toolCall, title: "Inspect")
    let expected = Row(
      id: "edited", role: .assistant, text: "Text", isStreaming: true, activity: activity,
      attachments: [attachment], callId: "call", responseId: "response", interrupted: true,
      author: "author", agent: "agent", isEphemeral: true, isActivityOnly: true,
      createdAt: date, originSessionId: "origin", questionReplies: [reply],
      startupDelivery: .unconfirmed)
    var edited = original
    edited.id = "edited"
    edited.role = .assistant
    edited.text = "Text"
    edited.isStreaming = true
    edited.activity = activity
    edited.attachments.append(attachment)
    edited.callId = "call"
    edited.responseId = "response"
    edited.interrupted = true
    edited.author = "author"
    edited.agent = "agent"
    edited.isEphemeral = true
    edited.isActivityOnly = true
    edited.createdAt = date
    edited.originSessionId = "origin"
    edited.questionReplies.append(reply)
    edited.startupDelivery = .unconfirmed
    #expect(edited == expected)
    #expect(original == Row(id: "original", role: .user))
  }

  @Test("decorations and durations follow the state")
  func decorationsFollowState() {
    let memo = TranscriptLayoutMemo()
    var rows = Self.rows
    rows[3].isStreaming = false
    var state = Self.conversation(rows: rows, status: .idle)
    state.turnDurations = ["r2": 12]
    state.timestamps = ["a2": Date(timeIntervalSince1970: 100)]
    let entries = memo.entries(for: state)
    let answer = entries.first { $0.id == "a2" }
    #expect(answer?.decorations["a2"]?.showsActions == true)
    #expect(answer?.decorations["a2"]?.timestamp == Date(timeIntervalSince1970: 100))
    #expect(entries.first { $0.id == "a1" }?.decorations["a1"]?.showsActions == false)

    state.timestamps["a2"] = Date(timeIntervalSince1970: 200)
    let updated = memo.entries(for: state)
    #expect(memo.computations == 2)
    #expect(updated.first { $0.id == "a2" }?.decorations["a2"]?.timestamp != nil)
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

    // A change above the last user message folds everything again.
    state.rows[1].activity?.status = "failed"
    #expect(memo.entries(for: state).map(\.segment) == TranscriptView.segments(for: state))
    #expect(memo.prefixReuses == 3)
    // So does settling the turn: the last answer's actions move.
    state.rows[state.rows.count - 1].isStreaming = false
    state.header.status = .idle
    let settled = memo.entries(for: state)
    #expect(settled.map(\.segment) == TranscriptView.segments(for: state))
    let lastID = state.rows[state.rows.count - 1].id
    #expect(settled.last?.decorations[lastID]?.showsActions == true)
  }

  /// The CLI blocks laid out over the whole transcript at once.
  static func fullBlocks(_ state: ConversationViewState) -> [CLIBlock] {
    CLILayout.blocks(
      TranscriptView.segments(for: state), durations: state.turnDurations,
      timestamps: state.timestamps, isRunning: state.header.status == .running)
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
      // Settled turns carry their footers; the open one has none yet.
      #expect(blocks.contains { $0.id == "footer:a3" })
      #expect(!blocks.contains { $0.id == "footer:a12" })
    }
    #expect(memo.prefixReuses == 2)
    state.rows[state.rows.count - 1].isStreaming = false
    state.header.status = .idle
    let settled = memo.blocks(for: state)
    #expect(settled.map(\.block) == Self.fullBlocks(state))
    #expect(settled.contains { $0.id == "footer:a12" })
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

  @Test("fresh conversation actions publish one environment value that calls the latest")
  func actionsKeepIdentity() throws {
    let relay = TranscriptEnvironmentRelay()
    var opened: [String] = []
    _ = relay.publish(ConversationActions(openSession: { opened.append("first \($0)") }))
    let published = relay.publish(
      ConversationActions(openSession: { opened.append("second \($0)") }))
    #expect(relay.publications == 1)
    published.openSession?("child")
    // The environment writer reads the published value back from the relay.
    relay.actions.openSession?("tab")
    #expect(opened == ["second child", "second tab"])

    _ = relay.publish(ConversationActions(openSession: { _ in }, retry: {}))
    #expect(relay.publications == 2)
  }

  @Test("Reply and Ask in side chat survive the relay and call the latest actions")
  func selectionActionsForwarded() {
    let relay = TranscriptEnvironmentRelay()
    var quoted: [String] = []
    var first = ConversationActions()
    first.replyWithSelection = { quoted.append("old reply \($0)") }
    _ = relay.publish(first)
    var second = ConversationActions()
    second.replyWithSelection = { quoted.append("reply \($0)") }
    second.askInSideChat = { quoted.append("ask \($0)") }
    let published = relay.publish(second)
    // Ask appearing is a new signature, so the menus and the popup see it.
    #expect(relay.publications == 2)
    published.replyWithSelection?("a")
    published.askInSideChat?("b")
    #expect(quoted == ["reply a", "ask b"])
  }

  @Test("the link action is built once and opens through the latest actions")
  func openURLStable() throws {
    let relay = TranscriptEnvironmentRelay()
    var links: [URL] = []
    _ = relay.publish(ConversationActions(openURL: { _ in links.append(URL(filePath: "/old")) }))
    let action = relay.openURL
    _ = relay.publish(ConversationActions(openURL: { links.append($0) }))
    let url = try #require(URL(string: "https://example.com"))
    action(url)
    #expect(links == [url])
  }
}

@Suite("Trailing bookkeeping in a turn")
struct TrailingWrapUpTests {
  private func tool(_ id: String, _ title: String) -> TranscriptItem {
    var activity = Activity(kind: .toolCall, title: title, summary: "")
    activity.status = "completed"
    let row = Row(id: id, role: .assistant, text: "", activity: activity)
    return .tools(id: id, entries: [ToolEntry(call: row, result: nil)])
  }

  @Test func aTurnDiffAfterTheAnswerJoinsTheEarlierWork() {
    let answer = TranscriptItem.message(Row(id: "a", role: .assistant, text: "Done."))
    let segments = TurnLayout.segments(
      [tool("t1", "shell"), answer, tool("t2", "turn_diff")], isRunning: false)
    #expect(segments.count == 2)
    guard case .worked(_, _, let items, _) = segments[0] else {
      Issue.record("expected the work first")
      return
    }
    #expect(items.map(\.id) == ["tools:t1", "tools:t2"])
    #expect(segments[1] == .item(answer))
  }

  @Test func otherToolsAfterTheAnswerStayAfterIt() {
    let answer = TranscriptItem.message(Row(id: "a", role: .assistant, text: "Done."))
    let segments = TurnLayout.segments(
      [tool("t1", "shell"), answer, tool("t2", "shell")], isRunning: false)
    #expect(segments.count == 3)
  }
}
