#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentWorkspaceUI

  /// What a user does in the file viewer: switch modes, show comments, use the actions menu.
  @MainActor
  @Suite("File viewer interactions", .serialized)
  struct FileViewerInteractionTests {
    init() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      UserDefaults.standard.removeObject(forKey: "workspace.fileViewMode")
      UserDefaults.standard.removeObject(forKey: "workspace.showsComments")
    }

    static func textFile(_ path: String = "poems/haiku.txt", _ text: String = "old pond\n")
      -> WorkspaceFile
    {
      WorkspaceFile(
        path: path, byteCount: UInt64(text.utf8.count),
        preview: .text(TextPreview(text: text, lineCount: 1)))
    }

    func canEdit() -> WorkspaceActions {
      var actions = WorkspaceActions()
      actions.canEdit = true
      return actions
    }

    func markdownContext(_ renderer: WorkspaceMarkdownRenderer? = nil) -> NativeViewContext {
      var context = NativeViewContext()
      context.workspaceMarkdownRenderer =
        renderer
        ?? WorkspaceMarkdownRenderer(id: "test") { text, _ in WorkspaceLabel(text) }
      return context
    }

    func editorShown<Content>(_ screen: OffscreenWindow<Content>) -> NSTextView? {
      screen.allViews.compactMap { $0 as? NSTextView }.first {
        $0.accessibilityIdentifier() == "workspace.editor"
      }
    }

    @Test("a text file offers Source and Edit, and Edit opens the editor")
    func textModes() throws {
      let editor = ReviewFixtures.editor()
      let screen = OffscreenWindow(
        FileViewerView(
          file: Self.textFile(), source: SampleWorkspaceDataSource(), actions: canEdit(),
          editor: editor, review: ReviewFixtures.context()
        ).makeView(),
        width: 900, height: 400)
      defer { screen.close() }
      let picker = try #require(screen.segmentedPickers.first)
      #expect(picker.segmentCount == 2)
      #expect(editorShown(screen) == nil)
      try screen.clickSegment(1, of: picker)
      #expect(editorShown(screen)?.string == "old pond\n")
      #expect(UserDefaults.standard.string(forKey: "workspace.fileViewMode") == "edit")
      try screen.clickSegment(0, of: try #require(screen.segmentedPickers.first))
      #expect(editorShown(screen) == nil)
      #expect(UserDefaults.standard.string(forKey: "workspace.fileViewMode") == "source")
    }

    @Test("a read-only viewer has no Edit, even when the last file opened in Edit")
    func readOnlyHasNoEdit() throws {
      UserDefaults.standard.set("edit", forKey: "workspace.fileViewMode")
      let screen = OffscreenWindow(
        FileViewerView(file: Self.textFile(), source: SampleWorkspaceDataSource()).makeView(),
        width: 900, height: 300)
      defer { screen.close() }
      #expect(screen.segmentedPickers.isEmpty, "one mode needs no picker")
      #expect(editorShown(screen) == nil)
    }

    @Test("Markdown offers Preview, Source and Edit and opens as chosen last")
    func markdownModes() throws {
      let file = Self.textFile("notes/plan.md", "# Plan\n")
      let screen = OffscreenWindow(
        FileViewerView(
          file: file, source: SampleWorkspaceDataSource(), actions: canEdit(),
          editor: ReviewFixtures.editor(path: file.path, text: "# Plan\n")
        ).makeView(),
        width: 900, height: 400)
      defer { screen.close() }
      let picker = try #require(screen.segmentedPickers.first)
      #expect(picker.segmentCount == 3)
      try screen.clickSegment(2, of: picker)
      #expect(editorShown(screen) != nil)
    }

    @Test("Edit renders Markdown blocks and updates a diagram while its source is being edited")
    func liveDiagram() async throws {
      let markdown = "# Plan\n\n~~~mermaid\n\n~~~\n"
      let file = Self.textFile("notes/plan.md", markdown)
      let editor = ReviewFixtures.editor(path: file.path, text: markdown)
      var rendered: [String] = []
      let renderer = WorkspaceMarkdownRenderer(id: "test") { block, _ in
        rendered.append(block)
        return WorkspaceLabel(block)
      }
      let screen = OffscreenWindow(
        FileViewerView(
          file: file, source: SampleWorkspaceDataSource(), actions: canEdit(), editor: editor
        ).makeView(in: markdownContext(renderer)), width: 900, height: 600)
      defer { screen.close() }
      try screen.clickSegment(2, of: try #require(screen.segmentedPickers.first))
      let view = try #require(editorShown(screen))
      #expect(rendered.contains("# Plan"))
      #expect(view.string == "~~~mermaid\n\n~~~")
      view.insertText("flowchart LR", replacementRange: NSRange(location: 11, length: 0))
      #expect(await settle(screen) { rendered.contains("~~~mermaid\nflowchart LR\n~~~") })
      #expect(editor.text == "# Plan\n\n~~~mermaid\nflowchart LR\n~~~\n")
      #expect(try screen.shows("Diagram"))
      // The diagram is the last block and its action follows the preview.
      let action = try #require(screen.controlFrames.last)
      try screen.click(CGPoint(x: action.midX, y: action.midY))
      #expect(editorShown(screen) == nil)
    }

    @Test("Comments shows the panel and its close button hides it")
    func commentsToggle() throws {
      let spy = ReviewSpy()
      let review = ReviewFixtures.context(comments: [ReviewFixtures.comment("one")], spy: spy)
      let screen = OffscreenWindow(
        FileViewerView(
          file: Self.textFile(), source: SampleWorkspaceDataSource(), actions: canEdit(),
          editor: ReviewFixtures.editor(), review: review
        ).makeView(),
        width: 900, height: 400)
      defer { screen.close() }
      let before = screen.appKitButtons.count
      // The header's only plain button is the Comments toggle.
      try screen.click(try #require(screen.appKitButtons.first))
      #expect(UserDefaults.standard.bool(forKey: "workspace.showsComments"))
      #expect(screen.appKitButtons.count > before, "the panel brought its controls")
      let text = try shownString(screen)
      #expect(text.contains("Check this"), "read: \(text)")
      let close = try #require(
        screen.appKitButtons.first {
          $0.accessibilityIdentifier() == "workspace.comments.close"
        })
      try screen.click(close)
      #expect(screen.appKitButtons.count == before)
      #expect(!UserDefaults.standard.bool(forKey: FileViewerView.showsCommentsKey))
    }

    @Test("clipped and truncated files say so")
    func notices() throws {
      for (preview, expected) in [
        (TextPreview(text: "a\nb\n", lineCount: 2, clipped: true), "first 2 lines"),
        (TextPreview(text: "a\nb\n", lineCount: 2, serverTruncated: true), "server returned"),
      ] {
        let file = WorkspaceFile(path: "big.log", byteCount: 2_000, preview: .text(preview))
        let screen = OffscreenWindow(
          FileViewerView(file: file, source: SampleWorkspaceDataSource()).makeView(), width: 700,
          height: 240)
        defer { screen.close() }
        let text = try shownString(screen)
        #expect(text.contains(expected), "read: \(text)")
      }
    }

    @Test("an image shows its size, an undecodable one says so, and a binary file explains itself")
    func nonText() throws {
      let logo = OffscreenWindow(
        FileViewerView(file: WorkspaceSamples.logoFile, source: SampleWorkspaceDataSource())
          .makeView(),
        width: 500, height: 400)
      defer { logo.close() }
      #expect(logo.segmentedPickers.isEmpty)
      let broken = WorkspaceFile(
        path: "x.png", byteCount: 3, preview: .image(format: .png, data: Data([1, 2, 3])))
      let badImage = OffscreenWindow(
        FileViewerView(file: broken, source: SampleWorkspaceDataSource()).makeView(), width: 500,
        height: 300)
      defer { badImage.close() }
      #expect(try shownString(badImage).contains("Cannot Display Image"))
      let binary = OffscreenWindow(
        FileViewerView(file: WorkspaceSamples.binaryFile, source: SampleWorkspaceDataSource())
          .makeView(),
        width: 500, height: 300)
      defer { binary.close() }
      #expect(try shownString(binary).contains("No Preview"))
    }

    @Test("the actions menu copies paths and runs the host's hooks")
    func actionsMenu() throws {
      var revealed: [String] = []
      var opened: [String] = []
      var mentioned: [String] = []
      var shared: [String] = []
      var looked: [String] = []
      let actions = WorkspaceActions(
        reveal: { revealed.append($0) }, openExternally: { opened.append($0) },
        mention: { mentioned.append($0) }, share: { shared.append($0) },
        quickLook: { looked.append($0) })
      let screen = OffscreenWindow(
        FileViewerView(
          file: Self.textFile("src/main.rs"), source: SampleWorkspaceDataSource(),
          actions: actions
        ).makeView(),
        width: 900, height: 300)
      defer { screen.close() }
      let menu = try screen.menu(ofPopUp: 0)
      let titles = menu.items.map(\.title).filter { !$0.isEmpty }
      #expect(
        titles == [
          "Quick Look", "Share\u{2026}", "Copy Path", "Copy Absolute Path", "Reveal in Finder",
          "Open in Editor", "Mention in Message",
        ])
      try screen.choose("Copy Path", in: menu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "src/main.rs")
      try screen.choose("Copy Absolute Path", in: menu)
      let absolute = "\(WorkspaceSamples.root)/src/main.rs"
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == absolute)
      try screen.choose("Reveal in Finder", in: menu)
      #expect(revealed == [absolute])
      try screen.choose("Open in Editor", in: menu)
      #expect(opened == [absolute])
      try screen.choose("Mention in Message", in: menu)
      #expect(mentioned == ["src/main.rs"])
      try screen.choose("Share\u{2026}", in: menu)
      #expect(shared == ["src/main.rs"])
      try screen.choose("Quick Look", in: menu)
      #expect(looked == ["src/main.rs"])
    }

    @Test("with no hooks the menu only copies the path")
    func actionsMenuBare() throws {
      let source = ListedSource([:])
      let screen = OffscreenWindow(
        FileViewerView(file: Self.textFile(), source: source).makeView(), width: 900, height: 300)
      defer { screen.close() }
      let titles = try screen.menu(ofPopUp: 0).items.map(\.title).filter { !$0.isEmpty }
      #expect(titles == ["Copy Path"])
    }

    @Test("Copy Line in a line's menu copies that line, without its line break")
    func copyLine() throws {
      let text = "old pond\nfrog leaps in\n"
      let file = WorkspaceFile(
        path: "poems/haiku.txt", byteCount: UInt64(text.utf8.count),
        preview: .text(TextPreview(text: text, lineCount: 2)))
      let screen = OffscreenWindow(
        FileViewerView(
          file: file, source: SampleWorkspaceDataSource(), review: ReviewFixtures.context()
        ).makeView(),
        width: 900, height: 400)
      defer { screen.close() }
      // The first point down the page whose menu is a line's is in line 1.
      let firstLine = try #require(
        try stride(from: 10.0, to: 400.0, by: 4.0).first { height in
          try screen.contextMenuUnder(CGPoint(x: 50, y: height))?.items
            .contains { $0.title == "Copy Line" } == true
        })
      for (line, expected) in ["old pond", "frog leaps in"].enumerated() {
        let point = CGPoint(x: 50, y: firstLine + 2 + CGFloat(line) * WorkspaceTheme.lineHeight)
        let menu = try #require(try screen.contextMenuUnder(point))
        try screen.choose("Copy Line", in: menu)
        #expect(SystemSideEffects.pasteboard.string(forType: .string) == expected)
      }
    }
  }

  extension FileViewerInteractionTests {
    @Test("a Markdown citation opens Source without changing the preferred mode")
    func citedMarkdown() throws {
      UserDefaults.standard.set("preview", forKey: "workspace.fileViewMode")
      let markdown = "# Title\n\nCited line"
      let screen = OffscreenWindow(
        FileViewerView(
          file: Self.textFile("doc.md", markdown), line: 3, source: SampleWorkspaceDataSource(),
          actions: canEdit(), editor: ReviewFixtures.editor(path: "doc.md", text: markdown)
        ).makeView(),
        width: 700, height: 400)
      defer { screen.close() }
      let picker = try #require(screen.segmentedPickers.first)
      #expect(picker.selectedSegment == 1)
      #expect(UserDefaults.standard.string(forKey: "workspace.fileViewMode") == "preview")
      try screen.clickSegment(0, of: picker)
      #expect(picker.selectedSegment == 0)
    }

    @Test("large Markdown uses source editing per visit and skips expensive or incomplete previews")
    func largeMarkdown() {
      let text = String(repeating: "🐚", count: WorkspaceMarkdownFileRouting.richLimit / 4 + 1)
      var file = Self.textFile("large.md", text)
      let editor = ReviewFixtures.editor(path: file.path, text: text)
      let routing = WorkspaceMarkdownFileRouting(file: file, editor: editor)
      #expect(routing.modes == [.preview, .edit])
      #expect(routing.mode(preference: .edit, visit: nil) == .preview)
      #expect(routing.mode(preference: .source, visit: nil) == .edit)
      #expect(routing.mode(preference: .preview, visit: .edit) == .edit)
      #expect(WorkspaceMarkdownFileRouting(file: file, editor: nil).modes == [.preview, .source])
      file.byteCount = UInt64(WorkspaceMarkdownFileRouting.previewLimit) + 1
      #expect(WorkspaceMarkdownFileRouting(file: file, editor: nil).modes == [.source])
      file.preview = .text(TextPreview(text: "# First", lineCount: 1, serverTruncated: true))
      #expect(WorkspaceMarkdownFileRouting(file: file, editor: editor).modes == [.source])
    }

    @Test("Cancel keeps a dirty editor in Edit and Discard switches to the requested view")
    func guardedMode() async throws {
      let editor = ReviewFixtures.editor(path: "doc.md", text: "# Old")
      let screen = OffscreenWindow(
        FileViewerView(
          file: Self.textFile("doc.md", editor.text), source: SampleWorkspaceDataSource(),
          actions: canEdit(), editor: editor
        ).makeView(), width: 700, height: 400)
      defer { screen.close() }
      let picker = try #require(screen.segmentedPickers.first)
      try screen.clickSegment(2, of: picker)
      let view = try #require(editorShown(screen))
      view.insertText("New", replacementRange: NSRange(location: 2, length: 3))
      SystemSideEffects.answer(alert: .alertThirdButtonReturn)
      try screen.clickSegment(0, of: picker)
      await screen.settleTasks()
      #expect(editorShown(screen) != nil && editor.isDirty)
      #expect(
        SystemSideEffects.record.alertMessages.contains("Save changes before switching views?"))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.clickSegment(0, of: picker)
      await screen.settleTasks()
      #expect(editorShown(screen) == nil && !editor.isDirty)
      #expect(editor.text == "# Old")
    }
  }

  extension FileViewerInteractionTests {
    @Test("a real text selection crosses prose; the editable source crosses tables and diagrams")
    func continuousMarkdownSelection() throws {
      let prose = "# Heading\n\n🐚 First.\n\n- Second."
      let widgets = "| A | B |\n|---|---|\n| 1 | 2 |\n\n~~~mermaid\nflowchart LR\n~~~"
      let markdown = prose + "\n\n" + widgets
      let editor = ReviewFixtures.editor(path: "notes.md", text: markdown)
      let screen = OffscreenWindow(
        FileEditorView(
          editor: editor, language: .markdown, isMarkdown: true, review: nil,
          focusedComment: .init(id: "comment", line: 1, body: "Heading", anchor: "Heading"),
          comment: { _ in }
        ).makeView(in: markdownContext()),
        width: 950, height: 800)
      defer { screen.close() }
      let formatted = try #require(editorShown(screen))
      #expect(formatted.string == prose)
      formatted.selectAll(nil)
      #expect(formatted.selectedRange().length == prose.utf16.count)
      formatted.insertText("Updated.", replacementRange: formatted.selectedRange())
      #expect(editor.text == "Updated.\n\n" + widgets)
      func clickMode(_ title: String) throws {
        let visible = try screen.shows(title)
        try #require(visible)
        let toggle = try #require(
          screen.appKitButtons.first {
            $0.accessibilityIdentifier() == "workspace.editor.sourceMode"
          })
        try screen.click(toggle)
      }
      try clickMode("Edit Markdown Source")
      let source = try #require(editorShown(screen))
      #expect(source.string == editor.text && source !== formatted)
      source.selectAll(nil)
      #expect(source.selectedRange().length == editor.text.utf16.count)
      source.insertText(markdown, replacementRange: source.selectedRange())
      try clickMode("Formatted Editor")
      #expect(editor.text == markdown && editorShown(screen)?.string == prose)
      #expect(try screen.shows("Source"))
    }
  }
#endif
