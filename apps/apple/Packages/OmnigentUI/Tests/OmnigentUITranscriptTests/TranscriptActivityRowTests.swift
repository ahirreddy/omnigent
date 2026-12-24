#if os(macOS)
  import enum OmnigentCoreFFI.ActivityKind
  import enum OmnigentCoreFFI.DecisionKind
  import enum OmnigentCoreFFI.DecisionResponse
  import enum OmnigentCoreFFI.FieldKind
  import enum OmnigentCoreFFI.RowRole
  import enum OmnigentCoreFFI.TurnStatus
  import struct OmnigentCoreFFI.Activity
  import struct OmnigentCoreFFI.DetailSection
  import struct OmnigentCoreFFI.FormField
  import struct OmnigentCoreFFI.SessionHeader
  import AppKit
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Transcript activity rows, disclosures and side questions", .serialized)
  @MainActor
  struct TranscriptActivityRowTests {
    private typealias Fixture = TranscriptFixture

    func detail(_ id: String, _ text: String, isCode: Bool = false) -> DetailSection {
      DetailSection(id: id, title: id.capitalized, text: text, isCode: isCode)
    }

    @Test("A historical answer stays visible outside the work fold and offers no reply controls")
    func answeredDecision() throws {
      let question = DetailSection(
        id: "question-0", title: "Which region?", text: "West", isCode: false)
      var row = Fixture.activityRow(
        .answeredDecision, title: "Questions answered", details: [question])
      row.agent = "claude-native-ui"
      #expect(TranscriptLayout.items(for: [row]).first?.isTurnBoundary == true)
      let screen = transcriptScreen({ context in ActivityRowView(row: row).makeView(in: context) })
      defer { screen.close() }
      #expect(try screen.shows("Questions answered") && screen.shows("Which region?"))
      #expect(try screen.shows("West") && screen.shows("Claude Code"))
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("Terminal, compaction, unknown and reasoning activity rows toggle details and respect limits")
    func coreActivityDisclosures() throws {
      let terminal = Fixture.activityRow(
        .terminal,
        details: [detail("input", "make"), detail("stdout", "built"), detail("stderr", "warned")])
      let termScreen = transcriptScreen({ ActivityRowView(row: terminal).makeView(in: $0) })
      defer { termScreen.close() }
      #expect(try termScreen.shows("make") && !termScreen.shows("built"))
      try termScreen.clickControl(at: 0)
      #expect(try termScreen.shows("built") && termScreen.shows("warned"))
      try termScreen.clickControl(at: 0)
      #expect(try !termScreen.shows("built"))

      let compaction = Fixture.activityRow(
        .compaction, title: "Context compacted", details: [detail("summary", "Kept the plan")])
      let compScreen = transcriptScreen({ ActivityRowView(row: compaction).makeView(in: $0) })
      defer { compScreen.close() }
      #expect(try !compScreen.shows("Kept the plan"))
      try compScreen.clickControl(at: 0)
      #expect(try compScreen.shows("Kept the plan"))

      let sections = (0..<3).map { detail("s\($0)", "Text \($0)") }
      let limitScreen = transcriptScreen({
        DetailSectionsView(sections: sections, rowID: "row", maxSections: 2).makeView(in: $0)
      })
      defer { limitScreen.close() }
      #expect(try limitScreen.shows("Text 1") && !limitScreen.shows("Text 2"))
      #expect(try limitScreen.shows("1 more sections are available in the web app."))
    }

    @Test("Live retries share the native Worked fold with a tool and settle without replacing it")
    func nativeRetryStep() async throws {
      let retry = Fixture.activityRow(
        .retry, id: "retry", title: "Retrying", summary: "Attempt 2", isStreaming: true)
      let conversation = LiveConversation(
        ConversationViewState(header: Fixture.header, rows: [Fixture.toolCall("tool"), retry]))
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: 420, height: 720)
      defer { screen.close() }
      try await letTasksRun(screen)
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let fold = try #require(controller.realizedCell(at: index) as? TranscriptTableFoldCell)
      let content = try #require(fold.itemsView as? TranscriptWorkedContent)
      let cell = try #require(content.subviews.compactMap { $0 as? MacRetryCell }.first)
      let spinner = try #require(cell.subviews.compactMap { $0 as? NSProgressIndicator }.first)
      #expect(!spinner.isHidden)
      conversation.state.rows[1].isStreaming = false
      conversation.state.header.status = .running
      conversation.state.revision += 1
      try await letTasksRun(screen)
      #expect(cell.isDescendant(of: fold) && spinner.isHidden)
    }

    @Test("Submitted and restored question cards open tagged sessions and hide secrets")
    func submittedSessionMentionsAndCards() throws {
      let child = AnswerSession(id: "child-17", title: "Check tests", isSubagent: true)
      #expect(AnswerSessionTag.splitSubmitted(child.marker) == [.text(child.marker)])
      let tag = AnswerSessionTag(session: child, existing: [])
      let encoded = AnswerSessionTag.expand(
        "Ask @Check tests, then keep [Attached file: notes.txt].", tags: [tag])
      var opened: [String] = []
      let actions = ConversationActions(openSession: { opened.append($0) })
      let row = Fixture.activityRow(
        .answeredDecision, title: "Questions answered", details: [detail("question-0", encoded)])
      let historical = transcriptScreen {
        ActivityRowView(row: row).makeView(in: $0.setting(\.conversationActions, actions))
      }
      defer { historical.close() }
      #expect(try historical.shows("@Check tests"))
      try historical.clickControl(at: 0)
      #expect(opened == [child.id])

      let choice = FormField(key: "next", title: "Next steps", kind: .multipleChoice)
      let secret = FormField(key: "secret", title: "Private", kind: .text, isSecret: true)
      let card = DecisionCard(
        id: "question", carryingSessionId: "current", title: "Questions", detail: "",
        kind: .form(fields: [choice, secret]), phase: "claude_question")
      let response = DecisionResponse.formWithNotes(
        values: [
          "next": .textList(values: ["Test", encoded]), "secret": .text(value: "private answer"),
        ], notes: [:])
      let live = transcriptScreen {
        DecisionCardView(card: card, phase: response.answeredPhase, isReadOnly: false, respond: nil)
          .makeView(in: $0.setting(\.conversationActions, actions))
      }
      defer { live.close() }
      #expect(try live.shows("@Check tests") && !live.shows("private answer"))
      try live.clickControl(at: 0)
      #expect(opened == [child.id, child.id])
    }

    @Test("A side question stays outside Worked with its tab action, linked answer, table, and pending transition")
    func nativeSideQuestionAndPending() async throws {
      let answer = """
        See [the notes](https://example.com/notes).

        | Task | State |
        | ---- | ----- |
        | Test | Done |
        """
      let row = Fixture.activityRow(
        .sidechat, id: "aside", summary: "Unused",
        details: [
          .init(id: "question", title: "Question", text: "Which **task**?"),
          .init(id: "answer", title: "Answer", text: answer),
        ])
      var opened: [Row] = []
      let links = HostLog()
      var actions = ConversationActions()
      actions.openSideChat = { opened.append($0) }
      actions.openURL = { links.add($0.absoluteString) }
      let screen = try await textTableScreen(
        [Fixture.user("question"), Fixture.toolCall("call"), row, Fixture.answer("answer", "Done.")],
        actions: actions)
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacActivityDisclosureCell)
      let card = try #require(cell.content as? MacSideQuestionActivity)
      let button = try #require(card.subviews.compactMap { $0 as? MacPressButton }.first)
      try screen.click(button)
      #expect(opened == [row])
      let body = try #require(card.subviews.compactMap { $0 as? MacSentMessageBody }.first)
      let text = try #require(body.subviews.compactMap { $0 as? MessageTextContentView }.first)
      let link = try #require(text.linkRects.first)
      try screen.click(
        text.textView.convert(CGPoint(x: link.rect.midX, y: link.rect.midY), to: screen.host))
      #expect(links.entries == ["https://example.com/notes"])

      let pending = Fixture.activityRow(.sidechat, id: "pending", summary: "Working on it")
      let conversation = LiveConversation(
        ConversationViewState(header: Fixture.header, rows: [pending]))
      let pendingScreen = transcriptScreen {
        TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
          in: $0)
      }
      defer { pendingScreen.close() }
      try await letTasksRun(pendingScreen)
      let pController = try tableController(of: pendingScreen)
      let pIndex = try #require(pController.model.index(of: pending.id))
      let pCell = try #require(pController.realizedCell(at: pIndex) as? MacActivityDisclosureCell)
      let initial = pCell.idealHeight
      conversation.state.rows[0].activity?.details = [
        .init(id: "question", title: "Question", text: "Why?"),
        .init(id: "answer", title: "Answer", text: "First **reason**.\n\nAnother one."),
      ]
      conversation.state.revision += 1
      #expect(await pendingScreen.waitUntil { pController.model.height(at: pIndex) > initial })
    }

    @Test("Unsupported, browser, and error activity rows show fallbacks, diagnostics, and neutral state")
    func genericUnknownAndErrorActivities() throws {
      let unknown = Fixture.activityRow(
        .unknown, id: "unk", title: "Custom event", summary: "",
        details: [detail("payload", "raw-json", isCode: true)])
      let unknownScreen = transcriptScreen({ ActivityRowView(row: unknown).makeView(in: $0) })
      defer { unknownScreen.close() }
      #expect(try unknownScreen.shows("This item type is not supported in the app yet."))
      #expect(try !unknownScreen.shows("raw-json"))
      try unknownScreen.clickControl(at: 0)
      #expect(try unknownScreen.shows("raw-json"))

      let browser = Fixture.activityRow(
        .browser, id: "br", title: "Browser", summary: "Opened page",
        details: [detail("url", "https://example.com", isCode: true)])
      let browserScreen = transcriptScreen({ ActivityRowView(row: browser).makeView(in: $0) })
      defer { browserScreen.close() }
      try browserScreen.clickControl(at: 0)
      #expect(try browserScreen.shows("Recorded activity only. Nothing runs on this device."))
      #expect(try browserScreen.shows("https://example.com"))

      let errorRow = Fixture.activityRow(
        .error, id: "err", title: "Workspace missing", summary: "Directory was deleted",
        details: [
          detail("code", "workspace_missing"),
          detail("cause", "ENOENT on /work/gone"),
          detail("remediation", "mkdir -p /work/gone"),
          detail("trace", "stack-frame-1"),
        ], isFailure: true)
      let errorActivity = try #require(errorRow.activity)
      #expect(ErrorRowView.isWorkspaceMissing(errorActivity) && !ErrorRowView.isNeutral(errorActivity))
      #expect(ErrorRowView.diagnostics(for: errorActivity).map(\.id) == ["code", "trace"])
      let errorScreen = transcriptScreen({ ErrorRowView(row: errorRow, activity: errorActivity).makeView(in: $0) })
      defer { errorScreen.close() }
      #expect(try errorScreen.shows("Workspace missing") && errorScreen.shows("Directory was deleted"))
      #expect(try errorScreen.shows("ENOENT on /work/gone") && errorScreen.shows("mkdir -p /work/gone"))

      let infoActivity = Activity(kind: .error, title: "Budget reached", status: "info")
      #expect(ErrorRowView.isNeutral(infoActivity))
    }

    @Test("A native retry cell toggles its spinner between streaming and historical states across reuse")
    func retryCellHistoryAndReuse() throws {
      let cell = MacRetryCell(style: textCellStyle(textCellEnvironment()))
      let screen = OffscreenWindow(cell, width: 340, height: 120)
      defer { screen.close() }

      func show(_ id: String, title: String, summary: String, streaming: Bool, version: Int = 0) {
        let row = Fixture.activityRow(
          .retry, id: id, title: title, summary: summary, isStreaming: streaming)
        let entry = SegmentEntry(segment: .item(.activity(row)), decorations: [:], duration: nil)
        cell.show(TranscriptTableRow(.segment(entry)), version: version, width: 340)
      }

      show("r1", title: "Retrying", summary: "Attempt 1", streaming: true)
      let spinner = try #require(cell.subviews.compactMap { $0 as? NSProgressIndicator }.first)
      #expect(!spinner.isHidden && cell.accessibilityLabel() == "Retrying, Attempt 1")
      #expect(cell.accessibilityIdentifier() == "retry-r1")

      show("r1", title: "Retried", summary: "Attempt 1", streaming: false, version: 1)
      #expect(spinner.isHidden && cell.accessibilityLabel() == "Retried, Attempt 1")

      show("r2", title: "Retrying", summary: "", streaming: true)
      #expect(!spinner.isHidden && cell.accessibilityIdentifier() == "retry-r2")
      #expect(cell.accessibilityLabel() == "Retrying")
    }
  }

  @Suite("Transcript markers, incoming session messages and notices", .serialized)
  @MainActor
  struct TranscriptMarkerRowTests {
    private typealias Fixture = TranscriptFixture
    @Observable final class Peer { var name: String? = "Peer review" }
    @Observable final class Listing { var tasks = ListedTasks.shown(["test"]) }

    init() {
      SystemSideEffects.reset()
    }

    private func body(_ text: String) -> [DetailSection] {
      [DetailSection(id: "body", title: "Details", text: text)]
    }

    private func origin(_ text: String = "Can you review PR 12?\nIt is small.") -> Row {
      Row(id: "m1", role: .user, text: text, originSessionId: "sess-peer")
    }

    @Test("A native incoming row keeps sender navigation separate from revealing the message")
    func nativeIncomingMessage() async throws {
      let peer = Peer()
      let log = HostLog()
      var actions = ConversationActions()
      actions.sessionTitle = { _ in peer.name }
      actions.openSession = { log.add($0) }
      let screen = try await textTableScreen([origin()], actions: actions)
      defer { screen.close() }
      let cell = try textCell("m1", in: screen)
      let header = try #require(cell.accessoryViews.first as? TranscriptTableSessionOrigin)
      try screen.click(header.sender)
      #expect(log.entries == ["sess-peer"] && cell.message?.originFold == .collapsed)

      #expect(screen.window.makeFirstResponder(header.disclosure))
      try screen.press(keyCode: 49, characters: " ")
      try await letTasksRun(screen)
      #expect(cell.message?.originFold == .expanded && !cell.runs.isEmpty)
      #expect(header.disclosure.accessibilityPerformPress())
      try await letTasksRun(screen)
      #expect(cell.message?.originFold == .collapsed && cell.runs.isEmpty)

      peer.name = nil
      try await letTasksRun(screen)
      #expect(!header.sender.accessibilityPerformPress() && log.entries == ["sess-peer"])
    }

    @Test("Subagent links open from both a Worked group and a standalone native marker")
    func nativeSubagent() async throws {
      let log = HostLog()
      var actions = ConversationActions()
      actions.openChild = { log.add("child \($0)") }
      actions.openSession = { log.add("session \($0)") }
      func marker(_ id: String) -> Row {
        Fixture.activityRow(
          .subagentMarker, id: id, title: "Completed", summary: "Inspect the build",
          details: [DetailSection(id: "session", title: "Session", text: id)])
      }
      let screen = try await textTableScreen(
        [
          Fixture.user("prompt"), Fixture.toolCall("first"), marker("nested"),
          Fixture.answer("answer"), marker("last"),
        ], actions: actions)
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let fold = try #require(controller.realizedCell(at: index) as? TranscriptTableFoldCell)
      #expect(fold.button.accessibilityPerformPress())
      try await letTasksRun(screen)
      let group = try #require(fold.itemsView as? TranscriptWorkedContent)
      let nested = try #require(group.subviews.compactMap { $0 as? MacActivityMarkerCell }.first)
      let button = try #require(nested.subviews.compactMap { $0 as? NSButton }.first)
      try screen.click(button)
      let last = try #require(controller.model.index(of: "last"))
      let cell = try #require(controller.realizedCell(at: last) as? MacActivityMarkerCell)
      let link = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
      actions.openChild = nil
      controller.environment.values?.conversationActions = actions
      #expect(link.accessibilityPerformPress())
      #expect(log.entries == ["child nested", "session last"])
    }

    @Test("A notice keeps its selectable body through updates and preserves separate disclosures on reuse")
    func nativeNoticeDisclosureAndReuse() async throws {
      let row = Fixture.activityRow(
        .systemNotice, id: "timer", title: "Timer fired", status: "timer_fired",
        details: body("Check the build"))
      let conversation = LiveConversation(
        ConversationViewState(header: Fixture.header, rows: [row]))
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: 380, height: 720)
      defer { screen.close() }
      try await letTasksRun(screen)
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacSystemNoticeCell)
      let toggle = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
      let closed = controller.model.height(at: index)
      try screen.click(toggle)
      try await letTasksRun(screen)
      #expect(controller.model.height(at: index) > closed)
      let detail = try #require(
        cell.subviews.compactMap { $0 as? NSTextField }.first { $0.isSelectable })
      #expect(detail.stringValue == "Check the build")
      conversation.state.rows[0].activity?.title = "Timer completed"
      conversation.state.revision += 1
      try await letTasksRun(screen)
      #expect(toggle.accessibilityLabel() == "System: Timer completed" && (unsafe detail.superview === cell))
      #expect(toggle.accessibilityPerformPress())
      try await letTasksRun(screen)
      #expect(controller.model.height(at: index) == closed)

      let folds = TranscriptTableFolds()
      let reused = MacSystemNoticeCell(style: textCellStyle(textCellEnvironment()), folds: folds)
      func show(_ id: String, _ text: String) {
        let notice = Fixture.activityRow(.systemNotice, id: id, title: "Notice", details: body(text))
        let entry = SegmentEntry(segment: .item(.activity(notice)), decorations: [:], duration: nil)
        reused.show(TranscriptTableRow(.segment(entry)), version: 0, width: 300)
      }
      show("first", "Details")
      let reusedToggle = try #require(reused.subviews.compactMap { $0 as? NSButton }.first)
      reusedToggle.performClick(nil)
      show("other", "  \n  ")
      #expect(reusedToggle.isHidden && !reusedToggle.isEnabled)
      show("first", "Details")
      #expect(reusedToggle.accessibilityValue() as? String == "Expanded")
    }

    @Test("Native task and plan marker links follow live task list updates")
    func nativeTaskLinks() async throws {
      let log = HostLog()
      let listing = Listing()
      let links = TaskMarkerLinks(listed: { listing.tasks }, open: { log.add($0 ?? "plan") })
      let plan = Fixture.activityRow(.taskMarker, id: "plan", title: "Made a plan", status: "plan")
      let task = Fixture.activityRow(
        .taskMarker, id: "m1", title: "Completed", summary: "Run the tests", status: "done",
        details: [
          DetailSection(id: "task", title: "Task", text: "test", isCode: true),
          DetailSection(id: "text", title: "Note", text: "All green"),
          DetailSection(id: "list", title: "List", text: "The plan"),
        ])
      let screen = try await textTableScreen([plan, task]) { $0.taskMarkerLinks = links }
      defer { screen.close() }
      let controller = try tableController(of: screen)
      func markerCell(_ id: String) throws -> MacActivityMarkerCell {
        let index = try #require(controller.model.index(of: id))
        return try #require(controller.realizedCell(at: index) as? MacActivityMarkerCell)
      }
      let cell = try markerCell(task.id)
      let button = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
      let planCell = try markerCell(plan.id)
      let planLink = try #require(planCell.subviews.compactMap { $0 as? NSButton }.first)
      try screen.click(button)
      listing.tasks = .shown([])
      try await letTasksRun(screen)
      #expect(button.isHidden && !button.isEnabled)
      #expect(planLink.accessibilityPerformPress())
      listing.tasks = .hidden
      try await letTasksRun(screen)
      #expect(planLink.isHidden && !planLink.accessibilityPerformPress())
      listing.tasks = .shown(["test"])
      try await letTasksRun(screen)
      #expect(try markerCell(task.id) === cell && button.accessibilityPerformPress())
      #expect(log.entries == ["test", "plan", "test"])
    }

    @Test("Marker helpers classify notice symbols, task links, and dropped-task notes")
    func markerPoliciesAndDroppedTaskNotes() throws {
      let symbols: [(String?, String)] = [
        ("task_completed", "checkmark.circle"),
        ("task_failed", "exclamationmark.circle"),
        ("task_cancelled", "nosign"),
        ("interrupted", "nosign"),
        ("timer_fired", "bell"),
        ("terminal_idle", "apple.terminal"),
        (nil, "info.circle"),
      ]
      for (status, expected) in symbols {
        #expect(TranscriptMarker.noticeSymbol(status) == expected)
      }

      let blankNotice = Activity(
        kind: .systemNotice, title: "Note", details: [DetailSection(id: "body", title: "Body", text: " \n ")])
      let filledNotice = Activity(
        kind: .systemNotice, title: "Note", details: [DetailSection(id: "body", title: "Body", text: "Done")])
      #expect(TranscriptMarker.noticeBody(blankNotice) == nil)
      #expect(TranscriptMarker.noticeBody(filledNotice) == "Done")

      let waiting = Activity(kind: .taskMarker, title: "Waiting", status: "needs_input")
      let plan = Activity(kind: .taskMarker, title: "Made a plan", status: "plan")
      let task = Activity(
        kind: .taskMarker, title: "Completed", summary: "Lint", status: "done",
        details: [
          DetailSection(id: "task", title: "Task", text: "lint"),
          DetailSection(id: "text", title: "Note", text: "Clean"),
          DetailSection(id: "list", title: "List", text: "The agent's tasks"),
        ])
      let planTask = Activity(
        kind: .taskMarker, title: "Completed", summary: "Ship", status: "done",
        details: [
          DetailSection(id: "task", title: "Task", text: "ship"),
          DetailSection(id: "list", title: "List", text: "Plan"),
        ])
      #expect(TranscriptMarker.waitsForReader(waiting) && !TranscriptMarker.waitsForReader(plan))
      #expect(TranscriptMarker.isPlanLine(plan) && TranscriptMarker.task(plan) == nil)
      #expect(TranscriptMarker.task(task) == "lint")
      #expect(TranscriptMarker.droppedNote(task) == "Clean \u{00B7} No longer in the task list")
      #expect(TranscriptMarker.droppedNote(planTask) == "No longer in the plan")

      let log = HostLog()
      let hidden = TaskMarkerLinks(listed: { .hidden }, open: { log.add($0 ?? "plan") })
      let listed = TaskMarkerLinks(listed: { .shown(["lint"]) }, open: { log.add($0 ?? "plan") })
      #expect(TranscriptMarker.tasksAction(task, rowID: "t1", links: hidden) == nil)
      #expect(TranscriptMarker.tasksAction(planTask, rowID: "t2", links: listed) == nil)
      let taskAction = try #require(TranscriptMarker.tasksAction(task, rowID: "t1", links: listed))
      let planAction = try #require(TranscriptMarker.tasksAction(plan, rowID: "p1", links: listed))
      taskAction.perform()
      planAction.perform()
      #expect(log.entries == ["lint", "plan"])
    }
  }
#endif
