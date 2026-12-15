#if os(iOS)
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptCollectionTextTests {
    @Test("Shared prompts reserve the trailing edge for their author", arguments: [false, true])
    func sharedPrompt(mirrored: Bool) throws {
      let style = textRowStyle { $0.layoutDirection = mirrored ? .rightToLeft : .leftToRight }
      let view = TranscriptCollectionTextView(style: style)
      let shared = MessageDecoration(showsAvatar: true)
      var prompt = TranscriptFixture.user("shared", String(repeating: "Test prompt. ", count: 12))
      prompt.author = "Sample Author"
      prompt.attachments = [Attachment(id: "file", kind: .file, title: "Notes", reference: "file")]
      view.show(textRow(prompt, decoration: shared), version: 0, width: textRowWidth)
      let message = try #require(view.message)
      let avatar = try #require(view.avatarView)
      let cards = try #require(view.fileCards)
      let bubble = view.bubbleView.frame
      let metrics = style.metrics(width: textRowWidth)
      let edge = mirrored ? metrics.columnX : metrics.columnX + metrics.columnWidth - 24
      #expect(avatar.frame == CGRect(x: edge, y: 0, width: 24, height: 24))
      let gap = mirrored ? bubble.minX - avatar.frame.maxX : avatar.frame.minX - bubble.maxX
      #expect(abs(gap - Theme.Spacing.small) < 0.5)
      #expect(bubble.contains(cards.frame))
      #expect(avatar.text == "SA" && avatar.accessibilityLabel == prompt.author)
      #expect(view.accessibilityLabel == "Sample Author said")
      #expect(view.accessibilityElements?.last as? UIView === avatar)
      #expect(avatar.accessibilityCustomActions?.isEmpty == false)
      #expect(view.runView?.raster.width == metrics.promptWidth(.compact, besideAvatar: true))
      #expect(!style.canPrewarm(message, width: textRowWidth))
      #expect(style.canPrewarm(message, width: 900))
      #expect(
        style.measuredHeight(of: message, width: textRowWidth) == view.idealHeight(at: textRowWidth)
      )
      prompt.author = "Other Reader"
      prompt.attachments = []
      view.show(textRow(prompt, decoration: shared), version: 1, width: textRowWidth)
      #expect(view.avatarView === avatar && avatar.text == "OR")
      #expect(view.accessibilityElements?.last as? UIView === avatar)
      view.show(textRow(prompt), version: 2, width: textRowWidth)
      #expect(view.avatarView == nil && view.accessibilityElements == nil)
      #expect(view.accessibilityLabel == "You said")
    }

    @Test(
      "Long prompts retain the reader's choice and selection across layout and cell reuse",
      arguments: [false, true])
    func promptFold(shared: Bool) throws {
      let style = textRowStyle { $0.layoutDirection = .rightToLeft }
      let view = TranscriptCollectionTextView(style: style)
      let text = String(repeating: "word ", count: 2_600) + "Last line."
      var row = TranscriptFixture.user("long", "[Attached: Tests/]\n" + text)
      row.author = "Sample Author"
      let prompt = textRow(row, decoration: MessageDecoration(showsAvatar: shared))
      var heights: [CGFloat] = []
      view.sizeChanged = { heights.append($0.idealHeight(at: textRowWidth)) }
      view.show(prompt, version: 0, width: textRowWidth)
      let editor = try #require(view.prose?.textView)
      let button = try #require(view.promptButton)
      let strip = try #require(view.mentionChips)
      let collapsed = view.idealHeight(at: textRowWidth)
      #expect(view.kind == .text(.userMessage))
      #expect(view.accessibilityElements?.first as? UIView === strip)
      let last: UIView = try shared ? #require(view.avatarView) : button
      #expect(view.accessibilityElements?.last as? UIView === last)
      #expect(button.accessibilityIdentifier == "user-prompt-show-more")
      #expect(button.currentTitle == UserPrompt.expandTitle(text))
      #expect(button.contentHorizontalAlignment == .right)
      #expect(button.bounds.height >= Theme.Control.target)
      #expect(view.bubbleView.frame.contains(button.frame))
      #expect(editor.text.hasSuffix("…") && !editor.text.contains("Last line."))
      let selection = NSRange(location: 0, length: 4)
      editor.selectedRange = selection
      button.sendActions(for: .primaryActionTriggered)
      #expect(view.prose?.textView === editor && editor.selectedRange == selection)
      #expect(editor.text.hasSuffix("Last line."))
      #expect(
        button.currentTitle == UserPrompt.collapseTitle && button.accessibilityIdentifier == nil)
      #expect(view.mentionChips === strip)
      #expect(view.accessibilityElements?.last as? UIView === last)
      #expect(heights.count == 1 && heights.first.map { $0 > collapsed } == true)
      #expect(style.drawnNow == 0)
      view.show(textRow(TranscriptFixture.user("plain", "Short.")), version: 0, width: textRowWidth)
      #expect(button.superview == nil && view.promptButton == nil && view.prose == nil)
      #expect(view.avatarView == nil)
      view.show(prompt, version: 0, width: 600)
      #expect(view.prose?.textView.text.hasSuffix("Last line.") == true)
      let next = try #require(view.promptButton)
      next.sendActions(for: .primaryActionTriggered)
      #expect(view.message?.promptFold == .collapsed)
      #expect(next.currentTitle == UserPrompt.expandTitle(text))
    }

    @Test("A rich block after the preview keeps the full prompt's original renderer")
    func richPrompt() {
      let style = textRowStyle()
      let text = String(repeating: "words ", count: 2_100)
      let prompt = TranscriptFixture.user("example", text + "\n\n```swift\nlet value = 3\n```")
      #expect(style.message(for: textRow(prompt), version: 0) == nil)
    }
  }
#endif
