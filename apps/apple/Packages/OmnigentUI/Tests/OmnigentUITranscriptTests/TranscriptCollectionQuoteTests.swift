#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptCollectionTextInputTests {
    @Test("Native iPhone text handles span messages and preserve their exact selection")
    func selectAcrossMessages() async throws {
      try await verifyPicker(sideChat: false, useSystemActions: false)
    }

    @Test(
      "System Copy, Reply and Ask act on the cross-message selection",
      .enabled(
        if: Bundle.main.bundleURL.pathExtension == "app",
        "UIKit supplies the system pasteboard and completes modal dismissals in an app host."),
      arguments: [false, true])
    func systemSelectionActions(sideChat: Bool) async throws {
      try await verifyPicker(sideChat: sideChat, useSystemActions: true)
    }

    private func verifyPicker(sideChat: Bool, useSystemActions: Bool) async throws {
      let conversation = quoteConversation()
      let log = HostLog()
      var actions = ConversationActions()
      actions.replyWithSelection = { log.add("reply " + $0) }
      if sideChat { actions.askInSideChat = { log.add("ask " + $0) } }
      let screen = try await collectionScreen(conversation, actions: actions)
      defer { screen.window.close() }
      let sheet = try await openSelectedWord(in: screen, requirePresentation: useSystemActions)
      let text = sheet.textView
      #expect(!text.isEditable && text.isSelectable && text.isFirstResponder)
      let total = try #require(text.text)
      #expect(total == "Shown first line\n\nrepeat 👋 repeat\n\nSecond paragraph.")
      #expect(text.selectedRange == (try range(of: "repeat", in: total)))
      let toolbar = try #require(sheet.toolbarItems)
      UIControl().sendAction(try #require(toolbar.first?.primaryAction))
      UIControl().sendAction(try #require(toolbar.last?.primaryAction))
      let extended = try #require(text.text)
      #expect(extended.hasPrefix("Earlier message\n\n") && extended.hasSuffix("\n\nLater message"))
      #expect(text.selectedRange == (try range(of: "repeat", in: extended)))
      let selected = "line\n\nrepeat 👋 repeat\n\nSecond"
      let through = try range(of: selected, in: extended)
      try #require(through.location != NSNotFound)
      text.selectedRange = through
      let handles = try #require(text.selectedTextRange)
      let rectangles = text.selectionRects(for: handles)
      #expect(rectangles.contains { $0.containsStart } && rectangles.contains { $0.containsEnd })
      #expect(Set(rectangles.map { $0.rect.midY.rounded() }).count >= 3)
      #expect(text.text(in: handles) == selected)
      let offered = try #require(
        sheet.textView(text, editMenuForTextIn: through, suggestedActions: []))
      #expect(menuTitles(offered.children).contains("Ask in Side Chat") == sideChat)
      let send = try #require(
        action(named: sideChat ? "Ask in Side Chat" : "Reply", in: offered.children))
      guard useSystemActions else { return }
      text.copy(nil)
      #expect(UIPasteboard.general.string == selected)
      UIControl().sendAction(send)
      await waitForTransition(in: screen) { !log.entries.isEmpty }
      #expect(log.entries == [(sideChat ? "ask " : "reply ") + selected])
    }

    private func waitForTransition(in screen: CollectionScreen, until ready: () -> Bool) async {
      let deadline = ContinuousClock.now + .seconds(3)
      repeat {
        await screen.settle(.milliseconds(20))
      } while !ready() && ContinuousClock.now < deadline
    }

    private func openSelectedWord(in screen: CollectionScreen, requirePresentation: Bool)
      async throws -> TranscriptQuotePicker
    {
      let row = try #require(
        screen.window.views(TranscriptCollectionTextView.self).first { $0.shown?.id == "selected" })
      let run = try #require(row.runView)
      run.beginSelecting(at: CGPoint(x: 20, y: run.raster.topInset + 8))
      let live = try #require(run.live)
      let initial = try range(of: "repeat", in: live.text)
      live.selectedRange = initial
      let menu = try #require(run.textView(live, editMenuForTextIn: initial, suggestedActions: []))
      let open = try #require(action(named: TranscriptQuotePicker.actionTitle, in: menu.children))
      #expect(
        row.messageAccessibilityActions().contains { $0.name == TranscriptQuotePicker.actionTitle })
      UIControl().sendAction(open)
      await waitForTransition(in: screen) {
        guard let sheet = screen.controller.quoteSheet else { return false }
        return !sheet.isBeingPresented && sheet.transitionCoordinator == nil
      }
      let sheet = try #require(
        screen.controller.quoteSheet?.topViewController as? TranscriptQuotePicker)
      let presented = try #require(sheet.navigationController)
      #expect(screen.window.controller.presentedViewController === presented)
      if requirePresentation { try #require(presented.viewIfLoaded?.window != nil) }
      if presented.viewIfLoaded?.window == nil {
        // The logic-test runner records the presentation without attaching its view to the window.
        presented.beginAppearanceTransition(true, animated: false)
        presented.view.frame = screen.window.window.bounds
        screen.window.window.addSubview(presented.view)
        presented.view.layoutIfNeeded()
        presented.endAppearanceTransition()
      }
      return sheet
    }

    @Test("Opening another conversation dismisses the selected text and invalidates its actions")
    func changingConversation() async throws {
      let conversation = quoteConversation()
      let log = HostLog()
      var actions = ConversationActions()
      actions.replyWithSelection = { log.add($0) }
      let screen = try await collectionScreen(conversation, actions: actions)
      defer { screen.window.close() }
      let row = try #require(
        screen.window.views(TranscriptCollectionTextView.self).first { $0.shown?.id == "selected" })
      let accessible = try #require(
        row.messageAccessibilityActions().first { $0.name == TranscriptQuotePicker.actionTitle })
      try #require(accessible.actionHandler?(accessible) == true)
      await screen.settle(.milliseconds(400))
      let sheet = try #require(
        screen.controller.quoteSheet?.topViewController as? TranscriptQuotePicker)
      let stale = try #require(sheet.reply)
      conversation.state.header = SessionHeader(id: "different", title: "Another conversation")
      conversation.state.revision += 1
      await screen.settle()
      #expect(screen.controller.quoteSheet == nil)
      stale("Earlier conversation")
      #expect(log.entries.isEmpty)
      #expect(screen.list.panGestureRecognizer.isEnabled)
    }

    private func range(of substring: String, in text: String) throws -> NSRange {
      NSRange(try #require(text.range(of: substring, options: .backwards)), in: text)
    }

    private func quoteConversation() -> LiveConversation {
      let folded = Row(
        id: "folded", role: .user, text: "Shown first line\nHidden text", originSessionId: "peer")
      return LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header,
          rows: [
            TranscriptFixture.user("early", "Earlier message"), folded,
            TranscriptFixture.user("selected", "repeat 👋 repeat"),
            TranscriptFixture.answer("paragraph", "Second **paragraph**."),
            TranscriptFixture.user("late", "Later message"),
          ]))
    }

    private func action(named title: String, in elements: [UIMenuElement]) -> UIAction? {
      for item in elements {
        if let action = item as? UIAction, action.title == title { return action }
        if let menu = item as? UIMenu, let child = action(named: title, in: menu.children) {
          return child
        }
      }
      return nil
    }
  }
#endif
