import Testing

@testable import OmnigentUIComponents

/// A tool call's JSON as the web's Fields view labels it.
@Suite("Transcript: tool fields")
struct ToolFieldsTests {
  @Test func anObjectBecomesLabeledFieldsInKeyOrder() {
    let fields = ToolFieldValue.fields(
      json: #"{"path":"a.swift","limit":20,"recursive":true,"note":null,"tags":["x","y"]}"#)
    #expect(fields.map(\.key) == ["limit", "note", "path", "recursive", "tags"])
    #expect(fields.first?.value == .scalar("20"))
    #expect(fields.dropFirst().first?.value == .empty)
    #expect(fields.dropFirst(3).first?.value == .scalar("true"))
    #expect(fields.last?.value == .scalar("x, y"))
  }

  @Test func nestingAndListsOfObjectsStayReadable() {
    let fields = ToolFieldValue.fields(json: #"{"options":{"depth":2},"items":[{"a":1}]}"#)
    guard case .code(let code) = fields.first?.value else {
      Issue.record("a list of objects shows as JSON")
      return
    }
    #expect(code.contains("\"a\" : 1"))
    #expect(fields.last?.value == .fields([ToolField(key: "depth", value: .scalar("2"))]))
  }

  @Test func onlyAnObjectThatFitsIsFields() {
    #expect(ToolFieldValue.fields(json: "plain text").isEmpty)
    #expect(ToolFieldValue.fields(json: "[1, 2]").isEmpty)
    let long = "{\"text\":\"" + String(repeating: "x", count: ToolFieldValue.fieldLimit) + "\"}"
    #expect(ToolFieldValue.fields(json: long).isEmpty)
  }
}

extension ToolFieldsTests {
  @Test func resultChoosesFieldsTextOrCompleteCode() {
    #expect(ToolFieldOutput("  ") == .empty)
    #expect(ToolFieldOutput(" {} ") == .text("{}"))
    #expect(
      ToolFieldOutput(" { \"count\": 1 } ") == .grid([ToolField(key: "count", value: .scalar("1"))])
    )
    let limit = String(repeating: "a", count: 200)
    #expect(ToolFieldOutput(" " + limit) == .text(limit))
    #expect(ToolFieldOutput(limit + "b ") == .code(limit + "b "))
    #expect(ToolFieldOutput(" line one\nline two\n") == .code(" line one\nline two\n"))
  }
}

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  @testable import OmnigentUITestSupport

  @MainActor
  extension ToolFieldsTests {
    private var shellRows: [Row] {
      let arguments = #"{"command":"pwd"}"#
      let output = (1...60).map { "output line \($0)" }.joined(separator: "\n")
      return [
        TranscriptFixture.user("user"),
        TranscriptFixture.toolCall(
          "call",
          details: [
            .init(id: "arguments", title: "Arguments", text: arguments, isCode: true)
          ]),
        TranscriptFixture.toolResult("result", callID: "call", output: output),
      ]
    }

    private func toolScreen(
      _ rows: [Row], defaults: UserDefaults = .standard, actions: ConversationActions = .init(),
      previews: AttachmentPreviews? = nil
    ) -> OffscreenWindow<NSView> {
      let state = ConversationViewState(header: TranscriptFixture.header, rows: rows)
      return transcriptScreen(
        { context in
          let values = context.setting(\.attachmentPreviews, previews).setting(
            \.settingsDefaults, defaults)
          return TranscriptView(state: state, actions: actions).makeView(in: values)
        },
        actions: actions, width: 620, height: 850)
    }

    private struct OpenTool {
      let shell: TranscriptTableShellCell
      let table: NSTableView
      let index: Int
      let closed: CGFloat

      var height: CGFloat { table.rect(ofRow: index).height }
    }

