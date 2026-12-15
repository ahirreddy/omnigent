#if os(iOS)
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptCollectionTextTests {
    @Test("Interrupting a live reply preserves selection and places its status before the actions")
    func interruptedEditor() throws {
      let cell = TranscriptCollectionTextView(style: textRowStyle())
      var answer = TranscriptFixture.answer("partial", "Here is what I found.")
      answer.isStreaming = true
      cell.show(textRow(answer), version: 0, width: textRowWidth)
      let editor = try #require(cell.prose)
      let selection = NSRange(location: 0, length: 4)
      editor.textView.selectedRange = selection
      answer.isStreaming = false
      answer.interrupted = true
      let decoration = MessageDecoration(showsActions: true, workedFor: 3)
      cell.show(textRow(answer, decoration: decoration), version: 1, width: textRowWidth)
      let status = try #require(cell.messageStatus)
      #expect(cell.prose === editor && editor.textView.selectedRange == selection)
      #expect(!editor.subviews.contains { $0 is TranscriptRespondingView })
      #expect(status.accessibilityLabel == "Interrupted")
      #expect(status.accessibilityIdentifier == "message-interrupted-partial")
      #expect(status.frame.minY == editor.textView.frame.maxY + Theme.Spacing.small)
      let actions = try #require(
        editor.accessibilityElements?.last as? TranscriptCollectionAnswerFooter)
      #expect(actions.frame.minY == status.frame.maxY + Theme.Spacing.small)
      #expect(actions.frame.maxY == editor.frame.height)
      #expect(cell.idealHeight(at: textRowWidth) == ceil(editor.frame.height + Theme.Spacing.row))

      answer.interrupted = false
      cell.show(textRow(answer, decoration: decoration), version: 2, width: textRowWidth)
      #expect(status.superview == nil && cell.messageStatus == nil)
      #expect(editor.textView.selectedRange == selection)
      #expect(actions.frame.minY == editor.textView.frame.maxY + Theme.Spacing.small)
    }

    @Test(
      "Historical replies position their interruption above elapsed time in both directions",
      arguments: [false, true])
    func interruptedDrawing(rtl: Bool) throws {
      let style = textRowStyle { $0.layoutDirection = rtl ? .rightToLeft : .leftToRight }
      let cell = TranscriptCollectionTextView(style: style)
      var answer = TranscriptFixture.answer("short", "Partial")
      answer.interrupted = true
      cell.show(
        textRow(answer, decoration: MessageDecoration(workedFor: 6)),
        version: 0, width: textRowWidth)
      let status = try #require(cell.messageStatus)
      let run = try #require(cell.runView)
      let elapsed = try #require(cell.workedLabel)
      #expect(status.frame.minY == run.frame.maxY + Theme.Spacing.small)
      #expect(rtl ? status.frame.maxX == run.frame.maxX : status.frame.minX == run.frame.minX)
      #expect(elapsed.frame.minY == status.frame.maxY + Theme.Spacing.small)
      #expect(cell.accessibilityElements?.last as? UIView === elapsed)
      #expect(cell.idealHeight(at: textRowWidth) == ceil(elapsed.frame.maxY + Theme.Spacing.row))
    }

    @Test(
      "A startup delivery label wraps, updates on reuse and disappears with the status",
      arguments: [false, true])
    func startupStatus(rtl: Bool) throws {
      let style = textRowStyle {
        $0.layoutDirection = rtl ? .rightToLeft : .leftToRight
        $0.dynamicTypeSize = .init(.accessibilityLarge)
      }
      let cell = TranscriptCollectionTextView(style: style)
      let width: CGFloat = 180
      var prompt = TranscriptFixture.user("first", "Hi")
      prompt.startupDelivery = .unconfirmed
      cell.show(textRow(prompt), version: 0, width: width)
      let status = try #require(cell.messageStatus)
      let bubble = cell.bubbleView.frame
      #expect(status.accessibilityLabel == "Delivery unconfirmed")
      #expect(status.accessibilityIdentifier == "message-undelivered-first")
      #expect(status.frame.minY == bubble.maxY + Theme.Spacing.extraSmall)
      #expect(rtl ? status.frame.minX == bubble.minX : status.frame.maxX == bubble.maxX)
      #expect(status.frame.width <= style.metrics(width: width).columnWidth)
      #expect(cell.idealHeight(at: width) == ceil(status.frame.maxY + Theme.Spacing.row))
      prompt.id = "second"
      prompt.startupDelivery = .notDelivered
      cell.show(textRow(prompt), version: 1, width: width)
      #expect(cell.messageStatus === status && status.accessibilityLabel == "Not delivered")
      #expect(status.accessibilityIdentifier == "message-undelivered-second")
      prompt.startupDelivery = nil
      prompt.interrupted = true
      cell.show(textRow(prompt), version: 2, width: width)
      #expect(status.accessibilityIdentifier == "message-interrupted-second")
      prompt.interrupted = false
      cell.show(textRow(prompt), version: 3, width: width)
      #expect(status.superview == nil && cell.messageStatus == nil)
      #expect(cell.idealHeight(at: width) == ceil(bubble.height + Theme.Spacing.row))
    }
  }
#endif
