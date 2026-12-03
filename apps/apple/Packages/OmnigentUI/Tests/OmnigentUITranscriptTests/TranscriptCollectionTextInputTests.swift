#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// A text row's input on iPhone and iPad: selection and its edit menu, the context menu off
  /// the text, links, VoiceOver and a code block's controls.
  @Suite("Transcript collection text row input", .serialized)
  @MainActor
  struct TranscriptCollectionTextInputTests {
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
      let frame = try #require(view.frames?.mentions)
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
      #expect(style.message(for: textRow(folded), version: 0) == nil)
    }

    @Test("Wrapped references stay in the bubble at accessibility sizes in a right-to-left window")
    func wrappedReferences() throws {
      let style = textRowStyle {
        $0.dynamicTypeSize = .accessibility2
        $0.layoutDirection = .rightToLeft
      }
      let row = TranscriptFixture.user(
        "references",
        "[Attached: Sources/Chapter.swift]\n[Attached: Tests/Chapter.swift]\nInspect these.")
      let (view, window) = try shownTextRow(row, style: style)
      defer { window.close() }
      view.show(textRow(row), version: 0, width: 240)
      let frames = try #require(view.frames)
      let paths = try #require(frames.mentions)
      let chips = try #require(frames.chips)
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
        values.openURL = OpenURLAction { url in
          opened.append(url)
          return .handled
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
      let style = textRowStyle { values in
        values.accessibilityEnabled = true
        values.openURL = OpenURLAction {
          opened.append($0)
          return .handled
        }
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
      try await exerciseDiagramControls(window)
      let area = try #require(run.raster.links.first)
      run.tap(at: CGPoint(x: area.rect.midX, y: area.rect.midY + run.raster.topInset))
      #expect(opened.map(\.lastPathComponent) == ["a"])
      run.beginSelecting(at: CGPoint(x: 8, y: run.raster.topInset + 3))
      #expect(run.live != nil)

      let next = TranscriptFixture.answer(
        "more-figures", "[Another](https://example.com/b)" + diagram)
      view.show(textRow(next), version: 0, width: textRowWidth)
      #expect(view.figures === figures)
      #expect(run.live == nil)
      let replacement = try #require(view.runView)
      let elements = (replacement.accessibilityElements ?? []).compactMap {
        $0 as? MessageTextRunElement
      }
      let link = try #require(elements.first { $0.accessibilityTraits.contains(.link) })
      #expect(link.accessibilityActivate())
      #expect(opened.map(\.lastPathComponent) == ["a", "b"])
      view.show(
        textRow(TranscriptFixture.answer("plain", "Finished.")), version: 0, width: textRowWidth)
      #expect(view.figures == nil)
      #expect(figures.superview == nil)
    }

    private func exerciseDiagramControls(_ window: InProcessWindow) async throws {
      let deadline = ContinuousClock.now + .seconds(8)
      while !window.shows("Show Code"), ContinuousClock.now < deadline {
        await window.settle()
      }
      #expect(window.labels.first == "Read this.")
      #expect(window.shows("View Full Size"))
      #expect(window.shows("Copy code"))
      try await window.activate("Show Code")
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
#endif
