#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  @testable import OmnigentWorkspaceUI
  import Testing

  // MARK: - File Editor View

  /// Edit mode: save/revert, external conflict resolution, shortcuts, undo/redo, selection bar,
  /// autosave, and Mermaid block edits.
  @MainActor
  @Suite("File editor view", .serialized)
  struct FileEditorViewTests {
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

    private func saveBarButtons<Content>(_ screen: OffscreenWindow<Content>) -> [NSButton] {
      screen.appKitButtons.filter {
        ["workspace.editor.revert", "workspace.editor.save"].contains($0.accessibilityIdentifier())
      }
    }

    private func clickBanner<Content>(_ screen: OffscreenWindow<Content>, _ index: Int) throws {
      let buttons = screen.appKitButtons.filter {
        ["workspace.editor.keepMine", "workspace.editor.loadLatest"].contains(
          $0.accessibilityIdentifier())
      }
      try #require(buttons.count == 2)
      try screen.click(buttons[index])
    }

    @Test("typing marks dirty, Save persists, and Revert discards edits")
    func typeSaveAndRevert() async throws {
      let editor = ReviewFixtures.editor()
      let screen = hosted(editor)
      defer { screen.close() }
      let text = try textView(screen)
      text.setSelectedRange(NSRange(location: 8, length: 0))
      text.insertText("!", replacementRange: text.selectedRange())
      #expect(await settle(screen) { editor.isDirty && saveBarButtons(screen).allSatisfy(\.isEnabled) })
      try screen.click(saveBarButtons(screen)[1])
      #expect(await settle(screen) { editor.status == .saved && !editor.isDirty })

      text.insertText("X", replacementRange: NSRange(location: 0, length: 0))
      #expect(await settle(screen) { editor.isDirty })
      try screen.click(saveBarButtons(screen)[0])
      #expect(await settle(screen) { text.string == "old pond!\n" && !editor.isDirty })
    }

    @Test("external change offers Load Latest, Keep Mine, and Discard Mine on deletion")
    func conflictResolution() async throws {
      let editor = ReviewFixtures.editor()
      let screen = hosted(editor)
      defer { screen.close() }
      editor.text = "mine\n"
      editor.serverChanged("theirs\n")
      await flush(screen)
      #expect(saveBarButtons(screen)[1].isEnabled == false)
      try clickBanner(screen, 1)
      #expect(await settle(screen) { editor.conflict == nil && editor.text == "theirs\n" })

      editor.text = "overwrite\n"
      editor.serverChanged("other\n")
      await flush(screen)
      try clickBanner(screen, 0)
      #expect(await settle(screen) { editor.conflict == nil && !editor.isDirty && editor.text == "overwrite\n" })

      let deletedEditor = ReviewFixtures.editor(result: .conflict(latest: nil))
      let deletedScreen = hosted(deletedEditor)
      defer { deletedScreen.close() }
      deletedEditor.text = "mine\n"
      await deletedEditor.save()
      await flush(deletedScreen)
      #expect(deletedEditor.conflict == FileEditor.Conflict(latest: nil))
      try clickBanner(deletedScreen, 1)
      #expect(await settle(deletedScreen) { deletedEditor.conflict == nil && deletedEditor.text == "old pond\n" })
    }

    @Test("selection bar exposes Comment, Attach, and Ask, and hides when selection collapses")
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
      text.setSelectedRange(NSRange(location: 4, length: 0))
      #expect(await settle(screen) { screen.appKitButtons.count == plain })
    }

    @Test("Command-S, Command-B/I, and Undo/Redo update editor text and dirty state")
    func shortcutsAndUndo() async throws {
      var writes: [String] = []
      let write: (String, String?) async throws(WorkspaceFailure) -> FileSaveResult = { text, _ in
        await Task.yield()
        writes.append(text)
        return .saved
      }
      let editor = FileEditor(path: "a.md", text: "word\n", lineEnding: .lf, write: write)
      editor.autosaveDelay = nil
      let screen = hosted(editor, markdown: true)
      defer { screen.close() }
      let text = try textView(screen)
      let frame = text.convert(text.bounds, to: screen.host)
      try screen.click(CGPoint(x: frame.minX + 8, y: frame.minY + 16))
      try screen.pressShortcut("s", keyCode: 1)
      await flush(screen)
      #expect(writes.isEmpty)

      text.setSelectedRange(NSRange(location: 0, length: 4))
      #expect(try screen.pressShortcut("b", keyCode: 11))
      #expect(await settle(screen) { editor.text == "**word**\n" })
      #expect(try screen.pressShortcut("b", keyCode: 11))
      #expect(await settle(screen) { editor.text == "word\n" })
      #expect(try screen.pressShortcut("i", keyCode: 34))
      #expect(await settle(screen) { editor.text == "*word*\n" })

      #expect(try screen.pressShortcut("s", keyCode: 1))
      #expect(await settle(screen) { writes == ["*word*\n"] && !editor.isDirty })

      text.setSelectedRange(NSRange(location: 0, length: 0))
      try screen.type("x")
      #expect(await settle(screen) { editor.text == "x*word*\n" })
      #expect(screen.sendMenuCommand(Selector(("undo:"))))
      #expect(await settle(screen) { editor.text == "*word*\n" })
      #expect(screen.sendMenuCommand(Selector(("redo:"))))
      #expect(await settle(screen) { editor.text == "x*word*\n" })
    }

    @Test("autosave debounces edits and saves the newest text")
    func autosave() async {
      var writes: [String] = []
      let editor = FileEditor(path: "a.txt", text: "a", lineEnding: .lf) { text, _ in
        await Task.yield()
        writes.append(text)
        return .saved
      }
      editor.autosaveDelay = .milliseconds(1)
      editor.text = "b"
      editor.text = "c"
      _ = await MainLoop.waitUntil(timeout: .seconds(5)) { !writes.isEmpty }
      #expect(writes == ["c"])
    }

    // swiftlint:disable legacy_objc_type
    @Test("a Mermaid block edit saves the whole Markdown file and maps its global selection")
    func diagramEdit() async throws {
      let source = "# Status 🐚\n\n```mermaid\nflowchart LR\nA --> B\n```\n\nMore.\n"
      var writes: [String] = []
      let editor = FileEditor(path: "diagram.md", text: source, lineEnding: .lf) { text, _ in
        writes.append(text)
        return .saved
      }
      editor.autosaveDelay = nil
      let document = MarkdownEditingDocument(source)
      let candidate = document.blocks.first(where: \.isDiagram)
      let block = try #require(candidate)
      var selected: NSRange?
      let coordinator = CodeEditorTextView.Coordinator(
        editor: editor, language: .markdown, scheme: .light,
        onSelection: { selected = $0 }, markdownDocument: document, markdownBlock: block)
      let view = NSTextView()
      view.delegate = coordinator
      unsafe coordinator.load(view.textStorage)
      view.insertText("Beta", replacementRange: (view.string as NSString).range(of: "B"))
      coordinator.selectionChanged((view.string as NSString).range(of: "Beta"))
      #expect((editor.text as NSString).substring(with: try #require(selected)) == "Beta")
      await editor.save()
      #expect(writes == [source.replacingOccurrences(of: "A --> B", with: "A --> Beta")])
      #expect(!editor.isDirty)
    }
    // swiftlint:enable legacy_objc_type
  }
#endif
