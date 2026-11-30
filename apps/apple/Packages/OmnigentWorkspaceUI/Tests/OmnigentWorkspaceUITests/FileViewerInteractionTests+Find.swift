#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentWorkspaceUI

  extension FileViewerInteractionTests {
    @Test("Find follows typing and wraps in both directions without editing the Markdown")
    func richFind() async throws {
      let text = "🐚Beta BETa\n\n~~~mermaid\nbeTa\n~~~"
      let file = Self.textFile("notes/plan.md", text)
      let editor = ReviewFixtures.editor(path: file.path, text: text)
      let screen = OffscreenWindow(
        FileViewerView(
          file: file, source: SampleWorkspaceDataSource(), actions: canEdit(), editor: editor
        ).environment(
          \.workspaceMarkdownRenderer, WorkspaceMarkdownRenderer(id: "test") { AnyView(Text($0)) }),
        width: 680, height: 480)
      defer { screen.close() }
      try screen.clickSegment(2, of: try #require(screen.segmentedPickers.first))
      #expect(try screen.pressShortcut("f", keyCode: 3))
      try screen.type("beta")
      #expect(try screen.shows("1 of 3"))
      #expect(editorShown(screen)?.selectedRange() == NSRange(location: 2, length: 4))
      try screen.press(keyCode: 36, characters: "\r", modifiers: .shift)
      #expect(try screen.shows("3 of 3"))
      #expect(editorShown(screen)?.string.contains("mermaid") == true)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(try screen.shows("1 of 3"))
      try screen.type("x")
      #expect((screen.activeWindow.firstResponder as? NSTextView)?.string == "betax")
      #expect(try screen.shows("No results"))
      #expect(editor.text == text && !editor.isDirty)
      editor.serverChanged("betaX updated externally")
      let recounted = await settle(screen) { (try? screen.shows("1 of 1")) == true }
      #expect(recounted)
      #expect(editorShown(screen)?.string == "betaX updated externally")
      #expect(editorShown(screen)?.selectedRange() == NSRange(location: 0, length: 5))
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(try !screen.shows("1 of 1"))
      #expect(editorShown(screen) == nil)
    }

    @Test(
      "Find paints the active match and other hits across Markdown blocks without editing source")
    func richFindHighlights() throws {
      let text =
        "🐚Find **this** and FIND **this**\n\n~~~mermaid\nFind this\n~~~\n\n## [Find](https://example.org) this"
      let file = Self.textFile("notes/plan.md", text)
      let editor = ReviewFixtures.editor(path: file.path, text: text)
      var highlighted: [String] = []
      let renderer = WorkspaceMarkdownRenderer(
        id: "test",
        renderMatches: { source, query in
          highlighted.append(source)
          let result = WorkspaceMarkdownFind.highlighting(
            (try? AttributedString(markdown: source)) ?? AttributedString(source), query: query)
          return AnyView(Text(result))
        }, render: { AnyView(Text($0)) })
      let screen = OffscreenWindow(
        FileViewerView(
          file: file, source: SampleWorkspaceDataSource(), actions: canEdit(), editor: editor
        )
        .environment(\.workspaceMarkdownRenderer, renderer), width: 680, height: 640)
      defer { screen.close() }
      try screen.clickSegment(2, of: try #require(screen.segmentedPickers.first))
      #expect(try screen.pressShortcut("f", keyCode: 3))
      try screen.type("find this")
      #expect(try screen.shows("1 of 4"))
      let view = try #require(editorShown(screen))
      let storage = try #require(unsafe view.textStorage)
      let range = try #require(storage.string.range(of: "FIND"))
      let second = NSRange(range, in: storage.string).location
      func color(_ index: Int) -> NSColor? {
        unsafe storage.attribute(.backgroundColor, at: index, effectiveRange: nil) as? NSColor
      }
      let current = try #require(color(2))
      let passive = try #require(color(second))
      #expect(current != passive)
      #expect(highlighted.contains("## [Find](https://example.org) this"))
      try screen.press(keyCode: 36, characters: "\r")
      #expect(try screen.shows("2 of 4"))
      #expect(color(second) == current && color(2) == passive)
      #expect(editor.text == text && !editor.isDirty)
      _ = screen.activeWindow.makeFirstResponder(view)
      view.setSelectedRange(NSRange(location: 0, length: 0))
      try screen.type("!")
      #expect(editor.text == "!" + text && editor.isDirty)
      #expect(screen.activeWindow.firstResponder === view)
      #expect(view.selectedRange() == NSRange(location: 1, length: 0))
      #expect(color(second + 1) == current && color(3) == passive)
    }
  }
#endif
