#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// What a transcript row's own buttons and menus do: each copy lands on the pasteboard, and each
  /// disclosure shows what it kept folded.
  @Suite("Transcript rows: copy and disclosure by click", .serialized)
  @MainActor
  struct TranscriptRowActionTests {
    private typealias Fixture = TranscriptFixture

    init() {
      SystemSideEffects.reset()
    }

    private func detail(_ id: String, _ text: String, isCode: Bool = false) -> DetailSection {
      DetailSection(id: id, title: id.capitalized, text: text, isCode: isCode)
    }

    @Test("A terminal row's menu copies its command and its output")
    func terminalMenuCopies() throws {
      let row = Fixture.activityRow(
        .terminal, details: [detail("input", "make"), detail("stdout", "built")])
      let screen = transcriptScreen({ context in ActivityRowView(row: row).makeView(in: context) })
      defer { screen.close() }
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: 100, y: 15)))
      try screen.choose("Copy Command", in: menu)
      #expect(copiedText() == "make")
      try screen.choose("Copy Output", in: menu)
      #expect(copiedText() == "built")
    }

    @Test("Each prose detail section copies its own text; a code section has its own Copy code")
    func detailSectionCopies() throws {
      let screen = transcriptScreen(
        { context in
          DetailSectionsView(
            sections: [detail("notes", "First note"), detail("reason", "Second note")],
            rowID: "row"
          ).makeView(in: context)
        })
      defer { screen.close() }
      #expect(screen.controlFrames.count == 2, "one Copy per section")
      try screen.clickControl(at: 1)
      #expect(copiedText() == "Second note")
      try screen.clickControl(at: 0)
      #expect(copiedText() == "First note")
    }

    @Test("Copy diff copies every line of the diff, markers included")
    func diffCopies() throws {
      let diff = DiffSummary(
        files: ["a.swift"], added: 1, removed: 1,
        lines: [
          DiffSummary.Line(kind: .removed, text: "-old"),
          DiffSummary.Line(kind: .added, text: "+new"),
        ])
      let screen = transcriptScreen({ context in DiffView(diff: diff).makeView(in: context) })
      defer { screen.close() }
      let controls = screen.controlFrames(including: { $0 is MacPressButton })
      #expect(controls.count == 1, "Copy diff is the only control")
      try screen.clickElement("copy-diff")
      #expect(copiedText() == "-old\n+new")
    }

    @Test("The plan card opens to its todos at a click, and folds them again")
    func planCardOpens() async throws {
      let plan = EventSection(
        id: "todos", title: "Plan", summary: "1 of 2",
        details: [
          DetailSection(id: "t1", title: "completed", text: "Read the code"),
          DetailSection(id: "t2", title: "pending", text: "Fix the bug"),
        ])
      let choices = TranscriptDisclosures()
      let screen = transcriptScreen(
        { context in
          PlanCard(section: plan).makeView(in: context.setting(\.transcriptDisclosures, choices))
        })
      defer { screen.close() }
      #expect(try screen.shows("Plan (1/2)"))
      #expect(try !screen.shows("Fix the bug"))
      try screen.clickElement("plan-card-toggle")
      await screen.settleTasks()
      #expect(try screen.shows("Read the code"))
      #expect(try screen.shows("Fix the bug"))
      let toggle = try #require(
        screen.allViews.first { $0.accessibilityIdentifier() == "plan-card-toggle" }
          as? MacPressButton)
      #expect(toggle.isAccessibilityExpanded())
      #expect(choices.madeChoice(PlanCard.disclosureKey(plan)) == true)
      #expect(screen.activeWindow.makeFirstResponder(toggle))
      try screen.press(keyCode: 49, characters: " ")
      await screen.settleTasks()
      #expect(try !screen.shows("Fix the bug"))
      #expect(!toggle.isAccessibilityExpanded())
      #expect(choices.madeChoice(PlanCard.disclosureKey(plan)) == false)
      #expect(toggle.cell?.accessibilityPerformPress() == true)
      await screen.settleTasks()
      #expect(toggle.isAccessibilityExpanded())
      #expect(try screen.shows("Fix the bug"))
    }

    @Test("An equation's menu copies its TeX source")
    func mathCopiesTeX() throws {
      let screen = transcriptScreen(
        { context in
          MathBlockView(tex: "x^2 + y^2").makeView(in: context.setting(\.markdownBlockIsOpen, true))
        }, height: 120)
      defer { screen.close() }
      let menu = try #require(try screen.firstContextMenu())
      #expect(titles(of: menu) == ["Copy TeX"])
      try screen.choose("Copy TeX", in: menu)
      #expect(copiedText() == "x^2 + y^2")
    }

    @Test("A message's Share is offered for its text")
    func messageShareIsOffered() throws {
      let screen = transcriptScreen(
        { context in
          MessageRowView(row: Fixture.answer("a", "Body"), decoration: MessageDecoration())
            .makeView(in: context)
        })
      defer { screen.close() }
      let menu = try #require(try screen.firstContextMenu())
      let share = try #require(menu.items.first { $0.title == "Share" })
      #expect(share.isEnabled)
    }
  }

  extension TranscriptRowActionTests {
    @Test("Recorded terminals in history disclose selectable output and retain it on resize")
    func terminalHistory() async throws {
      let output = "built\n" + String(repeating: "result ", count: 70)
      let row = Fixture.activityRow(
        .terminal, id: "recorded",
        details: [detail("input", "make"), detail("stdout", output), detail("stderr", "warned")])
      let screen = try await textTableScreen([row])
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacActivityDisclosureCell)
      let terminal = try #require(cell.content as? MacTerminalActivity)
      #expect(terminal.accessibilityIdentifier() == "terminal-recorded")
      #expect(terminal.toggle.accessibilityIdentifier() == "terminal-toggle-recorded")
      #expect(terminal.toggle.accessibilityLabel() == "Terminal command make")
      let closed = cell.idealHeight
      let menu = try #require(try screen.contextMenu(of: terminal.toggle))
      #expect(titles(of: menu) == ["Copy Command", "Copy Output"])
      try screen.choose("Copy Command", in: menu)
      #expect(copiedText() == "make")
      try screen.choose("Copy Output", in: menu)
      #expect(copiedText() == output)
      try screen.click(terminal.toggle)
      #expect(await screen.waitUntil { controller.model.height(at: index) > closed })
      #expect(try screen.shows("Recorded output. Nothing runs on this device."))
      let texts = screen.allViews.compactMap { $0 as? MessageTextKitView }
      let text = try #require(texts.first { $0.string == output })
      #expect(text.isSelectable && !text.isEditable)
      #expect(texts.contains { $0.string == "warned" })
      let scroll = try #require(text.enclosingScrollView)
      #expect(scroll.hasHorizontalScroller && text.bounds.width > scroll.bounds.width)
      text.setSelectedRange(NSRange(location: 0, length: 5))
      screen.window.setContentSize(CGSize(width: 560, height: 740))
      screen.settle()
      #expect(text.isDescendant(of: terminal) && text.selectedRange().length == 5)
      #expect(terminal.toggle.accessibilityPerformPress())
      #expect(await screen.waitUntil { controller.model.height(at: index) == closed })
      #expect(controller.disclosures.madeChoice("terminal-recorded") == false)
    }

    @Test("A live terminal updates beside native tool work and reopens with its Worked fold")
    func terminalInWorked() async throws {
      let terminal = Fixture.activityRow(
        .terminal, id: "log", details: [detail("stdout", "first")], isStreaming: true)
      let conversation = LiveConversation(
        ConversationViewState(header: Fixture.header, rows: [Fixture.toolCall("tool"), terminal]))
      let screen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: 440, height: 720)
      defer { screen.close() }
      try await letTasksRun(screen)
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let fold = try #require(controller.realizedCell(at: index) as? TranscriptTableFoldCell)
      let content = try #require(fold.itemsView as? TranscriptWorkedContent)
      let step = try #require(content.subviews.compactMap { $0 as? MacTerminalActivity }.first)
      #expect(content.subviews.contains { $0 is TranscriptTableShellCell })
      #expect(step.subviews.contains { $0 is NSProgressIndicator })
      #expect(step.toggle.accessibilityLabel() == "Terminal output")
      #expect(step.menu?.items.map(\.title) == ["Copy Output"])
      let closed = fold.idealHeight
      #expect(step.toggle.accessibilityPerformPress())
      #expect(await screen.waitUntil { controller.model.height(at: index) > closed })
      let text = try #require(screen.allViews.compactMap { $0 as? MessageTextKitView }.first)
      text.setSelectedRange(NSRange(location: 0, length: 4))
      conversation.state.header.status = .running
      conversation.state.rows[1] = Fixture.activityRow(
        .terminal, id: "log", details: [detail("stdout", "first\nsecond")])
      conversation.state.revision += 1
      #expect(await screen.waitUntil { text.string == "first\nsecond" })
      #expect(!step.subviews.contains { $0 is NSProgressIndicator })
      #expect(text.selectedRange() == NSRange(location: 0, length: 4))
      #expect(controller.model.height(at: index) == fold.idealHeight)
      #expect(fold.button.accessibilityPerformPress() && fold.itemsView == nil)
      #expect(fold.button.accessibilityPerformPress())
      let reopened = try #require(
        fold.itemsView?.subviews.compactMap { $0 as? MacTerminalActivity }.first)
      #expect(reopened.toggle.accessibilityValue() as? String == "Expanded")
    }

    @Test("A historical thought uses the same Markdown disclosure as Worked")
    func reasoningHistory() async throws {
      let thought = Fixture.activityRow(
        .reasoning, id: "thought", summary: "Inspecting the source",
        details: [detail("summary", "Read the **example** source.")])
      let terminal = Fixture.activityRow(.terminal, id: "empty")
      let screen = try await textTableScreen([thought, terminal])
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: thought.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacActivityDisclosureCell)
      let reasoning = try #require(cell.content as? MacWorkedReasoning)
      let empty = try #require(screen.allViews.compactMap { $0 as? MacTerminalActivity }.first)
      #expect(empty.toggle.isHidden && empty.menu == nil)
      #expect(empty.accessibilityLabel() == "Terminal (no output)")
      #expect(reasoning.toggle.accessibilityLabel() == "Thinking: Inspecting the source")
      let closed = cell.idealHeight
      try screen.click(reasoning.toggle)
      #expect(await screen.waitUntil { controller.model.height(at: index) > closed })
      #expect(reasoning.subviews.contains { $0 is MacWorkedProse })
      #expect(controller.disclosures.madeChoice("reasoning-thought") == true)
      #expect(controller.model.height(at: index) == cell.idealHeight)
    }
  }

  extension TranscriptRowActionTests {
    @Test("Recorded events keep their summary, disclosure, selectable details and file action")
    func recordedActivities() async throws {
      let event = Fixture.activityRow(
        .browser, id: "event", title: "Inspect page", summary: "Page summary",
        status: "in_progress", details: [detail("note", "A recorded line")],
        attachments: [.init(id: "file", kind: .file, title: "Report.txt", reference: "report")])
      let denied = Fixture.activityRow(
        .policy, id: "policy", title: "Policy", summary: "Access denied", status: "denied",
        isFailure: true)
      var opened: [String] = []
      let screen = try await textTableScreen(
        [event, denied], actions: .init(openAttachment: { opened.append($0.title) }))
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: event.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacActivityDisclosureCell)
      let recorded = try #require(cell.content as? MacDetailedActivity)
      let policy = try #require(
        screen.allViews.compactMap { $0 as? MacDetailedActivity }.first {
          $0.accessibilityIdentifier() == "activity-policy"
        })
      #expect(policy.toggle.isHidden && !policy.toggle.accessibilityPerformPress())
      #expect(policy.accessibilityLabel() == "Policy, Access denied, Failed")
      #expect(recorded.toggle.accessibilityIdentifier() == "activity-toggle-event")
      #expect(try screen.shows("In Progress"))
      #expect(try !screen.shows("Page summary"))
      let closed = cell.idealHeight
      try screen.click(recorded.toggle)
      #expect(await screen.waitUntil { controller.model.height(at: index) > closed })
      #expect(try screen.shows("Page summary"))
      #expect(try screen.shows("Recorded activity only. Nothing runs on this device."))
      #expect(
        screen.allViews.compactMap { $0 as? NSTextField }.contains {
          $0.stringValue == "A recorded line" && $0.isSelectable
        })
      let copy = try #require(screen.allViews.compactMap { $0 as? MacToolCopyButton }.first)
      try screen.click(copy)
      #expect(copiedText() == "A recorded line")
      let file = try #require(
        screen.allViews.compactMap { $0 as? TranscriptAttachmentButton }.first)
      try screen.click(file)
      #expect(opened == ["Report.txt"])
      #expect(recorded.toggle.accessibilityPerformPress())
      #expect(await screen.waitUntil { controller.model.height(at: index) == closed })
      #expect(!screen.allViews.contains { $0 is MacToolRawSections })
    }

    @Test("A mixed Worked group keeps independent recorded activity and compaction choices")
    func recordedMixedGroup() async throws {
      let screen = try await textTableScreen([
        Fixture.user("question"),
        Fixture.activityRow(
          .command, id: "command", title: "Run", summary: "build",
          details: [detail("output", "Built")]),
        Fixture.activityRow(
          .compaction, id: "compact", title: "Context compacted",
          details: [detail("summary", "Retained the plan")]),
        Fixture.toolCall("tool"),
        Fixture.answer("answer", "Done."),
      ])
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let fold = try #require(controller.realizedCell(at: index) as? TranscriptTableFoldCell)
      #expect(fold.button.accessibilityPerformPress())
      let content = try #require(fold.itemsView as? TranscriptWorkedContent)
      let steps = content.subviews.compactMap { $0 as? MacDetailedActivity }
      let command = try #require(steps.first { $0.accessibilityIdentifier() == "activity-command" })
      let compaction = try #require(
        steps.first { $0.accessibilityIdentifier() == "compaction-compact" })
      #expect(compaction.toggle.accessibilityIdentifier() == "compaction-toggle-compact")
      let closed = fold.idealHeight
      try screen.click(compaction.toggle)
      #expect(await screen.waitUntil { controller.model.height(at: index) > closed })
      #expect(try screen.shows("Retained the plan"))
      #expect(!command.toggle.isAccessibilityExpanded())
      let compacted = fold.idealHeight
      #expect(command.toggle.accessibilityPerformPress())
      #expect(await screen.waitUntil { controller.model.height(at: index) > compacted })
      #expect(try screen.shows("Built"))
      #expect(compaction.toggle.accessibilityPerformPress())
      #expect(await screen.waitUntil { controller.model.height(at: index) == fold.idealHeight })
      #expect(controller.disclosures.madeChoice("compaction-compact") == false)
      #expect(controller.disclosures.madeChoice("activity-command") == true)
      #expect(fold.button.accessibilityPerformPress() && fold.itemsView == nil)
      #expect(fold.button.accessibilityPerformPress())
      #expect(try !screen.shows("Retained the plan"))
      #expect(try screen.shows("Built"))
    }

    @Test("Recorded code tracks wrap changes without losing the open disclosure")
    func recordedWrap() async throws {
      let defaults = UserDefaults.standard
      let saved = defaults.object(forKey: codeBlockWordWrapKey)
      defaults.set(true, forKey: codeBlockWordWrapKey)
      defer { defaults.set(saved, forKey: codeBlockWordWrapKey) }
      let code = String(repeating: "recorded ", count: 90)
      let event = Fixture.activityRow(
        .clientTask, id: "task", details: [detail("output", code, isCode: true)])
      let screen = try await textTableScreen([event])
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: event.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacActivityDisclosureCell)
      let client = try #require(cell.content as? MacDetailedActivity)
      #expect(client.toggle.accessibilityPerformPress())
      let wrapped = cell.idealHeight
      #expect(await screen.waitUntil { controller.model.height(at: index) == wrapped })
      let panel = try #require(screen.allViews.compactMap { $0 as? MacCodeBlock.Panel }.first)
      let header = try #require(screen.allViews.compactMap { $0 as? MessageCodeHeaderView }.first)
      try screen.click(header.wrapButton)
      #expect(!defaults.bool(forKey: codeBlockWordWrapKey))
      #expect(
        await screen.waitUntil {
          controller.model.height(at: index) == cell.idealHeight && cell.idealHeight < wrapped - 10
        })
      #expect(client.toggle.isAccessibilityExpanded())
      #expect(panel.isDescendant(of: client) && panel.scroll.hasHorizontalScroller)
    }

    @Test("Reused right-to-left activity headers follow the current row and enabled state")
    func recordedReuse() throws {
      let environment = textCellEnvironment { $0.layoutDirection = .rightToLeft }
      let style = textCellStyle(environment)
      let activity = MacDetailedActivity(style: style, disclosures: TranscriptDisclosures())
      let event = Fixture.activityRow(
        .file, id: "first", title: "Files", details: [detail("details", "Report")])
      activity.show(event, width: 320)
      let label = try #require(activity.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(label.alignment == .right && label.frame.maxX < 320)
      #expect(activity.toggle.accessibilityPerformPress())
      let previous = activity.height
      environment.values?.isEnabled = false
      style.refresh()
      let next = Fixture.activityRow(
        .routing, id: "second", title: "Routing", details: [detail("agent", "Next")])
      activity.show(next, width: 320)
      #expect(activity.toggle.accessibilityLabel() == "Routing")
      #expect(
        !activity.toggle.isAccessibilityExpanded() && !activity.toggle.accessibilityPerformPress())
      #expect(activity.height < previous)
      #expect(MacActivityDisclosureKind(Fixture.activityRow(.resource)) == .details)
    }
  }
#endif
