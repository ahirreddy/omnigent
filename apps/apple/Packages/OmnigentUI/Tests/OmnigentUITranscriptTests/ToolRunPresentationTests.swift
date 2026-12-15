import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import UIKit
  @testable import OmnigentUITestSupport
#endif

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

  @MainActor
  @Test(
    "Standalone tools share a native row in live and reopened history, while specialized cards retain their actions"
  )
  func standaloneToolCards() {
    func row(_ item: TranscriptItem) -> TranscriptTableRow {
      TranscriptTableRow(
        .segment(SegmentEntry(segment: .item(item), decorations: [:], duration: nil)))
    }
    let read = ToolEntry(call: call("read", tool: "Read"), result: nil)
    let output = ToolEntry(call: nil, result: result("read"))
    for entry in [read, output] {
      #expect(row(.tools(id: "history", entries: [entry])).toolExecution == entry)
      #expect(row(.toolFragment(.execution(entry))).toolExecution == entry)
      #expect(
        TranscriptShellPresentation(entry, diff: nil).title.label
          == entry.primary?.activity?.formattedTitle.label)
    }
    #expect(row(.tools(id: "history", entries: [read, output])).toolExecution == nil)
    #expect(row(.toolFragment(.summary([read]))).toolExecution == nil)
    var message = call("send", tool: "sys_session_message")
    message.activity?.details = [
      .init(
        id: "session-message-input", title: "Session message",
        text: #"{"session_id":"target","message":"Hello"}"#)
    ]
    let routing = call("route", tool: "mcp__omnigent__sys_advise_models")
    for special in [message, routing] {
      let entry = ToolEntry(call: special, result: nil)
      #expect(row(.tools(id: "history", entries: [entry])).toolExecution == nil)
      #expect(row(.toolFragment(.execution(entry))).toolExecution == nil)
    }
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

  @Test("Group timing spans concurrent calls once and requires complete timestamp pairs")
  func summaryTiming() {
    func entry(_ name: String, from offset: Double, to end: Double?) -> ToolEntry {
      var item = ToolEntry(call: call(name), result: end.map { _ in result(name) })
      item.call?.createdAt = start.addingTimeInterval(offset)
      item.result?.createdAt = end.map(start.addingTimeInterval)
      return item
    }
    let first = entry("first", from: 0, to: 3)
    let second = entry("second", from: 1, to: 4.5)
    let now = start.addingTimeInterval(8)
    #expect(ToolGroupTiming([second, first])?.label(at: now) == "4.5s")
    #expect(ToolGroupTiming([first, entry("running", from: 2, to: nil)])?.label(at: now) == "8.0s")
    var incomplete = second
    incomplete.result?.createdAt = nil
    #expect(ToolGroupTiming([first, incomplete]) == nil)
    #expect(ToolGroupTiming([entry("reversed", from: 2, to: 1)]) == nil)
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

#if os(iOS)
  extension ToolRunPresentationTests {
    @MainActor
    @Test(
      "A live shell tail keeps its native command, duration, details and reading state",
      arguments: [false, true])
    func collectionShellExecution(regular: Bool) async throws {
      let conversation = shellSession()
      let screen = try await collectionScreen(
        conversation, size: CGSize(width: regular ? 834 : 320, height: 840),
        layoutWidth: regular ? .regular : .compact)
      defer { screen.window.close() }
      let controller = screen.controller
      let summary = try #require(controller.model.index(of: "tool-summary:first"))
      let index = try #require(controller.model.index(of: "tool:last"))
      #expect(controller.cellKind(at: summary) == .toolSummary)
      #expect(controller.model.rows.filter { $0.toolExecution != nil }.count == 3)
      let view = try #require(controller.realizedHost(at: index) as? TranscriptCollectionShellView)
      let button = view.header.toggle
      #expect(button.accessibilityIdentifier == "tool-toggle-last")
      #expect(button.accessibilityLabel == "$ printf hello +1 line")
      #expect(button.accessibilityValue?.contains("Running") == true)
      #expect(button.accessibilityCustomActions?.map(\.name) == ["Copy Input"])
      #expect(view.subviews.count == 1 && button.bounds.height >= 44)
      let closed = controller.model.height(at: index)
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(controller.disclosures.madeChoice("tool-last") == true)
      #expect(controller.model.height(at: index) > closed)
      var done = result("last")
      done.createdAt = start.addingTimeInterval(13)
      done.text = "hello"
      conversation.state.rows.append(done)
      conversation.state.revision += 1
      await screen.settle()
      #expect(button.accessibilityValue?.contains("Expanded, Completed, 13s") == true)
      #expect(button.accessibilityCustomActions?.map(\.name) == ["Copy Input", "Copy Output"])
      let copy = try #require(button.accessibilityCustomActions?.last)
      #expect(copy.actionHandler?(copy) == true)
      #expect(UIPasteboard.general.string == "hello")
      screen.surroundings.focus.flash("tool:last")
      await screen.settle()
      #expect(view.flashingRowID == "tool:last")
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(abs(controller.model.height(at: index) - closed) < 1)
    }

    @MainActor
    @Test("A native file operand stays independent of its disclosure after reuse")
    func collectionToolFile() {
      var opened: [WorkspaceFileTarget] = []
      let links = WorkspaceFileLinks(
        root: { "/work/sample" }, home: { nil },
        listFolder: { _ in .init(files: []) }, open: { opened.append($0) })
      var values = NativeViewContext()
      values.workspaceFileLinks = links
      let environment = TranscriptTableEnvironment()
      environment.values = values
      let disclosures = TranscriptDisclosures()
      let view = TranscriptCollectionShellView(
        style: .init(environment: environment), disclosures: disclosures)
      func show(_ name: String) {
        var input = call(name, tool: name)
        input.activity?.summary = #"{"file_path":"/work/sample/notes.md"}"#
        let entry = ToolEntry(call: input, result: nil)
        let row = TranscriptTableRow(
          .segment(
            SegmentEntry(
              segment: .item(.tools(id: name, entries: [entry])), decorations: [:], duration: nil)))
        view.show(row, version: 0, width: 240)
      }
      show("Read")
      let file = view.header.fileButton
      #expect(!file.isHidden && file.accessibilityIdentifier == "tool-file-Read")
      #expect(file.accessibilityLabel == "Open file notes.md")
      #expect(view.header.accessibilityElements?.count == 2)
      file.sendActions(for: .primaryActionTriggered)
      #expect(opened == [.init(path: "notes.md")] && disclosures.madeChoice("tool-Read") == nil)
      show("Grep")
      #expect(file.isHidden && view.header.accessibilityElements?.count == 1)
      file.sendActions(for: .primaryActionTriggered)
      #expect(opened.count == 1)
    }

    @MainActor
    @Test("The older summary retains its disclosure when a completed call joins it")
    func collectionToolSummary() async throws {
      let conversation = shellSession()
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: "tool-summary:first"))
      let view = try #require(controller.realizedHost(at: index) as? TranscriptToolSummaryCell)
      let button = view.header.toggle
      #expect(button.accessibilityIdentifier == "tool-group-toggle-first")
      #expect(view.subviews.count == 1 && button.accessibilityValue?.contains("Collapsed") == true)
      let height = controller.model.height(at: index)
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(controller.disclosures.madeChoice("tools-first") == true)
      #expect(controller.model.height(at: index) > height)
      conversation.state.rows.append(contentsOf: [result("last"), call("next")])
      conversation.state.revision += 1
      await screen.settle()
      #expect(button.accessibilityValue?.contains("Expanded") == true)
      let entries = try #require(controller.model.rows[index].toolGroup).entries
      #expect(entries.map(\.id) == ["first", "second", "third"])
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(view.subviews.count == 1)
      #expect(abs(controller.model.height(at: index) - height) < 1)
    }

    @MainActor
    @Test("Shell disclosure follows its row through reuse and scales with Dynamic Type")
    func collectionShellReuse() async throws {
      let screen = try await collectionScreen(shellSession())
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: "tool:last"))
      let view = try #require(controller.realizedHost(at: index) as? TranscriptCollectionShellView)
      let button = view.header.toggle
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      let other = TranscriptCollectionShellView(
        style: controller.textStyle, disclosures: controller.disclosures)
      for slot in [index - 1, index] {
        other.show(
          controller.model.rows[slot], version: controller.model.version(at: slot),
          width: controller.model.width)
      }
      #expect(other.header.toggle.accessibilityValue?.contains("Expanded, Running") == true)
      button.sendActions(for: .primaryActionTriggered)
      screen.surroundings.typeSize = .init(.accessibilityExtraExtraExtraLarge)
      await screen.settle()
      #expect(button.bounds.height > 44)
      #expect(button.accessibilityValue?.contains("Collapsed, Running") == true)
    }

    @MainActor
    private func shellSession() -> LiveConversation {
      let conversation = collectionSession(turns: 0)
      let arguments = #"{"command":"printf hello\npwd"}"#
      var live = call("last")
      live.createdAt = start
      live.isStreaming = true
      live.activity?.status = "in_progress"
      live.activity?.summary = arguments
      live.activity?.details = [
        DetailSection(id: "arguments", title: "Input", text: arguments, isCode: true)
      ]
      conversation.state.rows =
        ["first", "second", "third", "fourth"].flatMap { [call($0), result($0)] } + [live]
      conversation.state.header.status = .running
      return conversation
    }
  }
#endif
