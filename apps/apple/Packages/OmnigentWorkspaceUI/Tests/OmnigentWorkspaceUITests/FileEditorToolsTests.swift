#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentWorkspaceUI

  /// A Markdown toolbar button, the text it is clicked on with its first line selected, and what
  /// that text becomes.
  nonisolated struct MarkdownButtonCase: Sendable, CustomTestStringConvertible {
    let format: MarkdownFormat
    let source: String
    let expected: String

    var testDescription: String { format.rawValue }

    /// The toolbar's buttons, left to right.
    static let toolbarOrder: [MarkdownFormat] = [
      .paragraph, .heading1, .heading2, .heading3, .quote, .bold, .italic, .strikethrough, .code,
      .link, .bulletList, .numberedList, .taskList,
    ]

    static let all = [
      Self(format: .paragraph, source: "# word\n", expected: "word\n"),
      Self(format: .heading1, source: "word\n", expected: "# word\n"),
      Self(format: .heading2, source: "word\n", expected: "## word\n"),
      Self(format: .heading3, source: "word\n", expected: "### word\n"),
      Self(format: .quote, source: "word\n", expected: "> word\n"),
      Self(format: .bold, source: "word\n", expected: "**word**\n"),
      Self(format: .italic, source: "word\n", expected: "*word*\n"),
      Self(format: .strikethrough, source: "word\n", expected: "~~word~~\n"),
      Self(format: .code, source: "word\n", expected: "`word`\n"),
      Self(format: .link, source: "word\n", expected: "[word](https://)\n"),
      Self(format: .bulletList, source: "word\n", expected: "- word\n"),
      Self(format: .numberedList, source: "word\n", expected: "1. word\n"),
      Self(format: .taskList, source: "word\n", expected: "- [ ] word\n"),
    ]
  }

  /// The editor's Markdown tools, selection bar, limits and following outside changes.
  @MainActor
  @Suite("File editor tools", .serialized)
  struct FileEditorToolsTests {
    private func hosted(
      _ editor: FileEditor, markdown: Bool = false, review: FileReviewContext? = nil,
      comment: @escaping (FileTextSpan) -> Void = { _ in }
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        FileEditorView(
          editor: editor, language: .swift, isMarkdown: markdown, review: review, comment: comment
        ).makeView(),
        width: 760, height: 360)
    }

    private func textView<Content>(_ screen: OffscreenWindow<Content>) throws -> NSTextView {
      try #require(screen.allViews.compactMap { $0 as? NSTextView }.first)
    }

    @Test("Copy in the editor writes Markdown and formatted content from the current selection")
    func copyMarkdown() throws {
      let editor = ReviewFixtures.editor(path: "a.md", text: "**bold**")
      let screen = hosted(editor, markdown: true)
      defer { screen.close() }
      let text = try textView(screen)
      text.setSelectedRange(NSRange(location: 3, length: 3))
      text.copy(nil)
      #expect(NSPasteboard.general.string(forType: .string) == "**old**")
      #expect(NSPasteboard.general.string(forType: .html)?.contains("<strong>old</strong>") == true)
    }

    @Test("the Markdown toolbar's Bold wraps the selection")
    func markdownToolbar() async throws {
      let editor = ReviewFixtures.editor(path: "a.md", text: "word\n")
      let screen = hosted(editor, markdown: true)
      defer { screen.close() }
      #expect(screen.appKitButtons.count >= 15, "13 formats beside Save and Revert")
      let text = try textView(screen)
      text.setSelectedRange(NSRange(location: 0, length: 4))
      // Format buttons follow the save bar's two: Paragraph, H1, H2, H3, Quote, Bold.
      let bold = screen.appKitButtons[2 + 5]
      try screen.click(bold)
      #expect(await settle(screen) { text.string == "**word**\n" })
      #expect(await settle(screen) { editor.isDirty })
      #expect(editor.text == "**word**\n")
    }

    @Test(
      "each Markdown format button writes its own marks, and Revert takes them back",
      arguments: MarkdownButtonCase.all)
    func everyFormat(button: MarkdownButtonCase) async throws {
      let editor = ReviewFixtures.editor(path: "a.md", text: button.source)
      let screen = hosted(editor, markdown: true)
      defer { screen.close() }
      let text = try textView(screen)
      // The whole first line, without its line break.
      text.setSelectedRange(NSRange(location: 0, length: button.source.utf16.count - 1))
      let place = try #require(MarkdownButtonCase.toolbarOrder.firstIndex(of: button.format))
      // The format buttons follow the save bar's Revert and Save.
      try screen.click(screen.appKitButtons[2 + place])
      #expect(await settle(screen) { text.string == button.expected }, "\(text.string)")
      #expect(await settle(screen) { editor.text == button.expected })
      #expect(editor.isDirty)
      #expect(await settle(screen) { screen.appKitButtons[0].isEnabled })
      try screen.click(screen.appKitButtons[0])
      #expect(await settle(screen) { text.string == button.source }, "\(text.string)")
      #expect(editor.text == button.source)
      #expect(!editor.isDirty)
    }

    @Test("a selection offers Comment, Attach and Ask for the selected lines")
    func selectionBar() async throws {
      let spy = ReviewSpy()
      var commented: [FileTextSpan] = []
      let editor = ReviewFixtures.editor(text: "one\ntwo\nthree\n")
      let screen = hosted(
        editor, review: ReviewFixtures.context(spy: spy), comment: { commented.append($0) })
      defer { screen.close() }
      let plain = screen.appKitButtons.count
      let text = try textView(screen)
      text.setSelectedRange(NSRange(location: 4, length: 5))
      #expect(await settle(screen) { screen.appKitButtons.count == plain + 3 })
      let buttons = screen.appKitButtons.suffix(3).map(\.self)
      try screen.click(buttons[0])
      try screen.click(buttons[1])
      try screen.click(buttons[2])
      #expect(commented.map(\.linesTitle) == ["lines 2-3"])
      #expect(spy.attached.map(\.reference) == ["poems/haiku.txt:2-3"])
      #expect(spy.asked.first?.text == "two\nt")
      // A caret has no span, so the actions go away.
      text.setSelectedRange(NSRange(location: 4, length: 0))
      #expect(await settle(screen) { screen.appKitButtons.count == plain })
    }

    @Test("Comment waits while there are unsaved edits; a blank selection offers nothing")
    func selectionLimits() async throws {
      let editor = ReviewFixtures.editor(text: "one\n\n\ntwo\n")
      let screen = hosted(editor, review: ReviewFixtures.context())
      defer { screen.close() }
      let plain = screen.appKitButtons.count
      let text = try textView(screen)
      text.setSelectedRange(NSRange(location: 4, length: 1))
      await flush(screen)
      #expect(screen.appKitButtons.count == plain)
      text.insertText("zero ", replacementRange: NSRange(location: 0, length: 0))
      text.setSelectedRange(NSRange(location: 0, length: 4))
      #expect(await settle(screen) { screen.appKitButtons.count == plain + 3 })
      #expect(screen.appKitButtons.suffix(3).first?.isEnabled == false)
    }

    @Test("the editor follows a replaced file and a dark appearance")
    func followsChanges() async throws {
      let editor = ReviewFixtures.editor()
      let source = CodeEditorTextView(
        editor: editor, language: .swift, controller: CodeEditorController(),
        onSelection: { _ in })
      let view = source.makeView()
      view.appearance = NSAppearance(named: .darkAqua)
      let screen = OffscreenWindow(view, width: 400, height: 200)
      defer { screen.close() }
      let text = try textView(screen)
      #expect(text.isEditable)
      #expect(!text.isAutomaticQuoteSubstitutionEnabled)
      editor.serverChanged("new text\n")
      await flush(screen)
      #expect(await settle(screen) { text.string == "new text\n" })
    }

    @Test("Markdown formatting without a text view does nothing")
    func controllerWithoutView() {
      CodeEditorController().apply(.bold)
    }

    @Test("edits save on their own after the pause")
    func autosave() async throws {
      var writes: [String] = []
      let write: (String, String?) async throws(WorkspaceFailure) -> FileSaveResult = { text, _ in
        await Task.yield()
        writes.append(text)
        return .saved
      }
      let editor = FileEditor(path: "a.txt", text: "a", lineEnding: .lf, write: write)
      editor.autosaveDelay = .milliseconds(1)
      editor.text = "b"
      editor.text = "c"
      _ = await MainLoop.waitUntil(timeout: .seconds(5)) { !writes.isEmpty }
      #expect(writes == ["c"], "a newer edit replaces the pending save")
      #expect(editor.usesCRLF == false)
    }

    @Test("a conflict from a save waits instead of saving again, and Revert takes the latest")
    func revertUnderConflict() async {
      let editor = ReviewFixtures.editor(result: .conflict(latest: "theirs\n"))
      editor.text = "mine\n"
      await editor.save()
      #expect(editor.conflict != nil)
      await editor.save()
      editor.revert()
      #expect(editor.text == "theirs\n")
      #expect(editor.conflict == nil)
    }
  }
#endif
