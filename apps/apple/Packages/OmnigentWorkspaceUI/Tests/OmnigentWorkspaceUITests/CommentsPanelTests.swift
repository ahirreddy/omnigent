#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentWorkspaceUI
  import Testing

  /// Comments panel: Open/Sent tabs, Address All, resolve/reopen/edit/delete, and composer flows.
  @MainActor
  @Suite("File comments panel", .serialized)
  struct CommentsPanelTests {
    private func hosted(
      _ review: FileReviewContext, selected: String? = nil, close: @escaping () -> Void = {}
    ) -> OffscreenWindow<NSView> {
      var selection = selected
      let binding = NativeValue(get: { selection }, set: { selection = $0 })
      return OffscreenWindow(
        FileCommentsPanel(review: review, selectedID: binding, close: close).makeView(),
        width: 340, height: 520)
    }

    private static let open = ReviewFixtures.comment("open-one")
    private static let sent = ReviewFixtures.comment(
      "sent-one", body: "Already sent", isOpen: false)

    private func buttons(_ screen: OffscreenWindow<NSView>) -> [NSButton] {
      screen.appKitButtons.filter {
        $0.accessibilityIdentifier() != "workspace.comments.addressAll"
      }
    }

    @Test("Open and Sent tabs filter comments, and linked sent comments select Sent with Copy Link")
    func tabsAndLinkedComment() async throws {
      let screen = hosted(ReviewFixtures.context(comments: [Self.open, Self.sent]))
      defer { screen.close() }
      let openText = try shownString(screen)
      #expect(openText.contains("Check this") && !openText.contains("Already sent"))
      try screen.clickSegment(1, of: try #require(screen.segmentedPickers.first))
      #expect(await settle(screen) { buttons(screen).count == 3 })
      #expect(try shownString(screen).contains("Already sent"))

      var readOnly = ReviewFixtures.context(comments: [Self.open, Self.sent], canComment: false)
      readOnly.commentLink = {
        URL(string: "https://example.com/c/session?file=notes.md&comment=" + $0)
      }
      let linked = hosted(readOnly, selected: Self.sent.id)
      defer { linked.close() }
      #expect(await settle(linked) { linked.segmentedPickers.first?.selectedSegment == 1 })
      try linked.click(try #require(buttons(linked).last))
      #expect(
        SystemSideEffects.pasteboard.string(forType: .string)
          == readOnly.commentLink?(Self.sent.id)?.absoluteString)
    }

    @Test("Address All sends open comments and Resolve, Delete, and Reopen dispatch updates")
    func commentActions() async throws {
      let spy = ReviewSpy()
      let screen = hosted(ReviewFixtures.context(comments: [Self.open], spy: spy))
      defer { screen.close() }
      let addressAll = try #require(
        screen.appKitButtons.first {
          $0.accessibilityIdentifier() == "workspace.comments.addressAll"
        })
      try screen.click(addressAll)
      #expect(await settle(screen) { spy.sentAll == 1 })

      let actions = buttons(screen)
      try #require(actions.count == 4)
      try screen.click(actions[2])
      #expect(
        await settle(screen) {
          spy.updates == [CommentUpdate(id: "open-one", body: nil, open: false)]
        })
      try screen.click(try #require(actions.last))
      #expect(await settle(screen) { spy.deleted == ["open-one"] })

      let foreignSpy = ReviewSpy()
      let foreign = ReviewFixtures.comment("theirs", isOpen: false, canModify: false)
      let foreignScreen = hosted(ReviewFixtures.context(comments: [foreign], spy: foreignSpy))
      defer { foreignScreen.close() }
      try foreignScreen.clickSegment(1, of: try #require(foreignScreen.segmentedPickers.first))
      await flush(foreignScreen)
      #expect(buttons(foreignScreen).count == 2)
      try foreignScreen.click(buttons(foreignScreen)[1])
      #expect(
        await settle(foreignScreen) {
          foreignSpy.updates == [CommentUpdate(id: "theirs", body: nil, open: true)]
        })
    }

    @Test("editing a comment saves trimmed text and restores card actions")
    func edit() async throws {
      let spy = ReviewSpy()
      let screen = hosted(ReviewFixtures.context(comments: [Self.open], spy: spy))
      defer { screen.close() }
      try screen.click(buttons(screen)[1])
      await flush(screen)
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
      try screen.click(field)
      try screen.type(" please  ")
      await flush(screen)
      let save = try #require(buttons(screen).first { $0.title == "Save" })
      try screen.click(save)
      #expect(await settle(screen) { spy.updates.count == 1 && buttons(screen).count == 4 })
      #expect(spy.updates.first?.body?.hasSuffix("please") == true)
    }
  }

  // MARK: - Composer

  @MainActor
  @Suite("Comment composer", .serialized)
  struct CommentComposerTests {
    private static let span = FileTextSpan(
      path: "a.txt", start: 0, end: 3, firstLine: 2, lastLine: 4, text: "one\ntwo")

    private func field(_ screen: OffscreenWindow<NSView>) throws -> NSTextField {
      try #require(screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
    }

    @Test("composer validates input, adds comments, preserves input on failure, and handles sheet Escape/Return")
    func composerFlow() async throws {
      let failSpy = ReviewSpy()
      failSpy.failure = WorkspaceFailure(.server, message: "Could not comment")
      let failing = OffscreenWindow(
        CommentComposer(span: Self.span, add: ReviewFixtures.context(spy: failSpy).add).makeView(),
        width: 420, height: 260)
      defer { failing.close() }
      let send = try #require(
        failing.appKitButtons.first {
          $0.accessibilityIdentifier() == "workspace.review.commentSend"
        })
      #expect(!send.isEnabled)
      let input = try field(failing)
      try failing.click(input)
      try failing.type("Why?")
      await flush(failing)
      try failing.click(send)
      await flush(failing)
      #expect(try shownString(failing).contains("Could not comment") && input.stringValue == "Why?")

      let spy = ReviewSpy()
      let review = ReviewFixtures.context(spy: spy)
      let button = WorkspaceButton("Comment")
      button.invoke = { [weak button] in
        var context = NativeViewContext()
        context.presentationAnchor = button
        CommentComposer(span: Self.span, add: review.add).present(in: context)
      }
      let screen = OffscreenWindow(button as NSView, width: 420, height: 300)
      defer { screen.close() }

      try screen.clickControl(at: 0)
      #expect(await settle(screen) { screen.window.attachedSheet != nil })
      try screen.click(try field(screen))
      try screen.type("Dismiss me")
      await flush(screen)
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(await settle(screen) { screen.window.attachedSheet == nil } && spy.added.isEmpty)

      try screen.clickControl(at: 0)
      #expect(await settle(screen) { screen.window.attachedSheet != nil })
      try screen.click(try field(screen))
      try screen.type("Keep me")
      await flush(screen)
      #expect(try screen.pressShortcut("\r", keyCode: 36, modifiers: []))
      #expect(
        await settle(screen) {
          screen.window.attachedSheet == nil && spy.added.first?.0 == "Keep me"
            && spy.added.first?.1 == Self.span
        })
    }
  }
#endif
