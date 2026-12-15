#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// A text row's input on iPhone and iPad: selection and its edit menu, the context menu off
  /// the text, links, VoiceOver and a code block's controls.
  @Suite("Transcript collection text row input", .serialized)
  @MainActor
  struct TranscriptCollectionTextInputTests {
    @Test(
      "Uploaded files keep their current open and copy actions while their text stays selectable")
    func historicalFileCards() throws {
      var opened: [String] = []
      let style = textRowStyle { values in
        values.conversationActions.openAttachment = { opened.append($0.title) }
      }
      let file = Attachment(
        id: "document", kind: .file, title: "Review notes.txt", reference: "notes/file")
      let embedded = Attachment(id: "recording", kind: .audio, title: "Recording", isEmbedded: true)
      var prompt = TranscriptFixture.user("review", "First **paragraph**.\n\nSecond paragraph.")
      prompt.attachments = [file, embedded]
      let (view, window) = try shownTextRow(prompt, style: style)
      defer { window.close() }
      let strip = try #require(view.fileCards)
      let buttons = try #require(strip.accessibilityElements as? [TranscriptCollectionFileCard])
      let first = try #require(buttons.first)
      let last = try #require(buttons.last)
      #expect(first.isEnabled && !last.isEnabled)
      #expect(first.accessibilityLabel == file.cardLabel)
      #expect(view.accessibilityElements?.first as? UIView === strip)
      #expect(first.accessibilityHint == "Opens a preview")
      #expect(first.accessibilityCustomActions?.first?.name == "Copy Reference")
      #expect(strip.menu(at: first.center)?.children.first?.title == "Copy Reference")
      #expect(strip.menu(at: last.center) == nil)
      first.sendActions(for: .primaryActionTriggered)
      #expect(opened == [file.title])
      let message = try #require(style.message(for: textRow(prompt), version: 0))
      #expect(
        style.measuredHeight(of: message, width: textRowWidth) == view.idealHeight(at: textRowWidth)
      )
      try checkFilePromptText(view, strip: strip, cards: buttons)

      prompt.attachments[0].title = "Revised notes.txt"
      prompt.attachments.reverse()
      view.show(textRow(prompt), version: 1, width: 210)
      let reordered = try #require(strip.accessibilityElements as? [TranscriptCollectionFileCard])
      #expect(reordered.last === first)
      #expect(first.frame.minY >= last.frame.maxY)
      first.sendActions(for: .primaryActionTriggered)
      #expect(opened.last == "Revised notes.txt")
      let bare = TranscriptFixture.user("another", "A plain prompt.")
      view.show(textRow(bare), version: 0, width: textRowWidth)
      #expect(view.fileCards == nil)
      first.sendActions(for: .primaryActionTriggered)
      #expect(opened.count == 2)
      prompt.attachments[0].kind = .image
      view.show(textRow(prompt), version: 2, width: textRowWidth)
      let buttonsAfterReuse = try #require(
        view.fileCards?.accessibilityElements as? [TranscriptCollectionFileCard])
      #expect(buttonsAfterReuse.first?.isEnabled == false)
    }

    @Test("A reader on a historical file prompt stays at the same text when a new turn arrives")
    func attachmentReaderAnchor() async throws {
      let conversation = collectionSession(turns: 20)
      let file = Attachment(
        id: "report", kind: .file, title: "Report.pdf", reference: "files/report")
      let index = try #require(conversation.state.rows.firstIndex { $0.id == "u18" })
      conversation.state.rows[index].attachments = [file]
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      let row = try #require(screen.controller.model.index(of: "u18"))
      await screen.drag(
        to: screen.controller.offsets.top(of: row) - screen.controller.insets.top + 12)
      await screen.restUntilMeasured()
      let anchor = try #require(screen.controller.readingAnchor())
      #expect(anchor.id == "u18")
      let view = try #require(
        screen.controller.realizedHost(at: row) as? TranscriptCollectionTextView)
      #expect(view.fileCards != nil)
      conversation.append(TranscriptFixture.user("new-prompt", "One more change."))
      await screen.settle()
      #expect(screen.isReading(anchor))
    }

    @Test("A referenced prompt keeps path labels and exact selectable text through reuse")
    func mentionedPrompt() throws {
      let style = textRowStyle()
      let text = "First paragraph.\n\nReview the second paragraph."
      let row = TranscriptFixture.user(
        "mention", "[Attached: Sources/Main.swift]\n[Attached: Tests/]\n" + text)
      let (view, window) = try shownTextRow(row, style: style)
      defer { window.close() }
      let paths = try #require(view.mentionChips)
      let run = try #require(view.runView)
      let frame = try #require(view.frames?.strip)
      #expect(paths.accessibilityLabel == "Attached Sources/Main.swift, Tests")
      #expect(view.accessibilityElements?.first as? UIView === paths)
      #expect(view.accessibilityElements?.last as? UIView === run)
      #expect(frame.maxY + Theme.Spacing.small == run.frame.minY)
      let message = try #require(style.message(for: textRow(row), version: 0))
      #expect(
        style.measuredHeight(of: message, width: textRowWidth) == view.idealHeight(at: textRowWidth)
      )
      run.beginSelecting(at: CGPoint(x: 20, y: run.raster.topInset + 8))
      let editor = try #require(run.live)
      editor.selectedRange = NSRange(location: 0, length: editor.attributedText.length)
      #expect(editor.copiedText == "First paragraph.\nReview the second paragraph.")
      let plain = TranscriptFixture.user("reused", "Fresh text")
      view.show(textRow(plain), version: 0, width: textRowWidth)
      #expect(view.mentionChips == nil)
      #expect(view.runView?.live == nil)
      #expect(paths.superview == nil)
      let folded = TranscriptFixture.user(
        "folded", row.text + String(repeating: "word ", count: 3_000))
      let foldedMessage = try #require(style.message(for: textRow(folded), version: 0))
      #expect(foldedMessage.promptFold == .collapsed && foldedMessage.messageAccessory != nil)
    }

    @Test("Wrapped references stay in the bubble at accessibility sizes in a right-to-left window")
    func wrappedReferences() throws {
      let style = textRowStyle {
        $0.dynamicTypeSize = .init(.accessibilityLarge)
        $0.layoutDirection = .rightToLeft
      }
      let row = TranscriptFixture.user(
        "references",
        "[Attached: Sources/Chapter.swift]\n[Attached: Tests/Chapter.swift]\nInspect these.")
      let (view, window) = try shownTextRow(row, style: style)
      defer { window.close() }
      view.show(textRow(row), version: 0, width: 240)
      let frames = try #require(view.frames)
      let paths = try #require(frames.strip)
      let chips = try #require(frames.stripLayout)
      let bubble = try #require(frames.bubble)
      #expect(chips.frames.count == 2)
      #expect(chips.frames[1].minY > chips.frames[0].maxY)
      #expect(paths.maxX == bubble.maxX - Theme.Spacing.large)
      #expect(paths.maxY + Theme.Spacing.small == frames.run.minY)
      var upload = row
      upload.attachments = [Attachment(id: "file", kind: .file, title: "Notes", reference: "file")]
      #expect(style.message(for: textRow(upload), version: 1) == nil)
    }

    @Test("A long press selects the text; the edit menu adds Reply, Ask in side chat and Message")
    func selectionMenu() throws {
      var replied: [String] = []
      let style = textRowStyle { values in
        var actions = ConversationActions()
        actions.replyWithSelection = { replied.append($0) }
        actions.askInSideChat = { _ in }
        values.conversationActions = actions
      }
      let (view, window) = try shownTextRow(
        TranscriptFixture.answer("a-select", "- first item\n- second item"), style: style)
      defer { window.close() }
      let run = try #require(view.runView)
      run.beginSelecting(at: CGPoint(x: 40, y: run.raster.topInset + 10))
      let live = try #require(run.live)
      let whole = NSRange(location: 0, length: live.attributedText.length)
      let menu = try #require(
        run.textView(live, editMenuForTextIn: whole, suggestedActions: []))
      let offered = menuTitles(menu.children)
      #expect(offered.starts(with: ["Reply", "Ask in Side Chat", "Message"]), "\(offered)")
      #expect(offered.contains("Fork from Here\u{2026}") == false)
      #expect(offered.contains("Copy Message ID"))
      // A copy gives the text as the message reads: no list markers, no clear glyphs.
      live.selectedRange = whole
      let copied = live.copiedText
      #expect(copied.contains("first item") && copied.contains("second item"), "\(copied)")
      #expect(!copied.contains("\u{2022}"), "\(copied)")
      #expect(replied.isEmpty)
      run.endSelecting()
      #expect(run.live == nil)
    }

    @Test("A long press off the text opens the message's menu; on the text it selects instead")
    func contextMenu() throws {
      let style = textRowStyle { values in
        var actions = ConversationActions()
        actions.replyWithSelection = { _ in }
        actions.forkFrom = { _ in }
        values.conversationActions = actions
      }
      let (view, window) = try shownTextRow(
        TranscriptFixture.user("u-menu", "A prompt"), style: style)
      defer { window.close() }
      let interaction = try #require(
        view.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
      let frames = try #require(view.frames)
      let onText = CGPoint(x: frames.run.minX + 4, y: frames.run.midY)
      let onBubble = CGPoint(x: frames.run.minX - 8, y: frames.run.midY)
      #expect(view.isOnText(onText))
      #expect(
        view.contextMenuInteraction(interaction, configurationForMenuAtLocation: onText) == nil)
      #expect(
        view.contextMenuInteraction(interaction, configurationForMenuAtLocation: onBubble) != nil)
      let offered = menuTitles(view.messageMenu())
      #expect(offered.starts(with: ["Reply"]), "\(offered)")
      #expect(offered.contains("Copy"))
      #expect(offered.contains("Share"))
      #expect(offered.last == "Copy Message ID")
    }

    @Test("Links open from a tap; VoiceOver reads headings, paragraphs and links with the actions")
    func linksAndVoiceOver() throws {
      var opened: [URL] = []
      let style = textRowStyle { values in
        values.openURL = { url in
          opened.append(url)
        }
        var actions = ConversationActions()
        actions.replyWithSelection = { _ in }
        values.conversationActions = actions
      }
      let (view, window) = try shownTextRow(
        TranscriptFixture.answer("a-links", "## Title\n\nRead [the docs](https://example.com/a)."),
        style: style)
      defer { window.close() }
      let run = try #require(view.runView)
      let area = try #require(run.raster.links.first)
      run.tap(at: CGPoint(x: area.rect.midX, y: area.rect.midY + run.raster.topInset))
      #expect(opened.map(\.absoluteString) == ["https://example.com/a"])
      let elements = (run.accessibilityElements ?? []).compactMap { $0 as? MessageTextRunElement }
      let heading = try #require(elements.first)
      #expect(heading.accessibilityLabel == "Title")
      #expect(heading.accessibilityTraits.contains(.header))
      #expect(heading.accessibilityFrameInContainerSpace.height > 0)
      let link = try #require(elements.first { $0.accessibilityTraits.contains(.link) })
      #expect(link.accessibilityLabel == "the docs")
      #expect(link.accessibilityActivate())
      #expect(opened.count == 2)
      let actions = heading.accessibilityCustomActions?.map(\.name) ?? []
      #expect(actions.contains("Copy"))
      #expect(actions.contains("Reply"))
    }

    @Test("A drawn code header offers Wrap, Download and Copy for the original code")
    func codeControls() throws {
      let style = textRowStyle()
      let (view, window) = try shownTextRow(
        TranscriptFixture.answer("a-code", "Run:\n\n```swift\nlet x = 1\n```"), style: style)
      defer { window.close() }
      let run = try #require(view.runView)
      let controls = try #require(run.chromeViews.values.first as? MessageTextCodeControls)
      let header = try #require(run.raster.chromeFrames.values.first)
      #expect(controls.frame.minY == header.minY + run.raster.topInset)
      #expect(controls.code == "let x = 1")
      #expect(controls.wrapButton.accessibilityLabel == "Wrap code lines")
      #expect(controls.wrapButton.accessibilityTraits.contains(.selected))
      #expect(controls.wrapButton.frame.maxX < controls.downloadButton.frame.minX)
      #expect(controls.downloadButton.accessibilityLabel == "Download code")
      #expect(controls.copyButton.accessibilityLabel == "Copy code")
      // A package test has no application to send a control's actions; the button's runs.
      controls.copyCode()
      #expect(controls.copyButton.accessibilityLabel == "Copied")
      let elements = run.accessibilityElements ?? []
      #expect(elements.contains { ($0 as? UIView) === controls })
    }
  }

  extension TranscriptCollectionTextInputTests {
    @Test(
      "A historical answer keeps its figure below the linked prose and reuses the correct actions")
    func trailingFigures() async throws {
      var opened: [URL] = []
      let relay = TranscriptEnvironmentRelay()
      _ = relay.publish(ConversationActions(openURL: { opened.append($0) }))
      let style = textRowStyle { values in
        values.accessibilityVoiceOverEnabled = true
        values = relay.context(in: values)
      }
      let diagram = "\n\n```mermaid\ngraph TD\n  A --> B\n```"
      let first = TranscriptFixture.answer(
        "figures", "Read [this](https://example.com/a).\n\n$$\nx^2\n$$" + diagram)
      let (view, window) = try shownTextRow(first, style: style)
      defer { window.close() }
      view.sizeChanged = { $0.frame.size.height = $0.idealHeight(at: textRowWidth) }
      await window.settle()
      let figures = try #require(view.figures)
      let run = try #require(view.runView)
      #expect(figures.bounds.height > 0)
      #expect(abs(figures.frame.minY - run.frame.maxY) < 1)
      #expect(view.idealHeight(at: textRowWidth) >= figures.frame.maxY + Theme.Spacing.row)
      try await exerciseDiagramControls(window, environment: style.environment)
      let area = try #require(run.raster.links.first)
      run.tap(at: CGPoint(x: area.rect.midX, y: area.rect.midY + run.raster.topInset))
      #expect(opened.map(\.lastPathComponent) == ["a"])
      run.beginSelecting(at: CGPoint(x: 8, y: run.raster.topInset + 3))
      #expect(run.live != nil)

      let next = TranscriptFixture.answer(
        "more-figures", "[Another](https://example.com/b)" + diagram)
      view.show(
        textRow(next, decoration: .init(showsActions: true)), version: 0, width: textRowWidth)
      #expect(view.figures === figures)
      let footer = try #require(view.actionFooter)
      #expect(footer.frame.minY == figures.frame.maxY + Theme.Spacing.small)
      #expect(view.accessibilityElements?.last as? UIView === footer)
      #expect(run.live == nil)
      let replacement = try #require(view.runView)
      let elements = (replacement.accessibilityElements ?? []).compactMap {
        $0 as? MessageTextRunElement
      }
      let link = try #require(elements.first { $0.accessibilityTraits.contains(.link) })
      #expect(link.accessibilityActivate())
      #expect(opened.map(\.lastPathComponent) == ["a", "b"])
      #expect(relay.publications == 1)
      view.show(
        textRow(TranscriptFixture.answer("plain", "Finished.")), version: 0, width: textRowWidth)
      #expect(view.figures == nil)
      #expect(figures.superview == nil)
    }

    private func exerciseDiagramControls(
      _ window: InProcessWindow, environment: TranscriptTableEnvironment
    ) async throws {
      let deadline = ContinuousClock.now + .seconds(8)
      while !window.shows("Show Code"), ContinuousClock.now < deadline {
        await window.settle()
      }
      #expect(window.labels.first == "Read this.")
      #expect(window.shows("View Full Size"))
      #expect(window.shows("Copy code"))
      try await window.activate("Show Code")
      #expect(window.shows("Show Diagram"))
      let current = try #require(environment.values)
      environment.values = current
      await window.settle()
      #expect(window.shows("Show Diagram"))
      try await window.activate("Show Diagram")
      #expect(window.shows("Show Code"))
      try await window.activate("Copy code")
      #expect(UIPasteboard.general.string == "graph TD\n  A --> B")
      try await window.activate("View Full Size")
      await window.settle(.milliseconds(350))
      let modal = try #require(window.controller.presentedViewController)
      modal.dismiss(animated: false)
      await window.settle()
    }
  }
  extension TranscriptCollectionTextInputTests {
    @Test("File cards wrap within the mirrored bubble at accessibility text sizes")
    func accessibleFileCardFrames() throws {
      let style = textRowStyle {
        $0.dynamicTypeSize = .init(.accessibilityLarge)
        $0.layoutDirection = .rightToLeft
      }
      var prompt = TranscriptFixture.user("audio", "Review the recordings.")
      prompt.attachments = [
        Attachment(
          id: "recording", kind: .audio, title: "Edited recording", reference: "files/edited"),
        Attachment(
          id: "original", kind: .audio, title: "Original recording", reference: "files/original"),
      ]
      let (view, window) = try shownTextRow(prompt, style: style)
      defer { window.close() }
      let strip = try #require(view.fileCards)
      let cards = try #require(strip.accessibilityElements as? [TranscriptCollectionFileCard])
      let first = try #require(cards.first)
      let last = try #require(cards.last)
      #expect(first.frame.minY < last.frame.minY)
      #expect(first.frame.maxX == strip.bounds.maxX && last.frame.maxX == strip.bounds.maxX)
      #expect(cards.allSatisfy { strip.bounds.contains($0.frame) })
      #expect(cards.compactMap(\.accessibilityLabel) == prompt.attachments.map(\.cardLabel))
    }
  }

  @MainActor
  private func checkFilePromptText(
    _ view: TranscriptCollectionTextView, strip: UIView, cards: [TranscriptCollectionFileCard]
  ) throws {
    let run = try #require(view.runView)
    run.beginSelecting(at: CGPoint(x: 20, y: run.raster.topInset + 8))
    let editor = try #require(run.live)
    editor.selectedRange = NSRange(location: 0, length: editor.attributedText.length)
    #expect(editor.copiedText == "First paragraph.\nSecond paragraph.")
    let strong = "First ".utf16.count
    let font = try #require(
      unsafe editor.attributedText.attribute(.font, at: strong, effectiveRange: nil) as? UIFont)
    #expect(font.fontDescriptor.symbolicTraits.contains(.traitBold))
    let frames = try #require(view.frames)
    let bubble = try #require(frames.bubble)
    #expect(bubble.contains(frames.run) && bubble.contains(strip.frame))
    #expect(run.raster.size.usedWidth <= frames.run.width)
    #expect(cards.allSatisfy { strip.bounds.contains($0.frame) })
    run.endSelecting()
  }

#endif
