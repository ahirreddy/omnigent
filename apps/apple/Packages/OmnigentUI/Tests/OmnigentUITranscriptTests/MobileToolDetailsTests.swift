#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Expanded mobile tool details", .serialized)
  @MainActor
  struct MobileToolDetailsTests {
    private let path = "Sources/Example.swift"

    private func toolScreen(_ session: LiveConversation, actions: ConversationActions = .init())
      async throws -> CollectionScreen
    {
      let regular = UIDevice.current.userInterfaceIdiom == .pad
      return try await collectionScreen(
        session, actions: actions, size: CGSize(width: regular ? 720 : 390, height: 800),
        layoutWidth: regular ? .regular : .compact)
    }

    private func call() -> Row {
      TranscriptFixture.toolCall(
        "read", title: "Read", summary: path,
        details: [
          DetailSection(
            id: "arguments", title: "Arguments",
            text: #"{"path":"Sources/Example.swift","options":{"format":"source"}}"#, isCode: true),
          DetailSection(id: "note", title: "Note", text: "First note", isCode: false),
        ])
    }

    @Test func keepsSelectionAndCopiesTheLatestRawText() async throws {
      let session = collectionSession(turns: 0)
      session.state.rows = [
        call(), TranscriptFixture.toolResult("result", callID: "read", output: "First result"),
      ]
      let screen = try await toolScreen(session)
      defer { screen.window.close() }
      let row = try #require(screen.window.views(TranscriptCollectionShellView.self).first)
      row.header.toggle.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      let panel = try #require(screen.window.views(MobileToolDetails.self).first)
      let picker = try #require(
        screen.window.views(UISegmentedControl.self).first { $0.isDescendant(of: panel) })
      let text = try #require(screen.window.views(UITextView.self).first { $0.text == path })
      #expect(picker.accessibilityLabel == "Tool call view")
      #expect(picker.titleForSegment(at: 0) == "Fields" && picker.titleForSegment(at: 1) == "Raw")
      #expect(text.isSelectable && !text.isEditable)
      text.selectedRange = NSRange(location: 0, length: 7)
      session.state.rows[1] = TranscriptFixture.toolResult(
        "result", callID: "read", output: "Updated result")
      session.state.revision += 1
      await screen.settle()
      #expect(screen.window.views(UITextView.self).contains { $0.text == "Updated result" })
      #expect(text.window != nil && text.selectedRange == NSRange(location: 0, length: 7))
      picker.selectedSegmentIndex = 1
      picker.sendActions(for: .valueChanged)
      await screen.settle()
      let copy = try #require(
        screen.window.views(UIButton.self).first { $0.accessibilityLabel == "Copy Note" })
      let originalClipboard = UIPasteboard.general.items
      defer { UIPasteboard.general.items = originalClipboard }
      #expect(copy.accessibilityActivate())
      #expect(UIPasteboard.general.string == "First note")
      var updated = call()
      updated.activity?.details[1].text = "Replacement 🛠"
      session.state.rows[0] = updated
      session.state.revision += 1
      await screen.settle()
      #expect(copy.window != nil && copy.accessibilityLabel == "Copy Note")
      copy.sendActions(for: .primaryActionTriggered)
      #expect(UIPasteboard.general.string == "Replacement 🛠")
      row.header.toggle.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(panel.window == nil)
      row.header.toggle.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(panel.window != nil && picker.selectedSegmentIndex == 1)
      picker.selectedSegmentIndex = 0
      picker.sendActions(for: .valueChanged)
      await screen.settle()
      #expect(text.window != nil && text.selectedRange == NSRange(location: 0, length: 7))
    }

    @Test func codeActionsUseTheRawResultAndReportTheCurrentWrapPreference() async throws {
      let defaults = UserDefaults.standard
      let saved = defaults.object(forKey: codeBlockWordWrapKey)
      defaults.set(true, forKey: codeBlockWordWrapKey)
      defer { defaults.set(saved, forKey: codeBlockWordWrapKey) }
      let session = collectionSession(turns: 0)
      let source =
        "🐈" + String(repeating: " long line", count: 90) + "\r\n"
        + String(repeating: "output\r\n", count: 40)
      session.state.rows = [
        call(), TranscriptFixture.toolResult("result", callID: "read", output: source),
      ]
      let screen = try await toolScreen(session)
      defer { screen.window.close() }
      try await screen.window.activate("tool-toggle-read")
      let block = try #require(screen.window.views(MobileBoundedCodeBlock.Panel.self).first)
      let buttons = try #require(
        screen.window.views(MessageTextCodeControls.self).first { $0.isDescendant(of: block) })
      #expect(block.text.text == source && block.text.isSelectable)
      #expect(buttons.wrapButton.accessibilityTraits.contains(.selected))
      block.text.selectedRange = NSRange(location: 0, length: 2)
      #expect(block.text.becomeFirstResponder())
      let clipboard = UIPasteboard.general.items
      defer { UIPasteboard.general.items = clipboard }
      #expect(
        UIApplication.shared.sendAction(
          #selector(UIResponder.copy(_:)), to: nil, from: nil, for: nil))
      #expect(UIPasteboard.general.string == "🐈")
      buttons.wrapButton.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(!defaults.bool(forKey: codeBlockWordWrapKey))
      #expect(!buttons.wrapButton.accessibilityTraits.contains(.selected))
      #expect(block.sideways.contentSize.width > block.sideways.bounds.width)
      #expect(block.text.selectedRange == NSRange(location: 0, length: 2))
      buttons.copyButton.sendActions(for: .primaryActionTriggered)
      #expect(UIPasteboard.general.string == source)
    }

    @Test func attachedFilesKeepTheirOrderAndActionsAcrossUpdatesAndPages() async throws {
      let session = collectionSession(turns: 0)
      var input = call()
      let report = Attachment(
        id: "report", kind: .file, title: "Results.pdf", reference: "files/results")
      let draft = Attachment(id: "input", kind: .file, title: "Input.txt", reference: "files/input")
      let embedded = Attachment(id: "video", kind: .video, title: "Recording", isEmbedded: true)
      input.attachments = [draft]
      var output = TranscriptFixture.toolResult("result", callID: "read", output: "Two files")
      output.attachments = [report, embedded]
      session.state.rows = [input, output]
      var opened: [OmnigentUIComponents.Attachment] = []
      var actions = ConversationActions()
      actions.openAttachment = { opened.append($0) }
      let screen = try await toolScreen(session, actions: actions)
      defer { screen.window.close() }
      try await screen.window.activate("tool-toggle-read")
      let strip = try #require(screen.window.views(TranscriptCollectionFileCards.self).first)
      let cards = try #require(strip.accessibilityElements as? [TranscriptCollectionFileCard])
      #expect(cards.compactMap(\.file) == [draft, report, embedded])
      let reportCard = try #require(cards.first { $0.file == report })
      try await screen.window.activate("attachment-report")
      #expect(opened == [report])
      #expect(!cards[2].accessibilityActivate() && !cards[2].isEnabled)
      try checkCopy(in: strip, card: reportCard, embedded: cards[2], reference: "files/results")
      let text = try #require(screen.window.views(UITextView.self).first { $0.text == path })
      text.selectedRange = NSRange(location: 0, length: 7)
      output.attachments[0].reference = "files/revised"
      output.attachments.reverse()
      session.state.rows[1] = output
      session.state.revision += 1
      await screen.settle()
      let reordered = try #require(strip.accessibilityElements as? [TranscriptCollectionFileCard])
      #expect(reordered.last === reportCard)
      #expect(text.selectedRange == NSRange(location: 0, length: 7))
      try await screen.window.activate("attachment-report")
      #expect(opened.last?.reference == "files/revised")
      let picker = try #require(screen.window.views(UISegmentedControl.self).first)
      picker.selectedSegmentIndex = 1
      picker.sendActions(for: .valueChanged)
      await screen.settle()
      #expect(reportCard.isDescendant(of: strip) && strip.window != nil)
      try checkCopy(in: strip, card: reportCard, embedded: cards[2], reference: "files/revised")
      output.attachments = []
      session.state.rows[1] = output
      session.state.revision += 1
      await screen.settle()
      #expect(!reportCard.accessibilityActivate() && reportCard.file == nil)
    }

    private func checkCopy(
      in strip: TranscriptCollectionFileCards, card: TranscriptCollectionFileCard,
      embedded: TranscriptCollectionFileCard, reference: String
    ) throws {
      let interaction = try #require(
        strip.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
      let owner = try #require(interaction.delegate)
      #expect(
        owner.contextMenuInteraction(interaction, configurationForMenuAtLocation: card.center)
          != nil)
      #expect(
        owner.contextMenuInteraction(interaction, configurationForMenuAtLocation: embedded.center)
          == nil)
      #expect(card.accessibilityCustomActions?.first?.name == "Copy Reference")
      let command = try #require(strip.menu(at: card.center)?.children.first as? UIAction)
      #expect(command.title == "Copy Reference")
      let saved = UIPasteboard.general.items
      defer { UIPasteboard.general.items = saved }
      let sender = UIControl()
      sender.addAction(command, for: .primaryActionTriggered)
      sender.sendActions(for: .primaryActionTriggered)
      #expect(UIPasteboard.general.string == reference)
    }

  }

  extension MobileToolDetailsTests {
    @Test func anEditKeepsItsSelectedPatchAndCopiesTheCurrentSource() async throws {
      let session = collectionSession(turns: 0)
      func edit(_ replacement: String) -> Row {
        TranscriptFixture.toolCall(
          "edit", title: "Edit",
          details: [
            .init(
              id: "arguments", title: "Arguments",
              text:
                #"{"file_path":"Sources/Example.swift","old_string":"before","new_string":"\#(replacement)"}"#,
              isCode: true)
          ])
      }
      session.state.rows = [
        edit("after"), TranscriptFixture.toolResult("result", callID: "edit", output: "Applied"),
      ]
      let screen = try await toolScreen(session)
      defer { screen.window.close() }
      try await screen.window.activate("tool-toggle-edit")
      let panel = try #require(screen.window.views(MobileToolDiffPanel.self).first)
      let text = try #require(
        screen.window.views(UITextView.self).first { $0.isDescendant(of: panel) })
      let patch = try #require(text.text)
      #expect(patch.contains("-before\n+after"))
      let substring = try #require(patch.range(of: "-before"))
      let range = NSRange(substring, in: patch)
      text.selectedRange = range
      session.state.rows[1] = TranscriptFixture.toolResult(
        "result", callID: "edit", output: "Saved")
      session.state.revision += 1
      await screen.settle()
      #expect(text.window != nil && text.selectedRange == range)
      let visiblePickers = screen.window.views(UISegmentedControl.self).filter { !$0.isHidden }
      #expect(visiblePickers.isEmpty)
      let clipboard = UIPasteboard.general.items
      defer { UIPasteboard.general.items = clipboard }
      try await screen.window.activate("copy-diff")
      #expect(UIPasteboard.general.string == patch)
      session.state.rows[0] = edit("revised")
      session.state.revision += 1
      await screen.settle()
      #expect(text.text.contains("+revised") && text.selectedRange == range)
      try await screen.window.activate("copy-diff")
      #expect(UIPasteboard.general.string == text.text)
    }

    @Test func changedResultsShowTheNativeDiffAndKeepRichImages() async throws {
      let session = collectionSession(turns: 0)
      var result = TranscriptFixture.toolResult("result", callID: "read")
      session.state.rows = [call(), result]
      let screen = try await toolScreen(session)
      defer { screen.window.close() }
      let row = try #require(screen.window.views(TranscriptCollectionShellView.self).first)
      row.header.toggle.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(screen.window.views(MobileToolDetails.self).count == 1)
      result = TranscriptFixture.toolResult(
        "result", callID: "read", output: "@@ -1 +1 @@\n-old\n+new")
      session.state.rows[1] = result
      session.state.revision += 1
      await screen.settle()
      let preview = try #require(screen.window.views(MobileToolDiffPanel.self).first)
      #expect(preview.isDescendant(of: row))
      #expect(!row.subviews.contains { $0 is any UIContentView })
      let patch = try #require(
        screen.window.views(UITextView.self).first { $0.isDescendant(of: preview) })
      #expect(patch.text == "@@ -1 +1 @@\n-old\n+new")
      patch.selectedRange = NSRange(location: 3, length: 2)
      let picker = try #require(screen.window.views(UISegmentedControl.self).first)
      picker.selectedSegmentIndex = 1
      picker.sendActions(for: .valueChanged)
      await screen.settle()
      #expect(screen.window.views(MobileToolDiffPanel.self).count == 2)
      #expect(patch.window != nil && patch.selectedRange == NSRange(location: 3, length: 2))
      result = TranscriptFixture.toolResult("result", callID: "read")
      result.attachments = [
        Attachment(id: "photo", kind: .image, title: "Photo", reference: "files/image")
      ]
      session.state.rows[1] = result
      session.state.revision += 1
      await screen.settle()
      #expect(screen.window.views(MobileToolDetails.self).count == 1)
      #expect(!row.subviews.contains { $0 is any UIContentView })
      #expect(screen.window.shows("attachment-photo"))
      result.attachments = []
      session.state.rows[1] = result
      session.state.revision += 1
      await screen.settle()
      #expect(screen.window.views(MobileToolDetails.self).count == 1)
    }
  }
#endif
