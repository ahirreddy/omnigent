import Foundation
import Testing

@testable import OmnigentUIComponents

@Suite("Tool execution presentation")
struct ToolRunPresentationTests {
  private let start = Date(timeIntervalSince1970: 1_700_000_000)

  private func call(_ id: String, tool: String = "Bash", response: String? = "r") -> Row {
    Row(
      id: id, role: .tool, activity: Activity(kind: .toolCall, title: tool), callId: id,
      responseId: response)
  }

  private func result(_ id: String, response: String? = "r") -> Row {
    Row(
      id: "\(id)-result", role: .tool, activity: Activity(kind: .toolResult, title: "Output"),
      callId: id, responseId: response)
  }

  @Test("A live run keeps three executions, their identities and durations after completion")
  func stableTail() throws {
    let ids = ["one", "two", "three", "four", "five"]
    var rows = ids.dropLast().flatMap { [call($0), result($0)] } + [call("five")]
    rows[rows.count - 1].isStreaming = true
    rows[rows.count - 1].activity?.status = "in_progress"
    var runs = ToolRunPresentation()
    let live = runs.segments(for: rows, timestamps: [:], isRunning: true, now: start)
    let expected = ["tool-summary:one", "tool:three", "tool:four", "tool:five"]
    #expect(live.map(\.id) == expected)
    guard case .item(.toolFragment(.summary(let older))) = live.first,
      case .item(.toolFragment(.execution(let active))) = live.last
    else {
      Issue.record("Expected the older group and current execution")
      return
    }
    #expect(older.map(\.id) == ["one", "two"])
    #expect(ToolExecutionTime.duration(of: active, now: start.addingTimeInterval(1.5)) == 1.5)
    // The final message arrives before the last output, a common live ordering.
    rows += [Row(id: "reply", role: .assistant, text: "Done", responseId: "r"), result("five")]
    let done = runs.segments(
      for: rows, timestamps: [:], isRunning: false, now: start.addingTimeInterval(2))
    #expect(done.map(\.id) == expected + ["reply"])
    guard case .item(.toolFragment(.execution(let final))) = done[3] else {
      Issue.record("Expected completed execution")
      return
    }
    #expect(!final.isRunning)
    #expect(final.result?.id == "five-result")
    #expect(ToolExecutionTime.duration(of: final, now: start.addingTimeInterval(90)) == 2)
    #expect(
      runs.segments(
        for: rows, timestamps: [:], isRunning: false,
        now: start.addingTimeInterval(90)) == done)
    var reopened = ToolRunPresentation()
    #expect(
      reopened.segments(for: rows, timestamps: [:], isRunning: false).first?.id
        == "worked:tools:one")
  }

  @Test("Calls before the tail stay visible while running or carrying a session route")
  func exceptionalCalls() {
    let entries =
      [
        ToolEntry(call: call("running"), result: nil),
        ToolEntry(call: call("first"), result: result("first")),
        ToolEntry(
          call: call("route", tool: "mcp__omnigent__sys_advise_models"), result: result("route")),
        ToolEntry(call: call("second"), result: result("second")),
        ToolEntry(call: call("send", tool: "sys_session_send"), result: result("send")),
      ] + ["a", "b", "c"].map { ToolEntry(call: call($0), result: result($0)) }
    #expect(
      ToolRunPresentation.fragments(entries, showsTail: true).map(\.id) == [
        "tool:running", "tool-summary:first", "tool:route", "tool-summary:second",
        "tool:send", "tool:a", "tool:b", "tool:c",
      ])
  }

  @Test("A tool summary names the work in shell commands")
  func semanticSummary() {
    var list = call("list", tool: "mcp__omnigent__sys_os_shell")
    list.activity?.summary = "command: ls -la"
    var read = call("read", tool: "shell")
    read.activity?.summary = #"{"command":"/bin/sh -lc 'cat README.md'"}"#
    let entries = [list, read, call("glob", tool: "Glob")].map { ToolEntry(call: $0, result: nil) }
    #expect(ToolRunSummary.text(for: entries) == "Listed 1 directory, read 1 file, ran 1 search")
  }

  @Test("Reused call IDs pair only inside their own response and legacy call IDs still pair")
  func resultScope() {
    var wrong = result("one", response: "other")
    wrong.id = "unrelated"
    let rows = [
      call("one"), wrong, result("one"), call("legacy", response: nil),
      result("legacy"), Row(id: "answer", role: .assistant, text: "Done"),
    ]
    guard case .tools(_, let entries) = TranscriptLayout.items(for: rows).first else {
      Issue.record("Expected a tool group")
      return
    }
    #expect(entries.map(\.id) == ["one", "unrelated", "legacy"])
    #expect(entries.map { $0.result?.id } == ["one-result", "unrelated", "legacy-result"])
  }

  @Test("The execution clock uses timestamp pairs and keeps the web's duration precision")
  func timing() {
    let date = start.addingTimeInterval(15)
    var entry = ToolEntry(call: call("x"), result: result("x"))
    #expect(ToolExecutionTime.duration(of: entry, now: date) == nil)
    entry.call?.createdAt = start
    #expect(ToolExecutionTime.duration(of: entry, now: date) == nil)
    entry.result?.createdAt = start.addingTimeInterval(-1)
    #expect(ToolExecutionTime.duration(of: entry, now: date) == nil)
    entry.result?.createdAt = start.addingTimeInterval(0.5)
    #expect(ToolExecutionTime.duration(of: entry, now: date) == 0.5)
    let seconds: [Double] = [0, 0.5, 1.25, 12.8, 64, 3_725]
    #expect(
      seconds.map(ToolExecutionTime.label) == ["1ms", "500ms", "1.3s", "13s", "1m 4s", "1h 2m"])
  }
}
