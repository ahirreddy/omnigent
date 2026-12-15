#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing
  @testable import OmnigentWorkspaceUI

  @MainActor
  @Suite("Read-only source text", .serialized)
  struct MacSourceTextTests {
    @Test("Scalar comment columns, native selection and line positions agree across CRLF and emoji")
    func lineOffsets() {
      let preview = TextPreview(text: "🧩a\r\n\nlet café = 1\r\n", lineCount: 3)
      let lines = SourceLines(CodeTextView(preview: preview, markedLine: nil).lines)
      #expect(lines.offsets == [0, 5, 6])
      #expect(lines.range(of: 0) == NSRange(location: 0, length: 3))
      #expect(lines.index(at: 4) == 0)
      #expect(lines.index(at: 5) == 1)
      #expect(lines.index(at: 6) == 2)
      #expect(
        lines.range(for: SourceCommentMark(id: "p", columns: 0..<1), on: 0)
          == NSRange(location: 0, length: 2))
    }

    @Test("A source line's accessible frame opens its own review menu and selection spans lines")
    func accessibleMenu() async throws {
      let spy = ReviewSpy()
      let file = TextPreview(
        text: "let n = 1\r\nlet label = \"🧩\"\r\n", lineCount: 2, language: .swift)
      let view = CodeTextView(
        preview: file, markedLine: nil, path: "Sources/Model.swift",
        review: ReviewFixtures.context(spy: spy))
      let root = view.makeView()
      let screen = OffscreenWindow(root, width: 430, height: 190)
      defer { screen.close() }
      await flush(screen)
      let text = try #require(screen.allViews.compactMap { $0 as? NSTextView }.first)
      let line = try #require(
        text.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement }.first {
          $0.accessibilityIdentifier() == "workspace.code.line.2"
        })
      #expect(line.accessibilityValue() as? String == "let label = \"🧩\"")
      let frame = screen.host.convert(
        screen.window.convertFromScreen(line.accessibilityFrame()), from: nil)
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: frame.midX, y: frame.midY)))
      try screen.choose("Attach to Agent", in: menu)
      #expect(spy.attached.first?.text == "let label = \"🧩\"")
      #expect(spy.attached.first?.firstLine == 2)
      #expect(spy.attached.first?.path == "Sources/Model.swift")
      let range = NSRange(location: 4, length: 14)
      text.setSelectedRange(range)
      CodeTextView(
        preview: file, markedLine: 2, path: view.path, review: view.review
      ).update(root)
      await flush(screen)
      #expect(text.selectedRange() == range)
      #expect(text.isSelectable && !text.isEditable)
    }
    @Test("Source review menus preserve native selection, comment identity and current permissions")
    func reviewMenuCommands() async throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let spy = ReviewSpy()
      let file = TextPreview(text: "🧩\r\n\r\nfin 🐈\r\n", lineCount: 3)
      var review = ReviewFixtures.context(
        comments: [
          ReviewFixtures.comment("first", line: 3, body: "Same title"),
          ReviewFixtures.comment("second", line: 3, body: "Same title"),
        ], spy: spy)
      var chosen = ""
      var requested: FileTextSpan?
      let view = CodeTextView(
        preview: file, markedLine: nil, path: "Samples/Source.swift", review: review,
        comment: { requested = $0 }, showComment: { chosen = $0 })
      let root = view.makeView()
      let screen = OffscreenWindow(root, width: 300, height: 180)
      defer { screen.close() }
      await flush(screen)
      let text = try #require(screen.allViews.compactMap { $0 as? NSTextView }.first)
      let selection = NSRange(location: 0, length: 8)
      text.setSelectedRange(selection)
      let menu = try sourceMenu(3, in: text, screen: screen)
      let group = try #require(menu.item(withTitle: "Show Comment")?.submenu)
      #expect(group.items.map(\.title) == ["Same title", "Same title"])
      group.performActionForItem(at: 1)
      #expect(chosen == "second")
      try screen.choose("Comment", in: menu)
      try screen.choose("Attach to Agent", in: menu)
      try screen.choose("Ask About This", in: menu)
      try screen.choose("Copy Line", in: menu)
      let span = try #require(FileTextSpan.line(3, in: file.text, path: view.path))
      #expect(requested == span && spy.attached == [span] && spy.asked == [span])
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == span.text)
      #expect(text.selectedRange() == selection)
      let attach = try #require(menu.item(withTitle: "Attach to Agent"))
      #expect(attach.accessibilityIdentifier() == "workspace.review.attach")
      review.canComment = false
      review.attach = nil
      review.ask = nil
      CodeTextView(
        preview: file, markedLine: nil, path: view.path, review: review
      ).update(root)
      await flush(screen)
      let blank = try sourceMenu(2, in: text, screen: screen)
      #expect(blank.items.map(\.title) == ["Copy Line"])
      try screen.choose("Copy Line", in: blank)
      #expect(SystemSideEffects.pasteboard.string(forType: .string)?.isEmpty == true)
    }

    private func sourceMenu(_ line: Int, in text: NSTextView, screen: OffscreenWindow<NSView>)
      throws -> NSMenu
    {
      let element = try #require(
        text.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement }.first {
          $0.accessibilityIdentifier() == "workspace.code.line.\(line)"
        })
      let frame = screen.host.convert(
        screen.window.convertFromScreen(element.accessibilityFrame()), from: nil)
      return try #require(try screen.contextMenu(at: CGPoint(x: frame.midX, y: frame.midY)))
    }

    @Test("revealing a line scrolls a long file to it")
    func revealScrolls() async throws {
      let text = (1...500).map { $0 == 1 ? String(repeating: "wide ", count: 70) : "row-\($0)" }
        .joined(separator: "\n")
      func view(_ line: UInt64?) -> CodeTextView {
        CodeTextView(preview: TextPreview(text: text, lineCount: 500), markedLine: line)
      }
      let root = view(nil).makeView()
      let screen = OffscreenWindow(root, width: 500, height: 300)
      defer { screen.close() }
      let scroll = try #require(screen.allViews.compactMap { $0 as? MacSourceScrollView }.first)
      let source = try #require(scroll.documentView as? NSTextView)
      let attachedLayout = unsafe source.layoutManager
      let layout = try #require(attachedLayout)
      let attachedContainer = unsafe source.textContainer
      let container = try #require(attachedContainer)
      let target = try #require(text.range(of: "row-400"))
      let glyphs = unsafe layout.glyphRange(
        forCharacterRange: NSRange(target, in: text), actualCharacterRange: nil)
      #expect(scroll.documentVisibleRect.minY == 0)
      await flush(screen)
      scroll.contentView.scroll(to: CGPoint(x: 90, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      #expect(scroll.documentVisibleRect.minX > 0)
      view(400).update(root)
      await flush(screen)
      let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
      #expect(
        abs(rect.midY + source.textContainerOrigin.y - scroll.documentVisibleRect.midY)
          < WorkspaceTheme.lineHeight)
      #expect(source.string == text)

      // VoiceOver may ask for children before the replacement document's layout pass.
      let next = CodeTextView(preview: TextPreview(text: "short", lineCount: 1), markedLine: 1)
      scroll.show(
        SourcePresentation(
          viewer: next, font: CodeTypography.shared.nativeFont(size: 12),
          gutterFont: CodeTypography.shared.nativeFont(size: 11),
          lineHeight: WorkspaceTheme.lineHeight), scheme: .dark)
      let oldRows =
        source.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement } ?? []
      #expect(!oldRows.contains { $0.accessibilityIdentifier() == "workspace.code.line.400" })
      await flush(screen)
      let newRows =
        source.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement } ?? []
      #expect(newRows.contains { $0.accessibilityIdentifier() == "workspace.code.line.1" })
    }

  }
#endif
