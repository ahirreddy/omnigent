#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// What a text cell draws beside a settled message's text, as the SwiftUI row does: linked
  /// workspace paths, attachments, mentions and collapsed prompts.
  @Suite("Transcript table text cell gaps", .serialized)
  @MainActor
  struct TranscriptTableTextCellGapsTests {
    private typealias Fixture = TranscriptFixture

    init() {
      SystemSideEffects.reset()
    }

    static let attachment = Attachment(
      id: "f1", kind: .file, title: "notes.txt", reference: "file-1", mimeType: "text/plain")

    /// The links the cell's text runs hold.
    private func linkedURLs(in cell: TranscriptTableTextCell) -> [URL] {
      cell.runs.compactMap(\.document).flatMap { MessageTextDocument.links(in: $0.text) }
        .map(\.url)
    }

    /// The action the cell's first text run opens links with.
    private func openURL(of cell: TranscriptTableTextCell) -> (@MainActor (URL) -> Void)? {
      switch cell.runs.first {
      case .live(let view): view.openURL
      case .raster(let view): view.openURL
      case .block, nil: nil
      }
    }

    // MARK: Linked paths

    @Test("A cited workspace file links once its folder's listing shows it, and opens in the app")
    func citedPathLinks() async throws {
      var listed: [String] = []
      var opened: [WorkspaceFileTarget] = []
      let links = WorkspaceFileLinks(
        root: { "/home/u/ws" }, home: { "/home/u" },
        listFolder: { folder in
          listed.append(folder)
          return WorkspaceFolderListing(files: ["a.ts"])
        },
        open: { opened.append($0) })
      let screen = try await textTableScreen([
        Fixture.answer("a-cite", "See `src/a.ts` for the fix.", responseID: "r1")
      ]) { $0.workspaceFileLinks = links }
      defer { screen.close() }
      let cell = try textCell("a-cite", in: screen)
      #expect(try await waitUntil(screen) { !self.linkedURLs(in: cell).isEmpty })
      #expect(listed == ["src"], "the cited file's folder is listed once")
      let url = try #require(linkedURLs(in: cell).first)
      let open = try #require(openURL(of: cell))
      open(url)
      #expect(opened == [WorkspaceFileTarget(path: "src/a.ts")])
    }

    @Test("A cited path its folder doesn't hold stays plain text in the text cell")
    func missingPathStaysText() async throws {
      let links = WorkspaceFileLinks(
        root: { "/home/u/ws" }, home: { "/home/u" },
        listFolder: { _ in WorkspaceFolderListing(files: ["other.ts"]) }, open: { _ in })
      let screen = try await textTableScreen([
        Fixture.answer("a-missing", "See `src/a.ts` for the fix.", responseID: "r1")
      ]) { $0.workspaceFileLinks = links }
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: "a-missing"))
      #expect(controller.cellKind(at: index) == .text(.answer))
      try await letTasksRun(screen, milliseconds: 200)
      #expect(linkedURLs(in: try textCell("a-missing", in: screen)).isEmpty)
    }

    // MARK: Attachments

    @Test("A message's attachments sit where SwiftUI's row puts them, as tall as that row")
    func attachmentsMatchSwiftUI() throws {
      let environment = textCellEnvironment()
      let attached = [Self.attachment]
      let prompt = try shownMatchingSwiftUI(
        textCellRow(Row(id: "u-att", role: .user, text: "With a file", attachments: attached)),
        environment)
      // They lead the bubble, above the text.
      let strip = try #require(prompt.accessoryViews.first)
      let text = try #require(prompt.runs.first?.view)
      let bubble = try #require(prompt.subviews.first { $0 is TranscriptTableBubbleView })
      #expect(strip.frame.maxY + Theme.Spacing.small <= text.frame.minY + 0.5)
      #expect(bubble.frame.contains(strip.frame) && bubble.frame.contains(text.frame))
      // Attachments alone, or behind upload markers only, fill the bubble with no text.
      for alone in [
        Row(id: "u-only", role: .user, attachments: attached),
        Row(id: "u-upload", role: .user, text: "[Attached: /tmp/notes.txt]", attachments: attached),
      ] {
        let cell = try shownMatchingSwiftUI(textCellRow(alone), environment)
        #expect(cell.runs.isEmpty && cell.accessoryViews.count == 1, "\(alone.id)")
      }
      // An answer's follow its text.
      let answer = try shownMatchingSwiftUI(
        textCellRow(
          Row(
            id: "a-att", role: .assistant, text: "Here it is.", attachments: attached,
            responseId: "r1")), environment)
      let answerText = try #require(answer.runs.first?.view)
      let answerStrip = try #require(answer.accessoryViews.first)
      #expect(answerText.frame.maxY + Theme.Spacing.small <= answerStrip.frame.minY + 0.5)
    }

    @Test("An attachment chip in a text cell opens through the host")
    func attachmentOpens() async throws {
      var opened: [String] = []
      var actions = ConversationActions()
      actions.openAttachment = { opened.append($0.id) }
      let screen = try await textTableScreen(
        [Row(id: "u-att", role: .user, text: "With a file", attachments: [Self.attachment])],
        actions: actions)
      defer { screen.close() }
      let cell = try textCell("u-att", in: screen)
      let strip = try #require(cell.accessoryViews.first)
      let button = try #require(
        strip.subviews.compactMap { $0 as? TranscriptAttachmentButton }.first)
      #expect(
        button.title == "notes.txt" && button.accessibilityLabel() == Self.attachment.cardLabel)
      try screen.click(strip)
      #expect(opened == ["f1"])
    }

    // MARK: Mentions

    @Test("A prompt's mentions are chips above its text, as tall as SwiftUI's row")
    func mentionsMatchSwiftUI() throws {
      let environment = textCellEnvironment()
      let mentioned = "[Attached: src/app.swift]\n[Attached: docs/]\nWhat do these do?"
      let cell = try shownMatchingSwiftUI(
        textCellRow(Row(id: "u-mention", role: .user, text: mentioned)), environment)
      let chips = try #require(cell.accessoryViews.first)
      #expect(
        chips.accessory
          == .mentions([
            UserPrompt.Mention(path: "src/app.swift", isFolder: false),
            UserPrompt.Mention(path: "docs", isFolder: true),
          ]))
      let text = try #require(cell.runs.first?.view)
      #expect(chips.frame.maxY + Theme.Spacing.small <= text.frame.minY + 0.5)
      #expect(cell.message?.markdown == "What do these do?", "the markers leave the text")
      // Mentions alone, and after attachments.
      let alone = try shownMatchingSwiftUI(
        textCellRow(Row(id: "u-mention-only", role: .user, text: "[Attached: src/app.swift]")),
        environment)
      #expect(alone.runs.isEmpty && alone.accessoryViews.count == 1)
      let both = try shownMatchingSwiftUI(
        textCellRow(
          Row(
            id: "u-mention-file", role: .user, text: mentioned, attachments: [Self.attachment])),
        environment)
      #expect(both.accessoryViews.count == 2)
      #expect(both.accessoryViews.first?.accessory == .attachments([Self.attachment]))
    }

    // MARK: Collapsed prompts

    private static let longPrompt = String(repeating: "A long prompt line. ", count: 700)

    @Test("A long prompt starts collapsed with Show full prompt, as tall as SwiftUI's row")
    func collapsedPromptMatchesSwiftUI() throws {
      let environment = textCellEnvironment()
      let prompt = textCellRow(Row(id: "u-long", role: .user, text: Self.longPrompt))
      let cell = try shownMatchingSwiftUI(prompt, environment)
      #expect(cell.message?.promptFold == .collapsed)
      #expect(cell.message?.markdown.hasSuffix("\u{2026}") == true)
      #expect(
        cell.accessoryViews.last?.accessory
          == .promptToggle(title: UserPrompt.expandTitle(Self.longPrompt), collapses: false))
      // Shown whole, it says Collapse prompt and measures as it shows.
      let folds = TranscriptTableFolds()
      folds.setExpanded(true, for: "u-long")
      let style = textCellStyle(environment)
      let expanded = TranscriptTableTextCell(style: style, folds: folds)
      expanded.show(prompt, version: 0, width: textCellWidth)
      #expect(expanded.message?.promptFold == .expanded)
      #expect(expanded.message?.markdown == Self.longPrompt)
      #expect(
        expanded.accessoryViews.last?.accessory
          == .promptToggle(title: UserPrompt.collapseTitle, collapses: true))
      #expect(expanded.idealHeight > cell.idealHeight)
      let message = try #require(expanded.message)
      #expect(try farRowHeight(message, style) == expanded.idealHeight)
    }

    @Test("Show full prompt expands the prompt in its text cell, and Collapse folds it again")
    func collapsedPromptToggles() async throws {
      let screen = try await textTableScreen([
        Row(id: "u-long", role: .user, text: Self.longPrompt)
      ])
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: "u-long"))
      let collapsed = try textCell("u-long", in: screen)
      let collapsedHeight = collapsed.idealHeight
      let expand = try #require(collapsed.accessoryViews.last)
      #expect(
        expand is TranscriptTablePromptToggle
          && expand.accessibilityIdentifier() == "user-prompt-show-more")
      try scrollToShow(expand, in: screen)
      try await letTasksRun(screen)
      try screen.click(expand)
      #expect(
        try await waitUntil(screen) {
          try textCell("u-long", in: screen).message?.promptFold == .expanded
        })
      #expect(controller.folds.isExpanded("u-long", isLive: false), "the choice outlasts the cell")
      let expanded = try textCell("u-long", in: screen)
      #expect(expanded.idealHeight > collapsedHeight)
      #expect(
        try await waitUntil(screen) { controller.model.height(at: index) == expanded.idealHeight })
      let collapse = try #require(expanded.accessoryViews.last)
      #expect(
        collapse.accessory == .promptToggle(title: UserPrompt.collapseTitle, collapses: true))
      #expect(
        collapse is TranscriptTablePromptToggle
          && collapse.accessibilityLabel() == UserPrompt.collapseTitle)
      try scrollToShow(collapse, in: screen)
      try await letTasksRun(screen)
      try screen.click(collapse)
      #expect(
        try await waitUntil(screen) {
          try textCell("u-long", in: screen).message?.promptFold == .collapsed
        })
      #expect(
        try await waitUntil(screen) { controller.model.height(at: index) == collapsedHeight })
    }

    // MARK: Interrupted

    // MARK: Content this app can't show

    private static let unshown = Activity(
      kind: .unknown, title: "Audio",
      details: [DetailSection(id: "d", title: "Raw", text: "Inner text")])

    @Test("Content this app can't show is SwiftUI's quiet line, as tall as its row, and opens")
    func unsupportedContent() async throws {
      let environment = textCellEnvironment()
      let answerRow = Row(id: "a-unshown", role: .assistant, text: "Hi", activity: Self.unshown)
      let answer = try shownMatchingSwiftUI(textCellRow(answerRow), environment)
      #expect(answer.accessoryViews.map(\.accessory) == [.unsupported(Self.unshown)])
      // In a prompt's bubble, after its text; a prompt of that alone has no text.
      let prompt = try shownMatchingSwiftUI(
        textCellRow(Row(id: "u-unshown", role: .user, text: "Hi", activity: Self.unshown)),
        environment)
      let line = try #require(prompt.accessoryViews.last)
      let text = try #require(prompt.runs.first?.view)
      #expect(text.frame.maxY + Theme.Spacing.small <= line.frame.minY + 0.5)
      let alone = try shownMatchingSwiftUI(
        textCellRow(Row(id: "u-unshown-only", role: .user, activity: Self.unshown)), environment)
      #expect(alone.runs.isEmpty)
      // Its line opens to the safe text in the cell, which grows to show it.
      let screen = try await textTableScreen([answerRow])
      defer { screen.close() }
      let cell = try textCell("a-unshown", in: screen)
      let closedHeight = cell.idealHeight
      let shown = try #require(cell.accessoryViews.first)
      #expect(try screen.shownText(under: shown).contains("Audio \u{00B7} not shown in this app"))
      try screen.click(shown)
      #expect(
        try await waitUntil(screen) { try screen.shownText(under: shown).contains("Inner text") })
      #expect(try await waitUntil(screen) { cell.idealHeight > closedHeight })
      // The table lays the row out at its new height, the part at its new size.
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: "a-unshown"))
      #expect(
        try await waitUntil(screen) { controller.model.height(at: index) == cell.idealHeight })
      #expect(shown.frame.size == shown.intrinsicContentSize)
    }
  }

  extension TranscriptTableTextCellGapsTests {
    @Test("An interrupted message says so where SwiftUI's row does, as tall as that row")
    func interruptedMatchesSwiftUI() async throws {
      let environment = textCellEnvironment()
      let promptRow = Row(id: "u-cut", role: .user, text: "Cut off", interrupted: true)
      let answerRow = Row(
        id: "a-cut", role: .assistant, text: "Cut off too", responseId: "r1", interrupted: true)
      // Under a prompt's bubble, at its trailing edge.
      let prompt = try shownMatchingSwiftUI(textCellRow(promptRow), environment)
      let line = try #require(prompt.accessoryViews.last)
      #expect(line.accessory == .interrupted)
      let bubble = try #require(prompt.subviews.first { $0 is TranscriptTableBubbleView })
      #expect(abs(line.frame.minY - (bubble.frame.maxY + Theme.Spacing.extraSmall)) < 0.5)
      #expect(abs(line.frame.maxX - bubble.frame.maxX) < 0.5)
      // Under an answer's text, after its attachments.
      var attached = answerRow
      attached.attachments = [Self.attachment]
      let answer = try shownMatchingSwiftUI(textCellRow(attached), environment)
      #expect(
        answer.accessoryViews.map(\.accessory) == [.attachments([Self.attachment]), .interrupted])
      // Both read as SwiftUI's line does.
      let screen = try await textTableScreen([promptRow, answerRow])
      defer { screen.close() }
      for id in ["u-cut", "a-cut"] {
        let cell = try textCell(id, in: screen)
        let shown = try #require(cell.accessoryViews.last as? TranscriptTableStatusLabel)
        #expect(shown.label.stringValue == "Interrupted" && !shown.label.isHidden)
        #expect(shown.accessibilityIdentifier() == "message-interrupted-\(id)")
        #expect(
          shown.accessibilityRole() == .staticText && shown.accessibilityLabel() == "Interrupted")
      }
    }

    @Test(
      "A reused status updates the delivery text and identifier, then yields to a hosted attachment"
    )
    func nativeDeliveryAndReuse() throws {
      let environment = textCellEnvironment()
      let style = textCellStyle(environment)
      var row = Row(id: "retry", role: .user, text: "Waiting", startupDelivery: .unconfirmed)
      let cell = try shownMatchingSwiftUI(textCellRow(row), environment)
      let label = try #require(cell.accessoryViews.last as? TranscriptTableStatusLabel)
      #expect(label.accessibilityIdentifier() == "message-undelivered-retry")
      #expect(label.label.stringValue == "Delivery unconfirmed")
      row.id = "missed"
      row.startupDelivery = .notDelivered
      cell.show(textCellRow(row), version: 1, width: textCellWidth)
      #expect(cell.accessoryViews.last === label)
      #expect(label.accessibilityIdentifier() == "message-undelivered-missed")
      #expect(
        label.label.stringValue == "Not delivered"
          && label.accessibilityLabel() == label.label.stringValue)
      let message = try #require(cell.message)
      #expect(cell.idealHeight == hostedRowHeight(textCellRow(row), environment))
      #expect(try farRowHeight(message, style) == cell.idealHeight)
      row.startupDelivery = nil
      var image = Self.attachment
      image.kind = .image
      row.attachments = [image]
      cell.show(textCellRow(row), version: 2, width: textCellWidth)
      #expect(cell.accessoryViews.first is TranscriptTableAccessoryView)
      #expect(!cell.subviews.contains(label))
    }

    @Test("Wrapping, larger text and right-to-left accessories keep their adaptive layout")
    func adaptiveAccessories() {
      let standard = textCellStyle(textCellEnvironment())
      let enlarged = textCellStyle(textCellEnvironment { $0.dynamicTypeSize = .accessibility1 })
      let rtl = textCellStyle(textCellEnvironment { $0.layoutDirection = .rightToLeft })
      for accessory: TranscriptTableAccessory in [
        .promptToggle(title: "Show full prompt", collapses: false), .interrupted,
        .startupDelivery(.unconfirmed),
      ] {
        #expect(TranscriptTableAccessoryRenderer(accessory, style: standard, width: 1) == .hosted)
        for style in [enlarged, rtl] {
          #expect(
            TranscriptTableAccessoryRenderer(accessory, style: style, width: textCellWidth)
              == .hosted)
        }
      }
    }
  }

  // MARK: Question replies

  extension TranscriptTableTextCellGapsTests {
    @Test("A reply to an agent's questions is one run: small secondary questions over answers")
    func questionReplyMatchesSwiftUI() throws {
      let environment = textCellEnvironment()
      let cell = try shownMatchingSwiftUI(
        textCellRow(Fixture.questionReply("u-reply")), environment)
      let message = try #require(cell.message)
      // One run and nothing beside it, which iPhone and iPad text rows draw too.
      #expect(message.entries.count == 1 && message.runs.count == 1)
      #expect(cell.accessoryViews.isEmpty)
      #expect(message.promptFold == nil)
      let text = try #require(cell.runs.first?.document).text
      #expect(text.string == "\u{21AA} Re: Color?\nBlue\nLarge")
      func font(at location: Int) -> NSFont? {
        // Nothing reads the effective range back.
        unsafe text.attribute(.font, at: location, effectiveRange: nil) as? NSFont
      }
      let style = textCellStyle(environment)
      let quote = try #require(font(at: 0))
      let blue = try #require(text.string.range(of: "Blue"))
      let answer = try #require(font(at: NSRange(blue, in: text.string).location))
      #expect(quote.pointSize == style.ramp.questionQuote)
      #expect(quote.pointSize < answer.pointSize)
      let palette = try #require(style.style.map(MessageTextPalette.init))
      let color = unsafe text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
      #expect(color == palette.secondary)
      // A prewarm parses the message's text again and gets the run's blocks.
      let run = try #require(message.runs.first)
      #expect(MarkdownParser.parse(message.markdown) == run.blocks)
    }
  }
#endif