    private func openTool(in screen: OffscreenWindow<NSView>) async throws -> OpenTool {
      try await letOpeningEnd(screen)
      let table = try #require(
        TranscriptScrollDriver(screen: screen).scrollView?.documentView as? NSTableView)
      let controller = try #require(table.delegate as? TranscriptTableController)
      let index = try #require(
        controller.model.rows.firstIndex { $0.nativeToolKind != nil },
        "Native tool rows in \(controller.model.rows.map(\.id))")
      if let summary = controller.realizedCell(at: index) as? TranscriptToolSummaryCell {
        try screen.click(summary.header.toggle)
        try await letOpeningEnd(screen)
      }
      let shell = try #require(screen.allViews.compactMap { $0 as? TranscriptTableShellCell }.first)
      let closed = table.rect(ofRow: index).height
      shell.header.toggle.scrollToVisible(shell.header.toggle.bounds)
      screen.settle()
      try screen.click(shell.header.toggle)
      try await letOpeningEnd(screen)
      #expect(shell.header.expanded)
      return OpenTool(shell: shell, table: table, index: index, closed: closed)
    }

    @Test("The table resizes its real tool row through Fields, Raw and collapse")
    func detailTableHeight() async throws {
      let suite = "MacToolFields-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      defaults.set(false, forKey: codeBlockWordWrapKey)
      let screen = toolScreen(shellRows, defaults: defaults)
      defer { screen.close() }
      let tool = try await openTool(in: screen)
      let shell = tool.shell
      let open = tool.height
      #expect(open > tool.closed + 100)
      let panel = try #require(
        screen.allViews.compactMap { $0 as? MacCodeBlock.Panel }.first)
      let controls = try #require(screen.allViews.compactMap { $0 as? MessageCodeHeaderView }.first)
      #expect(panel.scroll.hasHorizontalScroller)
      controls.wrapButton.scrollToVisible(controls.wrapButton.bounds)
      screen.settle()
      try screen.click(controls.wrapButton)
      try await letOpeningEnd(screen)
      #expect(defaults.bool(forKey: codeBlockWordWrapKey) && !panel.scroll.hasHorizontalScroller)
      let details = try #require(screen.allViews.compactMap { $0 as? MacToolDetails }.first)
      details.picker.scrollToVisible(details.picker.bounds)
      screen.settle()
      try screen.click(segment: 1, of: details.picker)
      try await letOpeningEnd(screen)
      #expect(details.picker.selectedSegment == 1)
      #expect(tool.height > open)
      shell.header.toggle.scrollToVisible(shell.header.toggle.bounds)
      screen.settle()
      try screen.click(shell.header.toggle)
      try await letOpeningEnd(screen)
      #expect(!shell.header.expanded)
      #expect(abs(tool.height - tool.closed) <= 1)
    }

    @Test("Opening an edit uses native diff and result controls and restores the row height")
    func editToolDisclosure() async throws {
      let arguments = #"{"file_path":"src/example.swift","content":"hello\nworld"}"#
      let call = TranscriptFixture.toolCall(
        "call", title: "Write",
        details: [
          .init(id: "arguments", title: "Arguments", text: arguments, isCode: true)
        ])
      var result = TranscriptFixture.toolResult(
        "result", callID: "call", output: "File created successfully at src/example.swift")
      result.activity?.details.append(
        .init(id: "info", title: "Note", text: "review 🧪\nnext", isCode: false))
      let screen = toolScreen([TranscriptFixture.user("user"), call, result])
      defer { screen.close() }
      let tool = try await openTool(in: screen)
      let shell = tool.shell
      let panel = try #require(screen.allViews.compactMap { $0 as? MacToolDiffPanel }.first)
      let body = try #require(screen.allViews.compactMap { $0 as? MacToolDetails }.first)
      #expect(body.picker.isHidden)
      #expect(tool.height >= tool.closed + panel.frame.height)
      let text = try #require(
        screen.allViews.compactMap { $0 as? NSTextView }.first {
          $0.accessibilityIdentifier() == "transcript-diff-lines"
        })
      #expect(text.string == "+++ b/src/example.swift\n+hello\n+world")
      let selected = NSRange(location: 1, length: 4)
      text.setSelectedRange(selected)
      let copy = try #require(
        screen.allViews.compactMap { $0 as? MacToolCopyButton }.first {
          $0.accessibilityLabel() == "Copy Note"
        })
      copy.scrollToVisible(copy.bounds)
      screen.settle()
      try screen.click(copy)
      #expect(copiedText() == "review 🧪\nnext")
      shell.header.toggle.scrollToVisible(shell.header.toggle.bounds)
      screen.settle()
      try screen.click(shell.header.toggle)
      try await letOpeningEnd(screen)
      #expect(abs(tool.height - tool.closed) <= 1)
      try screen.click(shell.header.toggle)
      try await letOpeningEnd(screen)
      #expect(screen.allViews.contains { $0 === panel } && text.selectedRange() == selected)
    }

    @Test(
      "Tool attachments open in call/result order and resize the expanded table row after loading")
    func attachmentsInToolDetails() async throws {
      let bytes = try #require(TranscriptFixture.samplePNG)
      var pending: CheckedContinuation<Data, Never>?
      defer { pending?.resume(returning: Data()) }
      let previews = AttachmentPreviews { _ in await withCheckedContinuation { pending = $0 } }
      let call = TranscriptFixture.toolCall(
        "call",
        attachments: [.init(id: "file", kind: .file, title: "Input.txt", reference: "input")])
      var result = TranscriptFixture.toolResult("result", callID: "call", output: "Created")
      result.attachments = [
        .init(id: "file", kind: .file, title: "Output.txt", reference: "output"),
        .init(id: "image", kind: .image, title: "View.png", reference: "view"),
      ]
      var opened: [String] = []
      let screen = toolScreen(
        [TranscriptFixture.user("user"), call, result],
        actions: .init(openAttachment: { opened.append($0.title) }), previews: previews)
      defer { screen.close() }
      let tool = try await openTool(in: screen)
      let cards = try #require(screen.allViews.compactMap { $0 as? TranscriptTableFileCards }.first)
      let buttons = cards.subviews.compactMap { $0 as? TranscriptAttachmentButton }
      #expect(buttons.compactMap { $0.file?.title } == ["Input.txt", "Output.txt"])
      let output = try #require(buttons.last)
      try screen.click(output)
      #expect(opened == ["Output.txt"])
      let loadingHeight = tool.height
      try #require(await screen.waitUntil { pending != nil })
      pending?.resume(returning: bytes)
      pending = nil
      #expect(await screen.waitUntil { tool.height < loadingHeight && tool.height > tool.closed })
      try screen.click(tool.shell.header.toggle)
      try await letOpeningEnd(screen)
      #expect(abs(tool.height - tool.closed) <= 1)
      try screen.click(tool.shell.header.toggle)
      try await letOpeningEnd(screen)
      #expect(screen.allViews.contains { $0 === output } && tool.height < loadingHeight)
    }

    @Test("Tool file cards wrap in a narrow pane and retire after a result changes")
    func toolAttachmentReflow() throws {
      let environment = TranscriptTableEnvironment()
      var values = NativeViewContext()
      environment.values = values
      let style = TranscriptTableTextStyle(environment: environment)
      _ = style.refresh()
      let cell = TranscriptTableShellCell(style: style, folds: .init())
      let screen = OffscreenWindow(NSView(), width: 510, height: 320)
      cell.frame = screen.host.bounds
      screen.host.addSubview(cell)
      defer { screen.close() }
      var result = TranscriptFixture.toolResult("result", callID: "call", output: "Files")
      result.attachments = (1...3).map {
        .init(id: "file-\($0)", kind: .file, title: "Document \($0).txt")
      }
      var entry = ToolEntry(call: TranscriptFixture.toolCall("call"), result: result)
      func show(_ width: CGFloat, version: Int = 0) {
        cell.show(entry, as: .init(id: entry.id, version: version, width: width))
        screen.settle()
      }
      show(510)
      try screen.click(cell.header.toggle)
      let wideHeight = cell.idealHeight
      let cards = try #require(screen.allViews.compactMap { $0 as? TranscriptTableFileCards }.first)
      let buttons = cards.subviews.compactMap { $0 as? TranscriptAttachmentButton }
      try #require(buttons.count == 3)
      show(180)
      #expect(cell.idealHeight > wideHeight && buttons[2].frame.minY > buttons[0].frame.minY)
      show(510)
      #expect(cell.idealHeight == wideHeight && cards.subviews.first === buttons[0])
      values.legibilityWeight = .bold
      environment.values = values
      _ = style.refresh()
      show(510, version: 1)
      #expect(screen.allViews.contains { $0 is TranscriptTableAccessoryView })
      #expect(!screen.allViews.contains { $0 === cards })
      entry.result?.attachments = []
      show(510, version: 2)
      #expect(!screen.allViews.contains { $0 is TranscriptTableAccessoryView })
      #expect(cell.idealHeight < wideHeight)
    }

    @Test("Raw keeps duplicate section IDs and limits each group")
    func rawToolSections() throws {
      let arguments = #"{"command":"pwd"}"#
      let call = TranscriptFixture.toolCall(
        "call", details: [.init(id: "arguments", title: "Arguments", text: arguments, isCode: true)]
      )
      var result = TranscriptFixture.toolResult("result", callID: "call", output: "")
      let patch = "--- a/example\n+++ b/example\n@@ -1 +1 @@\n-before\n+after"
      let prose = (1...24).map {
        DetailSection(id: "note", title: "Note", text: "message \($0)", isCode: false)
      }
      result.activity?.details =
        [.init(id: "patch", title: "Patch", text: patch, isCode: true)] + prose
      let entry = ToolEntry(call: call, result: result)
      let screen = OffscreenWindow(NSView(), width: 400, height: 300)
      defer { screen.close() }
      let body = MacToolRawSections()
      screen.host.addSubview(body)
      let style = MacToolDetailStyle(NativeViewContext(), wrap: .constant(true))
      body.show(entry, includesInput: false, style: style)
      body.frame = CGRect(x: 0, y: 0, width: 400, height: body.place(width: 400))
      screen.settle()
      let fields = screen.allViews.compactMap { ($0 as? NSTextField)?.stringValue }
      #expect(
        fields.contains("message 1") && fields.contains("message 23")
          && !fields.contains("message 24"))
      #expect(fields.contains("1 more sections are available in the web app."))
      #expect(screen.allViews.contains { $0 is MacToolDiffPanel })
      #expect(!screen.allViews.contains { $0 is MacCodeBlock.Panel })
    }

  }
#endif
