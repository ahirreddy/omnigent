#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The rows the web draws for what is not the person's own words: runtime notices, sub-agent
  /// and task markers, a thought's preview and a message another session sent.
  @Suite("Transcript markers and notices", .serialized)
  @MainActor
  struct TranscriptMarkerRowTests {
    private typealias Fixture = TranscriptFixture
    @Observable final class Peer { var name: String? = "Peer review" }

    init() {
      SystemSideEffects.reset()
    }

    private func body(_ text: String) -> [DetailSection] {
      [DetailSection(id: "body", title: "Details", text: text)]
    }

    @Test("A notice reads 'System: …' and opens to its body; one without a body does not open")
    func notice() async throws {
      let row = Fixture.activityRow(
        .systemNotice, title: "Timer t1 fired", summary: "note: check the build",
        status: "timer_fired", details: body("note: check the build"))
      let screen = transcriptScreen({ context in ActivityRowView(row: row).makeView(in: context) })
      defer { screen.close() }
      #expect(try screen.shows("System: Timer t1 fired"))
      #expect(try !screen.shows("note: check the build"))
      try screen.clickControl(at: 0)
      await screen.settleTasks()
      let toggle = try #require(
        screen.allViews.first { $0.accessibilityIdentifier() == "system-notice-toggle-\(row.id)" })
      #expect(toggle.accessibilityValue() as? String == "Expanded")
      #expect(try screen.shows("note: check the build"))

      let idle = transcriptScreen(
        { context in
          ActivityRowView(
            row: Fixture.activityRow(
              .systemNotice, title: "Terminal shell:s1 idle", status: "terminal_idle")
          ).makeView(in: context)
        })
      defer { idle.close() }
      #expect(try idle.shows("System: Terminal shell:s1 idle"))
      #expect(idle.controlFrames.isEmpty)
    }

    @Test("A sub-agent marker names its phase and title, and the title opens its session")
    func subagentMarker() throws {
      let log = HostLog()
      var actions = ConversationActions()
      actions.openChild = { log.add("child \($0)") }
      let row = Fixture.activityRow(
        .subagentMarker, title: "Completed", summary: "Explore auth", status: "returned",
        details: [DetailSection(id: "session", title: "Session", text: "child-1", isCode: true)])
      let screen = transcriptScreen(
        { context in ActivityRowView(row: row).makeView(in: context) }, actions: actions)
      defer { screen.close() }
      #expect(try screen.shows("Completed"))
      #expect(try screen.shows("Explore auth"))
      try screen.clickControl(at: 0)
      #expect(log.entries == ["child child-1"])
    }

    @Test("A task marker names its status and task; a plan line is one line")
    func taskMarker() throws {
      let task = transcriptScreen(
        { context in
          ActivityRowView(
            row: Fixture.activityRow(
              .taskMarker, title: "Waiting for you on", summary: "Review the plan",
              status: "needs_input")
          ).makeView(in: context)
        })
      defer { task.close() }
      #expect(try task.shows("Waiting for you on Review the plan"))
      #expect(task.controlFrames.isEmpty)

      let plan = transcriptScreen(
        { context in
          ActivityRowView(
            row: Fixture.activityRow(
              .taskMarker, title: "Made a plan: Ship it \u{00B7} 2 tasks", status: "plan")
          ).makeView(in: context)
        })
      defer { plan.close() }
      #expect(try plan.shows("Made a plan: Ship it \u{00B7} 2 tasks"))
    }

    @Test("A settled thought previews its first line; an empty one is a flat header")
    func reasoningPreview() throws {
      let row = Fixture.activityRow(
        .reasoning, summary: "Planning the retry fix",
        details: [
          DetailSection(
            id: "summary", title: "Summary", text: "## **Planning** the retry fix\n\nDetails.")
        ])
      let settled = transcriptScreen({ context in ActivityRowView(row: row).makeView(in: context) })
      defer { settled.close() }
      #expect(try settled.shows("Thinking: Planning the retry fix"))
      #expect(try !settled.shows("Thought for"))
      #expect(try !settled.shows("Details."))
      try settled.clickControl(at: 0)
      #expect(try settled.shows("Details."))

      let empty = transcriptScreen(
        { context in
          ActivityRowView(
            row: Fixture.activityRow(
              .reasoning, summary: "No public reasoning summary was provided.")
          ).makeView(in: context)
        })
      defer { empty.close() }
      #expect(try empty.shows("Thought for a few seconds"))
      #expect(empty.controlFrames.isEmpty)
    }

    private func origin(_ text: String = "Can you review PR 12?\nIt is small.") -> Row {
      Row(id: "m1", role: .user, text: text, originSessionId: "sess-peer")
    }

    @Test("Another session's message starts collapsed to its sender and first line, and opens")
    func sessionMessage() async throws {
      let log = HostLog()
      var actions = ConversationActions()
      actions.sessionTitle = { $0 == "sess-peer" ? "Peer review" : nil }
      actions.openSession = { log.add("open \($0)") }
      let screen = transcriptScreen(
        { context in
          MessageRowView(row: origin(), decoration: MessageDecoration()).makeView(in: context)
        }, actions: actions)
      defer { screen.close() }
      #expect(try screen.shows("From"))
      #expect(try screen.shows("@Peer review"))
      #expect(try screen.shows("Can you review PR 12?"))
      #expect(try !screen.shows("It is small."))
      // The sender opens its session; the preview, the bubble's last control, opens the message.
      let controls = screen.controlFrames.count
      try screen.clickControl(at: controls - 2)
      #expect(log.entries == ["open sess-peer"])
      try screen.clickControl(at: controls - 1)
      await screen.settleTasks()
      #expect(try screen.shows("It is small."))

      let unknown = transcriptScreen(
        { context in
          MessageRowView(row: origin(), decoration: MessageDecoration()).makeView(in: context)
        })
      defer { unknown.close() }
      #expect(try unknown.shows("another session"))
    }

    @Test("A text cell draws another session's message collapsed, then whole with its sender")
    func sessionMessageTextCell() throws {
      let row = textCellRow(origin())
      let style = textCellStyle(textCellEnvironment())
      let collapsed = try #require(TranscriptTableTextMessage.make(row, ramp: style.ramp))
      #expect(collapsed.originFold == .collapsed)
      #expect(collapsed.runs.isEmpty)
      #expect(
        collapsed.accessories
          == [.collapsedOrigin(sessionID: "sess-peer", preview: "Can you review PR 12?")])
      let open = try #require(
        TranscriptTableTextMessage.make(row, ramp: style.ramp, expandsOrigin: true))
      #expect(open.originFold == .expanded)
      #expect(open.accessories.first == .origin(sessionID: "sess-peer"))
      #expect(!open.runs.isEmpty)
      // The CLI style's band folds it, which its hosted row draws.
      let block = TranscriptTableRow(
        .block(
          CLIBlockEntry(
            block: .segment(.item(.message(origin()))), decorations: [:])))
      let palette = CLIPalette(theme: .nord, dark: true, increasedContrast: false)
      #expect(
        TranscriptTableCLIText.make(
          block, rendering: .styled, palette: palette, expansions: CLIWorkExpansions()) == nil)
    }

    @Test(
      "A native incoming row keeps sender navigation separate from revealing or copying the message"
    )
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
      let summary = "Can you review PR 12?"
      #expect(header.disclosure.accessibilityLabel() == "Show message")
      #expect(header.disclosure.accessibilityValue() as? String == summary)
      #expect(TranscriptDragSelection.Piece(view: header).plainText == summary)
      #expect(header.sender.accessibilityIdentifier() == "message-origin-open-sess-peer")
      try screen.click(header.sender)
      #expect(log.entries == ["sess-peer"] && cell.message?.originFold == .collapsed)

      #expect(screen.window.makeFirstResponder(header.disclosure))
      try screen.press(keyCode: 49, characters: " ")
      try await letTasksRun(screen)
      #expect(cell.message?.originFold == .expanded && !cell.runs.isEmpty)
      #expect(
        cell.accessoryViews.first === header && screen.window.firstResponder === header.disclosure)
      #expect(header.disclosure.accessibilityIdentifier() == "collapse-session-message")
      #expect(TranscriptDragSelection.Piece(view: header).plainText == nil)
      #expect(header.disclosure.accessibilityPerformPress())
      try await letTasksRun(screen)
      #expect(cell.message?.originFold == .collapsed && cell.runs.isEmpty)

      peer.name = ""
      try await letTasksRun(screen)
      #expect(header.sender.accessibilityLabel() == "From @Untitled session")
      peer.name = nil
      try await letTasksRun(screen)
      #expect(header.sender.accessibilityLabel() == "From another session")
      #expect(!header.sender.accessibilityPerformPress() && log.entries == ["sess-peer"])
      #expect(header.disclosure.isEnabled)
    }

    @Test(
      "An incoming header measures without a host, truncates at narrow widths, and follows reuse")
    func nativeIncomingMeasurement() throws {
      let log = HostLog()
      var actions = ConversationActions()
      actions.sessionTitle = { _ in "The reader reviewing the change" }
      actions.openSession = { log.add($0) }
      let environment = textCellEnvironment { $0.conversationActions = actions }
      let style = textCellStyle(environment)
      let model = try #require(
        TranscriptTableTextMessage.make(textCellRow(origin()), ramp: style.ramp))
      var hostedMeasures = 0
      let height = TranscriptTableTextCell.measuredHeight(
        of: model, style: style, width: 420, blockHeight: { _, _, _ in 0 },
        accessorySize: { _, _, _ in
          hostedMeasures += 1
          return .zero
        })
      #expect(height != nil && hostedMeasures == 0)
      let header = TranscriptTableSessionOrigin(style: style)
      for width: CGFloat in [60, 96, 140, 420] {
        let accessory = TranscriptTableAccessory.collapsedOrigin(
          sessionID: "second", preview: "Review the next line of this message")
        header.show(accessory, rowID: "m2", width: width)
        #expect(
          header.idealSize
            == TranscriptTableSessionOrigin.measure(
              accessory, width: width, environment: environment))
        #expect(!header.sender.frame.intersects(header.disclosure.frame))
        #expect(header.disclosure.frame.width > 0 && header.disclosure.frame.maxX <= width)
      }
      #expect(header.sender.accessibilityPerformPress() && log.entries == ["second"])
      actions.openSession = { log.add("new " + $0) }
      environment.values?.conversationActions = actions
      header.show(.origin(sessionID: "third"), rowID: "m3", width: 200)
      #expect(header.sender.accessibilityPerformPress() && log.entries.last == "new third")
      environment.values?.isEnabled = false
      header.show(.origin(sessionID: "third"), rowID: "m3", width: 200)
      #expect(
        !header.sender.accessibilityPerformPress() && !header.disclosure.accessibilityPerformPress()
      )
    }
  }

  extension TranscriptMarkerRowTests {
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
      #expect(nested.accessibilityIdentifier() == "subagent-marker-nested")
      let button = try #require(nested.subviews.compactMap { $0 as? NSButton }.first)
      #expect(button.accessibilityIdentifier() == "subagent-marker-open-nested")
      try screen.click(button)
      let last = try #require(controller.model.index(of: "last"))
      let cell = try #require(controller.realizedCell(at: last) as? MacActivityMarkerCell)
      for markerCell in [nested, cell] {
        let labels = markerCell.subviews.compactMap { $0 as? NSTextField }
        try #require(labels.map(\.stringValue) == ["Completed", "Inspect the build"])
        #expect(!labels[0].frame.intersects(labels[1].frame))
        for label in labels {
          #expect(label.frame.height == RoutingText.height(label, width: 600))
        }
      }
      let link = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
      #expect(link.accessibilityLabel() == "Inspect the build")
      actions.openChild = nil
      controller.environment.values?.conversationActions = actions
      #expect(link.accessibilityPerformPress())
      actions.openSession = nil
      controller.environment.values?.conversationActions = actions
      try await letTasksRun(screen)
      #expect(link.isHidden && !link.accessibilityPerformPress())
      #expect(log.entries == ["child nested", "session last"])
    }

    @Test("A notice keeps its selectable body through title updates and remeasures on disclosure")
    func nativeNoticeDisclosure() async throws {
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
      #expect(cell.accessibilityIdentifier() == "system-notice-timer")
      #expect(toggle.accessibilityIdentifier() == "system-notice-toggle-timer")
      #expect(toggle.accessibilityLabel() == "System: Timer fired")
      #expect(toggle.accessibilityValue() as? String == "Collapsed")
      let closed = controller.model.height(at: index)
      try screen.click(toggle)
      try await letTasksRun(screen)
      #expect(toggle.accessibilityValue() as? String == "Expanded")
      #expect(controller.model.height(at: index) > closed)
      let detail = try #require(
        cell.subviews.compactMap { $0 as? NSTextField }.first { $0.isSelectable })
      #expect(!detail.isEditable && detail.stringValue == "Check the build")
      #expect(detail.maximumNumberOfLines == 24)
      conversation.state.rows[0].activity?.title = "Timer completed"
      conversation.state.revision += 1
      try await letTasksRun(screen)
      #expect(toggle.accessibilityLabel() == "System: Timer completed")
      #expect(unsafe detail.superview === cell)
      #expect(toggle.accessibilityPerformPress())
      try await letTasksRun(screen)
      #expect(unsafe detail.superview == nil)
      #expect(controller.model.height(at: index) == closed)
    }

    @Test("Recycling a notice keeps each disclosure separate and skips whitespace-only bodies")
    func nativeNoticeReuse() throws {
      let style = textCellStyle(textCellEnvironment { $0.layoutDirection = .rightToLeft })
      let folds = TranscriptTableFolds()
      let cell = MacSystemNoticeCell(style: style, folds: folds)
      func show(_ id: String, _ text: String, width: CGFloat = 200) {
        let row = Fixture.activityRow(
          .systemNotice, id: id, title: "Worker completed its current task", details: body(text))
        let entry = SegmentEntry(segment: .item(.activity(row)), decorations: [:], duration: nil)
        cell.show(TranscriptTableRow(.segment(entry)), version: 0, width: width)
      }
      show("first", "Details")
      let toggle = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
      let title = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first)
      let icons = cell.subviews.compactMap { $0 as? NSImageView }
      #expect(icons.first.map { $0.frame.minX >= title.frame.maxX } == true)
      #expect(icons.last.map { $0.frame.maxX <= title.frame.minX } == true)
      #expect(toggle.frame.width <= style.metrics(width: 200).columnWidth)
      let narrow = cell.idealHeight
      show("first", "Details", width: 700)
      #expect(cell.idealHeight < narrow)
      toggle.performClick(nil)
      #expect(folds.isExpanded(TranscriptMarker.noticeKey("first"), isLive: false))
      show("other", "  \n  ")
      #expect(toggle.isHidden && !toggle.isEnabled)
      #expect(!toggle.accessibilityPerformPress())
      #expect(cell.accessibilityLabel() == "System: Worker completed its current task")
      #expect(!cell.subviews.compactMap { $0 as? NSTextField }.contains { $0.isSelectable })
      show("first", "Details")
      #expect(toggle.accessibilityValue() as? String == "Expanded")
      #expect(
        cell.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Details" })
    }
  }
#endif
