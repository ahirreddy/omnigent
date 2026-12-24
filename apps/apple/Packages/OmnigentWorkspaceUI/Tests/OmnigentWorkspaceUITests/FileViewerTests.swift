#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentWorkspaceUI
  import Testing

  /// File viewer mode switching, comments drawer, actions menu, Markdown routing, dirty mode
  /// guard, in-file find, and UTF-16/CRLF source line offset mapping.
  @MainActor
  @Suite("File viewer interactions", .serialized)
  struct FileViewerInteractionTests {
    init() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      UserDefaults.standard.removeObject(forKey: "workspace.fileViewMode")
      UserDefaults.standard.removeObject(forKey: "workspace.showsComments")
    }

    private static func textFile(_ path: String = "poems/haiku.txt", _ text: String = "old pond\n")
      -> WorkspaceFile
    {
      WorkspaceFile(
        path: path, byteCount: UInt64(text.utf8.count),
        preview: .text(TextPreview(text: text, lineCount: 1)))
    }

    private func canEdit() -> WorkspaceActions {
      var actions = WorkspaceActions()
      actions.canEdit = true
      return actions
    }

    private func markdownContext() -> NativeViewContext {
      var context = NativeViewContext()
      context.workspaceMarkdownRenderer = WorkspaceMarkdownRenderer(id: "test") { text, _ in
        WorkspaceLabel(text)
      }
      return context
    }

    private func editorShown<Content>(_ screen: OffscreenWindow<Content>) -> NSTextView? {
      screen.allViews.compactMap { $0 as? NSTextView }.first {
        $0.accessibilityIdentifier() == "workspace.editor"
      }
    }

    @Test("text files switch between Source and Edit and persist view mode")
    func textModes() throws {
      let screen = OffscreenWindow(
        FileViewerView(
          file: Self.textFile(), source: SampleWorkspaceDataSource(), actions: canEdit(),
          editor: ReviewFixtures.editor(), review: ReviewFixtures.context()
        ).makeView(),
        width: 900, height: 400)
      defer { screen.close() }
      let picker = try #require(screen.segmentedPickers.first)
      #expect(picker.segmentCount == 2 && editorShown(screen) == nil)
      try screen.clickSegment(1, of: picker)
      #expect(editorShown(screen)?.string == "old pond\n")
      #expect(UserDefaults.standard.string(forKey: "workspace.fileViewMode") == "edit")
      try screen.clickSegment(0, of: try #require(screen.segmentedPickers.first))
      #expect(editorShown(screen) == nil)
      #expect(UserDefaults.standard.string(forKey: "workspace.fileViewMode") == "source")
    }

    @Test("Comments toggle opens the panel and Close hides it")
    func commentsToggle() throws {
      let review = ReviewFixtures.context(comments: [ReviewFixtures.comment("one")])
      let screen = OffscreenWindow(
        FileViewerView(
          file: Self.textFile(), source: SampleWorkspaceDataSource(), actions: canEdit(),
          editor: ReviewFixtures.editor(), review: review
        ).makeView(),
        width: 900, height: 400)
      defer { screen.close() }
      let before = screen.appKitButtons.count
      try screen.click(try #require(screen.appKitButtons.first))
      #expect(UserDefaults.standard.bool(forKey: "workspace.showsComments"))
      #expect(try shownString(screen).contains("Check this"))
      let close = try #require(
        screen.appKitButtons.first {
          $0.accessibilityIdentifier() == "workspace.comments.close"
        })
      try screen.click(close)
      #expect(screen.appKitButtons.count == before)
      #expect(!UserDefaults.standard.bool(forKey: FileViewerView.showsCommentsKey))
    }

    @Test("Markdown citations open Source without changing preference, and large files route safely")
    func markdownRouting() throws {
      UserDefaults.standard.set("preview", forKey: "workspace.fileViewMode")
      let markdown = "# Title\n\nCited line"
      let screen = OffscreenWindow(
        FileViewerView(
          file: Self.textFile("doc.md", markdown), line: 3, source: SampleWorkspaceDataSource(),
          actions: canEdit(), editor: ReviewFixtures.editor(path: "doc.md", text: markdown)
        ).makeView(),
        width: 700, height: 400)
      defer { screen.close() }
      #expect(try #require(screen.segmentedPickers.first).selectedSegment == 1)
      #expect(UserDefaults.standard.string(forKey: "workspace.fileViewMode") == "preview")

      let largeText = String(repeating: "🐚", count: WorkspaceMarkdownFileRouting.richLimit / 4 + 1)
      var file = Self.textFile("large.md", largeText)
      let editor = ReviewFixtures.editor(path: file.path, text: largeText)
      let routing = WorkspaceMarkdownFileRouting(file: file, editor: editor)
      #expect(routing.modes == [.preview, .edit])
      #expect(routing.mode(preference: .edit, visit: nil) == .preview)
      #expect(routing.mode(preference: .source, visit: nil) == .edit)
      file.byteCount = UInt64(WorkspaceMarkdownFileRouting.previewLimit) + 1
      #expect(WorkspaceMarkdownFileRouting(file: file, editor: nil).modes == [.source])
      file.preview = .text(TextPreview(text: "# First", lineCount: 1, serverTruncated: true))
      #expect(WorkspaceMarkdownFileRouting(file: file, editor: editor).modes == [.source])
    }

    @Test("switching views with unsaved edits honors Cancel and Discard, and Find wraps across blocks")
    func guardedModeAndRichFind() async throws {
      let editor = ReviewFixtures.editor(path: "doc.md", text: "# Old")
      let guarded = OffscreenWindow(
        FileViewerView(
          file: Self.textFile("doc.md", editor.text), source: SampleWorkspaceDataSource(),
          actions: canEdit(), editor: editor
        ).makeView(), width: 700, height: 400)
      defer { guarded.close() }
      let picker = try #require(guarded.segmentedPickers.first)
      try guarded.clickSegment(2, of: picker)
      let view = try #require(editorShown(guarded))
      view.insertText("New", replacementRange: NSRange(location: 2, length: 3))
      SystemSideEffects.answer(alert: .alertThirdButtonReturn)
      try guarded.clickSegment(0, of: picker)
      await guarded.settleTasks()
      #expect(editorShown(guarded) != nil && editor.isDirty)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try guarded.clickSegment(0, of: picker)
      await guarded.settleTasks()
      #expect(editorShown(guarded) == nil && !editor.isDirty && editor.text == "# Old")

      let text = "🐚Beta BETa\n\n~~~mermaid\nbeTa\n~~~"
      let file = Self.textFile("notes/plan.md", text)
      let findEditor = ReviewFixtures.editor(path: file.path, text: text)
      let screen = OffscreenWindow(
        FileViewerView(
          file: file, source: SampleWorkspaceDataSource(), actions: canEdit(), editor: findEditor
        ).makeView(in: markdownContext()),
        width: 680, height: 480)
      defer { screen.close() }
      try screen.clickSegment(2, of: try #require(screen.segmentedPickers.first))
      #expect(try screen.pressShortcut("f", keyCode: 3))
      try screen.type("beta")
      #expect(try screen.shows("1 of 3"))
      try screen.press(keyCode: 36, characters: "\r", modifiers: .shift)
      #expect(try screen.shows("3 of 3"))
      try screen.press(keyCode: 36, characters: "\r")
      #expect(try screen.shows("1 of 3") && !findEditor.isDirty)
      findEditor.serverChanged("betaX updated externally")
      #expect(await settle(screen) { (try? screen.shows("1 of 1")) == true })
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(try !screen.shows("1 of 1"))
    }

    @Test("source line offsets and comment marks agree across CRLF and emoji")
    func lineOffsets() {
      let preview = TextPreview(text: "🧩a\r\n\nlet café = 1\r\n", lineCount: 3)
      let lines = SourceLines(CodeTextView(preview: preview, markedLine: nil).lines)
      #expect(lines.offsets == [0, 5, 6])
      #expect(lines.range(of: 0) == NSRange(location: 0, length: 3))
      #expect(lines.index(at: 4) == 0 && lines.index(at: 5) == 1 && lines.index(at: 6) == 2)
      #expect(
        lines.range(for: SourceCommentMark(id: "p", columns: 0..<1), on: 0)
          == NSRange(location: 0, length: 2))
    }
  }
#endif
