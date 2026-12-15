#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite("UIKit transcript notices", .serialized)
  struct TranscriptCollectionNoticeTests {
    @Test(
      "Expanding a notice measures its selectable body and collapsing it restores the row",
      arguments: [false, true])
    func disclosure(regular: Bool) async throws {
      let session = collectionSession(turns: 0)
      session.state.rows = [
        TranscriptFixture.activityRow(
          .systemNotice, id: "timer", title: "Timer fired", status: "timer_fired",
          details: [DetailSection(id: "body", title: "Details", text: "Check the build")])
      ]
      let screen = try await collectionScreen(
        session, size: CGSize(width: regular ? 834 : 320, height: 760),
        layoutWidth: regular ? .regular : .compact)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: "timer"))
      let notice = try #require(
        controller.realizedHost(at: index) as? TranscriptCollectionNoticeView)
      #expect(notice.accessibilityIdentifier == "system-notice-timer")
      let toggle = try #require(
        screen.window.views(UIButton.self).first {
          $0.accessibilityIdentifier == "system-notice-toggle-timer"
        })
      #expect(toggle.accessibilityLabel == "System: Timer fired")
      #expect(toggle.accessibilityValue == "Collapsed")
      #expect(!notice.subviews.contains { $0 is UITextView })
      let closed = controller.model.height(at: index)
      #expect(toggle.accessibilityActivate())
      await screen.settle()
      #expect(toggle.accessibilityValue == "Expanded")
      #expect(controller.model.height(at: index) > closed)
      let text = try #require(notice.subviews.compactMap { $0 as? UITextView }.first)
      #expect(text.isSelectable && !text.isEditable && text.text == "Check the build")
      #expect(text.textContainer.maximumNumberOfLines == 24)
      text.selectedRange = NSRange(location: 0, length: 5)
      session.state.rows[0].activity?.title = "Timer completed"
      session.state.revision += 1
      await screen.settle()
      #expect(toggle.accessibilityLabel == "System: Timer completed")
      #expect(text.window != nil && text.selectedRange == NSRange(location: 0, length: 5))
      #expect(toggle.accessibilityActivate())
      await screen.settle()
      #expect(text.window == nil)
      #expect(controller.model.height(at: index) == closed)
    }

    @Test("A recycled notice retains its own disclosure and never opens whitespace-only details")
    func reuse() throws {
      let style = textRowStyle {
        $0.layoutDirection = .rightToLeft
        $0.dynamicTypeSize = .init(.accessibilityLarge)
      }
      let view = TranscriptCollectionNoticeView(style: style, disclosures: TranscriptDisclosures())
      func show(_ id: String, body: String) {
        let notice = TranscriptFixture.activityRow(
          .systemNotice, id: id, title: "Notice",
          details: [DetailSection(id: "body", title: "Details", text: body)])
        let entry = SegmentEntry(segment: .item(.activity(notice)), decorations: [:], duration: nil)
        view.show(TranscriptTableRow(.segment(entry)), version: 0, width: 320)
      }
      show("first", body: "Details")
      let toggle = try #require(view.subviews.compactMap { $0 as? UIButton }.first)
      let title = try #require(
        toggle.subviews.compactMap { $0 as? UILabel }.first {
          $0.attributedText?.string == "System: Notice"
        })
      let icons = toggle.subviews.compactMap { $0 as? UIImageView }.filter { $0.image != nil }
      #expect(toggle.frame.width <= style.metrics(width: 320).columnWidth)
      #expect(icons.first.map { $0.frame.minX >= title.frame.maxX } == true)
      #expect(icons.last.map { $0.frame.maxX <= title.frame.minX } == true)
      toggle.sendActions(for: .primaryActionTriggered)
      #expect(toggle.accessibilityValue == "Expanded")
      show("other", body: "  \n  ")
      #expect(!toggle.isEnabled && toggle.accessibilityIdentifier == nil)
      #expect(view.isAccessibilityElement && view.accessibilityLabel == "System: Notice")
      #expect(!view.subviews.contains { $0 is UITextView })
      show("first", body: "Details")
      #expect(toggle.accessibilityValue == "Expanded")
      #expect(view.subviews.compactMap { $0 as? UITextView }.first?.text == "Details")
    }
  }
#endif
