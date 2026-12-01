#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  @testable import OmnigentWorkspaceUI

  @MainActor
  @Suite("Read-only source text", .serialized)
  struct MacSourceTextTests {
    @Test("Scalar comment columns, native selection and line positions agree across CRLF and emoji")
    func lineOffsets() {
      let preview = TextPreview(text: "🧩a\r\n\nlet café = 1\r\n", lineCount: 3)
      let lines = MacSourceLines(CodeTextView(preview: preview, markedLine: nil).lines)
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
      let screen = OffscreenWindow(view, width: 430, height: 190)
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
      screen.host.rootView = CodeTextView(
        preview: file, markedLine: 2, path: view.path, review: view.review)
      await flush(screen)
      #expect(text.selectedRange() == range)
      #expect(text.isSelectable && !text.isEditable)
    }
    @Test("revealing a line scrolls a long file to it")
    func revealScrolls() async throws {
      let text = (1...500).map { $0 == 1 ? String(repeating: "wide ", count: 70) : "row-\($0)" }
        .joined(separator: "\n")
      func view(_ line: UInt64?) -> CodeTextView {
        CodeTextView(preview: TextPreview(text: text, lineCount: 500), markedLine: line)
      }
      let screen = OffscreenWindow(view(nil), width: 500, height: 300)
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
      screen.host.rootView = view(400)
      await flush(screen)
      let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
      #expect(
        abs(rect.midY + source.textContainerOrigin.y - scroll.documentVisibleRect.midY)
          < WorkspaceTheme.lineHeight)
      #expect(source.string == text)

      // VoiceOver may ask for children before the replacement document's layout pass.
      let next = CodeTextView(preview: TextPreview(text: "short", lineCount: 1), markedLine: 1)
      scroll.show(
        MacSourceText(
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
