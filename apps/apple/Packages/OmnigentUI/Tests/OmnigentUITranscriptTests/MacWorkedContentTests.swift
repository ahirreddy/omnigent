#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite(.serialized)
  struct MacWorkedContentTests {
    private func thought(_ text: String = "Read the **example** source.", streaming: Bool = false)
      -> Row
    {
      TranscriptFixture.activityRow(
        .reasoning, id: "thought", summary: "Inspecting the source",
        details: [.init(id: "summary", title: "Thought", text: text)], isStreaming: streaming)
    }

    @Test("A mixed Worked fold retains its buttons, Markdown selection and nested tool height")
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
      #expect(group.frame.minY == reasoning.frame.maxY + Theme.Spacing.medium)
      #expect(reasoning.toggle.accessibilityLabel() == "Thinking: Inspecting the source")
      try screen.click(reasoning.toggle)
      screen.settle()
      #expect(reasoning.toggle.accessibilityValue() as? String == "Expanded")
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.isDescendant(of: reasoning) && $0.stringValue.contains("example") && $0.isSelectable
        })
      try screen.click(field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.selectAll(nil)
      let selection = editor.selectedRange()
      #expect(selection.length > 0)
      group.header.toggle.performClick(nil)
      screen.settle()
      let children = try #require(
        group.subviews.compactMap { $0 as? TranscriptToolGroupChildren }.first)
      let first = try #require(children.cards.first as? TranscriptToolChildCard)
      first.header.toggle.performClick(nil)
      screen.settle()
      #expect(editor.selectedRange() == selection)
      #expect(controller.tableView.rect(ofRow: index).height == fold.idealHeight)
      let sizing = TranscriptTableFoldCell(style: fold.style, folds: fold.folds)
      sizing.show(controller.model.rows[index], version: 0, width: fold.frame.width)
      #expect(sizing.idealHeight == fold.idealHeight)
      #expect(fold.button.accessibilityPerformPress() && fold.itemsView == nil)
      #expect(fold.button.accessibilityPerformPress())
      let restored = try #require(fold.itemsView as? TranscriptWorkedContent)
      #expect(
        restored.subviews.compactMap { $0 as? MacWorkedReasoning }.first?.toggle
          .accessibilityValue() as? String == "Expanded")
      #expect(controller.disclosures.madeChoice("tool-first") == true)
    }

    @Test("Changing code wrapping inside a thought resizes its AppKit table row")
    func asynchronousDetailSize() async throws {
      let domain = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: domain))
      defer { defaults.removePersistentDomain(forName: domain) }
      defaults.set(true, forKey: codeBlockWordWrapKey)
      let longLine = String(repeating: "example ", count: 90)
      let source = "```swift\n" + longLine + "\n```"
      let screen = try await textTableScreen([
        TranscriptFixture.user("question"), thought(source), TranscriptFixture.toolCall("call"),
        TranscriptFixture.answer("answer", "Done."),
      ]) { $0.settingsDefaults = defaults }
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let fold = try #require(controller.realizedCell(at: index) as? TranscriptTableFoldCell)
      #expect(fold.button.accessibilityPerformPress())
      let content = try #require(fold.itemsView as? TranscriptWorkedContent)
      let reason = try #require(content.subviews.compactMap { $0 as? MacWorkedReasoning }.first)
      reason.toggle.performClick(nil)
      screen.settle()
      let wrapped = fold.idealHeight
      let wrapButton = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.isDescendant(of: reason) && $0.accessibilityLabel() == "Wrap code lines"
        })
      try screen.click(wrapButton)
      #expect(!defaults.bool(forKey: codeBlockWordWrapKey))
      #expect(
        await screen.waitUntil {
          fold.idealHeight < wrapped - 10
            && controller.tableView.rect(ofRow: index).height == fold.idealHeight
        })
      #expect(
        fold.itemsView === content && reason.toggle.accessibilityValue() as? String == "Expanded")
      reason.toggle.performClick(nil)
      reason.toggle.performClick(nil)
      await screen.settleTasks()
      let reopened = try #require(
        screen.drawnViews.compactMap { $0 as? MessageCodeHeaderView }.first {
          $0.isDescendant(of: reason)
        })
      #expect(!reopened.wrapsLines && fold.idealHeight < wrapped - 10)
    }

    @Test("A single thought in history keeps its selectable Markdown and choice on reopen")
    func singleThought() async throws {
      let screen = try await textTableScreen([
        TranscriptFixture.user("question"), thought(), TranscriptFixture.answer("answer", "Done."),
      ])
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let fold = try #require(controller.realizedCell(at: index) as? TranscriptTableFoldCell)
      #expect(fold.button.accessibilityPerformPress())
      let first = try #require(screen.allViews.compactMap { $0 as? MacWorkedReasoning }.first)
      let closed = fold.idealHeight
      try screen.click(first.toggle)
      screen.settle()
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.isDescendant(of: first) && $0.stringValue.contains("example") && $0.isSelectable
        })
      try screen.click(field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.selectAll(nil)
      #expect(editor.selectedRange().length > 0)
      #expect(
        fold.idealHeight > closed
          && controller.tableView.rect(ofRow: index).height == fold.idealHeight)
      #expect(fold.button.accessibilityPerformPress() && fold.itemsView == nil)
      #expect(fold.button.accessibilityPerformPress())
      let reopened = try #require(screen.allViews.compactMap { $0 as? MacWorkedReasoning }.first)
      #expect(reopened.toggle.accessibilityValue() as? String == "Expanded")
    }

    @Test("A single live thought stays closed after the reader closes it during streaming")
    func singleLiveThought() async throws {
      let source = "First paragraph.\n\nInspect **the source**."
      let conversation = LiveConversation(
        .init(
          header: TranscriptFixture.header,
          rows: [
            TranscriptFixture.user("question"), thought(source, streaming: true),
          ]))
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
      let initial = prose.document
      let height = first.height
      let selection = NSRange(location: 0, length: 5)
      prose.textView.setSelectedRange(selection)
      conversation.state.rows[1] = thought(
        source + "\n\nRead [the guide](https://example.org/guide).", streaming: true)
      conversation.state.revision += 1
      try await letTasksRun(screen)
      #expect(prose.isDescendant(of: first) && first.height > height)
      #expect(prose.document.closedPrefix.origin === initial.closedPrefix.origin)
      #expect(prose.document.links.first?.url.absoluteString == "https://example.org/guide")
      #expect(prose.textView.string.contains("Inspect the source."))
      #expect(prose.textView.selectedRange() == selection)
      try screen.click(first.toggle)
      #expect(!prose.isDescendant(of: first))
      conversation.state.rows[1] = thought("A later update", streaming: true)
      conversation.state.revision += 1
      try await letTasksRun(screen)
      #expect(screen.allViews.compactMap { $0 as? MacWorkedReasoning }.first === first)
      #expect(first.toggle.accessibilityValue() as? String == "Collapsed")
    }

    @Test("Updated and reordered steps preserve identities and specialize each tool")
    func identityAndFallback() throws {
      let folds = TranscriptTableFolds()
      let log = HostLog()
      let environment = textCellEnvironment {
        $0.conversationActions.openSession = { log.add($0) }
        $0.conversationActions.sessionTitle = { _ in "Example" }
      }
      let content = TranscriptWorkedContent(
        style: textCellStyle(environment), disclosures: folds.disclosures)
      let call = TranscriptFixture.toolCall("route", title: "sys_advise_models")
      let send = TranscriptFixture.toolCall(
        "send", title: "sys_session_message",
        details: [
          .init(
            id: "session-message-input", title: "Session message",
            text: #"{"session_id":"target","message":"hello"}"#)
        ])
      let route = TranscriptItem.tools(id: "route", entries: [.init(call: call, result: nil)])
      let outbound = TranscriptItem.tools(id: "send", entries: [.init(call: send, result: nil)])
      #expect(
        content.show([.activity(thought()), route, outbound], id: "work", version: 1, width: 360))
      let routing = try #require(content.subviews.compactMap { $0 as? TranscriptRoutingCard }.first)
      let sent = try #require(
        content.subviews.compactMap { $0 as? TranscriptSentMessageCell }.first)
      sent.header.recipient.performClick(nil)
      #expect(log.entries == ["target"])
      let reason = try #require(content.subviews.compactMap { $0 as? MacWorkedReasoning }.first)
      #expect(
        content.show(
          [outbound, .activity(thought("new")), route], id: "work", version: 2, width: 300))
      #expect(
        content.subviews.contains { $0 === routing } && content.subviews.contains { $0 === sent })
      #expect(sent.frame.minY < reason.frame.minY && reason.frame.minY < routing.frame.minY)
      #expect(
        content.show(
          [route, .activity(TranscriptFixture.activityRow(.terminal))], id: "work", version: 3,
          width: 300))
      #expect(content.subviews.contains { $0 is MacTerminalActivity })
      #expect(
        content.show(
          [route, .activity(TranscriptFixture.activityRow(.unknown))], id: "work", version: 4,
          width: 300))
      #expect(content.subviews.contains { $0 is MacDetailedActivity })
      #expect(
        !content.show(
          [route, .message(TranscriptFixture.answer("answer", "Done."))], id: "work", version: 5,
          width: 300))
    }
  }

  extension MacWorkedContentTests {
    @Test("A fresh live thought opens, stays closed across deltas, and starts a new stream")
    func liveChoice() throws {
      let folds = TranscriptTableFolds()
      let content = TranscriptWorkedContent(
        style: textCellStyle(textCellEnvironment()), disclosures: folds.disclosures)
      let tool = TranscriptItem.tools(
        id: "tool", entries: [.init(call: TranscriptFixture.toolCall("tool"), result: nil)])
      func show(_ text: String, live: Bool, version: Int) {
        #expect(
          content.show(
            [.activity(thought(text, streaming: live)), tool], id: "work", version: version,
            width: 360))
      }
      show("First word", live: true, version: 1)
      let reason = try #require(content.subviews.compactMap { $0 as? MacWorkedReasoning }.first)
      #expect(reason.toggle.accessibilityValue() as? String == "Expanded")
      reason.toggle.performClick(nil)
      show("Additional text", live: true, version: 2)
      #expect(reason.toggle.accessibilityValue() as? String == "Collapsed")
      show("Final", live: false, version: 3)
      show("New stream", live: true, version: 4)
      #expect(reason.toggle.accessibilityValue() as? String == "Expanded")
      #expect(folds.disclosures.madeChoice("reasoning-thought") == nil)
      let field = try #require(reason.subviews.compactMap { $0 as? MessageTextContentView }.first)
      let foreground = unsafe field.document.text.attribute(
        .foregroundColor, at: 0, effectiveRange: nil)
      #expect(field.document.palette.secondary.isEqual(foreground))
      let plainHeight = reason.height
      show("New stream\n\n```swift\nlet value = 1\n```", live: true, version: 5)
      #expect(!field.isDescendant(of: reason))
      #expect(reason.height > plainHeight)
      show("Revised", live: true, version: 6)
      let revised = try #require(reason.subviews.compactMap { $0 as? MessageTextContentView }.first)
      #expect(revised.textView.string == "Revised")
    }
  }

  extension MacWorkedContentTests {
    @Test("Expanded paragraphs keep inline code, their links and their measured Markdown height")
    func prose() async throws {
      let log = HostLog()
      let source =
        "Use `--check` and [read the guide](https://example.org/guide).\n\nThen "
        + String(repeating: "inspect the result ", count: 14) + "**carefully**."
      var actions = ConversationActions()
      actions.openURL = { url in log.add(url.absoluteString) }
      let screen = try await textTableScreen(
        [
          TranscriptFixture.user("question"), thought(source),
          TranscriptFixture.answer("answer", "Done."),
        ], actions: actions)
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let fold = try #require(controller.realizedCell(at: index) as? TranscriptTableFoldCell)
      #expect(fold.button.accessibilityPerformPress())
      let reasoning = try #require(screen.allViews.compactMap { $0 as? MacWorkedReasoning }.first)
      try screen.click(reasoning.toggle)
      let body = try #require(
        screen.allViews.compactMap { $0 as? MacWorkedProse }.first {
          $0.isDescendant(of: reasoning)
        })
      let field = try #require(body.subviews.compactMap { $0 as? NSTextField }.first)
      let text = field.attributedStringValue
      let matches = try #require(text.string.range(of: "--check"))
      let code = NSRange(matches, in: text.string)
      let fill = unsafe text.attribute(.backgroundColor, at: code.location, effectiveRange: nil)
      #expect(fill != nil)
      let foreground = unsafe text.attribute(.foregroundColor, at: 0, effectiveRange: nil)
      #expect(fold.style.palette?.secondary.isEqual(foreground) == true)
      let address = try #require(MessageTextDocument.links(in: text).first)
      let ink = unsafe text.attributes(at: address.range.location, effectiveRange: nil)
      #expect(fold.style.palette?.link.isEqual(ink[.foregroundColor]) == true)
      #expect(ink[.underlineStyle] as? Int == NSUnderlineStyle.single.rawValue)
      let links = try #require(field.cell?.accessibilityChildren() as? [NSAccessibilityElement])
      let link = try #require(links.first)
      let rect = screen.host.convert(
        screen.window.convertFromScreen(link.accessibilityFrame()), from: nil)
      #expect(!rect.isEmpty)
      try screen.click(CGPoint(x: rect.midX, y: rect.midY))
      #expect(log.entries == ["https://example.org/guide"])
      #expect(link.accessibilityRole() == .link && link.accessibilityPerformPress())
      #expect(log.entries == Array(repeating: "https://example.org/guide", count: 2))
      checkHeights(body, source: source, environment: fold.style.environment, on: screen)
    }

    private func checkHeights(
      _ body: MacWorkedProse, source: String, environment: TranscriptTableEnvironment,
      on screen: OffscreenWindow<NSView>
    ) {
      for width: CGFloat in [body.frame.width, 260] {
        let root = TranscriptReasoningDetail(
          source: source, streaming: false, environment: environment, width: width)
        let hosted = root.makeView(reusing: nil)
        screen.host.addSubview(hosted)
        #expect(
          body.place(width: width, top: 0) == ceil(hosted.contentSizeThatFits(width: width).height))
        hosted.removeFromSuperview()
      }
    }
  }
  extension MacWorkedContentTests {
    @Test("Unsupported activities preserve the fallback summary, their badge and raw details")
    func unknownActivity() async throws {
      let unsupported = TranscriptFixture.activityRow(
        .unknown, id: "unsupported", title: "",
        details: [.init(id: "raw", title: "Raw", text: "Original payload")])
      let screen = try await textTableScreen([unsupported])
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: unsupported.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacActivityDisclosureCell)
      let item = try #require(cell.content as? MacDetailedActivity)
      #expect(item.toggle.accessibilityIdentifier() == "unknown-toggle-unsupported")
      #expect(item.toggle.accessibilityLabel() == "Unsupported item")
      let labels = item.subviews.compactMap { $0 as? NSTextField }
      #expect(labels.contains { $0.stringValue == "Unsupported" && !$0.isHidden })
      let closed = item.height
      try screen.click(item.toggle)
      #expect(
        await screen.waitUntil { controller.model.height(at: index) > closed + Theme.Spacing.row })
      #expect(
        labels.contains { $0.stringValue == "This item type is not supported in the app yet." })
      #expect(controller.disclosures.madeChoice("unknown-unsupported") == true)
      let fields = screen.allViews.compactMap { $0 as? NSTextField }
      #expect(fields.contains { $0.stringValue == "Original payload" && $0.isSelectable })
    }
  }
#endif
