#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptCollectionTextTests {
    @Test("The latest answer prewarms rich text even when the action bar needs live layout")
    func prewarmLatestAnswer() throws {
      let style = textRowStyle()
      let actions = MessageDecoration(showsActions: true)
      let code = textRow(
        TranscriptFixture.answer("code", "```swift\nlet size = 5\n```"), decoration: actions)
      let prose = textRow(TranscriptFixture.answer("prose", "Ready"), decoration: actions)
      let block = try #require(style.message(for: code, version: 1))
      let editable = try #require(style.message(for: prose, version: 1))
      #expect(!block.usesDrawingHeight)
      #expect(style.canPrewarm(block, width: textRowWidth))
      #expect(editable.usesProseEditor)
      #expect(!style.canPrewarm(editable, width: textRowWidth))
    }

    @Test("Files arriving as an answer settles stay below the selection and above the status")
    func answerFileCards() throws {
      var opened: [String] = []
      let style = textRowStyle {
        $0.layoutDirection = .rightToLeft
        $0.conversationActions.openAttachment = { opened.append($0.title) }
      }
      let cell = TranscriptCollectionTextView(style: style)
      var row = TranscriptFixture.answer("output", "Collected **notes**.")
      row.isStreaming = true
      cell.show(textRow(row), version: 0, width: textRowWidth)
      let editor = try #require(cell.prose?.textView)
      let selection = NSRange(location: 0, length: 4)
      editor.selectedRange = selection
      row.isStreaming = false
      row.interrupted = true
      row.attachments = [Attachment(id: "note", kind: .file, title: "Notes", reference: "note")]
      let pinned = MessageDecoration(showsActions: true)
      cell.show(textRow(row, decoration: pinned), version: 1, width: textRowWidth)
      let cards = try #require(cell.fileCards)
      let file = try #require(cards.accessibilityElements?.first as? TranscriptCollectionFileCard)
      let status = try #require(cell.messageStatus)
      #expect(cell.prose?.textView === editor && editor.selectedRange == selection)
      #expect(cards.frame.minY == editor.frame.maxY + Theme.Spacing.small)
      #expect(cards.frame.maxX == editor.frame.maxX)
      #expect(status.frame.minY == cards.frame.maxY + Theme.Spacing.small)
      #expect(cell.prose?.accessibilityElements?[1] as? UIView === cards)
      #expect(cards.menu(at: file.center)?.children.first?.title == "Copy Reference")
      file.sendActions(for: .primaryActionTriggered)
      #expect(opened == ["Notes"])
      editor.selectedRange = NSRange(location: 0, length: 0)
      row.interrupted = false
      let decoration = MessageDecoration(workedFor: 2)
      cell.show(textRow(row, decoration: decoration), version: 2, width: textRowWidth)
      let message = try #require(cell.message)
      let frames = try #require(cell.frames)
      #expect(cell.prose == nil && cell.fileCards === cards)
      #expect(cards.frame.minY == frames.run.maxY + Theme.Spacing.small)
      #expect(cards.frame.maxX == frames.run.maxX)
      #expect(cell.workedLabel?.frame.minY == cards.frame.maxY + Theme.Spacing.small)
      #expect(cell.accessibilityElements?[1] as? UIView === cards)
      #expect(style.measuredHeight(of: message, width: textRowWidth) == frames.height)
      row.attachments = []
      cell.show(textRow(row), version: 3, width: textRowWidth)
      #expect(cell.fileCards == nil && !file.isEnabled)
    }

    @Test(
      "Streaming prose retains the selection, links, and TextKit view across edits and settlement",
      arguments: [393.0, 1024.0])
    func streamingEdits(width: Double) throws {
      let style = textRowStyle {
        $0.layoutWidth = width > 600 ? .regular : .compact
        $0.dynamicTypeSize = .large
      }
      let cell = TranscriptCollectionTextView(style: style)
      let stem = "# Heading\n\nFind [this](https://example.org).\n\n"
      var row = TranscriptFixture.answer("live", stem + "Start")
      row.isStreaming = true
      cell.show(textRow(row), version: 0, width: width)
      let editor = try #require(cell.prose?.textView)
      let selection = NSRange(location: 0, length: 4)
      editor.selectedRange = selection
      let initial = try #require(cell.document)
      let marker = try #require(
        unsafe initial.text.attribute(.messageAccessibility, at: 0, effectiveRange: nil)
          as? MessageAccessibilityMark)
      #expect(editor.accessibilityIdentifier == "message-text-live")
      #expect(
        unsafe editor.attributedText.attribute(
          .accessibilityTextHeadingLevel, at: 0, effectiveRange: nil) as? Int == 1)
      #expect(initial.links.first?.url.absoluteString == "https://example.org")
      row.text += " grows."
      cell.show(textRow(row), version: 1, width: width)
      let grown = try #require(cell.document)
      #expect(
        unsafe grown.text.attribute(.messageAccessibility, at: 0, effectiveRange: nil)
          as? MessageAccessibilityMark === marker)
      #expect(editor.selectedRange == selection)
      #expect(initial.text.string.hasSuffix("Start"))
      #expect(editor.text.hasSuffix("Start grows."))
      #expect(editor.copiedText == "Head")
      try checkReadingSize(of: cell, row: row, width: width, style: style)
      #expect(editor.selectedRange == selection)
      row.text = "**No**"
      cell.show(textRow(row), version: 2, width: width)
      #expect(editor.text == "No")
      #expect(editor.copiedText == "No")
      #expect(editor.selectedRange == NSRange(location: 0, length: 2))
      row.isStreaming = false
      cell.show(
        textRow(row, decoration: MessageDecoration(showsActions: true)), version: 3, width: width)
      #expect(cell.prose?.textView === editor)
      #expect(editor.selectedRange == NSRange(location: 0, length: 2))
      #expect(cell.document?.endsOpen == false)
      #expect(style.drawnNow == 0)
    }

    private func checkReadingSize(
      of cell: TranscriptCollectionTextView, row: Row, width: CGFloat,
      style: TranscriptCollectionTextStyle
    ) throws {
      let editor = try #require(cell.prose?.textView)
      let before = editor.frame.height
      var values = try #require(style.environment.values)
      values.dynamicTypeSize = .init(.accessibilityLarge)
      style.environment.values = values
      style.refresh()
      cell.show(textRow(row), version: 1, width: width)
      let largerTraits = UITraitCollection(preferredContentSizeCategory: .accessibilityLarge)
      let scalesText =
        UIFontMetrics(forTextStyle: .body).scaledValue(
          for: 100, compatibleWith: largerTraits) > 100
      if scalesText {
        #expect(editor.frame.height > before)
      } else {
        #expect(editor.frame.height == before)
      }
    }

    @Test(
      "A streaming status reuses its native glyph, adapts to reading settings and gives way to actions"
    )
    func nativeResponding() async throws {
      let style = textRowStyle { $0.dynamicTypeSize = .large }
      var row = TranscriptFixture.answer("answer", "")
      row.isStreaming = true
      let (cell, window) = try shownTextRow(row, style: style)
      defer { window.close() }
      let status = try #require(
        cell.prose?.subviews.compactMap { $0 as? TranscriptRespondingView }.first)
      let glyph = try #require(status.subviews.first { $0 is LoopingLayerHost })
      #expect(glyph.frame.size == TypingIndicator.size)
      #expect(status.accessibilityLabel == "Preparing a reply")
      #expect(cell.document == nil && cell.prose?.textView.isHidden == true)
      #expect(status.frame.minY == 0 && status.frame.height > 0)
      #expect(menuTitles(cell.messageMenu()).contains("Copy Message ID"))
      row.text = "First"
      cell.show(textRow(row), version: 1, width: textRowWidth)
      #expect(cell.prose?.textView.isHidden == false && cell.prose?.textView.text == "First")
      let label = try #require(status.subviews.compactMap { $0 as? UILabel }.first)
      #expect(glyph.frame.size == LiveIndicator.size)
      let originalHeight = status.frame.height
      let originalSize = label.font.pointSize
      #expect(status.isAccessibilityElement && status.accessibilityLabel == "Responding")
      #expect(glyph.frame.minX < label.frame.minX)
      row.text += " words"
      cell.show(textRow(row), version: 2, width: textRowWidth)
      #expect(status.superview === cell.prose && glyph.superview === status)

      var values = try #require(style.environment.values)
      values.dynamicTypeSize = .init(.accessibilityLarge)
      values.layoutDirection = .rightToLeft
      style.environment.values = values
      style.refresh()
      cell.show(textRow(row), version: 2, width: textRowWidth)
      await window.settle(.milliseconds(50))
      let largerTraits = UITraitCollection(preferredContentSizeCategory: .accessibilityLarge)
      let expectedSize = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: largerTraits)
        .pointSize
      #expect(label.font.pointSize == expectedSize)
      if expectedSize > originalSize {
        #expect(status.frame.height > originalHeight)
      } else {
        #expect(status.frame.height == originalHeight)
      }
      #expect(glyph.frame.minX > label.frame.minX)

      row.isStreaming = false
      cell.show(
        textRow(row, decoration: .init(showsActions: true)), version: 3, width: textRowWidth)
      #expect(status.superview == nil)
      #expect(cell.prose?.subviews.contains { $0 is TranscriptCollectionAnswerFooter } == true)
    }

    @Test("Settled prose exposes the message actions and updates them for the next answer")
    func settledFooterActions() async throws {
      var forked: [String] = []
      var confirmation: String?
      let presenter = CopyConfirmationPresenter()
      presenter.confirm = { confirmation = $0 }
      let style = textRowStyle {
        $0.conversationActions = ConversationActions(
          forkFrom: { forked.append($0.id) },
          messageURL: { URL(string: "https://example.org/messages/\($0.id)") })
        $0.copyWithConfirmation = CopyAction(presenter: presenter)
      }
      let first = TranscriptFixture.answer("first", "A [link](https://example.org).")
      let decoration = MessageDecoration(timestamp: Date(), showsActions: true, workedFor: 6)
      let (cell, window) = try shownTextRow(first, decoration: decoration, style: style)
      defer { window.close() }
      let prose = try #require(cell.prose)
      let footer = try #require(
        prose.subviews.compactMap { $0 as? TranscriptCollectionAnswerFooter }.first)
      let elements = try #require(footer.accessibilityElements as? [UIView])
      let buttons = elements.compactMap { $0 as? UIButton }
      #expect(buttons.map(\.accessibilityLabel) == ["Copy", "Fork from here", "Copy link"])
      let copy = try #require(buttons.first)
      let fork = try #require(buttons.first { $0.accessibilityIdentifier == "message-fork-first" })
      let link = try #require(buttons.last)
      let selection = NSRange(location: 0, length: 1)
      prose.textView.selectedRange = selection
      fork.sendActions(for: .primaryActionTriggered)
      #expect(forked == [first.id])
      link.sendActions(for: .primaryActionTriggered)
      #expect(confirmation == "Link copied")
      #expect(UIPasteboard.general.string == "https://example.org/messages/first")
      copy.sendActions(for: .primaryActionTriggered)
      #expect(UIPasteboard.general.string == first.text)
      #expect(copy.accessibilityLabel == "Copied")
      #expect(prose.textView.selectedRange == selection)
      #expect(cell.document?.links.first?.url.absoluteString == "https://example.org")
      let next = TranscriptFixture.answer("next", "Next")
      cell.show(textRow(next, decoration: decoration), version: 0, width: textRowWidth)
      #expect(footer.superview === prose && cell.prose === prose)
      #expect(copy.accessibilityLabel == "Copy")
      #expect(copy.accessibilityIdentifier == "message-copy-next")
      fork.sendActions(for: .primaryActionTriggered)
      #expect(forked == [first.id, next.id])

      var values = try #require(style.environment.values)
      values.conversationActions = ConversationActions()
      values.conversationActions.forkUnavailableReason = "Unavailable here"
      style.environment.values = values
      await window.settle(.milliseconds(50))
      #expect(!fork.isEnabled && fork.accessibilityHint == "Unavailable here")
      #expect(link.superview == nil)
    }

    @Test(
      "The settled answer's actions wrap in a narrow split and mirror in reading order",
      arguments: [false, true])
    func settledFooterTargets(rtl: Bool) throws {
      let style = textRowStyle {
        $0.layoutDirection = rtl ? .rightToLeft : .leftToRight
        $0.dynamicTypeSize = .init(.accessibilityLarge)
        $0.conversationActions = ConversationActions(
          forkFrom: { _ in }, messageURL: { _ in URL(string: "https://example.org") })
      }
      let row = TranscriptFixture.answer("answer")
      let decoration = MessageDecoration(timestamp: Date(), showsActions: true, workedFor: 8)
      let cell = TranscriptCollectionTextView(style: style)
      cell.show(textRow(row, decoration: decoration), version: 0, width: 190)
      let footer = try #require(
        cell.prose?.subviews.compactMap { $0 as? TranscriptCollectionAnswerFooter }.first)
      let elements = try #require(footer.accessibilityElements as? [UIView])
      let buttons = elements.compactMap { $0 as? UIButton }
      #expect(elements.first?.accessibilityIdentifier == "worked-for")
      #expect(elements.compactMap { ($0 as? UILabel)?.text }.first == "Worked for 8s")
      #expect(elements.last is UILabel)
      #expect(buttons.count == 3)
      for button in buttons {
        #expect(button.bounds.width >= 44 && button.bounds.height >= 44)
        #expect(footer.bounds.contains(button.frame))
        let center = CGPoint(x: button.frame.midX, y: button.frame.midY)
        #expect(footer.hitTest(center, with: nil) === button)
      }
      for (first, second) in zip(elements, elements.dropFirst()) {
        #expect(!first.frame.intersects(second.frame))
      }
      let first = try #require(buttons.first)
      #expect(rtl ? first.frame.maxX == footer.bounds.maxX : first.frame.minX == 0)
    }

    @Test("Reusing a live answer for another message clears selection")
    func streamingReuse() throws {
      let width = textRowWidth
      let style = textRowStyle()
      let cell = TranscriptCollectionTextView(style: style)
      var first = TranscriptFixture.answer("first", "Selected")
      first.isStreaming = true
      cell.show(textRow(first), version: 0, width: width)
      let editor = try #require(cell.prose?.textView)
      editor.selectedRange = NSRange(location: 0, length: 4)
      var another = TranscriptFixture.answer("another", "Fresh")
      another.isStreaming = true
      cell.show(textRow(another), version: 0, width: width)
      #expect(cell.prose?.textView.selectedRange.length == 0)
      #expect(cell.prose?.textView.text == "Fresh")
    }

    @Test(
      "A realized streaming row switches renderer as its content changes, keeping its measured height"
    )
    func streamingCollectionTransitions() async throws {
      let conversation = collectionSession()
      let id = "a-last"
      let dataIndex = try #require(conversation.state.rows.firstIndex { $0.id == id })
      conversation.state.rows[dataIndex].isStreaming = true
      conversation.state.rows[dataIndex].text = ""
      let (window, controller) = try await screen(conversation)
      defer { window.close() }
      let index = try #require(controller.model.index(of: id))
      let table = "A table\n\n| A | B |\n|---|---|\n| x | y |"
      for (text, showsEditor) in [
        ("", false), ("A **live** reply", true),
        (table, false),
        ("A [link](https://example.org) again.", true),
      ] {
        conversation.state.rows[dataIndex].text = text
        conversation.state.revision += 1
        await window.settle(.milliseconds(200))
        let host = try #require(controller.realizedHost(at: index))
        let editor = (host as? TranscriptCollectionTextView)?.prose?.textView
        #expect((editor?.isHidden == false) == showsEditor)
        let height = try #require(controller.model.heights.measurement(of: id)?.height)
        #expect(abs(host.idealHeight(at: controller.model.width) - height) < 1)
      }
      conversation.state.rows[dataIndex].text = table
      conversation.state.rows[dataIndex].isStreaming = false
      conversation.state.revision += 1
      await window.settle(.milliseconds(200))
      let row = try #require(controller.realizedHost(at: index) as? TranscriptCollectionTextView)
      let toolbar = try #require(row.runView?.chromeViews.values.first as? MessageTextTableControls)
      #expect(toolbar.buttons[.expand] != nil)
      let footer = try #require(row.actionFooter)
      let items = try #require(footer.accessibilityElements as? [UIView])
      #expect(items.contains { $0.accessibilityIdentifier == "message-copy-a-last" })
      #expect(controller.model.height(at: index) == row.idealHeight(at: controller.model.width))
      #expect(row.message?.usesDrawingHeight == false)
    }
  }

  extension TranscriptCollectionTextTests {
    @Test("A completed code reply retains its controls and selection when the next turn starts")
    func latestCodeReply() throws {
      var forks: [String] = []
      let style = textRowStyle {
        $0.conversationActions.forkFrom = { forks.append($0.id) }
      }
      let answer = TranscriptFixture.answer("code", "Run this.\n\n```swift\nlet value = 1\n```")
      let decoration = MessageDecoration(timestamp: Date(), showsActions: true, workedFor: 3)
      let (view, window) = try shownTextRow(answer, decoration: decoration, style: style)
      defer { window.close() }
      let run = try #require(view.runView)
      let controls = try #require(run.chromeViews.values.first as? MessageTextCodeControls)
      #expect(controls.code == "let value = 1")
      let footer = try #require(view.actionFooter)
      let height = view.idealHeight(at: textRowWidth)
      #expect(view.accessibilityElements?.last as? UIView === footer)
      #expect(footer.frame.minY == run.frame.maxY + Theme.Spacing.small)
      #expect(height == ceil(footer.frame.maxY + Theme.Spacing.row))
      #expect(view.workedLabel == nil)
      let items = try #require(footer.accessibilityElements as? [UIView])
      #expect(items.first?.accessibilityIdentifier == "worked-for")
      let fork = try #require(
        items.first { $0.accessibilityIdentifier == "message-fork-code" } as? UIButton)
      fork.sendActions(for: .primaryActionTriggered)
      #expect(forks == [answer.id])
      run.beginSelecting(at: CGPoint(x: 10, y: run.raster.topInset + 8))
      let selection = try #require(run.live)
      selection.selectedRange = NSRange(location: 0, length: 3)
      view.show(textRow(answer, decoration: .init(workedFor: 3)), version: 1, width: textRowWidth)
      #expect(view.runView === run && run.live === selection)
      #expect(selection.copiedText == "Run")
      #expect(view.actionFooter == nil && footer.superview == nil)
      #expect(view.workedLabel?.text == "Worked for 3s")
      #expect(view.idealHeight(at: textRowWidth) < height)
      let message = try #require(view.message)
      #expect(
        style.measuredHeight(of: message, width: textRowWidth) == view.idealHeight(at: textRowWidth)
      )
    }
  }
#endif
