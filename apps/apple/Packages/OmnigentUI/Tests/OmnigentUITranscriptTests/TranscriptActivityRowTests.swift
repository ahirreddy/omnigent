#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Transcript activity rows", .serialized)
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
      #expect(try screen.shows("Questions answered"))
      #expect(try screen.shows("Which region?"))
      #expect(try screen.shows("West"))
      #expect(try screen.shows("Claude Code"))
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("A terminal row opens to its output, says nothing runs here, and closes")
    func terminalOpens() throws {
      let row = Fixture.activityRow(
        .terminal,
        details: [detail("input", "make"), detail("stdout", "built"), detail("stderr", "warned")])
      let screen = transcriptScreen({ context in ActivityRowView(row: row).makeView(in: context) })
      defer { screen.close() }
      #expect(try screen.shows("make"))
      #expect(try !screen.shows("built"))
      try screen.clickControl(at: 0)
      #expect(try screen.shows("built"))
      #expect(try screen.shows("warned"))
      #expect(try screen.shows("Recorded output. Nothing runs on this device."))
      try screen.clickControl(at: 0)
      #expect(try !screen.shows("built"))
    }

    @Test("A terminal row without a command or output names what it has, with nothing to open")
    func terminalPlaceholders() throws {
      let empty = transcriptScreen({ context in
        ActivityRowView(row: Fixture.activityRow(.terminal)).makeView(in: context)
      })
      defer { empty.close() }
      #expect(try empty.shows("Terminal (no output)"))
      #expect(empty.controlFrames.isEmpty)

      let outputOnly = transcriptScreen(
        { context in
          ActivityRowView(row: Fixture.activityRow(.terminal, details: [detail("stdout", "built")]))
            .makeView(in: context)
        })
      defer { outputOnly.close() }
      #expect(try outputOnly.shows("Terminal output"))
      #expect(outputOnly.controlFrames.count == 1)
    }

    @Test("A terminal row's menu offers only what it has to copy")
    func terminalMenu() throws {
      let row = Fixture.activityRow(
        .terminal, details: [detail("input", "make"), detail("stdout", "built")])
      let screen = transcriptScreen({ context in ActivityRowView(row: row).makeView(in: context) })
      defer { screen.close() }
      let menu = try screen.contextMenu(at: CGPoint(x: 100, y: 15))
      #expect(menu?.items.map(\.title) == ["Copy Command", "Copy Output"])
    }

    @Test("A retry row says what is being retried, live or settled")
    func retry() throws {
      for isStreaming in [true, false] {
        let screen = transcriptScreen(
          { context in
            ActivityRowView(
              row: Fixture.activityRow(
                .retry, title: "Retrying", summary: "Attempt 2", isStreaming: isStreaming)
            ).makeView(in: context)
          })
        defer { screen.close() }
        #expect(try screen.shows("Retrying"))
        #expect(try screen.shows("Attempt 2"))
      }
    }

    @Test("Compaction opens to what it kept")
    func compaction() throws {
      let row = Fixture.activityRow(
        .compaction, title: "Context compacted", details: [detail("summary", "Kept the plan")])
      let screen = transcriptScreen({ context in ActivityRowView(row: row).makeView(in: context) })
      defer { screen.close() }
      #expect(try screen.shows("Context compacted"))
      #expect(try !screen.shows("Kept the plan"))
      try screen.clickControl(at: 0)
      #expect(try screen.shows("Kept the plan"))
    }

    @Test("An item this app doesn't know says so, with its safe text, whether or not it opens")
    func unknown() throws {
      let bare = transcriptScreen(
        { context in
          ActivityRowView(row: Fixture.activityRow(.unknown, title: "")).makeView(in: context)
        })
      defer { bare.close() }
      #expect(try bare.shows("Unsupported item"))
      #expect(try bare.shows("Unsupported"))
      #expect(try bare.shows("This item type is not supported in the app yet."))
      #expect(bare.controlFrames.isEmpty)

      let detailed = transcriptScreen(
        { context in
          ActivityRowView(
            row: Fixture.activityRow(
              .unknown, title: "Strange", summary: "Safe text", details: [detail("raw", "Payload")])
          ).makeView(in: context)
        })
      defer { detailed.close() }
      try detailed.clickControl(at: 0)
      #expect(try detailed.shows("Safe text"))
      #expect(try detailed.shows("Payload"))
    }

    @Test("A row with no activity still shows its text rather than vanishing")
    func noActivity() throws {
      let screen = transcriptScreen(
        { context in
          ActivityRowView(row: Row(id: "row", role: .tool, text: "Bare text")).makeView(in: context)
        })
      defer { screen.close() }
      #expect(try screen.shows("Activity"))
      #expect(try screen.shows("Bare text"))
    }

    @Test("A policy denial's reason shows even with no details to open")
    func summaryWithoutDetails() throws {
      let screen = transcriptScreen(
        { context in
          ActivityRowView(
            row: Fixture.activityRow(
              .policy, title: "Denied", summary: "Writes to main are blocked", isFailure: true)
          ).makeView(in: context)
        })
      defer { screen.close() }
      #expect(try screen.shows("Denied"))
      #expect(try screen.shows("Writes to main are blocked"))
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("Each other kind shows its title and status, and opens to its details")
    func generic() throws {
      let kinds: [ActivityKind] = [
        .routing, .command, .resource, .file, .policy, .clientTask, .browser, .toolCall,
        .toolResult, .nativeTool,
      ]
      for kind in kinds {
        let row = Fixture.activityRow(
          kind, title: "Headline", status: "in_progress", details: [detail("more", "Inside")])
        let screen = transcriptScreen({ context in ActivityRowView(row: row).makeView(in: context) }
        )
        defer { screen.close() }
        #expect(try screen.shows("Headline"), "\(kind)")
        #expect(try screen.shows("In Progress"), "\(kind)")
        #expect(try !screen.shows("Inside"), "\(kind)")
        try screen.clickControl(at: 0)
        #expect(try screen.shows("Inside"), "\(kind)")
        let isRecordedOnly = kind == .browser || kind == .clientTask
        #expect(
          try screen.shows("Recorded activity only. Nothing runs on this device.")
            == isRecordedOnly, "\(kind)")
      }
    }

    @Test("A failed row reads as failed and hides its raw status")
    func genericFailure() throws {
      let row = Fixture.activityRow(.file, title: "Write", status: "failed", isFailure: true)
      let screen = transcriptScreen({ context in ActivityRowView(row: row).makeView(in: context) })
      defer { screen.close() }
      #expect(try screen.shows("Write"))
      #expect(try !screen.shows("Failed"))
    }

    @Test("Every kind has its own symbol and name")
    func kindNames() {
      let names = ActivityKind.allCases.map(\.displayName)
      #expect(Set(names).count == ActivityKind.allCases.count)
      #expect(ActivityKind.allCases.allSatisfy { !$0.systemImage.isEmpty })
      #expect(ActivityKind.unknown.displayName == "Unsupported item")
    }

    @Test("Reasoning opens while it streams, folds when it settles, and names how long it took")
    func reasoning() throws {
      #expect(ReasoningRowView.title(isStreaming: true, duration: nil) == "Thinking\u{2026}")
      #expect(
        ReasoningRowView.title(isStreaming: false, duration: nil) == "Thought for a few seconds")
      #expect(ReasoningRowView.title(isStreaming: false, duration: 2.5).hasPrefix("Thought for 2"))

      let live = transcriptScreen(
        { context in
          ActivityRowView(
            row: Fixture.activityRow(
              .reasoning, summary: "Short", details: [detail("summary", "Weighing it")],
              isStreaming: true)
          ).makeView(in: context)
        })
      defer { live.close() }
      #expect(try live.shows("Thinking\u{2026}"))
      #expect(try live.shows("Weighing it"))

      let settled = transcriptScreen(
        { context in
          ActivityRowView(
            row: Fixture.activityRow(.reasoning, details: [detail("summary", "Weighed it")])
          ).makeView(in: context)
        })
      defer { settled.close() }
      #expect(try settled.shows("Thought for a few seconds"))
      #expect(try !settled.shows("Weighed it"))
      try settled.clickControl(at: 0)
      #expect(try settled.shows("Weighed it"))
    }

    @Test("Detail sections past the limit are counted, not dropped silently")
    func detailLimit() throws {
      let sections = (0..<3).map { detail("s\($0)", "Text \($0)") }
      let screen = transcriptScreen(
        { context in
          DetailSectionsView(sections: sections, rowID: "row", maxSections: 2).makeView(in: context)
        })
      defer { screen.close() }
      #expect(try screen.shows("Text 1"))
      #expect(try !screen.shows("Text 2"))
      #expect(try screen.shows("1 more sections are available in the web app."))
    }

    @Test("Code sections draw as code, and a diff in one draws as a diff")
    func detailCode() throws {
      let patch = "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new"
      let screen = transcriptScreen(
        { context in
          DetailSectionsView(
            sections: [
              detail("code", "print(1)", isCode: true), detail("patch", patch, isCode: true),
            ],
            rowID: "row"
          ).makeView(in: context)
        })
      defer { screen.close() }
      #expect(try screen.shows("print(1)"))
      #expect(try screen.shows("Code"))
      #expect(try screen.shows("+new"))
      #expect(try screen.shows("\u{2212}1"))
    }
  }

  extension TranscriptActivityRowTests {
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
      let tool = try #require(content.subviews.compactMap { $0 as? TranscriptTableShellCell }.first)
      let cell = try #require(content.subviews.compactMap { $0 as? MacRetryCell }.first)
      let spinner = try #require(cell.subviews.compactMap { $0 as? NSProgressIndicator }.first)
      #expect(!spinner.isHidden && cell.frame.minY == tool.frame.maxY + Theme.Spacing.medium)
      #expect(cell.accessibilityLabel() == "Retrying, Attempt 2")
      #expect(cell.accessibilityIdentifier() == "retry-retry")
      let closed = fold.idealHeight
      conversation.state.rows[1].activity?.summary = String(repeating: "More details ", count: 28)
      conversation.state.rows[1].isStreaming = false
      conversation.state.header.status = .running
      conversation.state.revision += 1
      try await letTasksRun(screen)
      #expect(cell.isDescendant(of: fold) && tool.isDescendant(of: fold))
      #expect(spinner.isHidden && fold.idealHeight > closed)
      #expect(cell.subviews.contains { $0 is NSImageView && !$0.isHidden })
      #expect(controller.model.height(at: index) == fold.idealHeight)
    }

    @Test("An isolated settled retry stays visible in history without a spinner or blank caption")
    func nativeRetryHistory() async throws {
      let row = Fixture.activityRow(.retry, id: "step", title: "Retried")
      let screen = try await textTableScreen([row])
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacRetryCell)
      #expect(cell.accessibilityLabel() == "Retried")
      #expect(!cell.subviews.contains { $0 is NSProgressIndicator })
      #expect(cell.subviews.count { $0 is NSTextField && !$0.isHidden } == 1)
      #expect(controller.model.height(at: index) == cell.idealHeight)
    }

    @Test("Only session tags with their final transport hint become navigable answer pills")
    func submittedSessionMentions() {
      let child = AnswerSession(id: "child-17", title: "Check tests", isSubagent: true)
      #expect(AnswerSessionTag.splitSubmitted(child.marker) == [.text(child.marker)])
      for literal in [
        "Just a note [Tagged sessions: tools]", child.marker + " [Tagged sessions: tools] extra",
        "[Session: bad] [Tagged sessions: tools]",
      ] {
        #expect(AnswerSessionTag.splitSubmitted(literal) == [.text(literal)])
      }
      let normal = AnswerSession(id: "helper:1", title: "Other")
      #expect(
        AnswerSessionTag.splitSubmitted(
          "  " + normal.marker + " " + child.marker + "\n[Tagged sessions: older wording]  ") == [
            .text("  "), .session(id: normal.id, title: normal.title, subagent: false), .text(" "),
            .session(id: child.id, title: child.title, subagent: true),
          ])

    }

    @Test("The submitted and restored question cards both open the tagged session")
    func openSubmittedSession() throws {
      let child = AnswerSession(id: "child-17", title: "Check tests", isSubagent: true)
      let tag = AnswerSessionTag(session: child, existing: [])
      let encoded = AnswerSessionTag.expand(
        "Ask @Check tests, then keep [Attached file: notes.txt].", tags: [tag])
      var opened: [String] = []
      let actions = ConversationActions(openSession: { opened.append($0) })
      let detail = detail("question-0", encoded)
      let row = Fixture.activityRow(
        .answeredDecision, title: "Questions answered", details: [detail])
      let historical = transcriptScreen(
        { context in
          ActivityRowView(row: row).makeView(in: context.setting(\.conversationActions, actions))
        })
      defer { historical.close() }
      #expect(try historical.shows("@Check tests"))
      #expect(try historical.shows("[Attached file: notes.txt]"))
      #expect(try !historical.shows("sys_session_get_history"))
      try historical.clickControl(at: 0)
      #expect(opened == [child.id])

      let choice = FormField(key: "next", title: "Next steps", kind: .multipleChoice)
      let secret = FormField(key: "secret", title: "Private", kind: .text, isSecret: true)
      let card = DecisionCard(
        id: "question", carryingSessionId: "current", title: "Questions", detail: "",
        kind: .form(fields: [choice, secret]),
        phase: "claude_question")
      let response = DecisionResponse.formWithNotes(
        values: [
          "next": .textList(values: ["Test", encoded]), "secret": .text(value: "private answer"),
        ],
        notes: [:])
      let live = transcriptScreen(
        { context in
          DecisionCardView(
            card: card, phase: response.answeredPhase, isReadOnly: false, respond: nil
          ).makeView(in: context.setting(\.conversationActions, actions))
        })
      defer { live.close() }
      #expect(try live.shows("Test"))
      #expect(try live.shows("@Check tests"))
      #expect(try !live.shows("sys_session_get_history"))
      #expect(try !live.shows("private answer"))
      try live.clickControl(at: 0)
      #expect(opened == [child.id, child.id])
    }

  }
#endif
