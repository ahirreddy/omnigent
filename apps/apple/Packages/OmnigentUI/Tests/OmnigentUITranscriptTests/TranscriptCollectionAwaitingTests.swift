#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite("Queued UIKit prompts", .serialized)
  struct TranscriptCollectionAwaitingTests {
    @Test("A queued follow-up loses its caption and actions when read")
    func settles() async throws {
      var edited: [String] = []
      var actions = ConversationActions()
      actions.editSentMessage = { edited.append($0.id) }
      var row = TranscriptFixture.user("follow-up", "Check the tests too.")
      row.awaitingAgentSince = Date()
      let session = collectionSession(turns: 0)
      session.state.rows = [row]
      let screen = try await collectionScreen(session, actions: actions)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: row.id))
      let cell = try #require(controller.realizedHost(at: index) as? TranscriptCollectionTextView)
      let footer = try #require(cell.actionFooter)
      let height = controller.model.height(at: index)
      #expect(cell.idealHeight(at: controller.model.width) == height)
      #expect(footer.frame.minY > cell.bubbleView.frame.maxY)
      #expect(footer.frame.maxY == cell.frames?.content.maxY)
      #expect(abs(cell.bubbleView.alpha - 0.7) < 0.001)
      #expect(cell.runView?.alpha == cell.bubbleView.alpha)
      let elements = try #require(footer.accessibilityElements as? [UIView])
      #expect(elements.first?.accessibilityIdentifier == "awaiting-agent-follow-up")
      let buttons = elements.compactMap { $0 as? UIButton }
      #expect(buttons.map(\.accessibilityLabel) == ["Copy", "Edit and resend"])
      buttons.last?.sendActions(for: .primaryActionTriggered)
      #expect(edited == [row.id])
      session.state.rows[0].awaitingAgentSince = nil
      session.state.revision += 1
      await screen.settle()
      let settled = try #require(
        controller.realizedHost(at: index) as? TranscriptCollectionTextView)
      #expect(controller.model.height(at: index) < height)
      #expect(settled.actionFooter == nil)
      #expect(settled.bubbleView.alpha == 1 && settled.runView?.alpha == 1)
    }

    @Observable fileprivate final class Queue {
      var actions: [String: PendingSubmission] = [:]
    }

    @Test("The conversation forwards a late queue receipt to a visible prompt")
    func confirmedInPlace() async throws {
      let queue = Queue()
      var row = TranscriptFixture.user("pending", "Check the tests.")
      row.awaitingAgentSince = Date()
      let session = collectionSession(turns: 0)
      session.state.rows = [row]
      var actions = ConversationActions()
      actions.pendingSubmission = { queue.actions[$0] }
      let screen = try await collectionScreen(session, actions: actions)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: row.id))
      let cell = try #require(controller.realizedHost(at: index) as? TranscriptCollectionTextView)
      let footer = try #require(cell.actionFooter)
      let id = "message-submit-now-pending"
      #expect(!footer.subviews.contains { $0.accessibilityIdentifier == id })
      var submitted = false
      queue.actions[row.id] = PendingSubmission { submitted = true }
      await screen.settle()
      let button = try #require(
        footer.subviews.first { $0.accessibilityIdentifier == id } as? UIButton)
      #expect(footer.frame.maxY <= cell.bounds.maxY && !button.isHidden)
      button.sendActions(for: .primaryActionTriggered)
      #expect(submitted)
    }

    @Test("The waiting caption keeps one live submit button and rejects a stale press")
    func submitNow() async throws {
      let queue = Queue()
      var calls: [String] = []
      var row = TranscriptFixture.user("queued", "Check the tests.")
      row.awaitingAgentSince = Date()
      queue.actions[row.id] = PendingSubmission { calls.append("original") }
      let style = textRowStyle {
        $0.locale = Locale(identifier: "en")
        $0.conversationActions.pendingSubmission = { queue.actions[$0] }
      }
      let (cell, window) = try shownTextRow(row, style: style)
      defer { window.close() }
      cell.show(textRow(row), version: 1, width: 660)
      let footer = try #require(cell.actionFooter)
      let elements = try #require(footer.accessibilityElements as? [UIView])
      let caption = try #require(elements.first as? UILabel)
      let button = try #require(elements.dropFirst().first as? UIButton)
      #expect(caption.accessibilityIdentifier == "awaiting-agent-queued")
      #expect(button.accessibilityIdentifier == "message-submit-now-queued")
      #expect(button.currentTitle == "Submit now" && button.accessibilityLabel == "Submit now")
      #expect(button.frame.minX >= caption.frame.maxX && button.frame.midY == caption.frame.midY)
      #expect(button.bounds.height >= Theme.Control.target)
      queue.actions[row.id] = PendingSubmission(unavailableReason: "Waiting for the terminal") {
        calls.append("disabled")
      }
      button.sendActions(for: .primaryActionTriggered)
      #expect(calls.isEmpty)
      await window.settle()
      #expect(!button.isEnabled)
      #expect(caption.text?.contains("Waiting for the terminal") == true)
      #expect(button.accessibilityHint == "Waiting for the terminal")
      queue.actions[row.id] = PendingSubmission(startsAll: true) { calls.append("all") }
      await window.settle()
      #expect(button.currentTitle == "Submit all now" && button.isEnabled)
      #expect(button.accessibilityHint == nil)
      #expect(caption.text?.contains("Waiting for the terminal") == false)
      #expect(button.accessibilityActivate())
      #expect(calls == ["all"])
      queue.actions[row.id] = nil
      await window.settle()
      #expect(button.superview == nil)
      #expect(!caption.isHidden)
      #expect((footer.accessibilityElements as? [UIView])?.first === caption)
      button.sendActions(for: .primaryActionTriggered)
      #expect(calls == ["all"])
    }

    @Test("A plain queued prompt keeps its trailing edge and honors the message timestamp")
    func timestampAndReuse() throws {
      let style = textRowStyle { $0.layoutDirection = .rightToLeft }
      let cell = TranscriptCollectionTextView(style: style)
      let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
      let decoration = MessageDecoration(timestamp: timestamp)
      var prompt = TranscriptFixture.user("queued", "First")
      prompt.awaitingAgentSince = timestamp.addingTimeInterval(3600)
      cell.show(textRow(prompt, decoration: decoration), version: 0, width: textRowWidth)
      let footer = try #require(cell.actionFooter)
      let bubble = cell.bubbleView.frame
      #expect(bubble.minX == footer.frame.minX)
      let stamp = try #require(footer.accessibilityElements?.last as? UILabel)
      #expect(stamp.text == MessageTimestamp.format(timestamp, now: Date()))
      prompt.awaitingAgentSince = nil
      cell.show(textRow(prompt, decoration: decoration), version: 1, width: textRowWidth)
      #expect(cell.bubbleView.frame == bubble)
      #expect(footer.superview == nil)
      prompt.originSessionId = "other"
      prompt.awaitingAgentSince = timestamp
      #expect(style.message(for: textRow(prompt), version: 2) == nil)
    }

    @Test(
      "Queued file mentions and wrapping actions follow reading order", arguments: [false, true])
    func layout(rtl: Bool) throws {
      let style = textRowStyle {
        $0.layoutDirection = rtl ? .rightToLeft : .leftToRight
        $0.dynamicTypeSize = .init(.accessibilityLarge)
        $0.conversationActions.pendingSubmission = { _ in PendingSubmission(startsAll: true) {} }
        $0.conversationActions.messageURL = { _ in URL(string: "https://example.org") }
      }
      let sent = Date(timeIntervalSince1970: 1_700_000_000)
      var row = TranscriptFixture.user("files", "[Attached: Tests/]\nCheck this.")
      row.awaitingAgentSince = sent
      let cell = TranscriptCollectionTextView(style: style)
      cell.show(textRow(row), version: 0, width: 240)
      let strip = try #require(cell.mentionChips)
      let footer = try #require(cell.actionFooter)
      #expect(cell.accessibilityElements?.first as? UIView === strip)
      #expect(cell.accessibilityElements?.last as? UIView === footer)
      #expect(abs(strip.alpha - 0.7) < 0.001)
      let parts = try #require(footer.accessibilityElements as? [UIView])
      let caption = try #require(parts.first as? UILabel)
      let submit = try #require(parts.dropFirst().first as? UIButton)
      #expect(submit.frame.minY >= caption.frame.maxY)
      #expect(rtl ? submit.frame.minX == 0 : submit.frame.maxX == footer.bounds.width)
      #expect(submit.frame.height >= Theme.Control.target)
      let timestamp = try #require(parts.last as? UILabel)
      #expect(caption.numberOfLines == 0 && caption.bounds.height > style.captionHeight)
      #expect(caption.textAlignment == (rtl ? .left : .right))
      #expect(timestamp.text == MessageTimestamp.format(sent, now: Date()))
      #expect(rtl ? timestamp.frame.minX == 0 : timestamp.frame.maxX == footer.bounds.width)
      for part in parts { #expect(footer.bounds.contains(part.frame)) }
      for (part, next) in zip(parts, parts.dropFirst()) {
        #expect(!part.frame.intersects(next.frame))
      }
      row.awaitingAgentSince = nil
      cell.show(textRow(row), version: 1, width: 240)
      #expect(footer.superview == nil && cell.mentionChips?.alpha == 1)
      #expect(submit.superview == nil)
      #expect(cell.accessibilityElements?.last as? UIView === cell.runView)
      let message = try #require(cell.message)
      #expect(style.measuredHeight(of: message, width: 240) == cell.idealHeight(at: 240))
    }
  }
#endif
