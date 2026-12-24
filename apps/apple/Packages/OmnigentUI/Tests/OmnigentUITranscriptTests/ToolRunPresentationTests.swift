import enum OmnigentCoreFFI.ActivityKind
import enum OmnigentCoreFFI.RowRole
import enum OmnigentCoreFFI.TurnStatus
import struct OmnigentCoreFFI.Activity
import struct OmnigentCoreFFI.DetailSection
import struct OmnigentCoreFFI.SessionHeader
import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(macOS) || os(iOS)
  import OmnigentPlatform

  @testable import OmnigentUITestSupport
#endif

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
#elseif os(iOS)
  import OmnigentViewTesting
  import UIKit
#endif

@Suite("Tool execution presentation and outbound messages")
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
    rows += [Row(id: "reply", role: .assistant, text: "Done", responseId: "r"), result("five")]
    let done = runs.segments(
      for: rows, timestamps: [:], isRunning: false, now: start.addingTimeInterval(2))
    #expect(done.map(\.id) == expected + ["reply"])
    var reopened = ToolRunPresentation()
    #expect(
      reopened.segments(for: rows, timestamps: [:], isRunning: false).first?.id
        == "worked:tools:one")
  }

  @Test("Exceptional calls stay visible, call IDs scope per response, and timings aggregate")
  func exceptionalCallsScopeAndTiming() {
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

    var wrong = result("one", response: "other")
    wrong.id = "unrelated"
    let scoped = [call("one"), wrong, result("one"), call("legacy", response: nil), result("legacy")]
    guard case .tools(_, let paired) = TranscriptLayout.items(for: scoped).first else {
      Issue.record("Expected tool group")
      return
    }
    #expect(paired.map { $0.result?.id } == ["one-result", "unrelated", "legacy-result"])

    func timed(_ name: String, from offset: Double, to end: Double?) -> ToolEntry {
      var item = ToolEntry(call: call(name), result: end.map { _ in result(name) })
      item.call?.createdAt = start.addingTimeInterval(offset)
      item.result?.createdAt = end.map(start.addingTimeInterval)
      return item
    }
    let first = timed("first", from: 0, to: 3)
    let second = timed("second", from: 1, to: 4.5)
    #expect(ToolGroupTiming([second, first])?.label(at: start.addingTimeInterval(8)) == "4.5s")
    let seconds: [Double] = [0, 0.5, 1.25, 12.8, 64, 3_725]
    #expect(
      seconds.map(ToolExecutionTime.label) == ["1ms", "500ms", "1.3s", "13s", "1m 4s", "1h 2m"])
  }

  @Test("Outbound session sends distinguish acknowledgement, refusal, unconfirmed and creates")
  func outboundSessionDelivery() throws {
    func entry(
      tool: String = "sys_session_message",
      arguments: String = #"{"session_id":"target","message":"First line\nSecond line"}"#,
      receipt: String? = nil
    ) -> ToolEntry {
      let call = Row(
        id: "send", role: .tool,
        activity: Activity(
          kind: .toolCall, title: tool,
          details: [.init(id: "session-message-input", title: "Session message", text: arguments)]),
        callId: "send", responseId: "r")
      let result = receipt.map { payload in
        Row(
          id: "done", role: .tool,
          activity: Activity(
            kind: .toolResult, title: "Output",
            details: [.init(id: "session-message-receipt", title: "Session message", text: payload)]),
          callId: "send", responseId: "r")
      }
      return ToolEntry(call: call, result: result)
    }

    let accepted = try #require(
      OutboundSessionMessage(
        entry: entry(tool: "mcp__omnigent__sys_session_message", receipt: #"{"queued":false}"#)))
    #expect(accepted.status == .sent && accepted.recipient == "target")
    let refused = try #require(
      OutboundSessionMessage(
        entry: entry(receipt: #"{"denied":true,"reason":"Policy refused delivery"}"#)))
    #expect(refused.status == .refused && refused.error == "Policy refused delivery")
    let uncertain = try #require(
      OutboundSessionMessage(entry: entry(receipt: #"{"error":"Disconnected","queued":true}"#)))
    #expect(uncertain.status == .unconfirmed && uncertain.error == "Disconnected")

    let createInput = #"{"placement":"same_host","message":"Inspect the build"}"#
    let created = entry(
      tool: "sys_session_create", arguments: createInput, receipt: #"{"conversation_id":"created"}"#)
    #expect(OutboundSessionMessage(entry: created)?.status == .sent)
    let child = entry(
      tool: "sys_session_create", arguments: #"{"placement":"child","message":"Work"}"#,
      receipt: #"{"conversation_id":"nested"}"#)
    #expect(OutboundSessionMessage(entry: child) == nil)

    let callRow = try #require(entry().call)
    var presentation = ToolRunPresentation()
    func outcome(_ segments: [TurnSegment]) -> OutboundSessionMessage.Status? {
      guard case .item(.toolFragment(.execution(let entry))) = segments.first else { return nil }
      return OutboundSessionMessage(entry: entry)?.status
    }
    #expect(outcome(presentation.segments(for: [callRow], timestamps: [:], isRunning: true)) == .sending)
    #expect(
      outcome(
        presentation.segments(for: [callRow], timestamps: [:], isRunning: true, closesLastTurn: true))
        == .unconfirmed)
  }
}

#if os(iOS)
  extension ToolRunPresentationTests {
    @MainActor
    @Test("Mobile shell tail and summary retain disclosure, output copy, and independent file actions")
    func mobileShellAndFileActions() async throws {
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
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: "tool:last"))
      let view = try #require(controller.realizedHost(at: index) as? TranscriptCollectionShellView)
      let closed = controller.model.height(at: index)
      view.header.toggle.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(controller.disclosures.madeChoice("tool-last") == true)
      #expect(controller.model.height(at: index) > closed)
      var done = result("last")
      done.createdAt = start.addingTimeInterval(13)
      done.text = "hello"
      conversation.state.rows.append(done)
      conversation.state.revision += 1
      await screen.settle()
      let copy = try #require(view.header.toggle.accessibilityCustomActions?.last)
      #expect(copy.actionHandler?(copy) == true && UIPasteboard.general.string == "hello")
    }

    @MainActor
    @Test("A mobile tool row opens its file operand independently and a tool summary expands in place")
    func mobileToolFileActionAndSummary() async throws {
      let conversation = collectionSession(turns: 0)
      var readCall = call("read-one", tool: "Read")
      readCall.activity?.details = [
        DetailSection(
          id: "arguments", title: "Arguments",
          text: #"{"file_path":"/work/sample/App.swift"}"#, isCode: true)
      ]
      conversation.state.rows = [
        TranscriptFixture.user("question"),
        call("first"), result("first"),
        call("second"), result("second"),
        readCall, result("read-one"),
      ]
      conversation.state.header.status = .idle
      let opened = HostLog()
      let links = WorkspaceFileLinks(
        root: { "/work/sample" }, home: { nil }, listFolder: { _ in .init(files: []) },
        open: { opened.add($0.path) })
      let screen = try await collectionScreen(conversation, imageLinks: links)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.rows.firstIndex { $0.toolGroup != nil })
      let summary = try #require(controller.realizedHost(at: index) as? TranscriptToolSummaryCell)
      let closed = controller.model.height(at: index)
      summary.header.toggle.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(controller.model.height(at: index) > closed)
      let children = try #require(
        summary.subviews.compactMap { $0 as? TranscriptToolGroupChildren }.first)
      let readCard = try #require(
        children.cards.compactMap { $0 as? TranscriptToolChildCard }.last)
      readCard.header.fileButton.sendActions(for: .primaryActionTriggered)
      #expect(opened.entries == ["App.swift"])
      #expect(controller.disclosures.madeChoice("tool-read-one") == nil)
    }
  }
#endif

#if os(macOS) || os(iOS)
  extension ToolRunPresentationTests {
    @MainActor
    private func reopenedToolGroup() throws -> TranscriptTableRow {
      let start = Date(timeIntervalSince1970: 10)
      var source = [
        TranscriptFixture.user("question"), TranscriptFixture.toolCall("read", title: "Read"),
        TranscriptFixture.toolResult("read-output", callID: "read"),
        TranscriptFixture.toolCall("search", title: "Grep"),
        TranscriptFixture.toolResult("search-output", callID: "search", isFailure: true),
      ]
      for index in source.indices {
        source[index].createdAt = start.addingTimeInterval(Double(index))
      }
      let state = ConversationViewState(header: TranscriptFixture.header, rows: source)
      let rows = TranscriptLayoutMemo().tableRows(for: state, isCLI: false, offersOlder: false)
      return try #require(rows.first { $0.toolGroup != nil })
    }

    @MainActor
    @Test("A native tool group reuses children, tracks disclosure across reuse, and opens file operands")
    func nativeGroupMembersAndDisclosure() throws {
      let row = try reopenedToolGroup()
      var entries = try #require(row.toolGroup).entries
      var opened: [WorkspaceFileTarget] = []
      let environment = TranscriptTableEnvironment()
      var values = NativeViewContext()
      values.workspaceFileLinks = WorkspaceFileLinks(
        root: { "/work/sample" }, home: { nil }, listFolder: { _ in .init(files: []) },
        open: { opened.append($0) })
      environment.values = values
      let disclosures = TranscriptDisclosures()
      let children = TranscriptToolGroupChildren(
        style: .init(environment: environment), disclosures: disclosures)
      #if os(macOS)
        let screen = OffscreenWindow(NSView(), width: 300, height: 360)
        defer { screen.close() }
        children.frame = screen.host.bounds
        screen.host.addSubview(children)
      #endif
      entries[0].call = TranscriptFixture.toolCall(
        "read", title: "Read",
        details: [
          .init(
            id: "arguments", title: "Arguments",
            text: #"{"file_path":"/work/sample/source.swift"}"#, isCode: true)
        ])
      children.show(entries, group: .init(id: "group", version: 0, width: 300), width: 300)
      let first = try #require(children.cards.first as? TranscriptToolChildCard)
      let height = children.idealHeight
      #if os(macOS)
        first.header.fileButton.performClick(nil)
      #else
        first.header.fileButton.sendActions(for: .primaryActionTriggered)
      #endif
      #expect(opened == [WorkspaceFileTarget(path: "source.swift")])
      #expect(disclosures.madeChoice("tool-read") == nil)
      #if os(macOS)
        first.header.toggle.performClick(nil)
      #else
        first.header.toggle.sendActions(for: .primaryActionTriggered)
      #endif
      #expect(disclosures.madeChoice("tool-read") == true && children.idealHeight > height)

      let summary = TranscriptToolSummaryCell(
        style: .init(environment: .init()), disclosures: disclosures)
      summary.show(row, version: 0, width: 280)
      let closed = summary.idealHeight
      #if os(macOS)
        summary.header.toggle.performClick(nil)
      #else
        summary.header.toggle.sendActions(for: .primaryActionTriggered)
      #endif
      #expect(disclosures.madeChoice("tools-read") == true && summary.idealHeight > closed)
      let reused = TranscriptToolSummaryCell(style: summary.style, disclosures: disclosures)
      reused.show(row, version: 0, width: 280)
      #expect(reused.idealHeight > closed)
    }
  }
#endif

#if os(macOS)
  @MainActor @Observable
  private final class FoldTurn {
    var isLive = true
  }

  @MainActor @Suite("Worked folds, live reasoning and diffs", .serialized)
  struct MacWorkedContentTests {
    private func thought(_ text: String = "Read the **example** source.", streaming: Bool = false)
      -> Row
    {
      TranscriptFixture.activityRow(
        .reasoning, id: "thought", summary: "Inspecting the source",
        details: [.init(id: "summary", title: "Thought", text: text)], isStreaming: streaming)
    }

    @Test("A mixed Worked fold retains its disclosures, Markdown selection and nested tool height")
    func mixedDisclosures() async throws {
      let screen = try await textTableScreen([
        TranscriptFixture.user("question"), thought(),
        TranscriptFixture.toolCall("first", title: "Read"),
        TranscriptFixture.toolResult("output", callID: "first", output: "Actual output"),
        TranscriptFixture.toolCall("second", title: "Find"),
        TranscriptFixture.answer("answer", "Done."),
      ])
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let fold = try #require(controller.realizedCell(at: index) as? TranscriptTableFoldCell)
      #expect(fold.button.accessibilityPerformPress())
      let content = try #require(fold.itemsView as? TranscriptWorkedContent)
      let reasoning = try #require(content.subviews.compactMap { $0 as? MacWorkedReasoning }.first)
      let group = try #require(
        content.subviews.compactMap { $0 as? TranscriptToolSummaryCell }.first)
      try screen.click(reasoning.toggle)
      screen.settle()
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.isDescendant(of: reasoning) && $0.stringValue.contains("example") && $0.isSelectable
        })
      try screen.click(field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.selectAll(nil)
      let selection = editor.selectedRange()
      group.header.toggle.performClick(nil)
      screen.settle()
      let children = try #require(
        group.subviews.compactMap { $0 as? TranscriptToolGroupChildren }.first)
      let first = try #require(children.cards.first as? TranscriptToolChildCard)
      first.header.toggle.performClick(nil)
      screen.settle()
      #expect(editor.selectedRange() == selection)
      #expect(controller.tableView.rect(ofRow: index).height == fold.idealHeight)
      #expect(fold.button.accessibilityPerformPress() && fold.itemsView == nil)
      #expect(fold.button.accessibilityPerformPress())
      #expect(controller.disclosures.madeChoice("tool-first") == true)
    }

    @Test("A single live thought keeps selection across deltas and respects reader closing it")
    func singleLiveThought() async throws {
      let source = "First paragraph.\n\nInspect **the source**."
      let conversation = LiveConversation(
        .init(
          header: TranscriptFixture.header,
          rows: [TranscriptFixture.user("question"), thought(source, streaming: true)]))
      conversation.state.header.status = .running
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: textCellWidth)
      defer { screen.close() }
      try await letTasksRun(screen)
      let first = try #require(screen.allViews.compactMap { $0 as? MacWorkedReasoning }.first)
      #expect(first.toggle.accessibilityValue() as? String == "Expanded")
      let prose = try #require(first.subviews.compactMap { $0 as? MessageTextContentView }.first)
      let selection = NSRange(location: 0, length: 5)
      prose.textView.setSelectedRange(selection)
      conversation.state.rows[1] = thought(
        source + "\n\nRead [the guide](https://example.org/guide).", streaming: true)
      conversation.state.revision += 1
      try await letTasksRun(screen)
      #expect(prose.isDescendant(of: first) && prose.textView.selectedRange() == selection)
      try screen.click(first.toggle)
      #expect(!prose.isDescendant(of: first))
      conversation.state.rows[1] = thought("A later update", streaming: true)
      conversation.state.revision += 1
      try await letTasksRun(screen)
      #expect(first.toggle.accessibilityValue() as? String == "Collapsed")
    }

    @Test("Steps the turn finishes close automatically unless the reader explicitly opened them")
    func foldFollowsTheTurnUnlessTheReaderChose() async throws {
      let item = TranscriptItem.activity(TranscriptFixture.activityRow(.error, title: "A step"))
      let turn = FoldTurn()
      let screen = transcriptScreen { context in
        let values = context.setting(\.transcriptDisclosures, TranscriptDisclosures())
        return ObservedContent(
          reading: { turn.isLive },
          render: { live in
            WorkedFold(items: [item], isLive: live, duration: nil, decorations: [:]).makeView(
              in: values)
          })
      }
      defer { screen.close() }
      #expect(try screen.shows("A step"))
      turn.isLive = false
      #expect(try await screen.waitUntil { try !screen.shows("A step") })
      try screen.clickControl(at: 0)
      #expect(try await screen.waitUntil { try screen.shows("A step") })
      turn.isLive = true
      await screen.settleTasks()
      turn.isLive = false
      try await letTasksRun(screen, milliseconds: 400)
      #expect(try screen.shows("A step"))
    }

    @Test("Diffs keep multiline selection across wrapping, copy the full patch, and fold past limits")
    func diffSelectionCopyAndFold() throws {
      SystemSideEffects.reset()
      let lines: [DiffSummary.Line] = [
        .init(kind: .header, text: "@@ changes @@"), .init(kind: .removed, text: "-old 🧪"),
        .init(kind: .added, text: "+new value"), .init(kind: .context, text: ""),
        .init(kind: .context, text: " omitted context"),
      ]
      let diff = DiffSummary(files: ["sample.swift"], added: 1, removed: 1, lines: lines)
      let panel = DiffView(
        diff: diff, maxLines: 4, codeFont: .monospacedSystemFont(ofSize: 19, weight: .regular)
      ).makeView(in: .init())
      let screen = OffscreenWindow(panel, width: 370, height: 220)
      defer { screen.close() }
      let text = try #require(
        screen.allViews.compactMap { $0 as? NSTextView }.first {
          $0.accessibilityIdentifier() == "transcript-diff-lines"
        })
      let selected = "-old 🧪\n+new"
      let range = NSRange(try #require(text.string.range(of: selected)), in: text.string)
      #expect(screen.window.makeFirstResponder(text))
      text.setSelectedRange(range)
      let pasteboard = SystemSideEffects.pasteboard
      #expect(text.writeSelection(to: pasteboard, types: text.writablePasteboardTypes))
      #expect(pasteboard.string(forType: .string) == selected)
      panel.apply(
        DiffView(diff: diff, maxLines: 4, codeFont: .systemFont(ofSize: 21), wrapsLines: true),
        in: .init())
      screen.settle()
      #expect(text.selectedRange() == range)
      try screen.withAccessibilityTree {
        let button = try #require(try screen.accessibilityElement("copy-diff") as? NSButtonCell)
        #expect(button.accessibilityPerformPress())
      }
      #expect(pasteboard.string(forType: .string) == lines.map(\.text).joined(separator: "\n"))
    }

    @Test("Tool steps and tool groups open to input/output and close cleanly")
    func toolStepAndGroupDisclosure() async throws {
      let entry = ToolEntry(
        call: TranscriptFixture.toolCall(
          "call",
          details: [DetailSection(id: "arguments", title: "Input", text: "ls", isCode: true)]),
        result: TranscriptFixture.toolResult("result", callID: "call", output: "file.txt"))
      let screen = transcriptScreen({ context in ToolRowView(entry: entry).makeView(in: context) })
      defer { screen.close() }
      #expect(try !screen.shows("file.txt"))
      try screen.clickControl(at: 0)
      #expect(try screen.shows("file.txt"))
      let inputs = screen.allViews.compactMap { ($0 as? MacCodeBlock.Panel)?.textView.string }
      #expect(inputs.contains("ls"))
      try screen.clickControl(at: 0)
      #expect(try await screen.waitUntil { try !screen.shows("file.txt") })

      let state = PreviewData.subagentConversation
      let subagent = transcriptScreen(
        { context in
          TranscriptView(state: state, actions: ConversationActions(respond: { _, _ in })).makeView(
            in: context)
        }, height: 900)
      defer { subagent.close() }
      subagent.settle(0.3)
      #expect(try subagent.shows("migrate --check"))
    }

    @Test("Tool details toggle Fields and Raw per call, notify size changes, and clear on reuse")
    func macToolDetailsFieldsRawAndReuse() throws {
      let disclosures = TranscriptDisclosures()
      let details = MacToolDetails(
        style: textCellStyle(textCellEnvironment()), disclosures: disclosures)
      let log = HostLog()
      details.sizeChanged = { log.add("resized") }
      let screen = OffscreenWindow(details, width: 340, height: 320)
      defer { screen.close() }

      let structured = ToolEntry(
        call: TranscriptFixture.toolCall(
          "read-call", title: "Read",
          details: [
            .init(
              id: "arguments", title: "Arguments",
              text: #"{"file_path":"/work/app.swift","offset":10,"limit":25}"#, isCode: true)
          ]),
        result: TranscriptFixture.toolResult("read-res", callID: "read-call", output: "line 1\nline 2"))
      details.show(structured, width: 340, styleSerial: 0)
      let fieldsHeight = details.idealHeight
      #expect(!details.picker.isHidden && details.picker.selectedSegment == 0)
      #expect(fieldsHeight > 0)

      details.picker.selectedSegment = 1
      _ = details.picker.sendAction(details.picker.action, to: details.picker.target)
      #expect(disclosures.madeChoice("tool-raw-read-call") == true)
      #expect(details.picker.selectedSegment == 1)
      #expect(details.idealHeight > 0)
      if details.idealHeight != fieldsHeight { #expect(!log.entries.isEmpty) }

      let rawOnly = ToolEntry(
        call: TranscriptFixture.toolCall(
          "plain-call", title: "Shell",
          details: [.init(id: "arguments", title: "Input", text: "echo hi", isCode: true)]),
        result: TranscriptFixture.toolResult("plain-res", callID: "plain-call", output: "hi"))
      details.show(rawOnly, width: 340, styleSerial: 0)
      #expect(details.picker.isHidden && disclosures.madeChoice("tool-raw-plain-call") == nil)

      details.show(structured, width: 340, styleSerial: 0)
      #expect(!details.picker.isHidden && details.picker.selectedSegment == 1)
    }

    @Test("A native shell cell tracks live completion, copies input/output, and retains disclosures on reuse")
    func nativeShellCellCompletionReuseAndCopy() throws {
      SystemSideEffects.reset()
      let folds = TranscriptTableFolds()
      let cell = TranscriptTableShellCell(style: textCellStyle(textCellEnvironment()), folds: folds)
      let log = HostLog()
      cell.idealSizeChanged = { _ in log.add("resized") }
      let screen = OffscreenWindow(cell, width: 340, height: 320)
      defer { screen.close() }

      var liveCall = TranscriptFixture.toolCall(
        "shell-1", title: "Bash",
        details: [.init(id: "arguments", title: "Input", text: "echo ok", isCode: true)])
      liveCall.isStreaming = true
      liveCall.activity?.status = "in_progress"
      let liveEntry = ToolEntry(call: liveCall, result: nil)
      cell.show(liveEntry, as: .init(id: "tool:shell-1", version: 0, width: 340))
      let closedHeight = cell.idealHeight
      #expect(cell.menu?.items.first?.isEnabled == true)
      #expect(cell.menu?.items.last?.isEnabled == false)

      cell.header.toggle.performClick(nil)
      #expect(cell.header.expanded && cell.idealHeight > closedHeight && log.entries == ["resized"])

      var doneCall = liveCall
      doneCall.isStreaming = false
      doneCall.activity?.status = "completed"
      let doneEntry = ToolEntry(
        call: doneCall,
        result: TranscriptFixture.toolResult("shell-1-out", callID: "shell-1", output: "ok"))
      cell.show(doneEntry, as: .init(id: "tool:shell-1", version: 1, width: 340))
      #expect(cell.menu?.items.last?.isEnabled == true)
      cell.menu?.performActionForItem(at: 0)
      #expect(copiedText() == "echo ok")
      cell.menu?.performActionForItem(at: 1)
      #expect(copiedText() == "ok")

      let other = ToolEntry(
        call: TranscriptFixture.toolCall("shell-2", title: "Bash"),
        result: TranscriptFixture.toolResult("shell-2-out", callID: "shell-2", output: "two"))
      cell.show(other, as: .init(id: "tool:shell-2", version: 0, width: 340))
      #expect(!cell.header.expanded)
      cell.show(doneEntry, as: .init(id: "tool:shell-1", version: 1, width: 340))
      #expect(cell.header.expanded)
    }

    @Test("Worked content reuses step views across reordering and falls back on unsupported items")
    func workedContentReorderingAndFallback() throws {
      let disclosures = TranscriptDisclosures()
      let content = TranscriptWorkedContent(
        style: textCellStyle(textCellEnvironment()), disclosures: disclosures)
      let screen = OffscreenWindow(content, width: 340, height: 320)
      defer { screen.close() }

      let thoughtItem = TranscriptItem.activity(thought("Inspecting code"))
      let groupItem = TranscriptItem.tools(
        id: "g1",
        entries: [
          ToolEntry(
            call: TranscriptFixture.toolCall("t1", title: "Read"),
            result: TranscriptFixture.toolResult("t1-r", callID: "t1")),
          ToolEntry(
            call: TranscriptFixture.toolCall("t2", title: "Grep"),
            result: TranscriptFixture.toolResult("t2-r", callID: "t2")),
        ])
      #expect(content.show([thoughtItem, groupItem], id: "w1", version: 0, width: 340))
      let firstReasoning = try #require(
        content.subviews.compactMap { $0 as? MacWorkedReasoning }.first)
      let firstSummary = try #require(
        content.subviews.compactMap { $0 as? TranscriptToolSummaryCell }.first)

      #expect(content.show([groupItem, thoughtItem], id: "w1", version: 1, width: 340))
      #expect(
        content.subviews.compactMap { $0 as? MacWorkedReasoning }.first === firstReasoning)
      #expect(
        content.subviews.compactMap { $0 as? TranscriptToolSummaryCell }.first === firstSummary)

      let unsupported = TranscriptItem.message(TranscriptFixture.answer("a1", "Not a worked step"))
      #expect(!content.show([thoughtItem, unsupported], id: "w1", version: 2, width: 340))
    }
  }
#endif
