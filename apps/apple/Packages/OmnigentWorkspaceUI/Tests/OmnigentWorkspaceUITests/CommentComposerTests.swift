#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentWorkspaceUI

  /// Presents the composer as the viewer does, so Cancel has a sheet to close.
  @MainActor
  @Suite("Comment composer", .serialized)
  struct CommentComposerTests {
    private static let span = FileTextSpan(
      path: "a.txt", start: 0, end: 3, firstLine: 2, lastLine: 4, text: "one\ntwo")

    private func hosted(_ spy: ReviewSpy) -> OffscreenWindow<NSView> {
      let review = ReviewFixtures.context(spy: spy)
      return OffscreenWindow(
        CommentComposer(span: Self.span, add: review.add).makeView(), width: 420, height: 260)
    }

    private func sheet(_ review: FileReviewContext) -> OffscreenWindow<NSView> {
      let button = WorkspaceButton("Comment")
      button.invoke = { [weak button] in
        var context = NativeViewContext()
        context.presentationAnchor = button
        CommentComposer(span: Self.span, add: review.add).present(in: context)
      }
      return OffscreenWindow(button as NSView, width: 420, height: 300)
    }

    private func field(_ screen: OffscreenWindow<NSView>) throws -> NSTextField {
      try #require(screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
    }

    private func clickAdd(_ screen: OffscreenWindow<NSView>) throws {
      let add = try #require(
        screen.appKitButtons.first {
          $0.accessibilityIdentifier() == "workspace.review.commentSend"
        })
      try screen.click(add)
    }

    @Test("Add Comment waits for text and then adds it")
    func adds() async throws {
      let spy = ReviewSpy()
      let screen = hosted(spy)
      defer { screen.close() }
      // While off, the button isn't listed: a click right of Cancel lands on it.
      let add = try #require(screen.appKitButtons.first { $0.title == "Add Comment" })
      #expect(!add.isEnabled)
      try screen.click(add)
      await flush(screen)
      #expect(spy.added.isEmpty, "nothing to add yet")
      try screen.click(try field(screen))
      try screen.type("Why?")
      await flush(screen)
      try clickAdd(screen)
      #expect(await settle(screen) { spy.added.count == 1 })
      #expect(spy.added.first?.0 == "Why?")
      #expect(spy.added.first?.1 == Self.span)
      let read = try shownString(screen)
      #expect(read.contains("lines 2-4"), "read: \(read)")
    }

    @Test("a failed add shows why and keeps the text")
    func fails() async throws {
      let spy = ReviewSpy()
      spy.failure = WorkspaceFailure(.server, message: "Could not comment")
      let screen = hosted(spy)
      defer { screen.close() }
      let input = try field(screen)
      try screen.click(input)
      try screen.type("Why?")
      await flush(screen)
      try clickAdd(screen)
      await flush(screen)
      let read = try shownString(screen)
      #expect(read.contains("Could not comment"), "read: \(read)")
      #expect(input.stringValue == "Why?")
      #expect(spy.added.isEmpty)
    }

    @Test("Cancel closes the sheet without adding")
    func cancels() async throws {
      let spy = ReviewSpy()
      let review = ReviewFixtures.context(spy: spy)
      let screen = sheet(review)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(await settle(screen) { screen.window.attachedSheet != nil })
      let cancel = try #require(screen.appKitButtons.first { $0.title == "Cancel" })
      try screen.click(cancel)
      #expect(await settle(screen) { screen.window.attachedSheet == nil })
      #expect(spy.added.isEmpty)
    }

    @Test("Return adds the comment and closes the sheet, as Add Comment does")
    func returnAdds() async throws {
      let spy = ReviewSpy()
      let review = ReviewFixtures.context(spy: spy)
      let screen = sheet(review)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(await settle(screen) { screen.window.attachedSheet != nil })
      // A field passes a Return it has no use for to its window, as a key equivalent.
      try screen.pressShortcut("\r", keyCode: 36, modifiers: [])
      await flush(screen)
      #expect(spy.added.isEmpty, "nothing typed, nothing to add")
      #expect(screen.window.attachedSheet != nil)
      try screen.click(try field(screen))
      try screen.type("Why?")
      await flush(screen)
      #expect(try screen.pressShortcut("\r", keyCode: 36, modifiers: []))
      #expect(await settle(screen) { spy.added.count == 1 })
      #expect(spy.added.first?.0 == "Why?")
      #expect(spy.added.first?.1 == Self.span)
      #expect(await settle(screen) { screen.window.attachedSheet == nil })
    }

    @Test("Escape closes the sheet without adding what was typed")
    func escapeCancels() async throws {
      let spy = ReviewSpy()
      let review = ReviewFixtures.context(spy: spy)
      let screen = sheet(review)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(await settle(screen) { screen.window.attachedSheet != nil })
      try screen.click(try field(screen))
      try screen.type("Why?")
      await flush(screen)
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(await settle(screen) { screen.window.attachedSheet == nil })
      #expect(spy.added.isEmpty)
    }

    @Test("adding closes the sheet")
    func addCloses() async throws {
      let spy = ReviewSpy()
      let review = ReviewFixtures.context(spy: spy)
      let screen = sheet(review)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(await settle(screen) { screen.window.attachedSheet != nil })
      try screen.click(try field(screen))
      try screen.type("Why?")
      await flush(screen)
      try clickAdd(screen)
      #expect(await settle(screen) { screen.window.attachedSheet == nil })
      #expect(spy.added.first?.0 == "Why?")
    }
  }
#endif
